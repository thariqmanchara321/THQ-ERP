# THQ ERP — Attendance & Workforce Platform Deployment, Pilot & Recovery Runbook

## 1. Validated Architecture Summary
- **Shared Backend (Supabase — `flexi-erp-dev`):**
  - `20261130100000_attendance_workforce_foundation.sql` (Schema `#721` `v8.4.0`): Core attendance tables, `rpc_only` RLS policies, RBAC permissions, module registration (`attendance`).
  - `20261130101000_attendance_core_rpcs_and_engine.sql` (Schema `#722` `v8.4.1`): Calculation engine, kiosk activation/auth/directory/ingest RPCs, workspace RPC, self-service RPC, closing RPC.
  - `20261130102000_attendance_workforce_intelligence_v840.sql` (Schema `#723` `v8.4.2`): Operations Intelligence `workforce_intelligence_v830` integration with backward-compatible fallback to `staff_attendance_v630`.
  - `20261130103000_attendance_admin_kiosk_oversight.sql` (Schema `#724` `v8.4.3`): Platform admin oversight (`platform_attendance_kiosks_v840`).
  - `20261130110000_attendance_phase10_hardening.sql` (Schema `#725` `v8.4.4`): QR HMAC `signing_secret` issuance/directory delivery, employment window (`joined_on`/`left_on`) calculation boundary guard, split-shift `split_end_time` support, chronological sync batch sorting + clock-drift flag, duplicate open period guard, and idempotent `transfer_to_payroll`.
  - `20261130111000_attendance_redact_signing_secret.sql` (Schema `#726` `v8.4.5`): Redacts `signing_secret` from manager workspace outputs (`credentials_list`, `employee_detail`) so signing secrets stay scoped exclusively to authenticated kiosk devices.
- **Edge Functions (`verify_jwt = false`):**
  - `kiosk-activate`: Claims one-time activation code (`sha256` matched), returns raw `device_secret` once, binds `installation_id`.
  - `kiosk-sync`: Authenticates `device_id` + `device_secret` hash for `authenticate`/`heartbeat`, `directory`, and chronological idempotent `sync_events`.
- **Applications:**
  - `apps/attendance_kiosk`: Dedicated Android kiosk app (`com.thq.erp.attendance_kiosk`) with Lock-Task mode hooks, encrypted local queue & persistent QR nonce replay store (`FlutterSecureStorage`), and manufacturer-independent hardware adapters (`FaceRecognitionAdapter`, `FingerprintAdapter`, `NfcCardAdapter`, `QrBadgeAdapter`).
  - `apps/client_app`: `AttendanceScreen` (Dashboard, Register, Employee Detail, Shifts, Credentials, Kiosks, Approvals, Leave & Holidays, Policies, Closing & Payroll, Reports).
  - `apps/admin_panel`: Module activation (`attendance`) and `AttendanceKiosksAdminScreen`.
  - `apps/client_mobile`: `MobileAttendanceSelfServicePage` (view attendance, shifts, leave balances, submit leave/correction requests; kiosk-only policy blocks direct mobile check-in/check-out).

---

## 2. Staged Pilot Provisioning Checklist
1. **Migrations & Functions:** Verify `supabase migration list` shows releases `#721`–`#726` and Edge Functions `kiosk-activate` and `kiosk-sync` are `ACTIVE`.
2. **Pilot Business Enablement (Single Business Only):**
   - In Admin Panel → Business Details → Module Access, enable `attendance` only for the selected pilot tenant (keep `staff` enabled; do NOT globally enable across unrelated tenants).
   - Ensure pilot staff exist in `staff_members_v630` with valid `location_id`, `joined_on`, `wage_basis`, `base_rate`, and `overtime_rate`.
   - Link `staff_members_v630.user_id` (and assign `employee`/`staff` or appropriate role) for employees who will use `MobileAttendanceSelfServicePage`.
3. **Policy & Shift Configuration:**
   - In Client App → Attendance → Policies, save the default attendance policy (grace late minutes, half-day/full-day/OT thresholds, `max_clock_drift_seconds`).
   - In Attendance → Shifts, create general, overnight (`crosses_midnight = true`), split, or flexible shifts and assign to branches or staff.
4. **Kiosk Registration & Android Activation:**
   - Build or obtain `apps/attendance_kiosk/build/app/outputs/flutter-apk/app-release.apk`.
   - Install APK on the branch Android tablet/kiosk, grant Camera and NFC permissions as needed.
   - In Client App → Attendance → Kiosk Devices (or Admin Panel → Kiosks), register a kiosk against the specific branch (`location_id`) and generate a one-time Activation Code.
   - Enter Business Code + Activation Code in `KioskActivationScreen` to bind the physical tablet.
5. **Credential Enrollment:**
   - In Attendance → Registration & Credentials, issue QR Badges (auto-generated HMAC-bound token) and/or NFC Cards (auto-generated or manual physical card UID).
   - For biometric modalities, capture explicit employee consent (`consent_given = true`) before recording enrollment; attach OEM/vendor biometric adapter implementations before live biometric punching.
6. **Offline Capture & Sync Validation:**
   - Disconnect kiosk network, perform Check-In / Break Start / Break End / Check-Out punches, confirm punches remain in local encrypted queue (`KioskStorageService`), reconnect network, and verify automatic chronological `sync_events` settlement without duplicates.
7. **Period Review, Finalize & Payroll Reconciliation:**
   - In Attendance → Closing & Payroll → `Review Current Period`: resolve all `missing_punch` days via Corrections and approve/reject pending Overtime entries.
   - Click `Finalize` (locks daily summaries for that period) → click `Transfer to Payroll` (posts idempotently to `staff_earnings_v630`). Verify only one earning record per employee is created on retries.

---

## 3. Physical Hardware Validation Gate (Pre-Rollout Signoff)
Automated SQL, Dart, and endpoint tests validate backend logic, RBAC, offline queueing, QR HMAC/replay verification, and UI flows, while physical Android hardware validation requires live on-device testing for:
- CameraX / MLKit barcode focus and lighting under `mobile_scanner`.
- Physical MIFARE/NTAG/DESFire NFC UID scanning against an enrolled `NfcCardAdapter` card.
- Android `LockTask` / device-owner pinning (`MainActivity.kt`) and reboot auto-launch (`BootCompletedReceiver`).
- Any vendor-specific face liveness SDK or USB/UART external fingerprint 1:N scanner plugin wired into `FaceRecognitionAdapter` / `FingerprintAdapter`.

---

## 4. Troubleshooting & Safe Rollback
- **Clock skew warning on offline punches:** Kiosk still records punch chronologically; `audit_metadata.clock_drift_exceeded = true` flags entries outside policy `max_clock_drift_seconds` for manager inspection.
- **Compromised or stolen kiosk:** Click `Revoke` in Attendance → Kiosk Devices or Admin Panel → Kiosks. `kiosk-sync` immediately rejects requests with HTTP `403`, and the app clears local binding on next sync attempt.
- **Period correction needed after Finalize:** Click `Reopen` with an audit reason before `Transfer to Payroll`, adjust approved entries, and re-`Finalize`.
- **Safe module disablement:** Setting `attendance` disabled in `tenant_modules` hides the UI and blocks attendance RPCs without deleting `attendance_*` or `staff_*` history. `workforce_intelligence_v830` falls back seamlessly to `staff_attendance_v630` when no `attendance_daily_summaries` exist.
