import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class KioskLockStatus {
  final bool lockTaskActive;
  final bool deviceOwner;
  final bool lockTaskPermitted;
  final String mode; // 'locked' | 'pinned' | 'none'
  final bool autoStartEnabled;

  const KioskLockStatus({
    required this.lockTaskActive,
    required this.deviceOwner,
    this.lockTaskPermitted = false,
    required this.mode,
    required this.autoStartEnabled,
  });

  factory KioskLockStatus.fromMap(Map<Object?, Object?> raw) => KioskLockStatus(
    lockTaskActive: raw['lockTaskActive'] == true || raw['started'] == true,
    deviceOwner: raw['deviceOwner'] == true,
    lockTaskPermitted: raw['lockTaskPermitted'] == true,
    mode: raw['mode']?.toString() ?? 'none',
    autoStartEnabled: raw['autoStartEnabled'] == true,
  );
}

class KioskLockService {
  static const _channel = MethodChannel('com.thq.erp/kiosk_lock');

  bool get _isAndroid => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<KioskLockStatus?> startLockTask() async {
    if (!_isAndroid) return null;
    try {
      final res = await _channel.invokeMethod<dynamic>('startLockTask');
      if (res is Map) return KioskLockStatus.fromMap(res);
      if (res is bool) {
        return KioskLockStatus(
          lockTaskActive: res,
          deviceOwner: false,
          mode: res ? 'pinned' : 'none',
          autoStartEnabled: false,
        );
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> stopLockTask() async {
    if (!_isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('stopLockTask') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> isInLockTaskMode() async {
    if (!_isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('isInLockTaskMode') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<KioskLockStatus?> getStatus() async {
    if (!_isAndroid) return null;
    try {
      final res = await _channel.invokeMethod<dynamic>('getStatus');
      if (res is Map) return KioskLockStatus.fromMap(res);
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> setAutoStartEnabled(bool enabled) async {
    if (!_isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('setAutoStartEnabled', {
            'enabled': enabled,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> setKeepScreenOn(bool enabled) async {
    if (!_isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('setKeepScreenOn', {
            'enabled': enabled,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }
}
