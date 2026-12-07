# Contract: Unified Business Context & Permission Enforcement

**Owners:** Workstreams A, F, G  
**Applies To:** Postgres RPCs (`public` / `private`), `supabase/functions/thq-api`, `packages/erp_core`, `client_app`, `pos_app`, `client_mobile`, `mobile_pos`, `admin_panel`

---

## 1. Shared Business Context Contract (`ThqBusinessContext`)

Every Intelligence, Search/Ask/Command, Business DNA, and Visual Inventory request carries an explicit normalized context object rather than guessing scope:

| Field | Type | Rules |
|---|---|---|
| `tenant_id` | `uuid` | Required; authenticated membership enforced server-side (`erp_user_has_tenant_access`) |
| `location_id` | `uuid?` | Active branch (`null` allowed ONLY when `canViewAllLocations == true` and endpoint supports multi-branch merge) |
| `warehouse_node_id` | `uuid?` | Optional active zone/rack/bin/stockpile node |
| `entity_type` | `text?` | Active screen entity (`customer`, `product`, `supplier`, `employee`, `sale`, `purchase`, `material_load`, etc.) |
| `entity_id` | `uuid?` | Active focused record UUID |
| `period_from` / `period_to` | `date?` | Reporting window |
| `app_scope` | `text` | `client | pos | client_mobile | mobile_pos | admin` |

---

## 2. Canonical Permission Keys & Unified Evaluation Contract

### Backend (PostgreSQL Authority)
- All intelligence/DNA/search/visual-inventory RPCs call:
  1. `private.erp_user_has_tenant_access(p_tenant_id)` -> raises `errcode = '42501'` (`Access denied`).
  2. `private.erp_assert_location_access(p_tenant_id, p_location_id, p_mode)` -> validates single branch (`'view' | 'operate' | 'manage'`) or tenant-wide scope (`erp_can_view_all_locations`).
  3. Row-level filtering uses `private.erp_document_scope_allowed(p_tenant_id, row.location_id, p_location_id, 'view')`.
- **Sensitivity Masking (Never Bypassed in SQL/Search/Ask/DNA):**
  - **Cost & Margin Data:** Requires `owner` OR `inventory.view_cost` OR `inventory.manage`. Masked to `null` + `cost_visible = false` otherwise.
  - **Financial & Accounting Ledgers:** Requires `owner` OR `accounting.view` OR `accounting.manage`.
  - **Employee Compensation / Payroll / Attendance Logs:** Requires `owner` OR `staff.payroll` OR `attendance.manage` OR `attendance.view_all` (self-service returns own `user_id` only).
  - **Audit Findings & Risk:** Requires `owner` OR `audit.view` OR `audit.manage` (attendance audit requires `attendance.audit_view`).

### Edge Gateway (`supabase/functions/thq-api/index.ts`)
- Propagate Postgres authorization failures accurately:
  - SQLSTATE `42501` / permission denial messages -> HTTP `403`.
  - Unauthenticated -> HTTP `401`.
  - Missing RPC (`PGRST202`) / ambiguous overload (`PGRST203`) -> HTTP `500` structured diagnostic (never silently masked as validation `400`).
  - Input validation (`22023`, missing field) -> HTTP `400`.

### Client Applications (`packages/erp_core`)
- Provide unified `ThqPermissionEvaluator` with `bool can(String permission)` and `bool canAny(Iterable<String> permissions)` across `client_app`, `pos_app`, `client_mobile`, `mobile_pos`, and `admin_panel`:
  - `owner` role automatically satisfies module/domain permissions unless explicitly restricted by tenant/module subscription (`isEntitled` + `hasModule` + `deviceAllows`).
  - `_menuNodeAllowed` fixes the Phase 0 gap by honoring `owner` role override cleanly.
  - `mobile_pos` session loader extends `mobile_pos_terminal_context_v520` / `PosSession` to include user `roles` and `permissions` instead of module keys alone.
  - Subscription entitlement check parity enforced in `client_mobile` (`MobileSessionService`).
  - Cached search/intelligence state in client apps keys by `(tenantId, userId, permissionEpoch)` and clears immediately on `AuthChangeEvent.signedOut` or permission refresh.
