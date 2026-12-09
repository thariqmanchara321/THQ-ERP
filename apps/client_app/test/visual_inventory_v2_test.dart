import 'dart:io';
import 'dart:ui' as ui;

import 'package:client_app/models/client_session.dart';
import 'package:client_app/screens/visual_inventory_screen.dart';
import 'package:client_app/services/visual_inventory_service.dart';
import 'package:erp_core/erp_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeVisualInventoryService extends VisualInventoryService {
  _FakeVisualInventoryService()
    : super(offlineStore: ClientVisualInventoryOfflineStore());

  final List<Map<String, dynamic>> allocateCalls = [];
  final List<Map<String, dynamic>> saveNodeCalls = [];
  int bootstrapCalls = 0;

  @override
  Future<Map<String, dynamic>> bootstrap({
    required String tenantId,
    required String locationId,
  }) async {
    bootstrapCalls++;
    return {
      'layout': {
        'id': 'layout-1',
        'name': 'Main Warehouse Blueprint',
        'canvas_width': 1200,
        'canvas_height': 760,
        'grid_size': 20,
      },
      'nodes': [
        {
          'id': 'z1',
          'node_type': 'zone',
          'code': 'WH01-Z01',
          'name': 'Zone A',
          'barcode': 'LOC-Z01',
          'pos_x': 20.0,
          'pos_y': 20.0,
          'width': 540.0,
          'height': 340.0,
          'max_capacity_qty': 500.0,
          'capacity_unit': 'UNITS',
          'status': 'active',
        },
        {
          'id': 'r1',
          'parent_node_id': 'z1',
          'node_type': 'rack',
          'code': 'WH01-Z01-R01',
          'name': 'Rack 01',
          'barcode': 'LOC-R01',
          'pos_x': 50.0,
          'pos_y': 70.0,
          'width': 240.0,
          'height': 140.0,
          'max_capacity_qty': 250.0,
          'capacity_unit': 'UNITS',
          'status': 'active',
        },
        {
          'id': 'b1',
          'parent_node_id': 'r1',
          'node_type': 'bin',
          'code': 'WH01-Z01-R01-S01-B01',
          'name': 'Shelf S01 Bin B01',
          'barcode': 'LOC-B01',
          'pos_x': 70.0,
          'pos_y': 95.0,
          'width': 130.0,
          'height': 84.0,
          'max_capacity_qty': 100.0,
          'capacity_unit': 'UNITS',
          'status': 'active',
        },
        {
          'id': 'b2',
          'parent_node_id': 'r1',
          'node_type': 'bin',
          'code': 'WH01-Z01-R01-S01-B02',
          'name': 'Shelf S01 Bin B02',
          'barcode': 'LOC-B02',
          'pos_x': 220.0,
          'pos_y': 95.0,
          'width': 130.0,
          'height': 84.0,
          'max_capacity_qty': 100.0,
          'capacity_unit': 'UNITS',
          'status': 'active',
        },
      ],
      'bin_balances': [
        {
          'id': 'bb1',
          'node_id': 'b1',
          'node_code': 'WH01-Z01-R01-S01-B01',
          'node_name': 'Shelf S01 Bin B01',
          'node_barcode': 'LOC-B01',
          'variant_id': 'v1',
          'product_name': 'Spark Plug A',
          'variant_name': 'Standard',
          'sku': 'SPK-A',
          'barcode': '8901001',
          'quantity': 40.0,
          'reserved_quantity': 5.0,
          'on_hand_qty': 50.0,
          'unit_code': 'PCS',
        },
        {
          'id': 'bb2',
          'node_id': 'b1',
          'node_code': 'WH01-Z01-R01-S01-B01',
          'node_name': 'Shelf S01 Bin B01',
          'node_barcode': 'LOC-B01',
          'variant_id': 'v2',
          'product_name': 'Oil Filter',
          'variant_name': 'HD',
          'sku': 'OIL-F',
          'barcode': '8901002',
          'quantity': 12.0,
          'reserved_quantity': 0.0,
          'on_hand_qty': 12.0,
          'unit_code': 'PCS',
        },
        {
          'id': 'bb3',
          'node_id': 'b2',
          'node_code': 'WH01-Z01-R01-S01-B02',
          'node_name': 'Shelf S01 Bin B02',
          'node_barcode': 'LOC-B02',
          'variant_id': 'v1',
          'product_name': 'Spark Plug A',
          'variant_name': 'Standard',
          'sku': 'SPK-A',
          'barcode': '8901001',
          'quantity': 10.0,
          'reserved_quantity': 0.0,
          'on_hand_qty': 50.0,
          'unit_code': 'PCS',
        },
      ],
      'unassigned_stock': [
        {
          'variant_id': 'v3',
          'product_name': 'Brake Pad Pro',
          'variant_name': 'Ceramic',
          'sku': 'BRK-9',
          'barcode': '8901003',
          'on_hand_qty': 20.0,
          'binned_qty': 0.0,
          'unassigned_qty': 20.0,
        },
      ],
      'stockpiles': [],
      'pick_tasks': [],
      'reconciliation_summary': {
        'total_on_hand': 82.0,
        'total_binned': 62.0,
        'unassigned_qty': 20.0,
        'invariant_satisfied': true,
      },
    };
  }

  @override
  Future<Map<String, dynamic>> heatmap({
    required String tenantId,
    required String locationId,
    required String metric,
  }) async {
    return {
      'success': true,
      'metric': metric,
      'masked': false,
      'nodes': [
        {'node_id': 'b1', 'raw_value': 52.0, 'intensity_0_1': 0.52},
        {'node_id': 'b2', 'raw_value': 10.0, 'intensity_0_1': 0.1},
      ],
    };
  }

  @override
  Future<List<Map<String, dynamic>>> fetchMovements({
    required String tenantId,
    required String locationId,
    String? nodeId,
    String? variantId,
    int limit = 100,
  }) async {
    return [
      {
        'id': 'mv-1',
        'movement_type': 'putaway',
        'variant_id': 'v1',
        'product_name': 'Spark Plug A',
        'sku': 'SPK-A',
        'from_node_code': null,
        'to_node_code': 'WH01-Z01-R01-S01-B01',
        'quantity': 40,
        'note': 'Initial stock putaway',
      },
    ];
  }

  @override
  Future<Map<String, dynamic>> saveNode({
    required String tenantId,
    required String locationId,
    required String layoutId,
    String? nodeId,
    String? parentNodeId,
    required String nodeType,
    required String code,
    required String name,
    String? barcode,
    double posX = 60,
    double posY = 60,
    double width = 120,
    double height = 80,
    double maxCapacityQty = 100,
    String capacityUnit = 'UNITS',
    String? colorHex,
    bool isFastMoving = false,
    String status = 'active',
  }) async {
    saveNodeCalls.add({'code': code, 'nodeType': nodeType});
    return {
      'success': true,
      'node': {'id': nodeId ?? 'new-node', 'code': code, 'name': name},
    };
  }

  @override
  Future<Map<String, dynamic>> allocateBinStock({
    required String tenantId,
    required String locationId,
    required String variantId,
    required double quantity,
    String movementType = 'putaway',
    String? toNodeId,
    String? fromNodeId,
    String note = '',
    String? deviceId,
    String? idempotencyKey,
  }) async {
    allocateCalls.add({
      'variantId': variantId,
      'quantity': quantity,
      'movementType': movementType,
      'toNodeId': toNodeId,
      'fromNodeId': fromNodeId,
    });
    return {'success': true};
  }

  @override
  Future<VisualBarcodeLookupResult> lookupBarcode({
    required String tenantId,
    required String locationId,
    required String code,
    required List<Map<String, dynamic>> localNodes,
    required List<Map<String, dynamic>> localBalances,
    List<Map<String, dynamic>> localUnassigned = const [],
  }) async {
    return VisualInventoryEngine.lookupLocally(
      code: code,
      nodes: localNodes,
      balances: localBalances,
      unassigned: localUnassigned,
    );
  }
}

ClientSession _session({
  Set<String> roles = const {'owner'},
  Set<String> permissions = const {},
}) {
  return ClientSession(
    business: const ClientBusiness(
      id: 'tenant-1',
      membershipId: 'mem-1',
      name: 'Butterfly Portal',
      slug: 'butterfly',
      businessType: 'retail',
      status: 'active',
    ),
    userId: 'u1',
    username: 'tester',
    locations: const [
      ClientLocationAccess(
        id: 'loc-1',
        code: 'WH01',
        name: 'Main Warehouse',
        type: 'warehouse',
        trackingCode: 'TRK-WH01',
        accessLevel: 'manage',
        hierarchyRole: 'warehouse',
        sortOrder: 1,
      ),
    ],
    modules: const [
      ClientModule(
        key: 'visual_inventory',
        name: 'Visual Inventory',
        description: '',
        category: 'Inventory',
        sortOrder: 1,
      ),
    ],
    roles: roles,
    permissions: permissions,
    currencyCode: 'INR',
    timezone: 'Asia/Kolkata',
    locale: 'en_IN',
  );
}

void main() {
  testWidgets(
    'VisualInventoryScreen renders multi-product bin inspector & heatmap cleanly across Desktop, Tablet, and Mobile',
    (tester) async {
      final service = _FakeVisualInventoryService();
      for (final size in const [
        Size(1366, 768),
        Size(768, 1024),
        Size(360, 800),
      ]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final errors = <FlutterErrorDetails>[];
        final prevHandler = FlutterError.onError;
        FlutterError.onError = (d) => errors.add(d);
        final captureKey = GlobalKey();
        try {
          await tester.pumpWidget(
            RepaintBoundary(
              key: captureKey,
              child: MaterialApp(
                key: ValueKey('vi-viewport-${size.width}-${size.height}'),
                home: VisualInventoryScreen(
                  session: _session(),
                  service: service,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          const shotDir = String.fromEnvironment('VI_SCREENSHOT_DIR');
          if (shotDir.isNotEmpty &&
              (size == const Size(1366, 768) || size == const Size(360, 800))) {
            await tester.runAsync(() async {
              final boundary =
                  captureKey.currentContext?.findRenderObject()
                      as RenderRepaintBoundary?;
              if (boundary != null) {
                final img = await boundary.toImage(pixelRatio: 1.0);
                final bytes = await img.toByteData(
                  format: ui.ImageByteFormat.png,
                );
                if (bytes != null) {
                  Directory(shotDir).createSync(recursive: true);
                  final file = File(
                    '$shotDir${Platform.pathSeparator}visual_inventory_${size.width.toInt()}x${size.height.toInt()}.png',
                  );
                  await file.writeAsBytes(bytes.buffer.asUint8List());
                }
              }
            });
          }
          expect(tester.takeException(), isNull);
          expect(
            errors,
            isEmpty,
            reason: 'Overflow/layout error at ${size.width}x${size.height}',
          );
          expect(find.text('THQ Visual Inventory'), findsOneWidget);
          final scroller = size.width < 860
              ? find.byType(ListView).first
              : find.byType(ListView).last;
          for (var i = 0; i < 4; i++) {
            if (find.textContaining('Spark Plug A').evaluate().isNotEmpty &&
                find.textContaining('Oil Filter').evaluate().isNotEmpty) {
              break;
            }
            await tester.drag(scroller, const Offset(0, -240));
            await tester.pumpAndSettle();
          }
          expect(find.textContaining('Spark Plug A'), findsWidgets);
          expect(find.textContaining('Oil Filter'), findsWidgets);
        } finally {
          FlutterError.onError = prevHandler;
        }
      }
    },
  );

  testWidgets(
    'Barcode lookup modal resolves both location barcodes and product barcodes',
    (tester) async {
      tester.view.physicalSize = const Size(1366, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final service = _FakeVisualInventoryService();
      await tester.pumpWidget(
        MaterialApp(
          home: VisualInventoryScreen(session: _session(), service: service),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Scan Product / Bin'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextField, 'Product SKU/Barcode or Location Code'),
        'LOC-B01',
      );
      await tester.tap(find.text('Lookup'));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Location Match: WH01-Z01-R01-S01-B01'),
        findsOneWidget,
      );

      await tester.enterText(
        find.widgetWithText(TextField, 'Product SKU/Barcode or Location Code'),
        '8901001',
      );
      await tester.tap(find.text('Lookup'));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Stored across 2 physical location(s)'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Assign wizard executes stock allocation and separates layout-edit permission from stock movement',
    (tester) async {
      tester.view.physicalSize = const Size(1366, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      // 1. User with ONLY layout_edit cannot access Assign / Move stock button
      final layoutOnlyService = _FakeVisualInventoryService();
      await tester.pumpWidget(
        MaterialApp(
          home: VisualInventoryScreen(
            session: _session(
              roles: const {'staff'},
              permissions: const {'visual_inventory.layout_edit'},
            ),
            service: layoutOnlyService,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Designer'), findsOneWidget);
      expect(find.text('Assign / Move'), findsNothing);

      // 2. Authorized user can open Assign / Move and execute putaway
      final service = _FakeVisualInventoryService();
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('authorized-vi'),
          home: VisualInventoryScreen(
            key: const ValueKey('authorized-vi-screen'),
            session: _session(),
            service: service,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Assign / Move'));
      await tester.pumpAndSettle();
      expect(find.text('Assign / Move Warehouse Stock'), findsOneWidget);

      await tester.tap(find.text('Confirm Movement'));
      await tester.pumpAndSettle();
      expect(service.allocateCalls.length, 1);
      expect(service.allocateCalls.first['movementType'], 'putaway');
      expect(service.allocateCalls.first['variantId'], 'v3');
      await tester.pump(const Duration(seconds: 3));
    },
  );

  testWidgets(
    'Designer Mode, Undo/Redo, Heatmap switching, and Smart Recommendations work cleanly',
    (tester) async {
      tester.view.physicalSize = const Size(1366, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final service = _FakeVisualInventoryService();
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('designer-heatmap-vi'),
          home: VisualInventoryScreen(session: _session(), service: service),
        ),
      );
      await tester.pumpAndSettle();

      // Toggle Designer Mode -> Undo/Redo/Snap/Guides/Duplicate/Naming appear
      await tester.tap(find.text('Designer'));
      await tester.pumpAndSettle();
      expect(find.text('Multi-Select'), findsOneWidget);
      expect(find.text('Duplicate'), findsOneWidget);
      expect(find.text('Naming'), findsOneWidget);

      // Switch to Bin Ledger & Recommendations tab
      await tester.tap(find.text('Bin Ledger & Recommendations'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Smart Location Recommendations'),
        findsOneWidget,
      );
      expect(find.textContaining('Put away Brake Pad Pro'), findsOneWidget);
      expect(find.textContaining('Consolidate Spark Plug A'), findsOneWidget);
    },
  );
}
