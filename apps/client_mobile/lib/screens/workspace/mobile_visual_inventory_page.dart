import 'package:erp_core/erp_core.dart';
import 'package:flutter/material.dart';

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
  bool _queuing = false;
  String? _error;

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
      if (_locId.isNotEmpty) {
        try {
          boot = await _service.loadWorkspace(
            tenantId: widget.session.tenantId,
            locationId: _locId,
          );
        } catch (e) {
          _error = 'Offline or restricted (${e.toString()}) — queued changes remain local.';
        }
      }
      if (!mounted) return;
      setState(() {
        _outbox = queue;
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

  Future<void> _queueQuickPutaway() async {
    if (_queuing || _unassigned.isEmpty || _nodes.isEmpty) return;
    final bins = _nodes
        .where((n) => const {'bin', 'bay', 'shelf', 'rack'}.contains(n['node_type']))
        .toList(growable: false);
    if (bins.isEmpty) return;

    setState(() => _queuing = true);
    try {
      final sku = _unassigned.first;
      final bin = bins.first;
      await _service.queueOfflineBinOperation(
        tenantId: widget.session.tenantId,
        locationId: _locId,
        operationType: 'putaway',
        payload: {
          'variant_id': sku['variant_id'],
          'to_node_id': bin['id'],
          'quantity': 1.0,
          'movement_type': 'putaway',
          'note': 'Mobile field putaway ${sku['sku']} -> ${bin['code']}',
        },
      );
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Queued putaway: 1 x ${sku['sku']} -> ${bin['code']}. Tap Sync to push.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _queuing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pendingCount = _outbox
        .where((r) => r.status == 'pending' || r.status == 'error')
        .length;
    final q = _barcodeCtrl.text.trim().toLowerCase();
    final filteredNodes = _nodes.where((n) {
      if (q.isEmpty) return true;
      return (n['code']?.toString().toLowerCase().contains(q) ?? false) ||
          (n['barcode']?.toString().toLowerCase().contains(q) ?? false) ||
          (n['name']?.toString().toLowerCase().contains(q) ?? false);
    }).toList(growable: false);

    return Scaffold(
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
                                color: Theme.of(context).colorScheme.onErrorContainer,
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
                TextField(
                  controller: _barcodeCtrl,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: const Icon(Icons.qr_code_scanner),
                    hintText: 'Scan or type bin/node barcode or code...',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                if (_unassigned.isNotEmpty)
                  FilledButton.icon(
                    onPressed: _queuing ? null : _queueQuickPutaway,
                    icon: const Icon(Icons.add_box_outlined),
                    label: Text(
                      'Queue Putaway (${_unassigned.first['sku']} → Bin)',
                    ),
                  ),
                const SizedBox(height: 12),
                Text(
                  'Bins & Warehouse Nodes (${filteredNodes.length})',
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
                  Card(
                    child: ListTile(
                      dense: true,
                      leading: const Icon(Icons.grid_view_rounded),
                      title: Text('${n['code']} · ${n['name']}'),
                      subtitle: Text(
                        '${n['node_type']} • Barcode: ${n['barcode'] ?? '-'} • Qty: ${n['current_qty'] ?? 0}',
                      ),
                    ),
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
                      subtitle: Text('SKU ${b['sku']} • Bin Qty ${b['quantity']}'),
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
                            : Icons.schedule_outlined,
                        size: 18,
                      ),
                      title: Text('${op.operationType} (${op.status})'),
                      subtitle: Text(op.lastError ?? op.createdAt.toIso8601String()),
                    ),
                ],
              ],
            ),
    );
  }
}
