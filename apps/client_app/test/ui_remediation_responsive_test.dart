import 'package:client_app/features/audit_intelligence/audit_intelligence_screen.dart';
import 'package:client_app/features/audit_intelligence/audit_intelligence_service.dart';
import 'package:client_app/features/audit_intelligence/integrity_reconciliation_view.dart';
import 'package:client_app/features/audit_intelligence/models/audit_integrity_models.dart';
import 'package:client_app/models/client_session.dart';
import 'package:client_app/screens/returns_register_screen.dart';
import 'package:client_app/screens/transport_logistics_hub_screen.dart';
import 'package:client_app/services/operations_intelligence_service.dart';
import 'package:client_app/services/transport_trip_hub_service.dart';
import 'package:client_app/widgets/intelligence/thq_business_dna_explorer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _targetViewports = <Size>[
  Size(1920, 1080),
  Size(1440, 900),
  Size(1366, 768),
  Size(1024, 768),
  Size(1024, 600), // short-height desktop check
  Size(834, 1194),
  Size(768, 1024),
  Size(430, 932),
  Size(390, 844),
  Size(360, 800),
];

ClientSession _testSession() => const ClientSession(
  business: ClientBusiness(
    id: 'a659b6de-885d-44ed-9fa7-93eefa7d47d2',
    membershipId: 'mem-1',
    name: 'Butterfly Portal',
    slug: 'butterfly',
    businessType: 'retail',
    status: 'active',
  ),
  userId: 'user-1',
  username: 'owner',
  modules: [
    ClientModule(
      key: 'logistics_operations',
      name: 'Logistics Operations',
      description: '',
      category: 'Operations',
      sortOrder: 1,
    ),
    ClientModule(
      key: 'transport_service',
      name: 'Transport Service',
      description: '',
      category: 'Operations',
      sortOrder: 2,
    ),
    ClientModule(
      key: 'returns',
      name: 'Returns Register',
      description: '',
      category: 'Operations',
      sortOrder: 3,
    ),
    ClientModule(
      key: 'operations_intelligence',
      name: 'Intelligence',
      description: '',
      category: 'Intelligence',
      sortOrder: 4,
    ),
  ],
  roles: {'owner'},
  permissions: {
    'audit_center.view',
    'audit_center.configure',
    'audit_history.view_sensitive',
  },
  currencyCode: 'INR',
  timezone: 'Asia/Kolkata',
  locale: 'en_IN',
  canViewAllLocations: true,
);

class _FakeTripHubService extends TransportTripHubService {
  @override
  Future<List<Map<String, dynamic>>> list({
    required String tenantId,
    String? locationId,
    String? kind,
    String? vehicleId,
    String? materialLoadId,
    String? query,
    int limit = 150,
  }) async {
    return [
      {
        'trip_kind': 'operational',
        'source_status': 'active',
        'trip_number': 'TRP-2026-001',
        'source_reference': 'OP-101',
        'vehicle_registration': 'KL-07-AB-1234',
        'from_label': 'Kochi Warehouse',
        'to_label': 'Ernakulam Hub',
        'trip_date': '2026-12-01',
      },
      {
        'trip_kind': 'stock_transfer',
        'source_status': 'dispatched',
        'trip_number': 'TRP-2026-002',
        'source_reference': 'STR-202',
        'vehicle_registration': 'KL-07-CD-5678',
        'from_label': 'Main Yard',
        'to_label': 'Branch Store',
        'trip_date': '2026-12-01',
      },
      {
        'trip_kind': 'customer_transport',
        'source_status': 'completed',
        'trip_number': 'TRP-2026-003',
        'source_reference': 'JOB-303',
        'vehicle_registration': 'KL-07-EF-9012',
        'from_label': 'Quarry',
        'to_label': 'Metro Site',
        'trip_date': '2026-12-01',
        'sale_id': 'sale-303',
      },
    ];
  }
}

class _FakeAuditService extends AuditIntelligenceService {
  @override
  Future<Map<String, dynamic>> workspace({
    required String tenantId,
    required String view,
    required DateTime from,
    required DateTime to,
    String? locationId,
    String? query,
    String? severity,
    String? status,
    String? sort,
    bool descending = true,
    int offset = 0,
    int limit = 50,
    String? sourceType,
  }) async {
    return {
      'rows': [
        {
          'id': 'f-1',
          'finding_id': 'f-1',
          'date': '2026-12-01T10:00:00Z',
          'reference': 'INV-1001',
          'title': 'Stock count adjustment outside threshold',
          'description': 'Manual stock adjustment exceeded 5% tolerance.',
          'severity': 'high_risk',
          'status': 'open',
          'priority': 'high',
          'financial_exposure': 2400.0,
          'risk_score': 82,
          'entity_type': 'sales',
          'entity_id': 's-1',
          'actor': 'Manager',
          'location': 'Main Branch',
          'device': 'PC-01',
          'rule': 'INV_ADJUST_THRESHOLD',
        },
      ],
      'total_rows': 1,
      'summary': {
        'high_risk': 1,
        'needs_review': 0,
        'open_attention': 1,
        'total_findings': 1,
      },
    };
  }

  @override
  Future<AuditIntegrityResult> integrityChecks({
    required String tenantId,
    required DateTime from,
    required DateTime to,
    String? locationId,
    String? category,
  }) async {
    return const AuditIntegrityResult(
      checks: [
        AuditIntegrityCheck(
          id: 'chk-1',
          category: 'accounting',
          reference: 'ACC_BALANCE',
          title: 'Trial balance debits equal credits',
          status: 'Passed',
          severity: 'low',
          count: 0,
          basis: 'Posted ledger journals',
          explanation: 'All posted journal entries balance cleanly.',
        ),
        AuditIntegrityCheck(
          id: 'chk-2',
          category: 'inventory',
          reference: 'INV_NEG',
          title: 'Negative SKU stock balances',
          status: 'Issue Detected',
          severity: 'high',
          count: 2,
          difference: -4,
          basis: 'Stock ledger vs bin balances',
          explanation: 'Two SKUs went negative before GRN confirmation.',
        ),
      ],
      totalRows: 2,
      basis: 'Authoritative operational ledger',
    );
  }
}

class _FakeDnaOiService extends OperationsIntelligenceService {
  @override
  Future<Map<String, dynamic>> dnaDetectiveList({
    required String tenantId,
    String? locationId,
    String status = 'open',
    int limit = 100,
  }) async {
    return {
      'issues': [
        {
          'id': 'issue-1',
          'title': 'Duplicate HSN Mapping Detected on Aggregate SKU',
          'severity': 'warning',
          'issue_code': 'DNA_HSN_DUP',
          'description': 'Two SKUs share conflicting GST tax slab metadata.',
        },
      ],
    };
  }

  @override
  Future<Map<String, dynamic>> dnaEntityProfile({
    required String tenantId,
    required String entityType,
    required String entityId,
    String? locationId,
  }) async {
    return {
      'title': 'Butterfly Portal Customer #1',
      'metrics': {'Revenue': '₹1,45,000', 'Receivable': '₹12,000'},
    };
  }

  @override
  Future<Map<String, dynamic>> dnaRelationshipGraph({
    required String tenantId,
    required String entityType,
    required String entityId,
    String? locationId,
    int depth = 2,
  }) async {
    return {
      'nodes': [
        {
          'entity_type': 'customer',
          'entity_id': 'c1',
          'label': 'Acme Builders Pvt Ltd',
        },
        {'entity_type': 'sale', 'entity_id': 's1', 'label': 'INV-2026-0042'},
      ],
      'edges': [
        {'from': 'c1', 'to': 's1'},
      ],
    };
  }

  @override
  Future<Map<String, dynamic>> dnaTransactionLineage({
    required String tenantId,
    required String entityType,
    required String entityId,
    String? locationId,
  }) async {
    return {
      'timeline': [
        {
          'relation_type': 'INVOICED',
          'entity_ref': 'INV-2026-0042',
          'doc_date': '2026-12-01',
          'amount': 24500,
        },
      ],
    };
  }
}

Future<void> _pumpWithOverflowCapture(
  WidgetTester tester,
  Size size,
  Widget child,
) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final errors = <FlutterErrorDetails>[];
  final prevOnError = FlutterError.onError;
  FlutterError.onError = (details) {
    errors.add(details);
  };
  try {
    await tester.pumpWidget(child);
    await tester.pumpAndSettle();
    expect(
      tester.takeException(),
      isNull,
      reason: 'Uncaught exception on $size',
    );
    expect(
      errors,
      isEmpty,
      reason:
          'FlutterError on $size: ${errors.map((e) => e.exceptionAsString()).join('\n')}',
    );
  } finally {
    FlutterError.onError = prevOnError;
  }
}

void main() {
  testWidgets(
    'ReturnsRegisterScreen dropdown and metrics render with zero overflow across all viewports',
    (tester) async {
      final session = _testSession();

      for (final size in _targetViewports) {
        await _pumpWithOverflowCapture(
          tester,
          size,
          MaterialApp(home: ReturnsRegisterScreen(session: session)),
        );
        expect(find.text('Returns Register'), findsOneWidget);
        expect(find.text('All Returns'), findsOneWidget);
        expect(find.text('Purchase Returns'), findsOneWidget);
      }

      // Open the Type dropdown and select "Purchase Returns" at tight desktop/mobile widths
      await tester.tap(find.text('All Returns'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Purchase Returns').last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'TransportLogisticsHubScreen keeps trips visible and dialog responsive across all 9 viewports',
    (tester) async {
      final session = _testSession();
      final service = _FakeTripHubService();

      for (final size in _targetViewports) {
        await _pumpWithOverflowCapture(
          tester,
          size,
          MaterialApp(
            home: TransportLogisticsHubScreen(
              session: session,
              service: service,
            ),
          ),
        );
        expect(find.text('TRP-2026-001'), findsOneWidget);
        expect(find.text('Visible trips'), findsOneWidget);
      }

      // Verify trip detail dialog fits within smallest phone viewport (360x800).
      await tester.tap(find.text('TRP-2026-001'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Open Full Workflow'), findsOneWidget);
    },
  );

  testWidgets(
    'Audit Center & IntegrityReconciliationView wrap category chips cleanly across all viewports',
    (tester) async {
      final session = _testSession();
      final auditService = _FakeAuditService();
      final from = DateTime(2026, 11, 1);
      final to = DateTime(2026, 12, 1);

      for (final size in _targetViewports) {
        await _pumpWithOverflowCapture(
          tester,
          size,
          MaterialApp(
            home: Scaffold(
              body: IntegrityReconciliationView(
                session: session,
                service: auditService,
                from: from,
                to: to,
                onPickPeriod: () {},
              ),
            ),
          ),
        );
        expect(find.byType(ChoiceChip), findsWidgets);

        await _pumpWithOverflowCapture(
          tester,
          size,
          MaterialApp(
            home: Scaffold(
              body: AuditIntelligenceScreen(
                session: session,
                service: auditService,
              ),
            ),
          ),
        );
      }
    },
  );

  testWidgets(
    'ThqBusinessDnaExplorer renders entity DNA & Data Detective cleanly across all viewports',
    (tester) async {
      final session = _testSession();
      final dnaService = _FakeDnaOiService();

      for (final size in _targetViewports) {
        await _pumpWithOverflowCapture(
          tester,
          size,
          MaterialApp(
            home: Scaffold(
              body: ThqBusinessDnaExplorer(
                session: session,
                service: dnaService,
                initialEntityType: 'customer',
                initialEntityId: 'c1',
                initialEntityTitle: 'Acme Builders Pvt Ltd',
              ),
            ),
          ),
        );
        expect(find.textContaining('Acme Builders'), findsWidgets);
      }

      // Switch to Data Quality Detective view at 360x800
      await tester.tap(find.text('Data Quality Detective'));
      await tester.pumpAndSettle();
      expect(find.text('Create Task'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
