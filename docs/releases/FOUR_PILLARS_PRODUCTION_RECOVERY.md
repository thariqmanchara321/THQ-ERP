# THQ ERP Production Release, Recovery & Hardware Checklist

**Supabase Production Project:** `flexi-erp-dev` (`yguzrxcdvyimjrfvtcvp`, `ap-south-1`, PostgreSQL `17.6.1.155`)  
**Release Branch:** `release/thq-erp-production`  
**Schema Releases Verified on Production:** `#721`–`#734` (`v8.4.0`–`v8.5.7`, Attendance & Workforce) and `#735`–`#744` (`v8.6.0`–`v8.9.1`, Four Pillars Intelligence)  

---

## 1. Backup & Recovery Prerequisite (Blocker Status)

- **Observed Production Configuration (`yguzrxcdvyimjrfvtcvp`, Org `lbosoxukfmgcxcqbhiqh`):**
  - Postgres settings: `archive_mode = on`, `wal_level = logical`, `max_wal_senders = 5`.
  - `supabase backups list --project-ref yguzrxcdvyimjrfvtcvp`: `walg_enabled: true`, `pitr_enabled: false`, `backups: []`, `physical_backup_data: {}` (no scheduled cloud physical backups or PITR add-on active on current project plan).
  - Workstation CLI check: `pg_dump` and `docker` are not installed locally, so CLI `supabase db dump --linked` cannot produce an offline dump from this machine without PostgreSQL client tools.
- **Required Action Before Future Production Migrations:**
  1. Enable Pro-tier automated daily backups and Point-in-Time Recovery (PITR) on `yguzrxcdvyimjrfvtcvp` via Supabase Dashboard Billing/Add-ons (or install PostgreSQL 17 `pg_dump` to capture verified off-repo encrypted logical snapshots before schema edits).
  2. Re-run `npx supabase backups list --project-ref yguzrxcdvyimjrfvtcvp` and verify a non-empty recoverable backup timestamp before any DB-mutating migration.

## 1A. Staged Production Deployment Plan (Gated)

1. **Gate 1 — Backup & PR Approval:** Confirm recoverable backup/PITR on `yguzrxcdvyimjrfvtcvp` and merge PR `release/thq-erp-production` -> `main` (`gh auth login` or GitHub web UI).
2. **Gate 2 — Security Follow-Up Migration (`#745`):** Apply additive `REVOKE ALL ON FUNCTION ... FROM PUBLIC, anon;` across the 25 `_v860` `SECURITY DEFINER` RPCs (keep existing `grant execute ... to authenticated, service_role`), preserving all `thq_context_assert_v860` checks.
3. **Gate 3 — Edge Gateway:** Re-verify `thq-api` (`verify_jwt = true`) and all 13 active Edge Functions (`kiosk-activate`, `kiosk-sync`, etc.).
4. **Gate 4 — Signed Client Rollout:** Host `apps/client_app/build/web` and `apps/admin_panel/build/web`; distribute `thq_business.exe`, `thq_pos.exe`, `client_mobile` APK, and `mobile_pos` APK; provision `apps/attendance_kiosk/android/key.properties` before building/distributing signed kiosk APK.

## 2. Database Recovery & Rollback Procedure

- **Preferred Policy (Data-Integrity-First):** Never run destructive rollbacks or `DROP TABLE` / `supabase db reset` on production. Migrations `#721`–`#744` separate derived intelligence tables (`thq_domain_events`, `dna_*`, `thq_search_documents`, `warehouse_*`) from authoritative accounting (`journal_entries`, `journal_lines`, `sales`, `purchases`) and stock (`location_stock_balances`, `location_stock_movements`) tables.
- **Forward-Fix Protocol:**
  1. Diagnose failing RPC or trigger via `npx supabase inspect db calls --linked`, `blocking --linked`, or `thq_outbox_health_v860`.
  2. Disable failing cron pump temporarily if needed via SQL (`cron.unschedule('thq_domain_events_pump_v860')`) without altering ERP ledger commits.
  3. Issue an additive, backward-compatible forward migration (rebuilding derived search/DNA projections via `search_rebuild_index_v860` / `dna_rebuild_index_v860` if needed).
- **Pending Security Hardening Follow-Up (Hold Until Backups Confirmed):**
  - 25 `SECURITY DEFINER` RPCs in `public` (`customer_intelligence_radar_v860`, `erp_intelligence_action_*_v860`, `visual_inventory_*_v860`, `thq_ask_assistant_v860`, `thq_command_prepare_v860`, etc.) still retain default PostgreSQL `PUBLIC`/`anon` `EXECUTE` privilege even though `thq_context_assert_v860` blocks `anon` at runtime with `42501`. Apply `REVOKE ALL ON FUNCTION ... FROM PUBLIC, anon;` cleanly once backups/PITR are active.

## 3. Edge Function Rollback Procedure

- **`thq-api` (`verify_jwt = true`, `v19` active on `yguzrxcdvyimjrfvtcvp`):**
  1. Keep `verify_jwt = true` in `supabase/config.toml` at all times.
  2. To revert `thq-api` after a regression, check out the last known-good commit (`c9a5bcd` or `2cf79dd`) in an isolated directory and redeploy using:
     `npx supabase functions deploy thq-api --use-api --project-ref yguzrxcdvyimjrfvtcvp`
  3. Validate 5-app contexts and `403` isolation immediately via HTTP smoke check.

## 4. Application Rollback & Release Artifact Integrity

- **Web (`client_app`, `admin_panel`):** Keep immutable copies of previous `build/web` bundles in release storage so static CDN/host rollback takes `< 1m` by repointing assets.
- **Windows Desktop (`client_app`, `pos_app`):** Retain signed installer/binary archive of the prior `8.2.2+19` `Release` directory; SQLCipher local databases remain forward-compatible, and failed upgrades revert by restoring the previous executable bundle.
- **Android (`client_mobile`, `mobile_pos`, `attendance_kiosk`):** Version codes (`+19`) are strictly monotonic; store rollback uses Staged Rollout halt or shipping a higher version code hotfix build (`attendance_kiosk` requires provisioning `apps/attendance_kiosk/android/key.properties` from a secure keystore before Google Play/MDM release).
- **Important Environment Flag Note (`KioskConfig` / `SupabaseConfig`):** Because `yguzrxcdvyimjrfvtcvp` serves as both development and production until a dedicated second Supabase ref is provisioned, default release builds connect to `yguzrxcdvyimjrfvtcvp` cleanly; do not pass `--dart-define=THQ_ENV=production` without overriding `SUPABASE_URL` / `SUPABASE_PUBLISHABLE_KEY` or updating the ref guard.

## 5. Incident & Monitoring Checklist

- Monitor `thq_outbox_health_v860` in Admin System Health (`pending`, `failed`, `dead_letter` counts, and freshness of all 5 projections: `business_brain`, `business_dna`, `search_index`, `sync_version`, `visual_inventory`).
- Requeue transient dead-letter events via Admin `Retry DLQ` (`thq_events_retry_dlq_v860`).
- Verify `app_error_logs` and Supabase Edge Function logs (`thq-api`, `kiosk-sync`) after every deployment.

## 6. Pending Hardware Acceptance Checklist

- [x] **Workstation A4 Printer:** `Brother DCP-T720DW Printer` detected (`Normal` status).
- [ ] **Android Physical Device (`client_mobile`, `mobile_pos`, `attendance_kiosk`):** Connect test Android phone via ADB; install signed APKs; validate camera QR scan, offline sync replay, and kiosk pinning/LockTask.
- [ ] **USB / Bluetooth Barcode Scanner:** Test rapid wedge HID scanning in THQ Business Attendance & Visual Inventory Guided Picking (`1366x768` laptop browser + desktop).
- [ ] **Thermal Label Printer & 80mm Receipt Printer:** Verify physical 80mm ESC/POS checkout receipts and shelf/bin barcode labels.
