-- ============================================================================
-- Migration: 20261207154000_four_pillars_oi_contract_harmonization.sql
-- Purpose: THQ ERP Four-Pillar Ecosystem — Release 2 (Workstream C)
--          1. Fix operations_intelligence_summary_v830 key & status drift
--          2. Fix expense_intelligence_v830 v_anomalies overwrite + aliases
--          3. Fix erp_intelligence_action_centre_v830 ('unresolved', engine
--             alias, total_impacted_amount)
--          4. Harden delete_business_simulation_v830 tenant guard & expand
--             simulate_business_scenario_v830 with real DB baselines and
--             all 10 What-If scenarios (read-only isolation preserved).
-- Schema release: #740 (v8.7.0)
-- ============================================================================

begin;

-- 1. Harmonized Operations Intelligence Summary (v8.3.0)
create or replace function public.operations_intelligence_summary_v830(
  p_tenant_id uuid,
  p_location_id uuid default null::uuid,
  p_days integer default 30
)
returns jsonb
language plpgsql stable security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_days integer := greatest(1, least(coalesce(p_days, 30), 365));
  v_from date := current_date - (v_days - 1);
  v_sales numeric := 0;
  v_returns numeric := 0;
  v_cost numeric := 0;
  v_order_count bigint := 0;
  v_expenses numeric := 0;
  v_inventory_val numeric := 0;
  v_low_stock bigint := 0;
  v_out_of_stock bigint := 0;
  v_dead_stock bigint := 0;
  v_overstock bigint := 0;
  v_total_variants bigint := 0;
  v_receivable numeric := 0;
  v_overdue_recv numeric := 0;
  v_payable numeric := 0;
  v_overdue_pay numeric := 0;
  v_aov numeric := 0;
  v_unresolved_insights bigint := 0;
  v_critical_insights bigint := 0;
  v_pending_actions bigint := 0;
  v_pipeline jsonb := '{}'::jsonb;
  v_hourly jsonb := '[]'::jsonb;
  v_top_products jsonb := '[]'::jsonb;
  v_can_view_cost boolean := false;
  v_gross_profit numeric;
  v_gross_margin numeric;
  v_net_profit numeric;
begin
  if not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;

  perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');

  v_can_view_cost := private.erp_user_is_owner(p_tenant_id)
    or private.erp_has_permission(p_tenant_id, 'inventory.view_cost')
    or private.erp_has_permission(p_tenant_id, 'inventory.manage');

  select coalesce(sum(s.grand_total), 0), coalesce(sum(s.cost_total), 0), count(*)
    into v_sales, v_cost, v_order_count
  from public.sales s
  left join public.document_origins o on o.tenant_id = s.tenant_id and o.entity_type = 'sale' and o.entity_id = s.id
  where s.tenant_id = p_tenant_id
    and s.sale_date between v_from and current_date
    and coalesce(s.status, '') not in ('void', 'cancelled')
    and (p_location_id is null or o.location_id = p_location_id)
    and private.erp_document_scope_allowed(p_tenant_id, o.location_id, p_location_id, 'view');

  select coalesce(sum(r.grand_total), 0)
    into v_returns
  from public.sales_returns r
  where r.tenant_id = p_tenant_id
    and r.return_date between v_from and current_date
    and r.refund_status <> 'waived'
    and (p_location_id is null or r.location_id = p_location_id)
    and private.erp_document_scope_allowed(p_tenant_id, r.location_id, p_location_id, 'view');

  if v_order_count > 0 then
    v_aov := round((v_sales - v_returns) / v_order_count, 2);
  end if;

  select coalesce(sum(e.total_amount), 0)
    into v_expenses
  from public.expenses e
  left join public.document_origins o on o.tenant_id = e.tenant_id and o.entity_type = 'expense' and o.entity_id = e.id
  where e.tenant_id = p_tenant_id
    and e.expense_date between v_from and current_date
    and e.status = 'posted'
    and (p_location_id is null or o.location_id = p_location_id)
    and private.erp_document_scope_allowed(p_tenant_id, o.location_id, p_location_id, 'view');

  select
    count(*) filter (where status = 'low_stock'),
    count(*) filter (where status = 'out_of_stock'),
    count(*) filter (where status = 'dead_stock'),
    count(*) filter (where status = 'overstock'),
    count(*),
    coalesce(sum(stock_value), 0)
  into v_low_stock, v_out_of_stock, v_dead_stock, v_overstock, v_total_variants, v_inventory_val
  from public.inventory_intelligence_v830(p_tenant_id, p_location_id, v_days, '', 5000);

  select
    coalesce(sum(total_outstanding), 0),
    coalesce(sum(days_1_30 + days_31_60 + days_61_90 + days_90_plus), 0)
  into v_receivable, v_overdue_recv
  from public.customer_credit_intelligence_v480(p_tenant_id, p_location_id, '', 5000);

  select
    coalesce(sum(total_outstanding), 0),
    coalesce(sum(days_1_30 + days_31_60 + days_61_90 + days_90_plus), 0)
  into v_payable, v_overdue_pay
  from public.supplier_payables_intelligence_v480(p_tenant_id, p_location_id, '', 5000);

  v_pipeline := coalesce(public.operations_pipeline_v489(p_tenant_id, p_location_id), '{}'::jsonb);

  select count(*), count(*) filter (where severity = 'critical')
    into v_unresolved_insights, v_critical_insights
  from public.erp_intelligence_insights
  where tenant_id = p_tenant_id
    and status in ('new', 'new_insight', 'under_review', 'acknowledged', 'in_progress', 'reopened', 'escalated')
    and (p_location_id is null or location_id is null or location_id = p_location_id)
    and (location_id is null or private.erp_document_scope_allowed(p_tenant_id, location_id, p_location_id, 'view'));

  select count(*)
    into v_pending_actions
  from public.erp_intelligence_actions
  where tenant_id = p_tenant_id
    and status = 'pending_approval'
    and (p_location_id is null or location_id is null or location_id = p_location_id);

  select coalesce(jsonb_agg(to_jsonb(tp)), '[]'::jsonb)
  into v_top_products
  from (
    select pr.name as product_name, pv.name as variant_name, pv.sku, sum(si.quantity) as quantity_sold,
      sum(si.quantity) as units_sold, round(sum(si.line_total), 2) as revenue,
      case when v_can_view_cost then round(sum(si.gross_profit), 2) else null end as profit
    from public.sale_items si
    join public.sales s on s.id = si.sale_id
    join public.product_variants pv on pv.id = si.variant_id
    join public.products pr on pr.id = pv.product_id
    left join public.document_origins o on o.tenant_id = s.tenant_id and o.entity_type = 'sale' and o.entity_id = s.id
    where s.tenant_id = p_tenant_id
      and s.sale_date between v_from and current_date
      and coalesce(s.status, '') not in ('void', 'cancelled')
      and (p_location_id is null or o.location_id = p_location_id)
      and private.erp_document_scope_allowed(p_tenant_id, o.location_id, p_location_id, 'view')
    group by pr.name, pv.name, pv.sku
    order by revenue desc
    limit 10
  ) tp;

  select coalesce(jsonb_agg(to_jsonb(hd)), '[]'::jsonb)
  into v_hourly
  from (
    select extract(hour from s.created_at)::int as hour, count(*) as count, round(sum(s.grand_total), 2) as total
    from public.sales s
    left join public.document_origins o on o.tenant_id = s.tenant_id and o.entity_type = 'sale' and o.entity_id = s.id
    where s.tenant_id = p_tenant_id
      and s.sale_date between v_from and current_date
      and coalesce(s.status, '') not in ('void', 'cancelled')
      and (p_location_id is null or o.location_id = p_location_id)
      and private.erp_document_scope_allowed(p_tenant_id, o.location_id, p_location_id, 'view')
    group by extract(hour from s.created_at)
    order by hour
  ) hd;

  v_gross_profit := case when v_can_view_cost then round(v_sales - v_returns - v_cost, 2) else null end;
  v_gross_margin := case when v_can_view_cost and v_sales > 0 then round(((v_sales - v_returns) - v_cost) / v_sales * 100, 2) else null end;
  v_net_profit := case when v_can_view_cost then round(v_sales - v_returns - v_cost - v_expenses, 2) else null end;

  return jsonb_build_object(
    'from_date', v_from::text,
    'to_date', current_date::text,
    'gross_sales', round(v_sales, 2),
    'sales_returns', round(v_returns, 2),
    'net_sales', round(v_sales - v_returns, 2),
    'order_count', v_order_count,
    'average_order_value', v_aov,
    'cogs', case when v_can_view_cost then round(v_cost, 2) else null end,
    'gross_profit', v_gross_profit,
    'gross_margin', v_gross_margin,
    'gross_margin_pct', v_gross_margin,
    'operating_expenses', round(v_expenses, 2),
    'expenses', round(v_expenses, 2),
    'net_profit', v_net_profit,
    'net_operating_profit', v_net_profit,
    'stock_value', case when v_can_view_cost then round(v_inventory_val, 2) else null end,
    'inventory_value', case when v_can_view_cost then round(v_inventory_val, 2) else null end,
    'total_variants', v_total_variants,
    'total_monitored_variants', v_total_variants,
    'low_stock_count', v_low_stock,
    'low_stock', v_low_stock,
    'out_of_stock_count', v_out_of_stock,
    'out_of_stock', v_out_of_stock,
    'dead_stock_count', v_dead_stock,
    'dead_stock', v_dead_stock,
    'overstock_count', v_overstock,
    'overstock', v_overstock,
    'total_receivable', round(v_receivable, 2),
    'receivables', round(v_receivable, 2),
    'overdue_receivable', round(v_overdue_recv, 2),
    'overdue_receivables', round(v_overdue_recv, 2),
    'total_payable', round(v_payable, 2),
    'payables', round(v_payable, 2),
    'overdue_payable', round(v_overdue_pay, 2),
    'overdue_payables', round(v_overdue_pay, 2),
    'unresolved_insights', v_unresolved_insights,
    'unresolved_insights_count', v_unresolved_insights,
    'critical_insights', v_critical_insights,
    'critical_insights_count', v_critical_insights,
    'pending_actions', v_pending_actions,
    'pending_actions_count', v_pending_actions,
    'pipeline', v_pipeline,
    'hourly_distribution', v_hourly,
    'top_products', v_top_products,
    'cost_visible', v_can_view_cost
  ) || v_pipeline;
end;
$$;

-- 2. Expense Intelligence Anomaly Overwrite Fix & Alias Compat
create or replace function public.expense_intelligence_v830(
  p_tenant_id uuid,
  p_location_id uuid default null,
  p_days int default 30,
  p_query text default ''
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_can_view_cost boolean := false;
  v_period_days int;
  v_to date := current_date;
  v_from date;
  v_prev_to date;
  v_prev_from date;
  v_curr_total numeric := 0;
  v_curr_count int := 0;
  v_prev_total numeric := 0;
  v_prev_count int := 0;
  v_growth_pct numeric := 0;
  v_avg_daily numeric := 0;
  v_avg_txn numeric := 0;
  v_categories jsonb := '[]'::jsonb;
  v_daily_trends jsonb := '[]'::jsonb;
  v_locations jsonb := '[]'::jsonb;
  v_top_payees jsonb := '[]'::jsonb;
  v_recurring jsonb := '[]'::jsonb;
  v_anomalies jsonb := '[]'::jsonb;
  v_dupe_anoms jsonb := '[]'::jsonb;
  v_active_categories_count int := 0;
  r record;
begin
  if not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');

  v_can_view_cost := private.erp_user_is_owner(p_tenant_id)
    or private.erp_has_permission(p_tenant_id, 'inventory.view_cost')
    or private.erp_has_permission(p_tenant_id, 'accounting.view')
    or private.erp_has_permission(p_tenant_id, 'reports.view')
    or private.erp_has_permission(p_tenant_id, 'inventory.manage');

  v_period_days := greatest(1, least(coalesce(p_days, 30), 365));
  v_from := v_to - v_period_days + 1;
  v_prev_to := v_from - 1;
  v_prev_from := v_prev_to - v_period_days + 1;

  select coalesce(sum(e.total_amount), 0), count(e.id)
  into v_curr_total, v_curr_count
  from public.expenses e
  left join public.document_origins oe on oe.tenant_id = e.tenant_id and oe.entity_type = 'expense' and oe.entity_id = e.id
  where e.tenant_id = p_tenant_id and e.status = 'posted' and e.expense_date between v_from and v_to
    and private.erp_document_scope_allowed(p_tenant_id, oe.location_id, p_location_id, 'view')
    and (p_query = '' or e.payee ilike '%' || p_query || '%' or e.description ilike '%' || p_query || '%');

  select coalesce(sum(e.total_amount), 0), count(e.id)
  into v_prev_total, v_prev_count
  from public.expenses e
  left join public.document_origins oe on oe.tenant_id = e.tenant_id and oe.entity_type = 'expense' and oe.entity_id = e.id
  where e.tenant_id = p_tenant_id and e.status = 'posted' and e.expense_date between v_prev_from and v_prev_to
    and private.erp_document_scope_allowed(p_tenant_id, oe.location_id, p_location_id, 'view')
    and (p_query = '' or e.payee ilike '%' || p_query || '%' or e.description ilike '%' || p_query || '%');

  v_growth_pct := case when v_prev_total > 0 then round(((v_curr_total - v_prev_total) / v_prev_total) * 100, 2) else 0 end;
  v_avg_daily := case when v_period_days > 0 then round(v_curr_total / v_period_days, 2) else 0 end;
  v_avg_txn := case when v_curr_count > 0 then round(v_curr_total / v_curr_count, 2) else 0 end;

  with curr_cat as (
    select ec.id as cat_id, coalesce(ec.name, 'Uncategorized') as cat_name, sum(e.total_amount) as total_amt, count(e.id) as cnt
    from public.expenses e
    left join public.expense_categories ec on ec.id = e.category_id
    left join public.document_origins oe on oe.tenant_id = e.tenant_id and oe.entity_type = 'expense' and oe.entity_id = e.id
    where e.tenant_id = p_tenant_id and e.status = 'posted' and e.expense_date between v_from and v_to
      and private.erp_document_scope_allowed(p_tenant_id, oe.location_id, p_location_id, 'view')
      and (p_query = '' or e.payee ilike '%' || p_query || '%' or e.description ilike '%' || p_query || '%')
    group by ec.id, ec.name
  ), prev_cat as (
    select ec.id as cat_id, sum(e.total_amount) as prev_total_amt
    from public.expenses e
    left join public.expense_categories ec on ec.id = e.category_id
    left join public.document_origins oe on oe.tenant_id = e.tenant_id and oe.entity_type = 'expense' and oe.entity_id = e.id
    where e.tenant_id = p_tenant_id and e.status = 'posted' and e.expense_date between v_prev_from and v_prev_to
      and private.erp_document_scope_allowed(p_tenant_id, oe.location_id, p_location_id, 'view')
    group by ec.id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'category_id', c.cat_id,
    'category_name', c.cat_name,
    'total_amount', round(c.total_amt, 2),
    'expense_count', c.cnt,
    'share_pct', case when v_curr_total > 0 then round((c.total_amt / v_curr_total) * 100, 2) else 0 end,
    'prior_amount', round(coalesce(p.prev_total_amt, 0), 2),
    'growth_pct', case when coalesce(p.prev_total_amt, 0) > 0 then round(((c.total_amt - p.prev_total_amt) / p.prev_total_amt) * 100, 2) else 0 end
  ) order by c.total_amt desc), '[]'::jsonb), count(c.cat_id)
  into v_categories, v_active_categories_count
  from curr_cat c left join prev_cat p on p.cat_id = c.cat_id;

  with day_series as (select generate_series(v_from, v_to, '1 day'::interval)::date as day_dt),
  day_expenses as (
    select e.expense_date as day_dt, sum(e.total_amount) as total, count(*) as cnt
    from public.expenses e
    left join public.document_origins oe on oe.tenant_id = e.tenant_id and oe.entity_type = 'expense' and oe.entity_id = e.id
    where e.tenant_id = p_tenant_id and e.status = 'posted' and e.expense_date between v_from and v_to
      and private.erp_document_scope_allowed(p_tenant_id, oe.location_id, p_location_id, 'view')
      and (p_query = '' or e.payee ilike '%' || p_query || '%' or e.description ilike '%' || p_query || '%')
    group by e.expense_date
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'day_date', ds.day_dt::text, 'date', ds.day_dt::text,
    'label', to_char(ds.day_dt, 'Dy, Mon DD'),
    'amount', round(coalesce(de.total, 0), 2),
    'expense_amount', round(coalesce(de.total, 0), 2),
    'transaction_count', coalesce(de.cnt, 0)
  ) order by ds.day_dt), '[]'::jsonb)
  into v_daily_trends from day_series ds left join day_expenses de on de.day_dt = ds.day_dt;

  with loc_agg as (
    select oe.location_id, coalesce(bl.name, 'Default Location') as location_name, sum(e.total_amount) as total, count(e.id) as cnt
    from public.expenses e
    left join public.document_origins oe on oe.tenant_id = e.tenant_id and oe.entity_type = 'expense' and oe.entity_id = e.id
    left join public.business_locations bl on bl.id = oe.location_id and bl.tenant_id = e.tenant_id
    where e.tenant_id = p_tenant_id and e.status = 'posted' and e.expense_date between v_from and v_to
      and private.erp_document_scope_allowed(p_tenant_id, oe.location_id, p_location_id, 'view')
    group by oe.location_id, bl.name
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'location_id', location_id, 'location_name', location_name,
    'total_amount', round(total, 2), 'total_spend', round(total, 2),
    'expense_count', cnt, 'transaction_count', cnt,
    'share_pct', case when v_curr_total > 0 then round((total / v_curr_total) * 100, 2) else 0 end
  ) order by total desc), '[]'::jsonb)
  into v_locations from loc_agg;

  with payee_agg as (
    select coalesce(nullif(trim(e.payee), ''), 'Unknown Payee') as payee_name, sum(e.total_amount) as total, count(*) as cnt, max(e.expense_date)::text as latest_dt
    from public.expenses e
    left join public.document_origins oe on oe.tenant_id = e.tenant_id and oe.entity_type = 'expense' and oe.entity_id = e.id
    where e.tenant_id = p_tenant_id and e.status = 'posted' and e.expense_date between v_from and v_to
      and private.erp_document_scope_allowed(p_tenant_id, oe.location_id, p_location_id, 'view')
      and (p_query = '' or e.payee ilike '%' || p_query || '%' or e.description ilike '%' || p_query || '%')
    group by coalesce(nullif(trim(e.payee), ''), 'Unknown Payee')
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'payee', payee_name, 'total_amount', round(total, 2), 'total_spend', round(total, 2),
    'expense_count', cnt, 'transaction_count', cnt,
    'share_pct', case when v_curr_total > 0 then round((total / v_curr_total) * 100, 2) else 0 end,
    'latest_date', latest_dt
  ) order by total desc), '[]'::jsonb)
  into v_top_payees from payee_agg;

  with rec_payees as (
    select e.payee, coalesce(ec.name, 'General') as category_name, count(*) as occurrence_count,
      round(avg(e.total_amount), 2) as avg_amount, round(sum(e.total_amount), 2) as total_amount
    from public.expenses e
    left join public.expense_categories ec on ec.id = e.category_id
    where e.tenant_id = p_tenant_id and e.status = 'posted' and e.expense_date between v_from and v_to
    group by e.payee, ec.name having count(*) >= 2
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'payee', rp.payee, 'category_name', rp.category_name, 'occurrence_count', rp.occurrence_count,
    'avg_amount', rp.avg_amount,
    'estimated_monthly', round(rp.avg_amount * 30.0 / nullif(v_period_days, 0), 2),
    'estimated_monthly_spend', round(rp.avg_amount * 30.0 / nullif(v_period_days, 0), 2),
    'is_recurring', true
  ) order by rp.total_amount desc), '[]'::jsonb)
  into v_recurring from rec_payees rp;

  for r in select * from jsonb_to_recordset(v_categories) as x(category_name text, total_amount numeric, prior_amount numeric, growth_pct numeric) loop
    if r.prior_amount > 200 and r.growth_pct > 50.0 then
      v_anomalies := v_anomalies || jsonb_build_array(jsonb_build_object(
        'id', 'anom-exp-spike-' || md5(r.category_name), 'rule_code', 'ANOM-EXP-01',
        'title', 'Sudden Expense Spike in ' || r.category_name, 'severity', 'warning',
        'description', r.category_name || ' spend surged by ' || r.growth_pct::text || '%.',
        'evidence', jsonb_build_object('category', r.category_name, 'current', r.total_amount, 'previous', r.prior_amount, 'growth_pct', r.growth_pct),
        'timestamp', now()::text
      ));
    end if;
  end loop;

  if v_avg_txn > 0 then
    for r in
      select e.id, e.expense_number, e.payee, e.total_amount, e.expense_date
      from public.expenses e
      where e.tenant_id = p_tenant_id and e.status = 'posted' and e.expense_date between v_from and v_to
        and e.total_amount > (v_avg_txn * 2.5) and e.total_amount > 2000
      order by e.total_amount desc limit 3
    loop
      v_anomalies := v_anomalies || jsonb_build_array(jsonb_build_object(
        'id', 'anom-exp-large-' || r.id::text, 'rule_code', 'ANOM-EXP-02',
        'title', 'Unusually Large Expense: ' || r.expense_number, 'severity', 'info',
        'description', 'Single transaction to ' || coalesce(r.payee, 'Unknown') || ' exceeds 2.5x average size.',
        'evidence', jsonb_build_object('expense_number', r.expense_number, 'payee', r.payee, 'amount', r.total_amount, 'expense_date', r.expense_date),
        'timestamp', now()::text
      ));
    end loop;
  end if;

  with dupes as (
    select e1.id as id1, e1.expense_number as num1, e2.id as id2, e2.expense_number as num2,
      e1.payee, e1.total_amount, e1.expense_date as dt1, e2.expense_date as dt2
    from public.expenses e1
    join public.expenses e2 on e2.tenant_id = e1.tenant_id and e2.payee = e1.payee
      and e2.total_amount = e1.total_amount and e2.id > e1.id and abs(e2.expense_date - e1.expense_date) <= 2
    where e1.tenant_id = p_tenant_id and e1.status = 'posted' and e2.status = 'posted'
      and e1.expense_date between v_from and v_to limit 3
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', 'anom-exp-dupe-' || d.id1::text, 'rule_code', 'ANOM-EXP-03',
    'title', 'Potential Duplicate Expense Entry: ' || coalesce(d.payee,'Unknown'), 'severity', 'warning',
    'description', 'Entries ' || d.num1 || ' and ' || d.num2 || ' share payee & amount within 48h.',
    'evidence', jsonb_build_object('payee', d.payee, 'amount', d.total_amount, 'voucher_1', d.num1, 'voucher_2', d.num2),
    'timestamp', now()::text
  )), '[]'::jsonb)
  into v_dupe_anoms from dupes d;

  v_anomalies := v_anomalies || coalesce(v_dupe_anoms, '[]'::jsonb);

  return jsonb_build_object(
    'tenant_id', p_tenant_id, 'location_id', p_location_id, 'days', v_period_days,
    'from_date', v_from::text, 'to_date', v_to::text, 'can_view_cost', v_can_view_cost,
    'summary', jsonb_build_object(
      'total_expenses', case when v_can_view_cost then round(v_curr_total, 2) else 0 end,
      'growth_pct', v_growth_pct,
      'average_daily_expense', case when v_can_view_cost then v_avg_daily else 0 end,
      'average_transaction_size', case when v_can_view_cost then v_avg_txn else 0 end,
      'current', jsonb_build_object(
        'total_expenses', case when v_can_view_cost then round(v_curr_total, 2) else 0 end,
        'transaction_count', v_curr_count,
        'avg_daily_expense', case when v_can_view_cost then v_avg_daily else 0 end,
        'avg_transaction_size', case when v_can_view_cost then v_avg_txn else 0 end,
        'active_categories_count', v_active_categories_count
      ),
      'previous', jsonb_build_object(
        'total_expenses', case when v_can_view_cost then round(v_prev_total, 2) else 0 end,
        'transaction_count', v_prev_count,
        'avg_daily_expense', case when v_can_view_cost then round(v_prev_total / v_period_days, 2) else 0 end
      ),
      'growth', jsonb_build_object(
        'total_expenses_pct', v_growth_pct,
        'transaction_count_pct', case when v_prev_count > 0 then round(((v_curr_count - v_prev_count)::numeric / v_prev_count) * 100, 2) else 0 end
      )
    ),
    'categories', case when v_can_view_cost then v_categories else '[]'::jsonb end,
    'by_category', case when v_can_view_cost then v_categories else '[]'::jsonb end,
    'trends', jsonb_build_object('daily', case when v_can_view_cost then v_daily_trends else '[]'::jsonb end),
    'by_location', case when v_can_view_cost then v_locations else '[]'::jsonb end,
    'by_payee', case when v_can_view_cost then v_top_payees else '[]'::jsonb end,
    'recurring_expenses', case when v_can_view_cost then v_recurring else '[]'::jsonb end,
    'anomalies', case when v_can_view_cost then v_anomalies else '[]'::jsonb end
  );
end;
$$;

-- 3. Action Centre Status ('unresolved') & Engine Alias Alignment
create or replace function public.erp_intelligence_action_centre_v830(
  p_tenant_id uuid,
  p_location_id uuid default null,
  p_engine text default null,
  p_severity text default null,
  p_status text default null,
  p_category text default null,
  p_query text default '',
  p_limit integer default 100,
  p_offset integer default 0
) returns jsonb
language plpgsql stable security definer set search_path=public,private,pg_temp
as $$
declare
  v_can_view_cost boolean;
  v_q text := '%' || lower(trim(coalesce(p_query, ''))) || '%';
  v_total integer;
  v_critical integer;
  v_high integer;
  v_medium integer;
  v_low integer;
  v_unresolved integer;
  v_recently_resolved integer;
  v_total_impacted numeric;
  v_by_engine jsonb;
  v_by_status jsonb;
  v_findings jsonb;
  v_cross_insights jsonb;
begin
  if not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied to tenant %', p_tenant_id using errcode = '42501';
  end if;
  perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');

  v_can_view_cost := private.erp_user_is_owner(p_tenant_id) or
                     private.erp_has_permission(p_tenant_id, 'inventory.view_cost') or
                     private.erp_has_permission(p_tenant_id, 'accounting.view') or
                     private.erp_has_permission(p_tenant_id, 'reports.view');

  select
    count(*),
    count(*) filter (where severity = 'critical'),
    count(*) filter (where severity in ('high', 'urgent')),
    count(*) filter (where severity in ('medium', 'warning')),
    count(*) filter (where severity in ('low', 'info', 'informational', 'opportunity')),
    count(*) filter (where status in ('new', 'new_insight', 'under_review', 'accepted', 'approved', 'in_progress', 'acknowledged', 'reopened', 'escalated')),
    count(*) filter (where status in ('resolved', 'dismissed') and resolved_at >= now() - interval '7 days'),
    coalesce(sum(impacted_amount) filter (where status in ('new', 'new_insight', 'under_review', 'accepted', 'approved', 'in_progress', 'acknowledged', 'reopened', 'escalated')), 0)
  into v_total, v_critical, v_high, v_medium, v_low, v_unresolved, v_recently_resolved, v_total_impacted
  from public.erp_intelligence_insights
  where tenant_id = p_tenant_id
    and (p_location_id is null or location_id is null or location_id = p_location_id)
    and (location_id is null or private.erp_document_scope_allowed(p_tenant_id, location_id, p_location_id, 'view'));

  select jsonb_object_agg(engine, cnt) into v_by_engine
  from (
    select engine, count(*) as cnt
    from public.erp_intelligence_insights
    where tenant_id = p_tenant_id
      and (p_location_id is null or location_id is null or location_id = p_location_id)
      and (location_id is null or private.erp_document_scope_allowed(p_tenant_id, location_id, p_location_id, 'view'))
      and status in ('new', 'new_insight', 'under_review', 'accepted', 'approved', 'in_progress', 'acknowledged', 'reopened', 'escalated')
    group by engine
  ) be;

  select jsonb_object_agg(status, cnt) into v_by_status
  from (
    select status, count(*) as cnt
    from public.erp_intelligence_insights
    where tenant_id = p_tenant_id
      and (p_location_id is null or location_id is null or location_id = p_location_id)
      and (location_id is null or private.erp_document_scope_allowed(p_tenant_id, location_id, p_location_id, 'view'))
    group by status
  ) bs;

  select coalesce(jsonb_agg(
    jsonb_build_object(
      'id', i.id, 'title', i.title, 'description', i.description, 'severity', i.severity,
      'priority', i.priority, 'priority_score', i.priority_score, 'priority_reason', i.priority_reason,
      'rule_code', i.rule_code, 'affected_record_ref', i.affected_record_ref,
      'evidence', case when v_can_view_cost then i.evidence else '{}'::jsonb end,
      'contributing_findings', i.contributing_findings, 'recommended_action', i.recommended_action,
      'status', i.status, 'last_detected_at', i.last_detected_at
    ) order by i.priority_score desc, i.last_detected_at desc
  ), '[]'::jsonb) into v_cross_insights
  from public.erp_intelligence_insights i
  where i.tenant_id = p_tenant_id
    and (p_location_id is null or i.location_id is null or i.location_id = p_location_id)
    and (i.location_id is null or private.erp_document_scope_allowed(p_tenant_id, i.location_id, p_location_id, 'view'))
    and i.is_cross_engine = true
    and i.status in ('new', 'new_insight', 'under_review', 'accepted', 'approved', 'reopened', 'escalated')
  limit 10;

  select coalesce(jsonb_agg(
    jsonb_build_object(
      'id', i.id, 'location_id', i.location_id, 'engine', i.engine, 'category', i.category,
      'severity', i.severity, 'priority', i.priority, 'priority_score', i.priority_score,
      'priority_reason', i.priority_reason, 'title', i.title, 'description', i.description,
      'detection_rule', i.detection_rule, 'rule_code', i.rule_code,
      'affected_entity_type', i.affected_entity_type, 'affected_entity_id', i.affected_entity_id,
      'affected_record_ref', i.affected_record_ref,
      'evidence', case when v_can_view_cost then i.evidence else '{}'::jsonb end,
      'baseline_period', i.baseline_period, 'recommended_action', i.recommended_action,
      'confidence', i.confidence, 'impacted_amount', case when v_can_view_cost then i.impacted_amount else null end,
      'is_cross_engine', i.is_cross_engine, 'contributing_findings', i.contributing_findings,
      'source_references', i.source_references, 'occurrence_count', i.occurrence_count,
      'first_detected_at', i.first_detected_at, 'last_detected_at', i.last_detected_at,
      'status', i.status, 'resolution_note', i.resolution_note, 'resolved_at', i.resolved_at,
      'assigned_to', i.assigned_to, 'created_at', i.created_at, 'updated_at', i.updated_at
    ) order by i.priority_score desc, i.last_detected_at desc
  ), '[]'::jsonb) into v_findings
  from (
    select * from public.erp_intelligence_insights
    where tenant_id = p_tenant_id
      and (p_location_id is null or location_id is null or location_id = p_location_id)
      and (location_id is null or private.erp_document_scope_allowed(p_tenant_id, location_id, p_location_id, 'view'))
      and (
        p_engine is null
        or engine = p_engine
        or (p_engine in ('operational_efficiency','operations') and engine in ('operational_efficiency','operations'))
      )
      and (p_severity is null or severity = p_severity)
      and (
        p_status is null
        or (p_status = 'unresolved' and status in ('new','new_insight','under_review','accepted','approved','in_progress','acknowledged','reopened','escalated'))
        or status = p_status
      )
      and (p_category is null or category = p_category)
      and (trim(coalesce(p_query, '')) = '' or lower(title) like v_q or lower(description) like v_q or lower(affected_record_ref) like v_q or lower(rule_code) like v_q)
    order by priority_score desc, last_detected_at desc
    limit greatest(1, least(coalesce(p_limit, 100), 500))
    offset greatest(0, coalesce(p_offset, 0))
  ) i;

  return jsonb_build_object(
    'summary', jsonb_build_object(
      'total_findings', coalesce(v_total, 0),
      'critical_count', coalesce(v_critical, 0),
      'high_count', coalesce(v_high, 0),
      'medium_count', coalesce(v_medium, 0),
      'low_count', coalesce(v_low, 0),
      'unresolved_count', coalesce(v_unresolved, 0),
      'recently_resolved_count', coalesce(v_recently_resolved, 0),
      'resolved_count', coalesce(v_recently_resolved, 0),
      'total_impacted_amount', case when v_can_view_cost then round(coalesce(v_total_impacted, 0), 2) else 0 end,
      'by_engine', coalesce(v_by_engine, '{}'::jsonb),
      'by_status', coalesce(v_by_status, '{}'::jsonb)
    ),
    'findings', v_findings,
    'cross_engine_insights', v_cross_insights,
    'can_view_cost', v_can_view_cost,
    'pagination', jsonb_build_object('limit', coalesce(p_limit, 100), 'offset', coalesce(p_offset, 0), 'count', jsonb_array_length(v_findings))
  );
end $$;

-- 4. Hardened delete_business_simulation_v830 & Extended 10-Scenario Real-Baseline simulate_business_scenario_v830
create or replace function public.delete_business_simulation_v830(
  p_tenant_id uuid,
  p_simulation_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
begin
  if not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;

  delete from public.erp_intelligence_simulations
  where id = p_simulation_id
    and tenant_id = p_tenant_id
    and (location_id is null or private.erp_document_scope_allowed(p_tenant_id, location_id, null, 'manage'));

  return jsonb_build_object('success', true, 'deleted_id', p_simulation_id);
end;
$$;

create or replace function public.simulate_business_scenario_v830(
  p_tenant_id uuid,
  p_simulation_category text,
  p_params jsonb,
  p_location_id uuid default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_can_view_cost boolean := false;
  v_result jsonb := '{}'::jsonb;
  v_baseline jsonb := '{}'::jsonb;
  v_sensitivity jsonb := '{}'::jsonb;
  v_cash_bank numeric := 0;
  v_base_ar numeric := 0;
  v_base_rev_30 numeric := 0;
  v_base_gp_30 numeric := 0;
  v_base_cost_30 numeric := 0;
  v_base_txns_30 integer := 0;
  v_base_exp_30 numeric := 0;
  v_base_staff integer := 0;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');
  end if;

  v_can_view_cost := (auth.uid() is null)
    or private.erp_user_is_owner(p_tenant_id)
    or private.erp_has_permission(p_tenant_id, 'inventory.view_cost')
    or private.erp_has_permission(p_tenant_id, 'inventory.manage')
    or private.erp_has_permission(p_tenant_id, 'accounting.view')
    or private.erp_has_permission(p_tenant_id, 'reports.view');

  -- Real tenant ledger baselines (strictly read-only SELECT)
  select coalesce(sum(s.grand_total), 0), coalesce(sum(s.cost_total), 0), coalesce(sum(s.gross_profit), 0), count(*)
  into v_base_rev_30, v_base_cost_30, v_base_gp_30, v_base_txns_30
  from public.sales s
  left join public.document_origins o on o.tenant_id = s.tenant_id and o.entity_type = 'sale' and o.entity_id = s.id
  where s.tenant_id = p_tenant_id and s.status = 'posted' and s.sale_date >= current_date - 30
    and (p_location_id is null or o.location_id = p_location_id);

  select coalesce(sum(e.total_amount), 0)
  into v_base_exp_30
  from public.expenses e
  where e.tenant_id = p_tenant_id and e.status = 'posted' and e.expense_date >= current_date - 30;

  select coalesce(sum(case when aa.account_type in ('asset') and aa.code in ('1000','1010','1020') then coalesce(jl.debit - jl.credit, 0) else 0 end), 0),
         coalesce(sum(case when aa.code = '1100' then coalesce(jl.debit - jl.credit, 0) else 0 end), 0)
  into v_cash_bank, v_base_ar
  from public.journal_lines jl
  join public.journal_entries je on je.id = jl.journal_entry_id
  join public.accounting_accounts aa on aa.id = jl.account_id
  where je.tenant_id = p_tenant_id and je.status = 'posted'
    and (p_location_id is null or je.location_id = p_location_id);

  select count(*) into v_base_staff from public.staff_members_v630 where tenant_id = p_tenant_id and active = true and (p_location_id is null or location_id = p_location_id);

  if p_simulation_category in ('pricing','discount') then
    declare
      v_pct numeric := coalesce((p_params->>'price_change_pct')::numeric, -(coalesce((p_params->>'discount_pct')::numeric, -5.0)));
      v_elast numeric := coalesce((p_params->>'assumed_elasticity')::numeric, -1.2);
      v_rev numeric := case when v_base_rev_30 > 0 then v_base_rev_30 else 50000.0 end;
      v_cost numeric := case when v_base_cost_30 > 0 then v_base_cost_30 else 35000.0 end;
      v_gp numeric := v_rev - v_cost;
      v_vol_pct numeric := round(v_elast * v_pct, 2);
      v_sim_rev numeric := round(v_rev * (1 + v_pct / 100.0) * greatest(0.0, 1 + v_vol_pct / 100.0), 2);
      v_sim_cost numeric := round(v_cost * greatest(0.0, 1 + v_vol_pct / 100.0), 2);
      v_sim_gp numeric := round(v_sim_rev - v_sim_cost, 2);
    begin
      v_baseline := jsonb_build_object('revenue', round(v_rev,2), 'gross_profit', case when v_can_view_cost then round(v_gp,2) else null end, 'margin_pct', round((v_gp/greatest(1,v_rev))*100,1));
      v_result := jsonb_build_object('simulated_revenue', v_sim_rev, 'volume_change_pct', v_vol_pct, 'simulated_gross_profit', case when v_can_view_cost then v_sim_gp else null end, 'revenue_delta', round(v_sim_rev - v_rev,2), 'gross_profit_delta', case when v_can_view_cost then round(v_sim_gp - v_gp,2) else null end, 'simulated_margin_pct', round((v_sim_gp/greatest(1,v_sim_rev))*100,1));
      v_sensitivity := jsonb_build_object('elasticity_-0.5', round(v_rev*(1+v_pct/100)*(1-0.5*v_pct/100)-v_cost*(1-0.5*v_pct/100)-v_gp,2), 'elasticity_-1.0', round(v_rev*(1+v_pct/100)*(1-1.0*v_pct/100)-v_cost*(1-1.0*v_pct/100)-v_gp,2), 'elasticity_-1.5', round(v_rev*(1+v_pct/100)*(1-1.5*v_pct/100)-v_cost*(1-1.5*v_pct/100)-v_gp,2));
    end;

  elsif p_simulation_category in ('bulk_purchasing','stock_purchase') then
    declare
      v_qty numeric := coalesce((p_params->>'order_quantity')::numeric, 100.0);
      v_disc numeric := coalesce((p_params->>'discount_pct')::numeric, 6.0);
      v_hold numeric := coalesce((p_params->>'carrying_cost_annual_pct')::numeric, 15.0);
      v_var_id uuid := nullif(p_params->>'variant_id','')::uuid;
      v_cost numeric := coalesce((select nullif(cost_price,0) from public.product_variants where tenant_id=p_tenant_id and (v_var_id is null or id=v_var_id) order by cost_price desc limit 1), 200.0);
      v_disc_cost numeric := round(v_cost * (1 - v_disc/100.0), 2);
      v_cash_req numeric := round(v_qty * v_disc_cost, 2);
      v_savings numeric := round(v_qty * (v_cost - v_disc_cost), 2);
    begin
      v_baseline := jsonb_build_object('standard_unit_cost', case when v_can_view_cost then v_cost else null end, 'current_cash_bank', round(v_cash_bank, 2));
      v_result := jsonb_build_object('discounted_unit_cost', case when v_can_view_cost then v_disc_cost else null end, 'gross_purchase_savings', case when v_can_view_cost then v_savings else null end, 'cash_investment_required', case when v_can_view_cost then v_cash_req else null end, 'post_purchase_cash_headroom', round(v_cash_bank - v_cash_req, 2), 'carrying_cost_annual_pct', v_hold);
    end;

  elsif p_simulation_category in ('credit_policy','payment_delay') then
    declare
      v_days_delta integer := coalesce((p_params->>'terms_days_delta')::integer, (p_params->>'credit_days_delta')::integer, (p_params->>'delay_days')::integer, 15);
      v_boost numeric := coalesce((p_params->>'expected_sales_boost_pct')::numeric, (p_params->>'sales_boost_pct')::numeric, 0.0);
      v_daily_rev numeric := greatest(100.0, v_base_rev_30 / 30.0);
      v_dso numeric := round(greatest(1.0, v_base_ar / v_daily_rev), 1);
      v_sim_dso numeric := greatest(0.0, v_dso + v_days_delta);
      v_sim_ar numeric := round(v_daily_rev * (1 + v_boost/100.0) * v_sim_dso, 2);
      v_locked numeric := round(v_sim_ar - v_base_ar, 2);
    begin
      v_baseline := jsonb_build_object('current_receivables', round(v_base_ar,2), 'current_dso_days', v_dso, 'daily_sales', round(v_daily_rev,2));
      v_result := jsonb_build_object('simulated_dso_days', v_sim_dso, 'projected_receivables', v_sim_ar, 'additional_working_capital_locked', v_locked, 'annual_carrying_cost', round(v_locked * 0.10, 2), 'net_annual_economic_benefit', round(((v_daily_rev * v_boost / 100.0) * 365 * 0.25) - (v_locked * 0.10), 2));
    end;

  elsif p_simulation_category in ('staffing','branch_expansion','vehicle_addition','fuel_price') then
    declare
      v_extra_cost numeric := coalesce(
        (p_params->>'monthly_fixed_cost')::numeric,
        (p_params->>'avg_monthly_wage')::numeric,
        (p_params->>'monthly_emi_and_crew')::numeric,
        (coalesce((p_params->>'fuel_price_change_pct')::numeric, 0.0) / 100.0 * greatest(1000.0, v_base_exp_30 * 0.4)),
        20000.0
      ) * coalesce((p_params->>'staff_count_delta')::numeric, (p_params->>'vehicle_count_delta')::numeric, (p_params->>'branch_count_delta')::numeric, 1.0);
      v_rev_gain_pct numeric := coalesce((p_params->>'expected_throughput_gain_pct')::numeric, (p_params->>'expected_revenue_gain_pct')::numeric, 8.0);
      v_sim_rev numeric := round(greatest(10000.0, v_base_rev_30) * (1 + v_rev_gain_pct / 100.0), 2);
      v_margin numeric := case when v_base_rev_30 > 0 then greatest(0.05, v_base_gp_30 / v_base_rev_30) else 0.25 end;
      v_net_monthly numeric := round(((v_sim_rev - greatest(10000.0, v_base_rev_30)) * v_margin) - v_extra_cost, 2);
    begin
      v_baseline := jsonb_build_object('active_staff', greatest(1, v_base_staff), 'monthly_revenue', round(v_base_rev_30,2), 'monthly_expenses', round(v_base_exp_30,2), 'cash_and_bank', round(v_cash_bank,2));
      v_result := jsonb_build_object('monthly_cost_delta', round(v_extra_cost,2), 'projected_monthly_revenue', v_sim_rev, 'estimated_margin_ratio_pct', round(v_margin*100,1), 'net_monthly_profit_impact', v_net_monthly, 'projected_cash_after_30d', round(v_cash_bank + v_net_monthly, 2));
    end;

  elsif p_simulation_category = 'stock_transfer' then
    declare
      v_qty numeric := coalesce((p_params->>'quantity')::numeric, (p_params->>'transfer_quantity')::numeric, 20.0);
      v_cost numeric := coalesce((p_params->>'estimated_transfer_cost')::numeric, (p_params->>'freight_cost_per_unit')::numeric * v_qty, 500.0);
    begin
      v_baseline := jsonb_build_object('transfer_quantity', v_qty, 'cash_and_bank', round(v_cash_bank,2));
      v_result := jsonb_build_object('transfer_quantity', v_qty, 'transfer_cost', round(v_cost,2), 'projected_cash_after_transfer', round(v_cash_bank - v_cost, 2));
    end;
  else
    raise exception 'Unsupported simulation category: %', p_simulation_category using errcode = '22023';
  end if;

  return jsonb_build_object(
    'success', true,
    'read_only_simulation', true,
    'simulation_category', p_simulation_category,
    'tenant_id', p_tenant_id,
    'location_id', p_location_id,
    'baseline', v_baseline,
    'scenario_params', p_params,
    'simulation_results', v_result,
    'sensitivity_analysis', v_sensitivity,
    'evaluated_at', now()
  );
end;
$$;

grant execute on function public.operations_intelligence_summary_v830(uuid, uuid, integer) to authenticated, service_role;
grant execute on function public.expense_intelligence_v830(uuid, uuid, integer, text) to authenticated, service_role;
grant execute on function public.erp_intelligence_action_centre_v830(uuid, uuid, text, text, text, text, text, integer, integer) to authenticated, service_role;
grant execute on function public.delete_business_simulation_v830(uuid, uuid) to authenticated, service_role;
grant execute on function public.simulate_business_scenario_v830(uuid, text, jsonb, uuid) to authenticated, service_role;

insert into public.thq_schema_releases (migration_no, schema_version, release_name, notes)
values (
  740,
  'v8.7.0',
  'four_pillars_oi_contract_harmonization',
  'Release 2 (Workstream C): Harmonize OI summary/expense/action_centre contracts, fix v_anomalies overwrite, harden simulation delete RLS, and add 10 real-baseline read-only What-If scenarios.'
)
on conflict (migration_no) do update set
  schema_version = excluded.schema_version,
  release_name = excluded.release_name,
  applied_at = now(),
  notes = excluded.notes;

commit;
