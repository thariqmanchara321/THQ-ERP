-- ============================================================================
-- Migration: 20261130100000_attendance_workforce_foundation.sql
-- Mission: THQ Attendance & Workforce Management Platform — Phase 1 Schema
-- Schema release: #721 (v8.4.0)
--
-- Design Principles:
-- 1. Preserve staff_members_v630, staff_attendance_v630, staff_earnings_v630,
--    staff_payments_v630, and all existing financial history.
-- 2. Attendance remains opt-in per tenant; existing tenants continue operating
--    cleanly if 'attendance' is disabled, and disabling never deletes history.
-- 3. All tables enforce rpc_only RLS (denied direct table access for anon /
--    authenticated) and are exposed only through guarded SECURITY DEFINER RPCs
--    or authenticated Edge Functions.
-- ============================================================================

begin;

-- ----------------------------------------------------------------------------
-- 1. Module & Permission Registration
-- ----------------------------------------------------------------------------
insert into public.modules (
  key, name, description, category, sort_order, is_active, is_core, is_beta, requires_configuration
)
values (
  'attendance',
  'Attendance & Workforce',
  'Kiosk attendance, shifts, policies, leave, approvals, and payroll closing',
  'Operations',
  66,
  true,
  false,
  false,
  false
)
on conflict (key) do update set
  name = excluded.name,
  description = excluded.description,
  category = excluded.category,
  sort_order = excluded.sort_order,
  is_active = true,
  is_beta = false;

insert into public.module_dependencies (module_key, depends_on_module_key)
values ('attendance', 'staff')
on conflict do nothing;

insert into public.permissions (key, module_key, name, description)
values
  ('attendance.view', 'attendance', 'View Attendance', 'View attendance dashboard, registers, summaries and reports'),
  ('attendance.manage', 'attendance', 'Manage Attendance', 'Configure shifts, policies, holidays, leave types and employee credentials'),
  ('attendance.devices', 'attendance', 'Manage Attendance Kiosks', 'Register, activate, configure and revoke attendance kiosks'),
  ('attendance.approve', 'attendance', 'Approve Attendance & Overtime', 'Approve or reject attendance corrections, missing punches and overtime'),
  ('attendance.leave', 'attendance', 'Manage Leave', 'Approve or reject leave requests and adjust leave balances'),
  ('attendance.close', 'attendance', 'Close Attendance Periods', 'Review, finalize and reopen attendance periods'),
  ('attendance.payroll_sync', 'attendance', 'Transfer Attendance to Payroll', 'Transfer finalized attendance summaries into staff earnings'),
  ('attendance.self_service', 'attendance', 'Employee Attendance Self-Service', 'View own attendance, shifts, leave balances and submit requests')
on conflict (key) do update set
  module_key = excluded.module_key,
  name = excluded.name,
  description = excluded.description;

-- Seed permissions onto existing tenant roles (safe & idempotent)
insert into public.role_permissions (role_id, permission_key)
select r.id, p.permission_key
from public.roles r
join (
  values
    ('owner', 'attendance.view'),
    ('owner', 'attendance.manage'),
    ('owner', 'attendance.devices'),
    ('owner', 'attendance.approve'),
    ('owner', 'attendance.leave'),
    ('owner', 'attendance.close'),
    ('owner', 'attendance.payroll_sync'),
    ('owner', 'attendance.self_service'),
    ('hr_manager', 'attendance.view'),
    ('hr_manager', 'attendance.manage'),
    ('hr_manager', 'attendance.devices'),
    ('hr_manager', 'attendance.approve'),
    ('hr_manager', 'attendance.leave'),
    ('hr_manager', 'attendance.close'),
    ('hr_manager', 'attendance.self_service'),
    ('branch_manager', 'attendance.view'),
    ('branch_manager', 'attendance.approve'),
    ('branch_manager', 'attendance.leave'),
    ('branch_manager', 'attendance.self_service'),
    ('manager', 'attendance.view'),
    ('manager', 'attendance.approve'),
    ('manager', 'attendance.leave'),
    ('manager', 'attendance.self_service'),
    ('supervisor', 'attendance.view'),
    ('supervisor', 'attendance.self_service'),
    ('accountant', 'attendance.view'),
    ('accountant', 'attendance.close'),
    ('accountant', 'attendance.payroll_sync'),
    ('accountant', 'attendance.self_service'),
    ('employee', 'attendance.self_service'),
    ('staff', 'attendance.self_service')
) as p(role_key, permission_key) on p.role_key = r.key
on conflict do nothing;

-- Auto-seed attendance permissions for newly created roles
create or replace function private.v840_seed_attendance_role_permissions()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.key = 'owner' then
    insert into public.role_permissions(role_id, permission_key)
    select new.id, k from (values
      ('attendance.view'::text), ('attendance.manage'), ('attendance.devices'),
      ('attendance.approve'), ('attendance.leave'), ('attendance.close'),
      ('attendance.payroll_sync'), ('attendance.self_service')
    ) x(k) on conflict do nothing;
  elsif new.key = 'hr_manager' then
    insert into public.role_permissions(role_id, permission_key)
    select new.id, k from (values
      ('attendance.view'::text), ('attendance.manage'), ('attendance.devices'),
      ('attendance.approve'), ('attendance.leave'), ('attendance.close'),
      ('attendance.self_service')
    ) x(k) on conflict do nothing;
  elsif new.key in ('branch_manager', 'manager') then
    insert into public.role_permissions(role_id, permission_key)
    select new.id, k from (values
      ('attendance.view'::text), ('attendance.approve'),
      ('attendance.leave'), ('attendance.self_service')
    ) x(k) on conflict do nothing;
  elsif new.key = 'supervisor' then
    insert into public.role_permissions(role_id, permission_key)
    select new.id, k from (values
      ('attendance.view'::text), ('attendance.self_service')
    ) x(k) on conflict do nothing;
  elsif new.key = 'accountant' then
    insert into public.role_permissions(role_id, permission_key)
    select new.id, k from (values
      ('attendance.view'::text), ('attendance.close'),
      ('attendance.payroll_sync'), ('attendance.self_service')
    ) x(k) on conflict do nothing;
  elsif new.key in ('employee', 'staff') then
    insert into public.role_permissions(role_id, permission_key)
    select new.id, 'attendance.self_service'
    on conflict do nothing;
  end if;
  return new;
end;
$$;

revoke all on function private.v840_seed_attendance_role_permissions() from public, anon, authenticated;

drop trigger if exists trg_v840_seed_attendance_role_permissions on public.roles;
create trigger trg_v840_seed_attendance_role_permissions
after insert or update of key on public.roles
for each row execute function private.v840_seed_attendance_role_permissions();

-- Register client menu node under Operations group
insert into public.app_menu_nodes_v45 (
  tenant_id, app_key, node_key, node_type, module_key, parent_id, label, icon_key, sort_order, enabled, collapsed_by_default, metadata
)
select
  null, 'client', 'attendance', 'module', 'attendance', p.id, 'Attendance', 'attendance', 66, true, false,
  jsonb_build_object('permissions', jsonb_build_array('attendance.view', 'attendance.manage', 'attendance.approve', 'attendance.close'))
from public.app_menu_nodes_v45 p
where p.tenant_id is null and p.app_key = 'client' and p.node_key = 'operations'
on conflict do nothing;

-- Ensure client_mobile has an attendance node with self-service permission visibility
update public.app_menu_nodes_v45
set label = 'My Attendance & Leave',
    metadata = coalesce(metadata, '{}'::jsonb) || jsonb_build_object('permissions', jsonb_build_array('attendance.self_service', 'attendance.view'))
where tenant_id is null and app_key = 'client_mobile' and node_key = 'attendance';

-- ----------------------------------------------------------------------------
-- 2. Extend Existing Staff Master Safely (Single Source of Employee Truth)
-- ----------------------------------------------------------------------------
alter table public.staff_members_v630
  add column if not exists department text,
  add column if not exists designation text,
  add column if not exists user_id uuid references auth.users(id) on delete set null;

create unique index if not exists ux_staff_members_v630_tenant_user
  on public.staff_members_v630(tenant_id, user_id)
  where user_id is not null;

-- ----------------------------------------------------------------------------
-- 3. Attendance Policies, Shifts, Break Rules & Assignments
-- ----------------------------------------------------------------------------
create table if not exists public.attendance_policies (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  location_id uuid references public.business_locations(id) on delete set null,
  policy_name text not null check (length(trim(policy_name)) > 0),
  version integer not null default 1 check (version >= 1),
  kiosk_only_punching boolean not null default true,
  allow_mobile_self_service boolean not null default true,
  grace_late_minutes integer not null default 10 check (grace_late_minutes between 0 and 240),
  grace_early_minutes integer not null default 10 check (grace_early_minutes between 0 and 240),
  half_day_threshold_minutes integer not null default 240 check (half_day_threshold_minutes between 30 and 720),
  full_day_threshold_minutes integer not null default 450 check (full_day_threshold_minutes between 60 and 1440),
  overtime_threshold_minutes integer not null default 480 check (overtime_threshold_minutes between 60 and 1440),
  min_overtime_block_minutes integer not null default 15 check (min_overtime_block_minutes between 1 and 240),
  overtime_requires_approval boolean not null default true,
  break_deduction_mode text not null default 'actual_unpaid'
    check (break_deduction_mode in ('actual_unpaid', 'fixed_deduct', 'paid_all')),
  weekly_off_days integer[] not null default array[7],
  allow_kiosk_offline_qr boolean not null default true,
  allow_kiosk_offline_nfc boolean not null default true,
  max_clock_drift_seconds integer not null default 120 check (max_clock_drift_seconds between 5 and 3600),
  allowed_methods text[] not null default array['face', 'fingerprint', 'nfc', 'qr'],
  effective_from date not null default current_date,
  effective_to date,
  is_default boolean not null default false,
  active boolean not null default true,
  created_by uuid default auth.uid(),
  updated_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, id),
  check (effective_to is null or effective_to >= effective_from),
  check (full_day_threshold_minutes >= half_day_threshold_minutes)
);

create index if not exists idx_attendance_policies_tenant_loc
  on public.attendance_policies(tenant_id, location_id, active, effective_from);

create table if not exists public.attendance_shifts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  location_id uuid references public.business_locations(id) on delete set null,
  shift_code text not null check (length(trim(shift_code)) > 0),
  name text not null check (length(trim(name)) > 0),
  shift_type text not null default 'general'
    check (shift_type in ('general', 'morning', 'evening', 'night', 'flexible', 'split', 'rotational')),
  start_time time,
  end_time time,
  crosses_midnight boolean not null default false,
  split_start_time time,
  split_end_time time,
  min_working_minutes integer not null default 480 check (min_working_minutes between 0 and 1440),
  half_day_minutes integer not null default 240 check (half_day_minutes between 30 and 720),
  full_day_minutes integer not null default 450 check (full_day_minutes between 60 and 1440),
  grace_late_minutes integer not null default 10 check (grace_late_minutes between 0 and 240),
  grace_early_minutes integer not null default 10 check (grace_early_minutes between 0 and 240),
  overtime_after_minutes integer not null default 480 check (overtime_after_minutes between 60 and 1440),
  weekly_days integer[] not null default array[1,2,3,4,5,6],
  version integer not null default 1 check (version >= 1),
  active boolean not null default true,
  created_by uuid default auth.uid(),
  updated_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, id),
  unique (tenant_id, shift_code)
);

create index if not exists idx_attendance_shifts_tenant
  on public.attendance_shifts(tenant_id, active);

create table if not exists public.attendance_break_rules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  shift_id uuid not null,
  break_name text not null check (length(trim(break_name)) > 0),
  is_paid boolean not null default false,
  max_duration_minutes integer not null default 60 check (max_duration_minutes between 1 and 480),
  fixed_deduct_minutes integer not null default 0 check (fixed_deduct_minutes between 0 and 480),
  auto_deduct boolean not null default false,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  foreign key (tenant_id, shift_id) references public.attendance_shifts(tenant_id, id) on delete cascade
);

create index if not exists idx_attendance_break_rules_shift
  on public.attendance_break_rules(tenant_id, shift_id, active);

create table if not exists public.attendance_shift_assignments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  shift_id uuid not null,
  scope_type text not null check (scope_type in ('employee', 'department', 'location')),
  staff_id uuid,
  department text,
  location_id uuid references public.business_locations(id) on delete cascade,
  effective_from date not null default current_date,
  effective_to date,
  priority integer not null default 100,
  version integer not null default 1,
  active boolean not null default true,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (tenant_id, shift_id) references public.attendance_shifts(tenant_id, id) on delete cascade,
  foreign key (tenant_id, staff_id) references public.staff_members_v630(tenant_id, id) on delete cascade,
  check (effective_to is null or effective_to >= effective_from),
  check (
    (scope_type = 'employee' and staff_id is not null) or
    (scope_type = 'department' and nullif(trim(department), '') is not null) or
    (scope_type = 'location' and location_id is not null)
  )
);

create index if not exists idx_attendance_shift_assignments_lookup
  on public.attendance_shift_assignments(tenant_id, scope_type, staff_id, location_id, effective_from, active);

-- ----------------------------------------------------------------------------
-- 4. Attendance Devices, Credentials & Capabilities
-- ----------------------------------------------------------------------------
create table if not exists public.attendance_devices (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  location_id uuid not null references public.business_locations(id) on delete restrict,
  device_code text not null check (length(trim(device_code)) > 0),
  device_name text not null check (length(trim(device_name)) > 0),
  platform text not null default 'android',
  app_version text,
  status text not null default 'pending'
    check (status in ('pending', 'active', 'suspended', 'revoked')),
  last_heartbeat_at timestamptz,
  last_sync_at timestamptz,
  last_sequence_no bigint not null default 0,
  clock_drift_seconds integer not null default 0,
  config jsonb not null default '{}'::jsonb,
  activated_at timestamptz,
  revoked_at timestamptz,
  revoked_by uuid,
  revocation_reason text,
  created_by uuid default auth.uid(),
  updated_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, id),
  unique (tenant_id, device_code)
);

create index if not exists idx_attendance_devices_scope
  on public.attendance_devices(tenant_id, location_id, status);

create table if not exists public.attendance_device_credentials (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  device_id uuid not null,
  activation_hash text,
  activation_expires_at timestamptz,
  device_secret_hash text,
  installation_id text,
  key_version integer not null default 1,
  active boolean not null default true,
  issued_at timestamptz not null default now(),
  issued_by uuid default auth.uid(),
  claimed_at timestamptz,
  revoked_at timestamptz,
  foreign key (tenant_id, device_id) references public.attendance_devices(tenant_id, id) on delete cascade
);

create index if not exists idx_attendance_device_creds_lookup
  on public.attendance_device_credentials(tenant_id, device_id, active);

create table if not exists public.attendance_device_capabilities (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  device_id uuid not null,
  method text not null check (method in ('face', 'fingerprint', 'nfc', 'qr')),
  adapter_key text not null check (length(trim(adapter_key)) > 0),
  manufacturer text,
  model text,
  sdk_version text,
  supports_liveness boolean not null default false,
  supports_offline boolean not null default false,
  enabled boolean not null default true,
  metadata jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  foreign key (tenant_id, device_id) references public.attendance_devices(tenant_id, id) on delete cascade,
  unique (tenant_id, device_id, method, adapter_key)
);

-- ----------------------------------------------------------------------------
-- 5. Employee Registration Credentials & Biometric Enrollments
-- ----------------------------------------------------------------------------
create table if not exists public.attendance_credentials (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  staff_id uuid not null,
  credential_type text not null check (credential_type in ('nfc_card', 'rfid_card', 'qr_badge')),
  credential_identifier text not null check (length(trim(credential_identifier)) > 0),
  token_hash text not null,
  signing_key_version integer not null default 1,
  offline_allowed boolean not null default true,
  status text not null default 'active' check (status in ('active', 'revoked', 'expired', 'replaced')),
  issued_at timestamptz not null default now(),
  expires_at timestamptz,
  revoked_at timestamptz,
  revoked_by uuid,
  revocation_reason text,
  replaced_by_id uuid references public.attendance_credentials(id) on delete set null,
  issued_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (tenant_id, staff_id) references public.staff_members_v630(tenant_id, id) on delete cascade,
  unique (tenant_id, credential_type, token_hash)
);

create index if not exists idx_attendance_credentials_staff
  on public.attendance_credentials(tenant_id, staff_id, status);

create table if not exists public.attendance_biometric_enrollments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  staff_id uuid not null,
  modality text not null check (modality in ('face', 'fingerprint')),
  adapter_key text not null check (length(trim(adapter_key)) > 0),
  template_ref_hash text not null,
  protected_template_metadata jsonb not null default '{}'::jsonb,
  quality_score numeric(5,2),
  liveness_verified boolean not null default false,
  consent_given boolean not null default false,
  consent_captured_at timestamptz,
  consent_by uuid default auth.uid(),
  status text not null default 'active' check (status in ('active', 'revoked', 'expired')),
  enrolled_at timestamptz not null default now(),
  revoked_at timestamptz,
  revoked_by uuid,
  revocation_reason text,
  foreign key (tenant_id, staff_id) references public.staff_members_v630(tenant_id, id) on delete cascade,
  check (consent_given = true)
);

create index if not exists idx_attendance_biometrics_staff
  on public.attendance_biometric_enrollments(tenant_id, staff_id, modality, status);

-- ----------------------------------------------------------------------------
-- 6. Immutable Attendance Event History
-- ----------------------------------------------------------------------------
create table if not exists public.attendance_events (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  location_id uuid not null references public.business_locations(id) on delete restrict,
  staff_id uuid not null,
  device_id uuid,
  event_uuid uuid not null,
  event_type text not null check (event_type in ('CHECK_IN', 'CHECK_OUT', 'BREAK_START', 'BREAK_END')),
  registration_method text not null
    check (registration_method in ('face', 'fingerprint', 'nfc', 'qr', 'manual_correction')),
  event_timestamp timestamptz not null,
  server_received_at timestamptz not null default now(),
  device_sequence_no bigint not null default 0,
  verification_result text not null default 'verified'
    check (verification_result in ('verified', 'liveness_failed', 'offline_verified', 'manager_approved')),
  verification_metadata jsonb not null default '{}'::jsonb,
  sync_batch_id text,
  offline_captured boolean not null default false,
  clock_drift_seconds integer not null default 0,
  is_voided boolean not null default false,
  voided_by_correction_id uuid,
  audit_metadata jsonb not null default '{}'::jsonb,
  foreign key (tenant_id, staff_id) references public.staff_members_v630(tenant_id, id) on delete restrict,
  foreign key (tenant_id, device_id) references public.attendance_devices(tenant_id, id) on delete restrict,
  unique (tenant_id, event_uuid)
);

create index if not exists idx_attendance_events_staff_time
  on public.attendance_events(tenant_id, staff_id, event_timestamp desc);
create index if not exists idx_attendance_events_loc_time
  on public.attendance_events(tenant_id, location_id, event_timestamp desc);
create index if not exists idx_attendance_events_device_seq
  on public.attendance_events(tenant_id, device_id, device_sequence_no);

-- Prevent mutating core immutable columns of attendance_events
create or replace function private.v840_attendance_event_immutability()
returns trigger
language plpgsql
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'Attendance events are immutable and cannot be deleted' using errcode = '42501';
  end if;
  if tg_op = 'UPDATE' then
    if new.tenant_id is distinct from old.tenant_id
       or new.location_id is distinct from old.location_id
       or new.staff_id is distinct from old.staff_id
       or new.device_id is distinct from old.device_id
       or new.event_uuid is distinct from old.event_uuid
       or new.event_type is distinct from old.event_type
       or new.registration_method is distinct from old.registration_method
       or new.event_timestamp is distinct from old.event_timestamp then
      raise exception 'Core attendance event fields are immutable; submit an audited correction instead'
        using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_v840_attendance_events_immutable on public.attendance_events;
create trigger trg_v840_attendance_events_immutable
before update or delete on public.attendance_events
for each row execute function private.v840_attendance_event_immutability();

-- ----------------------------------------------------------------------------
-- 7. Holidays, Leave Types, Leave Balances & Leave Requests
-- ----------------------------------------------------------------------------
create table if not exists public.attendance_holidays (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  location_id uuid references public.business_locations(id) on delete cascade,
  holiday_date date not null,
  name text not null check (length(trim(name)) > 0),
  holiday_type text not null default 'public'
    check (holiday_type in ('public', 'company', 'weekly_off_override')),
  is_paid boolean not null default true,
  active boolean not null default true,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  unique (tenant_id, location_id, holiday_date)
);

create index if not exists idx_attendance_holidays_lookup
  on public.attendance_holidays(tenant_id, holiday_date, active);

create table if not exists public.attendance_leave_types (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  code text not null check (length(trim(code)) > 0),
  name text not null check (length(trim(name)) > 0),
  is_paid boolean not null default true,
  annual_allowance numeric(6,2) not null default 12 check (annual_allowance >= 0),
  requires_approval boolean not null default true,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (tenant_id, id),
  unique (tenant_id, code)
);

create table if not exists public.attendance_leave_balances (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  staff_id uuid not null,
  leave_type_id uuid not null,
  leave_year integer not null check (leave_year between 2020 and 2100),
  allocated_days numeric(6,2) not null default 0 check (allocated_days >= 0),
  used_days numeric(6,2) not null default 0 check (used_days >= 0),
  pending_days numeric(6,2) not null default 0 check (pending_days >= 0),
  carried_forward_days numeric(6,2) not null default 0 check (carried_forward_days >= 0),
  updated_at timestamptz not null default now(),
  foreign key (tenant_id, staff_id) references public.staff_members_v630(tenant_id, id) on delete cascade,
  foreign key (tenant_id, leave_type_id) references public.attendance_leave_types(tenant_id, id) on delete cascade,
  unique (tenant_id, staff_id, leave_type_id, leave_year)
);

create table if not exists public.attendance_leave_requests (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  staff_id uuid not null,
  location_id uuid not null references public.business_locations(id) on delete restrict,
  leave_type_id uuid not null,
  from_date date not null,
  to_date date not null,
  is_half_day boolean not null default false,
  total_days numeric(6,2) not null check (total_days > 0),
  reason text not null check (length(trim(reason)) > 0),
  status text not null default 'pending'
    check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  requested_by uuid default auth.uid(),
  decided_by uuid,
  decided_at timestamptz,
  decision_note text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (tenant_id, staff_id) references public.staff_members_v630(tenant_id, id) on delete restrict,
  foreign key (tenant_id, leave_type_id) references public.attendance_leave_types(tenant_id, id) on delete restrict,
  check (to_date >= from_date)
);

create index if not exists idx_attendance_leave_requests_lookup
  on public.attendance_leave_requests(tenant_id, location_id, status, from_date);

-- ----------------------------------------------------------------------------
-- 8. Attendance Closing Periods & Payroll Transfer Entries
-- ----------------------------------------------------------------------------
create table if not exists public.attendance_periods (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  location_id uuid references public.business_locations(id) on delete restrict,
  period_from date not null,
  period_to date not null,
  status text not null default 'open'
    check (status in ('open', 'under_review', 'finalized', 'transferred', 'reopened')),
  summary_totals jsonb not null default '{}'::jsonb,
  finalized_by uuid,
  finalized_at timestamptz,
  transferred_by uuid,
  transferred_at timestamptz,
  reopened_by uuid,
  reopened_at timestamptz,
  reopen_reason text,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, id),
  check (period_to >= period_from)
);

create index if not exists idx_attendance_periods_scope
  on public.attendance_periods(tenant_id, location_id, period_from, period_to);

create table if not exists public.attendance_period_entries (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  period_id uuid not null,
  staff_id uuid not null,
  location_id uuid not null references public.business_locations(id) on delete restrict,
  wage_basis text not null,
  present_days numeric(8,3) not null default 0,
  half_days numeric(8,3) not null default 0,
  paid_leave_days numeric(8,3) not null default 0,
  unpaid_leave_days numeric(8,3) not null default 0,
  holiday_work_days numeric(8,3) not null default 0,
  payable_days numeric(8,3) not null default 0,
  regular_hours numeric(8,2) not null default 0,
  approved_overtime_hours numeric(8,2) not null default 0,
  computed_base_amount numeric(14,2) not null default 0,
  computed_overtime_amount numeric(14,2) not null default 0,
  staff_earning_id uuid references public.staff_earnings_v630(id) on delete set null,
  transfer_status text not null default 'pending'
    check (transfer_status in ('pending', 'transferred', 'skipped', 'reopened')),
  transferred_at timestamptz,
  foreign key (tenant_id, period_id) references public.attendance_periods(tenant_id, id) on delete cascade,
  foreign key (tenant_id, staff_id) references public.staff_members_v630(tenant_id, id) on delete restrict,
  unique (tenant_id, period_id, staff_id)
);

-- ----------------------------------------------------------------------------
-- 9. Daily Summaries & Correction Requests
-- ----------------------------------------------------------------------------
create table if not exists public.attendance_daily_summaries (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  staff_id uuid not null,
  location_id uuid not null references public.business_locations(id) on delete restrict,
  work_date date not null,
  shift_id uuid,
  policy_id uuid,
  policy_version integer not null default 1,
  policy_snapshot jsonb not null default '{}'::jsonb,
  first_check_in timestamptz,
  last_check_out timestamptz,
  gross_minutes integer not null default 0,
  break_minutes integer not null default 0,
  paid_break_minutes integer not null default 0,
  unpaid_break_minutes integer not null default 0,
  net_work_minutes integer not null default 0,
  late_minutes integer not null default 0,
  early_departure_minutes integer not null default 0,
  eligible_overtime_minutes integer not null default 0,
  approved_overtime_minutes integer not null default 0,
  overtime_approval_status text not null default 'none'
    check (overtime_approval_status in ('none', 'pending', 'approved', 'rejected')),
  attendance_status text not null default 'absent'
    check (attendance_status in ('present', 'half_day', 'absent', 'paid_leave', 'unpaid_leave', 'holiday', 'weekly_off', 'missing_punch')),
  missing_punch_type text not null default 'none'
    check (missing_punch_type in ('none', 'missing_in', 'missing_out', 'unpaired')),
  is_holiday_work boolean not null default false,
  is_weekly_off_work boolean not null default false,
  payable_day_fraction numeric(5,3) not null default 0,
  payable_hours numeric(6,2) not null default 0,
  calculation_version integer not null default 1,
  is_locked boolean not null default false,
  period_id uuid,
  source_event_ids uuid[] not null default '{}'::uuid[],
  calculated_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (tenant_id, staff_id) references public.staff_members_v630(tenant_id, id) on delete restrict,
  foreign key (tenant_id, shift_id) references public.attendance_shifts(tenant_id, id) on delete set null,
  foreign key (tenant_id, policy_id) references public.attendance_policies(tenant_id, id) on delete set null,
  foreign key (tenant_id, period_id) references public.attendance_periods(tenant_id, id) on delete set null,
  unique (tenant_id, staff_id, work_date)
);

create index if not exists idx_attendance_daily_summaries_scope
  on public.attendance_daily_summaries(tenant_id, location_id, work_date);
create index if not exists idx_attendance_daily_summaries_status
  on public.attendance_daily_summaries(tenant_id, work_date, attendance_status, overtime_approval_status);

create table if not exists public.attendance_correction_requests (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  staff_id uuid not null,
  location_id uuid not null references public.business_locations(id) on delete restrict,
  work_date date not null,
  request_kind text not null
    check (request_kind in ('missing_in', 'missing_out', 'time_correction', 'overtime_approval', 'status_override')),
  original_event_id uuid references public.attendance_events(id) on delete set null,
  requested_check_in timestamptz,
  requested_check_out timestamptz,
  requested_overtime_minutes integer,
  requested_status text,
  reason text not null check (length(trim(reason)) > 0),
  status text not null default 'pending'
    check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  requested_by uuid default auth.uid(),
  approved_by uuid,
  approved_at timestamptz,
  decision_note text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (tenant_id, staff_id) references public.staff_members_v630(tenant_id, id) on delete restrict
);

create index if not exists idx_attendance_correction_requests_scope
  on public.attendance_correction_requests(tenant_id, location_id, status, work_date);

-- ----------------------------------------------------------------------------
-- 10. Sync Logs & Audit Trail
-- ----------------------------------------------------------------------------
create table if not exists public.attendance_sync_logs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  device_id uuid not null,
  sync_batch_id text not null,
  events_received integer not null default 0,
  events_inserted integer not null default 0,
  events_duplicate integer not null default 0,
  events_rejected integer not null default 0,
  clock_drift_seconds integer not null default 0,
  status text not null default 'success' check (status in ('success', 'partial', 'failed')),
  error_details jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now(),
  foreign key (tenant_id, device_id) references public.attendance_devices(tenant_id, id) on delete cascade
);

create table if not exists public.attendance_audit_logs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  location_id uuid,
  staff_id uuid,
  device_id uuid,
  entity_type text not null,
  entity_id uuid,
  action text not null,
  before_data jsonb,
  after_data jsonb,
  actor_id uuid default auth.uid(),
  created_at timestamptz not null default now()
);

create index if not exists idx_attendance_audit_logs_lookup
  on public.attendance_audit_logs(tenant_id, created_at desc, entity_type);

-- ----------------------------------------------------------------------------
-- 11. Security Lockdown: rpc_only RLS & Grants
-- ----------------------------------------------------------------------------
do $security$
declare
  t text;
begin
  foreach t in array array[
    'attendance_policies',
    'attendance_shifts',
    'attendance_break_rules',
    'attendance_shift_assignments',
    'attendance_devices',
    'attendance_device_credentials',
    'attendance_device_capabilities',
    'attendance_credentials',
    'attendance_biometric_enrollments',
    'attendance_events',
    'attendance_holidays',
    'attendance_leave_types',
    'attendance_leave_balances',
    'attendance_leave_requests',
    'attendance_periods',
    'attendance_period_entries',
    'attendance_daily_summaries',
    'attendance_correction_requests',
    'attendance_sync_logs',
    'attendance_audit_logs'
  ] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from public, anon, authenticated', t);
    execute format('grant all on public.%I to service_role', t);
    execute format('drop policy if exists rpc_only on public.%I', t);
    execute format('create policy rpc_only on public.%I for all to authenticated using (false) with check (false)', t);
  end loop;
end $security$;

-- ----------------------------------------------------------------------------
-- 12. Register Schema Release #721 (v8.4.0)
-- ----------------------------------------------------------------------------
insert into public.thq_schema_releases (migration_no, schema_version, release_name, notes)
values (
  721,
  'v8.4.0',
  'attendance_workforce_foundation',
  'Phase 1 foundation for THQ Attendance & Workforce Management: policies, shifts, kiosks, credentials, immutable event history, daily summaries, corrections, leave, closing periods, and RBAC.'
)
on conflict (migration_no) do update set
  applied_at = now(),
  notes = excluded.notes;

commit;

notify pgrst, 'reload schema';
