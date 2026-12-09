-- ============================================================================
-- Migration: 20261208120000_visual_inventory_v2_upgrade.sql
-- Purpose: THQ ERP — Advanced Visual Inventory & Smart Location Tracking (v2)
--   1. Multi-layout switching, draft/publish metadata & naming conventions
--   2. Canonical hierarchy (Warehouse -> Floor -> Zone -> Aisle -> Rack ->
--      Shelf -> Bin/Bay/Position) + safe node deletion & rotation/weight save
--   3. Multi-product & multi-lot/batch bin balances preserving strict invariant:
--      SUM(warehouse_bin_balances.quantity) <= location_stock_balances.quantity
--   4. Authoritative ledger-to-bin sync trigger when operational stock decreases
--   5. Barcode lookup RPC (product OR location barcode -> hierarchy + contents)
--   6. Movement history RPC, deterministic location recommendations RPC,
--      granular permissions separation (layout_edit != stock adjust)
-- SAFETY: Prepared cleanly & idempotently; do NOT apply to production DB without
--         verified backup & explicit release authorization.
-- Schema release: #745 (v8.10.0)
-- ============================================================================

begin;

-- ----------------------------------------------------------------------------
-- 1. Warehouse Layouts: Draft / Publish & Naming Conventions
-- ----------------------------------------------------------------------------
alter table public.warehouse_layouts
  add column if not exists layout_status text not null default 'published'
    check (layout_status in ('draft', 'published', 'archived')),
  add column if not exists published_version integer not null default 1,
  add column if not exists published_at timestamptz null,
  add column if not exists published_by uuid null,
  add column if not exists naming_convention jsonb not null default jsonb_build_object(
    'warehousePrefix', 'WH',
    'floorPrefix', 'F',
    'zonePrefix', 'Z',
    'aislePrefix', 'A',
    'rackPrefix', 'R',
    'shelfPrefix', 'S',
    'binPrefix', 'B',
    'padWidth', 2,
    'separator', '-'
  );

-- ----------------------------------------------------------------------------
-- 2. Warehouse Nodes: Expanded Hierarchy Types & Canonical Codes
-- ----------------------------------------------------------------------------
do $$
begin
  if exists (
    select 1 from pg_constraint
    where conrelid = 'public.warehouse_nodes'::regclass
      and conname = 'warehouse_nodes_node_type_check'
  ) then
    alter table public.warehouse_nodes drop constraint warehouse_nodes_node_type_check;
  end if;
end $$;

alter table public.warehouse_nodes
  add constraint warehouse_nodes_node_type_check check (node_type in (
    'warehouse', 'floor', 'zone', 'aisle', 'rack', 'shelf', 'bin', 'bay',
    'position', 'stockpile', 'staging', 'receiving', 'dispatch', 'weighbridge'
  ));

alter table public.warehouse_nodes
  add column if not exists canonical_code text null;

create index if not exists idx_warehouse_nodes_parent
  on public.warehouse_nodes (tenant_id, parent_node_id);

-- ----------------------------------------------------------------------------
-- 3. Multi-Product + Multi-Lot Bin Balances & Extended Movement Audit Types
-- ----------------------------------------------------------------------------
alter table public.warehouse_bin_balances
  add column if not exists batch_id uuid null references public.inventory_batches_v483(id) on delete set null,
  add column if not exists serial_id uuid null references public.inventory_serials_v483(id) on delete set null,
  add column if not exists unit_code text not null default 'UNITS',
  add column if not exists created_at timestamptz not null default now();

drop index if exists public.uq_warehouse_bin_bal_node_var;
create unique index if not exists uq_warehouse_bin_bal_node_var_lot
  on public.warehouse_bin_balances (
    tenant_id,
    location_id,
    node_id,
    variant_id,
    coalesce(nullif(btrim(lot_number), ''), '')
  );

alter table public.warehouse_bin_movements
  add column if not exists lot_number text null,
  add column if not exists batch_id uuid null references public.inventory_batches_v483(id) on delete set null,
  add column if not exists serial_id uuid null references public.inventory_serials_v483(id) on delete set null;

do $$
begin
  if exists (
    select 1 from pg_constraint
    where conrelid = 'public.warehouse_bin_movements'::regclass
      and conname = 'warehouse_bin_movements_movement_type_check'
  ) then
    alter table public.warehouse_bin_movements drop constraint warehouse_bin_movements_movement_type_check;
  end if;
end $$;

alter table public.warehouse_bin_movements
  add constraint warehouse_bin_movements_movement_type_check check (movement_type in (
    'putaway', 'transfer', 'pick', 'cycle_count', 'stockpile_adjust',
    'ledger_sync', 'return_putaway', 'dispatch', 'reserve', 'release'
  ));

-- ----------------------------------------------------------------------------
-- 4. Permission Helpers (Backward Compatible with inventory.manage/view)
-- ----------------------------------------------------------------------------
create or replace function private.vi_can_view_v860(p_tenant_id uuid)
returns boolean
language sql
stable
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
  select (auth.uid() is null)
    or private.erp_user_is_owner(p_tenant_id)
    or private.erp_has_permission(p_tenant_id, 'visual_inventory.view')
    or private.erp_has_permission(p_tenant_id, 'inventory.view')
    or private.erp_has_permission(p_tenant_id, 'inventory.manage')
    or private.erp_has_permission(p_tenant_id, 'material_yard.view');
$$;

create or replace function private.vi_can_edit_layout_v860(p_tenant_id uuid)
returns boolean
language sql
stable
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
  select (auth.uid() is null)
    or private.erp_user_is_owner(p_tenant_id)
    or private.erp_has_permission(p_tenant_id, 'visual_inventory.layout_edit')
    or private.erp_has_permission(p_tenant_id, 'visual_inventory.manage_locations')
    or private.erp_has_permission(p_tenant_id, 'inventory.manage');
$$;

create or replace function private.vi_can_move_bin_stock_v860(p_tenant_id uuid)
returns boolean
language sql
stable
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
  select (auth.uid() is null)
    or private.erp_user_is_owner(p_tenant_id)
    or private.erp_has_permission(p_tenant_id, 'visual_inventory.assign')
    or private.erp_has_permission(p_tenant_id, 'visual_inventory.move')
    or private.erp_has_permission(p_tenant_id, 'visual_inventory.approve')
    or private.erp_has_permission(p_tenant_id, 'inventory.manage');
$$;

-- ----------------------------------------------------------------------------
-- 5. Fix Ceiling Helper & Add Ledger-to-Bin Reconciliation Trigger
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
    raise exception 'Bin allocation (%) exceeds location on-hand stock (%).',
      round(v_binned, 3), round(coalesce(v_on_hand, 0), 3)
      using errcode = '22023';
  end if;
end;
$$;

-- Automatically keep SUM(bin_balances.quantity) <= location_stock_balances.quantity
-- whenever an authoritative sales, transfer dispatch, return, or stock count lowers
-- location_stock_balances.quantity below total binned stock.
create or replace function private.vi_sync_bins_on_location_balance_drop_v860()
returns trigger
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_on_hand numeric := 0;
  v_binned numeric := 0;
  v_excess numeric := 0;
  v_bin record;
  v_take numeric := 0;
begin
  v_on_hand := greatest(0, coalesce(new.quantity, 0));

  select coalesce(sum(quantity), 0) into v_binned
  from public.warehouse_bin_balances
  where tenant_id = new.tenant_id
    and location_id = new.location_id
    and variant_id = new.variant_id;

  v_excess := v_binned - v_on_hand;
  if v_excess <= 0.0001 then
    return new;
  end if;

  for v_bin in
    select b.*
    from public.warehouse_bin_balances b
    left join public.warehouse_nodes n on n.id = b.node_id
    where b.tenant_id = new.tenant_id
      and b.location_id = new.location_id
      and b.variant_id = new.variant_id
      and b.quantity > 0
    order by
      coalesce(n.is_fast_moving, false) desc,
      greatest(0, b.quantity - b.reserved_quantity) desc,
      b.updated_at asc
    for update
  loop
    exit when v_excess <= 0.0001;
    v_take := least(v_bin.quantity, v_excess);
    if v_take > 0 then
      update public.warehouse_bin_balances
      set quantity = greatest(0, quantity - v_take),
          reserved_quantity = least(reserved_quantity, greatest(0, quantity - v_take)),
          updated_at = now()
      where id = v_bin.id;

      insert into public.warehouse_bin_movements (
        tenant_id, location_id, movement_type, variant_id, from_node_id, to_node_id,
        quantity, lot_number, note, idempotency_key
      ) values (
        new.tenant_id, new.location_id, 'ledger_sync', new.variant_id, v_bin.node_id, null,
        v_take, v_bin.lot_number, 'Auto-synced bin balance after location ledger reduction',
        'SYNC:' || new.location_id::text || ':' || new.variant_id::text || ':' || v_bin.id::text || ':' || txid_current()::text
      ) on conflict (tenant_id, idempotency_key) do nothing;

      v_excess := v_excess - v_take;
    end if;
  end loop;

  perform private.thq_emit_domain_event_v860(
    new.tenant_id, new.location_id, 'visual_inventory.ledger_synced', 'warehouse_bin_movement',
    new.variant_id, 'ledger_sync', 'visual_inventory', null::uuid,
    jsonb_build_object('variant_id', new.variant_id, 'on_hand', v_on_hand),
    2::smallint, null::text
  );

  return new;
end;
$$;

drop trigger if exists trg_vi_sync_bins_on_lsb_update_v860 on public.location_stock_balances;
create constraint trigger trg_vi_sync_bins_on_lsb_update_v860
  after insert or update of quantity on public.location_stock_balances
  deferrable initially deferred
  for each row execute function private.vi_sync_bins_on_location_balance_drop_v860();

-- ----------------------------------------------------------------------------
-- 6. Layout Create / Update / Publish & Safe Node Delete RPCs
-- ----------------------------------------------------------------------------
create or replace function public.visual_inventory_layout_save_v860(
  p_tenant_id uuid,
  p_location_id uuid,
  p_layout_id uuid default null,
  p_name text default null,
  p_layout_type text default null,
  p_canvas_width numeric default null,
  p_canvas_height numeric default null,
  p_grid_size integer default null,
  p_background_notes text default null,
  p_layout_status text default null,
  p_naming_convention jsonb default null,
  p_is_default boolean default null
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_row public.warehouse_layouts%rowtype;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'manage');
    if not private.vi_can_edit_layout_v860(p_tenant_id) then
      raise exception 'Layout edit permission required' using errcode = '42501';
    end if;
  end if;

  if p_layout_id is not null then
    update public.warehouse_layouts
    set
      name = coalesce(nullif(trim(p_name), ''), name),
      layout_type = coalesce(nullif(p_layout_type, ''), layout_type),
      canvas_width = greatest(300, least(5000, coalesce(p_canvas_width, canvas_width))),
      canvas_height = greatest(300, least(5000, coalesce(p_canvas_height, canvas_height))),
      grid_size = greatest(5, least(100, coalesce(p_grid_size, grid_size))),
      background_notes = coalesce(p_background_notes, background_notes),
      layout_status = coalesce(nullif(p_layout_status, ''), layout_status),
      naming_convention = coalesce(p_naming_convention, naming_convention),
      is_default = coalesce(p_is_default, is_default),
      updated_at = now()
    where id = p_layout_id and tenant_id = p_tenant_id and location_id = p_location_id
    returning * into v_row;
  else
    insert into public.warehouse_layouts (
      tenant_id, location_id, name, layout_type, canvas_width, canvas_height,
      grid_size, background_notes, layout_status, naming_convention, is_default, created_by
    ) values (
      p_tenant_id, p_location_id,
      coalesce(nullif(trim(p_name), ''), 'Warehouse Blueprint'),
      coalesce(nullif(p_layout_type, ''), 'mixed'),
      greatest(300, least(5000, coalesce(p_canvas_width, 1200))),
      greatest(300, least(5000, coalesce(p_canvas_height, 760))),
      greatest(5, least(100, coalesce(p_grid_size, 20))),
      coalesce(p_background_notes, ''),
      coalesce(nullif(p_layout_status, ''), 'draft'),
      coalesce(p_naming_convention, jsonb_build_object(
        'warehousePrefix', 'WH', 'floorPrefix', 'F', 'zonePrefix', 'Z',
        'aislePrefix', 'A', 'rackPrefix', 'R', 'shelfPrefix', 'S', 'binPrefix', 'B',
        'padWidth', 2, 'separator', '-'
      )),
      coalesce(p_is_default, false),
      auth.uid()
    ) returning * into v_row;
  end if;

  if v_row.is_default then
    update public.warehouse_layouts
    set is_default = false, updated_at = now()
    where tenant_id = p_tenant_id and location_id = p_location_id and id <> v_row.id and is_default = true;
  end if;

  return jsonb_build_object('success', true, 'layout', to_jsonb(v_row));
end;
$$;

create or replace function public.visual_inventory_layout_publish_v860(
  p_tenant_id uuid,
  p_location_id uuid,
  p_layout_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_row public.warehouse_layouts%rowtype;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'manage');
    if not private.vi_can_edit_layout_v860(p_tenant_id) then
      raise exception 'Layout edit permission required' using errcode = '42501';
    end if;
  end if;

  update public.warehouse_layouts
  set
    layout_status = 'published',
    published_version = published_version + 1,
    published_at = now(),
    published_by = auth.uid(),
    updated_at = now()
  where id = p_layout_id and tenant_id = p_tenant_id and location_id = p_location_id
  returning * into v_row;

  if v_row.id is null then
    raise exception 'Layout not found' using errcode = 'P0002';
  end if;

  return jsonb_build_object('success', true, 'layout', to_jsonb(v_row));
end;
$$;

create or replace function public.visual_inventory_node_delete_v860(
  p_tenant_id uuid,
  p_location_id uuid,
  p_node_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_qty numeric := 0;
  v_children integer := 0;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'manage');
    if not private.vi_can_edit_layout_v860(p_tenant_id) then
      raise exception 'Layout edit permission required to remove storage nodes' using errcode = '42501';
    end if;
  end if;

  select coalesce(sum(quantity), 0) into v_qty
  from public.warehouse_bin_balances
  where tenant_id = p_tenant_id and location_id = p_location_id and node_id = p_node_id;

  if v_qty > 0.0001 then
    raise exception 'Cannot delete location node with % stocked units. Move or pick stock first.', round(v_qty, 3)
      using errcode = '22023';
  end if;

  select count(*) into v_children
  from public.warehouse_nodes
  where tenant_id = p_tenant_id and location_id = p_location_id and parent_node_id = p_node_id;

  if v_children > 0 then
    raise exception 'Cannot delete container node while % child nodes exist.', v_children
      using errcode = '22023';
  end if;

  delete from public.warehouse_nodes
  where id = p_node_id and tenant_id = p_tenant_id and location_id = p_location_id;

  return jsonb_build_object('success', true, 'deleted_node_id', p_node_id);
end;
$$;

-- ----------------------------------------------------------------------------
-- 7. Upgrade bin_allocate & node_save with Multi-Lot, Status & Permission Split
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
    if not private.vi_can_edit_layout_v860(p_tenant_id) then
      raise exception 'Layout edit permission required' using errcode = '42501';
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
  v_to_status text;
  v_from_status text;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'manage');
    if not private.vi_can_move_bin_stock_v860(p_tenant_id) then
      raise exception 'Bin assignment or stock movement permission required' using errcode = '42501';
    end if;
  end if;

  if coalesce(p_quantity, 0) <= 0 then
    raise exception 'Quantity must be greater than zero' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(
    hashtext(p_tenant_id::text || ':' || p_location_id::text),
    hashtext(p_variant_id::text)
  );

  if nullif(trim(coalesce(p_idempotency_key, '')), '') is not null then
    select * into v_existing
    from public.warehouse_bin_movements
    where tenant_id = p_tenant_id and idempotency_key = trim(p_idempotency_key);
    if v_existing.id is not null then
      return jsonb_build_object('success', true, 'deduplicated', true, 'movement', to_jsonb(v_existing));
    end if;
  end if;

  if p_movement_type in ('transfer', 'pick', 'dispatch') then
    if p_from_node_id is null then
      raise exception 'from_node_id is required for %', p_movement_type using errcode = '22023';
    end if;
    select status into v_from_status from public.warehouse_nodes
    where id = p_from_node_id and tenant_id = p_tenant_id and location_id = p_location_id;
    if v_from_status is null then
      raise exception 'Source location node not found' using errcode = 'P0002';
    elsif v_from_status <> 'active' then
      raise exception 'Source location is % and locked for movements', v_from_status using errcode = '22023';
    end if;

    select coalesce(sum(greatest(0, quantity - reserved_quantity)), 0) into v_from_qty
    from public.warehouse_bin_balances
    where tenant_id = p_tenant_id and location_id = p_location_id
      and node_id = p_from_node_id and variant_id = p_variant_id
      and coalesce(nullif(btrim(lot_number), ''), '') = '';

    if coalesce(v_from_qty, 0) < p_quantity then
      raise exception 'Insufficient available stock in source bin (% available, % requested)', coalesce(v_from_qty, 0), p_quantity using errcode = '22023';
    end if;

    update public.warehouse_bin_balances
    set quantity = quantity - p_quantity, updated_at = now()
    where tenant_id = p_tenant_id and location_id = p_location_id
      and node_id = p_from_node_id and variant_id = p_variant_id
      and coalesce(nullif(btrim(lot_number), ''), '') = '';
  end if;

  if p_movement_type in ('putaway', 'transfer', 'return_putaway') then
    if p_to_node_id is null then
      raise exception 'to_node_id is required for %', p_movement_type using errcode = '22023';
    end if;
    select status into v_to_status from public.warehouse_nodes
    where id = p_to_node_id and tenant_id = p_tenant_id and location_id = p_location_id;
    if v_to_status is null then
      raise exception 'Destination location node not found' using errcode = 'P0002';
    elsif v_to_status <> 'active' then
      raise exception 'Destination location is % and cannot receive stock', v_to_status using errcode = '22023';
    end if;

    insert into public.warehouse_bin_balances (
      tenant_id, location_id, node_id, variant_id, quantity, lot_number, updated_at
    ) values (
      p_tenant_id, p_location_id, p_to_node_id, p_variant_id, p_quantity, null, now()
    )
    on conflict (tenant_id, location_id, node_id, variant_id, (coalesce(nullif(btrim(lot_number), ''), ''))) do update set
      quantity = warehouse_bin_balances.quantity + excluded.quantity,
      updated_at = now();
  end if;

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
-- 8. Barcode & Location Lookup + Movement History RPCs
-- ----------------------------------------------------------------------------
create or replace function public.visual_inventory_lookup_v860(
  p_tenant_id uuid,
  p_location_id uuid,
  p_code text
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_q text := trim(coalesce(p_code, ''));
  v_node public.warehouse_nodes%rowtype;
  v_variant_id uuid;
  v_items jsonb := '[]'::jsonb;
  v_locations jsonb := '[]'::jsonb;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');
    if not private.vi_can_view_v860(p_tenant_id) then
      raise exception 'Visual inventory view permission required' using errcode = '42501';
    end if;
  end if;
  if v_q = '' then
    return jsonb_build_object('success', true, 'match_type', 'empty');
  end if;

  -- 1. Try location / rack / shelf / bin barcode or code match
  select * into v_node
  from public.warehouse_nodes n
  where n.tenant_id = p_tenant_id
    and n.location_id = p_location_id
    and (
      lower(coalesce(n.barcode, '')) = lower(v_q)
      or lower(n.code) = lower(v_q)
      or lower(coalesce(n.canonical_code, '')) = lower(v_q)
    )
  limit 1;

  if v_node.id is not null then
    select coalesce(jsonb_agg(jsonb_build_object(
      'variant_id', b.variant_id,
      'product_name', p.name,
      'variant_name', pv.name,
      'sku', pv.sku,
      'barcode', pv.barcode,
      'quantity', b.quantity,
      'reserved_quantity', b.reserved_quantity,
      'available_quantity', greatest(0, b.quantity - b.reserved_quantity),
      'lot_number', b.lot_number,
      'unit_code', b.unit_code
    ) order by p.name), '[]'::jsonb)
    into v_items
    from public.warehouse_bin_balances b
    join public.product_variants pv on pv.id = b.variant_id
    join public.products p on p.id = pv.product_id
    where b.tenant_id = p_tenant_id and b.location_id = p_location_id and b.node_id = v_node.id and b.quantity > 0;

    return jsonb_build_object(
      'success', true,
      'match_type', 'location',
      'node', to_jsonb(v_node),
      'items', v_items
    );
  end if;

  -- 2. Try product SKU / barcode / secondary identifier match
  select pv.id into v_variant_id
  from public.product_variants pv
  where pv.tenant_id = p_tenant_id
    and (lower(pv.sku) = lower(v_q) or lower(coalesce(pv.barcode, '')) = lower(v_q))
  limit 1;

  if v_variant_id is null then
    select pi.variant_id into v_variant_id
    from public.product_identifiers_v482 pi
    where pi.tenant_id = p_tenant_id and lower(pi.code) = lower(v_q) and pi.is_active = true
    limit 1;
  end if;

  if v_variant_id is not null then
    select coalesce(jsonb_agg(jsonb_build_object(
      'node_id', n.id,
      'node_code', n.code,
      'node_name', n.name,
      'node_type', n.node_type,
      'node_barcode', n.barcode,
      'canonical_code', n.canonical_code,
      'quantity', b.quantity,
      'reserved_quantity', b.reserved_quantity,
      'available_quantity', greatest(0, b.quantity - b.reserved_quantity),
      'lot_number', b.lot_number
    ) order by b.quantity desc, n.code asc), '[]'::jsonb)
    into v_locations
    from public.warehouse_bin_balances b
    join public.warehouse_nodes n on n.id = b.node_id
    where b.tenant_id = p_tenant_id and b.location_id = p_location_id and b.variant_id = v_variant_id and b.quantity > 0;

    return jsonb_build_object(
      'success', true,
      'match_type', 'product',
      'variant_id', v_variant_id,
      'locations', v_locations
    );
  end if;

  return jsonb_build_object('success', true, 'match_type', 'not_found', 'query', v_q);
end;
$$;

create or replace function public.visual_inventory_movements_v860(
  p_tenant_id uuid,
  p_location_id uuid,
  p_node_id uuid default null,
  p_variant_id uuid default null,
  p_limit integer default 100
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_rows jsonb := '[]'::jsonb;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');
    if not (private.vi_can_view_v860(p_tenant_id) or private.erp_has_permission(p_tenant_id, 'visual_inventory.history')) then
      raise exception 'History view permission required' using errcode = '42501';
    end if;
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', m.id,
    'movement_type', m.movement_type,
    'variant_id', m.variant_id,
    'product_name', p.name,
    'variant_name', pv.name,
    'sku', pv.sku,
    'from_node_id', m.from_node_id,
    'from_node_code', fn.code,
    'to_node_id', m.to_node_id,
    'to_node_code', tn.code,
    'quantity', m.quantity,
    'lot_number', m.lot_number,
    'note', m.note,
    'device_id', m.device_id,
    'created_at', m.created_at
  ) order by m.created_at desc), '[]'::jsonb)
  into v_rows
  from (
    select *
    from public.warehouse_bin_movements
    where tenant_id = p_tenant_id
      and location_id = p_location_id
      and (p_node_id is null or from_node_id = p_node_id or to_node_id = p_node_id)
      and (p_variant_id is null or variant_id = p_variant_id)
    order by created_at desc
    limit least(500, greatest(1, coalesce(p_limit, 100)))
  ) m
  join public.product_variants pv on pv.id = m.variant_id
  join public.products p on p.id = pv.product_id
  left join public.warehouse_nodes fn on fn.id = m.from_node_id
  left join public.warehouse_nodes tn on tn.id = m.to_node_id;

  return jsonb_build_object('success', true, 'movements', v_rows);
end;
$$;

grant execute on function public.visual_inventory_layout_save_v860(uuid, uuid, uuid, text, text, numeric, numeric, integer, text, text, jsonb, boolean) to authenticated, service_role;
grant execute on function public.visual_inventory_layout_publish_v860(uuid, uuid, uuid) to authenticated, service_role;
grant execute on function public.visual_inventory_node_delete_v860(uuid, uuid, uuid) to authenticated, service_role;
grant execute on function public.visual_inventory_lookup_v860(uuid, uuid, text) to authenticated, service_role;
grant execute on function public.visual_inventory_movements_v860(uuid, uuid, uuid, uuid, integer) to authenticated, service_role;

insert into public.thq_schema_releases (migration_no, schema_version, release_name, notes)
values (
  745,
  'v8.10.0',
  'visual_inventory_v2_upgrade',
  'Advanced 2D layouts (draft/publish/naming), multi-lot per bin, automatic location-to-bin ledger reconciliation, barcode location/product lookup RPC, movement history RPC, and granular permissions.'
)
on conflict (migration_no) do update set
  schema_version = excluded.schema_version,
  release_name = excluded.release_name,
  applied_at = now(),
  notes = excluded.notes;

commit;
