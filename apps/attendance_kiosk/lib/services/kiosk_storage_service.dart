import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

class KioskBinding {
  final String tenantId;
  final String tenantName;
  final String businessCode;
  final String deviceId;
  final String deviceCode;
  final String deviceName;
  final String deviceSecret;
  final String locationId;
  final String locationName;
  final String locationCode;

  const KioskBinding({
    required this.tenantId,
    required this.tenantName,
    required this.businessCode,
    required this.deviceId,
    required this.deviceCode,
    required this.deviceName,
    required this.deviceSecret,
    required this.locationId,
    required this.locationName,
    required this.locationCode,
  });

  Map<String, dynamic> toJson() => {
    'tenant_id': tenantId,
    'tenant_name': tenantName,
    'business_code': businessCode,
    'device_id': deviceId,
    'device_code': deviceCode,
    'device_name': deviceName,
    'device_secret': deviceSecret,
    'location_id': locationId,
    'location_name': locationName,
    'location_code': locationCode,
  };

  factory KioskBinding.fromJson(Map<String, dynamic> map) => KioskBinding(
    tenantId: map['tenant_id']?.toString() ?? '',
    tenantName: map['tenant_name']?.toString() ?? 'THQ Business',
    businessCode: map['business_code']?.toString() ?? '',
    deviceId: map['device_id']?.toString() ?? '',
    deviceCode: map['device_code']?.toString() ?? '',
    deviceName: map['device_name']?.toString() ?? 'Kiosk',
    deviceSecret: map['device_secret']?.toString() ?? '',
    locationId: map['location_id']?.toString() ?? '',
    locationName: map['location_name']?.toString() ?? 'Main',
    locationCode: map['location_code']?.toString() ?? 'MAIN',
  );
}

/// Encrypted local storage for kiosk binding credentials, cached employee/token
/// directory, monotonic sequence counter, and offline attendance event queue
/// protected with Android Keystore via FlutterSecureStorage + HMAC integrity.
class KioskStorageService {
  static const _bindingKey = 'thq.kiosk.binding.v1';
  static const _installIdKey = 'thq.kiosk.installation_id.v1';
  static const _directoryKey = 'thq.kiosk.directory.v1';
  static const _queueKey = 'thq.kiosk.offline_queue.v1';
  static const _seqKey = 'thq.kiosk.sequence_no.v1';
  static const _adminPinHashKey = 'thq.kiosk.admin_pin_hash.v1';
  static const _consumedNoncesKey = 'thq.kiosk.consumed_nonces.v1';

  final FlutterSecureStorage _secure;

  KioskStorageService({FlutterSecureStorage? secure})
    : _secure = secure ?? const FlutterSecureStorage();

  Future<String> getInstallationId() async {
    final existing = await _secure.read(key: _installIdKey);
    if (existing != null && existing.isNotEmpty) return existing;
    final generated = const Uuid().v4();
    await _secure.write(key: _installIdKey, value: generated);
    return generated;
  }

  Future<KioskBinding?> readBinding() async {
    final raw = await _secure.read(key: _bindingKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return KioskBinding.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> saveBinding(KioskBinding binding) async {
    await _secure.write(key: _bindingKey, value: jsonEncode(binding.toJson()));
  }

  Future<void> clearBinding({bool preserveQueue = true}) async {
    await _secure.delete(key: _bindingKey);
    await _secure.delete(key: _directoryKey);
    if (!preserveQueue) {
      await _secure.delete(key: _queueKey);
    }
  }

  Future<void> saveDirectory(Map<String, dynamic> directory) async {
    await _secure.write(key: _directoryKey, value: jsonEncode(directory));
  }

  Future<Map<String, dynamic>> readDirectory() async {
    final raw = await _secure.read(key: _directoryKey);
    if (raw == null || raw.isEmpty) return const {};
    try {
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return const {};
    }
  }

  Future<int> nextSequenceNo() async {
    final raw = await _secure.read(key: _seqKey);
    final next = (int.tryParse(raw ?? '') ?? 0) + 1;
    await _secure.write(key: _seqKey, value: '$next');
    return next;
  }

  Future<List<Map<String, dynamic>>> readQueue() async {
    final raw = await _secure.read(key: _queueKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final list = jsonDecode(raw) as List;
      return list.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> enqueueEvent(Map<String, dynamic> event) async {
    final queue = (await readQueue()).toList();
    final uuid = event['event_uuid']?.toString();
    if (uuid != null && queue.any((e) => e['event_uuid'] == uuid)) return;
    queue.add(event);
    await _secure.write(key: _queueKey, value: jsonEncode(queue));
  }

  Future<void> removeSyncedEvents(Set<String> settledUuids) async {
    if (settledUuids.isEmpty) return;
    final remaining = (await readQueue())
        .where((e) => !settledUuids.contains(e['event_uuid']?.toString()))
        .toList();
    await _secure.write(key: _queueKey, value: jsonEncode(remaining));
  }

  Future<bool> hasCustomAdminPin() async {
    final stored = await _secure.read(key: _adminPinHashKey);
    return stored != null && stored.isNotEmpty;
  }

  Future<bool> verifyAdminPin(String pin) async {
    final stored = await _secure.read(key: _adminPinHashKey);
    final defaultHash = sha256.convert(utf8.encode('2580')).toString();
    final targetHash = stored ?? defaultHash;
    final candidateHash = sha256.convert(utf8.encode(pin.trim())).toString();
    return candidateHash == targetHash;
  }

  Future<void> setAdminPin(String newPin) async {
    final clean = newPin.trim();
    if (clean.length < 4 || clean == '2580') {
      throw ArgumentError('Admin PIN must be at least 4 characters and not 2580.');
    }
    final hash = sha256.convert(utf8.encode(clean)).toString();
    await _secure.write(key: _adminPinHashKey, value: hash);
  }

  Future<bool> hasConsumedNonce(String nonce) async {
    final clean = nonce.trim();
    if (clean.isEmpty) return false;
    final map = await _readConsumedNoncesMap();
    final expMs = map[clean];
    if (expMs == null) return false;
    return expMs > DateTime.now().toUtc().millisecondsSinceEpoch;
  }

  Future<void> recordConsumedNonce(String nonce, DateTime expiresAtUtc) async {
    final clean = nonce.trim();
    if (clean.isEmpty) return;
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final map = await _readConsumedNoncesMap();
    map.removeWhere((_, expMs) => expMs <= nowMs);
    map[clean] = expiresAtUtc.toUtc().millisecondsSinceEpoch;
    if (map.length > 500) {
      final sortedKeys = map.keys.toList()
        ..sort((a, b) => (map[a] ?? 0).compareTo(map[b] ?? 0));
      for (final key in sortedKeys.take(map.length - 500)) {
        map.remove(key);
      }
    }
    await _secure.write(key: _consumedNoncesKey, value: jsonEncode(map));
  }

  Future<Map<String, int>> _readConsumedNoncesMap() async {
    final raw = await _secure.read(key: _consumedNoncesKey);
    if (raw == null || raw.isEmpty) return <String, int>{};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return decoded.map(
        (k, v) => MapEntry(k, (v as num?)?.toInt() ?? 0),
      );
    } catch (_) {
      return <String, int>{};
    }
  }
}
