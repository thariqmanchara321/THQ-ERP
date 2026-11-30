import 'package:erp_core/erp_core.dart';
import 'package:flutter/material.dart';

import '../services/kiosk_storage_service.dart';
import '../services/kiosk_sync_service.dart';

class KioskActivationScreen extends StatefulWidget {
  final KioskSyncService syncService;
  final List<AttendanceHardwareCapability> capabilities;
  final ValueChanged<KioskBinding> onActivated;

  const KioskActivationScreen({
    super.key,
    required this.syncService,
    required this.capabilities,
    required this.onActivated,
  });

  @override
  State<KioskActivationScreen> createState() => _KioskActivationScreenState();
}

class _KioskActivationScreenState extends State<KioskActivationScreen> {
  final _bizCtrl = TextEditingController();
  final _codeCtrl = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _bizCtrl.dispose();
    _codeCtrl.dispose();
    super.dispose();
  }

  Future<void> _activate() async {
    if (_bizCtrl.text.trim().isEmpty || _codeCtrl.text.trim().isEmpty) {
      setState(() => _error = 'Enter both Business Code and Activation Code.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final binding = await widget.syncService.activate(
        businessCode: _bizCtrl.text,
        activationCode: _codeCtrl.text,
        capabilities: widget.capabilities,
      );
      if (mounted) widget.onActivated(binding);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Card(
            margin: const EdgeInsets.all(24),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(Icons.fingerprint_rounded, size: 48, color: scheme.primary),
                  const SizedBox(height: 12),
                  const Text(
                    'Activate THQ Attendance Kiosk',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Bind this Android terminal to an authorized business branch.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 20),
                  TextField(
                    controller: _bizCtrl,
                    textCapitalization: TextCapitalization.characters,
                    decoration: const InputDecoration(
                      labelText: 'Business Code',
                      prefixIcon: Icon(Icons.business_outlined),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _codeCtrl,
                    textCapitalization: TextCapitalization.characters,
                    decoration: const InputDecoration(
                      labelText: 'One-Time Activation Code',
                      prefixIcon: Icon(Icons.vpn_key_outlined),
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(_error!, style: TextStyle(color: scheme.error)),
                  ],
                  const SizedBox(height: 20),
                  FilledButton.icon(
                    onPressed: _busy ? null : _activate,
                    icon: _busy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.verified_outlined),
                    label: Text(_busy ? 'Activating...' : 'Activate Kiosk'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
