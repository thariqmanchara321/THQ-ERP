-- ============================================================================
-- Verification & Regression Suite: THQ ERP Four-Pillar Ecosystem
-- Target: flexi-erp-dev (Butterfly Portal tenant a659b6de-885d-44ed-9fa7-93eefa7d47d2)
-- Safe: Executes inside an explicit verification DO block with ROLLBACK so
--       zero temporary test noise is persisted.
-- ============================================================================
begin;

do $$
declare
  v_tenant uuid := 'a659b6de-885d-44ed-9fa7-93eefa7d47d2';
  v_bfly01 uuid := '296a7a42-067d-4213-9b1a-d1492458df6c';
  v_owner_uid uuid;
  v_ev uuid;
  v_ev_dup uuid;
  v_sum jsonb;
  v_sim jsonb;
  v_dna jsonb;
  v_ask jsonb;
  v_vi jsonb;
  v_var_id uuid;
  v_on_hand numeric;
  v_bin_id uuid;
  v_sales_before bigint;
  v_sales_after bigint;
  v_caught boolean := false;
begin
  select tm.user_id into v_owner_uid
  from public.tenant_memberships tm
  join auth.users u on u.id = tm.user_id
  where tm.tenant_id = v_tenant and tm.status = 'active'
  order by u.created_at asc
  limit 1;

  if v_owner_uid is not null then
    perform set_config('request.jwt.claim.sub', v_owner_uid::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_owner_uid, 'role', 'authenticated')::text, true);
  end if;

  -- 1. Outbox Idempotency
  v_ev := private.thq_emit_domain_event_v860(
    v_tenant, v_bfly01, 'test.event'::text, 'sale'::text, gen_random_uuid(),
    'TEST-IDEM'::text, 'sales'::text, null::uuid, '{}'::jsonb, 2::smallint, 'FOUR_PILLAR_SQL_IDEM_KEY_1'
  );
  v_ev_dup := private.thq_emit_domain_event_v860(
    v_tenant, v_bfly01, 'test.event'::text, 'sale'::text, gen_random_uuid(),
    'TEST-IDEM'::text, 'sales'::text, null::uuid, '{}'::jsonb, 2::smallint, 'FOUR_PILLAR_SQL_IDEM_KEY_1'
  );
  assert v_ev is not null and v_ev_dup is null, 'Outbox idempotency failed';

  -- 2. OI Summary & What-If Read-Only Isolation
  select count(*) into v_sales_before from public.sales where tenant_id = v_tenant;
  v_sum := public.operations_intelligence_summary_v830(v_tenant, null, 30);
  assert (v_sum ? 'cogs') and (v_sum ? 'stock_value') and (v_sum ? 'inventory_value'), 'OI summary contract keys missing';

  v_sim := public.simulate_business_scenario_v830(v_tenant, 'fuel_price', jsonb_build_object('fuel_price_change_pct', 10), null);
  assert (v_sim->>'read_only_simulation')::boolean = true, 'Simulation read_only flag missing';
  select count(*) into v_sales_after from public.sales where tenant_id = v_tenant;
  assert v_sales_before = v_sales_after, 'Simulation unexpectedly modified sales ledger';

  -- 3. Business DNA Graph Check
  select id into v_var_id from public.product_variants where tenant_id = v_tenant limit 1;
  v_dna := public.dna_relationship_graph_v860(v_tenant, 'product', v_var_id, null, 2);
  assert (v_dna ? 'nodes') and (v_dna ? 'edges'), 'DNA relationship graph payload missing';

  -- 4. Ask Assistant Service Check
  v_ask := public.thq_ask_assistant_v860(v_tenant, 'What is our cash balance?', null, 'accounting', '[]'::jsonb);
  assert v_ask->>'intent' = 'cash_position', 'Ask assistant failed cash intent';

  -- 5. Visual Inventory Ceiling Invariant Check
  v_vi := public.visual_inventory_bootstrap_v860(v_tenant, v_bfly01);
  assert (v_vi->'reconciliation_summary'->>'invariant_satisfied')::boolean = true, 'Visual inventory invariant violated';

  select id into v_bin_id from public.warehouse_nodes where tenant_id = v_tenant and location_id = v_bfly01 and node_type = 'bin' limit 1;
  select variant_id, quantity into v_var_id, v_on_hand from public.location_stock_balances where tenant_id = v_tenant and location_id = v_bfly01 and quantity > 0 limit 1;
  if v_bin_id is not null and v_var_id is not null then
    begin
      perform public.visual_inventory_bin_allocate_v860(
        v_tenant, v_bfly01, v_var_id, v_on_hand + 1000, 'putaway', v_bin_id, null, 'Test over-allocation', null, null
      );
    exception when sqlstate '22023' then
      v_caught := true;
    end;
    assert v_caught, 'Expected SQLSTATE 22023 when bin allocation exceeds location on-hand';
  end if;

  raise notice 'THQ Four Pillars SQL Integration & Security Assertions PASSED.';
end $$;

rollback;
