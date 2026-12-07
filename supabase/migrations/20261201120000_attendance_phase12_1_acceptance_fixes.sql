-- ============================================================================
-- Migration: 20261201120000_attendance_phase12_1_acceptance_fixes.sql
-- Mission: Phase 12.1 Functional Acceptance, Security & Reconciliation Fixes
-- Schema release: #728 (v8.5.1)
-- ============================================================================

begin;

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
  v_work_date date := nullif(p_data->>'work_date', '')::date;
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
  v_check_in timestamptz := nullif(p_data->>'check_in_at', '')::timestamptz;
  v_check_out timestamptz := nullif(p_data->>'check_out_at', '')::timestamptz;
  v_reason text := nullif(trim(coalesce(p_data->>'reason', '')), '');
  v_reg_method text;
  v_replace boolean := coalesce((p_data->>'replace_existing')::boolean, false);
  v_allow_conflict boolean := coalesce((p_data->>'allow_conflict')::boolean, false);
  v_sess jsonb;
  v_sess_in timestamptz;
  v_sess_out timestamptz;
  v_prev_sess_end timestamptz;
  v_has_sessions boolean := false;
  v_span_start timestamptz;
  v_span_end timestamptz;
  v_brk jsonb;
  v_b_start timestamptz;
  v_b_end timestamptz;
  v_prev_b_end timestamptz;
  v_corr_id uuid;
  v_before jsonb;
  v_has_active boolean := false;
  v_bulk_results jsonb := '[]'::jsonb;
  v_bulk_ok integer := 0;
  v_bulk_fail integer := 0;
  v_entry_item jsonb;
  v_item_res jsonb;
  v_sub_action text := lower(coalesce(p_data->>'sub_action', 'add'));
  v_override_status text := nullif(trim(coalesce(p_data->>'override_status', '')), '');
  v_clear_override boolean := coalesce((p_data->>'clear_override')::boolean, false);
  v_ovr_days numeric;
  v_ovr_hours numeric;
  v_ovr_ot integer;
  v_lt_id uuid;
  v_leave_days numeric;
  v_limit integer := least(500, greatest(1, coalesce((p_data->>'limit')::integer, 100)));
  v_offset integer := greatest(0, coalesce((p_data->>'offset')::integer, 0));
  v_ex_brk record;
begin
  -- Read actions
  if p_action in (
    'dashboard', 'register', 'employee_detail', 'staff_list', 'day_detail',
    'shifts_list', 'policies_list', 'credentials_list', 'approvals_list',
    'leave_list', 'holidays_list', 'reports', 'audit_list', 'permissions_overview'
  ) then
    if p_action = 'reports' then
      perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.reports_view', 'attendance.view', 'attendance.manage'], p_location_id, 'view');
    elsif p_action = 'audit_list' then
      -- Strict enforcement aligned with UI (_canAuditView): attendance.audit_view or attendance.manage only
      perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.audit_view', 'attendance.manage'], p_location_id, 'view');
    else
      perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.view', 'attendance.view_all', 'attendance.manage'], p_location_id, 'view');
    end if;

    if v_to < v_from then raise exception 'End date must be on or after start date'; end if;

    if p_action = 'staff_list' then
      return jsonb_build_object(
        'staff', coalesce((
          select jsonb_agg(jsonb_build_object(
            'id', s.id,
            'staff_code', s.staff_code,
            'name', s.name,
            'department', s.department,
            'designation', s.designation,
            'job_role', s.job_role,
            'location_id', s.location_id,
            'location_name', l.name,
            'joined_on', s.joined_on,
            'left_on', s.left_on,
            'wage_basis', s.wage_basis,
            'base_rate', s.base_rate,
            'overtime_rate', s.overtime_rate,
            'active', s.active
          ) order by s.name)
          from public.staff_members_v630 s
          left join public.business_locations l on l.id = s.location_id
          where s.tenant_id = p_tenant_id
            and s.active = true
            and private.erp_document_scope_allowed(p_tenant_id, s.location_id, p_location_id, 'view')
        ), '[]'::jsonb)
      );

    elsif p_action = 'day_detail' then
      if v_staff_id is null or v_work_date is null then
        raise exception 'staff_id and work_date are required';
      end if;
      select * into v_member from public.staff_members_v630 where tenant_id = p_tenant_id and id = v_staff_id;
      if not found then raise exception 'Employee not found'; end if;
      if v_member.location_id is not null then
        perform private.v4_location_access(p_tenant_id, v_member.location_id, 'view');
      end if;

      return jsonb_build_object(
        'employee', to_jsonb(v_member),
        'summary', (
          select to_jsonb(d) || jsonb_build_object('shift_name', sh.name, 'location_name', l.name)
          from public.attendance_daily_summaries d
          left join public.attendance_shifts sh on sh.id = d.shift_id
          left join public.business_locations l on l.id = d.location_id
          where d.tenant_id = p_tenant_id and d.staff_id = v_staff_id and d.work_date = v_work_date
          limit 1
        ),
        'events', coalesce((
          select jsonb_agg(to_jsonb(e) || jsonb_build_object('device_name', dv.device_name) order by e.event_timestamp asc, e.device_sequence_no asc, e.id asc)
          from public.attendance_events e
          left join public.attendance_devices dv on dv.id = e.device_id
          where e.tenant_id = p_tenant_id and e.staff_id = v_staff_id
            and e.event_timestamp::date between v_work_date - 1 and v_work_date + 1
            and private.attendance_resolve_work_date_v840(p_tenant_id, v_staff_id, e.location_id, e.event_timestamp) = v_work_date
        ), '[]'::jsonb),
        'corrections', coalesce((
          select jsonb_agg(to_jsonb(c) order by c.created_at desc)
          from public.attendance_correction_requests c
          where c.tenant_id = p_tenant_id and c.staff_id = v_staff_id and c.work_date = v_work_date
        ), '[]'::jsonb),
        'leave_conflicts', coalesce((
          select jsonb_agg(to_jsonb(lr) || jsonb_build_object('leave_type_name', lt.name, 'is_paid', lt.is_paid))
          from public.attendance_leave_requests lr
          join public.attendance_leave_types lt on lt.id = lr.leave_type_id
          where lr.tenant_id = p_tenant_id and lr.staff_id = v_staff_id
            and lr.status = 'approved' and v_work_date between lr.from_date and lr.to_date
        ), '[]'::jsonb),
        'holidays', coalesce((
          select jsonb_agg(to_jsonb(h))
          from public.attendance_holidays h
          where h.tenant_id = p_tenant_id and h.active = true and h.holiday_date = v_work_date
        ), '[]'::jsonb),
        'audit_logs', case
          when private.erp_user_is_owner(p_tenant_id)
            or private.erp_has_permission(p_tenant_id, 'attendance.audit_view')
            or private.erp_has_permission(p_tenant_id, 'attendance.manage')
          then coalesce((
            select jsonb_agg(to_jsonb(al) order by al.created_at desc)
            from public.attendance_audit_logs al
            where al.tenant_id = p_tenant_id and al.staff_id = v_staff_id
              and al.created_at::date between v_work_date - 1 and v_work_date + 30
          ), '[]'::jsonb)
          else '[]'::jsonb
        end
      );

    elsif p_action = 'dashboard' then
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
          'manual_adjusted_today', (select count(*) from public.attendance_daily_summaries d where d.tenant_id = p_tenant_id and d.work_date = v_from and d.source_summary in ('manual', 'mixed') and private.erp_document_scope_allowed(p_tenant_id, d.location_id, p_location_id, 'view')),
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
        'pending_leaves', (select count(*) from public.attendance_leave_requests lr where lr.tenant_id = p_tenant_id and lr.status = 'pending' and private.erp_document_scope_allowed(p_tenant_id, lr.location_id, p_location_id, 'view')),
        'location_status', coalesce((
          select jsonb_agg(jsonb_build_object(
            'location_id', l.id,
            'location_name', l.name,
            'expected', (select count(*) from public.staff_members_v630 s where s.tenant_id = p_tenant_id and s.location_id = l.id and s.active = true),
            'present', (select count(*) from public.attendance_daily_summaries d where d.tenant_id = p_tenant_id and d.location_id = l.id and d.work_date = v_from and d.attendance_status in ('present', 'half_day')),
            'absent', (select count(*) from public.attendance_daily_summaries d where d.tenant_id = p_tenant_id and d.location_id = l.id and d.work_date = v_from and d.attendance_status = 'absent'),
            'missing', (select count(*) from public.attendance_daily_summaries d where d.tenant_id = p_tenant_id and d.location_id = l.id and d.work_date = v_from and d.attendance_status = 'missing_punch')
          ) order by l.name)
          from public.business_locations l
          where l.tenant_id = p_tenant_id and l.active = true
            and private.erp_document_scope_allowed(p_tenant_id, l.id, p_location_id, 'view')
        ), '[]'::jsonb),
        'recent_adjustments', case
          when private.erp_user_is_owner(p_tenant_id)
            or private.erp_has_permission(p_tenant_id, 'attendance.audit_view')
            or private.erp_has_permission(p_tenant_id, 'attendance.manage')
          then coalesce((
            select jsonb_agg(to_jsonb(al) || jsonb_build_object('staff_name', s.name) order by al.created_at desc)
            from (
              select * from public.attendance_audit_logs
              where tenant_id = p_tenant_id and action in ('attendance.manual_entry','attendance.manual_edit','attendance.status_override','attendance.break_manage','correction.decide','overtime.decide')
              order by created_at desc limit 15
            ) al
            left join public.staff_members_v630 s on s.id = al.staff_id
          ), '[]'::jsonb)
          else '[]'::jsonb
        end,
        'recent_syncs', coalesce((
          select jsonb_agg(to_jsonb(sl) || jsonb_build_object('device_name', dv.device_name, 'location_name', l.name) order by sl.created_at desc)
          from (
            select * from public.attendance_sync_logs where tenant_id = p_tenant_id order by created_at desc limit 12
          ) sl
          join public.attendance_devices dv on dv.id = sl.device_id
          left join public.business_locations l on l.id = dv.location_id
          where private.erp_document_scope_allowed(p_tenant_id, dv.location_id, p_location_id, 'view')
        ), '[]'::jsonb)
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
              'wage_basis', s.wage_basis,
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
            and (nullif(trim(p_data->>'source'), '') is null or d.source_summary = p_data->>'source')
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
          select jsonb_agg(to_jsonb(d) || jsonb_build_object('shift_name', sh.name, 'location_name', l.name) order by d.work_date desc)
          from public.attendance_daily_summaries d
          left join public.attendance_shifts sh on sh.id = d.shift_id
          left join public.business_locations l on l.id = d.location_id
          where d.tenant_id = p_tenant_id and d.staff_id = v_staff_id and d.work_date between v_from and v_to
        ), '[]'::jsonb),
        'events', coalesce((
          select jsonb_agg(to_jsonb(e) || jsonb_build_object('device_name', dv.device_name) order by e.event_timestamp desc)
          from public.attendance_events e
          left join public.attendance_devices dv on dv.id = e.device_id
          where e.tenant_id = p_tenant_id and e.staff_id = v_staff_id
            and e.event_timestamp::date between v_from - 1 and v_to + 1
        ), '[]'::jsonb),
        'corrections', coalesce((
          select jsonb_agg(to_jsonb(c) order by c.created_at desc)
          from public.attendance_correction_requests c
          where c.tenant_id = p_tenant_id and c.staff_id = v_staff_id
        ), '[]'::jsonb),
        'leave_requests', coalesce((
          select jsonb_agg(to_jsonb(lr) || jsonb_build_object('leave_type_name', lt.name, 'is_paid', lt.is_paid) order by lr.created_at desc)
          from public.attendance_leave_requests lr
          join public.attendance_leave_types lt on lt.id = lr.leave_type_id
          where lr.tenant_id = p_tenant_id and lr.staff_id = v_staff_id
        ), '[]'::jsonb),
        'shift_assignments', coalesce((
          select jsonb_agg(to_jsonb(a) || jsonb_build_object('shift_name', sh.name) order by a.effective_from desc)
          from public.attendance_shift_assignments a
          join public.attendance_shifts sh on sh.id = a.shift_id
          where a.tenant_id = p_tenant_id and (a.staff_id = v_staff_id or a.location_id = v_member.location_id or a.department = v_member.department)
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
        ), '[]'::jsonb),
        'audit_logs', case
          when private.erp_user_is_owner(p_tenant_id)
            or private.erp_has_permission(p_tenant_id, 'attendance.audit_view')
            or private.erp_has_permission(p_tenant_id, 'attendance.manage')
          then coalesce((
            select jsonb_agg(to_jsonb(al) order by al.created_at desc)
            from public.attendance_audit_logs al
            where al.tenant_id = p_tenant_id and al.staff_id = v_staff_id
              and al.created_at::date between v_from - 1 and v_to + 30
          ), '[]'::jsonb)
          else '[]'::jsonb
        end
      );

    elsif p_action = 'shifts_list' then
      return jsonb_build_object(
        'shifts', coalesce((
          select jsonb_agg(to_jsonb(sh) || jsonb_build_object(
            'break_rules', coalesce((select jsonb_agg(to_jsonb(br) order by br.break_name) from public.attendance_break_rules br where br.shift_id = sh.id and br.active = true), '[]'::jsonb)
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
          where h.tenant_id = p_tenant_id and h.active = true
        ), '[]'::jsonb)
      );

    elsif p_action = 'audit_list' then
      return jsonb_build_object(
        'total', (
          select count(*) from public.attendance_audit_logs al
          where al.tenant_id = p_tenant_id
            and al.created_at::date between v_from and v_to
            and (v_staff_id is null or al.staff_id = v_staff_id)
            and (nullif(trim(p_data->>'audit_action'), '') is null or al.action = trim(p_data->>'audit_action'))
            and (al.location_id is null or private.erp_document_scope_allowed(p_tenant_id, al.location_id, p_location_id, 'view'))
        ),
        'rows', coalesce((
          select jsonb_agg(x order by x.created_at desc)
          from (
            select
              al.*,
              s.name as staff_name,
              s.staff_code,
              l.name as location_name
            from public.attendance_audit_logs al
            left join public.staff_members_v630 s on s.id = al.staff_id
            left join public.business_locations l on l.id = al.location_id
            where al.tenant_id = p_tenant_id
              and al.created_at::date between v_from and v_to
              and (v_staff_id is null or al.staff_id = v_staff_id)
              and (nullif(trim(p_data->>'audit_action'), '') is null or al.action = trim(p_data->>'audit_action'))
              and (al.location_id is null or private.erp_document_scope_allowed(p_tenant_id, al.location_id, p_location_id, 'view'))
            order by al.created_at desc
            limit v_limit offset v_offset
          ) x
        ), '[]'::jsonb)
      );

    elsif p_action = 'permissions_overview' then
      return jsonb_build_object(
        'is_owner', private.erp_user_is_owner(p_tenant_id),
        'effective_permissions', coalesce((
          select jsonb_agg(p.key order by p.key)
          from public.permissions p
          where p.module_key = 'attendance'
            and (private.erp_user_is_owner(p_tenant_id) or private.erp_has_permission(p_tenant_id, p.key))
        ), '[]'::jsonb),
        'all_permissions', coalesce((
          select jsonb_agg(jsonb_build_object('key', p.key, 'name', p.name, 'description', p.description) order by p.key)
          from public.permissions p where p.module_key = 'attendance'
        ), '[]'::jsonb),
        'roles', coalesce((
          select jsonb_agg(jsonb_build_object(
            'role_id', r.id,
            'role_key', r.key,
            'role_name', r.name,
            'permissions', coalesce((
              select jsonb_agg(rp.permission_key order by rp.permission_key)
              from public.role_permissions rp
              join public.permissions pr on pr.key = rp.permission_key
              where rp.role_id = r.id and pr.module_key = 'attendance'
            ), '[]'::jsonb)
          ) order by r.name)
          from public.roles r where r.tenant_id = p_tenant_id
        ), '[]'::jsonb)
      );

    elsif p_action = 'reports' then
      return jsonb_build_object(
        'period', jsonb_build_object('from', v_from, 'to', v_to),
        'daily_rows', coalesce((
          select jsonb_agg(
            to_jsonb(d) || jsonb_build_object(
              'staff_name', s.name, 'staff_code', s.staff_code, 'department', s.department,
              'wage_basis', s.wage_basis, 'base_rate', s.base_rate, 'overtime_rate', s.overtime_rate,
              'location_name', l.name, 'shift_name', sh.name
            ) order by d.work_date desc, s.name asc
          )
          from public.attendance_daily_summaries d
          join public.staff_members_v630 s on s.id = d.staff_id and s.tenant_id = d.tenant_id
          left join public.business_locations l on l.id = d.location_id
          left join public.attendance_shifts sh on sh.id = d.shift_id
          where d.tenant_id = p_tenant_id and d.work_date between v_from and v_to
            and (v_staff_id is null or d.staff_id = v_staff_id)
            and private.erp_document_scope_allowed(p_tenant_id, d.location_id, p_location_id, 'view')
        ), '[]'::jsonb),
        'employee_summary', coalesce((
          select jsonb_agg(x order by x.staff_name)
          from (
            select
              s.id as staff_id, s.staff_code, s.name as staff_name, s.department, s.location_id,
              l.name as location_name, s.wage_basis, s.base_rate, s.overtime_rate,
              count(*) filter (where d.attendance_status = 'present') as present_days,
              count(*) filter (where d.attendance_status = 'half_day') as half_days,
              count(*) filter (where d.attendance_status = 'absent') as absent_days,
              count(*) filter (where d.attendance_status = 'paid_leave') as paid_leave_days,
              count(*) filter (where d.attendance_status = 'unpaid_leave') as unpaid_leave_days,
              count(*) filter (where d.attendance_status = 'holiday') as holiday_days,
              count(*) filter (where d.attendance_status = 'weekly_off') as weekly_off_days,
              count(*) filter (where d.attendance_status = 'missing_punch') as missing_punch_days,
              count(*) filter (where d.late_minutes > 0) as late_days,
              count(*) filter (where d.early_departure_minutes > 0) as early_departure_days,
              count(*) filter (where d.source_summary in ('manual', 'mixed')) as manual_adjusted_days,
              coalesce(sum(d.late_minutes), 0) as total_late_minutes,
              coalesce(sum(d.early_departure_minutes), 0) as total_early_minutes,
              coalesce(sum(d.break_minutes), 0) as total_break_minutes,
              coalesce(round(sum(d.net_work_minutes) / 60.0, 2), 0) as total_work_hours,
              -- Reconciled identically to attendance_period_close_v840 regular_hours (respects override_payable_hours)
              coalesce(round(sum(coalesce(d.override_payable_hours * 60.0, least(d.net_work_minutes, coalesce((d.policy_snapshot->>'overtime_threshold_minutes')::integer, 480)))) / 60.0, 2), 0) as regular_hours,
              coalesce(round(sum(d.eligible_overtime_minutes) / 60.0, 2), 0) as eligible_overtime_hours,
              coalesce(round(sum(d.approved_overtime_minutes) / 60.0, 2), 0) as approved_overtime_hours,
              coalesce(sum(d.payable_day_fraction), 0) as payable_days,
              coalesce(sum(d.payable_hours), 0) as payable_hours
            from public.staff_members_v630 s
            left join public.business_locations l on l.id = s.location_id
            left join public.attendance_daily_summaries d
              on d.tenant_id = s.tenant_id and d.staff_id = s.id and d.work_date between v_from and v_to
            where s.tenant_id = p_tenant_id and s.active = true
              and private.erp_document_scope_allowed(p_tenant_id, s.location_id, p_location_id, 'view')
            group by s.id, s.staff_code, s.name, s.department, s.location_id, l.name, s.wage_basis, s.base_rate, s.overtime_rate
          ) x
        ), '[]'::jsonb),
        'location_summary', coalesce((
          select jsonb_agg(x order by x.location_name)
          from (
            select
              l.id as location_id, l.name as location_name,
              count(distinct d.staff_id) as staff_count,
              count(*) filter (where d.attendance_status = 'present') as present_days,
              count(*) filter (where d.attendance_status = 'half_day') as half_days,
              count(*) filter (where d.attendance_status = 'absent') as absent_days,
              count(*) filter (where d.attendance_status = 'missing_punch') as missing_punch_days,
              coalesce(round(sum(d.net_work_minutes) / 60.0, 2), 0) as total_work_hours,
              coalesce(round(sum(d.approved_overtime_minutes) / 60.0, 2), 0) as approved_overtime_hours,
              coalesce(sum(d.payable_day_fraction), 0) as payable_days
            from public.business_locations l
            left join public.attendance_daily_summaries d
              on d.tenant_id = l.tenant_id and d.location_id = l.id and d.work_date between v_from and v_to
            where l.tenant_id = p_tenant_id and l.active = true
              and private.erp_document_scope_allowed(p_tenant_id, l.id, p_location_id, 'view')
            group by l.id, l.name
          ) x
        ), '[]'::jsonb),
        'department_summary', coalesce((
          select jsonb_agg(x order by x.department)
          from (
            select
              coalesce(nullif(trim(s.department), ''), 'General') as department,
              count(distinct s.id) as staff_count,
              count(*) filter (where d.attendance_status = 'present') as present_days,
              count(*) filter (where d.attendance_status = 'absent') as absent_days,
              count(*) filter (where d.late_minutes > 0) as late_days,
              coalesce(round(sum(d.net_work_minutes) / 60.0, 2), 0) as total_work_hours,
              coalesce(round(sum(d.approved_overtime_minutes) / 60.0, 2), 0) as approved_overtime_hours,
              coalesce(sum(d.payable_day_fraction), 0) as payable_days
            from public.staff_members_v630 s
            left join public.attendance_daily_summaries d
              on d.tenant_id = s.tenant_id and d.staff_id = s.id and d.work_date between v_from and v_to
            where s.tenant_id = p_tenant_id and s.active = true
              and private.erp_document_scope_allowed(p_tenant_id, s.location_id, p_location_id, 'view')
            group by coalesce(nullif(trim(s.department), ''), 'General')
          ) x
        ), '[]'::jsonb),
        'manual_events', coalesce((
          select jsonb_agg(to_jsonb(e) || jsonb_build_object('staff_name', s.name, 'staff_code', s.staff_code, 'location_name', l.name) order by e.event_timestamp desc)
          from public.attendance_events e
          join public.staff_members_v630 s on s.id = e.staff_id
          left join public.business_locations l on l.id = e.location_id
          where e.tenant_id = p_tenant_id
            and e.registration_method in ('manual', 'manual_correction', 'offsite_approved')
            and e.event_timestamp::date between v_from - 1 and v_to + 1
            and private.erp_document_scope_allowed(p_tenant_id, e.location_id, p_location_id, 'view')
        ), '[]'::jsonb),
        'device_events', coalesce((
          select jsonb_agg(x order by x.device_name)
          from (
            select
              dv.id as device_id, dv.device_code, dv.device_name, dv.status, l.name as location_name,
              count(e.id) filter (where e.is_voided = false) as total_punches,
              count(e.id) filter (where e.offline_captured = true) as offline_punches,
              max(e.event_timestamp) as last_punch_at
            from public.attendance_devices dv
            left join public.business_locations l on l.id = dv.location_id
            left join public.attendance_events e on e.device_id = dv.id and e.event_timestamp::date between v_from and v_to
            where dv.tenant_id = p_tenant_id
              and private.erp_document_scope_allowed(p_tenant_id, dv.location_id, p_location_id, 'view')
            group by dv.id, dv.device_code, dv.device_name, dv.status, l.name
          ) x
        ), '[]'::jsonb),
        'sync_logs', coalesce((
          select jsonb_agg(to_jsonb(sl) || jsonb_build_object('device_name', dv.device_name) order by sl.created_at desc)
          from public.attendance_sync_logs sl
          join public.attendance_devices dv on dv.id = sl.device_id
          where sl.tenant_id = p_tenant_id and sl.created_at::date between v_from and v_to
            and private.erp_document_scope_allowed(p_tenant_id, dv.location_id, p_location_id, 'view')
        ), '[]'::jsonb),
        'audit_logs', case
          when private.erp_user_is_owner(p_tenant_id)
            or private.erp_has_permission(p_tenant_id, 'attendance.audit_view')
            or private.erp_has_permission(p_tenant_id, 'attendance.manage')
          then coalesce((
            select jsonb_agg(to_jsonb(al) || jsonb_build_object('staff_name', s.name, 'staff_code', s.staff_code, 'location_name', l.name) order by al.created_at desc)
            from public.attendance_audit_logs al
            left join public.staff_members_v630 s on s.id = al.staff_id
            left join public.business_locations l on l.id = al.location_id
            where al.tenant_id = p_tenant_id and al.created_at::date between v_from and v_to
              and (al.location_id is null or private.erp_document_scope_allowed(p_tenant_id, al.location_id, p_location_id, 'view'))
          ), '[]'::jsonb)
          else '[]'::jsonb
        end
      );
    end if;
  end if;

  -- Manual entry / edit (supports single pair or multiple work sessions + immutable kiosk voiding)
  if p_action in ('manual_entry', 'manual_edit') then
    if v_staff_id is null or v_work_date is null then
      raise exception 'staff_id and work_date are required';
    end if;
    if v_reason is null then
      raise exception 'A reason is required for manual attendance entry or adjustment';
    end if;

    v_ovr_days := nullif(p_data->>'override_payable_day_fraction', '')::numeric;
    v_ovr_hours := nullif(p_data->>'override_payable_hours', '')::numeric;
    v_ovr_ot := nullif(p_data->>'approved_overtime_minutes', '')::integer;
    if v_ovr_days is not null and (v_ovr_days < 0 or v_ovr_days > 1.0) then
      raise exception 'override_payable_day_fraction must be between 0 and 1.0';
    end if;
    if v_ovr_hours is not null and (v_ovr_hours < 0 or v_ovr_hours > 24.0) then
      raise exception 'override_payable_hours must be between 0 and 24';
    end if;
    if v_ovr_ot is not null and v_ovr_ot < 0 then
      raise exception 'approved_overtime_minutes cannot be negative';
    end if;

    select * into v_member from public.staff_members_v630 where tenant_id = p_tenant_id and id = v_staff_id;
    if not found or not v_member.active then
      raise exception 'Active employee not found';
    end if;
    if v_work_date < v_member.joined_on or (v_member.left_on is not null and v_work_date > v_member.left_on) then
      raise exception 'Attendance date % is outside employment window (% to %)', v_work_date, v_member.joined_on, coalesce(v_member.left_on::text, 'present');
    end if;

    v_loc := coalesce(v_loc, v_member.location_id, (select id from public.business_locations where tenant_id = p_tenant_id and active = true order by sort_order, created_at limit 1));
    if v_loc is null then
      raise exception 'Valid location_id is required';
    end if;

    select * into v_summary from public.attendance_daily_summaries
    where tenant_id = p_tenant_id and staff_id = v_staff_id and work_date = v_work_date
    for update;

    if found and v_summary.is_locked then
      raise exception 'Attendance date % is finalized and locked; reopen period first', v_work_date;
    end if;

    select exists (
      select 1 from public.attendance_events e
      where e.tenant_id = p_tenant_id and e.staff_id = v_staff_id and e.is_voided = false
        and e.event_timestamp::date between v_work_date - 1 and v_work_date + 1
        and private.attendance_resolve_work_date_v840(p_tenant_id, v_staff_id, e.location_id, e.event_timestamp) = v_work_date
    ) into v_has_active;

    if p_action = 'manual_edit' or v_replace or v_has_active then
      perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.manual_adjust', 'attendance.edit', 'attendance.manage'], v_loc, 'operate');
    else
      perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.manual_create', 'attendance.create', 'attendance.manage'], v_loc, 'operate');
    end if;

    if v_override_status is not null or v_ovr_days is not null or v_ovr_hours is not null then
      perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.status_change', 'attendance.manual_adjust', 'attendance.manage'], v_loc, 'operate');
    end if;

    -- Validate multi-session array when provided
    v_has_sessions := (jsonb_typeof(p_data->'sessions') = 'array' and jsonb_array_length(p_data->'sessions') > 0);
    if v_has_sessions then
      v_prev_sess_end := null;
      for v_sess in select value from jsonb_array_elements(p_data->'sessions') loop
        v_sess_in := nullif(v_sess->>'check_in_at', '')::timestamptz;
        v_sess_out := nullif(v_sess->>'check_out_at', '')::timestamptz;
        if v_sess_in is null and v_sess_out is null then
          raise exception 'Each work session requires check_in_at or check_out_at';
        end if;
        if v_sess_in is not null and v_sess_out is not null and v_sess_out <= v_sess_in then
          raise exception 'Session check-out time must be strictly after check-in time';
        end if;
        if v_prev_sess_end is not null and coalesce(v_sess_in, v_sess_out) < v_prev_sess_end then
          raise exception 'Work sessions must be chronological and non-overlapping';
        end if;
        if v_span_start is null and v_sess_in is not null then v_span_start := v_sess_in; end if;
        v_span_end := coalesce(v_sess_out, v_sess_in);
        v_prev_sess_end := coalesce(v_sess_out, v_sess_in);
      end loop;
    else
      v_span_start := v_check_in;
      v_span_end := v_check_out;
      if v_check_in is not null and v_check_out is not null and v_check_out <= v_check_in then
        raise exception 'Check-out time must be strictly after check-in time';
      end if;
    end if;

    if v_has_active and not v_replace and (v_has_sessions or v_check_in is not null or v_check_out is not null) then
      raise exception 'Active attendance punches already exist on %; enable replace_existing or use Edit Attendance', v_work_date;
    end if;

    if (v_has_sessions or v_check_in is not null or v_check_out is not null) and not v_allow_conflict then
      if exists (
        select 1 from public.attendance_leave_requests lr
        where lr.tenant_id = p_tenant_id and lr.staff_id = v_staff_id
          and lr.status = 'approved' and v_work_date between lr.from_date and lr.to_date
      ) then
        raise exception 'Approved leave exists on %; cancel/adjust leave or confirm conflict override', v_work_date;
      end if;
    end if;

    -- Validate breaks chronologically, inside work span, and non-overlapping
    if jsonb_typeof(p_data->'breaks') = 'array' then
      v_prev_b_end := null;
      for v_brk in select value from jsonb_array_elements(p_data->'breaks') loop
        v_b_start := nullif(v_brk->>'break_start', '')::timestamptz;
        v_b_end := nullif(v_brk->>'break_end', '')::timestamptz;
        if v_b_start is null or v_b_end is null or v_b_end <= v_b_start then
          raise exception 'Each break requires valid break_start < break_end';
        end if;
        if v_span_start is not null and v_b_start < v_span_start then
          raise exception 'Break start cannot precede check-in';
        end if;
        if v_span_end is not null and v_b_end > v_span_end then
          raise exception 'Break end cannot exceed check-out';
        end if;
        if v_prev_b_end is not null and v_b_start < v_prev_b_end then
          raise exception 'Break intervals must not overlap';
        end if;
        v_prev_b_end := v_b_end;
      end loop;
    end if;

    v_before := case when v_summary.id is not null then to_jsonb(v_summary) else null end;
    v_reg_method := case
      when coalesce((p_data->>'is_offsite')::boolean, false) then 'offsite_approved'
      when p_action = 'manual_edit' or v_replace then 'manual_correction'
      else 'manual'
    end;

    insert into public.attendance_correction_requests (
      tenant_id, staff_id, location_id, work_date, request_kind,
      requested_check_in, requested_check_out, requested_status,
      reason, status, requested_by, approved_by, approved_at, decision_note
    ) values (
      p_tenant_id, v_staff_id, v_loc, v_work_date,
      case when p_action = 'manual_edit' or v_replace then 'time_correction' else 'status_override' end,
      coalesce(v_check_in, v_span_start), coalesce(v_check_out, v_span_end), v_override_status,
      v_reason, 'approved', auth.uid(), auth.uid(), now(),
      'Applied directly via Client Attendance Manager (' || p_action || ')'
    )
    returning id into v_corr_id;

    -- Void superseded active events instead of mutating or deleting kiosk evidence
    if (v_replace or p_action = 'manual_edit') and (v_has_sessions or v_check_in is not null or v_check_out is not null or coalesce((p_data->>'clear_punches')::boolean, false)) then
      update public.attendance_events e
      set is_voided = true, voided_by_correction_id = v_corr_id
      where e.tenant_id = p_tenant_id and e.staff_id = v_staff_id and e.is_voided = false
        and e.event_timestamp::date between v_work_date - 1 and v_work_date + 1
        and private.attendance_resolve_work_date_v840(p_tenant_id, v_staff_id, e.location_id, e.event_timestamp) = v_work_date;
    end if;

    if v_has_sessions then
      for v_sess in select value from jsonb_array_elements(p_data->'sessions') loop
        v_sess_in := nullif(v_sess->>'check_in_at', '')::timestamptz;
        v_sess_out := nullif(v_sess->>'check_out_at', '')::timestamptz;
        if v_sess_in is not null then
          insert into public.attendance_events (
            tenant_id, location_id, staff_id, event_uuid, event_type, registration_method,
            event_timestamp, verification_result, notes, created_by, audit_metadata
          ) values (
            p_tenant_id, v_loc, v_staff_id, gen_random_uuid(), 'CHECK_IN', v_reg_method,
            v_sess_in, 'manager_approved', v_reason, auth.uid(),
            jsonb_build_object('correction_id', v_corr_id, 'source', p_action, 'actor_id', auth.uid())
          );
        end if;
        if v_sess_out is not null then
          insert into public.attendance_events (
            tenant_id, location_id, staff_id, event_uuid, event_type, registration_method,
            event_timestamp, verification_result, notes, created_by, audit_metadata
          ) values (
            p_tenant_id, v_loc, v_staff_id, gen_random_uuid(), 'CHECK_OUT', v_reg_method,
            v_sess_out, 'manager_approved', v_reason, auth.uid(),
            jsonb_build_object('correction_id', v_corr_id, 'source', p_action, 'actor_id', auth.uid())
          );
        end if;
      end loop;
    else
      if v_check_in is not null then
        insert into public.attendance_events (
          tenant_id, location_id, staff_id, event_uuid, event_type, registration_method,
          event_timestamp, verification_result, notes, created_by, audit_metadata
        ) values (
          p_tenant_id, v_loc, v_staff_id, gen_random_uuid(), 'CHECK_IN', v_reg_method,
          v_check_in, 'manager_approved', v_reason, auth.uid(),
          jsonb_build_object('correction_id', v_corr_id, 'source', p_action, 'actor_id', auth.uid())
        );
      end if;
      if v_check_out is not null then
        insert into public.attendance_events (
          tenant_id, location_id, staff_id, event_uuid, event_type, registration_method,
          event_timestamp, verification_result, notes, created_by, audit_metadata
        ) values (
          p_tenant_id, v_loc, v_staff_id, gen_random_uuid(), 'CHECK_OUT', v_reg_method,
          v_check_out, 'manager_approved', v_reason, auth.uid(),
          jsonb_build_object('correction_id', v_corr_id, 'source', p_action, 'actor_id', auth.uid())
        );
      end if;
    end if;

    if jsonb_typeof(p_data->'breaks') = 'array' then
      for v_brk in select value from jsonb_array_elements(p_data->'breaks') loop
        v_b_start := (v_brk->>'break_start')::timestamptz;
        v_b_end := (v_brk->>'break_end')::timestamptz;
        insert into public.attendance_events (
          tenant_id, location_id, staff_id, event_uuid, event_type, registration_method,
          event_timestamp, verification_result, notes, created_by, audit_metadata
        ) values
        (p_tenant_id, v_loc, v_staff_id, gen_random_uuid(), 'BREAK_START', v_reg_method, v_b_start, 'manager_approved', v_reason, auth.uid(), jsonb_build_object('correction_id', v_corr_id, 'source', p_action)),
        (p_tenant_id, v_loc, v_staff_id, gen_random_uuid(), 'BREAK_END', v_reg_method, v_b_end, 'manager_approved', v_reason, auth.uid(), jsonb_build_object('correction_id', v_corr_id, 'source', p_action));
      end loop;
    end if;

    perform private.attendance_recalculate_day_v840(p_tenant_id, v_staff_id, v_work_date);

    if v_override_status is not null or v_clear_override or v_ovr_days is not null or v_ovr_hours is not null or v_ovr_ot is not null then
      update public.attendance_daily_summaries
      set override_status = case when v_clear_override then null else coalesce(v_override_status, override_status) end,
          override_payable_day_fraction = case when v_clear_override then null else coalesce(v_ovr_days, override_payable_day_fraction) end,
          override_payable_hours = case when v_clear_override then null else coalesce(v_ovr_hours, override_payable_hours) end,
          override_overtime_minutes = case when v_clear_override then null else coalesce(v_ovr_ot, override_overtime_minutes) end,
          override_reason = case when v_clear_override then null else v_reason end,
          override_by = auth.uid(),
          override_at = now(),
          manual_notes = coalesce(nullif(trim(p_data->>'notes'), ''), v_reason)
      where tenant_id = p_tenant_id and staff_id = v_staff_id and work_date = v_work_date;

      perform private.attendance_recalculate_day_v840(p_tenant_id, v_staff_id, v_work_date);
    elsif nullif(trim(p_data->>'notes'), '') is not null then
      update public.attendance_daily_summaries
      set manual_notes = trim(p_data->>'notes'), updated_at = now()
      where tenant_id = p_tenant_id and staff_id = v_staff_id and work_date = v_work_date;
    end if;

    select * into v_summary from public.attendance_daily_summaries
    where tenant_id = p_tenant_id and staff_id = v_staff_id and work_date = v_work_date;

    perform private.attendance_audit_v840(
      p_tenant_id, 'attendance_daily_summary', v_summary.id,
      case when p_action = 'manual_edit' then 'attendance.manual_edit' else 'attendance.manual_entry' end,
      v_before, to_jsonb(v_summary) || jsonb_build_object('reason', v_reason, 'correction_id', v_corr_id),
      v_loc, v_staff_id
    );

    return jsonb_build_object('saved', true, 'correction_id', v_corr_id, 'summary', to_jsonb(v_summary));

  elsif p_action = 'manual_bulk_entry' then
    perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.manual_create', 'attendance.create', 'attendance.manual_adjust', 'attendance.edit', 'attendance.manage'], p_location_id, 'operate');
    if jsonb_typeof(p_data->'entries') <> 'array' then
      raise exception 'entries array is required';
    end if;

    for v_entry_item in select value from jsonb_array_elements(p_data->'entries') loop
      begin
        v_item_res := public.attendance_workspace_v840(
          p_tenant_id,
          case when coalesce((v_entry_item->>'replace_existing')::boolean, false) then 'manual_edit' else 'manual_entry' end,
          v_entry_item,
          coalesce(nullif(v_entry_item->>'location_id', '')::uuid, p_location_id)
        );
        v_bulk_ok := v_bulk_ok + 1;
        v_bulk_results := v_bulk_results || jsonb_build_array(jsonb_build_object(
          'staff_id', v_entry_item->>'staff_id', 'ok', true, 'summary', v_item_res->'summary'
        ));
      exception when others then
        v_bulk_fail := v_bulk_fail + 1;
        v_bulk_results := v_bulk_results || jsonb_build_array(jsonb_build_object(
          'staff_id', v_entry_item->>'staff_id', 'ok', false, 'error', sqlerrm
        ));
      end;
    end loop;

    return jsonb_build_object('succeeded', v_bulk_ok, 'failed', v_bulk_fail, 'results', v_bulk_results);

  elsif p_action = 'break_manage' then
    if v_staff_id is null or v_work_date is null then
      raise exception 'staff_id and work_date are required';
    end if;
    if v_reason is null then raise exception 'Reason is required for break adjustments'; end if;
    select * into v_member from public.staff_members_v630 where tenant_id = p_tenant_id and id = v_staff_id;
    if not found then raise exception 'Employee not found'; end if;
    v_loc := coalesce(v_loc, v_member.location_id);
    perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.break_manage', 'attendance.manual_adjust', 'attendance.edit', 'attendance.manage'], v_loc, 'operate');

    select * into v_summary from public.attendance_daily_summaries
    where tenant_id = p_tenant_id and staff_id = v_staff_id and work_date = v_work_date for update;
    if found and v_summary.is_locked then
      raise exception 'Attendance date is finalized and locked; reopen period first';
    end if;
    v_before := case when found then to_jsonb(v_summary) else null end;

    if v_sub_action in ('add', 'replace') then
      -- Validate break intervals upfront (array or single break_start/break_end)
      if jsonb_typeof(p_data->'breaks') = 'array' then
        v_prev_b_end := null;
        for v_brk in select value from jsonb_array_elements(p_data->'breaks') loop
          v_b_start := nullif(v_brk->>'break_start', '')::timestamptz;
          v_b_end := nullif(v_brk->>'break_end', '')::timestamptz;
          if v_b_start is null or v_b_end is null or v_b_end <= v_b_start then
            raise exception 'Valid break_start < break_end is required';
          end if;
          if v_summary.id is not null and v_summary.first_check_in is not null and v_b_start < v_summary.first_check_in then
            raise exception 'Break cannot start before first check-in';
          end if;
          if v_summary.id is not null and v_summary.last_check_out is not null and v_b_end > v_summary.last_check_out then
            raise exception 'Break cannot end after last check-out';
          end if;
          if v_prev_b_end is not null and v_b_start < v_prev_b_end then
            raise exception 'Break intervals must not overlap';
          end if;
          v_prev_b_end := v_b_end;
        end loop;
      else
        v_b_start := nullif(p_data->>'break_start', '')::timestamptz;
        v_b_end := nullif(p_data->>'break_end', '')::timestamptz;
        if v_b_start is null or v_b_end is null or v_b_end <= v_b_start then
          raise exception 'Valid break_start < break_end is required';
        end if;
        if v_summary.id is not null and v_summary.first_check_in is not null and v_b_start < v_summary.first_check_in then
          raise exception 'Break cannot start before first check-in';
        end if;
        if v_summary.id is not null and v_summary.last_check_out is not null and v_b_end > v_summary.last_check_out then
          raise exception 'Break cannot end after last check-out';
        end if;
        -- Check against existing active breaks when adding
        if v_sub_action = 'add' then
          v_prev_b_end := null;
          for v_ex_brk in
            select e.event_type, e.event_timestamp
            from public.attendance_events e
            where e.tenant_id = p_tenant_id and e.staff_id = v_staff_id and e.is_voided = false
              and e.event_type in ('BREAK_START', 'BREAK_END')
              and e.event_timestamp::date between v_work_date - 1 and v_work_date + 1
              and private.attendance_resolve_work_date_v840(p_tenant_id, v_staff_id, e.location_id, e.event_timestamp) = v_work_date
            order by e.event_timestamp asc
          loop
            if v_ex_brk.event_type = 'BREAK_START' then
              v_prev_b_end := v_ex_brk.event_timestamp;
            elsif v_ex_brk.event_type = 'BREAK_END' and v_prev_b_end is not null then
              if v_b_start < v_ex_brk.event_timestamp and v_b_end > v_prev_b_end then
                raise exception 'New break overlaps an existing active break session';
              end if;
              v_prev_b_end := null;
            end if;
          end loop;
        end if;
      end if;
    end if;

    insert into public.attendance_correction_requests (
      tenant_id, staff_id, location_id, work_date, request_kind, reason, status, requested_by, approved_by, approved_at, decision_note
    ) values (
      p_tenant_id, v_staff_id, v_loc, v_work_date, 'time_correction', v_reason, 'approved', auth.uid(), auth.uid(), now(), 'Break adjustment: ' || v_sub_action
    ) returning id into v_corr_id;

    if v_sub_action in ('replace', 'remove') then
      update public.attendance_events e
      set is_voided = true, voided_by_correction_id = v_corr_id
      where e.tenant_id = p_tenant_id and e.staff_id = v_staff_id and e.is_voided = false
        and e.event_type in ('BREAK_START', 'BREAK_END')
        and e.event_timestamp::date between v_work_date - 1 and v_work_date + 1
        and private.attendance_resolve_work_date_v840(p_tenant_id, v_staff_id, e.location_id, e.event_timestamp) = v_work_date;
    end if;

    if v_sub_action in ('add', 'replace') then
      if jsonb_typeof(p_data->'breaks') = 'array' then
        for v_brk in select value from jsonb_array_elements(p_data->'breaks') loop
          v_b_start := (v_brk->>'break_start')::timestamptz;
          v_b_end := (v_brk->>'break_end')::timestamptz;
          insert into public.attendance_events (
            tenant_id, location_id, staff_id, event_uuid, event_type, registration_method,
            event_timestamp, verification_result, notes, created_by, audit_metadata
          ) values
          (p_tenant_id, v_loc, v_staff_id, gen_random_uuid(), 'BREAK_START', 'manual_correction', v_b_start, 'manager_approved', v_reason, auth.uid(), jsonb_build_object('correction_id', v_corr_id, 'source', 'break_manage')),
          (p_tenant_id, v_loc, v_staff_id, gen_random_uuid(), 'BREAK_END', 'manual_correction', v_b_end, 'manager_approved', v_reason, auth.uid(), jsonb_build_object('correction_id', v_corr_id, 'source', 'break_manage'));
        end loop;
      else
        v_b_start := nullif(p_data->>'break_start', '')::timestamptz;
        v_b_end := nullif(p_data->>'break_end', '')::timestamptz;
        insert into public.attendance_events (
          tenant_id, location_id, staff_id, event_uuid, event_type, registration_method,
          event_timestamp, verification_result, notes, created_by, audit_metadata
        ) values
        (p_tenant_id, v_loc, v_staff_id, gen_random_uuid(), 'BREAK_START', 'manual_correction', v_b_start, 'manager_approved', v_reason, auth.uid(), jsonb_build_object('correction_id', v_corr_id, 'source', 'break_manage')),
        (p_tenant_id, v_loc, v_staff_id, gen_random_uuid(), 'BREAK_END', 'manual_correction', v_b_end, 'manager_approved', v_reason, auth.uid(), jsonb_build_object('correction_id', v_corr_id, 'source', 'break_manage'));
      end if;
    end if;

    perform private.attendance_recalculate_day_v840(p_tenant_id, v_staff_id, v_work_date);
    select * into v_summary from public.attendance_daily_summaries where tenant_id = p_tenant_id and staff_id = v_staff_id and work_date = v_work_date;
    perform private.attendance_audit_v840(p_tenant_id, 'attendance_daily_summary', v_summary.id, 'attendance.break_manage', v_before, to_jsonb(v_summary) || jsonb_build_object('reason', v_reason, 'correction_id', v_corr_id), v_loc, v_staff_id);
    return jsonb_build_object('saved', true, 'summary', to_jsonb(v_summary));

  elsif p_action = 'status_override' then
    if v_staff_id is null or v_work_date is null then raise exception 'staff_id and work_date are required'; end if;
    if v_reason is null then raise exception 'Reason is required to override status or payable values'; end if;
    v_ovr_days := nullif(p_data->>'payable_day_fraction', '')::numeric;
    v_ovr_hours := nullif(p_data->>'payable_hours', '')::numeric;
    v_ovr_ot := nullif(p_data->>'approved_overtime_minutes', '')::integer;
    if v_ovr_days is not null and (v_ovr_days < 0 or v_ovr_days > 1.0) then
      raise exception 'payable_day_fraction must be between 0 and 1.0';
    end if;
    if v_ovr_hours is not null and (v_ovr_hours < 0 or v_ovr_hours > 24.0) then
      raise exception 'payable_hours must be between 0 and 24';
    end if;
    if v_ovr_ot is not null and v_ovr_ot < 0 then
      raise exception 'approved_overtime_minutes cannot be negative';
    end if;

    select * into v_member from public.staff_members_v630 where tenant_id = p_tenant_id and id = v_staff_id;
    if not found then raise exception 'Employee not found'; end if;
    if v_work_date < v_member.joined_on or (v_member.left_on is not null and v_work_date > v_member.left_on) then
      raise exception 'Date % is outside employee service window', v_work_date;
    end if;
    v_loc := coalesce(v_loc, v_member.location_id);
    perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.status_change', 'attendance.manual_adjust', 'attendance.edit', 'attendance.manage'], v_loc, 'operate');

    perform private.attendance_recalculate_day_v840(p_tenant_id, v_staff_id, v_work_date);
    select * into v_summary from public.attendance_daily_summaries where tenant_id = p_tenant_id and staff_id = v_staff_id and work_date = v_work_date for update;
    if v_summary.is_locked then raise exception 'Attendance date is finalized and locked; reopen period first'; end if;
    v_before := to_jsonb(v_summary);

    update public.attendance_daily_summaries
    set override_status = case when v_clear_override then null else coalesce(v_override_status, override_status) end,
        override_payable_day_fraction = case when v_clear_override then null else coalesce(v_ovr_days, override_payable_day_fraction) end,
        override_payable_hours = case when v_clear_override then null else coalesce(v_ovr_hours, override_payable_hours) end,
        override_overtime_minutes = case when v_clear_override then null else coalesce(v_ovr_ot, override_overtime_minutes) end,
        override_reason = case when v_clear_override then null else v_reason end,
        override_by = auth.uid(),
        override_at = now(),
        manual_notes = coalesce(nullif(trim(p_data->>'notes'), ''), v_reason)
    where id = v_summary.id;

    perform private.attendance_recalculate_day_v840(p_tenant_id, v_staff_id, v_work_date);
    select * into v_summary from public.attendance_daily_summaries where id = v_summary.id;
    perform private.attendance_audit_v840(p_tenant_id, 'attendance_daily_summary', v_summary.id, 'attendance.status_override', v_before, to_jsonb(v_summary) || jsonb_build_object('reason', v_reason), v_loc, v_staff_id);
    return jsonb_build_object('saved', true, 'summary', to_jsonb(v_summary));

  elsif p_action = 'leave_apply' then
    if v_staff_id is null then raise exception 'staff_id is required'; end if;
    v_lt_id := (p_data->>'leave_type_id')::uuid;
    select * into v_member from public.staff_members_v630 where tenant_id = p_tenant_id and id = v_staff_id;
    if not found then raise exception 'Employee not found'; end if;
    v_loc := coalesce(v_loc, v_member.location_id);
    perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.leave_manage', 'attendance.leave', 'attendance.manage'], v_loc, 'operate');
    if v_reason is null then raise exception 'Reason is required for leave entry'; end if;
    v_leave_days := coalesce(nullif(p_data->>'total_days', '')::numeric, (v_to - v_from) + 1);
    if coalesce((p_data->>'is_half_day')::boolean, false) then v_leave_days := 0.5; end if;

    insert into public.attendance_leave_requests (
      tenant_id, staff_id, location_id, leave_type_id, from_date, to_date, is_half_day, total_days, reason,
      status, requested_by, decided_by, decided_at, decision_note
    ) values (
      p_tenant_id, v_staff_id, v_loc, v_lt_id, v_from, v_to,
      coalesce((p_data->>'is_half_day')::boolean, false), v_leave_days, v_reason,
      case when coalesce((p_data->>'auto_approve')::boolean, true) then 'approved' else 'pending' end,
      auth.uid(),
      case when coalesce((p_data->>'auto_approve')::boolean, true) then auth.uid() else null end,
      case when coalesce((p_data->>'auto_approve')::boolean, true) then now() else null end,
      case when coalesce((p_data->>'auto_approve')::boolean, true) then 'Entered and approved by manager' else null end
    ) returning id into v_id;

    insert into public.attendance_leave_balances (
      tenant_id, staff_id, leave_type_id, leave_year, allocated_days, used_days, pending_days
    ) values (
      p_tenant_id, v_staff_id, v_lt_id, extract(year from v_from)::integer,
      (select annual_allowance from public.attendance_leave_types where id = v_lt_id),
      case when coalesce((p_data->>'auto_approve')::boolean, true) then v_leave_days else 0 end,
      case when coalesce((p_data->>'auto_approve')::boolean, true) then 0 else v_leave_days end
    )
    on conflict (tenant_id, staff_id, leave_type_id, leave_year) do update set
      used_days = public.attendance_leave_balances.used_days + case when coalesce((p_data->>'auto_approve')::boolean, true) then v_leave_days else 0 end,
      pending_days = public.attendance_leave_balances.pending_days + case when coalesce((p_data->>'auto_approve')::boolean, true) then 0 else v_leave_days end,
      updated_at = now();

    if coalesce((p_data->>'auto_approve')::boolean, true) then
      v_day := v_from;
      while v_day <= v_to loop
        perform private.attendance_recalculate_day_v840(p_tenant_id, v_staff_id, v_day);
        v_day := v_day + 1;
      end loop;
    end if;
    perform private.attendance_audit_v840(p_tenant_id, 'attendance_leave', v_id, 'leave.apply', null, p_data, v_loc, v_staff_id);
    return jsonb_build_object('id', v_id, 'saved', true);

  elsif p_action = 'policy_save' then
    perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.settings_manage', 'attendance.manage'], v_loc, 'operate');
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
      location_id = excluded.location_id, policy_name = excluded.policy_name,
      version = public.attendance_policies.version + 1,
      kiosk_only_punching = excluded.kiosk_only_punching, allow_mobile_self_service = excluded.allow_mobile_self_service,
      grace_late_minutes = excluded.grace_late_minutes, grace_early_minutes = excluded.grace_early_minutes,
      half_day_threshold_minutes = excluded.half_day_threshold_minutes, full_day_threshold_minutes = excluded.full_day_threshold_minutes,
      overtime_threshold_minutes = excluded.overtime_threshold_minutes, min_overtime_block_minutes = excluded.min_overtime_block_minutes,
      overtime_requires_approval = excluded.overtime_requires_approval, break_deduction_mode = excluded.break_deduction_mode,
      weekly_off_days = excluded.weekly_off_days, allow_kiosk_offline_qr = excluded.allow_kiosk_offline_qr,
      allow_kiosk_offline_nfc = excluded.allow_kiosk_offline_nfc, max_clock_drift_seconds = excluded.max_clock_drift_seconds,
      effective_from = excluded.effective_from, is_default = excluded.is_default, active = excluded.active,
      updated_by = auth.uid(), updated_at = now();
    perform private.attendance_audit_v840(p_tenant_id, 'attendance_policy', v_id, 'policy.save', null, p_data, v_loc);
    return jsonb_build_object('id', v_id, 'saved', true);

  elsif p_action = 'shift_save' then
    perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.shift_manage', 'attendance.manage'], v_loc, 'operate');
    v_shift_id := coalesce(v_id, gen_random_uuid());
    insert into public.attendance_shifts (
      id, tenant_id, location_id, shift_code, name, shift_type, start_time, end_time,
      split_start_time, split_end_time,
      crosses_midnight, min_working_minutes, half_day_minutes, full_day_minutes,
      grace_late_minutes, grace_early_minutes, overtime_after_minutes, weekly_days, active
    ) values (
      v_shift_id, p_tenant_id, v_loc, upper(trim(p_data->>'shift_code')), trim(p_data->>'name'),
      coalesce(nullif(p_data->>'shift_type', ''), 'general'),
      nullif(p_data->>'start_time', '')::time,
      nullif(p_data->>'end_time', '')::time,
      nullif(p_data->>'split_start_time', '')::time,
      nullif(p_data->>'split_end_time', '')::time,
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
      shift_code = excluded.shift_code, name = excluded.name, shift_type = excluded.shift_type,
      start_time = excluded.start_time, end_time = excluded.end_time,
      split_start_time = excluded.split_start_time, split_end_time = excluded.split_end_time,
      crosses_midnight = excluded.crosses_midnight, min_working_minutes = excluded.min_working_minutes,
      half_day_minutes = excluded.half_day_minutes, full_day_minutes = excluded.full_day_minutes,
      grace_late_minutes = excluded.grace_late_minutes, grace_early_minutes = excluded.grace_early_minutes,
      overtime_after_minutes = excluded.overtime_after_minutes, weekly_days = excluded.weekly_days,
      version = public.attendance_shifts.version + 1, active = excluded.active, updated_by = auth.uid(), updated_at = now();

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
    perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.shift_manage', 'attendance.manage'], v_loc, 'operate');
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
    perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.manage', 'attendance.kiosk_manage'], v_loc, 'operate');
    if v_staff_id is null then raise exception 'staff_id is required'; end if;
    v_token := coalesce(nullif(trim(p_data->>'raw_token'), ''), 'THQATT-' || upper(substr(encode(extensions.gen_random_bytes(12), 'hex'), 1, 20)));
    v_id := gen_random_uuid();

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
    perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.manage', 'attendance.kiosk_manage'], v_loc, 'operate');
    update public.attendance_credentials
    set status = 'revoked', revoked_at = now(), revoked_by = auth.uid(),
        revocation_reason = coalesce(nullif(trim(p_data->>'reason'), ''), 'Revoked by manager'),
        updated_at = now()
    where tenant_id = p_tenant_id and id = v_id;
    perform private.attendance_audit_v840(p_tenant_id, 'attendance_credential', v_id, 'credential.revoke', null, p_data, v_loc, v_staff_id);
    return jsonb_build_object('revoked', true);

  elsif p_action = 'biometric_enroll' then
    perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.manage', 'attendance.kiosk_manage'], v_loc, 'operate');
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
    perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.manage', 'attendance.kiosk_manage'], v_loc, 'operate');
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
    -- Tighten: require explicit correction permission (read-only viewers cannot mutate via workspace)
    perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.correction_submit', 'attendance.correction_approve', 'attendance.manage'], v_loc, 'operate');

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
    perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.correction_approve', 'attendance.approve'], v_corr.location_id, 'operate');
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
          event_timestamp, verification_result, notes, created_by, audit_metadata
        ) values (
          p_tenant_id, v_corr.location_id, v_corr.staff_id, gen_random_uuid(), 'CHECK_IN',
          'manual_correction', v_corr.requested_check_in, 'manager_approved', v_corr.reason, auth.uid(),
          jsonb_build_object('correction_id', v_corr.id, 'approved_by', auth.uid())
        );
      end if;

      if v_corr.requested_check_out is not null then
        insert into public.attendance_events (
          tenant_id, location_id, staff_id, event_uuid, event_type, registration_method,
          event_timestamp, verification_result, notes, created_by, audit_metadata
        ) values (
          p_tenant_id, v_corr.location_id, v_corr.staff_id, gen_random_uuid(), 'CHECK_OUT',
          'manual_correction', v_corr.requested_check_out, 'manager_approved', v_corr.reason, auth.uid(),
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
      elsif v_corr.request_kind = 'status_override' and v_corr.requested_status is not null then
        update public.attendance_daily_summaries
        set override_status = v_corr.requested_status, override_reason = v_corr.reason, override_by = auth.uid(), override_at = now()
        where tenant_id = p_tenant_id and staff_id = v_corr.staff_id and work_date = v_corr.work_date;
        perform private.attendance_recalculate_day_v840(p_tenant_id, v_corr.staff_id, v_corr.work_date);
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
    perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.overtime_approve', 'attendance.approve'], v_summary.location_id, 'operate');
    if v_summary.is_locked then raise exception 'Attendance period is finalized and locked'; end if;

    if coalesce((p_data->>'approve')::boolean, false) then
      update public.attendance_daily_summaries
      set approved_overtime_minutes = greatest(0, least(eligible_overtime_minutes, coalesce((p_data->>'approved_minutes')::integer, eligible_overtime_minutes))),
          overtime_approval_status = 'approved', updated_at = now()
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
    perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.settings_manage', 'attendance.manage'], p_location_id, 'operate');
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
      name = excluded.name, is_paid = excluded.is_paid, annual_allowance = excluded.annual_allowance,
      requires_approval = excluded.requires_approval, active = excluded.active;
    return jsonb_build_object('id', v_id, 'saved', true);

  elsif p_action = 'leave_decide' then
    select * into v_leave from public.attendance_leave_requests
    where tenant_id = p_tenant_id and id = v_id for update;
    if not found then raise exception 'Leave request not found'; end if;
    perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.leave_manage', 'attendance.leave'], v_leave.location_id, 'operate');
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
    perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.settings_manage', 'attendance.manage'], v_loc, 'operate');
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
      holiday_date = excluded.holiday_date, name = excluded.name,
      holiday_type = excluded.holiday_type, is_paid = excluded.is_paid, active = excluded.active;
    perform private.attendance_audit_v840(p_tenant_id, 'attendance_holiday', v_id, 'holiday.save', null, p_data, v_loc);
    return jsonb_build_object('id', v_id, 'saved', true);

  elsif p_action = 'holiday_delete' then
    perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.settings_manage', 'attendance.manage'], v_loc, 'operate');
    update public.attendance_holidays set active = false where tenant_id = p_tenant_id and id = v_id;
    perform private.attendance_audit_v840(p_tenant_id, 'attendance_holiday', v_id, 'holiday.delete', null, p_data, v_loc);
    return jsonb_build_object('deleted', true);

  elsif p_action = 'recalculate_range' then
    perform private.attendance_assert_any_v840(p_tenant_id, array['attendance.manual_adjust', 'attendance.close', 'attendance.manage'], p_location_id, 'operate');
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
  728,
  'v8.5.1',
  'attendance_phase12_1_acceptance_fixes',
  'Phase 12.1 acceptance fixes: strict audit_list/correction_submit RBAC alignment, multi-session manual punches, break overlap detection, override bounds checks, and regular_hours payroll reconciliation.'
)
on conflict (migration_no) do update set
  applied_at = now(),
  notes = excluded.notes;

commit;

notify pgrst, 'reload schema';
