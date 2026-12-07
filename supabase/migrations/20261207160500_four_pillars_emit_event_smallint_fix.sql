-- Fix explicit type casts for private.thq_emit_domain_event_v860(..., smallint, text)
begin;

create or replace function public.erp_monitor_rules_run_v860(
  p_tenant_id uuid,
  p_location_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_summary jsonb;
  v_metrics jsonb;
  v_dna_open bigint := 0;
  v_absent_staff bigint := 0;
  v_rule record;
  v_val numeric;
  v_hit boolean;
  v_triggered jsonb := '[]'::jsonb;
  v_insight_id uuid;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');
  end if;

  if not exists (select 1 from public.erp_monitor_rules where tenant_id = p_tenant_id) then
    insert into public.erp_monitor_rules (
      tenant_id, rule_code, title, description, metric_key, comparator, threshold_value, severity
    ) values
      (p_tenant_id, 'MON_OOS_ALERT', 'Out-of-Stock SKUs Detected', 'Alerts when one or more monitored variants hit zero stock.', 'out_of_stock_count', 'gte', 1, 'critical'),
      (p_tenant_id, 'MON_OVERDUE_AR', 'Overdue Receivables Threshold', 'Alerts when overdue receivables cross threshold.', 'overdue_receivables_amount', 'gt', 1000, 'high'),
      (p_tenant_id, 'MON_DNA_OPEN', 'Open Data Quality Issues', 'Alerts when Data Quality Detective finds unresolved anomalies.', 'open_dna_issues', 'gte', 1, 'warning')
    on conflict (tenant_id, rule_code) do nothing;
  end if;

  v_summary := public.operations_intelligence_summary_v830(p_tenant_id, p_location_id, 30);

  select count(*) into v_dna_open
  from public.dna_data_quality_issues
  where tenant_id = p_tenant_id
    and status = 'open'
    and (p_location_id is null or location_id is null or location_id = p_location_id);

  select coalesce((
    select count(*) from public.erp_intelligence_insights i
    where i.tenant_id = p_tenant_id and i.engine = 'workforce' and i.status in ('new','under_review')
  ), 0) into v_absent_staff;

  v_metrics := jsonb_build_object(
    'negative_cash_balance', coalesce((
      select least(0, sum(jl.debit - jl.credit))
      from public.journal_lines jl
      join public.journal_entries je on je.id = jl.journal_entry_id
      join public.accounting_accounts aa on aa.id = jl.account_id
      where je.tenant_id = p_tenant_id and je.status = 'posted'
        and aa.code in ('1000','1010','1020')
        and (p_location_id is null or je.location_id = p_location_id)
    ), 0),
    'overdue_receivables_amount', coalesce((v_summary->>'overdue_receivables')::numeric, 0),
    'overdue_payables_amount', coalesce((v_summary->>'overdue_payables')::numeric, 0),
    'low_stock_count', coalesce((v_summary->>'low_stock_count')::numeric, 0),
    'out_of_stock_count', coalesce((v_summary->>'out_of_stock_count')::numeric, 0),
    'dead_stock_value', coalesce((v_summary->>'dead_stock_count')::numeric, 0),
    'expense_ratio_pct', case when coalesce((v_summary->>'net_sales')::numeric, 0) > 0
      then round((coalesce((v_summary->>'expenses')::numeric, 0) / (v_summary->>'net_sales')::numeric) * 100, 2)
      else 0 end,
    'absent_staff_count', v_absent_staff,
    'open_dna_issues', v_dna_open
  );

  for v_rule in
    select *
    from public.erp_monitor_rules r
    where r.tenant_id = p_tenant_id
      and r.is_enabled = true
      and (p_location_id is null or r.location_id is null or r.location_id = p_location_id)
      and (r.last_triggered_at is null or r.last_triggered_at <= now() - make_interval(hours => r.cooldown_hours))
  loop
    v_val := coalesce((v_metrics ->> v_rule.metric_key)::numeric, 0);
    v_hit := case v_rule.comparator
      when 'gt' then v_val > v_rule.threshold_value
      when 'gte' then v_val >= v_rule.threshold_value
      when 'lt' then v_val < v_rule.threshold_value
      when 'lte' then v_val <= v_rule.threshold_value
      else false
    end;

    if v_hit then
      v_insight_id := private.brain_upsert_insight_v860(
        p_tenant_id,
        coalesce(p_location_id, v_rule.location_id),
        'operations',
        'proactive_monitor',
        v_rule.severity,
        case when v_rule.severity in ('critical','high') then 'high' else 'medium' end,
        v_rule.title,
        format('Monitor %s triggered: %s = %s (threshold %s %s).',
          v_rule.rule_code, v_rule.metric_key, v_val, v_rule.comparator, v_rule.threshold_value),
        v_rule.rule_code,
        'mon:' || v_rule.rule_code || ':' || coalesce(p_location_id::text, 'all'),
        case when v_rule.metric_key in ('overdue_receivables_amount','overdue_payables_amount') then v_val else 0 end,
        'monitor_rule',
        v_rule.id::text,
        v_rule.rule_code,
        jsonb_build_object('metric_key', v_rule.metric_key, 'value', v_val, 'threshold', v_rule.threshold_value, 'comparator', v_rule.comparator),
        jsonb_build_object('action_type', 'operational_task', 'title', 'Review monitor: ' || v_rule.title)
      );

      update public.erp_monitor_rules
      set last_triggered_at = now(), updated_at = now()
      where id = v_rule.id;

      if auth.uid() is not null then
        insert into public.notifications (
          tenant_id, user_id, location_id, category, severity, title, message, entity_type, entity_id
        ) values (
          p_tenant_id,
          auth.uid(),
          coalesce(p_location_id, v_rule.location_id),
          'intelligence_monitor',
          case v_rule.severity when 'high' then 'warning' when 'critical' then 'critical' when 'warning' then 'warning' else 'info' end,
          v_rule.title,
          format('%s measured %s (threshold %s %s)', v_rule.rule_code, v_val, v_rule.comparator, v_rule.threshold_value),
          'erp_intelligence_insight',
          v_insight_id
        );
      end if;

      v_triggered := v_triggered || jsonb_build_object(
        'rule_id', v_rule.id,
        'rule_code', v_rule.rule_code,
        'metric_key', v_rule.metric_key,
        'measured_value', v_val,
        'insight_id', v_insight_id
      );
    end if;
  end loop;

  perform private.thq_emit_domain_event_v860(
    p_tenant_id, p_location_id, 'monitor_rules_evaluated'::text, 'erp_monitor_run'::text, null::uuid,
    null::text, 'business_brain'::text, null::uuid,
    jsonb_build_object('triggered_count', jsonb_array_length(v_triggered)), 4::smallint, null::text
  );

  return jsonb_build_object(
    'success', true,
    'tenant_id', p_tenant_id,
    'location_id', p_location_id,
    'metrics', v_metrics,
    'triggered_count', jsonb_array_length(v_triggered),
    'triggered', v_triggered,
    'evaluated_at', now()
  );
end;
$$;

create or replace function public.erp_intelligence_action_prepare_v860(
  p_tenant_id uuid,
  p_action_type text,
  p_location_id uuid default null,
  p_insight_id uuid default null,
  p_payload jsonb default '{}'::jsonb,
  p_preview_summary text default ''
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_req_perm text;
  v_row public.erp_intelligence_actions%rowtype;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');
  end if;

  v_req_perm := private.brain_action_required_permission(p_action_type);

  insert into public.erp_intelligence_actions (
    tenant_id, location_id, insight_id, action_type, payload,
    preview_summary, required_permission, status, created_by
  ) values (
    p_tenant_id,
    p_location_id,
    p_insight_id,
    p_action_type,
    coalesce(p_payload, '{}'::jsonb),
    nullif(trim(coalesce(p_preview_summary, '')), ''),
    v_req_perm,
    'pending_approval',
    auth.uid()
  )
  returning * into v_row;

  perform private.thq_emit_domain_event_v860(
    p_tenant_id, p_location_id, 'intelligence_action_prepared'::text, 'erp_intelligence_action'::text, v_row.id,
    v_row.action_type, 'business_brain'::text, null::uuid,
    jsonb_build_object('action_type', v_row.action_type, 'status', v_row.status), 3::smallint, null::text
  );

  return jsonb_build_object(
    'success', true,
    'action', to_jsonb(v_row)
  );
end;
$$;

create or replace function public.erp_intelligence_action_execute_v860(
  p_tenant_id uuid,
  p_action_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_row public.erp_intelligence_actions%rowtype;
  v_created_id uuid;
  v_created_type text;
  v_pr_number text;
  v_loc_id uuid;
  v_variant_id uuid;
  v_qty numeric;
  v_cost numeric;
  v_title text;
  v_desc text;
  v_res jsonb;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;

  select * into v_row
  from public.erp_intelligence_actions
  where id = p_action_id and tenant_id = p_tenant_id;

  if v_row.id is null then
    raise exception 'Intelligence action not found' using errcode = 'P0002';
  end if;

  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, v_row.location_id, 'manage');
    if not (
      private.erp_user_is_owner(p_tenant_id)
      or private.erp_has_permission(p_tenant_id, coalesce(v_row.required_permission, 'reports.manage'))
    ) then
      raise exception 'Missing required permission to execute action: %', v_row.required_permission using errcode = '42501';
    end if;
  end if;

  if v_row.status <> 'approved' then
    raise exception 'Action must be approved before execution (current status: %)', v_row.status using errcode = '42501';
  end if;

  v_loc_id := coalesce(
    v_row.location_id,
    nullif(v_row.payload->>'location_id', '')::uuid,
    (select id from public.business_locations where tenant_id = p_tenant_id order by created_at asc limit 1)
  );
  v_title := coalesce(nullif(v_row.payload->>'title', ''), v_row.preview_summary, 'Intelligence Action');
  v_desc := coalesce(nullif(v_row.payload->>'description', ''), v_row.preview_summary, '');

  if v_row.action_type in ('create_task', 'operational_task', 'reconcile_inventory') then
    insert into public.business_tasks (
      tenant_id, location_id, title, description, priority, status,
      assigned_to, due_at, entity_type, entity_id, created_by, metadata
    ) values (
      p_tenant_id,
      v_loc_id,
      v_title,
      v_desc,
      case when coalesce(v_row.payload->>'priority', 'high') in ('low','normal','high','urgent')
        then coalesce(v_row.payload->>'priority', 'high') else 'high' end,
      'open',
      nullif(v_row.payload->>'assigned_to', '')::uuid,
      coalesce(nullif(v_row.payload->>'due_at', '')::timestamptz, now() + interval '2 days'),
      nullif(v_row.payload->>'entity_type', ''),
      nullif(v_row.payload->>'entity_id', '')::uuid,
      auth.uid(),
      jsonb_build_object('source', 'erp_intelligence_action', 'action_id', v_row.id)
    )
    returning id into v_created_id;
    v_created_type := 'business_task';

  elsif v_row.action_type in ('create_purchase_request', 'create_purchase_order') then
    v_pr_number := 'PR-INT-' || to_char(now(), 'YYYYMMDDHH24MISS') || '-' || substr(v_row.id::text, 1, 4);
    insert into public.purchase_requests_v484 (
      tenant_id, location_id, preferred_supplier_id, request_number,
      request_date, required_date, priority, status, purpose, notes, requested_by
    ) values (
      p_tenant_id,
      v_loc_id,
      nullif(v_row.payload->>'supplier_id', '')::uuid,
      v_pr_number,
      current_date,
      current_date + greatest(1, coalesce((v_row.payload->>'lead_days')::integer, 3)),
      case when coalesce(v_row.payload->>'priority', 'high') in ('low','normal','high','urgent')
        then coalesce(v_row.payload->>'priority', 'high') else 'high' end,
      'draft',
      left(v_title, 200),
      'Prepared by THQ Business Brain action ' || v_row.id::text,
      auth.uid()
    )
    returning id into v_created_id;
    v_created_type := 'purchase_request';

    v_variant_id := nullif(v_row.payload->>'variant_id', '')::uuid;
    if v_variant_id is not null then
      v_qty := greatest(1, coalesce((v_row.payload->>'quantity')::numeric, 1));
      select coalesce((v_row.payload->>'estimated_unit_cost')::numeric, cost_price, 0)
      into v_cost
      from public.product_variants where id = v_variant_id and tenant_id = p_tenant_id;

      insert into public.purchase_request_items_v484 (
        request_id, variant_id, quantity, entered_quantity, conversion_to_base, estimated_unit_cost, note
      ) values (
        v_created_id, v_variant_id, v_qty, v_qty, 1, coalesce(v_cost, 0), v_desc
      );
    end if;

  elsif v_row.action_type in ('send_notification', 'send_payment_reminder') then
    insert into public.notifications (
      tenant_id, user_id, location_id, category, severity, title, message, entity_type, entity_id
    ) values (
      p_tenant_id,
      coalesce(nullif(v_row.payload->>'user_id', '')::uuid, auth.uid()),
      v_loc_id,
      case when v_row.action_type = 'send_payment_reminder' then 'payment_reminder' else 'intelligence_alert' end,
      'warning',
      v_title,
      coalesce(nullif(v_desc, ''), v_title),
      nullif(v_row.payload->>'entity_type', ''),
      nullif(v_row.payload->>'entity_id', '')::uuid
    )
    returning id into v_created_id;
    v_created_type := 'notification';

  elsif v_row.action_type = 'adjust_reorder_level' then
    v_variant_id := nullif(v_row.payload->>'variant_id', '')::uuid;
    v_qty := greatest(0, coalesce((v_row.payload->>'reorder_level')::numeric, (v_row.payload->>'quantity')::numeric, 5));
    if v_variant_id is null then
      raise exception 'variant_id is required for adjust_reorder_level' using errcode = '22023';
    end if;
    update public.product_variants
    set reorder_level = v_qty, updated_at = now()
    where id = v_variant_id and tenant_id = p_tenant_id;
    v_created_id := v_variant_id;
    v_created_type := 'product_variant';

  elsif v_row.action_type = 'request_approval' then
    insert into public.approval_requests (
      tenant_id, module_key, action_key, entity_type, entity_id,
      amount, status, reason, requested_by
    ) values (
      p_tenant_id,
      coalesce(nullif(v_row.payload->>'module_key', ''), 'intelligence'),
      coalesce(nullif(v_row.payload->>'action_key', ''), 'review'),
      coalesce(nullif(v_row.payload->>'entity_type', ''), 'erp_intelligence_action'),
      coalesce(nullif(v_row.payload->>'entity_id', '')::uuid, v_row.id),
      coalesce((v_row.payload->>'amount')::numeric, 0),
      'pending',
      v_title,
      auth.uid()
    )
    returning id into v_created_id;
    v_created_type := 'approval_request';

  else
    insert into public.business_tasks (
      tenant_id, location_id, title, description, priority, status, created_by, metadata
    ) values (
      p_tenant_id, v_loc_id, v_title, v_desc, 'high', 'open', auth.uid(),
      jsonb_build_object('action_type', v_row.action_type, 'payload', v_row.payload)
    )
    returning id into v_created_id;
    v_created_type := 'business_task';
  end if;

  v_res := jsonb_build_object(
    'created_record_type', v_created_type,
    'created_record_id', v_created_id,
    'executed_by', auth.uid(),
    'executed_at', now()
  );

  update public.erp_intelligence_actions
  set
    status = 'executed',
    executed_at = now(),
    execution_result = coalesce(execution_result, '{}'::jsonb) || v_res,
    updated_at = now()
  where id = v_row.id
  returning * into v_row;

  if v_row.insight_id is not null then
    update public.erp_intelligence_insights
    set status = 'actioned', resolved_by = auth.uid(), resolved_at = now(), updated_at = now()
    where id = v_row.insight_id and tenant_id = p_tenant_id and status in ('new','under_review','acknowledged');
  end if;

  perform private.thq_emit_domain_event_v860(
    p_tenant_id, v_loc_id, 'intelligence_action_executed'::text, 'erp_intelligence_action'::text, v_row.id,
    v_created_type, 'business_brain'::text, null::uuid, v_res, 3::smallint, null::text
  );

  return jsonb_build_object(
    'success', true,
    'action', to_jsonb(v_row),
    'execution_result', v_res
  );
end;
$$;

commit;
