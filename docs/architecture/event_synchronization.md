# Contract: Event Synchronization, Transactional Outbox & Read-Model Freshness

**Owner:** Workstream A — Intelligence Core & Synchronization  
**Target Extensions:** `pg_cron`, `pgcrypto`  
**Legacy Bridge:** `public.transaction_story_events_v600`, `public.thq_sync_events_v480`, `public.thq_sync_state_v480`

---

## 1. Authoritative Event Envelope Contract (`v1`)

Every committed ERP domain mutation (Sales, Purchases, GRNs, Payments, Returns, Journals, Stock Movements/Transfers/Counts, Attendance/Payroll, Material Yard Loads/Trips, Warehouse Bins, Customers/Suppliers/Products/Staff, Tasks/Approvals) captures an outbox record in `public.thq_domain_events` within the **same database transaction** or via lightweight after-commit triggers bound to authoritative tables:

| Column | Type | Contract |
|---|---|---|
| `id` | `uuid` | Surrogate primary key |
| `tenant_id` | `uuid` | Mandatory tenant boundary |
| `location_id` | `uuid?` | Nullable origin/affected branch or warehouse |
| `idempotency_key` | `text` | Stable deterministic key `<event_type>:<entity_id>:<version_or_seq>` (`UNIQUE (tenant_id, idempotency_key)`) |
| `correlation_id` | `uuid` | Shared root workflow / document lineage ID (propagated from `transaction_story_events_v600` or root PO/Sale/Load) |
| `event_type` | `text` | Canonical dot-name (e.g. `sale.posted`, `purchase.posted`, `stock.moved`, `bin.moved`, `journal.posted`, `customer.updated`, `product.updated`, `load.dispatched`, `attendance.finalized`) |
| `event_version` | `integer` | Schema version (starts at `1`) |
| `priority` | `smallint` | `1` = realtime critical (stock, search, DNA), `2` = standard, `3` = async analytical/forecasting |
| `entity_type` | `text` | Canonical entity identifier (`sale`, `purchase`, `product`, `customer`, `supplier`, `staff`, `journal`, `warehouse_node`, `material_load`, etc.) |
| `entity_id` | `uuid` | Source row UUID |
| `entity_ref` | `text` | Human doc number / SKU / code |
| `source_module` | `text` | Authoritative module (`sales`, `purchases`, `inventory`, `accounting`, `attendance`, `material_yard`, `visual_inventory`, `tasks`) |
| `payload` | `jsonb` | Minimal immutable fact snapshot |
| `status` | `text` | `pending | processing | completed | failed | dead_letter` |
| `attempts` | `integer` | Attempt counter (default `0`, `max_attempts = 5`) |
| `next_retry_at` | `timestamptz` | Exponential backoff timestamp |
| `last_error` | `text?` | Redacted error message on failure |
| `processed_at` | `timestamptz?` | Set ONLY when all active subscribers succeed |

---

## 2. Idempotent Subscriber Delivery (`thq_event_deliveries`)

Sending an event is **never** equated with completion. Each subscriber records an explicit delivery state in `public.thq_event_deliveries (event_id, subscriber_key)` with `PRIMARY KEY (event_id, subscriber_key)`:
- Active subscribers:
  1. `business_dna`: upserts `dna_entity_links` and refreshes affected `dna_entity_snapshots` & quality markers.
  2. `search_index`: upserts `thq_search_documents` FTS/trigram entry + permission tags.
  3. `visual_inventory`: reconciles bin/stockpile freshness and discrepancy flags.
  4. `business_brain`: refreshes incremental `thq_read_model_freshness` and triggers scoped threshold alerts if critical.
  5. `sync_version`: updates `thq_sync_events_v480` / `thq_sync_state_v480` so online clients detect updates cleanly.
- If 3 subscribers succeed and 1 fails, only the failed subscriber transitions to `failed` and retries on the next run; already-completed subscribers are skipped idempotently.

---

## 3. Worker Processing, Retries, Dead-Letter & Reconciliation

- **Inline Fast Path + Worker Pump:**
  - High-priority stock & search updates can be pumped synchronously at commit or immediately after commit via `private.thq_events_process_batch_v860(p_limit, p_tenant_id)`, plus scheduled `pg_cron` execution every minute across pending batches (`FOR UPDATE SKIP LOCKED`).
  - Failed items back off at `interval '30 seconds' * power(2, least(attempts, 5))` up to `max_attempts = 5`, after which they move to `dead_letter` and raise an Admin Health / Action Centre warning.
- **Reconciliation & Full Rebuild (`thq_intelligence_reconcile_v860`):**
  - Verifies lag (`thq_read_model_freshness`), replays pending/failed events, supports `dead_letter` retry (`thq_events_retry_dlq_v860`), and supports full deterministic rebuild from authoritative tables (`dna_rebuild_index_v860`, `search_rebuild_index_v860`).
- **Admin Monitoring:** Exposed to `apps/admin_panel` (`SystemHealthScreen` -> Sync & Outbox Health) and read-model freshness badges inside Operations Intelligence / Intelligence Centre.
