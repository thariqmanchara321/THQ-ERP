import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:thq_ui/thq_ui.dart';

import '../models/client_session.dart';
import '../services/location_scope_service.dart';
import '../services/visual_inventory_service.dart';

class VisualInventoryScreen extends StatefulWidget {
  final ClientSession session;
  final String? focusNodeId;

  const VisualInventoryScreen({
    super.key,
    required this.session,
    this.focusNodeId,
  });

  @override
  State<VisualInventoryScreen> createState() => _VisualInventoryScreenState();
}

class _VisualInventoryScreenState extends State<VisualInventoryScreen>
    with SingleTickerProviderStateMixin {
  final _service = VisualInventoryService();
  late final TabController _tabs;

  String? _locationId;
  bool _loading = true;
  String? _error;
  String? _submittingPickLineId;

  Map<String, dynamic>? _layout;
  List<Map<String, dynamic>> _nodes = const [];
  List<Map<String, dynamic>> _balances = const [];
  List<Map<String, dynamic>> _unassigned = const [];
  List<Map<String, dynamic>> _stockpiles = const [];
  List<Map<String, dynamic>> _pickTasks = const [];
  Map<String, dynamic> _reconciliation = const {};

  String? _selectedNodeId;
  bool _designerMode = false;
  String _heatmapMetric = 'capacity_utilization';
  Map<String, Map<String, dynamic>> _heatmapByNode = const {};
  bool _heatmapMasked = false;
  final TransformationController _zoomController = TransformationController();
  final Map<String, Offset> _dragDeltas = {};

  static const _heatmapOptions = <(String, String, IconData)>[
    ('capacity_utilization', 'Capacity %', Icons.pie_chart_outline),
    ('stock_value', 'Stock Value', Icons.currency_rupee),
    ('fast_slow_velocity', 'Fast/Slow Velocity', Icons.speed_outlined),
    ('dead_stock', 'Dead Stock', Icons.hourglass_disabled_outlined),
    ('expiry_risk', 'Expiry / Stagnation', Icons.event_busy_outlined),
    ('low_stock_shortage', 'Low Stock Risk', Icons.warning_amber_outlined),
    ('overstock', 'Overstock', Icons.layers_outlined),
    ('pick_frequency', 'Pick Frequency', Icons.local_shipping_outlined),
  ];

  String get _tenantId => widget.session.business.id;
  bool get _canManage =>
      widget.session.hasRole('owner') ||
      widget.session.hasPermission('inventory.manage');

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 4, vsync: this);
    final scoped = LocationScopeService.selectedLocationId.value;
    _locationId =
        scoped ??
        (widget.session.locations.isNotEmpty
            ? widget.session.locations.first.id
            : null);
    _selectedNodeId = widget.focusNodeId;
    _loadAll();
  }

  @override
  void dispose() {
    _tabs.dispose();
    _zoomController.dispose();
    super.dispose();
  }

  Future<void> _loadAll() async {
    final loc = _locationId;
    if (loc == null) {
      setState(() {
        _loading = false;
        _error = 'No active branch/warehouse location available.';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final boot = await _service.bootstrap(
        tenantId: _tenantId,
        locationId: loc,
      );
      final hm = await _service.heatmap(
        tenantId: _tenantId,
        locationId: loc,
        metric: _heatmapMetric,
      );
      if (!mounted) return;
      final nodes = _mapList(boot['nodes']);
      final hmMap = <String, Map<String, dynamic>>{};
      for (final h in _mapList(hm['nodes'])) {
        final nid = h['node_id']?.toString();
        if (nid != null) hmMap[nid] = h;
      }
      setState(() {
        _layout = boot['layout'] is Map
            ? Map<String, dynamic>.from(boot['layout'] as Map)
            : null;
        _nodes = nodes;
        _balances = _mapList(boot['bin_balances']);
        _unassigned = _mapList(boot['unassigned_stock']);
        _stockpiles = _mapList(boot['stockpiles']);
        _pickTasks = _mapList(boot['pick_tasks']);
        _reconciliation = boot['reconciliation_summary'] is Map
            ? Map<String, dynamic>.from(boot['reconciliation_summary'] as Map)
            : const {};
        _heatmapByNode = hmMap;
        _heatmapMasked = hm['masked'] == true;
        if (_selectedNodeId == null && nodes.isNotEmpty) {
          final firstBin = nodes.cast<Map<String, dynamic>?>().firstWhere(
            (n) => n?['node_type'] == 'bin',
            orElse: () => nodes.first,
          );
          _selectedNodeId = firstBin?['id']?.toString();
        }
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  Future<void> _switchHeatmap(String metric) async {
    final loc = _locationId;
    if (loc == null) return;
    setState(() => _heatmapMetric = metric);
    try {
      final hm = await _service.heatmap(
        tenantId: _tenantId,
        locationId: loc,
        metric: metric,
      );
      if (!mounted) return;
      final hmMap = <String, Map<String, dynamic>>{};
      for (final h in _mapList(hm['nodes'])) {
        final nid = h['node_id']?.toString();
        if (nid != null) hmMap[nid] = h;
      }
      setState(() {
        _heatmapByNode = hmMap;
        _heatmapMasked = hm['masked'] == true;
      });
    } catch (_) {}
  }

  List<Map<String, dynamic>> _mapList(dynamic raw) => (raw as List? ?? const [])
      .whereType<Map>()
      .map((e) => Map<String, dynamic>.from(e))
      .toList(growable: false);

  Color _heatColor(double intensity, String nodeType, ThemeData theme) {
    if (_heatmapMasked) return theme.colorScheme.surfaceContainerHighest;
    if (nodeType == 'zone') {
      return theme.colorScheme.primary.withValues(alpha: 0.06);
    }
    if (intensity <= 0.05) return Colors.teal.withValues(alpha: 0.14);
    if (intensity < 0.45) return Colors.blue.withValues(alpha: 0.18);
    if (intensity < 0.78) return Colors.amber.withValues(alpha: 0.25);
    return Colors.redAccent.withValues(alpha: 0.28);
  }

  IconData _heatIcon(double intensity, String nodeType) {
    if (nodeType == 'weighbridge') return Icons.scale_outlined;
    if (nodeType == 'stockpile') return Icons.landscape_outlined;
    if (intensity >= 0.78) return Icons.priority_high_rounded;
    if (intensity >= 0.45) return Icons.trending_up_rounded;
    return Icons.check_circle_outline_rounded;
  }

  Future<void> _openAddNodeDialog([Map<String, dynamic>? existing]) async {
    if (_layout == null || _locationId == null || !_canManage) return;
    final codeCtrl = TextEditingController(
      text: existing?['code']?.toString() ?? '',
    );
    final nameCtrl = TextEditingController(
      text: existing?['name']?.toString() ?? '',
    );
    final barcodeCtrl = TextEditingController(
      text: existing?['barcode']?.toString() ?? '',
    );
    final capCtrl = TextEditingController(
      text: (existing?['max_capacity_qty'] ?? 100).toString(),
    );
    String type = existing?['node_type']?.toString() ?? 'bin';
    String? parentId = existing?['parent_node_id']?.toString();

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(existing == null ? 'Add Warehouse Node' : 'Edit Node'),
          content: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: math.min(380.0, MediaQuery.sizeOf(ctx).width - 64),
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    isExpanded: true,
                    initialValue: type,
                    decoration: const InputDecoration(
                      labelText: 'Node Type',
                      isDense: true,
                    ),
                    items: const [
                      DropdownMenuItem(value: 'zone', child: Text('Zone')),
                      DropdownMenuItem(value: 'aisle', child: Text('Aisle')),
                      DropdownMenuItem(value: 'rack', child: Text('Rack')),
                      DropdownMenuItem(value: 'shelf', child: Text('Shelf')),
                      DropdownMenuItem(value: 'bin', child: Text('Bin')),
                      DropdownMenuItem(value: 'bay', child: Text('Bay')),
                      DropdownMenuItem(
                        value: 'stockpile',
                        child: Text('Yard Stockpile'),
                      ),
                      DropdownMenuItem(
                        value: 'receiving',
                        child: Text('Receiving'),
                      ),
                      DropdownMenuItem(
                        value: 'dispatch',
                        child: Text('Dispatch'),
                      ),
                      DropdownMenuItem(
                        value: 'weighbridge',
                        child: Text('Weighbridge'),
                      ),
                    ],
                    onChanged: (v) => setS(() => type = v ?? 'bin'),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String?>(
                    isExpanded: true,
                    initialValue: parentId,
                    decoration: const InputDecoration(
                      labelText: 'Parent Zone/Rack (optional)',
                      isDense: true,
                    ),
                    items: [
                      const DropdownMenuItem(value: null, child: Text('None')),
                      for (final n in _nodes.where(
                        (n) =>
                            n['id']?.toString() !=
                                existing?['id']?.toString() &&
                            const {
                              'zone',
                              'aisle',
                              'rack',
                              'shelf',
                            }.contains(n['node_type']),
                      ))
                        DropdownMenuItem(
                          value: n['id']?.toString(),
                          child: Text('${n['code']} · ${n['name']}'),
                        ),
                    ],
                    onChanged: (v) => setS(() => parentId = v),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: codeCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Code (e.g. A2-B1)',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Name',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: barcodeCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Barcode / QR Code (unique)',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: capCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Max Capacity Qty',
                      isDense: true,
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (ok == true && codeCtrl.text.trim().isNotEmpty) {
      try {
        await _service.saveNode(
          tenantId: _tenantId,
          locationId: _locationId!,
          layoutId: _layout!['id'].toString(),
          nodeId: existing?['id']?.toString(),
          parentNodeId: parentId,
          nodeType: type,
          code: codeCtrl.text.trim(),
          name: nameCtrl.text.trim().isEmpty
              ? codeCtrl.text.trim()
              : nameCtrl.text.trim(),
          barcode: barcodeCtrl.text.trim().isEmpty
              ? null
              : barcodeCtrl.text.trim(),
          posX: (existing?['pos_x'] as num?)?.toDouble() ?? 100,
          posY: (existing?['pos_y'] as num?)?.toDouble() ?? 100,
          width:
              (existing?['width'] as num?)?.toDouble() ??
              (type == 'zone' ? 320 : 110),
          height:
              (existing?['height'] as num?)?.toDouble() ??
              (type == 'zone' ? 220 : 80),
          maxCapacityQty: double.tryParse(capCtrl.text.trim()) ?? 100,
        );
        await _loadAll();
      } catch (e) {
        if (mounted) {
          ThqNotify.showSnackBar(
            context,
            SnackBar(content: Text('Save node failed: $e')),
          );
        }
      }
    }
  }

  Future<void> _openPutawayDialog({
    String? preselectedVariantId,
    String? preselectedNodeId,
  }) async {
    if (_locationId == null || !_canManage) return;
    final qtyCtrl = TextEditingController(text: '1');
    final noteCtrl = TextEditingController();
    String? variantId =
        preselectedVariantId ??
        (_unassigned.isNotEmpty
            ? _unassigned.first['variant_id']?.toString()
            : null);
    final binNodes = _nodes
        .where(
          (n) => const {
            'bin',
            'bay',
            'shelf',
            'rack',
            'receiving',
            'staging',
          }.contains(n['node_type']),
        )
        .toList(growable: false);
    String? toNodeId =
        preselectedNodeId ??
        (binNodes.isNotEmpty ? binNodes.first['id']?.toString() : null);

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Assign / Putaway Unassigned Stock'),
          content: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: math.min(390.0, MediaQuery.sizeOf(ctx).width - 64),
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String?>(
                    initialValue: variantId,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Product Variant',
                      isDense: true,
                    ),
                    items: [
                      for (final u in _unassigned)
                        DropdownMenuItem(
                          value: u['variant_id']?.toString(),
                          child: Text(
                            '${u['product_name']} (${u['sku']}) — ${u['unassigned_qty']} free',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (v) => setS(() => variantId = v),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String?>(
                    initialValue: toNodeId,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Destination Bin / Bay',
                      isDense: true,
                    ),
                    items: [
                      for (final n in binNodes)
                        DropdownMenuItem(
                          value: n['id']?.toString(),
                          child: Text('${n['code']} · ${n['name']}'),
                        ),
                    ],
                    onChanged: (v) => setS(() => toNodeId = v),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: qtyCtrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Quantity',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: noteCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Note (optional)',
                      isDense: true,
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Putaway'),
            ),
          ],
        ),
      ),
    );
    if (ok == true && variantId != null && toNodeId != null) {
      final q = double.tryParse(qtyCtrl.text.trim()) ?? 0;
      try {
        await _service.allocateBinStock(
          tenantId: _tenantId,
          locationId: _locationId!,
          variantId: variantId!,
          quantity: q,
          movementType: 'putaway',
          toNodeId: toNodeId,
          note: noteCtrl.text.trim(),
          idempotencyKey:
              'PUTAWAY-${DateTime.now().millisecondsSinceEpoch}-${variantId!.substring(0, 6)}',
        );
        await _loadAll();
      } catch (e) {
        if (mounted) {
          ThqNotify.showSnackBar(
            context,
            SnackBar(content: Text('Allocation rejected: $e')),
          );
        }
      }
    }
  }

  Future<void> _openStockpileDialog() async {
    if (_locationId == null || !_canManage) return;
    final nameCtrl = TextEditingController();
    final estCtrl = TextEditingController(text: '50');
    final wbCtrl = TextEditingController();
    final unitCtrl = TextEditingController(text: 'TON');
    String method = 'cone_volume';

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Add / Survey Material Yard Stockpile'),
          content: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: math.min(390.0, MediaQuery.sizeOf(ctx).width - 64),
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Material / Aggregate Name',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: estCtrl,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Estimated Volume Qty',
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 90,
                        child: TextField(
                          controller: unitCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Unit',
                            isDense: true,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    isExpanded: true,
                    initialValue: method,
                    decoration: const InputDecoration(
                      labelText: 'Measurement Basis',
                      isDense: true,
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: 'cone_volume',
                        child: Text('Cone Volume Estimate (Estimated)'),
                      ),
                      DropdownMenuItem(
                        value: 'truck_tally',
                        child: Text('Truck Load Tally (Estimated)'),
                      ),
                      DropdownMenuItem(
                        value: 'weighbridge_reconciled',
                        child: Text('Weighbridge Scale Verified'),
                      ),
                    ],
                    onChanged: (v) => setS(() => method = v ?? 'cone_volume'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: wbCtrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Weighbridge Verified Qty (optional)',
                      isDense: true,
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save Stockpile'),
            ),
          ],
        ),
      ),
    );
    if (ok == true && nameCtrl.text.trim().isNotEmpty) {
      await _service.saveStockpile(
        tenantId: _tenantId,
        locationId: _locationId!,
        materialName: nameCtrl.text.trim(),
        unitCode: unitCtrl.text.trim().isEmpty ? 'TON' : unitCtrl.text.trim(),
        estimatedVolumeQty: double.tryParse(estCtrl.text.trim()) ?? 0,
        weighbridgeVerifiedQty: double.tryParse(wbCtrl.text.trim()),
        isEstimated: method != 'weighbridge_reconciled',
        estimationMethod: method,
      );
      await _loadAll();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final selectedNode = _nodes.cast<Map<String, dynamic>?>().firstWhere(
      (n) => n?['id']?.toString() == _selectedNodeId,
      orElse: () => null,
    );

    return Scaffold(
      body: Column(
        children: [
          _buildTopHeader(theme),
          TabBar(
            controller: _tabs,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: const [
              Tab(
                icon: Icon(Icons.map_outlined, size: 16),
                text: '2D Blueprint & Heatmaps',
              ),
              Tab(
                icon: Icon(Icons.inventory_2_outlined, size: 16),
                text: 'Bin Ledger & Unassigned',
              ),
              Tab(
                icon: Icon(Icons.qr_code_scanner, size: 16),
                text: 'Guided Pick & Putaway',
              ),
              Tab(
                icon: Icon(Icons.landscape_outlined, size: 16),
                text: 'Material Yard Stockpiles',
              ),
            ],
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                ? Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 460),
                      child: Card(
                        color: theme.colorScheme.errorContainer,
                        margin: const EdgeInsets.all(16),
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.error_outline,
                                color: theme.colorScheme.error,
                                size: 28,
                              ),
                              const SizedBox(height: 8),
                              Text(
                                _error!,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: theme.colorScheme.onErrorContainer,
                                ),
                              ),
                              const SizedBox(height: 12),
                              FilledButton.icon(
                                onPressed: _loadAll,
                                icon: const Icon(Icons.refresh, size: 16),
                                label: const Text('Retry'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  )
                : TabBarView(
                    controller: _tabs,
                    children: [
                      _buildMapTab(theme, selectedNode),
                      _buildLedgerTab(theme),
                      _buildPickTab(theme),
                      _buildStockpilesTab(theme),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildTopHeader(ThemeData theme) {
    final onHand = _reconciliation['total_on_hand'] ?? 0;
    final binned = _reconciliation['total_binned'] ?? 0;
    final unassigned = _reconciliation['unassigned_qty'] ?? 0;
    final ok = _reconciliation['invariant_satisfied'] != false;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: theme.dividerColor)),
        color: theme.colorScheme.surface,
      ),
      child: Wrap(
        spacing: 10,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.grid_view_rounded, size: 20),
              const SizedBox(width: 8),
              Text(
                'THQ Visual Inventory',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          if (widget.session.locations.isNotEmpty)
            SizedBox(
              width: 210,
              child: DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: _locationId,
                isDense: true,
                decoration: const InputDecoration(
                  labelText: 'Warehouse / Branch',
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                ),
                items: [
                  for (final loc in widget.session.locations)
                    DropdownMenuItem(
                      value: loc.id,
                      child: Text('${loc.code} · ${loc.name}'),
                    ),
                ],
                onChanged: (v) {
                  if (v != null && v != _locationId) {
                    setState(() {
                      _locationId = v;
                      _selectedNodeId = null;
                    });
                    _loadAll();
                  }
                },
              ),
            ),
          Chip(
            visualDensity: VisualDensity.compact,
            label: Text('On Hand: $onHand'),
          ),
          Chip(
            visualDensity: VisualDensity.compact,
            label: Text('In Bins: $binned'),
          ),
          Chip(
            visualDensity: VisualDensity.compact,
            label: Text('Unassigned: $unassigned'),
          ),
          Chip(
            visualDensity: VisualDensity.compact,
            avatar: Icon(
              ok ? Icons.verified_outlined : Icons.warning_amber_rounded,
              size: 15,
              color: ok ? Colors.green : Colors.red,
            ),
            label: Text(ok ? 'Reconciled <= OnHand' : 'Over-allocated'),
          ),
          IconButton(
            tooltip: 'Refresh',
            onPressed: _loadAll,
            icon: const Icon(Icons.refresh, size: 18),
          ),
        ],
      ),
    );
  }

  static int _tierOrder(String type) => switch (type) {
    'zone' => 0,
    'aisle' => 1,
    'rack' => 2,
    'shelf' => 3,
    _ => 4,
  };

  List<({Map<String, dynamic> node, Rect rect})> _resolvedCanvasNodes(
    double minWidth,
    double minHeight,
  ) {
    final sorted = [..._nodes]
      ..sort((a, b) {
        final ta = _tierOrder(a['node_type']?.toString() ?? 'bin');
        final tb = _tierOrder(b['node_type']?.toString() ?? 'bin');
        if (ta != tb) return ta.compareTo(tb);
        return (a['code']?.toString() ?? '').compareTo(
          b['code']?.toString() ?? '',
        );
      });

    final placedByTier = <int, List<Rect>>{};
    final out = <({Map<String, dynamic> node, Rect rect})>[];

    for (final node in sorted) {
      final nid = node['id']?.toString() ?? '';
      final type = node['node_type']?.toString() ?? 'bin';
      final tier = _tierOrder(type);
      final delta = _dragDeltas[nid] ?? Offset.zero;
      var x = ((node['pos_x'] as num?)?.toDouble() ?? 40) + delta.dx;
      var y = ((node['pos_y'] as num?)?.toDouble() ?? 40) + delta.dy;
      final rawW =
          (node['width'] as num?)?.toDouble() ?? (type == 'zone' ? 260 : 140);
      final rawH =
          (node['height'] as num?)?.toDouble() ?? (type == 'zone' ? 180 : 80);
      final w = type == 'zone' ? math.max(rawW, 240.0) : math.max(rawW, 136.0);
      final h = type == 'zone' ? math.max(rawH, 160.0) : math.max(rawH, 76.0);
      x = math.max(12.0, x);
      y = math.max(12.0, y);

      final peers = placedByTier.putIfAbsent(tier, () => []);
      var candidate = Rect.fromLTWH(x, y, w, h);
      if (delta == Offset.zero && peers.any((p) => p.overlaps(candidate))) {
        const gap = 14.0;
        final colLimit = math.max(minWidth - w - 16, 400.0);
        while (peers.any((p) => p.overlaps(candidate))) {
          var nextX = candidate.left + w + gap;
          var nextY = candidate.top;
          if (nextX > colLimit) {
            nextX = 20.0;
            nextY += h + gap;
          }
          candidate = Rect.fromLTWH(nextX, nextY, w, h);
        }
      }
      peers.add(candidate);
      out.add((node: node, rect: candidate));
    }
    return out;
  }

  void _stepZoom(double factor) {
    final current = _zoomController.value.clone();
    final scale = current.getMaxScaleOnAxis();
    final nextScale = (scale * factor).clamp(0.45, 2.2);
    final ratio = nextScale / scale;
    current.scaleByDouble(ratio, ratio, 1.0, 1.0);
    setState(() => _zoomController.value = current);
  }

  Widget _buildMapTab(ThemeData theme, Map<String, dynamic>? selectedNode) {
    final baseCw = (_layout?['canvas_width'] as num?)?.toDouble() ?? 1200;
    final baseCh = (_layout?['canvas_height'] as num?)?.toDouble() ?? 760;
    final laidOut = _resolvedCanvasNodes(baseCw, baseCh);
    final cw = laidOut.fold<double>(
      baseCw,
      (m, e) => math.max(m, e.rect.right + 48),
    );
    final ch = laidOut.fold<double>(
      baseCh,
      (m, e) => math.max(m, e.rect.bottom + 48),
    );

    final canvasPane = Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compactToolbar = constraints.maxWidth < 720;
              return Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (compactToolbar)
                    SizedBox(
                      width: math.min(220.0, constraints.maxWidth),
                      child: DropdownButtonFormField<String>(
                        initialValue: _heatmapMetric,
                        isDense: true,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Heatmap',
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 6,
                          ),
                          border: OutlineInputBorder(),
                        ),
                        items: [
                          for (final opt in _heatmapOptions)
                            DropdownMenuItem(
                              value: opt.$1,
                              child: Row(
                                children: [
                                  Icon(opt.$3, size: 14),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      opt.$2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                        onChanged: (v) {
                          if (v != null) _switchHeatmap(v);
                        },
                      ),
                    )
                  else
                    for (final opt in _heatmapOptions)
                      ChoiceChip(
                        avatar: Icon(opt.$3, size: 14),
                        label: Text(
                          opt.$2,
                          style: const TextStyle(fontSize: 11),
                        ),
                        visualDensity: VisualDensity.compact,
                        selected: _heatmapMetric == opt.$1,
                        onSelected: (_) => _switchHeatmap(opt.$1),
                      ),
                  if (_heatmapMasked)
                    const Chip(
                      visualDensity: VisualDensity.compact,
                      avatar: Icon(Icons.lock_outline, size: 14),
                      label: Text(
                        'Cost Metric Masked',
                        style: TextStyle(fontSize: 11),
                      ),
                    ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Zoom out',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _stepZoom(0.85),
                        icon: const Icon(Icons.zoom_out, size: 18),
                      ),
                      IconButton(
                        tooltip: 'Reset zoom (100%)',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => setState(
                          () => _zoomController.value = Matrix4.identity(),
                        ),
                        icon: const Icon(Icons.fit_screen_outlined, size: 17),
                      ),
                      IconButton(
                        tooltip: 'Zoom in',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _stepZoom(1.18),
                        icon: const Icon(Icons.zoom_in, size: 18),
                      ),
                    ],
                  ),
                  if (_canManage) ...[
                    FilterChip(
                      avatar: const Icon(Icons.edit_location_alt, size: 14),
                      label: const Text(
                        'Designer Mode',
                        style: TextStyle(fontSize: 11),
                      ),
                      selected: _designerMode,
                      visualDensity: VisualDensity.compact,
                      onSelected: (v) => setState(() => _designerMode = v),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _openAddNodeDialog(),
                      icon: const Icon(Icons.add, size: 15),
                      label: const Text('Add Node'),
                    ),
                    FilledButton.icon(
                      onPressed: _unassigned.isEmpty
                          ? null
                          : () => _openPutawayDialog(
                              preselectedNodeId: _selectedNodeId,
                            ),
                      icon: const Icon(Icons.move_to_inbox_outlined, size: 15),
                      label: const Text('Assign Stock'),
                    ),
                  ],
                ],
              );
            },
          ),
        ),
        Expanded(
          child: Container(
            margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            decoration: BoxDecoration(
              border: Border.all(color: theme.dividerColor),
              borderRadius: BorderRadius.circular(12),
              color: theme.colorScheme.surfaceContainerLowest,
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(11),
              child: InteractiveViewer(
                transformationController: _zoomController,
                constrained: false,
                boundaryMargin: const EdgeInsets.all(48),
                minScale: 0.4,
                maxScale: 2.2,
                child: SizedBox(
                  width: cw,
                  height: ch,
                  child: Stack(
                    children: [
                      for (final item in laidOut)
                        _buildCanvasNode(theme, item.node, item.rect, cw, ch),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );

    final inspectorContent = selectedNode == null
        ? const Center(child: Text('Select a bin, rack, or zone on map'))
        : _buildInspector(theme, selectedNode);

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 820) {
          return Column(
            children: [
              Expanded(flex: 3, child: canvasPane),
              Expanded(
                flex: 2,
                child: Container(
                  width: double.infinity,
                  decoration: BoxDecoration(
                    border: Border(top: BorderSide(color: theme.dividerColor)),
                    color: theme.colorScheme.surface,
                  ),
                  child: inspectorContent,
                ),
              ),
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: canvasPane),
            Container(
              width: 310,
              decoration: BoxDecoration(
                border: Border(left: BorderSide(color: theme.dividerColor)),
                color: theme.colorScheme.surface,
              ),
              child: inspectorContent,
            ),
          ],
        );
      },
    );
  }

  Widget _buildCanvasNode(
    ThemeData theme,
    Map<String, dynamic> node,
    Rect rect,
    double canvasW,
    double canvasH,
  ) {
    final nid = node['id']?.toString() ?? '';
    final type = node['node_type']?.toString() ?? 'bin';
    final selected = nid == _selectedNodeId;
    final x = rect.left;
    final y = rect.top;
    final w = rect.width;
    final h = rect.height;
    final hm = _heatmapByNode[nid];
    final intensity = (hm?['intensity_0_1'] as num?)?.toDouble() ?? 0.0;
    final rawVal = hm?['raw_value'];

    return Positioned(
      left: x,
      top: y,
      width: w,
      height: h,
      child: GestureDetector(
        onTap: () => setState(() => _selectedNodeId = nid),
        onPanUpdate: !_designerMode || !_canManage
            ? null
            : (d) {
                setState(() {
                  final prev = _dragDeltas[nid] ?? Offset.zero;
                  _dragDeltas[nid] = prev + d.delta;
                });
              },
        onPanEnd: !_designerMode || !_canManage
            ? null
            : (d) async {
                final delta = _dragDeltas.remove(nid) ?? Offset.zero;
                if (delta == Offset.zero) return;
                final newX = ((((x + delta.dx) / 10).round()) * 10.0)
                    .clamp(12.0, math.max(12.0, canvasW - w - 12))
                    .toDouble();
                final newY = ((((y + delta.dy) / 10).round()) * 10.0)
                    .clamp(12.0, math.max(12.0, canvasH - h - 12))
                    .toDouble();
                await _service.saveNode(
                  tenantId: _tenantId,
                  locationId: _locationId!,
                  layoutId: _layout!['id'].toString(),
                  nodeId: nid,
                  nodeType: type,
                  code: node['code']?.toString() ?? '',
                  name: node['name']?.toString() ?? '',
                  barcode: node['barcode']?.toString(),
                  posX: newX,
                  posY: newY,
                  width: w,
                  height: h,
                  maxCapacityQty:
                      (node['max_capacity_qty'] as num?)?.toDouble() ?? 100,
                );
                await _loadAll();
              },
        child: Container(
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            color: _heatColor(intensity, type, theme),
            borderRadius: BorderRadius.circular(type == 'stockpile' ? 28 : 8),
            border: Border.all(
              color: selected ? theme.colorScheme.primary : theme.dividerColor,
              width: selected ? 2.4 : 1.1,
            ),
            boxShadow: selected
                ? [
                    BoxShadow(
                      color: theme.colorScheme.primary.withValues(alpha: 0.22),
                      blurRadius: 6,
                      spreadRadius: 1,
                    ),
                  ]
                : null,
          ),
          child: ClipRect(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    Icon(_heatIcon(intensity, type), size: 13),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        node['code']?.toString() ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          height: 1.15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                if (type != 'zone')
                  Flexible(
                    child: Text(
                      node['name']?.toString() ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 10, height: 1.15),
                    ),
                  ),
                if (type != 'zone')
                  Text(
                    rawVal == null
                        ? 'Qty ${node['current_qty'] ?? 0}'
                        : '${node['current_qty'] ?? 0} • HM: $rawVal',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10,
                      height: 1.15,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildInspector(ThemeData theme, Map<String, dynamic> node) {
    final nid = node['id']?.toString() ?? '';
    final binItems = _balances
        .where((b) => b['node_id']?.toString() == nid)
        .toList(growable: false);

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '${node['code']} · ${node['name']}',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (_canManage)
              IconButton(
                tooltip: 'Edit Node',
                onPressed: () => _openAddNodeDialog(node),
                icon: const Icon(Icons.edit_outlined, size: 18),
              ),
          ],
        ),
        Text(
          'Type: ${node['node_type']} • Barcode: ${node['barcode'] ?? 'None'}',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 6),
        Text(
          'Capacity: ${node['current_qty'] ?? 0} / ${node['max_capacity_qty'] ?? 0} ${node['capacity_unit'] ?? ''}',
          style: theme.textTheme.bodySmall,
        ),
        const Divider(height: 20),
        Text(
          'Stock in This Location (${binItems.length})',
          style: theme.textTheme.labelMedium?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        if (binItems.isEmpty)
          const Text('No stock currently allocated to this node.')
        else
          for (final item in binItems)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                dense: true,
                title: Text('${item['product_name']} (${item['sku']})'),
                subtitle: Text(
                  'Bin Qty: ${item['quantity']} • On-Hand: ${item['on_hand_qty']}'
                  '${item['stock_value'] != null ? ' • ₹${item['stock_value']}' : ''}',
                ),
              ),
            ),
      ],
    );
  }

  Widget _buildLedgerTab(ThemeData theme) {
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Text(
          'Unassigned Location Stock (${_unassigned.length})',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 6),
        if (_unassigned.isEmpty)
          const Text('All location stock is reconciled into bins.')
        else
          ThqResponsiveTable(
            emptyMessage: 'All location stock is reconciled into bins.',
            columns: const [
              ThqResponsiveColumn(title: 'SKU', flex: 2),
              ThqResponsiveColumn(title: 'Product', flex: 4),
              ThqResponsiveColumn(
                title: 'On Hand',
                flex: 2,
                alignment: Alignment.centerRight,
                isNumeric: true,
              ),
              ThqResponsiveColumn(
                title: 'In Bins',
                flex: 2,
                alignment: Alignment.centerRight,
                isNumeric: true,
              ),
              ThqResponsiveColumn(
                title: 'Unassigned',
                flex: 2,
                alignment: Alignment.centerRight,
                isNumeric: true,
              ),
              ThqResponsiveColumn(
                title: 'Action',
                flex: 2,
                alignment: Alignment.centerRight,
              ),
            ],
            rows: [
              for (final u in _unassigned)
                ThqResponsiveRow(
                  cardTitle: Text(
                    '${u['product_name']} · ${u['variant_name']}',
                  ),
                  cardBadge: Text('SKU ${u['sku'] ?? ''}'),
                  cardFields: [
                    ('On Hand', '${u['on_hand_qty']}'),
                    ('In Bins', '${u['binned_qty']}'),
                    ('Unassigned', '${u['unassigned_qty']}'),
                  ],
                  onViewDetails: _canManage
                      ? () => _openPutawayDialog(
                          preselectedVariantId: u['variant_id']?.toString(),
                        )
                      : null,
                  cells: [
                    Text(
                      u['sku']?.toString() ?? '',
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      '${u['product_name']} · ${u['variant_name']}',
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text('${u['on_hand_qty']}'),
                    Text('${u['binned_qty']}'),
                    Text('${u['unassigned_qty']}'),
                    if (_canManage)
                      TextButton(
                        onPressed: () => _openPutawayDialog(
                          preselectedVariantId: u['variant_id']?.toString(),
                        ),
                        child: const Text('Assign Bin'),
                      )
                    else
                      const SizedBox.shrink(),
                  ],
                ),
            ],
          ),
        const Divider(height: 28),
        Text(
          'Allocated Bin Balances (${_balances.length})',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 6),
        ThqResponsiveTable(
          emptyMessage: 'No bin balances recorded for this location yet.',
          columns: const [
            ThqResponsiveColumn(title: 'Bin Code', flex: 2),
            ThqResponsiveColumn(title: 'SKU', flex: 2),
            ThqResponsiveColumn(title: 'Product', flex: 4),
            ThqResponsiveColumn(
              title: 'Bin Qty',
              flex: 2,
              alignment: Alignment.centerRight,
              isNumeric: true,
            ),
            ThqResponsiveColumn(
              title: 'Location On Hand',
              flex: 2,
              alignment: Alignment.centerRight,
              isNumeric: true,
            ),
          ],
          rows: [
            for (final b in _balances)
              ThqResponsiveRow(
                cardTitle: Text(
                  '${b['node_code'] ?? ''} · ${b['product_name']}',
                ),
                cardBadge: Text('SKU ${b['sku'] ?? ''}'),
                cardFields: [
                  ('Bin Qty', '${b['quantity']}'),
                  ('Location On Hand', '${b['on_hand_qty']}'),
                ],
                cells: [
                  Text(
                    b['node_code']?.toString() ?? '',
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    b['sku']?.toString() ?? '',
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text('${b['product_name']}', overflow: TextOverflow.ellipsis),
                  Text('${b['quantity']}'),
                  Text('${b['on_hand_qty']}'),
                ],
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildPickTab(ThemeData theme) {
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        if (_pickTasks.isEmpty)
          const Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text('No active pick or putaway tasks in this location.'),
            ),
          )
        else
          for (final task in _pickTasks)
            Card(
              margin: const EdgeInsets.only(bottom: 12),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${task['task_number']} (${task['task_type']}) • ${task['status']}',
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 8),
                    for (final line in _mapList(task['lines']))
                      ListTile(
                        dense: true,
                        title: Text('${line['product_name']} (${line['sku']})'),
                        subtitle: Text(
                          'From ${line['source_node_code'] ?? 'Receiving'} → ${line['target_node_code'] ?? 'Dispatch'} • ${line['completed_qty']}/${line['requested_qty']}',
                        ),
                        trailing: line['status'] == 'completed'
                            ? const Chip(label: Text('Done'))
                            : _canManage
                            ? FilledButton(
                                onPressed:
                                    _submittingPickLineId ==
                                        line['id']?.toString()
                                    ? null
                                    : () async {
                                        final lid =
                                            line['id']?.toString() ?? '';
                                        final req =
                                            ((line['requested_qty'] as num?) ??
                                                    1)
                                                .toDouble() -
                                            ((line['completed_qty'] as num?) ??
                                                    0)
                                                .toDouble();
                                        if (req <= 0 || lid.isEmpty) return;
                                        setState(
                                          () => _submittingPickLineId = lid,
                                        );
                                        try {
                                          await _service.confirmPickLine(
                                            tenantId: _tenantId,
                                            lineId: lid,
                                            qty: req,
                                            idempotencyKey:
                                                'PICK-$lid-${DateTime.now().millisecondsSinceEpoch}',
                                          );
                                          await _loadAll();
                                        } catch (e) {
                                          if (mounted) {
                                            ThqNotify.showSnackBar(
                                              context,
                                              SnackBar(
                                                content: Text(
                                                  'Pick confirmation failed: $e',
                                                ),
                                              ),
                                            );
                                          }
                                        } finally {
                                          if (mounted) {
                                            setState(
                                              () =>
                                                  _submittingPickLineId = null,
                                            );
                                          }
                                        }
                                      },
                                child:
                                    _submittingPickLineId ==
                                        line['id']?.toString()
                                    ? const SizedBox.square(
                                        dimension: 14,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Text('Confirm'),
                              )
                            : null,
                      ),
                  ],
                ),
              ),
            ),
      ],
    );
  }

  Widget _buildStockpilesTab(ThemeData theme) {
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Material Yard Stockpiles — Weighbridge vs Volumetric Estimates',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (_canManage)
              FilledButton.icon(
                onPressed: _openStockpileDialog,
                icon: const Icon(Icons.add, size: 16),
                label: const Text('Add Stockpile Survey'),
              ),
          ],
        ),
        const SizedBox(height: 10),
        if (_stockpiles.isEmpty)
          const Text('No yard stockpiles surveyed yet for this branch.')
        else
          LayoutBuilder(
            builder: (context, constraints) {
              final cardWidth = constraints.maxWidth < 360
                  ? constraints.maxWidth
                  : 310.0;
              return Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  for (final s in _stockpiles)
                    SizedBox(
                      width: cardWidth,
                      child: Card(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Icon(
                                    Icons.landscape_outlined,
                                    size: 18,
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      s['material_name']?.toString() ?? '',
                                      style: theme.textTheme.titleSmall,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Chip(
                                visualDensity: VisualDensity.compact,
                                label: Text(
                                  s['is_estimated'] == true
                                      ? 'VOLUMETRIC ESTIMATE (${s['estimation_method']})'
                                      : 'WEIGHBRIDGE VERIFIED',
                                  style: const TextStyle(fontSize: 10),
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                'Estimated Qty: ${s['estimated_volume_qty']} ${s['unit_code']}',
                              ),
                              if (s['weighbridge_verified_qty'] != null)
                                Text(
                                  'Weighbridge Verified: ${s['weighbridge_verified_qty']} ${s['unit_code']}',
                                ),
                              if ((s['notes']?.toString() ?? '').isNotEmpty)
                                Text(
                                  s['notes'].toString(),
                                  style: theme.textTheme.bodySmall,
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
      ],
    );
  }
}
