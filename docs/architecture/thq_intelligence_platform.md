# THQ ERP — Four-Pillar Intelligence Platform Architecture & Phase 0 Baseline

**Release Target:** `v8.6.0`+ (`Schema #735+`)  
**Branch:** `feat/four-pillars-intelligence` (branched cleanly from `feat/attendance-workforce-platform` `c9a5bcd`)  
**Development Environment:** `flexi-erp-dev` (`yguzrxcdvyimjrfvtcvp`, Postgres 17.6.1, `ap-south-1`)  
**Designated Permanent Testing Business:** `butterfly portal` (`tenant_id`: `a659b6de-885d-44ed-9fa7-93eefa7d47d2`, `BIZ-A659B6DE885D`)

---

## 1. Phase 0 Discovery Summary (Verified Ground Truth)

### 1.1 Existing Reusable Infrastructure
- **API Gateway & Contracts:** `supabase/functions/thq-api/index.ts` (`POST`, JWT validated via `auth.getUser()`, `v1` envelope) and `packages/erp_core/lib/src/thq_api.dart` (`ThqApiRequest`, `ThqSyncVersions`, `ThqApiContract`).
- **Authoritative ERP Core:** `journal_entries`/`journal_lines`, `location_stock_balances`/`location_stock_movements` (mutated via `private.v4_location_stock_apply`), `inventory_batches_v483`, `inventory_serials_v483`, `sales`, `purchases`, `purchase_orders_v480`, `goods_receipts_v484`, `purchase_invoices_v484`, `staff_members_v630`, `attendance_*`, `aggregate_loads_v617`, `material_load_costs_v630`, `transport_trip_hub_v611`, `approval_requests`, `business_tasks`, `notifications`.
- **Lineage & Sync Seeds:** `public.transaction_story_events_v600` (correlation ID, root entity, related entities, hash chain), `public.document_origins`, `public.thq_sync_events_v480` + `public.thq_sync_state_v480`.
- **Intelligence Seed:** `OperationsIntelligenceService` (22 methods), `OperationsIntelligenceScreen` (13 tabs), `erp_intelligence_insights`, `erp_intelligence_actions`, `erp_intelligence_finding_reviews`, `erp_intelligence_forecasts`, `erp_intelligence_simulations`, plus `AuditIntelligenceScreen`.
- **Shared UI & Offline Outbox (`erp_core` / `thq_ui`):** `OfflineSyncCoordinator` + `OfflineStorageAdapter` (currently POS-sale-specific), `ProductIdentificationEngine`, `SmartScannerController`, `WirelessScannerCoordinator`, `ThqDesktopShell`, `ThqTopBar`, `ThqResponsiveTable`, `ClientNavigationScope`, `BrowserRouteHelper`.
- **Postgres 17.6 Extensions Available:** `pg_trgm 1.6`, `unaccent 1.1`, `fuzzystrmatch 1.2`, `pg_cron 1.6.4`, `pg_net 0.20.4`, `vector 0.8.2` (currently only `pgcrypto` and `uuid-ossp` installed).

### 1.2 Critical Phase 0 Defects & Architectural Gaps Identified
1. **OI UI/SQL Contract Drift (7 Areas):** Overview (`operations_intelligence_summary_v830` overwritten in `20261126150000`), Financial (`performance.{current}` inversion, `accounting_health` vs `trial_balance_health`, flat vs nested cash flow/working capital), Expense (`categories` vs `by_category`, `v_anomalies` overwrite bug), Sales (`growing` vs `growing_products`, `sales_returns` vs `returns`), Predictive/Simulations (`credit_policy`/`staffing`/`stock_transfer` arg mismatches, hardcoded cash constant, missing tenant guard on `delete_business_simulation_v830`), Workforce (`kind` vs `earning_kind`, `staff_count` vs `active_staff`, case-sensitive `'sufficient'`), Action Centre (`'unresolved'` status filter, `'operations'` vs `'operational_efficiency'`, unused `erp_intelligence_actions` execution pipeline).
2. **Search Fragmentation & Security:** `global_search_v4` uses `LIKE '%q%'` with zero FTS/trigram indexes, no `p_location_id`, missing branch/permission checks across 6 of 10 branches, and pushes a separate full-screen `GlobalSearchScreen` resolving only 4/10 entity types (`client_mobile` uses client-side 5-RPC fanout without navigation; `pos_app`/`mobile_pos`/`admin_panel` have no global search).
3. **Permission & Shell Fragmentation:** No shared `can()` helper across apps (`mobile_pos` `PosSession` lacks `roles`/`permissions` altogether); `ClientSession`/`LocationScopeService`/`ThqWorkspaceManager` duplicated in `client_app` & `pos_app`; `thq-api/index.ts` collapses `42501` access denials into HTTP `400`.
4. **Missing Core Capabilities:** No idempotent transactional event outbox (`thq_domain_events`), no Business DNA entity/relationship index or Data Detective workflows, no spatial sub-location hierarchy (`Zone -> Rack -> Shelf -> Bin`) or 2D Warehouse/Yard Stockpile maps, and no offline warehouse capture in `client_mobile`.

---

## 2. Shared THQ Intelligence Core Architecture

```
+-----------------------------------------------------------------------------+
|                    UNIFIED THQ INTELLIGENCE CENTRE (ALL APPS)               |
|  * THQ Business (Full 4 Pillars)    * THQ POS (Quick Search + Alerts)       |
|  * THQ Mobile (Voice/Scan/Maps)     * THQ Admin (Sync, Health, Config)      |
+-------------------------------+-----------------------+---------------------+
                                |   Shared Context &    |
                                |   Permission Contract |
                                v                       v
+-------------------------------+-----------------------+---------------------+
|                  THQ API & RPC GATEWAY (thq-api v1 + Supabase RPC)          |
|  Shared Evaluator: thq_context_assert_v860 + Dart ThqPermissionEvaluator    |
+-------+-------------------+--------------------+--------------------+-------+
        |                   |                    |                    |
        v                   v                    v                    v
+---------------+   +---------------+    +---------------+    +---------------+
| BUSINESS DNA  |   | BUSINESS BRAIN|    | UNIVERSAL UX  |    | VISUAL INV.   |
| * Entity Graph|   | * Finance/Sale|    | * FTS + Trgm  |    | * 2D Layouts  |
| * Lineage/Story   | * Inv/Cust/Sup|    | * Ask Engine  |    | * Zone->Bin   |
| * Data Detect |   | * Yard/Staff  |    | * Cmd Drafts  |    | * Stockpiles  |
+-------+-------+   | * What-If/Risk|    +-------+-------+    | * Guided Pick |
        ^           +-------+-------+            ^            +-------+-------+
        |                   ^                    |                    |
        +-------------------+--------------------+--------------------+
                            |   Idempotent Outbox Subscribers (pg_cron / RPC)
                            v
+-----------------------------------------------------------------------------+
|            TRANSIENT-SAFE EVENT BUS & READ-MODEL FRESHNESS LAYER            |
|  * thq_domain_events (outbox + retry + DLQ) * thq_event_deliveries          |
|  * transaction_story_events_v600 bridge     * thq_read_model_freshness      |
+-----------------------------------------------------------------------------+
                            ^
                            |   Single Authoritative Write Commit
+-----------------------------------------------------------------------------+
|                     AUTHORITATIVE THQ ERP TRANSACTION LAYER                 |
|  Sales | Purchases | GL Journals | Inventory Ledgers | Attendance | Yard    |
+-----------------------------------------------------------------------------+
```

### Non-Negotiable Architecture Rules
1. **Single Source of Truth:** Financial figures come solely from `journal_entries`/`journal_lines` and authoritative transaction tables; physical stock sums come solely from `location_stock_balances`/`location_stock_movements` (bin allocations always reconcile `<=` authoritative branch on-hand stock).
2. **Rebuildable Derived Models:** `dna_entity_links`, `dna_entity_snapshots`, `thq_search_documents`, and `erp_intelligence_insights` are derived indexes that can be rebuilt deterministically from committed ERP tables without altering transactional state.
3. **Fail-Closed Confirmation & Approval:** No command or AI/assistant suggestion can post financial entries, stock adjustments, or historical mutations without passing existing ERP approval and confirmation gates.
