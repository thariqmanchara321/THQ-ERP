import 'package:flutter/material.dart';

import '../../models/client_session.dart';
import '../../services/global_search_service.dart';
import '../../services/operations_intelligence_service.dart';

class ThqBusinessDnaExplorer extends StatefulWidget {
  final ClientSession session;
  final OperationsIntelligenceService service;
  final String? locationId;
  final String? initialEntityType;
  final String? initialEntityId;
  final String? initialEntityTitle;

  const ThqBusinessDnaExplorer({
    super.key,
    required this.session,
    required this.service,
    this.locationId,
    this.initialEntityType,
    this.initialEntityId,
    this.initialEntityTitle,
  });

  @override
  State<ThqBusinessDnaExplorer> createState() => _ThqBusinessDnaExplorerState();
}

class _ThqBusinessDnaExplorerState extends State<ThqBusinessDnaExplorer> {
  final _searchService = GlobalSearchService();
  final _searchCtrl = TextEditingController();

  String _subView = 'graph'; // graph | detective
  String? _entityType;
  String? _entityId;
  String? _entityTitle;

  bool _loadingEntity = false;
  bool _loadingDetective = false;
  String? _error;

  List<GlobalSearchResult> _pickerResults = const [];
  Map<String, dynamic> _profile = const {};
  Map<String, dynamic> _graph = const {};
  Map<String, dynamic> _lineage = const {};
  List<Map<String, dynamic>> _detectiveIssues = const [];

  String get _tenantId => widget.session.business.id;

  @override
  void initState() {
    super.initState();
    _entityType = widget.initialEntityType;
    _entityId = widget.initialEntityId;
    _entityTitle = widget.initialEntityTitle;
    if (_entityType != null && _entityId != null) {
      _loadEntityDna(_entityType!, _entityId!, title: _entityTitle);
    }
    _loadDetective(scanFirst: false);
  }

  @override
  void didUpdateWidget(ThqBusinessDnaExplorer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialEntityId != null &&
        widget.initialEntityId != oldWidget.initialEntityId &&
        widget.initialEntityType != null) {
      _loadEntityDna(
        widget.initialEntityType!,
        widget.initialEntityId!,
        title: widget.initialEntityTitle,
      );
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _searchEntities(String query) async {
    if (query.trim().isEmpty) {
      if (mounted) setState(() => _pickerResults = const []);
      return;
    }
    try {
      final res = await _searchService.search(
        tenantId: _tenantId,
        query: query,
        locationId: widget.locationId,
        entityTypes: const [
          'customer',
          'product',
          'supplier',
          'sale',
          'purchase',
          'staff',
          'material_load',
          'warehouse_node',
        ],
        limit: 12,
      );
      if (mounted) setState(() => _pickerResults = res);
    } catch (_) {}
  }

  Future<void> _loadEntityDna(
    String type,
    String id, {
    String? title,
  }) async {
    setState(() {
      _entityType = type;
      _entityId = id;
      _entityTitle = title;
      _loadingEntity = true;
      _error = null;
      _pickerResults = const [];
    });
    try {
      final res = await Future.wait([
        widget.service.dnaEntityProfile(
          tenantId: _tenantId,
          entityType: type,
          entityId: id,
          locationId: widget.locationId,
        ),
        widget.service.dnaRelationshipGraph(
          tenantId: _tenantId,
          entityType: type,
          entityId: id,
          locationId: widget.locationId,
          depth: 2,
        ),
        widget.service.dnaTransactionLineage(
          tenantId: _tenantId,
          entityType: type,
          entityId: id,
          locationId: widget.locationId,
        ),
      ]);
      if (!mounted) return;
      setState(() {
        _profile = res[0];
        _graph = res[1];
        _lineage = res[2];
        _loadingEntity = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loadingEntity = false;
        });
      }
    }
  }

  Future<void> _loadDetective({required bool scanFirst}) async {
    setState(() => _loadingDetective = true);
    try {
      if (scanFirst) {
        await widget.service.dnaDetectiveScan(
          tenantId: _tenantId,
          locationId: widget.locationId,
        );
      }
      final listRes = await widget.service.dnaDetectiveList(
        tenantId: _tenantId,
        locationId: widget.locationId,
        status: 'open',
      );
      if (!mounted) return;
      final rows = (listRes['issues'] as List? ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(growable: false);
      setState(() {
        _detectiveIssues = rows;
        _loadingDetective = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loadingDetective = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final searchWidth = constraints.maxWidth < 520
                ? constraints.maxWidth
                : 340.0;
            return Wrap(
              spacing: 10,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(
                      value: 'graph',
                      icon: Icon(Icons.hub_outlined, size: 16),
                      label: Text('Entity DNA & Graph'),
                    ),
                    ButtonSegment(
                      value: 'detective',
                      icon: Icon(Icons.manage_search_outlined, size: 16),
                      label: Text('Data Quality Detective'),
                    ),
                  ],
                  selected: {_subView},
                  onSelectionChanged: (s) => setState(() => _subView = s.first),
                ),
                SizedBox(
                  width: searchWidth,
                  child: TextField(
                    controller: _searchCtrl,
                    onSubmitted: _searchEntities,
                    decoration: InputDecoration(
                      isDense: true,
                      hintText:
                          'Pick any Customer, Product, Supplier, Invoice, SKU, Staff...',
                      prefixIcon: const Icon(Icons.search, size: 17),
                      suffixIcon: IconButton(
                        tooltip: 'Search Entities',
                        icon: const Icon(Icons.arrow_forward, size: 16),
                        onPressed: () => _searchEntities(_searchCtrl.text),
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                ),
                if (_subView == 'detective')
                  FilledButton.icon(
                    onPressed: _loadingDetective
                        ? null
                        : () => _loadDetective(scanFirst: true),
                    icon: const Icon(Icons.radar, size: 16),
                    label: const Text('Run Detective Scan'),
                  ),
              ],
            );
          },
        ),
        if (_pickerResults.isNotEmpty) ...[
          const SizedBox(height: 8),
          Card(
            child: Column(
              children: [
                for (final r in _pickerResults)
                  ListTile(
                    dense: true,
                    title: Text(r.title),
                    subtitle: Text('${r.entityType} • ${r.subtitle}'),
                    trailing: const Text('Inspect DNA'),
                    onTap: () => _loadEntityDna(
                      r.entityType,
                      r.entityId,
                      title: r.title,
                    ),
                  ),
              ],
            ),
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: 10),
          Card(
            color: theme.colorScheme.errorContainer,
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Row(
                children: [
                  Icon(Icons.error_outline, color: theme.colorScheme.error),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _error!,
                      style: TextStyle(color: theme.colorScheme.onErrorContainer),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () => _subView == 'detective'
                        ? _loadDetective(scanFirst: false)
                        : _searchEntities(_searchCtrl.text),
                    icon: const Icon(Icons.refresh, size: 16),
                    label: const Text('Retry'),
                  ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 12),
        if (_subView == 'detective')
          _buildDetectiveSection(theme)
        else if (_loadingEntity)
          const Center(
            child: Padding(
              padding: EdgeInsets.all(32),
              child: CircularProgressIndicator(),
            ),
          )
        else if (_entityId == null)
          _buildEmptyEntityPrompt(theme)
        else
          _buildEntityDnaBody(theme),
      ],
    );
  }

  Widget _buildEmptyEntityPrompt(ThemeData theme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'THQ Business DNA — Connected Entity Network',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            const Text(
              'Search any Customer, Product, Supplier, Invoice, Purchase, Employee, or Warehouse Bin above (or press "DNA" inside Ctrl+K Universal Search) to inspect its relationship graph, permissions-aware profile, and transaction lineage.',
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEntityDnaBody(ThemeData theme) {
    final nodes = (_graph['nodes'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList(growable: false);
    final edges = (_graph['edges'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList(growable: false);
    final timeline = (_lineage['timeline'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList(growable: false);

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
                  '${(_entityType ?? '').toUpperCase()}: ${_profile['title'] ?? _entityTitle ?? _entityId}',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 10,
                  runSpacing: 6,
                  children: [
                    if (_profile['metrics'] is Map)
                      for (final e
                          in (_profile['metrics'] as Map).entries)
                        Chip(
                          visualDensity: VisualDensity.compact,
                          label: Text('${e.key}: ${e.value ?? '[Masked]'}'),
                        ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) {
            final graphCard = Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Relationship Graph (${nodes.length} nodes, ${edges.length} links)',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    for (final n in nodes.take(18))
                      ListTile(
                        dense: true,
                        leading: const Icon(Icons.hub_outlined, size: 16),
                        title: Text(
                          '${n['label'] ?? n['entity_ref'] ?? n['entity_id']}',
                        ),
                        subtitle: Text('${n['entity_type']}'),
                        trailing: n['entity_id']?.toString() == _entityId
                            ? const Chip(label: Text('Focus'))
                            : TextButton(
                                onPressed: () => _loadEntityDna(
                                  n['entity_type'].toString(),
                                  n['entity_id'].toString(),
                                  title: n['label']?.toString(),
                                ),
                                child: const Text('Focus'),
                              ),
                      ),
                  ],
                ),
              ),
            );
            final lineageCard = Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Transaction Lineage (${timeline.length} events)',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (timeline.isEmpty)
                      const Text('No linked lineage steps found yet.')
                    else
                      for (final step in timeline.take(20))
                        ListTile(
                          dense: true,
                          leading: const Icon(Icons.timeline, size: 16),
                          title: Text(
                            '${step['relation_type'] ?? step['entity_type']} · ${step['entity_ref'] ?? step['label'] ?? ''}',
                          ),
                          subtitle: Text(
                            '${step['doc_date'] ?? ''} ${step['amount'] != null ? '• ₹${step['amount']}' : ''}',
                          ),
                        ),
                  ],
                ),
              ),
            );
            if (constraints.maxWidth < 760) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  graphCard,
                  const SizedBox(height: 12),
                  lineageCard,
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: graphCard),
                const SizedBox(width: 12),
                Expanded(child: lineageCard),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _buildDetectiveSection(ThemeData theme) {
    if (_loadingDetective) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: CircularProgressIndicator(),
        ),
      );
    }
    if (_detectiveIssues.isEmpty) {
      return const Card(
        child: Padding(
          padding: EdgeInsets.all(18),
          child: Text('No open data quality issues detected in this scope.'),
        ),
      );
    }
    return Column(
      children: [
        for (final issue in _detectiveIssues)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              leading: const Icon(Icons.bug_report_outlined),
              title: Text(issue['title']?.toString() ?? ''),
              subtitle: Text(
                '${issue['severity']} • ${issue['issue_code']} • ${issue['description'] ?? ''}',
              ),
              trailing: FilledButton(
                onPressed: () async {
                  await widget.service.dnaDetectiveCreateTask(
                    tenantId: _tenantId,
                    issueId: issue['id'].toString(),
                  );
                  await _loadDetective(scanFirst: false);
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text(
                          'Created Business Task from Data Detective finding.',
                        ),
                      ),
                    );
                  }
                },
                child: const Text('Create Task'),
              ),
            ),
          ),
      ],
    );
  }
}
