import 'package:flutter/material.dart';
import 'package:thq_ui/thq_ui.dart';

import '../models/client_session.dart';
import '../services/tracking_service.dart';

class TrackingWorkspaceScreen extends StatefulWidget {
  final ClientSession session;
  const TrackingWorkspaceScreen({super.key, required this.session});

  @override
  State<TrackingWorkspaceScreen> createState() =>
      _TrackingWorkspaceScreenState();
}

class _TrackingWorkspaceScreenState extends State<TrackingWorkspaceScreen> {
  final TrackingService _service = TrackingService();
  final TextEditingController _search = TextEditingController();
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _serials = const [];
  List<Map<String, dynamic>> _batches = const [];
  List<Map<String, dynamic>> _warranties = const [];

  String get _tenantId => widget.session.business.id;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final q = _search.text.trim();
      await _service.syncWarranties(tenantId: _tenantId);
      final result = await Future.wait([
        _service.searchSerials(tenantId: _tenantId, query: q),
        _service.searchBatches(tenantId: _tenantId, query: q),
        _service.warranties(tenantId: _tenantId, query: q),
      ]);
      if (!mounted) return;
      setState(() {
        _serials = result[0];
        _batches = result[1];
        _warranties = result[2];
      });
    } catch (e) {
      if (mounted) setState(() => _error = _clean(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _clean(Object e) => e.toString().replaceFirst('Exception: ', '');
  String _value(dynamic value) =>
      value == null || value.toString().isEmpty ? '-' : value.toString();

  Future<void> _showSerial(Map<String, dynamic> row) async {
    try {
      final detail = await _service.serialHistory(
        tenantId: _tenantId,
        serialId: row['serial_id'].toString(),
      );
      if (!mounted) return;
      await showThqDialog<void>(
        context: context,
        builder: (_) => _HistoryDialog(
          title: 'Serial ${row['serial_number']}',
          detail: detail,
        ),
      );
    } catch (e) {
      if (mounted) {
        ThqNotify.showSnackBar(context, SnackBar(content: Text(_clean(e))));
      }
    }
  }

  Future<void> _showBatch(Map<String, dynamic> row) async {
    try {
      final detail = await _service.batchHistory(
        tenantId: _tenantId,
        batchId: row['batch_id'].toString(),
      );
      if (!mounted) return;
      await showThqDialog<void>(
        context: context,
        builder: (_) => _HistoryDialog(
          title: 'Batch ${row['batch_number']}',
          detail: detail,
        ),
      );
    } catch (e) {
      if (mounted) {
        ThqNotify.showSnackBar(context, SnackBar(content: Text(_clean(e))));
      }
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        appBar: AppBar(
          title: const Text('Serial / Batch / Warranty'),
          bottom: const TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: [
              Tab(icon: Icon(Icons.numbers_outlined), text: 'Serials'),
              Tab(icon: Icon(Icons.inventory_2_outlined), text: 'Batches'),
              Tab(icon: Icon(Icons.verified_user_outlined), text: 'Warranty'),
            ],
          ),
        ),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _search,
                      onSubmitted: (_) => _load(),
                      decoration: const InputDecoration(
                        labelText:
                            'Search serial, batch, product, SKU, supplier, customer or invoice',
                        prefixIcon: Icon(Icons.search),
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  FilledButton.icon(
                    onPressed: _loading ? null : _load,
                    icon: const Icon(Icons.search),
                    label: const Text('Search'),
                  ),
                ],
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 8,
                ),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : TabBarView(
                      children: [_serialList(), _batchList(), _warrantyList()],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _serialList() {
    if (_serials.isEmpty) {
      return const _EmptyState(
        icon: Icons.numbers_outlined,
        text: 'No serial records found.',
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(20),
      itemCount: _serials.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (_, i) {
        final r = _serials[i];
        final warranty = r['warranty_expiry'];
        return Card(
          child: ListTile(
            leading: CircleAvatar(
              child: Text(
                (r['serial_number'] ?? '?')
                    .toString()
                    .substring(0, 1)
                    .toUpperCase(),
              ),
            ),
            title: Text(
              _value(r['serial_number']),
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            subtitle: Text(
              '${_value(r['product_name'])} • ${_value(r['sku'])}\n${_value(r['status'])} • ${_value(r['location_name'])} • Customer: ${_value(r['customer_name'])}${warranty == null ? '' : '\nWarranty: ${_value(warranty)} (${_value(r['warranty_status'])})'}',
            ),
            isThreeLine: true,
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _showSerial(r),
          ),
        );
      },
    );
  }

  Widget _batchList() {
    if (_batches.isEmpty) {
      return const _EmptyState(
        icon: Icons.inventory_2_outlined,
        text: 'No batch records found.',
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(20),
      itemCount: _batches.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (_, i) {
        final r = _batches[i];
        return Card(
          child: ListTile(
            leading: Icon(
              r['expired'] == true
                  ? Icons.event_busy_outlined
                  : Icons.inventory_2_outlined,
            ),
            title: Text(
              _value(r['batch_number']),
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            subtitle: Text(
              '${_value(r['product_name'])} • ${_value(r['sku'])}\nQty: ${_value(r['quantity'])} • Expiry: ${_value(r['expiry_on'])} • Supplier: ${_value(r['supplier_name'])}',
            ),
            isThreeLine: true,
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _showBatch(r),
          ),
        );
      },
    );
  }

  Widget _warrantyList() {
    if (_warranties.isEmpty) {
      return const _EmptyState(
        icon: Icons.verified_user_outlined,
        text: 'No warranty records found.',
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(20),
      itemCount: _warranties.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (_, i) {
        final r = _warranties[i];
        final identifier = r['serial_number'] ?? r['batch_number'] ?? '-';
        return Card(
          child: ListTile(
            leading: Icon(
              r['status'] == 'expired'
                  ? Icons.verified_user_outlined
                  : Icons.verified_outlined,
            ),
            title: Text(
              '${_value(r['product_name'])} • $identifier',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            subtitle: Text(
              'Customer: ${_value(r['customer_name'])} • Sale: ${_value(r['sale_number'])}\n'
              '${_value(r['warranty_start'])} → ${_value(r['warranty_expiry'])} • ${_value(r['status'])} • ${_value(r['days_remaining'])} days\n'
              'Store: ${_value(r['location_name'])}',
            ),
            isThreeLine: true,
          ),
        );
      },
    );
  }
}

class _EmptyState extends StatelessWidget {
  final IconData icon;
  final String text;
  const _EmptyState({required this.icon, required this.text});
  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [Icon(icon, size: 48), const SizedBox(height: 12), Text(text)],
    ),
  );
}

class _HistoryDialog extends StatelessWidget {
  final String title;
  final Map<String, dynamic> detail;
  const _HistoryDialog({required this.title, required this.detail});

  @override
  Widget build(BuildContext context) {
    final header = detail['serial'] is Map
        ? Map<String, dynamic>.from(detail['serial'] as Map)
        : detail['batch'] is Map
        ? Map<String, dynamic>.from(detail['batch'] as Map)
        : <String, dynamic>{};
    final events = (detail['events'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final warranties = (detail['warranties'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    return AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 760,
        height: 560,
        child: ListView(
          children: [
            Wrap(
              spacing: 24,
              runSpacing: 8,
              children: header.entries
                  .where(
                    (e) => !const [
                      'serial_id',
                      'batch_id',
                      'variant_id',
                    ].contains(e.key),
                  )
                  .map(
                    (e) => Chip(
                      label: Text(
                        '${e.key.replaceAll('_', ' ')}: ${e.value ?? '-'}',
                      ),
                    ),
                  )
                  .toList(),
            ),
            if (warranties.isNotEmpty) ...[
              const SizedBox(height: 18),
              const Text(
                'Warranty',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              ...warranties.map(
                (w) => ListTile(
                  dense: true,
                  leading: const Icon(Icons.verified_user_outlined),
                  title: Text(
                    '${w['warranty_start'] ?? '-'} → ${w['warranty_expiry'] ?? '-'}',
                  ),
                  subtitle: Text(
                    '${w['customer_name'] ?? '-'} • ${w['sale_number'] ?? '-'} • ${w['status'] ?? '-'}',
                  ),
                ),
              ),
            ],
            const SizedBox(height: 18),
            const Text(
              'History',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            if (events.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text('No events.'),
              ),
            ...events.map(
              (e) => ListTile(
                dense: true,
                leading: const Icon(Icons.history),
                title: Text(
                  '${e['event_type'] ?? '-'} • Qty ${e['quantity'] ?? '-'}',
                ),
                subtitle: Text(
                  '${e['created_at'] ?? '-'} • ${e['location_name'] ?? '-'}\n${e['supplier_name'] ?? e['customer_name'] ?? ''} ${e['purchase_number'] ?? e['sale_number'] ?? e['reference_number'] ?? ''}',
                ),
              ),
            ),
          ],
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
}
