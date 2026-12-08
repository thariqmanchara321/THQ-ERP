import 'dart:async';

import 'package:erp_core/erp_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:thq_ui/thq_ui.dart';

class AttendanceBadgeLookupMatch {
  final bool matched;
  final String? staffId;
  final String? staffName;
  final String? staffCode;
  final String? credentialType;
  final String? credentialIdentifier;
  final String? credentialStatus;
  final String message;

  const AttendanceBadgeLookupMatch({
    required this.matched,
    this.staffId,
    this.staffName,
    this.staffCode,
    this.credentialType,
    this.credentialIdentifier,
    this.credentialStatus,
    required this.message,
  });

  factory AttendanceBadgeLookupMatch.miss(String message) =>
      AttendanceBadgeLookupMatch(matched: false, message: message);
}

enum AttendanceScannerAction { inspectToday, viewHistory }

class AttendanceScannerDialogOutcome {
  final String staffId;
  final AttendanceScannerAction action;

  const AttendanceScannerDialogOutcome({
    required this.staffId,
    required this.action,
  });
}

Future<AttendanceScannerDialogOutcome?> showAttendanceScannerDialog(
  BuildContext context, {
  required String tenantId,
  required List<Map<String, dynamic>> staffList,
  required List<Map<String, dynamic>> credentialsStaff,
  bool initialCameraTab = false,
}) {
  return showThqDialog<AttendanceScannerDialogOutcome>(
    context: context,
    builder: (_) => _AttendanceScannerDialog(
      tenantId: tenantId,
      staffList: staffList,
      credentialsStaff: credentialsStaff,
      initialCameraTab: initialCameraTab,
    ),
  );
}

class AttendanceBadgeResolver {
  const AttendanceBadgeResolver._();

  static bool get supportsCameraScanner =>
      kIsWeb ||
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.macOS;

  /// Resolves signed dynamic QR tokens (`THQATT1|...`), issued credential
  /// identifiers, or employee codes against the authorized business directory.
  static AttendanceBadgeLookupMatch resolveToken({
    required String rawInput,
    required String tenantId,
    required List<Map<String, dynamic>> staffList,
    required List<Map<String, dynamic>> credentialsStaff,
    DateTime? nowUtc,
  }) {
    final raw = rawInput.trim();
    if (raw.isEmpty) {
      return AttendanceBadgeLookupMatch.miss(
        'Scan a badge QR/USB card or type an employee code.',
      );
    }

    final signed = SignedAttendanceQrToken.tryParse(raw);
    if (signed != null) {
      if (signed.tenantId != tenantId) {
        return AttendanceBadgeLookupMatch.miss(
          'Scanned QR badge belongs to a different business.',
        );
      }
      final checkNow = (nowUtc ?? DateTime.now()).toUtc();
      final staffEntry = _findStaff(
        signed.staffId,
        staffList,
        credentialsStaff,
      );
      Map<String, dynamic>? matchedCred;
      for (final s in credentialsStaff) {
        for (final c in _rows(s['credentials'])) {
          if (c['id']?.toString() == signed.credentialId) {
            matchedCred = c;
            break;
          }
        }
      }
      final status = matchedCred?['status']?.toString() ?? 'unknown';
      if (matchedCred != null && status != 'active') {
        return AttendanceBadgeLookupMatch(
          matched: false,
          staffId: signed.staffId,
          staffName: staffEntry?['name']?.toString(),
          staffCode: staffEntry?['staff_code']?.toString(),
          credentialType: 'qr_badge',
          credentialIdentifier: matchedCred['credential_identifier']
              ?.toString(),
          credentialStatus: status,
          message: 'QR credential is $status and cannot be used.',
        );
      }
      if (signed.isExpiredAt(checkNow)) {
        return AttendanceBadgeLookupMatch(
          matched: false,
          staffId: signed.staffId,
          staffName: staffEntry?['name']?.toString(),
          staffCode: staffEntry?['staff_code']?.toString(),
          credentialType: 'qr_badge',
          credentialIdentifier: matchedCred?['credential_identifier']
              ?.toString(),
          credentialStatus: 'expired',
          message: 'Dynamic QR token has expired.',
        );
      }
      return AttendanceBadgeLookupMatch(
        matched: true,
        staffId: signed.staffId,
        staffName: staffEntry?['name']?.toString() ?? 'Employee',
        staffCode: staffEntry?['staff_code']?.toString() ?? '',
        credentialType: 'qr_badge',
        credentialIdentifier:
            matchedCred?['credential_identifier']?.toString() ??
            signed.credentialId,
        credentialStatus: status == 'unknown' ? 'active' : status,
        message:
            'Verified dynamic QR credential (${matchedCred == null ? 'signed token' : 'active'}).',
      );
    }

    final needle = raw.toLowerCase();
    for (final s in credentialsStaff) {
      final creds = _rows(s['credentials']);
      for (final c in creds) {
        final identifier = c['credential_identifier']?.toString().trim() ?? '';
        if (identifier.isNotEmpty && identifier.toLowerCase() == needle) {
          final status = c['status']?.toString() ?? 'active';
          if (status != 'active') {
            return AttendanceBadgeLookupMatch(
              matched: false,
              staffId: s['id']?.toString(),
              staffName: s['name']?.toString(),
              staffCode: s['staff_code']?.toString(),
              credentialType: c['credential_type']?.toString(),
              credentialIdentifier: identifier,
              credentialStatus: status,
              message: 'Credential "$identifier" is $status.',
            );
          }
          return AttendanceBadgeLookupMatch(
            matched: true,
            staffId: s['id']?.toString(),
            staffName: s['name']?.toString() ?? 'Employee',
            staffCode: s['staff_code']?.toString() ?? '',
            credentialType: c['credential_type']?.toString(),
            credentialIdentifier: identifier,
            credentialStatus: status,
            message: 'Matched active ${c['credential_type'] ?? 'credential'}.',
          );
        }
      }
    }

    final merged = [...staffList, ...credentialsStaff];
    for (final s in merged) {
      final code = s['staff_code']?.toString().trim().toLowerCase() ?? '';
      final id = s['id']?.toString().trim().toLowerCase() ?? '';
      final name = s['name']?.toString().trim().toLowerCase() ?? '';
      if (code == needle || id == needle || name == needle) {
        return AttendanceBadgeLookupMatch(
          matched: true,
          staffId: s['id']?.toString(),
          staffName: s['name']?.toString() ?? 'Employee',
          staffCode: s['staff_code']?.toString() ?? '',
          credentialType: 'staff_code',
          credentialIdentifier: s['staff_code']?.toString(),
          credentialStatus: s['active'] == false ? 'inactive' : 'active',
          message: 'Matched employee directory record.',
        );
      }
    }

    return AttendanceBadgeLookupMatch.miss(
      'No active QR badge, card identifier, or employee matched "$raw".',
    );
  }

  static Map<String, dynamic>? _findStaff(
    String staffId,
    List<Map<String, dynamic>> staffList,
    List<Map<String, dynamic>> credentialsStaff,
  ) {
    for (final list in [credentialsStaff, staffList]) {
      for (final s in list) {
        if (s['id']?.toString() == staffId) return s;
      }
    }
    return null;
  }

  static List<Map<String, dynamic>> _rows(dynamic value) =>
      (value as List? ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
}

class _AttendanceScannerDialog extends StatefulWidget {
  final String tenantId;
  final List<Map<String, dynamic>> staffList;
  final List<Map<String, dynamic>> credentialsStaff;
  final bool initialCameraTab;

  const _AttendanceScannerDialog({
    required this.tenantId,
    required this.staffList,
    required this.credentialsStaff,
    this.initialCameraTab = false,
  });

  @override
  State<_AttendanceScannerDialog> createState() =>
      _AttendanceScannerDialogState();
}

class _AttendanceScannerDialogState extends State<_AttendanceScannerDialog>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController = TabController(
    length: 2,
    vsync: this,
    initialIndex: widget.initialCameraTab ? 1 : 0,
  );
  final TextEditingController _inputCtrl = TextEditingController();
  final FocusNode _inputFocus = FocusNode();

  Timer? _debounce;
  MobileScannerController? _cameraController;
  bool _cameraActive = false;
  int _activeTab = 0;
  String? _cameraError;

  String? _lastScannedToken;
  DateTime? _lastScanAt;
  AttendanceBadgeLookupMatch? _match;

  @override
  void initState() {
    super.initState();
    _activeTab = widget.initialCameraTab ? 1 : 0;
  }

  @override
  void dispose() {
    _debounce?.cancel();
    unawaited(_stopCamera(notify: false));
    _tabController.dispose();
    _inputCtrl.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  Future<void> _startCamera() async {
    if (!AttendanceBadgeResolver.supportsCameraScanner) {
      setState(() {
        _cameraError =
            'Camera QR preview is only active on browser (Chrome/Edge) or mobile. Use the USB HID / Badge Lookup tab on Windows desktop.';
      });
      return;
    }
    setState(() {
      _cameraError = null;
      _cameraActive = true;
    });
    _cameraController ??= MobileScannerController(
      formats: const [BarcodeFormat.qrCode, BarcodeFormat.code128],
    );
    try {
      await _cameraController!.start();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _cameraActive = false;
        _cameraError = _friendlyCameraError(e);
      });
    }
  }

  Future<void> _stopCamera({bool notify = true}) async {
    final ctrl = _cameraController;
    _cameraController = null;
    if (ctrl != null) {
      try {
        await ctrl.stop();
      } catch (_) {}
      try {
        await ctrl.dispose();
      } catch (_) {}
    }
    if (notify && mounted) {
      setState(() => _cameraActive = false);
    }
  }

  String _friendlyCameraError(Object error) {
    final msg = error.toString().toLowerCase();
    if (msg.contains('permission') || msg.contains('notallowed')) {
      return 'Camera permission was denied. Allow camera access in Chrome/Edge site settings and try again.';
    }
    if (msg.contains('notfound') ||
        msg.contains('no device') ||
        msg.contains('requested device not found')) {
      return 'No webcam or camera device was detected on this laptop. Use USB HID Scanner / Manual Lookup instead.';
    }
    return 'Unable to start browser camera: $error';
  }

  void _handleLookup(String raw, {bool fromScanner = false}) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return;

    final now = DateTime.now();
    if (fromScanner &&
        _lastScannedToken == trimmed &&
        _lastScanAt != null &&
        now.difference(_lastScanAt!) < const Duration(milliseconds: 1500)) {
      return;
    }
    _lastScannedToken = trimmed;
    _lastScanAt = now;

    final res = AttendanceBadgeResolver.resolveToken(
      rawInput: trimmed,
      tenantId: widget.tenantId,
      staffList: widget.staffList,
      credentialsStaff: widget.credentialsStaff,
    );
    if (!mounted) return;
    setState(() => _match = res);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.qr_code_scanner, size: 22),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              'Employee Badge Lookup (USB HID / Browser QR)',
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 580,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _capChip(
                    context,
                    Icons.keyboard_alt_outlined,
                    'USB HID Scanner: Ready',
                    supported: true,
                  ),
                  _capChip(
                    context,
                    Icons.videocam_outlined,
                    AttendanceBadgeResolver.supportsCameraScanner
                        ? 'Browser Camera QR: Supported'
                        : 'Camera QR: Browser/Android',
                    supported: AttendanceBadgeResolver.supportsCameraScanner,
                  ),
                  _capChip(
                    context,
                    Icons.nfc_outlined,
                    'Direct NFC / Biometrics: Android Kiosk Only',
                    supported: false,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TabBar(
                controller: _tabController,
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                onTap: (idx) {
                  setState(() => _activeTab = idx);
                  if (idx == 0 && _cameraActive) {
                    unawaited(_stopCamera());
                  }
                },
                tabs: const [
                  Tab(
                    icon: Icon(Icons.barcode_reader, size: 16),
                    text: 'USB HID / Manual Input',
                  ),
                  Tab(
                    icon: Icon(Icons.qr_code_2, size: 16),
                    text: 'Laptop Camera QR',
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_activeTab == 0)
                _buildHidTab(theme)
              else
                SizedBox(height: 220, child: _buildCameraTab(theme)),
              if (_match != null) ...[
                const SizedBox(height: 10),
                _buildMatchResultCard(context, _match!),
              ],
            ],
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

  Widget _buildHidTab(ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Click inside the field below and scan with any USB HID QR/Card reader, or enter an employee code/badge identifier:',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _inputCtrl,
          focusNode: _inputFocus,
          autofocus: true,
          decoration: InputDecoration(
            labelText: 'Scanned QR Token, Card UID / Identifier, or Staff Code',
            prefixIcon: const Icon(Icons.qr_code_outlined),
            suffixIcon: IconButton(
              tooltip: 'Clear input',
              icon: const Icon(Icons.clear, size: 18),
              onPressed: () {
                _inputCtrl.clear();
                setState(() => _match = null);
                _inputFocus.requestFocus();
              },
            ),
          ),
          onChanged: (value) {
            _debounce?.cancel();
            if (value.trim().isEmpty) {
              setState(() => _match = null);
              return;
            }
            _debounce = Timer(const Duration(milliseconds: 280), () {
              _handleLookup(value);
            });
          },
          onSubmitted: (value) {
            _debounce?.cancel();
            _handleLookup(value, fromScanner: true);
            _inputFocus.requestFocus();
          },
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            FilledButton.icon(
              onPressed: () => _handleLookup(_inputCtrl.text),
              icon: const Icon(Icons.search, size: 16),
              label: const Text('Lookup Badge'),
            ),
            Text(
              'Input isolation active: scanner bursts remain scoped to this lookup field.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildCameraTab(ThemeData theme) {
    if (!AttendanceBadgeResolver.supportsCameraScanner) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            'Browser webcam QR scanning is active when THQ Business is opened in Google Chrome or Microsoft Edge. On this native platform, please use the USB HID / Manual Input tab.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
        ),
      );
    }

    if (!_cameraActive || _cameraController == null) {
      return Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (_cameraError != null) ...[
            Container(
              padding: const EdgeInsets.all(10),
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(
                color: theme.colorScheme.errorContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                _cameraError!,
                style: TextStyle(
                  fontSize: 12,
                  color: theme.colorScheme.onErrorContainer,
                ),
              ),
            ),
          ],
          const Icon(Icons.videocam_outlined, size: 36),
          const SizedBox(height: 8),
          const Text(
            'Camera stays off until enabled. Closing this dialog immediately releases the webcam.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _startCamera,
            icon: const Icon(Icons.play_arrow_rounded, size: 18),
            label: const Text('Start Laptop Camera QR'),
          ),
        ],
      );
    }

    return Column(
      children: [
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: MobileScanner(
              controller: _cameraController!,
              onDetect: (capture) {
                for (final barcode in capture.barcodes) {
                  final val = barcode.rawValue;
                  if (val != null && val.trim().isNotEmpty) {
                    _inputCtrl.text = val.trim();
                    _handleLookup(val, fromScanner: true);
                    break;
                  }
                }
              },
              errorBuilder: (ctx, error) => Container(
                color: theme.colorScheme.errorContainer,
                padding: const EdgeInsets.all(12),
                alignment: Alignment.center,
                child: Text(
                  _friendlyCameraError(
                    error.errorDetails?.message ?? error.errorCode.name,
                  ),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    color: theme.colorScheme.onErrorContainer,
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            OutlinedButton.icon(
              onPressed: () => _cameraController?.switchCamera(),
              icon: const Icon(Icons.cameraswitch_outlined, size: 16),
              label: const Text('Switch Camera'),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              onPressed: _stopCamera,
              icon: const Icon(Icons.stop_circle_outlined, size: 16),
              label: const Text('Stop Camera'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildMatchResultCard(
    BuildContext context,
    AttendanceBadgeLookupMatch match,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final bg = match.matched
        ? Colors.green.withValues(alpha: 0.10)
        : scheme.errorContainer.withValues(alpha: 0.55);
    final border = match.matched ? Colors.green.shade600 : scheme.error;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: border.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                match.matched ? Icons.verified_user : Icons.error_outline,
                size: 18,
                color: border,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  match.matched
                      ? '${match.staffName} (${match.staffCode})'
                      : match.message,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          if (match.matched) ...[
            const SizedBox(height: 4),
            Text(
              '${match.message} • Type: ${match.credentialType ?? '-'} • Ref: ${match.credentialIdentifier ?? '-'}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (match.staffId != null) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  FilledButton.icon(
                    onPressed: () => Navigator.pop(
                      context,
                      AttendanceScannerDialogOutcome(
                        staffId: match.staffId!,
                        action: AttendanceScannerAction.inspectToday,
                      ),
                    ),
                    icon: const Icon(Icons.fact_check_outlined, size: 16),
                    label: const Text("Inspect Today's Attendance"),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => Navigator.pop(
                      context,
                      AttendanceScannerDialogOutcome(
                        staffId: match.staffId!,
                        action: AttendanceScannerAction.viewHistory,
                      ),
                    ),
                    icon: const Icon(Icons.history, size: 16),
                    label: const Text('Open Employee History'),
                  ),
                ],
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _capChip(
    BuildContext context,
    IconData icon,
    String label, {
    required bool supported,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: supported
            ? scheme.primaryContainer.withValues(alpha: 0.5)
            : scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14),
          const SizedBox(width: 5),
          Text(
            label,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}
