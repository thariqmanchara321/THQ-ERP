import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class KioskNfcStatus {
  final bool supported;
  final bool enabled;

  const KioskNfcStatus({required this.supported, required this.enabled});
}

/// Bridges Android's built-in NfcAdapter reader mode when available.
/// HID USB card wedge readers work concurrently through keyboard focus without this channel.
class KioskNfcService {
  static const _channel = MethodChannel('com.thq.erp/kiosk_nfc');

  bool get _isAndroid => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<KioskNfcStatus> checkStatus() async {
    if (!_isAndroid) {
      return const KioskNfcStatus(supported: false, enabled: false);
    }
    try {
      final res = await _channel.invokeMethod<dynamic>('checkNfcStatus');
      if (res is Map) {
        return KioskNfcStatus(
          supported: res['supported'] == true,
          enabled: res['enabled'] == true,
        );
      }
      return const KioskNfcStatus(supported: false, enabled: false);
    } catch (_) {
      return const KioskNfcStatus(supported: false, enabled: false);
    }
  }

  Future<({bool started, String? reason})> startReaderMode(
    void Function(String uidHex) onTagRead,
  ) async {
    if (!_isAndroid) {
      return (started: false, reason: 'non_android');
    }
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onNfcTagRead') {
        final uid = call.arguments?.toString().trim() ?? '';
        if (uid.isNotEmpty) {
          onTagRead(uid);
        }
      }
    });
    try {
      final res = await _channel.invokeMethod<dynamic>('startReaderMode');
      if (res is Map) {
        return (
          started: res['started'] == true,
          reason: res['reason']?.toString(),
        );
      }
      return (started: false, reason: 'unknown');
    } catch (e) {
      return (started: false, reason: e.toString());
    }
  }

  Future<void> stopReaderMode() async {
    if (!_isAndroid) return;
    _channel.setMethodCallHandler(null);
    try {
      await _channel.invokeMethod<dynamic>('stopReaderMode');
    } catch (_) {}
  }
}
