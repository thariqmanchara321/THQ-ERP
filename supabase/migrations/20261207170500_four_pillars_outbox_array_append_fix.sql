-- Fix array_append in private.thq_emit_domain_event_v860 for visual_inventory events
begin;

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
    v_subs := array_append(v_subs, 'visual_inventory'::text);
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

commit;
