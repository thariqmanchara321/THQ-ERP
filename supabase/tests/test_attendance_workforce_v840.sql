-- ============================================================================
-- Verification & Regression Suite: Attendance & Workforce Platform (v8.4.4)
-- ============================================================================
-- Non-destructive verification inside a rolled-back transaction block.
-- Exercises:
--   1. Tenant isolation & disabled-module rejection
--   2. Kiosk activation, authentication, QR signing_secret scoping & revocation
--   3. Chronological offline sync, clock-drift warning & duplicate idempotency
--   4. Overnight shift, break deduction, split/flexible shifts & joined_on guard
--   5. Employee self-service (mobile punch block, leave/correction requests)
--   6. Manager correction, leave & overtime approvals + recalculate
--   7. Closing (no duplicate rows, lock protection, reopen, idempotent payroll)
--   8. Operations Intelligence workforce_intelligence_v830 compatibility

begin;

do $$
declare
  v_tenant_a uuid := gen_random_uuid();
  v_tenant_b uuid := gen_random_uuid();
  v_loc_a1 uuid := gen_random_uuid();
  v_loc_a2 uuid := gen_random_uuid();
  v_owner_uid uuid := gen_random_uuid();
  v_emp_uid uuid := gen_random_uuid();
  v_mgr_uid uuid := gen_random_uuid();
  v_membership_owner uuid := gen_random_uuid();
  v_membership_emp uuid := gen_random_uuid();
  v_membership_mgr uuid := gen_random_uuid();
  v_role_owner uuid := gen_random_uuid();
  v_role_emp uuid := gen_random_uuid();
  v_role_mgr uuid := gen_random_uuid();
  v_staff_1 uuid := gen_random_uuid();
  v_staff_2 uuid := gen_random_uuid();
  v_staff_3 uuid := gen_random_uuid();
  v_shift_night uuid := gen_random_uuid();
  v_shift_split uuid := gen_random_uuid();
  v_dev_id uuid := gen_random_uuid();
  v_cred_id uuid := gen_random_uuid();
  v_secret_hash text := encode(extensions.digest('test-secret-123', 'sha256'), 'hex');
  v_act_hash text := encode(extensions.digest('ACTIVATE123', 'sha256'), 'hex');
  v_res jsonb;
  v_sum public.attendance_daily_summaries%rowtype;
  v_ev_uuid_1 uuid := gen_random_uuid();
  v_ev_uuid_2 uuid := gen_random_uuid();
  v_lt_id uuid;
  v_corr_id uuid;
  v_period_id uuid;
  v_period_2_id uuid;
  v_cnt integer;
  v_err boolean := false;
begin
  -- Synthetic auth users (rolled back cleanly)
  insert into auth.users (id, instance_id, email, encrypted_password, email_confirmed_at, aud, role, created_at, updated_at)
  values
    (v_owner_uid, '00000000-0000-0000-0000-000000000000', 'att-owner-' || left(v_owner_uid::text, 6) || '@example.test', 'x', now(), 'authenticated', 'authenticated', now(), now()),
    (v_emp_uid, '00000000-0000-0000-0000-000000000000', 'att-emp-' || left(v_emp_uid::text, 6) || '@example.test', 'x', now(), 'authenticated', 'authenticated', now(), now()),
    (v_mgr_uid, '00000000-0000-0000-0000-000000000000', 'att-mgr-' || left(v_mgr_uid::text, 6) || '@example.test', 'x', now(), 'authenticated', 'authenticated', now(), now());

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

  -- Roles & memberships in Tenant A
  insert into public.roles (id, tenant_id, key, name, is_system)
  values
    (v_role_owner, v_tenant_a, 'owner', 'Owner', true),
    (v_role_emp, v_tenant_a, 'employee', 'Employee', true),
    (v_role_mgr, v_tenant_a, 'manual_entry_clerk', 'Manual Entry Clerk', false)
  on conflict do nothing;

  select id into v_role_owner from public.roles where tenant_id = v_tenant_a and key = 'owner' limit 1;
  select id into v_role_emp from public.roles where tenant_id = v_tenant_a and key = 'employee' limit 1;
  select id into v_role_mgr from public.roles where tenant_id = v_tenant_a and key = 'manual_entry_clerk' limit 1;

  insert into public.role_permissions (role_id, permission_key)
  values
    (v_role_mgr, 'attendance.view'),
    (v_role_mgr, 'attendance.manual_create'),
    (v_role_mgr, 'attendance.reports_view')
  on conflict do nothing;

  insert into public.tenant_memberships (id, tenant_id, user_id, status)
  values
    (v_membership_owner, v_tenant_a, v_owner_uid, 'active'),
    (v_membership_emp, v_tenant_a, v_emp_uid, 'active'),
    (v_membership_mgr, v_tenant_a, v_mgr_uid, 'active');

  insert into public.user_roles (tenant_id, membership_id, role_id)
  values
    (v_tenant_a, v_membership_owner, v_role_owner),
    (v_tenant_a, v_membership_emp, v_role_emp),
    (v_tenant_a, v_membership_mgr, v_role_mgr);

  insert into public.business_user_location_access (tenant_id, user_id, location_id, access_level)
  values (v_tenant_a, v_mgr_uid, v_loc_a1, 'operate')
  on conflict do nothing;

  -- Enable staff & attendance for Tenant A only (Tenant B stays disabled)
  insert into public.tenant_modules (tenant_id, module_key, enabled)
  values
    (v_tenant_a, 'staff', true),
    (v_tenant_a, 'attendance', true);

  -- Act as Tenant A owner
  perform set_config('request.jwt.claim.sub', v_owner_uid::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_owner_uid::text, 'role', 'authenticated')::text, true);

  -- 1. Verify disabled module rejection for Tenant B
  begin
    perform public.attendance_workspace_v840(v_tenant_b, 'dashboard', '{}'::jsonb, null);
    v_err := false;
  exception when others then
    v_err := true;
  end;
  assert v_err = true, 'Expected disabled/unauthorized Tenant B access to fail';

  -- Create staff in Tenant A
  insert into public.staff_members_v630 (id, tenant_id, location_id, user_id, staff_code, name, job_role, wage_basis, base_rate, overtime_rate, joined_on, active)
  values
    (v_staff_1, v_tenant_a, v_loc_a1, v_emp_uid, 'EMP-001', 'Night Worker', 'staff', 'daily', 800, 150, '2026-11-05', true),
    (v_staff_2, v_tenant_a, v_loc_a2, null, 'EMP-002', 'Branch 2 Worker', 'staff', 'hourly', 100, 150, '2026-11-01', true),
    (v_staff_3, v_tenant_a, v_loc_a1, null, 'EMP-003', 'Day Break Worker', 'staff', 'daily', 600, 100, '2026-11-05', true);

  -- Configure strict policy (300s clock drift limit)
  perform public.attendance_workspace_v840(
    v_tenant_a,
    'policy_save',
    jsonb_build_object(
      'policy_name', 'Strict Pilot Policy',
      'grace_late_minutes', 10,
      'half_day_threshold_minutes', 240,
      'full_day_threshold_minutes', 450,
      'overtime_threshold_minutes', 480,
      'overtime_requires_approval', true,
      'max_clock_drift_seconds', 300,
      'is_default', true
    ),
    v_loc_a1
  );

  -- Create overnight shift (22:00 to 06:00 next day) & split shift (09:00-13:00 / 14:00-18:00)
  insert into public.attendance_shifts (id, tenant_id, location_id, shift_code, name, shift_type, start_time, end_time, crosses_midnight, min_working_minutes, half_day_minutes, full_day_minutes, overtime_after_minutes, weekly_days)
  values (v_shift_night, v_tenant_a, v_loc_a1, 'NIGHT', 'Night Shift', 'night', '22:00:00', '06:00:00', true, 480, 240, 450, 480, array[1,2,3,4,5,6,7]);

  insert into public.attendance_shifts (id, tenant_id, location_id, shift_code, name, shift_type, start_time, end_time, split_start_time, split_end_time, min_working_minutes, half_day_minutes, full_day_minutes, overtime_after_minutes, weekly_days)
  values (v_shift_split, v_tenant_a, v_loc_a1, 'SPLIT', 'Split Retail', 'split', '09:00:00', '13:00:00', '14:00:00', '18:00:00', 480, 240, 450, 480, array[1,2,3,4,5,6,7]);

  insert into public.attendance_shift_assignments (tenant_id, shift_id, scope_type, staff_id, effective_from)
  values
    (v_tenant_a, v_shift_night, 'employee', v_staff_1, '2026-11-01'),
    (v_tenant_a, v_shift_split, 'employee', v_staff_3, '2026-11-01');

  -- 2. Issue QR credential & verify signing_secret scoping
  v_res := public.attendance_workspace_v840(
    v_tenant_a,
    'credential_issue',
    jsonb_build_object('staff_id', v_staff_1, 'credential_type', 'qr_badge', 'credential_identifier', 'QR-EMP1', 'offline_allowed', true),
    v_loc_a1
  );
  assert coalesce(v_res->>'raw_token', '') <> '', 'Expected raw_token on QR issuance';

  -- Workspace credentials_list & employee_detail MUST NOT expose signing_secret
  v_res := public.attendance_workspace_v840(v_tenant_a, 'credentials_list', '{}'::jsonb, v_loc_a1);
  assert (coalesce((
    select bool_or(cr ? 'signing_secret')
    from jsonb_array_elements(v_res->'staff') st
    cross join jsonb_array_elements(st->'credentials') cr
  ), false) = false), 'Workspace credentials_list leaked signing_secret!';

  v_res := public.attendance_workspace_v840(v_tenant_a, 'employee_detail', jsonb_build_object('staff_id', v_staff_1), v_loc_a1);
  assert (coalesce((
    select bool_or(cr ? 'signing_secret')
    from jsonb_array_elements(v_res->'credentials') cr
  ), false) = false), 'Workspace employee_detail leaked signing_secret!';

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

  -- Kiosk directory MUST include signing_secret for offline HMAC QR verification
  v_res := public.attendance_kiosk_directory_v840(v_dev_id, v_secret_hash);
  assert coalesce((((v_res->'credentials')->0)->>'signing_secret'), '') <> '', 'Kiosk directory missing signing_secret';

  -- 3. Chronological normalization (send CHECK_OUT first, CHECK_IN second), break handling, clock drift & cross-branch guard
  v_res := public.attendance_kiosk_ingest_events_v840(
    v_dev_id,
    v_secret_hash,
    'batch-1',
    '2026-11-11T07:35:00+05:30'::timestamptz, -- >300s after event_timestamp triggers clock_drift_exceeded flag on last event
    jsonb_build_array(
      jsonb_build_object('event_uuid', v_ev_uuid_2, 'staff_id', v_staff_1, 'event_type', 'CHECK_OUT', 'registration_method', 'qr', 'event_timestamp', '2026-11-11T07:15:00+05:30', 'device_sequence_no', 2),
      jsonb_build_object('event_uuid', v_ev_uuid_1, 'staff_id', v_staff_1, 'event_type', 'CHECK_IN', 'registration_method', 'qr', 'event_timestamp', '2026-11-10T22:05:00+05:30', 'device_sequence_no', 1),
      -- Staff 3 normal day + 30m break (09:00 -> 12:00 break -> 12:30 -> 17:30 => 480 net mins)
      jsonb_build_object('event_uuid', gen_random_uuid(), 'staff_id', v_staff_3, 'event_type', 'CHECK_IN', 'registration_method', 'qr', 'event_timestamp', '2026-11-10T09:00:00+05:30', 'device_sequence_no', 3),
      jsonb_build_object('event_uuid', gen_random_uuid(), 'staff_id', v_staff_3, 'event_type', 'BREAK_START', 'registration_method', 'qr', 'event_timestamp', '2026-11-10T12:00:00+05:30', 'device_sequence_no', 4),
      jsonb_build_object('event_uuid', gen_random_uuid(), 'staff_id', v_staff_3, 'event_type', 'BREAK_END', 'registration_method', 'qr', 'event_timestamp', '2026-11-10T12:30:00+05:30', 'device_sequence_no', 5),
      jsonb_build_object('event_uuid', gen_random_uuid(), 'staff_id', v_staff_3, 'event_type', 'CHECK_OUT', 'registration_method', 'qr', 'event_timestamp', '2026-11-10T17:30:00+05:30', 'device_sequence_no', 6),
      -- Staff 3 missing punch day on 2026-11-11
      jsonb_build_object('event_uuid', gen_random_uuid(), 'staff_id', v_staff_3, 'event_type', 'CHECK_IN', 'registration_method', 'qr', 'event_timestamp', '2026-11-11T09:05:00+05:30', 'device_sequence_no', 7),
      -- Cross-branch employee punch on loc_a1 kiosk must be rejected!
      jsonb_build_object('event_uuid', gen_random_uuid(), 'staff_id', v_staff_2, 'event_type', 'CHECK_IN', 'registration_method', 'qr', 'event_timestamp', '2026-11-10T22:05:00+05:30', 'device_sequence_no', 8)
    )
  );
  assert (v_res->>'inserted')::int = 7, 'Expected 7 inserted events';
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

  -- Verify clock_drift_exceeded flag on event 1 (submitted 9+ hrs after 22:05)
  select count(*) into v_cnt from public.attendance_events
  where tenant_id = v_tenant_a and event_uuid = v_ev_uuid_1 and coalesce((audit_metadata->>'clock_drift_exceeded')::boolean, false) = true;
  assert v_cnt = 1, 'Expected clock_drift_exceeded flag on large clock-skew punch';

  -- 4. Verify overnight calculation + break deduction + joined_on pre-join guard
  select * into v_sum from public.attendance_daily_summaries
  where tenant_id = v_tenant_a and staff_id = v_staff_1 and work_date = '2026-11-10'::date;
  assert found, 'Summary for overnight shift date 2026-11-10 not created';
  assert v_sum.attendance_status = 'present', 'Expected present status';
  assert v_sum.net_work_minutes = 550, 'Expected 550 net minutes, got ' || v_sum.net_work_minutes;
  assert v_sum.eligible_overtime_minutes = 70, 'Expected 70 eligible OT minutes';
  assert v_sum.approved_overtime_minutes = 0, 'Unapproved OT must remain 0';
  assert v_sum.overtime_approval_status = 'pending', 'Expected pending OT status';

  -- Staff 3: 510 gross - 30 break = 480 net mins
  select * into v_sum from public.attendance_daily_summaries
  where tenant_id = v_tenant_a and staff_id = v_staff_3 and work_date = '2026-11-10'::date;
  assert v_sum.break_minutes = 30 and v_sum.net_work_minutes = 480, 'Expected 30m break and 480m net work';

  -- Staff 3 missing punch on 2026-11-11
  select * into v_sum from public.attendance_daily_summaries
  where tenant_id = v_tenant_a and staff_id = v_staff_3 and work_date = '2026-11-11'::date;
  assert v_sum.attendance_status = 'missing_punch' and coalesce(v_sum.missing_punch_type, '') <> '', 'Expected missing_punch on 2026-11-11';

  -- Pre-join employment guard: recalculate range starting 2026-11-01 (staff_1 & staff_3 joined_on 2026-11-05)
  perform public.attendance_workspace_v840(
    v_tenant_a, 'recalculate_range', jsonb_build_object('from', '2026-11-01', 'to', '2026-11-11'), v_loc_a1
  );
  select count(*) into v_cnt from public.attendance_daily_summaries
  where tenant_id = v_tenant_a and staff_id = v_staff_1 and work_date < '2026-11-05'::date and payable_day_fraction > 0;
  assert v_cnt = 0, 'Pre-join dates must never receive payable_day_fraction > 0';

  -- 5. Employee mobile self-service: block check-in, allow overview, leave & correction request
  v_res := public.attendance_workspace_v840(
    v_tenant_a, 'leave_type_save',
    jsonb_build_object('code', 'CL', 'name', 'Casual Leave', 'annual_allowance', 12, 'is_paid', true),
    null
  );
  v_lt_id := (v_res->>'id')::uuid;

  perform set_config('request.jwt.claim.sub', v_emp_uid::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_emp_uid::text, 'role', 'authenticated')::text, true);

  begin
    perform public.attendance_self_service_v840(v_tenant_a, 'check_in', '{}'::jsonb);
    v_err := false;
  exception when others then
    v_err := true;
  end;
  assert v_err = true, 'Direct mobile self-service check-in must be rejected under kiosk-only policy';

  v_res := public.attendance_self_service_v840(v_tenant_a, 'overview', jsonb_build_object('from', '2026-11-05', 'to', '2026-11-11'));
  assert coalesce(v_res->'employee'->>'id', '') = v_staff_1::text, 'Expected self-service overview for EMP-001';

  v_res := public.attendance_self_service_v840(
    v_tenant_a, 'leave_request',
    jsonb_build_object('leave_type_id', v_lt_id, 'from_date', '2026-11-09', 'to_date', '2026-11-09', 'reason', 'Family errand')
  );
  assert (v_res->>'submitted')::boolean = true, 'Self-service leave request failed';

  -- Back to Tenant A owner for approvals & closing
  perform set_config('request.jwt.claim.sub', v_owner_uid::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_owner_uid::text, 'role', 'authenticated')::text, true);

  -- Approve leave
  perform public.attendance_workspace_v840(
    v_tenant_a, 'leave_decide',
    jsonb_build_object('id', (v_res->>'id'), 'approve', true),
    v_loc_a1
  );

  -- 6. Period closing must block finalize while missing_punch or pending OT exists, and create_or_review must not duplicate open periods
  v_res := public.attendance_period_close_v840(
    v_tenant_a, 'create_or_review',
    jsonb_build_object('period_from', '2026-11-05', 'period_to', '2026-11-11'),
    v_loc_a1
  );
  v_period_id := (v_res->>'period_id')::uuid;

  -- Call create_or_review a second time without period_id -> must reuse same open period!
  v_res := public.attendance_period_close_v840(
    v_tenant_a, 'create_or_review',
    jsonb_build_object('period_from', '2026-11-05', 'period_to', '2026-11-11'),
    v_loc_a1
  );
  assert (v_res->>'period_id')::uuid = v_period_id, 'create_or_review created duplicate open attendance_periods row!';

  -- Attempt finalize while missing_punch and pending OT exist -> must fail!
  begin
    perform public.attendance_period_close_v840(v_tenant_a, 'finalize', jsonb_build_object('period_id', v_period_id));
    v_err := false;
  exception when others then
    v_err := true;
  end;
  assert v_err = true, 'Finalize must reject unresolved missing_punch or pending OT';

  -- Fix Staff 3 missing punch via correction_submit + correction_decide, and approve Staff 1 overtime
  v_res := public.attendance_workspace_v840(
    v_tenant_a, 'correction_submit',
    jsonb_build_object(
      'staff_id', v_staff_3, 'work_date', '2026-11-11', 'request_kind', 'missing_out',
      'requested_check_out', '2026-11-11T17:15:00+05:30', 'reason', 'Forgot checkout punch'
    ),
    v_loc_a1
  );
  v_corr_id := (v_res->>'id')::uuid;
  perform public.attendance_workspace_v840(v_tenant_a, 'correction_decide', jsonb_build_object('id', v_corr_id, 'approve', true), v_loc_a1);

  perform public.attendance_workspace_v840(
    v_tenant_a, 'overtime_decide',
    jsonb_build_object(
      'id', (select id from public.attendance_daily_summaries where tenant_id = v_tenant_a and staff_id = v_staff_1 and work_date = '2026-11-10'::date),
      'approve', true, 'approved_minutes', 60
    ),
    v_loc_a1
  );

  -- 7. Finalize, verify lock enforcement, reopen, re-finalize, and idempotent payroll transfer
  perform public.attendance_period_close_v840(v_tenant_a, 'finalize', jsonb_build_object('period_id', v_period_id));

  begin
    perform public.attendance_workspace_v840(
      v_tenant_a, 'overtime_decide',
      jsonb_build_object(
        'id', (select id from public.attendance_daily_summaries where tenant_id = v_tenant_a and staff_id = v_staff_1 and work_date = '2026-11-10'::date),
        'approve', false
      ),
      v_loc_a1
    );
    v_err := false;
  exception when others then
    v_err := true;
  end;
  assert v_err = true, 'Finalized & locked summary must reject modification';

  perform public.attendance_period_close_v840(v_tenant_a, 'reopen', jsonb_build_object('period_id', v_period_id, 'reason', 'Test reopen audit'));
  perform public.attendance_period_close_v840(v_tenant_a, 'finalize', jsonb_build_object('period_id', v_period_id));

  v_res := public.attendance_period_close_v840(v_tenant_a, 'transfer_to_payroll', jsonb_build_object('period_id', v_period_id));
  assert (v_res->>'transferred')::int >= 1, 'Expected payroll earnings transfer count >= 1';

  -- Second call must be idempotent no-op (no duplicate earnings rows)
  select count(*) into v_cnt from public.staff_earnings_v630 where tenant_id = v_tenant_a and staff_id = v_staff_1;
  assert v_cnt = 1, 'Expected exactly 1 staff_earnings_v630 row for staff_1, got ' || v_cnt;

  v_res := public.attendance_period_close_v840(v_tenant_a, 'transfer_to_payroll', jsonb_build_object('period_id', v_period_id));
  assert (v_res->>'already_transferred')::boolean = true and (v_res->>'transferred')::int = 0, 'Retry transfer_to_payroll must be idempotent no-op';

  select count(*) into v_cnt from public.staff_earnings_v630 where tenant_id = v_tenant_a and staff_id = v_staff_1;
  assert v_cnt = 1, 'Duplicate staff_earnings_v630 row created on retry!';

  -- 8. Verify Operations Intelligence compatibility
  v_res := public.workforce_intelligence_v830(v_tenant_a, v_loc_a1, 30);
  assert coalesce((v_res->'kiosk_health'->>'active_kiosks')::int, 0) >= 1, 'Operations Intelligence missing kiosk_health.active_kiosks';
  assert coalesce((v_res->'attendance_intelligence'->>'present_count')::int, 0) >= 2, 'Operations Intelligence missing present_count from v8.4.0 summaries';

  -- 9. Phase 12: Manual ops, immutable voiding, break/status overrides, leave conflict, bulk & granular permissions
  perform set_config('request.jwt.claim.sub', v_mgr_uid::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_mgr_uid::text, 'role', 'authenticated')::text, true);

  -- 9a. Clerk with manual_create CAN create fresh manual attendance on 2026-11-12
  v_res := public.attendance_workspace_v840(
    v_tenant_a, 'manual_entry',
    jsonb_build_object(
      'staff_id', v_staff_3, 'work_date', '2026-11-12',
      'check_in_at', '2026-11-12T09:00:00+05:30',
      'check_out_at', '2026-11-12T18:00:00+05:30',
      'breaks', jsonb_build_array(jsonb_build_object(
        'break_start', '2026-11-12T13:00:00+05:30',
        'break_end', '2026-11-12T13:30:00+05:30'
      )),
      'reason', 'Manual desk entry by authorized clerk'
    ),
    v_loc_a1
  );
  assert (v_res->>'saved')::boolean = true, 'Authorized manual_create clerk must succeed on fresh day';
  assert (v_res->'summary'->>'source_summary') = 'manual', 'Expected source_summary = manual on fresh manual_entry';
  assert (v_res->'summary'->>'break_minutes')::int = 30, 'Expected 30m break from manual entry';

  -- 9b. Clerk CANNOT edit existing day, override status, access audit_list, or reopen closed period
  begin
    perform public.attendance_workspace_v840(
      v_tenant_a, 'manual_edit',
      jsonb_build_object(
        'staff_id', v_staff_3, 'work_date', '2026-11-12',
        'check_in_at', '2026-11-12T09:15:00+05:30', 'reason', 'Unauthorized edit'
      ),
      v_loc_a1
    );
    v_err := false;
  exception when others then v_err := true;
  end;
  assert v_err = true, 'User with only manual_create must be rejected from manual_edit';

  begin
    perform public.attendance_workspace_v840(
      v_tenant_a, 'status_override',
      jsonb_build_object('staff_id', v_staff_3, 'work_date', '2026-11-12', 'override_status', 'half_day', 'reason', 'Blocked'),
      v_loc_a1
    );
    v_err := false;
  exception when others then v_err := true;
  end;
  assert v_err = true, 'User without attendance.status_change must be rejected from status_override';

  begin
    perform public.attendance_period_close_v840(
      v_tenant_a, 'reopen',
      jsonb_build_object('period_id', v_period_id, 'reason', 'Unauthorized reopen'),
      v_loc_a1
    );
    v_err := false;
  exception when others then v_err := true;
  end;
  assert v_err = true, 'User without attendance.reopen must be rejected from reopening period';

  -- Also check cross-branch rejection (clerk only has access to v_loc_a1, NOT v_loc_a2)
  begin
    perform public.attendance_workspace_v840(
      v_tenant_a, 'manual_entry',
      jsonb_build_object(
        'staff_id', v_staff_2, 'work_date', '2026-11-12',
        'check_in_at', '2026-11-12T09:00:00+05:30', 'reason', 'Wrong branch'
      ),
      v_loc_a2
    );
    v_err := false;
  exception when others then v_err := true;
  end;
  assert v_err = true, 'Manager restricted to Main Branch must not write to Branch 2';

  -- Back to owner for edit/override/bulk/audit assertions
  perform set_config('request.jwt.claim.sub', v_owner_uid::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_owner_uid::text, 'role', 'authenticated')::text, true);

  -- 9c. Locked finalized+transferred day (2026-11-11) must reject manual_edit and prevent silent reopen after payroll transfer
  begin
    perform public.attendance_workspace_v840(
      v_tenant_a, 'manual_edit',
      jsonb_build_object('staff_id', v_staff_3, 'work_date', '2026-11-11', 'check_in_at', '2026-11-11T09:00:00+05:30', 'reason', 'Locked test'),
      v_loc_a1
    );
    v_err := false;
  exception when others then v_err := true;
  end;
  assert v_err = true, 'manual_edit must reject locked finalized date';

  -- Simulate an immutable kiosk QR punch for Staff 3 on 2026-11-14, then manual_edit must void (preserve) it instead of mutating
  insert into public.attendance_events (
    tenant_id, location_id, staff_id, device_id, event_uuid, event_type,
    registration_method, event_timestamp, verification_result
  ) values (
    v_tenant_a, v_loc_a1, v_staff_3, v_dev_id, gen_random_uuid(), 'CHECK_IN',
    'qr', '2026-11-14T09:10:00+05:30'::timestamptz, 'verified'
  );
  perform private.attendance_recalculate_day_v840(v_tenant_a, v_staff_3, '2026-11-14'::date);

  v_res := public.attendance_workspace_v840(
    v_tenant_a, 'manual_edit',
    jsonb_build_object(
      'staff_id', v_staff_3, 'work_date', '2026-11-14',
      'check_in_at', '2026-11-14T09:00:00+05:30',
      'check_out_at', '2026-11-14T17:30:00+05:30',
      'replace_existing', true,
      'reason', 'Adjusted missing out punch while preserving original kiosk check-in'
    ),
    v_loc_a1
  );
  assert (v_res->'summary'->>'source_summary') = 'manual', 'Expected source_summary = manual after manual_edit replacing prior event';
  select count(*) into v_cnt from public.attendance_events
  where tenant_id = v_tenant_a and staff_id = v_staff_3 and registration_method = 'qr'
    and event_timestamp::date = '2026-11-14'::date and is_voided = true and voided_by_correction_id is not null;
  assert v_cnt = 1, 'Expected original 2026-11-14 kiosk QR event to be preserved with is_voided = true & voided_by_correction_id';

  -- 9d. Manager leave_apply + leave conflict guard on unlocked date (2026-11-15 for v_staff_3)
  perform public.attendance_workspace_v840(
    v_tenant_a, 'leave_apply',
    jsonb_build_object(
      'staff_id', v_staff_3, 'leave_type_id', v_lt_id,
      'from', '2026-11-15', 'to', '2026-11-15',
      'auto_approve', true, 'reason', 'Scheduled casual leave'
    ),
    v_loc_a1
  );

  begin
    perform public.attendance_workspace_v840(
      v_tenant_a, 'manual_entry',
      jsonb_build_object(
        'staff_id', v_staff_3, 'work_date', '2026-11-15',
        'check_in_at', '2026-11-15T09:00:00+05:30', 'reason', 'Should fail without allow_conflict'
      ),
      v_loc_a1
    );
    v_err := false;
  exception when others then v_err := true;
  end;
  assert v_err = true, 'Manual punch on approved leave date must fail unless allow_conflict = true';

  v_res := public.attendance_workspace_v840(
    v_tenant_a, 'manual_entry',
    jsonb_build_object(
      'staff_id', v_staff_3, 'work_date', '2026-11-15',
      'check_in_at', '2026-11-15T09:00:00+05:30',
      'check_out_at', '2026-11-15T18:00:00+05:30',
      'allow_conflict', true,
      'reason', 'Confirmed override of leave conflict'
    ),
    v_loc_a1
  );
  assert (v_res->>'saved')::boolean = true, 'Manual punch with allow_conflict = true must succeed';

  -- 9e. Chronological/out-of-bounds break rejection & valid break_manage add
  begin
    perform public.attendance_workspace_v840(
      v_tenant_a, 'break_manage',
      jsonb_build_object(
        'staff_id', v_staff_3, 'work_date', '2026-11-12',
        'sub_action', 'add',
        'break_start', '2026-11-12T08:00:00+05:30',
        'break_end', '2026-11-12T08:30:00+05:30',
        'reason', 'Before check-in must fail'
      ),
      v_loc_a1
    );
    v_err := false;
  exception when others then v_err := true;
  end;
  assert v_err = true, 'Break starting before check-in must be rejected';

  -- 9f. Status override survives recalculation & clear_override restores calculated status
  v_res := public.attendance_workspace_v840(
    v_tenant_a, 'status_override',
    jsonb_build_object(
      'staff_id', v_staff_3, 'work_date', '2026-11-12',
      'override_status', 'half_day',
      'payable_day_fraction', 0.5,
      'payable_hours', 4.0,
      'reason', 'Approved half-day concession'
    ),
    v_loc_a1
  );
  assert (v_res->'summary'->>'attendance_status') = 'half_day', 'Expected override status half_day';
  perform public.attendance_workspace_v840(
    v_tenant_a, 'recalculate_range',
    jsonb_build_object('from', '2026-11-12', 'to', '2026-11-12'),
    v_loc_a1
  );
  select * into v_sum from public.attendance_daily_summaries where tenant_id = v_tenant_a and staff_id = v_staff_3 and work_date = '2026-11-12'::date;
  assert v_sum.attendance_status = 'half_day' and v_sum.payable_hours = 4.0, 'Override status/hours must survive recalculate';
  assert v_sum.original_status = 'present', 'Original calculated status must remain preserved in original_status';

  perform public.attendance_workspace_v840(
    v_tenant_a, 'status_override',
    jsonb_build_object('staff_id', v_staff_3, 'work_date', '2026-11-12', 'clear_override', true, 'reason', 'Restore calculated'),
    v_loc_a1
  );
  select * into v_sum from public.attendance_daily_summaries where tenant_id = v_tenant_a and staff_id = v_staff_3 and work_date = '2026-11-12'::date;
  assert v_sum.attendance_status = 'present', 'clear_override must restore calculated status present';

  -- 9g. Bulk entry partial success/failure reporting
  v_res := public.attendance_workspace_v840(
    v_tenant_a, 'manual_bulk_entry',
    jsonb_build_object('entries', jsonb_build_array(
      jsonb_build_object('staff_id', v_staff_3, 'work_date', '2026-11-13', 'check_in_at', '2026-11-13T09:00:00+05:30', 'check_out_at', '2026-11-13T18:00:00+05:30', 'reason', 'Bulk valid'),
      jsonb_build_object('staff_id', v_staff_3, 'work_date', '2026-11-01', 'check_in_at', '2026-11-01T09:00:00+05:30', 'reason', 'Pre-join invalid')
    )),
    v_loc_a1
  );
  assert (v_res->>'succeeded')::int = 1 and (v_res->>'failed')::int = 1, 'Bulk entry must report 1 succeeded and 1 failed';

  -- Finalize period 2 (2026-11-12..2026-11-14), verify clerk without attendance.reopen cannot reopen, owner CAN reopen with reason
  v_res := public.attendance_period_close_v840(
    v_tenant_a, 'create_or_review',
    jsonb_build_object('period_from', '2026-11-12', 'period_to', '2026-11-14'),
    v_loc_a1
  );
  v_period_2_id := (v_res->>'period_id')::uuid;
  perform public.attendance_period_close_v840(v_tenant_a, 'finalize', jsonb_build_object('period_id', v_period_2_id));

  perform set_config('request.jwt.claim.sub', v_mgr_uid::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_mgr_uid::text, 'role', 'authenticated')::text, true);
  begin
    perform public.attendance_period_close_v840(v_tenant_a, 'reopen', jsonb_build_object('period_id', v_period_2_id, 'reason', 'Blocked clerk reopen'));
    v_err := false;
  exception when others then v_err := true;
  end;
  assert v_err = true, 'Clerk without attendance.reopen must be rejected from reopening finalized period';

  perform set_config('request.jwt.claim.sub', v_owner_uid::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_owner_uid::text, 'role', 'authenticated')::text, true);
  perform public.attendance_period_close_v840(v_tenant_a, 'reopen', jsonb_build_object('period_id', v_period_2_id, 'reason', 'Owner audited reopen'));
  perform public.attendance_period_close_v840(v_tenant_a, 'finalize', jsonb_build_object('period_id', v_period_2_id));

  -- 9h. Verify audit_list, permissions_overview, day_detail & expanded reports
  v_res := public.attendance_workspace_v840(v_tenant_a, 'audit_list', jsonb_build_object('from', '2026-11-01', 'to', '2026-12-31'), v_loc_a1);
  assert (v_res->>'total')::int >= 3, 'Expected audit_list entries from manual/edit/override actions';

  v_res := public.attendance_workspace_v840(v_tenant_a, 'permissions_overview', '{}'::jsonb, v_loc_a1);
  assert jsonb_array_length(v_res->'all_permissions') >= 20, 'Expected >= 20 attendance permissions in permissions_overview';

  v_res := public.attendance_workspace_v840(v_tenant_a, 'day_detail', jsonb_build_object('staff_id', v_staff_3, 'work_date', '2026-11-14'), v_loc_a1);
  assert jsonb_array_length(v_res->'events') >= 3, 'day_detail must return both voided original and active manual events';

  v_res := public.attendance_workspace_v840(v_tenant_a, 'reports', jsonb_build_object('from', '2026-11-10', 'to', '2026-11-14'), v_loc_a1);
  assert jsonb_array_length(v_res->'daily_rows') >= 3, 'reports must include daily_rows';
  assert jsonb_array_length(v_res->'manual_events') >= 2, 'reports must include manual_events';

  -- 10. Phase 12.1 Acceptance Fixes: strict RBAC, multi-session, break overlap, bounds, & regular_hours reconciliation
  -- 10a. Restricted clerk WITHOUT attendance.audit_view or attendance.correction_submit must be denied audit_list & correction_submit
  perform set_config('request.jwt.claim.sub', v_mgr_uid::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_mgr_uid::text, 'role', 'authenticated')::text, true);

  begin
    perform public.attendance_workspace_v840(v_tenant_a, 'audit_list', jsonb_build_object('from', '2026-11-01', 'to', '2026-12-31'), v_loc_a1);
    v_err := false;
  exception when others then v_err := true;
  end;
  assert v_err = true, 'Clerk without attendance.audit_view must be denied audit_list';

  begin
    perform public.attendance_workspace_v840(
      v_tenant_a, 'correction_submit',
      jsonb_build_object('staff_id', v_staff_3, 'work_date', '2026-11-16', 'request_kind', 'missing_out', 'reason', 'Unauthorized correction'),
      v_loc_a1
    );
    v_err := false;
  exception when others then v_err := true;
  end;
  assert v_err = true, 'Clerk without attendance.correction_submit must be denied correction_submit';

  -- 10b. Switch back to owner: multi-session entry & overlapping session guard
  perform set_config('request.jwt.claim.sub', v_owner_uid::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_owner_uid::text, 'role', 'authenticated')::text, true);

  begin
    perform public.attendance_workspace_v840(
      v_tenant_a, 'manual_entry',
      jsonb_build_object(
        'staff_id', v_staff_3, 'work_date', '2026-11-16',
        'sessions', jsonb_build_array(
          jsonb_build_object('check_in_at', '2026-11-16T08:30:00+05:30', 'check_out_at', '2026-11-16T12:30:00+05:30'),
          jsonb_build_object('check_in_at', '2026-11-16T12:00:00+05:30', 'check_out_at', '2026-11-16T16:30:00+05:30')
        ),
        'reason', 'Overlapping sessions should fail'
      ),
      v_loc_a1
    );
    v_err := false;
  exception when others then v_err := true;
  end;
  assert v_err = true, 'Overlapping multi-session entry must be rejected';

  v_res := public.attendance_workspace_v840(
    v_tenant_a, 'manual_entry',
    jsonb_build_object(
      'staff_id', v_staff_3, 'work_date', '2026-11-16',
      'sessions', jsonb_build_array(
        jsonb_build_object('check_in_at', '2026-11-16T08:30:00+05:30', 'check_out_at', '2026-11-16T12:30:00+05:30'),
        jsonb_build_object('check_in_at', '2026-11-16T14:00:00+05:30', 'check_out_at', '2026-11-16T18:30:00+05:30')
      ),
      'reason', 'Valid split multi-session entry'
    ),
    v_loc_a1
  );
  assert (v_res->'summary'->>'net_work_minutes')::int = 510, 'Two sessions (4h + 4.5h) must total 510 net work minutes';

  -- 10c. Multi-break replace & overlap rejection in break_manage
  perform public.attendance_workspace_v840(
    v_tenant_a, 'break_manage',
    jsonb_build_object(
      'staff_id', v_staff_3, 'work_date', '2026-11-16',
      'sub_action', 'replace',
      'breaks', jsonb_build_array(
        jsonb_build_object('break_start', '2026-11-16T10:30:00+05:30', 'break_end', '2026-11-16T10:45:00+05:30'),
        jsonb_build_object('break_start', '2026-11-16T16:00:00+05:30', 'break_end', '2026-11-16T16:15:00+05:30')
      ),
      'reason', 'Replace with two breaks'
    ),
    v_loc_a1
  );
  select * into v_sum from public.attendance_daily_summaries where tenant_id = v_tenant_a and staff_id = v_staff_3 and work_date = '2026-11-16'::date;
  assert v_sum.break_minutes = 30 and v_sum.net_work_minutes = 480, 'Expected 30m break and 480m net work on multi-break day';

  begin
    perform public.attendance_workspace_v840(
      v_tenant_a, 'break_manage',
      jsonb_build_object(
        'staff_id', v_staff_3, 'work_date', '2026-11-16',
        'sub_action', 'add',
        'break_start', '2026-11-16T10:40:00+05:30',
        'break_end', '2026-11-16T11:00:00+05:30',
        'reason', 'Overlapping existing break'
      ),
      v_loc_a1
    );
    v_err := false;
  exception when others then v_err := true;
  end;
  assert v_err = true, 'Adding break overlapping existing active break must be rejected';

  -- 10d. Bounds checks on status_override
  begin
    perform public.attendance_workspace_v840(
      v_tenant_a, 'status_override',
      jsonb_build_object('staff_id', v_staff_3, 'work_date', '2026-11-16', 'payable_day_fraction', 1.5, 'reason', 'Out of range'),
      v_loc_a1
    );
    v_err := false;
  exception when others then v_err := true;
  end;
  assert v_err = true, 'payable_day_fraction > 1.0 must be rejected';

  -- 10e. Override payable_hours reconciliation between reports and closing period entries (Hourly worker Staff 2 at Branch 2)
  perform public.attendance_workspace_v840(
    v_tenant_a, 'manual_entry',
    jsonb_build_object(
      'staff_id', v_staff_2, 'work_date', '2026-11-16',
      'override_status', 'present',
      'override_payable_day_fraction', 1.0,
      'override_payable_hours', 7.25,
      'reason', 'Hourly agreed payable hours'
    ),
    v_loc_a2
  );
  v_res := public.attendance_workspace_v840(v_tenant_a, 'reports', jsonb_build_object('from', '2026-11-16', 'to', '2026-11-16'), v_loc_a2);
  assert coalesce((
    select (item->>'regular_hours')::numeric
    from jsonb_array_elements(v_res->'employee_summary') item
    where item->>'staff_id' = v_staff_2::text
  ), 0) = 7.25, 'reports employee_summary regular_hours must reconcile with override_payable_hours = 7.25';

  v_res := public.attendance_period_close_v840(
    v_tenant_a, 'create_or_review',
    jsonb_build_object('period_from', '2026-11-16', 'period_to', '2026-11-16'),
    v_loc_a2
  );
  assert coalesce((
    select regular_hours from public.attendance_period_entries
    where period_id = (v_res->>'period_id')::uuid and staff_id = v_staff_2
  ), 0) = 7.25, 'attendance_period_entries regular_hours must equal 7.25';

  -- 11. Cross-device concurrency & conflict preservation (Android Kiosk + Browser client reconciliation)
  v_ev_uuid_1 := gen_random_uuid();
  v_res := public.attendance_kiosk_ingest_events_v840(
    v_dev_id,
    v_secret_hash,
    'kiosk-sync-cross-device',
    '2026-11-17T09:00:10+05:30'::timestamptz,
    jsonb_build_array(
      jsonb_build_object(
        'event_uuid', v_ev_uuid_1,
        'staff_id', v_staff_3,
        'event_type', 'CHECK_IN',
        'registration_method', 'qr',
        'event_timestamp', '2026-11-17T09:00:00+05:30',
        'device_sequence_no', 99
      )
    )
  );
  assert (v_res->>'inserted')::int = 1, 'Cross-device kiosk initial CHECK_IN must insert';

  -- Browser edit without replace_existing must guard active kiosk punches first
  begin
    perform public.attendance_workspace_v840(
      v_tenant_a, 'manual_edit',
      jsonb_build_object(
        'staff_id', v_staff_3,
        'work_date', '2026-11-17',
        'check_in_at', '2026-11-17T09:00:00+05:30',
        'check_out_at', '2026-11-17T18:00:00+05:30',
        'reason', 'Missing replace_existing confirmation'
      ),
      v_loc_a1
    );
    v_err := false;
  exception when others then v_err := true;
  end;
  assert v_err = true, 'manual_edit without replace_existing must protect active kiosk punches';

  -- Manager on laptop browser edits day with replace_existing=true while preserving kiosk event history (voided cleanly)
  perform public.attendance_workspace_v840(
    v_tenant_a, 'manual_edit',
    jsonb_build_object(
      'staff_id', v_staff_3,
      'work_date', '2026-11-17',
      'replace_existing', true,
      'check_in_at', '2026-11-17T09:00:00+05:30',
      'check_out_at', '2026-11-17T18:00:00+05:30',
      'breaks', jsonb_build_array(
        jsonb_build_object('break_start', '2026-11-17T13:00:00+05:30', 'break_end', '2026-11-17T13:30:00+05:30')
      ),
      'reason', 'Browser completion after kiosk check-in'
    ),
    v_loc_a1
  );

  select * into v_sum from public.attendance_daily_summaries
  where tenant_id = v_tenant_a and staff_id = v_staff_3 and work_date = '2026-11-17'::date;
  assert v_sum.attendance_status = 'present' and v_sum.net_work_minutes = 510,
    'Browser correction after kiosk check-in must recalculate cleanly to 510 net minutes';

  -- Late/retried duplicate offline punch from kiosk must remain idempotent without corrupting browser correction
  v_res := public.attendance_kiosk_ingest_events_v840(
    v_dev_id,
    v_secret_hash,
    'kiosk-sync-cross-device-retry',
    '2026-11-17T18:05:00+05:30'::timestamptz,
    jsonb_build_array(
      jsonb_build_object(
        'event_uuid', v_ev_uuid_1,
        'staff_id', v_staff_3,
        'event_type', 'CHECK_IN',
        'registration_method', 'qr',
        'event_timestamp', '2026-11-17T09:00:00+05:30',
        'device_sequence_no', 99
      )
    )
  );
  assert (v_res->>'duplicate')::int = 1, 'Retried kiosk event must remain idempotent after browser correction';

  select count(*) into v_cnt from public.attendance_events
  where tenant_id = v_tenant_a and event_uuid = v_ev_uuid_1 and is_voided = true and voided_by_correction_id is not null;
  assert v_cnt = 1, 'Original kiosk punch evidence must be voided immutably on browser replacement';

  select count(*) into v_cnt from public.attendance_audit_logs
  where tenant_id = v_tenant_a and staff_id = v_staff_3 and action = 'attendance.manual_edit'
    and coalesce(after_data->>'work_date', '') = '2026-11-17';
  assert v_cnt >= 1, 'Cross-device browser manual correction audit log must be persisted';

  -- Revoke kiosk and confirm authentication fails
  update public.attendance_devices set status = 'revoked', revoked_at = now() where id = v_dev_id;
  v_res := public.attendance_kiosk_authenticate_v840(v_dev_id, v_secret_hash);
  assert (v_res->>'valid')::boolean = false, 'Revoked kiosk must fail authentication';

  raise notice 'ALL ATTENDANCE V8.5.2 PHASE 12.2 END-TO-END SQL ASSERTIONS PASSED!';
end;
$$;

rollback;
