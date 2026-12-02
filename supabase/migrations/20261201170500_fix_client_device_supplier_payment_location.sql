-- ============================================================================
-- Migration: 20261201170500_fix_client_device_supplier_payment_location.sql
-- Purpose: Align supplier_payment_party_v626 and supplier_payment_create_v490
--          device/location validation with erp_validate_transaction_origin and
--          customer_receive_payment_v471: POS devices stay pinned to their
--          assigned store location, while multi-branch Client devices can
--          record supplier payments in any authorized tenant location.
-- Schema release: #730 (v8.5.3)
-- ============================================================================

begin;

create or replace function public.supplier_payment_create_v490(
  p_tenant_id uuid,
  p_location_id uuid,
  p_supplier_id uuid,
  p_payment_date date,
  p_amount numeric,
  p_payment_method text,
  p_allocations jsonb default '[]'::jsonb,
  p_reference_number text default null::text,
  p_notes text default null::text,
  p_device_id uuid default null::uuid
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $function$
declare
  v jsonb;
  v_payment uuid;
  v_no text;
  v_shift uuid;
  v_app text;
  v_device_location uuid;
begin
  if p_device_id is not null then
    select d.app_type, d.location_id
      into v_app, v_device_location
    from public.business_devices d
    where d.id = p_device_id
      and d.tenant_id = p_tenant_id
      and d.status = 'active';
    if v_app is null then
      raise exception 'Invalid device for supplier payment location';
    end if;
    if v_app = 'pos' and v_device_location is distinct from p_location_id then
      raise exception 'Invalid device for supplier payment location';
    end if;
    if v_app not in ('client', 'pos') then
      raise exception 'Unsupported payment system type';
    end if;
    if not private.erp_user_app_allowed(p_tenant_id, v_app, auth.uid()) then
      raise exception 'Application access is disabled for this user';
    end if;
  end if;

  v := public.supplier_payment_create_v484(
    p_tenant_id,
    p_location_id,
    p_supplier_id,
    p_payment_date,
    p_amount,
    p_payment_method,
    p_allocations,
    p_reference_number,
    p_notes
  );
  v_payment := nullif(v->>'supplier_payment_id', '')::uuid;
  v_no := v->>'payment_number';
  if v_payment is not null and p_device_id is not null and lower(trim(coalesce(p_payment_method, ''))) = 'cash' then
    select id into v_shift
    from public.cashier_shifts
    where tenant_id = p_tenant_id
      and device_id = p_device_id
      and status = 'open'
    order by opened_at desc
    limit 1;
    if v_shift is not null and not exists (
      select 1
      from public.cash_drawer_movements
      where reference_type = 'supplier_payment_v490'
        and reference_id = v_payment
    ) then
      insert into public.cash_drawer_movements(
        tenant_id, shift_id, movement_type, amount, reference_type,
        reference_id, reference_number, note, created_by
      )
      values(
        p_tenant_id, v_shift, 'cash_out', -abs(p_amount), 'supplier_payment_v490',
        v_payment, v_no, 'Supplier cash payment', auth.uid()
      );
    end if;
  end if;
  return v || jsonb_build_object('payment_engine', 'v4.9.0');
end
$function$;

create or replace function public.supplier_payment_party_v626(
  p_tenant_id uuid,
  p_location_id uuid,
  p_supplier_id uuid,
  p_amount numeric,
  p_payment_method text,
  p_reference_number text default ''::text,
  p_notes text default ''::text,
  p_device_id uuid default null::uuid,
  p_request_id text default null::text
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $function$
declare
  v_existing jsonb;
  v_amount numeric := round(coalesce(p_amount, 0), 2);
  v_remaining numeric;
  v_method text := lower(trim(coalesce(p_payment_method, '')));
  v_credit numeric := 0;
  v_gross numeric := 0;
  v_net numeric := 0;
  v_doc record;
  v_alloc numeric;
  v_result jsonb;
  v_payment_id uuid;
  v_v2_amount numeric := 0;
  v_v2_allocations jsonb := '[]'::jsonb;
  v_v2_result jsonb;
  v_device_type text;
  v_device_location uuid;
  v_allowed text[];
  v_shift uuid;
begin
  if nullif(trim(coalesce(p_request_id, '')), '') is null then
    raise exception 'Request ID is required';
  end if;
  v_existing := private.v47_request_existing(p_tenant_id, p_request_id, 'supplier.payment.v626');
  if v_existing is not null then return v_existing; end if;

  if v_amount <= 0 then raise exception 'Payment amount must be greater than zero'; end if;
  if v_method not in ('cash', 'upi', 'card', 'bank', 'cheque', 'other') then
    raise exception 'Invalid payment method';
  end if;
  if p_location_id is null then
    raise exception 'Select a specific store before recording a supplier payment';
  end if;

  perform private.purchasing_v484_access(p_tenant_id, p_location_id, true);

  if p_device_id is not null then
    select d.app_type, d.location_id, d.allowed_modules
      into v_device_type, v_device_location, v_allowed
    from public.business_devices d
    where d.id = p_device_id and d.tenant_id = p_tenant_id and d.status = 'active';
    if v_device_type is null then raise exception 'Active payment system not found'; end if;
    if v_device_type not in ('client', 'pos') then raise exception 'Unsupported payment system type'; end if;
    if v_device_type = 'pos' and v_device_location <> p_location_id then
      raise exception 'Payment system/location mismatch';
    end if;
    if not private.erp_user_app_allowed(p_tenant_id, v_device_type, auth.uid()) then
      raise exception 'Application access is disabled for this user';
    end if;
    if v_device_type = 'pos'
       and v_method = 'cash'
       and 'cashier_shifts' = any(coalesce(v_allowed, '{}'::text[])) then
      select s.id into v_shift
      from public.cashier_shifts s
      where s.tenant_id = p_tenant_id and s.device_id = p_device_id and s.status = 'open'
      order by s.opened_at desc limit 1;
      if v_shift is null then raise exception 'Open cashier shift before paying cash on this POS'; end if;
    end if;
  end if;

  perform 1 from public.suppliers
   where id = p_supplier_id and tenant_id = p_tenant_id and coalesce(status, 'active') = 'active'
   for update;
  if not found then raise exception 'Supplier not found'; end if;

  select coalesce(sum(greatest(sp.amount - coalesce(a.allocated, 0), 0)), 0)
    into v_credit
  from public.supplier_payments_v484 sp
  left join (
    select supplier_payment_id, sum(amount)::numeric allocated
    from public.supplier_payment_allocations_v484
    group by supplier_payment_id
  ) a on a.supplier_payment_id = sp.id
  where sp.tenant_id = p_tenant_id
    and sp.supplier_id = p_supplier_id
    and sp.location_id = p_location_id
    and sp.status = 'posted';

  with legacy as (
    select p.id source_id, 'purchase'::text source_type,
      coalesce(p.due_date, p.purchase_date) due_date, p.created_at,
      greatest(p.grand_total - coalesce(py.paid, 0) - coalesce(rt.returned, 0), 0)::numeric balance
    from public.purchases p
    left join (select purchase_id, sum(amount) paid from public.purchase_payments group by purchase_id) py on py.purchase_id = p.id
    left join (select purchase_id, sum(grand_total) returned from public.purchase_returns where credit_status <> 'waived' group by purchase_id) rt on rt.purchase_id = p.id
    join public.document_origins o on o.tenant_id = p.tenant_id and o.entity_type = 'purchase' and o.entity_id = p.id
    where p.tenant_id = p_tenant_id and p.supplier_id = p_supplier_id
      and p.status = 'posted' and o.location_id = p_location_id
      and greatest(p.grand_total - coalesce(py.paid, 0) - coalesce(rt.returned, 0), 0) > 0.005
  ), v2 as (
    select i.id source_id, 'purchase_invoice'::text source_type,
      coalesce(i.due_date, i.invoice_date) due_date, i.created_at, i.balance_due::numeric balance
    from public.purchase_invoices_v484 i
    where i.tenant_id = p_tenant_id and i.supplier_id = p_supplier_id
      and i.location_id = p_location_id and i.status in ('posted', 'part_paid') and i.balance_due > 0.005
  )
  select coalesce(sum(x.balance), 0) into v_gross
  from (select * from legacy union all select * from v2) x;

  v_net := greatest(v_gross - v_credit, 0);
  if v_net <= 0.005 then raise exception 'Supplier has no net outstanding in this store'; end if;
  if v_amount > v_net + 0.005 then
    raise exception 'Payment % exceeds net outstanding %', v_amount, v_net;
  end if;

  v_remaining := v_amount;

  for v_doc in
    with legacy as (
      select p.id source_id, 'purchase'::text source_type,
        coalesce(p.due_date, p.purchase_date) due_date, p.created_at,
        greatest(p.grand_total - coalesce(py.paid, 0) - coalesce(rt.returned, 0), 0)::numeric balance
      from public.purchases p
      left join (select purchase_id, sum(amount) paid from public.purchase_payments group by purchase_id) py on py.purchase_id = p.id
      left join (select purchase_id, sum(grand_total) returned from public.purchase_returns where credit_status <> 'waived' group by purchase_id) rt on rt.purchase_id = p.id
      join public.document_origins o on o.tenant_id = p.tenant_id and o.entity_type = 'purchase' and o.entity_id = p.id
      where p.tenant_id = p_tenant_id and p.supplier_id = p_supplier_id
        and p.status = 'posted' and o.location_id = p_location_id
        and greatest(p.grand_total - coalesce(py.paid, 0) - coalesce(rt.returned, 0), 0) > 0.005
    ), v2 as (
      select i.id source_id, 'purchase_invoice'::text source_type,
        coalesce(i.due_date, i.invoice_date) due_date, i.created_at, i.balance_due::numeric balance
      from public.purchase_invoices_v484 i
      where i.tenant_id = p_tenant_id and i.supplier_id = p_supplier_id
        and i.location_id = p_location_id and i.status in ('posted', 'part_paid') and i.balance_due > 0.005
    )
    select * from (select * from legacy union all select * from v2) x
    order by x.due_date, x.created_at
  loop
    exit when v_remaining <= 0.005;
    v_alloc := least(v_remaining, v_doc.balance);

    if v_doc.source_type = 'purchase' then
      v_result := public.purchases_add_payment_v47(
        p_tenant_id, v_doc.source_id, v_alloc, v_method,
        nullif(trim(coalesce(p_reference_number, '')), ''),
        nullif(trim(coalesce(p_notes, '')), ''),
        p_request_id || ':purchase:' || v_doc.source_id::text
      );
      begin v_payment_id := nullif(v_result->>'payment_id', '')::uuid; exception when others then v_payment_id := null; end;
      if v_method = 'cash' and p_device_id is not null and v_shift is not null and v_payment_id is not null then
        insert into public.cash_drawer_movements(
          tenant_id, shift_id, movement_type, amount, reference_type, reference_id,
          reference_number, note, created_by
        )
        values(
          p_tenant_id, v_shift, 'cash_out', -abs(v_alloc), 'purchase_payment_v626', v_payment_id,
          nullif(trim(coalesce(p_reference_number, '')), ''),
          'Supplier payment', auth.uid()
        )
        on conflict do nothing;
      end if;
    else
      v_v2_amount := v_v2_amount + v_alloc;
      v_v2_allocations := v_v2_allocations || jsonb_build_array(
        jsonb_build_object('purchase_invoice_id', v_doc.source_id, 'amount', v_alloc)
      );
    end if;
    v_remaining := v_remaining - v_alloc;
  end loop;

  if v_v2_amount > 0.005 then
    v_v2_result := public.supplier_payment_create_v490(
      p_tenant_id, p_location_id, p_supplier_id, current_date, v_v2_amount, v_method,
      v_v2_allocations,
      nullif(trim(coalesce(p_reference_number, '')), ''),
      nullif(trim(coalesce(p_notes, '')), ''),
      p_device_id
    );
  end if;

  if v_remaining > 0.005 then
    raise exception 'Could not allocate full supplier payment. Remaining %', v_remaining;
  end if;

  v_result := jsonb_build_object(
    'success', true,
    'amount', v_amount,
    'payment_method', v_method,
    'outstanding_before', v_net,
    'outstanding_after', greatest(v_net - v_amount, 0),
    'v2_payment', coalesce(v_v2_result, '{}'::jsonb)
  );
  perform private.thq_sync_bump_v480(p_tenant_id, 'finance', 'supplier_payment', p_supplier_id::text, 'post');
  return private.v47_request_complete(p_tenant_id, p_request_id, 'supplier.payment.v626', v_result);
end;
$function$;

insert into public.thq_schema_releases (migration_no, schema_version, release_name, notes)
values (
  730,
  'v8.5.3',
  'fix_client_device_supplier_payment_location',
  'Allow active client devices to record supplier payments across authorized tenant locations while keeping POS devices pinned to their assigned store.'
)
on conflict (migration_no) do update set
  schema_version = excluded.schema_version,
  release_name = excluded.release_name,
  notes = excluded.notes;

commit;

