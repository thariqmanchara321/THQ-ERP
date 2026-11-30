# THQ ERP — Attendance & Workforce Platform Deployment, Physical Pilot & Acceptance Runbook

## 1. Validated Architecture Summary
- **Shared Backend (Supabase — `flexi-erp-dev`):**
  - `20261130100000_attendance_workforce_foundation.sql` (Schema `#721` `v8.4.0`): Core attendance tables, `rpc_only` RLS policies, RBAC permissions, module registration (`attendance`).
  - `20261130101000_attendance_core_rpcs_and_engine.sql` (Schema `#722` `v8.4.1`): Calculation engine, kiosk activation/auth/directory/ingest RPCs, workspace RPC, self-service RPC, closing RPC.
  - `20261130102000_attendance_workforce_intelligence_v840.sql` (Schema `#723` `v8.4.2`): Operations Intelligence `workforce_intelligence_v830` integration with backward-compatible fallback to `staff_attendance_v630`.
  - `20261130103000_attendance_admin_kiosk_oversight.sql` (Schema `#724` `v8.4.3`): Platform admin oversight (`platform_attendance_kiosks_v840`).
  - `20261130110000_attendance_phase10_hardening.sql` (Schema `#725` `v8.4.4`): QR HMAC `signing_secret` issuance/directory delivery, employment window (`joined_on`/`left_on`) calculation boundary guard, split-shift `split_end_time` support, chronological sync batch sorting + clock-drift flag, duplicate open period guard, and idempotent `transfer_to_payroll`.
  - `20261130111000_attendance_redact_signing_secret.sql` (Schema `#726` `v8.4.5`): Redacts `signing_secret` from manager workspace outputs (`credentials_list`, `employee_detail`) so signing secrets remain scoped strictly to authenticated kiosk devices.
- **Edge Functions (`verify_jwt = false`):**
  - `kiosk-activate`: Claims one-time activation code (`sha256` matched), returns raw `device_secret` once, binds `installation_id`.
  - `kiosk-sync`: Authenticates `device_id` + `device_secret` hash for `authenticate`/`heartbeat`, `directory`, and chronological idempotent `sync_events`.
- **Applications:**
  - `apps/attendance_kiosk`: Dedicated Android kiosk app (`com.thq.erp.attendance_kiosk`, `minSdk 24`, `targetSdk 36`) with Lock-Task / Screen-Pinning inspection (`KioskLockService`), Android `NfcAdapter` reader mode + HID USB input (`KioskNfcService`), hardened `MobileScanner` QR camera dialog (single-capture guard, torch/camera flip, error recovery), keep-screen-on, `BootCompletedReceiver` auto-start preference, encrypted local queue (`FlutterSecureStorage`) preserved on unbind/revocation, and persistent QR nonce replay store.
  - `apps/client_app`: `AttendanceScreen` (Dashboard, Register, Employee Detail, Shifts, Credentials, Kiosks, Approvals, Leave & Holidays, Policies, Closing & Payroll, Reports).
  - `apps/admin_panel`: Module activation (`attendance`) and `AttendanceKiosksAdminScreen`.
  - `apps/client_mobile`: `MobileAttendanceSelfServicePage` (view attendance, shifts, leave balances, submit leave/correction requests; kiosk-only policy blocks direct mobile check-in/check-out).

---

## 2. Physical Pilot Execution Checklist

1. **Pre-Flight Backend & Security Verification:**
   - Verify `supabase migration list` on target environment includes releases `#721`–`#726` and `kiosk-activate` / `kiosk-sync` are `ACTIVE`.
   - Confirm `attendance` module is enabled **only** for the designated pilot tenant (with `staff` enabled); never enable globally during pilot.
   - Verify pilot employees exist in `staff_members_v630` with accurate `location_id`, `joined_on`, `wage_basis`, `base_rate`, and `overtime_rate`.
   - Link `staff_members_v630.user_id` for employees who will use `MobileAttendanceSelfServicePage`.
2. **APK Build & Installation:**
   - Release APK artifact: `apps/attendance_kiosk/build/app/outputs/flutter-apk/app-release.apk` (note: local dev builds are signed with the standard Android debug keystore; sign with the production release keystore before store/MDM fleet distribution).
   - Install via `adb install -r app-release.apk` (or MDM deployment) on the pilot Android tablet.
   - Grant Camera permission (`android.permission.CAMERA`); verify Android NFC setting is enabled if testing built-in NFC cards.
3. **Policy, Shift & Kiosk Activation:**
   - In Client App → Attendance → Policies & Shifts, configure the default policy (`max_clock_drift_seconds`, grace minutes, half-day/full-day/OT thresholds) and assign branch shifts.
   - In Attendance → Kiosk Devices (or Admin Panel → Kiosks), register the kiosk for the pilot branch and generate a one-time Activation Code.
   - On the Android tablet, enter `Business Code` + `Activation Code` in `KioskActivationScreen` and verify live binding (`Online` indicator, branch name shown).
4. **QR & NFC Credential Enrollment:**
   - **QR (Primary Pilot Method):** Issue QR badges in Attendance → Registration & Credentials. Test live scanning at typical arm's-length distance, front/back camera toggle, bright/dim lighting, duplicate-scan guard, expired QR rejection, wrong-business QR rejection, and replay rejection across kiosk restart.
   - **NFC/RFID (Optional — Only After Physical Card Validation):** Inspect card UID/token via physical reader tap in `Tap Card` or enroll physical card UID in Registration & Credentials (`nfc_card`). Never treat raw NFC UID alone as cryptographic proof; keep server-side `status='active'` and `offline_allowed` controls active.
5. **Offline Capture & Synchronization Verification:**
   - Turn off Wi-Fi/mobile data on the pilot tablet (`Offline` chip appears).
   - Record chronological punches (`Check In` → `Start Break` → `End Break` → `Check Out`), force-close or restart the kiosk app while still offline, confirm `Pending Offline Queue` count persists.
   - Re-enable connectivity, wait for automatic sync (or click `Force Sync Now` in Kiosk Admin), and confirm punches appear cleanly in Client App → Attendance Register with zero duplicate events on repeat syncs.
   - Verify intentionally skewed device time triggers `clock_drift_exceeded = true` metadata without silently discarding valid events.
6. **Manager Workflows, Closing & Payroll Reconciliation:**
   - Validate Dashboard, Register, Employee Detail, Shifts, Approvals (`Approve`/`Reject` correction & overtime), Leave & Holidays, and Reports.
   - Run Closing & Payroll → `Review Current Period` → confirm unresolved `missing_punch` or pending OT blocks `Finalize` → resolve approvals → `Finalize` (verify locked summaries reject edits) → test `Reopen` audit trail → re-`Finalize` → `Transfer to Payroll`.
   - Confirm repeated `Transfer to Payroll` calls remain idempotent (`staff_earnings_v630` creates exactly one record per employee per closed period, no automatic payment disbursement).
7. **Kiosk Mode, Auto-Launch & Revocation:**
   - In Kiosk Admin (default PIN `2580` — change in production pilot), verify Lock-Task status:
     - **Standard Screen Pinning (`mode = pinned`):** Works out of the box via `startLockTask()`, prompts user/allows unpinning per OS gesture, does not provide full managed kiosk lockdown.
     - **Managed Lock-Task Mode (`mode = locked`, `deviceOwner = true`):** Requires Android Enterprise / MDM Device Owner provisioning (`DevicePolicyManager.isDeviceOwnerApp`) and lock-task package allowlisting; also required on Android 10+ for guaranteed `BOOT_COMPLETED` background auto-launch without Display-Over-Other-Apps exemption.
   - Revoke the kiosk from Client App / Admin Panel and confirm `kiosk-sync` returns HTTP `403`, unbinding the device while preserving any unsynced local queue records.

---

## 3. Hardware Capabilities & Vendor Readiness Matrix

| Capability | Current Architecture & Adapter | Pilot Status | Remaining Vendor / Hardware Requirement |
|---|---|---|---|
| **QR Badge** | `QrBadgeAdapter` + `mobile_scanner` (CameraX) + `SignedAttendanceQrToken` (HMAC-SHA256 + persistent nonce store) | **Primary Pilot Method** (automated & Android 15 emulator runtime verified) | Physical tablet camera optics/lighting/angle field check on target hardware |
| **NFC / RFID** | `NfcCardAdapter` + Android `NfcAdapter.enableReaderMode` (`com.thq.erp/kiosk_nfc`) + HID USB wedge fallback | **Supported (Pending Physical Device & Card Test)** | Physical NFC-enabled Android device + MIFARE/ISO14443 test cards or HID USB reader |
| **Face Recognition** | `FaceRecognitionAdapter` (`FaceCaptureDriver` SPI with liveness gate & SHA-256 template hash match) | **Optional / Disabled for Initial Pilot** | Selected on-device or edge face-liveness SDK plugin implementing `FaceCaptureDriver` |
| **Fingerprint** | `FingerprintAdapter` (`FingerprintScannerDriver` SPI returning 1:N requirement when unattached) | **Optional / Disabled for Initial Pilot** | Dedicated external USB/UART 1:N fingerprint hardware + OEM SDK implementing `FingerprintScannerDriver`; generic Android lockscreen fingerprint is intentionally disallowed |

---

## 4. Phase 11 Pilot Acceptance Verification Ledger

- **Automated Backend SQL & RLS Tests (`test_attendance_workforce_v840.sql`):** Verified against `flexi-erp-dev` inside rolled-back transaction (`exit code 0`), covering tenant isolation, secret scoping/redaction, chronological offline batching, clock-drift flagging, overnight & split/flexible shifts, `joined_on` guard, mobile punch restriction, correction/overtime/leave approvals, duplicate-period prevention, period lock & reopen, idempotent `staff_earnings_v630` transfer, `workforce_intelligence_v830`, and revocation.
- **Automated Live Edge Functions (`kiosk-activate` & `kiosk-sync`):** Verified active on `yguzrxcdvyimjrfvtcvp` returning expected `400` / `401` / `403` enforcement responses.
- **Automated Flutter/Dart Tests & Static Analysis:** Verified passing across `packages/erp_core`, `apps/attendance_kiosk` (including queue retention on HTTP 500 and `clearBinding`, lock-task status parsing, QR HMAC/replay across restarts, NFC service degradation), `apps/client_app`, `apps/client_mobile`, and `apps/admin_panel`.
- **Android 15 Emulator Verification (`Medium_Tablet`, API 35, `2560x1600`):** Verified release APK install, granted `CAMERA` / `NFC` / `RECEIVE_BOOT_COMPLETED` permissions, `BootCompletedReceiver` manifest registration, cold launch without `AndroidRuntime` crashes, tablet activation UI layout, and background/foreground resume (`607ms`).
- **Physical Device Tests (Pending Target Hardware):**
  - [ ] Physical Android tablet camera QR focus/lighting/distance scanning.
  - [ ] Physical NFC/RFID card reading (`NfcAdapter` & HID USB reader) on target hardware.
  - [ ] Physical device reboot (`BOOT_COMPLETED`) & managed Device-Owner `LockTask` provisioning under MDM.
  - [ ] Physical offline Wi-Fi disconnect/reconnect multi-hour soak test.

---

## 5. Recovery & Safe Rollback
- **Transient sync failure:** Failed server responses retain queued events in encrypted `FlutterSecureStorage`; events are never dropped silently.
- **Compromised kiosk:** Revoke immediately in Attendance → Kiosk Devices or Admin Panel → Kiosks (`kiosk-sync` returns HTTP `403`).
- **Period adjustment:** Reopen finalized period before payroll transfer with an audit reason; recalculate and re-finalize.
- **Safe module disablement:** Disable `attendance` in `tenant_modules` to hide screens and disable RPCs cleanly without deleting `attendance_*`, `staff_*`, or payroll history.
