import 'dart:math' as math;

import 'package:erp_core/erp_core.dart';
import 'package:flutter/material.dart';
import 'package:thq_ui/thq_ui.dart';

import '../../models/client_session.dart';
import '../../services/label_printing_service.dart';
import '../product_detail_screen.dart';

/// Responsive location inspector showing hierarchical path, capacity metrics,
/// searchable/paginated multi-product inventory, and recent movements.
class VisualInventoryInspectorPanel extends StatefulWidget {
  final ClientSession session;
  final Map<String, dynamic> node;
  final List<Map<String, dynamic>> allNodes;
  final List<Map<String, dynamic>> balances;
  final List<Map<String, dynamic>> recentMovements;
  final bool canEditLayout;
  final bool canMoveStock;
  final bool canPrintLabels;
  final bool embedInOuterScroll;
  final VoidCallback onEditNode;
  final VoidCallback onDeleteNode;
  final VoidCallback onPrintBarcode;
  final void Function(String targetNodeId) onSelectNode;
  final void Function({
    String? variantId,
    String? fromNodeId,
    String? toNodeId,
    String mode,
  })
  onOpenAssignment;

  const VisualInventoryInspectorPanel({
    super.key,
    required this.session,
    required this.node,
    required this.allNodes,
    required this.balances,
    required this.recentMovements,
    required this.canEditLayout,
    required this.canMoveStock,
    required this.canPrintLabels,
    this.embedInOuterScroll = false,
    required this.onEditNode,
    required this.onDeleteNode,
    required this.onPrintBarcode,
    required this.onSelectNode,
    required this.onOpenAssignment,
  });

  @override
  State<VisualInventoryInspectorPanel> createState() =>
      _VisualInventoryInspectorPanelState();
}

class _VisualInventoryInspectorPanelState
    extends State<VisualInventoryInspectorPanel> {
  final _searchCtrl = TextEditingController();
  String _stockFilter = 'all'; // all | in_stock | low
  int _page = 0;
  static const _pageSize = 12;

  @override
  void didUpdateWidget(covariant VisualInventoryInspectorPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.node['id'] != widget.node['id']) {
      _page = 0;
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final node = widget.node;
    final nid = node['id']?.toString() ?? '';
    final hierarchy = VisualInventoryEngine.buildHierarchyPath(
      node,
      widget.allNodes,
    );
    final childNodes = widget.allNodes
        .where((n) => n['parent_node_id']?.toString() == nid)
        .toList(growable: false);
    final scopeIds = <String>{
      nid,
      ...VisualInventoryEngine.descendantNodeIds(nid, widget.allNodes),
    };
    final occupancy = VisualInventoryEngine.summarizeNodeOccupancy(
      node: node,
      allNodes: widget.allNodes,
      binBalances: widget.balances,
    );

    final query = _searchCtrl.text.trim().toLowerCase();
    final filteredItems = widget.balances
        .where((b) {
          if (!scopeIds.contains(b['node_id']?.toString())) return false;
          final q = (b['quantity'] as num?)?.toDouble() ?? 0;
          if (q <= 0) return false;
          if (_stockFilter == 'low' && q > 5) return false;
          if (query.isEmpty) return true;
          return (b['product_name']?.toString().toLowerCase().contains(query) ??
                  false) ||
              (b['variant_name']?.toString().toLowerCase().contains(query) ??
                  false) ||
              (b['sku']?.toString().toLowerCase().contains(query) ?? false) ||
              (b['barcode']?.toString().toLowerCase().contains(query) ??
                  false) ||
              (b['node_code']?.toString().toLowerCase().contains(query) ??
                  false);
        })
        .toList(growable: false);

    final totalPages = math.max(1, (filteredItems.length / _pageSize).ceil());
    final safePage = _page.clamp(0, totalPages - 1);
    final pageItems = filteredItems
        .skip(safePage * _pageSize)
        .take(_pageSize)
        .toList(growable: false);

    final nodeMoves = widget.recentMovements
        .where(
          (m) =>
              scopeIds.contains(m['from_node_id']?.toString()) ||
              scopeIds.contains(m['to_node_id']?.toString()),
        )
        .take(5)
        .toList(growable: false);

    return ListView(
      padding: const EdgeInsets.all(10),
      shrinkWrap: widget.embedInOuterScroll,
      primary: widget.embedInOuterScroll ? false : null,
      physics: widget.embedInOuterScroll
          ? const NeverScrollableScrollPhysics()
          : null,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${node['code'] ?? ''} · ${node['name'] ?? ''}',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Wrap(
                    spacing: 4,
                    runSpacing: 2,
                    children: [
                      for (var i = 0; i < hierarchy.length; i++) ...[
                        if (i > 0)
                          Text(
                            '›',
                            style: TextStyle(
                              fontSize: 11,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        InkWell(
                          onTap: () => widget.onSelectNode(
                            hierarchy[i]['id']?.toString() ?? '',
                          ),
                          child: Text(
                            hierarchy[i]['code']?.toString() ?? '',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: i == hierarchy.length - 1
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: theme.colorScheme.primary,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            if (widget.canPrintLabels)
              IconButton(
                tooltip: 'Print Location Label',
                onPressed: widget.onPrintBarcode,
                icon: const Icon(Icons.qr_code_2_outlined, size: 18),
              ),
            if (widget.canEditLayout) ...[
              IconButton(
                tooltip: 'Edit Location',
                onPressed: widget.onEditNode,
                icon: const Icon(Icons.edit_outlined, size: 18),
              ),
              IconButton(
                tooltip: 'Delete Empty Location',
                onPressed: widget.onDeleteNode,
                icon: Icon(
                  Icons.delete_outline,
                  size: 18,
                  color: theme.colorScheme.error,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            Chip(
              visualDensity: VisualDensity.compact,
              label: Text(
                occupancy.tier.displayLabel,
                style: const TextStyle(fontSize: 11),
              ),
            ),
            Chip(
              visualDensity: VisualDensity.compact,
              label: Text(
                'Barcode: ${node['barcode'] ?? 'None'}',
                style: const TextStyle(fontSize: 11),
              ),
            ),
            Chip(
              visualDensity: VisualDensity.compact,
              label: Text(
                occupancy.occupancyBadge,
                style: const TextStyle(fontSize: 11),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            color: theme.colorScheme.surfaceContainerHighest.withValues(
              alpha: 0.4,
            ),
            border: Border.all(color: theme.dividerColor),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Capacity & Stock',
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    '${occupancy.utilizationPercent.toStringAsFixed(0)}%',
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  minHeight: 7,
                  value: occupancy.utilizationRatio.clamp(0.0, 1.0),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 12,
                runSpacing: 4,
                children: [
                  _MetricText('SKUs', '${occupancy.distinctProducts}'),
                  _MetricText('On Hand', _fmt(occupancy.totalQuantity)),
                  _MetricText('Reserved', _fmt(occupancy.reservedQuantity)),
                  _MetricText('Available', _fmt(occupancy.availableQuantity)),
                  _MetricText(
                    'Free Space',
                    '${_fmt(occupancy.remainingCapacity)} ${occupancy.capacityUnit}',
                  ),
                ],
              ),
            ],
          ),
        ),
        if (widget.canMoveStock) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              FilledButton.tonalIcon(
                onPressed: () =>
                    widget.onOpenAssignment(toNodeId: nid, mode: 'putaway'),
                icon: const Icon(Icons.add_box_outlined, size: 16),
                label: const Text('Putaway Here'),
              ),
              if (filteredItems.isNotEmpty)
                OutlinedButton.icon(
                  onPressed: () => widget.onOpenAssignment(
                    fromNodeId: nid,
                    variantId: filteredItems.first['variant_id']?.toString(),
                    mode: 'transfer',
                  ),
                  icon: const Icon(Icons.swap_horiz_rounded, size: 16),
                  label: const Text('Move Stock'),
                ),
            ],
          ),
        ],
        if (childNodes.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(
            'Sub-Locations (${childNodes.length})',
            style: theme.textTheme.labelMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final ch in childNodes)
                ActionChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(
                    '${ch['code']} (${ch['current_qty'] ?? 0})',
                    style: const TextStyle(fontSize: 11),
                  ),
                  onPressed: () =>
                      widget.onSelectNode(ch['id']?.toString() ?? ''),
                ),
            ],
          ),
        ],
        const Divider(height: 18),
        Row(
          children: [
            Expanded(
              child: Text(
                'Products in Location (${filteredItems.length})',
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            SizedBox(
              width: 96,
              child: DropdownButton<String>(
                isExpanded: true,
                isDense: true,
                value: _stockFilter,
                underline: const SizedBox(),
                style: theme.textTheme.bodySmall,
                items: const [
                  DropdownMenuItem(value: 'all', child: Text('All')),
                  DropdownMenuItem(value: 'low', child: Text('Low <=5')),
                ],
                onChanged: (v) {
                  setState(() {
                    _stockFilter = v ?? 'all';
                    _page = 0;
                  });
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        TextField(
          controller: _searchCtrl,
          onChanged: (_) => setState(() => _page = 0),
          decoration: const InputDecoration(
            isDense: true,
            prefixIcon: Icon(Icons.search, size: 16),
            hintText: 'Filter products, SKU, barcode...',
            border: OutlineInputBorder(),
            contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          ),
        ),
        const SizedBox(height: 8),
        if (pageItems.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(
              query.isEmpty
                  ? 'Empty storage location — ready to assign inventory.'
                  : 'No products in this location match "$query".',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          )
        else
          for (final item in pageItems)
            _buildProductCard(context, theme, item, nid),
        if (totalPages > 1)
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              Text(
                'Page ${safePage + 1}/$totalPages',
                style: theme.textTheme.bodySmall,
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: safePage > 0
                    ? () => setState(() => _page = safePage - 1)
                    : null,
                icon: const Icon(Icons.chevron_left, size: 18),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: safePage + 1 < totalPages
                    ? () => setState(() => _page = safePage + 1)
                    : null,
                icon: const Icon(Icons.chevron_right, size: 18),
              ),
            ],
          ),
        if (nodeMoves.isNotEmpty) ...[
          const Divider(height: 18),
          Text(
            'Recent Movements (${nodeMoves.length})',
            style: theme.textTheme.labelMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          for (final m in nodeMoves)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.history, size: 16),
              title: Text(
                '${m['movement_type']} • ${_fmt((m['quantity'] as num?)?.toDouble() ?? 0)}',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                '${m['from_node_code'] ?? '-'} → ${m['to_node_code'] ?? '-'}'
                '${(m['note']?.toString() ?? '').isNotEmpty ? ' • ${m['note']}' : ''}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11),
              ),
            ),
        ],
      ],
    );
  }

  Widget _buildProductCard(
    BuildContext context,
    ThemeData theme,
    Map<String, dynamic> item,
    String inspectorNodeId,
  ) {
    final qty = (item['quantity'] as num?)?.toDouble() ?? 0;
    final res = (item['reserved_quantity'] as num?)?.toDouble() ?? 0;
    final avail = math.max(0.0, qty - res);
    final vid = item['variant_id']?.toString() ?? '';
    final unit = item['unit_code']?.toString() ?? 'UNITS';
    final statusLabel = qty <= 0
        ? 'Empty'
        : avail <= 0
        ? 'All Reserved'
        : qty <= 5
        ? 'Low'
        : 'Available';

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${item['product_name'] ?? 'Item'}${item['variant_name'] != null && item['variant_name'] != '' ? ' · ${item['variant_name']}' : ''}',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Chip(
                  visualDensity: VisualDensity.compact,
                  label: Text(
                    statusLabel,
                    style: const TextStyle(fontSize: 10),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 3),
            Text(
              'SKU: ${item['sku'] ?? '-'} • BC: ${item['barcode'] ?? '-'}'
              '${item['node_id'] != inspectorNodeId ? ' • Bin: ${item['node_code']}' : ''}'
              '${(item['lot_number']?.toString() ?? '').isNotEmpty ? ' • Lot ${item['lot_number']}' : ''}',
              style: theme.textTheme.bodySmall,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 4),
            Text(
              'Qty: ${_fmt(qty)} $unit • Reserved: ${_fmt(res)} • Avail: ${_fmt(avail)}'
              '${item['stock_value'] != null ? ' • ₹${item['stock_value']}' : ''}',
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                if (vid.isNotEmpty)
                  TextButton.icon(
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => ProductDetailScreen(
                            session: widget.session,
                            variantId: vid,
                          ),
                        ),
                      );
                    },
                    icon: const Icon(Icons.open_in_new, size: 14),
                    label: const Text('Product'),
                  ),
                if (widget.canMoveStock && vid.isNotEmpty)
                  TextButton.icon(
                    onPressed: () => widget.onOpenAssignment(
                      variantId: vid,
                      fromNodeId: item['node_id']?.toString(),
                      mode: 'transfer',
                    ),
                    icon: const Icon(Icons.drive_file_move_outlined, size: 14),
                    label: const Text('Move'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static String _fmt(double v) =>
      v % 1 == 0 ? v.toStringAsFixed(0) : v.toStringAsFixed(2);
}

class _MetricText extends StatelessWidget {
  final String label;
  final String value;
  const _MetricText(this.label, this.value);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 10,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        Text(
          value,
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
        ),
      ],
    );
  }
}

/// Scanner modal integrating USB/Bluetooth keyboard-wedge scanning (`ThqBarcodeWedgeListener`),
/// camera scanning (`ThqSmartScannerView`), and manual entry for both products and bins.
class VisualInventoryBarcodeDialog extends StatefulWidget {
  final Future<VisualBarcodeLookupResult> Function(String code) onLookup;
  final void Function(String nodeId) onNavigateToNode;
  final void Function(String variantId) onOpenProductDetail;

  const VisualInventoryBarcodeDialog({
    super.key,
    required this.onLookup,
    required this.onNavigateToNode,
    required this.onOpenProductDetail,
  });

  @override
  State<VisualInventoryBarcodeDialog> createState() =>
      _VisualInventoryBarcodeDialogState();
}

class _VisualInventoryBarcodeDialogState
    extends State<VisualInventoryBarcodeDialog> {
  final _ctrl = TextEditingController();
  bool _searching = false;
  VisualBarcodeLookupResult? _result;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _runLookup(String code) async {
    final trimmed = code.trim();
    if (trimmed.isEmpty) return;
    _ctrl.text = trimmed;
    setState(() => _searching = true);
    try {
      final res = await widget.onLookup(trimmed);
      if (mounted) {
        setState(() {
          _result = res;
          _searching = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _searching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return AlertDialog(
      title: const Text('Scan Product or Location Barcode'),
      content: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: math.min(540.0, size.width - 48),
          maxHeight: math.max(220.0, math.min(480.0, size.height - 220)),
        ),
        child: ThqBarcodeWedgeListener(
          interceptWhenEditableFocused: true,
          onScan: (code, _) => _runLookup(code),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: 190,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: ThqSmartScannerView(
                      instructionText:
                          'Scan barcode with USB/Bluetooth scanner or camera',
                      onScan: (scan) => _runLookup(scan.rawValue),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _ctrl,
                        onSubmitted: _runLookup,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Product SKU/Barcode or Location Code',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: _searching
                          ? null
                          : () => _runLookup(_ctrl.text),
                      child: _searching
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Lookup'),
                    ),
                  ],
                ),
                if (_result != null) ...[
                  const SizedBox(height: 12),
                  _buildLookupResult(context, _result!),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }

  Widget _buildLookupResult(
    BuildContext context,
    VisualBarcodeLookupResult res,
  ) {
    final theme = Theme.of(context);
    if (res.matchType == 'location' && res.node != null) {
      final node = res.node!;
      return Card(
        color: theme.colorScheme.primaryContainer.withValues(alpha: 0.35),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Location Match: ${node['code']} · ${node['name']}',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  FilledButton.tonal(
                    onPressed: () {
                      Navigator.pop(context);
                      widget.onNavigateToNode(node['id']?.toString() ?? '');
                    },
                    child: const Text('Open Bin'),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text('${res.nodeItems.length} product record(s) stored here:'),
              for (final item in res.nodeItems.take(6))
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '• ${item['product_name']} (${item['sku']}): ${item['quantity']}',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
            ],
          ),
        ),
      );
    }
    if (res.matchType == 'product' && res.variantId != null) {
      final totalBinQty = res.productLocations.fold<double>(
        0.0,
        (s, e) => s + ((e['quantity'] as num?)?.toDouble() ?? 0.0),
      );
      return Card(
        color: theme.colorScheme.secondaryContainer.withValues(alpha: 0.35),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      res.productLocations.isNotEmpty
                          ? '${res.productLocations.first['product_name']} (${res.productLocations.first['sku']})'
                          : 'Product Matched (${res.query})',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      Navigator.pop(context);
                      widget.onOpenProductDetail(res.variantId!);
                    },
                    child: const Text('Product Page'),
                  ),
                ],
              ),
              Text(
                'Stored across ${res.productLocations.length} physical location(s) • Total in Bins: $totalBinQty',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 6),
              for (final loc in res.productLocations)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('${loc['node_code']} · ${loc['node_name']}'),
                  trailing: Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('Qty: ${loc['quantity']}'),
                      OutlinedButton(
                        onPressed: () {
                          Navigator.pop(context);
                          widget.onNavigateToNode(
                            loc['node_id']?.toString() ?? '',
                          );
                        },
                        child: const Text('Locate'),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      );
    }
    return Text(
      'No warehouse location or product matched "${res.query}".',
      style: TextStyle(color: theme.colorScheme.error),
    );
  }
}

/// Launches label printing for a selected warehouse location using [LabelPrintingService].
Future<void> printLocationBarcodeLabel({
  required BuildContext context,
  required ClientSession session,
  required Map<String, dynamic> node,
}) async {
  final code = node['barcode']?.toString().trim();
  final nodeCode = node['code']?.toString().trim() ?? 'LOC';
  final printable = (code != null && code.isNotEmpty) ? code : nodeCode;

  final item = LabelPrintItem(
    productId: node['id']?.toString() ?? '',
    variantId: node['id']?.toString() ?? '',
    productName: '${node['name'] ?? nodeCode} (${node['node_type'] ?? 'bin'})',
    sku: nodeCode,
    code: printable,
    format: LabelBarcodeFormat.code128,
    sellingPrice: 0.0,
    copies: 1,
  );
  await const LabelPrintingService().printBatchLabels(
    template: LabelTemplate.standardThermal,
    items: [item],
    businessName: session.business.name,
    jobName: 'THQ_Location_$nodeCode',
  );
}
