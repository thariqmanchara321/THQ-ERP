-- ============================================================================
-- Migration: 20261201163000_attendance_subscription_entitlement_fix.sql
-- Purpose: Seed 'attendance' module entitlement into subscription_plan_modules
--          for all plans that include 'staff' so platform_update_business_modules_v2
--          allows Admin Panel activation without subscription-plan rejection.
--          Leaves tenant_modules.enabled untouched across all other tenants.
-- Schema release: #729 (v8.5.2)
-- ============================================================================

begin;

insert into public.subscription_plan_modules (plan_id, module_key)
select distinct spm.plan_id, 'attendance'
from public.subscription_plan_modules spm
where spm.module_key = 'staff'
on conflict do nothing;

insert into public.thq_schema_releases (migration_no, schema_version, release_name, notes)
values (
  729,
  'v8.5.2',
  'attendance_subscription_entitlement_fix',
  'Seed attendance module into subscription_plan_modules alongside staff so tenant-level enablement succeeds via platform_update_business_modules_v2.'
)
on conflict (migration_no) do update set
  schema_version = excluded.schema_version,
  release_name = excluded.release_name,
  notes = excluded.notes;

commit;

