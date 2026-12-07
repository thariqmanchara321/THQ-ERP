import 'dart:convert';

import 'package:erp_core/erp_core.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

/// Durable encrypted-storage implementation of [ThqOfflineOperationStore] for Client Mobile.
class MobileSecureOfflineOperationStore implements ThqOfflineOperationStore {
  static const _storageKey = 'thq.client_mobile.vi_offline_queue.v1';
  final FlutterSecureStorage? secureStorage;
  final Map<String, ThqOfflineOperationRecord> _memory = {};
  bool _initialized = false;

  MobileSecureOfflineOperationStore({this.secureStorage});

  Future<void> _persist() async {
    final storage = secureStorage;
    if (storage == null) return;
    final list = _memory.values.map((e) => e.toJson()).toList(growable: false);
    await storage.write(key: _storageKey, value: jsonEncode(list));
  }

  @override
  Future<void> initialize() async {
    if (_initialized) return;
    final storage = secureStorage;
    if (storage != null) {
      final raw = await storage.read(key: _storageKey);
      if (raw != null && raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final item in decoded.whereType<Map>()) {
            final rec = ThqOfflineOperationRecord.fromJson(
              Map<String, dynamic>.from(item),
            );
            if (rec.requestId.isNotEmpty) {
              _memory[rec.requestId] = rec;
            }
          }
        }
      }
    }
    _initialized = true;
  }

  @override
  Future<void> enqueue(ThqOfflineOperationRecord record) async {
    await initialize();
    _memory[record.requestId] = record;
    await _persist();
  }

  @override
  Future<List<ThqOfflineOperationRecord>> fetchPending({
    required String tenantId,
    String? locationId,
    int limit = 100,
  }) async {
    await initialize();
    final rows = _memory.values
        .where(
          (r) =>
              r.tenantId == tenantId &&
              (locationId == null || r.locationId == locationId) &&
              (r.status == 'pending' || r.status == 'error'),
        )
        .toList(growable: false)
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return rows.take(limit).toList(growable: false);
  }

  @override
  Future<List<ThqOfflineOperationRecord>> fetchAll({
    required String tenantId,
    int limit = 200,
  }) async {
    await initialize();
    final rows = _memory.values
        .where((r) => r.tenantId == tenantId)
        .toList(growable: false)
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return rows.take(limit).toList(growable: false);
  }

  @override
  Future<int> recoverInterrupted({required String tenantId}) async {
    await initialize();
    var count = 0;
    for (final entry in _memory.entries.toList()) {
      final r = entry.value;
      if (r.tenantId == tenantId && r.status == 'syncing') {
        _memory[entry.key] = ThqOfflineOperationRecord(
          requestId: r.requestId,
          tenantId: r.tenantId,
          locationId: r.locationId,
          operationType: r.operationType,
          payload: r.payload,
          status: 'pending',
          attempts: r.attempts,
          lastError: 'Recovered interrupted sync',
          createdAt: r.createdAt,
          syncedAt: r.syncedAt,
        );
        count++;
      }
    }
    if (count > 0) await _persist();
    return count;
  }

  @override
  Future<void> markSyncing(String requestId) async {
    await initialize();
    final r = _memory[requestId];
    if (r == null) return;
    _memory[requestId] = ThqOfflineOperationRecord(
      requestId: r.requestId,
      tenantId: r.tenantId,
      locationId: r.locationId,
      operationType: r.operationType,
      payload: r.payload,
      status: 'syncing',
      attempts: r.attempts + 1,
      lastError: r.lastError,
      createdAt: r.createdAt,
      syncedAt: r.syncedAt,
    );
    await _persist();
  }

  @override
  Future<void> markSynced(String requestId, DateTime syncedAt) async {
    await initialize();
    final r = _memory[requestId];
    if (r == null) return;
    _memory[requestId] = ThqOfflineOperationRecord(
      requestId: r.requestId,
      tenantId: r.tenantId,
      locationId: r.locationId,
      operationType: r.operationType,
      payload: r.payload,
      status: 'synced',
      attempts: r.attempts,
      lastError: null,
      createdAt: r.createdAt,
      syncedAt: syncedAt,
    );
    await _persist();
  }

  @override
  Future<void> markFailed(
    String requestId,
    String error, {
    bool conflict = false,
  }) async {
    await initialize();
    final r = _memory[requestId];
    if (r == null) return;
    _memory[requestId] = ThqOfflineOperationRecord(
      requestId: r.requestId,
      tenantId: r.tenantId,
      locationId: r.locationId,
      operationType: r.operationType,
      payload: r.payload,
      status: conflict ? 'conflict' : 'error',
      attempts: r.attempts,
      lastError: error,
      createdAt: r.createdAt,
      syncedAt: r.syncedAt,
    );
    await _persist();
  }
}

class MobileVisualInventoryService {
  static const _uuid = Uuid();
  final ThqOfflineOperationStore store;
  final Future<dynamic> Function(String fn, {Map<String, dynamic>? params}) _rpc;
  late final ThqOfflineOperationCoordinator coordinator;

  MobileVisualInventoryService({
    ThqOfflineOperationStore? store,
    Future<dynamic> Function(String fn, {Map<String, dynamic>? params})? rpc,
  }) : store =
           store ??
           MobileSecureOfflineOperationStore(
             secureStorage: const FlutterSecureStorage(),
           ),
       _rpc = rpc ?? ((fn, {params}) => Supabase.instance.client.rpc(fn, params: params)) {
    coordinator = ThqOfflineOperationCoordinator(
      store: this.store,
      uploader: _uploadOperation,
    );
  }

  Future<Map<String, dynamic>> loadWorkspace({
    required String tenantId,
    required String locationId,
  }) async {
    final res = await _rpc(
      'visual_inventory_bootstrap_v860',
      params: {'p_tenant_id': tenantId, 'p_location_id': locationId},
    );
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  Future<ThqOfflineOperationRecord> queueOfflineBinOperation({
    required String tenantId,
    required String locationId,
    required String operationType,
    required Map<String, dynamic> payload,
  }) async {
    final rec = ThqOfflineOperationRecord(
      requestId: _uuid.v4(),
      tenantId: tenantId,
      locationId: locationId,
      operationType: operationType,
      payload: payload,
      createdAt: DateTime.now().toUtc(),
    );
    await store.enqueue(rec);
    return rec;
  }

  Future<Map<String, dynamic>> syncOutbox({
    required String tenantId,
    String? locationId,
  }) => coordinator.syncPending(tenantId: tenantId, locationId: locationId);

  Future<void> _uploadOperation(ThqOfflineOperationRecord record) async {
    if (record.operationType == 'pick_confirm') {
      await _rpc(
        'visual_inventory_pick_line_confirm_v860',
        params: {
          'p_tenant_id': record.tenantId,
          'p_line_id': record.payload['line_id'],
          'p_qty': record.payload['qty'],
          'p_device_id': record.payload['device_id'] ?? 'client_mobile',
          'p_idempotency_key': record.requestId,
        },
      );
      return;
    }
    await _rpc(
      'visual_inventory_bin_allocate_v860',
      params: {
        'p_tenant_id': record.tenantId,
        'p_location_id': record.locationId,
        'p_variant_id': record.payload['variant_id'],
        'p_quantity': record.payload['quantity'],
        'p_movement_type': record.payload['movement_type'] ?? 'putaway',
        'p_to_node_id': record.payload['to_node_id'],
        'p_from_node_id': record.payload['from_node_id'],
        'p_note': record.payload['note'] ?? 'Synced from Client Mobile outbox',
        'p_device_id': record.payload['device_id'] ?? 'client_mobile',
        'p_idempotency_key': record.requestId,
      },
    );
  }
}
