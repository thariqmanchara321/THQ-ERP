-- ============================================================================
-- Verification & Regression Suite: Phase 12.2.1 E2E Defect Fixes (#729 - #734)
-- ============================================================================
-- Non-destructive verification inside a rolled-back transaction block.
-- Covers DEF-001 through DEF-007 discovered during Butterfly Portal E2E testing:
--   DEF-001 (#729): subscription_plan_modules provisions 'attendance' with 'staff'
--   DEF-002 (#730): client-app devices allowed multi-branch supplier payments
--   DEF-003 (#731): credential_issue replaces prior credential without FK violation
--   DEF-004 (#732): inventory_intelligence_v830 queries goods_receipt_items_v484 (32 cols)
--   DEF-005 (#732): erp_intelligence_action_centre_v830 uses valid insight columns
--   DEF-006 (#733): audit_workspace_v703('journals') unambiguous source_type
--   DEF-007 (#734): list_business_simulations_v830 / save_business_simulation_v830 thq-api compat
-- ============================================================================

begin;

do $$
declare
  v_tenant_a uuid := gen_random_uuid();
  v_tenant_b uuid := gen_random_uuid();
  v_loc_a1 uuid := gen_random_uuid();
  v_owner_uid uuid := gen_random_uuid();
  v_membership_owner uuid := gen_random_uuid();
  v_role_owner uuid := gen_random_uuid();
  v_staff_1 uuid := gen_random_uuid();
  v_res jsonb;
  v_cred_1 uuid;
  v_cred_2 uuid;
  v_replaced_by uuid;
  v_cnt integer;
  v_err boolean := false;
begin
  -- DEF-001: Every subscription plan enabling 'staff' must also enable 'attendance'
  select count(*) into v_cnt
  from public.subscription_plan_modules s
  where s.module_key = 'staff'
    and not exists (
      select 1
      from public.subscription_plan_modules a
      where a.plan_id = s.plan_id
        and a.module_key = 'attendance'
    );
  assert v_cnt = 0, 'DEF-001 regression: subscription plan has staff without attendance';

  -- DEF-002: Both supplier payment RPCs allow non-POS client devices across accessible branches
  assert position('app_type' in pg_get_functiondef('public.supplier_payment_create_v490(uuid,uuid,uuid,date,numeric,text,jsonb,text,text,uuid)'::regprocedure)) > 0,
    'DEF-002 regression: supplier_payment_create_v490 missing app_type multi-branch check';
  assert position('app_type' in pg_get_functiondef('public.supplier_payment_party_v626(uuid,uuid,uuid,numeric,text,text,text,uuid,text)'::regprocedure)) > 0,
    'DEF-002 regression: supplier_payment_party_v626 missing app_type multi-branch check';

  -- Synthetic owner + tenant + branch for RPC behavioral verification
  insert into auth.users (id, instance_id, email, encrypted_password, email_confirmed_at, aud, role, created_at, updated_at)
  values (v_owner_uid, '00000000-0000-0000-0000-000000000000', 'e2e-reg-' || left(v_owner_uid::text, 6) || '@example.test', 'x', now(), 'authenticated', 'authenticated', now(), now());

  insert into public.tenants (id, name, slug, business_code, status)
  values
    (v_tenant_a, 'Reg A', 'reg-a-' || left(v_tenant_a::text, 6), 'REGA' || upper(left(v_tenant_a::text, 4)), 'active'),
    (v_tenant_b, 'Reg B', 'reg-b-' || left(v_tenant_b::text, 6), 'REGB' || upper(left(v_tenant_b::text, 4)), 'active');

  insert into public.business_locations (id, tenant_id, location_code, name, location_type, active)
  values (v_loc_a1, v_tenant_a, 'MAIN', 'Main Branch', 'store', true);

  insert into public.tenant_settings (tenant_id, currency_code, timezone, locale)
  values (v_tenant_a, 'INR', 'Asia/Kolkata', 'en_IN');

  insert into public.tenant_modules (tenant_id, module_key, enabled)
  values
    (v_tenant_a, 'staff', true),
    (v_tenant_a, 'attendance', true)
  on conflict (tenant_id, module_key) do update set enabled = excluded.enabled;

  insert into public.roles (id, tenant_id, key, name, is_system)
  values (v_role_owner, v_tenant_a, 'owner', 'Owner', true)
  on conflict do nothing;
  select id into v_role_owner from public.roles where tenant_id = v_tenant_a and key = 'owner' limit 1;

  insert into public.tenant_memberships (id, tenant_id, user_id, status)
  values (v_membership_owner, v_tenant_a, v_owner_uid, 'active');

  insert into public.user_roles (tenant_id, membership_id, role_id)
  values (v_tenant_a, v_membership_owner, v_role_owner);

  insert into public.staff_members_v630 (id, tenant_id, location_id, staff_code, name, wage_basis, base_rate, overtime_rate, active)
  values (v_staff_1, v_tenant_a, v_loc_a1, 'REG-E1', 'Regression Emp', 'daily', 800, 150, true);

  perform set_config('request.jwt.claims', json_build_object('sub', v_owner_uid::text, 'role', 'authenticated')::text, true);
  perform set_config('role', 'authenticated', true);

  -- DEF-003: Replace existing QR credential cleanly without replaced_by_id FK violation
  v_res := public.attendance_workspace_v840(
    v_tenant_a,
    'credential_issue',
    jsonb_build_object('staff_id', v_staff_1, 'credential_type', 'qr_badge', 'replace_existing', true),
    v_loc_a1
  );
  v_cred_1 := (v_res->>'credential_id')::uuid;
  assert v_cred_1 is not null, 'DEF-003 setup failed: initial credential id missing';

  v_res := public.attendance_workspace_v840(
    v_tenant_a,
    'credential_issue',
    jsonb_build_object('staff_id', v_staff_1, 'credential_type', 'qr_badge', 'replace_existing', true),
    v_loc_a1
  );
  v_cred_2 := (v_res->>'credential_id')::uuid;
  reset role;
  select replaced_by_id into v_replaced_by from public.attendance_credentials where id = v_cred_1;
  perform set_config('role', 'authenticated', true);
  assert v_cred_2 is not null and v_cred_2 <> v_cred_1 and v_replaced_by = v_cred_2,
    'DEF-003 regression: prior credential replaced_by_id must point cleanly to newly inserted credential';

  -- DEF-004: inventory_intelligence_v830 executes cleanly returning full 32-column schema
  select count(*) into v_cnt from public.inventory_intelligence_v830(v_tenant_a, null, 30, '', 50);
  assert v_cnt >= 0, 'DEF-004 regression: inventory_intelligence_v830 query failed';

  -- DEF-005: erp_intelligence_action_centre_v830 executes cleanly
  v_res := public.erp_intelligence_action_centre_v830(v_tenant_a, null::uuid, null::text, null::text, 'open'::text, null::text, ''::text, 50, 0);
  assert v_res is not null, 'DEF-005 regression: erp_intelligence_action_centre_v830 returned null';

  -- DEF-006: audit_workspace_v703 / audit_workspace_page_v703('journals') work both unfiltered and filtered by source_type
  v_res := public.audit_workspace_v703(v_tenant_a, 'journals'::text, (current_date - 30)::date, current_date);
  assert v_res is not null, 'DEF-006 regression: unfiltered journals failed';
  v_res := public.audit_workspace_page_v703(v_tenant_a, 'journals'::text, (current_date - 30)::date, current_date, null::uuid, ''::text, ''::text, ''::text, 'date'::text, true, 0, 20, 'sale'::text);
  assert v_res is not null, 'DEF-006 regression: filtered journals failed';

  -- DEF-007: save_business_simulation_v830 & list_business_simulations_v830 support both direct & thq-api signatures
  v_res := public.save_business_simulation_v830(
    p_tenant_id => v_tenant_a,
    p_simulation_category => 'pricing',
    p_scenario_name => 'Reg Sim API Style',
    p_parameters => '{"price_change_pct": 5}'::jsonb,
    p_simulation_results => '{"projected_margin": 32}'::jsonb,
    p_location_id => v_loc_a1,
    p_notes => 'thq-api style'
  );
  assert (v_res->>'success')::boolean = true, 'DEF-007 regression: thq-api style save failed';

  v_res := public.list_business_simulations_v830(v_tenant_a, 'pricing', v_loc_a1, 50);
  assert jsonb_array_length(v_res) = 1, 'DEF-007 regression: 4-arg list_business_simulations_v830 count mismatch';

  -- Tenant B isolation guard
  begin
    perform public.list_business_simulations_v830(v_tenant_b, null, null, 10);
    v_err := false;
  exception when others then
    v_err := true;
  end;
  assert v_err = true, 'DEF-007 regression: cross-tenant list_business_simulations_v830 must fail';

  raise notice 'ALL PHASE 12.2.1 E2E DEFECT REGRESSION ASSERTIONS (#729-#734) PASSED!';
end;
$$;

rollback;
