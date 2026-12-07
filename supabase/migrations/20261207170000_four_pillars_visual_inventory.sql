-- ============================================================================
-- Migration: 20261207170000_four_pillars_visual_inventory.sql
-- Purpose: THQ ERP Four-Pillar Ecosystem — Release 4 (Pillar 03: Visual Inventory)
--          1. Hierarchy: Business -> Branch -> Warehouse Layout -> Zone ->
--             Aisle -> Rack -> Shelf -> Bin / Bay / Stockpile / Weighbridge
--          2. Bin Balances & Idempotent Movements obeying strict invariant:
--             SUM(bin balances) <= location_stock_balances.quantity
--          3. 8 Accessible Heatmaps (incl. cost-masked valuation)
--          4. Guided Pick/Putaway Tasks & Material Yard Stockpiles (explicit
--             estimated vs weighbridge-measured labeling)
--          5. Outbox triggers & search index integration
-- Schema release: #743 (v8.9.0)
-- ============================================================================

begin;

-- ----------------------------------------------------------------------------
-- 1. Visual Inventory Tables & Constraints
-- ----------------------------------------------------------------------------
create table if not exists public.warehouse_layouts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  location_id uuid not null references public.business_locations(id) on delete cascade,
  name text not null,
  layout_type text not null default 'warehouse' check (layout_type in ('warehouse', 'material_yard', 'mixed')),
  canvas_width numeric not null default 1200 check (canvas_width between 300 and 5000),
  canvas_height numeric not null default 760 check (canvas_height between 300 and 5000),
  grid_size integer not null default 20 check (grid_size between 5 and 100),
  background_notes text not null default '',
  is_default boolean not null default true,
  created_by uuid null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists idx_warehouse_layouts_tenant_loc
  on public.warehouse_layouts (tenant_id, location_id);

create table if not exists public.warehouse_nodes (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  location_id uuid not null references public.business_locations(id) on delete cascade,
  layout_id uuid not null references public.warehouse_layouts(id) on delete cascade,
  parent_node_id uuid null references public.warehouse_nodes(id) on delete set null,
  node_type text not null check (node_type in (
    'zone', 'aisle', 'rack', 'shelf', 'bin', 'bay',
    'stockpile', 'staging', 'receiving', 'dispatch', 'weighbridge'
  )),
  code text not null,
  name text not null,
  barcode text null,
  pos_x numeric not null default 40,
  pos_y numeric not null default 40,
  width numeric not null default 140 check (width >= 20),
  height numeric not null default 90 check (height >= 20),
  rotation numeric not null default 0,
  level_index integer not null default 1,
  max_capacity_qty numeric not null default 100 check (max_capacity_qty >= 0),
  max_weight_kg numeric null,
  capacity_unit text not null default 'UNITS',
  color_hex text null,
  is_fast_moving boolean not null default false,
  status text not null default 'active' check (status in ('active', 'locked', 'maintenance', 'inactive')),
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create unique index if not exists uq_warehouse_nodes_loc_code
  on public.warehouse_nodes (tenant_id, location_id, code);

create unique index if not exists uq_warehouse_nodes_tenant_barcode
  on public.warehouse_nodes (tenant_id, barcode)
  where barcode is not null and btrim(barcode) <> '';

create index if not exists idx_warehouse_nodes_layout
  on public.warehouse_nodes (tenant_id, layout_id, node_type);

create table if not exists public.warehouse_bin_balances (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  location_id uuid not null references public.business_locations(id) on delete cascade,
  node_id uuid not null references public.warehouse_nodes(id) on delete cascade,
  variant_id uuid not null references public.product_variants(id) on delete cascade,
  quantity numeric not null default 0 check (quantity >= 0),
  reserved_quantity numeric not null default 0 check (reserved_quantity >= 0),
  lot_number text null,
  updated_at timestamptz not null default now()
);

create unique index if not exists uq_warehouse_bin_bal_node_var
  on public.warehouse_bin_balances (tenant_id, location_id, node_id, variant_id);

create index if not exists idx_warehouse_bin_bal_var
  on public.warehouse_bin_balances (tenant_id, location_id, variant_id);

create table if not exists public.warehouse_bin_movements (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  location_id uuid not null references public.business_locations(id) on delete cascade,
  movement_type text not null check (movement_type in ('putaway', 'transfer', 'pick', 'cycle_count', 'stockpile_adjust')),
  variant_id uuid not null references public.product_variants(id) on delete cascade,
  from_node_id uuid null references public.warehouse_nodes(id) on delete set null,
  to_node_id uuid null references public.warehouse_nodes(id) on delete set null,
  quantity numeric not null,
  reference_type text null,
  reference_id uuid null,
  note text not null default '',
  device_id text null,
  idempotency_key text null,
  created_by uuid null,
  created_at timestamptz not null default now()
);

create unique index if not exists uq_warehouse_bin_moves_idem
  on public.warehouse_bin_movements (tenant_id, idempotency_key)
  where idempotency_key is not null and btrim(idempotency_key) <> '';

create index if not exists idx_warehouse_bin_moves_node_date
  on public.warehouse_bin_movements (tenant_id, location_id, created_at desc);

create table if not exists public.warehouse_pick_tasks (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  location_id uuid not null references public.business_locations(id) on delete cascade,
  task_number text not null,
  task_type text not null default 'pick' check (task_type in ('pick', 'putaway', 'count')),
  source_doc_type text null,
  source_doc_id uuid null,
  source_doc_ref text null,
  status text not null default 'open' check (status in ('open', 'in_progress', 'completed', 'cancelled')),
  assigned_to uuid null,
  notes text not null default '',
  completed_at timestamptz null,
  created_by uuid null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists idx_warehouse_pick_tasks_loc_status
  on public.warehouse_pick_tasks (tenant_id, location_id, status, created_at desc);

create table if not exists public.warehouse_pick_lines (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  task_id uuid not null references public.warehouse_pick_tasks(id) on delete cascade,
  variant_id uuid not null references public.product_variants(id) on delete cascade,
  source_node_id uuid null references public.warehouse_nodes(id) on delete set null,
  target_node_id uuid null references public.warehouse_nodes(id) on delete set null,
  requested_qty numeric not null check (requested_qty > 0),
  completed_qty numeric not null default 0 check (completed_qty >= 0),
  sequence_order integer not null default 1,
  status text not null default 'pending' check (status in ('pending', 'partial', 'completed', 'skipped')),
  updated_at timestamptz not null default now()
);

create table if not exists public.material_yard_stockpiles (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  location_id uuid not null references public.business_locations(id) on delete cascade,
  node_id uuid null references public.warehouse_nodes(id) on delete set null,
  variant_id uuid null references public.product_variants(id) on delete set null,
  material_name text not null,
  unit_code text not null default 'TON',
  estimated_volume_qty numeric not null default 0 check (estimated_volume_qty >= 0),
  weighbridge_verified_qty numeric null,
  is_estimated boolean not null default true,
  estimation_method text not null default 'cone_volume' check (estimation_method in ('cone_volume', 'truck_tally', 'weighbridge_reconciled')),
  last_surveyed_at timestamptz not null default now(),
  pos_x numeric not null default 60,
  pos_y numeric not null default 480,
  radius_px numeric not null default 64,
  notes text not null default '',
  updated_by uuid null,
  updated_at timestamptz not null default now()
);

create index if not exists idx_material_yard_stockpiles_loc
  on public.material_yard_stockpiles (tenant_id, location_id);

-- RLS Policies
alter table public.warehouse_layouts enable row level security;
alter table public.warehouse_nodes enable row level security;
alter table public.warehouse_bin_balances enable row level security;
alter table public.warehouse_bin_movements enable row level security;
alter table public.warehouse_pick_tasks enable row level security;
alter table public.warehouse_pick_lines enable row level security;
alter table public.material_yard_stockpiles enable row level security;

do $$
declare
  tbl text;
begin
  foreach tbl in array array[
    'warehouse_layouts', 'warehouse_nodes', 'warehouse_bin_balances',
    'warehouse_bin_movements', 'warehouse_pick_tasks', 'warehouse_pick_lines',
    'material_yard_stockpiles'
  ]
  loop
    execute format('drop policy if exists p_%s_select on public.%I', tbl, tbl);
    execute format(
      'create policy p_%s_select on public.%I for select to authenticated using (private.erp_user_has_tenant_access(tenant_id))',
      tbl, tbl
    );
  end loop;
end $$;

-- Attach Outbox trigger on warehouse_nodes so new/updated bins index into Universal Search & DNA
drop trigger if exists trg_outbox_warehouse_nodes on public.warehouse_nodes;
create trigger trg_outbox_warehouse_nodes
after insert or update or delete on public.warehouse_nodes
for each row execute function private.thq_outbox_capture_trigger_v860('warehouse_node', 'visual_inventory', '2');

-- Outbox consumer hook for visual_inventory
create or replace function private.visual_inventory_ingest_domain_event_v860(p_event_id uuid)
returns void
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_ev public.thq_domain_events%rowtype;
begin
  select * into v_ev from public.thq_domain_events where id = p_event_id;
  if v_ev.id is null then
    return;
  end if;
  -- Placeholder hook executed safely by outbox dispatcher; freshness rows
  -- are updated directly in thq_dispatch_single_event_v860.
end;
$$;

-- ----------------------------------------------------------------------------
-- 2. Reconciliation Helper: SUM(bin balances) <= on_hand
-- ----------------------------------------------------------------------------
create or replace function private.vi_assert_bin_ceiling_v860(
  p_tenant_id uuid,
  p_location_id uuid,
  p_variant_id uuid
)
returns void
language plpgsql
stable
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_on_hand numeric := 0;
  v_binned numeric := 0;
begin
  select coalesce(quantity, 0) into v_on_hand
  from public.location_stock_balances
  where tenant_id = p_tenant_id and location_id = p_location_id and variant_id = p_variant_id;

  select coalesce(sum(quantity), 0) into v_binned
  from public.warehouse_bin_balances
  where tenant_id = p_tenant_id and location_id = p_location_id and variant_id = p_variant_id;

  if v_binned > coalesce(v_on_hand, 0) + 0.0001 then
    raise exception 'Bin allocation (%) exceeds location on-hand stock (%). Only % additional units can be allocated.',
      round(v_binned, 3), round(coalesce(v_on_hand, 0), 3),
      round(greatest(0, coalesce(v_on_hand, 0) - (v_binned - 0)), 3)
      using errcode = '22023';
  end if;
end;
$$;

-- ----------------------------------------------------------------------------
-- 3. Bootstrap / Workspace Read RPC
-- ----------------------------------------------------------------------------
create or replace function public.visual_inventory_bootstrap_v860(
  p_tenant_id uuid,
  p_location_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_loc public.business_locations%rowtype;
  v_layout public.warehouse_layouts%rowtype;
  v_can_view_cost boolean := false;
  v_nodes jsonb := '[]'::jsonb;
  v_balances jsonb := '[]'::jsonb;
  v_unassigned jsonb := '[]'::jsonb;
  v_stockpiles jsonb := '[]'::jsonb;
  v_pick_tasks jsonb := '[]'::jsonb;
  v_total_on_hand numeric := 0;
  v_total_binned numeric := 0;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if p_location_id is null then
    raise exception 'location_id is required for Visual Inventory' using errcode = '22023';
  end if;
  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');
    if not (
      private.erp_user_is_owner(p_tenant_id)
      or private.erp_has_permission(p_tenant_id, 'inventory.view')
      or private.erp_has_permission(p_tenant_id, 'inventory.manage')
      or private.erp_has_permission(p_tenant_id, 'material_yard.view')
    ) then
      raise exception 'Inventory visibility permission required' using errcode = '42501';
    end if;
  end if;

  select * into v_loc from public.business_locations
  where id = p_location_id and tenant_id = p_tenant_id;
  if v_loc.id is null then
    raise exception 'Branch/warehouse location not found' using errcode = 'P0002';
  end if;

  v_can_view_cost := (auth.uid() is null)
    or private.erp_user_is_owner(p_tenant_id)
    or private.erp_has_permission(p_tenant_id, 'inventory.view_cost')
    or private.erp_has_permission(p_tenant_id, 'inventory.manage');

  select * into v_layout
  from public.warehouse_layouts
  where tenant_id = p_tenant_id and location_id = p_location_id
  order by is_default desc, created_at asc
  limit 1;

  -- Provision sensible starter 2D blueprint automatically on first open
  if v_layout.id is null then
    insert into public.warehouse_layouts (
      tenant_id, location_id, name, layout_type, canvas_width, canvas_height, grid_size, created_by
    ) values (
      p_tenant_id, p_location_id, v_loc.name || ' Blueprint', 'mixed', 1200, 760, 20, auth.uid()
    ) returning * into v_layout;

    declare
      v_z1 uuid; v_z2 uuid; v_r1 uuid;
    begin
      insert into public.warehouse_nodes (
        tenant_id, location_id, layout_id, node_type, code, name, barcode, pos_x, pos_y, width, height, max_capacity_qty, color_hex
      ) values (
        p_tenant_id, p_location_id, v_layout.id, 'zone', v_loc.location_code || '-Z1', 'Fast-Moving Zone A',
        'WH-' || v_loc.location_code || '-Z1', 40, 40, 520, 340, 500, '#1D4ED8'
      ) returning id into v_z1;

      insert into public.warehouse_nodes (
        tenant_id, location_id, layout_id, node_type, code, name, barcode, pos_x, pos_y, width, height, max_capacity_qty, color_hex
      ) values (
        p_tenant_id, p_location_id, v_layout.id, 'receiving', v_loc.location_code || '-RCV', 'Receiving Bay',
        'WH-' || v_loc.location_code || '-RCV', 40, 420, 240, 140, 200, '#0F766E'
      ) returning id into v_z2;

      insert into public.warehouse_nodes (
        tenant_id, location_id, layout_id, parent_node_id, node_type, code, name, barcode, pos_x, pos_y, width, height, max_capacity_qty, is_fast_moving
      ) values (
        p_tenant_id, p_location_id, v_layout.id, v_z1, 'rack', v_loc.location_code || '-R01', 'Rack A-01',
        'WH-' || v_loc.location_code || '-R01', 70, 90, 210, 110, 250, true
      ) returning id into v_r1;

      insert into public.warehouse_nodes (
        tenant_id, location_id, layout_id, parent_node_id, node_type, code, name, barcode, pos_x, pos_y, width, height, max_capacity_qty, is_fast_moving
      ) values
        (p_tenant_id, p_location_id, v_layout.id, v_r1, 'bin', v_loc.location_code || '-A1-B1', 'Bin A1-B1', 'BIN-' || v_loc.location_code || '-A1B1', 80, 110, 88, 72, 120, true),
        (p_tenant_id, p_location_id, v_layout.id, v_r1, 'bin', v_loc.location_code || '-A1-B2', 'Bin A1-B2', 'BIN-' || v_loc.location_code || '-A1B2', 180, 110, 88, 72, 120, false),
        (p_tenant_id, p_location_id, v_layout.id, null, 'dispatch', v_loc.location_code || '-DSP', 'Dispatch Dock', 'WH-' || v_loc.location_code || '-DSP', 320, 420, 240, 140, 200, false),
        (p_tenant_id, p_location_id, v_layout.id, null, 'weighbridge', v_loc.location_code || '-WB1', 'Yard Weighbridge', 'WH-' || v_loc.location_code || '-WB1', 620, 420, 220, 140, 500, false);
    end;
  end if;

  select coalesce(jsonb_agg(to_jsonb(n) || jsonb_build_object(
    'current_qty', coalesce((select sum(b.quantity) from public.warehouse_bin_balances b where b.node_id = n.id), 0),
    'sku_count', (select count(*) from public.warehouse_bin_balances b where b.node_id = n.id and b.quantity > 0)
  ) order by n.node_type = 'zone' desc, n.code asc), '[]'::jsonb)
  into v_nodes
  from public.warehouse_nodes n
  where n.tenant_id = p_tenant_id and n.layout_id = v_layout.id;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', b.id,
    'node_id', b.node_id,
    'node_code', n.code,
    'node_name', n.name,
    'node_barcode', n.barcode,
    'variant_id', b.variant_id,
    'product_name', p.name,
    'variant_name', pv.name,
    'sku', pv.sku,
    'barcode', pv.barcode,
    'quantity', b.quantity,
    'reserved_quantity', b.reserved_quantity,
    'lot_number', b.lot_number,
    'on_hand_qty', coalesce(lsb.quantity, 0),
    'unit_cost', case when v_can_view_cost then coalesce(lsb.average_cost, pv.cost_price, 0) else null end,
    'stock_value', case when v_can_view_cost then round(b.quantity * coalesce(lsb.average_cost, pv.cost_price, 0), 2) else null end
  ) order by n.code, p.name), '[]'::jsonb)
  into v_balances
  from public.warehouse_bin_balances b
  join public.warehouse_nodes n on n.id = b.node_id
  join public.product_variants pv on pv.id = b.variant_id
  join public.products p on p.id = pv.product_id
  left join public.location_stock_balances lsb on lsb.tenant_id = b.tenant_id and lsb.location_id = b.location_id and lsb.variant_id = b.variant_id
  where b.tenant_id = p_tenant_id and b.location_id = p_location_id and b.quantity > 0;

  select coalesce(jsonb_agg(jsonb_build_object(
    'variant_id', lsb.variant_id,
    'product_name', p.name,
    'variant_name', pv.name,
    'sku', pv.sku,
    'on_hand_qty', lsb.quantity,
    'binned_qty', coalesce(binned.qty, 0),
    'unassigned_qty', round(greatest(0, lsb.quantity - coalesce(binned.qty, 0)), 3)
  ) order by (lsb.quantity - coalesce(binned.qty, 0)) desc), '[]'::jsonb)
  into v_unassigned
  from public.location_stock_balances lsb
  join public.product_variants pv on pv.id = lsb.variant_id
  join public.products p on p.id = pv.product_id
  left join (
    select variant_id, sum(quantity) as qty
    from public.warehouse_bin_balances
    where tenant_id = p_tenant_id and location_id = p_location_id
    group by variant_id
  ) binned on binned.variant_id = lsb.variant_id
  where lsb.tenant_id = p_tenant_id
    and lsb.location_id = p_location_id
    and lsb.quantity > coalesce(binned.qty, 0);

  select coalesce(jsonb_agg(to_jsonb(s) order by s.updated_at desc), '[]'::jsonb)
  into v_stockpiles
  from public.material_yard_stockpiles s
  where s.tenant_id = p_tenant_id and s.location_id = p_location_id;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', pt.id,
    'task_number', pt.task_number,
    'task_type', pt.task_type,
    'status', pt.status,
    'source_doc_ref', pt.source_doc_ref,
    'notes', pt.notes,
    'created_at', pt.created_at,
    'lines', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', pl.id,
        'variant_id', pl.variant_id,
        'product_name', p.name || ' · ' || pv.name,
        'sku', pv.sku,
        'source_node_id', pl.source_node_id,
        'source_node_code', sn.code,
        'source_node_barcode', sn.barcode,
        'target_node_id', pl.target_node_id,
        'target_node_code', tn.code,
        'requested_qty', pl.requested_qty,
        'completed_qty', pl.completed_qty,
        'status', pl.status
      ) order by pl.sequence_order asc)
      from public.warehouse_pick_lines pl
      join public.product_variants pv on pv.id = pl.variant_id
      join public.products p on p.id = pv.product_id
      left join public.warehouse_nodes sn on sn.id = pl.source_node_id
      left join public.warehouse_nodes tn on tn.id = pl.target_node_id
      where pl.task_id = pt.id
    ), '[]'::jsonb)
  ) order by pt.created_at desc), '[]'::jsonb)
  into v_pick_tasks
  from public.warehouse_pick_tasks pt
  where pt.tenant_id = p_tenant_id and pt.location_id = p_location_id and pt.status in ('open','in_progress');

  select coalesce(sum(quantity), 0) into v_total_on_hand
  from public.location_stock_balances where tenant_id = p_tenant_id and location_id = p_location_id;

  select coalesce(sum(quantity), 0) into v_total_binned
  from public.warehouse_bin_balances where tenant_id = p_tenant_id and location_id = p_location_id;

  return jsonb_build_object(
    'success', true,
    'tenant_id', p_tenant_id,
    'location', to_jsonb(v_loc),
    'layout', to_jsonb(v_layout),
    'nodes', v_nodes,
    'bin_balances', v_balances,
    'unassigned_stock', v_unassigned,
    'stockpiles', v_stockpiles,
    'pick_tasks', v_pick_tasks,
    'can_view_cost', v_can_view_cost,
    'reconciliation_summary', jsonb_build_object(
      'total_on_hand', round(v_total_on_hand, 3),
      'total_binned', round(v_total_binned, 3),
      'unassigned_qty', round(greatest(0, v_total_on_hand - v_total_binned), 3),
      'invariant_satisfied', (v_total_binned <= v_total_on_hand + 0.001)
    )
  );
end;
$$;

-- ----------------------------------------------------------------------------
-- 4. Save Layout & Node Definition
-- ----------------------------------------------------------------------------
create or replace function public.visual_inventory_node_save_v860(
  p_tenant_id uuid,
  p_location_id uuid,
  p_layout_id uuid,
  p_node_id uuid default null,
  p_parent_node_id uuid default null,
  p_node_type text default 'bin',
  p_code text default '',
  p_name text default '',
  p_barcode text default null,
  p_pos_x numeric default 60,
  p_pos_y numeric default 60,
  p_width numeric default 120,
  p_height numeric default 80,
  p_max_capacity_qty numeric default 100,
  p_capacity_unit text default 'UNITS',
  p_color_hex text default null,
  p_is_fast_moving boolean default false,
  p_status text default 'active'
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_row public.warehouse_nodes%rowtype;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'manage');
    if not (private.erp_user_is_owner(p_tenant_id) or private.erp_has_permission(p_tenant_id, 'inventory.manage')) then
      raise exception 'inventory.manage permission required' using errcode = '42501';
    end if;
  end if;

  if p_node_id is not null then
    update public.warehouse_nodes
    set
      parent_node_id = p_parent_node_id,
      node_type = coalesce(nullif(p_node_type,''), node_type),
      code = coalesce(nullif(trim(p_code),''), code),
      name = coalesce(nullif(trim(p_name),''), name),
      barcode = nullif(trim(coalesce(p_barcode, '')), ''),
      pos_x = coalesce(p_pos_x, pos_x),
      pos_y = coalesce(p_pos_y, pos_y),
      width = greatest(20, coalesce(p_width, width)),
      height = greatest(20, coalesce(p_height, height)),
      max_capacity_qty = greatest(0, coalesce(p_max_capacity_qty, max_capacity_qty)),
      capacity_unit = coalesce(nullif(p_capacity_unit,''), capacity_unit),
      color_hex = coalesce(p_color_hex, color_hex),
      is_fast_moving = coalesce(p_is_fast_moving, is_fast_moving),
      status = coalesce(nullif(p_status,''), status),
      updated_at = now()
    where id = p_node_id and tenant_id = p_tenant_id and location_id = p_location_id
    returning * into v_row;
  else
    insert into public.warehouse_nodes (
      tenant_id, location_id, layout_id, parent_node_id, node_type, code, name, barcode,
      pos_x, pos_y, width, height, max_capacity_qty, capacity_unit, color_hex, is_fast_moving, status
    ) values (
      p_tenant_id, p_location_id, p_layout_id, p_parent_node_id, p_node_type,
      trim(p_code), coalesce(nullif(trim(p_name),''), trim(p_code)),
      nullif(trim(coalesce(p_barcode, '')), ''),
      coalesce(p_pos_x, 60), coalesce(p_pos_y, 60),
      greatest(20, coalesce(p_width, 120)), greatest(20, coalesce(p_height, 80)),
      greatest(0, coalesce(p_max_capacity_qty, 100)),
      coalesce(nullif(p_capacity_unit,''), 'UNITS'),
      p_color_hex, coalesce(p_is_fast_moving, false), coalesce(nullif(p_status,''), 'active')
    )
    returning * into v_row;
  end if;

  return jsonb_build_object('success', true, 'node', to_jsonb(v_row));
end;
$$;

-- ----------------------------------------------------------------------------
-- 5. Idempotent Bin Allocation / Transfer / Pick RPC (Strict Ceiling Invariant)
-- ----------------------------------------------------------------------------
create or replace function public.visual_inventory_bin_allocate_v860(
  p_tenant_id uuid,
  p_location_id uuid,
  p_variant_id uuid,
  p_quantity numeric,
  p_movement_type text default 'putaway',
  p_to_node_id uuid default null,
  p_from_node_id uuid default null,
  p_note text default '',
  p_device_id text default null,
  p_idempotency_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_existing public.warehouse_bin_movements%rowtype;
  v_mv public.warehouse_bin_movements%rowtype;
  v_from_qty numeric := 0;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'manage');
    if not (private.erp_user_is_owner(p_tenant_id) or private.erp_has_permission(p_tenant_id, 'inventory.manage')) then
      raise exception 'inventory.manage permission required for bin movements' using errcode = '42501';
    end if;
  end if;

  if coalesce(p_quantity, 0) <= 0 then
    raise exception 'Quantity must be greater than zero' using errcode = '22023';
  end if;

  if nullif(trim(coalesce(p_idempotency_key, '')), '') is not null then
    select * into v_existing
    from public.warehouse_bin_movements
    where tenant_id = p_tenant_id and idempotency_key = trim(p_idempotency_key);
    if v_existing.id is not null then
      return jsonb_build_object('success', true, 'deduplicated', true, 'movement', to_jsonb(v_existing));
    end if;
  end if;

  if p_movement_type in ('transfer', 'pick') then
    if p_from_node_id is null then
      raise exception 'from_node_id is required for %', p_movement_type using errcode = '22023';
    end if;
    select quantity into v_from_qty
    from public.warehouse_bin_balances
    where tenant_id = p_tenant_id and location_id = p_location_id
      and node_id = p_from_node_id and variant_id = p_variant_id
    for update;

    if coalesce(v_from_qty, 0) < p_quantity then
      raise exception 'Insufficient stock in source bin (% available, % requested)', coalesce(v_from_qty, 0), p_quantity using errcode = '22023';
    end if;

    update public.warehouse_bin_balances
    set quantity = quantity - p_quantity, updated_at = now()
    where tenant_id = p_tenant_id and location_id = p_location_id
      and node_id = p_from_node_id and variant_id = p_variant_id;
  end if;

  if p_movement_type in ('putaway', 'transfer') then
    if p_to_node_id is null then
      raise exception 'to_node_id is required for %', p_movement_type using errcode = '22023';
    end if;
    insert into public.warehouse_bin_balances (
      tenant_id, location_id, node_id, variant_id, quantity, updated_at
    ) values (
      p_tenant_id, p_location_id, p_to_node_id, p_variant_id, p_quantity, now()
    )
    on conflict (tenant_id, location_id, node_id, variant_id) do update set
      quantity = warehouse_bin_balances.quantity + excluded.quantity,
      updated_at = now();
  end if;

  -- Enforce invariant: total binned <= location_stock_balances.quantity
  perform private.vi_assert_bin_ceiling_v860(p_tenant_id, p_location_id, p_variant_id);

  insert into public.warehouse_bin_movements (
    tenant_id, location_id, movement_type, variant_id, from_node_id, to_node_id,
    quantity, note, device_id, idempotency_key, created_by
  ) values (
    p_tenant_id, p_location_id, p_movement_type, p_variant_id, p_from_node_id, p_to_node_id,
    p_quantity, coalesce(p_note, ''), p_device_id, nullif(trim(coalesce(p_idempotency_key, '')), ''), auth.uid()
  ) returning * into v_mv;

  perform private.thq_emit_domain_event_v860(
    p_tenant_id, p_location_id, ('bin_' || p_movement_type)::text, 'warehouse_bin_movement'::text, v_mv.id,
    p_movement_type, 'visual_inventory'::text, null::uuid,
    jsonb_build_object('variant_id', p_variant_id, 'quantity', p_quantity, 'to_node_id', p_to_node_id, 'from_node_id', p_from_node_id),
    1::smallint, null::text
  );

  return jsonb_build_object('success', true, 'deduplicated', false, 'movement', to_jsonb(v_mv));
end;
$$;

-- ----------------------------------------------------------------------------
-- 6. 8 Accessible Heatmaps RPC
-- ----------------------------------------------------------------------------
create or replace function public.visual_inventory_heatmap_v860(
  p_tenant_id uuid,
  p_location_id uuid,
  p_metric text default 'capacity_utilization'
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_can_view_cost boolean := false;
  v_masked boolean := false;
  v_nodes jsonb := '[]'::jsonb;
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
    or private.erp_has_permission(p_tenant_id, 'inventory.manage');

  if p_metric = 'stock_value' and not v_can_view_cost then
    v_masked := true;
  end if;

  with vel as (
    select si.variant_id, coalesce(sum(si.quantity), 0) as qty_30d
    from public.sale_items si
    join public.sales s on s.id = si.sale_id
    where s.tenant_id = p_tenant_id and s.sale_date >= current_date - 30 and coalesce(s.status,'') not in ('void','cancelled')
    group by si.variant_id
  ),
  moves as (
    select node_id, count(*) as move_cnt
    from (
      select from_node_id as node_id from public.warehouse_bin_movements
      where tenant_id = p_tenant_id and location_id = p_location_id and created_at >= now() - interval '30 days' and from_node_id is not null
      union all
      select to_node_id as node_id from public.warehouse_bin_movements
      where tenant_id = p_tenant_id and location_id = p_location_id and created_at >= now() - interval '30 days' and to_node_id is not null
    ) z
    group by node_id
  ),
  node_stats as (
    select
      n.id as node_id,
      n.code,
      n.name,
      n.max_capacity_qty,
      coalesce(sum(b.quantity), 0) as total_qty,
      coalesce(sum(b.quantity * coalesce(lsb.average_cost, pv.cost_price, 0)), 0) as total_value,
      coalesce(sum(v.qty_30d), 0) as velocity_qty,
      coalesce(sum(case when coalesce(v.qty_30d, 0) = 0 then b.quantity else 0 end), 0) as dead_qty,
      count(*) filter (where b.quantity > 0 and coalesce(lsb.quantity, 0) <= coalesce(pv.reorder_level, 0)) as low_sku_cnt,
      count(*) filter (where b.quantity > greatest(coalesce(pv.reorder_level, 10) * 3, 50)) as overstock_cnt,
      coalesce(max(mv.move_cnt), 0) as pick_freq
    from public.warehouse_nodes n
    left join public.warehouse_bin_balances b on b.node_id = n.id and b.quantity > 0
    left join public.product_variants pv on pv.id = b.variant_id
    left join public.location_stock_balances lsb on lsb.tenant_id = n.tenant_id and lsb.location_id = n.location_id and lsb.variant_id = b.variant_id
    left join vel v on v.variant_id = b.variant_id
    left join moves mv on mv.node_id = n.id
    where n.tenant_id = p_tenant_id and n.location_id = p_location_id
    group by n.id, n.code, n.name, n.max_capacity_qty
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'node_id', ns.node_id,
    'code', ns.code,
    'raw_value', case
      when v_masked then null
      when p_metric = 'capacity_utilization' then case when ns.max_capacity_qty > 0 then round((ns.total_qty / ns.max_capacity_qty) * 100, 1) else 0 end
      when p_metric = 'stock_value' then round(ns.total_value, 2)
      when p_metric = 'fast_slow_velocity' then round(ns.velocity_qty, 2)
      when p_metric = 'dead_stock' then round(ns.dead_qty, 2)
      when p_metric = 'expiry_risk' then case when ns.dead_qty > 0 then 1 else 0 end
      when p_metric = 'low_stock_shortage' then ns.low_sku_cnt
      when p_metric = 'overstock' then ns.overstock_cnt
      when p_metric = 'pick_frequency' then ns.pick_freq
      else round(ns.total_qty, 2)
    end,
    'intensity_0_1', case
      when v_masked then 0.0
      when p_metric = 'capacity_utilization' then least(1.0, greatest(0.0, ns.total_qty / greatest(1.0, ns.max_capacity_qty)))
      when p_metric = 'stock_value' then least(1.0, ns.total_value / 50000.0)
      when p_metric = 'fast_slow_velocity' then least(1.0, ns.velocity_qty / 50.0)
      when p_metric = 'dead_stock' then least(1.0, ns.dead_qty / 20.0)
      when p_metric = 'expiry_risk' then case when ns.dead_qty > 0 then 0.75 else 0.0 end
      when p_metric = 'low_stock_shortage' then least(1.0, ns.low_sku_cnt / 3.0)
      when p_metric = 'overstock' then least(1.0, ns.overstock_cnt / 3.0)
      when p_metric = 'pick_frequency' then least(1.0, ns.pick_freq / 20.0)
      else 0.0
    end
  )), '[]'::jsonb)
  into v_nodes
  from node_stats ns;

  return jsonb_build_object(
    'success', true,
    'metric', p_metric,
    'masked', v_masked,
    'nodes', v_nodes
  );
end;
$$;

-- ----------------------------------------------------------------------------
-- 7. Pick / Putaway Tasks & Material Yard Stockpile RPCs
-- ----------------------------------------------------------------------------
create or replace function public.visual_inventory_pick_task_create_v860(
  p_tenant_id uuid,
  p_location_id uuid,
  p_task_type text default 'pick',
  p_source_doc_ref text default '',
  p_notes text default '',
  p_lines jsonb default '[]'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_task public.warehouse_pick_tasks%rowtype;
  v_line jsonb;
  v_idx integer := 1;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'manage');
    if not (private.erp_user_is_owner(p_tenant_id) or private.erp_has_permission(p_tenant_id, 'inventory.manage')) then
      raise exception 'inventory.manage permission required' using errcode = '42501';
    end if;
  end if;

  insert into public.warehouse_pick_tasks (
    tenant_id, location_id, task_number, task_type, source_doc_ref, notes, created_by
  ) values (
    p_tenant_id, p_location_id,
    upper(coalesce(nullif(p_task_type,''), 'PICK')) || '-' || to_char(now(), 'MMDDHH24MISS'),
    coalesce(nullif(p_task_type,''), 'pick'),
    nullif(trim(coalesce(p_source_doc_ref,'')), ''),
    coalesce(p_notes, ''),
    auth.uid()
  ) returning * into v_task;

  for v_line in select * from jsonb_array_elements(coalesce(p_lines, '[]'::jsonb))
  loop
    insert into public.warehouse_pick_lines (
      tenant_id, task_id, variant_id, source_node_id, target_node_id, requested_qty, sequence_order
    ) values (
      p_tenant_id,
      v_task.id,
      (v_line->>'variant_id')::uuid,
      nullif(v_line->>'source_node_id', '')::uuid,
      nullif(v_line->>'target_node_id', '')::uuid,
      greatest(0.001, (v_line->>'requested_qty')::numeric),
      v_idx
    );
    v_idx := v_idx + 1;
  end loop;

  return jsonb_build_object('success', true, 'task', to_jsonb(v_task));
end;
$$;

create or replace function public.visual_inventory_pick_line_confirm_v860(
  p_tenant_id uuid,
  p_line_id uuid,
  p_qty numeric,
  p_device_id text default null,
  p_idempotency_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_line public.warehouse_pick_lines%rowtype;
  v_task public.warehouse_pick_tasks%rowtype;
  v_mv jsonb;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;

  select * into v_line from public.warehouse_pick_lines where id = p_line_id and tenant_id = p_tenant_id;
  if v_line.id is null then
    raise exception 'Pick line not found' using errcode = 'P0002';
  end if;
  select * into v_task from public.warehouse_pick_tasks where id = v_line.task_id;

  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, v_task.location_id, 'manage');
    if not (private.erp_user_is_owner(p_tenant_id) or private.erp_has_permission(p_tenant_id, 'inventory.manage')) then
      raise exception 'inventory.manage permission required' using errcode = '42501';
    end if;
  end if;

  v_mv := public.visual_inventory_bin_allocate_v860(
    p_tenant_id,
    v_task.location_id,
    v_line.variant_id,
    p_qty,
    case when v_task.task_type = 'putaway' then 'putaway'
         when v_line.target_node_id is not null and v_line.source_node_id is not null then 'transfer'
         else 'pick' end,
    v_line.target_node_id,
    v_line.source_node_id,
    'Pick Task ' || v_task.task_number,
    p_device_id,
    p_idempotency_key
  );

  update public.warehouse_pick_lines
  set
    completed_qty = completed_qty + p_qty,
    status = case when completed_qty + p_qty >= requested_qty then 'completed' else 'partial' end,
    updated_at = now()
  where id = v_line.id
  returning * into v_line;

  if not exists (select 1 from public.warehouse_pick_lines where task_id = v_task.id and status in ('pending','partial')) then
    update public.warehouse_pick_tasks
    set status = 'completed', completed_at = now(), updated_at = now()
    where id = v_task.id;
  else
    update public.warehouse_pick_tasks set status = 'in_progress', updated_at = now() where id = v_task.id;
  end if;

  return jsonb_build_object('success', true, 'line', to_jsonb(v_line), 'movement', v_mv);
end;
$$;

create or replace function public.visual_inventory_stockpile_save_v860(
  p_tenant_id uuid,
  p_location_id uuid,
  p_stockpile_id uuid default null,
  p_node_id uuid default null,
  p_variant_id uuid default null,
  p_material_name text default '',
  p_unit_code text default 'TON',
  p_estimated_volume_qty numeric default 0,
  p_weighbridge_verified_qty numeric default null,
  p_is_estimated boolean default true,
  p_estimation_method text default 'cone_volume',
  p_pos_x numeric default 80,
  p_pos_y numeric default 520,
  p_notes text default ''
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_row public.material_yard_stockpiles%rowtype;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'manage');
    if not (private.erp_user_is_owner(p_tenant_id) or private.erp_has_permission(p_tenant_id, 'inventory.manage') or private.erp_has_permission(p_tenant_id, 'material_yard.manage')) then
      raise exception 'Permission required to update yard stockpile' using errcode = '42501';
    end if;
  end if;

  if p_stockpile_id is not null then
    update public.material_yard_stockpiles
    set
      node_id = p_node_id,
      variant_id = p_variant_id,
      material_name = coalesce(nullif(trim(p_material_name),''), material_name),
      unit_code = coalesce(nullif(p_unit_code,''), unit_code),
      estimated_volume_qty = greatest(0, coalesce(p_estimated_volume_qty, estimated_volume_qty)),
      weighbridge_verified_qty = p_weighbridge_verified_qty,
      is_estimated = coalesce(p_is_estimated, estimation_method <> 'weighbridge_reconciled'),
      estimation_method = coalesce(nullif(p_estimation_method,''), estimation_method),
      last_surveyed_at = now(),
      pos_x = coalesce(p_pos_x, pos_x),
      pos_y = coalesce(p_pos_y, pos_y),
      notes = coalesce(p_notes, notes),
      updated_by = auth.uid(),
      updated_at = now()
    where id = p_stockpile_id and tenant_id = p_tenant_id and location_id = p_location_id
    returning * into v_row;
  else
    insert into public.material_yard_stockpiles (
      tenant_id, location_id, node_id, variant_id, material_name, unit_code,
      estimated_volume_qty, weighbridge_verified_qty, is_estimated, estimation_method,
      pos_x, pos_y, notes, updated_by
    ) values (
      p_tenant_id, p_location_id, p_node_id, p_variant_id, trim(p_material_name),
      coalesce(nullif(p_unit_code,''), 'TON'),
      greatest(0, coalesce(p_estimated_volume_qty, 0)), p_weighbridge_verified_qty,
      coalesce(p_is_estimated, p_estimation_method <> 'weighbridge_reconciled'),
      coalesce(nullif(p_estimation_method,''), 'cone_volume'),
      coalesce(p_pos_x, 80), coalesce(p_pos_y, 520), coalesce(p_notes, ''), auth.uid()
    ) returning * into v_row;
  end if;

  return jsonb_build_object('success', true, 'stockpile', to_jsonb(v_row));
end;
$$;

grant execute on function public.visual_inventory_bootstrap_v860(uuid, uuid) to authenticated, service_role;
grant execute on function public.visual_inventory_node_save_v860(uuid, uuid, uuid, uuid, uuid, text, text, text, text, numeric, numeric, numeric, numeric, numeric, text, text, boolean, text) to authenticated, service_role;
grant execute on function public.visual_inventory_bin_allocate_v860(uuid, uuid, uuid, numeric, text, uuid, uuid, text, text, text) to authenticated, service_role;
grant execute on function public.visual_inventory_heatmap_v860(uuid, uuid, text) to authenticated, service_role;
grant execute on function public.visual_inventory_pick_task_create_v860(uuid, uuid, text, text, text, jsonb) to authenticated, service_role;
grant execute on function public.visual_inventory_pick_line_confirm_v860(uuid, uuid, numeric, text, text) to authenticated, service_role;
grant execute on function public.visual_inventory_stockpile_save_v860(uuid, uuid, uuid, uuid, uuid, text, text, numeric, numeric, boolean, text, numeric, numeric, text) to authenticated, service_role;

insert into public.thq_schema_releases (migration_no, schema_version, release_name, notes)
values (
  743,
  'v8.9.0',
  'four_pillars_visual_inventory',
  'Release 4 (Pillar 03): Visual Inventory warehouse layouts, hierarchy nodes (zone/aisle/rack/shelf/bin/bay/stockpile), bin balances obeying SUM <= location_stock_balances.quantity, 8 accessible heatmaps, guided pick/putaway tasks, material yard stockpiles, and outbox integration.'
)
on conflict (migration_no) do update set
  schema_version = excluded.schema_version,
  release_name = excluded.release_name,
  applied_at = now(),
  notes = excluded.notes;

commit;
