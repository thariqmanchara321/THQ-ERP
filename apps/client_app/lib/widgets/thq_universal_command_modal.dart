import 'dart:async';

import 'package:flutter/material.dart';
import 'package:thq_ui/thq_ui.dart';

import '../models/client_session.dart';
import '../screens/loan_screen.dart';
import '../screens/product_detail_screen.dart';
import '../screens/purchase_detail_screen.dart';
import '../screens/sale_detail_screen.dart';
import '../services/client_navigation_scope.dart';
import '../services/global_search_service.dart';
import '../services/location_scope_service.dart';
import '../services/operations_intelligence_service.dart';

enum ThqCommandMode { search, ask, command }

class ThqUniversalCommandModal extends StatefulWidget {
  final ClientSession session;
  final String initialQuery;
  final String? contextModule;
  final void Function(String moduleKey, {int? tabIndex, dynamic args})?
  onNavigateInShell;

  const ThqUniversalCommandModal({
    super.key,
    required this.session,
    this.initialQuery = '',
    this.contextModule,
    this.onNavigateInShell,
  });

  static Future<void> show(
    BuildContext context, {
    required ClientSession session,
    String initialQuery = '',
    String? contextModule,
    void Function(String moduleKey, {int? tabIndex, dynamic args})?
    onNavigateInShell,
  }) {
    return showDialog<void>(
      context: context,
      barrierColor: Colors.black54,
      builder: (_) => Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 880, maxHeight: 680),
          child: ThqUniversalCommandModal(
            session: session,
            initialQuery: initialQuery,
            contextModule: contextModule,
            onNavigateInShell: onNavigateInShell,
          ),
        ),
      ),
    );
  }

  @override
  State<ThqUniversalCommandModal> createState() =>
      _ThqUniversalCommandModalState();
}

class _ThqUniversalCommandModalState extends State<ThqUniversalCommandModal> {
  final _service = GlobalSearchService();
  final _oiService = OperationsIntelligenceService();
  late final TextEditingController _controller;
  final _focusNode = FocusNode();

  ThqCommandMode _mode = ThqCommandMode.search;
  Timer? _debounce;
  bool _loading = false;
  String? _error;
  String? _typeFilter;

  List<GlobalSearchResult> _results = const [];
  List<Map<String, dynamic>> _history = const [];
  List<Map<String, dynamic>> _saved = const [];

  final List<_AskTurn> _askTurns = [];
  Map<String, dynamic>? _preparedCommand;
  bool _executingCommand = false;

  String? get _locationId => LocationScopeService.selectedLocationId.value;
  String get _tenantId => widget.session.business.id;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialQuery);
    _loadSidebarData();
    if (widget.initialQuery.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _runSearch());
    } else {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _focusNode.requestFocus(),
      );
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _loadSidebarData() async {
    try {
      final hist = await _service.recentHistory(tenantId: _tenantId);
      final saved = await _service.savedQueries(tenantId: _tenantId);
      if (mounted) {
        setState(() {
          _history = hist;
          _saved = saved;
        });
      }
    } catch (_) {}
  }

  void _onQueryChanged(String value) {
    if (_mode != ThqCommandMode.search) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 220), _runSearch);
  }

  Future<void> _submit() async {
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    switch (_mode) {
      case ThqCommandMode.search:
        await _runSearch();
      case ThqCommandMode.ask:
        await _runAsk(text);
      case ThqCommandMode.command:
        await _runPrepareCommand(text);
    }
  }

  Future<void> _runSearch() async {
    final q = _controller.text.trim();
    if (q.isEmpty) {
      if (mounted) setState(() => _results = const []);
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final rows = await _service.search(
        tenantId: _tenantId,
        query: q,
        locationId: _locationId,
        entityTypes: _typeFilter == null ? null : [_typeFilter!],
      );
      if (mounted) setState(() => _results = rows);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _runAsk(String question) async {
    setState(() {
      _loading = true;
      _error = null;
      _controller.clear();
    });
    try {
      final historyPayload = _askTurns
          .map((t) => {'question': t.question, 'intent': t.response.intent})
          .toList(growable: false);
      final res = await _service.ask(
        tenantId: _tenantId,
        question: question,
        locationId: _locationId,
        contextModule: widget.contextModule,
        history: historyPayload,
      );
      if (mounted) {
        setState(() {
          _askTurns.add(_AskTurn(question: question, response: res));
        });
      }
      await _loadSidebarData();
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _runPrepareCommand(String cmdText) async {
    setState(() {
      _loading = true;
      _error = null;
      _preparedCommand = null;
    });
    try {
      final res = await _service.prepareCommand(
        tenantId: _tenantId,
        commandText: cmdText,
        locationId: _locationId,
        context: {'module_key': widget.contextModule},
      );
      if (mounted) setState(() => _preparedCommand = res);
      await _loadSidebarData();
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _executePreparedCommand() async {
    final cmd = _preparedCommand;
    if (cmd == null || _executingCommand) return;
    final kind = cmd['command_kind']?.toString() ?? '';
    if (kind == 'navigate') {
      final mod = cmd['module_key']?.toString() ?? 'dashboard';
      Navigator.of(context).pop();
      _navigateModule(mod);
      return;
    }
    if (kind == 'run_scan') {
      Navigator.of(context).pop();
      _navigateModule(
        'operations_intelligence',
        args: {'openSubFeature': cmd['module_key']},
      );
      return;
    }
    if (kind == 'prepare_action') {
      setState(() => _executingCommand = true);
      try {
        final actionType = cmd['action_type']?.toString() ?? 'create_task';
        final payload = cmd['action_payload'] is Map
            ? Map<String, dynamic>.from(cmd['action_payload'] as Map)
            : <String, dynamic>{};
        final prep = await _oiService.prepareIntelligenceAction(
          tenantId: _tenantId,
          actionType: actionType,
          locationId: _locationId,
          payload: payload,
          previewSummary: cmd['preview']?.toString() ?? '',
        );
        final actionObj = prep['action'] as Map<String, dynamic>?;
        final actionId = actionObj?['id']?.toString();
        if (actionId != null &&
            (widget.session.hasRole('owner') ||
                widget.session.hasPermission('reports.manage'))) {
          await _oiService.decideIntelligenceAction(
            tenantId: _tenantId,
            actionId: actionId,
            decision: 'approved',
            note: 'Confirmed via Universal Command',
          );
          await _oiService.executeIntelligenceAction(
            tenantId: _tenantId,
            actionId: actionId,
          );
          if (mounted) {
            ThqNotify.showSnackBar(
              context,
              SnackBar(content: Text('Executed command: $actionType')),
            );
            setState(() => _preparedCommand = null);
          }
        } else if (mounted) {
          ThqNotify.showSnackBar(
            context,
            const SnackBar(
              content: Text('Prepared action submitted for approval.'),
            ),
          );
          setState(() => _preparedCommand = null);
        }
      } catch (e) {
        if (mounted) setState(() => _error = e.toString());
      } finally {
        if (mounted) setState(() => _executingCommand = false);
      }
    }
  }

  void _navigateModule(String moduleKey, {int? tabIndex, dynamic args}) {
    if (widget.onNavigateInShell != null) {
      widget.onNavigateInShell!(moduleKey, tabIndex: tabIndex, args: args);
      return;
    }
    ClientNavigationScope.navigate(
      context,
      moduleKey,
      tabIndex: tabIndex,
      args: args,
    );
  }

  Future<void> _openResult(
    GlobalSearchResult item, {
    bool openDna = false,
  }) async {
    if (openDna) {
      Navigator.of(context).pop();
      _navigateModule(
        'operations_intelligence',
        args: {
          'initialView': 'business_dna',
          'entityType': item.entityType,
          'entityId': item.entityId,
          'entityTitle': item.title,
        },
      );
      return;
    }

    switch (item.entityType) {
      case 'product':
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => ProductDetailScreen(
              session: widget.session,
              variantId: item.entityId,
            ),
          ),
        );
      case 'sale':
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) =>
                SaleDetailScreen(session: widget.session, saleId: item.entityId),
          ),
        );
      case 'purchase':
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => PurchaseDetailScreen(
              session: widget.session,
              purchaseId: item.entityId,
            ),
          ),
        );
      case 'loan':
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => LoanScreen(
              session: widget.session,
              initialLoanId: item.entityId,
            ),
          ),
        );
      case 'warehouse_node':
        Navigator.of(context).pop();
        _navigateModule(
          'visual_inventory',
          args: {'focusNodeId': item.entityId},
        );
      case 'insight':
        Navigator.of(context).pop();
        _navigateModule(
          'operations_intelligence',
          args: {'focusInsightId': item.entityId},
        );
      case 'screen':
      case 'report':
        Navigator.of(context).pop();
        _navigateModule(
          item.moduleKey.isEmpty ? item.publicId : item.moduleKey,
        );
      default:
        if (item.moduleKey.isNotEmpty) {
          Navigator.of(context).pop();
          _navigateModule(
            item.moduleKey,
            args: {'entityId': item.entityId, 'entityType': item.entityType},
          );
        }
    }
  }

  Future<void> _saveCurrentQuery() async {
    final q = _controller.text.trim();
    if (q.isEmpty) return;
    await _service.saveQuery(
      tenantId: _tenantId,
      label: q.length > 32 ? '${q.substring(0, 32)}...' : q,
      queryText: q,
      mode: _mode.name,
    );
    await _loadSidebarData();
    if (mounted) {
      ThqNotify.showSnackBar(
        context,
        const SnackBar(content: Text('Saved query shortcut.')),
      );
    }
  }

  IconData _iconFor(String type) => switch (type) {
    'product' => Icons.inventory_2_outlined,
    'customer' => Icons.person_outline,
    'supplier' => Icons.local_shipping_outlined,
    'sale' => Icons.receipt_long_outlined,
    'purchase' || 'purchase_order' || 'goods_receipt' || 'purchase_invoice' =>
      Icons.shopping_cart_outlined,
    'account' => Icons.account_balance_outlined,
    'warehouse_node' => Icons.grid_on_outlined,
    'material_load' => Icons.landscape_outlined,
    'staff' => Icons.badge_outlined,
    'task' => Icons.task_alt_outlined,
    'screen' => Icons.open_in_browser_outlined,
    'report' => Icons.insights_outlined,
    _ => Icons.search,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 12, 10),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: theme.dividerColor)),
            color: scheme.surface,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        SegmentedButton<ThqCommandMode>(
                          segments: const [
                            ButtonSegment(
                              value: ThqCommandMode.search,
                              icon: Icon(Icons.search, size: 16),
                              label: Text('Search'),
                            ),
                            ButtonSegment(
                              value: ThqCommandMode.ask,
                              icon: Icon(Icons.auto_awesome_outlined, size: 16),
                              label: Text('Ask'),
                            ),
                            ButtonSegment(
                              value: ThqCommandMode.command,
                              icon: Icon(Icons.terminal_outlined, size: 16),
                              label: Text('Command'),
                            ),
                          ],
                          selected: {_mode},
                          onSelectionChanged: (s) {
                            setState(() {
                              _mode = s.first;
                              _error = null;
                            });
                          },
                        ),
                        if (widget.contextModule != null)
                          Chip(
                            visualDensity: VisualDensity.compact,
                            avatar: const Icon(Icons.layers_outlined, size: 14),
                            label: Text(
                              widget.contextModule!,
                              style: const TextStyle(fontSize: 11),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  if (_controller.text.trim().isNotEmpty)
                    IconButton(
                      tooltip: 'Save query',
                      onPressed: _saveCurrentQuery,
                      icon: const Icon(Icons.bookmark_add_outlined, size: 18),
                    ),
                  IconButton(
                    tooltip: 'Voice command hook',
                    onPressed: () {
                      ThqNotify.showSnackBar(
                        context,
                        const SnackBar(
                          content: Text(
                            'Voice dictation uses OS speech input on desktop/mobile keyboards; type or dictate directly in the prompt bar.',
                          ),
                        ),
                      );
                      _focusNode.requestFocus();
                    },
                    icon: const Icon(Icons.mic_none_rounded, size: 18),
                  ),
                  IconButton(
                    tooltip: 'Close (Esc)',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close, size: 18),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _controller,
                focusNode: _focusNode,
                onChanged: _onQueryChanged,
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  hintText: switch (_mode) {
                    ThqCommandMode.search =>
                      'Search GST/POS invoices, SKUs, customers, bins, accounts, screens...',
                    ThqCommandMode.ask =>
                      'Ask THQ Brain (e.g. "What is our cash balance?", "Which items are out of stock?")',
                    ThqCommandMode.command =>
                      'Run safe command (e.g. "open visual_inventory", "create task...", "simulate pricing")',
                  },
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_loading)
                        const Padding(
                          padding: EdgeInsets.only(right: 8),
                          child: SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        ),
                      IconButton(
                        tooltip: 'Run',
                        onPressed: _submit,
                        icon: const Icon(Icons.arrow_forward_rounded, size: 18),
                      ),
                    ],
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  isDense: true,
                ),
              ),
              if (_mode == ThqCommandMode.search) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final opt in const [
                      (null, 'All'),
                      ('sale', 'Sales & GST'),
                      ('product', 'Products'),
                      ('customer', 'Customers'),
                      ('supplier', 'Suppliers'),
                      ('purchase', 'Purchases'),
                      ('account', 'Accounts'),
                      ('warehouse_node', 'Warehouse Bins'),
                      ('staff', 'Staff'),
                      ('screen', 'Screens'),
                      ('report', 'Reports'),
                    ])
                      ChoiceChip(
                        label: Text(
                          opt.$2,
                          style: const TextStyle(fontSize: 11),
                        ),
                        selected: _typeFilter == opt.$1,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) {
                          setState(() => _typeFilter = opt.$1);
                          if (_controller.text.trim().isNotEmpty) {
                            _runSearch();
                          }
                        },
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
        if (_error != null)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            color: scheme.errorContainer,
            child: Row(
              children: [
                Icon(Icons.error_outline, size: 16, color: scheme.error),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _error!,
                    style: TextStyle(color: scheme.onErrorContainer, fontSize: 12),
                  ),
                ),
                TextButton(
                  onPressed: _submit,
                  child: const Text('Retry', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
          ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final showSidebar =
                  constraints.maxWidth >= 640 &&
                  (_saved.isNotEmpty || _history.isNotEmpty);
              return Row(
                children: [
                  if (showSidebar)
                    Container(
                      width: 210,
                      decoration: BoxDecoration(
                        border: Border(
                          right: BorderSide(color: theme.dividerColor),
                        ),
                      ),
                      child: ListView(
                        padding: const EdgeInsets.all(10),
                        children: [
                          if (_saved.isNotEmpty) ...[
                            Text(
                              'SAVED SHORTCUTS',
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 4),
                            for (final s in _saved.take(5))
                              ListTile(
                                dense: true,
                                visualDensity: VisualDensity.compact,
                                contentPadding: EdgeInsets.zero,
                                leading: const Icon(
                                  Icons.bookmark_outline,
                                  size: 15,
                                ),
                                title: Text(
                                  s['label']?.toString() ?? '',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12),
                                ),
                                onTap: () {
                                  _controller.text =
                                      s['query_text']?.toString() ?? '';
                                  final m = s['mode']?.toString() ?? 'search';
                                  setState(() {
                                    _mode = m == 'ask'
                                        ? ThqCommandMode.ask
                                        : m == 'command'
                                        ? ThqCommandMode.command
                                        : ThqCommandMode.search;
                                  });
                                  _submit();
                                },
                              ),
                            const Divider(height: 16),
                          ],
                          if (_history.isNotEmpty) ...[
                            Text(
                              'RECENT',
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 4),
                            for (final h in _history.take(6))
                              ListTile(
                                dense: true,
                                visualDensity: VisualDensity.compact,
                                contentPadding: EdgeInsets.zero,
                                leading: const Icon(Icons.history, size: 15),
                                title: Text(
                                  h['query_text']?.toString() ?? '',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12),
                                ),
                                onTap: () {
                                  _controller.text =
                                      h['query_text']?.toString() ?? '';
                                  _submit();
                                },
                              ),
                          ],
                        ],
                      ),
                    ),
                  Expanded(child: _buildMainBody(context)),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildMainBody(BuildContext context) {
    switch (_mode) {
      case ThqCommandMode.search:
        if (_controller.text.trim().isEmpty) {
          return _buildSearchEmptyState();
        }
        if (!_loading && _results.isEmpty) {
          return const Center(
            child: Text('No authorized records matched this query.'),
          );
        }
        return ListView.separated(
          padding: const EdgeInsets.all(10),
          itemCount: _results.length,
          separatorBuilder: (_, _) => const Divider(height: 1),
          itemBuilder: (_, idx) {
            final item = _results[idx];
            return ListTile(
              dense: true,
              leading: Icon(_iconFor(item.entityType)),
              title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                '${item.entityType.toUpperCase()} • ${item.subtitle}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (const {
                    'customer',
                    'product',
                    'supplier',
                    'sale',
                    'purchase',
                    'staff',
                  }.contains(item.entityType))
                    TextButton.icon(
                      onPressed: () => _openResult(item, openDna: true),
                      icon: const Icon(Icons.hub_outlined, size: 14),
                      label: const Text('DNA', style: TextStyle(fontSize: 11)),
                    ),
                  const Icon(Icons.chevron_right, size: 18),
                ],
              ),
              onTap: () => _openResult(item),
            );
          },
        );

      case ThqCommandMode.ask:
        return ListView(
          padding: const EdgeInsets.all(14),
          children: [
            if (_askTurns.isEmpty)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final q in const [
                    'What is our cash balance?',
                    'Show overdue receivables',
                    'Which items are out of stock?',
                    'What were sales last 30 days?',
                    'Show unresolved intelligence findings',
                    'Material yard load summary',
                  ])
                    ActionChip(
                      label: Text(q),
                      onPressed: () => _runAsk(q),
                    ),
                ],
              ),
            for (final turn in _askTurns) ...[
              Align(
                alignment: Alignment.centerRight,
                child: Container(
                  margin: const EdgeInsets.only(bottom: 8, top: 8),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.primaryContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(turn.question),
                ),
              ),
              Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  border: Border.all(color: Theme.of(context).dividerColor),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      turn.response.answer,
                      style: const TextStyle(fontWeight: FontWeight.w500),
                    ),
                    if (turn.response.maskedFields.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        'Role-masked fields: ${turn.response.maskedFields.join(', ')}',
                        style: TextStyle(
                          fontSize: 11,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (turn.response.citations.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        'Verified Citations',
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                      const SizedBox(height: 4),
                      for (final c in turn.response.citations)
                        ListTile(
                          dense: true,
                          visualDensity: VisualDensity.compact,
                          leading: Icon(_iconFor(c.entityType), size: 16),
                          title: Text(c.title, style: const TextStyle(fontSize: 12)),
                          subtitle: Text(c.subtitle, style: const TextStyle(fontSize: 11)),
                          trailing: const Icon(Icons.open_in_new, size: 14),
                          onTap: () => _openResult(c),
                        ),
                    ],
                    if (turn.response.followUps.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final f in turn.response.followUps)
                            ActionChip(
                              label: Text(f, style: const TextStyle(fontSize: 11)),
                              visualDensity: VisualDensity.compact,
                              onPressed: () => _runAsk(f),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        );

      case ThqCommandMode.command:
        return ListView(
          padding: const EdgeInsets.all(14),
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final cmd in const [
                  'open visual_inventory',
                  'open operations_intelligence',
                  'create task Reconcile overdue customer balances',
                  'simulate +5% price increase',
                ])
                  ActionChip(
                    label: Text(cmd),
                    onPressed: () {
                      _controller.text = cmd;
                      _runPrepareCommand(cmd);
                    },
                  ),
              ],
            ),
            const SizedBox(height: 12),
            if (_preparedCommand != null)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Command Preview (${_preparedCommand!['command_kind']})',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 6),
                      Text(_preparedCommand!['preview']?.toString() ?? ''),
                      if (_preparedCommand!['simulation'] is Map) ...[
                        const SizedBox(height: 8),
                        Text(
                          'Read-Only What-If Result: ${_preparedCommand!['simulation']['simulation_results']}',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ],
                      const SizedBox(height: 12),
                      if (_preparedCommand!['command_kind'] != 'run_simulation' &&
                          _preparedCommand!['command_kind'] !=
                              'search_fallback')
                        FilledButton.icon(
                          onPressed: _executingCommand
                              ? null
                              : _executePreparedCommand,
                          icon: const Icon(Icons.check_circle_outline, size: 16),
                          label: Text(
                            _preparedCommand!['requires_confirmation'] == true
                                ? 'Confirm & Submit Workflow'
                                : 'Run Now',
                          ),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        );
    }
  }

  Widget _buildSearchEmptyState() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          'Instant Fuzzy Search & Quick Navigation',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 8),
        const Text(
          'Try typing a GST invoice (G2627), POS bill (T26P), customer, SKU, bin code, or screen name. Switch to "Ask" for grounded business answers or "Command" to create tasks and open modules.',
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ActionChip(
              avatar: const Icon(Icons.hub_outlined, size: 16),
              label: const Text('Open Business Brain & DNA'),
              onPressed: () {
                Navigator.of(context).pop();
                _navigateModule('operations_intelligence');
              },
            ),
            ActionChip(
              avatar: const Icon(Icons.grid_on_outlined, size: 16),
              label: const Text('Open Visual Inventory'),
              onPressed: () {
                Navigator.of(context).pop();
                _navigateModule('visual_inventory');
              },
            ),
          ],
        ),
      ],
    );
  }
}

class _AskTurn {
  final String question;
  final UniversalAskResponse response;

  const _AskTurn({required this.question, required this.response});
}
