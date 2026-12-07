-- ============================================================================
-- Migration: 20261130103000_attendance_admin_kiosk_oversight.sql
-- Mission: Platform Admin Oversight for Attendance Kiosks (apps/admin_panel)
-- Schema release: #724 (v8.4.3)
-- ============================================================================

begin;

create or replace function public.platform_attendance_kiosks_v840(
  p_tenant_id uuid,
  p_action text,
  p_data jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = public, private, extensions, pg_temp
as $$
declare
  v_id uuid := nullif(p_data->>'device_id', '')::uuid;
  v_loc uuid := nullif(p_data->>'location_id', '')::uuid;
  v_dev public.attendance_devices%rowtype;
  v_t public.tenants%rowtype;
  v_code text;
  v_dev_code text;
  v_name text;
begin
  if auth.uid() is null or not private.platform_v2_is_admin() then
    raise exception 'Platform administrator access required' using errcode = '42501';
  end if;

  select * into v_t from public.tenants where id = p_tenant_id;
  if not found then raise exception 'Business not found'; end if;

  if p_action = 'list' then
    return jsonb_build_object(
      'attendance_enabled', exists (
        select 1 from public.tenant_modules
        where tenant_id = p_tenant_id and module_key = 'attendance' and enabled = true
      ),
      'devices', coalesce((
        select jsonb_agg(
          to_jsonb(d) || jsonb_build_object(
            'location_name', l.name,
            'location_code', l.location_code,
            'capabilities', coalesce((
              select jsonb_agg(to_jsonb(c) order by c.method)
              from public.attendance_device_capabilities c
              where c.device_id = d.id and c.tenant_id = d.tenant_id
            ), '[]'::jsonb)
          ) order by d.created_at desc
        )
        from public.attendance_devices d
        join public.business_locations l on l.id = d.location_id
        where d.tenant_id = p_tenant_id
      ), '[]'::jsonb)
    );
  elsif p_action = 'create' then
    if v_loc is null or not exists (
      select 1 from public.business_locations where id = v_loc and tenant_id = p_tenant_id and active = true
    ) then
      raise exception 'Active location_id is required';
    end if;
    v_name := nullif(trim(coalesce(p_data->>'device_name', '')), '');
    if v_name is null then raise exception 'Kiosk name is required'; end if;

    v_id := gen_random_uuid();
    v_dev_code := coalesce(nullif(upper(trim(p_data->>'device_code')), ''), 'KIOSK-' || upper(substr(replace(v_id::text, '-', ''), 1, 6)));
    v_code := upper(substr(encode(extensions.gen_random_bytes(5), 'hex'), 1, 10));

    insert into public.attendance_devices (
      id, tenant_id, location_id, device_code, device_name, platform, status, config
    ) values (
      v_id, p_tenant_id, v_loc, v_dev_code, v_name, 'android', 'pending', coalesce(p_data->'config', '{}'::jsonb)
    );

    insert into public.attendance_device_credentials (
      tenant_id, device_id, activation_hash, activation_expires_at, active
    ) values (
      p_tenant_id, v_id, encode(extensions.digest(v_code, 'sha256'), 'hex'), now() + interval '14 days', true
    );

    perform private.attendance_audit_v840(p_tenant_id, 'attendance_device', v_id, 'admin.device.create', null, jsonb_build_object('device_code', v_dev_code, 'name', v_name), v_loc, null, v_id);

    return jsonb_build_object(
      'device_id', v_id,
      'device_code', v_dev_code,
      'business_code', v_t.business_code,
      'activation_code', v_code,
      'expires_at', now() + interval '14 days'
    );
  elsif p_action = 'issue_activation' then
    select * into v_dev from public.attendance_devices where tenant_id = p_tenant_id and id = v_id for update;
    if not found then raise exception 'Kiosk device not found'; end if;
    v_code := upper(substr(encode(extensions.gen_random_bytes(5), 'hex'), 1, 10));

    update public.attendance_device_credentials
    set active = false, revoked_at = now()
    where tenant_id = p_tenant_id and device_id = v_id and active = true;

    insert into public.attendance_device_credentials (
      tenant_id, device_id, activation_hash, activation_expires_at, active
    ) values (
      p_tenant_id, v_id, encode(extensions.digest(v_code, 'sha256'), 'hex'), now() + interval '14 days', true
    );
    update public.attendance_devices set status = 'pending', updated_at = now() where id = v_id;

    return jsonb_build_object(
      'device_id', v_id,
      'device_code', v_dev.device_code,
      'business_code', v_t.business_code,
      'activation_code', v_code,
      'expires_at', now() + interval '14 days'
    );
  elsif p_action = 'revoke' then
    select * into v_dev from public.attendance_devices where tenant_id = p_tenant_id and id = v_id for update;
    if not found then raise exception 'Kiosk device not found'; end if;
    update public.attendance_devices
    set status = 'revoked', revoked_at = now(), revoked_by = auth.uid(),
        revocation_reason = coalesce(nullif(trim(p_data->>'reason'), ''), 'Revoked by platform admin'),
        updated_at = now()
    where id = v_id;
    update public.attendance_device_credentials
    set active = false, revoked_at = now()
    where tenant_id = p_tenant_id and device_id = v_id and active = true;
    return jsonb_build_object('revoked', true, 'device_id', v_id);
  else
    raise exception 'Unknown admin kiosk action: %', p_action;
  end if;
end;
$$;

revoke all on function public.platform_attendance_kiosks_v840(uuid, text, jsonb) from public, anon;
grant execute on function public.platform_attendance_kiosks_v840(uuid, text, jsonb) to authenticated, service_role;

insert into public.thq_schema_releases (migration_no, schema_version, release_name, notes)
values (
  724,
  'v8.4.3',
  'attendance_admin_kiosk_oversight',
  'Platform admin RPC for managing Attendance Kiosks across businesses.'
)
on conflict (migration_no) do update set
  applied_at = now(),
  notes = excluded.notes;

commit;

notify pgrst, 'reload schema';
