# Pillar 02 Architecture: THQ Universal Search, Ask & Command

**Owner:** Workstream D — Universal Search & Command  
**Extensions:** `pg_trgm`, `unaccent`, `fuzzystrmatch`

---

## 1. Three Integrated Modes Under One Interface (`Cmd/Ctrl+K` & Header Trigger)

| Mode | Trigger | Execution Engine | Security Boundary |
|---|---|---|---|
| **Search Mode** | Any keyword, SKU, barcode/QR, invoice no., phone, name | `public.thq_universal_search_v860` querying `thq_search_documents` (`GIN tsvector` + `gin_trgm_ops`) + live `Modules/Screens/Reports` catalog | Strict server-side `tenant_id`, `erp_document_scope_allowed`, module entitlement, and `required_permission` trim |
| **Ask Mode** | Natural-language question or `? ` prefix (`"today sales"`, `"who owes most"`, `"low stock"`, `"diesel expense"`, `"compare suppliers"`) | `public.thq_ask_assistant_v860`: deterministic intent + entity parser + SQL metric evaluator returning verified figures, confidence, freshness, and clickable `source_references` | Calls only permission-verified aggregates; masks cost/payroll fields when caller lacks permissions; **zero fabricated answers** |
| **Command Mode** | Action phrase or `> ` prefix (`"new invoice for ..."`, `"create po for ..."`, `"prepare transfer"`, `"assign task"`, `"run simulation"`) | `public.thq_command_prepare_v860`: resolves current `ThqBusinessContext` + entity IDs + pre-filled payload + confirmation summary | **Never commits financial/stock mutations directly.** Routes via navigation prefill, draft, or `approval_requests` / explicit confirmation dialog |

---

## 2. Search Index (`thq_search_documents`)

- **Indexed Entity Types:** `customer`, `supplier`, `product` (variant + barcode + identifier), `sale`, `purchase`, `purchase_order`, `goods_receipt`, `purchase_invoice`, `customer_receipt`, `supplier_payment`, `journal`, `stock_transfer`, `stock_count`, `warehouse_node` (Zone/Rack/Shelf/Bin/Stockpile), `staff`, `material_load`, `trip`, `task`, `approval`, `workshop_job`, `module_screen`, `report`.
- **Capabilities:** Partial/prefix matching, trigram typo tolerance (`similarity >= 0.25`), exact identifier/barcode boost (`similarity = 1.0`), branch filter (`p_location_id`), entity-type filter, date range filter, saved searches (`thq_search_saved_queries`), per-user recent search history (`thq_search_history`), hardware wedge & camera barcode/QR pass-through, and multi-step follow-up conversation state (`context` JSONB).
- **Backward Compatibility:** `global_search_v4` delegates safely to hardened branch/permission logic or wraps `thq_universal_search_v860` cleanly so existing callers never break, while `GlobalSearchScreen` upgrades into the shell-persistent overlay palette navigating directly into any module/record via `ClientNavigationScope.navigate(..., args: ...)`.
