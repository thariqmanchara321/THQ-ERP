-- ============================================================================
-- Migration: 20261130102000_attendance_workforce_intelligence_v840.sql
-- Mission: Phase 8 Operations Intelligence Workforce Upgrade (Backward-Compatible)
-- Schema release: #723 (v8.4.2)
-- ============================================================================

begin;

create or replace function public.workforce_intelligence_v830(
  p_tenant_id uuid,
  p_location_id uuid default null,
  p_days integer default 30
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_can_view_payroll boolean := false;
  v_period_days integer := coalesce(p_days, 30);
  v_from_ts timestamptz;
  v_from_date date;
  v_to_date date := current_date;

  v_total_staff integer := 0;
  v_active_staff integer := 0;
  v_inactive_staff integer := 0;
  v_staff_by_role jsonb := '[]'::jsonb;
  v_staff_by_department jsonb := '[]'::jsonb;

  v_use_v840 boolean := false;
  v_total_attendance_records integer := 0;
  v_present_count integer := 0;
  v_half_day_count integer := 0;
  v_absent_count integer := 0;
  v_paid_leave_count integer := 0;
  v_unpaid_leave_count integer := 0;
  v_late_count integer := 0;
  v_missing_punch_count integer := 0;
  v_total_regular_hours numeric := 0.0;
  v_total_overtime_hours numeric := 0.0;
  v_attendance_rate_pct numeric := 100.0;
  v_absence_rate_pct numeric := 0.0;
  v_leave_rate_pct numeric := 0.0;
  v_overtime_ratio_pct numeric := 0.0;
  v_daily_attendance_trends jsonb := '[]'::jsonb;

  v_total_shifts integer := 0;
  v_open_shifts integer := 0;
  v_closed_shifts integer := 0;
  v_avg_shift_hours numeric := 0.0;
  v_shift_discrepancy_count integer := 0;
  v_daily_shifts jsonb := '[]'::jsonb;

  v_total_sales integer := 0;
  v_avg_txns_per_staff_day numeric := 0.0;
  v_peak_demand_hours jsonb := '[]'::jsonb;
  v_total_pos integer := 0;
  v_total_transfers integer := 0;

  v_gross_workforce_earnings numeric := 0.0;
  v_net_workforce_earnings numeric := 0.0;
  v_total_payments_disbursed numeric := 0.0;
  v_earnings_by_kind jsonb := '[]'::jsonb;

  v_branch_benchmarks jsonb := '[]'::jsonb;
  v_kiosk_health jsonb := '{}'::jsonb;
  v_risks jsonb := '[]'::jsonb;
  v_workforce_score numeric := 100.0;
  v_health_status text := 'optimal';
  v_data_freshness jsonb;
begin
  if not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied: caller does not belong to tenant %.', p_tenant_id
      using errcode = '42501';
  end if;

  if p_location_id is not null then
    if not private.erp_document_scope_allowed(p_tenant_id, p_location_id, p_location_id, 'view') then
      raise exception 'Location access denied' using errcode = '42501';
    end if;
  elsif not private.erp_can_view_all_locations(p_tenant_id) then
    raise exception 'Location access denied: cross-location view not authorized' using errcode = '42501';
  end if;

  v_can_view_payroll := private.erp_user_is_owner(p_tenant_id)
    or private.erp_has_permission(p_tenant_id, 'staff.payroll')
    or private.erp_has_permission(p_tenant_id, 'accounting.view')
    or private.erp_has_permission(p_tenant_id, 'reports.view');

  if v_period_days <= 0 then v_period_days := 30; end if;
  v_from_ts := now() - (v_period_days || ' days')::interval;
  v_from_date := v_to_date - (v_period_days || ' days')::interval;

  select
    count(*),
    count(*) filter (where sm.active = true and (sm.left_on is null or sm.left_on >= current_date)),
    count(*) filter (where sm.active = false or (sm.left_on is not null and sm.left_on < current_date))
  into v_total_staff, v_active_staff, v_inactive_staff
  from public.staff_members_v630 sm
  where sm.tenant_id = p_tenant_id
    and (p_location_id is null or sm.location_id = p_location_id);

  select coalesce(jsonb_agg(r), '[]'::jsonb) into v_staff_by_role
  from (
    select coalesce(sm.job_role, 'staff') as job_role, count(*) as count,
      count(*) filter (where sm.active = true) as active_count, sm.wage_basis
    from public.staff_members_v630 sm
    where sm.tenant_id = p_tenant_id and (p_location_id is null or sm.location_id = p_location_id)
    group by sm.job_role, sm.wage_basis
    order by count(*) desc
  ) r;

  select coalesce(jsonb_agg(dp), '[]'::jsonb) into v_staff_by_department
  from (
    select coalesce(nullif(trim(sm.department), ''), 'General') as department,
      count(*) as count,
      count(*) filter (where sm.active = true) as active_count
    from public.staff_members_v630 sm
    where sm.tenant_id = p_tenant_id and (p_location_id is null or sm.location_id = p_location_id)
    group by coalesce(nullif(trim(sm.department), ''), 'General')
    order by count(*) desc
  ) dp;

  -- Prefer v8.4.0 attendance_daily_summaries when records exist in window, else preserve legacy staff_attendance_v630
  select exists (
    select 1 from public.attendance_daily_summaries ds
    where ds.tenant_id = p_tenant_id
      and (p_location_id is null or ds.location_id = p_location_id)
      and ds.work_date >= v_from_date
  ) into v_use_v840;

  if v_use_v840 then
    select
      count(*),
      count(*) filter (where ds.attendance_status = 'present'),
      count(*) filter (where ds.attendance_status = 'half_day'),
      count(*) filter (where ds.attendance_status = 'absent'),
      count(*) filter (where ds.attendance_status = 'paid_leave'),
      count(*) filter (where ds.attendance_status = 'unpaid_leave'),
      count(*) filter (where ds.late_minutes > 0),
      count(*) filter (where ds.attendance_status = 'missing_punch'),
      coalesce(round(sum(ds.net_work_minutes) / 60.0, 1), 0.0),
      coalesce(round(sum(ds.approved_overtime_minutes) / 60.0, 1), 0.0)
    into
      v_total_attendance_records, v_present_count, v_half_day_count, v_absent_count,
      v_paid_leave_count, v_unpaid_leave_count, v_late_count, v_missing_punch_count,
      v_total_regular_hours, v_total_overtime_hours
    from public.attendance_daily_summaries ds
    where ds.tenant_id = p_tenant_id
      and (p_location_id is null or ds.location_id = p_location_id)
      and ds.work_date >= v_from_date;

    select coalesce(jsonb_agg(d), '[]'::jsonb) into v_daily_attendance_trends
    from (
      select
        ds.work_date,
        count(*) filter (where ds.attendance_status = 'present') as present,
        count(*) filter (where ds.attendance_status = 'half_day') as half_day,
        count(*) filter (where ds.attendance_status = 'absent') as absent,
        count(*) filter (where ds.attendance_status in ('paid_leave', 'unpaid_leave')) as on_leave,
        count(*) filter (where ds.late_minutes > 0) as late_arrivals,
        coalesce(round(sum(ds.net_work_minutes) / 60.0, 1), 0.0) as regular_hours,
        coalesce(round(sum(ds.approved_overtime_minutes) / 60.0, 1), 0.0) as overtime_hours
      from public.attendance_daily_summaries ds
      where ds.tenant_id = p_tenant_id
        and (p_location_id is null or ds.location_id = p_location_id)
        and ds.work_date >= v_from_date
      group by ds.work_date
      order by ds.work_date asc
      limit 30
    ) d;
  else
    select
      count(*),
      count(*) filter (where att.status = 'present'),
      count(*) filter (where att.status = 'half_day'),
      count(*) filter (where att.status = 'absent'),
      count(*) filter (where att.status = 'paid_leave'),
      count(*) filter (where att.status = 'unpaid_leave'),
      coalesce(round(sum(att.hours), 1), 0.0),
      coalesce(round(sum(att.overtime_hours), 1), 0.0)
    into
      v_total_attendance_records, v_present_count, v_half_day_count, v_absent_count,
      v_paid_leave_count, v_unpaid_leave_count, v_total_regular_hours, v_total_overtime_hours
    from public.staff_attendance_v630 att
    where att.tenant_id = p_tenant_id
      and (p_location_id is null or att.location_id = p_location_id)
      and att.work_date >= v_from_date;

    select coalesce(jsonb_agg(d), '[]'::jsonb) into v_daily_attendance_trends
    from (
      select
        att.work_date,
        count(*) filter (where att.status = 'present') as present,
        count(*) filter (where att.status = 'half_day') as half_day,
        count(*) filter (where att.status = 'absent') as absent,
        count(*) filter (where att.status in ('paid_leave', 'unpaid_leave')) as on_leave,
        0 as late_arrivals,
        coalesce(round(sum(att.hours), 1), 0.0) as regular_hours,
        coalesce(round(sum(att.overtime_hours), 1), 0.0) as overtime_hours
      from public.staff_attendance_v630 att
      where att.tenant_id = p_tenant_id
        and (p_location_id is null or att.location_id = p_location_id)
        and att.work_date >= v_from_date
      group by att.work_date
      order by att.work_date asc
      limit 30
    ) d;
  end if;

  if v_total_attendance_records > 0 then
    v_attendance_rate_pct := round(((v_present_count + (0.5 * v_half_day_count)) / v_total_attendance_records::numeric) * 100.0, 1);
    v_absence_rate_pct := round((v_absent_count::numeric / v_total_attendance_records::numeric) * 100.0, 1);
    v_leave_rate_pct := round(((v_paid_leave_count + v_unpaid_leave_count)::numeric / v_total_attendance_records::numeric) * 100.0, 1);
  end if;

  if v_total_regular_hours > 0 then
    v_overtime_ratio_pct := round((v_total_overtime_hours / v_total_regular_hours) * 100.0, 1);
  end if;

  select
    count(*),
    count(*) filter (where cs.status = 'open'),
    count(*) filter (where cs.status = 'closed'),
    coalesce(round(avg(extract(epoch from (coalesce(cs.closed_at, now()) - cs.opened_at))) / 3600.0, 1), 0.0),
    count(*) filter (where abs(coalesce(cs.difference, 0)) > 50.0)
  into v_total_shifts, v_open_shifts, v_closed_shifts, v_avg_shift_hours, v_shift_discrepancy_count
  from public.cashier_shifts cs
  where cs.tenant_id = p_tenant_id
    and (p_location_id is null or cs.location_id = p_location_id)
    and cs.opened_at >= v_from_ts;

  select coalesce(jsonb_agg(s), '[]'::jsonb) into v_daily_shifts
  from (
    select
      cs.opened_at::date as shift_date,
      count(*) as shift_count,
      count(distinct cs.user_id) as active_cashiers,
      coalesce(round(avg(extract(epoch from (coalesce(cs.closed_at, now()) - cs.opened_at))) / 3600.0, 1), 0.0) as avg_duration_hours,
      count(*) filter (where abs(coalesce(cs.difference, 0)) > 50.0) as discrepancies
    from public.cashier_shifts cs
    where cs.tenant_id = p_tenant_id
      and (p_location_id is null or cs.location_id = p_location_id)
      and cs.opened_at >= v_from_ts
    group by cs.opened_at::date
    order by cs.opened_at::date asc
    limit 30
  ) s;

  select count(*) into v_total_sales from public.sales s
  where s.tenant_id = p_tenant_id and s.created_at >= v_from_ts and s.status in ('completed', 'posted');

  select count(*) into v_total_pos from public.purchase_orders_v480 po
  where po.tenant_id = p_tenant_id and (p_location_id is null or po.location_id = p_location_id) and po.created_at >= v_from_ts;

  select count(*) into v_total_transfers from public.stock_transfers st
  where st.tenant_id = p_tenant_id and (p_location_id is null or st.from_location_id = p_location_id or st.to_location_id = p_location_id) and st.created_at >= v_from_ts;

  if v_active_staff > 0 and v_period_days > 0 then
    v_avg_txns_per_staff_day := round(v_total_sales::numeric / (v_active_staff * v_period_days)::numeric, 1);
  end if;

  select coalesce(jsonb_agg(ph), '[]'::jsonb) into v_peak_demand_hours
  from (
    select extract(hour from s.created_at)::integer as hour_of_day, count(*) as sales_transactions
    from public.sales s
    where s.tenant_id = p_tenant_id and s.created_at >= v_from_ts and s.status in ('completed', 'posted')
    group by extract(hour from s.created_at)
    order by count(*) desc
    limit 6
  ) ph;

  if v_can_view_payroll then
    select coalesce(round(sum(se.gross_amount), 2), 0.0), coalesce(round(sum(se.amount), 2), 0.0)
    into v_gross_workforce_earnings, v_net_workforce_earnings
    from public.staff_earnings_v630 se
    where se.tenant_id = p_tenant_id and (p_location_id is null or se.location_id = p_location_id) and se.earning_date >= v_from_date;

    select coalesce(round(sum(sp.amount), 2), 0.0) into v_total_payments_disbursed
    from public.staff_payments_v630 sp
    where sp.tenant_id = p_tenant_id and (p_location_id is null or sp.location_id = p_location_id) and sp.payment_date >= v_from_date;

    select coalesce(jsonb_agg(k), '[]'::jsonb) into v_earnings_by_kind
    from (
      select se.kind, count(*) as count,
        coalesce(round(sum(se.gross_amount), 2), 0.0) as gross_amount,
        coalesce(round(sum(se.amount), 2), 0.0) as net_amount
      from public.staff_earnings_v630 se
      where se.tenant_id = p_tenant_id and (p_location_id is null or se.location_id = p_location_id) and se.earning_date >= v_from_date
      group by se.kind order by sum(se.gross_amount) desc
    ) k;
  end if;

  select jsonb_build_object(
    'active_kiosks', count(*) filter (where d.status = 'active'),
    'online_kiosks', count(*) filter (where d.status = 'active' and d.last_heartbeat_at >= now() - interval '15 minutes'),
    'revoked_kiosks', count(*) filter (where d.status = 'revoked')
  ) into v_kiosk_health
  from public.attendance_devices d
  where d.tenant_id = p_tenant_id and (p_location_id is null or d.location_id = p_location_id);

  select coalesce(jsonb_agg(bb), '[]'::jsonb) into v_branch_benchmarks
  from (
    select
      loc.id as location_id,
      loc.name as location_name,
      loc.location_code as location_code,
      count(distinct sm.id) filter (where sm.active = true) as staff_count,
      count(distinct ds.id) as attendance_records,
      case
        when count(distinct ds.id) > 0 then
          round(((count(distinct ds.id) filter (where ds.attendance_status = 'present') + 0.5 * count(distinct ds.id) filter (where ds.attendance_status = 'half_day')) / count(distinct ds.id)::numeric) * 100.0, 1)
        else 100.0
      end as attendance_rate_pct,
      coalesce(round(sum(ds.net_work_minutes) / 60.0, 1), 0.0) as regular_hours,
      coalesce(round(sum(ds.approved_overtime_minutes) / 60.0, 1), 0.0) as overtime_hours,
      count(distinct cs.id) as cashier_shifts_count,
      case when (count(distinct ds.id) + count(distinct cs.id)) >= 5 then 'sufficient' else 'low_volume' end as data_sufficiency
    from public.business_locations loc
    left join public.staff_members_v630 sm on sm.location_id = loc.id
    left join public.attendance_daily_summaries ds on ds.location_id = loc.id and ds.work_date >= v_from_date
    left join public.cashier_shifts cs on cs.location_id = loc.id and cs.opened_at >= v_from_ts
    where loc.tenant_id = p_tenant_id and loc.active = true
      and (p_location_id is null or loc.id = p_location_id)
    group by loc.id, loc.name, loc.location_code
    order by loc.name asc
  ) bb;

  -- Deterministic Risks
  if v_active_staff > 0 and v_total_attendance_records >= 5 and (v_attendance_rate_pct < 75.0 or v_absence_rate_pct > 20.0) then
    v_risks := v_risks || jsonb_build_object(
      'rule_code', 'WF_ATTENDANCE_COVERAGE_DROP',
      'affected_process', 'workforce_attendance',
      'severity', case when v_attendance_rate_pct < 60.0 then 'critical' else 'warning' end,
      'title', 'Significant Drop in Workforce Attendance Coverage',
      'description', 'Attendance coverage rate contracted to ' || v_attendance_rate_pct || '% (Absence rate: ' || v_absence_rate_pct || '%).',
      'recommendation', 'Review branch staffing coverage and arrange relief coverage if required.',
      'route', '/attendance',
      'evidence', jsonb_build_object('attendance_rate_pct', v_attendance_rate_pct, 'absence_rate_pct', v_absence_rate_pct, 'absent_count', v_absent_count)
    );
  end if;

  if v_missing_punch_count >= 3 then
    v_risks := v_risks || jsonb_build_object(
      'rule_code', 'WF_MISSING_PUNCH_BACKLOG',
      'affected_process', 'workforce_attendance',
      'severity', 'warning',
      'title', 'Unresolved Missing Kiosk Punches',
      'description', v_missing_punch_count || ' attendance records have missing check-in/check-out punches awaiting manager resolution.',
      'recommendation', 'Review and resolve missing punches in the Attendance Corrections queue before period closing.',
      'route', '/attendance',
      'evidence', jsonb_build_object('missing_punches_count', v_missing_punch_count)
    );
  end if;

  if v_total_regular_hours >= 40.0 and v_overtime_ratio_pct > 25.0 then
    v_risks := v_risks || jsonb_build_object(
      'rule_code', 'WF_OVERTIME_SPIKE',
      'affected_process', 'workforce_overtime',
      'severity', 'warning',
      'title', 'Unusual Growth in Recorded Overtime Hours',
      'description', 'Overtime hours reached ' || v_total_overtime_hours || ' hrs (' || v_overtime_ratio_pct || '% of regular operating hours).',
      'recommendation', 'Evaluate workload drivers and shift scheduling balance.',
      'route', '/attendance',
      'evidence', jsonb_build_object('total_overtime_hours', v_total_overtime_hours, 'overtime_ratio_pct', v_overtime_ratio_pct)
    );
  end if;

  v_workforce_score := 100.0;
  if v_active_staff > 0 and v_total_attendance_records >= 5 and v_attendance_rate_pct < 85.0 then
    v_workforce_score := v_workforce_score - least(25.0, (85.0 - v_attendance_rate_pct) * 0.8);
  end if;
  if v_overtime_ratio_pct > 20.0 then
    v_workforce_score := v_workforce_score - least(15.0, (v_overtime_ratio_pct - 20.0) * 0.5);
  end if;
  if v_missing_punch_count > 0 then
    v_workforce_score := v_workforce_score - least(10.0, v_missing_punch_count * 1.5);
  end if;
  v_workforce_score := round(least(100.0, greatest(15.0, v_workforce_score)), 1);

  v_health_status := case
    when v_workforce_score >= 90.0 then 'optimal'
    when v_workforce_score >= 75.0 then 'acceptable'
    when v_workforce_score >= 50.0 then 'needs_attention'
    else 'critical_delay'
  end;

  v_data_freshness := jsonb_build_object(
    'as_of', now(),
    'evaluated_days', v_period_days,
    'attendance_source', case when v_use_v840 then 'attendance_daily_summaries' else 'staff_attendance_v630' end,
    'total_staff_evaluated', v_total_staff,
    'total_attendance_evaluated', v_total_attendance_records,
    'total_shifts_evaluated', v_total_shifts,
    'total_sales_evaluated', v_total_sales
  );

  return jsonb_build_object(
    'tenant_id', p_tenant_id,
    'location_id', p_location_id,
    'can_view_payroll', v_can_view_payroll,
    'summary', jsonb_build_object(
      'overall_workforce_score', v_workforce_score,
      'health_status', v_health_status,
      'active_workforce_count', v_active_staff,
      'attendance_rate_pct', v_attendance_rate_pct,
      'total_recorded_hours', v_total_regular_hours,
      'total_overtime_hours', v_total_overtime_hours,
      'overtime_ratio_pct', v_overtime_ratio_pct,
      'late_arrivals_count', v_late_count,
      'missing_punches_count', v_missing_punch_count,
      'active_risks_count', jsonb_array_length(v_risks)
    ),
    'workforce_availability', jsonb_build_object(
      'total_staff', v_total_staff,
      'active_staff', v_active_staff,
      'inactive_staff', v_inactive_staff,
      'by_role', v_staff_by_role,
      'by_department', v_staff_by_department
    ),
    'attendance_intelligence', jsonb_build_object(
      'total_records', v_total_attendance_records,
      'present_count', v_present_count,
      'half_day_count', v_half_day_count,
      'absent_count', v_absent_count,
      'paid_leave_count', v_paid_leave_count,
      'unpaid_leave_count', v_unpaid_leave_count,
      'late_arrivals_count', v_late_count,
      'missing_punches_count', v_missing_punch_count,
      'attendance_rate_pct', v_attendance_rate_pct,
      'absence_rate_pct', v_absence_rate_pct,
      'leave_rate_pct', v_leave_rate_pct,
      'daily_trends', v_daily_attendance_trends
    ),
    'kiosk_health', v_kiosk_health,
    'shift_staffing', jsonb_build_object(
      'total_shifts', v_total_shifts,
      'open_shifts', v_open_shifts,
      'closed_shifts', v_closed_shifts,
      'avg_shift_hours', v_avg_shift_hours,
      'discrepancy_count', v_shift_discrepancy_count,
      'daily_shifts', v_daily_shifts
    ),
    'capacity_demand', jsonb_build_object(
      'avg_txns_per_staff_day', v_avg_txns_per_staff_day,
      'peak_demand_hours', v_peak_demand_hours,
      'workload_distribution', jsonb_build_object(
        'sales_transactions', v_total_sales,
        'purchase_orders', v_total_pos,
        'stock_transfers', v_total_transfers
      )
    ),
    'overtime_cost', jsonb_build_object(
      'can_view_payroll', v_can_view_payroll,
      'total_regular_hours', v_total_regular_hours,
      'total_overtime_hours', v_total_overtime_hours,
      'overtime_ratio_pct', v_overtime_ratio_pct,
      'gross_workforce_earnings', v_gross_workforce_earnings,
      'net_workforce_earnings', v_net_workforce_earnings,
      'total_payments_disbursed', v_total_payments_disbursed,
      'earnings_by_kind', v_earnings_by_kind
    ),
    'branch_benchmarks', v_branch_benchmarks,
    'risks', v_risks,
    'data_freshness', v_data_freshness
  );
end;
$$;

insert into public.thq_schema_releases (migration_no, schema_version, release_name, notes)
values (
  723,
  'v8.4.2',
  'attendance_workforce_intelligence',
  'Phase 8 Operations Intelligence integration for attendance summaries, late/missing punch signals, department staffing, and kiosk health.'
)
on conflict (migration_no) do update set
  applied_at = now(),
  notes = excluded.notes;

commit;

notify pgrst, 'reload schema';
