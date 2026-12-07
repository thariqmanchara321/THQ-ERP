-- ============================================================================
-- Migration: 20261202174500_fix_audit_workspace_journals_ambiguous_source_type.sql
-- Purpose: Fix DEF-006 in private.audit_workspace_v703('journals') where
--          unqualified parameter reference 'source_type' collided with column
--          journal_entries.source_type (42702: ambiguous column reference).
-- Schema release: #733 (v8.5.6)
-- ============================================================================

begin;

CREATE OR REPLACE FUNCTION private.audit_workspace_v703(t uuid, k text, f date, z date, loc uuid, q text, p_severity text, p_lifecycle text, sort_key text, descending boolean, page_offset integer, page_limit integer, source_type text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  tz text;
  lo timestamptz;
  hi timestamptz;
  raw jsonb;
  summary jsonb;
  totals jsonb;
  query_clean text;
begin
  perform private.audit_access_v703(t, loc);
  if f is null or z is null or page_offset is null or page_limit is null or f > z or page_offset < 0 or page_limit < 1 or page_limit > 200 then
    raise exception 'Invalid audit query' using errcode='22023';
  end if;
  if k not in ('findings', 'activity', 'accounts', 'journals') then
    raise exception 'Unknown audit view' using errcode='22023';
  end if;

  tz := coalesce((select timezone from public.tenant_settings where tenant_id = t), 'UTC');
  lo := f::timestamp at time zone tz;
  hi := (z + 1)::timestamp at time zone tz;
  query_clean := lower(trim(coalesce(q, '')));

  select jsonb_build_object(
    'high_risk', count(*) filter (where a.severity in ('high_risk', 'critical', 'high') and a.status in ('open', 'assigned', 'under_review', 'awaiting_info', 'escalated')),
    'needs_review', count(*) filter (where a.severity in ('needs_review', 'medium') and a.status in ('open', 'assigned', 'under_review', 'awaiting_info', 'escalated')),
    'open_attention', count(*) filter (where a.status in ('open', 'assigned', 'under_review', 'awaiting_info', 'escalated')),
    'unassigned', count(*) filter (where a.assigned_to is null and a.status in ('open', 'assigned', 'under_review', 'awaiting_info', 'escalated')),
    'overdue', count(*) filter (where a.due_date < current_date and a.status in ('open', 'assigned', 'under_review', 'awaiting_info', 'escalated')),
    'total_findings', count(*)
  ) into summary
  from public.audit_findings_v600 a
  where a.tenant_id = t and a.detected_at >= lo and a.detected_at < hi
    and private.reports_scope_v631(t, a.location_id, loc, 'view');

  if k = 'findings' then
    select coalesce(jsonb_agg(jsonb_build_object(
      'id', a.id,
      'finding_id', a.id,
      'date', a.detected_at,
      'reference', coalesce(a.entity_reference, e.entity_reference, 'N/A'),
      'title', a.title,
      'description', a.description,
      'severity', a.severity,
      'status', a.status,
      'priority', a.priority,
      'financial_exposure', a.financial_exposure,
      'risk_score', a.risk_score,
      'entity_type', a.entity_type,
      'entity_id', a.entity_id,
      'root_entity_type', e.root_entity_type,
      'root_entity_id', e.root_entity_id,
      'actor', e.actor_name,
      'location', b.name,
      'device', e.device_name,
      'rule', a.rule_code,
      'assigned_to', a.assigned_to,
      'assigned_name', coalesce(u.username, u.auth_email, 'Unassigned'),
      'due_date', a.due_date,
      'is_overdue', (a.due_date is not null and a.due_date < current_date and a.status not in ('resolved', 'dismissed')),
      'duplicate_group_id', a.duplicate_group_id,
      'is_duplicate', a.is_duplicate
    )), '[]'::jsonb) into raw
    from (
      select a.*
      from public.audit_findings_v600 a
      where a.tenant_id = t and a.detected_at >= lo and a.detected_at < hi
        and private.reports_scope_v631(t, a.location_id, loc, 'view')
        and (coalesce(p_severity, '') = '' or a.severity = p_severity or (p_severity = 'high_risk' and a.severity in ('high_risk', 'critical', 'high')))
        and (
          coalesce(p_lifecycle, '') = ''
          or (p_lifecycle = 'active' and a.status in ('open', 'assigned', 'under_review', 'awaiting_info', 'escalated'))
          or (p_lifecycle = 'unassigned' and a.assigned_to is null and a.status not in ('resolved', 'dismissed'))
          or (p_lifecycle = 'overdue' and a.due_date < current_date and a.status not in ('resolved', 'dismissed'))
          or a.status = p_lifecycle
        )
        and (
          query_clean = ''
          or lower(coalesce(a.title, '')) like '%' || query_clean || '%'
          or lower(coalesce(a.entity_reference, '')) like '%' || query_clean || '%'
          or lower(coalesce(a.rule_code, '')) like '%' || query_clean || '%'
        )
      order by
        case when sort_key = 'priority' and descending then case a.priority when 'critical' then 4 when 'high' then 3 when 'medium' then 2 else 1 end end desc,
        case when sort_key = 'priority' and not descending then case a.priority when 'critical' then 4 when 'high' then 3 when 'medium' then 2 else 1 end end asc,
        case when sort_key = 'financial_exposure' and descending then a.financial_exposure end desc,
        case when sort_key = 'financial_exposure' and not descending then a.financial_exposure end asc,
        case when sort_key = 'due_date' and descending then a.due_date end desc nulls last,
        case when sort_key = 'due_date' and not descending then a.due_date end asc nulls last,
        case when sort_key = 'date' and descending then a.detected_at end desc,
        case when sort_key = 'date' and not descending then a.detected_at end asc,
        a.id desc
      offset page_offset limit page_limit
    ) a
    left join public.transaction_story_events_v600 e on e.tenant_id = t and e.id = a.source_event_id
    left join public.business_locations b on b.tenant_id = t and b.id = a.location_id
    left join public.user_login_names u on u.user_id = a.assigned_to and u.tenant_id = t;

    return jsonb_build_object(
      'rows', raw,
      'total_rows', coalesce((summary->>'total_findings')::int, 0),
      'summary', summary,
      'snapshot_token', md5(format('%s:%s:%s:%s:%s', t, f, z, summary->>'total_findings', lo))
    );

  elsif k = 'activity' then
    select coalesce(jsonb_agg(jsonb_build_object(
      'id', e.id, 'date', e.event_time, 'reference', e.entity_reference,
      'title', initcap(replace(e.action, '_', ' ')),
      'entity_type', e.entity_type, 'entity_id', e.entity_id,
      'root_entity_type', e.root_entity_type, 'root_entity_id', e.root_entity_id,
      'actor', e.actor_name, 'location', b.name, 'device', e.device_name, 'reason', e.reason,
      'evidence_quality', case when coalesce((e.metadata->>'historical_reconstruction')::boolean, false) then 'Historical baseline' else 'Recorded event' end
    )), '[]'::jsonb) into raw
    from (
      select e.*
      from public.transaction_story_events_v600 e
      where e.tenant_id = t and e.event_time >= lo and e.event_time < hi
        and private.reports_scope_v631(t, e.location_id, loc, 'view')
        and (query_clean = '' or lower(coalesce(e.entity_reference, '')) like '%' || query_clean || '%' or lower(coalesce(e.action, '')) like '%' || query_clean || '%')
      order by e.event_time desc
      offset page_offset limit page_limit
    ) e
    left join public.business_locations b on b.tenant_id = t and b.id = e.location_id;

    return jsonb_build_object(
      'rows', raw,
      'total_rows', coalesce((select count(*) from public.transaction_story_events_v600 e where e.tenant_id = t and e.event_time >= lo and e.event_time < hi and private.reports_scope_v631(t, e.location_id, loc, 'view')), 0),
      'summary', summary,
      'snapshot_token', md5(format('act:%s:%s:%s', t, f, z))
    );

  elsif k = 'accounts' then
    select coalesce(jsonb_agg(jsonb_build_object(
      'id', x.account_id, 'account_id', x.account_id, 'date', z, 'reference', x.account_code,
      'account_code', x.account_code, 'account_name', x.account_name, 'account_type', x.account_type,
      'debit', x.period_debit, 'credit', x.period_credit, 'balance', x.period_balance
    )), '[]'::jsonb) into raw
    from (
      select a.id as account_id, a.code as account_code, a.name as account_name, a.account_type as account_type,
             coalesce(sum(l.debit), 0) as period_debit,
             coalesce(sum(l.credit), 0) as period_credit,
             coalesce(sum(l.debit), 0) - coalesce(sum(l.credit), 0) as period_balance
      from public.accounting_accounts a
      left join public.journal_lines l on l.account_id = a.id
      left join public.journal_entries j on j.id = l.journal_entry_id and j.tenant_id = t and j.entry_date between f and z and j.status in ('posted', 'reversed')
      where a.tenant_id = t
        and (query_clean = '' or lower(coalesce(a.name, '')) like '%' || query_clean || '%' or lower(coalesce(a.code, '')) like '%' || query_clean || '%')
      group by a.id, a.code, a.name, a.account_type
      order by a.code asc
      offset page_offset limit page_limit
    ) x;

    select jsonb_build_object(
      'total_debit', coalesce(sum(l.debit), 0),
      'total_credit', coalesce(sum(l.credit), 0),
      'difference', coalesce(sum(l.debit), 0) - coalesce(sum(l.credit), 0)
    ) into totals
    from public.journal_lines l
    join public.journal_entries j on j.id = l.journal_entry_id and j.tenant_id = t and j.entry_date between f and z and j.status in ('posted', 'reversed');

    return jsonb_build_object(
      'rows', raw,
      'total_rows', (select count(*) from public.accounting_accounts a where a.tenant_id = t),
      'account_totals', totals,
      'snapshot_token', md5(format('acc:%s:%s:%s', t, f, z))
    );

  elsif k = 'journals' then
    select coalesce(jsonb_agg(jsonb_build_object(
      'id', j.id, 'journal_id', j.id, 'date', j.entry_date, 'reference', j.entry_number,
      'party', j.party_name, 'amount', j.total_amount,
      'balance_status', case when abs(j.debit_sum - j.credit_sum) <= 0.005 then 'Balanced' else 'Unbalanced' end,
      'status', j.status, 'source_type', j.source_type, 'source_id', j.source_id
    )), '[]'::jsonb) into raw
    from (
      select j.id, j.entry_date, j.entry_number, j.status, j.source_type, j.source_id,
             (select l.party_type from public.journal_lines l where l.journal_entry_id = j.id limit 1) as party_name,
             coalesce(sum(l.debit), 0) as total_amount,
             coalesce(sum(l.debit), 0) as debit_sum,
             coalesce(sum(l.credit), 0) as credit_sum
      from public.journal_entries j
      left join public.journal_lines l on l.journal_entry_id = j.id
      where j.tenant_id = t and j.entry_date between f and z
        and (audit_workspace_v703.source_type is null or trim(audit_workspace_v703.source_type) = '' or j.source_type = audit_workspace_v703.source_type)
        and (query_clean = '' or lower(coalesce(j.entry_number, '')) like '%' || query_clean || '%')
      group by j.id, j.entry_date, j.entry_number, j.status, j.source_type, j.source_id
      order by j.entry_date desc, j.entry_number desc
      offset page_offset limit page_limit
    ) j;

    return jsonb_build_object(
      'rows', raw,
      'total_rows', (select count(*) from public.journal_entries j where j.tenant_id = t and j.entry_date between f and z and (audit_workspace_v703.source_type is null or trim(audit_workspace_v703.source_type) = '' or j.source_type = audit_workspace_v703.source_type)),
      'snapshot_token', md5(format('jrn:%s:%s:%s', t, f, z))
    );
  end if;

  return jsonb_build_object('rows', '[]'::jsonb, 'total_rows', 0);
end;
$function$
;

insert into public.thq_schema_releases (migration_no, schema_version, release_name, notes)
values (
  733,
  'v8.5.6',
  'fix_audit_workspace_journals_ambiguous_source_type',
  'Qualify audit_workspace_v703.source_type in journals view to resolve 42702 ambiguous column error.'
)
on conflict (migration_no) do update set
  schema_version = excluded.schema_version,
  release_name = excluded.release_name,
  notes = excluded.notes;

commit;
