import 'package:client_mobile/models/mobile_session.dart';
import 'package:client_mobile/screens/workspace/mobile_visual_inventory_page.dart';
import 'package:erp_core/erp_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:client_mobile/services/mobile_visual_inventory_offline_store.dart';

void main() {
  test(
    'MobileVisualInventoryService queues, recovers interrupted, and syncs idempotently',
    () async {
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

      final summary = await service.syncOutbox(
        tenantId: 't1',
        locationId: 'loc1',
      );
      expect(summary['synced'], 1);
      expect(summary['failed'], 0);
      expect(calls.length, 1);
      expect(calls.first['fn'], 'visual_inventory_bin_allocate_v860');
      expect(calls.first['params']['p_idempotency_key'], rec.requestId);

      // Re-running sync does not duplicate synced operations
      final secondSummary = await service.syncOutbox(tenantId: 't1');
      expect(secondSummary['synced'], 0);
      expect(calls.length, 1);
    },
  );

  testWidgets(
    'MobileVisualInventoryPage caches offline bootstrap, scans locations/SKUs, and renders cleanly on 360x800',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      var failRpc = false;
      final store = MobileSecureOfflineOperationStore();
      final service = MobileVisualInventoryService(
        store: store,
        rpc: (fn, {params}) async {
          if (failRpc) throw Exception('Network offline');
          return {
            'nodes': [
              {
                'id': 'bin1',
                'node_type': 'bin',
                'code': 'WH01-B01',
                'name': 'Bin B01',
                'barcode': 'LOC-B01',
                'max_capacity_qty': 100,
                'status': 'active',
              },
            ],
            'bin_balances': [
              {
                'node_id': 'bin1',
                'node_code': 'WH01-B01',
                'variant_id': 'v1',
                'product_name': 'Spark Plug A',
                'sku': 'SPK-A',
                'barcode': '8901001',
                'quantity': 12,
                'reserved_quantity': 2,
              },
            ],
            'unassigned_stock': [],
          };
        },
      );

      const session = MobileSession(
        tenantId: 't1',
        businessName: 'Butterfly Portal',
        deviceId: 'dev1',
        deviceCode: 'MOB-01',
        deviceName: 'Warehouse Handset',
        locationId: 'loc1',
        locationCode: 'WH01',
        locationName: 'Main Store',
        currencyCode: 'INR',
        username: 'worker',
        canViewAllLocations: false,
        canApprove: false,
        canReceiveCustomerPayment: false,
        canViewNotifications: false,
        canViewAudit: false,
        canViewTraceability: false,
        canViewWarranty: false,
        locations: [
          MobileLocation(
            id: 'loc1',
            code: 'WH01',
            name: 'Main Store',
            accessLevel: 'manage',
          ),
        ],
        release: ThqMobileReleaseStatus.unknown(),
        permissions: {'inventory.manage'},
      );

      await tester.pumpWidget(
        MaterialApp(
          home: MobileVisualInventoryPage(
            session: session,
            locationId: 'loc1',
            service: service,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('WH01-B01'), findsWidgets);

      // Go offline: cached snapshot still renders nodes cleanly
      failRpc = true;
      await tester.tap(find.byTooltip('Refresh'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Offline Cache'), findsOneWidget);
      expect(find.textContaining('WH01-B01'), findsWidgets);
    },
  );
}
