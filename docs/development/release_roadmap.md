# THQ Four-Pillar Intelligence Ecosystem — Five-Release Roadmap & Initial Acceptance Criteria

## Release 1 — Connected Foundation (`v8.6.0`–`v8.6.4`, Schema `#735`–`#739`)
- **Deliverables:**
  - Migration `#735` (`v8.6.0`): `pg_trgm` / `unaccent` / `pg_cron` extensions, Transactional Outbox (`thq_domain_events`, `thq_event_deliveries`, `thq_read_model_freshness`), `thq_effective_context_v860`, event triggers/emitters, batch processor & DLQ/retry RPCs.
  - Migration `#736` (`v8.6.1`): Business DNA core (`dna_entity_links`, `dna_entity_snapshots`, `dna_data_quality_issues`, `dna_entity_profile_v860`, `dna_relationship_graph_v860`, `dna_transaction_lineage_v860`, `dna_data_detective_scan_v860`, `dna_rebuild_index_v860`), plus `#738`–`#739` (`v8.6.3`–`v8.6.4`) Data Detective alignment & task handoff.
  - Migration `#737` (`v8.6.2`): Universal Search Index Foundation (`thq_search_documents`, GIN indexes, `thq_universal_search_v860`, permission-hardened `global_search_v4` compat).
  - `packages/erp_core` shared `ThqBusinessContext` + `ThqPermissionEvaluator.can()` + `thq-api/index.ts` standardized HTTP status propagation (`401`/`403`/`400`/`500`) + new Gateway routes.
- **Acceptance Criteria:** Committed ERP events flow idempotently to Business DNA & Search within `< 1s` inline / `1m` cron, cross-tenant & masked-cost isolation pass SQL security assertions, rebuild reproduces identical indexes.

## Release 2 — Intelligent THQ (`v8.7.0`–`v8.7.1`, Schema `#740`–`#741`)
- **Deliverables:**
  - Fix all 7 Phase 0 OI SQL/UI contract drifts cleanly (Overview, Financial, Expense `v_anomalies`, Sales, Predictive/Simulations, Workforce, Action Centre) in `#740` (`v8.7.0`).
  - Enable `erp_intelligence_actions` prepare/decide/execute workflow linking directly to `business_tasks`, `approval_requests`, `purchase_requests_v484`, `stock_transfers` in `#741` (`v8.7.1`).
  - Add Customer Risk Radar & Next-Buy Prediction, Intelligent Purchase Planner & Supplier Negotiation Assistant, Material Yard & Fleet Intelligence, Proactive `erp_monitor_rules`, Opportunity Finder, and expanded read-only What-If Laboratory (fuel/vehicles/branch expansion/payment delay).
- **Acceptance Criteria:** Every OI tab renders verified Butterfly Portal figures (`0.00` key-drift bugs resolved), simulated scenarios write zero rows to ERP ledgers, proactive actions flow through approvals.

## Release 3 — Universal Interaction (`v8.8.0`, Schema `#742`)
- **Deliverables:** `thq_ask_assistant_v860`, `thq_command_prepare_v860`, saved/recent searches, shell-integrated `Cmd/Ctrl+K` Universal Palette across `client_app` (desktop & web), quick lookup + alerts in `pos_app` & `mobile_pos`, unified search + Ask + drilldown in `client_mobile`, platform search in `admin_panel`, voice-input adapter hook where supported by browser/OS, confirmation cards before any operational draft/command.
- **Acceptance Criteria:** 100% of Search entity types navigate cleanly inside persistent app shell, Ask cites exact authoritative records and masks restricted data, commands never bypass approval rules.

## Release 4 — Visual Operations (`v8.9.0`–`v8.9.1`, Schema `#743`–`#744`)
- **Deliverables:** Configurable `Zone -> Aisle -> Rack -> Shelf -> Bin` hierarchy & `warehouse_layouts`/`warehouse_nodes`, 2D Interactive Warehouse Designer & Stock Map, 8 accessible heatmaps, bin-level movements reconciled 1:1 with `location_stock_movements`, Guided Picking & Putaway with scan verification, Material Yard Stockpile Visualization (verified weight vs labeled volumetric estimates), `#744` (`v8.9.1`) per-variant `pg_advisory_xact_lock` allocation serialization, and generalized `erp_core` offline outbox + `client_mobile` offline scan/count/pick sync.
- **Acceptance Criteria:** `SUM(bin_qty) <= location_stock_balances.quantity` invariant holds under concurrency, bin moves reconcile with inventory ledger, Material Yard estimates clearly badged.

## Release 5 — Unified Business Intelligence & E2E Hardening (Consolidated Acceptance)
- **Deliverables:** Unified THQ Intelligence Centre in `client_app` (combining Radar, Brain, DNA Explorer, Digital Twin, Data Detective, Opportunity Finder, Visual Business Timeline, Smart Workflows, Visual Inventory), cross-app integrations (`pos_app`, `mobile_pos`, `client_mobile`, `admin_panel` Outbox/Sync/Health console), Butterfly Portal full A-to-Z E2E acceptance, Chrome & Edge headless CDP verification, regression tests across all apps.
- **Acceptance Criteria:** `0` critical/high defects, `0` console/HTTP `>=400` errors for Owner sessions, full RBAC/tenant isolation verified across all 4 pillars.
