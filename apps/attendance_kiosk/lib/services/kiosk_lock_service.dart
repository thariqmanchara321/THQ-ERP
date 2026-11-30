import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class KioskLockService {
  static const _channel = MethodChannel('com.thq.erp/kiosk_lock');

  Future<bool> startLockTask() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      return await _channel.invokeMethod<bool>('startLockTask') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> stopLockTask() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      return await _channel.invokeMethod<bool>('stopLockTask') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> isInLockTaskMode() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      return await _channel.invokeMethod<bool>('isInLockTaskMode') ?? false;
    } catch (_) {
      return false;
    }
  }
}
