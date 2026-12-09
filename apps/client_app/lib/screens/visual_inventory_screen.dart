import 'dart:math' as math;

import 'package:erp_core/erp_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:thq_ui/thq_ui.dart';

import '../models/client_session.dart';
import '../services/location_scope_service.dart';
import '../services/visual_inventory_service.dart';
import 'product_detail_screen.dart';
import 'visual_inventory/visual_inventory_assignment_dialog.dart';
import 'visual_inventory/visual_inventory_widgets.dart';

class VisualInventoryScreen extends StatefulWidget {
  final ClientSession session;
  final String? focusNodeId;
  final VisualInventoryService? service;

  const VisualInventoryScreen({
    super.key,
    required this.session,
    this.focusNodeId,
    this.service,
  });

  @override
  State<VisualInventoryScreen> createState() => _VisualInventoryScreenState();
}

class _VisualInventoryScreenState extends State<VisualInventoryScreen>
    with SingleTickerProviderStateMixin {
  late final VisualInventoryService _service;
  late final TabController _tabs;

  String? _locationId;
  bool _loading = true;
  String? _error;
  String? _submittingPickLineId;
  bool _showingCachedOffline = false;
  DateTime? _lastSyncedAt;
  bool _syncingOutbox = false;

  Map<String, dynamic>? _layout;
  List<Map<String, dynamic>> _nodes = const [];
  List<Map<String, dynamic>> _balances = const [];
  List<Map<String, dynamic>> _unassigned = const [];
  List<Map<String, dynamic>> _stockpiles = const [];
  List<Map<String, dynamic>> _pickTasks = const [];
  List<Map<String, dynamic>> _movements = const [];
  List<ThqOfflineOperationRecord> _offlineQueue = const [];
  Map<String, dynamic> _reconciliation = const {};

  // Selection, multi-select, copy/paste, undo/redo, draft state
  String? _selectedNodeId;
  final Set<String> _selectedIds = {};
  bool _multiSelectMode = false;
  bool _designerMode = false;
  bool _snapToGrid = true;
  bool _showGuides = true;
  bool _hasUnsavedDraft = false;
  bool _publishing = false;
  int _gridSize = 20;
  WarehouseNamingConvention _naming = const WarehouseNamingConvention();
  final LayoutUndoStack<List<Map<String, dynamic>>> _undoStack =
      LayoutUndoStack<List<Map<String, dynamic>>>();
  List<Map<String, dynamic>> _clipboardNodes = const [];

  // Heatmap & Filters
  VisualHeatmapMode _heatmapMode = VisualHeatmapMode.capacityUtilization;
  Map<String, Map<String, dynamic>> _heatmapByNode = const {};
  bool _heatmapMasked = false;
  String? _zoneFilterId;
  String? _rackFilterId;
  String _occupancyFilter = 'all'; // all | empty | partial | full | overcrowded
  final _filterSearchCtrl = TextEditingController();

  // Interactive canvas state
  final TransformationController _zoomController = TransformationController();
  final Map<String, Offset> _dragDeltas = {};
  final Map<String, Size> _resizeDeltas = {};
  List<CanvasAlignmentGuide> _activeGuides = const [];
  Set<String> _collidingIds = const {};

  String get _tenantId => widget.session.business.id;

  bool get _canEditLayout =>
      widget.session.hasRole('owner') ||
      widget.session.hasPermission('visual_inventory.layout_edit') ||
      widget.session.hasPermission('visual_inventory.manage_locations') ||
      widget.session.hasPermission('inventory.manage');

  bool get _canMoveStock =>
      widget.session.hasRole('owner') ||
      widget.session.hasPermission('visual_inventory.assign') ||
      widget.session.hasPermission('visual_inventory.move') ||
      widget.session.hasPermission('visual_inventory.approve') ||
      widget.session.hasPermission('inventory.manage');

  bool get _canPrintLabels =>
      _canEditLayout ||
      _canMoveStock ||
      widget.session.hasPermission('visual_inventory.labels');

  @override
  void initState() {
    super.initState();
    _service = widget.service ?? VisualInventoryService();
    _tabs = TabController(length: 4, vsync: this);
    final scoped = LocationScopeService.selectedLocationId.value;
    _locationId =
        scoped ??
        (widget.session.locations.isNotEmpty
            ? widget.session.locations.first.id
            : null);
    _selectedNodeId = widget.focusNodeId;
    if (_selectedNodeId != null) {
      _selectedIds.add(_selectedNodeId!);
    }
    _loadAll();
  }

  @override
  void dispose() {
    _tabs.dispose();
    _zoomController.dispose();
    _filterSearchCtrl.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> _cloneNodeList(List<Map<String, dynamic>> src) =>
      src.map((e) => Map<String, dynamic>.from(e)).toList();

  List<Map<String, dynamic>> _mapList(dynamic raw) => (raw as List? ?? const [])
      .whereType<Map>()
      .map((e) => Map<String, dynamic>.from(e))
      .toList(growable: false);

  Future<void> _loadAll({bool preserveDraft = false}) async {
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
      Map<String, dynamic> hm = const {};
      try {
        hm = await _service.heatmap(
          tenantId: _tenantId,
          locationId: loc,
          metric: _heatmapMode.apiKey,
        );
      } catch (_) {}

      final moves = await _service.fetchMovements(
        tenantId: _tenantId,
        locationId: loc,
        limit: 80,
      );
      final outbox = await _service.offlineStore.fetchAll(tenantId: _tenantId);

      if (!mounted) return;
      _applyBootstrapPayload(
        boot: boot,
        hm: hm,
        moves: moves,
        outbox: outbox,
        cachedOffline: false,
        syncedAt: DateTime.now(),
        preserveDraft: preserveDraft,
      );

      final lid = _layout?['id']?.toString();
      if (lid != null && !preserveDraft) {
        final draft = await _service.offlineStore.loadLayoutDraft(
          tenantId: _tenantId,
          locationId: loc,
          layoutId: lid,
        );
        if (draft != null && draft['nodes'] is List && mounted) {
          setState(() {
            _nodes = _mapList(draft['nodes']);
            _hasUnsavedDraft = true;
          });
        }
      }
    } catch (e) {
      final cached = await _service.loadCachedBootstrap(
        tenantId: _tenantId,
        locationId: loc,
      );
      final outbox = await _service.offlineStore.fetchAll(tenantId: _tenantId);
      if (cached != null && cached['payload'] is Map && mounted) {
        final payload = Map<String, dynamic>.from(cached['payload'] as Map);
        _applyBootstrapPayload(
          boot: payload,
          hm: const {},
          moves: const [],
          outbox: outbox,
          cachedOffline: true,
          syncedAt: DateTime.tryParse(cached['cached_at']?.toString() ?? ''),
          preserveDraft: preserveDraft,
        );
      } else if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  void _applyBootstrapPayload({
    required Map<String, dynamic> boot,
    required Map<String, dynamic> hm,
    required List<Map<String, dynamic>> moves,
    required List<ThqOfflineOperationRecord> outbox,
    required bool cachedOffline,
    required DateTime? syncedAt,
    required bool preserveDraft,
  }) {
    final nodes = _mapList(boot['nodes']);
    final hmMap = <String, Map<String, dynamic>>{};
    for (final h in _mapList(hm['nodes'])) {
      final nid = h['node_id']?.toString();
      if (nid != null) hmMap[nid] = h;
    }
    final layoutMap = boot['layout'] is Map
        ? Map<String, dynamic>.from(boot['layout'] as Map)
        : null;
    final namingRaw = layoutMap?['naming_convention'] is Map
        ? Map<String, dynamic>.from(layoutMap!['naming_convention'] as Map)
        : null;

    setState(() {
      _layout = layoutMap;
      _gridSize = (layoutMap?['grid_size'] as num?)?.toInt().clamp(5, 50) ?? 20;
      if (namingRaw != null) {
        _naming = WarehouseNamingConvention.fromMap(namingRaw);
      }
      if (!preserveDraft) {
        _nodes = nodes;
        _hasUnsavedDraft = false;
      }
      _balances = _mapList(boot['bin_balances']);
      _unassigned = _mapList(boot['unassigned_stock']);
      _stockpiles = _mapList(boot['stockpiles']);
      _pickTasks = _mapList(boot['pick_tasks']);
      _movements = moves;
      _offlineQueue = outbox;
      _reconciliation = boot['reconciliation_summary'] is Map
          ? Map<String, dynamic>.from(boot['reconciliation_summary'] as Map)
          : const {};
      _heatmapByNode = hmMap;
      _heatmapMasked = hm['masked'] == true;
      _showingCachedOffline = cachedOffline;
      _lastSyncedAt = syncedAt;
      if (_selectedNodeId == null && _nodes.isNotEmpty) {
        final firstBin = _nodes.cast<Map<String, dynamic>?>().firstWhere(
          (n) => const {'bin', 'shelf', 'rack'}.contains(n?['node_type']),
          orElse: () => _nodes.first,
        );
        _selectedNodeId = firstBin?['id']?.toString();
        if (_selectedNodeId != null) {
          _selectedIds
            ..clear()
            ..add(_selectedNodeId!);
        }
      }
      _loading = false;
    });
  }

  Future<void> _switchHeatmap(VisualHeatmapMode mode) async {
    final loc = _locationId;
    setState(() => _heatmapMode = mode);
    if (loc == null) return;
    try {
      final hm = await _service.heatmap(
        tenantId: _tenantId,
        locationId: loc,
        metric: mode.apiKey,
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

  Future<void> _autosaveDraft() async {
    final loc = _locationId;
    final lid = _layout?['id']?.toString();
    if (loc == null || lid == null) return;
    await _service.offlineStore.saveLayoutDraft(
      tenantId: _tenantId,
      locationId: loc,
      layoutId: lid,
      draft: {
        'nodes': _nodes,
        'saved_at': DateTime.now().toUtc().toIso8601String(),
      },
    );
  }

  void _mutateNodesWithUndo(List<Map<String, dynamic>> nextNodes) {
    _undoStack.recordBeforeMutation(_cloneNodeList(_nodes));
    setState(() {
      _nodes = nextNodes;
      _hasUnsavedDraft = true;
    });
    _autosaveDraft();
  }

  void _performUndo() {
    final prev = _undoStack.undo(_cloneNodeList(_nodes));
    if (prev == null) return;
    setState(() {
      _nodes = prev;
      _hasUnsavedDraft = true;
    });
    _autosaveDraft();
  }

  void _performRedo() {
    final next = _undoStack.redo(_cloneNodeList(_nodes));
    if (next == null) return;
    setState(() {
      _nodes = next;
      _hasUnsavedDraft = true;
    });
    _autosaveDraft();
  }

  Future<void> _publishDraftLayout() async {
    if (_layout == null ||
        _locationId == null ||
        !_canEditLayout ||
        _publishing) {
      return;
    }
    if (_collidingIds.isNotEmpty) {
      ThqNotify.showSnackBar(
        context,
        const SnackBar(
          content: Text(
            'Resolve highlighted overlapping locations before publishing.',
          ),
        ),
      );
      return;
    }
    setState(() => _publishing = true);
    try {
      final lid = _layout!['id'].toString();
      for (final n in _nodes) {
        await _service.saveNode(
          tenantId: _tenantId,
          locationId: _locationId!,
          layoutId: lid,
          nodeId: n['id']?.toString(),
          parentNodeId: n['parent_node_id']?.toString(),
          nodeType: n['node_type']?.toString() ?? 'bin',
          code: n['code']?.toString() ?? '',
          name: n['name']?.toString() ?? '',
          barcode: n['barcode']?.toString(),
          posX: (n['pos_x'] as num?)?.toDouble() ?? 60,
          posY: (n['pos_y'] as num?)?.toDouble() ?? 60,
          width: (n['width'] as num?)?.toDouble() ?? 120,
          height: (n['height'] as num?)?.toDouble() ?? 80,
          maxCapacityQty: (n['max_capacity_qty'] as num?)?.toDouble() ?? 100,
          capacityUnit: n['capacity_unit']?.toString() ?? 'UNITS',
          colorHex: n['color_hex']?.toString(),
          isFastMoving: n['is_fast_moving'] == true,
          status: n['status']?.toString() ?? 'active',
        );
      }
      try {
        await _service.publishLayout(
          tenantId: _tenantId,
          locationId: _locationId!,
          layoutId: lid,
        );
      } catch (_) {}
      await _service.offlineStore.clearLayoutDraft(
        tenantId: _tenantId,
        locationId: _locationId!,
        layoutId: lid,
      );
      _undoStack.clear();
      setState(() {
        _hasUnsavedDraft = false;
        _publishing = false;
      });
      await _loadAll();
      if (mounted) {
        ThqNotify.showSnackBar(
          context,
          const SnackBar(
            content: Text('Warehouse layout saved and published.'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _publishing = false);
        ThqNotify.showSnackBar(
          context,
          SnackBar(content: Text('Publish failed: $e')),
        );
      }
    }
  }

  Future<void> _discardDraft() async {
    final loc = _locationId;
    final lid = _layout?['id']?.toString();
    if (loc != null && lid != null) {
      await _service.offlineStore.clearLayoutDraft(
        tenantId: _tenantId,
        locationId: loc,
        layoutId: lid,
      );
    }
    _undoStack.clear();
    await _loadAll();
  }

  Future<void> _duplicateSelectedNodes({
    List<Map<String, dynamic>>? source,
  }) async {
    if (_layout == null || _locationId == null || !_canEditLayout) return;
    final targets =
        source ??
        _nodes
            .where(
              (n) =>
                  _selectedIds.contains(n['id']?.toString()) ||
                  n['id']?.toString() == _selectedNodeId,
            )
            .toList(growable: false);
    if (targets.isEmpty) return;

    final locCode = widget.session.locations
        .where((l) => l.id == _locationId)
        .map((l) => l.code)
        .firstOrNull;
    final currentCopy = _cloneNodeList(_nodes);

    try {
      for (final n in targets) {
        final tier = WarehouseNodeTier.parse(n['node_type']?.toString());
        final nextCode = VisualInventoryEngine.suggestNextNodeCode(
          tier: tier,
          existingNodes: currentCopy,
          warehouseCode: locCode,
          convention: _naming,
        );
        final saved = await _service.saveNode(
          tenantId: _tenantId,
          locationId: _locationId!,
          layoutId: _layout!['id'].toString(),
          parentNodeId: n['parent_node_id']?.toString(),
          nodeType: tier.name,
          code: nextCode,
          name: '${n['name']} Copy',
          barcode: 'LOC-$nextCode',
          posX: ((n['pos_x'] as num?)?.toDouble() ?? 60) + 24,
          posY: ((n['pos_y'] as num?)?.toDouble() ?? 60) + 24,
          width: (n['width'] as num?)?.toDouble() ?? 120,
          height: (n['height'] as num?)?.toDouble() ?? 80,
          maxCapacityQty: (n['max_capacity_qty'] as num?)?.toDouble() ?? 100,
          capacityUnit: n['capacity_unit']?.toString() ?? 'UNITS',
          colorHex: n['color_hex']?.toString(),
          isFastMoving: n['is_fast_moving'] == true,
        );
        if (saved['node'] is Map) {
          currentCopy.add(Map<String, dynamic>.from(saved['node'] as Map));
        }
      }
      await _loadAll();
    } catch (e) {
      if (mounted) {
        ThqNotify.showSnackBar(
          context,
          SnackBar(content: Text('Duplicate failed: $e')),
        );
      }
    }
  }

  Future<void> _deleteNodeWithConfirm(Map<String, dynamic> node) async {
    if (_locationId == null || !_canEditLayout) return;
    final occ = VisualInventoryEngine.summarizeNodeOccupancy(
      node: node,
      allNodes: _nodes,
      binBalances: _balances,
    );
    if (occ.totalQuantity > 0) {
      ThqNotify.showSnackBar(
        context,
        SnackBar(
          content: Text(
            '${node['code']} holds ${occ.totalQuantity} units. Transfer or pick stock before deleting.',
          ),
        ),
      );
      return;
    }
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove Warehouse Location?'),
        content: Text(
          'Delete "${node['code']} · ${node['name']}"? Only empty locations with no children can be removed.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      await _service.deleteOrArchiveNode(
        tenantId: _tenantId,
        locationId: _locationId!,
        node: node,
      );
      setState(() {
        _selectedIds.remove(node['id']?.toString());
        if (_selectedNodeId == node['id']?.toString()) _selectedNodeId = null;
      });
      await _loadAll();
    } catch (e) {
      if (mounted) {
        ThqNotify.showSnackBar(
          context,
          SnackBar(content: Text('Delete blocked: $e')),
        );
      }
    }
  }

  void _nudgeSelected(double dx, double dy) {
    if (!_designerMode || !_canEditLayout) return;
    final targets = _selectedIds.isNotEmpty ? _selectedIds : {?_selectedNodeId};
    if (targets.isEmpty) return;
    final updated = _cloneNodeList(_nodes);
    for (final n in updated) {
      if (targets.contains(n['id']?.toString())) {
        n['pos_x'] = math.max(
          12.0,
          ((n['pos_x'] as num?)?.toDouble() ?? 40) + dx,
        );
        n['pos_y'] = math.max(
          12.0,
          ((n['pos_y'] as num?)?.toDouble() ?? 40) + dy,
        );
      }
    }
    _mutateNodesWithUndo(updated);
  }

  Future<void> _openAddNodeDialog([Map<String, dynamic>? existing]) async {
    if (_layout == null || _locationId == null || !_canEditLayout) return;
    String type = existing?['node_type']?.toString() ?? 'bin';
    String? parentId = existing?['parent_node_id']?.toString();
    final locCode = widget.session.locations
        .where((l) => l.id == _locationId)
        .map((l) => l.code)
        .firstOrNull;
    final parentMap = parentId == null
        ? null
        : _nodes.cast<Map<String, dynamic>?>().firstWhere(
            (n) => n?['id']?.toString() == parentId,
            orElse: () => null,
          );
    final suggestedCode = existing != null
        ? existing['code']?.toString() ?? ''
        : VisualInventoryEngine.suggestNextNodeCode(
            tier: WarehouseNodeTier.parse(type),
            existingNodes: _nodes,
            parentNode: parentMap,
            warehouseCode: locCode,
            convention: _naming,
          );

    final codeCtrl = TextEditingController(text: suggestedCode);
    final nameCtrl = TextEditingController(
      text: existing?['name']?.toString() ?? suggestedCode,
    );
    final barcodeCtrl = TextEditingController(
      text: existing?['barcode']?.toString() ?? 'LOC-$suggestedCode',
    );
    final capCtrl = TextEditingController(
      text: (existing?['max_capacity_qty'] ?? 100).toString(),
    );
    final unitCtrl = TextEditingController(
      text: existing?['capacity_unit']?.toString() ?? 'UNITS',
    );
    String status = existing?['status']?.toString() ?? 'active';
    bool isFastMoving = existing?['is_fast_moving'] == true;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(
            existing == null ? 'Add Location Node' : 'Edit Location Node',
          ),
          content: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: math.min(420.0, MediaQuery.sizeOf(ctx).width - 48),
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    isExpanded: true,
                    initialValue: type,
                    decoration: const InputDecoration(
                      labelText: 'Location Type',
                      isDense: true,
                    ),
                    items: [
                      for (final t in WarehouseNodeTier.values)
                        DropdownMenuItem(
                          value: t.name,
                          child: Text(t.displayLabel),
                        ),
                    ],
                    onChanged: (v) {
                      final nextTier = WarehouseNodeTier.parse(v);
                      setS(() {
                        type = nextTier.name;
                        if (existing == null) {
                          final p = parentId == null
                              ? null
                              : _nodes.cast<Map<String, dynamic>?>().firstWhere(
                                  (n) => n?['id']?.toString() == parentId,
                                  orElse: () => null,
                                );
                          final nextCode =
                              VisualInventoryEngine.suggestNextNodeCode(
                                tier: nextTier,
                                existingNodes: _nodes,
                                parentNode: p,
                                warehouseCode: locCode,
                                convention: _naming,
                              );
                          codeCtrl.text = nextCode;
                          nameCtrl.text = nextCode;
                          barcodeCtrl.text = 'LOC-$nextCode';
                        }
                      });
                    },
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String?>(
                    isExpanded: true,
                    initialValue: parentId,
                    decoration: const InputDecoration(
                      labelText:
                          'Parent Warehouse / Zone / Aisle / Rack / Shelf',
                      isDense: true,
                    ),
                    items: [
                      const DropdownMenuItem(
                        value: null,
                        child: Text('Top Level'),
                      ),
                      for (final n in _nodes.where(
                        (n) =>
                            n['id']?.toString() !=
                                existing?['id']?.toString() &&
                            WarehouseNodeTier.parse(
                              n['node_type']?.toString(),
                            ).canContainChildren,
                      ))
                        DropdownMenuItem(
                          value: n['id']?.toString(),
                          child: Text('${n['code']} · ${n['name']}'),
                        ),
                    ],
                    onChanged: (v) {
                      setS(() {
                        parentId = v;
                        if (existing == null) {
                          final p = v == null
                              ? null
                              : _nodes.cast<Map<String, dynamic>?>().firstWhere(
                                  (n) => n?['id']?.toString() == v,
                                  orElse: () => null,
                                );
                          final nextCode =
                              VisualInventoryEngine.suggestNextNodeCode(
                                tier: WarehouseNodeTier.parse(type),
                                existingNodes: _nodes,
                                parentNode: p,
                                warehouseCode: locCode,
                                convention: _naming,
                              );
                          codeCtrl.text = nextCode;
                          nameCtrl.text = nextCode;
                          barcodeCtrl.text = 'LOC-$nextCode';
                        }
                      });
                    },
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: codeCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Location Code (e.g. WH01-Z01-R01-S01-B01)',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Display Name',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: barcodeCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Unique Location Barcode',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: capCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Capacity Qty',
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 100,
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
                    initialValue: status,
                    decoration: const InputDecoration(
                      labelText: 'Location Status',
                      isDense: true,
                    ),
                    items: const [
                      DropdownMenuItem(value: 'active', child: Text('Active')),
                      DropdownMenuItem(value: 'locked', child: Text('Locked')),
                      DropdownMenuItem(
                        value: 'maintenance',
                        child: Text('Maintenance'),
                      ),
                      DropdownMenuItem(
                        value: 'inactive',
                        child: Text('Inactive'),
                      ),
                    ],
                    onChanged: (v) => setS(() => status = v ?? 'active'),
                  ),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Fast-Moving Priority Zone/Bin'),
                    value: isFastMoving,
                    onChanged: (v) => setS(() => isFastMoving = v),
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
          posX: (existing?['pos_x'] as num?)?.toDouble() ?? 80,
          posY: (existing?['pos_y'] as num?)?.toDouble() ?? 80,
          width:
              (existing?['width'] as num?)?.toDouble() ??
              (type == 'zone' || type == 'warehouse' ? 320 : 120),
          height:
              (existing?['height'] as num?)?.toDouble() ??
              (type == 'zone' || type == 'warehouse' ? 220 : 84),
          maxCapacityQty: double.tryParse(capCtrl.text.trim()) ?? 100,
          capacityUnit: unitCtrl.text.trim().isEmpty
              ? 'UNITS'
              : unitCtrl.text.trim(),
          isFastMoving: isFastMoving,
          status: status,
        );
        await _loadAll();
      } catch (e) {
        if (mounted) {
          ThqNotify.showSnackBar(
            context,
            SnackBar(content: Text('Save location failed: $e')),
          );
        }
      }
    }
  }

  Future<void> _openAssignWizard({
    String mode = 'putaway',
    String? variantId,
    String? fromNodeId,
    String? toNodeId,
  }) async {
    if (_locationId == null || !_canMoveStock) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => VisualInventoryAssignWizardDialog(
        nodes: _nodes,
        balances: _balances,
        unassigned: _unassigned,
        initialMode: mode,
        preselectedVariantId: variantId,
        preselectedFromNodeId: fromNodeId,
        preselectedToNodeId: toNodeId,
        onConfirmMoves: (lines, queueOffline) async {
          if (queueOffline) {
            for (final line in lines) {
              await _service.queueOfflineMovement(
                tenantId: _tenantId,
                locationId: _locationId!,
                operationType: line['movement_type']?.toString() ?? 'putaway',
                payload: line,
              );
            }
          } else {
            for (final line in lines) {
              await _service.allocateBinStock(
                tenantId: _tenantId,
                locationId: _locationId!,
                variantId: line['variant_id']?.toString() ?? '',
                quantity: (line['quantity'] as num?)?.toDouble() ?? 0,
                movementType: line['movement_type']?.toString() ?? 'putaway',
                toNodeId: line['to_node_id']?.toString(),
                fromNodeId: line['from_node_id']?.toString(),
                note: line['note']?.toString() ?? '',
                idempotencyKey:
                    'VI-${DateTime.now().millisecondsSinceEpoch}-${line['variant_id'].toString().substring(0, math.min(6, line['variant_id'].toString().length))}',
              );
            }
          }
          await _loadAll();
        },
      ),
    );
    if (ok == true && mounted) {
      ThqNotify.showSnackBar(
        context,
        const SnackBar(content: Text('Warehouse stock allocation updated.')),
      );
    }
  }

  Future<void> _openBarcodeLookupDialog([String? prefillCode]) async {
    if (_locationId == null) return;
    await showDialog<void>(
      context: context,
      builder: (_) => VisualInventoryBarcodeDialog(
        onLookup: (code) => _service.lookupBarcode(
          tenantId: _tenantId,
          locationId: _locationId!,
          code: code,
          localNodes: _nodes,
          localBalances: _balances,
          localUnassigned: _unassigned,
        ),
        onNavigateToNode: _focusAndOpenNode,
        onOpenProductDetail: (vid) {
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) =>
                  ProductDetailScreen(session: widget.session, variantId: vid),
            ),
          );
        },
      ),
    );
  }

  Future<void> _handleBackgroundWedgeScan(String code) async {
    if (_locationId == null) return;
    final res = await _service.lookupBarcode(
      tenantId: _tenantId,
      locationId: _locationId!,
      code: code,
      localNodes: _nodes,
      localBalances: _balances,
      localUnassigned: _unassigned,
    );
    if (!mounted) return;
    if (res.matchType == 'location' && res.node != null) {
      _focusAndOpenNode(res.node!['id']?.toString() ?? '');
      ThqNotify.showSnackBar(
        context,
        SnackBar(
          content: Text(
            'Scanned ${res.node!['code']} (${res.nodeItems.length} product record(s))',
          ),
        ),
      );
    } else if (res.matchType == 'product' && res.productLocations.isNotEmpty) {
      _focusAndOpenNode(
        res.productLocations.first['node_id']?.toString() ?? '',
      );
      ThqNotify.showSnackBar(
        context,
        SnackBar(
          content: Text(
            'Product found in ${res.productLocations.length} bin(s): '
            '${res.productLocations.map((l) => '${l['node_code']} (${l['quantity']})').join(', ')}',
          ),
        ),
      );
    } else {
      await _openBarcodeLookupDialog(code);
    }
  }

  void _focusAndOpenNode(String nodeId) {
    if (nodeId.isEmpty) return;
    setState(() {
      _selectedNodeId = nodeId;
      _selectedIds
        ..clear()
        ..add(nodeId);
    });
    _tabs.animateTo(0);
  }

  Future<void> _syncOfflineOutbox() async {
    if (_syncingOutbox || _locationId == null) return;
    setState(() => _syncingOutbox = true);
    try {
      final summary = await _service.syncOfflineQueue(
        tenantId: _tenantId,
        locationId: _locationId,
      );
      await _loadAll();
      if (mounted) {
        ThqNotify.showSnackBar(
          context,
          SnackBar(
            content: Text(
              'Offline sync finished — synced: ${summary['synced'] ?? 0}, failed/conflict: ${summary['failed'] ?? 0}',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _syncingOutbox = false);
    }
  }

  Future<void> _openStockpileDialog() async {
    if (_locationId == null || !_canMoveStock) return;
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

  List<Map<String, dynamic>> get _filteredNodes {
    final q = _filterSearchCtrl.text.trim().toLowerCase();
    Set<String>? scopeFilter;
    if (_rackFilterId != null) {
      scopeFilter = {
        _rackFilterId!,
        ...VisualInventoryEngine.descendantNodeIds(_rackFilterId!, _nodes),
      };
    } else if (_zoneFilterId != null) {
      scopeFilter = {
        _zoneFilterId!,
        ...VisualInventoryEngine.descendantNodeIds(_zoneFilterId!, _nodes),
      };
    }

    return _nodes
        .where((n) {
          final nid = n['id']?.toString() ?? '';
          if (scopeFilter != null && !scopeFilter.contains(nid)) return false;
          final occ = VisualInventoryEngine.summarizeNodeOccupancy(
            node: n,
            allNodes: _nodes,
            binBalances: _balances,
          );
          if (_occupancyFilter == 'empty' && !occ.isEmpty) return false;
          if (_occupancyFilter == 'partial' && (occ.isEmpty || occ.isFull)) {
            return false;
          }
          if (_occupancyFilter == 'full' && !occ.isFull) return false;
          if (_occupancyFilter == 'overcrowded' && !occ.isOvercrowded) {
            return false;
          }

          if (q.isEmpty) return true;
          final matchesNode =
              (n['code']?.toString().toLowerCase().contains(q) ?? false) ||
              (n['name']?.toString().toLowerCase().contains(q) ?? false) ||
              (n['barcode']?.toString().toLowerCase().contains(q) ?? false);
          if (matchesNode) return true;
          final matchesProduct = _balances.any(
            (b) =>
                b['node_id']?.toString() == nid &&
                ((b['product_name']?.toString().toLowerCase().contains(q) ??
                        false) ||
                    (b['sku']?.toString().toLowerCase().contains(q) ?? false) ||
                    (b['barcode']?.toString().toLowerCase().contains(q) ??
                        false)),
          );
          return matchesProduct;
        })
        .toList(growable: false);
  }

  Color _heatColor(
    double intensity,
    WarehouseNodeTier tier,
    String status,
    ThemeData theme,
  ) {
    if (status != 'active') {
      return theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.7);
    }
    if (_heatmapMasked) return theme.colorScheme.surfaceContainerHighest;
    if (tier == WarehouseNodeTier.zone || tier == WarehouseNodeTier.warehouse) {
      return theme.colorScheme.primary.withValues(alpha: 0.06);
    }
    if (_heatmapMode == VisualHeatmapMode.availableCapacity ||
        _heatmapMode == VisualHeatmapMode.emptyLocations) {
      if (intensity >= 0.7) return Colors.teal.withValues(alpha: 0.24);
      if (intensity >= 0.35) return Colors.blue.withValues(alpha: 0.16);
      return Colors.amber.withValues(alpha: 0.2);
    }
    if (intensity <= 0.05) return Colors.teal.withValues(alpha: 0.14);
    if (intensity < 0.45) return Colors.blue.withValues(alpha: 0.18);
    if (intensity < 0.78) return Colors.amber.withValues(alpha: 0.25);
    return Colors.redAccent.withValues(alpha: 0.28);
  }

  IconData _heatIcon(double intensity, WarehouseNodeTier tier, String status) {
    if (status == 'locked') return Icons.lock_outline;
    if (status == 'maintenance') return Icons.build_outlined;
    if (tier == WarehouseNodeTier.weighbridge) return Icons.scale_outlined;
    if (tier == WarehouseNodeTier.stockpile) return Icons.landscape_outlined;
    if (tier == WarehouseNodeTier.rack) return Icons.view_column_outlined;
    if (tier == WarehouseNodeTier.shelf) return Icons.view_agenda_outlined;
    if (intensity >= 0.78) return Icons.priority_high_rounded;
    if (intensity >= 0.45) return Icons.trending_up_rounded;
    return Icons.inventory_2_outlined;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final selectedNode = _nodes.cast<Map<String, dynamic>?>().firstWhere(
      (n) => n?['id']?.toString() == _selectedNodeId,
      orElse: () => null,
    );

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true):
            _performUndo,
        const SingleActivator(LogicalKeyboardKey.keyY, control: true):
            _performRedo,
        const SingleActivator(LogicalKeyboardKey.keyD, control: true): () =>
            _duplicateSelectedNodes(),
        const SingleActivator(LogicalKeyboardKey.keyC, control: true): () {
          setState(() {
            _clipboardNodes = _cloneNodeList(
              _nodes
                  .where(
                    (n) =>
                        _selectedIds.contains(n['id']?.toString()) ||
                        n['id']?.toString() == _selectedNodeId,
                  )
                  .toList(),
            );
          });
        },
        const SingleActivator(LogicalKeyboardKey.keyV, control: true): () {
          if (_clipboardNodes.isNotEmpty) {
            _duplicateSelectedNodes(source: _clipboardNodes);
          }
        },
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            _nudgeSelected(-_gridSize.toDouble(), 0),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            _nudgeSelected(_gridSize.toDouble(), 0),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _nudgeSelected(0, -_gridSize.toDouble()),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _nudgeSelected(0, _gridSize.toDouble()),
      },
      child: ThqBarcodeWedgeListener(
        onScan: (code, _) => _handleBackgroundWedgeScan(code),
        child: Scaffold(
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
                    text: 'Bin Ledger & Recommendations',
                  ),
                  Tab(
                    icon: Icon(Icons.qr_code_scanner, size: 16),
                    text: 'Pick Tasks & History',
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
                          _buildPickAndHistoryTab(theme),
                          _buildStockpilesTab(theme),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTopHeader(ThemeData theme) {
    final onHand = _reconciliation['total_on_hand'] ?? 0;
    final binned = _reconciliation['total_binned'] ?? 0;
    final unassigned = _reconciliation['unassigned_qty'] ?? 0;
    final totalReserved = _balances.fold<double>(
      0,
      (s, b) => s + ((b['reserved_quantity'] as num?)?.toDouble() ?? 0),
    );
    final ok = _reconciliation['invariant_satisfied'] != false;
    final pendingOffline = _offlineQueue
        .where(
          (r) =>
              r.status == 'pending' ||
              r.status == 'error' ||
              r.status == 'conflict',
        )
        .length;
    final syncLabel = _showingCachedOffline
        ? 'Offline Cache (${_lastSyncedAt != null ? '${_lastSyncedAt!.toLocal().hour.toString().padLeft(2, '0')}:${_lastSyncedAt!.toLocal().minute.toString().padLeft(2, '0')}' : 'Cached'})'
        : 'Live Ledger';

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: theme.dividerColor)),
        color: theme.colorScheme.surface,
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.grid_view_rounded, size: 20),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  'THQ Visual Inventory',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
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
                      child: Text(
                        '${loc.code} · ${loc.name}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (v) {
                  if (v != null && v != _locationId) {
                    setState(() {
                      _locationId = v;
                      _selectedNodeId = null;
                      _selectedIds.clear();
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
            label: Text(
              'Reserved: ${totalReserved.toStringAsFixed(totalReserved % 1 == 0 ? 0 : 1)}',
            ),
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
          Chip(
            visualDensity: VisualDensity.compact,
            avatar: Icon(
              _showingCachedOffline
                  ? Icons.cloud_off_outlined
                  : Icons.cloud_done_outlined,
              size: 15,
            ),
            label: Text(syncLabel),
          ),
          if (pendingOffline > 0)
            FilledButton.tonalIcon(
              onPressed: _syncingOutbox ? null : _syncOfflineOutbox,
              icon: const Icon(Icons.sync, size: 16),
              label: Text('Sync ($pendingOffline)'),
            ),
          OutlinedButton.icon(
            onPressed: _openBarcodeLookupDialog,
            icon: const Icon(Icons.qr_code_scanner, size: 16),
            label: const Text('Scan Product / Bin'),
          ),
          IconButton(
            tooltip: 'Refresh Live Stock',
            onPressed: _loadAll,
            icon: const Icon(Icons.refresh, size: 18),
          ),
        ],
      ),
    );
  }

  List<({Map<String, dynamic> node, Rect rect})> _resolvedCanvasNodes(
    List<Map<String, dynamic>> visibleNodes,
    double minWidth,
  ) {
    final sorted = [...visibleNodes]
      ..sort((a, b) {
        final ta = WarehouseNodeTier.parse(
          a['node_type']?.toString(),
        ).hierarchyDepth;
        final tb = WarehouseNodeTier.parse(
          b['node_type']?.toString(),
        ).hierarchyDepth;
        if (ta != tb) return ta.compareTo(tb);
        return (a['code']?.toString() ?? '').compareTo(
          b['code']?.toString() ?? '',
        );
      });

    final placedByTier = <int, List<Rect>>{};
    final out = <({Map<String, dynamic> node, Rect rect})>[];

    for (final node in sorted) {
      final nid = node['id']?.toString() ?? '';
      final tier = WarehouseNodeTier.parse(node['node_type']?.toString());
      final delta = _dragDeltas[nid] ?? Offset.zero;
      final rDelta = _resizeDeltas[nid] ?? Size.zero;
      var x = ((node['pos_x'] as num?)?.toDouble() ?? 40) + delta.dx;
      var y = ((node['pos_y'] as num?)?.toDouble() ?? 40) + delta.dy;
      final rawW =
          ((node['width'] as num?)?.toDouble() ??
              (tier.hierarchyDepth <= 2 ? 260 : 140)) +
          rDelta.width;
      final rawH =
          ((node['height'] as num?)?.toDouble() ??
              (tier.hierarchyDepth <= 2 ? 180 : 84)) +
          rDelta.height;
      final w = tier.hierarchyDepth <= 2
          ? math.max(rawW, 180.0)
          : math.max(rawW, 96.0);
      final h = tier.hierarchyDepth <= 2
          ? math.max(rawH, 120.0)
          : math.max(rawH, 64.0);
      x = math.max(12.0, x);
      y = math.max(12.0, y);

      final peers = placedByTier.putIfAbsent(tier.hierarchyDepth, () => []);
      var candidate = Rect.fromLTWH(x, y, w, h);
      if (delta == Offset.zero &&
          !_designerMode &&
          peers.any((p) => p.overlaps(candidate))) {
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
    final nextScale = (scale * factor).clamp(0.4, 2.5);
    final ratio = nextScale / scale;
    current.scaleByDouble(ratio, ratio, 1.0, 1.0);
    setState(() => _zoomController.value = current);
  }

  void _fitToScreen(double canvasW, double canvasH, Size viewportSize) {
    final sx = (viewportSize.width - 40) / math.max(1.0, canvasW);
    final sy = (viewportSize.height - 40) / math.max(1.0, canvasH);
    final scale = math.min(sx, sy).clamp(0.4, 1.25);
    final m = Matrix4.identity()..scaleByDouble(scale, scale, 1.0, 1.0);
    setState(() => _zoomController.value = m);
  }

  Widget _buildMapTab(ThemeData theme, Map<String, dynamic>? selectedNode) {
    final visibleNodes = _filteredNodes;
    final overlay = VisualInventoryEngine.computeHeatmapOverlay(
      mode: _heatmapMode,
      nodes: _nodes,
      balances: _balances,
      serverHeatmap: _heatmapByNode,
    );
    final baseCw = (_layout?['canvas_width'] as num?)?.toDouble() ?? 1200;
    final baseCh = (_layout?['canvas_height'] as num?)?.toDouble() ?? 760;
    final laidOut = _resolvedCanvasNodes(visibleNodes, baseCw);
    final cw = laidOut.fold<double>(
      baseCw,
      (m, e) => math.max(m, e.rect.right + 48),
    );
    final ch = laidOut.fold<double>(
      baseCh,
      (m, e) => math.max(m, e.rect.bottom + 48),
    );

    final zones = _nodes
        .where(
          (n) => const {'zone', 'warehouse', 'floor'}.contains(n['node_type']),
        )
        .toList(growable: false);
    final racks = _nodes
        .where((n) => n['node_type'] == 'rack')
        .toList(growable: false);

    final toolbarBox = Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
      child: LayoutBuilder(
        builder: (context, constraints) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: math.min(185.0, constraints.maxWidth),
                    child: DropdownButtonFormField<VisualHeatmapMode>(
                      initialValue: _heatmapMode,
                      isDense: true,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Heatmap Mode',
                        isDense: true,
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        border: OutlineInputBorder(),
                      ),
                      items: [
                        for (final m in VisualHeatmapMode.values)
                          DropdownMenuItem(
                            value: m,
                            child: Text(
                              m.label,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                      ],
                      onChanged: (v) {
                        if (v != null) _switchHeatmap(v);
                      },
                    ),
                  ),
                  SizedBox(
                    width: math.min(180.0, constraints.maxWidth),
                    child: TextField(
                      controller: _filterSearchCtrl,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        isDense: true,
                        prefixIcon: Icon(Icons.search, size: 15),
                        hintText: 'Filter bin / SKU / item...',
                        border: OutlineInputBorder(),
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                      ),
                    ),
                  ),
                  if (zones.isNotEmpty)
                    SizedBox(
                      width: 125,
                      child: DropdownButtonFormField<String?>(
                        isExpanded: true,
                        isDense: true,
                        initialValue: _zoneFilterId,
                        decoration: const InputDecoration(
                          labelText: 'Zone',
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 6,
                          ),
                          border: OutlineInputBorder(),
                        ),
                        items: [
                          const DropdownMenuItem(
                            value: null,
                            child: Text('All Zones'),
                          ),
                          for (final z in zones)
                            DropdownMenuItem(
                              value: z['id']?.toString(),
                              child: Text(
                                z['code']?.toString() ?? '',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: (v) => setState(() => _zoneFilterId = v),
                      ),
                    ),
                  if (racks.isNotEmpty)
                    SizedBox(
                      width: 125,
                      child: DropdownButtonFormField<String?>(
                        isExpanded: true,
                        isDense: true,
                        initialValue: _rackFilterId,
                        decoration: const InputDecoration(
                          labelText: 'Rack',
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 6,
                          ),
                          border: OutlineInputBorder(),
                        ),
                        items: [
                          const DropdownMenuItem(
                            value: null,
                            child: Text('All Racks'),
                          ),
                          for (final r in racks)
                            DropdownMenuItem(
                              value: r['id']?.toString(),
                              child: Text(
                                r['code']?.toString() ?? '',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: (v) => setState(() => _rackFilterId = v),
                      ),
                    ),
                  SizedBox(
                    width: 125,
                    child: DropdownButtonFormField<String>(
                      isExpanded: true,
                      isDense: true,
                      initialValue: _occupancyFilter,
                      decoration: const InputDecoration(
                        labelText: 'Status',
                        isDense: true,
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        border: OutlineInputBorder(),
                      ),
                      items: const [
                        DropdownMenuItem(value: 'all', child: Text('All')),
                        DropdownMenuItem(value: 'empty', child: Text('Empty')),
                        DropdownMenuItem(
                          value: 'partial',
                          child: Text('Partial'),
                        ),
                        DropdownMenuItem(value: 'full', child: Text('Full')),
                        DropdownMenuItem(
                          value: 'overcrowded',
                          child: Text('Overcrowded'),
                        ),
                      ],
                      onChanged: (v) =>
                          setState(() => _occupancyFilter = v ?? 'all'),
                    ),
                  ),
                  if (_zoneFilterId != null ||
                      _rackFilterId != null ||
                      _occupancyFilter != 'all' ||
                      _filterSearchCtrl.text.isNotEmpty)
                    TextButton.icon(
                      onPressed: () {
                        setState(() {
                          _zoneFilterId = null;
                          _rackFilterId = null;
                          _occupancyFilter = 'all';
                          _filterSearchCtrl.clear();
                        });
                      },
                      icon: const Icon(Icons.filter_alt_off, size: 15),
                      label: const Text('Reset'),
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
                        tooltip: 'Fit to screen',
                        visualDensity: VisualDensity.compact,
                        onPressed: () =>
                            _fitToScreen(cw, ch, MediaQuery.sizeOf(context)),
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
                  if (_canEditLayout) ...[
                    FilterChip(
                      avatar: const Icon(Icons.edit_location_alt, size: 14),
                      label: const Text(
                        'Designer',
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
                  ],
                  if (_canMoveStock)
                    FilledButton.icon(
                      onPressed: () => _openAssignWizard(
                        toNodeId: _selectedNodeId,
                        mode: _unassigned.isNotEmpty ? 'putaway' : 'transfer',
                      ),
                      icon: const Icon(Icons.move_to_inbox_outlined, size: 15),
                      label: const Text('Assign / Move'),
                    ),
                ],
              ),
              if (_designerMode && _canEditLayout) ...[
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    IconButton(
                      tooltip: 'Undo (Ctrl+Z)',
                      visualDensity: VisualDensity.compact,
                      onPressed: _undoStack.canUndo ? _performUndo : null,
                      icon: const Icon(Icons.undo, size: 18),
                    ),
                    IconButton(
                      tooltip: 'Redo (Ctrl+Y)',
                      visualDensity: VisualDensity.compact,
                      onPressed: _undoStack.canRedo ? _performRedo : null,
                      icon: const Icon(Icons.redo, size: 18),
                    ),
                    FilterChip(
                      label: const Text(
                        'Multi-Select',
                        style: TextStyle(fontSize: 11),
                      ),
                      selected: _multiSelectMode,
                      visualDensity: VisualDensity.compact,
                      onSelected: (v) => setState(() => _multiSelectMode = v),
                    ),
                    FilterChip(
                      label: Text(
                        'Snap (${_gridSize}px)',
                        style: const TextStyle(fontSize: 11),
                      ),
                      selected: _snapToGrid,
                      visualDensity: VisualDensity.compact,
                      onSelected: (v) => setState(() => _snapToGrid = v),
                    ),
                    FilterChip(
                      label: const Text(
                        'Guides',
                        style: TextStyle(fontSize: 11),
                      ),
                      selected: _showGuides,
                      visualDensity: VisualDensity.compact,
                      onSelected: (v) => setState(() => _showGuides = v),
                    ),
                    OutlinedButton.icon(
                      onPressed: _selectedNodeId == null
                          ? null
                          : () => _duplicateSelectedNodes(),
                      icon: const Icon(Icons.copy, size: 14),
                      label: const Text('Duplicate'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () async {
                        final res = await showDialog<WarehouseNamingConvention>(
                          context: context,
                          builder: (_) =>
                              VisualInventoryNamingDialog(initial: _naming),
                        );
                        if (res != null && mounted) {
                          setState(() => _naming = res);
                        }
                      },
                      icon: const Icon(Icons.badge_outlined, size: 14),
                      label: const Text('Naming'),
                    ),
                    if (_hasUnsavedDraft) ...[
                      FilledButton.icon(
                        onPressed: _publishing ? null : _publishDraftLayout,
                        icon: const Icon(Icons.publish, size: 14),
                        label: Text(
                          _publishing ? 'Publishing...' : 'Publish Draft',
                        ),
                      ),
                      TextButton(
                        onPressed: _discardDraft,
                        child: const Text('Discard Draft'),
                      ),
                    ],
                  ],
                ),
              ],
              const SizedBox(height: 4),
              _buildHeatmapLegend(theme),
            ],
          );
        },
      ),
    );

    final canvasViewportBox = Container(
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
          minScale: 0.35,
          maxScale: 2.5,
          child: SizedBox(
            width: cw,
            height: ch,
            child: Stack(
              children: [
                if (_designerMode && _snapToGrid)
                  CustomPaint(
                    size: Size(cw, ch),
                    painter: _GridPainter(
                      gridSize: _gridSize.toDouble(),
                      color: theme.dividerColor.withValues(alpha: 0.25),
                    ),
                  ),
                for (final item in laidOut)
                  _buildCanvasNode(
                    theme,
                    item.node,
                    item.rect,
                    overlay[item.node['id']?.toString() ?? ''],
                    cw,
                    ch,
                  ),
                if (_activeGuides.isNotEmpty)
                  CustomPaint(
                    size: Size(cw, ch),
                    painter: _GuidePainter(_activeGuides),
                  ),
              ],
            ),
          ),
        ),
      ),
    );

    Widget buildInspector({bool embed = false}) => selectedNode == null
        ? Padding(
            padding: const EdgeInsets.all(24),
            child: const Center(
              child: Text('Select a warehouse, rack, shelf, or bin'),
            ),
          )
        : VisualInventoryInspectorPanel(
            session: widget.session,
            node: selectedNode,
            allNodes: _nodes,
            balances: _balances,
            recentMovements: _movements,
            canEditLayout: _canEditLayout,
            canMoveStock: _canMoveStock,
            canPrintLabels: _canPrintLabels,
            embedInOuterScroll: embed,
            onEditNode: () => _openAddNodeDialog(selectedNode),
            onDeleteNode: () => _deleteNodeWithConfirm(selectedNode),
            onPrintBarcode: () => printLocationBarcodeLabel(
              context: context,
              session: widget.session,
              node: selectedNode,
            ),
            onSelectNode: (id) {
              setState(() {
                _selectedNodeId = id;
                _selectedIds
                  ..clear()
                  ..add(id);
              });
            },
            onOpenAssignment:
                ({variantId, fromNodeId, toNodeId, mode = 'putaway'}) =>
                    _openAssignWizard(
                      mode: mode,
                      variantId: variantId,
                      fromNodeId: fromNodeId,
                      toNodeId: toNodeId,
                    ),
          );

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 860) {
          final canvasH = math.max(
            240.0,
            math.min(360.0, constraints.maxHeight * 0.45),
          );
          return ListView(
            padding: EdgeInsets.zero,
            children: [
              toolbarBox,
              SizedBox(height: canvasH, child: canvasViewportBox),
              Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: theme.dividerColor)),
                  color: theme.colorScheme.surface,
                ),
                child: buildInspector(embed: true),
              ),
            ],
          );
        }
        return Row(
          children: [
            Expanded(
              child: Column(
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: math.max(120.0, constraints.maxHeight * 0.38),
                    ),
                    child: SingleChildScrollView(child: toolbarBox),
                  ),
                  Expanded(child: canvasViewportBox),
                ],
              ),
            ),
            Container(
              width: 340,
              decoration: BoxDecoration(
                border: Border(left: BorderSide(color: theme.dividerColor)),
                color: theme.colorScheme.surface,
              ),
              child: buildInspector(),
            ),
          ],
        );
      },
    );
  }

  Widget _buildHeatmapLegend(ThemeData theme) {
    return Wrap(
      spacing: 10,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          'Legend (${_heatmapMode.label}):',
          style: theme.textTheme.bodySmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        _LegendSwatch(
          color: Colors.teal.withValues(alpha: 0.4),
          label: 'Empty / Free',
        ),
        _LegendSwatch(
          color: Colors.blue.withValues(alpha: 0.4),
          label: 'Healthy',
        ),
        _LegendSwatch(
          color: Colors.amber.withValues(alpha: 0.5),
          label: 'Moderate',
        ),
        _LegendSwatch(
          color: Colors.redAccent.withValues(alpha: 0.5),
          label: 'High / Alert',
        ),
        if (_collidingIds.isNotEmpty)
          Text(
            '• ${_collidingIds.length} overlapping node(s)',
            style: TextStyle(color: theme.colorScheme.error, fontSize: 11),
          ),
      ],
    );
  }

  Widget _buildCanvasNode(
    ThemeData theme,
    Map<String, dynamic> node,
    Rect rect,
    ({double intensity, String rawLabel})? heat,
    double canvasW,
    double canvasH,
  ) {
    final nid = node['id']?.toString() ?? '';
    final tier = WarehouseNodeTier.parse(node['node_type']?.toString());
    final status = node['status']?.toString() ?? 'active';
    final selected = nid == _selectedNodeId || _selectedIds.contains(nid);
    final colliding = _collidingIds.contains(nid);
    final intensity = heat?.intensity ?? 0.0;
    final occ = VisualInventoryEngine.summarizeNodeOccupancy(
      node: node,
      allNodes: _nodes,
      binBalances: _balances,
    );

    return Positioned(
      left: rect.left,
      top: rect.top,
      width: rect.width,
      height: rect.height,
      child: GestureDetector(
        onTap: () {
          setState(() {
            _selectedNodeId = nid;
            if (_multiSelectMode) {
              if (_selectedIds.contains(nid)) {
                _selectedIds.remove(nid);
              } else {
                _selectedIds.add(nid);
              }
            } else {
              _selectedIds
                ..clear()
                ..add(nid);
            }
          });
        },
        onDoubleTap: _canEditLayout ? () => _openAddNodeDialog(node) : null,
        onPanUpdate: !_designerMode || !_canEditLayout
            ? null
            : (d) {
                final targets =
                    _selectedIds.contains(nid) && _selectedIds.isNotEmpty
                    ? _selectedIds
                    : {nid};
                setState(() {
                  for (final tid in targets) {
                    _dragDeltas[tid] =
                        (_dragDeltas[tid] ?? Offset.zero) + d.delta;
                  }
                  final liveX = rect.left + d.delta.dx;
                  final liveY = rect.top + d.delta.dy;
                  if (_showGuides) {
                    final snapped =
                        VisualInventoryEngine.computeAlignmentGuides(
                          movingNodeId: nid,
                          x: liveX,
                          y: liveY,
                          width: rect.width,
                          height: rect.height,
                          allNodes: _nodes,
                        );
                    _activeGuides = snapped.guides;
                  }
                  final hits = VisualInventoryEngine.findCollisions(
                    nodeId: nid,
                    x: liveX,
                    y: liveY,
                    width: rect.width,
                    height: rect.height,
                    tier: tier,
                    parentNodeId: node['parent_node_id']?.toString(),
                    allNodes: _nodes,
                  );
                  _collidingIds = hits.isEmpty ? {} : {nid, ...hits};
                });
              },
        onPanEnd: !_designerMode || !_canEditLayout
            ? null
            : (_) {
                final targets =
                    _selectedIds.contains(nid) && _selectedIds.isNotEmpty
                    ? _selectedIds.toSet()
                    : {nid};
                final updated = _cloneNodeList(_nodes);
                for (final n in updated) {
                  final id = n['id']?.toString() ?? '';
                  if (!targets.contains(id)) continue;
                  final delta = _dragDeltas.remove(id) ?? Offset.zero;
                  if (delta == Offset.zero) continue;
                  final rawX =
                      ((n['pos_x'] as num?)?.toDouble() ?? 40) + delta.dx;
                  final rawY =
                      ((n['pos_y'] as num?)?.toDouble() ?? 40) + delta.dy;
                  var nextX = VisualInventoryEngine.snapValue(
                    rawX,
                    _gridSize,
                    enabled: _snapToGrid,
                  );
                  var nextY = VisualInventoryEngine.snapValue(
                    rawY,
                    _gridSize,
                    enabled: _snapToGrid,
                  );
                  if (_showGuides && id == nid) {
                    final guideSnap =
                        VisualInventoryEngine.computeAlignmentGuides(
                          movingNodeId: nid,
                          x: nextX,
                          y: nextY,
                          width: rect.width,
                          height: rect.height,
                          allNodes: updated,
                        );
                    nextX = guideSnap.snappedX;
                    nextY = guideSnap.snappedY;
                  }
                  n['pos_x'] = nextX.clamp(
                    12.0,
                    math.max(12.0, canvasW - rect.width - 12),
                  );
                  n['pos_y'] = nextY.clamp(
                    12.0,
                    math.max(12.0, canvasH - rect.height - 12),
                  );
                }
                setState(() {
                  _activeGuides = const [];
                });
                _mutateNodesWithUndo(updated);
              },
        child: Stack(
          children: [
            Positioned.fill(
              child: Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: _heatColor(intensity, tier, status, theme),
                  borderRadius: BorderRadius.circular(
                    tier == WarehouseNodeTier.stockpile ? 28 : 8,
                  ),
                  border: Border.all(
                    color: colliding
                        ? theme.colorScheme.error
                        : selected
                        ? theme.colorScheme.primary
                        : theme.dividerColor,
                    width: (selected || colliding) ? 2.4 : 1.1,
                  ),
                  boxShadow: selected
                      ? [
                          BoxShadow(
                            color: theme.colorScheme.primary.withValues(
                              alpha: 0.22,
                            ),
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
                          Icon(_heatIcon(intensity, tier, status), size: 13),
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
                          if (occ.distinctProducts > 0)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.primaryContainer,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                '${occ.distinctProducts} SKU',
                                style: TextStyle(
                                  fontSize: 9,
                                  fontWeight: FontWeight.w700,
                                  color: theme.colorScheme.onPrimaryContainer,
                                ),
                              ),
                            ),
                        ],
                      ),
                      if (tier.hierarchyDepth >= 3)
                        Flexible(
                          child: Text(
                            node['name']?.toString() ?? '',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 10, height: 1.15),
                          ),
                        ),
                      if (tier.hierarchyDepth >= 3)
                        Text(
                          'Qty ${occ.totalQuantity.toStringAsFixed(occ.totalQuantity % 1 == 0 ? 0 : 1)}'
                          ' • ${heat?.rawLabel ?? ''}',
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
            if (_designerMode && _canEditLayout && selected)
              Positioned(
                right: 2,
                bottom: 2,
                child: GestureDetector(
                  onPanUpdate: (d) {
                    setState(() {
                      final prev = _resizeDeltas[nid] ?? Size.zero;
                      _resizeDeltas[nid] = Size(
                        prev.width + d.delta.dx,
                        prev.height + d.delta.dy,
                      );
                    });
                  },
                  onPanEnd: (_) {
                    final delta = _resizeDeltas.remove(nid) ?? Size.zero;
                    if (delta == Size.zero) return;
                    final updated = _cloneNodeList(_nodes);
                    for (final n in updated) {
                      if (n['id']?.toString() == nid) {
                        final rawW =
                            ((n['width'] as num?)?.toDouble() ?? 120) +
                            delta.width;
                        final rawH =
                            ((n['height'] as num?)?.toDouble() ?? 80) +
                            delta.height;
                        n['width'] = VisualInventoryEngine.snapValue(
                          math.max(96.0, rawW),
                          _gridSize,
                          enabled: _snapToGrid,
                        );
                        n['height'] = VisualInventoryEngine.snapValue(
                          math.max(64.0, rawH),
                          _gridSize,
                          enabled: _snapToGrid,
                        );
                      }
                    }
                    _mutateNodesWithUndo(updated);
                  },
                  child: Container(
                    width: 14,
                    height: 14,
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primary,
                      borderRadius: BorderRadius.circular(3),
                    ),
                    child: Icon(
                      Icons.open_in_full,
                      size: 10,
                      color: theme.colorScheme.onPrimary,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildLedgerTab(ThemeData theme) {
    final recommendations = VisualInventoryEngine.generateRecommendations(
      nodes: _nodes,
      balances: _balances,
      unassigned: _unassigned,
    );

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        if (_offlineQueue.isNotEmpty) ...[
          Text(
            'Offline Warehouse Queue (${_offlineQueue.length})',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          for (final op in _offlineQueue.take(8))
            Card(
              color: op.status == 'conflict'
                  ? theme.colorScheme.errorContainer.withValues(alpha: 0.45)
                  : null,
              child: ListTile(
                dense: true,
                leading: Icon(
                  op.status == 'synced'
                      ? Icons.cloud_done_outlined
                      : op.status == 'conflict'
                      ? Icons.warning_amber_rounded
                      : Icons.schedule_outlined,
                ),
                title: Text('${op.operationType} • ${op.status.toUpperCase()}'),
                subtitle: Text(
                  op.lastError ?? 'Queued ${op.createdAt.toLocal()}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          const Divider(height: 24),
        ],
        Row(
          children: [
            Expanded(
              child: Text(
                'Smart Location Recommendations (${recommendations.length})',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (_canMoveStock)
              FilledButton.icon(
                onPressed: () => _openAssignWizard(mode: 'putaway'),
                icon: const Icon(Icons.playlist_add_check, size: 16),
                label: const Text('Assign / Multi-Move'),
              ),
          ],
        ),
        const SizedBox(height: 6),
        if (recommendations.isEmpty)
          const Text('No storage optimization alerts for this location.')
        else
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final rec in recommendations.take(6))
                SizedBox(
                  width: 310,
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            rec.title,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(rec.subtitle, style: theme.textTheme.bodySmall),
                          const SizedBox(height: 6),
                          Align(
                            alignment: Alignment.centerRight,
                            child: Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              alignment: WrapAlignment.end,
                              children: [
                                if (rec.nodeId != null)
                                  TextButton(
                                    onPressed: () =>
                                        _focusAndOpenNode(rec.nodeId!),
                                    child: const Text('Locate'),
                                  ),
                                if (_canMoveStock &&
                                    (rec.category == 'putaway' ||
                                        rec.category == 'consolidate'))
                                  FilledButton.tonal(
                                    onPressed: () => _openAssignWizard(
                                      mode: rec.category == 'consolidate'
                                          ? 'transfer'
                                          : 'putaway',
                                      variantId: rec.variantId,
                                      fromNodeId: rec.secondaryNodeId,
                                      toNodeId: rec.nodeId,
                                    ),
                                    child: const Text('Prepare Move'),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        const Divider(height: 28),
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
                  onViewDetails: _canMoveStock
                      ? () => _openAssignWizard(
                          mode: 'putaway',
                          variantId: u['variant_id']?.toString(),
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
                    if (_canMoveStock)
                      TextButton(
                        onPressed: () => _openAssignWizard(
                          mode: 'putaway',
                          variantId: u['variant_id']?.toString(),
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
                onViewDetails: () =>
                    _focusAndOpenNode(b['node_id']?.toString() ?? ''),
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

  Widget _buildPickAndHistoryTab(ThemeData theme) {
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Text(
          'Guided Pick & Putaway Tasks (${_pickTasks.length})',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        if (_pickTasks.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text('No active pick or putaway tasks in this location.'),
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
                            : _canMoveStock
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
        const Divider(height: 28),
        Text(
          'Warehouse Bin Movement History (${_movements.length})',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        if (_movements.isEmpty)
          const Text('No bin movements recorded in this location yet.')
        else
          ThqResponsiveTable(
            emptyMessage: 'No bin movements recorded yet.',
            columns: const [
              ThqResponsiveColumn(title: 'Type', flex: 2),
              ThqResponsiveColumn(title: 'SKU / Product', flex: 4),
              ThqResponsiveColumn(title: 'From → To', flex: 3),
              ThqResponsiveColumn(
                title: 'Qty',
                flex: 1,
                alignment: Alignment.centerRight,
                isNumeric: true,
              ),
              ThqResponsiveColumn(title: 'Note', flex: 3),
            ],
            rows: [
              for (final m in _movements)
                ThqResponsiveRow(
                  cardTitle: Text(
                    '${m['movement_type']} · ${m['product_name'] ?? m['variant_id'] ?? ''}',
                  ),
                  cardBadge: Text('Qty ${m['quantity']}'),
                  cardFields: [
                    (
                      'From',
                      '${m['from_node_code'] ?? m['from_node_id'] ?? '-'}',
                    ),
                    ('To', '${m['to_node_code'] ?? m['to_node_id'] ?? '-'}'),
                  ],
                  cells: [
                    Text(m['movement_type']?.toString() ?? ''),
                    Text(
                      '${m['sku'] ?? ''} ${m['product_name'] ?? ''}'.trim(),
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      '${m['from_node_code'] ?? '-'} → ${m['to_node_code'] ?? '-'}',
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text('${m['quantity']}'),
                    Text(
                      m['note']?.toString() ?? '',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
            ],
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
            if (_canMoveStock)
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

class _LegendSwatch extends StatelessWidget {
  final Color color;
  final String label;
  const _LegendSwatch({required this.color, required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 11,
          height: 11,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        const SizedBox(width: 4),
        Text(label, style: const TextStyle(fontSize: 11)),
      ],
    );
  }
}

class _GridPainter extends CustomPainter {
  final double gridSize;
  final Color color;
  _GridPainter({required this.gridSize, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 0.7;
    for (double x = 0; x < size.width; x += gridSize) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
    for (double y = 0; y < size.height; y += gridSize) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _GridPainter oldDelegate) =>
      oldDelegate.gridSize != gridSize || oldDelegate.color != color;
}

class _GuidePainter extends CustomPainter {
  final List<CanvasAlignmentGuide> guides;
  _GuidePainter(this.guides);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.cyan
      ..strokeWidth = 1.4;
    for (final g in guides) {
      if (g.isVertical) {
        canvas.drawLine(
          Offset(g.offset, g.spanStart),
          Offset(g.offset, g.spanEnd),
          paint,
        );
      } else {
        canvas.drawLine(
          Offset(g.spanStart, g.offset),
          Offset(g.spanEnd, g.offset),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _GuidePainter oldDelegate) =>
      oldDelegate.guides != guides;
}
