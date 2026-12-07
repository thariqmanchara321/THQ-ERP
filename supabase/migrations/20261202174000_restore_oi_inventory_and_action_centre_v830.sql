-- ============================================================================
-- Migration: 20261202174000_restore_oi_inventory_and_action_centre_v830.sql
-- Purpose: Fix DEF-004 and DEF-005 introduced during phase-15 hardening where
--          inventory_intelligence_v830 reverted to non-existent grn_items_v484 /
--          22-column output against a 32-column signature, and
--          erp_intelligence_action_centre_v830 selected non-existent columns
--          (f.insight_key, f.fingerprint, f.score, etc.) from erp_intelligence_insights.
--          Restores Phase 4 + Phase 7 full schemas while preserving phase-15
--          tenant and location scope enforcement.
-- Schema release: #732 (v8.5.5)
-- ============================================================================

begin;

CREATE OR REPLACE FUNCTION public.inventory_intelligence_v830(
  p_tenant_id uuid,
  p_location_id uuid DEFAULT NULL::uuid,
  p_days integer DEFAULT 30,
  p_query text DEFAULT ''::text,
  p_limit integer DEFAULT 1000
)
RETURNS TABLE (
  location_id uuid,
  location_code text,
  location_name text,
  variant_id uuid,
  product_id uuid,
  product_name text,
  sku text,
  barcode text,
  quantity numeric,
  available numeric,
  reorder_level numeric,
  max_stock numeric,
  average_cost numeric,
  stock_value numeric,
  net_sold_qty numeric,
  avg_daily_sales numeric,
  days_cover numeric,
  suggested_reorder numeric,
  last_sale_date date,
  last_purchase_date date,
  status text,
  abc_class text,
  movement_class text,
  incoming_po_qty numeric,
  in_transit_qty numeric,
  reserved_qty numeric,
  net_effective_stock numeric,
  sales_value numeric,
  cumulative_sales_pct numeric,
  turnover_ratio numeric,
  excess_qty numeric,
  excess_value numeric
)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path TO 'public', 'private', 'pg_temp'
AS $$
declare
  v_days integer := greatest(1, least(coalesce(p_days, 30), 365));
  v_from date := current_date - (v_days - 1);
  q text := '%' || lower(trim(coalesce(p_query, ''))) || '%';
  v_can_view_cost boolean := false;
begin
  if not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;

  perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');

  v_can_view_cost := private.erp_user_is_owner(p_tenant_id) 
    or private.erp_has_permission(p_tenant_id, 'inventory.view_cost')
    or private.erp_has_permission(p_tenant_id, 'inventory.manage');

  return query
  with active_locs as (
    select l.id as location_id, l.location_code, l.name as location_name
    from public.business_locations l
    where l.tenant_id = p_tenant_id
      and l.active = true
      and (p_location_id is null or l.id = p_location_id)
      and private.erp_document_scope_allowed(p_tenant_id, l.id, p_location_id, 'view')
  ),
  sold as (
    select
      o.location_id,
      si.variant_id,
      sum(greatest(si.quantity - coalesce((
        select sum(ri.quantity)
        from public.sales_return_items ri
        join public.sales_returns r on r.id = ri.sales_return_id
        where ri.sale_item_id = si.id and r.refund_status <> 'waived' and r.return_date <= current_date
      ), 0), 0))::numeric as qty,
      round(sum(greatest(si.line_total - coalesce((
        select sum(ri.line_total)
        from public.sales_return_items ri
        join public.sales_returns r on r.id = ri.sales_return_id
        where ri.sale_item_id = si.id and r.refund_status <> 'waived' and r.return_date <= current_date
      ), 0), 0)), 2)::numeric as sales_val
    from public.sale_items si
    join public.sales s on s.id = si.sale_id
    join public.document_origins o on o.tenant_id = p_tenant_id and o.entity_type = 'sale' and o.entity_id = s.id
    where s.tenant_id = p_tenant_id
      and s.sale_date between v_from and current_date
      and coalesce(s.status, '') not in ('void', 'cancelled')
      and (p_location_id is null or o.location_id = p_location_id)
      and private.erp_document_scope_allowed(p_tenant_id, o.location_id, p_location_id, 'view')
    group by o.location_id, si.variant_id
  ),
  last_sold as (
    select o.location_id, si.variant_id, max(s.sale_date) as last_sale
    from public.sale_items si
    join public.sales s on s.id = si.sale_id
    join public.document_origins o on o.tenant_id = p_tenant_id and o.entity_type = 'sale' and o.entity_id = s.id
    where s.tenant_id = p_tenant_id
      and coalesce(s.status, '') not in ('void', 'cancelled')
      and (p_location_id is null or o.location_id = p_location_id)
      and private.erp_document_scope_allowed(p_tenant_id, o.location_id, p_location_id, 'view')
    group by o.location_id, si.variant_id
  ),
  purchased as (
    select loc_id, var_id, max(dt) as last_purchase
    from (
      select o.location_id as loc_id, pi.variant_id as var_id, max(p.purchase_date) as dt
      from public.purchase_items pi
      join public.purchases p on p.id = pi.purchase_id
      join public.document_origins o on o.tenant_id = p_tenant_id and o.entity_type = 'purchase' and o.entity_id = p.id
      where p.tenant_id = p_tenant_id
        and coalesce(p.status, '') not in ('void', 'cancelled')
        and (p_location_id is null or o.location_id = p_location_id)
        and private.erp_document_scope_allowed(p_tenant_id, o.location_id, p_location_id, 'view')
      group by o.location_id, pi.variant_id
      union all
      select g.location_id as loc_id, gi.variant_id as var_id, max(g.receipt_date) as dt
      from public.goods_receipt_items_v484 gi
      join public.goods_receipts_v484 g on g.id = gi.goods_receipt_id
      where g.tenant_id = p_tenant_id
        and g.status = 'posted'
        and (p_location_id is null or g.location_id = p_location_id)
        and private.erp_document_scope_allowed(p_tenant_id, g.location_id, p_location_id, 'view')
      group by g.location_id, gi.variant_id
    ) u
    group by loc_id, var_id
  ),
  incoming_pos as (
    select
      po.location_id,
      poi.variant_id,
      coalesce(sum(greatest(poi.quantity - coalesce(poi.received_quantity, 0), 0)), 0)::numeric as incoming_qty
    from public.purchase_order_items_v480 poi
    join public.purchase_orders_v480 po on po.id = poi.purchase_order_id
    where po.tenant_id = p_tenant_id
      and po.status in ('approved', 'ordered', 'partially_received')
      and (p_location_id is null or po.location_id = p_location_id)
      and private.erp_document_scope_allowed(p_tenant_id, po.location_id, p_location_id, 'view')
    group by po.location_id, poi.variant_id
  ),
  incoming_transfers as (
    select
      st.to_location_id as location_id,
      sti.variant_id,
      coalesce(sum(greatest(sti.quantity - coalesce(sti.received_quantity, 0), 0)), 0)::numeric as in_transit_qty
    from public.stock_transfer_items sti
    join public.stock_transfers st on st.id = sti.transfer_id
    where st.tenant_id = p_tenant_id
      and st.status in ('approved', 'dispatched', 'in_transit')
      and (p_location_id is null or st.to_location_id = p_location_id)
      and private.erp_document_scope_allowed(p_tenant_id, st.to_location_id, p_location_id, 'view')
    group by st.to_location_id, sti.variant_id
  ),
  outgoing_transfers as (
    select
      st.from_location_id as location_id,
      sti.variant_id,
      coalesce(sum(greatest(sti.quantity - coalesce(sti.received_quantity, 0), 0)), 0)::numeric as committed_transfer_qty
    from public.stock_transfer_items sti
    join public.stock_transfers st on st.id = sti.transfer_id
    where st.tenant_id = p_tenant_id
      and st.status in ('requested', 'approved', 'dispatched', 'in_transit')
      and (p_location_id is null or st.from_location_id = p_location_id)
      and private.erp_document_scope_allowed(p_tenant_id, st.from_location_id, p_location_id, 'view')
    group by st.from_location_id, sti.variant_id
  ),
  relevant_variants as (
    select s.location_id, s.variant_id
    from public.location_product_settings s
    join active_locs al on al.location_id = s.location_id
    where s.tenant_id = p_tenant_id and s.active = true
    union
    select b.location_id, b.variant_id
    from public.location_stock_balances b
    join active_locs al on al.location_id = b.location_id
    where b.tenant_id = p_tenant_id and (coalesce(b.quantity, 0) != 0 or coalesce(b.reserved_quantity, 0) != 0)
    union
    select so.location_id, so.variant_id
    from sold so
    union
    select pu.loc_id as location_id, pu.var_id as variant_id
    from purchased pu
    union
    select ipo.location_id, ipo.variant_id
    from incoming_pos ipo
    union
    select it.location_id, it.variant_id
    from incoming_transfers it
  ),
  base as (
    select 
      al.location_id,
      al.location_code,
      al.location_name,
      pv.id as variant_id,
      p.id as product_id,
      p.name as product_name,
      pv.sku,
      coalesce(pv.barcode, '') as barcode,
      coalesce(b.quantity, 0)::numeric as quantity,
      greatest((coalesce(b.quantity, 0) - coalesce(b.reserved_quantity, 0) - coalesce(b.damaged_quantity, 0) - coalesce(b.quarantine_quantity, 0) - coalesce(ot.committed_transfer_qty, 0)), 0)::numeric as available,
      (coalesce(b.reserved_quantity, 0) + coalesce(ot.committed_transfer_qty, 0))::numeric as reserved_qty,
      coalesce(ipo.incoming_qty, 0)::numeric as incoming_po_qty,
      coalesce(it.in_transit_qty, 0)::numeric as in_transit_qty,
      coalesce(s.reorder_level, pv.reorder_level, 0)::numeric as reorder_level,
      coalesce(s.max_stock, 0)::numeric as max_stock,
      case when v_can_view_cost then coalesce(b.average_cost, pv.cost_price, 0)::numeric else 0::numeric end as average_cost,
      coalesce(so.qty, 0)::numeric as net_sold_qty,
      coalesce(so.sales_val, 0)::numeric as sales_val,
      ls.last_sale,
      pu.last_purchase
    from relevant_variants rv
    join active_locs al on al.location_id = rv.location_id
    join public.product_variants pv on pv.id = rv.variant_id and pv.tenant_id = p_tenant_id
    join public.products p on p.id = pv.product_id and p.tenant_id = p_tenant_id
    left join public.location_product_settings s on s.tenant_id = p_tenant_id and s.location_id = rv.location_id and s.variant_id = rv.variant_id
    left join public.location_stock_balances b on b.tenant_id = p_tenant_id and b.location_id = rv.location_id and b.variant_id = rv.variant_id
    left join sold so on so.location_id = rv.location_id and so.variant_id = rv.variant_id
    left join last_sold ls on ls.location_id = rv.location_id and ls.variant_id = rv.variant_id
    left join purchased pu on pu.loc_id = rv.location_id and pu.var_id = rv.variant_id
    left join incoming_pos ipo on ipo.location_id = rv.location_id and ipo.variant_id = rv.variant_id
    left join incoming_transfers it on it.location_id = rv.location_id and it.variant_id = rv.variant_id
    left join outgoing_transfers ot on ot.location_id = rv.location_id and ot.variant_id = rv.variant_id
    where (trim(coalesce(p_query, '')) = '' or lower(p.name) like q or lower(coalesce(pv.sku, '')) like q or lower(coalesce(pv.barcode, '')) like q or lower(coalesce(pv.part_number, '')) like q)
      and (coalesce(b.quantity, 0) > 0 or coalesce(so.qty, 0) > 0 or coalesce(s.reorder_level, pv.reorder_level, 0) > 0 or coalesce(ipo.incoming_qty, 0) > 0 or coalesce(it.in_transit_qty, 0) > 0)
  ),
  sales_pareto as (
    select
      b.*,
      sum(b.sales_val) over (partition by b.location_id) as total_loc_sales,
      sum(b.sales_val) over (
        partition by b.location_id
        order by b.sales_val desc, b.variant_id
        rows between unbounded preceding and current row
      ) as cum_sales
    from base b
  ),
  ranked as (
    select p.*,
      (p.available + p.incoming_po_qty + p.in_transit_qty)::numeric as net_effective_stock,
      case when v_can_view_cost then round(p.quantity * p.average_cost, 2)::numeric else 0::numeric end as stock_val,
      round(p.net_sold_qty / v_days, 4)::numeric as daily_sales,
      case when p.net_sold_qty <= 0 then null else round(p.available / (p.net_sold_qty / v_days), 1) end::numeric as cover_days,
      
      -- Suggested replenishment takes into account already incoming POs & transfers to prevent duplicate ordering
      case
        when (p.available + p.incoming_po_qty + p.in_transit_qty) <= p.reorder_level and p.reorder_level > 0 then
          greatest(
            case
              when p.max_stock > 0 then p.max_stock - (p.available + p.incoming_po_qty + p.in_transit_qty)
              else (p.reorder_level * 2) - (p.available + p.incoming_po_qty + p.in_transit_qty)
            end, 0
          )::numeric
        else 0::numeric
      end as reorder_qty,
      
      -- Stock Health Status
      case
        when p.available <= 0 then 'out_of_stock'
        when p.available > 0 and (
          (p.net_sold_qty > 0 and (p.available / (p.net_sold_qty / v_days)) <= 7) or
          (p.reorder_level > 0 and p.available <= (p.reorder_level * 0.5))
        ) then 'critical_low'
        when p.reorder_level > 0 and p.available <= p.reorder_level then 'low_stock'
        when p.max_stock > 0 and p.available > p.max_stock then 'overstock'
        when p.quantity > 0 and p.net_sold_qty = 0 and (p.last_sale is null or p.last_sale < current_date - interval '90 days') then 'dead_stock'
        else 'healthy'
      end as stock_status,

      -- Movement Classification (Velocity & Recency)
      case
        when p.quantity > 0 and p.net_sold_qty = 0 and (p.last_sale is null or p.last_sale < current_date - interval '90 days') then 'dead_stock'
        when p.quantity > 0 and p.net_sold_qty = 0 then 'non_moving'
        when p.net_sold_qty > 0 and ((p.net_sold_qty / v_days) >= 1.0 or (p.available / (p.net_sold_qty / v_days)) <= 30) then 'fast_moving'
        when p.net_sold_qty > 0 and (p.available / (p.net_sold_qty / v_days)) <= 90 then 'normal_moving'
        when p.net_sold_qty > 0 and (p.available / (p.net_sold_qty / v_days)) > 90 then 'slow_moving'
        else 'non_moving'
      end as movement_class,

      -- ABC Pareto Classification (70% Class A, 20% Class B, Remaining Class C)
      case
        when p.total_loc_sales > 0 and p.sales_val > 0 then
          round((p.cum_sales * 100.0) / p.total_loc_sales, 2)
        else 0
      end as cumulative_sales_pct,
      case
        when p.total_loc_sales > 0 and p.sales_val > 0 then
          case
            when ((p.cum_sales - p.sales_val) * 1.0) / p.total_loc_sales < 0.70 then 'A'
            when ((p.cum_sales - p.sales_val) * 1.0) / p.total_loc_sales < 0.90 then 'B'
            else 'C'
          end
        else 'C'
      end as abc_class,

      -- Excess Stock calculations
      greatest(case when p.max_stock > 0 and p.available > p.max_stock then p.available - p.max_stock else 0 end, 0)::numeric as excess_qty,
      case
        when v_can_view_cost and p.max_stock > 0 and p.available > p.max_stock then
          round((p.available - p.max_stock) * p.average_cost, 2)::numeric
        else 0::numeric
      end as excess_value,

      -- Turnover Ratio: Annualized Sales Value / Stock Valuation
      case
        when v_can_view_cost and (p.quantity * p.average_cost) > 0 then
          round((p.sales_val * (365.0 / v_days)) / (p.quantity * p.average_cost), 2)::numeric
        when (p.quantity * coalesce(p.average_cost, 1)) > 0 then
          round((p.net_sold_qty * (365.0 / v_days)) / p.quantity, 2)::numeric
        else 0::numeric
      end as turnover_ratio
    from sales_pareto p
  )
  select 
    r.location_id,
    r.location_code,
    r.location_name,
    r.variant_id,
    r.product_id,
    r.product_name,
    r.sku,
    r.barcode,
    r.quantity,
    r.available,
    r.reorder_level,
    r.max_stock,
    r.average_cost,
    r.stock_val as stock_value,
    r.net_sold_qty,
    r.daily_sales as avg_daily_sales,
    r.cover_days as days_cover,
    r.reorder_qty as suggested_reorder,
    r.last_sale as last_sale_date,
    r.last_purchase as last_purchase_date,
    r.stock_status::text as status,
    r.abc_class::text as abc_class,
    r.movement_class::text as movement_class,
    r.incoming_po_qty,
    r.in_transit_qty,
    r.reserved_qty,
    r.net_effective_stock,
    r.sales_val as sales_value,
    r.cumulative_sales_pct,
    r.turnover_ratio,
    r.excess_qty,
    r.excess_value
  from ranked r
  order by
    case when r.stock_status = 'out_of_stock' then 1
         when r.stock_status = 'critical_low' then 2
         when r.stock_status = 'low_stock' then 3
         when r.stock_status = 'dead_stock' then 4
         when r.stock_status = 'overstock' then 5
         else 6 end,
    r.net_sold_qty desc,
    r.product_name
  limit greatest(1, least(coalesce(p_limit, 1000), 5000));
end $$;

GRANT ALL ON FUNCTION public.inventory_intelligence_v830(uuid, uuid, integer, text, integer) TO authenticated;
GRANT ALL ON FUNCTION public.inventory_intelligence_v830(uuid, uuid, integer, text, integer) TO service_role;



revoke all on function public.inventory_intelligence_v830(uuid, uuid, integer, text, integer) from public, anon;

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

  -- Summary Counts
  select
    count(*),
    count(*) filter (where severity = 'critical'),
    count(*) filter (where severity in ('high', 'urgent')),
    count(*) filter (where severity in ('medium', 'warning')),
    count(*) filter (where severity in ('low', 'info', 'informational', 'opportunity')),
    count(*) filter (where status in ('new', 'new_insight', 'under_review', 'accepted', 'approved', 'in_progress', 'acknowledged')),
    count(*) filter (where status in ('resolved', 'dismissed') and resolved_at >= now() - interval '7 days')
  into
    v_total, v_critical, v_high, v_medium, v_low, v_unresolved, v_recently_resolved
  from public.erp_intelligence_insights
  where tenant_id = p_tenant_id
    and (p_location_id is null or location_id is null or location_id = p_location_id)
    and (location_id is null or private.erp_document_scope_allowed(p_tenant_id, location_id, p_location_id, 'view'));

  -- Counts by engine
  select jsonb_object_agg(engine, cnt) into v_by_engine
  from (
    select engine, count(*) as cnt
    from public.erp_intelligence_insights
    where tenant_id = p_tenant_id
      and (p_location_id is null or location_id is null or location_id = p_location_id)
      and (location_id is null or private.erp_document_scope_allowed(p_tenant_id, location_id, p_location_id, 'view'))
      and status in ('new', 'new_insight', 'under_review', 'accepted', 'approved', 'in_progress')
    group by engine
  ) be;

  -- Counts by status
  select jsonb_object_agg(status, cnt) into v_by_status
  from (
    select status, count(*) as cnt
    from public.erp_intelligence_insights
    where tenant_id = p_tenant_id
      and (p_location_id is null or location_id is null or location_id = p_location_id)
      and (location_id is null or private.erp_document_scope_allowed(p_tenant_id, location_id, p_location_id, 'view'))
    group by status
  ) bs;

  -- Cross-engine insights
  select coalesce(jsonb_agg(
    jsonb_build_object(
      'id', i.id,
      'title', i.title,
      'description', i.description,
      'severity', i.severity,
      'priority', i.priority,
      'priority_score', i.priority_score,
      'priority_reason', i.priority_reason,
      'rule_code', i.rule_code,
      'affected_record_ref', i.affected_record_ref,
      'evidence', case when v_can_view_cost then i.evidence else '{}'::jsonb end,
      'contributing_findings', i.contributing_findings,
      'recommended_action', i.recommended_action,
      'status', i.status,
      'last_detected_at', i.last_detected_at
    ) order by i.priority_score desc, i.last_detected_at desc
  ), '[]'::jsonb) into v_cross_insights
  from public.erp_intelligence_insights i
  where i.tenant_id = p_tenant_id
    and (p_location_id is null or i.location_id is null or i.location_id = p_location_id)
    and (i.location_id is null or private.erp_document_scope_allowed(p_tenant_id, i.location_id, p_location_id, 'view'))
    and i.is_cross_engine = true
    and i.status in ('new', 'new_insight', 'under_review', 'accepted', 'approved')
  limit 10;

  -- Paginated Findings
  select coalesce(jsonb_agg(
    jsonb_build_object(
      'id', i.id,
      'location_id', i.location_id,
      'engine', i.engine,
      'category', i.category,
      'severity', i.severity,
      'priority', i.priority,
      'priority_score', i.priority_score,
      'priority_reason', i.priority_reason,
      'title', i.title,
      'description', i.description,
      'detection_rule', i.detection_rule,
      'rule_code', i.rule_code,
      'affected_entity_type', i.affected_entity_type,
      'affected_entity_id', i.affected_entity_id,
      'affected_record_ref', i.affected_record_ref,
      'evidence', case when v_can_view_cost then i.evidence else '{}'::jsonb end,
      'baseline_period', i.baseline_period,
      'recommended_action', i.recommended_action,
      'confidence', i.confidence,
      'impacted_amount', case when v_can_view_cost then i.impacted_amount else null end,
      'is_cross_engine', i.is_cross_engine,
      'contributing_findings', i.contributing_findings,
      'source_references', i.source_references,
      'occurrence_count', i.occurrence_count,
      'first_detected_at', i.first_detected_at,
      'last_detected_at', i.last_detected_at,
      'status', i.status,
      'resolution_note', i.resolution_note,
      'resolved_at', i.resolved_at,
      'assigned_to', i.assigned_to,
      'created_at', i.created_at,
      'updated_at', i.updated_at
    ) order by i.priority_score desc, i.last_detected_at desc
  ), '[]'::jsonb) into v_findings
  from (
    select *
    from public.erp_intelligence_insights
    where tenant_id = p_tenant_id
      and (p_location_id is null or location_id is null or location_id = p_location_id)
      and (location_id is null or private.erp_document_scope_allowed(p_tenant_id, location_id, p_location_id, 'view'))
      and (p_engine is null or engine = p_engine)
      and (p_severity is null or severity = p_severity)
      and (p_status is null or status = p_status)
      and (p_category is null or category = p_category)
      and (
        trim(coalesce(p_query, '')) = '' or
        lower(title) like v_q or
        lower(description) like v_q or
        lower(affected_record_ref) like v_q or
        lower(rule_code) like v_q
      )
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
      'by_engine', coalesce(v_by_engine, '{}'::jsonb),
      'by_status', coalesce(v_by_status, '{}'::jsonb)
    ),
    'findings', v_findings,
    'cross_engine_insights', v_cross_insights,
    'can_view_cost', v_can_view_cost,
    'pagination', jsonb_build_object(
      'limit', coalesce(p_limit, 100),
      'offset', coalesce(p_offset, 0),
      'count', jsonb_array_length(v_findings)
    )
  );
end $$;

grant execute on function public.erp_intelligence_action_centre_v830(uuid,uuid,text,text,text,text,text,integer,integer) to authenticated, service_role;


revoke all on function public.erp_intelligence_action_centre_v830(uuid, uuid, text, text, text, text, text, integer, integer) from public, anon;

insert into public.thq_schema_releases (migration_no, schema_version, release_name, notes)
values (
  732,
  'v8.5.5',
  'restore_oi_inventory_and_action_centre_v830',
  'Fix inventory_intelligence_v830 (goods_receipt_items_v484 + 32-col projection) and erp_intelligence_action_centre_v830 (insights columns) with phase-15 location/tenant hardening preserved.'
)
on conflict (migration_no) do update set
  schema_version = excluded.schema_version,
  release_name = excluded.release_name,
  notes = excluded.notes;

commit;
