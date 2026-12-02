# THQ ERP — Attendance & Workforce Platform Deployment, Physical Pilot & Acceptance Runbook

## 1. Validated Architecture Summary
- **Shared Backend (Supabase — `flexi-erp-dev`):**
  - `20261130100000_attendance_workforce_foundation.sql` (Schema `#721` `v8.4.0`): Core attendance tables, `rpc_only` RLS policies, RBAC permissions, module registration (`attendance`).
  - `20261130101000_attendance_core_rpcs_and_engine.sql` (Schema `#722` `v8.4.1`): Calculation engine, kiosk activation/auth/directory/ingest RPCs, workspace RPC, self-service RPC, closing RPC.
  - `20261130102000_attendance_workforce_intelligence_v840.sql` (Schema `#723` `v8.4.2`): Operations Intelligence `workforce_intelligence_v830` integration with backward-compatible fallback to `staff_attendance_v630`.
  - `20261130103000_attendance_admin_kiosk_oversight.sql` (Schema `#724` `v8.4.3`): Platform admin oversight (`platform_attendance_kiosks_v840`).
  - `20261130110000_attendance_phase10_hardening.sql` (Schema `#725` `v8.4.4`): QR HMAC `signing_secret` issuance/directory delivery, employment window (`joined_on`/`left_on`) calculation boundary guard, split-shift `split_end_time` support, chronological sync batch sorting + clock-drift flag, duplicate open period guard, and idempotent `transfer_to_payroll`.
  - `20261130111000_attendance_redact_signing_secret.sql` (Schema `#726` `v8.4.5`): Redacts `signing_secret` from manager workspace outputs (`credentials_list`, `employee_detail`) so signing secrets remain scoped strictly to authenticated kiosk devices.
  - `20261130120000_attendance_phase12_manual_ops_and_reports.sql` (Schema `#727` `v8.5.0`): Adds 20 granular attendance permissions (`attendance.manual_create`, `attendance.manual_adjust`, `attendance.status_change`, `attendance.break_manage`, `attendance.reopen`, `attendance.payroll_transfer`, `attendance.reports_view`, `attendance.reports_export`, `attendance.audit_view`, etc.), manual entry/edit with immutable kiosk voiding (`is_voided = true`, `voided_by_correction_id`), audited `override_*` columns preserving `original_status` / `original_net_work_minutes`, `manual_bulk_entry` with partial-row error reporting, `break_manage`, `leave_apply`, `holiday_delete`, `audit_list`, `permissions_overview`, and expanded single-source `reports` outputs.
- **Edge Functions (`verify_jwt = false`):**
  - `kiosk-activate`: Claims one-time activation code (`sha256` matched), returns raw `device_secret` once, binds `installation_id`.
  - `kiosk-sync`: Authenticates `device_id` + `device_secret` hash for `authenticate`/`heartbeat`, `directory`, and chronological idempotent `sync_events`.
- **Applications:**
  - `apps/attendance_kiosk`: Dedicated Android kiosk app (`com.thq.erp.attendance_kiosk`, `versionName 1.0.0`, `versionCode 1`, `minSdk 24`, `targetSdk 36`) with `KioskDeviceAdminReceiver` + `DevicePolicyManager` Lock-Task allowlisting (`KioskLockService`), Android `NfcAdapter` reader mode + HID USB input (`KioskNfcService`), hardened `MobileScanner` QR camera dialog (single-capture guard, torch/camera flip, error recovery), keep-screen-on, `BootCompletedReceiver` (`BOOT_COMPLETED` / `MY_PACKAGE_REPLACED`), encrypted local queue (`FlutterSecureStorage`) preserved on unbind/revocation, and persistent QR nonce replay store.
  - `apps/client_app`: `AttendanceScreen` with all 15 workforce management workflows across 11 tabs (`Dashboard`, `Register & Manual`, `Employee History`, `Shifts & Breaks`, `Credentials & Kiosks`, `Approvals`, `Leave & Holidays`, `Policies & Access`, `Closing & Payroll`, `Reports & Print`, `Audit History`), `showManualAttendanceDialog` (punch/break entry + overnight + status-only override + deterministic preview), `showBulkAttendanceDialog` (preview + partial-failure summary), `showDayInspectorDialog` (effective vs original comparison + immutable kiosk evidence), and `AttendanceReportService` (all 20 standard reports with CSV, Excel `.xlsx`, PDF, and A4 Print).
  - `apps/admin_panel`: Module activation (`attendance`) and `AttendanceKiosksAdminScreen`.
  - `apps/client_mobile`: `MobileAttendanceSelfServicePage` (view attendance, shifts, leave balances, submit leave/correction requests; kiosk-only policy blocks direct mobile check-in/check-out).

---

## 2. Release Signing Setup (Fail-Closed Workflow)

`apps/attendance_kiosk/android/app/build.gradle.kts` reads release signing externally (never committed to Git). If `-RequireReleaseSigning` (or `THQ_REQUIRE_RELEASE_SIGNING=true`) is passed without complete credentials, the build fails closed.

1. **Generate the `thq-attendance-kiosk` key alias (interactive password prompt — never pass passwords on CLI history):**
   ```powershell
   keytool -genkeypair -v -keystore "$env:USERPROFILE\.thq\keys\thq-mobile-release.jks" -alias thq-attendance-kiosk -keyalg RSA -keysize 4096 -validity 10000
   ```
   *(Or create a dedicated release keystore outside Git at `%USERPROFILE%\.thq\keys\thq-attendance-release.jks`.)*
2. **Provide signing config via either option (both ignored by `.gitignore`):**
   - **Option A (`key.properties`):** Copy `apps/attendance_kiosk/android/key.properties.example` to `apps/attendance_kiosk/android/key.properties` and set real `storeFile`, `storePassword`, `keyAlias=thq-attendance-kiosk`, and `keyPassword`.
   - **Option B (Environment variables — override `key.properties`):** Set `THQ_ANDROID_KEYSTORE_PATH`, `THQ_ANDROID_KEYSTORE_PASSWORD`, `THQ_ATTENDANCE_KEY_ALIAS`, and `THQ_ATTENDANCE_KEY_PASSWORD`.
3. **Build & verify signed release APK:**
   ```powershell
   & .\tools\mobile_release\BUILD_ATTENDANCE_KIOSK_RELEASE.ps1 -RequireReleaseSigning -OutputRoot "$env:USERPROFILE\THQ_Releases\attendance-kiosk"
   ```
- **Current Development Build Record (Debug Keystore — Dev Only):**
  - Artifact: `apps/attendance_kiosk/build/app/outputs/flutter-apk/app-release.apk` (`67,579,688` bytes / `64.4 MB`)
  - Package & Version: `com.thq.erp.attendance_kiosk` (`versionCode=1`, `versionName=1.0.0`, `minSdk=24`, `targetSdk=36`, `compileSdk=37`)
  - APK SHA-256: `CC41FD70EF8835FF1EC3E995D5BDB697D0069721DC41C93620B3F91AF2D79F32`
  - Signing Certificate: `CN=Android Debug` (Debug Keystore SHA-256 `4a0353ca4b3ab6d0670c62cb2ab5df4342c716492897a38227c53fa598907c3c`) — **NOT for production/fleet distribution**.

---

## 3. Managed Android Kiosk & Device-Owner Provisioning

- **Standard Screen Pinning (`mode = pinned`):** Calling `startLockTask()` without Device Owner triggers standard Android screen pinning. Users/staff can exit according to OS pinning gestures; it does **not** provide managed kiosk lockdown.
- **Managed Lock-Task Mode (`mode = locked`, `deviceOwner = true`, `lockTaskPermitted = true`):**
  1. Provision a factory-reset or unprovisioned dedicated tablet via Android Enterprise MDM (QR provisioning) or ADB (before adding Google accounts):
     ```powershell
     adb shell dpm set-device-owner com.thq.erp.attendance_kiosk/.KioskDeviceAdminReceiver
     ```
  2. When launched as Device Owner, `MainActivity.kt` automatically calls `DevicePolicyManager.setLockTaskPackages(...)` and `startLockTask()`, allowing locked single-app kiosk mode and permitting Android 10+ `BOOT_COMPLETED` auto-launch without Display-Over-Other-Apps exemptions.

---

## 4. Physical Pilot Execution Checklist

1. **Backend & Tenant Isolation:** Confirm releases `#721`–`#726` and Edge Functions `kiosk-activate` / `kiosk-sync` are active; enable `attendance` module **only** for the designated pilot tenant (with `staff` enabled).
2. **APK Installation & Security Hygiene:** Install release-signed APK via `adb install -r` or MDM; grant `android.permission.CAMERA`. Unlock Kiosk Admin (default PIN `2580`) and immediately click **Change Admin PIN** (`setAdminPin` enforces >= 4 chars and rejects `2580`; an in-app orange banner warns while the default PIN remains active).
3. **Policy, Shifts & Binding:** Save default attendance policy (`max_clock_drift_seconds`) & shifts in Client App, register kiosk for the dedicated pilot branch, obtain Activation Code, and bind in `KioskActivationScreen`.
4. **QR Validation (Primary):** Enroll QR badges, test camera preview/focus/torch/camera flip across distances & lighting, duplicate scan rejection, expired/wrong-tenant rejection, and replay rejection across restart.
5. **NFC/RFID Validation (Optional — Exclude for QR-Only Pilot):** Test built-in `NfcAdapter` reader tap and/or HID USB reader matching enrolled credential hashes (`nfc_card` / `rfid_card`) and unknown/revoked card rejection. **Security limitation:** raw NFC UID alone is not cryptographic proof of identity and should remain secondary to server-authorized active/revoked status or signed credentials.
6. **Offline Capture & Sync Soak:** Disconnect Wi-Fi, record `Check In → Start Break → End Break → Check Out`, force-close and restart app (and reboot if Device Owner), verify pending count persists, reconnect Wi-Fi, confirm chronological sync and duplicate idempotency. Respond to failed sync indicators via Kiosk Admin sync error readout and `Force Sync Now`.
7. **Closing, Payroll Reconciliation & Revocation:** Run `Review Current Period` → resolve missing punches/OT → `Finalize` → test `Reopen` → re-`Finalize` → `Transfer to Payroll` (`staff_earnings_v630` creates 1 row idempotently, zero automatic payments). Verify kiosk `Revoke` returns HTTP `403` while preserving unsynced offline records.

---

## 5. Hardware Capabilities & Vendor Readiness Matrix

| Capability | Current Architecture & Adapter | Pilot Status | Remaining Vendor / Hardware Requirement |
|---|---|---|---|
| **QR Badge** | `QrBadgeAdapter` + `mobile_scanner` + `SignedAttendanceQrToken` (HMAC-SHA256 + persistent nonce store) | **Primary Pilot Method** (automated & Android 15 emulator verified) | Physical tablet camera optics/lighting/angle field validation |
| **NFC / RFID** | `NfcCardAdapter` + Android `NfcAdapter.enableReaderMode` (`com.thq.erp/kiosk_nfc`) + HID USB fallback | **Optional / Pending Physical Hardware Test** | Physical NFC-enabled Android device + ISO14443/MIFARE cards or HID USB reader |
| **Face Recognition** | `FaceRecognitionAdapter` (`FaceCaptureDriver` SPI with liveness gate) | **Optional / Disabled for Pilot** | OEM/vendor liveness SDK plugin implementing `FaceCaptureDriver` |
| **Fingerprint** | `FingerprintAdapter` (`FingerprintScannerDriver` SPI) | **Optional / Disabled for Pilot** | External USB/UART 1:N fingerprint hardware + OEM SDK (phone lockscreen biometrics disallowed) |

---

## 6. Phase 11.2 Pilot Acceptance Ledger

| Test | Status | Evidence & Notes |
|---|---|---|
| APK build | Verified | `flutter build apk --release` succeeded (`67,579,688` bytes / `64.4 MB`, SHA-256 `CC41FD70EF8835FF1EC3E995D5BDB697D0069721DC41C93620B3F91AF2D79F32`) |
| APK installation | Verified (Emulator Only) | Phase 11.1 APK (`com.thq.erp.attendance_kiosk`, `v1.0.0+1`) installed cleanly on Android 15 `Medium_Tablet` emulator (`emulator-5554`, SDK 35); **Physical tablet install: BLOCKED — HARDWARE UNAVAILABLE** |
| Emulator runtime | Verified | Cold start, tablet activation UI, permissions (`CAMERA`, `NFC`, `RECEIVE_BOOT_COMPLETED`), `BootCompletedReceiver`, `KioskDeviceAdminReceiver`, zero crashes in `logcat` |
| Physical camera QR | BLOCKED — HARDWARE UNAVAILABLE | No physical Android hardware attached (`adb devices -l` empty); emulator cannot validate real camera optics/lighting |
| QR replay protection | Verified | Automated HMAC-SHA256 verification, tamper rejection, and cross-restart persistent nonce replay tests pass (`widget_test.dart`, `attendance_calculation_engine_test.dart`) |
| Physical NFC | BLOCKED — HARDWARE UNAVAILABLE | Optional for QR-only pilot; emulator lacks NFC radio (`android.hardware.nfc = false`); UID-only limits documented |
| USB RFID | BLOCKED — HARDWARE UNAVAILABLE | Optional; HID keyboard wedge dialog path implemented; no physical USB reader connected |
| Standard screen pinning | Verified (Emulator) | Verified `mLockTaskModeState=PINNED` on Android 15 emulator Task 17 via `am task lock`; `DeviceOwner=false`, `LockTaskPermitted=false` |
| Managed Lock-Task | Pending physical Device Owner provisioning | `KioskDeviceAdminReceiver`, `isLockTaskPermitted`, and `setLockTaskPackages` implemented; requires unprovisioned physical tablet or MDM `set-device-owner` to verify `mode=locked` |
| Physical reboot/auto-launch | BLOCKED — HARDWARE UNAVAILABLE | `BootCompletedReceiver` (`BOOT_COMPLETED` / `MY_PACKAGE_REPLACED`) and persisted `auto_start_enabled` verified in manifest/tests; real power-cycle boot requires physical hardware |
| Automated offline & Admin PIN tests | Verified | `widget_test.dart` (`7/7` incl. HTTP 500 retention, `clearBinding` queue preservation, default `2580` rejection & custom Admin PIN), `test_attendance_workforce_v840.sql`, and live `kiosk-sync`/`kiosk-activate` HTTPS probes |
| Physical offline soak | BLOCKED — HARDWARE UNAVAILABLE | Actual Wi-Fi disconnect/reconnect multi-hour soak duration = 0m on hardware; pending target tablet |
| Payroll & RBAC integration | Verified through isolated tests | `test_attendance_workforce_v840.sql`, `attendance_calculation_engine_test.dart` (`13/13`), `client_app` (`22/22`), `erp_core`/`client_mobile`/`admin_panel` analysis confirm preserved `staff_*_v630` tables, lock/reopen, unapproved OT exclusion, and idempotent `staff_earnings_v630` transfer |
| Release signing | BLOCKED — AUTHORIZED CERTIFICATE PENDING | External Gradle signing (`key.properties` / env vars) + fail-closed `-RequireReleaseSigning` verified (`FAIL_CLOSED_OK`); existing `%USERPROFILE%\.thq\keys\thq-mobile-release.jks` holds `thq-client-mobile` & `thq-mobile-pos` only; no `thq-attendance-kiosk` release credentials configured yet |

---

## 7. Phase 12 Client Attendance Management & Manual Operations (`v8.5.0`)
- **Database (`20261130120000_attendance_phase12_manual_ops_and_reports.sql`, `#727`):**
  - Granular RBAC permissions (`attendance.view_all`, `attendance.create`, `attendance.manual_create`, `attendance.edit`, `attendance.manual_adjust`, `attendance.correction_submit`, `attendance.correction_approve`, `attendance.status_change`, `attendance.break_manage`, `attendance.overtime_view`, `attendance.overtime_approve`, `attendance.leave_manage`, `attendance.shift_manage`, `attendance.reopen`, `attendance.payroll_transfer`, `attendance.reports_view`, `attendance.reports_export`, `attendance.audit_view`, `attendance.kiosk_manage`, `attendance.settings_manage`) enforced inside `attendance_workspace_v840` & `attendance_period_close_v840`.
  - Manual attendance creation/editing preserves immutable kiosk events (`is_voided = true`, `voided_by_correction_id`), tracks `source_summary`, preserves `original_status` & `original_net_work_minutes`, supports `manual_bulk_entry` with partial-row error reporting, `break_manage`, `status_override`, `leave_apply`, `holiday_delete`, `audit_list`, `permissions_overview`, and expanded single-source `reports`.
- **Client UI & Reporting (`apps/client_app`):**
  - Upgraded `AttendanceScreen` (11 tabs across all 15 functional areas), `showManualAttendanceDialog` (punch/break/overnight/status-only + `AttendanceCalculationEngine` preview), `showBulkAttendanceDialog`, `showDayInspectorDialog`, and `AttendanceReportService` (20 reports + CSV / Excel `.xlsx` / PDF / A4 Print).
- **Phase 12 Automated Verification:**
  - SQL integration suite (`supabase/tests/test_attendance_workforce_v840.sql` against `flexi-erp-dev`): exit code `0` (rolled back).
  - Client Attendance tests (`attendance_module_test.dart` + `attendance_phase12_test.dart`): `5/5` passed; `flutter analyze` on all Phase 12 attendance files: `0` issues.
  - Cross-app verification: `erp_core` (`13/13` passed, `0` analyze issues), `attendance_kiosk` (`7/7` passed, `0` analyze issues), `client_mobile` (`1/1` passed), `admin_panel` (`0` analyze issues). Full `client_app` suite passed `406` tests with `38` pre-existing unrelated failures in `test/v7_sale_fields_visibility_test.dart`.

---

## 8. Phase 12.1 Functional Acceptance, Defect Closure & Operating Guide (`v8.5.1`)
- **Migration `#728` (`20261201120000_attendance_phase12_1_acceptance_fixes.sql`):**
  - Tightened `audit_list` (`attendance.audit_view` / `attendance.manage`), `correction_submit` (`attendance.correction_submit` / `attendance.correction_approve` / `attendance.manage`), and embedded `audit_logs` outputs.
  - Added multi-session (`sessions`) manual punch validation, multi-break & overlap validation in `break_manage`, bounds validation (`override_payable_day_fraction` in `0..1`, `override_payable_hours` in `0..24`, `OT >= 0`), and aligned `reports` `employee_summary.regular_hours` with closing payroll entries.
- **Operating Instructions (Client App — `Attendance & Workforce`):**
  1. **Manual Entry / Multi-Session (`Add Manual`):** Select employee & branch -> choose `Punches` (single or `+ Add Session` for split shifts + `Next Day Out` for overnight + breaks) or `Status Only` -> review live `AttendanceCalculationEngine` preview -> enter mandatory audit reason -> save. Existing active dates require `Edit` / `Replace Existing Day Punches`, which voids prior events (`is_voided = true`, `voided_by_correction_id`) without deleting kiosk evidence.
  2. **Bulk Entry (`Bulk Entry`):** Filter & select employees -> review `Preview Bulk` -> apply cleanly; inspect per-employee `Succeeded` / `Failed` results.
  3. **Closing, Reopen & Payroll:** Finalize periods cleanly once missing punches and pending corrections are resolved -> only users holding `attendance.reopen` may reopen untransferred periods with a mandatory reason -> `Transfer to Payroll` creates idempotent `staff_earnings_v630` entries without creating automatic payments.
  4. **Reports & Exports (`Reports & Print`):** Choose from all 20 standard reports, apply employee/status/shift/search filters, and export RFC-4180 CSV (UTF-8 BOM), typed XLSX (numeric totals), or proportional A4 PDF / Print layouts.
- **Acceptance Ledger:** See [`docs/attendance_phase12_1_acceptance_report.md`](./attendance_phase12_1_acceptance_report.md) (`PASSED` for controlled software acceptance; physical kiosk tablet, printer hardware & release signing credentials remain blocked).

---

## 9. Phase 12.2 Full Browser-Based Attendance & Laptop Access (`Chrome` / `Microsoft Edge`)
- **Supported Laptop Browsers & Build:**
  - Verified against Flutter Web release build (`flutter build web --no-pub --release` inside `apps/client_app`) in **Google Chrome** and **Microsoft Edge** at `1366x768`, `1440x900`, and `1920x1080`.
  - Browser deep-links preserve module and tab state across refreshes using `?module=attendance&tab=<0-10>` (`BrowserRouteHelper`).
  - Session expiry/sign-out (`AuthChangeEvent.signedOut`) automatically returns the browser tab to `ClientLoginScreen`.
- **Browser Capability Boundaries (Laptops vs Android Kiosk):**
  - **Supported in Chrome & Edge:** All 11 Attendance tabs, manual/multi-session/break/overnight/bulk entry, approvals, leave & holidays, closing & payroll transfer, all 20 reports, CSV/XLSX/PDF downloads, A4 `Preview A4` / `Print A4`, USB HID keyboard-wedge badge lookup, and browser Webcam Camera QR badge lookup (`AttendanceScannerDialog` via `getUserMedia` / `mobile_scanner`).
  - **Android Kiosk Only (Explicitly Unavailable in Laptop Browsers):** Direct hardware NFC/RFID card reading (`NfcAdapter`), OS biometric sensors, hardware liveness checks, and Managed Lock-Task kiosk mode.
- **Phase 12.2 Verification Ledger:** See [`docs/attendance_phase12_2_acceptance_report.md`](./attendance_phase12_2_acceptance_report.md) (`PASSED` for Flutter Web build, Chrome/Edge CDP verification, `13/13` client attendance tests, `202/202` `erp_core`, `7/7` `attendance_kiosk`, `47/47` `client_mobile`, `0` `admin_panel` analyze issues, and `test_attendance_workforce_v840.sql` Sections 1–11 against `flexi-erp-dev`; physical webcam/USB HID scanner/A4 printer tests remain blocked due to hardware unavailability).

---

## 10. Phase 12.2.1 Full-Platform Permanent E2E Verification & Defect Closure (`v8.5.2` – `v8.5.7`)

- **Migrations Applied & Verified (`#729`–`#734` on `flexi-erp-dev`):**
  - `#729` (`v8.5.2` `20261201163000_attendance_subscription_entitlement_fix.sql`): Seeds `'attendance'` alongside `'staff'` in `subscription_plan_modules` so tenant activation via `platform_update_business_modules_v2` succeeds cleanly (`DEF-001`).
  - `#730` (`v8.5.3` `20261201170500_fix_client_device_supplier_payment_location.sql`): Aligns `supplier_payment_party_v626` and `supplier_payment_create_v490` so active multi-branch `client` devices can pay suppliers across authorized branches while `pos` devices stay store-pinned (`DEF-002`).
  - `#731` (`v8.5.4` `20261202173500_fix_attendance_credential_reissue_fk.sql`): Fixes `attendance_workspace_v840('credential_issue')` insert ordering before setting `replaced_by_id` on prior active credentials (`DEF-003`).
  - `#732` (`v8.5.5` `20261202174000_restore_oi_inventory_and_action_centre_v830.sql`): Restores Phase 4/7 schemas on `inventory_intelligence_v830` (`goods_receipt_items_v484`, 32 cols) and `erp_intelligence_action_centre_v830` while preserving phase-15 tenant/location hardening (`DEF-004`, `DEF-005`).
  - `#733` (`v8.5.6` `20261202174500_fix_audit_workspace_journals_ambiguous_source_type.sql`): Qualifies `source_type` inside `private.audit_workspace_v703('journals')` (`DEF-006`).
  - `#734` (`v8.5.7` `20261202181000_fix_business_simulation_list_and_save_v830.sql`) + `supabase/functions/thq-api/index.ts`: Aligns `list_business_simulations_v830` and `save_business_simulation_v830` parameters with `thq-api` callers and enforces tenant/location access (`DEF-007`).
- **Permanent Test Store & Verification Ledger:** See [`docs/thq_full_system_e2e_acceptance_report.md`](./thq_full_system_e2e_acceptance_report.md) (Butterfly Portal A-to-Z permanent test dataset, `125` balanced posted journals `DR = CR = ₹1,519,737.47`, Chrome & Edge interactive verification with `0` HTTP `>=400` / console errors, 7-role RBAC/isolation matrix, `test_attendance_workforce_v840.sql`, and `test_phase12_2_1_e2e_defect_fixes.sql`).
