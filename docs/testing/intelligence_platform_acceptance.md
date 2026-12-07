# THQ ERP Four-Pillar Intelligence Ecosystem — Acceptance & PR Readiness Record

**Branch:** `feat/four-pillars-intelligence`  
**Environment:** `flexi-erp-dev` (`yguzrxcdvyimjrfvtcvp`)  
**Permanent Test Tenant:** Butterfly Portal (`a659b6de-885d-44ed-9fa7-93eefa7d47d2` / `BIZ-A659B6DE885D`)  
**Migrations Range:** `#735` (`v8.6.0`) through `#744` (`v8.9.1`)  
**Edge Gateway Deployed:** `thq-api` on `yguzrxcdvyimjrfvtcvp`  

## 1. Consolidated Workflow & Integration Verification (`flexi-erp-dev`)

- **Supabase SQL Acceptance (`supabase/tests/test_four_pillars_ecosystem.sql`):** Passed with exit code `0` against `flexi-erp-dev`.
- **Schema Releases Verified in `public.thq_schema_releases`:** Sequential releases `735` (`v8.6.0`, `four_pillars_outbox_and_context_core`) through `744` (`v8.9.1`, `four_pillars_vi_concurrency_lock`).
- **All 5 App Contexts via `thq_effective_context_v860`:** Verified for `client`, `pos`, `mobile_pos`, `client_mobile`, and `admin` scopes (`roles: ["owner"]`, `can_view_all: true`).
- **Business Brain v2 & Controlled Approval Workflow:** Verified Purchase Planner -> Prepare/Decide/Execute -> downstream `purchase_requests_v484` creation (`id: 864f85b5-22e6-4b27-abbe-1e5698e0320f`, `request_number: PR-INT-20261207095425-e975`, `line_count: 1`, `status: draft`).
- **What-If Simulations & Ledger Invariance:** Verified 10 real-baseline simulation scenarios plus ledger counts unchanged post-simulations (`sales: 58`, `purchases: 16`, `journals: 147`, `stock_sum: 5741.000`).
- **Visual Inventory Concurrency Race Test (`#744`):** 4 parallel threads each requesting `60%` of `on_hand` via `visual_inventory_bin_allocate_v860` serialized cleanly under `pg_advisory_xact_lock`: `succeeded: 1`, `rejected_ceiling: 3`, `invariant_satisfied: true`.
- **Event Outbox & DLQ Recovery:** Verified `thq_events_retry_dlq_v860` (`requeued: 1`, `pump_result: {processed: 4, completed: 4, failed: 0}`) and `thq_outbox_health_v860` reporting all 5 projections `fresh` (`business_brain`, `business_dna`, `search_index`, `sync_version`, `visual_inventory`).

## 2. Security, Isolation & Role Masking Verification

- **Restricted Employee (`thq_test_employee`, location `BFLY01`):**
  - Cross-location isolation & search masking verified (`PASS`).
  - Restricted financial masking in Universal Ask & What-If simulations verified (`PASS`).
  - `purchase-planner` and `supplier-negotiation` rejected cross-role/unauthorized calls with HTTP `403` (`42501`), and `WH01` location requests rejected with HTTP `403`.
- **Secret Scan (`git diff feat/attendance-workforce-platform..HEAD`):** `0` leaked credentials, private keys, or hardcoded tokens found (43 `grant execute ... to authenticated, service_role;` SQL grants only).

## 3. Flutter Static Analysis, Tests & Cross-Viewport Browser Verification

- **`apps/client_app`:** `flutter analyze --no-pub` (10 touched files) -> `No issues found!`; `flutter test --no-pub test/four_pillars_ui_test.dart` -> `3` tests passed (including mobile `390x844`, tablet `768x1024`, and desktop `1280x800` layouts for `ThqUniversalCommandModal`).
- **`apps/client_mobile`:** `flutter analyze --no-pub` (7 touched files) -> `No issues found!`; `flutter test --no-pub test/mobile_visual_inventory_offline_test.dart` -> `1` test passed (`MobileVisualInventoryService queues, recovers interrupted, and syncs idempotently`).
- **`apps/mobile_pos`:** `flutter analyze --no-pub` (3 touched files) -> `No issues found!`; `flutter test --no-pub test/pos_session_permissions_test.dart` -> `1` test passed (`PosSession evaluates roles, exact permissions, and wildcard grants`).
- **`apps/pos_app`:** `flutter analyze --no-pub lib/screens/client_home_screen.dart` -> `No issues found!`.
- **`apps/admin_panel`:** `flutter analyze --no-pub` (3 touched files) -> `No issues found!`.
- **`packages/erp_core`:** `flutter test --no-pub` -> `206` tests passed.
- **Flutter Web Release & Headless Browser CDP Verification:** `flutter build web --release --no-pub` succeeded (`188.7s`); verified in Google Chrome and Microsoft Edge at `1440x900`, `1366x768`, `834x1194`, and `390x844` (`hasFlutterMount: true`, `scrollWidth == clientWidth`, `console_errors: []`, `exceptions: []`, `http_errors: []`).

## 4. Physical Hardware Check & Scope Constraints

- **Printer Present:** `Brother DCP-T720DW Printer` (`Normal` status + LAN queue).
- **Unavailable Hardware (Not Connected to Workstation):** Android device over ADB (`NO_ADB_FOUND`), physical USB/Bluetooth barcode scanner, and thermal label printer; offline mobile visual inventory queueing and barcode parsing remain verified via automated unit tests instead of physical hardware capture.
- **Unmodified Baseline Guard:** Pre-existing local changes in `tools/production_deploy.ps1` remain unstaged and untouched; production deployment and domain purchase were not executed.
