-- ============================================================================
-- Migration: 20261207152000_four_pillars_universal_search_foundation.sql
-- Purpose: THQ ERP Four-Pillar Ecosystem — Release 1 Pillar 02 (Workstream D)
--          Universal Search Index (FTS + pg_trgm GIN), Permission/Location
--          Trimmed Search RPC (thq_universal_search_v860), History & Saved
--          Queries, Live Outbox Ingestion, Full Index Rebuild, and Security
--          Hardening of global_search_v4.
-- Schema release: #737 (v8.6.2)
-- ============================================================================

begin;

-- 1. Unified Permission-Aware Search Documents, History & Saved Queries
create table if not exists public.thq_search_documents (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  entity_type text not null,
  entity_id uuid not null,
  entity_ref text not null default '',
  title text not null,
  subtitle text not null default '',
  module_key text not null,
  location_id uuid null references public.business_locations(id) on delete set null,
  required_permissions text[] not null default '{}'::text[],
  is_sensitive_cost boolean not null default false,
  doc_date date null,
  search_text text not null,
  search_tsv tsvector generated always as (
    to_tsvector('simple', coalesce(title,'') || ' ' || coalesce(entity_ref,'') || ' ' || coalesce(subtitle,'') || ' ' || coalesce(search_text,''))
  ) stored,
  metadata jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  primary key (tenant_id, entity_type, entity_id)
);

create index if not exists idx_thq_search_tsv
  on public.thq_search_documents using gin (search_tsv);

do $$
begin
  create index if not exists idx_thq_search_trgm
    on public.thq_search_documents using gin (search_text extensions.gin_trgm_ops);
exception when others then
  raise notice 'Trigram index skipped: %', sqlerrm;
end $$;

create index if not exists idx_thq_search_scope
  on public.thq_search_documents (tenant_id, entity_type, location_id, doc_date desc);

create table if not exists public.thq_search_history (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  user_id uuid not null default auth.uid(),
  query_text text not null,
  mode text not null default 'search' check (mode in ('search','ask','command')),
  result_count integer not null default 0,
  selected_entity_type text null,
  selected_entity_id uuid null,
  created_at timestamptz not null default now()
);

create index if not exists idx_thq_search_history_user
  on public.thq_search_history (tenant_id, user_id, created_at desc);

create table if not exists public.thq_search_saved_queries (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  user_id uuid not null default auth.uid(),
  label text not null,
  query_text text not null,
  mode text not null default 'search' check (mode in ('search','ask','command')),
  filters jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

alter table public.thq_search_documents enable row level security;
alter table public.thq_search_history enable row level security;
alter table public.thq_search_saved_queries enable row level security;

revoke all on public.thq_search_documents from public, anon, authenticated;
revoke all on public.thq_search_history from public, anon, authenticated;
revoke all on public.thq_search_saved_queries from public, anon, authenticated;

-- 2. Single-Document Upsert & Outbox Incremental Subscriber
create or replace function private.search_upsert_doc_v860(
  p_tenant_id uuid,
  p_entity_type text,
  p_entity_id uuid,
  p_entity_ref text,
  p_title text,
  p_subtitle text,
  p_module_key text,
  p_location_id uuid,
  p_perms text[],
  p_doc_date date,
  p_extra_text text,
  p_metadata jsonb default '{}'::jsonb
)
returns void
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_norm text;
begin
  if p_tenant_id is null or p_entity_id is null or nullif(trim(coalesce(p_title,'')), '') is null then
    return;
  end if;
  v_norm := lower(trim(concat_ws(' ', p_title, p_entity_ref, p_subtitle, p_extra_text)));

  insert into public.thq_search_documents (
    tenant_id, entity_type, entity_id, entity_ref, title, subtitle,
    module_key, location_id, required_permissions, doc_date, search_text, metadata, updated_at
  ) values (
    p_tenant_id, p_entity_type, p_entity_id, coalesce(p_entity_ref, ''), trim(p_title), coalesce(p_subtitle, ''),
    coalesce(p_module_key, 'dashboard'), p_location_id, coalesce(p_perms, '{}'::text[]),
    p_doc_date, v_norm, coalesce(p_metadata, '{}'::jsonb), now()
  )
  on conflict (tenant_id, entity_type, entity_id) do update set
    entity_ref = excluded.entity_ref,
    title = excluded.title,
    subtitle = excluded.subtitle,
    module_key = excluded.module_key,
    location_id = excluded.location_id,
    required_permissions = excluded.required_permissions,
    doc_date = excluded.doc_date,
    search_text = excluded.search_text,
    metadata = excluded.metadata,
    updated_at = now();
end;
$$;

create or replace function private.search_ingest_domain_event_v860(p_event_id uuid)
returns void
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_ev public.thq_domain_events%rowtype;
  r record;
begin
  select * into v_ev from public.thq_domain_events where id = p_event_id;
  if not found or v_ev.entity_id is null then return; end if;

  if v_ev.entity_type in ('product','product_variant') then
    for r in
      select pv.tenant_id, pv.id as eid, coalesce(p.tracking_code, pv.sku) as eref,
             p.name || case when coalesce(pv.name,'') <> '' and pv.name <> p.name then ' · ' || pv.name else '' end as title,
             concat_ws(' • ', 'SKU ' || pv.sku, nullif(pv.part_number,''), nullif(pv.barcode,'')) as sub,
             coalesce(p.description,'') as extra
      from public.product_variants pv
      join public.products p on p.id = pv.product_id
      where pv.tenant_id = v_ev.tenant_id and (pv.id = v_ev.entity_id or p.id = v_ev.entity_id)
    loop
      perform private.search_upsert_doc_v860(r.tenant_id, 'product', r.eid, r.eref, r.title, r.sub, 'inventory', null, array['inventory.view','inventory.manage','sales.view'], null, r.extra);
    end loop;

  elsif v_ev.entity_type = 'customer' then
    select * into r from public.customers where id = v_ev.entity_id and tenant_id = v_ev.tenant_id;
    if found then
      perform private.search_upsert_doc_v860(r.tenant_id, 'customer', r.id, coalesce(r.tracking_code, r.phone), r.name, concat_ws(' • ', r.phone, r.email, r.tax_number, r.city), 'customers', null, array['customers.view','customers.manage','sales.view'], r.created_at::date, coalesce(r.notes,''));
    end if;

  elsif v_ev.entity_type = 'supplier' then
    select * into r from public.suppliers where id = v_ev.entity_id and tenant_id = v_ev.tenant_id;
    if found then
      perform private.search_upsert_doc_v860(r.tenant_id, 'supplier', r.id, coalesce(r.tracking_code, r.phone), r.name, concat_ws(' • ', r.phone, r.email, r.tax_number, r.city), 'suppliers', null, array['suppliers.view','suppliers.manage','purchases.view'], r.created_at::date, coalesce(r.notes,''));
    end if;

  elsif v_ev.entity_type = 'sale' then
    select s.*, o.location_id as loc into r from public.sales s
    left join public.document_origins o on o.tenant_id = s.tenant_id and o.entity_type = 'sale' and o.entity_id = s.id
    where s.id = v_ev.entity_id and s.tenant_id = v_ev.tenant_id;
    if found then
      perform private.search_upsert_doc_v860(r.tenant_id, 'sale', r.id, coalesce(r.tracking_code, r.sale_number), r.sale_number, concat_ws(' • ', r.customer_name, '₹' || round(r.grand_total,2)::text, r.status), 'sales', r.loc, array['sales.view','sales.manage','sales.create'], r.sale_date, coalesce(r.customer_phone,'') || ' ' || coalesce(r.customer_tax_number,''));
    end if;

  elsif v_ev.entity_type = 'purchase' then
    select p.*, o.location_id as loc into r from public.purchases p
    left join public.document_origins o on o.tenant_id = p.tenant_id and o.entity_type = 'purchase' and o.entity_id = p.id
    where p.id = v_ev.entity_id and p.tenant_id = v_ev.tenant_id;
    if found then
      perform private.search_upsert_doc_v860(r.tenant_id, 'purchase', r.id, coalesce(r.tracking_code, r.purchase_number), r.purchase_number, concat_ws(' • ', r.supplier_name, '₹' || round(r.grand_total,2)::text, r.status), 'purchases', r.loc, array['purchases.view','purchases.manage','purchases.create'], r.purchase_date, coalesce(r.supplier_invoice_number,''));
    end if;

  elsif v_ev.entity_type = 'purchase_order' then
    select * into r from public.purchase_orders_v480 where id = v_ev.entity_id and tenant_id = v_ev.tenant_id;
    if found then
      perform private.search_upsert_doc_v860(r.tenant_id, 'purchase_order', r.id, r.order_number, r.order_number, concat_ws(' • ', r.status, '₹' || round(r.grand_total,2)::text), 'purchases', r.location_id, array['purchases.view','purchases.manage'], r.order_date, coalesce(r.notes,''));
    end if;

  elsif v_ev.entity_type = 'journal' then
    select * into r from public.journal_entries where id = v_ev.entity_id and tenant_id = v_ev.tenant_id;
    if found then
      perform private.search_upsert_doc_v860(r.tenant_id, 'journal', r.id, r.entry_number, r.entry_number, concat_ws(' • ', r.source_type, r.source_reference, r.description), 'accounting', r.location_id, array['accounting.view','accounting.manage'], r.entry_date, coalesce(r.source_reference,''));
    end if;

  elsif v_ev.entity_type = 'material_load' then
    select * into r from public.aggregate_loads_v617 where id = v_ev.entity_id and tenant_id = v_ev.tenant_id;
    if found then
      perform private.search_upsert_doc_v860(r.tenant_id, 'material_load', r.id, r.load_number, r.load_number, concat_ws(' • ', r.direction, r.product_name_snapshot, r.vehicle_registration_snapshot, r.status), 'material_yard', r.location_id, array['material_yard.view','material_yard.manage'], r.load_date, coalesce(r.driver_name_snapshot,'') || ' ' || coalesce(r.destination_name,''));
    end if;

  elsif v_ev.entity_type = 'staff' then
    select * into r from public.staff_members_v630 where id = v_ev.entity_id and tenant_id = v_ev.tenant_id;
    if found then
      perform private.search_upsert_doc_v860(r.tenant_id, 'staff', r.id, r.staff_code, r.name, concat_ws(' • ', r.staff_code, r.job_role, r.department), 'attendance', r.location_id, array['attendance.view','attendance.view_all','attendance.manage','staff.view'], null, coalesce(r.phone,''));
    end if;

  elsif v_ev.entity_type = 'stock_transfer' then
    select t.*, fl.location_code as fc, tl.location_code as tc into r
    from public.stock_transfers t join public.business_locations fl on fl.id=t.from_location_id join public.business_locations tl on tl.id=t.to_location_id
    where t.id = v_ev.entity_id and t.tenant_id = v_ev.tenant_id;
    if found then
      perform private.search_upsert_doc_v860(r.tenant_id, 'stock_transfer', r.id, r.transfer_number, r.transfer_number, r.fc || ' → ' || r.tc || ' • ' || r.status, 'stock_transfers', r.from_location_id, array['inventory.view','inventory.manage','stock_transfers.view'], r.created_at::date, coalesce(r.notes,''));
    end if;

  elsif v_ev.entity_type = 'task' then
    select * into r from public.business_tasks where id = v_ev.entity_id and tenant_id = v_ev.tenant_id;
    if found then
      perform private.search_upsert_doc_v860(r.tenant_id, 'task', r.id, r.id::text, r.title, concat_ws(' • ', r.status, r.priority, r.description), 'tasks', r.location_id, array['tasks.view','tasks.manage'], r.created_at::date, coalesce(r.description,''));
    end if;
  end if;
end;
$$;

-- 3. Full Tenant Search Index Rebuild (Deterministic Backfill)
create or replace function public.search_rebuild_index_v860(p_tenant_id uuid)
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
  if not (private.erp_user_is_owner(p_tenant_id) or private.erp_has_permission(p_tenant_id, 'settings.manage') or private.erp_has_permission(p_tenant_id, 'audit.manage')) then
    raise exception 'Permission required to rebuild search index' using errcode = '42501';
  end if;

  -- Products & Variants
  insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, search_text, updated_at)
  select p.tenant_id, 'product', pv.id, coalesce(p.tracking_code, pv.sku),
    p.name || case when coalesce(pv.name,'') <> '' and pv.name <> p.name then ' · ' || pv.name else '' end,
    concat_ws(' • ', 'SKU ' || pv.sku, nullif(pv.part_number,''), nullif(pv.barcode,'')),
    'inventory', null::uuid, array['inventory.view','inventory.manage','sales.view'],
    lower(concat_ws(' ', p.name, pv.name, pv.sku, pv.barcode, pv.part_number, p.tracking_code, p.description)), now()
  from public.product_variants pv join public.products p on p.id = pv.product_id
  where pv.tenant_id = p_tenant_id
  on conflict (tenant_id, entity_type, entity_id) do update set
    title = excluded.title, subtitle = excluded.subtitle, search_text = excluded.search_text, updated_at = now();

  -- Customers
  insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, doc_date, search_text, updated_at)
  select c.tenant_id, 'customer', c.id, coalesce(c.tracking_code, c.phone, ''), c.name,
    concat_ws(' • ', c.phone, c.email, c.tax_number, c.city),
    'customers', null::uuid, array['customers.view','customers.manage','sales.view'], c.created_at::date,
    lower(concat_ws(' ', c.name, c.phone, c.email, c.tax_number, c.tracking_code, c.city)), now()
  from public.customers c where c.tenant_id = p_tenant_id
  on conflict (tenant_id, entity_type, entity_id) do update set
    title = excluded.title, subtitle = excluded.subtitle, search_text = excluded.search_text, updated_at = now();

  -- Suppliers
  insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, doc_date, search_text, updated_at)
  select s.tenant_id, 'supplier', s.id, coalesce(s.tracking_code, s.phone, ''), s.name,
    concat_ws(' • ', s.phone, s.email, s.tax_number, s.city),
    'suppliers', null::uuid, array['suppliers.view','suppliers.manage','purchases.view'], s.created_at::date,
    lower(concat_ws(' ', s.name, s.phone, s.email, s.tax_number, s.tracking_code, s.city)), now()
  from public.suppliers s where s.tenant_id = p_tenant_id
  on conflict (tenant_id, entity_type, entity_id) do update set
    title = excluded.title, subtitle = excluded.subtitle, search_text = excluded.search_text, updated_at = now();

  -- Sales
  insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, doc_date, search_text, updated_at)
  select s.tenant_id, 'sale', s.id, coalesce(s.tracking_code, s.sale_number), s.sale_number,
    concat_ws(' • ', s.customer_name, '₹' || round(s.grand_total,2)::text, s.status),
    'sales', o.location_id, array['sales.view','sales.manage','sales.create'], s.sale_date,
    lower(concat_ws(' ', s.sale_number, s.customer_name, s.customer_phone, s.customer_tax_number, s.tracking_code, s.status)), now()
  from public.sales s
  left join public.document_origins o on o.tenant_id = s.tenant_id and o.entity_type = 'sale' and o.entity_id = s.id
  where s.tenant_id = p_tenant_id
  on conflict (tenant_id, entity_type, entity_id) do update set
    title = excluded.title, subtitle = excluded.subtitle, location_id = excluded.location_id, search_text = excluded.search_text, updated_at = now();

  -- Purchases
  insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, doc_date, search_text, updated_at)
  select p.tenant_id, 'purchase', p.id, coalesce(p.tracking_code, p.purchase_number), p.purchase_number,
    concat_ws(' • ', p.supplier_name, '₹' || round(p.grand_total,2)::text, p.status),
    'purchases', o.location_id, array['purchases.view','purchases.manage','purchases.create'], p.purchase_date,
    lower(concat_ws(' ', p.purchase_number, p.supplier_name, p.supplier_invoice_number, p.tracking_code, p.status)), now()
  from public.purchases p
  left join public.document_origins o on o.tenant_id = p.tenant_id and o.entity_type = 'purchase' and o.entity_id = p.id
  where p.tenant_id = p_tenant_id
  on conflict (tenant_id, entity_type, entity_id) do update set
    title = excluded.title, subtitle = excluded.subtitle, location_id = excluded.location_id, search_text = excluded.search_text, updated_at = now();

  -- Staff / Employees
  insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, search_text, updated_at)
  select sm.tenant_id, 'staff', sm.id, sm.staff_code, sm.name,
    concat_ws(' • ', sm.staff_code, sm.job_role, sm.department),
    'attendance', sm.location_id, array['attendance.view','attendance.view_all','attendance.manage','staff.view'],
    lower(concat_ws(' ', sm.name, sm.staff_code, sm.job_role, sm.department, sm.phone)), now()
  from public.staff_members_v630 sm where sm.tenant_id = p_tenant_id
  on conflict (tenant_id, entity_type, entity_id) do update set
    title = excluded.title, subtitle = excluded.subtitle, location_id = excluded.location_id, search_text = excluded.search_text, updated_at = now();

  -- Accounting Accounts
  insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, search_text, updated_at)
  select a.tenant_id, 'account', a.id, a.code, a.code || ' · ' || a.name, a.account_type,
    'accounting', null::uuid, array['accounting.view','accounting.manage'],
    lower(concat_ws(' ', a.code, a.name, a.account_type)), now()
  from public.accounting_accounts a where a.tenant_id = p_tenant_id and a.active = true
  on conflict (tenant_id, entity_type, entity_id) do update set
    title = excluded.title, subtitle = excluded.subtitle, search_text = excluded.search_text, updated_at = now();

  -- Material Yard Loads
  insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, doc_date, search_text, updated_at)
  select m.tenant_id, 'material_load', m.id, m.load_number, m.load_number,
    concat_ws(' • ', m.direction, m.product_name_snapshot, m.vehicle_registration_snapshot, m.status),
    'material_yard', m.location_id, array['material_yard.view','material_yard.manage'], m.load_date,
    lower(concat_ws(' ', m.load_number, m.product_name_snapshot, m.vehicle_registration_snapshot, m.driver_name_snapshot, m.source_name, m.destination_name)), now()
  from public.aggregate_loads_v617 m where m.tenant_id = p_tenant_id
  on conflict (tenant_id, entity_type, entity_id) do update set
    title = excluded.title, subtitle = excluded.subtitle, location_id = excluded.location_id, search_text = excluded.search_text, updated_at = now();

  -- Stock Transfers & Tasks
  insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, doc_date, search_text, updated_at)
  select t.tenant_id, 'stock_transfer', t.id, t.transfer_number, t.transfer_number,
    fl.location_code || ' → ' || tl.location_code || ' • ' || t.status,
    'stock_transfers', t.from_location_id, array['inventory.view','inventory.manage','stock_transfers.view'], t.created_at::date,
    lower(concat_ws(' ', t.transfer_number, fl.location_code, tl.location_code, t.status, t.notes)), now()
  from public.stock_transfers t
  join public.business_locations fl on fl.id = t.from_location_id
  join public.business_locations tl on tl.id = t.to_location_id
  where t.tenant_id = p_tenant_id
  on conflict (tenant_id, entity_type, entity_id) do update set
    title = excluded.title, subtitle = excluded.subtitle, search_text = excluded.search_text, updated_at = now();

  insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, doc_date, search_text, updated_at)
  select t.tenant_id, 'task', t.id, t.id::text, t.title,
    concat_ws(' • ', t.status, t.priority, t.description),
    'tasks', t.location_id, array['tasks.view','tasks.manage'], t.created_at::date,
    lower(concat_ws(' ', t.title, t.description, t.status)), now()
  from public.business_tasks t where t.tenant_id = p_tenant_id
  on conflict (tenant_id, entity_type, entity_id) do update set
    title = excluded.title, subtitle = excluded.subtitle, search_text = excluded.search_text, updated_at = now();

  select count(*) into v_cnt from public.thq_search_documents where tenant_id = p_tenant_id;

  insert into public.thq_read_model_freshness (tenant_id, model_key, freshness_status, last_refreshed_at, pending_events, failed_events, updated_at)
  values (p_tenant_id, 'search_index', 'fresh', now(), 0, 0, now())
  on conflict (tenant_id, model_key) do update set
    freshness_status = 'fresh', last_refreshed_at = now(), pending_events = 0, failed_events = 0, version = thq_read_model_freshness.version + 1, updated_at = now();

  return jsonb_build_object('success', true, 'indexed_documents', v_cnt, 'rebuilt_at', now());
end;
$$;

-- 4. Permission & Location Scoped Universal Search RPC (Exact + Prefix + FTS + Trigram Typo Tolerance)
create or replace function public.thq_universal_search_v860(
  p_tenant_id uuid,
  p_query text,
  p_location_id uuid default null,
  p_entity_types text[] default null,
  p_from date default null,
  p_to date default null,
  p_limit integer default 40
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'extensions', 'pg_temp'
as $$
declare
  v_raw text := trim(coalesce(p_query, ''));
  v_q text := lower(v_raw);
  v_lim integer := greatest(1, least(coalesce(p_limit, 40), 120));
  v_is_owner boolean;
  v_tsq tsquery;
  v_rows jsonb := '[]'::jsonb;
  v_cnt integer := 0;
begin
  if not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');

  if v_raw = '' then
    return jsonb_build_object('results', '[]'::jsonb, 'count', 0, 'query', v_raw);
  end if;

  v_is_owner := private.erp_user_is_owner(p_tenant_id);
  v_tsq := websearch_to_tsquery('simple', v_raw);

  with scored as (
    select
      d.entity_type,
      d.entity_id,
      d.entity_ref as public_id,
      d.title,
      d.subtitle,
      d.module_key,
      d.location_id,
      d.doc_date,
      d.metadata,
      (
        case when lower(d.entity_ref) = v_q or lower(d.title) = v_q then 100.0 else 0.0 end
        + case when lower(d.entity_ref) like v_q || '%' or lower(d.title) like v_q || '%' then 40.0 else 0.0 end
        + case when d.search_text like '%' || v_q || '%' then 20.0 else 0.0 end
        + coalesce(ts_rank_cd(d.search_tsv, v_tsq), 0.0) * 15.0
        + coalesce(extensions.similarity(d.search_text, v_q), 0.0) * 10.0
      ) as score
    from public.thq_search_documents d
    where d.tenant_id = p_tenant_id
      and (p_entity_types is null or cardinality(p_entity_types) = 0 or d.entity_type = any(p_entity_types))
      and (p_from is null or d.doc_date is null or d.doc_date >= p_from)
      and (p_to is null or d.doc_date is null or d.doc_date <= p_to)
      and (d.location_id is null or private.erp_document_scope_allowed(p_tenant_id, d.location_id, p_location_id, 'view'))
      and (
        v_is_owner
        or cardinality(d.required_permissions) = 0
        or exists (
          select 1 from unnest(d.required_permissions) as perm
          where private.erp_has_permission(p_tenant_id, perm)
        )
      )
      and (
        lower(d.entity_ref) = v_q
        or d.search_text like '%' || v_q || '%'
        or (v_tsq is not null and d.search_tsv @@ v_tsq)
        or (length(v_q) >= 3 and extensions.similarity(d.search_text, v_q) >= 0.22)
      )
    order by score desc, d.updated_at desc
    limit v_lim
  )
  select coalesce(jsonb_agg(row_to_json(scored)), '[]'::jsonb), count(*)
  into v_rows, v_cnt
  from scored;

  -- Record search telemetry for recent queries cleanly
  if auth.uid() is not null then
    insert into public.thq_search_history (tenant_id, user_id, query_text, mode, result_count)
    values (p_tenant_id, auth.uid(), left(v_raw, 180), 'search', v_cnt);
  end if;

  return jsonb_build_object(
    'query', v_raw,
    'location_id', p_location_id,
    'count', v_cnt,
    'results', v_rows
  );
end;
$$;

-- 5. Hardened Backward-Compatible global_search_v4
create or replace function public.global_search_v4(
  p_tenant_id uuid,
  p_query text,
  p_limit integer default 60
)
returns table(
  entity_type text,
  entity_id uuid,
  public_id text,
  title text,
  subtitle text,
  module_key text,
  location_id uuid
)
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  q text := '%' || lower(trim(coalesce(p_query, ''))) || '%';
  lim integer := greatest(5, least(coalesce(p_limit, 60), 150));
  v_owner boolean;
begin
  if not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if trim(coalesce(p_query, '')) = '' then
    return;
  end if;

  v_owner := private.erp_user_is_owner(p_tenant_id);

  return query
  select * from (
    select 'product'::text, pv.id, coalesce(p.tracking_code, pv.sku), p.name,
      concat_ws(' • ', 'SKU ' || pv.sku, nullif(pv.part_number, ''), nullif(pv.barcode, '')),
      'inventory'::text, null::uuid
    from public.products p
    join public.product_variants pv on pv.product_id = p.id and pv.tenant_id = p.tenant_id
    where p.tenant_id = p_tenant_id
      and (v_owner or private.erp_has_permission(p_tenant_id, 'inventory.view') or private.erp_has_permission(p_tenant_id, 'sales.view'))
      and (lower(p.name) like q or lower(pv.sku) like q or lower(coalesce(pv.barcode, '')) like q or lower(coalesce(pv.part_number, '')) like q or lower(coalesce(p.tracking_code, '')) like q)

    union all
    select 'customer', c.id, c.tracking_code, c.name, concat_ws(' • ', c.phone, c.email, c.tax_number), 'customers', null::uuid
    from public.customers c
    where c.tenant_id = p_tenant_id
      and (v_owner or private.erp_has_permission(p_tenant_id, 'customers.view') or private.erp_has_permission(p_tenant_id, 'sales.view'))
      and (lower(c.name) like q or lower(coalesce(c.phone, '')) like q or lower(coalesce(c.email, '')) like q or lower(coalesce(c.tracking_code, '')) like q)

    union all
    select 'supplier', s.id, s.tracking_code, s.name, concat_ws(' • ', s.phone, s.email, s.tax_number), 'suppliers', null::uuid
    from public.suppliers s
    where s.tenant_id = p_tenant_id
      and (v_owner or private.erp_has_permission(p_tenant_id, 'suppliers.view') or private.erp_has_permission(p_tenant_id, 'purchases.view'))
      and (lower(s.name) like q or lower(coalesce(s.phone, '')) like q or lower(coalesce(s.email, '')) like q or lower(coalesce(s.tracking_code, '')) like q)

    union all
    select 'sale', s.id, s.tracking_code, coalesce(dn.terminal_number, ln.local_number, s.sale_number),
      c.name || ' • ' || s.grand_total::text, 'sales', o.location_id
    from public.sales s
    join public.customers c on c.id = s.customer_id
    left join public.document_origins o on o.entity_type = 'sale' and o.entity_id = s.id
    left join public.location_document_numbers ln on ln.entity_type = 'sale' and ln.entity_id = s.id
    left join public.device_document_numbers dn on dn.entity_type = 'sale' and dn.entity_id = s.id
    where s.tenant_id = p_tenant_id
      and (v_owner or private.erp_has_permission(p_tenant_id, 'sales.view') or private.erp_has_permission(p_tenant_id, 'sales.create'))
      and private.erp_document_scope_allowed(p_tenant_id, o.location_id, null, 'view')
      and (lower(s.sale_number) like q or lower(coalesce(dn.terminal_number, '')) like q or lower(c.name) like q or lower(coalesce(s.tracking_code, '')) like q)

    union all
    select 'purchase', p.id, p.tracking_code, coalesce(dn.terminal_number, ln.local_number, p.purchase_number),
      s.name || ' • ' || p.grand_total::text, 'purchases', o.location_id
    from public.purchases p
    join public.suppliers s on s.id = p.supplier_id
    left join public.document_origins o on o.entity_type = 'purchase' and o.entity_id = p.id
    left join public.location_document_numbers ln on ln.entity_type = 'purchase' and ln.entity_id = p.id
    left join public.device_document_numbers dn on dn.entity_type = 'purchase' and dn.entity_id = p.id
    where p.tenant_id = p_tenant_id
      and (v_owner or private.erp_has_permission(p_tenant_id, 'purchases.view') or private.erp_has_permission(p_tenant_id, 'purchases.create'))
      and private.erp_document_scope_allowed(p_tenant_id, o.location_id, null, 'view')
      and (lower(p.purchase_number) like q or lower(coalesce(dn.terminal_number, '')) like q or lower(s.name) like q or lower(coalesce(p.tracking_code, '')) like q)

    union all
    select 'loan', l.id, l.loan_number, l.loan_number,
      c.name || ' • ' || l.status || ' • outstanding ' || round(l.principal_outstanding + l.interest_outstanding + l.penalty_outstanding, 2)::text,
      'loans', l.location_id
    from public.loan_accounts_v490 l
    join public.customers c on c.id = l.client_id
    where l.tenant_id = p_tenant_id
      and exists (select 1 from public.tenant_modules tm where tm.tenant_id = p_tenant_id and tm.module_key = 'loans' and tm.enabled)
      and (v_owner or private.erp_has_permission(p_tenant_id, 'loans.view') or private.erp_has_permission(p_tenant_id, 'loans.manage'))
      and private.erp_document_scope_allowed(p_tenant_id, l.location_id, null, 'view')
      and (lower(l.loan_number) like q or lower(c.name) like q or lower(coalesce(c.tracking_code, '')) like q)

    union all
    select 'account', a.id, a.code, a.name, a.account_type, 'accounting', null::uuid
    from public.accounting_accounts a
    where a.tenant_id = p_tenant_id and a.active
      and (v_owner or private.erp_has_permission(p_tenant_id, 'accounting.view') or private.erp_has_permission(p_tenant_id, 'accounting.manage'))
      and (lower(a.code) like q or lower(a.name) like q)

    union all
    select 'stock_transfer', t.id, t.transfer_number, t.transfer_number,
      fl.location_code || ' → ' || tl.location_code || ' • ' || t.status, 'stock_transfers', t.from_location_id
    from public.stock_transfers t
    join public.business_locations fl on fl.id = t.from_location_id
    join public.business_locations tl on tl.id = t.to_location_id
    where t.tenant_id = p_tenant_id
      and (v_owner or private.erp_has_permission(p_tenant_id, 'inventory.view') or private.erp_has_permission(p_tenant_id, 'stock_transfers.view'))
      and (private.erp_document_scope_allowed(p_tenant_id, t.from_location_id, null, 'view') or private.erp_document_scope_allowed(p_tenant_id, t.to_location_id, null, 'view'))
      and lower(t.transfer_number) like q

    union all
    select 'task', t.id, null, t.title, coalesce(t.status, '') || ' • ' || coalesce(t.description, ''), 'tasks', t.location_id
    from public.business_tasks t
    where t.tenant_id = p_tenant_id
      and (t.location_id is null or private.erp_document_scope_allowed(p_tenant_id, t.location_id, null, 'view'))
      and (lower(t.title) like q or lower(coalesce(t.description, '')) like q)

    union all
    select 'workshop_job', j.id, j.job_number, j.job_number, coalesce(v.vehicle_number, '') || ' • ' || j.status, 'workshop', j.location_id
    from public.workshop_job_cards j
    join public.workshop_vehicles v on v.id = j.vehicle_id
    where j.tenant_id = p_tenant_id
      and (v_owner or private.erp_has_permission(p_tenant_id, 'workshop.view') or private.erp_has_permission(p_tenant_id, 'sales.view'))
      and private.erp_document_scope_allowed(p_tenant_id, j.location_id, null, 'view')
      and (lower(j.job_number) like q or lower(v.vehicle_number) like q)
  ) z
  limit lim;
end;
$$;

grant execute on function public.search_rebuild_index_v860(uuid) to authenticated, service_role;
grant execute on function public.thq_universal_search_v860(uuid, text, uuid, text[], date, date, integer) to authenticated, service_role;
revoke all on function public.search_rebuild_index_v860(uuid) from public, anon;
revoke all on function public.thq_universal_search_v860(uuid, text, uuid, text[], date, date, integer) from public, anon;

insert into public.thq_schema_releases (migration_no, schema_version, release_name, notes)
values (
  737,
  'v8.6.2',
  'four_pillars_universal_search_foundation',
  'Release 1 Pillar 02 (Workstream D): Full-text + pg_trgm search index, permission/location-trimmed thq_universal_search_v860, outbox live sync, rebuild RPC, and hardened global_search_v4.'
)
on conflict (migration_no) do update set
  schema_version = excluded.schema_version,
  release_name = excluded.release_name,
  applied_at = now(),
  notes = excluded.notes;

commit;
