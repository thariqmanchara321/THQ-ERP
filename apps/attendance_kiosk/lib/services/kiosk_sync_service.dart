import 'dart:convert';

import 'package:erp_core/erp_core.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import '../config/kiosk_config.dart';
import 'kiosk_storage_service.dart';

class KioskRevokedException implements Exception {
  final String message;
  const KioskRevokedException(this.message);
  @override
  String toString() => message;
}

class KioskSyncService {
  final KioskStorageService storage;
  final http.Client _http;

  KioskSyncService({required this.storage, http.Client? client})
    : _http = client ?? http.Client();

  Map<String, String> get _baseHeaders => {
    'Content-Type': 'application/json',
    'apikey': KioskConfig.publishableKey,
  };

  Future<KioskBinding> activate({
    required String businessCode,
    required String activationCode,
    required List<AttendanceHardwareCapability> capabilities,
  }) async {
    final installId = await storage.getInstallationId();
    final resp = await _http
        .post(
          Uri.parse(KioskConfig.kioskActivateEndpoint),
          headers: _baseHeaders,
          body: jsonEncode({
            'business_code': businessCode.trim().toUpperCase(),
            'activation_code': activationCode.trim().toUpperCase(),
            'installation_id': installId,
            'platform': 'android',
            'app_version': '1.0.0+1',
            'capabilities': capabilities.map((c) => c.toJson()).toList(),
          }),
        )
        .timeout(const Duration(seconds: 15));

    final data = Map<String, dynamic>.from(jsonDecode(resp.body) as Map);
    if (resp.statusCode >= 400 || data['error'] != null) {
      throw Exception(data['error'] ?? 'Activation failed (${resp.statusCode})');
    }

    final binding = KioskBinding(
      tenantId: data['tenant_id']?.toString() ?? '',
      tenantName: data['tenant_name']?.toString() ?? 'Business',
      businessCode: data['business_code']?.toString() ?? businessCode.toUpperCase(),
      deviceId: data['device_id']?.toString() ?? '',
      deviceCode: data['device_code']?.toString() ?? '',
      deviceName: data['device_name']?.toString() ?? 'Attendance Kiosk',
      deviceSecret: data['device_secret']?.toString() ?? '',
      locationId: data['location_id']?.toString() ?? '',
      locationName: data['location_name']?.toString() ?? 'Main',
      locationCode: data['location_code']?.toString() ?? 'MAIN',
    );
    if (binding.deviceId.isEmpty || binding.deviceSecret.isEmpty) {
      throw Exception('Incomplete kiosk activation response.');
    }
    await storage.saveBinding(binding);
    return binding;
  }

  Future<Map<String, dynamic>> refreshDirectory(KioskBinding binding) async {
    final resp = await _http
        .post(
          Uri.parse(KioskConfig.kioskSyncEndpoint),
          headers: _baseHeaders,
          body: jsonEncode({
            'action': 'directory',
            'device_id': binding.deviceId,
            'device_secret': binding.deviceSecret,
          }),
        )
        .timeout(const Duration(seconds: 12));

    final data = Map<String, dynamic>.from(jsonDecode(resp.body) as Map);
    if (resp.statusCode == 403) {
      throw KioskRevokedException(
        data['error']?.toString() ?? 'Kiosk revoked or disabled.',
      );
    }
    if (resp.statusCode >= 400 || data['error'] != null) {
      throw Exception(data['error'] ?? 'Directory sync failed.');
    }

    await storage.saveDirectory(data);
    return data;
  }

  Future<({int inserted, int duplicate, int rejected})> flushQueue(
    KioskBinding binding,
  ) async {
    final queue = await storage.readQueue();
    if (queue.isEmpty) {
      return (inserted: 0, duplicate: 0, rejected: 0);
    }

    final resp = await _http
        .post(
          Uri.parse(KioskConfig.kioskSyncEndpoint),
          headers: _baseHeaders,
          body: jsonEncode({
            'action': 'sync_events',
            'device_id': binding.deviceId,
            'device_secret': binding.deviceSecret,
            'sync_batch_id': const Uuid().v4(),
            'device_now': DateTime.now().toUtc().toIso8601String(),
            'events': queue,
          }),
        )
        .timeout(const Duration(seconds: 15));

    final data = Map<String, dynamic>.from(jsonDecode(resp.body) as Map);
    if (resp.statusCode == 403) {
      throw KioskRevokedException(
        data['error']?.toString() ?? 'Kiosk revoked.',
      );
    }
    if (resp.statusCode >= 400 || data['error'] != null) {
      throw Exception(data['error'] ?? 'Sync failed');
    }

    final settled = <String>{};
    for (final r in (data['results'] as List? ?? const []).whereType<Map>()) {
      final status = r['status']?.toString();
      final uuid = r['event_uuid']?.toString();
      if (uuid != null &&
          (status == 'inserted' ||
              status == 'duplicate' ||
              status == 'rejected')) {
        settled.add(uuid);
      }
    }
    await storage.removeSyncedEvents(settled);

    return (
      inserted: (data['inserted'] as num?)?.toInt() ?? 0,
      duplicate: (data['duplicate'] as num?)?.toInt() ?? 0,
      rejected: (data['rejected'] as num?)?.toInt() ?? 0,
    );
  }
}
