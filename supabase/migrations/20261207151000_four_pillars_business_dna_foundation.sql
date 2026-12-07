-- ============================================================================
-- Migration: 20261207151000_four_pillars_business_dna_foundation.sql
-- Purpose: THQ ERP Four-Pillar Ecosystem — Release 1 Pillar 04 (Workstream B)
--          Business DNA: Rebuildable Entity Relationship Graph, Authoritative
--          Transaction Lineage, Entity Intelligence Profiles, Data Detective
-- Schema release: #736 (v8.6.1)
-- ============================================================================

begin;

-- 1. Business DNA Graph, Snapshot & Data Detective Tables
create table if not exists public.dna_entity_links (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  from_entity_type text not null,
  from_entity_id uuid not null,
  from_entity_ref text not null default '',
  relation_type text not null,
  to_entity_type text not null,
  to_entity_id uuid not null,
  to_entity_ref text not null default '',
  location_id uuid null references public.business_locations(id) on delete set null,
  weight numeric(18,4) not null default 1,
  metadata jsonb not null default '{}'::jsonb,
  source_table text not null,
  source_id uuid not null,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint uq_dna_entity_link_source unique (
    tenant_id, from_entity_type, from_entity_id, relation_type,
    to_entity_type, to_entity_id, source_table, source_id
  )
);

create index if not exists idx_dna_links_from
  on public.dna_entity_links (tenant_id, from_entity_type, from_entity_id, is_active);

create index if not exists idx_dna_links_to
  on public.dna_entity_links (tenant_id, to_entity_type, to_entity_id, is_active);

create index if not exists idx_dna_links_source
  on public.dna_entity_links (tenant_id, source_table, source_id);

create table if not exists public.dna_entity_snapshots (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  entity_type text not null,
  entity_id uuid not null,
  location_id uuid null references public.business_locations(id) on delete set null,
  entity_ref text not null default '',
  title text not null,
  subtitle text not null default '',
  metrics jsonb not null default '{}'::jsonb,
  risk_level text not null default 'low' check (risk_level in ('low','medium','high','critical')),
  risk_reasons jsonb not null default '[]'::jsonb,
  freshness_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (tenant_id, entity_type, entity_id)
);

create index if not exists idx_dna_snapshots_type_risk
  on public.dna_entity_snapshots (tenant_id, entity_type, risk_level, updated_at desc);

create table if not exists public.dna_data_quality_issues (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  location_id uuid null references public.business_locations(id) on delete set null,
  issue_code text not null,
  severity text not null default 'medium' check (severity in ('low','medium','high','critical')),
  entity_type text not null,
  entity_id uuid null,
  entity_ref text not null default '',
  title text not null,
  description text not null,
  recommended_action text not null default '',
  evidence jsonb not null default '{}'::jsonb,
  status text not null default 'open' check (status in ('open','acknowledged','task_created','resolved','dismissed')),
  dedup_key text not null,
  task_id uuid null references public.business_tasks(id) on delete set null,
  detected_at timestamptz not null default now(),
  resolved_at timestamptz null,
  resolved_by uuid null,
  updated_at timestamptz not null default now(),
  constraint uq_dna_dq_dedup unique (tenant_id, dedup_key)
);

alter table public.dna_entity_links enable row level security;
alter table public.dna_entity_snapshots enable row level security;
alter table public.dna_data_quality_issues enable row level security;

revoke all on public.dna_entity_links from public, anon, authenticated;
revoke all on public.dna_entity_snapshots from public, anon, authenticated;
revoke all on public.dna_data_quality_issues from public, anon, authenticated;

-- 2. Idempotent Link Upsert Helper
create or replace function private.dna_upsert_link_v860(
  p_tenant_id uuid,
  p_from_type text,
  p_from_id uuid,
  p_from_ref text,
  p_rel text,
  p_to_type text,
  p_to_id uuid,
  p_to_ref text,
  p_location_id uuid,
  p_weight numeric,
  p_metadata jsonb,
  p_source_table text,
  p_source_id uuid
)
returns void
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
begin
  if p_tenant_id is null or p_from_id is null or p_to_id is null or p_source_id is null then
    return;
  end if;

  insert into public.dna_entity_links (
    tenant_id, from_entity_type, from_entity_id, from_entity_ref,
    relation_type, to_entity_type, to_entity_id, to_entity_ref,
    location_id, weight, metadata, source_table, source_id, is_active, updated_at
  ) values (
    p_tenant_id, p_from_type, p_from_id, coalesce(p_from_ref, ''),
    p_rel, p_to_type, p_to_id, coalesce(p_to_ref, ''),
    p_location_id, coalesce(p_weight, 1), coalesce(p_metadata, '{}'::jsonb),
    p_source_table, p_source_id, true, now()
  )
  on conflict (tenant_id, from_entity_type, from_entity_id, relation_type, to_entity_type, to_entity_id, source_table, source_id)
  do update set
    from_entity_ref = excluded.from_entity_ref,
    to_entity_ref = excluded.to_entity_ref,
    location_id = coalesce(excluded.location_id, dna_entity_links.location_id),
    weight = excluded.weight,
    metadata = excluded.metadata,
    is_active = true,
    updated_at = now();
end;
$$;

-- 3. Outbox Event Subscriber for Real-Time Incremental DNA Updates
create or replace function private.dna_ingest_domain_event_v860(p_event_id uuid)
returns void
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_ev public.thq_domain_events%rowtype;
  v_sale record;
  v_si record;
  v_pur record;
  v_pi_item record;
  v_po record;
  v_grn record;
  v_pinv record;
  v_jrn record;
  v_load record;
begin
  select * into v_ev from public.thq_domain_events where id = p_event_id;
  if not found then return; end if;

  if v_ev.entity_type = 'sale' and v_ev.entity_id is not null then
    select s.*, o.location_id as doc_loc
    into v_sale
    from public.sales s
    left join public.document_origins o on o.tenant_id = s.tenant_id and o.entity_type = 'sale' and o.entity_id = s.id
    where s.id = v_ev.entity_id and s.tenant_id = v_ev.tenant_id;
    if found then
      if v_sale.customer_id is not null then
        perform private.dna_upsert_link_v860(v_ev.tenant_id, 'customer', v_sale.customer_id, coalesce(v_sale.customer_name,''), 'purchased_in', 'sale', v_sale.id, coalesce(v_sale.sale_number,''), v_sale.doc_loc, v_sale.grand_total, jsonb_build_object('sale_date', v_sale.sale_date, 'status', v_sale.status), 'sales', v_sale.id);
      end if;
      for v_si in select * from public.sale_items where sale_id = v_sale.id and variant_id is not null loop
        perform private.dna_upsert_link_v860(v_ev.tenant_id, 'sale', v_sale.id, coalesce(v_sale.sale_number,''), 'contains_item', 'product_variant', v_si.variant_id, coalesce(v_si.sku, v_si.product_name), v_sale.doc_loc, v_si.quantity, jsonb_build_object('line_total', v_si.line_total), 'sale_items', v_si.id);
        if v_sale.customer_id is not null then
          perform private.dna_upsert_link_v860(v_ev.tenant_id, 'customer', v_sale.customer_id, coalesce(v_sale.customer_name,''), 'buys_variant', 'product_variant', v_si.variant_id, coalesce(v_si.sku, v_si.product_name), v_sale.doc_loc, v_si.quantity, '{}'::jsonb, 'sale_items', v_si.id);
        end if;
      end loop;
      insert into public.dna_entity_snapshots (tenant_id, entity_type, entity_id, location_id, entity_ref, title, subtitle, metrics, freshness_at, updated_at)
      values (v_ev.tenant_id, 'sale', v_sale.id, v_sale.doc_loc, coalesce(v_sale.sale_number,''), coalesce(v_sale.sale_number,'Sale'), coalesce(v_sale.customer_name,'Walk-in') || ' | ' || coalesce(v_sale.status,''), jsonb_build_object('grand_total', v_sale.grand_total, 'tax_total', v_sale.tax_total, 'cost_total', v_sale.cost_total, 'gross_profit', v_sale.gross_profit, 'sale_date', v_sale.sale_date, 'status', v_sale.status), now(), now())
      on conflict (tenant_id, entity_type, entity_id) do update set
        location_id = excluded.location_id, subtitle = excluded.subtitle, metrics = excluded.metrics, freshness_at = now(), updated_at = now();
    end if;

  elsif v_ev.entity_type = 'purchase' and v_ev.entity_id is not null then
    select p.*, o.location_id as doc_loc
    into v_pur
    from public.purchases p
    left join public.document_origins o on o.tenant_id = p.tenant_id and o.entity_type = 'purchase' and o.entity_id = p.id
    where p.id = v_ev.entity_id and p.tenant_id = v_ev.tenant_id;
    if found then
      if v_pur.supplier_id is not null then
        perform private.dna_upsert_link_v860(v_ev.tenant_id, 'supplier', v_pur.supplier_id, coalesce(v_pur.supplier_name,''), 'supplied_in', 'purchase', v_pur.id, coalesce(v_pur.purchase_number,''), v_pur.doc_loc, v_pur.grand_total, jsonb_build_object('purchase_date', v_pur.purchase_date, 'status', v_pur.status), 'purchases', v_pur.id);
      end if;
      for v_pi_item in select * from public.purchase_items where purchase_id = v_pur.id and variant_id is not null loop
        perform private.dna_upsert_link_v860(v_ev.tenant_id, 'purchase', v_pur.id, coalesce(v_pur.purchase_number,''), 'procured_item', 'product_variant', v_pi_item.variant_id, coalesce(v_pi_item.sku, v_pi_item.product_name), v_pur.doc_loc, v_pi_item.quantity, jsonb_build_object('unit_cost', v_pi_item.unit_cost, 'line_total', v_pi_item.line_total), 'purchase_items', v_pi_item.id);
        if v_pur.supplier_id is not null then
          perform private.dna_upsert_link_v860(v_ev.tenant_id, 'supplier', v_pur.supplier_id, coalesce(v_pur.supplier_name,''), 'supplies_variant', 'product_variant', v_pi_item.variant_id, coalesce(v_pi_item.sku, v_pi_item.product_name), v_pur.doc_loc, v_pi_item.quantity, '{}'::jsonb, 'purchase_items', v_pi_item.id);
        end if;
      end loop;
    end if;

  elsif v_ev.entity_type = 'purchase_order' and v_ev.entity_id is not null then
    select * into v_po from public.purchase_orders_v480 where id = v_ev.entity_id and tenant_id = v_ev.tenant_id;
    if found and v_po.supplier_id is not null then
      perform private.dna_upsert_link_v860(v_ev.tenant_id, 'supplier', v_po.supplier_id, '', 'ordered_from', 'purchase_order', v_po.id, v_po.order_number, v_po.location_id, v_po.grand_total, jsonb_build_object('status', v_po.status), 'purchase_orders_v480', v_po.id);
    end if;

  elsif v_ev.entity_type = 'goods_receipt' and v_ev.entity_id is not null then
    select * into v_grn from public.goods_receipts_v484 where id = v_ev.entity_id and tenant_id = v_ev.tenant_id;
    if found then
      if v_grn.purchase_order_id is not null then
        perform private.dna_upsert_link_v860(v_ev.tenant_id, 'purchase_order', v_grn.purchase_order_id, '', 'received_via', 'goods_receipt', v_grn.id, v_grn.grn_number, v_grn.location_id, 1, jsonb_build_object('status', v_grn.status), 'goods_receipts_v484', v_grn.id);
      end if;
      if v_grn.supplier_id is not null then
        perform private.dna_upsert_link_v860(v_ev.tenant_id, 'supplier', v_grn.supplier_id, '', 'delivered_grn', 'goods_receipt', v_grn.id, v_grn.grn_number, v_grn.location_id, 1, '{}'::jsonb, 'goods_receipts_v484', v_grn.id);
      end if;
    end if;

  elsif v_ev.entity_type = 'purchase_invoice' and v_ev.entity_id is not null then
    select * into v_pinv from public.purchase_invoices_v484 where id = v_ev.entity_id and tenant_id = v_ev.tenant_id;
    if found then
      if v_pinv.purchase_order_id is not null then
        perform private.dna_upsert_link_v860(v_ev.tenant_id, 'purchase_order', v_pinv.purchase_order_id, '', 'invoiced_as', 'purchase_invoice', v_pinv.id, v_pinv.invoice_number, v_pinv.location_id, v_pinv.grand_total, jsonb_build_object('status', v_pinv.status), 'purchase_invoices_v484', v_pinv.id);
      end if;
      if v_pinv.supplier_id is not null then
        perform private.dna_upsert_link_v860(v_ev.tenant_id, 'supplier', v_pinv.supplier_id, '', 'billed_in', 'purchase_invoice', v_pinv.id, v_pinv.invoice_number, v_pinv.location_id, v_pinv.grand_total, '{}'::jsonb, 'purchase_invoices_v484', v_pinv.id);
      end if;
    end if;

  elsif v_ev.entity_type = 'journal' and v_ev.entity_id is not null then
    select * into v_jrn from public.journal_entries where id = v_ev.entity_id and tenant_id = v_ev.tenant_id;
    if found and v_jrn.source_id is not null and v_jrn.source_type is not null then
      perform private.dna_upsert_link_v860(v_ev.tenant_id, v_jrn.source_type, v_jrn.source_id, coalesce(v_jrn.source_reference,''), 'posted_to_journal', 'journal', v_jrn.id, v_jrn.entry_number, v_jrn.location_id, 1, jsonb_build_object('entry_date', v_jrn.entry_date, 'status', v_jrn.status), 'journal_entries', v_jrn.id);
    end if;

  elsif v_ev.entity_type = 'material_load' and v_ev.entity_id is not null then
    select * into v_load from public.aggregate_loads_v617 where id = v_ev.entity_id and tenant_id = v_ev.tenant_id;
    if found then
      if v_load.variant_id is not null then
        perform private.dna_upsert_link_v860(v_ev.tenant_id, 'material_load', v_load.id, v_load.load_number, 'carries_material', 'product_variant', v_load.variant_id, coalesce(v_load.product_name_snapshot,''), v_load.location_id, v_load.quantity, '{}'::jsonb, 'aggregate_loads_v617', v_load.id);
      end if;
      if v_load.customer_id is not null then
        perform private.dna_upsert_link_v860(v_ev.tenant_id, 'material_load', v_load.id, v_load.load_number, 'dispatched_to', 'customer', v_load.customer_id, '', v_load.location_id, v_load.quantity, '{}'::jsonb, 'aggregate_loads_v617', v_load.id);
      end if;
      if v_load.supplier_id is not null then
        perform private.dna_upsert_link_v860(v_ev.tenant_id, 'supplier', v_load.supplier_id, '', 'supplied_load', 'material_load', v_load.id, v_load.load_number, v_load.location_id, v_load.quantity, '{}'::jsonb, 'aggregate_loads_v617', v_load.id);
      end if;
      if v_load.sale_id is not null then
        perform private.dna_upsert_link_v860(v_ev.tenant_id, 'material_load', v_load.id, v_load.load_number, 'billed_via_sale', 'sale', v_load.sale_id, '', v_load.location_id, 1, '{}'::jsonb, 'aggregate_loads_v617', v_load.id);
      end if;
      if v_load.purchase_id is not null then
        perform private.dna_upsert_link_v860(v_ev.tenant_id, 'material_load', v_load.id, v_load.load_number, 'purchased_via', 'purchase', v_load.purchase_id, '', v_load.location_id, 1, '{}'::jsonb, 'aggregate_loads_v617', v_load.id);
      end if;
    end if;
  end if;
end;
$$;

-- 4. Full Rebuild RPC (Backfills & Reconciles Entire Tenant Business DNA Graph)
create or replace function public.dna_rebuild_index_v860(p_tenant_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_links integer := 0;
  v_snaps integer := 0;
begin
  if not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if not (private.erp_user_is_owner(p_tenant_id) or private.erp_has_permission(p_tenant_id, 'audit.manage') or private.erp_has_permission(p_tenant_id, 'settings.manage')) then
    raise exception 'Permission required to rebuild Business DNA index' using errcode = '42501';
  end if;

  -- Customer -> Sale links
  insert into public.dna_entity_links (tenant_id, from_entity_type, from_entity_id, from_entity_ref, relation_type, to_entity_type, to_entity_id, to_entity_ref, location_id, weight, metadata, source_table, source_id)
  select s.tenant_id, 'customer', s.customer_id, coalesce(s.customer_name,''), 'purchased_in', 'sale', s.id, coalesce(s.sale_number,''), o.location_id, s.grand_total, jsonb_build_object('sale_date', s.sale_date, 'status', s.status), 'sales', s.id
  from public.sales s
  left join public.document_origins o on o.tenant_id = s.tenant_id and o.entity_type = 'sale' and o.entity_id = s.id
  where s.tenant_id = p_tenant_id and s.customer_id is not null
  on conflict (tenant_id, from_entity_type, from_entity_id, relation_type, to_entity_type, to_entity_id, source_table, source_id) do update set
    from_entity_ref = excluded.from_entity_ref, to_entity_ref = excluded.to_entity_ref, location_id = excluded.location_id, weight = excluded.weight, updated_at = now();

  -- Sale -> Variant & Customer -> Variant links
  insert into public.dna_entity_links (tenant_id, from_entity_type, from_entity_id, from_entity_ref, relation_type, to_entity_type, to_entity_id, to_entity_ref, location_id, weight, metadata, source_table, source_id)
  select s.tenant_id, 'sale', s.id, coalesce(s.sale_number,''), 'contains_item', 'product_variant', si.variant_id, coalesce(si.sku, si.product_name), o.location_id, si.quantity, jsonb_build_object('line_total', si.line_total), 'sale_items', si.id
  from public.sale_items si
  join public.sales s on s.id = si.sale_id
  left join public.document_origins o on o.tenant_id = s.tenant_id and o.entity_type = 'sale' and o.entity_id = s.id
  where s.tenant_id = p_tenant_id and si.variant_id is not null
  on conflict (tenant_id, from_entity_type, from_entity_id, relation_type, to_entity_type, to_entity_id, source_table, source_id) do update set weight = excluded.weight, updated_at = now();

  -- Supplier -> Purchase -> Variant links
  insert into public.dna_entity_links (tenant_id, from_entity_type, from_entity_id, from_entity_ref, relation_type, to_entity_type, to_entity_id, to_entity_ref, location_id, weight, metadata, source_table, source_id)
  select p.tenant_id, 'supplier', p.supplier_id, coalesce(p.supplier_name,''), 'supplied_in', 'purchase', p.id, coalesce(p.purchase_number,''), o.location_id, p.grand_total, jsonb_build_object('purchase_date', p.purchase_date, 'status', p.status), 'purchases', p.id
  from public.purchases p
  left join public.document_origins o on o.tenant_id = p.tenant_id and o.entity_type = 'purchase' and o.entity_id = p.id
  where p.tenant_id = p_tenant_id and p.supplier_id is not null
  on conflict (tenant_id, from_entity_type, from_entity_id, relation_type, to_entity_type, to_entity_id, source_table, source_id) do update set weight = excluded.weight, updated_at = now();

  insert into public.dna_entity_links (tenant_id, from_entity_type, from_entity_id, from_entity_ref, relation_type, to_entity_type, to_entity_id, to_entity_ref, location_id, weight, metadata, source_table, source_id)
  select p.tenant_id, 'purchase', p.id, coalesce(p.purchase_number,''), 'procured_item', 'product_variant', pi.variant_id, coalesce(pi.sku, pi.product_name), o.location_id, pi.quantity, jsonb_build_object('unit_cost', pi.unit_cost), 'purchase_items', pi.id
  from public.purchase_items pi
  join public.purchases p on p.id = pi.purchase_id
  left join public.document_origins o on o.tenant_id = p.tenant_id and o.entity_type = 'purchase' and o.entity_id = p.id
  where p.tenant_id = p_tenant_id and pi.variant_id is not null
  on conflict (tenant_id, from_entity_type, from_entity_id, relation_type, to_entity_type, to_entity_id, source_table, source_id) do update set weight = excluded.weight, updated_at = now();

  -- PO -> GRN -> PI -> Supplier Payment -> Journal chain
  insert into public.dna_entity_links (tenant_id, from_entity_type, from_entity_id, from_entity_ref, relation_type, to_entity_type, to_entity_id, to_entity_ref, location_id, weight, metadata, source_table, source_id)
  select g.tenant_id, 'purchase_order', g.purchase_order_id, '', 'received_via', 'goods_receipt', g.id, g.grn_number, g.location_id, 1, '{}'::jsonb, 'goods_receipts_v484', g.id
  from public.goods_receipts_v484 g
  where g.tenant_id = p_tenant_id and g.purchase_order_id is not null
  on conflict (tenant_id, from_entity_type, from_entity_id, relation_type, to_entity_type, to_entity_id, source_table, source_id) do nothing;

  insert into public.dna_entity_links (tenant_id, from_entity_type, from_entity_id, from_entity_ref, relation_type, to_entity_type, to_entity_id, to_entity_ref, location_id, weight, metadata, source_table, source_id)
  select pi.tenant_id, 'purchase_order', pi.purchase_order_id, '', 'invoiced_as', 'purchase_invoice', pi.id, pi.invoice_number, pi.location_id, pi.grand_total, '{}'::jsonb, 'purchase_invoices_v484', pi.id
  from public.purchase_invoices_v484 pi
  where pi.tenant_id = p_tenant_id and pi.purchase_order_id is not null
  on conflict (tenant_id, from_entity_type, from_entity_id, relation_type, to_entity_type, to_entity_id, source_table, source_id) do nothing;

  insert into public.dna_entity_links (tenant_id, from_entity_type, from_entity_id, from_entity_ref, relation_type, to_entity_type, to_entity_id, to_entity_ref, location_id, weight, metadata, source_table, source_id)
  select je.tenant_id, je.source_type, je.source_id, coalesce(je.source_reference,''), 'posted_to_journal', 'journal', je.id, je.entry_number, je.location_id, 1, jsonb_build_object('entry_date', je.entry_date), 'journal_entries', je.id
  from public.journal_entries je
  where je.tenant_id = p_tenant_id and je.source_id is not null and je.source_type is not null
  on conflict (tenant_id, from_entity_type, from_entity_id, relation_type, to_entity_type, to_entity_id, source_table, source_id) do nothing;

  -- Entity Snapshots: Customers, Suppliers, Products/Variants, Staff, Branches
  insert into public.dna_entity_snapshots (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, metrics, freshness_at, updated_at)
  select c.tenant_id, 'customer', c.id, coalesce(c.tracking_code, c.phone, c.id::text), c.name, coalesce(c.phone, c.email, c.city, ''),
    jsonb_build_object('credit_limit', c.credit_limit, 'status', c.status, 'order_count', (select count(*) from public.sales s where s.tenant_id = c.tenant_id and s.customer_id = c.id and s.status = 'posted')),
    now(), now()
  from public.customers c where c.tenant_id = p_tenant_id
  on conflict (tenant_id, entity_type, entity_id) do update set metrics = excluded.metrics, title = excluded.title, freshness_at = now(), updated_at = now();

  insert into public.dna_entity_snapshots (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, metrics, freshness_at, updated_at)
  select s.tenant_id, 'supplier', s.id, coalesce(s.tracking_code, s.phone, s.id::text), s.name, coalesce(s.phone, s.email, s.city, ''),
    jsonb_build_object('status', s.status, 'purchase_count', (select count(*) from public.purchases p where p.tenant_id = s.tenant_id and p.supplier_id = s.id and p.status = 'posted')),
    now(), now()
  from public.suppliers s where s.tenant_id = p_tenant_id
  on conflict (tenant_id, entity_type, entity_id) do update set metrics = excluded.metrics, title = excluded.title, freshness_at = now(), updated_at = now();

  insert into public.dna_entity_snapshots (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, metrics, freshness_at, updated_at)
  select pv.tenant_id, 'product_variant', pv.id, coalesce(pv.sku, pv.barcode, pv.id::text), p.name || case when pv.name <> '' and pv.name <> p.name then ' · ' || pv.name else '' end, coalesce(pv.sku,''),
    jsonb_build_object('selling_price', pv.selling_price, 'cost_price', pv.cost_price, 'on_hand', coalesce((select sum(lsb.quantity) from public.location_stock_balances lsb where lsb.tenant_id = pv.tenant_id and lsb.variant_id = pv.id), 0)),
    now(), now()
  from public.product_variants pv join public.products p on p.id = pv.product_id where pv.tenant_id = p_tenant_id
  on conflict (tenant_id, entity_type, entity_id) do update set metrics = excluded.metrics, title = excluded.title, freshness_at = now(), updated_at = now();

  select count(*) into v_links from public.dna_entity_links where tenant_id = p_tenant_id and is_active = true;
  select count(*) into v_snaps from public.dna_entity_snapshots where tenant_id = p_tenant_id;

  insert into public.thq_read_model_freshness (tenant_id, model_key, freshness_status, last_refreshed_at, pending_events, failed_events, updated_at)
  values (p_tenant_id, 'business_dna', 'fresh', now(), 0, 0, now())
  on conflict (tenant_id, model_key) do update set
    freshness_status = 'fresh', last_refreshed_at = now(), pending_events = 0, failed_events = 0, version = thq_read_model_freshness.version + 1, updated_at = now();

  return jsonb_build_object('success', true, 'links_count', v_links, 'snapshots_count', v_snaps, 'rebuilt_at', now());
end;
$$;

-- 5. Entity Profile RPC (Customer/Product/Supplier/Employee/Branch/Transaction DNA)
create or replace function public.dna_entity_profile_v860(
  p_tenant_id uuid,
  p_entity_type text,
  p_entity_id uuid,
  p_location_id uuid default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_can_cost boolean;
  v_can_fin boolean;
  v_can_pay boolean;
  v_profile jsonb := '{}'::jsonb;
  v_metrics jsonb := '{}'::jsonb;
  v_neighbors jsonb := '[]'::jsonb;
  v_insights jsonb := '[]'::jsonb;
  v_timeline jsonb := '[]'::jsonb;
  v_snap public.dna_entity_snapshots%rowtype;
begin
  if not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');

  v_can_cost := private.erp_user_is_owner(p_tenant_id) or private.erp_has_permission(p_tenant_id, 'inventory.view_cost') or private.erp_has_permission(p_tenant_id, 'inventory.manage');
  v_can_fin := private.erp_user_is_owner(p_tenant_id) or private.erp_has_permission(p_tenant_id, 'accounting.view') or private.erp_has_permission(p_tenant_id, 'accounting.manage');
  v_can_pay := private.erp_user_is_owner(p_tenant_id) or private.erp_has_permission(p_tenant_id, 'staff.payroll') or private.erp_has_permission(p_tenant_id, 'attendance.payroll_transfer') or private.erp_has_permission(p_tenant_id, 'attendance.manage');

  if p_entity_type = 'customer' then
    select jsonb_build_object('id', c.id, 'name', c.name, 'phone', c.phone, 'email', c.email, 'tax_number', c.tax_number, 'city', c.city, 'credit_limit', c.credit_limit, 'status', c.status, 'tracking_code', c.tracking_code)
    into v_profile from public.customers c where c.id = p_entity_id and c.tenant_id = p_tenant_id;

    select jsonb_build_object(
      'sales_count', count(*) filter (where s.status = 'posted'),
      'lifetime_sales', round(coalesce(sum(s.grand_total) filter (where s.status = 'posted'), 0), 2),
      'avg_order_value', round(coalesce(avg(s.grand_total) filter (where s.status = 'posted'), 0), 2),
      'last_sale_date', max(s.sale_date) filter (where s.status = 'posted'),
      'lifetime_profit', case when v_can_cost then round(coalesce(sum(s.gross_profit) filter (where s.status = 'posted'), 0), 2) else null end
    )
    into v_metrics
    from public.sales s
    left join public.document_origins o on o.tenant_id = s.tenant_id and o.entity_type = 'sale' and o.entity_id = s.id
    where s.tenant_id = p_tenant_id and s.customer_id = p_entity_id
      and private.erp_document_scope_allowed(p_tenant_id, o.location_id, p_location_id, 'view');

  elsif p_entity_type = 'supplier' then
    select jsonb_build_object('id', s.id, 'name', s.name, 'phone', s.phone, 'email', s.email, 'tax_number', s.tax_number, 'city', s.city, 'status', s.status, 'tracking_code', s.tracking_code)
    into v_profile from public.suppliers s where s.id = p_entity_id and s.tenant_id = p_tenant_id;

    select jsonb_build_object(
      'purchase_count', count(*) filter (where p.status = 'posted'),
      'lifetime_spend', case when v_can_cost or v_can_fin then round(coalesce(sum(p.grand_total) filter (where p.status = 'posted'), 0), 2) else null end,
      'last_purchase_date', max(p.purchase_date) filter (where p.status = 'posted')
    )
    into v_metrics
    from public.purchases p
    left join public.document_origins o on o.tenant_id = p.tenant_id and o.entity_type = 'purchase' and o.entity_id = p.id
    where p.tenant_id = p_tenant_id and p.supplier_id = p_entity_id
      and private.erp_document_scope_allowed(p_tenant_id, o.location_id, p_location_id, 'view');

  elsif p_entity_type in ('product','product_variant') then
    select jsonb_build_object('variant_id', pv.id, 'product_id', p.id, 'name', p.name, 'variant_name', pv.name, 'sku', pv.sku, 'barcode', pv.barcode, 'selling_price', pv.selling_price, 'cost_price', case when v_can_cost then pv.cost_price else null end, 'reorder_level', pv.reorder_level, 'status', pv.status)
    into v_profile
    from public.product_variants pv
    join public.products p on p.id = pv.product_id
    where pv.tenant_id = p_tenant_id and (pv.id = p_entity_id or p.id = p_entity_id)
    order by pv.is_default desc limit 1;

    select jsonb_build_object(
      'on_hand_qty', round(coalesce(sum(lsb.quantity), 0), 3),
      'reserved_qty', round(coalesce(sum(lsb.reserved_quantity), 0), 3),
      'damaged_qty', round(coalesce(sum(lsb.damaged_quantity), 0), 3),
      'stock_value', case when v_can_cost then round(coalesce(sum(lsb.quantity * lsb.average_cost), 0), 2) else null end
    )
    into v_metrics
    from public.location_stock_balances lsb
    where lsb.tenant_id = p_tenant_id
      and lsb.variant_id = coalesce(nullif(v_profile->>'variant_id','')::uuid, p_entity_id)
      and private.erp_document_scope_allowed(p_tenant_id, lsb.location_id, p_location_id, 'view');

  elsif p_entity_type = 'staff' then
    select jsonb_build_object('id', sm.id, 'staff_code', sm.staff_code, 'name', sm.name, 'location_id', sm.location_id, 'job_role', sm.job_role, 'wage_basis', sm.wage_basis, 'base_rate', case when v_can_pay then sm.base_rate else null end, 'overtime_rate', case when v_can_pay then sm.overtime_rate else null end, 'active', sm.active)
    into v_profile from public.staff_members_v630 sm
    where sm.tenant_id = p_tenant_id and sm.id = p_entity_id
      and private.erp_document_scope_allowed(p_tenant_id, sm.location_id, p_location_id, 'view');
    if v_profile is null then
      raise exception 'Staff record not accessible' using errcode = '42501';
    end if;

  elsif p_entity_type = 'branch' then
    select jsonb_build_object('id', bl.id, 'code', bl.location_code, 'name', bl.name, 'location_type', bl.location_type, 'hierarchy_role', bl.hierarchy_role, 'active', bl.active)
    into v_profile from public.business_locations bl
    where bl.tenant_id = p_tenant_id and bl.id = p_entity_id
      and private.erp_document_scope_allowed(p_tenant_id, bl.id, p_location_id, 'view');
  end if;

  if coalesce(v_profile, '{}'::jsonb) = '{}'::jsonb then
    select * into v_snap from public.dna_entity_snapshots
    where tenant_id = p_tenant_id and entity_type = p_entity_type and entity_id = p_entity_id;
    if found then
      v_profile := jsonb_build_object('id', v_snap.entity_id, 'entity_ref', v_snap.entity_ref, 'title', v_snap.title, 'subtitle', v_snap.subtitle);
      v_metrics := v_snap.metrics;
    end if;
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'direction', case when l.from_entity_id = p_entity_id then 'outbound' else 'inbound' end,
    'relation_type', l.relation_type,
    'entity_type', case when l.from_entity_id = p_entity_id then l.to_entity_type else l.from_entity_type end,
    'entity_id', case when l.from_entity_id = p_entity_id then l.to_entity_id else l.from_entity_id end,
    'entity_ref', case when l.from_entity_id = p_entity_id then l.to_entity_ref else l.from_entity_ref end,
    'weight', case when (case when l.from_entity_id = p_entity_id then l.to_entity_type else l.from_entity_type end) in ('journal','purchase') and not v_can_fin and not v_can_cost then null else l.weight end
  ) order by l.updated_at desc), '[]'::jsonb)
  into v_neighbors
  from (
    select * from public.dna_entity_links
    where tenant_id = p_tenant_id and is_active = true
      and (from_entity_id = p_entity_id or to_entity_id = p_entity_id)
      and (location_id is null or private.erp_document_scope_allowed(p_tenant_id, location_id, p_location_id, 'view'))
      and (v_can_fin or (from_entity_type <> 'journal' and to_entity_type <> 'journal'))
    order by updated_at desc limit 50
  ) l;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', i.id, 'engine', i.engine, 'severity', i.severity, 'title', i.title, 'status', i.status, 'impacted_amount', case when v_can_cost or v_can_fin then i.impacted_amount else null end
  ) order by i.created_at desc), '[]'::jsonb)
  into v_insights
  from (
    select * from public.erp_intelligence_insights
    where tenant_id = p_tenant_id
      and affected_entity_id = p_entity_id::text
      and (location_id is null or private.erp_document_scope_allowed(p_tenant_id, location_id, p_location_id, 'view'))
    order by created_at desc limit 15
  ) i;

  select coalesce(jsonb_agg(jsonb_build_object(
    'event_time', ts.event_time, 'action', ts.action, 'entity_type', ts.entity_type, 'entity_reference', ts.entity_reference, 'actor_name', ts.actor_name, 'source_module', ts.source_module
  ) order by ts.event_time desc), '[]'::jsonb)
  into v_timeline
  from (
    select * from public.transaction_story_events_v600
    where tenant_id = p_tenant_id
      and (entity_id = p_entity_id or root_entity_id = p_entity_id)
      and (location_id is null or private.erp_document_scope_allowed(p_tenant_id, location_id, p_location_id, 'view'))
    order by event_time desc limit 25
  ) ts;

  return jsonb_build_object(
    'entity_type', p_entity_type,
    'entity_id', p_entity_id,
    'profile', coalesce(v_profile, '{}'::jsonb),
    'metrics', coalesce(v_metrics, '{}'::jsonb),
    'neighbors', v_neighbors,
    'insights', v_insights,
    'timeline', v_timeline,
    'capabilities', jsonb_build_object('cost_visible', v_can_cost, 'finance_visible', v_can_fin, 'payroll_visible', v_can_pay)
  );
end;
$$;

-- 6. Relationship Graph Explorer RPC (Depth 1..3 BFS, permission-filtered)
create or replace function public.dna_relationship_graph_v860(
  p_tenant_id uuid,
  p_entity_type text,
  p_entity_id uuid,
  p_location_id uuid default null,
  p_depth integer default 2
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_depth integer := greatest(1, least(coalesce(p_depth, 2), 3));
  v_can_fin boolean;
  v_edges jsonb := '[]'::jsonb;
  v_nodes jsonb := '[]'::jsonb;
begin
  if not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');
  v_can_fin := private.erp_user_is_owner(p_tenant_id) or private.erp_has_permission(p_tenant_id, 'accounting.view') or private.erp_has_permission(p_tenant_id, 'accounting.manage');

  with recursive walk as (
    select 1 as hop, l.id, l.from_entity_type, l.from_entity_id, l.from_entity_ref, l.relation_type, l.to_entity_type, l.to_entity_id, l.to_entity_ref, l.weight
    from public.dna_entity_links l
    where l.tenant_id = p_tenant_id and l.is_active = true
      and (l.from_entity_id = p_entity_id or l.to_entity_id = p_entity_id)
      and (l.location_id is null or private.erp_document_scope_allowed(p_tenant_id, l.location_id, p_location_id, 'view'))
      and (v_can_fin or (l.from_entity_type <> 'journal' and l.to_entity_type <> 'journal'))
    union
    select w.hop + 1, l.id, l.from_entity_type, l.from_entity_id, l.from_entity_ref, l.relation_type, l.to_entity_type, l.to_entity_id, l.to_entity_ref, l.weight
    from walk w
    join public.dna_entity_links l on l.tenant_id = p_tenant_id and l.is_active = true
      and (l.from_entity_id in (w.from_entity_id, w.to_entity_id) or l.to_entity_id in (w.from_entity_id, w.to_entity_id))
    where w.hop < v_depth
      and (l.location_id is null or private.erp_document_scope_allowed(p_tenant_id, l.location_id, p_location_id, 'view'))
      and (v_can_fin or (l.from_entity_type <> 'journal' and l.to_entity_type <> 'journal'))
  ),
  distinct_edges as (
    select distinct on (id) * from walk limit 150
  ),
  node_set as (
    select p_entity_type as entity_type, p_entity_id as entity_id, '' as entity_ref
    union
    select from_entity_type, from_entity_id, from_entity_ref from distinct_edges
    union
    select to_entity_type, to_entity_id, to_entity_ref from distinct_edges
  )
  select
    coalesce((select jsonb_agg(jsonb_build_object(
      'id', e.id, 'from_type', e.from_entity_type, 'from_id', e.from_entity_id,
      'relation', e.relation_type, 'to_type', e.to_entity_type, 'to_id', e.to_entity_id,
      'weight', case when v_can_fin or (e.from_entity_type not in ('journal') and e.to_entity_type not in ('journal')) then e.weight else null end
    )) from distinct_edges e), '[]'::jsonb),
    coalesce((select jsonb_agg(jsonb_build_object(
      'entity_type', n.entity_type,
      'entity_id', n.entity_id,
      'label', coalesce(nullif(s.title,''), nullif(n.entity_ref,''), n.entity_id::text),
      'subtitle', coalesce(s.subtitle,'')
    )) from (select distinct on (entity_type, entity_id) * from node_set) n
       left join public.dna_entity_snapshots s on s.tenant_id = p_tenant_id and s.entity_type = n.entity_type and s.entity_id = n.entity_id), '[]'::jsonb)
  into v_edges, v_nodes;

  return jsonb_build_object('root_type', p_entity_type, 'root_id', p_entity_id, 'depth', v_depth, 'nodes', v_nodes, 'edges', v_edges);
end;
$$;

-- 7. Transaction Lineage RPC
create or replace function public.dna_transaction_lineage_v860(
  p_tenant_id uuid,
  p_entity_type text,
  p_entity_id uuid,
  p_location_id uuid default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_graph jsonb;
  v_story jsonb := '[]'::jsonb;
begin
  v_graph := public.dna_relationship_graph_v860(p_tenant_id, p_entity_type, p_entity_id, p_location_id, 3);

  select coalesce(jsonb_agg(jsonb_build_object(
    'event_sequence', t.event_sequence,
    'correlation_id', t.correlation_id,
    'entity_type', t.entity_type,
    'entity_id', t.entity_id,
    'entity_reference', t.entity_reference,
    'action', t.action,
    'source_module', t.source_module,
    'actor_name', t.actor_name,
    'event_time', t.event_time
  ) order by t.event_sequence asc), '[]'::jsonb)
  into v_story
  from public.transaction_story_events_v600 t
  where t.tenant_id = p_tenant_id
    and (t.root_entity_id = p_entity_id or t.entity_id = p_entity_id)
    and (t.location_id is null or private.erp_document_scope_allowed(p_tenant_id, t.location_id, p_location_id, 'view'));

  return v_graph || jsonb_build_object('story_events', v_story);
end;
$$;

-- 8. Data Detective Scan & Task Preparation
create or replace function public.dna_data_detective_scan_v860(
  p_tenant_id uuid,
  p_location_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_cnt integer := 0;
begin
  if not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');

  -- 1. Products missing GST tax profile
  insert into public.dna_data_quality_issues (tenant_id, issue_code, severity, entity_type, entity_id, entity_ref, title, description, recommended_action, dedup_key)
  select p.tenant_id, 'MISSING_GST_PROFILE', 'medium', 'product', p.id, coalesce(p.tracking_code, p.name),
    'Missing GST tax profile: ' || p.name,
    'Product lacks a saved gst_product_tax_profiles_v520 classification (HSN/SAC), blocking GST invoice calculation.',
    'Open Product GST Profile and validate HSN/SAC tax classification.',
    'MISSING_GST_PROFILE:' || p.id::text
  from public.products p
  where p.tenant_id = p_tenant_id and coalesce(p.status,'active') = 'active'
    and not exists (select 1 from public.gst_product_tax_profiles_v520 gp where gp.tenant_id = p.tenant_id and gp.product_id = p.id)
  on conflict (tenant_id, dedup_key) do update set updated_at = now(), status = case when dna_data_quality_issues.status = 'resolved' then 'open' else dna_data_quality_issues.status end;

  -- 2. Stock variants missing cost_price
  insert into public.dna_data_quality_issues (tenant_id, issue_code, severity, entity_type, entity_id, entity_ref, title, description, recommended_action, dedup_key)
  select pv.tenant_id, 'MISSING_COST_PRICE', 'medium', 'product_variant', pv.id, coalesce(pv.sku, pv.name),
    'Zero cost price on stock variant: ' || coalesce(pv.sku, pv.name),
    'Active stock variant has cost_price <= 0, skewing margin and inventory valuation insights.',
    'Verify supplier purchase cost or update standard cost via authorized inventory master edit.',
    'MISSING_COST_PRICE:' || pv.id::text
  from public.product_variants pv
  join public.products p on p.id = pv.product_id
  where pv.tenant_id = p_tenant_id and coalesce(pv.status,'active') = 'active'
    and coalesce(p.item_type,'stock') <> 'service'
    and coalesce(pv.cost_price, 0) <= 0
  on conflict (tenant_id, dedup_key) do update set updated_at = now();

  -- 3. Posted sales missing GL journal entry
  insert into public.dna_data_quality_issues (tenant_id, location_id, issue_code, severity, entity_type, entity_id, entity_ref, title, description, recommended_action, dedup_key)
  select s.tenant_id, o.location_id, 'UNLINKED_SALE_JOURNAL', 'high', 'sale', s.id, coalesce(s.sale_number, s.id::text),
    'Posted sale missing accounting journal: ' || coalesce(s.sale_number, s.id::text),
    'Sale is posted without a corresponding posted journal_entries record.',
    'Inspect accounting integrity report and create authorized journal correction.',
    'UNLINKED_SALE_JOURNAL:' || s.id::text
  from public.sales s
  left join public.document_origins o on o.tenant_id = s.tenant_id and o.entity_type = 'sale' and o.entity_id = s.id
  where s.tenant_id = p_tenant_id and s.status = 'posted'
    and private.erp_document_scope_allowed(p_tenant_id, o.location_id, p_location_id, 'view')
    and not exists (select 1 from public.journal_entries je where je.tenant_id = s.tenant_id and je.source_type = 'sale' and je.source_id = s.id and je.status = 'posted')
  on conflict (tenant_id, dedup_key) do update set updated_at = now();

  -- 4. Duplicate customer phone candidates
  insert into public.dna_data_quality_issues (tenant_id, issue_code, severity, entity_type, entity_id, entity_ref, title, description, recommended_action, evidence, dedup_key)
  select p_tenant_id, 'DUPLICATE_CUSTOMER_PHONE', 'low', 'customer', min(id)::uuid, regexp_replace(phone, '\D', '', 'g'),
    'Potential duplicate customers sharing phone ' || regexp_replace(phone, '\D', '', 'g'),
    'Multiple active customer records share the same normalized phone number.',
    'Review duplicate customer records and merge/deactivate through authorized Customer Master workflow.',
    jsonb_build_object('count', count(*), 'names', array_agg(name)),
    'DUP_CUST_PHONE:' || regexp_replace(phone, '\D', '', 'g')
  from public.customers
  where tenant_id = p_tenant_id and coalesce(status,'active') = 'active' and length(regexp_replace(coalesce(phone,''), '\D', '', 'g')) >= 8
  group by regexp_replace(phone, '\D', '', 'g')
  having count(*) > 1
  on conflict (tenant_id, dedup_key) do update set evidence = excluded.evidence, updated_at = now();

  select count(*) into v_cnt from public.dna_data_quality_issues where tenant_id = p_tenant_id and status in ('open','acknowledged');
  return jsonb_build_object('success', true, 'open_issues', v_cnt, 'scanned_at', now());
end;
$$;

create or replace function public.dna_data_detective_list_v860(
  p_tenant_id uuid,
  p_location_id uuid default null,
  p_status text default 'open',
  p_limit integer default 100
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_rows jsonb;
begin
  if not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');

  select coalesce(jsonb_agg(row_to_json(sub)), '[]'::jsonb)
  into v_rows
  from (
    select d.*
    from public.dna_data_quality_issues d
    where d.tenant_id = p_tenant_id
      and (d.location_id is null or private.erp_document_scope_allowed(p_tenant_id, d.location_id, p_location_id, 'view'))
      and (nullif(trim(coalesce(p_status,'')), '') is null or d.status = p_status)
    order by case d.severity when 'critical' then 1 when 'high' then 2 when 'medium' then 3 else 4 end, d.detected_at desc
    limit greatest(1, least(coalesce(p_limit, 100), 300))
  ) sub;

  return jsonb_build_object('issues', v_rows);
end;
$$;

grant execute on function public.dna_rebuild_index_v860(uuid) to authenticated, service_role;
grant execute on function public.dna_entity_profile_v860(uuid, text, uuid, uuid) to authenticated, service_role;
grant execute on function public.dna_relationship_graph_v860(uuid, text, uuid, uuid, integer) to authenticated, service_role;
grant execute on function public.dna_transaction_lineage_v860(uuid, text, uuid, uuid) to authenticated, service_role;
grant execute on function public.dna_data_detective_scan_v860(uuid, uuid) to authenticated, service_role;
grant execute on function public.dna_data_detective_list_v860(uuid, uuid, text, integer) to authenticated, service_role;

revoke all on function public.dna_rebuild_index_v860(uuid) from public, anon;
revoke all on function public.dna_entity_profile_v860(uuid, text, uuid, uuid) from public, anon;
revoke all on function public.dna_relationship_graph_v860(uuid, text, uuid, uuid, integer) from public, anon;
revoke all on function public.dna_transaction_lineage_v860(uuid, text, uuid, uuid) from public, anon;
revoke all on function public.dna_data_detective_scan_v860(uuid, uuid) from public, anon;
revoke all on function public.dna_data_detective_list_v860(uuid, uuid, text, integer) from public, anon;

insert into public.thq_schema_releases (migration_no, schema_version, release_name, notes)
values (
  736,
  'v8.6.1',
  'four_pillars_business_dna_foundation',
  'Release 1 Pillar 04 (Workstream B): Business DNA entity relationship graph, transaction lineage, entity profiles, incremental outbox ingestion, full index rebuild, and Data Detective scanner.'
)
on conflict (migration_no) do update set
  schema_version = excluded.schema_version,
  release_name = excluded.release_name,
  applied_at = now(),
  notes = excluded.notes;

commit;
