import 'package:flutter_test/flutter_test.dart';
import 'package:client_mobile/services/mobile_visual_inventory_offline_store.dart';

void main() {
  test('MobileVisualInventoryService queues, recovers interrupted, and syncs idempotently', () async {
    final store = MobileSecureOfflineOperationStore();
    final calls = <Map<String, dynamic>>[];

    final service = MobileVisualInventoryService(
      store: store,
      rpc: (fn, {params}) async {
        calls.add({'fn': fn, 'params': params});
        return {'success': true};
      },
    );

    final rec = await service.queueOfflineBinOperation(
      tenantId: 't1',
      locationId: 'loc1',
      operationType: 'putaway',
      payload: {
        'variant_id': 'var1',
        'to_node_id': 'bin1',
        'quantity': 4.0,
        'movement_type': 'putaway',
      },
    );

    expect(rec.status, 'pending');
    expect((await store.fetchPending(tenantId: 't1')).length, 1);

    // Simulate interrupted mid-flight sync
    await store.markSyncing(rec.requestId);
    final recovered = await store.recoverInterrupted(tenantId: 't1');
    expect(recovered, 1);

    final summary = await service.syncOutbox(tenantId: 't1', locationId: 'loc1');
    expect(summary['synced'], 1);
    expect(summary['failed'], 0);
    expect(calls.length, 1);
    expect(calls.first['fn'], 'visual_inventory_bin_allocate_v860');
    expect(calls.first['params']['p_idempotency_key'], rec.requestId);

    // Re-running sync does not duplicate synced operations
    final secondSummary = await service.syncOutbox(tenantId: 't1');
    expect(secondSummary['synced'], 0);
    expect(calls.length, 1);
  });
}
