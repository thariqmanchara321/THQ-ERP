-- ============================================================================
-- Migration: 20261202181000_fix_business_simulation_list_and_save_v830.sql
-- Purpose: Fix DEF-007 discovered during live Chrome & Edge browser verification
--          where opening Operations Intelligence called thq-api
--          (resource='business-simulation', action='list') and failed HTTP 400
--          PGRST202 because list_business_simulations_v830 only accepted
--          (p_tenant_id, p_simulation_category) without p_location_id or p_limit.
--          Also aligns save_business_simulation_v830 parameter handling and adds
--          explicit tenant and location scope enforcement.
-- Schema release: #734 (v8.5.7)
-- ============================================================================

begin;

drop function if exists public.list_business_simulations_v830(uuid, text);
drop function if exists public.list_business_simulations_v830(uuid, text, uuid, integer);

create or replace function public.list_business_simulations_v830(
  p_tenant_id uuid,
  p_simulation_category text default null,
  p_location_id uuid default null,
  p_limit integer default 50
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_sims jsonb;
  v_limit integer := greatest(1, least(coalesce(p_limit, 50), 200));
begin
  if not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;

  if p_location_id is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');
  end if;

  select coalesce(jsonb_agg(row_to_json(sub)), '[]'::jsonb)
  into v_sims
  from (
    select s.*
    from public.erp_intelligence_simulations s
    where s.tenant_id = p_tenant_id
      and (p_simulation_category is null or s.simulation_category = p_simulation_category)
      and (p_location_id is null or s.location_id is null or s.location_id = p_location_id)
      and (
        s.location_id is null
        or private.erp_document_scope_allowed(p_tenant_id, s.location_id, p_location_id, 'view')
      )
    order by s.created_at desc
    limit v_limit
  ) sub;

  return v_sims;
end;
$$;

grant execute on function public.list_business_simulations_v830(uuid, text, uuid, integer)
  to authenticated, service_role;

drop function if exists public.save_business_simulation_v830(uuid, text, text, text, jsonb, jsonb, jsonb, uuid);

create or replace function public.save_business_simulation_v830(
  p_tenant_id uuid,
  p_simulation_category text,
  p_name text default null,
  p_description text default null,
  p_baseline jsonb default '{}'::jsonb,
  p_params jsonb default '{}'::jsonb,
  p_results jsonb default '{}'::jsonb,
  p_location_id uuid default null,
  p_scenario_name text default null,
  p_parameters jsonb default null,
  p_simulation_results jsonb default null,
  p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_id uuid;
  v_name text := nullif(trim(coalesce(p_name, p_scenario_name, '')), '');
  v_desc text := coalesce(p_description, p_notes);
  v_params jsonb := coalesce(p_parameters, p_params, '{}'::jsonb);
  v_results jsonb := coalesce(p_simulation_results, p_results, '{}'::jsonb);
begin
  if not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;

  if p_location_id is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'manage');
  end if;

  if v_name is null then
    raise exception 'Simulation name is required' using errcode = '22023';
  end if;

  insert into public.erp_intelligence_simulations (
    tenant_id,
    location_id,
    simulation_category,
    name,
    description,
    baseline_values,
    scenario_params,
    simulation_results,
    created_by
  ) values (
    p_tenant_id,
    p_location_id,
    p_simulation_category,
    v_name,
    v_desc,
    coalesce(p_baseline, '{}'::jsonb),
    v_params,
    v_results,
    auth.uid()
  ) returning id into v_id;

  return jsonb_build_object(
    'success', true,
    'simulation_id', v_id,
    'name', v_name,
    'category', p_simulation_category
  );
end;
$$;

grant execute on function public.save_business_simulation_v830(uuid, text, text, text, jsonb, jsonb, jsonb, uuid, text, jsonb, jsonb, text)
  to authenticated, service_role;

insert into public.thq_schema_releases (
  migration_no,
  schema_version,
  release_name,
  applied_at,
  notes
) values (
  734,
  'v8.5.7',
  'fix_business_simulation_list_and_save_v830',
  now(),
  'DEF-007 fix: Align list_business_simulations_v830 and save_business_simulation_v830 parameters with thq-api callers and enforce tenant/location access checks.'
)
on conflict (migration_no) do update set
  schema_version = excluded.schema_version,
  release_name = excluded.release_name,
  applied_at = now(),
  notes = excluded.notes;

commit;
