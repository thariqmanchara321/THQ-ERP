-- ============================================================================
-- Migration: 20261130101000_attendance_core_rpcs_and_engine.sql
-- Mission: THQ Attendance & Workforce Management Platform — Phase 1 & 2 RPCs
-- Schema release: #722 (v8.4.1)
-- ============================================================================

begin;

-- ----------------------------------------------------------------------------
-- 1. Guard, Audit & Policy/Shift Resolution Helpers
-- ----------------------------------------------------------------------------
create or replace function private.attendance_assert_v840(
  p_tenant_id uuid,
  p_permission text,
  p_location_id uuid default null
)
returns void
language plpgsql
security definer
set search_path = public, private, pg_temp
as $$
begin
  if auth.uid() is null or not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Tenant access required' using errcode = '42501';
  end if;
  if not exists (
    select 1 from public.tenant_modules
    where tenant_id = p_tenant_id and module_key = 'attendance' and enabled = true
  ) then
    raise exception 'Attendance module is not enabled for this business' using errcode = '42501';
  end if;
  if p_permission is not null and not (
    private.erp_user_is_owner(p_tenant_id) or private.erp_has_permission(p_tenant_id, p_permission)
  ) then
    raise exception 'Attendance permission required: %', p_permission using errcode = '42501';
  end if;
  if p_location_id is not null then
    perform private.v4_location_access(
      p_tenant_id,
      p_location_id,
      case when p_permission in ('attendance.view', 'attendance.self_service') then 'view' else 'operate' end
    );
  elsif p_permission <> 'attendance.self_service' and not private.erp_can_view_all_locations(p_tenant_id) then
    raise exception 'Location scope is required for this user' using errcode = '42501';
  end if;
end;
$$;

revoke all on function private.attendance_assert_v840(uuid, text, uuid) from public, anon, authenticated;

create or replace function private.attendance_audit_v840(
  p_tenant_id uuid,
  p_entity_type text,
  p_entity_id uuid,
  p_action text,
  p_before jsonb default null,
  p_after jsonb default null,
  p_location_id uuid default null,
  p_staff_id uuid default null,
  p_device_id uuid default null
)
returns void
language sql
security definer
set search_path = public, private, pg_temp
as $$
  insert into public.attendance_audit_logs (
    tenant_id, location_id, staff_id, device_id, entity_type, entity_id, action, before_data, after_data, actor_id
  ) values (
    p_tenant_id, p_location_id, p_staff_id, p_device_id, p_entity_type, p_entity_id, p_action, p_before, p_after, auth.uid()
  );
$$;

revoke all on function private.attendance_audit_v840(uuid, text, uuid, text, jsonb, jsonb, uuid, uuid, uuid) from public, anon, authenticated;

create or replace function private.attendance_resolve_policy_v840(
  p_tenant_id uuid,
  p_location_id uuid,
  p_work_date date
)
returns public.attendance_policies
language plpgsql
stable
security definer
set search_path = public, private, pg_temp
as $$
declare
  v_pol public.attendance_policies%rowtype;
begin
  select * into v_pol
  from public.attendance_policies p
  where p.tenant_id = p_tenant_id
    and p.active = true
    and p.effective_from <= p_work_date
    and (p.effective_to is null or p.effective_to >= p_work_date)
    and (p.location_id = p_location_id or p.location_id is null)
  order by
    case when p.location_id = p_location_id then 0 else 1 end,
    p.is_default desc,
    p.effective_from desc,
    p.version desc
  limit 1;

  return v_pol;
end;
$$;

revoke all on function private.attendance_resolve_policy_v840(uuid, uuid, date) from public, anon, authenticated;

create or replace function private.attendance_resolve_shift_v840(
  p_tenant_id uuid,
  p_staff_id uuid,
  p_department text,
  p_location_id uuid,
  p_work_date date
)
returns public.attendance_shifts
language plpgsql
stable
security definer
set search_path = public, private, pg_temp
as $$
declare
  v_shift public.attendance_shifts%rowtype;
begin
  select s.* into v_shift
  from public.attendance_shift_assignments a
  join public.attendance_shifts s on s.id = a.shift_id and s.tenant_id = a.tenant_id
  where a.tenant_id = p_tenant_id
    and a.active = true
    and s.active = true
    and a.effective_from <= p_work_date
    and (a.effective_to is null or a.effective_to >= p_work_date)
    and (
      (a.scope_type = 'employee' and a.staff_id = p_staff_id) or
      (a.scope_type = 'department' and p_department is not null and lower(a.department) = lower(p_department)) or
      (a.scope_type = 'location' and a.location_id = p_location_id)
    )
  order by
    case a.scope_type when 'employee' then 1 when 'department' then 2 else 3 end,
    a.priority asc,
    a.effective_from desc
  limit 1;

  return v_shift;
end;
$$;

revoke all on function private.attendance_resolve_shift_v840(uuid, uuid, text, uuid, date) from public, anon, authenticated;

-- Determine shift date for an event (supports overnight shifts crossing midnight)
create or replace function private.attendance_resolve_work_date_v840(
  p_tenant_id uuid,
  p_staff_id uuid,
  p_location_id uuid,
  p_event_ts timestamptz
)
returns date
language plpgsql
stable
security definer
set search_path = public, private, pg_temp
as $$
declare
  v_tz text;
  v_local_ts timestamp;
  v_local_date date;
  v_prev_date date;
  v_dept text;
  v_prev_shift public.attendance_shifts%rowtype;
begin
  select coalesce(nullif(trim(timezone), ''), 'Asia/Kolkata')
    into v_tz
  from public.tenant_settings
  where tenant_id = p_tenant_id;

  v_tz := coalesce(v_tz, 'Asia/Kolkata');
  v_local_ts := p_event_ts at time zone v_tz;
  v_local_date := v_local_ts::date;
  v_prev_date := v_local_date - 1;

  select department into v_dept
  from public.staff_members_v630
  where tenant_id = p_tenant_id and id = p_staff_id;

  v_prev_shift := private.attendance_resolve_shift_v840(p_tenant_id, p_staff_id, v_dept, p_location_id, v_prev_date);
  if v_prev_shift.id is not null and v_prev_shift.crosses_midnight and v_prev_shift.end_time is not null then
    -- Events occurring before end_time + 4h grace on the next calendar day belong to the overnight shift start date
    if v_local_ts::time <= (v_prev_shift.end_time + interval '4 hours')::time then
      return v_prev_date;
    end if;
  end if;

  return v_local_date;
end;
$$;

revoke all on function private.attendance_resolve_work_date_v840(uuid, uuid, uuid, timestamptz) from public, anon, authenticated;

-- ----------------------------------------------------------------------------
-- 2. Deterministic Daily Calculation Engine (Phase 2 Backend)
-- ----------------------------------------------------------------------------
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
  v_summary_id uuid;
  v_iso_dow integer;
  v_rule record;
begin
  select * into v_member from public.staff_members_v630
  where tenant_id = p_tenant_id and id = p_staff_id;
  if not found then
    return null;
  end if;

  select * into v_existing from public.attendance_daily_summaries
  where tenant_id = p_tenant_id and staff_id = p_staff_id and work_date = p_work_date
  for update;

  if found and v_existing.is_locked then
    -- Locked/finalized summaries must never be rewritten without authorized period reopening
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

  -- Check holiday & weekly off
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

  -- Gather non-voided events mapped to this shift work_date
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
        -- Consecutive CHECK_IN without CHECK_OUT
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

  -- Break deduction rules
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

  -- Late & Early calculation (only when shift has fixed start/end and is not flexible)
  if v_shift.id is not null and v_shift.shift_type <> 'flexible' and v_shift.start_time is not null and v_shift.end_time is not null then
    v_shift_start := ((p_work_date::text || ' ' || v_shift.start_time::text)::timestamp at time zone v_tz);
    if v_shift.crosses_midnight then
      v_shift_end := (((p_work_date + 1)::text || ' ' || v_shift.end_time::text)::timestamp at time zone v_tz);
    else
      v_shift_end := ((p_work_date::text || ' ' || v_shift.end_time::text)::timestamp at time zone v_tz);
    end if;

    if v_first_in is not null and v_first_in > (v_shift_start + (v_grace_late || ' minutes')::interval) then
      v_late_min := greatest(0, floor(extract(epoch from (v_first_in - v_shift_start)) / 60.0)::integer);
    end if;
    if v_last_out is not null and v_missing = 'none' and v_last_out < (v_shift_end - (v_grace_early || ' minutes')::interval) then
      v_early_min := greatest(0, floor(extract(epoch from (v_shift_end - v_last_out)) / 60.0)::integer);
    end if;
  end if;

  -- Overtime eligibility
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

  -- Determine approved leave for this date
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

  -- Final Attendance Status & Payable Metrics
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
    v_pay_frac, v_pay_hours, 1, coalesce(v_event_ids, '{}'::uuid[]), now(), now()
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
    source_event_ids = excluded.source_event_ids,
    calculated_at = now(),
    updated_at = now()
  returning id into v_summary_id;

  return v_summary_id;
end;
$$;

revoke all on function private.attendance_recalculate_day_v840(uuid, uuid, date) from public, anon, authenticated;

-- ----------------------------------------------------------------------------
-- 3. Kiosk Activation, Authentication, Directory & Event Sync (service_role)
-- ----------------------------------------------------------------------------
create or replace function public.attendance_kiosk_claim_activation_v840(
  p_business_code text,
  p_activation_hash text,
  p_installation_id text,
  p_secret_hash text,
  p_platform text default 'android',
  p_app_version text default null,
  p_capabilities jsonb default '[]'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = public, private, extensions, pg_temp
as $$
declare
  v_t public.tenants%rowtype;
  v_dev public.attendance_devices%rowtype;
  v_cred public.attendance_device_credentials%rowtype;
  v_loc public.business_locations%rowtype;
  v_pol public.attendance_policies%rowtype;
  v_cap jsonb;
begin
  if nullif(trim(coalesce(p_business_code, '')), '') is null
     or nullif(trim(coalesce(p_activation_hash, '')), '') is null
     or nullif(trim(coalesce(p_installation_id, '')), '') is null
     or nullif(trim(coalesce(p_secret_hash, '')), '') is null then
    raise exception 'Invalid kiosk activation request';
  end if;

  select * into v_t from public.tenants
  where upper(business_code) = upper(trim(p_business_code)) and status = 'active';
  if not found then
    raise exception 'Invalid or inactive business code';
  end if;

  if not exists (
    select 1 from public.tenant_modules
    where tenant_id = v_t.id and module_key = 'attendance' and enabled = true
  ) then
    raise exception 'Attendance module is not enabled for this business';
  end if;

  select c.* into v_cred
  from public.attendance_device_credentials c
  join public.attendance_devices d on d.id = c.device_id and d.tenant_id = c.tenant_id
  where c.tenant_id = v_t.id
    and c.activation_hash = p_activation_hash
    and c.active = true
    and (c.activation_expires_at is null or c.activation_expires_at >= now())
    and d.status in ('pending', 'active', 'suspended')
  order by c.issued_at desc
  limit 1
  for update;

  if not found then
    raise exception 'Invalid or expired kiosk activation code';
  end if;

  select * into v_dev from public.attendance_devices where id = v_cred.device_id for update;
  select * into v_loc from public.business_locations where id = v_dev.location_id;

  -- Revoke previous active credentials on this device
  update public.attendance_device_credentials
  set active = false, revoked_at = now()
  where device_id = v_dev.id and id <> v_cred.id and active = true;

  update public.attendance_device_credentials
  set device_secret_hash = p_secret_hash,
      installation_id = trim(p_installation_id),
      activation_hash = null,
      activation_expires_at = null,
      claimed_at = now()
  where id = v_cred.id;

  update public.attendance_devices
  set status = 'active',
      platform = coalesce(nullif(trim(p_platform), ''), platform),
      app_version = coalesce(nullif(trim(p_app_version), ''), app_version),
      activated_at = coalesce(activated_at, now()),
      last_heartbeat_at = now(),
      revoked_at = null,
      revoked_by = null,
      revocation_reason = null,
      updated_at = now()
  where id = v_dev.id;

  if jsonb_typeof(coalesce(p_capabilities, '[]'::jsonb)) = 'array' then
    for v_cap in select * from jsonb_array_elements(p_capabilities) loop
      if v_cap->>'method' in ('face', 'fingerprint', 'nfc', 'qr')
         and nullif(trim(v_cap->>'adapter_key'), '') is not null then
        insert into public.attendance_device_capabilities (
          tenant_id, device_id, method, adapter_key, manufacturer, model, sdk_version,
          supports_liveness, supports_offline, enabled, metadata
        ) values (
          v_t.id, v_dev.id, v_cap->>'method', trim(v_cap->>'adapter_key'),
          v_cap->>'manufacturer', v_cap->>'model', v_cap->>'sdk_version',
          coalesce((v_cap->>'supports_liveness')::boolean, false),
          coalesce((v_cap->>'supports_offline')::boolean, false),
          coalesce((v_cap->>'enabled')::boolean, true),
          coalesce(v_cap->'metadata', '{}'::jsonb)
        )
        on conflict (tenant_id, device_id, method, adapter_key) do update set
          manufacturer = excluded.manufacturer,
          model = excluded.model,
          sdk_version = excluded.sdk_version,
          supports_liveness = excluded.supports_liveness,
          supports_offline = excluded.supports_offline,
          enabled = excluded.enabled,
          metadata = excluded.metadata,
          updated_at = now();
      end if;
    end loop;
  end if;

  v_pol := private.attendance_resolve_policy_v840(v_t.id, v_dev.location_id, current_date);

  perform private.attendance_audit_v840(
    v_t.id, 'attendance_device', v_dev.id, 'device.activated',
    null, jsonb_build_object('installation_id', p_installation_id, 'app_version', p_app_version),
    v_dev.location_id, null, v_dev.id
  );

  return jsonb_build_object(
    'success', true,
    'tenant_id', v_t.id,
    'tenant_name', v_t.name,
    'business_code', v_t.business_code,
    'device_id', v_dev.id,
    'device_code', v_dev.device_code,
    'device_name', v_dev.device_name,
    'location_id', v_loc.id,
    'location_name', coalesce(v_loc.name, 'Main'),
    'location_code', coalesce(v_loc.location_code, 'MAIN'),
    'config', v_dev.config,
    'policy', to_jsonb(v_pol)
  );
end;
$$;

revoke all on function public.attendance_kiosk_claim_activation_v840(text, text, text, text, text, text, jsonb) from public, anon, authenticated;
grant execute on function public.attendance_kiosk_claim_activation_v840(text, text, text, text, text, text, jsonb) to service_role;

create or replace function public.attendance_kiosk_authenticate_v840(
  p_device_id uuid,
  p_secret_hash text
)
returns jsonb
language plpgsql
security definer
set search_path = public, private, pg_temp
as $$
declare
  v_dev public.attendance_devices%rowtype;
  v_cred public.attendance_device_credentials%rowtype;
  v_t public.tenants%rowtype;
  v_loc public.business_locations%rowtype;
begin
  select * into v_dev from public.attendance_devices where id = p_device_id;
  if not found then
    return jsonb_build_object('valid', false, 'reason', 'device_not_found');
  end if;
  if v_dev.status <> 'active' or v_dev.revoked_at is not null then
    return jsonb_build_object('valid', false, 'reason', 'device_revoked_or_inactive');
  end if;

  select * into v_cred
  from public.attendance_device_credentials
  where device_id = p_device_id and tenant_id = v_dev.tenant_id and active = true
  order by claimed_at desc nulls last, issued_at desc
  limit 1;
  if not found or v_cred.device_secret_hash is distinct from p_secret_hash then
    return jsonb_build_object('valid', false, 'reason', 'invalid_device_secret');
  end if;

  select * into v_t from public.tenants where id = v_dev.tenant_id;
  if not found or v_t.status <> 'active' then
    return jsonb_build_object('valid', false, 'reason', 'tenant_inactive');
  end if;

  if not exists (
    select 1 from public.tenant_modules
    where tenant_id = v_dev.tenant_id and module_key = 'attendance' and enabled = true
  ) then
    return jsonb_build_object('valid', false, 'reason', 'module_disabled');
  end if;

  select * into v_loc from public.business_locations where id = v_dev.location_id;

  return jsonb_build_object(
    'valid', true,
    'tenant_id', v_dev.tenant_id,
    'tenant_name', v_t.name,
    'location_id', v_dev.location_id,
    'location_name', coalesce(v_loc.name, 'Main'),
    'device_id', v_dev.id,
    'device_code', v_dev.device_code,
    'device_name', v_dev.device_name,
    'config', v_dev.config
  );
end;
$$;

revoke all on function public.attendance_kiosk_authenticate_v840(uuid, text) from public, anon, authenticated;
grant execute on function public.attendance_kiosk_authenticate_v840(uuid, text) to service_role;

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
          order by e.event_timestamp desc
          limit 1
        ),
        'last_event_at', (
          select e.event_timestamp
          from public.attendance_events e
          where e.tenant_id = v_tenant and e.staff_id = s.id and e.is_voided = false
          order by e.event_timestamp desc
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

revoke all on function public.attendance_kiosk_directory_v840(uuid, text) from public, anon, authenticated;
grant execute on function public.attendance_kiosk_directory_v840(uuid, text) to service_role;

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
  v_drift integer := 0;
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
  if p_device_now is not null then
    v_drift := round(extract(epoch from (now() - p_device_now)))::integer;
  end if;

  if jsonb_typeof(coalesce(p_events, '[]'::jsonb)) <> 'array' then
    raise exception 'Events payload must be an array';
  end if;

  for v_ev in select * from jsonb_array_elements(p_events) loop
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

      -- Check duplicate before heavy validation (idempotent sync)
      if exists (select 1 from public.attendance_events where tenant_id = v_tenant and event_uuid = v_event_uuid) then
        v_duplicate := v_duplicate + 1;
        v_results := v_results || jsonb_build_object('event_uuid', v_event_uuid, 'status', 'duplicate');
        continue;
      end if;

      -- Server-side employee validation (never blindly trust kiosk)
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

      -- Validate credential if supplied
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
        jsonb_build_object('batch_id', p_sync_batch_id, 'credential_id', v_cred_id)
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
    v_errors
  );

  return jsonb_build_object(
    'success', true,
    'inserted', v_inserted,
    'duplicate', v_duplicate,
    'rejected', v_rejected,
    'clock_drift_seconds', v_drift,
    'results', v_results
  );
end;
$$;

revoke all on function public.attendance_kiosk_ingest_events_v840(uuid, text, text, timestamptz, jsonb) from public, anon, authenticated;
grant execute on function public.attendance_kiosk_ingest_events_v840(uuid, text, text, timestamptz, jsonb) to service_role;

-- ----------------------------------------------------------------------------
-- 4. Device Management RPC (Admin / Owner / HR)
-- ----------------------------------------------------------------------------
create or replace function public.attendance_device_manage_v840(
  p_tenant_id uuid,
  p_action text,
  p_data jsonb default '{}'::jsonb,
  p_location_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, private, extensions, pg_temp
as $$
declare
  v_id uuid := nullif(p_data->>'device_id', '')::uuid;
  v_loc uuid := coalesce(nullif(p_data->>'location_id', '')::uuid, p_location_id);
  v_code text;
  v_dev_code text;
  v_name text;
  v_dev public.attendance_devices%rowtype;
  v_t public.tenants%rowtype;
begin
  if p_action = 'list' then
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.view', p_location_id);
    return jsonb_build_object(
      'devices', coalesce((
        select jsonb_agg(
          to_jsonb(d) || jsonb_build_object(
            'location_name', l.name,
            'location_code', l.location_code,
            'capabilities', coalesce((
              select jsonb_agg(to_jsonb(c) order by c.method)
              from public.attendance_device_capabilities c
              where c.device_id = d.id and c.tenant_id = d.tenant_id
            ), '[]'::jsonb)
          ) order by d.created_at desc
        )
        from public.attendance_devices d
        join public.business_locations l on l.id = d.location_id
        where d.tenant_id = p_tenant_id
          and private.erp_document_scope_allowed(p_tenant_id, d.location_id, p_location_id, 'view')
      ), '[]'::jsonb)
    );
  end if;

  if p_action = 'create' then
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.devices', v_loc);
    if v_loc is null then raise exception 'Branch / location is required for kiosk registration'; end if;
    select * into v_t from public.tenants where id = p_tenant_id;
    v_name := nullif(trim(coalesce(p_data->>'device_name', '')), '');
    if v_name is null then raise exception 'Kiosk name is required'; end if;

    v_id := gen_random_uuid();
    v_dev_code := coalesce(nullif(upper(trim(p_data->>'device_code')), ''), 'KIOSK-' || upper(substr(replace(v_id::text, '-', ''), 1, 6)));
    v_code := upper(substr(encode(extensions.gen_random_bytes(5), 'hex'), 1, 10));

    insert into public.attendance_devices (
      id, tenant_id, location_id, device_code, device_name, platform, status, config
    ) values (
      v_id, p_tenant_id, v_loc, v_dev_code, v_name,
      coalesce(nullif(trim(p_data->>'platform'), ''), 'android'),
      'pending',
      coalesce(p_data->'config', '{}'::jsonb)
    );

    insert into public.attendance_device_credentials (
      tenant_id, device_id, activation_hash, activation_expires_at, active
    ) values (
      p_tenant_id, v_id, encode(extensions.digest(v_code, 'sha256'), 'hex'), now() + interval '14 days', true
    );

    perform private.attendance_audit_v840(p_tenant_id, 'attendance_device', v_id, 'device.create', null, jsonb_build_object('device_code', v_dev_code, 'name', v_name), v_loc, null, v_id);

    return jsonb_build_object(
      'device_id', v_id,
      'device_code', v_dev_code,
      'business_code', v_t.business_code,
      'activation_code', v_code,
      'expires_at', now() + interval '14 days'
    );
  elsif p_action = 'issue_activation' then
    select * into v_dev from public.attendance_devices where tenant_id = p_tenant_id and id = v_id for update;
    if not found then raise exception 'Kiosk device not found'; end if;
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.devices', v_dev.location_id);
    select * into v_t from public.tenants where id = p_tenant_id;
    v_code := upper(substr(encode(extensions.gen_random_bytes(5), 'hex'), 1, 10));

    update public.attendance_device_credentials
    set active = false, revoked_at = now()
    where tenant_id = p_tenant_id and device_id = v_id and active = true;

    insert into public.attendance_device_credentials (
      tenant_id, device_id, activation_hash, activation_expires_at, active
    ) values (
      p_tenant_id, v_id, encode(extensions.digest(v_code, 'sha256'), 'hex'), now() + interval '14 days', true
    );

    update public.attendance_devices set status = 'pending', updated_at = now() where id = v_id;
    perform private.attendance_audit_v840(p_tenant_id, 'attendance_device', v_id, 'device.issue_activation', null, jsonb_build_object('device_code', v_dev.device_code), v_dev.location_id, null, v_id);

    return jsonb_build_object(
      'device_id', v_id,
      'device_code', v_dev.device_code,
      'business_code', v_t.business_code,
      'activation_code', v_code,
      'expires_at', now() + interval '14 days'
    );
  elsif p_action = 'revoke' then
    select * into v_dev from public.attendance_devices where tenant_id = p_tenant_id and id = v_id for update;
    if not found then raise exception 'Kiosk device not found'; end if;
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.devices', v_dev.location_id);
    update public.attendance_devices
    set status = 'revoked', revoked_at = now(), revoked_by = auth.uid(),
        revocation_reason = coalesce(nullif(trim(p_data->>'reason'), ''), 'Revoked by administrator'),
        updated_at = now()
    where id = v_id;
    update public.attendance_device_credentials
    set active = false, revoked_at = now()
    where tenant_id = p_tenant_id and device_id = v_id and active = true;

    perform private.attendance_audit_v840(p_tenant_id, 'attendance_device', v_id, 'device.revoke', to_jsonb(v_dev), jsonb_build_object('status', 'revoked'), v_dev.location_id, null, v_id);
    return jsonb_build_object('revoked', true, 'device_id', v_id);
  elsif p_action = 'update_config' then
    select * into v_dev from public.attendance_devices where tenant_id = p_tenant_id and id = v_id for update;
    if not found then raise exception 'Kiosk device not found'; end if;
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.devices', v_dev.location_id);
    update public.attendance_devices
    set device_name = coalesce(nullif(trim(p_data->>'device_name'), ''), device_name),
        config = coalesce(p_data->'config', config),
        updated_by = auth.uid(),
        updated_at = now()
    where id = v_id;
    perform private.attendance_audit_v840(p_tenant_id, 'attendance_device', v_id, 'device.update_config', to_jsonb(v_dev), p_data, v_dev.location_id, null, v_id);
    return jsonb_build_object('updated', true, 'device_id', v_id);
  else
    raise exception 'Unknown attendance device action: %', p_action;
  end if;
end;
$$;

revoke all on function public.attendance_device_manage_v840(uuid, text, jsonb, uuid) from public, anon;
grant execute on function public.attendance_device_manage_v840(uuid, text, jsonb, uuid) to authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 5. Business Attendance Workspace RPC (Dashboard, Register, Shifts, Policies,
--    Credentials, Corrections, Overtime Approvals, Leave, Holidays, Reports)
-- ----------------------------------------------------------------------------
create or replace function public.attendance_workspace_v840(
  p_tenant_id uuid,
  p_action text,
  p_data jsonb default '{}'::jsonb,
  p_location_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, private, extensions, pg_temp
as $$
declare
  v_from date := coalesce(nullif(p_data->>'from', '')::date, current_date);
  v_to date := coalesce(nullif(p_data->>'to', '')::date, current_date);
  v_staff_id uuid := nullif(p_data->>'staff_id', '')::uuid;
  v_id uuid := nullif(p_data->>'id', '')::uuid;
  v_loc uuid := coalesce(nullif(p_data->>'location_id', '')::uuid, p_location_id);
  v_member public.staff_members_v630%rowtype;
  v_corr public.attendance_correction_requests%rowtype;
  v_leave public.attendance_leave_requests%rowtype;
  v_summary public.attendance_daily_summaries%rowtype;
  v_shift_id uuid;
  v_rule jsonb;
  v_s record;
  v_day date;
  v_count integer := 0;
  v_token text;
begin
  if p_action in ('dashboard', 'register', 'employee_detail', 'shifts_list', 'policies_list', 'credentials_list', 'approvals_list', 'leave_list', 'holidays_list', 'reports') then
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.view', p_location_id);
    if v_to < v_from then raise exception 'End date must be on or after start date'; end if;

    if p_action = 'dashboard' then
      return jsonb_build_object(
        'date', v_from,
        'kpis', jsonb_build_object(
          'expected_employees', (select count(*) from public.staff_members_v630 s where s.tenant_id = p_tenant_id and s.active = true and (s.left_on is null or s.left_on >= v_from) and private.erp_document_scope_allowed(p_tenant_id, s.location_id, p_location_id, 'view')),
          'present', (select count(*) from public.attendance_daily_summaries d where d.tenant_id = p_tenant_id and d.work_date = v_from and d.attendance_status in ('present', 'half_day') and private.erp_document_scope_allowed(p_tenant_id, d.location_id, p_location_id, 'view')),
          'absent', (select count(*) from public.attendance_daily_summaries d where d.tenant_id = p_tenant_id and d.work_date = v_from and d.attendance_status = 'absent' and private.erp_document_scope_allowed(p_tenant_id, d.location_id, p_location_id, 'view')),
          'late', (select count(*) from public.attendance_daily_summaries d where d.tenant_id = p_tenant_id and d.work_date = v_from and d.late_minutes > 0 and private.erp_document_scope_allowed(p_tenant_id, d.location_id, p_location_id, 'view')),
          'on_leave', (select count(*) from public.attendance_daily_summaries d where d.tenant_id = p_tenant_id and d.work_date = v_from and d.attendance_status in ('paid_leave', 'unpaid_leave') and private.erp_document_scope_allowed(p_tenant_id, d.location_id, p_location_id, 'view')),
          'missing_punches', (select count(*) from public.attendance_daily_summaries d where d.tenant_id = p_tenant_id and d.work_date = v_from and d.attendance_status = 'missing_punch' and private.erp_document_scope_allowed(p_tenant_id, d.location_id, p_location_id, 'view')),
          'overtime_pending', (select count(*) from public.attendance_daily_summaries d where d.tenant_id = p_tenant_id and d.work_date between v_from - 30 and v_from and d.overtime_approval_status = 'pending' and private.erp_document_scope_allowed(p_tenant_id, d.location_id, p_location_id, 'view')),
          'currently_working', (
            select count(*) from (
              select distinct on (e.staff_id) e.event_type
              from public.attendance_events e
              where e.tenant_id = p_tenant_id and e.is_voided = false and e.event_timestamp >= (v_from - 1)::timestamptz
                and private.erp_document_scope_allowed(p_tenant_id, e.location_id, p_location_id, 'view')
              order by e.staff_id, e.event_timestamp desc
            ) last_ev where last_ev.event_type in ('CHECK_IN', 'BREAK_END')
          ),
          'on_break', (
            select count(*) from (
              select distinct on (e.staff_id) e.event_type
              from public.attendance_events e
              where e.tenant_id = p_tenant_id and e.is_voided = false and e.event_timestamp >= (v_from - 1)::timestamptz
                and private.erp_document_scope_allowed(p_tenant_id, e.location_id, p_location_id, 'view')
              order by e.staff_id, e.event_timestamp desc
            ) last_ev where last_ev.event_type = 'BREAK_START'
          ),
          'checked_out', (
            select count(*) from (
              select distinct on (e.staff_id) e.event_type
              from public.attendance_events e
              where e.tenant_id = p_tenant_id and e.is_voided = false and e.event_timestamp >= (v_from - 1)::timestamptz
                and private.erp_document_scope_allowed(p_tenant_id, e.location_id, p_location_id, 'view')
              order by e.staff_id, e.event_timestamp desc
            ) last_ev where last_ev.event_type = 'CHECK_OUT'
          ),
          'kiosks_online', (select count(*) from public.attendance_devices dv where dv.tenant_id = p_tenant_id and dv.status = 'active' and dv.last_heartbeat_at >= now() - interval '15 minutes' and private.erp_document_scope_allowed(p_tenant_id, dv.location_id, p_location_id, 'view')),
          'kiosks_total', (select count(*) from public.attendance_devices dv where dv.tenant_id = p_tenant_id and dv.status = 'active' and private.erp_document_scope_allowed(p_tenant_id, dv.location_id, p_location_id, 'view'))
        ),
        'pending_corrections', (select count(*) from public.attendance_correction_requests c where c.tenant_id = p_tenant_id and c.status = 'pending' and private.erp_document_scope_allowed(p_tenant_id, c.location_id, p_location_id, 'view')),
        'pending_leaves', (select count(*) from public.attendance_leave_requests lr where lr.tenant_id = p_tenant_id and lr.status = 'pending' and private.erp_document_scope_allowed(p_tenant_id, lr.location_id, p_location_id, 'view'))
      );
    elsif p_action = 'register' then
      return jsonb_build_object(
        'rows', coalesce((
          select jsonb_agg(
            to_jsonb(d) || jsonb_build_object(
              'staff_name', s.name,
              'staff_code', s.staff_code,
              'department', s.department,
              'designation', s.designation,
              'job_role', s.job_role,
              'location_name', l.name,
              'shift_name', sh.name,
              'correction_status', (
                select c.status from public.attendance_correction_requests c
                where c.tenant_id = d.tenant_id and c.staff_id = d.staff_id and c.work_date = d.work_date
                order by c.created_at desc limit 1
              )
            ) order by d.work_date desc, s.name asc
          )
          from public.attendance_daily_summaries d
          join public.staff_members_v630 s on s.id = d.staff_id and s.tenant_id = d.tenant_id
          left join public.business_locations l on l.id = d.location_id
          left join public.attendance_shifts sh on sh.id = d.shift_id
          where d.tenant_id = p_tenant_id
            and d.work_date between v_from and v_to
            and (v_staff_id is null or d.staff_id = v_staff_id)
            and (nullif(trim(p_data->>'department'), '') is null or lower(s.department) = lower(trim(p_data->>'department')))
            and (nullif(trim(p_data->>'status'), '') is null or d.attendance_status = p_data->>'status')
            and private.erp_document_scope_allowed(p_tenant_id, d.location_id, p_location_id, 'view')
        ), '[]'::jsonb)
      );
    elsif p_action = 'employee_detail' then
      if v_staff_id is null then raise exception 'staff_id is required'; end if;
      select * into v_member from public.staff_members_v630 where tenant_id = p_tenant_id and id = v_staff_id;
      if not found then raise exception 'Employee not found'; end if;
      if v_member.location_id is not null then
        perform private.v4_location_access(p_tenant_id, v_member.location_id, 'view');
      end if;
      return jsonb_build_object(
        'employee', to_jsonb(v_member),
        'summaries', coalesce((
          select jsonb_agg(to_jsonb(d) || jsonb_build_object('shift_name', sh.name) order by d.work_date desc)
          from public.attendance_daily_summaries d
          left join public.attendance_shifts sh on sh.id = d.shift_id
          where d.tenant_id = p_tenant_id and d.staff_id = v_staff_id and d.work_date between v_from and v_to
        ), '[]'::jsonb),
        'events', coalesce((
          select jsonb_agg(to_jsonb(e) || jsonb_build_object('device_name', dv.device_name) order by e.event_timestamp desc)
          from public.attendance_events e
          left join public.attendance_devices dv on dv.id = e.device_id
          where e.tenant_id = p_tenant_id and e.staff_id = v_staff_id
            and e.event_timestamp::date between v_from - 1 and v_to + 1
        ), '[]'::jsonb),
        'credentials', coalesce((
          select jsonb_agg(to_jsonb(c) - 'token_hash' order by c.created_at desc)
          from public.attendance_credentials c
          where c.tenant_id = p_tenant_id and c.staff_id = v_staff_id
        ), '[]'::jsonb),
        'biometrics', coalesce((
          select jsonb_agg(to_jsonb(b) - 'template_ref_hash' order by b.enrolled_at desc)
          from public.attendance_biometric_enrollments b
          where b.tenant_id = p_tenant_id and b.staff_id = v_staff_id
        ), '[]'::jsonb)
      );
    elsif p_action = 'shifts_list' then
      return jsonb_build_object(
        'shifts', coalesce((
          select jsonb_agg(to_jsonb(sh) || jsonb_build_object(
            'break_rules', coalesce((select jsonb_agg(to_jsonb(br)) from public.attendance_break_rules br where br.shift_id = sh.id and br.active = true), '[]'::jsonb)
          ) order by sh.name)
          from public.attendance_shifts sh
          where sh.tenant_id = p_tenant_id
        ), '[]'::jsonb),
        'assignments', coalesce((
          select jsonb_agg(to_jsonb(a) || jsonb_build_object(
            'shift_name', sh.name,
            'staff_name', s.name,
            'location_name', l.name
          ) order by a.effective_from desc, a.priority asc)
          from public.attendance_shift_assignments a
          join public.attendance_shifts sh on sh.id = a.shift_id
          left join public.staff_members_v630 s on s.id = a.staff_id
          left join public.business_locations l on l.id = a.location_id
          where a.tenant_id = p_tenant_id
        ), '[]'::jsonb)
      );
    elsif p_action = 'policies_list' then
      return jsonb_build_object(
        'policies', coalesce((
          select jsonb_agg(to_jsonb(p) || jsonb_build_object('location_name', l.name) order by p.is_default desc, p.effective_from desc)
          from public.attendance_policies p
          left join public.business_locations l on l.id = p.location_id
          where p.tenant_id = p_tenant_id
        ), '[]'::jsonb)
      );
    elsif p_action = 'credentials_list' then
      return jsonb_build_object(
        'staff', coalesce((
          select jsonb_agg(jsonb_build_object(
            'id', s.id, 'staff_code', s.staff_code, 'name', s.name, 'department', s.department,
            'designation', s.designation, 'job_role', s.job_role, 'location_id', s.location_id,
            'active', s.active,
            'credentials', coalesce((select jsonb_agg(to_jsonb(c) - 'token_hash' order by c.created_at desc) from public.attendance_credentials c where c.tenant_id = s.tenant_id and c.staff_id = s.id), '[]'::jsonb),
            'biometrics', coalesce((select jsonb_agg(to_jsonb(b) - 'template_ref_hash' order by b.enrolled_at desc) from public.attendance_biometric_enrollments b where b.tenant_id = s.tenant_id and b.staff_id = s.id), '[]'::jsonb)
          ) order by s.name)
          from public.staff_members_v630 s
          where s.tenant_id = p_tenant_id and s.active = true
            and private.erp_document_scope_allowed(p_tenant_id, s.location_id, p_location_id, 'view')
        ), '[]'::jsonb)
      );
    elsif p_action = 'approvals_list' then
      return jsonb_build_object(
        'corrections', coalesce((
          select jsonb_agg(to_jsonb(c) || jsonb_build_object('staff_name', s.name, 'staff_code', s.staff_code, 'location_name', l.name) order by c.created_at desc)
          from public.attendance_correction_requests c
          join public.staff_members_v630 s on s.id = c.staff_id
          left join public.business_locations l on l.id = c.location_id
          where c.tenant_id = p_tenant_id
            and (nullif(p_data->>'status', '') is null or c.status = p_data->>'status')
            and private.erp_document_scope_allowed(p_tenant_id, c.location_id, p_location_id, 'view')
        ), '[]'::jsonb),
        'overtime_pending', coalesce((
          select jsonb_agg(to_jsonb(d) || jsonb_build_object('staff_name', s.name, 'staff_code', s.staff_code, 'location_name', l.name) order by d.work_date desc)
          from public.attendance_daily_summaries d
          join public.staff_members_v630 s on s.id = d.staff_id
          left join public.business_locations l on l.id = d.location_id
          where d.tenant_id = p_tenant_id
            and d.overtime_approval_status = 'pending'
            and private.erp_document_scope_allowed(p_tenant_id, d.location_id, p_location_id, 'view')
        ), '[]'::jsonb)
      );
    elsif p_action = 'leave_list' then
      return jsonb_build_object(
        'leave_types', coalesce((select jsonb_agg(to_jsonb(t) order by t.name) from public.attendance_leave_types t where t.tenant_id = p_tenant_id), '[]'::jsonb),
        'leave_requests', coalesce((
          select jsonb_agg(to_jsonb(r) || jsonb_build_object('staff_name', s.name, 'staff_code', s.staff_code, 'leave_type_name', lt.name, 'is_paid', lt.is_paid, 'location_name', l.name) order by r.created_at desc)
          from public.attendance_leave_requests r
          join public.staff_members_v630 s on s.id = r.staff_id
          join public.attendance_leave_types lt on lt.id = r.leave_type_id
          left join public.business_locations l on l.id = r.location_id
          where r.tenant_id = p_tenant_id
            and private.erp_document_scope_allowed(p_tenant_id, r.location_id, p_location_id, 'view')
        ), '[]'::jsonb),
        'leave_balances', coalesce((
          select jsonb_agg(to_jsonb(b) || jsonb_build_object('staff_name', s.name, 'leave_type_name', lt.name) order by s.name)
          from public.attendance_leave_balances b
          join public.staff_members_v630 s on s.id = b.staff_id
          join public.attendance_leave_types lt on lt.id = b.leave_type_id
          where b.tenant_id = p_tenant_id
            and b.leave_year = coalesce((p_data->>'year')::integer, extract(year from current_date)::integer)
            and private.erp_document_scope_allowed(p_tenant_id, s.location_id, p_location_id, 'view')
        ), '[]'::jsonb)
      );
    elsif p_action = 'holidays_list' then
      return jsonb_build_object(
        'holidays', coalesce((
          select jsonb_agg(to_jsonb(h) || jsonb_build_object('location_name', l.name) order by h.holiday_date asc)
          from public.attendance_holidays h
          left join public.business_locations l on l.id = h.location_id
          where h.tenant_id = p_tenant_id
        ), '[]'::jsonb)
      );
    elsif p_action = 'reports' then
      return jsonb_build_object(
        'period', jsonb_build_object('from', v_from, 'to', v_to),
        'employee_summary', coalesce((
          select jsonb_agg(x order by x.staff_name)
          from (
            select
              s.id as staff_id,
              s.staff_code,
              s.name as staff_name,
              s.department,
              s.wage_basis,
              count(*) filter (where d.attendance_status = 'present') as present_days,
              count(*) filter (where d.attendance_status = 'half_day') as half_days,
              count(*) filter (where d.attendance_status = 'absent') as absent_days,
              count(*) filter (where d.attendance_status = 'paid_leave') as paid_leave_days,
              count(*) filter (where d.attendance_status = 'unpaid_leave') as unpaid_leave_days,
              count(*) filter (where d.attendance_status = 'missing_punch') as missing_punch_days,
              coalesce(sum(d.late_minutes), 0) as total_late_minutes,
              coalesce(sum(d.break_minutes), 0) as total_break_minutes,
              coalesce(round(sum(d.net_work_minutes) / 60.0, 2), 0) as total_work_hours,
              coalesce(round(sum(d.approved_overtime_minutes) / 60.0, 2), 0) as approved_overtime_hours,
              coalesce(sum(d.payable_day_fraction), 0) as payable_days
            from public.staff_members_v630 s
            left join public.attendance_daily_summaries d
              on d.tenant_id = s.tenant_id and d.staff_id = s.id and d.work_date between v_from and v_to
            where s.tenant_id = p_tenant_id and s.active = true
              and private.erp_document_scope_allowed(p_tenant_id, s.location_id, p_location_id, 'view')
            group by s.id, s.staff_code, s.name, s.department, s.wage_basis
          ) x
        ), '[]'::jsonb),
        'sync_logs', coalesce((
          select jsonb_agg(to_jsonb(sl) || jsonb_build_object('device_name', dv.device_name) order by sl.created_at desc)
          from public.attendance_sync_logs sl
          join public.attendance_devices dv on dv.id = sl.device_id
          where sl.tenant_id = p_tenant_id and sl.created_at::date between v_from and v_to
            and private.erp_document_scope_allowed(p_tenant_id, dv.location_id, p_location_id, 'view')
        ), '[]'::jsonb),
        'audit_logs', coalesce((
          select jsonb_agg(to_jsonb(al) order by al.created_at desc)
          from public.attendance_audit_logs al
          where al.tenant_id = p_tenant_id and al.created_at::date between v_from and v_to
        ), '[]'::jsonb)
      );
    end if;
  end if;

  -- Mutating operations
  if p_action = 'policy_save' then
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.manage', v_loc);
    v_id := coalesce(v_id, gen_random_uuid());
    if coalesce((p_data->>'is_default')::boolean, false) then
      update public.attendance_policies set is_default = false where tenant_id = p_tenant_id and is_default = true and id <> v_id;
    end if;
    insert into public.attendance_policies (
      id, tenant_id, location_id, policy_name, version, kiosk_only_punching, allow_mobile_self_service,
      grace_late_minutes, grace_early_minutes, half_day_threshold_minutes, full_day_threshold_minutes,
      overtime_threshold_minutes, min_overtime_block_minutes, overtime_requires_approval, break_deduction_mode,
      weekly_off_days, allow_kiosk_offline_qr, allow_kiosk_offline_nfc, max_clock_drift_seconds,
      effective_from, is_default, active
    ) values (
      v_id, p_tenant_id, v_loc, trim(p_data->>'policy_name'),
      coalesce((p_data->>'version')::integer, 1),
      coalesce((p_data->>'kiosk_only_punching')::boolean, true),
      coalesce((p_data->>'allow_mobile_self_service')::boolean, true),
      coalesce((p_data->>'grace_late_minutes')::integer, 10),
      coalesce((p_data->>'grace_early_minutes')::integer, 10),
      coalesce((p_data->>'half_day_threshold_minutes')::integer, 240),
      coalesce((p_data->>'full_day_threshold_minutes')::integer, 450),
      coalesce((p_data->>'overtime_threshold_minutes')::integer, 480),
      coalesce((p_data->>'min_overtime_block_minutes')::integer, 15),
      coalesce((p_data->>'overtime_requires_approval')::boolean, true),
      coalesce(nullif(p_data->>'break_deduction_mode', ''), 'actual_unpaid'),
      coalesce(array(select jsonb_array_elements_text(p_data->'weekly_off_days')::integer), array[7]),
      coalesce((p_data->>'allow_kiosk_offline_qr')::boolean, true),
      coalesce((p_data->>'allow_kiosk_offline_nfc')::boolean, true),
      coalesce((p_data->>'max_clock_drift_seconds')::integer, 120),
      coalesce((p_data->>'effective_from')::date, current_date),
      coalesce((p_data->>'is_default')::boolean, false),
      coalesce((p_data->>'active')::boolean, true)
    )
    on conflict (id) do update set
      location_id = excluded.location_id,
      policy_name = excluded.policy_name,
      version = public.attendance_policies.version + 1,
      kiosk_only_punching = excluded.kiosk_only_punching,
      allow_mobile_self_service = excluded.allow_mobile_self_service,
      grace_late_minutes = excluded.grace_late_minutes,
      grace_early_minutes = excluded.grace_early_minutes,
      half_day_threshold_minutes = excluded.half_day_threshold_minutes,
      full_day_threshold_minutes = excluded.full_day_threshold_minutes,
      overtime_threshold_minutes = excluded.overtime_threshold_minutes,
      min_overtime_block_minutes = excluded.min_overtime_block_minutes,
      overtime_requires_approval = excluded.overtime_requires_approval,
      break_deduction_mode = excluded.break_deduction_mode,
      weekly_off_days = excluded.weekly_off_days,
      allow_kiosk_offline_qr = excluded.allow_kiosk_offline_qr,
      allow_kiosk_offline_nfc = excluded.allow_kiosk_offline_nfc,
      max_clock_drift_seconds = excluded.max_clock_drift_seconds,
      effective_from = excluded.effective_from,
      is_default = excluded.is_default,
      active = excluded.active,
      updated_by = auth.uid(),
      updated_at = now();
    perform private.attendance_audit_v840(p_tenant_id, 'attendance_policy', v_id, 'policy.save', null, p_data, v_loc);
    return jsonb_build_object('id', v_id, 'saved', true);

  elsif p_action = 'shift_save' then
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.manage', v_loc);
    v_shift_id := coalesce(v_id, gen_random_uuid());
    insert into public.attendance_shifts (
      id, tenant_id, location_id, shift_code, name, shift_type, start_time, end_time,
      crosses_midnight, min_working_minutes, half_day_minutes, full_day_minutes,
      grace_late_minutes, grace_early_minutes, overtime_after_minutes, weekly_days, active
    ) values (
      v_shift_id, p_tenant_id, v_loc, upper(trim(p_data->>'shift_code')), trim(p_data->>'name'),
      coalesce(nullif(p_data->>'shift_type', ''), 'general'),
      nullif(p_data->>'start_time', '')::time,
      nullif(p_data->>'end_time', '')::time,
      coalesce((p_data->>'crosses_midnight')::boolean, false),
      coalesce((p_data->>'min_working_minutes')::integer, 480),
      coalesce((p_data->>'half_day_minutes')::integer, 240),
      coalesce((p_data->>'full_day_minutes')::integer, 450),
      coalesce((p_data->>'grace_late_minutes')::integer, 10),
      coalesce((p_data->>'grace_early_minutes')::integer, 10),
      coalesce((p_data->>'overtime_after_minutes')::integer, 480),
      coalesce(array(select jsonb_array_elements_text(p_data->'weekly_days')::integer), array[1,2,3,4,5,6]),
      coalesce((p_data->>'active')::boolean, true)
    )
    on conflict (id) do update set
      shift_code = excluded.shift_code,
      name = excluded.name,
      shift_type = excluded.shift_type,
      start_time = excluded.start_time,
      end_time = excluded.end_time,
      crosses_midnight = excluded.crosses_midnight,
      min_working_minutes = excluded.min_working_minutes,
      half_day_minutes = excluded.half_day_minutes,
      full_day_minutes = excluded.full_day_minutes,
      grace_late_minutes = excluded.grace_late_minutes,
      grace_early_minutes = excluded.grace_early_minutes,
      overtime_after_minutes = excluded.overtime_after_minutes,
      weekly_days = excluded.weekly_days,
      version = public.attendance_shifts.version + 1,
      active = excluded.active,
      updated_by = auth.uid(),
      updated_at = now();

    if jsonb_typeof(p_data->'break_rules') = 'array' then
      update public.attendance_break_rules set active = false where tenant_id = p_tenant_id and shift_id = v_shift_id;
      for v_rule in select * from jsonb_array_elements(p_data->'break_rules') loop
        insert into public.attendance_break_rules (
          tenant_id, shift_id, break_name, is_paid, max_duration_minutes, fixed_deduct_minutes, auto_deduct, active
        ) values (
          p_tenant_id, v_shift_id, coalesce(nullif(trim(v_rule->>'break_name'), ''), 'Break'),
          coalesce((v_rule->>'is_paid')::boolean, false),
          coalesce((v_rule->>'max_duration_minutes')::integer, 60),
          coalesce((v_rule->>'fixed_deduct_minutes')::integer, 0),
          coalesce((v_rule->>'auto_deduct')::boolean, false),
          true
        );
      end loop;
    end if;

    perform private.attendance_audit_v840(p_tenant_id, 'attendance_shift', v_shift_id, 'shift.save', null, p_data, v_loc);
    return jsonb_build_object('id', v_shift_id, 'saved', true);

  elsif p_action = 'shift_assign' then
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.manage', v_loc);
    v_shift_id := (p_data->>'shift_id')::uuid;
    if coalesce(p_data->>'scope_type', 'employee') = 'employee' and jsonb_typeof(p_data->'staff_ids') = 'array' then
      for v_s in select value::uuid as sid from jsonb_array_elements_text(p_data->'staff_ids') loop
        insert into public.attendance_shift_assignments (
          tenant_id, shift_id, scope_type, staff_id, effective_from, effective_to, priority
        ) values (
          p_tenant_id, v_shift_id, 'employee', v_s.sid,
          coalesce((p_data->>'effective_from')::date, current_date),
          nullif(p_data->>'effective_to', '')::date,
          coalesce((p_data->>'priority')::integer, 10)
        );
        v_count := v_count + 1;
      end loop;
    else
      insert into public.attendance_shift_assignments (
        tenant_id, shift_id, scope_type, staff_id, department, location_id, effective_from, effective_to, priority
      ) values (
        p_tenant_id, v_shift_id, p_data->>'scope_type',
        nullif(p_data->>'staff_id', '')::uuid,
        nullif(trim(p_data->>'department'), ''),
        v_loc,
        coalesce((p_data->>'effective_from')::date, current_date),
        nullif(p_data->>'effective_to', '')::date,
        coalesce((p_data->>'priority')::integer, 50)
      );
      v_count := 1;
    end if;
    perform private.attendance_audit_v840(p_tenant_id, 'attendance_shift_assignment', v_shift_id, 'shift.assign', null, p_data, v_loc);
    return jsonb_build_object('assigned', v_count);

  elsif p_action = 'credential_issue' then
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.manage', v_loc);
    if v_staff_id is null then raise exception 'staff_id is required'; end if;
    v_token := coalesce(nullif(trim(p_data->>'raw_token'), ''), 'THQATT-' || upper(substr(encode(extensions.gen_random_bytes(12), 'hex'), 1, 20)));
    v_id := gen_random_uuid();

    -- Optionally revoke previous active credential of same type
    if coalesce((p_data->>'replace_existing')::boolean, true) then
      update public.attendance_credentials
      set status = 'replaced', replaced_by_id = v_id, revoked_at = now(), updated_at = now()
      where tenant_id = p_tenant_id and staff_id = v_staff_id and credential_type = p_data->>'credential_type' and status = 'active';
    end if;

    insert into public.attendance_credentials (
      id, tenant_id, staff_id, credential_type, credential_identifier, token_hash,
      offline_allowed, status, expires_at
    ) values (
      v_id, p_tenant_id, v_staff_id, p_data->>'credential_type',
      coalesce(nullif(trim(p_data->>'credential_identifier'), ''), upper(left(v_id::text, 8))),
      encode(extensions.digest(v_token, 'sha256'), 'hex'),
      coalesce((p_data->>'offline_allowed')::boolean, true),
      'active',
      nullif(p_data->>'expires_at', '')::timestamptz
    );
    perform private.attendance_audit_v840(p_tenant_id, 'attendance_credential', v_id, 'credential.issue', null, jsonb_build_object('credential_type', p_data->>'credential_type'), v_loc, v_staff_id);
    return jsonb_build_object('credential_id', v_id, 'raw_token', v_token);

  elsif p_action = 'credential_revoke' then
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.manage', v_loc);
    update public.attendance_credentials
    set status = 'revoked', revoked_at = now(), revoked_by = auth.uid(),
        revocation_reason = coalesce(nullif(trim(p_data->>'reason'), ''), 'Revoked by manager'),
        updated_at = now()
    where tenant_id = p_tenant_id and id = v_id;
    perform private.attendance_audit_v840(p_tenant_id, 'attendance_credential', v_id, 'credential.revoke', null, p_data, v_loc, v_staff_id);
    return jsonb_build_object('revoked', true);

  elsif p_action = 'biometric_enroll' then
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.manage', v_loc);
    if v_staff_id is null then raise exception 'staff_id is required'; end if;
    if coalesce((p_data->>'consent_given')::boolean, false) is not true then
      raise exception 'Explicit employee biometric enrollment consent is required';
    end if;
    v_id := gen_random_uuid();
    update public.attendance_biometric_enrollments
    set status = 'revoked', revoked_at = now(), revoked_by = auth.uid(), revocation_reason = 'Superseded by re-enrollment'
    where tenant_id = p_tenant_id and staff_id = v_staff_id and modality = p_data->>'modality' and status = 'active';

    insert into public.attendance_biometric_enrollments (
      id, tenant_id, staff_id, modality, adapter_key, template_ref_hash,
      protected_template_metadata, quality_score, liveness_verified, consent_given, consent_captured_at, status
    ) values (
      v_id, p_tenant_id, v_staff_id, p_data->>'modality', p_data->>'adapter_key',
      encode(extensions.digest(coalesce(p_data->>'template_reference', v_id::text), 'sha256'), 'hex'),
      coalesce(p_data->'protected_template_metadata', '{}'::jsonb),
      nullif(p_data->>'quality_score', '')::numeric,
      coalesce((p_data->>'liveness_verified')::boolean, false),
      true, now(), 'active'
    );
    perform private.attendance_audit_v840(p_tenant_id, 'attendance_biometric', v_id, 'biometric.enroll', null, jsonb_build_object('modality', p_data->>'modality', 'adapter_key', p_data->>'adapter_key'), v_loc, v_staff_id);
    return jsonb_build_object('enrollment_id', v_id, 'enrolled', true);

  elsif p_action = 'biometric_revoke' then
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.manage', v_loc);
    update public.attendance_biometric_enrollments
    set status = 'revoked', revoked_at = now(), revoked_by = auth.uid(),
        revocation_reason = coalesce(nullif(trim(p_data->>'reason'), ''), 'Revoked by manager')
    where tenant_id = p_tenant_id and id = v_id;
    perform private.attendance_audit_v840(p_tenant_id, 'attendance_biometric', v_id, 'biometric.revoke', null, p_data, v_loc, v_staff_id);
    return jsonb_build_object('revoked', true);

  elsif p_action = 'correction_submit' then
    if v_staff_id is null then raise exception 'staff_id is required'; end if;
    select * into v_member from public.staff_members_v630 where tenant_id = p_tenant_id and id = v_staff_id;
    if not found then raise exception 'Staff member not found'; end if;
    v_loc := coalesce(v_loc, v_member.location_id, (select id from public.business_locations where tenant_id = p_tenant_id and active = true order by sort_order, created_at limit 1));
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.view', v_loc);
    perform private.v4_location_access(p_tenant_id, v_loc, 'operate');

    insert into public.attendance_correction_requests (
      tenant_id, staff_id, location_id, work_date, request_kind, original_event_id,
      requested_check_in, requested_check_out, requested_overtime_minutes, requested_status, reason
    ) values (
      p_tenant_id, v_staff_id, v_loc, (p_data->>'work_date')::date, p_data->>'request_kind',
      nullif(p_data->>'original_event_id', '')::uuid,
      nullif(p_data->>'requested_check_in', '')::timestamptz,
      nullif(p_data->>'requested_check_out', '')::timestamptz,
      nullif(p_data->>'requested_overtime_minutes', '')::integer,
      nullif(p_data->>'requested_status', ''),
      trim(p_data->>'reason')
    )
    returning id into v_id;
    perform private.attendance_audit_v840(p_tenant_id, 'attendance_correction', v_id, 'correction.submit', null, p_data, v_loc, v_staff_id);
    return jsonb_build_object('id', v_id, 'submitted', true);

  elsif p_action = 'correction_decide' then
    select * into v_corr from public.attendance_correction_requests
    where tenant_id = p_tenant_id and id = v_id for update;
    if not found then raise exception 'Correction request not found'; end if;
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.approve', v_corr.location_id);
    if v_corr.status <> 'pending' then raise exception 'Correction request already decided'; end if;

    if coalesce((p_data->>'approve')::boolean, false) then
      if exists (
        select 1 from public.attendance_daily_summaries s
        where s.tenant_id = p_tenant_id and s.staff_id = v_corr.staff_id and s.work_date = v_corr.work_date and s.is_locked = true
      ) then
        raise exception 'Attendance date is finalized and locked; reopen the period first';
      end if;

      update public.attendance_correction_requests
      set status = 'approved', approved_by = auth.uid(), approved_at = now(),
          decision_note = p_data->>'decision_note', updated_at = now()
      where id = v_corr.id;

      if v_corr.original_event_id is not null then
        update public.attendance_events
        set is_voided = true, voided_by_correction_id = v_corr.id
        where tenant_id = p_tenant_id and id = v_corr.original_event_id;
      end if;

      if v_corr.requested_check_in is not null then
        insert into public.attendance_events (
          tenant_id, location_id, staff_id, event_uuid, event_type, registration_method,
          event_timestamp, verification_result, audit_metadata
        ) values (
          p_tenant_id, v_corr.location_id, v_corr.staff_id, gen_random_uuid(), 'CHECK_IN',
          'manual_correction', v_corr.requested_check_in, 'manager_approved',
          jsonb_build_object('correction_id', v_corr.id, 'approved_by', auth.uid())
        );
      end if;

      if v_corr.requested_check_out is not null then
        insert into public.attendance_events (
          tenant_id, location_id, staff_id, event_uuid, event_type, registration_method,
          event_timestamp, verification_result, audit_metadata
        ) values (
          p_tenant_id, v_corr.location_id, v_corr.staff_id, gen_random_uuid(), 'CHECK_OUT',
          'manual_correction', v_corr.requested_check_out, 'manager_approved',
          jsonb_build_object('correction_id', v_corr.id, 'approved_by', auth.uid())
        );
      end if;

      perform private.attendance_recalculate_day_v840(p_tenant_id, v_corr.staff_id, v_corr.work_date);

      if v_corr.request_kind = 'overtime_approval' and v_corr.requested_overtime_minutes is not null then
        update public.attendance_daily_summaries
        set approved_overtime_minutes = greatest(0, least(eligible_overtime_minutes, v_corr.requested_overtime_minutes)),
            overtime_approval_status = 'approved',
            updated_at = now()
        where tenant_id = p_tenant_id and staff_id = v_corr.staff_id and work_date = v_corr.work_date;
      end if;
    else
      update public.attendance_correction_requests
      set status = 'rejected', approved_by = auth.uid(), approved_at = now(),
          decision_note = p_data->>'decision_note', updated_at = now()
      where id = v_corr.id;
    end if;

    perform private.attendance_audit_v840(p_tenant_id, 'attendance_correction', v_corr.id, 'correction.decide', to_jsonb(v_corr), p_data, v_corr.location_id, v_corr.staff_id);
    return jsonb_build_object('decided', true);

  elsif p_action = 'overtime_decide' then
    select * into v_summary from public.attendance_daily_summaries
    where tenant_id = p_tenant_id and id = v_id for update;
    if not found then raise exception 'Attendance summary not found'; end if;
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.approve', v_summary.location_id);
    if v_summary.is_locked then raise exception 'Attendance period is finalized and locked'; end if;

    if coalesce((p_data->>'approve')::boolean, false) then
      update public.attendance_daily_summaries
      set approved_overtime_minutes = greatest(0, least(eligible_overtime_minutes, coalesce((p_data->>'approved_minutes')::integer, eligible_overtime_minutes))),
          overtime_approval_status = 'approved',
          updated_at = now()
      where id = v_summary.id;
    else
      update public.attendance_daily_summaries
      set approved_overtime_minutes = 0, overtime_approval_status = 'rejected', updated_at = now()
      where id = v_summary.id;
    end if;

    perform private.attendance_recalculate_day_v840(p_tenant_id, v_summary.staff_id, v_summary.work_date);
    perform private.attendance_audit_v840(p_tenant_id, 'attendance_daily_summary', v_summary.id, 'overtime.decide', to_jsonb(v_summary), p_data, v_summary.location_id, v_summary.staff_id);
    return jsonb_build_object('decided', true);

  elsif p_action = 'leave_type_save' then
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.manage', p_location_id);
    v_id := coalesce(v_id, gen_random_uuid());
    insert into public.attendance_leave_types (
      id, tenant_id, code, name, is_paid, annual_allowance, requires_approval, active
    ) values (
      v_id, p_tenant_id, upper(trim(p_data->>'code')), trim(p_data->>'name'),
      coalesce((p_data->>'is_paid')::boolean, true),
      coalesce((p_data->>'annual_allowance')::numeric, 12),
      coalesce((p_data->>'requires_approval')::boolean, true),
      coalesce((p_data->>'active')::boolean, true)
    )
    on conflict (id) do update set
      name = excluded.name,
      is_paid = excluded.is_paid,
      annual_allowance = excluded.annual_allowance,
      requires_approval = excluded.requires_approval,
      active = excluded.active;
    return jsonb_build_object('id', v_id, 'saved', true);

  elsif p_action = 'leave_decide' then
    select * into v_leave from public.attendance_leave_requests
    where tenant_id = p_tenant_id and id = v_id for update;
    if not found then raise exception 'Leave request not found'; end if;
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.leave', v_leave.location_id);
    if v_leave.status <> 'pending' then raise exception 'Leave request already decided'; end if;

    if coalesce((p_data->>'approve')::boolean, false) then
      update public.attendance_leave_requests
      set status = 'approved', decided_by = auth.uid(), decided_at = now(),
          decision_note = p_data->>'decision_note', updated_at = now()
      where id = v_leave.id;

      insert into public.attendance_leave_balances (
        tenant_id, staff_id, leave_type_id, leave_year, allocated_days, used_days, pending_days
      ) values (
        p_tenant_id, v_leave.staff_id, v_leave.leave_type_id, extract(year from v_leave.from_date)::integer,
        (select annual_allowance from public.attendance_leave_types where id = v_leave.leave_type_id),
        v_leave.total_days, 0
      )
      on conflict (tenant_id, staff_id, leave_type_id, leave_year) do update set
        used_days = public.attendance_leave_balances.used_days + v_leave.total_days,
        pending_days = greatest(0, public.attendance_leave_balances.pending_days - v_leave.total_days),
        updated_at = now();

      v_day := v_leave.from_date;
      while v_day <= v_leave.to_date loop
        perform private.attendance_recalculate_day_v840(p_tenant_id, v_leave.staff_id, v_day);
        v_day := v_day + 1;
      end loop;
    else
      update public.attendance_leave_requests
      set status = 'rejected', decided_by = auth.uid(), decided_at = now(),
          decision_note = p_data->>'decision_note', updated_at = now()
      where id = v_leave.id;
      update public.attendance_leave_balances
      set pending_days = greatest(0, pending_days - v_leave.total_days), updated_at = now()
      where tenant_id = p_tenant_id and staff_id = v_leave.staff_id
        and leave_type_id = v_leave.leave_type_id
        and leave_year = extract(year from v_leave.from_date)::integer;
    end if;
    perform private.attendance_audit_v840(p_tenant_id, 'attendance_leave', v_leave.id, 'leave.decide', to_jsonb(v_leave), p_data, v_leave.location_id, v_leave.staff_id);
    return jsonb_build_object('decided', true);

  elsif p_action = 'holiday_save' then
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.manage', v_loc);
    v_id := coalesce(v_id, gen_random_uuid());
    insert into public.attendance_holidays (
      id, tenant_id, location_id, holiday_date, name, holiday_type, is_paid, active
    ) values (
      v_id, p_tenant_id, v_loc, (p_data->>'holiday_date')::date, trim(p_data->>'name'),
      coalesce(nullif(p_data->>'holiday_type', ''), 'public'),
      coalesce((p_data->>'is_paid')::boolean, true),
      coalesce((p_data->>'active')::boolean, true)
    )
    on conflict (id) do update set
      holiday_date = excluded.holiday_date,
      name = excluded.name,
      holiday_type = excluded.holiday_type,
      is_paid = excluded.is_paid,
      active = excluded.active;
    perform private.attendance_audit_v840(p_tenant_id, 'attendance_holiday', v_id, 'holiday.save', null, p_data, v_loc);
    return jsonb_build_object('id', v_id, 'saved', true);

  elsif p_action = 'recalculate_range' then
    perform private.attendance_assert_v840(p_tenant_id, 'attendance.manage', p_location_id);
    for v_s in
      select id from public.staff_members_v630
      where tenant_id = p_tenant_id and active = true
        and (v_staff_id is null or id = v_staff_id)
        and private.erp_document_scope_allowed(p_tenant_id, location_id, p_location_id, 'operate')
    loop
      v_day := v_from;
      while v_day <= v_to loop
        perform private.attendance_recalculate_day_v840(p_tenant_id, v_s.id, v_day);
        v_day := v_day + 1;
        v_count := v_count + 1;
      end loop;
    end loop;
    return jsonb_build_object('recalculated', v_count);
  else
    raise exception 'Unknown attendance workspace action: %', p_action;
  end if;
end;
$$;

revoke all on function public.attendance_workspace_v840(uuid, text, jsonb, uuid) from public, anon;
grant execute on function public.attendance_workspace_v840(uuid, text, jsonb, uuid) to authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 6. Employee Mobile Self-Service RPC (Strict Own-Identity Enforcement)
-- ----------------------------------------------------------------------------
create or replace function public.attendance_self_service_v840(
  p_tenant_id uuid,
  p_action text,
  p_data jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = public, private, pg_temp
as $$
declare
  v_member public.staff_members_v630%rowtype;
  v_from date := coalesce(nullif(p_data->>'from', '')::date, date_trunc('month', current_date)::date);
  v_to date := coalesce(nullif(p_data->>'to', '')::date, current_date);
  v_id uuid;
  v_lt_id uuid;
  v_days numeric;
begin
  perform private.attendance_assert_v840(p_tenant_id, 'attendance.self_service', null);

  select * into v_member
  from public.staff_members_v630
  where tenant_id = p_tenant_id and user_id = auth.uid() and active = true
  limit 1;

  if not found then
    raise exception 'Your user login is not linked to an active employee profile in this business' using errcode = '42501';
  end if;

  -- Strictly disallow direct mobile check-in/check-out under kiosk-only location policy
  if p_action in ('check_in', 'check_out', 'punch', 'attendance') then
    raise exception 'Attendance registration is only permitted on authorized branch kiosks' using errcode = '42501';
  end if;

  if p_action = 'overview' then
    return jsonb_build_object(
      'employee', jsonb_build_object(
        'id', v_member.id,
        'staff_code', v_member.staff_code,
        'name', v_member.name,
        'department', v_member.department,
        'designation', v_member.designation,
        'job_role', v_member.job_role,
        'location_id', v_member.location_id
      ),
      'current_shift', to_jsonb(private.attendance_resolve_shift_v840(p_tenant_id, v_member.id, v_member.department, v_member.location_id, current_date)),
      'summaries', coalesce((
        select jsonb_agg(to_jsonb(d) || jsonb_build_object('shift_name', sh.name) order by d.work_date desc)
        from public.attendance_daily_summaries d
        left join public.attendance_shifts sh on sh.id = d.shift_id
        where d.tenant_id = p_tenant_id and d.staff_id = v_member.id and d.work_date between v_from and v_to
      ), '[]'::jsonb),
      'leave_types', coalesce((select jsonb_agg(to_jsonb(lt) order by lt.name) from public.attendance_leave_types lt where lt.tenant_id = p_tenant_id and lt.active = true), '[]'::jsonb),
      'leave_balances', coalesce((
        select jsonb_agg(to_jsonb(b) || jsonb_build_object('leave_type_name', lt.name, 'is_paid', lt.is_paid))
        from public.attendance_leave_balances b
        join public.attendance_leave_types lt on lt.id = b.leave_type_id
        where b.tenant_id = p_tenant_id and b.staff_id = v_member.id and b.leave_year = extract(year from current_date)::integer
      ), '[]'::jsonb),
      'leave_requests', coalesce((
        select jsonb_agg(to_jsonb(r) || jsonb_build_object('leave_type_name', lt.name) order by r.created_at desc)
        from public.attendance_leave_requests r
        join public.attendance_leave_types lt on lt.id = r.leave_type_id
        where r.tenant_id = p_tenant_id and r.staff_id = v_member.id
      ), '[]'::jsonb),
      'correction_requests', coalesce((
        select jsonb_agg(to_jsonb(c) order by c.created_at desc)
        from public.attendance_correction_requests c
        where c.tenant_id = p_tenant_id and c.staff_id = v_member.id
      ), '[]'::jsonb)
    );
  elsif p_action = 'leave_request' then
    v_lt_id := (p_data->>'leave_type_id')::uuid;
    v_days := coalesce((p_data->>'total_days')::numeric, ((p_data->>'to_date')::date - (p_data->>'from_date')::date) + 1);
    if coalesce((p_data->>'is_half_day')::boolean, false) then v_days := 0.5; end if;

    insert into public.attendance_leave_requests (
      tenant_id, staff_id, location_id, leave_type_id, from_date, to_date, is_half_day, total_days, reason
    ) values (
      p_tenant_id, v_member.id,
      coalesce(v_member.location_id, (select id from public.business_locations where tenant_id = p_tenant_id and active = true order by sort_order, created_at limit 1)),
      v_lt_id,
      (p_data->>'from_date')::date, (p_data->>'to_date')::date,
      coalesce((p_data->>'is_half_day')::boolean, false), v_days, trim(p_data->>'reason')
    )
    returning id into v_id;

    insert into public.attendance_leave_balances (
      tenant_id, staff_id, leave_type_id, leave_year, allocated_days, used_days, pending_days
    ) values (
      p_tenant_id, v_member.id, v_lt_id, extract(year from (p_data->>'from_date')::date)::integer,
      (select annual_allowance from public.attendance_leave_types where id = v_lt_id),
      0, v_days
    )
    on conflict (tenant_id, staff_id, leave_type_id, leave_year) do update set
      pending_days = public.attendance_leave_balances.pending_days + v_days,
      updated_at = now();

    perform private.attendance_audit_v840(p_tenant_id, 'attendance_leave', v_id, 'self_service.leave_request', null, p_data, v_member.location_id, v_member.id);
    return jsonb_build_object('id', v_id, 'submitted', true);
  elsif p_action = 'correction_request' then
    insert into public.attendance_correction_requests (
      tenant_id, staff_id, location_id, work_date, request_kind, requested_check_in, requested_check_out, reason
    ) values (
      p_tenant_id, v_member.id, v_member.location_id, (p_data->>'work_date')::date,
      p_data->>'request_kind',
      nullif(p_data->>'requested_check_in', '')::timestamptz,
      nullif(p_data->>'requested_check_out', '')::timestamptz,
      trim(p_data->>'reason')
    )
    returning id into v_id;

    perform private.attendance_audit_v840(p_tenant_id, 'attendance_correction', v_id, 'self_service.correction_request', null, p_data, v_member.location_id, v_member.id);
    return jsonb_build_object('id', v_id, 'submitted', true);
  else
    raise exception 'Unknown self-service action: %', p_action;
  end if;
end;
$$;

revoke all on function public.attendance_self_service_v840(uuid, text, jsonb) from public, anon;
grant execute on function public.attendance_self_service_v840(uuid, text, jsonb) to authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 7. Attendance Period Closing & Idempotent Payroll Integration (Phase 7)
-- ----------------------------------------------------------------------------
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
  v_base_amt numeric;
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
          ) order by p.period_from desc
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

    -- Recalculate summaries before review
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

revoke all on function public.attendance_period_close_v840(uuid, text, jsonb, uuid) from public, anon;
grant execute on function public.attendance_period_close_v840(uuid, text, jsonb, uuid) to authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 8. Register Schema Release #722 (v8.4.1)
-- ----------------------------------------------------------------------------
insert into public.thq_schema_releases (migration_no, schema_version, release_name, notes)
values (
  722,
  'v8.4.1',
  'attendance_core_rpcs_and_engine',
  'Phase 1 & 2 RPCs: deterministic attendance calculation engine, kiosk activation/sync, manager workspace, employee self-service, and idempotent payroll closing.'
)
on conflict (migration_no) do update set
  applied_at = now(),
  notes = excluded.notes;

commit;

notify pgrst, 'reload schema';
