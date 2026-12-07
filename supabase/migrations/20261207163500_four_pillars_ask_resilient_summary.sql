-- Make thq_ask_assistant_v860 resilient when caller lacks summary/credit permissions
begin;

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
  v_summary jsonb := '{}'::jsonb;
  v_search jsonb;
  v_cash numeric := 0;
  v_ar numeric := 0;
  v_ap numeric := 0;
  v_sales_today numeric := 0;
  v_sales_count_today bigint := 0;
  v_oos_cnt bigint := 0;
  v_low_cnt bigint := 0;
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

  begin
    v_summary := public.operations_intelligence_summary_v830(p_tenant_id, p_location_id, 30);
  exception when others then
    v_summary := '{}'::jsonb;
  end;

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

      select
        count(*) filter (where coalesce(lsb.quantity, 0) <= 0),
        count(*) filter (where coalesce(lsb.quantity, 0) > 0 and coalesce(lsb.quantity, 0) <= coalesce(pv.reorder_level, 0))
      into v_oos_cnt, v_low_cnt
      from public.product_variants pv
      join public.products p on p.id = pv.product_id
      left join public.location_stock_balances lsb on lsb.variant_id = pv.id and lsb.tenant_id = p_tenant_id
        and (p_location_id is null or lsb.location_id = p_location_id)
      where pv.tenant_id = p_tenant_id and coalesce(pv.status,'active') = 'active' and p.item_type <> 'service';

      if not v_can_cost then
        v_masked := array_append(v_masked, 'inventory_value');
      end if;

      v_answer := format('Inventory health: %s out-of-stock SKUs, %s low-stock SKUs, %s dead-stock SKUs%s.',
        coalesce((v_summary->>'out_of_stock_count')::text, v_oos_cnt::text),
        coalesce((v_summary->>'low_stock_count')::text, v_low_cnt::text),
        coalesce((v_summary->>'dead_stock_count')::text, '0'),
        case when v_can_cost and (v_summary ? 'stock_value') then format(', stock value ₹%s', v_summary->>'stock_value') else ' (valuation hidden by role policy)' end);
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
        coalesce((v_summary->>'net_sales')::text, round(v_sales_today, 2)::text),
        coalesce((v_summary->>'sales_returns')::text, '0'),
        case when v_can_cost and (v_summary ? 'gross_profit') then format(', gross profit ₹%s (%s%% margin)', v_summary->>'gross_profit', coalesce(v_summary->>'gross_margin', '0')) else '' end);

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
      coalesce((v_summary->>'unresolved_insights')::text, jsonb_array_length(v_citations)::text),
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

commit;
