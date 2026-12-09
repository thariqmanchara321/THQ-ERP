-- ============================================================================
-- Verification & Regression Suite: Visual Inventory v2 Upgrade
-- Target: Isolated QA / Sandbox verification only (wrapped in ROLLBACK)
-- ============================================================================
begin;

do $$
declare
  v_tenant uuid := 'a659b6de-885d-44ed-9fa7-93eefa7d47d2';
  v_loc uuid := '296a7a42-067d-4213-9b1a-d1492458df6c';
  v_owner_uid uuid;
  v_boot jsonb;
  v_layout jsonb;
  v_n1 jsonb;
  v_n2 jsonb;
  v_lookup jsonb;
  v_mv jsonb;
  v_var uuid;
  v_on_hand numeric;
  v_caught boolean := false;
begin
  select tm.user_id into v_owner_uid
  from public.tenant_memberships tm
  where tm.tenant_id = v_tenant and tm.status = 'active'
  limit 1;

  if v_owner_uid is not null then
    perform set_config('request.jwt.claim.sub', v_owner_uid::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_owner_uid, 'role', 'authenticated')::text, true);
  end if;

  v_boot := public.visual_inventory_bootstrap_v860(v_tenant, v_loc);
  v_layout := public.visual_inventory_layout_save_v860(
    v_tenant, v_loc, null, 'QA Secondary Floor', 'warehouse', 1400, 900, 20, '', 'draft', null, false
  );
  assert (v_layout->'layout'->>'layout_status') = 'draft', 'Expected draft layout';

  v_layout := public.visual_inventory_layout_publish_v860(
    v_tenant, v_loc, (v_layout->'layout'->>'id')::uuid
  );
  assert (v_layout->'layout'->>'layout_status') = 'published', 'Expected published layout';

  v_n1 := public.visual_inventory_node_save_v860(
    v_tenant, v_loc, (v_layout->'layout'->>'id')::uuid, null, null,
    'shelf', 'WH01-Z01-A01-R01-S01', 'Shelf S01', 'LOC-TEST-S01', 100, 100, 140, 80, 100, 'UNITS', null, true, 'active'
  );
  v_n2 := public.visual_inventory_node_save_v860(
    v_tenant, v_loc, (v_layout->'layout'->>'id')::uuid, null, null,
    'bin', 'WH01-Z01-A01-R01-S01-B01', 'Bin B01', 'LOC-TEST-B01', 260, 100, 100, 70, 80, 'UNITS', null, false, 'active'
  );

  v_lookup := public.visual_inventory_lookup_v860(v_tenant, v_loc, 'LOC-TEST-B01');
  assert v_lookup->>'match_type' = 'location', 'Expected location barcode resolution';

  select variant_id, quantity into v_var, v_on_hand
  from public.location_stock_balances
  where tenant_id = v_tenant and location_id = v_loc and quantity >= 2
  limit 1;

  if v_var is not null then
    perform public.visual_inventory_bin_allocate_v860(
      v_tenant, v_loc, v_var, 1, 'putaway', (v_n1->'node'->>'id')::uuid, null, 'Putaway QA', null, 'VI-V2-QA-1'
    );
    -- Cannot delete non-empty bin
    v_caught := false;
    begin
      perform public.visual_inventory_node_delete_v860(v_tenant, v_loc, (v_n1->'node'->>'id')::uuid);
    exception when sqlstate '22023' then
      v_caught := true;
    end;
    assert v_caught, 'Expected SQLSTATE 22023 preventing deletion of non-empty node';

    -- Empty node can be deleted cleanly
    perform public.visual_inventory_node_delete_v860(v_tenant, v_loc, (v_n2->'node'->>'id')::uuid);

    v_mv := public.visual_inventory_movements_v860(v_tenant, v_loc, (v_n1->'node'->>'id')::uuid, v_var, 20);
    assert jsonb_array_length(v_mv->'movements') >= 1, 'Expected bin movement history entry';
  end if;

  raise notice 'Visual Inventory v2 SQL Verification PASSED.';
end $$;

rollback;
