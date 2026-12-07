# Parallel Workstreams & Integration Governance

**Branch:** `feat/four-pillars-intelligence`  
**Strategy:** Parallel component development after shared contracts lock -> Controlled integration gates -> Live `flexi-erp-dev` deployment & E2E verification on `butterfly portal`.

---

## Workstream Allocation & File Ownership Boundaries

| Workstream | Scope | Migration Prefix / Tables Owned | Edge / Dart Packages Owned |
|---|---|---|---|
| **A — Core, Outbox & Context** | Shared event envelope, outbox/deliveries, `pg_cron` worker, freshness, effective context | `20261207150000_*`.. (`thq_domain_events`, `thq_event_deliveries`, `thq_read_model_freshness`) | `packages/erp_core` (`ThqBusinessContext`, `ThqPermissionEvaluator`, `OfflineOperationAdapter`), `supabase/functions/thq-api/index.ts` error mapping |
| **B — Business DNA** | Entity graph, lineage, profiles, Data Detective | `dna_entity_links`, `dna_entity_snapshots`, `dna_data_quality_issues`, `dna_*_v860` RPCs | `apps/client_app/lib/services/business_dna_service.dart`, `features/intelligence/dna_*` |
| **C — Business Brain** | OI v830 contract alignment, Next-Buy, Risk Radar, Purchase Planner, Supplier Negotiation, Yard Intel, Proactive Rules, What-If | `erp_intelligence_*` upgrades, `erp_monitor_rules`, `operations_intelligence_*` & `financial/expense/sales/workforce/predictive_*_v830/v860` | `apps/client_app/lib/services/operations_intelligence_service.dart`, `screens/operations_intelligence_screen.dart` |
| **D — Universal Search & Command** | `pg_trgm` FTS index, Search/Ask/Command RPCs, history/saved views, voice hook | `thq_search_documents`, `thq_search_history`, `thq_search_saved_queries`, `thq_universal_search_v860`, `thq_ask_assistant_v860`, `thq_command_prepare_v860` | `apps/client_app/lib/services/universal_search_service.dart`, `features/universal_search/` + shared palette in `packages/thq_ui` |
| **E — Visual Inventory** | Warehouse hierarchy, 2D designer/map, heatmaps, guided picking, Material Yard stockpiles, mobile offline | `warehouse_layouts`, `warehouse_nodes`, `warehouse_bin_balances`, `warehouse_bin_movements`, `warehouse_pick_tasks`, `warehouse_pick_lines`, `material_yard_stockpiles` | `apps/client_app/lib/features/visual_inventory/`, `apps/client_mobile/lib/features/visual_inventory/` + local SQLite queue |
| **F — Unified Applications & UI** | Unified Intelligence Centre, persistent header triggers across all apps, POS alerts, Admin sync/outbox monitor, Mobile CRM/OI/Maps | N/A (consumes A–E contracts cleanly) | `apps/client_app`, `apps/pos_app`, `apps/mobile_pos`, `apps/client_mobile`, `apps/admin_panel`, `packages/thq_ui` |
| **G — Security, Quality & Verification** | RLS/RBAC tests, SQL regression suites, Butterfly Portal E2E scripts, browser CDP verification | `supabase/tests/test_four_pillars_*.sql` | Unit/widget tests across all apps & packages; acceptance reports |

---

## Non-Negotiable Integration Rules
1. **Sequential Migration Numbers on Shared DB:** Only one migration owns each timestamped `#735`, `#736`, `#737` slot; zero concurrent overlapping `CREATE OR REPLACE` on the same RPC across workstreams.
2. **Contract Verification First:** Dart models/services and SQL/Edge payloads verify shared field names (`test_*_v860.sql` + unit tests) before UI wiring.
3. **Permanent Existing Guarantees Preserved:** Never modify `tools/production_deploy.ps1`, never delete Butterfly Portal `THQ_TEST_2026_*` test data, and never deploy to production.
