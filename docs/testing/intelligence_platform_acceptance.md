# THQ ERP Four-Pillar Intelligence Ecosystem — Acceptance Report

**Branch:** `feat/four-pillars-intelligence`
**Supabase Dev Environment:** `flexi-erp-dev` (`yguzrxcdvyimjrfvtcvp`, `ap-south-1`, PostgreSQL 17.6)
**Permanent Test Tenant:** Butterfly Portal (`a659b6de-885d-44ed-9fa7-93eefa7d47d2` / `BIZ-A659B6DE885D`)

## 1. Schema Migrations Pushed & Verified (`#735`–`#743+`)
- `20261207150000_four_pillars_outbox_and_context_core.sql` (`#735` / `v8.6.0`): Transactional outbox (`thq_domain_events`, `thq_event_deliveries`, `thq_read_model_freshness`), 17 capture triggers, `thq_effective_context_v860`, worker/DLQ RPCs.
- `20261207151000_four_pillars_business_dna_foundation.sql` (`#736` / `v8.6.1`): `dna_entity_links`, `dna_entity_snapshots`, `dna_data_quality_issues`, graph/lineage/profile/detective RPCs.
- `20261207152000_four_pillars_universal_search_foundation.sql` (`#737` / `v8.6.2`): FTS + `pg_trgm` `thq_search_documents`, `thq_universal_search_v860`, hardened `global_search_v4`.
- `20261207153000` & `20261207153500` (`#738`–`#739` / `v8.6.3`–`v8.6.4`): Detective scan fixes + `dna_data_detective_create_task_v860`.
- `20261207154000_four_pillars_oi_contract_harmonization.sql` (`#740` / `v8.7.0`): `operations_intelligence_summary_v830`, `expense_intelligence_v830`, `erp_intelligence_action_centre_v830`, hardened `delete_business_simulation_v830`, and 10 real-baseline read-only What-If scenarios (`simulate_business_scenario_v830`).
- `20261207160000` / `160500` / `161000` (`#741` / `v8.7.1`): `erp_monitor_rules`, `erp_intelligence_action_prepare/decide/execute/list_v860`, `customer_intelligence_radar_v860`, `intelligent_purchase_planner_v860`, `supplier_negotiation_assistant_v860`, `material_yard_intelligence_v860`, `opportunity_finder_v860`, and `private.business_brain_ingest_domain_event_v860`.
- `20261207163000` & `20261207163500` (`#742` / `v8.8.0`): Enriched search indexing (GST `G2627-*`, POS `T26P-*`, PO/GRN/PI, Screens, Reports, dynamic `warehouse_nodes`), deterministic permission-scoped `thq_ask_assistant_v860`, safe `thq_command_prepare_v860`, history & saved queries RPCs.
- `20261207170000` & `20261207170500` (`#743` / `v8.9.0`): `warehouse_layouts`, `warehouse_nodes`, `warehouse_bin_balances`, `warehouse_bin_movements`, `warehouse_pick_tasks`, `warehouse_pick_lines`, `material_yard_stockpiles`, 8 heatmaps, ceiling invariant (`SUM(bin_qty) <= location_stock_balances.quantity`), pick confirmation, stockpile estimation transparency, and `array_append` fix on outbox trigger dispatch.

## 2. Edge Functions Deployed & Verified
- `supabase/functions/thq-api/index.ts` deployed to `yguzrxcdvyimjrfvtcvp`: verified `15` new/updated resource routes (`effective-context`, `outbox-health`, `business-dna`, `universal-search`, `business-brain-v2`, `visual-inventory`), `403` cross-location enforcement, and `404` unknown resource response.

## 3. Automated & Live Verification Results
- **SQL Integration & Security Suite (`supabase/tests/test_four_pillars_ecosystem.sql`):** Exited `0` on `flexi-erp-dev` verifying outbox idempotency, OI contract keys, read-only What-If isolation, DNA graph, Ask assistant, and Visual Inventory `22023` ceiling invariant.
- **Butterfly Portal Live End-to-End API Runs:**
  - `#740`: `action_centre_summary` (`23` findings, `452075.52` impacted), `delete_business_simulation_v830` (`403`/`42501`), all 11 simulation category aliases passed with sales=`58`, purchases=`16`, journals=`147` unchanged.
  - `#741`: Monitor rules evaluation (`triggered: 1` initial, cooldown enforced), fail-closed action approval & task creation (`business_tasks`), Customer Radar (`8`), Purchase Planner (`2`), Supplier Negotiation (`6`), Material Yard (`6` loads, `3` vehicles), Opportunity Finder (`9`), Outbox drained (`failed: 0`).
  - `#742`: Search index rebuilt (`392` documents); matched `G2627` (`5` hits), `T26P` (`4` hits), `Visual Inventory` (`2` hits); Ask Cash balance (`403` cross-loc, masked `accounting_balances` for `BFLY01` employee); Command navigation/task/simulation verified.
  - `#743`: Visual Inventory bootstrap (`7` nodes), idempotent putaway + duplicate dedup, `400` invariant rejection on over-allocation, all 8 heatmaps (`stock_value` masked for restricted employee), stockpile estimation tagging, pick confirmation (`completed`), `403` cross-loc on `WH01`.
- **Flutter Unit & Widget Tests:**
  - `packages/erp_core`: `206 / 206` passed.
  - `apps/client_app/test/four_pillars_ui_test.dart`: `2 / 2` passed.
  - `apps/client_mobile/test/mobile_visual_inventory_offline_test.dart`: `1 / 1` passed.
  - `apps/mobile_pos/test/pos_session_permissions_test.dart`: `1 / 1` passed.
- **Flutter Web Release & Headless Browser CDP Verification (`apps/client_app`):**
  - `flutter build web --release --no-pub` succeeded (`194.7s`).
  - Verified live via CDP in **Google Chrome** and **Microsoft Edge** at `1366x768`, `1440x900`, and `1920x1080`: `hasFlutterMount: true`, zero horizontal scroll overflow (`scrollWidth == clientWidth`), `0` console errors, `0` uncaught exceptions, `0` HTTP `>= 400` responses.

## 4. Known Baseline Notes
- Pre-existing repository legacy widget test failures in `apps/client_app` (`v7_sale_fields_visibility_test.dart` / `v7_sale_signature_layout_test.dart`) were outside Four Pillars scope and unchanged.
- Pre-existing local changes in `tools/production_deploy.ps1` remain unstaged and untouched; production deployment was not executed.
