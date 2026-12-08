import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:client_app/models/client_session.dart';
import 'package:client_app/services/global_search_service.dart';
import 'package:client_app/services/operations_intelligence_service.dart';
import 'package:client_app/widgets/intelligence/thq_brain_v2_panels.dart';
import 'package:client_app/widgets/thq_universal_command_modal.dart';

class _FakeOiService extends OperationsIntelligenceService {
  @override
  Future<Map<String, dynamic>> customerRadar({
    required String tenantId,
    String? locationId,
    int days = 90,
    int limit = 25,
  }) async {
    return {
      'customers': [
        {
          'customer_id': 'c1',
          'customer_name': 'Acme Constructions',
          'risk_band': 'watch',
          'overdue_amount': 12500,
          'order_count_90d': 4,
        },
      ],
    };
  }
}

ClientSession _testSession() => const ClientSession(
  business: ClientBusiness(
    id: 'a659b6de-885d-44ed-9fa7-93eefa7d47d2',
    membershipId: 'm1',
    name: 'Butterfly Portal',
    slug: 'butterfly',
    businessType: 'retail',
    status: 'active',
  ),
  userId: 'u1',
  username: 'thq_test_owner',
  modules: [
    ClientModule(
      key: 'operations_intelligence',
      name: 'Intelligence',
      description: '',
      category: 'Reports',
      sortOrder: 1,
    ),
    ClientModule(
      key: 'visual_inventory',
      name: 'Visual Inventory',
      description: '',
      category: 'Inventory',
      sortOrder: 2,
    ),
  ],
  roles: {'owner'},
  permissions: {},
  currencyCode: 'INR',
  timezone: 'Asia/Kolkata',
  locale: 'en_IN',
);

void main() {
  test('GlobalSearchResult & UniversalAskResponse parse backend payloads cleanly', () {
    final hit = GlobalSearchResult.fromMap({
      'entity_type': 'sale',
      'entity_id': 's1',
      'public_id': 'G2627-000000001',
      'title': 'G2627-000000001',
      'subtitle': 'Walk-in • ₹1200',
      'module_key': 'sales',
    });
    expect(hit.entityType, 'sale');
    expect(hit.publicId, 'G2627-000000001');

    final ask = UniversalAskResponse.fromMap({
      'intent': 'cash_position',
      'answer': 'Cash balance is ₹5000',
      'citations': [
        {
          'entity_type': 'account',
          'entity_id': 'a1',
          'entity_ref': '1000',
          'title': '1000 · Cash in Hand',
          'subtitle': 'Balance ₹5000',
          'module_key': 'accounting',
        },
      ],
      'follow_up_suggestions': ['Show overdue customer receivables'],
      'masked_fields': [],
    });
    expect(ask.intent, 'cash_position');
    expect(ask.citations.length, 1);
    expect(ask.followUps.first, 'Show overdue customer receivables');
  });

  testWidgets('ThqUniversalCommandModal switches between Search, Ask and Command modes', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ThqUniversalCommandModal(
            session: _testSession(),
            contextModule: 'operations_intelligence',
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Search'), findsOneWidget);
    expect(find.text('Ask'), findsOneWidget);
    expect(find.text('Command'), findsOneWidget);

    await tester.tap(find.text('Ask'));
    await tester.pump();
    expect(find.text('What is our cash balance?'), findsOneWidget);

    await tester.tap(find.text('Command'));
    await tester.pump();
    expect(find.text('open visual_inventory'), findsOneWidget);
  });

  testWidgets('ThqUniversalCommandModal & ThqBrainV2Panels render cleanly across all 6 target viewports', (tester) async {
    final fakeOi = _FakeOiService();
    for (final size in const [
      Size(390, 844),
      Size(768, 1024),
      Size(834, 1194),
      Size(1366, 768),
      Size(1440, 900),
      Size(1920, 1080),
    ]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: size.width,
                  maxHeight: size.height,
                ),
                child: ThqUniversalCommandModal(
                  session: _testSession(),
                  contextModule: 'operations_intelligence',
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Search'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ThqBrainV2Panels(
              session: _testSession(),
              service: fakeOi,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Acme Constructions'), findsOneWidget);
      if (size.width < 920) {
        expect(find.text('Intelligence Panel'), findsOneWidget);
      } else {
        expect(find.text('Customer Radar'), findsOneWidget);
      }
    }
  });
}
