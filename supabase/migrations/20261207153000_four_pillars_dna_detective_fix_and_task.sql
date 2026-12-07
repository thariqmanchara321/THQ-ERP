-- ============================================================================
-- Migration: 20261207153000_four_pillars_dna_detective_fix_and_task.sql
-- Purpose: Fix dna_data_detective_scan_v860 to match product_variants.id ->
--          gst_product_tax_profiles_v520.variant_id (active = true), and add
--          dna_data_detective_create_task_v860 linking detected quality issues
--          to authorized business_tasks without mutating historical records.
-- Schema release: #738 (v8.6.3)
-- ============================================================================

begin;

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

  -- 1. Active variants missing an active GST tax profile
  insert into public.dna_data_quality_issues (tenant_id, issue_code, severity, entity_type, entity_id, entity_ref, title, description, recommended_action, dedup_key)
  select pv.tenant_id, 'MISSING_GST_PROFILE', 'medium', 'product_variant', pv.id, coalesce(pv.sku, p.tracking_code, p.name),
    'Missing GST tax profile: ' || p.name || case when coalesce(pv.name,'') <> '' and pv.name <> p.name then ' · ' || pv.name else '' end,
    'Variant lacks an active gst_product_tax_profiles_v520 classification (HSN/SAC), blocking GST invoice calculation.',
    'Open Product GST Profile and validate HSN/SAC tax classification.',
    'MISSING_GST_PROFILE:' || pv.id::text
  from public.product_variants pv
  join public.products p on p.id = pv.product_id
  where pv.tenant_id = p_tenant_id
    and coalesce(pv.status,'active') = 'active'
    and coalesce(p.status,'active') = 'active'
    and not exists (
      select 1 from public.gst_product_tax_profiles_v520 gp
      where gp.tenant_id = pv.tenant_id and gp.variant_id = pv.id and gp.active = true
    )
  on conflict (tenant_id, dedup_key) do update set
    updated_at = now(),
    status = case when dna_data_quality_issues.status = 'resolved' then 'open' else dna_data_quality_issues.status end;

  -- Mark resolved where profile now exists
  update public.dna_data_quality_issues d
  set status = 'resolved', resolved_at = now(), updated_at = now()
  where d.tenant_id = p_tenant_id
    and d.issue_code = 'MISSING_GST_PROFILE'
    and d.status in ('open','acknowledged','task_created')
    and exists (
      select 1 from public.gst_product_tax_profiles_v520 gp
      where gp.tenant_id = p_tenant_id and gp.variant_id = d.entity_id and gp.active = true
    );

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

create or replace function public.dna_data_detective_create_task_v860(
  p_tenant_id uuid,
  p_issue_id uuid,
  p_assigned_to uuid default null,
  p_due_at timestamptz default null
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_iss public.dna_data_quality_issues%rowtype;
  v_task_id uuid;
begin
  if not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if not (private.erp_user_is_owner(p_tenant_id) or private.erp_has_permission(p_tenant_id, 'tasks.manage') or private.erp_has_permission(p_tenant_id, 'audit.manage')) then
    raise exception 'Permission required to create remediation task' using errcode = '42501';
  end if;

  select * into v_iss from public.dna_data_quality_issues where id = p_issue_id and tenant_id = p_tenant_id for update;
  if not found then
    raise exception 'Data quality issue not found' using errcode = 'P0002';
  end if;
  if v_iss.task_id is not null then
    return jsonb_build_object('success', true, 'task_id', v_iss.task_id, 'already_created', true);
  end if;

  insert into public.business_tasks (
    tenant_id, location_id, title, description, priority, status,
    assigned_to, due_at, entity_type, entity_id, created_by, metadata
  ) values (
    p_tenant_id,
    v_iss.location_id,
    v_iss.title,
    v_iss.description || E'\n\nRecommended: ' || v_iss.recommended_action,
    case v_iss.severity when 'critical' then 'urgent' when 'high' then 'high' else 'normal' end,
    'open',
    coalesce(p_assigned_to, auth.uid()),
    coalesce(p_due_at, now() + interval '2 days'),
    v_iss.entity_type,
    v_iss.entity_id,
    auth.uid(),
    jsonb_build_object('source', 'dna_data_detective', 'issue_id', v_iss.id, 'issue_code', v_iss.issue_code)
  ) returning id into v_task_id;

  update public.dna_data_quality_issues
  set status = 'task_created', task_id = v_task_id, updated_at = now()
  where id = v_iss.id;

  return jsonb_build_object('success', true, 'task_id', v_task_id, 'issue_id', v_iss.id);
end;
$$;

grant execute on function public.dna_data_detective_create_task_v860(uuid, uuid, uuid, timestamptz) to authenticated, service_role;
revoke all on function public.dna_data_detective_create_task_v860(uuid, uuid, uuid, timestamptz) from public, anon;

insert into public.thq_schema_releases (migration_no, schema_version, release_name, notes)
values (
  738,
  'v8.6.3',
  'four_pillars_dna_detective_fix_and_task',
  'Align dna_data_detective_scan_v860 with gst_product_tax_profiles_v520.variant_id and add dna_data_detective_create_task_v860 authorized task handoff.'
)
on conflict (migration_no) do update set
  schema_version = excluded.schema_version,
  release_name = excluded.release_name,
  applied_at = now(),
  notes = excluded.notes;

commit;
