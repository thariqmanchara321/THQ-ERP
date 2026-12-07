# Pillar 04 Architecture: THQ Business DNA (Connected Relationship & Lineage Graph)

**Owner:** Workstream B — Business DNA  
**Authoritative Anchor:** `public.transaction_story_events_v600`, `public.document_origins`, accounting/inventory/attendance/yard source tables

---

## 1. Design Principle

Business DNA is **not** a second ERP database. Every entity ID, balance, movement, and amount resolves directly to authoritative THQ records. Business DNA builds a rebuildable relationship graph (`dna_entity_links`), summary snapshot cache (`dna_entity_snapshots`), and Data Quality Detective index (`dna_data_quality_issues`) synchronized via `thq_domain_events`.

---

## 2. Canonical Entity Registry & Types

| Entity Type | Source Table | Primary Key | Permission Gate |
|---|---|---|---|
| `customer` | `public.customers` | `id` | `sales.view` / `customers.view` / `owner` |
| `supplier` | `public.suppliers` | `id` | `purchases.view` / `suppliers.view` / `owner` |
| `product` | `public.products` + `product_variants` | `variant_id` / `product_id` | `inventory.view` / `sales.view` |
| `staff` | `public.staff_members_v630` | `id` | `staff.view` / `attendance.view` (wage/bank masked unless `staff.payroll`) |
| `branch` | `public.business_locations` | `id` | `erp_user_has_location_access` |
| `warehouse_node` | `public.warehouse_nodes` | `id` | `inventory.view` + branch scope |
| `sale` | `public.sales` | `id` | `sales.view` |
| `purchase` | `public.purchases` | `id` | `purchases.view` |
| `purchase_order` | `public.purchase_orders_v480` | `id` | `purchases.view` |
| `goods_receipt` | `public.goods_receipts_v484` | `id` | `purchases.view` |
| `purchase_invoice` | `public.purchase_invoices_v484` | `id` | `purchases.view` |
| `journal` | `public.journal_entries` | `id` | `accounting.view` |
| `stock_transfer` | `public.stock_transfers` | `id` | `inventory.view` |
| `material_load` | `public.aggregate_loads_v617` | `id` | `material_yard.view` |
| `trip` | `public.transport_trip_hub_v611` | `id` | `logistics.view` / `material_yard.view` |
| `task` | `public.business_tasks` | `id` | `tasks.view` / assignee |
| `approval` | `public.approval_requests` | `id` | `approvals.view` |

---

## 3. Schemas & RPC Contracts

- `public.dna_entity_links`: Idempotent directed edges (`UNIQUE (tenant_id, from_entity_type, from_entity_id, relation_type, to_entity_type, to_entity_id, source_table, source_id)`), capturing lifecycle links (e.g. `po -> grn -> purchase_invoice -> journal -> supplier_payment`, `sale -> stock_movement -> journal -> customer_receipt`, `material_load -> trip -> vehicle -> driver -> load_cost -> staff_earning`, `variant -> batch -> warehouse_node`).
- `public.dna_entity_snapshots`: Latest metrics + risk flags + freshness timestamp per `(tenant_id, entity_type, entity_id)`, stripped dynamically of cost/payroll fields when caller lacks `cost_visible`/`payroll_visible`.
- `public.dna_data_quality_issues`: Reconciled anomalies (`missing_gst_profile`, `missing_cost_price`, `unassigned_warehouse_bin`, `duplicate_sku_or_phone_candidate`, `unlinked_journal`, `stale_read_model`, `incomplete_po_lifecycle`) with prepared safe remediation metadata (`open | acknowledged | task_created | resolved | dismissed`).
- **RPCs (`v860`):**
  - `dna_entity_profile_v860(p_tenant_id, p_entity_type, p_entity_id, p_location_id)` -> Entity profile + authoritative metrics + Business Brain insights + connected neighbors + recent timeline.
  - `dna_relationship_graph_v860(p_tenant_id, p_entity_type, p_entity_id, p_location_id, p_depth)` -> Breadth-first graph (depth 1–3, permission-filtered nodes & edges) + impact summary.
  - `dna_transaction_lineage_v860(p_tenant_id, p_entity_type, p_entity_id, p_location_id)` -> Complete upstream/downstream lifecycle chain merging `dna_entity_links`, `transaction_story_events_v600`, `document_origins`, and GL journal refs.
  - `dna_data_detective_scan_v860` & `dna_data_detective_list_v860` & `dna_rebuild_index_v860`.
