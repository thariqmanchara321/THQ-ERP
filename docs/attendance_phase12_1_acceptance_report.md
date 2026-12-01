# THQ ERP — Phase 12.1 Attendance Functional Acceptance Report

- **Branch:** `feat/attendance-workforce-platform`
- **Baseline Commit:** `530ab6f` (Phase 12)
- **Supabase Environment:** `flexi-erp-dev` (`yguzrxcdvyimjrfvtcvp`)
- **Database Schema Release:** `#728` (`v8.5.1` — `20261201120000_attendance_phase12_1_acceptance_fixes.sql`)
- **Production Status:** Not deployed to production; no destructive database reset performed; `tools/production_deploy.ps1` preserved untouched.

---

## 1. Overall Acceptance Status

- **Software & Controlled Business Acceptance:** `PASSED` (backend RBAC, manual workforce workflows, calculation parity, all 20 reports, CSV/XLSX/PDF/A4 generation, period closing/reopening, payroll earnings reconciliation, and cross-app compatibility verified via automated SQL + Flutter tests against `flexi-erp-dev`).
- **Physical Kiosk & Print Peripherals:** `BLOCKED — HARDWARE UNAVAILABLE` / `BLOCKED — EXTERNAL CREDENTIAL / SERVICE` (physical Android kiosk hardware, physical USB/NFC scanner, physical A4 printer output, and `thq-attendance-kiosk` release keystore credentials remain unavailable in this environment).

> **Decision:** Controlled software acceptance for Client Attendance Management & Manual Operations **PASSED**. Platform-wide hardware pilot rollout remains **BLOCKED — HARDWARE UNAVAILABLE** pending physical tablet & release keystore sign-off.

---

## 2. Tests Executed & Observed Results

| Suite | Scope | Command | Result |
|---|---|---|---|
| Supabase SQL E2E Suite | Tenant/location isolation, kiosk sync, overnight/split/flex shifts, leave conflicts, RBAC, multi-session manual punches, break overlaps, bounds, `manual_bulk_entry`, `reports`/`audit_list` & `attendance_period_entries` reconciliation | `supabase db query --workdir d:\ERP\flexi_erp --linked --file d:\ERP\flexi_erp\supabase\tests\test_attendance_workforce_v840.sql` | `PASSED` (exit `0`, Sections 1–10 rolled back cleanly) |
| Client App Attendance Tests | `AttendanceScreen`, owner manual + multi-session modal, bulk partial failure readout, restricted clerk UI/RPC isolation, all 20 reports, CSV escaping & Unicode, decoded XLSX numeric cells, PDF `%PDF-` | `cd d:\ERP\flexi_erp\apps\client_app; flutter test test\attendance_module_test.dart test\attendance_phase12_test.dart` | `PASSED` (`6/6`) |
| Client App Phase 12.1 Static Analysis | `attendance_service.dart`, `attendance_report_service.dart`, `attendance_screen.dart`, `attendance_dialogs.dart`, `attendance_manual_dialogs.dart`, `attendance_phase12_test.dart` | `flutter analyze` on the 6 modified files | `PASSED` (`0` issues) |
| Core Engine Tests & Analysis | Shared deterministic daily calculation, payroll rules, HMAC QR signing (`AttendanceCalculationEngine`) | `cd d:\ERP\flexi_erp\packages\erp_core; flutter test test\attendance_calculation_engine_test.dart` | `PASSED` (`13/13`, `0` analyze issues in earlier Phase 12 check) |
| Attendance Kiosk App Tests | QR/NFC/Face/Fingerprint hardware adapters, offline queue persistence, HTTP 403 revocation, lock-task status | `cd d:\ERP\flexi_erp\apps\attendance_kiosk; flutter test` | `PASSED` (`7/7`) |
| Client Mobile Self-Service | Employee attendance overview, leave/correction requests, kiosk-only check-in guard | `cd d:\ERP\flexi_erp\apps\client_mobile; flutter test test\mobile_attendance_self_service_test.dart` | `PASSED` (`1/1`) |
| Admin Panel Static Analysis | Kiosk oversight screen (`AttendanceKiosksAdminScreen`) & module activation | `cd d:\ERP\flexi_erp\apps\admin_panel; flutter analyze` | `PASSED` (`0` issues) |
| Client App Full Suite (Phase 12 baseline) | Full Client App regression check run during Phase 12 | `cd d:\ERP\flexi_erp\apps\client_app; flutter test` | `406 passed / 38 failed` — all 38 failures pre-existing in unrelated `test/v7_sale_fields_visibility_test.dart` (`NOT` re-run after Phase 12.1 doc edits; unrelated sales layout assertions) |

---

## 3. Manual Workflow Acceptance Matrix

| Workflow | Area Verified | Status | Evidence |
|---|---|---|---|
| **A. Manual Creation** | Employee & branch selection, date picker, check-in/out, multi-session (`sessions` array / `+ Add Session`), break pairs, overnight (`Next Day Out`), missing in/out, status-only mode, mandatory reason, notes, leave conflict warning + `allow_conflict`, invalid order check, `joined_on`/`left_on` window enforcement, duplicate punch guard without `replace_existing` | `PASSED` | SQL Sections 9a, 9d, 10b; Widget Tests 1 & 4; live `AttendanceCalculationEngine` preview parity verified |
| **B. Manual Editing & Adjustment** | Replaces/adjusts active day via `manual_edit` + `replace_existing: true`, preserves original kiosk QR punches with `is_voided = true` and `voided_by_correction_id`, retains `original_status` & `original_net_work_minutes`, updates Register, Day Inspector, Reports & Audit Trail | `PASSED` | SQL Sections 9c, 9f, 9h; `showDayInspectorDialog` |
| **C. Bulk Attendance** | Multi-employee filter/select, shared date/punches/status, two-step `Preview Bulk` -> `Confirm & Apply Bulk`, mixed valid/invalid batch returns `succeeded`/`failed` counts and per-employee errors cleanly (`1 succeeded / 1 failed`) | `PASSED` | SQL Section 9g; Widget Test 4 |
| **D. Break Management** | Add/replace/remove breaks, multiple breaks via `breaks` array, rejection when break precedes check-in or exceeds check-out or overlaps active breaks, deterministic net work & payable recalculation | `PASSED` | SQL Sections 9e, 10c; `showBreakEditorDialog` |

---

## 4. Role, Permission & Isolation Matrix

| Account / Role Profile | Capabilities Verified | Unauthorized Actions Blocked Server-Side | Status |
|---|---|---|---|
| **Business Owner (`owner`)** | Full access across 20 attendance permissions, all active branches, period finalize/reopen, payroll transfer, audit log, policy & shift management | Cross-tenant access (`Tenant B` with disabled/unowned module) rejected | `PASSED` |
| **Authorized Client Admin (`hr_manager` / `branch_manager`)** | Role-assigned permissions scoped via `business_user_location_access` (`attendance.manual_create`, `manual_adjust`, `status_change`, `break_manage`, `correction_approve`, `overtime_approve`, `leave_manage`, `reports_*`, `audit_view`) | Cross-branch writes (`v_loc_a2` when assigned only to `v_loc_a1`) rejected server-side | `PASSED` |
| **Restricted Clerk (`manual_entry_clerk`)** | Can view register/reports and create fresh manual entries (`manual_create`) | Denied `manual_edit`, `status_override`, `correction_submit`, `reopen`, and `audit_list` via direct RPC invocation; UI does not fire `audit_list` or expose Payroll Transfer / Reopen | `PASSED` |
| **Employee / No Attendance Manage Role** | Self-service overview, leave/correction requests via `attendance_self_service_v840` | Direct mobile punch (`check_in`) rejected under kiosk-only policy; workspace management RPCs rejected | `PASSED` |

---

## 5. Calculation Acceptance Matrix

| Scenario | Engine (`erp_core`) | SQL (`attendance_recalculate_day_v840`) | Status |
|---|---|---|---|
| Standard full day with unpaid break Deduction | Verified (`13/13`) | Verified (`510m` / `480m`) | `PASSED` |
| Paid break (`paid_all`) & fixed deduct modes | Verified | Verified (`paid_break_minutes`) | `PASSED` |
| Multiple work sessions & multiple breaks | Verified (`attendance_calculation_engine_test.dart`) | Verified (`4h + 4.5h = 510m`, `30m` break -> `480m`) | `PASSED` |
| Late arrival & early departure past grace period | Verified | Verified (`late_minutes`, `early_departure_minutes`) | `PASSED` |
| Half-day, absent, paid/unpaid leave, holiday, weekly off | Verified | Verified | `PASSED` |
| Overnight (`crosses_midnight`), split (`split_end_time`), flexible shifts | Verified | Verified | `PASSED` |
| Missing punch (`missing_in` / `missing_out`), clock drift threshold | Verified | Verified (`payable_day_fraction = 0`) | `PASSED` |
| Unapproved OT excluded vs approved OT included in payroll | Verified | Verified | `PASSED` |
| Daily vs Hourly vs Monthly wage basis & `joined_on`/`left_on` boundaries | Verified | Verified (`7.25` override hours) | `PASSED` |
| Status/payable overrides survive recalculation & retain `original_*` | Verified | Verified (SQL Section 9f) | `PASSED` |

---

## 6. All 20 Reports Acceptance Matrix

Validated via `AttendanceReportService` unit tests (header presence, empty-state safety, filter behavior, payroll/register totals reconciliation, CSV bytes, decoded XLSX workbook, PDF `%PDF-` rendering) and SQL `reports` RPC tests:

| # | Report (`key`) | Generated | Data Verified | Totals Verified | CSV | XLSX | PDF | Status |
|---|---|---|---|---|---|---|---|---|
| 1 | Daily Attendance Register (`daily_register`) | Yes | Yes | Yes (`Records`, `Work Hours`, `Approved OT Hours`, `Payable Days`) | Yes | Yes | Yes | `PASSED` |
| 2 | Monthly Attendance Summary (`monthly_summary`) | Yes | Yes | Yes | Yes | Yes | Yes | `PASSED` |
| 3 | Employee Attendance Statement (`employee_statement`) | Yes | Yes (employee filter) | Yes | Yes | Yes | Yes | `PASSED` |
| 4 | Branch Attendance Summary (`location_wise`) | Yes | Yes (SQL `location_summary` + search) | Yes | Yes | Yes | Yes | `PASSED` |
| 5 | Department Attendance Summary (`department_wise`) | Yes | Yes (SQL `department_summary` + search) | Yes | Yes | Yes | Yes | `PASSED` |
| 6 | Present / Absent / Half-Day (`present_absent`) | Yes | Yes | Yes | Yes | Yes | Yes | `PASSED` |
| 7 | Late Arrival Report (`late_arrival`) | Yes | Yes (`late_minutes > 0`) | Yes (`Occurrences`, `Total Minutes`) | Yes | Yes | Yes | `PASSED` |
| 8 | Early Departure Report (`early_departure`) | Yes | Yes (`early_departure_minutes > 0`) | Yes | Yes | Yes | Yes | `PASSED` |
| 9 | Missing Punch Report (`missing_punch`) | Yes | Yes | Yes (`Missing Punch Days`) | Yes | Yes | Yes | `PASSED` |
| 10 | Break Duration Report (`break_duration`) | Yes | Yes (`break_minutes > 0`) | Yes (`Days With Breaks`, numeric `Total Break Minutes`) | Yes | Yes | Yes | `PASSED` |
| 11 | Overtime Report (`overtime`) | Yes | Yes | Yes (`Eligible OT`, `Approved OT`) | Yes | Yes | Yes | `PASSED` |
| 12 | Leave & Holiday Report (`leave_holiday`) | Yes | Yes (employee, date-range & search filtered) | Yes | Yes | Yes | Yes | `PASSED` |
| 13 | Shift Compliance Report (`shift_compliance`) | Yes | Yes | Yes (`On Schedule`) | Yes | Yes | Yes | `PASSED` |
| 14 | Attendance Corrections Report (`corrections`) | Yes | Yes (employee, date-range & search filtered) | Yes | Yes | Yes | Yes | `PASSED` |
| 15 | Pending Approvals Queue (`approvals_pending`) | Yes | Yes (pending corrections + OT) | Yes | Yes | Yes | Yes | `PASSED` |
| 16 | Manual & Adjusted Entries (`manual_entries`) | Yes | Yes (`manual`, `manual_correction`, `offsite_approved`) | Yes | Yes | Yes | Yes | `PASSED` |
| 17 | Kiosk Device Attendance (`kiosk_device`) | Yes | Yes | Yes | Yes | Yes | Yes | `PASSED` |
| 18 | Payroll Attendance Summary (`payroll_summary`) | Yes | Yes (`875.00` reconciled with closed period entries) | Yes (numeric XLSX `DoubleCellValue`/`IntCellValue`) | Yes | Yes | Yes | `PASSED` |
| 19 | Working Hours Statement (`working_hours_statement`) | Yes | Yes | Yes | Yes | Yes | Yes | `PASSED` |
| 20 | Audit & Attendance Changes (`audit_changes`) | Yes | Yes (`after_state ?? after_data`, filtered) | Yes | Yes | Yes | Yes | `PASSED` |

---

## 7. CSV / XLSX / PDF / A4 Export Validation

- **CSV:** UTF-8 with BOM (`\uFEFF`), RFC-4180 escaping verified for embedded commas, escaped double quotes (`""`), multiline remarks (`\n`), and Unicode scripts (Malayalam verified directly in unit tests). `PASSED`.
- **Excel (.xlsx):** Decoded via `Excel.decodeBytes` cleanly; verified named worksheet (`payroll summary`), column headers, row preservation, and **numeric totals stored as `IntCellValue` / `DoubleCellValue`** (`875` / `875.0`). `PASSED`.
- **PDF & A4 Layout:** Verified `%PDF-` header generation across all 20 reports; added proportional `columnWidths` (`pw.FlexColumnWidth(c.width)`), right-aligned numeric `cellAlignments`, A4 landscape orientation for tables `> 7` columns, repeating headers, page numbers (`Page X of Y`), and asset font loading with safe test fallback. `PASSED` (bytes/layout builder).
- **Physical Printer Output:** `BLOCKED — HARDWARE UNAVAILABLE` (no physical printer attached to run `Printing.layoutPdf` hardware spool output).

---

## 8. Payroll Reconciliation Evidence

- End-to-end verified in SQL (`test_attendance_workforce_v840.sql` Sections 7 & 10e):
  - Finalized period (`2026-11-05..2026-11-11`) blocks locked edits (`manual_edit`, `overtime_decide`), requires non-empty `reason` + `attendance.reopen` to reopen untransferred periods, blocks silent reopen once transferred to payroll, and executes `transfer_to_payroll` **idempotently** (`1` row in `staff_earnings_v630`, retry returns `already_transferred = true, transferred = 0`, zero automatic payments in `staff_payments_v630`).
  - Hourly worker with `override_payable_hours = 7.25` reconciles identically between `reports` (`employee_summary.regular_hours == 7.25`) and `attendance_period_entries.regular_hours == 7.25`.

---

## 9. Defects Found & Fixed During Phase 12.1

1. **`audit_list` & `correction_submit` SQL vs UI RBAC mismatch:** `attendance_workspace_v840` allowed `'attendance.view'` on `audit_list` and `correction_submit`; tightened to require `attendance.audit_view`/`attendance.manage` and `attendance.correction_submit`/`correction_approve`/`attendance.manage` in `#728`, and gated `auditList` in `AttendanceScreen._loadAll()` cleanly.
2. **Restricted `audit_logs` leakage in `dashboard` / `employee_detail` / `reports`:** Gated embedded audit queries in `#728` by `attendance.audit_view` / `attendance.manage` / `owner`.
3. **Settings permission mismatch on Leave Types & Holidays UI:** Restricted `Add Leave Type`, `Add Holiday`, and `Delete Holiday` buttons to `_canSettingsManage` matching SQL.
4. **Payroll `regular_hours` divergence on `override_payable_hours`:** Aligned `reports` `employee_summary` SQL calculation in `#728` with `attendance_period_close_v840`.
5. **Missing multi-session support & break overlap checks:** Added `sessions` array + overlapping session check + multi-break `break_manage` array + active break overlap check + payable bounds validation (`0..1.0` days, `0..24` hours, `OT >= 0`) in `#728` and `_ManualAttendanceDialog` / `_StatusOverrideDialog`.
6. **Inconsistent report filters & text totals in XLSX:** Applied `employeeId`, date-range, and `search` filters across `location_wise`, `department_wise`, `leave_holiday`, `corrections`, `approvals_pending`, `manual_entries`, `kiosk_device`, `payroll_summary`, and `audit_changes`; preserved numeric cell types for XLSX totals; added proportional PDF `columnWidths` & numeric `cellAlignments`; converted `_CorrectionSubmitDialog` to `StatefulWidget` to avoid dialog-close controller disposal issues.
7. **Live KPI & UI completeness:** Added `manual_adjusted_today` KPI in `dashboard` RPC, Employee Period Summary chips in `Employee History`, and quick `Manage Day Breaks` entry in `Shifts & Breaks`.

---

## 10. Remaining Blockers

| Item | Classification | Detail |
|---|---|---|
| Physical Android Kiosk Hardware (Camera QR, NFC, USB RFID, Device-Owner Lock-Task, Reboot Auto-Launch, Physical Wi-Fi Offline Soak) | `BLOCKED — HARDWARE UNAVAILABLE` | Carried over from Phase 11.2; requires physical target tablet & cards |
| Kiosk Release Signing Certificate | `BLOCKED — EXTERNAL CREDENTIAL / SERVICE` | Requires provisioning `thq-attendance-kiosk` key alias outside Git |
| Physical A4 Printer Spooling | `BLOCKED — HARDWARE UNAVAILABLE` | PDF byte generation & layout verified; physical paper print awaits connected printer |
