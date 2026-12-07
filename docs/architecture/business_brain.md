# Pillar 01 Architecture: THQ Business Brain

**Owner:** Workstream C — Business Brain  
**Existing Foundation:** `OperationsIntelligenceService`, `OperationsIntelligenceScreen` (13 tabs), `erp_intelligence_insights`, `erp_intelligence_actions`, `erp_intelligence_forecasts`, `erp_intelligence_simulations`

---

## 1. Release 1/2 Contract Alignment (Fixing Phase 0 Drift Immediately)

1. **`operations_intelligence_summary_v830`:** Restore compatibility keys required by `_overviewTab` while keeping clean Phase 15 location/cost scoping (`from_date`, `to_date`, `gross_profit`, `gross_margin_pct`, `expenses`, `net_operating_profit`, `inventory_value`, `total_monitored_variants`, `receivables`, `overdue_receivables`, `payables`, `overdue_payables`, flat pipeline merge + nested `pipeline`, broad `status` count, and dynamic period range on `hourly_distribution`).
2. **`financial_intelligence_v830` & `expense_intelligence_v830`:** Align JSON payload keys (`trial_balance_health`, `tax_intelligence`, `projections_30d`, `performance.<metric>.current/previous`, nested `cash`/`bank`/`contra_transfers`/`daily_flow`, `accounts_receivable`, `accounts_payable`, `top_debtors`/`top_creditors`; fix `v_anomalies` append overwrite in `expense_intelligence_v830`).
3. **`sales_intelligence_v830`:** Align `growing_products`, `declining_products`, `returns`, `prev_from_date`, `prev_to_date`; add **Customer Next-Buy Prediction** & **Customer Risk Radar** & repeat-purchase cadence + bundle affinity.
4. **`workforce_intelligence_v830`:** Align `earning_kind`/`total_amount`, `active_staff`/`overtime_ratio_pct`, title-case status badges, and `evaluated_at`/`has_attendance_data` freshness metadata while masking payroll amounts from non-authorized roles.
5. **`erp_intelligence_action_centre_v830`:** Restore `'unresolved'` status filter (`new`, `new_insight`, `under_review`, `acknowledged`, `in_progress`, `reopened`, `escalated`), accept `'operations'`/`'operational_efficiency'` uniformly, expose `total_impacted_amount`, and wire `erp_intelligence_actions` execution lifecycle (`prepare -> decide -> execute`) directly to `business_tasks`, `approval_requests`, `purchase_requests_v484`, `stock_transfers`, and `notifications`.
6. **`predictive_intelligence_v830` & `simulate_business_scenario_v830`:** Replace hardcoded cash/baseline constants with real `accounting_accounts` + historical ledger baselines, support both UI and API scenario parameter names (plus `vehicle_addition`, `fuel_price`, `branch_expansion`, `stock_purchase`, `payment_delay`), enforce tenant & location isolation on `delete_business_simulation_v830`, and surface explicit confidence + coverage + freshness badges (never claiming guarantees).

---

## 2. Net-New Business Brain Domains & Capabilities

- **Customer Risk Radar & Next-Buy Prediction:** Expected reorder interval vs days since last invoice, credit exposure ratio, cheque/return stress signals, declining order frequency.
- **Intelligent Purchase Planner & Supplier Negotiation Assistant:** Multi-branch net effective stock (`on_hand - reserved + incoming_po + in_transit`), weighted velocity (`7d/30d/90d`), supplier lead times, unit price variance history, cash-flow buffer guardrail, and alternate supplier rate comparison.
- **Material Yard Intelligence:** Commodity margin by grade (`M-Sand`, `P-Sand`, `20mm`, `40mm`), weighbridge vs volumetric variance, diesel/toll cost per CFT/ton/km, truck & driver utilization, trip profitability, and stockpile aging.
- **Proactive Monitoring (`erp_monitor_rules`):** Tenant-configurable alert thresholds (margin drop, dead stock spike, overdue credit breach, POS cash variance, idle customer, clock/OT surge) feeding into `erp_intelligence_insights` in the Action & Risk Centre without creating a separate alert platform.
- **Opportunity Finder:** Bundling pairs (`sale_items` co-occurrence), high-margin under-promoted SKUs, regional rebalancing surplus -> deficit pairs, dormant high-LTV customers.
