import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:thq_ui/thq_ui.dart';

import '../services/location_device_service.dart';
import '../widgets/admin_home_button.dart';

class AttendanceKiosksAdminScreen extends StatefulWidget {
  final String tenantId;
  final String businessName;

  const AttendanceKiosksAdminScreen({
    super.key,
    required this.tenantId,
    required this.businessName,
  });

  @override
  State<AttendanceKiosksAdminScreen> createState() =>
      _AttendanceKiosksAdminScreenState();
}

class _AttendanceKiosksAdminScreenState
    extends State<AttendanceKiosksAdminScreen> {
  final _service = LocationDeviceService();
  bool _loading = true;
  bool _moduleEnabled = false;
  String? _error;
  List<Map<String, dynamic>> _devices = const [];
  List<Map<String, dynamic>> _locations = const [];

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
      final res = await Future.wait([
        _service.attendanceKiosks(tenantId: widget.tenantId, action: 'list'),
        _service.locations(widget.tenantId),
      ]);
      if (!mounted) return;
      final kioskMap = res[0] as Map<String, dynamic>;
      setState(() {
        _moduleEnabled = kioskMap['attendance_enabled'] == true;
        _devices = (kioskMap['devices'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        _locations = res[1] as List<Map<String, dynamic>>;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _createKiosk() async {
    final activeLocs = _locations.where((l) => l['active'] != false).toList();
    if (activeLocs.isEmpty) return;
    var locId = activeLocs.first['id'].toString();
    final nameCtrl = TextEditingController(text: 'Branch Attendance Kiosk');
    await showThqDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Register Attendance Kiosk'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(labelText: 'Kiosk Name *'),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: locId,
                decoration: const InputDecoration(
                  labelText: 'Branch Location *',
                ),
                items: activeLocs
                    .map(
                      (l) => DropdownMenuItem(
                        value: l['id'].toString(),
                        child: Text('${l['location_code']} • ${l['name']}'),
                      ),
                    )
                    .toList(),
                onChanged: (v) => setLocal(() => locId = v ?? locId),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                final res = await _service.attendanceKiosks(
                  tenantId: widget.tenantId,
                  action: 'create',
                  data: {
                    'device_name': nameCtrl.text.trim(),
                    'location_id': locId,
                  },
                );
                if (ctx.mounted) Navigator.pop(ctx);
                if (mounted) await _showCode(res);
                await _load();
              },
              child: const Text('Create & Issue Code'),
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
  }

  Future<void> _showCode(Map<String, dynamic> res) async {
    await showThqDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Kiosk Activation Code'),
        content: SelectableText(
          'Business: ${res['business_code']}\nDevice: ${res['device_code']}\nActivation Code: ${res['activation_code']}',
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(
                ClipboardData(
                  text: '${res['business_code']} / ${res['activation_code']}',
                ),
              );
              ThqNotify.showSnackBar(
                context,
                const SnackBar(content: Text('Copied activation details.')),
              );
            },
            child: const Text('Copy'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 42,
        title: Text('${widget.businessName} | Attendance Kiosks'),
        actions: [
          IconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
          const AdminHomeButton(),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _createKiosk,
        icon: const Icon(Icons.add),
        label: const Text('Register Kiosk'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                if (_error != null)
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                Card(
                  child: ListTile(
                    leading: Icon(
                      _moduleEnabled
                          ? Icons.verified_outlined
                          : Icons.pause_circle_outline,
                      color: _moduleEnabled ? Colors.green : Colors.orange,
                    ),
                    title: Text(
                      'Attendance Module: ${_moduleEnabled ? "Enabled" : "Disabled"}',
                    ),
                    subtitle: const Text(
                      'Enable or disable the Attendance & Workforce module from Business Details -> Module Access.',
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                ..._devices.map(
                  (d) => Card(
                    child: ListTile(
                      leading: const Icon(Icons.tablet_android),
                      title: Text(
                        '${d['device_code']} • ${d['device_name']} [${d['status']}]',
                      ),
                      subtitle: Text(
                        'Branch: ${d['location_name']} • Last heartbeat: ${d['last_heartbeat_at'] ?? 'Never'} • Drift: ${d['clock_drift_seconds'] ?? 0}s',
                      ),
                      trailing: Wrap(
                        spacing: 6,
                        children: [
                          OutlinedButton(
                            onPressed: () async {
                              final res = await _service.attendanceKiosks(
                                tenantId: widget.tenantId,
                                action: 'issue_activation',
                                data: {'device_id': d['id']},
                              );
                              if (mounted) await _showCode(res);
                              await _load();
                            },
                            child: const Text('New Code'),
                          ),
                          if (d['status'] != 'revoked')
                            TextButton(
                              onPressed: () async {
                                await _service.attendanceKiosks(
                                  tenantId: widget.tenantId,
                                  action: 'revoke',
                                  data: {'device_id': d['id']},
                                );
                                await _load();
                              },
                              child: const Text('Revoke'),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
