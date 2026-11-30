# THQ ERP — Attendance & Workforce Platform Deployment & Recovery Runbook

## 1. Architecture Summary
- **Shared Backend (Supabase):** Migrations `20261130100000` (#721), `20261130101000` (#722), `20261130102000` (#723), `20261130103000` (#724).
- **Edge Functions:**
  - `kiosk-activate` (`verify_jwt = false`): Claims one-time kiosk activation code, returns raw device secret once, stores SHA-256 hash in `attendance_device_credentials`.
  - `kiosk-sync` (`verify_jwt = false`): Authenticates device via `device_id` + SHA-256 `device_secret`, handles `heartbeat`, `directory`, and idempotent `sync_events`.
- **Applications:**
  - `apps/client_app`: `AttendanceScreen` (Dashboard, Register, Employee Detail, Shifts, Credentials, Kiosks, Approvals, Leave & Holidays, Policies, Closing & Payroll, Reports).
  - `apps/admin_panel`: Module activation (`attendance`) and `AttendanceKiosksAdminScreen`.
  - `apps/attendance_kiosk`: Dedicated Android kiosk app with Lock-Task mode, encrypted local queue (`FlutterSecureStorage`), and manufacturer-independent hardware adapters (`FaceRecognitionAdapter`, `FingerprintAdapter`, `NfcCardAdapter`, `QrBadgeAdapter`).
  - `apps/client_mobile`: `MobileAttendanceSelfServicePage` (view attendance, shifts, leave balances, submit leave/correction requests; no direct mobile punching).

## 2. Staged Rollout Checklist
1. **Database & Functions:** Push migrations (`supabase db push`) and deploy `kiosk-activate` and `kiosk-sync` (`--no-verify-jwt`).
2. **Pilot Business Enablement:** In Admin Panel -> Business Details -> Module Access, enable `attendance` for the pilot tenant (requires `staff` enabled).
3. **Policy & Shift Setup:** In Client App -> Attendance -> Policies & Shifts, configure default policy and branch shifts.
4. **Kiosk Registration:** Register branch Android kiosk(s) in Attendance -> Kiosk Devices (or Admin Panel -> Kiosks) and activate on-device with the one-time code.
5. **Employee Linking & Credentials:** Issue QR badges / NFC cards in Attendance -> Registration & Credentials. Link `staff_members_v630.user_id` for employee mobile self-service.
6. **Payroll Closing:** At period end, run Attendance -> Closing & Payroll -> `Review Current Period` -> resolve missing punches & OT approvals -> `Finalize` -> `Transfer to Payroll`.

## 3. Recovery & Rollback
- Disabling `attendance` in `tenant_modules` hides the module safely without deleting `attendance_*` or `staff_*` history.
- Revoking a compromised kiosk immediately invalidates `kiosk-sync` authentication (HTTP 403) and triggers local unbinding on the terminal.
- `staff_attendance_v630` historical records remain untouched; `workforce_intelligence_v830` falls back seamlessly to `staff_attendance_v630` if a tenant has no `attendance_daily_summaries`.
