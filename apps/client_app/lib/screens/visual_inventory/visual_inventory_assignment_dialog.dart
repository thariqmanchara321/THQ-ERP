import 'dart:math' as math;

import 'package:erp_core/erp_core.dart';
import 'package:flutter/material.dart';
import 'package:thq_ui/thq_ui.dart';

/// Intuitive product-to-location assignment & multi-item stock movement dialog.
///
/// Explicitly separates layout edits from authorized stock movements:
/// drag-and-drop on the floorplan never modifies stock; movements here update
/// physical bin allocations with live before/after reconciliation preview.
class VisualInventoryAssignWizardDialog extends StatefulWidget {
  final List<Map<String, dynamic>> nodes;
  final List<Map<String, dynamic>> balances;
  final List<Map<String, dynamic>> unassigned;
  final String initialMode; // putaway | transfer | pick
  final String? preselectedVariantId;
  final String? preselectedFromNodeId;
  final String? preselectedToNodeId;
  final Future<void> Function(
    List<Map<String, dynamic>> lines,
    bool queueOffline,
  )
  onConfirmMoves;

  const VisualInventoryAssignWizardDialog({
    super.key,
    required this.nodes,
    required this.balances,
    required this.unassigned,
    this.initialMode = 'putaway',
    this.preselectedVariantId,
    this.preselectedFromNodeId,
    this.preselectedToNodeId,
    required this.onConfirmMoves,
  });

  @override
  State<VisualInventoryAssignWizardDialog> createState() =>
      _VisualInventoryAssignWizardDialogState();
}

class _VisualInventoryAssignWizardDialogState
    extends State<VisualInventoryAssignWizardDialog> {
  final _qtyCtrl = TextEditingController(text: '1');
  final _noteCtrl = TextEditingController();
  final _scanCtrl = TextEditingController();

  late String _mode;
  String? _variantId;
  String? _fromNodeId;
  String? _toNodeId;
  String? _destParentFilter;
  bool _queueOffline = false;
  bool _submitting = false;
  String? _error;

  final List<Map<String, dynamic>> _stagedLines = [];

  @override
  void initState() {
    super.initState();
    _mode = widget.initialMode;
    _variantId = widget.preselectedVariantId;
    _fromNodeId = widget.preselectedFromNodeId;
    _toNodeId = widget.preselectedToNodeId;
    _normalizeSelections();
  }

  @override
  void dispose() {
    _qtyCtrl.dispose();
    _noteCtrl.dispose();
    _scanCtrl.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> get _storageNodes => widget.nodes
      .where((n) {
        final tier = WarehouseNodeTier.parse(n['node_type']?.toString());
        return tier.isStorageTarget &&
            (n['status']?.toString() ?? 'active') == 'active';
      })
      .toList(growable: false);

  List<Map<String, dynamic>> get _containerParents => widget.nodes
      .where((n) {
        final tier = WarehouseNodeTier.parse(n['node_type']?.toString());
        return tier.canContainChildren;
      })
      .toList(growable: false);

  List<Map<String, dynamic>> get _availableProducts {
    final seen = <String, Map<String, dynamic>>{};
    if (_mode == 'putaway') {
      for (final u in widget.unassigned) {
        final vid = u['variant_id']?.toString() ?? '';
        if (vid.isNotEmpty) {
          seen[vid] = {
            'variant_id': vid,
            'product_name': u['product_name'],
            'variant_name': u['variant_name'],
            'sku': u['sku'],
            'barcode': u['barcode'],
            'available_qty': u['unassigned_qty'],
            'label':
                '${u['product_name']} (${u['sku']}) — ${u['unassigned_qty']} unassigned',
          };
        }
      }
    } else {
      for (final b in widget.balances) {
        final vid = b['variant_id']?.toString() ?? '';
        final nid = b['node_id']?.toString() ?? '';
        final q = (b['quantity'] as num?)?.toDouble() ?? 0;
        if (vid.isEmpty || q <= 0) continue;
        if (_fromNodeId != null && nid != _fromNodeId) continue;
        if (!seen.containsKey(vid)) {
          seen[vid] = {
            'variant_id': vid,
            'product_name': b['product_name'],
            'variant_name': b['variant_name'],
            'sku': b['sku'],
            'barcode': b['barcode'],
            'available_qty': q,
            'label':
                '${b['product_name']} (${b['sku']}) — $q in ${b['node_code']}',
          };
        }
      }
    }
    return seen.values.toList(growable: false);
  }

  List<Map<String, dynamic>> get _filteredDestinations {
    if (_destParentFilter == null || _destParentFilter!.isEmpty) {
      return _storageNodes;
    }
    final allowed = <String>{
      _destParentFilter!,
      ...VisualInventoryEngine.descendantNodeIds(
        _destParentFilter!,
        widget.nodes,
      ),
    };
    return _storageNodes
        .where((n) => allowed.contains(n['id']?.toString()))
        .toList(growable: false);
  }

  void _normalizeSelections() {
    final bins = _storageNodes;
    if (_mode != 'putaway') {
      final validSources = bins.where(
        (n) => widget.balances.any(
          (b) =>
              b['node_id']?.toString() == n['id']?.toString() &&
              ((b['quantity'] as num?)?.toDouble() ?? 0) > 0,
        ),
      );
      if (_fromNodeId == null ||
          !validSources.any((n) => n['id']?.toString() == _fromNodeId)) {
        _fromNodeId = validSources.isNotEmpty
            ? validSources.first['id']?.toString()
            : null;
      }
    } else {
      _fromNodeId = null;
    }

    final prods = _availableProducts;
    if (_variantId == null ||
        !prods.any((p) => p['variant_id']?.toString() == _variantId)) {
      _variantId = prods.isNotEmpty
          ? prods.first['variant_id']?.toString()
          : null;
    }

    final dests = _filteredDestinations;
    if (_mode != 'pick') {
      if (_toNodeId == null ||
          !dests.any((n) => n['id']?.toString() == _toNodeId)) {
        _toNodeId = dests.isNotEmpty ? dests.first['id']?.toString() : null;
      }
    } else {
      _toNodeId = null;
    }
  }

  void _applyScannedCode(String raw) {
    final code = raw.trim();
    if (code.isEmpty) return;
    final lookup = VisualInventoryEngine.lookupLocally(
      code: code,
      nodes: widget.nodes,
      balances: widget.balances,
      unassigned: widget.unassigned,
    );
    if (lookup.matchType == 'location' && lookup.node != null) {
      final nid = lookup.node!['id']?.toString();
      setState(() {
        if (_mode == 'transfer' && _fromNodeId == null) {
          _fromNodeId = nid;
        } else {
          _destParentFilter = null;
          _toNodeId = nid;
        }
        _normalizeSelections();
        _error = null;
      });
      return;
    }
    if (lookup.matchType == 'product' && lookup.variantId != null) {
      setState(() {
        _variantId = lookup.variantId;
        _error = null;
      });
      return;
    }
    setState(() => _error = 'No matching product or bin for "$code"');
  }

  Map<String, dynamic>? _buildCurrentLine() {
    final q = double.tryParse(_qtyCtrl.text.trim()) ?? 0;
    if (_variantId == null || _variantId!.isEmpty) {
      setState(() => _error = 'Select a product variant first.');
      return null;
    }
    if (q <= 0) {
      setState(() => _error = 'Quantity must be greater than zero.');
      return null;
    }
    if (_mode != 'putaway' && _fromNodeId == null) {
      setState(() => _error = 'Select a source bin/location.');
      return null;
    }
    if (_mode != 'pick' && _toNodeId == null) {
      setState(() => _error = 'Select a destination bin/location.');
      return null;
    }
    if (_mode == 'transfer' && _fromNodeId == _toNodeId) {
      setState(
        () => _error = 'Source and destination locations must be different.',
      );
      return null;
    }

    final prod = _availableProducts.firstWhere(
      (p) => p['variant_id'] == _variantId,
      orElse: () => {'product_name': 'Item', 'sku': _variantId},
    );
    final toNode = _toNodeId == null
        ? null
        : widget.nodes.cast<Map<String, dynamic>?>().firstWhere(
            (n) => n?['id']?.toString() == _toNodeId,
            orElse: () => null,
          );
    final fromNode = _fromNodeId == null
        ? null
        : widget.nodes.cast<Map<String, dynamic>?>().firstWhere(
            (n) => n?['id']?.toString() == _fromNodeId,
            orElse: () => null,
          );

    return {
      'variant_id': _variantId,
      'product_name': prod['product_name'],
      'sku': prod['sku'],
      'movement_type': _mode,
      'from_node_id': _fromNodeId,
      'from_node_code': fromNode?['code'],
      'to_node_id': _toNodeId,
      'to_node_code': toNode?['code'],
      'quantity': q,
      'note': _noteCtrl.text.trim(),
    };
  }

  void _stageCurrentLine() {
    final line = _buildCurrentLine();
    if (line == null) return;
    setState(() {
      _stagedLines.add(line);
      _error = null;
      _qtyCtrl.text = '1';
      _noteCtrl.clear();
    });
  }

  Future<void> _submit() async {
    final lines = List<Map<String, dynamic>>.from(_stagedLines);
    if (lines.isEmpty) {
      final current = _buildCurrentLine();
      if (current == null) return;
      lines.add(current);
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.onConfirmMoves(lines, _queueOffline);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _error = e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final size = MediaQuery.sizeOf(context);
    final dests = _filteredDestinations;
    final prods = _availableProducts;

    final selectedToNode = _toNodeId == null
        ? null
        : widget.nodes.cast<Map<String, dynamic>?>().firstWhere(
            (n) => n?['id']?.toString() == _toNodeId,
            orElse: () => null,
          );
    final occ = selectedToNode == null
        ? null
        : VisualInventoryEngine.summarizeNodeOccupancy(
            node: selectedToNode,
            allNodes: widget.nodes,
            binBalances: widget.balances,
          );
    final enteredQty = double.tryParse(_qtyCtrl.text.trim()) ?? 0;

    return AlertDialog(
      title: const Text('Assign / Move Warehouse Stock'),
      content: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: math.min(540.0, size.width - 44),
          maxHeight: math.max(220.0, math.min(480.0, size.height - 220)),
        ),
        child: ThqBarcodeWedgeListener(
          interceptWhenEditableFocused: true,
          onScan: (code, _) {
            _scanCtrl.text = code;
            _applyScannedCode(code);
          },
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Layout dragging updates coordinates only. Confirming here executes an audited stock allocation.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 10),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'putaway', label: Text('Putaway')),
                    ButtonSegment(value: 'transfer', label: Text('Move')),
                    ButtonSegment(value: 'pick', label: Text('Pick Out')),
                  ],
                  selected: {_mode},
                  onSelectionChanged: (s) {
                    setState(() {
                      _mode = s.first;
                      _error = null;
                      _normalizeSelections();
                    });
                  },
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _scanCtrl,
                        onSubmitted: _applyScannedCode,
                        decoration: const InputDecoration(
                          isDense: true,
                          prefixIcon: Icon(Icons.qr_code_scanner, size: 16),
                          labelText: 'Quick scan product or destination bin',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      onPressed: () => _applyScannedCode(_scanCtrl.text),
                      child: const Text('Apply'),
                    ),
                  ],
                ),
                if (_mode != 'putaway') ...[
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String?>(
                    isExpanded: true,
                    initialValue: _fromNodeId,
                    decoration: const InputDecoration(
                      labelText: 'Source Location',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      for (final n in _storageNodes)
                        DropdownMenuItem(
                          value: n['id']?.toString(),
                          child: Text(
                            '${n['code']} · ${n['name']}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (v) {
                      setState(() {
                        _fromNodeId = v;
                        _variantId = null;
                        _normalizeSelections();
                      });
                    },
                  ),
                ],
                const SizedBox(height: 10),
                DropdownButtonFormField<String?>(
                  isExpanded: true,
                  initialValue: _variantId,
                  decoration: const InputDecoration(
                    labelText: 'Product / SKU Variant',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    for (final p in prods)
                      DropdownMenuItem(
                        value: p['variant_id']?.toString(),
                        child: Text(
                          p['label']?.toString() ?? '',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (v) => setState(() => _variantId = v),
                ),
                if (_mode != 'pick') ...[
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String?>(
                    isExpanded: true,
                    initialValue: _destParentFilter,
                    decoration: const InputDecoration(
                      labelText: 'Filter Destination by Zone / Rack / Shelf',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      const DropdownMenuItem(
                        value: null,
                        child: Text('All Warehouse Areas'),
                      ),
                      for (final p in _containerParents)
                        DropdownMenuItem(
                          value: p['id']?.toString(),
                          child: Text(
                            '${p['code']} · ${p['name']}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (v) {
                      setState(() {
                        _destParentFilter = v;
                        _normalizeSelections();
                      });
                    },
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String?>(
                    isExpanded: true,
                    initialValue: _toNodeId,
                    decoration: const InputDecoration(
                      labelText: 'Destination Rack / Shelf / Bin',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      for (final n in dests)
                        DropdownMenuItem(
                          value: n['id']?.toString(),
                          child: Text(
                            '${n['code']} · ${n['name']} (Qty ${n['current_qty'] ?? 0}/${n['max_capacity_qty'] ?? 0})',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (v) => setState(() => _toNodeId = v),
                  ),
                ],
                const SizedBox(height: 10),
                Row(
                  children: [
                    SizedBox(
                      width: 120,
                      child: TextField(
                        controller: _qtyCtrl,
                        onChanged: (_) => setState(() {}),
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Quantity',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _noteCtrl,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Reference / Note',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                  ],
                ),
                if (occ != null) ...[
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      color: theme.colorScheme.surfaceContainerHighest
                          .withValues(alpha: 0.45),
                    ),
                    child: Text(
                      'Destination Preview (${occ.nodeCode}): Current ${occ.totalQuantity} + $enteredQty '
                      '→ ${occ.totalQuantity + enteredQty} / ${occ.maxCapacity} ${occ.capacityUnit} '
                      '(${occ.distinctProducts} existing SKUs)',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _stageCurrentLine,
                      icon: const Icon(Icons.playlist_add, size: 16),
                      label: const Text('Add to Batch'),
                    ),
                    FilterChip(
                      label: const Text('Queue Offline Instead'),
                      selected: _queueOffline,
                      visualDensity: VisualDensity.compact,
                      onSelected: (v) => setState(() => _queueOffline = v),
                    ),
                  ],
                ),
                if (_stagedLines.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    'Batch Queue (${_stagedLines.length})',
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  for (var i = 0; i < _stagedLines.length; i++)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        '${_stagedLines[i]['product_name']} (${_stagedLines[i]['quantity']})',
                      ),
                      subtitle: Text(
                        '${_stagedLines[i]['movement_type']} • ${_stagedLines[i]['from_node_code'] ?? 'Unassigned'} → ${_stagedLines[i]['to_node_code'] ?? 'Dispatch'}',
                      ),
                      trailing: IconButton(
                        icon: const Icon(Icons.close, size: 16),
                        onPressed: () =>
                            setState(() => _stagedLines.removeAt(i)),
                      ),
                    ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _error!,
                    style: TextStyle(
                      color: theme.colorScheme.error,
                      fontSize: 12,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _submitting ? null : _submit,
          child: Text(
            _stagedLines.isNotEmpty
                ? 'Confirm Batch (${_stagedLines.length})'
                : (_queueOffline ? 'Queue Offline' : 'Confirm Movement'),
          ),
        ),
      ],
    );
  }
}

/// Dialog configuring canonical warehouse location codes (`WH01-Z01-A01-R01-S02-B03`).
class VisualInventoryNamingDialog extends StatefulWidget {
  final WarehouseNamingConvention initial;

  const VisualInventoryNamingDialog({super.key, required this.initial});

  @override
  State<VisualInventoryNamingDialog> createState() =>
      _VisualInventoryNamingDialogState();
}

class _VisualInventoryNamingDialogState
    extends State<VisualInventoryNamingDialog> {
  late final TextEditingController _whCtrl;
  late final TextEditingController _zoneCtrl;
  late final TextEditingController _aisleCtrl;
  late final TextEditingController _rackCtrl;
  late final TextEditingController _shelfCtrl;
  late final TextEditingController _binCtrl;
  late final TextEditingController _sepCtrl;
  late int _padWidth;

  @override
  void initState() {
    super.initState();
    _whCtrl = TextEditingController(text: widget.initial.warehousePrefix);
    _zoneCtrl = TextEditingController(text: widget.initial.zonePrefix);
    _aisleCtrl = TextEditingController(text: widget.initial.aislePrefix);
    _rackCtrl = TextEditingController(text: widget.initial.rackPrefix);
    _shelfCtrl = TextEditingController(text: widget.initial.shelfPrefix);
    _binCtrl = TextEditingController(text: widget.initial.binPrefix);
    _sepCtrl = TextEditingController(text: widget.initial.separator);
    _padWidth = widget.initial.padWidth;
  }

  @override
  void dispose() {
    _whCtrl.dispose();
    _zoneCtrl.dispose();
    _aisleCtrl.dispose();
    _rackCtrl.dispose();
    _shelfCtrl.dispose();
    _binCtrl.dispose();
    _sepCtrl.dispose();
    super.dispose();
  }

  WarehouseNamingConvention _current() => WarehouseNamingConvention(
    warehousePrefix: _whCtrl.text.trim().isEmpty ? 'WH' : _whCtrl.text.trim(),
    zonePrefix: _zoneCtrl.text.trim().isEmpty ? 'Z' : _zoneCtrl.text.trim(),
    aislePrefix: _aisleCtrl.text.trim().isEmpty ? 'A' : _aisleCtrl.text.trim(),
    rackPrefix: _rackCtrl.text.trim().isEmpty ? 'R' : _rackCtrl.text.trim(),
    shelfPrefix: _shelfCtrl.text.trim().isEmpty ? 'S' : _shelfCtrl.text.trim(),
    binPrefix: _binCtrl.text.trim().isEmpty ? 'B' : _binCtrl.text.trim(),
    separator: _sepCtrl.text.trim().isEmpty ? '-' : _sepCtrl.text.trim(),
    padWidth: _padWidth,
  );

  @override
  Widget build(BuildContext context) {
    final conv = _current();
    final sample =
        '${conv.formatSegment(WarehouseNodeTier.warehouse, 1)}${conv.separator}'
        '${conv.formatSegment(WarehouseNodeTier.zone, 1)}${conv.separator}'
        '${conv.formatSegment(WarehouseNodeTier.aisle, 1)}${conv.separator}'
        '${conv.formatSegment(WarehouseNodeTier.rack, 1)}${conv.separator}'
        '${conv.formatSegment(WarehouseNodeTier.shelf, 2)}${conv.separator}'
        '${conv.formatSegment(WarehouseNodeTier.bin, 3)}';

    final size = MediaQuery.sizeOf(context);
    return AlertDialog(
      title: const Text('Location Code Naming Convention'),
      content: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: math.min(420.0, size.width - 48)),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _MiniPrefixField('Warehouse', _whCtrl, () => setState(() {})),
                  _MiniPrefixField('Zone', _zoneCtrl, () => setState(() {})),
                  _MiniPrefixField('Aisle', _aisleCtrl, () => setState(() {})),
                  _MiniPrefixField('Rack', _rackCtrl, () => setState(() {})),
                  _MiniPrefixField('Shelf', _shelfCtrl, () => setState(() {})),
                  _MiniPrefixField('Bin', _binCtrl, () => setState(() {})),
                  _MiniPrefixField(
                    'Separator',
                    _sepCtrl,
                    () => setState(() {}),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<int>(
                isExpanded: true,
                initialValue: _padWidth,
                decoration: const InputDecoration(
                  isDense: true,
                  labelText: 'Number Padding Width',
                  border: OutlineInputBorder(),
                ),
                items: const [
                  DropdownMenuItem(value: 1, child: Text('1 digit (1, 2)')),
                  DropdownMenuItem(value: 2, child: Text('2 digits (01, 02)')),
                  DropdownMenuItem(
                    value: 3,
                    child: Text('3 digits (001, 002)'),
                  ),
                ],
                onChanged: (v) => setState(() => _padWidth = v ?? 2),
              ),
              const SizedBox(height: 10),
              Chip(label: Text('Preview: $sample')),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _current()),
          child: const Text('Apply Convention'),
        ),
      ],
    );
  }
}

class _MiniPrefixField extends StatelessWidget {
  final String label;
  final TextEditingController controller;
  final VoidCallback onChanged;

  const _MiniPrefixField(this.label, this.controller, this.onChanged);

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 110,
      child: TextField(
        controller: controller,
        onChanged: (_) => onChanged(),
        decoration: InputDecoration(
          isDense: true,
          labelText: label,
          border: const OutlineInputBorder(),
        ),
      ),
    );
  }
}
