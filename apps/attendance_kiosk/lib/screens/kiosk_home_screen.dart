import 'dart:async';

import 'package:erp_core/erp_core.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:uuid/uuid.dart';

import '../services/kiosk_lock_service.dart';
import '../services/kiosk_nfc_service.dart';
import '../services/kiosk_storage_service.dart';
import '../services/kiosk_sync_service.dart';

class KioskHomeScreen extends StatefulWidget {
  final KioskBinding binding;
  final KioskStorageService storage;
  final KioskSyncService syncService;
  final List<AttendanceHardwareAdapter> adapters;
  final VoidCallback onRevokedOrUnbound;

  const KioskHomeScreen({
    super.key,
    required this.binding,
    required this.storage,
    required this.syncService,
    required this.adapters,
    required this.onRevokedOrUnbound,
  });

  @override
  State<KioskHomeScreen> createState() => _KioskHomeScreenState();
}

class _KioskHomeScreenState extends State<KioskHomeScreen> {
  final _engine = const AttendanceCalculationEngine();
  final _lockService = KioskLockService();
  final _nfcService = KioskNfcService();

  DateTime _now = DateTime.now();
  Timer? _clockTimer;
  Timer? _syncTimer;
  Timer? _bannerResetTimer;

  bool _online = true;
  bool _syncInFlight = false;
  bool _syncQueued = false;
  int _pendingCount = 0;
  DateTime? _lastSyncAt;
  String? _lastSyncError;
  KioskLockStatus? _lockStatus;
  Map<String, dynamic> _directory = const {};
  final Map<AttendanceRegistrationMethod, AttendanceHardwareCapability> _caps =
      {};

  // Confirmation feedback overlay
  String? _feedbackTitle;
  String? _feedbackSubtitle;
  bool _feedbackSuccess = true;

  @override
  void initState() {
    super.initState();
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
    _syncTimer = Timer.periodic(const Duration(seconds: 30), (_) => _syncAll());
    _init();
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _syncTimer?.cancel();
    _bannerResetTimer?.cancel();
    _nfcService.stopReaderMode();
    _lockService.setKeepScreenOn(false);
    super.dispose();
  }

  Future<void> _init() async {
    await _lockService.setKeepScreenOn(true);
    var status = await _lockService.getStatus();
    if (status != null && !status.autoStartEnabled) {
      await _lockService.setAutoStartEnabled(true);
      status = await _lockService.getStatus();
    }
    for (final a in widget.adapters) {
      await a.initialize();
      final cap = await a.checkAvailability();
      _caps[a.method] = cap;
    }
    final cachedDir = await widget.storage.readDirectory();
    final queue = await widget.storage.readQueue();
    if (mounted) {
      setState(() {
        _lockStatus = status;
        _directory = cachedDir;
        _pendingCount = queue.length;
      });
    }
    await _syncAll();
  }

  Future<void> _syncAll() async {
    if (_syncInFlight) {
      _syncQueued = true;
      return;
    }
    _syncInFlight = true;
    try {
      await widget.syncService.flushQueue(widget.binding);
      final dir = await widget.syncService.refreshDirectory(widget.binding);
      final queue = await widget.storage.readQueue();
      if (mounted) {
        setState(() {
          _online = true;
          _directory = dir;
          _pendingCount = queue.length;
          _lastSyncAt = DateTime.now();
          _lastSyncError = null;
        });
      }
    } on KioskRevokedException {
      await _lockService.setAutoStartEnabled(false);
      await widget.storage.clearBinding(preserveQueue: true);
      if (mounted) widget.onRevokedOrUnbound();
    } catch (e) {
      final queue = await widget.storage.readQueue();
      if (mounted) {
        setState(() {
          _online = false;
          _pendingCount = queue.length;
          _lastSyncError = e.toString();
        });
      }
    } finally {
      _syncInFlight = false;
      if (_syncQueued && mounted) {
        _syncQueued = false;
        unawaited(_syncAll());
      }
    }
  }

  Future<void> _startMethod(AttendanceRegistrationMethod method) async {
    final adapter = widget.adapters.firstWhere((a) => a.method == method);
    String? presentedToken;

    if (method == AttendanceRegistrationMethod.qr) {
      presentedToken = await _scanQrTokenDialog();
      if (presentedToken == null || presentedToken.isEmpty) return;
    } else if (method == AttendanceRegistrationMethod.nfc) {
      presentedToken = await _tapCardPromptDialog();
      if (presentedToken == null || presentedToken.isEmpty) return;
    }

    final verification = await adapter.verifyEmployee(
      AttendanceVerificationRequest(
        tenantId: widget.binding.tenantId,
        locationId: widget.binding.locationId,
        deviceId: widget.binding.deviceId,
        isOffline: !_online,
        presentedToken: presentedToken,
        localDirectory: _directory,
      ),
    );

    if (!verification.matched || verification.staffId == null) {
      _showFeedback(
        success: false,
        title: 'Verification Failed',
        subtitle: verification.failureReason ?? 'Unable to verify employee.',
      );
      return;
    }

    final employees = (_directory['employees'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final emp = employees.cast<Map<String, dynamic>?>().firstWhere(
      (e) => e?['staff_id'] == verification.staffId,
      orElse: () => null,
    );
    if (emp == null) {
      _showFeedback(
        success: false,
        title: 'Unauthorized Employee',
        subtitle: 'Employee is not active in ${widget.binding.locationName}.',
      );
      return;
    }

    final lastWire = emp['last_event_type']?.toString();
    final lastType = lastWire != null && lastWire.isNotEmpty
        ? AttendanceEventType.fromWire(lastWire)
        : null;
    final allowed = _engine.allowedNextEvents(lastType);
    final chosenAction = allowed.length == 1
        ? allowed.first
        : await _chooseActionDialog(
            employeeName: emp['name']?.toString() ?? 'Employee',
            allowed: allowed,
            suggested: _engine.inferPrimaryAction(lastType),
          );
    if (chosenAction == null) return;

    final seq = await widget.storage.nextSequenceNo();
    final event = {
      'event_uuid': const Uuid().v4(),
      'staff_id': verification.staffId,
      'event_type': chosenAction.wire,
      'registration_method': method.wire,
      'event_timestamp': DateTime.now().toUtc().toIso8601String(),
      'device_sequence_no': seq,
      'credential_id': verification.credentialId,
      'verification_result': verification.verificationStatus,
      'verification_metadata': verification.metadata,
      'offline_captured': !_online,
    };

    await widget.storage.enqueueEvent(event);
    // Update optimistic local directory state so rapid consecutive punches respect state machine
    emp['last_event_type'] = chosenAction.wire;
    emp['last_event_at'] = event['event_timestamp'];
    await widget.storage.saveDirectory(_directory);

    _showFeedback(
      success: true,
      title: emp['name']?.toString() ?? 'Employee',
      subtitle:
          '${chosenAction.wire.replaceAll('_', ' ')} recorded via ${method.wire.toUpperCase()}',
    );

    await _syncAll();
  }

  void _showFeedback({
    required bool success,
    required String title,
    required String subtitle,
  }) {
    _bannerResetTimer?.cancel();
    setState(() {
      _feedbackSuccess = success;
      _feedbackTitle = title;
      _feedbackSubtitle = subtitle;
    });
    _bannerResetTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _feedbackTitle = null);
    });
  }

  Future<String?> _scanQrTokenDialog() async {
    final controller = MobileScannerController(
      detectionSpeed: DetectionSpeed.noDuplicates,
      formats: const [BarcodeFormat.qrCode],
    );
    String? scanned;
    var handled = false;
    try {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Row(
            children: [
              const Expanded(child: Text('Scan Employee QR Badge')),
              IconButton(
                tooltip: 'Toggle Flash',
                onPressed: () => controller.toggleTorch(),
                icon: const Icon(Icons.flash_on_outlined),
              ),
              IconButton(
                tooltip: 'Switch Camera',
                onPressed: () => controller.switchCamera(),
                icon: const Icon(Icons.cameraswitch_outlined),
              ),
            ],
          ),
          content: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: (MediaQuery.sizeOf(ctx).width - 48).clamp(240.0, 340.0),
              maxHeight: (MediaQuery.sizeOf(ctx).height - 140).clamp(
                200.0,
                320.0,
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: MobileScanner(
                controller: controller,
                errorBuilder: (context, error) => Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.videocam_off_outlined, size: 40),
                        const SizedBox(height: 8),
                        Text(
                          'Camera unavailable: ${error.errorCode.name}',
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          onPressed: () => controller.start(),
                          icon: const Icon(Icons.refresh),
                          label: const Text('Retry Camera'),
                        ),
                      ],
                    ),
                  ),
                ),
                onDetect: (capture) {
                  if (handled) return;
                  for (final barcode in capture.barcodes) {
                    final raw = barcode.rawValue;
                    if (raw != null && raw.trim().isNotEmpty) {
                      handled = true;
                      scanned = raw.trim();
                      if (ctx.mounted) Navigator.pop(ctx);
                      break;
                    }
                  }
                },
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
          ],
        ),
      );
    } finally {
      await controller.dispose();
    }
    return scanned;
  }

  Future<String?> _tapCardPromptDialog() async {
    final ctrl = TextEditingController();
    final nfcStatus = await _nfcService.checkStatus();
    var handled = false;
    String? res;

    if (!mounted) {
      ctrl.dispose();
      return null;
    }

    try {
      res = await showDialog<String>(
        context: context,
        builder: (ctx) {
          if (nfcStatus.supported && nfcStatus.enabled) {
            unawaited(
              _nfcService.startReaderMode((uidHex) {
                if (handled) return;
                handled = true;
                if (ctx.mounted) Navigator.pop(ctx, uidHex);
              }),
            );
          }
          final statusText = !nfcStatus.supported
              ? 'Built-in NFC not detected on this device; use external HID USB card reader.'
              : (!nfcStatus.enabled
                    ? 'Device NFC is turned off in Android Settings (or use HID USB reader).'
                    : 'Android NFC ready — hold card near reader, or scan via HID USB.');

          return AlertDialog(
            title: const Text('Tap NFC / RFID Card'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(statusText, style: Theme.of(ctx).textTheme.bodySmall),
                const SizedBox(height: 12),
                TextField(
                  controller: ctrl,
                  autofocus: true,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Card UID / Token (NFC or HID input)',
                  ),
                  onSubmitted: (v) {
                    if (handled) return;
                    handled = true;
                    Navigator.pop(ctx, v.trim());
                  },
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () {
                  if (handled) return;
                  handled = true;
                  Navigator.pop(ctx, ctrl.text.trim());
                },
                child: const Text('Verify'),
              ),
            ],
          );
        },
      );
    } finally {
      await _nfcService.stopReaderMode();
      ctrl.dispose();
    }
    return res;
  }

  Future<AttendanceEventType?> _chooseActionDialog({
    required String employeeName,
    required List<AttendanceEventType> allowed,
    required AttendanceEventType suggested,
  }) {
    return showDialog<AttendanceEventType>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Welcome, $employeeName'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: allowed.map((type) {
            final isPrimary = type == suggested;
            final label = switch (type) {
              AttendanceEventType.checkIn => 'Check In',
              AttendanceEventType.checkOut => 'Check Out',
              AttendanceEventType.breakStart => 'Start Break',
              AttendanceEventType.breakEnd => 'End Break',
            };
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: isPrimary
                  ? FilledButton(
                      onPressed: () => Navigator.pop(ctx, type),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        child: Text(
                          label,
                          style: const TextStyle(fontSize: 18),
                        ),
                      ),
                    )
                  : OutlinedButton(
                      onPressed: () => Navigator.pop(ctx, type),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        child: Text(
                          label,
                          style: const TextStyle(fontSize: 18),
                        ),
                      ),
                    ),
            );
          }).toList(),
        ),
      ),
    );
  }

  Future<void> _openAdminMenu() async {
    final pinCtrl = TextEditingController();
    String? pinError;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Kiosk Admin Unlock'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: pinCtrl,
                obscureText: true,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Enter Admin PIN'),
              ),
              if (pinError != null) ...[
                const SizedBox(height: 8),
                Text(
                  pinError!,
                  style: TextStyle(
                    color: Theme.of(ctx).colorScheme.error,
                    fontSize: 12,
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                final verified = await widget.storage.verifyAdminPin(
                  pinCtrl.text,
                );
                if (!verified) {
                  setLocal(() => pinError = 'Incorrect Admin PIN.');
                  return;
                }
                if (ctx.mounted) Navigator.pop(ctx, true);
              },
              child: const Text('Unlock'),
            ),
          ],
        ),
      ),
    );
    pinCtrl.dispose();
    if (ok != true || !mounted) return;

    final statusNow = await _lockService.getStatus();
    var hasCustomPin = await widget.storage.hasCustomAdminPin();
    if (!mounted) return;
    setState(() => _lockStatus = statusNow);

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        var autoStart = _lockStatus?.autoStartEnabled ?? false;
        final modeLabel = switch (_lockStatus?.mode) {
          'locked' => 'Managed Lock-Task (Device Owner)',
          'pinned' => 'Android Screen Pinning (Standard)',
          _ => 'Unlocked (Normal App Window)',
        };
        return StatefulBuilder(
          builder: (ctx, setLocal) => AlertDialog(
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 20,
            ),
            title: const Text('Kiosk Administration'),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!hasCustomPin)
                      Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: Colors.orange.shade50,
                          border: Border.all(color: Colors.orange),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          'Default Admin PIN (2580) is still active. Change it before starting a pilot.',
                          style: TextStyle(
                            color: Colors.orange.shade900,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    Text(
                      'Device: ${widget.binding.deviceCode} (${widget.binding.deviceName})',
                    ),
                    Text('Kiosk Mode: $modeLabel'),
                    Text(
                      'Lock-Task Allowlisted: ${_lockStatus?.lockTaskPermitted == true ? 'Yes (Device Owner)' : 'No (Standard screen pinning only)'}',
                      style: Theme.of(ctx).textTheme.bodySmall,
                    ),
                    Text('Pending Offline Queue: $_pendingCount event(s)'),
                    if (_lastSyncAt != null)
                      Text(
                        'Last Sync: ${_lastSyncAt!.toLocal().toIso8601String().substring(0, 19)}',
                      ),
                    if (_lastSyncError != null)
                      Text(
                        'Last Sync Error: $_lastSyncError',
                        style: TextStyle(
                          color: Theme.of(ctx).colorScheme.error,
                          fontSize: 12,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: autoStart,
                      title: const Text('Auto-Start After Android Reboot'),
                      onChanged: (v) async {
                        await _lockService.setAutoStartEnabled(v);
                        final refreshed = await _lockService.getStatus();
                        setLocal(() => autoStart = v);
                        if (mounted) setState(() => _lockStatus = refreshed);
                      },
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: () async {
                        final started = await _lockService.startLockTask();
                        if (mounted) setState(() => _lockStatus = started);
                        if (ctx.mounted) Navigator.pop(ctx);
                      },
                      icon: const Icon(Icons.lock_outline),
                      label: const Text('Enable Android Lock-Task Mode'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () async {
                        await _lockService.stopLockTask();
                        final refreshed = await _lockService.getStatus();
                        if (mounted) setState(() => _lockStatus = refreshed);
                        if (ctx.mounted) Navigator.pop(ctx);
                      },
                      icon: const Icon(Icons.lock_open_outlined),
                      label: const Text('Exit Lock-Task Mode'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () async {
                        final changed = await _changeAdminPinDialog();
                        if (changed) {
                          setLocal(() => hasCustomPin = true);
                        }
                      },
                      icon: const Icon(Icons.pin_outlined),
                      label: const Text('Change Admin PIN'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () async {
                        Navigator.pop(ctx);
                        await _syncAll();
                      },
                      icon: const Icon(Icons.sync),
                      label: const Text('Force Sync Now'),
                    ),
                    TextButton.icon(
                      onPressed: () async {
                        Navigator.pop(ctx);
                        await _lockService.setAutoStartEnabled(false);
                        await widget.storage.clearBinding(preserveQueue: true);
                        if (mounted) widget.onRevokedOrUnbound();
                      },
                      icon: const Icon(Icons.link_off),
                      label: Text(
                        _pendingCount > 0
                            ? 'Unbind Kiosk (keeps $_pendingCount queued event(s))'
                            : 'Unbind Kiosk',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Close'),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<bool> _changeAdminPinDialog() async {
    final pin1 = TextEditingController();
    final pin2 = TextEditingController();
    String? err;
    var saved = false;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Change Kiosk Admin PIN'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: pin1,
                obscureText: true,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'New PIN (min 4 digits, not 2580)',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: pin2,
                obscureText: true,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Confirm New PIN'),
              ),
              if (err != null) ...[
                const SizedBox(height: 8),
                Text(
                  err!,
                  style: TextStyle(
                    color: Theme.of(ctx).colorScheme.error,
                    fontSize: 12,
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                final p1 = pin1.text.trim();
                final p2 = pin2.text.trim();
                if (p1 != p2) {
                  setLocal(() => err = 'PINs do not match.');
                  return;
                }
                try {
                  await widget.storage.setAdminPin(p1);
                  saved = true;
                  if (ctx.mounted) Navigator.pop(ctx);
                } catch (e) {
                  setLocal(() => err = '$e');
                }
              },
              child: const Text('Save PIN'),
            ),
          ],
        ),
      ),
    );
    pin1.dispose();
    pin2.dispose();
    return saved;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final timeStr =
        '${_now.hour.toString().padLeft(2, '0')}:${_now.minute.toString().padLeft(2, '0')}:${_now.second.toString().padLeft(2, '0')}';
    final dateStr =
        '${_now.year}-${_now.month.toString().padLeft(2, '0')}-${_now.day.toString().padLeft(2, '0')}';

    return Scaffold(
      appBar: AppBar(
        title: Text(
          '${widget.binding.tenantName} • ${widget.binding.locationName}',
        ),
        actions: [
          Chip(
            avatar: Icon(
              _online ? Icons.cloud_done_outlined : Icons.cloud_off_outlined,
              size: 16,
              color: _online ? Colors.green : Colors.orange,
            ),
            label: Text(
              _online
                  ? (_pendingCount > 0 ? 'Syncing ($_pendingCount)' : 'Online')
                  : 'Offline ($_pendingCount queued)',
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            tooltip: 'Kiosk Admin',
            onPressed: _openAdminMenu,
            icon: const Icon(Icons.admin_panel_settings_outlined),
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Text(
              timeStr,
              style: const TextStyle(fontSize: 44, fontWeight: FontWeight.w800),
            ),
            Text(
              '$dateStr • ${widget.binding.deviceName} (${widget.binding.deviceCode})',
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 15),
            ),
            const SizedBox(height: 16),
            if (_feedbackTitle != null)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: _feedbackSuccess
                      ? Colors.green.shade50
                      : scheme.errorContainer,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: _feedbackSuccess ? Colors.green : scheme.error,
                  ),
                ),
                child: Column(
                  children: [
                    Text(
                      _feedbackTitle!,
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.bold,
                        color: _feedbackSuccess
                            ? Colors.green.shade900
                            : scheme.onErrorContainer,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(_feedbackSubtitle ?? ''),
                  ],
                ),
              ),
            Expanded(
              child: GridView.count(
                crossAxisCount: MediaQuery.sizeOf(context).width > 700 ? 4 : 2,
                crossAxisSpacing: 16,
                mainAxisSpacing: 16,
                children: [
                  _methodTile(
                    method: AttendanceRegistrationMethod.face,
                    icon: Icons.face_retouching_natural,
                    label: 'Face',
                  ),
                  _methodTile(
                    method: AttendanceRegistrationMethod.fingerprint,
                    icon: Icons.fingerprint,
                    label: 'Fingerprint',
                  ),
                  _methodTile(
                    method: AttendanceRegistrationMethod.nfc,
                    icon: Icons.contactless_outlined,
                    label: 'Tap Card',
                  ),
                  _methodTile(
                    method: AttendanceRegistrationMethod.qr,
                    icon: Icons.qr_code_scanner_rounded,
                    label: 'Scan QR',
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _methodTile({
    required AttendanceRegistrationMethod method,
    required IconData icon,
    required String label,
  }) {
    final cap = _caps[method];
    final available = cap?.available ?? true;
    return ElevatedButton(
      style: ElevatedButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        padding: const EdgeInsets.all(20),
      ),
      onPressed: () => _startMethod(method),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 52),
          const SizedBox(height: 12),
          Text(
            label,
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          Text(
            available
                ? (cap?.supportsOffline == true
                      ? 'Online & Offline'
                      : 'Online Ready')
                : 'Hardware Required',
            style: Theme.of(context).textTheme.bodySmall,
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}
