# Pillar 03 Architecture: THQ Visual Inventory & Material Yard Stockpiles

**Owner:** Workstream E — Visual Inventory  
**Authoritative Stock Authority:** `public.location_stock_balances`, `public.location_stock_movements`, `private.v4_location_stock_apply`, `public.inventory_batches_v483`, `public.inventory_serials_v483`, `public.aggregate_loads_v617`

---

## 1. Storage Hierarchy & Constraints

Configurable per location (`public.business_locations`):
`Business -> Branch -> Warehouse -> Zone -> Aisle -> Rack -> Shelf -> Bin` (plus `Staging | Receiving | Dispatch | Weighbridge | Stockpile` nodes).

- Businesses and branches that do not configure sub-locations keep functioning unchanged at `location_id` granularity.
- Where bins/stockpiles are configured:
  - Total binned quantity in `warehouse_bin_balances` for `(tenant_id, location_id, variant_id)` is verified against `location_stock_balances.quantity` (`SUM(bin_qty) <= location_stock_balances.quantity`, remainder explicitly labeled `"Unassigned / Bulk Floor"`).
  - Posting physical stock receipts, adjustments, transfers, or guided picks creates **first** the authoritative `location_stock_movements` entry (or `stock_transfers`/`stock_counts`), and logs the corresponding `warehouse_bin_movements` entry referencing `stock_movement_id` inside the same RPC transaction!

---

## 2. Database Entities

- `public.warehouse_layouts`: Per-location 2D floorplan (`id`, `tenant_id`, `location_id`, `name`, `width_units`, `height_units`, `unit_label` `'ft'|'m'`, `grid_size`, `is_active`, `settings`).
- `public.warehouse_nodes`: Hierarchical spatial nodes (`id`, `tenant_id`, `location_id`, `layout_id`, `parent_node_id`, `node_type` (`zone|aisle|rack|shelf|bin|bay|stockpile|staging|receiving|dispatch|weighbridge`), `code`, `name`, `barcode` [unique per tenant], `x`, `y`, `w`, `h`, `rotation`, `level_index`, `capacity_qty`, `capacity_volume`, `allowed_category_ids`, `is_blocked`, `blocked_reason`, `is_archived`, `metadata`).
- `public.warehouse_bin_balances`: `(tenant_id, location_id, node_id, variant_id, batch_id nullable)` -> `quantity`, `reserved_quantity`, `damaged_quantity`, `last_movement_at`, `updated_at`.
- `public.warehouse_bin_movements`: Immutable trail linking `node_id`, `variant_id`, `batch_id`, `serial_id`, `movement_type` (`putaway|bin_transfer|pick|count_adjust|damage|stockpile_in|stockpile_out|reconcile`), `quantity_delta`, `stock_movement_id`, `reference_type`, `reference_id`, `actor_user_id`.
- `public.warehouse_pick_tasks` & `public.warehouse_pick_lines`: Guided putaway/picking queue sorted by `(zone, aisle, rack, shelf, bin)` walk sequence with bin-barcode + item-barcode scan verification (`picked_qty`, `status`, `verified_by`).
- `public.material_yard_stockpiles`: Material Yard bay/stockpile records (`node_id`, `variant_id`, `batch_id`, `quality_grade`, `length_ft`, `width_ft`, `height_ft`, `volume_cft`, `bulk_density`, `estimated_qty`, `weighed_qty`, **`is_estimated boolean`**) connected directly to `aggregate_loads_v617` inward/outbound dispatches and `location_stock_balances`. Estimated volumes are always labeled `"ESTIMATE"` in UI/reports unless weighbridge-verified (`measurement_method = 'weighbridge'`).

---

## 3. Visual Analytics & Applications

- **2D Interactive Warehouse Designer & Stock Map (`client_app` + `client_mobile`):** Draw/drag zones, racks, shelves, bins, and yard bays; click any node to inspect product, available/reserved/damaged qty, batch/expiry, last movement, capacity %, and incoming/pending transfers; navigate straight to Product DNA / Stock Movement Ledger.
- **8 Heatmaps (Rendered with Colors + Numeric Badges + Icons for Accessibility):** Stock Density, Aging/Slow Stock, Movement Velocity, Capacity Utilization, Demand Hotspots, Valuation Concentration, Expiry/FEFO Risk, Turnover Ratio.
- **Offline Mobile Warehouse Operations (`client_mobile`):** Lightweight local SQLite queue (extending `erp_core`'s `OfflineStorageAdapter` pattern to generic task/count/pick/putaway envelopes) for barcode/QR scan-to-bin offline capture and idempotent sync.
