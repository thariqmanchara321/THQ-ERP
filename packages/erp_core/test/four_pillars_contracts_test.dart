import 'package:erp_core/erp_core.dart';
import 'package:flutter_test/flutter_test.dart';

class _InMemoryOpStore implements ThqOfflineOperationStore {
  final List<ThqOfflineOperationRecord> _rows = [];

  @override
  Future<void> initialize() async {}

  @override
  Future<void> enqueue(ThqOfflineOperationRecord record) async {
    if (_rows.any((r) => r.requestId == record.requestId)) return;
    _rows.add(record);
  }

  @override
  Future<List<ThqOfflineOperationRecord>> fetchPending({
    required String tenantId,
    String? locationId,
    int limit = 100,
  }) async {
    return _rows
        .where((r) =>
            r.tenantId == tenantId &&
            (locationId == null || r.locationId == locationId) &&
            (r.status == 'pending' || r.status == 'error'))
        .take(limit)
        .toList();
  }

  @override
  Future<List<ThqOfflineOperationRecord>> fetchAll({
    required String tenantId,
    int limit = 200,
  }) async =>
      _rows.where((r) => r.tenantId == tenantId).take(limit).toList();

  @override
  Future<int> recoverInterrupted({required String tenantId}) async {
    var count = 0;
    for (var i = 0; i < _rows.length; i++) {
      final r = _rows[i];
      if (r.tenantId == tenantId && r.status == 'syncing') {
        _rows[i] = ThqOfflineOperationRecord(
          requestId: r.requestId,
          tenantId: r.tenantId,
          locationId: r.locationId,
          operationType: r.operationType,
          payload: r.payload,
          status: 'pending',
          attempts: r.attempts,
          createdAt: r.createdAt,
        );
        count++;
      }
    }
    return count;
  }

  @override
  Future<void> markSyncing(String requestId) async =>
      _updateStatus(requestId, 'syncing');

  @override
  Future<void> markSynced(String requestId, DateTime syncedAt) async =>
      _updateStatus(requestId, 'synced', syncedAt: syncedAt);

  @override
  Future<void> markFailed(String requestId, String error,
      {bool conflict = false}) async {
    _updateStatus(requestId, conflict ? 'conflict' : 'error', error: error);
  }

  void _updateStatus(String id, String status,
      {String? error, DateTime? syncedAt}) {
    final idx = _rows.indexWhere((r) => r.requestId == id);
    if (idx == -1) return;
    final old = _rows[idx];
    _rows[idx] = ThqOfflineOperationRecord(
      requestId: old.requestId,
      tenantId: old.tenantId,
      locationId: old.locationId,
      operationType: old.operationType,
      payload: old.payload,
      status: status,
      attempts: old.attempts + (status == 'syncing' ? 0 : 1),
      lastError: error,
      createdAt: old.createdAt,
      syncedAt: syncedAt ?? old.syncedAt,
    );
  }
}

void main() {
  group('ThqPermissionEvaluator', () {
    test('owner bypasses granular permission checks when module is enabled', () {
      const eval = ThqPermissionEvaluator(
        roles: {'owner'},
        enabledModules: {'attendance', 'inventory', 'accounting'},
        entitledModules: {'attendance', 'inventory', 'accounting'},
      );
      expect(eval.can('accounting.manage'), isTrue);
      expect(eval.canViewCost, isTrue);
      expect(eval.canViewFinance, isTrue);
      expect(
        eval.allowsNode(
          moduleKey: 'attendance',
          requiredRoles: const ['manager'],
          requiredPermissions: const ['attendance.manage'],
        ),
        isTrue,
      );
      expect(eval.allowsNode(moduleKey: 'loans'), isFalse);
    });

    test('non-owner respects exact and wildcard permissions cleanly', () {
      const eval = ThqPermissionEvaluator(
        roles: {'inventory_clerk'},
        permissions: {'inventory.view', 'warehouse.*'},
        enabledModules: {'inventory', 'accounting'},
      );
      expect(eval.can('inventory.view'), isTrue);
      expect(eval.can('warehouse.pick'), isTrue);
      expect(eval.canViewCost, isFalse);
      expect(eval.canViewFinance, isFalse);
      expect(eval.can('accounting.view'), isFalse);
    });
  });

  group('ThqBusinessContext & ThqOfflineOperationCoordinator', () {
    test('serializes shared context cleanly', () {
      final ctx = ThqBusinessContext(
        tenantId: 't1',
        locationId: 'loc1',
        entityType: 'customer',
        entityId: 'c1',
        periodFrom: DateTime.utc(2026, 12, 1),
      );
      final json = ctx.toPayloadJson();
      expect(json['tenant_id'], 't1');
      expect(json['location_id'], 'loc1');
      expect(json['entity_type'], 'customer');
      expect(json['from'], '2026-12-01');
    });

    test('FIFO offline coordinator recovers interrupted rows and isolates tenant mismatch', () async {
      final store = _InMemoryOpStore();
      await store.enqueue(ThqOfflineOperationRecord(
        requestId: 'op-1',
        tenantId: 't1',
        locationId: 'loc1',
        operationType: 'bin_pick',
        payload: const {'qty': 2},
        status: 'syncing',
        createdAt: DateTime.utc(2026, 12, 1, 10),
      ));
      await store.enqueue(ThqOfflineOperationRecord(
        requestId: 'op-2',
        tenantId: 't2',
        locationId: 'loc1',
        operationType: 'bin_pick',
        payload: const {'qty': 1},
        createdAt: DateTime.utc(2026, 12, 1, 11),
      ));

      final syncedIds = <String>[];
      final coord = ThqOfflineOperationCoordinator(
        store: store,
        uploader: (op) async => syncedIds.add(op.requestId),
      );
      final res = await coord.syncPending(tenantId: 't1');
      expect(res['synced'], 1);
      expect(syncedIds, ['op-1']);
      final allT2 = await store.fetchAll(tenantId: 't2');
      expect(allT2.single.status, 'pending');
    });
  });
}
