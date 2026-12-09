import 'dart:async';

/// Generalized offline operational outbox envelope for warehouse counts,
/// guided picking/putaway verification, bin moves, and yard field capture.
///
/// Mirrors [OfflineSyncCoordinator] guarantees: stable client `requestId`,
/// FIFO ordering, bounded retries, conflict/error tracking, and explicit synced status.
class ThqOfflineOperationRecord {
  final String requestId;
  final String tenantId;
  final String locationId;
  final String operationType;
  final Map<String, dynamic> payload;
  final String status; // pending | syncing | synced | conflict | error
  final int attempts;
  final String? lastError;
  final DateTime createdAt;
  final DateTime? syncedAt;

  const ThqOfflineOperationRecord({
    required this.requestId,
    required this.tenantId,
    required this.locationId,
    required this.operationType,
    required this.payload,
    this.status = 'pending',
    this.attempts = 0,
    this.lastError,
    required this.createdAt,
    this.syncedAt,
  });

  Map<String, dynamic> toJson() => {
        'request_id': requestId,
        'tenant_id': tenantId,
        'location_id': locationId,
        'operation_type': operationType,
        'payload': payload,
        'status': status,
        'attempts': attempts,
        'last_error': lastError,
        'created_at': createdAt.toIso8601String(),
        'synced_at': syncedAt?.toIso8601String(),
      };

  factory ThqOfflineOperationRecord.fromJson(Map<String, dynamic> json) {
    return ThqOfflineOperationRecord(
      requestId: json['request_id']?.toString() ?? '',
      tenantId: json['tenant_id']?.toString() ?? '',
      locationId: json['location_id']?.toString() ?? '',
      operationType: json['operation_type']?.toString() ?? '',
      payload: json['payload'] is Map
          ? Map<String, dynamic>.from(json['payload'] as Map)
          : const <String, dynamic>{},
      status: json['status']?.toString() ?? 'pending',
      attempts: (json['attempts'] as num?)?.toInt() ?? 0,
      lastError: json['last_error']?.toString(),
      createdAt: DateTime.tryParse(json['created_at']?.toString() ?? '') ??
          DateTime.now().toUtc(),
      syncedAt: DateTime.tryParse(json['synced_at']?.toString() ?? ''),
    );
  }
}

/// Abstract durable queue storage implemented cleanly by mobile SQLite / POS stores.
abstract class ThqOfflineOperationStore {
  Future<void> initialize();
  Future<void> enqueue(ThqOfflineOperationRecord record);
  Future<List<ThqOfflineOperationRecord>> fetchPending({
    required String tenantId,
    String? locationId,
    int limit = 100,
  });
  Future<List<ThqOfflineOperationRecord>> fetchAll({
    required String tenantId,
    int limit = 200,
  });
  Future<int> recoverInterrupted({required String tenantId});
  Future<void> markSyncing(String requestId);
  Future<void> markSynced(String requestId, DateTime syncedAt);
  Future<void> markFailed(String requestId, String error, {bool conflict = false});
}

/// Single-flight FIFO coordinator for offline field/warehouse operations.
class ThqOfflineOperationCoordinator {
  final ThqOfflineOperationStore store;
  final Future<void> Function(ThqOfflineOperationRecord record) uploader;
  bool _running = false;

  ThqOfflineOperationCoordinator({
    required this.store,
    required this.uploader,
  });

  Future<Map<String, dynamic>> syncPending({
    required String tenantId,
    String? locationId,
  }) async {
    if (_running) {
      return {'skipped': true, 'reason': 'sync_in_progress'};
    }
    _running = true;
    var synced = 0;
    var failed = 0;
    try {
      await store.initialize();
      await store.recoverInterrupted(tenantId: tenantId);
      final queue = await store.fetchPending(
        tenantId: tenantId,
        locationId: locationId,
      );
      for (final op in queue) {
        if (op.tenantId != tenantId) {
          await store.markFailed(op.requestId, 'TENANT_MISMATCH', conflict: true);
          failed++;
          continue;
        }
        await store.markSyncing(op.requestId);
        try {
          await uploader(op);
          await store.markSynced(op.requestId, DateTime.now().toUtc());
          synced++;
        } catch (e) {
          final msg = e.toString();
          final lower = msg.toLowerCase();
          final isConflict =
              lower.contains('conflict') ||
              lower.contains('409') ||
              lower.contains('insufficient') ||
              lower.contains('exceeds location on-hand') ||
              lower.contains('locked for movements') ||
              lower.contains('cannot receive stock') ||
              lower.contains('22023');
          await store.markFailed(op.requestId, msg, conflict: isConflict);
          failed++;
          if (!isConflict) break; // Halt FIFO queue on transient network failure
        }
      }
      return {'skipped': false, 'synced': synced, 'failed': failed};
    } finally {
      _running = false;
    }
  }
}
