-- ============================================================================
-- Migration: 20261207160000_four_pillars_business_brain_v2_engines.sql
-- Purpose: THQ ERP Four-Pillar Ecosystem — Release 2 (Workstream B: Business Brain v2)
--          1. Proactive Monitor Rules (erp_monitor_rules + save/list/run RPCs)
--          2. Controlled Action Execution Workflow (prepare/decide/execute/list)
--          3. Customer Risk Radar & Next-Buy Engine (customer_intelligence_radar_v860)
--          4. Intelligent Purchase Planner (intelligent_purchase_planner_v860)
--          5. Supplier Negotiation Assistant (supplier_negotiation_assistant_v860)
--          6. Material Yard & Fleet Intelligence (material_yard_intelligence_v860)
--          7. Opportunity Finder (opportunity_finder_v860)
--          8. Outbox Consumer Hook (private.business_brain_ingest_domain_event_v860)
-- Schema release: #741 (v8.7.1)
-- ============================================================================

begin;

-- ----------------------------------------------------------------------------
-- 1. Proactive Monitor Rules Table & RLS
-- ----------------------------------------------------------------------------
create table if not exists public.erp_monitor_rules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  location_id uuid null references public.business_locations(id) on delete cascade,
  rule_code text not null,
  title text not null,
  description text not null default '',
  metric_key text not null check (metric_key in (
    'negative_cash_balance',
    'overdue_receivables_amount',
    'overdue_payables_amount',
    'low_stock_count',
    'out_of_stock_count',
    'dead_stock_value',
    'expense_ratio_pct',
    'absent_staff_count',
    'open_dna_issues'
  )),
  comparator text not null check (comparator in ('gt', 'gte', 'lt', 'lte')),
  threshold_value numeric not null default 0,
  severity text not null default 'warning' check (severity in ('info', 'warning', 'high', 'critical')),
  is_enabled boolean not null default true,
  cooldown_hours integer not null default 12 check (cooldown_hours between 1 and 720),
  last_triggered_at timestamptz null,
  created_by uuid null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create unique index if not exists uq_erp_monitor_rules_tenant_code
  on public.erp_monitor_rules (tenant_id, rule_code);

create index if not exists idx_erp_monitor_rules_tenant_enabled
  on public.erp_monitor_rules (tenant_id, is_enabled, location_id);

alter table public.erp_monitor_rules enable row level security;

drop policy if exists p_erp_monitor_rules_select on public.erp_monitor_rules;
create policy p_erp_monitor_rules_select on public.erp_monitor_rules
for select to authenticated
using (
  private.erp_user_has_tenant_access(tenant_id)
  and private.erp_document_scope_allowed(tenant_id, location_id, null, 'view')
);

drop policy if exists p_erp_monitor_rules_write on public.erp_monitor_rules;
create policy p_erp_monitor_rules_write on public.erp_monitor_rules
for all to authenticated
using (
  private.erp_user_has_tenant_access(tenant_id)
  and (private.erp_user_is_owner(tenant_id) or private.erp_has_permission(tenant_id, 'settings.manage'))
)
with check (
  private.erp_user_has_tenant_access(tenant_id)
  and (private.erp_user_is_owner(tenant_id) or private.erp_has_permission(tenant_id, 'settings.manage'))
);

-- Expand allowed action types on erp_intelligence_actions safely
alter table public.erp_intelligence_actions
  drop constraint if exists erp_intelligence_actions_action_type_check;

alter table public.erp_intelligence_actions
  add constraint erp_intelligence_actions_action_type_check
  check (action_type = any (array[
    'create_purchase_order'::text,
    'create_purchase_request'::text,
    'create_stock_transfer'::text,
    'send_payment_reminder'::text,
    'adjust_reorder_level'::text,
    'freeze_customer_credit'::text,
    'operational_task'::text,
    'create_task'::text,
    'send_notification'::text,
    'request_approval'::text,
    'reconcile_inventory'::text
  ]));

-- Helper: deterministic upsert into erp_intelligence_insights without duplicate churn
create or replace function private.brain_upsert_insight_v860(
  p_tenant_id uuid,
  p_location_id uuid,
  p_engine text,
  p_category text,
  p_severity text,
  p_priority text,
  p_title text,
  p_description text,
  p_rule_code text,
  p_dedup_key text,
  p_impacted_amount numeric default 0,
  p_entity_type text default null,
  p_entity_id text default null,
  p_entity_ref text default null,
  p_evidence jsonb default '{}'::jsonb,
  p_recommended_action jsonb default '{}'::jsonb
)
returns uuid
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_id uuid;
  v_score numeric := case p_severity
    when 'critical' then 92
    when 'high' then 78
    when 'warning' then 62
    else 40
  end;
begin
  select id into v_id
  from public.erp_intelligence_insights
  where tenant_id = p_tenant_id
    and dedup_key = p_dedup_key
    and status in ('new', 'under_review', 'acknowledged')
  order by created_at desc
  limit 1;

  if v_id is not null then
    update public.erp_intelligence_insights
    set
      severity = p_severity,
      priority = p_priority,
      title = p_title,
      description = p_description,
      evidence = coalesce(p_evidence, '{}'::jsonb),
      recommended_action = coalesce(p_recommended_action, '{}'::jsonb),
      impacted_amount = coalesce(p_impacted_amount, 0),
      occurrence_count = coalesce(occurrence_count, 1) + 1,
      last_detected_at = now(),
      data_freshness = now(),
      updated_at = now()
    where id = v_id;
    return v_id;
  end if;

  insert into public.erp_intelligence_insights (
    tenant_id, location_id, engine, category, severity, priority,
    title, description, evidence, source_references, confidence,
    data_freshness, status, detection_rule, rule_code,
    affected_entity_type, affected_entity_id, affected_record_ref,
    recommended_action, dedup_key, occurrence_count,
    first_detected_at, last_detected_at, priority_score, impacted_amount
  )
  values (
    p_tenant_id, p_location_id, p_engine, p_category, p_severity, p_priority,
    p_title, p_description, coalesce(p_evidence, '{}'::jsonb), '[]'::jsonb, 0.90,
    now(), 'new', p_rule_code, p_rule_code,
    p_entity_type, p_entity_id, p_entity_ref,
    coalesce(p_recommended_action, '{}'::jsonb), p_dedup_key, 1,
    now(), now(), v_score, coalesce(p_impacted_amount, 0)
  )
  returning id into v_id;

  return v_id;
end;
$$;

-- Save / update monitor rule
create or replace function public.erp_monitor_rule_save_v860(
  p_tenant_id uuid,
  p_rule_code text,
  p_title text,
  p_metric_key text,
  p_comparator text,
  p_threshold_value numeric,
  p_severity text default 'warning',
  p_location_id uuid default null,
  p_description text default '',
  p_cooldown_hours integer default 12,
  p_is_enabled boolean default true
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_row public.erp_monitor_rules%rowtype;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');
    if not (
      private.erp_user_is_owner(p_tenant_id)
      or private.erp_has_permission(p_tenant_id, 'settings.manage')
      or private.erp_has_permission(p_tenant_id, 'reports.view')
    ) then
      raise exception 'Permission required to configure monitor rules' using errcode = '42501';
    end if;
  end if;

  insert into public.erp_monitor_rules (
    tenant_id, location_id, rule_code, title, description, metric_key,
    comparator, threshold_value, severity, is_enabled, cooldown_hours, created_by
  )
  values (
    p_tenant_id, p_location_id, trim(p_rule_code), trim(p_title), coalesce(p_description, ''),
    p_metric_key, p_comparator, coalesce(p_threshold_value, 0),
    coalesce(p_severity, 'warning'), coalesce(p_is_enabled, true),
    greatest(1, least(coalesce(p_cooldown_hours, 12), 720)), auth.uid()
  )
  on conflict (tenant_id, rule_code) do update set
    location_id = excluded.location_id,
    title = excluded.title,
    description = excluded.description,
    metric_key = excluded.metric_key,
    comparator = excluded.comparator,
    threshold_value = excluded.threshold_value,
    severity = excluded.severity,
    is_enabled = excluded.is_enabled,
    cooldown_hours = excluded.cooldown_hours,
    updated_at = now()
  returning * into v_row;

  return jsonb_build_object(
    'success', true,
    'rule', to_jsonb(v_row)
  );
end;
$$;

create or replace function public.erp_monitor_rules_list_v860(
  p_tenant_id uuid,
  p_location_id uuid default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_rules jsonb := '[]'::jsonb;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');
  end if;

  select coalesce(jsonb_agg(to_jsonb(r) order by r.created_at desc), '[]'::jsonb)
  into v_rules
  from public.erp_monitor_rules r
  where r.tenant_id = p_tenant_id
    and (p_location_id is null or r.location_id is null or r.location_id = p_location_id);

  return jsonb_build_object(
    'success', true,
    'tenant_id', p_tenant_id,
    'rules', v_rules
  );
end;
$$;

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

  -- Seed sensible default monitor rules once if tenant has none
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
    p_tenant_id, p_location_id, 'monitor_rules_evaluated', 'erp_monitor_run', null,
    null, 'business_brain', null,
    jsonb_build_object('triggered_count', jsonb_array_length(v_triggered)), 4, null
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

-- ----------------------------------------------------------------------------
-- 2. Controlled Action Preparation, Decision & Execution Workflow
-- ----------------------------------------------------------------------------
create or replace function private.brain_action_required_permission(p_action_type text)
returns text
language sql
immutable
as $$
  select case p_action_type
    when 'create_purchase_order' then 'purchases.manage'
    when 'create_purchase_request' then 'purchases.manage'
    when 'create_stock_transfer' then 'inventory.manage'
    when 'adjust_reorder_level' then 'inventory.manage'
    when 'reconcile_inventory' then 'inventory.manage'
    when 'freeze_customer_credit' then 'customers.manage'
    when 'send_payment_reminder' then 'customers.view'
    when 'request_approval' then 'approvals.view'
    else 'reports.view'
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
    p_tenant_id, p_location_id, 'intelligence_action_prepared', 'erp_intelligence_action', v_row.id,
    v_row.action_type, 'business_brain', null,
    jsonb_build_object('action_type', v_row.action_type, 'status', v_row.status), 3, null
  );

  return jsonb_build_object(
    'success', true,
    'action', to_jsonb(v_row)
  );
end;
$$;

create or replace function public.erp_intelligence_action_decide_v860(
  p_tenant_id uuid,
  p_action_id uuid,
  p_decision text,
  p_note text default ''
)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_row public.erp_intelligence_actions%rowtype;
  v_new_status text;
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
      raise exception 'Missing required permission: %', v_row.required_permission using errcode = '42501';
    end if;
  end if;

  if v_row.status not in ('pending_approval', 'under_review', 'accepted') then
    raise exception 'Action % cannot be decided from status %', p_action_id, v_row.status using errcode = '22023';
  end if;

  v_new_status := case lower(trim(p_decision))
    when 'approve' then 'approved'
    when 'approved' then 'approved'
    when 'accept' then 'approved'
    when 'reject' then 'rejected'
    when 'rejected' then 'rejected'
    when 'dismiss' then 'dismissed'
    when 'dismissed' then 'dismissed'
    else null
  end;

  if v_new_status is null then
    raise exception 'Unsupported decision: %', p_decision using errcode = '22023';
  end if;

  update public.erp_intelligence_actions
  set
    status = v_new_status,
    approved_by = case when v_new_status = 'approved' then auth.uid() else approved_by end,
    approved_at = case when v_new_status = 'approved' then now() else approved_at end,
    execution_result = coalesce(execution_result, '{}'::jsonb) || jsonb_build_object('decision_note', coalesce(p_note, ''), 'decided_at', now()),
    updated_at = now()
  where id = v_row.id
  returning * into v_row;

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
    -- Safe fallback creates a tracked operational task rather than mutating financial ledgers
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
    p_tenant_id, v_loc_id, 'intelligence_action_executed', 'erp_intelligence_action', v_row.id,
    v_created_type, 'business_brain', null, v_res, 3, null
  );

  return jsonb_build_object(
    'success', true,
    'action', to_jsonb(v_row),
    'execution_result', v_res
  );
end;
$$;

create or replace function public.erp_intelligence_actions_list_v860(
  p_tenant_id uuid,
  p_location_id uuid default null,
  p_status text default null,
  p_limit integer default 100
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
  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');
  end if;

  select coalesce(jsonb_agg(to_jsonb(a) order by a.created_at desc), '[]'::jsonb)
  into v_items
  from (
    select *
    from public.erp_intelligence_actions
    where tenant_id = p_tenant_id
      and (p_location_id is null or location_id is null or location_id = p_location_id)
      and (nullif(p_status, '') is null or status = p_status)
      and private.erp_document_scope_allowed(tenant_id, location_id, p_location_id, 'view')
    order by created_at desc
    limit greatest(1, least(coalesce(p_limit, 100), 250))
  ) a;

  return jsonb_build_object(
    'success', true,
    'tenant_id', p_tenant_id,
    'actions', v_items
  );
end;
$$;

-- ----------------------------------------------------------------------------
-- 3. Customer Risk Radar & Next-Buy Engine
-- ----------------------------------------------------------------------------
create or replace function public.customer_intelligence_radar_v860(
  p_tenant_id uuid,
  p_location_id uuid default null,
  p_days integer default 180,
  p_limit integer default 50
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_days integer := greatest(30, least(coalesce(p_days, 180), 730));
  v_limit integer := greatest(1, least(coalesce(p_limit, 50), 200));
  v_customers jsonb := '[]'::jsonb;
  v_credit_rows jsonb := '[]'::jsonb;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');
    if not (
      private.erp_user_is_owner(p_tenant_id)
      or private.erp_has_permission(p_tenant_id, 'customers.view')
      or private.erp_has_permission(p_tenant_id, 'sales.view')
      or private.erp_has_permission(p_tenant_id, 'reports.view')
    ) then
      raise exception 'Customer visibility permission required' using errcode = '42501';
    end if;
  end if;

  with cust_sales as (
    select
      s.customer_id,
      count(*) filter (where s.sale_date >= current_date - v_days) as order_count,
      coalesce(sum(s.grand_total) filter (where s.sale_date >= current_date - v_days), 0) as spend_period,
      coalesce(sum(s.grand_total) filter (where s.sale_date >= current_date - 30), 0) as spend_30d,
      max(s.sale_date) as last_sale_date,
      min(s.sale_date) as first_sale_date,
      coalesce(sum(case when s.due_date is not null and s.due_date < current_date then s.grand_total else 0 end), 0) as overdue_gross
    from public.sales s
    left join public.document_origins o on o.tenant_id = s.tenant_id and o.entity_type = 'sale' and o.entity_id = s.id
    where s.tenant_id = p_tenant_id
      and s.customer_id is not null
      and coalesce(s.status, '') not in ('void', 'cancelled')
      and (p_location_id is null or o.location_id = p_location_id)
      and private.erp_document_scope_allowed(p_tenant_id, o.location_id, p_location_id, 'view')
    group by s.customer_id
  ),
  cust_pay as (
    select
      s.customer_id,
      coalesce(sum(sp.amount), 0) as paid_total
    from public.sale_payments sp
    join public.sales s on s.id = sp.sale_id
    where sp.tenant_id = p_tenant_id and s.customer_id is not null
    group by s.customer_id
  ),
  cust_ret as (
    select
      s.customer_id,
      coalesce(sum(r.grand_total), 0) as return_total
    from public.sales_returns r
    join public.sales s on s.id = r.sale_id
    where r.tenant_id = p_tenant_id and r.return_date >= current_date - v_days
    group by s.customer_id
  ),
  scored as (
    select
      c.id as customer_id,
      c.name as customer_name,
      c.tracking_code,
      c.phone,
      coalesce(c.credit_limit, 0) as credit_limit,
      coalesce(cs.order_count, 0) as order_count,
      round(coalesce(cs.spend_period, 0), 2) as period_spend,
      round(coalesce(cs.spend_30d, 0), 2) as spend_30d,
      cs.last_sale_date,
      case when cs.last_sale_date is not null then (current_date - cs.last_sale_date) else null end as recency_days,
      case when coalesce(cs.order_count, 0) > 1 and cs.last_sale_date > cs.first_sale_date
        then round((cs.last_sale_date - cs.first_sale_date)::numeric / (cs.order_count - 1), 1)
        else 30.0 end as avg_cadence_days,
      round(greatest(0, coalesce(cs.spend_period, 0) - coalesce(cp.paid_total, 0)), 2) as est_outstanding,
      round(coalesce(cr.return_total, 0), 2) as returns_period,
      (
        select coalesce(jsonb_agg(jsonb_build_object(
          'variant_id', tp.variant_id,
          'item_name', tp.item_name,
          'sku', tp.sku,
          'qty_bought', tp.qty_bought
        )), '[]'::jsonb)
        from (
          select si.variant_id, max(si.product_name) as item_name, max(si.sku) as sku, round(sum(si.quantity), 2) as qty_bought
          from public.sale_items si
          join public.sales sx on sx.id = si.sale_id
          where sx.tenant_id = p_tenant_id and sx.customer_id = c.id and coalesce(sx.status,'') not in ('void','cancelled')
          group by si.variant_id
          order by sum(si.line_total) desc
          limit 3
        ) tp
      ) as next_buy_products
    from public.customers c
    left join cust_sales cs on cs.customer_id = c.id
    left join cust_pay cp on cp.customer_id = c.id
    left join cust_ret cr on cr.customer_id = c.id
    where c.tenant_id = p_tenant_id
      and coalesce(c.is_walk_in, false) = false
      and coalesce(c.status, 'active') = 'active'
  ),
  ranked as (
    select
      s.*,
      least(100, greatest(0, round(
        (case when s.credit_limit > 0 and s.est_outstanding > s.credit_limit * 0.85 then 35
              when s.credit_limit > 0 and s.est_outstanding > s.credit_limit * 0.5 then 18 else 0 end)
        + (case when s.recency_days is null then 25
                when s.recency_days > greatest(45, s.avg_cadence_days * 2.0) then 40
                when s.recency_days > greatest(21, s.avg_cadence_days * 1.4) then 22 else 0 end)
        + (case when s.period_spend > 0 and (s.returns_period / s.period_spend) > 0.15 then 20 else 0 end)
      ))) as risk_score
    from scored s
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'customer_id', r.customer_id,
    'customer_name', r.customer_name,
    'tracking_code', r.tracking_code,
    'phone', r.phone,
    'credit_limit', r.credit_limit,
    'order_count', r.order_count,
    'period_spend', r.period_spend,
    'spend_30d', r.spend_30d,
    'last_sale_date', r.last_sale_date,
    'recency_days', r.recency_days,
    'avg_cadence_days', r.avg_cadence_days,
    'estimated_outstanding', r.est_outstanding,
    'returns_period', r.returns_period,
    'risk_score', r.risk_score,
    'risk_tier', case
      when r.risk_score >= 70 then 'critical'
      when r.risk_score >= 45 then 'high'
      when r.risk_score >= 25 then 'medium'
      else 'low'
    end,
    'predicted_next_buy_date', case
      when r.last_sale_date is not null then (r.last_sale_date + ceil(r.avg_cadence_days)::integer)
      else null
    end,
    'next_buy_recommendations', r.next_buy_products,
    'recommended_follow_up', case
      when r.risk_score >= 60 then 'Priority account check-in & receivables reconciliation'
      when r.recency_days is not null and r.recency_days >= r.avg_cadence_days then 'Send timely reorder nudge for top SKUs'
      else 'Maintain standard account cadence'
    end
  ) order by r.risk_score desc, r.period_spend desc), '[]'::jsonb)
  into v_customers
  from (select * from ranked order by risk_score desc, period_spend desc limit v_limit) r;

  return jsonb_build_object(
    'success', true,
    'tenant_id', p_tenant_id,
    'location_id', p_location_id,
    'days', v_days,
    'customer_count', jsonb_array_length(v_customers),
    'customers', v_customers,
    'generated_at', now()
  );
end;
$$;

-- ----------------------------------------------------------------------------
-- 4. Intelligent Purchase Planner
-- ----------------------------------------------------------------------------
create or replace function public.intelligent_purchase_planner_v860(
  p_tenant_id uuid,
  p_location_id uuid default null,
  p_horizon_days integer default 21,
  p_limit integer default 60
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_horizon integer := greatest(7, least(coalesce(p_horizon_days, 21), 120));
  v_limit integer := greatest(1, least(coalesce(p_limit, 60), 200));
  v_can_view_cost boolean := false;
  v_plan jsonb := '[]'::jsonb;
  v_total_budget numeric := 0;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');
    if not (
      private.erp_user_is_owner(p_tenant_id)
      or private.erp_has_permission(p_tenant_id, 'inventory.view')
      or private.erp_has_permission(p_tenant_id, 'purchases.view')
      or private.erp_has_permission(p_tenant_id, 'reports.view')
    ) then
      raise exception 'Inventory/purchase visibility permission required' using errcode = '42501';
    end if;
  end if;

  v_can_view_cost := (auth.uid() is null)
    or private.erp_user_is_owner(p_tenant_id)
    or private.erp_has_permission(p_tenant_id, 'inventory.view_cost')
    or private.erp_has_permission(p_tenant_id, 'inventory.manage')
    or private.erp_has_permission(p_tenant_id, 'purchases.manage');

  with stock_agg as (
    select
      lsb.variant_id,
      coalesce(sum(lsb.quantity - coalesce(lsb.reserved_quantity, 0)), 0) as available_qty,
      coalesce(sum(lsb.quantity), 0) as on_hand_qty
    from public.location_stock_balances lsb
    where lsb.tenant_id = p_tenant_id
      and (p_location_id is null or lsb.location_id = p_location_id)
      and private.erp_document_scope_allowed(p_tenant_id, lsb.location_id, p_location_id, 'view')
    group by lsb.variant_id
  ),
  sales_vel as (
    select
      si.variant_id,
      coalesce(sum(si.quantity), 0) / 30.0 as daily_velocity
    from public.sale_items si
    join public.sales s on s.id = si.sale_id
    left join public.document_origins o on o.tenant_id = s.tenant_id and o.entity_type = 'sale' and o.entity_id = s.id
    where s.tenant_id = p_tenant_id
      and s.sale_date >= current_date - 30
      and coalesce(s.status, '') not in ('void', 'cancelled')
      and (p_location_id is null or o.location_id = p_location_id)
      and private.erp_document_scope_allowed(p_tenant_id, o.location_id, p_location_id, 'view')
    group by si.variant_id
  ),
  open_po as (
    select
      poi.variant_id,
      coalesce(sum(greatest(0, poi.quantity - coalesce(poi.received_quantity, 0))), 0) as incoming_qty
    from public.purchase_order_items_v480 poi
    join public.purchase_orders_v480 po on po.id = poi.purchase_order_id
    where po.tenant_id = p_tenant_id
      and po.status in ('draft', 'submitted', 'approved', 'ordered', 'partially_received')
      and (p_location_id is null or po.location_id = p_location_id)
    group by poi.variant_id
  ),
  best_sup as (
    select distinct on (pi.variant_id)
      pi.variant_id,
      p.supplier_id,
      s.name as supplier_name,
      pi.unit_cost as last_unit_cost,
      p.purchase_date as last_purchase_date
    from public.purchase_items pi
    join public.purchases p on p.id = pi.purchase_id
    left join public.suppliers s on s.id = p.supplier_id
    where p.tenant_id = p_tenant_id
      and coalesce(p.status, '') not in ('void', 'cancelled')
      and p.supplier_id is not null
    order by pi.variant_id, p.purchase_date desc, pi.unit_cost asc
  ),
  candidates as (
    select
      pv.id as variant_id,
      p.name as product_name,
      pv.name as variant_name,
      pv.sku,
      coalesce(sa.on_hand_qty, 0) as on_hand_qty,
      coalesce(sa.available_qty, 0) as available_qty,
      coalesce(op.incoming_qty, 0) as incoming_qty,
      coalesce(pv.reorder_level, 0) as reorder_level,
      round(coalesce(sv.daily_velocity, 0), 3) as daily_velocity,
      case when coalesce(sv.daily_velocity, 0) > 0
        then round((coalesce(sa.available_qty, 0) + coalesce(op.incoming_qty, 0)) / sv.daily_velocity, 1)
        else null end as days_of_cover,
      greatest(
        coalesce(pv.reorder_level, 0) * 1.5,
        ceil(coalesce(sv.daily_velocity, 0) * v_horizon)
      ) as target_qty,
      coalesce(bs.last_unit_cost, pv.cost_price, 0) as est_unit_cost,
      bs.supplier_id,
      bs.supplier_name
    from public.product_variants pv
    join public.products p on p.id = pv.product_id
    left join stock_agg sa on sa.variant_id = pv.id
    left join sales_vel sv on sv.variant_id = pv.id
    left join open_po op on op.variant_id = pv.id
    left join best_sup bs on bs.variant_id = pv.id
    where pv.tenant_id = p_tenant_id
      and coalesce(pv.status, 'active') = 'active'
      and p.item_type <> 'service'
  ),
  needs as (
    select
      c.*,
      greatest(0, ceil(c.target_qty - (c.available_qty + c.incoming_qty))) as suggested_order_qty
    from candidates c
    where (c.available_qty + c.incoming_qty) <= greatest(c.reorder_level, c.daily_velocity * 7)
       or (c.available_qty <= 0 and c.reorder_level > 0)
  )
  select
    coalesce(jsonb_agg(jsonb_build_object(
      'variant_id', n.variant_id,
      'product_name', n.product_name,
      'variant_name', n.variant_name,
      'sku', n.sku,
      'on_hand_qty', n.on_hand_qty,
      'available_qty', n.available_qty,
      'incoming_qty', n.incoming_qty,
      'reorder_level', n.reorder_level,
      'daily_velocity', n.daily_velocity,
      'days_of_cover', n.days_of_cover,
      'suggested_order_qty', n.suggested_order_qty,
      'estimated_unit_cost', case when v_can_view_cost then round(n.est_unit_cost, 2) else null end,
      'estimated_order_cost', case when v_can_view_cost then round(n.suggested_order_qty * n.est_unit_cost, 2) else null end,
      'recommended_supplier_id', n.supplier_id,
      'recommended_supplier_name', n.supplier_name,
      'urgency', case
        when n.available_qty <= 0 then 'critical'
        when coalesce(n.days_of_cover, 99) <= 5 then 'high'
        else 'medium'
      end
    ) order by (n.available_qty <= 0) desc, coalesce(n.days_of_cover, 999) asc, n.suggested_order_qty desc), '[]'::jsonb),
    coalesce(sum(n.suggested_order_qty * n.est_unit_cost), 0)
  into v_plan, v_total_budget
  from (select * from needs order by (available_qty <= 0) desc, coalesce(days_of_cover, 999) asc limit v_limit) n;

  return jsonb_build_object(
    'success', true,
    'tenant_id', p_tenant_id,
    'location_id', p_location_id,
    'horizon_days', v_horizon,
    'can_view_cost', v_can_view_cost,
    'item_count', jsonb_array_length(v_plan),
    'total_estimated_budget', case when v_can_view_cost then round(v_total_budget, 2) else null end,
    'recommendations', v_plan,
    'generated_at', now()
  );
end;
$$;

-- ----------------------------------------------------------------------------
-- 5. Supplier Negotiation Assistant
-- ----------------------------------------------------------------------------
create or replace function public.supplier_negotiation_assistant_v860(
  p_tenant_id uuid,
  p_location_id uuid default null,
  p_supplier_id uuid default null,
  p_days integer default 180
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_days integer := greatest(30, least(coalesce(p_days, 180), 730));
  v_can_view_cost boolean := false;
  v_rows jsonb := '[]'::jsonb;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');
    if not (
      private.erp_user_is_owner(p_tenant_id)
      or private.erp_has_permission(p_tenant_id, 'purchases.view')
      or private.erp_has_permission(p_tenant_id, 'suppliers.view')
      or private.erp_has_permission(p_tenant_id, 'reports.view')
    ) then
      raise exception 'Supplier/purchasing visibility permission required' using errcode = '42501';
    end if;
  end if;

  v_can_view_cost := (auth.uid() is null)
    or private.erp_user_is_owner(p_tenant_id)
    or private.erp_has_permission(p_tenant_id, 'inventory.view_cost')
    or private.erp_has_permission(p_tenant_id, 'purchases.manage');

  with sup_spend as (
    select
      p.supplier_id,
      count(*) as purchase_count,
      coalesce(sum(p.grand_total), 0) as total_spend,
      max(p.purchase_date) as last_purchase_date
    from public.purchases p
    left join public.document_origins o on o.tenant_id = p.tenant_id and o.entity_type = 'purchase' and o.entity_id = p.id
    where p.tenant_id = p_tenant_id
      and p.purchase_date >= current_date - v_days
      and coalesce(p.status, '') not in ('void', 'cancelled')
      and (p_location_id is null or o.location_id = p_location_id)
      and private.erp_document_scope_allowed(p_tenant_id, o.location_id, p_location_id, 'view')
    group by p.supplier_id
  ),
  sup_ret as (
    select
      p.supplier_id,
      coalesce(sum(pr.grand_total), 0) as return_total
    from public.purchase_returns pr
    join public.purchases p on p.id = pr.purchase_id
    where pr.tenant_id = p_tenant_id and pr.return_date >= current_date - v_days
    group by p.supplier_id
  ),
  price_drift as (
    select
      p.supplier_id,
      count(*) filter (where coalesce(pi.unit_cost, 0) > coalesce(min_p.min_cost, pi.unit_cost) * 1.03) as items_above_min_cost,
      coalesce(avg(case when min_p.min_cost > 0 then ((pi.unit_cost - min_p.min_cost) / min_p.min_cost) * 100 else 0 end), 0) as avg_drift_pct
    from public.purchase_items pi
    join public.purchases p on p.id = pi.purchase_id
    left join (
      select pi2.variant_id, min(pi2.unit_cost) as min_cost
      from public.purchase_items pi2
      join public.purchases p2 on p2.id = pi2.purchase_id
      where p2.tenant_id = p_tenant_id and pi2.unit_cost > 0
      group by pi2.variant_id
    ) min_p on min_p.variant_id = pi.variant_id
    where p.tenant_id = p_tenant_id and p.purchase_date >= current_date - v_days
    group by p.supplier_id
  ),
  sup_ap as (
    select
      sle.supplier_id,
      coalesce(sum(sle.credit - sle.debit), 0) as payable_balance
    from public.supplier_ledger_entries_v484 sle
    where sle.tenant_id = p_tenant_id
    group by sle.supplier_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'supplier_id', s.id,
    'supplier_name', s.name,
    'tracking_code', s.tracking_code,
    'purchase_count', coalesce(ss.purchase_count, 0),
    'total_spend', case when v_can_view_cost then round(coalesce(ss.total_spend, 0), 2) else null end,
    'return_rate_pct', case when coalesce(ss.total_spend, 0) > 0
      then round((coalesce(sr.return_total, 0) / ss.total_spend) * 100, 2) else 0 end,
    'payable_balance', case when v_can_view_cost then round(greatest(0, coalesce(sa.payable_balance, 0)), 2) else null end,
    'items_above_market_min', coalesce(pd.items_above_min_cost, 0),
    'avg_price_drift_pct', round(coalesce(pd.avg_drift_pct, 0), 2),
    'target_discount_pct', round(least(10.0, greatest(2.0, coalesce(pd.avg_drift_pct, 0) * 0.7 + case when coalesce(ss.total_spend, 0) > 50000 then 2.5 else 1.0 end)), 1),
    'estimated_annual_savings', case when v_can_view_cost then round(coalesce(ss.total_spend, 0) * (365.0 / v_days) * (least(10.0, greatest(2.0, coalesce(pd.avg_drift_pct, 0) * 0.7 + 1.5)) / 100.0), 2) else null end,
    'last_purchase_date', ss.last_purchase_date,
    'negotiation_talking_points', jsonb_build_array(
      format('Consolidated %s orders worth %s over last %s days.',
        coalesce(ss.purchase_count, 0),
        case when v_can_view_cost then round(coalesce(ss.total_spend, 0), 2)::text else '[masked]' end,
        v_days),
      case when coalesce(pd.avg_drift_pct, 0) > 2
        then format('%s SKU line(s) priced above best observed rate (+%s%% drift); request rate match.', coalesce(pd.items_above_min_cost, 0), round(coalesce(pd.avg_drift_pct, 0), 1))
        else 'Request volume rebate or extended 15-day credit terms on recurring orders.' end
    )
  ) order by coalesce(ss.total_spend, 0) desc), '[]'::jsonb)
  into v_rows
  from public.suppliers s
  left join sup_spend ss on ss.supplier_id = s.id
  left join sup_ret sr on sr.supplier_id = s.id
  left join price_drift pd on pd.supplier_id = s.id
  left join sup_ap sa on sa.supplier_id = s.id
  where s.tenant_id = p_tenant_id
    and coalesce(s.status, 'active') = 'active'
    and (p_supplier_id is null or s.id = p_supplier_id)
    and (ss.supplier_id is not null or p_supplier_id is not null);

  return jsonb_build_object(
    'success', true,
    'tenant_id', p_tenant_id,
    'location_id', p_location_id,
    'days', v_days,
    'can_view_cost', v_can_view_cost,
    'suppliers', v_rows,
    'generated_at', now()
  );
end;
$$;

-- ----------------------------------------------------------------------------
-- 6. Material Yard, Crushed Aggregate & Fleet Intelligence
-- ----------------------------------------------------------------------------
create or replace function public.material_yard_intelligence_v860(
  p_tenant_id uuid,
  p_location_id uuid default null,
  p_days integer default 30
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_days integer := greatest(7, least(coalesce(p_days, 30), 365));
  v_can_view_cost boolean := false;
  v_total_loads bigint := 0;
  v_inbound_loads bigint := 0;
  v_outbound_loads bigint := 0;
  v_total_qty numeric := 0;
  v_weighbridge_loads bigint := 0;
  v_cft_loads bigint := 0;
  v_capacity_overrides bigint := 0;
  v_freight_total numeric := 0;
  v_extra_cost_total numeric := 0;
  v_vehicle_count bigint := 0;
  v_active_trips bigint := 0;
  v_top_materials jsonb := '[]'::jsonb;
  v_vehicle_stats jsonb := '[]'::jsonb;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');
  end if;

  v_can_view_cost := (auth.uid() is null)
    or private.erp_user_is_owner(p_tenant_id)
    or private.erp_has_permission(p_tenant_id, 'inventory.view_cost')
    or private.erp_has_permission(p_tenant_id, 'accounting.view')
    or private.erp_has_permission(p_tenant_id, 'reports.view');

  select
    count(*),
    count(*) filter (where al.direction = 'inbound'),
    count(*) filter (where al.direction = 'outbound'),
    coalesce(sum(coalesce(al.approved_billable_qty, al.quantity)), 0),
    count(*) filter (where coalesce(al.measurement_method, '') ilike '%weigh%'),
    count(*) filter (where coalesce(al.measurement_method, '') ilike '%cft%' or coalesce(al.calculated_cft, 0) > 0),
    count(*) filter (where coalesce(al.capacity_override, false) = true),
    coalesce(sum(al.freight_amount), 0)
  into v_total_loads, v_inbound_loads, v_outbound_loads, v_total_qty,
       v_weighbridge_loads, v_cft_loads, v_capacity_overrides, v_freight_total
  from public.aggregate_loads_v617 al
  where al.tenant_id = p_tenant_id
    and al.load_date >= current_date - v_days
    and coalesce(al.status, '') <> 'cancelled'
    and (p_location_id is null or al.location_id = p_location_id)
    and private.erp_document_scope_allowed(p_tenant_id, al.location_id, p_location_id, 'view');

  select coalesce(sum(mlc.amount), 0)
  into v_extra_cost_total
  from public.material_load_costs_v630 mlc
  join public.aggregate_loads_v617 al on al.id = mlc.load_id
  where mlc.tenant_id = p_tenant_id
    and al.load_date >= current_date - v_days
    and coalesce(mlc.status, '') <> 'cancelled'
    and (p_location_id is null or al.location_id = p_location_id);

  select count(*) into v_vehicle_count
  from public.service_vehicles sv
  where sv.tenant_id = p_tenant_id and sv.active = true
    and (p_location_id is null or sv.location_id is null or sv.location_id = p_location_id);

  select count(*) into v_active_trips
  from public.transport_logistics_trips tlt
  where tlt.tenant_id = p_tenant_id
    and tlt.status in ('planned', 'loading', 'dispatched', 'in_transit')
    and (p_location_id is null or tlt.from_location_id = p_location_id or tlt.to_location_id = p_location_id);

  select coalesce(jsonb_agg(jsonb_build_object(
    'material', m.product_name_snapshot,
    'unit_code', m.unit_code,
    'load_count', m.cnt,
    'total_quantity', round(m.qty, 2)
  )), '[]'::jsonb)
  into v_top_materials
  from (
    select
      coalesce(al.product_name_snapshot, 'Aggregate') as product_name_snapshot,
      coalesce(al.unit_code, 'TON') as unit_code,
      count(*) as cnt,
      sum(coalesce(al.approved_billable_qty, al.quantity)) as qty
    from public.aggregate_loads_v617 al
    where al.tenant_id = p_tenant_id
      and al.load_date >= current_date - v_days
      and coalesce(al.status, '') <> 'cancelled'
      and (p_location_id is null or al.location_id = p_location_id)
    group by 1, 2
    order by cnt desc, qty desc
    limit 10
  ) m;

  select coalesce(jsonb_agg(jsonb_build_object(
    'vehicle_id', v.id,
    'registration_number', v.registration_number,
    'vehicle_type', v.vehicle_type,
    'capacity', v.capacity,
    'capacity_unit', v.capacity_unit,
    'loads_period', v.load_cnt,
    'freight_amount', case when v_can_view_cost then round(v.freight_sum, 2) else null end
  )), '[]'::jsonb)
  into v_vehicle_stats
  from (
    select
      sv.id,
      sv.registration_number,
      sv.vehicle_type,
      sv.capacity,
      sv.capacity_unit,
      count(al.id) as load_cnt,
      coalesce(sum(al.freight_amount), 0) as freight_sum
    from public.service_vehicles sv
    left join public.aggregate_loads_v617 al
      on al.vehicle_id = sv.id and al.tenant_id = p_tenant_id and al.load_date >= current_date - v_days
    where sv.tenant_id = p_tenant_id and sv.active = true
      and (p_location_id is null or sv.location_id is null or sv.location_id = p_location_id)
    group by sv.id, sv.registration_number, sv.vehicle_type, sv.capacity, sv.capacity_unit
    order by load_cnt desc, sv.registration_number asc
    limit 20
  ) v;

  return jsonb_build_object(
    'success', true,
    'tenant_id', p_tenant_id,
    'location_id', p_location_id,
    'days', v_days,
    'can_view_cost', v_can_view_cost,
    'summary', jsonb_build_object(
      'total_loads', v_total_loads,
      'inbound_loads', v_inbound_loads,
      'outbound_loads', v_outbound_loads,
      'total_quantity', round(v_total_qty, 2),
      'weighbridge_loads', v_weighbridge_loads,
      'cft_estimated_loads', v_cft_loads,
      'capacity_overrides', v_capacity_overrides,
      'active_vehicles', v_vehicle_count,
      'active_trips', v_active_trips,
      'freight_total', case when v_can_view_cost then round(v_freight_total, 2) else null end,
      'additional_load_costs', case when v_can_view_cost then round(v_extra_cost_total, 2) else null end
    ),
    'top_materials', v_top_materials,
    'fleet_utilization', v_vehicle_stats,
    'measurement_transparency_note', 'Weighbridge quantities reflect scale-measured tonnage; CFT body measurements represent volumetric estimates.',
    'generated_at', now()
  );
end;
$$;

-- ----------------------------------------------------------------------------
-- 7. Opportunity Finder
-- ----------------------------------------------------------------------------
create or replace function public.opportunity_finder_v860(
  p_tenant_id uuid,
  p_location_id uuid default null,
  p_days integer default 60
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public', 'private', 'pg_temp'
as $$
declare
  v_days integer := greatest(14, least(coalesce(p_days, 60), 365));
  v_can_view_cost boolean := false;
  v_opps jsonb := '[]'::jsonb;
  v_row record;
begin
  if auth.uid() is not null and not private.erp_user_has_tenant_access(p_tenant_id) then
    raise exception 'Access denied' using errcode = '42501';
  end if;
  if auth.uid() is not null then
    perform private.erp_assert_location_access(p_tenant_id, p_location_id, 'view');
  end if;

  v_can_view_cost := (auth.uid() is null)
    or private.erp_user_is_owner(p_tenant_id)
    or private.erp_has_permission(p_tenant_id, 'inventory.view_cost')
    or private.erp_has_permission(p_tenant_id, 'reports.view');

  -- 1. High-margin slow movers (promote / bundle)
  for v_row in
    select
      pv.id as variant_id,
      p.name || ' - ' || pv.name as item_name,
      pv.selling_price,
      pv.cost_price,
      coalesce(sum(lsb.quantity), 0) as on_hand,
      case when pv.selling_price > 0 then round(((pv.selling_price - pv.cost_price) / pv.selling_price) * 100, 1) else 0 end as margin_pct
    from public.product_variants pv
    join public.products p on p.id = pv.product_id
    left join public.location_stock_balances lsb on lsb.variant_id = pv.id and lsb.tenant_id = p_tenant_id
      and (p_location_id is null or lsb.location_id = p_location_id)
    where pv.tenant_id = p_tenant_id
      and pv.selling_price > pv.cost_price * 1.25
      and coalesce(pv.status, 'active') = 'active'
    group by pv.id, p.name, pv.name, pv.selling_price, pv.cost_price
    having coalesce(sum(lsb.quantity), 0) > 2
    order by (pv.selling_price - pv.cost_price) * coalesce(sum(lsb.quantity), 0) desc
    limit 5
  loop
    v_opps := v_opps || jsonb_build_object(
      'opportunity_type', 'high_margin_stock_promotion',
      'title', format('Promote high-margin SKU: %s (%s%% margin)', v_row.item_name, case when v_can_view_cost then v_row.margin_pct::text else 'High' end),
      'entity_type', 'product_variant',
      'entity_id', v_row.variant_id,
      'estimated_upside', case when v_can_view_cost then round((v_row.selling_price - v_row.cost_price) * least(v_row.on_hand, 10), 2) else null end,
      'recommended_action_type', 'create_task',
      'action_payload', jsonb_build_object(
        'title', 'Run promotion bundle for ' || v_row.item_name,
        'entity_type', 'product_variant',
        'entity_id', v_row.variant_id
      )
    );
  end loop;

  -- 2. Re-engage dormant customers with historical spend
  for v_row in
    select
      c.id as customer_id,
      c.name as customer_name,
      coalesce(sum(s.grand_total), 0) as hist_spend,
      max(s.sale_date) as last_order
    from public.customers c
    join public.sales s on s.customer_id = c.id and s.tenant_id = p_tenant_id
    where c.tenant_id = p_tenant_id
      and coalesce(c.is_walk_in, false) = false
      and coalesce(s.status, '') not in ('void', 'cancelled')
    group by c.id, c.name
    having max(s.sale_date) < current_date - 21 and sum(s.grand_total) > 0
    order by hist_spend desc
    limit 5
  loop
    v_opps := v_opps || jsonb_build_object(
      'opportunity_type', 'reactivate_dormant_customer',
      'title', format('Re-engage %s (last order %s)', v_row.customer_name, v_row.last_order),
      'entity_type', 'customer',
      'entity_id', v_row.customer_id,
      'estimated_upside', round(v_row.hist_spend * 0.25, 2),
      'recommended_action_type', 'create_task',
      'action_payload', jsonb_build_object(
        'title', 'Follow up with dormant customer ' || v_row.customer_name,
        'entity_type', 'customer',
        'entity_id', v_row.customer_id
      )
    );
  end loop;

  return jsonb_build_object(
    'success', true,
    'tenant_id', p_tenant_id,
    'location_id', p_location_id,
    'days', v_days,
    'opportunity_count', jsonb_array_length(v_opps),
    'opportunities', v_opps,
    'generated_at', now()
  );
end;
$$;

-- ----------------------------------------------------------------------------
-- 8. Outbox Consumer Hook for Business Brain Read-Model Freshness
-- ----------------------------------------------------------------------------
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

  insert into public.thq_read_model_freshness (tenant_id, consumer_key, last_event_id, last_event_at, updated_at)
  values (v_ev.tenant_id, 'business_brain', v_ev.id, v_ev.created_at, now())
  on conflict (tenant_id, consumer_key) do update set
    last_event_id = excluded.last_event_id,
    last_event_at = excluded.last_event_at,
    updated_at = now();
end;
$$;

grant execute on function public.erp_monitor_rule_save_v860(uuid, text, text, text, text, numeric, text, uuid, text, integer, boolean) to authenticated, service_role;
grant execute on function public.erp_monitor_rules_list_v860(uuid, uuid) to authenticated, service_role;
grant execute on function public.erp_monitor_rules_run_v860(uuid, uuid) to authenticated, service_role;
grant execute on function public.erp_intelligence_action_prepare_v860(uuid, text, uuid, uuid, jsonb, text) to authenticated, service_role;
grant execute on function public.erp_intelligence_action_decide_v860(uuid, uuid, text, text) to authenticated, service_role;
grant execute on function public.erp_intelligence_action_execute_v860(uuid, uuid) to authenticated, service_role;
grant execute on function public.erp_intelligence_actions_list_v860(uuid, uuid, text, integer) to authenticated, service_role;
grant execute on function public.customer_intelligence_radar_v860(uuid, uuid, integer, integer) to authenticated, service_role;
grant execute on function public.intelligent_purchase_planner_v860(uuid, uuid, integer, integer) to authenticated, service_role;
grant execute on function public.supplier_negotiation_assistant_v860(uuid, uuid, uuid, integer) to authenticated, service_role;
grant execute on function public.material_yard_intelligence_v860(uuid, uuid, integer) to authenticated, service_role;
grant execute on function public.opportunity_finder_v860(uuid, uuid, integer) to authenticated, service_role;

insert into public.thq_schema_releases (migration_no, schema_version, release_name, notes)
values (
  741,
  'v8.7.1',
  'four_pillars_business_brain_v2_engines',
  'Release 2 (Workstream B): Proactive monitor rules, controlled intelligence action workflow, customer risk radar & next-buy, purchase planner, supplier negotiation assistant, material yard intelligence, opportunity finder, and outbox consumer hook.'
)
on conflict (migration_no) do update set
  schema_version = excluded.schema_version,
  release_name = excluded.release_name,
  applied_at = now(),
  notes = excluded.notes;

commit;
