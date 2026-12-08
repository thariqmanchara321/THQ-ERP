import 'package:flutter/material.dart';

import '../../models/client_session.dart';
import '../../services/operations_intelligence_service.dart';

class ThqBrainV2Panels extends StatefulWidget {
  final ClientSession session;
  final OperationsIntelligenceService service;
  final String? locationId;

  const ThqBrainV2Panels({
    super.key,
    required this.session,
    required this.service,
    this.locationId,
  });

  @override
  State<ThqBrainV2Panels> createState() => _ThqBrainV2PanelsState();
}

class _ThqBrainV2PanelsState extends State<ThqBrainV2Panels> {
  String _panel = 'radar'; // radar | planner | yard | monitors | actions
  bool _loading = true;
  String? _error;

  Map<String, dynamic> _radar = const {};
  Map<String, dynamic> _planner = const {};
  Map<String, dynamic> _negotiation = const {};
  Map<String, dynamic> _yard = const {};
  Map<String, dynamic> _opps = const {};
  List<Map<String, dynamic>> _monitors = const [];
  List<Map<String, dynamic>> _actions = const [];

  String get _tenantId => widget.session.business.id;
  bool get _canApprove =>
      widget.session.hasRole('owner') ||
      widget.session.hasPermission('reports.manage');

  @override
  void initState() {
    super.initState();
    _loadPanel();
  }

  Future<void> _loadPanel() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      switch (_panel) {
        case 'radar':
          final r = await widget.service.customerRadar(
            tenantId: _tenantId,
            locationId: widget.locationId,
          );
          if (mounted) setState(() => _radar = r);
        case 'planner':
          final res = await Future.wait([
            widget.service.purchasePlanner(
              tenantId: _tenantId,
              locationId: widget.locationId,
            ),
            widget.service.supplierNegotiation(
              tenantId: _tenantId,
              locationId: widget.locationId,
            ),
          ]);
          if (mounted) {
            setState(() {
              _planner = res[0];
              _negotiation = res[1];
            });
          }
        case 'yard':
          final res = await Future.wait([
            widget.service.materialYardIntelligence(
              tenantId: _tenantId,
              locationId: widget.locationId,
            ),
            widget.service.opportunityFinder(
              tenantId: _tenantId,
              locationId: widget.locationId,
            ),
          ]);
          if (mounted) {
            setState(() {
              _yard = res[0];
              _opps = res[1];
            });
          }
        case 'monitors':
          final r = await widget.service.monitorRulesList(
            tenantId: _tenantId,
            locationId: widget.locationId,
          );
          if (mounted) setState(() => _monitors = _list(r['rules']));
        case 'actions':
          final r = await widget.service.listIntelligenceActions(
            tenantId: _tenantId,
            locationId: widget.locationId,
          );
          if (mounted) setState(() => _actions = _list(r['actions']));
      }
    } catch (e) {
      if (mounted) _error = e.toString();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<Map<String, dynamic>> _list(dynamic raw) => (raw as List? ?? const [])
      .whereType<Map>()
      .map((e) => Map<String, dynamic>.from(e))
      .toList(growable: false);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            const items = <(String, String)>[
              ('radar', 'Customer Radar'),
              ('planner', 'Purchase & Supplier'),
              ('yard', 'Yard & Opportunities'),
              ('monitors', 'Monitors'),
              ('actions', 'Action Inbox'),
            ];
            if (constraints.maxWidth < 920) {
              return Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _panel,
                      isDense: true,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Intelligence Panel',
                        border: OutlineInputBorder(),
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                      ),
                      items: [
                        for (final item in items)
                          DropdownMenuItem(
                            value: item.$1,
                            child: Text(item.$2),
                          ),
                      ],
                      onChanged: (val) {
                        if (val == null || val == _panel) return;
                        setState(() => _panel = val);
                        _loadPanel();
                      },
                    ),
                  ),
                  const SizedBox(width: 6),
                  IconButton(
                    tooltip: 'Refresh',
                    onPressed: _loadPanel,
                    icon: const Icon(Icons.refresh, size: 18),
                  ),
                ],
              );
            }
            return Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SegmentedButton<String>(
                  segments: [
                    for (final item in items)
                      ButtonSegment(value: item.$1, label: Text(item.$2)),
                  ],
                  selected: {_panel},
                  onSelectionChanged: (s) {
                    setState(() => _panel = s.first);
                    _loadPanel();
                  },
                ),
                IconButton(
                  tooltip: 'Refresh',
                  onPressed: _loadPanel,
                  icon: const Icon(Icons.refresh, size: 18),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 12),
        if (_loading)
          const Center(
            child: Padding(
              padding: EdgeInsets.all(32),
              child: CircularProgressIndicator(),
            ),
          )
        else if (_error != null)
          Card(
            color: theme.colorScheme.errorContainer,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Icon(Icons.error_outline, color: theme.colorScheme.error),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _error!,
                      style: TextStyle(color: theme.colorScheme.onErrorContainer),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _loadPanel,
                    icon: const Icon(Icons.refresh, size: 16),
                    label: const Text('Retry'),
                  ),
                ],
              ),
            ),
          )
        else
          switch (_panel) {
            'radar' => _buildRadar(theme),
            'planner' => _buildPlanner(theme),
            'yard' => _buildYardOpps(theme),
            'monitors' => _buildMonitors(theme),
            _ => _buildActions(theme),
          },
      ],
    );
  }

  Widget _buildRadar(ThemeData theme) {
    final rows = _list(_radar['customers']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Customer Risk Radar & Next-Buy (${rows.length})',
          style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        for (final c in rows)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              title: Text(
                '${c['customer_name']} · Risk ${c['risk_score']}/100 (${c['risk_tier']})',
              ),
              subtitle: Text(
                '30d Spend ₹${c['spend_30d']} • Est. Due ₹${c['estimated_outstanding']} • ${c['recommended_follow_up']}',
              ),
              trailing: TextButton(
                onPressed: () async {
                  await widget.service.prepareIntelligenceAction(
                    tenantId: _tenantId,
                    actionType: 'create_task',
                    locationId: widget.locationId,
                    payload: {
                      'title': 'Follow up ${c['customer_name']}: ${c['recommended_follow_up']}',
                      'entity_type': 'customer',
                      'entity_id': c['customer_id'],
                    },
                    previewSummary: 'Customer Radar Follow-up for ${c['customer_name']}',
                  );
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Prepared follow-up task in Action Inbox.'),
                      ),
                    );
                  }
                },
                child: const Text('Prepare Task'),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildPlanner(ThemeData theme) {
    final items = _list(_planner['recommendations']);
    final sups = _list(_negotiation['suppliers']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Intelligent Purchase Planner (${items.length} SKUs)',
          style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 6),
        for (final p in items)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              title: Text('${p['product_name']} (${p['sku']}) — Order ${p['suggested_order_qty']}'),
              subtitle: Text(
                'Available: ${p['available_qty']} • Urgency: ${p['urgency']} • Supplier: ${p['recommended_supplier_name'] ?? 'Unassigned'}'
                '${p['estimated_order_cost'] != null ? ' • Est ₹${p['estimated_order_cost']}' : ''}',
              ),
              trailing: FilledButton(
                onPressed: () async {
                  await widget.service.prepareIntelligenceAction(
                    tenantId: _tenantId,
                    actionType: 'create_purchase_request',
                    locationId: widget.locationId,
                    payload: {
                      'title': 'Reorder ${p['product_name']} (${p['suggested_order_qty']})',
                      'variant_id': p['variant_id'],
                      'supplier_id': p['recommended_supplier_id'],
                      'quantity': p['suggested_order_qty'],
                    },
                    previewSummary: 'Draft PR for ${p['sku']} qty ${p['suggested_order_qty']}',
                  );
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Prepared draft Purchase Request in Action Inbox.'),
                      ),
                    );
                  }
                },
                child: const Text('Prepare PR'),
              ),
            ),
          ),
        const Divider(height: 24),
        Text(
          'Supplier Negotiation Assistant (${sups.length})',
          style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 6),
        for (final s in sups)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              title: Text(
                '${s['supplier_name']} · Target Discount ${s['target_discount_pct']}%',
              ),
              subtitle: Text(
                'Orders: ${s['purchase_count']} • Avg Price Drift: ${s['avg_price_drift_pct']}%'
                '${s['total_spend'] != null ? ' • Spend ₹${s['total_spend']}' : ''}',
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildYardOpps(ThemeData theme) {
    final ys = _yard['summary'] is Map
        ? Map<String, dynamic>.from(_yard['summary'] as Map)
        : const <String, dynamic>{};
    final opps = _list(_opps['opportunities']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Material Yard & Fleet Intelligence',
                  style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                Text(
                  'Loads (30d): ${ys['total_loads'] ?? 0} • Qty: ${ys['total_quantity'] ?? 0} • Weighbridge: ${ys['weighbridge_loads'] ?? 0} • CFT Estimated: ${ys['cft_estimated_loads'] ?? 0} • Active Vehicles: ${ys['active_vehicles'] ?? 0}',
                ),
                const SizedBox(height: 4),
                Text(
                  _yard['measurement_transparency_note']?.toString() ?? '',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          'Opportunity Finder (${opps.length})',
          style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 6),
        for (final o in opps)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              leading: const Icon(Icons.lightbulb_outline),
              title: Text(o['title']?.toString() ?? ''),
              subtitle: Text(
                '${o['opportunity_type']}${o['estimated_upside'] != null ? ' • Est. Upside ₹${o['estimated_upside']}' : ''}',
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildMonitors(ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Proactive Monitor Rules (${_monitors.length})',
                style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            FilledButton.icon(
              onPressed: () async {
                final res = await widget.service.runMonitorRules(
                  tenantId: _tenantId,
                  locationId: widget.locationId,
                );
                await _loadPanel();
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        'Evaluated monitor rules (${res['triggered_count'] ?? 0} newly triggered).',
                      ),
                    ),
                  );
                }
              },
              icon: const Icon(Icons.play_arrow, size: 16),
              label: const Text('Evaluate Now'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        for (final m in _monitors)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              title: Text('${m['title']} (${m['rule_code']})'),
              subtitle: Text(
                '${m['metric_key']} ${m['comparator']} ${m['threshold_value']} • Severity: ${m['severity']} • Cooldown ${m['cooldown_hours']}h',
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildActions(ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Controlled Action Execution Inbox (${_actions.length})',
          style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        for (final a in _actions)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              title: Text('${a['preview_summary'] ?? a['action_type']} (${a['status']})'),
              subtitle: Text('Required permission: ${a['required_permission']}'),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_canApprove && a['status'] == 'pending_approval')
                    TextButton(
                      onPressed: () async {
                        await widget.service.decideIntelligenceAction(
                          tenantId: _tenantId,
                          actionId: a['id'].toString(),
                          decision: 'approved',
                        );
                        await _loadPanel();
                      },
                      child: const Text('Approve'),
                    ),
                  if (_canApprove && a['status'] == 'approved')
                    FilledButton(
                      onPressed: () async {
                        await widget.service.executeIntelligenceAction(
                          tenantId: _tenantId,
                          actionId: a['id'].toString(),
                        );
                        await _loadPanel();
                      },
                      child: const Text('Execute'),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
