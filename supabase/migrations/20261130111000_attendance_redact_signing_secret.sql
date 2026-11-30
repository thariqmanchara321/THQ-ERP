-- Phase 10 Follow-up: Redact signing_secret from manager workspace credential listings
-- Keep QR HMAC signing secrets scoped strictly to authenticated kiosk devices.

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
          select jsonb_agg(to_jsonb(c) - 'token_hash' - 'signing_secret' order by c.created_at desc)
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
            'credentials', coalesce((select jsonb_agg(to_jsonb(c) - 'token_hash' - 'signing_secret' order by c.created_at desc) from public.attendance_credentials c where c.tenant_id = s.tenant_id and c.staff_id = s.id), '[]'::jsonb),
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

insert into public.thq_schema_releases (migration_no, schema_version, release_name, notes)
values (
  726,
  'v8.4.5',
  'attendance_redact_signing_secret',
  'Redact signing_secret from manager attendance workspace RPC outputs.'
)
on conflict (migration_no) do update set
  applied_at = now(),
  notes = excluded.notes;

notify pgrst, 'reload schema';

