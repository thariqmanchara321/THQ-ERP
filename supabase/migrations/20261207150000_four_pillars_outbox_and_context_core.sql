-- ============================================================================
-- Migration: 20261207150000_four_pillars_outbox_and_context_core.sql
-- Purpose: THQ ERP Four-Pillar Ecosystem — Release 1 Foundation (Workstream A)
--          1. Safely enable pg_trgm & unaccent (+ pg_cron if permitted)
--          2. Durable idempotent transactional outbox (thq_domain_events),
--             per-subscriber delivery receipts (thq_event_deliveries), and
--             read-model freshness telemetry (thq_read_model_freshness)
--          3. Lightweight after-insert/update/delete capture triggers across
--             authoritative ERP tables -> thq_domain_events
--          4. Shared Context & Capability Contract (thq_effective_context_v860)
--          5. Worker pump, retry/backoff, dead-letter recovery, & admin health
-- Schema release: #735 (v8.6.0)
-- ============================================================================

begin;

-- 1. Extensions (safe idempotent install)
do $$
begin
  create extension if not exists pg_trgm with schema extensions;
  create extension if not exists unaccent with schema extensions;
exception when others then
  raise notice 'Optional search extension warning: %', sqlerrm;
end $$;

do $$
begin
  create extension if not exists pg_cron with schema extensions;
exception when others then
  raise notice 'pg_cron install skipped/unavailable: %', sqlerrm;
end $$;

-- 2. Durable Outbox, Delivery Receipts & Read-Model Freshness
create table if not exists public.thq_domain_events (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  location_id uuid null references public.business_locations(id) on delete set null,
  idempotency_key text not null,
  correlation_id uuid not null default gen_random_uuid(),
  event_type text not null,
  event_version integer not null default 1,
  priority smallint not null default 2 check (priority between 1 and 3),
  entity_type text not null,
  entity_id uuid null,
  entity_ref text not null default '',
  source_module text not null default 'core',
  actor_user_id uuid null,
  payload jsonb not null default '{}'::jsonb,
  status text not null default 'pending' check (status in ('pending','processing','completed','failed','dead_letter')),
  attempts integer not null default 0,
  max_attempts integer not null default 5,
  next_retry_at timestamptz not null default now(),
  last_error text null,
  processed_at timestamptz null,
  created_at timestamptz not null default now(),
  constraint uq_thq_domain_events_idem unique (tenant_id, idempotency_key)
);

create index if not exists idx_thq_domain_events_pump
  on public.thq_domain_events (status, next_retry_at, priority, created_at)
  where status in ('pending','failed');

create index if not exists idx_thq_domain_events_tenant_corr
  on public.thq_domain_events (tenant_id, correlation_id, created_at desc);

create index if not exists idx_thq_domain_events_tenant_entity
  on public.thq_domain_events (tenant_id, entity_type, entity_id, created_at desc);

create table if not exists public.thq_event_deliveries (
  event_id uuid not null references public.thq_domain_events(id) on delete cascade,
  subscriber_key text not null check (subscriber_key in ('business_dna','search_index','visual_inventory','business_brain','sync_version')),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  status text not null default 'pending' check (status in ('pending','completed','failed')),
  attempts integer not null default 0,
  last_error text null,
  delivered_at timestamptz null,
  updated_at timestamptz not null default now(),
  primary key (event_id, subscriber_key)
);

create index if not exists idx_thq_event_deliveries_tenant_sub
  on public.thq_event_deliveries (tenant_id, subscriber_key, status);

create table if not exists public.thq_read_model_freshness (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  model_key text not null,
  freshness_status text not null default 'stale' check (freshness_status in ('fresh','updating','stale','degraded')),
  last_event_at timestamptz null,
  last_refreshed_at timestamptz null,
  last_event_id uuid null,
  pending_events integer not null default 0,
  failed_events integer not null default 0,
  version bigint not null default 1,
  last_error text null,
  updated_at timestamptz not null default now(),
  primary key (tenant_id, model_key)
);

-- RLS & strict RPC-only grants
alter table public.thq_domain_events enable row level security;
alter table public.thq_event_deliveries enable row level security;
alter table public.thq_read_model_freshness enable row level security;

revoke all on public.thq_domain_events from public, anon, authenticated;
revoke all on public.thq_event_deliveries from public, anon, authenticated;
revoke all on public.thq_read_model_freshness from public, anon, authenticated;

-- 3. Core Emit Helper (idempotent inside existing transaction)
create or replace function private.thq_emit_domain_event_v860(
  p_tenant_id uuid,
  p_location_id uuid,
  p_event_type text,
  p_entity_type text,
  p_entity_id uuid,
  p_entity_ref text default '',
  p_source_module text default 'core',
  p_correlation_id uuid default null,
  p_payload jsonb default '{}'::jsonb,
  p_priority smallint default 2,
  p_idempotency_key text default null
)
returns uuid
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_event_id uuid;
  v_idem text;
  v_corr uuid := coalesce(p_correlation_id, p_entity_id, gen_random_uuid());
  v_subs text[] := array['business_dna', 'search_index', 'sync_version', 'business_brain'];
  v_sub text;
begin
  if p_tenant_id is null or p_event_type is null or p_entity_type is null then
    return null;
  end if;

  v_idem := coalesce(
    nullif(trim(p_idempotency_key), ''),
    p_event_type || ':' || coalesce(p_entity_id::text, 'none') || ':' || txid_current()::text || ':' || coalesce(p_entity_ref, '')
  );

  insert into public.thq_domain_events (
    tenant_id, location_id, idempotency_key, correlation_id, event_type,
    priority, entity_type, entity_id, entity_ref, source_module,
    actor_user_id, payload, status, next_retry_at
  ) values (
    p_tenant_id, p_location_id, v_idem, v_corr, p_event_type,
    least(3, greatest(1, coalesce(p_priority, 2))), p_entity_type, p_entity_id,
    coalesce(p_entity_ref, ''), coalesce(p_source_module, 'core'),
    auth.uid(), coalesce(p_payload, '{}'::jsonb), 'pending', now()
  )
  on conflict (tenant_id, idempotency_key) do nothing
  returning id into v_event_id;

  if v_event_id is null then
    return null;
  end if;

  if p_entity_type in ('warehouse_node','stock_movement','stock_transfer','material_load') then
    v_subs := v_subs || 'visual_inventory';
  end if;

  foreach v_sub in array v_subs loop
    insert into public.thq_event_deliveries (event_id, subscriber_key, tenant_id, status)
    values (v_event_id, v_sub, p_tenant_id, 'pending')
    on conflict (event_id, subscriber_key) do nothing;
  end loop;

  insert into public.thq_read_model_freshness (tenant_id, model_key, freshness_status, last_event_at, last_event_id, pending_events, updated_at)
  select p_tenant_id, s, 'updating', now(), v_event_id, 1, now()
  from unnest(v_subs) as s
  on conflict (tenant_id, model_key) do update set
    freshness_status = 'updating',
    last_event_at = greatest(coalesce(thq_read_model_freshness.last_event_at, '-infinity'::timestamptz), excluded.last_event_at),
    last_event_id = excluded.last_event_id,
    pending_events = thq_read_model_freshness.pending_events + 1,
    updated_at = now();

  return v_event_id;
end;
$$;

-- 4. Generic After-Commit Outbox Capture Trigger for Authoritative Tables
create or replace function private.thq_outbox_capture_trigger_v860()
returns trigger
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_row jsonb := case when tg_op = 'DELETE' then to_jsonb(old) else to_jsonb(new) end;
  v_tenant_id uuid := nullif(v_row->>'tenant_id', '')::uuid;
  v_loc_id uuid := nullif(v_row->>'location_id', '')::uuid;
  v_entity_id uuid := nullif(v_row->>'id', '')::uuid;
  v_entity_type text := tg_argv[0];
  v_source_module text := tg_argv[1];
  v_priority smallint := coalesce(nullif(tg_argv[2], '')::smallint, 2);
  v_ref text := '';
  v_corr uuid := nullif(v_row->>'correlation_id', '')::uuid;
  v_event_type text;
  v_ver text;
begin
  if v_tenant_id is null then
    return null;
  end if;

  -- Resolve document_origins location for tables that split origin (sales, purchases)
  if v_loc_id is null and v_entity_type in ('sale','purchase') and v_entity_id is not null then
    select o.location_id into v_loc_id
    from public.document_origins o
    where o.tenant_id = v_tenant_id
      and o.entity_type = v_entity_type
      and o.entity_id = v_entity_id
    limit 1;
  elsif v_loc_id is null and v_entity_type = 'stock_transfer' then
    v_loc_id := coalesce(nullif(v_row->>'to_location_id','')::uuid, nullif(v_row->>'from_location_id','')::uuid);
  end if;

  v_ref := coalesce(
    nullif(v_row->>'sale_number',''),
    nullif(v_row->>'purchase_number',''),
    nullif(v_row->>'order_number',''),
    nullif(v_row->>'grn_number',''),
    nullif(v_row->>'invoice_number',''),
    nullif(v_row->>'entry_number',''),
    nullif(v_row->>'transfer_number',''),
    nullif(v_row->>'load_number',''),
    nullif(v_row->>'sku',''),
    nullif(v_row->>'staff_code',''),
    nullif(v_row->>'job_number',''),
    nullif(v_row->>'name',''),
    nullif(v_row->>'title',''),
    nullif(v_row->>'entity_reference',''),
    coalesce(v_entity_id::text, '')
  );

  if v_corr is null then
    v_corr := coalesce(
      nullif(v_row->>'root_entity_id','')::uuid,
      nullif(v_row->>'purchase_order_id','')::uuid,
      nullif(v_row->>'sale_id','')::uuid,
      nullif(v_row->>'purchase_id','')::uuid,
      nullif(v_row->>'source_id','')::uuid,
      v_entity_id
    );
  end if;

  v_event_type := v_entity_type || '.' || lower(tg_op);
  v_ver := coalesce(nullif(v_row->>'updated_at',''), nullif(v_row->>'created_at',''), now()::text);

  perform private.thq_emit_domain_event_v860(
    v_tenant_id,
    v_loc_id,
    v_event_type,
    v_entity_type,
    v_entity_id,
    v_ref,
    v_source_module,
    v_corr,
    jsonb_build_object('op', tg_op, 'table', tg_table_name, 'status', v_row->>'status'),
    v_priority,
    v_event_type || ':' || coalesce(v_entity_id::text, '0') || ':' || v_ver
  );

  return null;
end;
$$;

-- Attach triggers cleanly (idempotent drop + create)
do $$
declare
  t record;
begin
  for t in
    select * from (values
      ('trg_outbox_sales',            'sales',                    'sale',             'sales',         '1'),
      ('trg_outbox_purchases',        'purchases',                'purchase',         'purchases',     '1'),
      ('trg_outbox_po',               'purchase_orders_v480',     'purchase_order',   'purchases',     '1'),
      ('trg_outbox_grn',              'goods_receipts_v484',      'goods_receipt',    'purchases',     '1'),
      ('trg_outbox_pi',               'purchase_invoices_v484',   'purchase_invoice', 'purchases',     '1'),
      ('trg_outbox_journals',         'journal_entries',          'journal',          'accounting',    '2'),
      ('trg_outbox_stock_moves',      'location_stock_movements', 'stock_movement',   'inventory',     '1'),
      ('trg_outbox_transfers',        'stock_transfers',          'stock_transfer',   'inventory',     '1'),
      ('trg_outbox_customers',        'customers',                'customer',         'customers',     '1'),
      ('trg_outbox_suppliers',        'suppliers',                'supplier',         'suppliers',     '1'),
      ('trg_outbox_products',         'products',                 'product',          'inventory',     '1'),
      ('trg_outbox_variants',         'product_variants',         'product_variant',  'inventory',     '1'),
      ('trg_outbox_staff',            'staff_members_v630',       'staff',            'attendance',    '2'),
      ('trg_outbox_material_loads',   'aggregate_loads_v617',     'material_load',    'material_yard', '1'),
      ('trg_outbox_tasks',            'business_tasks',           'task',             'tasks',         '2'),
      ('trg_outbox_approvals',        'approval_requests',        'approval',         'approvals',     '2'),
      ('trg_outbox_workshop_jobs',    'workshop_job_cards',       'workshop_job',     'workshop',      '2')
    ) as x(trg_name, tbl_name, ent_type, src_mod, prio)
  loop
    if to_regclass('public.' || t.tbl_name) is not null then
      execute format('drop trigger if exists %I on public.%I', t.trg_name, t.tbl_name);
      execute format(
        'create trigger %I after insert or update or delete on public.%I for each row execute function private.thq_outbox_capture_trigger_v860(%L, %L, %L)',
        t.trg_name, t.tbl_name, t.ent_type, t.src_mod, t.prio
      );
    end if;
  end loop;
end $$;

-- 5. Pluggable Subscriber Dispatcher + Worker Processor + Retry/DLQ
create or replace function private.thq_dispatch_single_event_v860(p_event public.thq_domain_events)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_del record;
  v_all_ok boolean := true;
  v_err text;
  v_ok_cnt integer := 0;
  v_fail_cnt integer := 0;
  v_sync_domain text;
begin
  for v_del in
    select *
    from public.thq_event_deliveries
    where event_id = p_event.id
      and status in ('pending', 'failed')
    order by subscriber_key
  loop
    begin
      if v_del.subscriber_key = 'business_dna' then
        if to_regprocedure('private.dna_ingest_domain_event_v860(uuid)') is not null then
          perform private.dna_ingest_domain_event_v860(p_event.id);
        end if;
      elsif v_del.subscriber_key = 'search_index' then
        if to_regprocedure('private.search_ingest_domain_event_v860(uuid)') is not null then
          perform private.search_ingest_domain_event_v860(p_event.id);
        end if;
      elsif v_del.subscriber_key = 'visual_inventory' then
        if to_regprocedure('private.visual_inventory_ingest_domain_event_v860(uuid)') is not null then
          perform private.visual_inventory_ingest_domain_event_v860(p_event.id);
        end if;
      elsif v_del.subscriber_key = 'sync_version' then
        v_sync_domain := case
          when p_event.source_module in ('inventory','visual_inventory') then 'inventory'
          when p_event.source_module in ('customers','suppliers') then 'parties'
          when p_event.source_module in ('accounting') then 'finance'
          when p_event.source_module in ('sales','purchases','material_yard') then 'transactions'
          else 'configuration'
        end;
        insert into public.thq_sync_events_v480 (tenant_id, domain, entity_type, entity_id, action)
        values (p_event.tenant_id, v_sync_domain, p_event.entity_type, coalesce(p_event.entity_id::text, p_event.entity_ref), p_event.event_type);
      elsif v_del.subscriber_key = 'business_brain' then
        -- Freshness update + optional proactive monitor hook
        if to_regprocedure('private.business_brain_ingest_domain_event_v860(uuid)') is not null then
          perform private.business_brain_ingest_domain_event_v860(p_event.id);
        end if;
      end if;

      update public.thq_event_deliveries
      set status = 'completed',
          attempts = attempts + 1,
          last_error = null,
          delivered_at = now(),
          updated_at = now()
      where event_id = p_event.id and subscriber_key = v_del.subscriber_key;

      insert into public.thq_read_model_freshness (tenant_id, model_key, freshness_status, last_refreshed_at, last_event_id, pending_events, version, last_error, updated_at)
      values (p_event.tenant_id, v_del.subscriber_key, 'fresh', now(), p_event.id, 0, 1, null, now())
      on conflict (tenant_id, model_key) do update set
        freshness_status = case when thq_read_model_freshness.failed_events > 0 then 'degraded' else 'fresh' end,
        last_refreshed_at = now(),
        last_event_id = excluded.last_event_id,
        pending_events = greatest(0, thq_read_model_freshness.pending_events - 1),
        version = thq_read_model_freshness.version + 1,
        last_error = null,
        updated_at = now();

      v_ok_cnt := v_ok_cnt + 1;
    exception when others then
      v_all_ok := false;
      v_fail_cnt := v_fail_cnt + 1;
      v_err := left(sqlerrm, 500);

      update public.thq_event_deliveries
      set status = 'failed',
          attempts = attempts + 1,
          last_error = v_err,
          updated_at = now()
      where event_id = p_event.id and subscriber_key = v_del.subscriber_key;

      insert into public.thq_read_model_freshness (tenant_id, model_key, freshness_status, failed_events, last_error, updated_at)
      values (p_event.tenant_id, v_del.subscriber_key, 'degraded', 1, v_err, now())
      on conflict (tenant_id, model_key) do update set
        freshness_status = 'degraded',
        failed_events = thq_read_model_freshness.failed_events + 1,
        last_error = v_err,
        updated_at = now();
    end;
  end loop;

  if v_all_ok then
    update public.thq_domain_events
    set status = 'completed',
        attempts = attempts + 1,
        last_error = null,
        processed_at = now()
    where id = p_event.id;
  else
    update public.thq_domain_events
    set status = case when attempts + 1 >= max_attempts then 'dead_letter' else 'failed' end,
        attempts = attempts + 1,
        last_error = coalesce(v_err, 'Subscriber failure'),
        next_retry_at = now() + (interval '30 seconds' * power(2, least(attempts + 1, 5)))
    where id = p_event.id;
  end if;

  return jsonb_build_object('event_id', p_event.id, 'completed', v_all_ok, 'ok', v_ok_cnt, 'failed', v_fail_cnt);
end;
$$;

create or replace function private.thq_events_pump_internal_v860(
  p_tenant_id uuid default null,
  p_limit integer default 100
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_ev public.thq_domain_events%rowtype;
  v_processed integer := 0;
  v_completed integer := 0;
  v_failed integer := 0;
  v_lim integer := greatest(1, least(coalesce(p_limit, 100), 500));
  v_res jsonb;
begin
  for v_ev in
    select *
    from public.thq_domain_events
    where status in ('pending', 'failed')
      and next_retry_at <= now()
      and (p_tenant_id is null or tenant_id = p_tenant_id)
    order by priority asc, created_at asc
    limit v_lim
    for update skip locked
  loop
    update public.thq_domain_events set status = 'processing' where id = v_ev.id;
    v_res := private.thq_dispatch_single_event_v860(v_ev);
    v_processed := v_processed + 1;
    if coalesce((v_res->>'completed')::boolean, false) then
      v_completed := v_completed + 1;
    else
      v_failed := v_failed + 1;
    end if;
  end loop;

  return jsonb_build_object(
    'success', true,
    'processed', v_processed,
    'completed', v_completed,
    'failed', v_failed
  );
end;
$$;

create or replace function public.thq_events_process_v860(
  p_tenant_id uuid,
  p_limit integer default 100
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
  return private.thq_events_pump_internal_v860(p_tenant_id, p_limit);
end;
$$;

create or replace function public.thq_events_retry_dlq_v860(
  p_tenant_id uuid,
  p_event_ids uuid[] default null
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_requeued integer := 0;
begin
  if not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if not (private.erp_user_is_owner(p_tenant_id) or private.erp_has_permission(p_tenant_id, 'settings.manage') or private.erp_has_permission(p_tenant_id, 'audit.manage')) then
    raise exception 'Permission required to retry dead-letter events' using errcode = '42501';
  end if;

  update public.thq_domain_events
  set status = 'pending',
      attempts = 0,
      next_retry_at = now(),
      last_error = null
  where tenant_id = p_tenant_id
    and status in ('dead_letter', 'failed')
    and (p_event_ids is null or id = any(p_event_ids));
  get diagnostics v_requeued = row_count;

  update public.thq_event_deliveries d
  set status = 'pending',
      last_error = null,
      updated_at = now()
  from public.thq_domain_events e
  where d.event_id = e.id
    and e.tenant_id = p_tenant_id
    and e.status = 'pending'
    and d.status = 'failed'
    and (p_event_ids is null or e.id = any(p_event_ids));

  return jsonb_build_object(
    'success', true,
    'requeued', v_requeued,
    'pump_result', private.thq_events_pump_internal_v860(p_tenant_id, 200)
  );
end;
$$;

create or replace function public.thq_outbox_health_v860(
  p_tenant_id uuid
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_counts jsonb;
  v_freshness jsonb;
  v_dlq jsonb;
begin
  if not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;

  select jsonb_build_object(
    'pending', count(*) filter (where status = 'pending'),
    'processing', count(*) filter (where status = 'processing'),
    'failed', count(*) filter (where status = 'failed'),
    'dead_letter', count(*) filter (where status = 'dead_letter'),
    'completed_24h', count(*) filter (where status = 'completed' and processed_at >= now() - interval '24 hours'),
    'oldest_pending_at', min(created_at) filter (where status in ('pending','failed'))
  )
  into v_counts
  from public.thq_domain_events
  where tenant_id = p_tenant_id;

  select coalesce(jsonb_agg(row_to_json(f) order by f.model_key), '[]'::jsonb)
  into v_freshness
  from public.thq_read_model_freshness f
  where f.tenant_id = p_tenant_id;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', id,
    'event_type', event_type,
    'entity_type', entity_type,
    'entity_ref', entity_ref,
    'attempts', attempts,
    'last_error', last_error,
    'created_at', created_at
  ) order by created_at desc), '[]'::jsonb)
  into v_dlq
  from (
    select * from public.thq_domain_events
    where tenant_id = p_tenant_id and status in ('dead_letter', 'failed')
    order by created_at desc limit 20
  ) s;

  return jsonb_build_object(
    'tenant_id', p_tenant_id,
    'summary', coalesce(v_counts, '{}'::jsonb),
    'freshness', v_freshness,
    'recent_failures', v_dlq,
    'checked_at', now()
  );
end;
$$;

-- 6. Shared Effective Context & Capability Contract RPC
create or replace function public.thq_effective_context_v860(
  p_tenant_id uuid,
  p_location_id uuid default null,
  p_app_scope text default 'client'
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_uid uuid := auth.uid();
  v_is_owner boolean;
  v_can_all boolean;
  v_roles text[];
  v_perms text[];
  v_locs jsonb;
  v_modules text[];
  v_fresh jsonb;
begin
  if not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;

  perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');

  v_is_owner := private.erp_user_is_owner(p_tenant_id, v_uid);
  v_can_all := private.erp_can_view_all_locations(p_tenant_id);

  select coalesce(array_agg(distinct r.key), '{}'::text[])
  into v_roles
  from public.user_roles ur
  join public.tenant_memberships tm on tm.id = ur.membership_id
  join public.roles r on r.id = ur.role_id
  where ur.tenant_id = p_tenant_id and tm.user_id = v_uid and tm.status = 'active';

  select coalesce(array_agg(distinct rp.permission_key), '{}'::text[])
  into v_perms
  from public.user_roles ur
  join public.tenant_memberships tm on tm.id = ur.membership_id
  join public.role_permissions rp on rp.role_id = ur.role_id
  where ur.tenant_id = p_tenant_id and tm.user_id = v_uid and tm.status = 'active';

  select coalesce(array_agg(distinct tm.module_key), '{}'::text[])
  into v_modules
  from public.tenant_modules tm
  where tm.tenant_id = p_tenant_id and tm.enabled = true;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', bl.id,
    'code', bl.location_code,
    'name', bl.name,
    'location_type', bl.location_type,
    'hierarchy_role', bl.hierarchy_role,
    'parent_location_id', bl.parent_location_id
  ) order by bl.location_code), '[]'::jsonb)
  into v_locs
  from public.business_locations bl
  where bl.tenant_id = p_tenant_id
    and bl.active = true
    and private.erp_document_scope_allowed(p_tenant_id, bl.id, p_location_id, 'view');

  select coalesce(jsonb_object_agg(f.model_key, jsonb_build_object(
    'status', f.freshness_status,
    'last_refreshed_at', f.last_refreshed_at,
    'pending_events', f.pending_events,
    'failed_events', f.failed_events
  )), '{}'::jsonb)
  into v_fresh
  from public.thq_read_model_freshness f
  where f.tenant_id = p_tenant_id;

  return jsonb_build_object(
    'tenant_id', p_tenant_id,
    'user_id', v_uid,
    'app_scope', coalesce(nullif(trim(p_app_scope), ''), 'client'),
    'requested_location_id', p_location_id,
    'is_owner', v_is_owner,
    'can_view_all_locations', v_can_all,
    'roles', to_jsonb(v_roles),
    'permissions', to_jsonb(v_perms),
    'enabled_modules', to_jsonb(v_modules),
    'accessible_locations', v_locs,
    'capabilities', jsonb_build_object(
      'can_view_cost', v_is_owner or 'inventory.view_cost' = any(v_perms) or 'inventory.manage' = any(v_perms),
      'can_view_finance', v_is_owner or 'accounting.view' = any(v_perms) or 'accounting.manage' = any(v_perms),
      'can_view_payroll', v_is_owner or 'staff.payroll' = any(v_perms) or 'attendance.payroll_transfer' = any(v_perms) or 'attendance.manage' = any(v_perms),
      'can_view_audit', v_is_owner or 'audit.view' = any(v_perms) or 'audit.manage' = any(v_perms),
      'can_manage_inventory', v_is_owner or 'inventory.manage' = any(v_perms) or 'inventory.adjust' = any(v_perms),
      'can_view_yard', v_is_owner or 'material_yard.view' = any(v_perms) or 'material_yard.manage' = any(v_perms),
      'can_approve', v_is_owner or 'approvals.decide' = any(v_perms) or 'approvals.manage' = any(v_perms)
    ),
    'freshness', v_fresh,
    'server_time', now()
  );
end;
$$;

-- Best-effort pg_cron schedule every minute for background outbox processing
do $$
begin
  if exists (select 1 from pg_namespace where nspname = 'cron') then
    perform cron.unschedule('thq_domain_events_pump_v860')
    from cron.job where jobname = 'thq_domain_events_pump_v860';
    perform cron.schedule(
      'thq_domain_events_pump_v860',
      '* * * * *',
      'select private.thq_events_pump_internal_v860(null, 200);'
    );
  end if;
exception when others then
  raise notice 'pg_cron job schedule skipped: %', sqlerrm;
end $$;

grant execute on function public.thq_events_process_v860(uuid, integer) to authenticated, service_role;
grant execute on function public.thq_events_retry_dlq_v860(uuid, uuid[]) to authenticated, service_role;
grant execute on function public.thq_outbox_health_v860(uuid) to authenticated, service_role;
grant execute on function public.thq_effective_context_v860(uuid, uuid, text) to authenticated, service_role;

revoke all on function public.thq_events_process_v860(uuid, integer) from public, anon;
revoke all on function public.thq_events_retry_dlq_v860(uuid, uuid[]) from public, anon;
revoke all on function public.thq_outbox_health_v860(uuid) from public, anon;
revoke all on function public.thq_effective_context_v860(uuid, uuid, text) from public, anon;

insert into public.thq_schema_releases (migration_no, schema_version, release_name, notes)
values (
  735,
  'v8.6.0',
  'four_pillars_outbox_and_context_core',
  'Release 1 Foundation (Workstream A): Transactional outbox, per-subscriber idempotent receipts, dead-letter retry, freshness tracking, shared context contract, and triggers across authoritative ERP tables.'
)
on conflict (migration_no) do update set
  schema_version = excluded.schema_version,
  release_name = excluded.release_name,
  applied_at = now(),
  notes = excluded.notes;

commit;
