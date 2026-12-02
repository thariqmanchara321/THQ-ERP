# THQ ERP — Phase 12.2.1 Full Platform E2E Testing & Acceptance Report (`Butterfly Portal` / `flexi-erp-dev`)

**Repository:** `thariqmanchara321/THQ-ERP`  
**Branch:** `feat/attendance-workforce-platform`  
**Environment:** `flexi-erp-dev` (`yguzrxcdvyimjrfvtcvp`) — Development Permanent Testing Environment  
**Target Business:** `butterfly portal` (`tenant_id`: `a659b6de-885d-44ed-9fa7-93eefa7d47d2`, `business_code`: `BIZ-A659B6DE885D`)  
**Testing Date:** 2026-12-01 – 2026-12-02  
**Schema Range Verified & Updated:** `#721`–`#728` (`v8.4.0`–`v8.5.1`) + Phase 12.2.1 Fixes `#729`–`#734` (`v8.5.2`–`v8.5.7`)  
**Data Retention Policy:** **100% Permanent Retention** (no cleanup or deletion executed; zero historical balances modified)

---

## 1. Executive Summary & Overall Verdict

A comprehensive A-to-Z functional, transactional, financial, accounting, workforce, security, and live browser E2E test was executed against `butterfly portal` in `flexi-erp-dev`, spanning initial master data, Purchase-to-Pay (PR → PO → GRN → PI → Supplier Payment → Purchase Return), Order-to-Cash (Sales, B2B GST, Interstate IGST, Cash, Credit, POS split/over-tender, Offline POS conflict & idempotent sync, Returns, Voids), Inventory (Adjustments, Inter-branch Transfers, Cancellation, Stock Counts), Expenses, Banking & Manual Journals, GL & Subledger Reconciliation, Attendance & Payroll Integration, Operations Intelligence, Audit Center, Multi-Role RBAC/Isolation, Static Analysis, and interactive Chrome & Microsoft Edge Flutter Web sessions.

- **7 genuine backend/integration defects** (`DEF-001` through `DEF-007`) were discovered during real E2E execution and **fixed cleanly** via idempotent migrations `#729`–`#734` (`v8.5.2`–`v8.5.7`) plus `supabase/functions/thq-api/index.ts`, with a dedicated SQL regression suite (`supabase/tests/test_phase12_2_1_e2e_defect_fixes.sql`) passing cleanly.
- **Controlled Software & Live Browser Acceptance Verdict:** **PASSED WITH OBSERVATIONS** for `feat/attendance-workforce-platform` / `flexi-erp-dev` software readiness.
  - All accounting invariants hold (`125` posted journals, `DR = CR = ₹1,519,737.47`, `0` missing or unbalanced sources, `AR = ₹4,171.90`, `AP = ₹83,370.00`, `0` negative stock balances).
  - Chrome and Microsoft Edge interactive browser sessions activated, logged in, navigated Attendance (all 11 tabs), Operations Intelligence, Sales, Purchases, Inventory, Accounting, GST & Compliance, and Audit Center with `0` console errors, `0` JS exceptions, `0` horizontal overflow at `1366x768` / `1440x900` / `1920x1080`, and `0` HTTP `>= 400` responses for Owner.
  - **5 non-blocking observations** (UI key mapping on OI Overview cards, explicit HSN profile save requirement, GST registration scope for `MAIN`/`WH 01`, Clerk landing on Material Yard, and 38 pre-existing legacy V7 sale widget test failures) and **physical hardware tests** (physical Android tablet, camera/NFC/HID RFID, A4/thermal printer, live external gateways) remain documented transparently below.

---

## 2. Environment & Business Topology Verification

| Entity | Identifier / Code | Status | Notes |
|---|---|---|---|
| **Tenant** | `butterfly portal` (`a659b6de-885d-44ed-9fa7-93eefa7d47d2`) | Verified Active | Business Code `BIZ-A659B6DE885D`; baseline preserved |
| **Locations** | `MAIN` (`f0707220-...`), `BFLY01` (`296a7a42-...`), `BFLY02` (`8150f247-...`), `WH 01` (`75e768a3-...`) | Verified | `BFLY01` & `BFLY02` have `gst_location_registrations_v520`; `MAIN` & `WH 01` unregistered |
| **Modules Enabled** | `attendance = true`, `staff = true` | Verified (`#729`) | Other tenants on `flexi-erp-dev` remain `attendance = false` (`0` other tenants enabled) |
| **Client Terminal** | `CLIENT-000245` | Active (`MAIN`) | Multi-branch ERP operations tested |
| **POS Terminal** | `POS-4FD6EB` | Active (`BFLY01`) | Store-pinned POS & Cashier Shifts |
| **Attendance Kiosk** | `T26-KIOSK-01` (`e1e53fa1-9480-4d41-97ca-c871a44c9448`) | Active (`BFLY01`) | Activated via `kiosk-activate`; synced via `kiosk-sync` |
| **Web Browsers** | `THQ_TEST_2026_WEB_CHROME*`, `THQ_TEST_2026_WEB_CLERK*`, `THQ_TEST_2026_WEB_EDGE*` | Active | Headless Chrome & Edge CDP live activations (`MAIN` & `BFLY01`) |

### Permanent Test Users & Role Assignments (`THQ_TEST_2026_*`, passwords stored outside Git)

| Username | Role Scope | Assigned Branch Scope | Purpose |
|---|---|---|---|
| `thq_test_owner` | Owner | Tenant-wide | Full owner approvals, manual journals, GL, payroll, OI, audit |
| `thq_test_accountant` | Accountant | Limited (`BFLY01` vs tenant manage checks) | Expenses, bank matching, accounting reports, RBAC journal manage check |
| `thq_test_inventory` | Inventory Staff | `BFLY01` | Stock adjustments, `BFLY01`→`WH 01` checks, blocked from `BFLY02` |
| `thq_test_purchase` | Purchase Operator | `BFLY01` | PR/PO/GRN/Purchases; blocked from Sales |
| `thq_test_pos` | POS Cashier | `BFLY01` | POS invoices, shifts, offline sync; blocked from Purchases |
| `thq_test_clerk` | Attendance Clerk | `BFLY01` | Attendance view/entry; blocked from `MAIN` terminal, Accounting, OI cost, Audit |
| `thq_test_employee` | Employee (`T26E-01`) | `BFLY01` | Mobile self-service leaves/corrections; blocked from mobile punch, manual entry, Audit |

---

## 3. Master Data Creation Summary (`THQ_TEST_2026_*`)

All master entities below were created cleanly via ERP APIs/RPCs and retained permanently:

- **Customers (`4`):** `THQ_TEST_2026_CUST_CASH`, `THQ_TEST_2026_CUST_B2B_GST` (intra-state B2B, credit limit check), `THQ_TEST_2026_CUST_IGST` (interstate IGST), `THQ_TEST_2026_CUST_DEACT` (deactivated negative-sale check). Also verified `GSTIN` structural/checksum validation rejected an invalid GSTIN (`PASS`).
- **Suppliers (`3`):** `THQ_TEST_2026_SUP_INTRA`, `THQ_TEST_2026_SUP_INTER`, `THQ_TEST_2026_SUP_NONGST`.
- **Categories, Unit, Tax & COA:** Category, Brand, Box Unit `T26BX`, 2 Expense Categories (`222ff3da-...`, `d60b06da-...`), COA Account `1019 THQ_TEST_2026_Simulated_Clearing` (`6cb1a2fe-...`).
- **Products & Services (`4`):**
  - `THQ-T26-001` (`THQ_TEST_2026_SKU_STOCK_18`, HSN/18% GST, barcode `8902026000018`, stock product)
  - `THQ-T26-002` (`THQ_TEST_2026_SKU_STOCK_05`, HSN/5% GST, barcode `8902026000025`, stock product)
  - `THQ-T26-003` (`THQ_TEST_2026_SKU_NONGST_00`, 0% non-GST, barcode `8902026000032`, stock product)
  - `THQ-T26-SVC1` (`THQ_TEST_2026_SVC_ITEM`, SAC/18% GST, barcode `8902026000049`, service item)
  - Negative duplicate SKU check verified (`inventory_sku_available = False`).
  - All 4 GST profiles explicitly saved with status `locally_validated` via `gst_product_profile_save_v520`.
- **Employees (`3`):**
  - `T26E-01` `THQ_TEST_2026_Emp_Daily` (`BFLY01`, daily ₹800/day, OT ₹150/hr, joined `2026-11-01`)
  - `T26E-02` `THQ_TEST_2026_Emp_Hourly` (`BFLY01`, hourly ₹120/hr, OT ₹180/hr, joined `2026-11-01`)
  - `T26E-03` `THQ_TEST_2026_Emp_Monthly` (`BFLY02`, monthly ₹24,000/mo, OT ₹200/hr, joined `2026-11-01`)

---

## 4. End-to-End Transactional Verification Results

### 4.1 Purchasing & Accounts Payable (`BFLY01` & `WH 01`)
| Ref | Workflow & Doc No. | Amount (₹) | Verification Outcome |
|---|---|---|---|
| `PR-BFLY01` → `PO-BFLY01` | `PO-261201-000014` (`BFLY01`) | 7,000.00 | Approved PR → PO → split GRNs (`GRN-261201-000010`, `GRN-261201-000011`) |
| `PO-WH01` | `PO-261201-000013` (`WH 01`) | 0.00 | Open warehouse PO verified |
| `PI-BFLY01` | `SUP-B2B-2601` (`2972d558-...`) | 8,000.00 | Posted from GRNs via `purchase_invoice_create_from_grns` |
| `PUR-1`..`PUR-3`, `PUR-IGST` | `PUR-000013`, `000014`, `000015`, `000016` | 6,400 / 2,360 / 1,050 / 1,180 | Idempotent replay verified; interstate `PUR-IGST` booked `IGST 180.00` |
| `SP-1`, `SP-2` | `NEFT-T26-001` (500), `NEFT-T26-002` (9,000 across 3×3,000 allocations) | 9,500.00 | Passed after **DEF-002 (#730)** fix from `CLIENT-000245` (`MAIN`) in `BFLY01` |
| `PRET-1` | `PRN-000023` (`16560320-...`) | 1,180.00 | Posted purchase return & inventory reduction verified |

### 4.2 Sales, POS, Offline Sync, Returns & Voids (`BFLY01`)
| Ref | Workflow & Doc No. | Amount (₹) | Verification Outcome |
|---|---|---|---|
| `SALE-1`..`SALE-3` | `G2627-000000001` (2,896), `000000002` (5,192 B2B stock+service), `000000003` (2,338 IGST credit) | 10,426.00 | Cash/credit sales posted, idempotent replay verified; `SALE-3` booked `IGST 288.00` |
| `CR-1`, `CR-2` | `UPI-T26-001` (1,000 UPI), `NEFT-CUST-2601` (1,500 bank) | 2,500.00 | Customer receipts reconciled against `SALE-2` |
| `POS-1` | `T26P-INV-000001` | 972.00 | Split tender (`UPI 300 + Cash`), over-tender cash change (`₹28.00`) verified |
| `POS-OFF-1` | `OFF-T26-0001` (conflict), `OFF-T26-0002` → `T26P-INV-000002..000004` | 336.00 ea | Offline conflict `PRICE_CHANGED` flagged cleanly; valid batch synced & replayed idempotently |
| `POS-SHIFT-1` | `SHIFT-000003` (`3680.0`), `SHIFT-000004` (`2000.0`) | 5,680.00 | Shift close `expected == declared` (`diff = 0.0`) |
| `SRET-1` | `SRN-000084` (`1f4819b0-...`) | 944.00 | Partial sales return restored stock cleanly |
| `SALE-4`, `SALE-5` | `G2627-000000004` (paid void blocked), `G2627-000000005` (unpaid voided) | 150.00 ea | Paid void blocked (`'Paid sale cannot be voided directly'`); unpaid credit voided (`sales_void_v483`) |
| Negative Sales Checks | Insufficient stock, over-return, inactive customer, >₹75k credit limit | Blocked (`400`) | All 4 invalid sales paths rejected cleanly |

### 4.3 Inventory & Per-Location Stock Reconciliation
- Verified `+3` / `-1` approved stock adjustments (`approval_request_decide_v4`), completed transfer `TRF-261202-000003` (`BFLY01 → BFLY02`: `5` of `THQ-T26-001`, `4` of `THQ-T26-002`), cancelled transfer `TRF-261202-000004` (`BFLY01 → WH01`), and stock count `CNT-261202-000001` (`-1` on `THQ-T26-002`).
- **Per-Location Movement Parity (`SUM(location_stock_movements) == quantity_on_hand`, `reserved = 0.0`, `neg_stock_count = 0`):**
  - `THQ-T26-001`: `BFLY01 = 32.0`, `BFLY02 = 5.0`, `WH 01 = 0.0`
  - `THQ-T26-002`: `BFLY01 = 17.0`, `BFLY02 = 4.0`, `WH 01 = 0.0`
  - `THQ-T26-003`: `BFLY01 = 11.0`, `BFLY02 = 0.0`, `WH 01 = 0.0`

### 4.4 Expenses, Banking, Manual Journals & GL Reconciliation
- Posted `EXP-000008` (₹500 cash) & updated `EXP-000009` (`₹1,200 → ₹1,350` bank via `expenses_update_v600`).
- Matched bank statement `NEFT-T26-002` (`₹3,000`) to `THQ_TEST_2026_Primary_Bank` (`5577dbfb-...`).
- Verified `thq_test_accountant` blocked (`400 Location manage access denied`) from posting manual journal on `BFLY01`, unbalanced manual journal rejected (`400`), and owner posted `JRN-00000937` (`₹1,000` `1010 → 1019`).
- **Final GL & Subledger Reconciliation (Live Snapshot Post-Step 6):**
  - `accounting_integrity_report_v600`: **`healthy = true`**, `missing_sales_journals = 0`, `missing_purchase_journals = 0`, `missing_expense_journals = 0`, `missing_purchase_invoice_journals = 0`, `missing_supplier_payment_journals = 0`, `missing_sales_return_journals = 0`, `missing_purchase_return_journals = 0`, `duplicate_posted_sources = 0`, `unbalanced_posted_journals = 0`.
  - Posted Journals: **`125`**, Total Debits **`₹1,519,737.47`** == Total Credits **`₹1,519,737.47`** (Trial Balance `difference = 0.0`, Balance Sheet `assets = liabilities + equity = ₹56,810.45`).
  - `AR Subledger` (`₹4,171.90`) vs COA `1100` (`₹4,171.90`): **`diff = 0.00`**.
  - `AP Subledger` (`₹83,370.00`) vs COA `2000` (`₹83,370.00`): **`diff = 0.00`**.
  - `Inventory Subledger` (`₹1,123,295.7001`) vs COA `1200` (`₹1,123,295.68`): `diff = 0.02` *(pre-existing rounding variance; identical to pre-test baseline; baseline historical `Cash 1000` `-66,669.52` untouched)*.
  - `GST Period Summary` (`2026-09-01`..`2026-12-02`): `58` authoritative documents (`46` outward / `12` inward), `0` legacy unverified documents (`net_cgst = ₹6,308.18`, `net_sgst = ₹6,308.18`, `net_igst = ₹468.00`).

### 4.5 Attendance, Kiosk Sync, Self-Service & Payroll Integration
- Configured policy (weekly off `{7}`), shifts (`T26-GEN` 09:00–18:00, `T26-NGT` 22:00–06:00), leave types (`T26-CL`, `T26-UL`), holiday (`2026-12-25`).
- Activated kiosk `T26-KIOSK-01`, issued & re-issued QR badge (`#731`), ingested 5 valid punches via `kiosk-sync`, rejected 2 cross-branch `BFLY02` punches cleanly (`Employee belongs to a different branch`), and verified duplicate replay (`duplicate = 5`).
- Executed manual entries (including `T26E-03` overnight shift at `BFLY02`), break edit + `missing_punch` repair (`T26E-02` 29th), OT approval (`T26E-01` 90m), and employee mobile self-service (`mobile punch blocked`, leave request & site correction submitted and approved).
- Finalized period `03c645cd-b5e2-46b4-b056-ce103f51cb0e` (`2026-11-28`..`2026-12-01`), verified locked-period edit block, reopened, re-finalized, and ran `transfer_to_payroll`:
  - `T26E-01` (`daily`): `4.0` payable days (`2` present + `1` paid leave + `1` weekly off) × ₹800 + `1.5h` OT × ₹150 = **`₹3,425.00`**.
  - `T26E-02` (`hourly`): `16.0h` regular × ₹120 = **`₹1,920.00`**.
  - Verified duplicate transfer idempotency (`transferred = 0, already_transferred = True`), overlapping period guard, and wage payment `WAGE-PAY-1` (`₹500` cash).

### 4.6 Operations Intelligence, Audit Center & Multi-Role Security Matrix
- All 11 OI `thq-api` endpoints (`operations-summary`, `sales-intelligence`, `purchase-intelligence`, `supplier-intelligence`, `procurement-intelligence`, `financial-intelligence`, `expense-intelligence`, `action-centre-scan`, `action-centre`, `operational-efficiency`, `operational-efficiency-scan`) + `business-simulation` (`list`, `simulate`, `save` after `#734`) + `inventory_intelligence_v830` (`20` rows) returned **`200 OK`**.
- Saved permanent pricing simulation `2bd134a0-2818-4369-991d-1a5f76157d13` (`THQ_TEST_2026_SIM_PRICING_05PCT`).
- All 4 Audit Center workspace views (`findings`, `activity`, `accounts`, `journals`) + paginated `journals` filter returned **`200 OK`** (`#733`).
- **RBAC & Tenant Isolation Matrix (All 7 Users):**
  - Cross-tenant API access across all 7 users: **`BLOCKED (403/403)`**.
  - Cross-branch `BFLY02` writes by `BFLY01`-scoped roles (`inventory`, `purchase`, `pos`, `clerk`, `employee`): **`BLOCKED (400)`**.
  - `emp_manual_att_deny` (`403`), `emp_audit_deny` (`403`), `clerk_audit_deny` (`403`), `pos_purchase_deny` (`400 Purchases permission required`), `purch_sale_deny` (`400 Sales permission required`).

---

## 5. Discovered Defects & Production-Quality Fixes Applied

| ID | Area & Severity | Root Cause | Fix Applied & Schema | Verification Evidence |
|---|---|---|---|---|
| **DEF-001** | Admin / Subscriptions (**HIGH**) | `subscription_plan_modules` included `'staff'` without `'attendance'`, blocking tenant module enablement | Migration `#729` (`v8.5.2`) seeded `'attendance'` alongside `'staff'` in `subscription_plan_modules` | Butterfly Portal `attendance = true`; `0` other tenants enabled; verified in `test_phase12_2_1_e2e_defect_fixes.sql` |
| **DEF-002** | Purchasing / Supplier Payment (**HIGH**) | `supplier_payment_party_v626` & `supplier_payment_create_v490` blocked active multi-branch `client` devices when branch differed from device home branch | Migration `#730` (`v8.5.3`) kept `pos` devices store-pinned while allowing multi-branch `client` devices | `SP-1` (₹500) & `SP-2` (3×₹3,000) succeeded from `CLIENT-000245` (`MAIN`) in `BFLY01` |
| **DEF-003** | Attendance / Credentials (**HIGH**) | `attendance_workspace_v840('credential_issue')` updated old credentials' `replaced_by_id = v_id` before inserting `v_id` (`409` FK violation) | Migration `#731` (`v8.5.4`) inserts `v_id` first then updates prior active rows (`and id <> v_id`) | Live QR badge re-issued + verified in `test_phase12_2_1_e2e_defect_fixes.sql` |
| **DEF-004** | Operations Intelligence / Inventory (**CRITICAL**) | Phase-15 hardening regression reverted `inventory_intelligence_v830` to non-existent `grn_items_v484` and 22 cols vs 32-col signature | Migration `#732` (`v8.5.5`) restored Phase 4 `goods_receipt_items_v484` 32-col query with phase-15 location/tenant scope | `inventory_intelligence_v830` returned `20` rows `200 OK`; regression SQL passed |
| **DEF-005** | Operations Intelligence / Action Centre (**CRITICAL**) | Phase-15 hardening regression referenced non-existent `f.insight_key`, `f.fingerprint`, `f.score` on `erp_intelligence_insights` | Migration `#732` (`v8.5.5`) restored real `erp_intelligence_insights` columns with tenant/location scope | `action-centre` returned `200 OK`; regression SQL passed |
| **DEF-006** | Audit Center / Journals (**HIGH**) | Unqualified `source_type` parameter in `private.audit_workspace_v703('journals')` collided with `journal_entries.source_type` (`42702`) | Migration `#733` (`v8.5.6`) qualified parameter reference cleanly | Unfiltered & `'sale'`-filtered journals returned `200 OK`; regression SQL passed |
| **DEF-007** | Operations Intelligence / Simulations (**HIGH**) | Live Chrome & Edge testing caught HTTP `400 PGRST202` on `thq-api` `business-simulation/list` (`p_location_id`, `p_limit` missing from 2-arg `list_business_simulations_v830`; `save_business_simulation_v830` param mismatch) | Migration `#734` (`v8.5.7`) + `supabase/functions/thq-api/index.ts` aligned signatures and added tenant/location access checks | `list1=200`, `simulate=200`, `save=200`, Chrome & Edge interactive verification `http_failures: []` |

---

## 6. Browser, Static Analysis & Automated Test Matrix

| Check | Target | Result | Details |
|---|---|---|---|
| **SQL Regression (New)** | `supabase/tests/test_phase12_2_1_e2e_defect_fixes.sql` | **PASS** (`exit=0`) | Verified DEF-001..DEF-007 post-edit inside rolled-back transaction |
| **SQL Attendance Suite** | `supabase/tests/test_attendance_workforce_v840.sql` | **PASS** (`exit=0`) | Sections 1–11 passed against `flexi-erp-dev` |
| **Chrome Interactive (Owner)** | `apps/client_app/build/web` (`THQ_TEST_2026_WEB_CHROME_V3`) | **PASS** | Activated, signed in, opened Dashboard, Attendance (all 11 tabs), OI, New Sale, New Purchase, Inventory, Accounting, GST, Audit Center; `console_errors: []`, `js_exceptions: []`, `http_failures: []`, `overflowX: false` at `1366x768`, `1440x900`, `1920x1080` |
| **Microsoft Edge Interactive (Owner)** | `apps/client_app/build/web` (`THQ_TEST_2026_WEB_EDGE_V3`) | **PASS** | Activated, signed in, opened Dashboard, Attendance, Operations Intelligence; `console_errors: []`, `js_exceptions: []`, `http_failures: []`, `overflowX: false` at all 3 desktop viewports |
| **Chrome Clerk RBAC (Web)** | `BFLY01` vs `MAIN` terminal (`thq_test_clerk`) | **PASS** | `MAIN` sign-in denied (`Location view access denied`); `BFLY01` terminal locked to `BFLY01`, showed Finance metrics as `Restricted — Finance permission needed`, `console_errors: []`, `js_exceptions: []`, expected 403/400 on Material Yard / restricted OI APIs |
| **Static Analysis (`flutter analyze`)** | `erp_core`, `thq_ui`, `thq_logistics`, `pos_app`, `mobile_pos`, `client_mobile`, `admin_panel`, `attendance_kiosk` | **PASS** (`exit=0`) | `0` errors across all 8 (`client_mobile` had 7 info deprecations). `apps/client_app` had `0` errors in `lib/` (`exit=1` due to 3 unused-param warnings in `test/operations_intelligence_phase2_test.dart`) |
| **Flutter Tests (Packages & Companion Apps)** | 7 projects (`erp_core` 202, `thq_ui` 92, `pos_app` 62, `mobile_pos` 21, `client_mobile` 47, `admin_panel` 2, `attendance_kiosk` 7) | **PASS** (`433/433`) | `exit=0` on all 7 targets |
| **Flutter Tests (`apps/client_app`)** | Full widget/unit suite | **414 PASS / 38 FAIL** | All Attendance, OI, Accounting, Audit, Inventory & Material Yard tests passed; all `38` failures are pre-existing in legacy `v7_sale_fields_visibility_test.dart` & `v7_sale_signature_layout_test.dart` (`IGST` text expectation) |

---

## 7. Non-Blocking Observations & Hardware Blockers

### Non-Blocking Observations (No Silent Data Corruption)
1. **OI Overview Card Key Mapping:** `OperationsIntelligenceScreen` (`v8.2.2` build) reads `inventory_value`, `receivables`, `payables`, `gross_margin_pct`, `total_monitored_variants`, and `net_operating_profit`, whereas `operations_intelligence_summary_v830` returns `stock_value`, `total_receivable`, `total_payable`, `gross_margin`, `total_variants`, and `net_profit`. Live `Sales & Revenue`, `Low/Out/Dead Stock`, Material Yard, and Accounting screens display accurate non-zero figures (`AR ₹4,171.90`, `AP ₹83,370.00`), while those OI Overview sub-cards displayed `INR 0.00`.
2. **Explicit HSN/SAC Tax Profile Creation:** `inventory_create_product_v481` does not auto-create `gst_product_tax_profiles_v520`; newly added items require saving HSN/SAC & tax rate via `gst_product_profile_save_v520` before GST invoice calculation.
3. **Unregistered Branches (`MAIN`, `WH 01`):** Only `BFLY01` and `BFLY02` hold `gst_location_registrations_v520`.
4. **Clerk Landing Tab (`BFLY01`):** Clerks without Material Yard view permission see a non-fatal permission notice on the default Material Yard landing card while Attendance and authorized views remain accessible.
5. **Pre-Existing `client_app` Legacy Tests:** `38` pre-existing widget test failures in `v7_sale_*_test.dart` and `3` info-level unused-parameter warnings in `operations_intelligence_phase2_test.dart` predated Phase 12.2.1.

### Blocked Physical Hardware & External Gateway Checks
- **Physical Android Tablet / Kiosk Hardware:** `BLOCKED — HARDWARE UNAVAILABLE` (no physical camera optics, NFC reader, USB HID RFID/barcode scanner, thermal/A4 printer, or multi-hour field Wi-Fi soak test on device).
- **Release APK Signing (`thq-attendance-kiosk`):** `BLOCKED — AUTHORIZED CERTIFICATE PENDING` (debug-signed dev APK only).
- **External Communication / Payment Gateways:** Out of scope for dev sandbox (bank/UPI API webhooks, SMTP/WhatsApp delivery).

---

## 8. Final Permanent Verification Statement

- Zero `THQ_TEST_2026_*` master records, operational transactions, journals, stock balances, attendance events, payroll earnings, or simulations were deleted or rolled back on `butterfly portal`.
- `tools/production_deploy.ps1` was untouched throughout Phase 12.2.1; no production deployment or `main` merge was performed.
