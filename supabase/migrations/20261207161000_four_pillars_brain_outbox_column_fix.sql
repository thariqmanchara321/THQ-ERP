-- Fix business_brain_ingest_domain_event_v860 (no consumer_key column) + priority 1..3
begin;

create or replace function private.business_brain_ingest_domain_event_v860(p_event_id uuid)
returns void
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_ev public.thq_domain_events%rowtype;
begin
  select * into v_ev from public.thq_domain_events where id = p_event_id;
  if v_ev.id is null then
    return;
  end if;

  -- Record business_brain metric snapshot timestamp (thq_dispatch_single_event_v860
  -- automatically updates thq_read_model_freshness(tenant_id, model_key) cleanly).
  -- If high-priority stock or cash-affecting event arrives, touch insights freshness.
  if v_ev.entity_type in ('sale', 'purchase', 'stock_movement', 'journal') then
    update public.erp_intelligence_insights
    set data_freshness = greatest(coalesce(data_freshness, now()), v_ev.created_at)
    where tenant_id = v_ev.tenant_id
      and status in ('new', 'under_review', 'acknowledged')
      and (v_ev.location_id is null or location_id is null or location_id = v_ev.location_id);
  end if;
end;
$$;

-- Fix priority 4 -> 3 in erp_monitor_rules_run_v860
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
    jsonb_build_object('triggered_count', jsonb_array_length(v_triggered)), 3::smallint, null::text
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

-- Re-queue the earlier failed events from the consumer_key typo so outbox drains cleanly
update public.thq_domain_events
set status = 'pending', next_retry_at = now(), last_error = null
where status in ('failed', 'dead_letter')
  and last_error like '%consumer_key%';

update public.thq_read_model_freshness
set failed_events = 0, freshness_status = 'fresh', last_error = null, updated_at = now()
where model_key = 'business_brain'
  and last_error like '%consumer_key%';

commit;
