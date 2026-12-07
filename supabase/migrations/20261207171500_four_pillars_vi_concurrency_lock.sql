-- ============================================================================
-- Migration: 20261207171500_four_pillars_vi_concurrency_lock.sql
-- Purpose: Add per-(tenant, location, variant) advisory transaction lock to
--          visual_inventory_bin_allocate_v860 so concurrent multi-bin
--          putaways/transfers cannot race past location_stock_balances.quantity
--          under READ COMMITTED isolation.
-- Schema release: #744 (v8.9.1)
-- ============================================================================

begin;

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

  -- Serialize concurrent bin allocations/transfers for the same (tenant, location, variant)
  -- so SUM(warehouse_bin_balances.quantity) <= location_stock_balances.quantity holds strictly.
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

insert into public.thq_schema_releases (migration_no, schema_version, release_name, notes)
values (
  744,
  'v8.9.1',
  'four_pillars_vi_concurrency_lock',
  'Serialize concurrent bin allocations/transfers per (tenant, location, variant) via pg_advisory_xact_lock to enforce bin ceiling invariant under concurrency.'
)
on conflict (migration_no) do update set
  schema_version = excluded.schema_version,
  release_name = excluded.release_name,
  applied_at = now(),
  notes = excluded.notes;

commit;
