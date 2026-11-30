import 'package:erp_core/erp_core.dart';
import 'package:flutter/material.dart';
import 'package:thq_ui/thq_ui.dart';

import 'adapters/face_recognition_adapter.dart';
import 'adapters/fingerprint_adapter.dart';
import 'adapters/nfc_card_adapter.dart';
import 'adapters/qr_badge_adapter.dart';
import 'screens/kiosk_activation_screen.dart';
import 'screens/kiosk_home_screen.dart';
import 'services/kiosk_storage_service.dart';
import 'services/kiosk_sync_service.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const AttendanceKioskApp());
}

class AttendanceKioskApp extends StatefulWidget {
  const AttendanceKioskApp({super.key});

  @override
  State<AttendanceKioskApp> createState() => _AttendanceKioskAppState();
}

class _AttendanceKioskAppState extends State<AttendanceKioskApp> {
  final _storage = KioskStorageService();
  late final _syncService = KioskSyncService(storage: _storage);
  late final List<AttendanceHardwareAdapter> _adapters = [
    FaceRecognitionAdapter(),
    FingerprintAdapter(),
    NfcCardAdapter(),
    QrBadgeAdapter(
      isNonceConsumed: _storage.hasConsumedNonce,
      markNonceConsumed: _storage.recordConsumedNonce,
    ),
  ];

  KioskBinding? _binding;
  List<AttendanceHardwareCapability> _capabilities = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    final caps = <AttendanceHardwareCapability>[];
    for (final a in _adapters) {
      await a.initialize();
      caps.add(await a.checkAvailability());
    }
    final binding = await _storage.readBinding();
    if (mounted) {
      setState(() {
        _capabilities = caps;
        _binding = binding;
        _loading = false;
      });
    }
  }

  @override
  void dispose() {
    for (final a in _adapters) {
      a.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'THQ Attendance Kiosk',
      debugShowCheckedModeBanner: false,
      theme: UiDesignProfile.fallback('pos').theme(),
      home: _loading
          ? const Scaffold(body: Center(child: CircularProgressIndicator()))
          : _binding == null
          ? KioskActivationScreen(
              syncService: _syncService,
              capabilities: _capabilities,
              onActivated: (b) => setState(() => _binding = b),
            )
          : KioskHomeScreen(
              binding: _binding!,
              storage: _storage,
              syncService: _syncService,
              adapters: _adapters,
              onRevokedOrUnbound: () => setState(() => _binding = null),
            ),
    );
  }
}
