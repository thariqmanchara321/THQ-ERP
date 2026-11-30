# THQ ERP — Phase 19: Production Environment Provisioning & Deployment Preparation Report

**Date:** 2026-11-30  
**Repository:** `thariqmanchara321/THQ-ERP`  
**Starting Commit:** `080172f`  
**Current Branch:** `main`  
**Target Architecture:** Windows Desktop (Client & POS), Web (Admin), Android/iOS (Mobile POS & Client Mobile), PostgreSQL 17 (Supabase)  
**Schema Release Baseline:** #720 / v8.3.14 (`20261127193000_sec_phase18_harden_release_storage_bucket.sql`)  

---

## 1. Executive Summary

Phase 19 transitions THQ ERP from development/release preparation toward an isolated, production-grade cloud and client infrastructure. During this phase, Antigravity audited the live Supabase organization, verified database migrations and schema parity, eliminated a critical configuration hazard across all five applications, registered Edge Function security settings, implemented automated production deployment tooling, and executed rigorous verification across the test suites.

### Key Milestones Completed:
1. **Live Supabase Organization & Project Audit:**
   - Identified member organization `lbosoxukfmgcxcqbhiqh` (`thariqmanchara321@gmail.com's Org`).
   - Inspected active projects: `yguzrxcdvyimjrfvtcvp` (`flexi-erp-dev`, Mumbai `ap-south-1`) and `krejepenqgcmnsugbpmv` (`THQ-ERP-MIGRATION-TEST`, Singapore `ap-southeast-1`).
   - Identified the free-tier quota ceiling (2 active projects max) blocking automated non-interactive creation of `flexi-erp-prod`. Documented exact upgrade/pause choices.
2. **Database Migration Parity & Schema Baseline #720:**
   - Pushed and verified pending schema release #719 (`20261126173000_audit_integrity_eval_ambiguity_fix_v8313.sql`) and release #720 (`20261127193000_sec_phase18_harden_release_storage_bucket.sql`) to `flexi-erp-dev`.
   - Confirmed full remote database synchronization across all 337 migration files.
3. **Application Configuration & Fallback Hardening:**
   - Hardened `SupabaseConfig` in `client_app`, `pos_app`, `admin_panel`, `client_mobile`, and `mobile_pos`.
   - Eliminated the risk of release builds defaulting to production mode while silently connecting to the development Supabase database.
   - Enforced fail-fast `StateError` assertion: any build declaring `THQ_ENV=production` that points to `yguzrxcdvyimjrfvtcvp` or uses the development publishable key immediately halts execution at startup.
   - Added 10 automated unit tests (`supabase_config_test.dart`), all passing.
4. **Edge Functions Gateway & JWT Configuration:**
   - Updated `supabase/config.toml` to declare explicit gateway verification flags for all 7 functions (`app-release-download: false`, `thq-api: true`).
5. **Production Deployment Orchestrator:**
   - Created `tools/production_deploy.ps1` with strict dev-target safety locks, dry-run simulation, migration pushes, and Edge Function deployment.
6. **Full Suite Verification:**
   - Verified 189 tests in `packages/erp_core` (100% pass).
   - Verified 62 tests in `apps/pos_app` (100% pass).
   - Verified 10 tests in `apps/client_app` (100% pass).
   - Ran `flutter analyze` with 0 errors across modified files.

---

## 2. Infrastructure & Organization Audit

### 2.1 Current Supabase Organization Hierarchy
- **Organization ID:** `lbosoxukfmgcxcqbhiqh`
- **Owner Account:** `thariqmanchara321@gmail.com`
- **Active Projects (2/2 Free Plan Allocation):**
  1. `yguzrxcdvyimjrfvtcvp` (`flexi-erp-dev`):
     - Region: `ap-south-1` (Mumbai, India)
     - Status: `ACTIVE_HEALTHY`
     - Engine: PostgreSQL 17.6
     - Role: Active Development & Certification Sandbox
  2. `krejepenqgcmnsugbpmv` (`THQ-ERP-MIGRATION-TEST`):
     - Region: `ap-southeast-1` (Singapore)
     - Status: `ACTIVE_HEALTHY`
     - Role: Standalone Migration Testing Instance

### 2.2 Provisioning Dependency & Action Paths for `flexi-erp-prod`
When attempting automated non-interactive provisioning via `npx supabase projects create flexi-erp-prod --org-id lbosoxukfmgcxcqbhiqh --region ap-south-1`, Supabase returned HTTP 400: `Member has reached the maximum number of active free projects (2)`.

To proceed with production provisioning, the user has two clear options:

| Option | Action Required | Cost | Production Suitability |
| :--- | :--- | :--- | :--- |
| **Option A (Recommended)** | Upgrade Organization `lbosoxukfmgcxcqbhiqh` to **Supabase Pro** at `https://supabase.com/dashboard/org/lbosoxukfmgcxcqbhiqh/billing` | \$25 / month | **High (Commercial Grade)**. Includes daily automated backups with 7-day Point-in-Time Recovery (PITR), prevents auto-pausing after 7 days of inactivity, provides 100,000 monthly active users, and larger database compute. |
| **Option B (Free Tier)** | In the Supabase Dashboard, delete or pause the temporary `THQ-ERP-MIGRATION-TEST` (`krejepenqgcmnsugbpmv`) project | \$0 | **Medium (Staging/Initial Pilot)**. Frees 1 project slot allowing Antigravity to provision `flexi-erp-prod`. Projects pause after 7 days of inactivity. |

---

## 3. Database Migration Baseline & Verification

### 3.1 Migration Ledger Summary
- **Total Local Migrations:** 337 files
- **Baseline Migration:** `20260830105539_v500_build25_transaction_controls.sql`
- **Latest Schema Release:** #720 (`20261127193000_sec_phase18_harden_release_storage_bucket.sql`)
- **Remote Verification:**
  - Pushed migrations `20261126173000` (Schema release #719) and `20261127193000` (Schema release #720) to `flexi-erp-dev`.
  - Queried `public.thq_schema_releases`:
    - #720: `sec_phase18_harden_release_storage_bucket` (v8.3.14) — APPLIED
    - #719: `audit_integrity_eval_ambiguity_fix_v8313` (v8.3.13) — APPLIED
    - #718: `sec_phase15_multi_tenant_and_location_hardening` (v8.3.12) — APPLIED
  - `npx supabase db push --dry-run` confirms: `Remote database is up to date.`

---

## 4. Edge Functions Security & Deployment Matrix

All 7 Edge Functions in `supabase/functions/` were audited for invocation access, JWT enforcement, and environment variable requirements:

| Function Name | JWT Enforcement (`verify_jwt`) | Primary Role | Required Environment Variables |
| :--- | :--- | :--- | :--- |
| `username-login` | `false` (Gateway Public) | Pre-auth username/tenant credential verification | `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY`, `SUPABASE_ANON_KEY` |
| `device-activate` | `false` (Gateway Public) | Hardware fingerprinted terminal activation | `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY` |
| `app-release-download`| `false` (Token-based) | Signed Windows `.exe` installer streaming | `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY` |
| `thq-api` | `true` (Enforced) | Standard multi-tenant REST gateway | `SUPABASE_URL`, `SUPABASE_ANON_KEY` |
| `manage-business-users-v31`| `true` (Enforced) | Administrative staff and role provisioning | `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY` |
| `manage-tenant-users-v32` | `true` (Enforced) | Tenant user credential management | `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY` |
| `delete-business-v41` | `true` (Enforced) | Multi-tenant cascade business removal | `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY` |

`supabase/config.toml` was updated to explicitly declare `app-release-download` with `verify_jwt = false` and `thq-api` with `verify_jwt = true`.

---

## 5. Application Configuration Hardening

### 5.1 Defect Remediated
Previously, `SupabaseConfig` across the applications contained:
```dart
static const String url = String.fromEnvironment('SUPABASE_URL', defaultValue: 'https://yguzrxcdvyimjrfvtcvp.supabase.co');
static const String environment = String.fromEnvironment('THQ_ENV', defaultValue: 'production');
```
If compiled without `--dart-define` parameters, the applications believed they were running in production while connecting directly to the development Supabase project.

### 5.2 Remediated Architecture
The updated `SupabaseConfig` introduces intelligent environment resolution and strict fail-fast validation:
1. **Default Environment:** Without explicit flags, if `url` points to `yguzrxcdvyimjrfvtcvp`, `environment` defaults safely to `'development'`.
2. **Fail-Fast Guard:** If `environment == 'production'`:
   - Accessing `SupabaseConfig.url` while configured with `yguzrxcdvyimjrfvtcvp` throws a fatal `StateError`.
   - Accessing `SupabaseConfig.publishableKey` while configured with the development publishable key throws a fatal `StateError`.
3. **Applied Across All Five Applications:**
   - `apps/client_app/lib/config/supabase_config.dart`
   - `apps/pos_app/lib/config/supabase_config.dart`
   - `apps/admin_panel/lib/config/supabase_config.dart`
   - `apps/client_mobile/lib/config/supabase_config.dart`
   - `apps/mobile_pos/lib/config/supabase_config.dart`

---

## 6. Production Secrets & Configuration Inventory

When configuring GitHub Actions (`vars.*` and `secrets.*`) and the production Supabase project (`flexi-erp-prod`), the following inventory is required:

### 6.1 GitHub Actions Repository Secrets
- `PROD_SUPABASE_ACCESS_TOKEN`: Personal Access Token from Supabase account settings for automated CLI deploys.
- `PROD_SUPABASE_DB_PASSWORD`: Master password for PostgreSQL connection on `flexi-erp-prod`.
- `PROD_SUPABASE_SERVICE_ROLE_KEY`: Secret service role key for Edge Functions and updater publishing.
- `WINDOWS_CERT_BASE64`: Base64 encoded `.pfx` code-signing certificate for Authenticode signing.
- `WINDOWS_CERT_PASSWORD`: Password for code-signing certificate.
- `ANDROID_KEYSTORE_BASE64`: Base64 encoded Android release keystore.
- `ANDROID_KEYSTORE_PASSWORD`: Password for Android keystore.
- `ANDROID_KEY_ALIAS`: Alias of Android upload key.
- `ANDROID_KEY_PASSWORD`: Password for Android key.

### 6.2 GitHub Actions Repository Variables
- `PROD_SUPABASE_PROJECT_REF`: The 20-character reference ID of `flexi-erp-prod`.
- `PROD_SUPABASE_URL`: `https://<prod-project-ref>.supabase.co`.
- `PROD_SUPABASE_ANON_KEY`: Public publishable key for client app builds.

---

## 7. Production Deployment Tooling

A dedicated deployment orchestrator has been added at `tools/production_deploy.ps1`.

### Key Features:
- **Dev-Target Safety Lock:** Automatically aborts if `-TargetProjectRef` is `yguzrxcdvyimjrfvtcvp`, unless `-AllowDev` is explicitly provided.
- **Pre-flight Audit:** Inspects local migration count, checks schema release #720, and verifies Edge Function directories.
- **Dry-Run Simulation:** Supports `-DryRun` for both migrations and Edge Function deployments.
- **Verification Mode:** Supports `-VerifyOnly` for quick non-destructive pre-flight audits.

---

## 8. Controlled Release Approval Gate

> [!IMPORTANT]
> **Production Approval Gate Active:**  
> In accordance with the Phase 19 instructions, Antigravity has prepared all tooling, configurations, migration baselines, and safety checks. **No live production database has been altered or created without user authorization.**
>
> **Next Action Required from User:**
> 1. Select Supabase provisioning path: Upgrade organization `lbosoxukfmgcxcqbhiqh` to Pro, or delete/pause `THQ-ERP-MIGRATION-TEST`.
> 2. Once provisioned, execute `tools/production_deploy.ps1 -TargetProjectRef <new-prod-ref> -PushMigrations -DeployFunctions` to complete the production rollout.
