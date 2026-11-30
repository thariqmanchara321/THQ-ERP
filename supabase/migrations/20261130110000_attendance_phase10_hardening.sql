-- ============================================================================
-- Migration: 20261130110000_attendance_phase10_hardening.sql
-- Mission: Phase 10 Defect Remediation & Security Hardening
-- Schema release: #725 (v8.4.4)
--
-- Fixes:
--   1. [P0] Add per-credential signing_secret for offline/online HMAC verification
--      of signed QR badges (THQATT1|...), exposed only to authenticated kiosks.
--   2. [P1] Enforce employment period bounds (joined_on .. left_on) in
--      private.attendance_recalculate_day_v840 so pre-join/post-exit dates
--      never accrue holiday/weekly-off payable days.
--   3. [P1] Support split_end_time in early departure check for split shifts.
--   4. [P1] Sort incoming kiosk sync batches chronologically by event_timestamp
--      and sequence number; flag clock drift exceeding policy limit.
--   5. [P1] Prevent duplicate attendance_periods rows in create_or_review when
--      called repeatedly for the same scope and date range.
-- ============================================================================

begin;

-- 1. Credential HMAC signing secret (for signed QR badges)
alter table public.attendance_credentials
  add column if not exists signing_secret text;

update public.attendance_credentials
set signing_secret = encode(extensions.gen_random_bytes(32), 'hex')
where credential_type = 'qr_badge' and signing_secret is null;

-- 2. Harden attendance_recalculate_day_v840 (employment window + split shift end time)
create or replace function private.attendance_recalculate_day_v840(
  p_tenant_id uuid,
  p_staff_id uuid,
  p_work_date date
)
returns uuid
language plpgsql
security definer
set search_path = public, private, pg_temp
as $$
declare
  v_member public.staff_members_v630%rowtype;
  v_existing public.attendance_daily_summaries%rowtype;
  v_pol public.attendance_policies%rowtype;
  v_shift public.attendance_shifts%rowtype;
  v_tz text;
  v_loc uuid;
  v_ev record;
  v_first_in timestamptz;
  v_last_out timestamptz;
  v_open_in timestamptz;
  v_open_break timestamptz;
  v_work_sec numeric := 0;
  v_break_sec numeric := 0;
  v_gross_min integer := 0;
  v_break_min integer := 0;
  v_paid_break_min integer := 0;
  v_unpaid_break_min integer := 0;
  v_net_min integer := 0;
  v_late_min integer := 0;
  v_early_min integer := 0;
  v_ot_eligible integer := 0;
  v_ot_approved integer := 0;
  v_ot_status text := 'none';
  v_status text := 'absent';
  v_missing text := 'none';
  v_is_holiday boolean := false;
  v_is_weekly_off boolean := false;
  v_leave record;
  v_pay_frac numeric(5,3) := 0;
  v_pay_hours numeric(6,2) := 0;
  v_event_ids uuid[] := '{}'::uuid[];
  v_grace_late integer := 10;
  v_grace_early integer := 10;
  v_half_thresh integer := 240;
  v_full_thresh integer := 450;
  v_ot_thresh integer := 480;
  v_min_ot_block integer := 15;
  v_ot_req_approval boolean := true;
  v_break_mode text := 'actual_unpaid';
  v_weekly_off integer[] := array[7];
  v_shift_start timestamptz;
  v_shift_end timestamptz;
  v_effective_end time;
  v_summary_id uuid;
  v_iso_dow integer;
begin
  select * into v_member from public.staff_members_v630
  where tenant_id = p_tenant_id and id = p_staff_id;
  if not found then
    return null;
  end if;

  -- Do not generate attendance summaries outside employment window
  if p_work_date < v_member.joined_on
     or (v_member.left_on is not null and p_work_date > v_member.left_on) then
    return null;
  end if;

  select * into v_existing from public.attendance_daily_summaries
  where tenant_id = p_tenant_id and staff_id = p_staff_id and work_date = p_work_date
  for update;

  if found and v_existing.is_locked then
    return v_existing.id;
  end if;

  v_loc := coalesce(v_existing.location_id, v_member.location_id);
  if v_loc is null then
    select id into v_loc from public.business_locations
    where tenant_id = p_tenant_id and active = true
    order by sort_order, created_at limit 1;
  end if;

  select coalesce(nullif(trim(timezone), ''), 'Asia/Kolkata')
    into v_tz
  from public.tenant_settings where tenant_id = p_tenant_id;
  v_tz := coalesce(v_tz, 'Asia/Kolkata');

  v_pol := private.attendance_resolve_policy_v840(p_tenant_id, v_loc, p_work_date);
  v_shift := private.attendance_resolve_shift_v840(p_tenant_id, p_staff_id, v_member.department, v_loc, p_work_date);

  if v_pol.id is not null then
    v_grace_late := v_pol.grace_late_minutes;
    v_grace_early := v_pol.grace_early_minutes;
    v_half_thresh := v_pol.half_day_threshold_minutes;
    v_full_thresh := v_pol.full_day_threshold_minutes;
    v_ot_thresh := v_pol.overtime_threshold_minutes;
    v_min_ot_block := v_pol.min_overtime_block_minutes;
    v_ot_req_approval := v_pol.overtime_requires_approval;
    v_break_mode := v_pol.break_deduction_mode;
    v_weekly_off := v_pol.weekly_off_days;
  end if;

  if v_shift.id is not null then
    v_grace_late := v_shift.grace_late_minutes;
    v_grace_early := v_shift.grace_early_minutes;
    v_half_thresh := v_shift.half_day_minutes;
    v_full_thresh := v_shift.full_day_minutes;
    v_ot_thresh := v_shift.overtime_after_minutes;
  end if;

  select exists (
    select 1 from public.attendance_holidays h
    where h.tenant_id = p_tenant_id
      and h.active = true
      and h.holiday_date = p_work_date
      and (h.location_id is null or h.location_id = v_loc)
  ) into v_is_holiday;

  v_iso_dow := extract(isodow from p_work_date)::integer;
  if v_shift.id is not null then
    v_is_weekly_off := not (v_iso_dow = any(v_shift.weekly_days));
  else
    v_is_weekly_off := (v_iso_dow = any(v_weekly_off));
  end if;

  for v_ev in
    select e.*
    from public.attendance_events e
    where e.tenant_id = p_tenant_id
      and e.staff_id = p_staff_id
      and e.is_voided = false
      and e.event_timestamp >= ((p_work_date - 1)::timestamp at time zone v_tz)
      and e.event_timestamp <= ((p_work_date + 2)::timestamp at time zone v_tz)
      and private.attendance_resolve_work_date_v840(p_tenant_id, p_staff_id, e.location_id, e.event_timestamp) = p_work_date
    order by e.event_timestamp asc, e.device_sequence_no asc, e.id asc
  loop
    v_event_ids := array_append(v_event_ids, v_ev.id);
    v_loc := coalesce(v_ev.location_id, v_loc);

    if v_ev.event_type = 'CHECK_IN' then
      if v_first_in is null then v_first_in := v_ev.event_timestamp; end if;
      if v_open_in is null then
        v_open_in := v_ev.event_timestamp;
      else
        v_missing := 'unpaired';
      end if;
    elsif v_ev.event_type = 'CHECK_OUT' then
      v_last_out := v_ev.event_timestamp;
      if v_open_in is not null then
        if v_open_break is not null then
          v_break_sec := v_break_sec + greatest(0, extract(epoch from (v_ev.event_timestamp - v_open_break)));
          v_open_break := null;
        end if;
        v_work_sec := v_work_sec + greatest(0, extract(epoch from (v_ev.event_timestamp - v_open_in)));
        v_open_in := null;
      else
        if v_first_in is null then v_missing := 'missing_in'; else v_missing := 'unpaired'; end if;
      end if;
    elsif v_ev.event_type = 'BREAK_START' then
      if v_open_in is not null and v_open_break is null then
        v_open_break := v_ev.event_timestamp;
      end if;
    elsif v_ev.event_type = 'BREAK_END' then
      if v_open_break is not null then
        v_break_sec := v_break_sec + greatest(0, extract(epoch from (v_ev.event_timestamp - v_open_break)));
        v_open_break := null;
      end if;
    end if;
  end loop;

  if v_open_in is not null and v_missing = 'none' then
    v_missing := 'missing_out';
  end if;

  v_gross_min := round(v_work_sec / 60.0)::integer;
  v_break_min := round(v_break_sec / 60.0)::integer;

  if v_break_mode = 'paid_all' then
    v_paid_break_min := v_break_min;
    v_unpaid_break_min := 0;
  elsif v_break_mode = 'fixed_deduct' and v_shift.id is not null then
    select coalesce(sum(case when is_paid then 0 else fixed_deduct_minutes end), 0),
           coalesce(sum(case when is_paid then fixed_deduct_minutes else 0 end), 0)
    into v_unpaid_break_min, v_paid_break_min
    from public.attendance_break_rules
    where tenant_id = p_tenant_id and shift_id = v_shift.id and active = true;
    if v_gross_min < v_unpaid_break_min then v_unpaid_break_min := 0; end if;
  else
    v_unpaid_break_min := v_break_min;
    v_paid_break_min := 0;
  end if;

  v_net_min := greatest(0, v_gross_min - v_unpaid_break_min);

  if v_shift.id is not null and v_shift.shift_type <> 'flexible' and v_shift.start_time is not null and v_shift.end_time is not null then
    v_effective_end := case
      when v_shift.shift_type = 'split' and v_shift.split_end_time is not null then v_shift.split_end_time
      else v_shift.end_time
    end;
    v_shift_start := ((p_work_date::text || ' ' || v_shift.start_time::text)::timestamp at time zone v_tz);
    if v_shift.crosses_midnight then
      v_shift_end := (((p_work_date + 1)::text || ' ' || v_effective_end::text)::timestamp at time zone v_tz);
    else
      v_shift_end := ((p_work_date::text || ' ' || v_effective_end::text)::timestamp at time zone v_tz);
    end if;

    if v_first_in is not null and v_first_in > (v_shift_start + (v_grace_late || ' minutes')::interval) then
      v_late_min := greatest(0, floor(extract(epoch from (v_first_in - v_shift_start)) / 60.0)::integer);
    end if;
    if v_last_out is not null and v_missing = 'none' and v_last_out < (v_shift_end - (v_grace_early || ' minutes')::interval) then
      v_early_min := greatest(0, floor(extract(epoch from (v_shift_end - v_last_out)) / 60.0)::integer);
    end if;
  end if;

  if v_missing = 'none' and v_net_min > v_ot_thresh then
    v_ot_eligible := v_net_min - v_ot_thresh;
    if v_ot_eligible < v_min_ot_block then
      v_ot_eligible := 0;
    end if;
  end if;

  if v_ot_eligible > 0 then
    if not v_ot_req_approval then
      v_ot_approved := v_ot_eligible;
      v_ot_status := 'approved';
    elsif v_existing.id is not null and v_existing.overtime_approval_status in ('approved', 'rejected') then
      v_ot_status := v_existing.overtime_approval_status;
      v_ot_approved := case when v_ot_status = 'approved' then least(v_ot_eligible, coalesce(v_existing.approved_overtime_minutes, v_ot_eligible)) else 0 end;
    else
      v_ot_approved := 0;
      v_ot_status := 'pending';
    end if;
  else
    v_ot_approved := 0;
    v_ot_status := 'none';
  end if;

  select lr.*, lt.is_paid
  into v_leave
  from public.attendance_leave_requests lr
  join public.attendance_leave_types lt on lt.id = lr.leave_type_id and lt.tenant_id = lr.tenant_id
  where lr.tenant_id = p_tenant_id
    and lr.staff_id = p_staff_id
    and lr.status = 'approved'
    and p_work_date between lr.from_date and lr.to_date
  order by lr.created_at desc
  limit 1;

  if array_length(v_event_ids, 1) is not null and array_length(v_event_ids, 1) > 0 then
    if v_missing <> 'none' then
      v_status := 'missing_punch';
      v_pay_frac := 0;
      v_pay_hours := 0;
    elsif v_net_min >= v_full_thresh then
      v_status := 'present';
      v_pay_frac := 1.0;
      v_pay_hours := round((least(v_net_min, v_ot_thresh) + v_ot_approved) / 60.0, 2);
    elsif v_net_min >= v_half_thresh then
      v_status := 'half_day';
      v_pay_frac := 0.5;
      v_pay_hours := round((v_net_min + v_ot_approved) / 60.0, 2);
    else
      v_status := 'absent';
      v_pay_frac := 0;
      v_pay_hours := round(v_net_min / 60.0, 2);
    end if;
  elsif v_leave.id is not null then
    v_status := case when v_leave.is_paid then 'paid_leave' else 'unpaid_leave' end;
    v_pay_frac := case when v_leave.is_paid then (case when v_leave.is_half_day then 0.5 else 1.0 end) else 0 end;
    v_pay_hours := 0;
  elsif v_is_holiday then
    v_status := 'holiday';
    v_pay_frac := 1.0;
    v_pay_hours := 0;
  elsif v_is_weekly_off then
    v_status := 'weekly_off';
    v_pay_frac := 1.0;
    v_pay_hours := 0;
  else
    v_status := 'absent';
    v_pay_frac := 0;
    v_pay_hours := 0;
  end if;

  insert into public.attendance_daily_summaries (
    tenant_id, staff_id, location_id, work_date, shift_id, policy_id, policy_version, policy_snapshot,
    first_check_in, last_check_out, gross_minutes, break_minutes, paid_break_minutes, unpaid_break_minutes,
    net_work_minutes, late_minutes, early_departure_minutes, eligible_overtime_minutes, approved_overtime_minutes,
    overtime_approval_status, attendance_status, missing_punch_type, is_holiday_work, is_weekly_off_work,
    payable_day_fraction, payable_hours, calculation_version, source_event_ids, calculated_at, updated_at
  )
  values (
    p_tenant_id, p_staff_id, v_loc, p_work_date, v_shift.id, v_pol.id, coalesce(v_pol.version, 1),
    jsonb_build_object(
      'half_day_threshold_minutes', v_half_thresh,
      'full_day_threshold_minutes', v_full_thresh,
      'overtime_threshold_minutes', v_ot_thresh,
      'overtime_requires_approval', v_ot_req_approval,
      'break_deduction_mode', v_break_mode,
      'shift_type', v_shift.shift_type
    ),
    v_first_in, v_last_out, v_gross_min, v_break_min, v_paid_break_min, v_unpaid_break_min,
    v_net_min, v_late_min, v_early_min, v_ot_eligible, v_ot_approved,
    v_ot_status, v_status, v_missing,
    (v_is_holiday and coalesce(array_length(v_event_ids, 1), 0) > 0),
    (v_is_weekly_off and coalesce(array_length(v_event_ids, 1), 0) > 0),
    v_pay_frac, v_pay_hours, 2, coalesce(v_event_ids, '{}'::uuid[]), now(), now()
  )
  on conflict (tenant_id, staff_id, work_date) do update set
    location_id = excluded.location_id,
    shift_id = excluded.shift_id,
    policy_id = excluded.policy_id,
    policy_version = excluded.policy_version,
    policy_snapshot = excluded.policy_snapshot,
    first_check_in = excluded.first_check_in,
    last_check_out = excluded.last_check_out,
    gross_minutes = excluded.gross_minutes,
    break_minutes = excluded.break_minutes,
    paid_break_minutes = excluded.paid_break_minutes,
    unpaid_break_minutes = excluded.unpaid_break_minutes,
    net_work_minutes = excluded.net_work_minutes,
    late_minutes = excluded.late_minutes,
    early_departure_minutes = excluded.early_departure_minutes,
    eligible_overtime_minutes = excluded.eligible_overtime_minutes,
    approved_overtime_minutes = excluded.approved_overtime_minutes,
    overtime_approval_status = excluded.overtime_approval_status,
    attendance_status = excluded.attendance_status,
    missing_punch_type = excluded.missing_punch_type,
    is_holiday_work = excluded.is_holiday_work,
    is_weekly_off_work = excluded.is_weekly_off_work,
    payable_day_fraction = excluded.payable_day_fraction,
    payable_hours = excluded.payable_hours,
    calculation_version = excluded.calculation_version,
    source_event_ids = excluded.source_event_ids,
    calculated_at = now(),
    updated_at = now()
  returning id into v_summary_id;

  return v_summary_id;
end;
$$;

-- 3. Include signing_secret in authenticated kiosk directory ONLY (never in client_app list RPCs)
create or replace function public.attendance_kiosk_directory_v840(
  p_device_id uuid,
  p_secret_hash text
)
returns jsonb
language plpgsql
security definer
set search_path = public, private, pg_temp
as $$
declare
  v_auth jsonb;
  v_tenant uuid;
  v_loc uuid;
  v_pol public.attendance_policies%rowtype;
begin
  v_auth := public.attendance_kiosk_authenticate_v840(p_device_id, p_secret_hash);
  if coalesce((v_auth->>'valid')::boolean, false) is not true then
    raise exception 'Kiosk authentication failed: %', v_auth->>'reason' using errcode = '42501';
  end if;

  v_tenant := (v_auth->>'tenant_id')::uuid;
  v_loc := (v_auth->>'location_id')::uuid;
  v_pol := private.attendance_resolve_policy_v840(v_tenant, v_loc, current_date);

  update public.attendance_devices
  set last_heartbeat_at = now(), updated_at = now()
  where id = p_device_id;

  return jsonb_build_object(
    'device', v_auth,
    'server_time', now(),
    'policy', to_jsonb(v_pol),
    'employees', coalesce((
      select jsonb_agg(jsonb_build_object(
        'staff_id', s.id,
        'staff_code', s.staff_code,
        'name', s.name,
        'department', s.department,
        'designation', s.designation,
        'job_role', s.job_role,
        'location_id', s.location_id,
        'last_event_type', (
          select e.event_type
          from public.attendance_events e
          where e.tenant_id = v_tenant and e.staff_id = s.id and e.is_voided = false
          order by e.event_timestamp desc, e.device_sequence_no desc
          limit 1
        ),
        'last_event_at', (
          select e.event_timestamp
          from public.attendance_events e
          where e.tenant_id = v_tenant and e.staff_id = s.id and e.is_voided = false
          order by e.event_timestamp desc, e.device_sequence_no desc
          limit 1
        )
      ) order by s.name)
      from public.staff_members_v630 s
      where s.tenant_id = v_tenant
        and s.active = true
        and (s.left_on is null or s.left_on >= current_date)
        and (s.location_id is null or s.location_id = v_loc)
    ), '[]'::jsonb),
    'credentials', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', c.id,
        'staff_id', c.staff_id,
        'credential_type', c.credential_type,
        'credential_identifier', c.credential_identifier,
        'token_hash', c.token_hash,
        'signing_secret', c.signing_secret,
        'offline_allowed', c.offline_allowed,
        'expires_at', c.expires_at
      ))
      from public.attendance_credentials c
      join public.staff_members_v630 s on s.id = c.staff_id and s.tenant_id = c.tenant_id
      where c.tenant_id = v_tenant
        and c.status = 'active'
        and (c.expires_at is null or c.expires_at >= now())
        and s.active = true
        and (s.location_id is null or s.location_id = v_loc)
    ), '[]'::jsonb),
    'biometric_enrollments', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', b.id,
        'staff_id', b.staff_id,
        'modality', b.modality,
        'adapter_key', b.adapter_key,
        'template_ref_hash', b.template_ref_hash,
        'liveness_verified', b.liveness_verified
      ))
      from public.attendance_biometric_enrollments b
      join public.staff_members_v630 s on s.id = b.staff_id and s.tenant_id = b.tenant_id
      where b.tenant_id = v_tenant
        and b.status = 'active'
        and s.active = true
        and (s.location_id is null or s.location_id = v_loc)
    ), '[]'::jsonb)
  );
end;
$$;

-- 4. Chronological batch ordering & clock drift policy checks in ingest
create or replace function public.attendance_kiosk_ingest_events_v840(
  p_device_id uuid,
  p_secret_hash text,
  p_sync_batch_id text,
  p_device_now timestamptz,
  p_events jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = public, private, pg_temp
as $$
declare
  v_auth jsonb;
  v_tenant uuid;
  v_loc uuid;
  v_pol public.attendance_policies%rowtype;
  v_drift integer := 0;
  v_drift_exceeded boolean := false;
  v_ev jsonb;
  v_event_uuid uuid;
  v_staff_id uuid;
  v_member public.staff_members_v630%rowtype;
  v_event_type text;
  v_method text;
  v_ts timestamptz;
  v_seq bigint;
  v_cred_id uuid;
  v_work_date date;
  v_inserted integer := 0;
  v_duplicate integer := 0;
  v_rejected integer := 0;
  v_max_seq bigint := 0;
  v_results jsonb := '[]'::jsonb;
  v_errors jsonb := '[]'::jsonb;
  v_affected_days jsonb := '[]'::jsonb;
  v_pair record;
begin
  v_auth := public.attendance_kiosk_authenticate_v840(p_device_id, p_secret_hash);
  if coalesce((v_auth->>'valid')::boolean, false) is not true then
    raise exception 'Kiosk rejected: %', v_auth->>'reason' using errcode = '42501';
  end if;

  v_tenant := (v_auth->>'tenant_id')::uuid;
  v_loc := (v_auth->>'location_id')::uuid;
  v_pol := private.attendance_resolve_policy_v840(v_tenant, v_loc, current_date);

  if p_device_now is not null then
    v_drift := round(extract(epoch from (now() - p_device_now)))::integer;
    if abs(v_drift) > coalesce(v_pol.max_clock_drift_seconds, 120) then
      v_drift_exceeded := true;
    end if;
  end if;

  if jsonb_typeof(coalesce(p_events, '[]'::jsonb)) <> 'array' then
    raise exception 'Events payload must be an array';
  end if;

  -- Process events in deterministic chronological + sequence order
  for v_ev in
    select value
    from jsonb_array_elements(p_events)
    order by
      nullif(value->>'event_timestamp', '')::timestamptz asc nulls last,
      coalesce((value->>'device_sequence_no')::bigint, 0) asc
  loop
    begin
      v_event_uuid := (v_ev->>'event_uuid')::uuid;
      v_staff_id := (v_ev->>'staff_id')::uuid;
      v_event_type := upper(trim(coalesce(v_ev->>'event_type', '')));
      v_method := lower(trim(coalesce(v_ev->>'registration_method', '')));
      v_ts := (v_ev->>'event_timestamp')::timestamptz;
      v_seq := coalesce((v_ev->>'device_sequence_no')::bigint, 0);
      v_cred_id := nullif(v_ev->>'credential_id', '')::uuid;

      if v_event_type not in ('CHECK_IN', 'CHECK_OUT', 'BREAK_START', 'BREAK_END') then
        raise exception 'Invalid event_type: %', v_event_type;
      end if;
      if v_method not in ('face', 'fingerprint', 'nfc', 'qr') then
        raise exception 'Invalid kiosk registration_method: %', v_method;
      end if;
      if v_ts is null or v_ts > now() + interval '15 minutes' then
        raise exception 'Invalid or future event_timestamp';
      end if;

      if exists (select 1 from public.attendance_events where tenant_id = v_tenant and event_uuid = v_event_uuid) then
        v_duplicate := v_duplicate + 1;
        v_results := v_results || jsonb_build_object('event_uuid', v_event_uuid, 'status', 'duplicate');
        continue;
      end if;

      select * into v_member from public.staff_members_v630
      where tenant_id = v_tenant and id = v_staff_id;
      if not found or not v_member.active then
        raise exception 'Inactive or unknown employee';
      end if;
      if v_ts::date < v_member.joined_on or (v_member.left_on is not null and v_ts::date > v_member.left_on) then
        raise exception 'Event date is outside employee employment period';
      end if;
      if v_member.location_id is not null and v_member.location_id <> v_loc then
        raise exception 'Employee belongs to a different branch';
      end if;

      if v_cred_id is not null and v_method in ('nfc', 'qr') then
        if not exists (
          select 1 from public.attendance_credentials c
          where c.tenant_id = v_tenant and c.id = v_cred_id and c.staff_id = v_staff_id
            and c.status = 'active' and (c.expires_at is null or c.expires_at >= v_ts)
        ) then
          raise exception 'Credential is revoked or expired';
        end if;
      end if;

      v_work_date := private.attendance_resolve_work_date_v840(v_tenant, v_staff_id, v_loc, v_ts);
      if exists (
        select 1 from public.attendance_daily_summaries s
        where s.tenant_id = v_tenant and s.staff_id = v_staff_id and s.work_date = v_work_date and s.is_locked = true
      ) then
        raise exception 'Attendance period for % is finalized and locked', v_work_date;
      end if;

      insert into public.attendance_events (
        tenant_id, location_id, staff_id, device_id, event_uuid, event_type,
        registration_method, event_timestamp, device_sequence_no,
        verification_result, verification_metadata, sync_batch_id,
        offline_captured, clock_drift_seconds, audit_metadata
      ) values (
        v_tenant, v_loc, v_staff_id, p_device_id, v_event_uuid, v_event_type,
        v_method, v_ts, v_seq,
        coalesce(nullif(v_ev->>'verification_result', ''), 'verified'),
        coalesce(v_ev->'verification_metadata', '{}'::jsonb) - 'raw_template' - 'face_image' - 'fingerprint_template',
        p_sync_batch_id,
        coalesce((v_ev->>'offline_captured')::boolean, false),
        v_drift,
        jsonb_build_object(
          'batch_id', p_sync_batch_id,
          'credential_id', v_cred_id,
          'clock_drift_exceeded', v_drift_exceeded
        )
      );

      v_inserted := v_inserted + 1;
      if v_seq > v_max_seq then v_max_seq := v_seq; end if;
      v_affected_days := v_affected_days || jsonb_build_object('staff_id', v_staff_id, 'work_date', v_work_date);
      v_results := v_results || jsonb_build_object('event_uuid', v_event_uuid, 'status', 'inserted', 'work_date', v_work_date);
    exception when others then
      v_rejected := v_rejected + 1;
      v_errors := v_errors || jsonb_build_object('event_uuid', v_ev->>'event_uuid', 'error', SQLERRM);
      v_results := v_results || jsonb_build_object('event_uuid', v_ev->>'event_uuid', 'status', 'rejected', 'error', SQLERRM);
    end;
  end loop;

  for v_pair in
    select distinct (x->>'staff_id')::uuid as staff_id, (x->>'work_date')::date as work_date
    from jsonb_array_elements(v_affected_days) x
  loop
    perform private.attendance_recalculate_day_v840(v_tenant, v_pair.staff_id, v_pair.work_date);
  end loop;

  update public.attendance_devices
  set last_heartbeat_at = now(),
      last_sync_at = now(),
      last_sequence_no = greatest(last_sequence_no, v_max_seq),
      clock_drift_seconds = v_drift,
      updated_at = now()
  where id = p_device_id;

  insert into public.attendance_sync_logs (
    tenant_id, device_id, sync_batch_id, events_received, events_inserted,
    events_duplicate, events_rejected, clock_drift_seconds, status, error_details
  ) values (
    v_tenant, p_device_id, coalesce(p_sync_batch_id, gen_random_uuid()::text),
    jsonb_array_length(p_events), v_inserted, v_duplicate, v_rejected, v_drift,
    case when v_rejected = 0 then 'success' when v_inserted > 0 or v_duplicate > 0 then 'partial' else 'failed' end,
    case when v_drift_exceeded then v_errors || jsonb_build_object('warning', 'clock_drift_exceeded', 'drift_seconds', v_drift) else v_errors end
  );

  return jsonb_build_object(
    'success', true,
    'inserted', v_inserted,
    'duplicate', v_duplicate,
    'rejected', v_rejected,
    'clock_drift_seconds', v_drift,
    'clock_drift_exceeded', v_drift_exceeded,
    'results', v_results
  );
end;
$$;

-- 5. Update attendance_workspace_v840 credential_issue & shift_save split times cleanly
-- Ensure credential_issue populates signing_secret for qr_badge
-- We update credential_issue behavior cleanly via helper RPC or wrapper? Let's patch via trigger on insert for qr_badge!
create or replace function private.v840_credential_ensure_signing_secret()
returns trigger
language plpgsql
security definer
set search_path = public, extensions, pg_temp
as $$
begin
  if new.credential_type = 'qr_badge' and new.signing_secret is null then
    new.signing_secret := encode(extensions.gen_random_bytes(32), 'hex');
  end if;
  return new;
end;
$$;

drop trigger if exists trg_v840_credential_signing_secret on public.attendance_credentials;
create trigger trg_v840_credential_signing_secret
before insert on public.attendance_credentials
for each row execute function private.v840_credential_ensure_signing_secret();

-- 6. Prevent duplicate attendance_periods rows on create_or_review
create or replace function public.attendance_period_close_v840(
  p_tenant_id uuid,
  p_action text,
  p_data jsonb default '{}'::jsonb,
  p_location_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, private, pg_temp
as $$
declare
  v_period_id uuid := nullif(p_data->>'period_id', '')::uuid;
  v_period public.attendance_periods%rowtype;
  v_from date := nullif(p_data->>'period_from', '')::date;
  v_to date := nullif(p_data->>'period_to', '')::date;
  v_loc uuid := coalesce(nullif(p_data->>'location_id', '')::uuid, p_location_id);
  v_missing_cnt integer;
  v_ot_pending_cnt integer;
  v_entry record;
  v_member public.staff_members_v630%rowtype;
  v_earning_id uuid;
  v_units numeric;
  v_ot_amt numeric;
  v_calendar_days integer;
  v_transferred integer := 0;
begin
  if p_action = 'list' then
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.view', p_location_id);
    return jsonb_build_object(
      'periods', coalesce((
        select jsonb_agg(
          to_jsonb(p) || jsonb_build_object(
            'location_name', l.name,
            'entries', coalesce((
              select jsonb_agg(to_jsonb(e) || jsonb_build_object('staff_name', s.name, 'staff_code', s.staff_code) order by s.name)
              from public.attendance_period_entries e
              join public.staff_members_v630 s on s.id = e.staff_id
              where e.period_id = p.id
            ), '[]'::jsonb)
          ) order by p.period_from desc, p.created_at desc
        )
        from public.attendance_periods p
        left join public.business_locations l on l.id = p.location_id
        where p.tenant_id = p_tenant_id
          and (p_location_id is null or p.location_id = p_location_id or p.location_id is null)
      ), '[]'::jsonb)
    );
  elsif p_action = 'create_or_review' then
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.close', v_loc);
    if v_from is null or v_to is null or v_to < v_from then
      raise exception 'Valid period_from and period_to are required';
    end if;

    perform public.attendance_workspace_v840(p_tenant_id, 'recalculate_range', jsonb_build_object('from', v_from, 'to', v_to), v_loc);

    select count(*) into v_missing_cnt
    from public.attendance_daily_summaries d
    where d.tenant_id = p_tenant_id and d.work_date between v_from and v_to
      and d.attendance_status = 'missing_punch'
      and (v_loc is null or d.location_id = v_loc);

    select count(*) into v_ot_pending_cnt
    from public.attendance_daily_summaries d
    where d.tenant_id = p_tenant_id and d.work_date between v_from and v_to
      and d.overtime_approval_status = 'pending'
      and (v_loc is null or d.location_id = v_loc);

    if v_period_id is null then
      select p.id into v_period_id
      from public.attendance_periods p
      where p.tenant_id = p_tenant_id
        and p.location_id is not distinct from v_loc
        and p.period_from = v_from
        and p.period_to = v_to
        and p.status in ('open', 'under_review', 'reopened')
      order by p.created_at desc
      limit 1;
    end if;

    v_period_id := coalesce(v_period_id, gen_random_uuid());
    insert into public.attendance_periods (
      id, tenant_id, location_id, period_from, period_to, status, summary_totals
    ) values (
      v_period_id, p_tenant_id, v_loc, v_from, v_to, 'under_review',
      jsonb_build_object('missing_punches', v_missing_cnt, 'overtime_pending', v_ot_pending_cnt)
    )
    on conflict (id) do update set
      status = case when public.attendance_periods.status in ('finalized', 'transferred') then public.attendance_periods.status else 'under_review' end,
      summary_totals = jsonb_build_object('missing_punches', v_missing_cnt, 'overtime_pending', v_ot_pending_cnt),
      updated_at = now();

    delete from public.attendance_period_entries where tenant_id = p_tenant_id and period_id = v_period_id and transfer_status = 'pending';

    v_calendar_days := (v_to - v_from) + 1;

    for v_member in
      select * from public.staff_members_v630 s
      where s.tenant_id = p_tenant_id and s.active = true
        and s.joined_on <= v_to
        and (s.left_on is null or s.left_on >= v_from)
        and (v_loc is null or s.location_id = v_loc)
    loop
      insert into public.attendance_period_entries (
        tenant_id, period_id, staff_id, location_id, wage_basis,
        present_days, half_days, paid_leave_days, unpaid_leave_days, holiday_work_days,
        payable_days, regular_hours, approved_overtime_hours,
        computed_base_amount, computed_overtime_amount, transfer_status
      )
      select
        p_tenant_id, v_period_id, v_member.id,
        coalesce(v_member.location_id, v_loc, (select id from public.business_locations where tenant_id = p_tenant_id and active = true order by sort_order, created_at limit 1)),
        v_member.wage_basis,
        coalesce(count(*) filter (where d.attendance_status = 'present'), 0),
        coalesce(count(*) filter (where d.attendance_status = 'half_day'), 0),
        coalesce(count(*) filter (where d.attendance_status = 'paid_leave'), 0),
        coalesce(count(*) filter (where d.attendance_status = 'unpaid_leave'), 0),
        coalesce(count(*) filter (where d.is_holiday_work = true), 0),
        coalesce(sum(d.payable_day_fraction), 0),
        coalesce(round(sum(least(d.net_work_minutes, coalesce((d.policy_snapshot->>'overtime_threshold_minutes')::integer, 480))) / 60.0, 2), 0),
        coalesce(round(sum(d.approved_overtime_minutes) / 60.0, 2), 0),
        case v_member.wage_basis
          when 'monthly' then round(v_member.base_rate * least(1.0, coalesce(sum(d.payable_day_fraction), 0) / greatest(1, v_calendar_days)), 2)
          when 'daily' then round(v_member.base_rate * coalesce(sum(d.payable_day_fraction), 0), 2)
          when 'hourly' then round(v_member.base_rate * coalesce(sum(least(d.net_work_minutes, coalesce((d.policy_snapshot->>'overtime_threshold_minutes')::integer, 480))) / 60.0, 0), 2)
          else 0
        end,
        round(coalesce(sum(d.approved_overtime_minutes) / 60.0, 0) * coalesce(v_member.overtime_rate, 0), 2),
        case when v_member.wage_basis = 'per_trip' then 'skipped' else 'pending' end
      from public.attendance_daily_summaries d
      where d.tenant_id = p_tenant_id and d.staff_id = v_member.id and d.work_date between v_from and v_to
      on conflict (tenant_id, period_id, staff_id) do update set
        present_days = excluded.present_days,
        half_days = excluded.half_days,
        paid_leave_days = excluded.paid_leave_days,
        unpaid_leave_days = excluded.unpaid_leave_days,
        holiday_work_days = excluded.holiday_work_days,
        payable_days = excluded.payable_days,
        regular_hours = excluded.regular_hours,
        approved_overtime_hours = excluded.approved_overtime_hours,
        computed_base_amount = excluded.computed_base_amount,
        computed_overtime_amount = excluded.computed_overtime_amount;
    end loop;

    return jsonb_build_object(
      'period_id', v_period_id,
      'missing_punches', v_missing_cnt,
      'overtime_pending', v_ot_pending_cnt
    );

  elsif p_action = 'finalize' then
    select * into v_period from public.attendance_periods where tenant_id = p_tenant_id and id = v_period_id for update;
    if not found then raise exception 'Attendance period not found'; end if;
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.close', v_period.location_id);
    if v_period.status in ('finalized', 'transferred') then
      return jsonb_build_object('finalized', true, 'period_id', v_period.id);
    end if;

    select count(*) into v_missing_cnt
    from public.attendance_daily_summaries d
    where d.tenant_id = p_tenant_id and d.work_date between v_period.period_from and v_period.period_to
      and d.attendance_status = 'missing_punch'
      and (v_period.location_id is null or d.location_id = v_period.location_id);

    if v_missing_cnt > 0 and not coalesce((p_data->>'allow_missing_punches')::boolean, false) then
      raise exception 'Resolve % missing punch record(s) before finalizing attendance', v_missing_cnt;
    end if;

    update public.attendance_daily_summaries
    set is_locked = true, period_id = v_period.id, updated_at = now()
    where tenant_id = p_tenant_id
      and work_date between v_period.period_from and v_period.period_to
      and (v_period.location_id is null or location_id = v_period.location_id);

    update public.attendance_periods
    set status = 'finalized', finalized_by = auth.uid(), finalized_at = now(), updated_at = now()
    where id = v_period.id;

    perform private.attendance_audit_v840(p_tenant_id, 'attendance_period', v_period.id, 'period.finalize', to_jsonb(v_period), jsonb_build_object('status', 'finalized'), v_period.location_id);
    return jsonb_build_object('finalized', true, 'period_id', v_period.id);

  elsif p_action = 'transfer_to_payroll' then
    select * into v_period from public.attendance_periods where tenant_id = p_tenant_id and id = v_period_id for update;
    if not found then raise exception 'Attendance period not found'; end if;
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.payroll_sync', v_period.location_id);
    if v_period.status = 'transferred' then
      return jsonb_build_object('transferred', 0, 'period_id', v_period.id, 'already_transferred', true);
    end if;
    if v_period.status <> 'finalized' then
      raise exception 'Finalize the attendance period before transferring to payroll';
    end if;

    v_calendar_days := (v_period.period_to - v_period.period_from) + 1;
    for v_entry in
      select * from public.attendance_period_entries
      where tenant_id = p_tenant_id and period_id = v_period.id and transfer_status = 'pending'
      for update
    loop
      select * into v_member from public.staff_members_v630 where tenant_id = p_tenant_id and id = v_entry.staff_id;
      v_units := case v_member.wage_basis
        when 'monthly' then round(least(1.0, v_entry.payable_days / greatest(1, v_calendar_days)), 4)
        when 'daily' then v_entry.payable_days
        when 'hourly' then v_entry.regular_hours
        else 0
      end;
      v_ot_amt := v_entry.computed_overtime_amount;

      if (v_units * v_member.base_rate + v_ot_amt) > 0 then
        v_earning_id := private.staff_earning_post_v630(
          p_tenant_id,
          v_entry.staff_id,
          v_entry.location_id,
          jsonb_build_object(
            'kind', 'payroll',
            'date', coalesce(nullif(p_data->>'earning_date', '')::date, v_period.period_to),
            'period_from', v_period.period_from,
            'period_to', v_period.period_to,
            'units', v_units,
            'rate', v_member.base_rate,
            'allowances', v_ot_amt,
            'deductions', 0,
            'notes', 'Attendance closing transfer (' || v_period.period_from || ' to ' || v_period.period_to || ')',
            'request_id', 'att-period:' || v_period.id::text || ':' || v_entry.staff_id::text
          )
        );

        update public.attendance_period_entries
        set staff_earning_id = v_earning_id, transfer_status = 'transferred', transferred_at = now()
        where id = v_entry.id;
        v_transferred := v_transferred + 1;
      else
        update public.attendance_period_entries
        set transfer_status = 'skipped', transferred_at = now()
        where id = v_entry.id;
      end if;
    end loop;

    update public.attendance_periods
    set status = 'transferred', transferred_by = auth.uid(), transferred_at = now(), updated_at = now()
    where id = v_period.id;

    perform private.attendance_audit_v840(p_tenant_id, 'attendance_period', v_period.id, 'period.transfer_to_payroll', null, jsonb_build_object('transferred_count', v_transferred), v_period.location_id);
    return jsonb_build_object('transferred', v_transferred, 'period_id', v_period.id);

  elsif p_action = 'reopen' then
    select * into v_period from public.attendance_periods where tenant_id = p_tenant_id and id = v_period_id for update;
    if not found then raise exception 'Attendance period not found'; end if;
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.close', v_period.location_id);
    if v_period.status = 'transferred' then
      raise exception 'Attendance already transferred to payroll; create an audited payroll adjustment rather than silently reopening';
    end if;
    if nullif(trim(coalesce(p_data->>'reason', '')), '') is null then
      raise exception 'A reason is required to reopen a finalized attendance period';
    end if;

    update public.attendance_daily_summaries
    set is_locked = false, updated_at = now()
    where tenant_id = p_tenant_id and period_id = v_period.id;

    update public.attendance_periods
    set status = 'reopened', reopened_by = auth.uid(), reopened_at = now(),
        reopen_reason = trim(p_data->>'reason'), updated_at = now()
    where id = v_period.id;

    perform private.attendance_audit_v840(p_tenant_id, 'attendance_period', v_period.id, 'period.reopen', to_jsonb(v_period), p_data, v_period.location_id);
    return jsonb_build_object('reopened', true, 'period_id', v_period.id);
  else
    raise exception 'Unknown attendance closing action: %', p_action;
  end if;
end;
$$;

insert into public.thq_schema_releases (migration_no, schema_version, release_name, notes)
values (
  725,
  'v8.4.4',
  'attendance_phase10_hardening',
  'Phase 10 validation & hardening: QR credential signing_secret, employment boundary guard, split shift end time, chronological sync batch sorting, and idempotent period closing.'
)
on conflict (migration_no) do update set
  applied_at = now(),
  notes = excluded.notes;

commit;

notify pgrst, 'reload schema';
