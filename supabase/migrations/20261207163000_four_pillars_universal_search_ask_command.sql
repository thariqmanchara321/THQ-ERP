-- ============================================================================
-- Migration: 20261207163000_four_pillars_universal_search_ask_command.sql
-- Purpose: THQ ERP Four-Pillar Ecosystem — Release 3 (Pillar 02 Complete)
--          1. Enrich search_rebuild_index_v860 & search_ingest_domain_event_v860
--             with GST/POS/Local invoice numbers, POs, GRNs, Purchase Invoices,
--             App Navigation Screens, Reports, and Warehouse Nodes (dynamic).
--          2. Deterministic Permission-Scoped Ask Assistant (thq_ask_assistant_v860)
--             with verified record citations & follow-ups.
--          3. Safe Command Preparation Engine (thq_command_prepare_v860)
--             routing mutations through confirmation & approval workflows.
--          4. Search History & Saved Queries RPCs.
-- Schema release: #742 (v8.8.0)
-- ============================================================================

begin;

-- 1. Enriched Outbox Incremental Search Subscriber
create or replace function private.search_ingest_domain_event_v860(p_event_id uuid)
returns void
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_ev public.thq_domain_events%rowtype;
  r record;
  v_gst_no text;
  v_term_no text;
  v_loc_no text;
begin
  select * into v_ev from public.thq_domain_events where id = p_event_id;
  if not found or v_ev.entity_id is null then
    return;
  end if;

  if v_ev.event_type like '%.delete' then
    delete from public.thq_search_documents
    where tenant_id = v_ev.tenant_id and entity_type = v_ev.entity_type and entity_id = v_ev.entity_id;
    return;
  end if;

  if v_ev.entity_type in ('product', 'product_variant') then
    for r in
      select pv.tenant_id, pv.id as eid, coalesce(p.tracking_code, pv.sku) as eref,
             p.name || case when coalesce(pv.name,'') <> '' and pv.name <> p.name then ' · ' || pv.name else '' end as title,
             concat_ws(' • ', 'SKU ' || pv.sku, nullif(pv.part_number,''), nullif(pv.barcode,'')) as sub,
             coalesce(p.description,'') || ' ' || coalesce(pv.sku,'') || ' ' || coalesce(pv.barcode,'') || ' ' || coalesce(pv.part_number,'') as extra
      from public.product_variants pv
      join public.products p on p.id = pv.product_id
      where pv.tenant_id = v_ev.tenant_id and (pv.id = v_ev.entity_id or p.id = v_ev.entity_id)
    loop
      perform private.search_upsert_doc_v860(r.tenant_id, 'product', r.eid, r.eref, r.title, r.sub, 'inventory', null, array['inventory.view','inventory.manage','sales.view'], null, r.extra);
    end loop;

  elsif v_ev.entity_type = 'customer' then
    select * into r from public.customers where id = v_ev.entity_id and tenant_id = v_ev.tenant_id;
    if found then
      perform private.search_upsert_doc_v860(r.tenant_id, 'customer', r.id, coalesce(r.tracking_code, r.phone), r.name, concat_ws(' • ', r.phone, r.email, r.tax_number, r.city), 'customers', null, array['customers.view','customers.manage','sales.view'], r.created_at::date, coalesce(r.notes,''));
    end if;

  elsif v_ev.entity_type = 'supplier' then
    select * into r from public.suppliers where id = v_ev.entity_id and tenant_id = v_ev.tenant_id;
    if found then
      perform private.search_upsert_doc_v860(r.tenant_id, 'supplier', r.id, coalesce(r.tracking_code, r.phone), r.name, concat_ws(' • ', r.phone, r.email, r.tax_number, r.city), 'suppliers', null, array['suppliers.view','suppliers.manage','purchases.view'], r.created_at::date, coalesce(r.notes,''));
    end if;

  elsif v_ev.entity_type = 'sale' then
    select s.*, o.location_id as loc into r from public.sales s
    left join public.document_origins o on o.tenant_id = s.tenant_id and o.entity_type = 'sale' and o.entity_id = s.id
    where s.id = v_ev.entity_id and s.tenant_id = v_ev.tenant_id;
    if found then
      select max(document_number) into v_gst_no from public.gst_document_snapshots_v520 where tenant_id = r.tenant_id and source_type = 'sale' and source_id = r.id;
      select max(terminal_number) into v_term_no from public.device_document_numbers where tenant_id = r.tenant_id and entity_type = 'sale' and entity_id = r.id;
      select max(local_number) into v_loc_no from public.location_document_numbers where tenant_id = r.tenant_id and entity_type = 'sale' and entity_id = r.id;

      perform private.search_upsert_doc_v860(
        r.tenant_id, 'sale', r.id,
        coalesce(v_gst_no, v_term_no, v_loc_no, r.tracking_code, r.sale_number),
        coalesce(v_gst_no, v_term_no, r.sale_number),
        concat_ws(' • ', nullif(r.sale_number, coalesce(v_gst_no, v_term_no, r.sale_number)), r.customer_name, '₹' || round(r.grand_total,2)::text, r.status),
        'sales', r.loc, array['sales.view','sales.manage','sales.create'], r.sale_date,
        concat_ws(' ', r.sale_number, v_gst_no, v_term_no, v_loc_no, r.tracking_code, r.customer_name, r.customer_phone, r.customer_tax_number),
        jsonb_build_object('sale_number', r.sale_number, 'gst_number', v_gst_no, 'terminal_number', v_term_no, 'local_number', v_loc_no)
      );
    end if;

  elsif v_ev.entity_type = 'purchase' then
    select p.*, o.location_id as loc into r from public.purchases p
    left join public.document_origins o on o.tenant_id = p.tenant_id and o.entity_type = 'purchase' and o.entity_id = p.id
    where p.id = v_ev.entity_id and p.tenant_id = v_ev.tenant_id;
    if found then
      select max(document_number) into v_gst_no from public.gst_document_snapshots_v520 where tenant_id = r.tenant_id and source_type = 'purchase' and source_id = r.id;
      select max(local_number) into v_loc_no from public.location_document_numbers where tenant_id = r.tenant_id and entity_type = 'purchase' and entity_id = r.id;

      perform private.search_upsert_doc_v860(
        r.tenant_id, 'purchase', r.id,
        coalesce(v_gst_no, r.tracking_code, r.purchase_number),
        coalesce(v_gst_no, r.purchase_number),
        concat_ws(' • ', nullif(r.purchase_number, coalesce(v_gst_no, r.purchase_number)), r.supplier_name, '₹' || round(r.grand_total,2)::text, r.status),
        'purchases', r.loc, array['purchases.view','purchases.manage','purchases.create'], r.purchase_date,
        concat_ws(' ', r.purchase_number, v_gst_no, v_loc_no, r.supplier_invoice_number, r.tracking_code, r.supplier_name)
      );
    end if;

  elsif v_ev.entity_type = 'purchase_order' then
    select po.*, s.name as supplier_name into r from public.purchase_orders_v480 po
    left join public.suppliers s on s.id = po.supplier_id
    where po.id = v_ev.entity_id and po.tenant_id = v_ev.tenant_id;
    if found then
      perform private.search_upsert_doc_v860(r.tenant_id, 'purchase_order', r.id, r.order_number, r.order_number, concat_ws(' • ', r.supplier_name, r.status, '₹' || round(r.grand_total,2)::text), 'purchases', r.location_id, array['purchases.view','purchases.manage'], r.order_date, coalesce(r.supplier_name,'') || ' ' || coalesce(r.notes,''));
    end if;

  elsif v_ev.entity_type = 'goods_receipt' then
    select g.*, s.name as supplier_name into r from public.goods_receipts_v484 g
    left join public.suppliers s on s.id = g.supplier_id
    where g.id = v_ev.entity_id and g.tenant_id = v_ev.tenant_id;
    if found then
      perform private.search_upsert_doc_v860(r.tenant_id, 'goods_receipt', r.id, r.grn_number, r.grn_number, concat_ws(' • ', r.supplier_name, r.status, r.supplier_delivery_note), 'purchases', r.location_id, array['purchases.view','purchases.manage','inventory.view'], r.receipt_date, coalesce(r.supplier_delivery_note,'') || ' ' || coalesce(r.notes,''));
    end if;

  elsif v_ev.entity_type = 'purchase_invoice' then
    select pi.*, s.name as supplier_name into r from public.purchase_invoices_v484 pi
    left join public.suppliers s on s.id = pi.supplier_id
    where pi.id = v_ev.entity_id and pi.tenant_id = v_ev.tenant_id;
    if found then
      perform private.search_upsert_doc_v860(r.tenant_id, 'purchase_invoice', r.id, r.invoice_number, r.invoice_number, concat_ws(' • ', r.supplier_name, '₹' || round(r.grand_total,2)::text, r.status), 'purchases', r.location_id, array['purchases.view','purchases.manage'], r.invoice_date, coalesce(r.supplier_invoice_number,'') || ' ' || coalesce(r.notes,''));
    end if;

  elsif v_ev.entity_type = 'journal' then
    select * into r from public.journal_entries where id = v_ev.entity_id and tenant_id = v_ev.tenant_id;
    if found then
      perform private.search_upsert_doc_v860(r.tenant_id, 'journal', r.id, r.entry_number, r.entry_number, concat_ws(' • ', r.source_type, r.source_reference, r.description), 'accounting', r.location_id, array['accounting.view','accounting.manage'], r.entry_date, coalesce(r.source_reference,''));
    end if;

  elsif v_ev.entity_type = 'material_load' then
    select * into r from public.aggregate_loads_v617 where id = v_ev.entity_id and tenant_id = v_ev.tenant_id;
    if found then
      perform private.search_upsert_doc_v860(r.tenant_id, 'material_load', r.id, r.load_number, r.load_number, concat_ws(' • ', r.direction, r.product_name_snapshot, r.vehicle_registration_snapshot, r.status), 'aggregate_yard', r.location_id, array['material_yard.view','material_yard.manage'], r.load_date, coalesce(r.driver_name_snapshot,'') || ' ' || coalesce(r.destination_name,''));
    end if;

  elsif v_ev.entity_type = 'staff' then
    select * into r from public.staff_members_v630 where id = v_ev.entity_id and tenant_id = v_ev.tenant_id;
    if found then
      perform private.search_upsert_doc_v860(r.tenant_id, 'staff', r.id, r.staff_code, r.name, concat_ws(' • ', r.staff_code, r.job_role, r.department), 'attendance', r.location_id, array['attendance.view','attendance.view_all','attendance.manage','staff.view'], null, coalesce(r.phone,''));
    end if;

  elsif v_ev.entity_type = 'stock_transfer' then
    select t.*, fl.location_code as fc, tl.location_code as tc into r
    from public.stock_transfers t join public.business_locations fl on fl.id=t.from_location_id join public.business_locations tl on tl.id=t.to_location_id
    where t.id = v_ev.entity_id and t.tenant_id = v_ev.tenant_id;
    if found then
      perform private.search_upsert_doc_v860(r.tenant_id, 'stock_transfer', r.id, r.transfer_number, r.transfer_number, r.fc || ' → ' || r.tc || ' • ' || r.status, 'stock_transfers', r.from_location_id, array['inventory.view','inventory.manage','stock_transfers.view'], r.created_at::date, coalesce(r.notes,''));
    end if;

  elsif v_ev.entity_type = 'task' then
    select * into r from public.business_tasks where id = v_ev.entity_id and tenant_id = v_ev.tenant_id;
    if found then
      perform private.search_upsert_doc_v860(r.tenant_id, 'task', r.id, r.id::text, r.title, concat_ws(' • ', r.status, r.priority, r.description), 'tasks', r.location_id, array['tasks.view','tasks.manage'], r.created_at::date, coalesce(r.description,''));
    end if;

  elsif v_ev.entity_type = 'warehouse_node' and to_regclass('public.warehouse_nodes') is not null then
    execute 'select id, tenant_id, location_id, code, name, node_type, barcode, status from public.warehouse_nodes where id = $1 and tenant_id = $2'
      into r using v_ev.entity_id, v_ev.tenant_id;
    if r.id is not null then
      perform private.search_upsert_doc_v860(r.tenant_id, 'warehouse_node', r.id, coalesce(r.barcode, r.code), r.code || ' · ' || r.name, concat_ws(' • ', r.node_type, r.barcode, r.status), 'visual_inventory', r.location_id, array['inventory.view','inventory.manage'], null, concat_ws(' ', r.code, r.name, r.node_type, r.barcode));
    end if;
  end if;
end;
$$;

-- 2. Enriched Search Index Rebuild (GST/POS numbers + PO/GRN/PI + Screens + Reports + Dynamic Bins)
create or replace function public.search_rebuild_index_v860(p_tenant_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_cnt integer := 0;
  v_rep record;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if auth.uid() is not null and not (
    private.erp_user_is_owner(p_tenant_id)
    or private.erp_has_permission(p_tenant_id, 'settings.manage')
    or private.erp_has_permission(p_tenant_id, 'audit.manage')
  ) then
    raise exception 'Permission required to rebuild search index' using errcode = '42501';
  end if;

  -- Products & Variants
  insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, search_text, updated_at)
  select p.tenant_id, 'product', pv.id, coalesce(p.tracking_code, pv.sku),
    p.name || case when coalesce(pv.name,'') <> '' and pv.name <> p.name then ' · ' || pv.name else '' end,
    concat_ws(' • ', 'SKU ' || pv.sku, nullif(pv.part_number,''), nullif(pv.barcode,'')),
    'inventory', null::uuid, array['inventory.view','inventory.manage','sales.view'],
    lower(concat_ws(' ', p.name, pv.name, pv.sku, pv.barcode, pv.part_number, p.tracking_code, p.description)), now()
  from public.product_variants pv join public.products p on p.id = pv.product_id
  where pv.tenant_id = p_tenant_id
  on conflict (tenant_id, entity_type, entity_id) do update set
    entity_ref = excluded.entity_ref, title = excluded.title, subtitle = excluded.subtitle, search_text = excluded.search_text, updated_at = now();

  -- Customers
  insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, doc_date, search_text, updated_at)
  select c.tenant_id, 'customer', c.id, coalesce(c.tracking_code, c.phone, ''), c.name,
    concat_ws(' • ', c.phone, c.email, c.tax_number, c.city),
    'customers', null::uuid, array['customers.view','customers.manage','sales.view'], c.created_at::date,
    lower(concat_ws(' ', c.name, c.phone, c.email, c.tax_number, c.tracking_code, c.city)), now()
  from public.customers c where c.tenant_id = p_tenant_id
  on conflict (tenant_id, entity_type, entity_id) do update set
    entity_ref = excluded.entity_ref, title = excluded.title, subtitle = excluded.subtitle, search_text = excluded.search_text, updated_at = now();

  -- Suppliers
  insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, doc_date, search_text, updated_at)
  select s.tenant_id, 'supplier', s.id, coalesce(s.tracking_code, s.phone, ''), s.name,
    concat_ws(' • ', s.phone, s.email, s.tax_number, s.city),
    'suppliers', null::uuid, array['suppliers.view','suppliers.manage','purchases.view'], s.created_at::date,
    lower(concat_ws(' ', s.name, s.phone, s.email, s.tax_number, s.tracking_code, s.city)), now()
  from public.suppliers s where s.tenant_id = p_tenant_id
  on conflict (tenant_id, entity_type, entity_id) do update set
    entity_ref = excluded.entity_ref, title = excluded.title, subtitle = excluded.subtitle, search_text = excluded.search_text, updated_at = now();

  -- Sales (including GST document_number, POS terminal_number & local_number)
  insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, doc_date, search_text, metadata, updated_at)
  select s.tenant_id, 'sale', s.id,
    coalesce(g.gst_no, dn.term_no, ln.loc_no, s.tracking_code, s.sale_number),
    coalesce(g.gst_no, dn.term_no, s.sale_number),
    concat_ws(' • ', nullif(s.sale_number, coalesce(g.gst_no, dn.term_no, s.sale_number)), s.customer_name, '₹' || round(s.grand_total,2)::text, s.status),
    'sales', o.location_id, array['sales.view','sales.manage','sales.create'], s.sale_date,
    lower(concat_ws(' ', s.sale_number, g.gst_no, dn.term_no, ln.loc_no, s.customer_name, s.customer_phone, s.customer_tax_number, s.tracking_code, s.status)),
    jsonb_build_object('sale_number', s.sale_number, 'gst_number', g.gst_no, 'terminal_number', dn.term_no, 'local_number', ln.loc_no),
    now()
  from public.sales s
  left join public.document_origins o on o.tenant_id = s.tenant_id and o.entity_type = 'sale' and o.entity_id = s.id
  left join lateral (
    select max(gs.document_number) as gst_no from public.gst_document_snapshots_v520 gs
    where gs.tenant_id = s.tenant_id and gs.source_type = 'sale' and gs.source_id = s.id
  ) g on true
  left join lateral (
    select max(d.terminal_number) as term_no from public.device_document_numbers d
    where d.tenant_id = s.tenant_id and d.entity_type = 'sale' and d.entity_id = s.id
  ) dn on true
  left join lateral (
    select max(l.local_number) as loc_no from public.location_document_numbers l
    where l.tenant_id = s.tenant_id and l.entity_type = 'sale' and l.entity_id = s.id
  ) ln on true
  where s.tenant_id = p_tenant_id
  on conflict (tenant_id, entity_type, entity_id) do update set
    entity_ref = excluded.entity_ref, title = excluded.title, subtitle = excluded.subtitle,
    location_id = excluded.location_id, search_text = excluded.search_text, metadata = excluded.metadata, updated_at = now();

  -- Purchases
  insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, doc_date, search_text, updated_at)
  select p.tenant_id, 'purchase', p.id, coalesce(g.gst_no, p.tracking_code, p.purchase_number), coalesce(g.gst_no, p.purchase_number),
    concat_ws(' • ', nullif(p.purchase_number, coalesce(g.gst_no, p.purchase_number)), p.supplier_name, '₹' || round(p.grand_total,2)::text, p.status),
    'purchases', o.location_id, array['purchases.view','purchases.manage','purchases.create'], p.purchase_date,
    lower(concat_ws(' ', p.purchase_number, g.gst_no, p.supplier_name, p.supplier_invoice_number, p.tracking_code, p.status)), now()
  from public.purchases p
  left join public.document_origins o on o.tenant_id = p.tenant_id and o.entity_type = 'purchase' and o.entity_id = p.id
  left join lateral (
    select max(gs.document_number) as gst_no from public.gst_document_snapshots_v520 gs
    where gs.tenant_id = p.tenant_id and gs.source_type = 'purchase' and gs.source_id = p.id
  ) g on true
  where p.tenant_id = p_tenant_id
  on conflict (tenant_id, entity_type, entity_id) do update set
    entity_ref = excluded.entity_ref, title = excluded.title, subtitle = excluded.subtitle, location_id = excluded.location_id, search_text = excluded.search_text, updated_at = now();

  -- Purchase Orders, GRNs & Purchase Invoices
  insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, doc_date, search_text, updated_at)
  select po.tenant_id, 'purchase_order', po.id, po.order_number, po.order_number,
    concat_ws(' • ', s.name, po.status, '₹' || round(po.grand_total,2)::text),
    'purchases', po.location_id, array['purchases.view','purchases.manage'], po.order_date,
    lower(concat_ws(' ', po.order_number, s.name, po.status, po.notes)), now()
  from public.purchase_orders_v480 po
  left join public.suppliers s on s.id = po.supplier_id
  where po.tenant_id = p_tenant_id
  on conflict (tenant_id, entity_type, entity_id) do update set
    title = excluded.title, subtitle = excluded.subtitle, search_text = excluded.search_text, updated_at = now();

  insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, doc_date, search_text, updated_at)
  select g.tenant_id, 'goods_receipt', g.id, g.grn_number, g.grn_number,
    concat_ws(' • ', s.name, g.status, g.supplier_delivery_note),
    'purchases', g.location_id, array['purchases.view','purchases.manage','inventory.view'], g.receipt_date,
    lower(concat_ws(' ', g.grn_number, s.name, g.supplier_delivery_note, g.status, g.notes)), now()
  from public.goods_receipts_v484 g
  left join public.suppliers s on s.id = g.supplier_id
  where g.tenant_id = p_tenant_id
  on conflict (tenant_id, entity_type, entity_id) do update set
    title = excluded.title, subtitle = excluded.subtitle, search_text = excluded.search_text, updated_at = now();

  insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, doc_date, search_text, updated_at)
  select pi.tenant_id, 'purchase_invoice', pi.id, pi.invoice_number, pi.invoice_number,
    concat_ws(' • ', s.name, '₹' || round(pi.grand_total,2)::text, pi.status),
    'purchases', pi.location_id, array['purchases.view','purchases.manage'], pi.invoice_date,
    lower(concat_ws(' ', pi.invoice_number, pi.supplier_invoice_number, s.name, pi.status, pi.notes)), now()
  from public.purchase_invoices_v484 pi
  left join public.suppliers s on s.id = pi.supplier_id
  where pi.tenant_id = p_tenant_id
  on conflict (tenant_id, entity_type, entity_id) do update set
    title = excluded.title, subtitle = excluded.subtitle, search_text = excluded.search_text, updated_at = now();

  -- Staff / Employees
  insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, search_text, updated_at)
  select sm.tenant_id, 'staff', sm.id, sm.staff_code, sm.name,
    concat_ws(' • ', sm.staff_code, sm.job_role, sm.department),
    'attendance', sm.location_id, array['attendance.view','attendance.view_all','attendance.manage','staff.view'],
    lower(concat_ws(' ', sm.name, sm.staff_code, sm.job_role, sm.department, sm.phone)), now()
  from public.staff_members_v630 sm where sm.tenant_id = p_tenant_id
  on conflict (tenant_id, entity_type, entity_id) do update set
    title = excluded.title, subtitle = excluded.subtitle, location_id = excluded.location_id, search_text = excluded.search_text, updated_at = now();

  -- Accounting Accounts
  insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, search_text, updated_at)
  select a.tenant_id, 'account', a.id, a.code, a.code || ' · ' || a.name, a.account_type,
    'accounting', null::uuid, array['accounting.view','accounting.manage'],
    lower(concat_ws(' ', a.code, a.name, a.account_type)), now()
  from public.accounting_accounts a where a.tenant_id = p_tenant_id and a.active = true
  on conflict (tenant_id, entity_type, entity_id) do update set
    title = excluded.title, subtitle = excluded.subtitle, search_text = excluded.search_text, updated_at = now();

  -- Material Yard Loads
  insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, doc_date, search_text, updated_at)
  select m.tenant_id, 'material_load', m.id, m.load_number, m.load_number,
    concat_ws(' • ', m.direction, m.product_name_snapshot, m.vehicle_registration_snapshot, m.status),
    'aggregate_yard', m.location_id, array['material_yard.view','material_yard.manage'], m.load_date,
    lower(concat_ws(' ', m.load_number, m.product_name_snapshot, m.vehicle_registration_snapshot, m.driver_name_snapshot, m.source_name, m.destination_name)), now()
  from public.aggregate_loads_v617 m where m.tenant_id = p_tenant_id
  on conflict (tenant_id, entity_type, entity_id) do update set
    title = excluded.title, subtitle = excluded.subtitle, location_id = excluded.location_id, search_text = excluded.search_text, updated_at = now();

  -- Stock Transfers & Tasks
  insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, doc_date, search_text, updated_at)
  select t.tenant_id, 'stock_transfer', t.id, t.transfer_number, t.transfer_number,
    fl.location_code || ' → ' || tl.location_code || ' • ' || t.status,
    'stock_transfers', t.from_location_id, array['inventory.view','inventory.manage','stock_transfers.view'], t.created_at::date,
    lower(concat_ws(' ', t.transfer_number, fl.location_code, tl.location_code, t.status, t.notes)), now()
  from public.stock_transfers t
  join public.business_locations fl on fl.id = t.from_location_id
  join public.business_locations tl on tl.id = t.to_location_id
  where t.tenant_id = p_tenant_id
  on conflict (tenant_id, entity_type, entity_id) do update set
    title = excluded.title, subtitle = excluded.subtitle, search_text = excluded.search_text, updated_at = now();

  insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, doc_date, search_text, updated_at)
  select t.tenant_id, 'task', t.id, t.id::text, t.title,
    concat_ws(' • ', t.status, t.priority, t.description),
    'tasks', t.location_id, array['tasks.view','tasks.manage'], t.created_at::date,
    lower(concat_ws(' ', t.title, t.description, t.status)), now()
  from public.business_tasks t where t.tenant_id = p_tenant_id
  on conflict (tenant_id, entity_type, entity_id) do update set
    title = excluded.title, subtitle = excluded.subtitle, search_text = excluded.search_text, updated_at = now();

  -- App Navigation Screens (app_menu_nodes_v45)
  insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, search_text, metadata, updated_at)
  select m.tenant_id, 'screen', m.id, coalesce(m.module_key, m.node_key), m.label,
    'Open Screen • ' || coalesce(m.module_key, m.node_key),
    coalesce(m.module_key, m.node_key), null::uuid, array[]::text[],
    lower(concat_ws(' ', m.label, m.module_key, m.node_key, 'screen navigate open')),
    jsonb_build_object('module_key', m.module_key, 'node_key', m.node_key),
    now()
  from public.app_menu_nodes_v45 m
  where m.tenant_id = p_tenant_id and m.app_key = 'client' and m.enabled = true and m.module_key is not null
  on conflict (tenant_id, entity_type, entity_id) do update set
    entity_ref = excluded.entity_ref, title = excluded.title, subtitle = excluded.subtitle, search_text = excluded.search_text, metadata = excluded.metadata, updated_at = now();

  -- Core Reports & Four Pillars Entry Points
  for v_rep in
    select * from (values
      ('pnl', 'Profit & Loss Statement', 'Financial performance, gross profit & net operating profit', 'reports', array['reports.view','accounting.view']),
      ('balance_sheet', 'Balance Sheet', 'Assets, liabilities & equity position', 'reports', array['reports.view','accounting.view']),
      ('trial_balance', 'Trial Balance', 'General ledger debit/credit balances', 'accounting', array['accounting.view']),
      ('gst_compliance', 'GST Compliance & GSTR-1/3B', 'Tax returns, GSTR-1, GSTR-3B & HSN summary', 'gst_compliance', array['reports.view','gst.view']),
      ('stock_valuation', 'Inventory & Valuation Report', 'Branch stock quantities & valuation', 'inventory_reports', array['inventory.view','reports.view']),
      ('intelligence_centre', 'THQ Business Brain & Intelligence Centre', 'Financial, sales, risk radar, planner, DNA & What-If simulator', 'operations_intelligence', array['reports.view']),
      ('visual_inventory', 'THQ Visual Inventory & Warehouse Map', '2D warehouse floorplan, heatmaps, bins & material yard stockpiles', 'visual_inventory', array['inventory.view'])
    ) as t(rkey, rtitle, rsub, rmod, rperms)
  loop
    insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, search_text, metadata, updated_at)
    values (
      p_tenant_id, 'report',
      (substr(md5(p_tenant_id::text || ':report:' || v_rep.rkey), 1, 8) || '-' || substr(md5(p_tenant_id::text || ':report:' || v_rep.rkey), 9, 4) || '-' || substr(md5(p_tenant_id::text || ':report:' || v_rep.rkey), 13, 4) || '-' || substr(md5(p_tenant_id::text || ':report:' || v_rep.rkey), 17, 4) || '-' || substr(md5(p_tenant_id::text || ':report:' || v_rep.rkey), 21, 12))::uuid,
      v_rep.rkey, v_rep.rtitle, v_rep.rsub, v_rep.rmod, null::uuid, v_rep.rperms,
      lower(concat_ws(' ', v_rep.rkey, v_rep.rtitle, v_rep.rsub, v_rep.rmod)),
      jsonb_build_object('report_key', v_rep.rkey, 'module_key', v_rep.rmod),
      now()
    )
    on conflict (tenant_id, entity_type, entity_id) do update set
      title = excluded.title, subtitle = excluded.subtitle, search_text = excluded.search_text, metadata = excluded.metadata, updated_at = now();
  end loop;

  -- Dynamic Warehouse Nodes (when Release 4 table exists)
  if to_regclass('public.warehouse_nodes') is not null then
    execute $q$
      insert into public.thq_search_documents (tenant_id, entity_type, entity_id, entity_ref, title, subtitle, module_key, location_id, required_permissions, search_text, metadata, updated_at)
      select n.tenant_id, 'warehouse_node', n.id, coalesce(n.barcode, n.code),
        n.code || ' · ' || n.name,
        concat_ws(' • ', n.node_type, n.barcode, n.status),
        'visual_inventory', n.location_id, array['inventory.view','inventory.manage'],
        lower(concat_ws(' ', n.code, n.name, n.node_type, n.barcode, n.status)),
        jsonb_build_object('node_type', n.node_type, 'barcode', n.barcode),
        now()
      from public.warehouse_nodes n where n.tenant_id = $1
      on conflict (tenant_id, entity_type, entity_id) do update set
        entity_ref = excluded.entity_ref, title = excluded.title, subtitle = excluded.subtitle, search_text = excluded.search_text, updated_at = now()
    $q$ using p_tenant_id;
  end if;

  select count(*) into v_cnt from public.thq_search_documents where tenant_id = p_tenant_id;

  insert into public.thq_read_model_freshness (tenant_id, model_key, freshness_status, last_refreshed_at, pending_events, failed_events, updated_at)
  values (p_tenant_id, 'search_index', 'fresh', now(), 0, 0, now())
  on conflict (tenant_id, model_key) do update set
    freshness_status = 'fresh', last_refreshed_at = now(), pending_events = 0, failed_events = 0, version = thq_read_model_freshness.version + 1, updated_at = now();

  return jsonb_build_object('success', true, 'indexed_documents', v_cnt, 'rebuilt_at', now());
end;
$$;

-- 3. Deterministic Permission-Scoped Ask Assistant
create or replace function public.thq_ask_assistant_v860(
  p_tenant_id uuid,
  p_question text,
  p_location_id uuid default null,
  p_context_module text default null,
  p_history jsonb default '[]'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_q text := trim(coalesce(p_question, ''));
  v_ql text := lower(v_q);
  v_intent text := 'general_lookup';
  v_answer text := '';
  v_citations jsonb := '[]'::jsonb;
  v_followups jsonb := '[]'::jsonb;
  v_commands jsonb := '[]'::jsonb;
  v_masked text[] := array[]::text[];
  v_can_cost boolean := false;
  v_can_sales boolean := false;
  v_can_purch boolean := false;
  v_can_inv boolean := false;
  v_can_acc boolean := false;
  v_summary jsonb;
  v_search jsonb;
  v_cash numeric := 0;
  v_ar numeric := 0;
  v_ap numeric := 0;
  v_sales_today numeric := 0;
  v_sales_count_today bigint := 0;
  v_row record;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');
  end if;

  if v_q = '' then
    return jsonb_build_object(
      'success', true,
      'intent', 'help',
      'answer', 'Ask about today''s sales, cash balance, overdue customer receivables, low/out-of-stock items, supplier payables, or look up any invoice/customer/SKU.',
      'citations', '[]'::jsonb,
      'follow_up_suggestions', jsonb_build_array('What is our cash balance?', 'Show overdue receivables', 'Which items are out of stock?', 'What were sales last 30 days?'),
      'prepared_commands', '[]'::jsonb,
      'masked_fields', '[]'::jsonb
    );
  end if;

  v_can_cost := (auth.uid() is null) or private.erp_user_is_owner(p_tenant_id)
    or private.erp_has_permission(p_tenant_id, 'inventory.view_cost')
    or private.erp_has_permission(p_tenant_id, 'accounting.view')
    or private.erp_has_permission(p_tenant_id, 'reports.view');
  v_can_sales := (auth.uid() is null) or private.erp_user_is_owner(p_tenant_id)
    or private.erp_has_permission(p_tenant_id, 'sales.view')
    or private.erp_has_permission(p_tenant_id, 'customers.view')
    or private.erp_has_permission(p_tenant_id, 'reports.view');
  v_can_purch := (auth.uid() is null) or private.erp_user_is_owner(p_tenant_id)
    or private.erp_has_permission(p_tenant_id, 'purchases.view')
    or private.erp_has_permission(p_tenant_id, 'suppliers.view')
    or private.erp_has_permission(p_tenant_id, 'reports.view');
  v_can_inv := (auth.uid() is null) or private.erp_user_is_owner(p_tenant_id)
    or private.erp_has_permission(p_tenant_id, 'inventory.view')
    or private.erp_has_permission(p_tenant_id, 'inventory.manage');
  v_can_acc := (auth.uid() is null) or private.erp_user_is_owner(p_tenant_id)
    or private.erp_has_permission(p_tenant_id, 'accounting.view')
    or private.erp_has_permission(p_tenant_id, 'accounting.manage');

  v_summary := public.operations_intelligence_summary_v830(p_tenant_id, p_location_id, 30);

  if v_ql ~ '(cash|bank|balance|liquidity|overdrawn)' then
    v_intent := 'cash_position';
    if not v_can_acc then
      v_masked := array_append(v_masked, 'accounting_balances');
      v_answer := 'You do not have accounting permission to view Cash & Bank ledger balances for this scope.';
    else
      select coalesce(sum(jl.debit - jl.credit), 0) into v_cash
      from public.journal_lines jl
      join public.journal_entries je on je.id = jl.journal_entry_id
      join public.accounting_accounts aa on aa.id = jl.account_id
      where je.tenant_id = p_tenant_id and je.status = 'posted'
        and aa.code in ('1000', '1010', '1020')
        and (p_location_id is null or je.location_id = p_location_id);

      for v_row in
        select aa.id, aa.code, aa.name, round(coalesce(sum(jl.debit - jl.credit), 0), 2) as bal
        from public.accounting_accounts aa
        left join public.journal_lines jl on jl.account_id = aa.id
        left join public.journal_entries je on je.id = jl.journal_entry_id and je.tenant_id = p_tenant_id and je.status = 'posted'
          and (p_location_id is null or je.location_id = p_location_id)
        where aa.tenant_id = p_tenant_id and aa.code in ('1000', '1010', '1020')
        group by aa.id, aa.code, aa.name
        order by aa.code
      loop
        v_citations := v_citations || jsonb_build_object(
          'entity_type', 'account', 'entity_id', v_row.id, 'entity_ref', v_row.code,
          'title', v_row.code || ' · ' || v_row.name, 'subtitle', 'Balance ₹' || v_row.bal::text, 'module_key', 'accounting'
        );
      end loop;

      v_answer := format('Posted Cash & Bank balance is ₹%s across Cash/Bank accounts (%s).',
        round(v_cash, 2)::text,
        case when v_cash < 0 then 'warning: overdrawn' else 'positive liquidity' end);
      v_followups := jsonb_build_array('Show overdue customer receivables', 'Run what-if payment delay simulation', 'Open Financial Intelligence');
    end if;

  elsif v_ql ~ '(receivable|overdue customer|dues|unpaid customer|collection|owe us)' then
    v_intent := 'receivables';
    if not v_can_sales then
      v_masked := array_append(v_masked, 'receivables');
      v_answer := 'Customer & sales permission is required to inspect receivables.';
    else
      v_ar := coalesce((v_summary->>'total_receivable')::numeric, 0);
      for v_row in
        select c.id, c.name, c.tracking_code,
          round(greatest(0, coalesce(sum(s.grand_total),0) - coalesce((
            select sum(sp.amount) from public.sale_payments sp join public.sales s2 on s2.id = sp.sale_id
            where sp.tenant_id = p_tenant_id and s2.customer_id = c.id
          ), 0)), 2) as bal
        from public.customers c
        join public.sales s on s.customer_id = c.id and s.tenant_id = p_tenant_id and coalesce(s.status,'') not in ('void','cancelled')
        where c.tenant_id = p_tenant_id and coalesce(c.is_walk_in, false) = false
        group by c.id, c.name, c.tracking_code
        having greatest(0, coalesce(sum(s.grand_total),0) - coalesce((
          select sum(sp.amount) from public.sale_payments sp join public.sales s2 on s2.id = sp.sale_id
          where sp.tenant_id = p_tenant_id and s2.customer_id = c.id
        ), 0)) > 0
        order by bal desc limit 5
      loop
        v_citations := v_citations || jsonb_build_object(
          'entity_type', 'customer', 'entity_id', v_row.id, 'entity_ref', coalesce(v_row.tracking_code, v_row.name),
          'title', v_row.name, 'subtitle', 'Est. balance ₹' || v_row.bal::text, 'module_key', 'customers'
        );
      end loop;

      v_answer := format('Total receivables stand at ₹%s (overdue portion ₹%s). Top open accounts are cited below.',
        round(v_ar, 2)::text, round(coalesce((v_summary->>'overdue_receivables')::numeric, 0), 2)::text);
      v_followups := jsonb_build_array('Open Customer Risk Radar', 'Prepare payment reminder task');
      v_commands := jsonb_build_array(jsonb_build_object('label', 'Open Customer Radar', 'command_text', 'open operations_intelligence'));
    end if;

  elsif v_ql ~ '(payable|supplier due|vendor due|owe supplier|negotiation)' then
    v_intent := 'payables';
    if not v_can_purch then
      v_masked := array_append(v_masked, 'payables');
      v_answer := 'Purchasing or supplier view permission is required to view payables.';
    else
      v_ap := coalesce((v_summary->>'total_payable')::numeric, 0);
      for v_row in
        select sup.id, sup.name, sup.tracking_code, round(greatest(0, sum(sle.credit - sle.debit)), 2) as bal
        from public.suppliers sup
        join public.supplier_ledger_entries_v484 sle on sle.supplier_id = sup.id and sle.tenant_id = p_tenant_id
        where sup.tenant_id = p_tenant_id
        group by sup.id, sup.name, sup.tracking_code
        having sum(sle.credit - sle.debit) > 0
        order by bal desc limit 5
      loop
        v_citations := v_citations || jsonb_build_object(
          'entity_type', 'supplier', 'entity_id', v_row.id, 'entity_ref', coalesce(v_row.tracking_code, v_row.name),
          'title', v_row.name, 'subtitle', 'Payable ₹' || v_row.bal::text, 'module_key', 'suppliers'
        );
      end loop;

      v_answer := format('Total supplier payables are ₹%s (overdue ₹%s).',
        round(v_ap, 2)::text, round(coalesce((v_summary->>'overdue_payables')::numeric, 0), 2)::text);
      v_followups := jsonb_build_array('Show Supplier Negotiation insights', 'Check Purchase Planner recommendations');
    end if;

  elsif v_ql ~ '(stock|inventory|out of stock|low stock|reorder|dead stock|warehouse|bin)' then
    v_intent := 'inventory_health';
    if not v_can_inv then
      v_masked := array_append(v_masked, 'inventory');
      v_answer := 'Inventory permission is required to view stock metrics.';
    else
      for v_row in
        select pv.id, p.name || ' · ' || pv.name as title, pv.sku, coalesce(sum(lsb.quantity), 0) as qty, pv.reorder_level
        from public.product_variants pv
        join public.products p on p.id = pv.product_id
        left join public.location_stock_balances lsb on lsb.variant_id = pv.id and lsb.tenant_id = p_tenant_id
          and (p_location_id is null or lsb.location_id = p_location_id)
        where pv.tenant_id = p_tenant_id and coalesce(pv.status,'active') = 'active' and p.item_type <> 'service'
        group by pv.id, p.name, pv.name, pv.sku, pv.reorder_level
        having coalesce(sum(lsb.quantity), 0) <= greatest(coalesce(pv.reorder_level, 0), 0)
        order by qty asc limit 5
      loop
        v_citations := v_citations || jsonb_build_object(
          'entity_type', 'product', 'entity_id', v_row.id, 'entity_ref', v_row.sku,
          'title', v_row.title, 'subtitle', format('Qty: %s (Reorder at %s)', v_row.qty, v_row.reorder_level), 'module_key', 'inventory'
        );
      end loop;

      if not v_can_cost then
        v_masked := array_append(v_masked, 'inventory_value');
      end if;

      v_answer := format('Inventory health: %s out-of-stock SKUs, %s low-stock SKUs, %s dead-stock SKUs%s.',
        coalesce((v_summary->>'out_of_stock_count')::text, '0'),
        coalesce((v_summary->>'low_stock_count')::text, '0'),
        coalesce((v_summary->>'dead_stock_count')::text, '0'),
        case when v_can_cost then format(', stock value ₹%s', coalesce((v_summary->>'stock_value')::text, '0')) else ' (valuation hidden by role policy)' end);
      v_followups := jsonb_build_array('Open Visual Inventory map', 'Run Intelligent Purchase Planner');
      v_commands := jsonb_build_array(jsonb_build_object('label', 'Prepare Reorder Plan Task', 'command_text', 'create task Review out-of-stock SKUs and raise purchase request'));
    end if;

  elsif v_ql ~ '(sale|revenue|profit|margin|today|gst|invoice)' then
    v_intent := 'sales_summary';
    if not v_can_sales then
      v_masked := array_append(v_masked, 'sales_metrics');
      v_answer := 'Sales permission is required to view sales totals.';
    else
      select coalesce(sum(s.grand_total), 0), count(*)
      into v_sales_today, v_sales_count_today
      from public.sales s
      left join public.document_origins o on o.tenant_id = s.tenant_id and o.entity_type = 'sale' and o.entity_id = s.id
      where s.tenant_id = p_tenant_id and s.sale_date = current_date and coalesce(s.status,'') not in ('void','cancelled')
        and (p_location_id is null or o.location_id = p_location_id)
        and private.erp_document_scope_allowed(p_tenant_id, o.location_id, p_location_id, 'view');

      if not v_can_cost then
        v_masked := array_cat(v_masked, array['gross_profit','net_profit','cogs']);
      end if;

      v_answer := format('Today: %s invoice(s) totalling ₹%s. Last 30 days: %s order(s), net sales ₹%s, returns ₹%s%s.',
        v_sales_count_today, round(v_sales_today, 2),
        coalesce((v_summary->>'order_count')::text, '0'),
        coalesce((v_summary->>'net_sales')::text, '0'),
        coalesce((v_summary->>'sales_returns')::text, '0'),
        case when v_can_cost then format(', gross profit ₹%s (%s%% margin)', coalesce((v_summary->>'gross_profit')::text, '0'), coalesce((v_summary->>'gross_margin')::text, '0')) else '' end);

      for v_row in
        select s.id, s.sale_number, s.customer_name, s.grand_total
        from public.sales s
        left join public.document_origins o on o.tenant_id = s.tenant_id and o.entity_type = 'sale' and o.entity_id = s.id
        where s.tenant_id = p_tenant_id and coalesce(s.status,'') not in ('void','cancelled')
          and (p_location_id is null or o.location_id = p_location_id)
          and private.erp_document_scope_allowed(p_tenant_id, o.location_id, p_location_id, 'view')
        order by s.sale_date desc, s.created_at desc limit 4
      loop
        v_citations := v_citations || jsonb_build_object(
          'entity_type', 'sale', 'entity_id', v_row.id, 'entity_ref', v_row.sale_number,
          'title', v_row.sale_number, 'subtitle', v_row.customer_name || ' • ₹' || round(v_row.grand_total,2)::text, 'module_key', 'sales'
        );
      end loop;
      v_followups := jsonb_build_array('Show overdue receivables', 'Simulate +5% price increase', 'Compare expenses last 30 days');
    end if;

  elsif v_ql ~ '(alert|risk|finding|anomaly|critical|issue|action|brain|health)' then
    v_intent := 'risk_findings';
    for v_row in
      select i.id, i.title, i.severity, i.engine, i.impacted_amount, i.affected_entity_type
      from public.erp_intelligence_insights i
      where i.tenant_id = p_tenant_id and i.status in ('new','under_review','acknowledged')
        and (p_location_id is null or i.location_id is null or i.location_id = p_location_id)
      order by i.priority_score desc, i.created_at desc limit 5
    loop
      v_citations := v_citations || jsonb_build_object(
        'entity_type', 'insight', 'entity_id', v_row.id, 'entity_ref', v_row.engine,
        'title', v_row.title, 'subtitle', format('%s • %s%s', upper(v_row.severity), v_row.engine, case when v_can_cost and coalesce(v_row.impacted_amount,0)>0 then ' • ₹' || round(v_row.impacted_amount,2)::text else '' end),
        'module_key', 'operations_intelligence'
      );
    end loop;

    v_answer := format('Action Centre currently tracks %s unresolved insight(s) (%s critical). Top prioritized findings are cited below.',
      coalesce((v_summary->>'unresolved_insights')::text, '0'),
      coalesce((v_summary->>'critical_insights')::text, '0'));
    v_followups := jsonb_build_array('Run monitor rules now', 'Check Open Data Quality Detective issues');

  elsif v_ql ~ '(yard|aggregate|crusher|load|fleet|truck|vehicle)' then
    v_intent := 'material_yard';
    declare v_my jsonb;
    begin
      v_my := public.material_yard_intelligence_v860(p_tenant_id, p_location_id, 30);
      v_answer := format('Material Yard (30d): %s loads (%s inbound, %s outbound) totalling %s quantity across %s active vehicle(s). Note: CFT loads represent volumetric estimates.',
        coalesce((v_my->'summary'->>'total_loads')::text, '0'),
        coalesce((v_my->'summary'->>'inbound_loads')::text, '0'),
        coalesce((v_my->'summary'->>'outbound_loads')::text, '0'),
        coalesce((v_my->'summary'->>'total_quantity')::text, '0'),
        coalesce((v_my->'summary'->>'active_vehicles')::text, '0'));
      v_followups := jsonb_build_array('Open Visual Inventory Stockpiles', 'Open Material Yard module');
    end;

  else
    v_intent := 'entity_search';
    v_search := public.thq_universal_search_v860(p_tenant_id, v_q, p_location_id, null, null, null, 6);
    v_citations := coalesce(v_search->'results', '[]'::jsonb);
    if jsonb_array_length(v_citations) > 0 then
      v_answer := format('Found %s authorized matching record(s) for "%s". Click any citation below to inspect its record or Business DNA.',
        jsonb_array_length(v_citations), v_q);
    else
      v_answer := format('No direct records matched "%s" within your active branch/role scope. Try asking about sales, cash balance, stock, payables, receivables, or a specific invoice/SKU code.', v_q);
    end if;
    v_followups := jsonb_build_array('What is our cash balance?', 'Which items are out of stock?', 'Show unresolved intelligence findings');
  end if;

  if auth.uid() is not null then
    insert into public.thq_search_history (tenant_id, user_id, query_text, mode, result_count)
    values (p_tenant_id, auth.uid(), v_q, 'ask', jsonb_array_length(v_citations));
  end if;

  return jsonb_build_object(
    'success', true,
    'intent', v_intent,
    'question', v_q,
    'context_module', p_context_module,
    'answer', v_answer,
    'citations', v_citations,
    'follow_up_suggestions', v_followups,
    'prepared_commands', v_commands,
    'masked_fields', to_jsonb(v_masked),
    'answered_at', now()
  );
end;
$$;

-- 4. Safe Command Preparation Engine (Never Bypasses Accounting or Approvals)
create or replace function public.thq_command_prepare_v860(
  p_tenant_id uuid,
  p_command_text text,
  p_location_id uuid default null,
  p_context jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_raw text := trim(coalesce(p_command_text, ''));
  v_ql text := lower(v_raw);
  v_cmd_kind text := 'unknown';
  v_preview text := '';
  v_module_key text := null;
  v_action_type text := null;
  v_payload jsonb := '{}'::jsonb;
  v_sim jsonb := null;
  v_search jsonb;
  v_requires_confirm boolean := false;
  v_req_perm text := null;
  v_allowed boolean := true;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');
  end if;

  if v_raw = '' then
    return jsonb_build_object('success', false, 'error', 'Command text cannot be empty.');
  end if;

  -- A. Navigation command: open / go to <module>
  if v_ql ~ '^(open|go to|navigate|show)\s+' then
    v_cmd_kind := 'navigate';
    v_module_key := case
      when v_ql ~ 'visual|map|warehouse|bin|stockpile' then 'visual_inventory'
      when v_ql ~ 'brain|intelligence|radar|what.?if|dna|action' then 'operations_intelligence'
      when v_ql ~ 'sale|invoice|pos' then 'sales'
      when v_ql ~ 'purchase|po|grn|vendor' then 'purchases'
      when v_ql ~ 'inventory|stock|product' then 'inventory'
      when v_ql ~ 'customer|crm' then 'customers'
      when v_ql ~ 'supplier' then 'suppliers'
      when v_ql ~ 'attendance|staff|payroll' then 'attendance'
      when v_ql ~ 'account|journal|ledger' then 'accounting'
      when v_ql ~ 'yard|aggregate|fleet' then 'aggregate_yard'
      when v_ql ~ 'report' then 'reports'
      when v_ql ~ 'setting' then 'settings'
      else 'dashboard'
    end;
    v_preview := format('Navigate to module "%s".', v_module_key);

  -- B. Create Task command (prepares workflow confirmation; no silent mutation)
  elsif v_ql ~ '^(create task|task|remind|follow up)\s*' then
    v_cmd_kind := 'prepare_action';
    v_action_type := 'create_task';
    v_requires_confirm := true;
    v_req_perm := 'reports.view';
    v_payload := jsonb_build_object(
      'title', regexp_replace(v_raw, '^(create task|task|remind me to|remind|follow up)\s*:?\s*', '', 'i'),
      'description', format('Prepared from Universal Command (context: %s)', coalesce(p_context->>'module_key', 'global')),
      'priority', case when v_ql ~ 'urgent|critical' then 'urgent' else 'high' end,
      'location_id', p_location_id
    );
    v_preview := format('Prepare operational task: "%s"', v_payload->>'title');

  -- C. Reorder / Purchase Request command
  elsif v_ql ~ '(reorder|purchase request|buy stock|restock)' then
    v_cmd_kind := 'prepare_action';
    v_action_type := 'create_purchase_request';
    v_requires_confirm := true;
    v_req_perm := 'purchases.manage';
    v_allowed := (auth.uid() is null) or private.erp_user_is_owner(p_tenant_id) or private.erp_has_permission(p_tenant_id, 'purchases.manage');
    v_search := public.thq_universal_search_v860(
      p_tenant_id,
      regexp_replace(v_ql, '(reorder|purchase request|buy stock|restock|create|for)', '', 'g'),
      p_location_id, array['product'], null, null, 1
    );
    v_payload := jsonb_build_object(
      'title', 'Reorder: ' || v_raw,
      'variant_id', v_search->'results'->0->>'entity_id',
      'quantity', 10,
      'location_id', p_location_id
    );
    v_preview := format('Prepare draft Purchase Request (requires %s approval): %s', v_req_perm, v_raw);

  -- D. Read-only What-If Simulation command
  elsif v_ql ~ '^simulate\s+' then
    v_cmd_kind := 'run_simulation';
    v_sim := public.simulate_business_scenario_v830(
      p_tenant_id,
      case
        when v_ql ~ 'discount' then 'discount'
        when v_ql ~ 'price' then 'pricing'
        when v_ql ~ 'staff|hire' then 'staffing'
        when v_ql ~ 'vehicle|truck' then 'vehicle_addition'
        when v_ql ~ 'fuel|diesel' then 'fuel_price'
        when v_ql ~ 'credit|delay|terms' then 'credit_policy'
        else 'bulk_purchasing'
      end,
      coalesce(p_context->'params', jsonb_build_object('price_change_pct', 5.0)),
      p_location_id
    );
    v_preview := 'Executed read-only What-If simulation against real baselines.';

  -- E. Diagnostic / Monitor / DNA Detective Scan commands
  elsif v_ql ~ '(run monitor|scan insights|audit data|data detective)' then
    v_cmd_kind := 'run_scan';
    v_module_key := case when v_ql ~ 'detective|data' then 'dna_detective' else 'monitor_rules' end;
    v_preview := 'Ready to run read-model scan / proactive threshold monitor.';

  else
    v_cmd_kind := 'search_fallback';
    v_preview := format('No direct mutation command matched; treat "%s" as Universal Search or Ask.', v_raw);
  end if;

  if auth.uid() is not null then
    insert into public.thq_search_history (tenant_id, user_id, query_text, mode, result_count)
    values (p_tenant_id, auth.uid(), v_raw, 'command', 1);
  end if;

  return jsonb_build_object(
    'success', true,
    'command_text', v_raw,
    'command_kind', v_cmd_kind,
    'preview', v_preview,
    'requires_confirmation', v_requires_confirm,
    'required_permission', v_req_perm,
    'permission_allowed', v_allowed,
    'module_key', v_module_key,
    'action_type', v_action_type,
    'action_payload', v_payload,
    'simulation', v_sim,
    'prepared_at', now()
  );
end;
$$;

-- 5. History & Saved Queries RPCs
create or replace function public.thq_search_history_list_v860(
  p_tenant_id uuid,
  p_mode text default null,
  p_limit integer default 20
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_items jsonb := '[]'::jsonb;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(to_jsonb(h) order by h.created_at desc), '[]'::jsonb)
  into v_items
  from (
    select id, query_text, mode, result_count, created_at
    from public.thq_search_history
    where tenant_id = p_tenant_id
      and user_id = auth.uid()
      and (nullif(p_mode, '') is null or mode = p_mode)
    order by created_at desc
    limit greatest(1, least(coalesce(p_limit, 20), 50))
  ) h;

  return jsonb_build_object('success', true, 'history', v_items);
end;
$$;

create or replace function public.thq_search_saved_save_v860(
  p_tenant_id uuid,
  p_label text,
  p_query_text text,
  p_mode text default 'search',
  p_filters jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_row public.thq_search_saved_queries%rowtype;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;

  insert into public.thq_search_saved_queries (tenant_id, user_id, label, query_text, mode, filters)
  values (p_tenant_id, coalesce(auth.uid(), p_tenant_id), trim(p_label), trim(p_query_text), coalesce(nullif(p_mode,''), 'search'), coalesce(p_filters, '{}'::jsonb))
  returning * into v_row;

  return jsonb_build_object('success', true, 'saved_query', to_jsonb(v_row));
end;
$$;

create or replace function public.thq_search_saved_list_v860(p_tenant_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_items jsonb := '[]'::jsonb;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(to_jsonb(q) order by q.created_at desc), '[]'::jsonb)
  into v_items
  from public.thq_search_saved_queries q
  where q.tenant_id = p_tenant_id and q.user_id = auth.uid();

  return jsonb_build_object('success', true, 'saved_queries', v_items);
end;
$$;

create or replace function public.thq_search_saved_delete_v860(p_tenant_id uuid, p_saved_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;

  delete from public.thq_search_saved_queries
  where id = p_saved_id and tenant_id = p_tenant_id and user_id = auth.uid();

  return jsonb_build_object('success', true);
end;
$$;

grant execute on function public.thq_ask_assistant_v860(uuid, text, uuid, text, jsonb) to authenticated, service_role;
grant execute on function public.thq_command_prepare_v860(uuid, text, uuid, jsonb) to authenticated, service_role;
grant execute on function public.thq_search_history_list_v860(uuid, text, integer) to authenticated, service_role;
grant execute on function public.thq_search_saved_save_v860(uuid, text, text, text, jsonb) to authenticated, service_role;
grant execute on function public.thq_search_saved_list_v860(uuid) to authenticated, service_role;
grant execute on function public.thq_search_saved_delete_v860(uuid, uuid) to authenticated, service_role;

insert into public.thq_schema_releases (migration_no, schema_version, release_name, notes)
values (
  742,
  'v8.8.0',
  'four_pillars_universal_search_ask_command',
  'Release 3 (Pillar 02): Enriched search index (GST/POS/local numbers, PO/GRN/PI, screens, reports, dynamic warehouse nodes), deterministic Ask assistant with verified citations & permission masking, safe Command prepare workflow, and history/saved queries.'
)
on conflict (migration_no) do update set
  schema_version = excluded.schema_version,
  release_name = excluded.release_name,
  applied_at = now(),
  notes = excluded.notes;

commit;
