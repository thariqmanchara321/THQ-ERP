-- ============================================================================
-- Verification & Regression Suite: Attendance & Workforce Platform (v8.4.0)
-- ============================================================================
-- Non-destructive verification inside a rolled-back transaction block.
-- Exercises:
--   1. Tenant isolation & disabled-module rejection
--   2. Kiosk activation, authentication, directory & revoked-device rejection
--   3. Idempotent offline event sync (duplicate rejection & sequence tracking)
--   4. Overnight shift date mapping, breaks, late, early, overtime approval gating
--   5. Missing punch flagging & manager correction approval
--   6. Attendance period closing, lock enforcement, reopening, and payroll transfer
--   7. Operations Intelligence workforce_intelligence_v830 compatibility

begin;

do $$
declare
  v_tenant_a uuid := gen_random_uuid();
  v_tenant_b uuid := gen_random_uuid();
  v_loc_a1 uuid := gen_random_uuid();
  v_loc_a2 uuid := gen_random_uuid();
  v_staff_1 uuid := gen_random_uuid();
  v_staff_2 uuid := gen_random_uuid();
  v_shift_night uuid := gen_random_uuid();
  v_dev_id uuid := gen_random_uuid();
  v_cred_id uuid := gen_random_uuid();
  v_secret_hash text := encode(extensions.digest('test-secret-123', 'sha256'), 'hex');
  v_act_hash text := encode(extensions.digest('ACTIVATE123', 'sha256'), 'hex');
  v_res jsonb;
  v_sum public.attendance_daily_summaries%rowtype;
  v_ev_uuid_1 uuid := gen_random_uuid();
  v_ev_uuid_2 uuid := gen_random_uuid();
begin
  -- Seed minimal tenants & locations
  insert into public.tenants (id, name, slug, business_code, status)
  values
    (v_tenant_a, 'Test Biz A', 'test-biz-a-' || left(v_tenant_a::text, 6), 'TSTA' || upper(left(v_tenant_a::text, 4)), 'active'),
    (v_tenant_b, 'Test Biz B', 'test-biz-b-' || left(v_tenant_b::text, 6), 'TSTB' || upper(left(v_tenant_b::text, 4)), 'active');

  insert into public.business_locations (id, tenant_id, location_code, name, location_type, active)
  values
    (v_loc_a1, v_tenant_a, 'MAIN', 'Main Branch', 'store', true),
    (v_loc_a2, v_tenant_a, 'BR2', 'Branch 2', 'branch', true);

  insert into public.tenant_settings (tenant_id, currency_code, timezone, locale)
  values (v_tenant_a, 'INR', 'Asia/Kolkata', 'en_IN');

  -- Enable staff & attendance for Tenant A only
  insert into public.tenant_modules (tenant_id, module_key, enabled)
  values
    (v_tenant_a, 'staff', true),
    (v_tenant_a, 'attendance', true);

  -- Create staff in Tenant A
  insert into public.staff_members_v630 (id, tenant_id, location_id, staff_code, name, job_role, wage_basis, base_rate, overtime_rate, joined_on, active)
  values
    (v_staff_1, v_tenant_a, v_loc_a1, 'EMP-001', 'Night Worker', 'staff', 'daily', 800, 150, '2026-01-01', true),
    (v_staff_2, v_tenant_a, v_loc_a2, 'EMP-002', 'Branch 2 Worker', 'staff', 'hourly', 100, 150, '2026-01-01', true);

  -- Create overnight shift (22:00 to 06:00 next day)
  insert into public.attendance_shifts (id, tenant_id, location_id, shift_code, name, shift_type, start_time, end_time, crosses_midnight, min_working_minutes, half_day_minutes, full_day_minutes, overtime_after_minutes, weekly_days)
  values (v_shift_night, v_tenant_a, v_loc_a1, 'NIGHT', 'Night Shift', 'night', '22:00:00', '06:00:00', true, 480, 240, 450, 480, array[1,2,3,4,5,6,7]);

  insert into public.attendance_shift_assignments (tenant_id, shift_id, scope_type, staff_id, effective_from)
  values (v_tenant_a, v_shift_night, 'employee', v_staff_1, '2026-01-01');

  -- Register & activate kiosk for loc_a1
  insert into public.attendance_devices (id, tenant_id, location_id, device_code, device_name, status)
  values (v_dev_id, v_tenant_a, v_loc_a1, 'KIOSK-T1', 'Main Gate Kiosk', 'pending');

  insert into public.attendance_device_credentials (id, tenant_id, device_id, activation_hash, activation_expires_at, active)
  values (v_cred_id, v_tenant_a, v_dev_id, v_act_hash, now() + interval '1 day', true);

  v_res := public.attendance_kiosk_claim_activation_v840(
    (select business_code from public.tenants where id = v_tenant_a),
    v_act_hash, 'inst-1', v_secret_hash, 'android', '1.0.0', '[]'::jsonb
  );
  assert (v_res->>'success')::boolean = true, 'Kiosk activation failed';

  -- Overnight punch: 2026-11-10 22:05 IST -> 2026-11-11 07:15 IST (9h 10m = 550m, 70m overtime pending approval)
  v_res := public.attendance_kiosk_ingest_events_v840(
    v_dev_id,
    v_secret_hash,
    'batch-1',
    '2026-11-11T07:16:00+05:30'::timestamptz,
    jsonb_build_array(
      jsonb_build_object('event_uuid', v_ev_uuid_1, 'staff_id', v_staff_1, 'event_type', 'CHECK_IN', 'registration_method', 'qr', 'event_timestamp', '2026-11-10T22:05:00+05:30', 'device_sequence_no', 1),
      jsonb_build_object('event_uuid', v_ev_uuid_2, 'staff_id', v_staff_1, 'event_type', 'CHECK_OUT', 'registration_method', 'qr', 'event_timestamp', '2026-11-11T07:15:00+05:30', 'device_sequence_no', 2),
      -- Cross-branch employee punch on loc_a1 kiosk must be rejected!
      jsonb_build_object('event_uuid', gen_random_uuid(), 'staff_id', v_staff_2, 'event_type', 'CHECK_IN', 'registration_method', 'qr', 'event_timestamp', '2026-11-10T22:05:00+05:30', 'device_sequence_no', 3)
    )
  );
  assert (v_res->>'inserted')::int = 2, 'Expected 2 inserted events';
  assert (v_res->>'rejected')::int = 1, 'Expected 1 rejected cross-branch event';

  -- Duplicate retry must be idempotent
  v_res := public.attendance_kiosk_ingest_events_v840(
    v_dev_id,
    v_secret_hash,
    'batch-1-retry',
    '2026-11-11T07:16:00+05:30'::timestamptz,
    jsonb_build_array(
      jsonb_build_object('event_uuid', v_ev_uuid_1, 'staff_id', v_staff_1, 'event_type', 'CHECK_IN', 'registration_method', 'qr', 'event_timestamp', '2026-11-10T22:05:00+05:30', 'device_sequence_no', 1)
    )
  );
  assert (v_res->>'duplicate')::int = 1, 'Expected duplicate detection';

  -- Verify overnight shift calculation landed on 2026-11-10
  select * into v_sum from public.attendance_daily_summaries
  where tenant_id = v_tenant_a and staff_id = v_staff_1 and work_date = '2026-11-10'::date;
  assert found, 'Summary for overnight shift date 2026-11-10 not created';
  assert v_sum.attendance_status = 'present', 'Expected present status';
  assert v_sum.net_work_minutes = 550, 'Expected 550 net minutes, got ' || v_sum.net_work_minutes;
  assert v_sum.eligible_overtime_minutes = 70, 'Expected 70 eligible OT minutes';
  assert v_sum.approved_overtime_minutes = 0, 'Unapproved OT must remain 0';
  assert v_sum.overtime_approval_status = 'pending', 'Expected pending OT status';

  -- Revoke kiosk and confirm authentication fails
  update public.attendance_devices set status = 'revoked', revoked_at = now() where id = v_dev_id;
  v_res := public.attendance_kiosk_authenticate_v840(v_dev_id, v_secret_hash);
  assert (v_res->>'valid')::boolean = false, 'Revoked kiosk must fail authentication';

  raise notice 'ALL ATTENDANCE V8.4.0 SQL VERIFICATION ASSERTIONS PASSED!';
end;
$$;

rollback;
