import 'dart:math' as math;

import 'package:erp_core/erp_core.dart';
import 'package:flutter/material.dart';
import 'package:thq_ui/thq_ui.dart';

import '../../models/mobile_session.dart';
import '../../services/mobile_visual_inventory_offline_store.dart';

class MobileVisualInventoryPage extends StatefulWidget {
  final MobileSession session;
  final String? locationId;
  final MobileVisualInventoryService? service;

  const MobileVisualInventoryPage({
    super.key,
    required this.session,
    this.locationId,
    this.service,
  });

  @override
  State<MobileVisualInventoryPage> createState() =>
      _MobileVisualInventoryPageState();
}

class _MobileVisualInventoryPageState extends State<MobileVisualInventoryPage> {
  late final MobileVisualInventoryService _service;
  final _barcodeCtrl = TextEditingController();
  bool _loading = true;
  bool _syncing = false;
  bool _isCachedOffline = false;
  DateTime? _lastSyncedAt;
  String? _error;
  String? _scanBanner;

  List<Map<String, dynamic>> _nodes = const [];
  List<Map<String, dynamic>> _balances = const [];
  List<Map<String, dynamic>> _unassigned = const [];
  List<ThqOfflineOperationRecord> _outbox = const [];

  String get _locId {
    if (widget.locationId != null && widget.locationId!.isNotEmpty) {
      return widget.locationId!;
    }
    if (widget.session.locationId.isNotEmpty) {
      return widget.session.locationId;
    }
    return widget.session.locations.isNotEmpty
        ? widget.session.locations.first.id
        : '';
  }

  @override
  void initState() {
    super.initState();
    _service = widget.service ?? MobileVisualInventoryService();
    _load();
  }

  @override
  void dispose() {
    _barcodeCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final queue = await _service.store.fetchAll(
        tenantId: widget.session.tenantId,
      );
      Map<String, dynamic> boot = const {};
      var cached = false;
      DateTime? syncedAt;

      if (_locId.isNotEmpty) {
        try {
          boot = await _service.loadWorkspace(
            tenantId: widget.session.tenantId,
            locationId: _locId,
          );
          syncedAt = DateTime.now();
        } catch (e) {
          final snap = await _service.loadCachedWorkspace(
            tenantId: widget.session.tenantId,
            locationId: _locId,
          );
          if (snap != null && snap['payload'] is Map) {
            boot = Map<String, dynamic>.from(snap['payload'] as Map);
            cached = true;
            syncedAt = DateTime.tryParse(snap['cached_at']?.toString() ?? '');
            _error =
                'Showing offline cached stock — queued changes remain local.';
          } else {
            _error =
                'Offline or restricted (${e.toString()}) — queued changes remain local.';
          }
        }
      }
      if (!mounted) return;
      setState(() {
        _outbox = queue;
        _isCachedOffline = cached;
        _lastSyncedAt = syncedAt;
        if (boot.isNotEmpty) {
          _nodes = _list(boot['nodes']);
          _balances = _list(boot['bin_balances']);
          _unassigned = _list(boot['unassigned_stock']);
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

  List<Map<String, dynamic>> _list(dynamic raw) => (raw as List? ?? const [])
      .whereType<Map>()
      .map((e) => Map<String, dynamic>.from(e))
      .toList(growable: false);

  Future<void> _syncNow() async {
    if (_syncing) return;
    setState(() => _syncing = true);
    try {
      await _service.syncOutbox(
        tenantId: widget.session.tenantId,
        locationId: _locId.isEmpty ? null : _locId,
      );
      await _load();
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  void _handleBarcodeInput(String raw) {
    final code = raw.trim();
    if (code.isEmpty) return;
    _barcodeCtrl.text = code;
    final res = VisualInventoryEngine.lookupLocally(
      code: code,
      nodes: _nodes,
      balances: _balances,
      unassigned: _unassigned,
    );
    if (res.matchType == 'location' && res.node != null) {
      setState(() => _scanBanner = 'Location matched: ${res.node!['code']}');
      _openLocationDetailSheet(res.node!);
    } else if (res.matchType == 'product') {
      final locs = res.productLocations;
      setState(() {
        _scanBanner = locs.isEmpty
            ? 'Product "$code" matched (currently unassigned to bins).'
            : 'Product stored in: ${locs.map((l) => '${l['node_code']} (${l['quantity']})').join(', ')}';
      });
    } else {
      setState(() => _scanBanner = null);
    }
  }

  Future<void> _openCameraScanner() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Scan Product or Location Barcode',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              SizedBox(
                height: 260,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: ThqSmartScannerView(
                    onScan: (scan) {
                      Navigator.pop(ctx);
                      _handleBarcodeInput(scan.rawValue);
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openLocationDetailSheet(Map<String, dynamic> node) async {
    final nid = node['id']?.toString() ?? '';
    final occ = VisualInventoryEngine.summarizeNodeOccupancy(
      node: node,
      allNodes: _nodes,
      binBalances: _balances,
    );
    final scope = <String>{
      nid,
      ...VisualInventoryEngine.descendantNodeIds(nid, _nodes),
    };
    final items = _balances
        .where(
          (b) =>
              scope.contains(b['node_id']?.toString()) &&
              ((b['quantity'] as num?)?.toDouble() ?? 0) > 0,
        )
        .toList(growable: false);

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        minChildSize: 0.35,
        maxChildSize: 0.9,
        builder: (ctx, scrollCtrl) => ListView(
          controller: scrollCtrl,
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              '${node['code']} · ${node['name']}',
              style: Theme.of(
                ctx,
              ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              '${occ.tier.displayLabel} • Barcode: ${node['barcode'] ?? '-'} • ${occ.occupancyBadge}',
              style: Theme.of(ctx).textTheme.bodySmall,
            ),
            const SizedBox(height: 10),
            LinearProgressIndicator(
              minHeight: 7,
              value: occ.utilizationRatio.clamp(0.0, 1.0),
            ),
            const SizedBox(height: 6),
            Text(
              'SKUs: ${occ.distinctProducts} • Total: ${occ.totalQuantity} • Reserved: ${occ.reservedQuantity} • Free Capacity: ${occ.remainingCapacity}',
              style: Theme.of(ctx).textTheme.bodySmall,
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (_unassigned.isNotEmpty)
                  FilledButton.tonalIcon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      _openAssignSheet(
                        mode: 'putaway',
                        preselectedToNodeId: nid,
                      );
                    },
                    icon: const Icon(Icons.add_box_outlined, size: 16),
                    label: const Text('Putaway Here'),
                  ),
                if (items.isNotEmpty)
                  OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      _openAssignSheet(
                        mode: 'transfer',
                        preselectedFromNodeId: items.first['node_id']
                            ?.toString(),
                        preselectedVariantId: items.first['variant_id']
                            ?.toString(),
                      );
                    },
                    icon: const Icon(Icons.swap_horiz_rounded, size: 16),
                    label: const Text('Move Stock'),
                  ),
              ],
            ),
            const Divider(height: 20),
            if (items.isEmpty)
              const Text('This storage location is currently empty.')
            else
              for (final item in items)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('${item['product_name']} (${item['sku']})'),
                  subtitle: Text(
                    'Bin: ${item['node_code']} • Reserved: ${item['reserved_quantity'] ?? 0}',
                  ),
                  trailing: Text(
                    'Qty ${item['quantity']}',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
          ],
        ),
      ),
    );
  }

  Future<void> _openAssignSheet({
    String mode = 'putaway',
    String? preselectedVariantId,
    String? preselectedFromNodeId,
    String? preselectedToNodeId,
  }) async {
    final bins = _nodes
        .where(
          (n) => WarehouseNodeTier.parse(
            n['node_type']?.toString(),
          ).isStorageTarget,
        )
        .toList(growable: false);
    if (bins.isEmpty) return;

    final qtyCtrl = TextEditingController(text: '1');
    final noteCtrl = TextEditingController();
    String selectedMode = mode;
    String? fromNodeId = preselectedFromNodeId;
    String? toNodeId = preselectedToNodeId ?? bins.first['id']?.toString();
    String? variantId = preselectedVariantId;

    List<Map<String, dynamic>> productOptions() {
      if (selectedMode == 'putaway') return _unassigned;
      return _balances
          .where(
            (b) =>
                (fromNodeId == null ||
                    b['node_id']?.toString() == fromNodeId) &&
                ((b['quantity'] as num?)?.toDouble() ?? 0) > 0,
          )
          .toList(growable: false);
    }

    final initProds = productOptions();
    if (variantId == null && initProds.isNotEmpty) {
      variantId = initProds.first['variant_id']?.toString();
    }

    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          final prods = productOptions();
          return SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                16,
                16,
                16 + MediaQuery.viewInsetsOf(ctx).bottom,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Queue Mobile Stock Allocation',
                      style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 10),
                    SegmentedButton<String>(
                      segments: const [
                        ButtonSegment(value: 'putaway', label: Text('Putaway')),
                        ButtonSegment(
                          value: 'transfer',
                          label: Text('Transfer'),
                        ),
                      ],
                      selected: {selectedMode},
                      onSelectionChanged: (s) {
                        setS(() {
                          selectedMode = s.first;
                          if (selectedMode == 'transfer' &&
                              fromNodeId == null &&
                              _balances.isNotEmpty) {
                            fromNodeId = _balances.first['node_id']?.toString();
                          }
                          final nextProds = productOptions();
                          variantId = nextProds.isNotEmpty
                              ? nextProds.first['variant_id']?.toString()
                              : null;
                        });
                      },
                    ),
                    if (selectedMode == 'transfer') ...[
                      const SizedBox(height: 10),
                      DropdownButtonFormField<String?>(
                        isExpanded: true,
                        initialValue: fromNodeId,
                        decoration: const InputDecoration(
                          labelText: 'From Location',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        items: [
                          for (final b in bins)
                            DropdownMenuItem(
                              value: b['id']?.toString(),
                              child: Text('${b['code']} · ${b['name']}'),
                            ),
                        ],
                        onChanged: (v) => setS(() => fromNodeId = v),
                      ),
                    ],
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String?>(
                      isExpanded: true,
                      initialValue: variantId,
                      decoration: const InputDecoration(
                        labelText: 'Product / SKU',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      items: [
                        for (final p in prods)
                          DropdownMenuItem(
                            value: p['variant_id']?.toString(),
                            child: Text(
                              '${p['product_name']} (${p['sku']})',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (v) => setS(() => variantId = v),
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String?>(
                      isExpanded: true,
                      initialValue: toNodeId,
                      decoration: const InputDecoration(
                        labelText: 'Destination Rack / Shelf / Bin',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      items: [
                        for (final b in bins)
                          DropdownMenuItem(
                            value: b['id']?.toString(),
                            child: Text('${b['code']} · ${b['name']}'),
                          ),
                      ],
                      onChanged: (v) => setS(() => toNodeId = v),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        SizedBox(
                          width: 105,
                          child: TextField(
                            controller: qtyCtrl,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: const InputDecoration(
                              isDense: true,
                              labelText: 'Qty',
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: noteCtrl,
                            decoration: const InputDecoration(
                              isDense: true,
                              labelText: 'Note (optional)',
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: () => Navigator.pop(ctx, true),
                      icon: const Icon(Icons.check),
                      label: const Text('Queue & Sync When Online'),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );

    if (confirmed == true && variantId != null && toNodeId != null) {
      final qty = math.max(0.0, double.tryParse(qtyCtrl.text.trim()) ?? 0);
      if (qty <= 0) return;
      await _service.queueOfflineBinOperation(
        tenantId: widget.session.tenantId,
        locationId: _locId,
        operationType: selectedMode,
        payload: {
          'variant_id': variantId,
          'from_node_id': selectedMode == 'transfer' ? fromNodeId : null,
          'to_node_id': toNodeId,
          'quantity': qty,
          'movement_type': selectedMode,
          'note': noteCtrl.text.trim(),
        },
      );
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Queued movement. Tap Sync to apply to live inventory.',
            ),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pendingCount = _outbox
        .where(
          (r) =>
              r.status == 'pending' ||
              r.status == 'error' ||
              r.status == 'conflict',
        )
        .length;
    final q = _barcodeCtrl.text.trim().toLowerCase();
    final filteredNodes = _nodes
        .where((n) {
          if (q.isEmpty) return true;
          final nid = n['id']?.toString() ?? '';
          final matchNode =
              (n['code']?.toString().toLowerCase().contains(q) ?? false) ||
              (n['barcode']?.toString().toLowerCase().contains(q) ?? false) ||
              (n['name']?.toString().toLowerCase().contains(q) ?? false);
          if (matchNode) return true;
          return _balances.any(
            (b) =>
                b['node_id']?.toString() == nid &&
                ((b['product_name']?.toString().toLowerCase().contains(q) ??
                        false) ||
                    (b['sku']?.toString().toLowerCase().contains(q) ?? false) ||
                    (b['barcode']?.toString().toLowerCase().contains(q) ??
                        false)),
          );
        })
        .toList(growable: false);

    return ThqBarcodeWedgeListener(
      onScan: (code, _) => _handleBarcodeInput(code),
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Visual Inventory'),
          actions: [
            if (pendingCount > 0)
              TextButton.icon(
                onPressed: _syncing ? null : _syncNow,
                icon: _syncing
                    ? const SizedBox.square(
                        dimension: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.cloud_upload_outlined, size: 18),
                label: Text('Sync ($pendingCount)'),
              ),
            IconButton(
              tooltip: 'Camera Scan',
              onPressed: _openCameraScanner,
              icon: const Icon(Icons.qr_code_scanner),
            ),
            IconButton(
              tooltip: 'Refresh',
              onPressed: _load,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.all(14),
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      Chip(
                        visualDensity: VisualDensity.compact,
                        avatar: Icon(
                          _isCachedOffline
                              ? Icons.cloud_off_outlined
                              : Icons.cloud_done_outlined,
                          size: 15,
                        ),
                        label: Text(
                          _isCachedOffline
                              ? 'Offline Cache (${_lastSyncedAt != null ? '${_lastSyncedAt!.toLocal().hour.toString().padLeft(2, '0')}:${_lastSyncedAt!.toLocal().minute.toString().padLeft(2, '0')}' : 'Cached'})'
                              : 'Live Synced',
                          style: const TextStyle(fontSize: 11),
                        ),
                      ),
                      Chip(
                        visualDensity: VisualDensity.compact,
                        label: Text(
                          'Nodes: ${_nodes.length} • Bin Entries: ${_balances.length}',
                          style: const TextStyle(fontSize: 11),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (_error != null)
                    Card(
                      color: Theme.of(context).colorScheme.errorContainer,
                      child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: Row(
                          children: [
                            Icon(
                              Icons.error_outline,
                              color: Theme.of(context).colorScheme.error,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _error!,
                                style: TextStyle(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onErrorContainer,
                                ),
                              ),
                            ),
                            TextButton.icon(
                              onPressed: _load,
                              icon: const Icon(Icons.refresh, size: 16),
                              label: const Text('Retry'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _barcodeCtrl,
                          onChanged: (_) => setState(() {}),
                          onSubmitted: _handleBarcodeInput,
                          decoration: InputDecoration(
                            isDense: true,
                            prefixIcon: const Icon(Icons.qr_code_scanner),
                            hintText:
                                'Scan or type product SKU/barcode or bin code...',
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filledTonal(
                        tooltip: 'Open Camera Scanner',
                        onPressed: _openCameraScanner,
                        icon: const Icon(Icons.camera_alt_outlined),
                      ),
                    ],
                  ),
                  if (_scanBanner != null) ...[
                    const SizedBox(height: 8),
                    Card(
                      child: ListTile(
                        dense: true,
                        leading: const Icon(Icons.qr_code_2),
                        title: Text(_scanBanner!),
                        trailing: IconButton(
                          icon: const Icon(Icons.close, size: 16),
                          onPressed: () => setState(() => _scanBanner = null),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      FilledButton.icon(
                        onPressed: _nodes.isEmpty
                            ? null
                            : () => _openAssignSheet(
                                mode: _unassigned.isNotEmpty
                                    ? 'putaway'
                                    : 'transfer',
                              ),
                        icon: const Icon(Icons.add_box_outlined, size: 16),
                        label: const Text('Assign / Move Stock'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Warehouses, Racks & Bins (${filteredNodes.length})',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 6),
                  if (filteredNodes.isEmpty)
                    const Card(
                      child: Padding(
                        padding: EdgeInsets.all(16),
                        child: Text(
                          'No warehouse bins or nodes match this filter in the current branch.',
                        ),
                      ),
                    ),
                  for (final n in filteredNodes)
                    Builder(
                      builder: (context) {
                        final occ =
                            VisualInventoryEngine.summarizeNodeOccupancy(
                              node: n,
                              allNodes: _nodes,
                              binBalances: _balances,
                            );
                        return Card(
                          child: ListTile(
                            dense: true,
                            onTap: () => _openLocationDetailSheet(n),
                            leading: const Icon(Icons.grid_view_rounded),
                            title: Text('${n['code']} · ${n['name']}'),
                            subtitle: Text(
                              '${occ.tier.displayLabel} • ${occ.distinctProducts} SKUs • Qty ${occ.totalQuantity}/${occ.maxCapacity} (${occ.occupancyBadge})',
                            ),
                            trailing: const Icon(Icons.chevron_right),
                          ),
                        );
                      },
                    ),
                  if (_balances.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      'Bin Contents (${_balances.length})',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    for (final b in _balances)
                      ListTile(
                        dense: true,
                        title: Text('${b['node_code']} → ${b['product_name']}'),
                        subtitle: Text(
                          'SKU ${b['sku']} • Bin Qty ${b['quantity']}',
                        ),
                      ),
                  ],
                  if (_outbox.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      'Offline Queue (${_outbox.length})',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    for (final op in _outbox.take(10))
                      ListTile(
                        dense: true,
                        leading: Icon(
                          op.status == 'synced'
                              ? Icons.cloud_done_outlined
                              : op.status == 'conflict'
                              ? Icons.warning_amber_rounded
                              : Icons.schedule_outlined,
                          size: 18,
                        ),
                        title: Text('${op.operationType} (${op.status})'),
                        subtitle: Text(
                          op.lastError ?? op.createdAt.toIso8601String(),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing:
                            (op.status == 'conflict' || op.status == 'error') &&
                                _service.store
                                    is MobileSecureOfflineOperationStore
                            ? TextButton(
                                onPressed: () async {
                                  await (_service.store
                                          as MobileSecureOfflineOperationStore)
                                      .retryRecord(op.requestId);
                                  await _syncNow();
                                },
                                child: const Text('Retry'),
                              )
                            : null,
                      ),
                  ],
                ],
              ),
      ),
    );
  }
}
