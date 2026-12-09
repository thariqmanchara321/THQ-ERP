import 'package:erp_core/erp_core.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemOpStore implements ThqOfflineOperationStore {
  final Map<String, ThqOfflineOperationRecord> rows = {};

  @override
  Future<void> initialize() async {}

  @override
  Future<void> enqueue(ThqOfflineOperationRecord record) async {
    rows[record.requestId] = record;
  }

  @override
  Future<List<ThqOfflineOperationRecord>> fetchAll({
    required String tenantId,
    int limit = 200,
  }) async => rows.values.where((r) => r.tenantId == tenantId).toList();

  @override
  Future<List<ThqOfflineOperationRecord>> fetchPending({
    required String tenantId,
    String? locationId,
    int limit = 100,
  }) async => rows.values
      .where(
        (r) =>
            r.tenantId == tenantId &&
            (r.status == 'pending' || r.status == 'error'),
      )
      .toList();

  @override
  Future<void> markFailed(
    String requestId,
    String error, {
    bool conflict = false,
  }) async {
    final cur = rows[requestId]!;
    rows[requestId] = ThqOfflineOperationRecord(
      requestId: cur.requestId,
      tenantId: cur.tenantId,
      locationId: cur.locationId,
      operationType: cur.operationType,
      payload: cur.payload,
      status: conflict ? 'conflict' : 'error',
      attempts: cur.attempts,
      lastError: error,
      createdAt: cur.createdAt,
      syncedAt: cur.syncedAt,
    );
  }

  @override
  Future<void> markSynced(String requestId, DateTime syncedAt) async {}

  @override
  Future<void> markSyncing(String requestId) async {}

  @override
  Future<int> recoverInterrupted({required String tenantId}) async => 0;
}

void main() {
  test(
    'Canonical location code generation builds WH01-Z01-A01-R01-S02-B03 chains',
    () {
      const conv = WarehouseNamingConvention();
      final wh = conv.buildCanonicalCode(
        tier: WarehouseNodeTier.warehouse,
        sequenceNumber: 1,
      );
      final zone = conv.buildCanonicalCode(
        tier: WarehouseNodeTier.zone,
        sequenceNumber: 1,
        parentCode: wh,
      );
      final aisle = conv.buildCanonicalCode(
        tier: WarehouseNodeTier.aisle,
        sequenceNumber: 1,
        parentCode: zone,
      );
      final rack = conv.buildCanonicalCode(
        tier: WarehouseNodeTier.rack,
        sequenceNumber: 1,
        parentCode: aisle,
      );
      final shelf = conv.buildCanonicalCode(
        tier: WarehouseNodeTier.shelf,
        sequenceNumber: 2,
        parentCode: rack,
      );
      final bin = conv.buildCanonicalCode(
        tier: WarehouseNodeTier.bin,
        sequenceNumber: 3,
        parentCode: shelf,
      );
      expect(bin, 'WH01-Z01-A01-R01-S02-B03');
    },
  );

  test(
    'Collision detection & alignment snap guides detect overlaps within same tier',
    () {
      final nodes = [
        {
          'id': 'r1',
          'node_type': 'rack',
          'code': 'R01',
          'pos_x': 100.0,
          'pos_y': 100.0,
          'width': 120.0,
          'height': 80.0,
        },
        {
          'id': 'r2',
          'node_type': 'rack',
          'code': 'R02',
          'pos_x': 260.0,
          'pos_y': 100.0,
          'width': 120.0,
          'height': 80.0,
        },
      ];
      final hits = VisualInventoryEngine.findCollisions(
        nodeId: 'r2',
        x: 150,
        y: 120,
        width: 120,
        height: 80,
        tier: WarehouseNodeTier.rack,
        parentNodeId: null,
        allNodes: nodes,
      );
      expect(hits, ['r1']);

      final snap = VisualInventoryEngine.computeAlignmentGuides(
        movingNodeId: 'r2',
        x: 260,
        y: 103,
        width: 120,
        height: 80,
        allNodes: nodes,
      );
      expect(snap.snappedY, 100.0);
      expect(
        snap.guides.any((g) => !g.isVertical && g.offset == 100.0),
        isTrue,
      );
    },
  );

  test(
    'Multi-product occupancy & deterministic recommendations summarize real stock',
    () {
      final nodes = [
        {
          'id': 'rack1',
          'node_type': 'rack',
          'code': 'WH01-R01',
          'name': 'Rack 01',
          'max_capacity_qty': 200.0,
          'status': 'active',
        },
        {
          'id': 'bin1',
          'parent_node_id': 'rack1',
          'node_type': 'bin',
          'code': 'WH01-R01-B01',
          'name': 'Bin B01',
          'barcode': 'LOC-B01',
          'max_capacity_qty': 100.0,
          'status': 'active',
        },
        {
          'id': 'bin2',
          'parent_node_id': 'rack1',
          'node_type': 'bin',
          'code': 'WH01-R01-B02',
          'name': 'Bin B02',
          'barcode': 'LOC-B02',
          'max_capacity_qty': 100.0,
          'status': 'active',
        },
      ];
      final balances = [
        {
          'node_id': 'bin1',
          'node_code': 'WH01-R01-B01',
          'variant_id': 'v1',
          'product_name': 'Spark Plug A',
          'sku': 'SPK-A',
          'barcode': '8901001',
          'quantity': 40.0,
          'reserved_quantity': 5.0,
        },
        {
          'node_id': 'bin1',
          'node_code': 'WH01-R01-B01',
          'variant_id': 'v2',
          'product_name': 'Oil Filter',
          'sku': 'OIL-F',
          'barcode': '8901002',
          'quantity': 15.0,
          'reserved_quantity': 0.0,
        },
        {
          'node_id': 'bin2',
          'node_code': 'WH01-R01-B02',
          'variant_id': 'v1',
          'product_name': 'Spark Plug A',
          'sku': 'SPK-A',
          'barcode': '8901001',
          'quantity': 10.0,
          'reserved_quantity': 0.0,
        },
      ];

      final rackOcc = VisualInventoryEngine.summarizeNodeOccupancy(
        node: nodes.first,
        allNodes: nodes,
        binBalances: balances,
      );
      expect(rackOcc.distinctProducts, 2);
      expect(rackOcc.totalQuantity, 65.0);
      expect(rackOcc.reservedQuantity, 5.0);
      expect(rackOcc.availableQuantity, 60.0);

      final byLoc = VisualInventoryEngine.lookupLocally(
        code: 'LOC-B01',
        nodes: nodes,
        balances: balances,
      );
      expect(byLoc.matchType, 'location');
      expect(byLoc.nodeItems.length, 2);

      final bySku = VisualInventoryEngine.lookupLocally(
        code: '8901001',
        nodes: nodes,
        balances: balances,
      );
      expect(bySku.matchType, 'product');
      expect(bySku.productLocations.length, 2);

      final recs = VisualInventoryEngine.generateRecommendations(
        nodes: nodes,
        balances: balances,
        unassigned: [
          {
            'variant_id': 'v3',
            'product_name': 'Brake Pad',
            'sku': 'BRK-3',
            'unassigned_qty': 12.0,
          },
        ],
      );
      expect(recs.any((r) => r.category == 'putaway'), isTrue);
      expect(recs.any((r) => r.category == 'consolidate'), isTrue);
    },
  );

  test('LayoutUndoStack supports undo and redo cleanly', () {
    final stack = LayoutUndoStack<List<String>>();
    var current = ['A'];
    stack.recordBeforeMutation([...current]);
    current = ['A', 'B'];
    final undone = stack.undo(current);
    expect(undone, ['A']);
    expect(stack.canRedo, isTrue);
    final redone = stack.redo(undone!);
    expect(redone, ['A', 'B']);
  });

  test(
    'Offline coordinator classifies bin ceiling rejection as conflict',
    () async {
      final store = _MemOpStore();
      await store.enqueue(
        ThqOfflineOperationRecord(
          requestId: 'req-1',
          tenantId: 't1',
          locationId: 'l1',
          operationType: 'putaway',
          payload: {'variant_id': 'v1', 'quantity': 5},
          createdAt: DateTime.now().toUtc(),
        ),
      );
      final coord = ThqOfflineOperationCoordinator(
        store: store,
        uploader: (_) async {
          throw Exception(
            'Bin allocation (15) exceeds location on-hand stock (10).',
          );
        },
      );
      await coord.syncPending(tenantId: 't1', locationId: 'l1');
      expect(store.rows['req-1']?.status, 'conflict');
    },
  );
}
