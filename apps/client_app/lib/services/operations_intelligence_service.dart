import 'package:erp_core/erp_core.dart';

import 'thq_api_service.dart';

class OperationsIntelligenceService {
  final ThqApiService _api = ThqApiService();

  Future<Map<String, dynamic>> attention({
    required String tenantId,
    String? locationId,
    int days = 30,
    String? version,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'attention',
        payload: {
          'location_id': locationId,
          'days': days,
          'version': ?version,
        },
      ),
    );
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> operationsSummary({
    required String tenantId,
    String? locationId,
    int days = 30,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'operations-summary',
        payload: {'location_id': locationId, 'days': days},
      ),
    );
    return _normalizeSummary(
      data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{},
    );
  }

  Future<Map<String, dynamic>> salesIntelligence({
    required String tenantId,
    String? locationId,
    int days = 30,
    String query = '',
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'sales-intelligence',
        payload: {
          'location_id': locationId,
          'days': days,
          'query': query,
        },
      ),
    );
    return _normalizeSales(
      data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{},
    );
  }

  Future<Map<String, dynamic>> purchaseIntelligence({
    required String tenantId,
    String? locationId,
    int days = 30,
    String query = '',
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'purchase-intelligence',
        payload: {
          'location_id': locationId,
          'days': days,
          'query': query,
        },
      ),
    );
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> supplierIntelligence({
    required String tenantId,
    String? locationId,
    int days = 30,
    String query = '',
    int limit = 200,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'supplier-intelligence',
        payload: {
          'location_id': locationId,
          'days': days,
          'query': query,
          'limit': limit,
        },
      ),
    );
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> procurementIntelligence({
    required String tenantId,
    String? locationId,
    int days = 30,
    String query = '',
    int limit = 500,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'procurement-intelligence',
        payload: {
          'location_id': locationId,
          'days': days,
          'query': query,
          'limit': limit,
        },
      ),
    );
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> financialIntelligence({
    required String tenantId,
    String? locationId,
    int days = 30,
    String query = '',
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'financial-intelligence',
        payload: {
          'location_id': locationId,
          'days': days,
          'query': query,
        },
      ),
    );
    return _normalizeFinancial(
      data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{},
    );
  }

  Future<Map<String, dynamic>> expenseIntelligence({
    required String tenantId,
    String? locationId,
    int days = 30,
    String query = '',
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'expense-intelligence',
        payload: {
          'location_id': locationId,
          'days': days,
          'query': query,
        },
      ),
    );
    return _normalizeExpense(
      data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{},
    );
  }

  Future<List<Map<String, dynamic>>> inventory({
    required String tenantId,
    String? locationId,
    int days = 30,
    String query = '',
    bool useV830 = false,
  }) async => _rows(
    await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'inventory-intelligence',
        payload: {
          'location_id': locationId,
          'days': days,
          'query': query,
          if (useV830) 'version': 'v830',
        },
      ),
    ),
  );

  Future<List<Map<String, dynamic>>> rebalancing({
    required String tenantId,
    String? locationId,
    int days = 30,
    int limit = 100,
  }) async => _rows(
    await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'inventory-rebalancing',
        payload: {
          'location_id': locationId,
          'days': days,
          'limit': limit,
        },
      ),
    ),
  );

  Future<List<Map<String, dynamic>>> customerCredit({
    required String tenantId,
    String? locationId,
    String query = '',
  }) async => _rows(
    await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'customer-credit',
        payload: {'location_id': locationId, 'query': query},
      ),
    ),
  );

  Future<List<Map<String, dynamic>>> supplierPayables({
    required String tenantId,
    String? locationId,
    String query = '',
  }) async => _rows(
    await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'supplier-payables',
        payload: {'location_id': locationId, 'query': query},
      ),
    ),
  );

  Future<List<Map<String, dynamic>>> reorder({
    required String tenantId,
    String? locationId,
    int days = 30,
    String query = '',
  }) async => _rows(
    await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'reorder-suggestions',
        payload: {'location_id': locationId, 'days': days, 'query': query},
      ),
    ),
  );

  Future<List<Map<String, dynamic>>> purchaseOrders({
    required String tenantId,
    String? locationId,
    String? status,
    String query = '',
  }) async => _rows(
    await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'purchase-orders',
        action: 'list',
        payload: {'location_id': locationId, 'status': status, 'query': query},
      ),
    ),
  );

  Future<Map<String, dynamic>> purchaseOrderDetail({
    required String tenantId,
    required String purchaseOrderId,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'purchase-orders',
        action: 'detail',
        payload: {'purchase_order_id': purchaseOrderId},
      ),
    );
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> createPurchaseOrder({
    required String tenantId,
    required String locationId,
    required String supplierId,
    required List<Map<String, dynamic>> items,
    String notes = '',
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'purchase-orders',
        action: 'create',
        payload: {
          'location_id': locationId,
          'supplier_id': supplierId,
          'items': items,
          'notes': notes,
        },
      ),
    );
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  Future<void> setPurchaseOrderStatus({
    required String tenantId,
    required String purchaseOrderId,
    required String status,
    String reason = '',
  }) async {
    await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'purchase-orders',
        action: 'status',
        payload: {
          'purchase_order_id': purchaseOrderId,
          'status': status,
          'reason': reason,
        },
      ),
    );
  }

  Future<void> decidePurchaseOrder({
    required String tenantId,
    required String purchaseOrderId,
    required bool approve,
    String note = '',
  }) async {
    await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'purchase-orders',
        action: 'decide',
        payload: {
          'purchase_order_id': purchaseOrderId,
          'approve': approve,
          'note': note,
        },
      ),
    );
  }

  Future<Map<String, dynamic>> actionCentre({
    required String tenantId,
    String? locationId,
    String? engine,
    String? severity,
    String? status,
    String? category,
    String query = '',
    int limit = 100,
    int offset = 0,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'action-centre',
        payload: {
          'location_id': locationId,
          'engine': engine,
          'severity': severity,
          'status': status,
          'category': category,
          'query': query,
          'limit': limit,
          'offset': offset,
        },
      ),
    );
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> actionCentreScan({
    required String tenantId,
    String? locationId,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'action-centre-scan',
        payload: {
          'location_id': locationId,
        },
      ),
    );
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> transitionFinding({
    required String tenantId,
    required String findingId,
    required String toStatus,
    String reviewNotes = '',
    String? assignedTo,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'finding-transition',
        payload: {
          'finding_id': findingId,
          'to_status': toStatus,
          'review_notes': reviewNotes,
          'assigned_to': assignedTo,
        },
      ),
    );
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  Future<List<Map<String, dynamic>>> findingReviews({
    required String tenantId,
    required String findingId,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'finding-reviews',
        payload: {
          'finding_id': findingId,
        },
      ),
    );
    return _rows(data);
  }

  Future<Map<String, dynamic>> operationalEfficiency({
    required String tenantId,
    String? locationId,
    int days = 30,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'operational-efficiency',
        payload: {
          'location_id': locationId,
          'days': days,
        },
      ),
    );
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> operationalEfficiencyScan({
    required String tenantId,
    String? locationId,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'operational-efficiency-scan',
        payload: {
          'location_id': locationId,
        },
      ),
    );
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> workforceIntelligence({
    required String tenantId,
    String? locationId,
    int days = 30,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'workforce-intelligence',
        payload: {
          'location_id': locationId,
          'days': days,
        },
      ),
    );
    return _normalizeWorkforce(
      data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{},
    );
  }

  Future<Map<String, dynamic>> workforceIntelligenceScan({
    required String tenantId,
    String? locationId,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'workforce-intelligence-scan',
        payload: {
          'location_id': locationId,
        },
      ),
    );
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> predictiveIntelligence({
    required String tenantId,
    String? locationId,
    int horizonDays = 30,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'predictive-intelligence',
        payload: {
          'location_id': locationId,
          'horizon_days': horizonDays,
        },
      ),
    );
    return _normalizePredictive(
      data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{},
    );
  }

  Future<Map<String, dynamic>> predictiveIntelligenceScan({
    required String tenantId,
    String? locationId,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'predictive-intelligence-scan',
        payload: {
          'location_id': locationId,
        },
      ),
    );
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> simulateBusinessScenario({
    required String tenantId,
    required String category,
    required Map<String, dynamic> params,
    String? locationId,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'business-simulation',
        action: 'simulate',
        payload: {
          'category': category,
          'params': params,
          'location_id': locationId,
        },
      ),
    );
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> saveBusinessSimulation({
    required String tenantId,
    required String scenarioName,
    required String category,
    required Map<String, dynamic> params,
    required Map<String, dynamic> results,
    String? locationId,
    String? notes,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'business-simulation',
        action: 'save',
        payload: {
          'scenario_name': scenarioName,
          'category': category,
          'params': params,
          'results': results,
          'location_id': locationId,
          'notes': notes,
        },
      ),
    );
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  Future<List<Map<String, dynamic>>> listBusinessSimulations({
    required String tenantId,
    String? category,
    String? locationId,
    int limit = 50,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'business-simulation',
        action: 'list',
        payload: {
          'category': category,
          'location_id': locationId,
          'limit': limit,
        },
      ),
    );
    return _rows(data);
  }

  Future<Map<String, dynamic>> deleteBusinessSimulation({
    required String tenantId,
    required String simulationId,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'business-simulation',
        action: 'delete',
        payload: {
          'simulation_id': simulationId,
        },
      ),
    );
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  // --------------------------------------------------------------------------
  // Four Pillars Release 1 & 2: Business Brain v2 & Business DNA Methods
  // --------------------------------------------------------------------------

  Future<Map<String, dynamic>> effectiveContext({
    required String tenantId,
    String? locationId,
    String appScope = 'client',
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'effective-context',
        payload: {'location_id': locationId, 'app_scope': appScope},
      ),
    );
    return _map(data);
  }

  Future<Map<String, dynamic>> outboxHealth({required String tenantId}) async {
    final data = await _api.call(
      ThqApiRequest(tenantId: tenantId, resource: 'outbox-health'),
    );
    return _map(data);
  }

  Future<Map<String, dynamic>> processOutbox({
    required String tenantId,
    int limit = 100,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'outbox-health',
        action: 'process',
        payload: {'limit': limit},
      ),
    );
    return _map(data);
  }

  Future<Map<String, dynamic>> monitorRulesList({
    required String tenantId,
    String? locationId,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'business-brain-v2',
        action: 'monitor-list',
        payload: {'location_id': locationId},
      ),
    );
    return _map(data);
  }

  Future<Map<String, dynamic>> saveMonitorRule({
    required String tenantId,
    required String ruleCode,
    required String title,
    required String metricKey,
    required String comparator,
    required num thresholdValue,
    String severity = 'warning',
    String? locationId,
    String description = '',
    int cooldownHours = 12,
    bool isEnabled = true,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'business-brain-v2',
        action: 'monitor-save',
        payload: {
          'rule_code': ruleCode,
          'title': title,
          'metric_key': metricKey,
          'comparator': comparator,
          'threshold_value': thresholdValue,
          'severity': severity,
          'location_id': locationId,
          'description': description,
          'cooldown_hours': cooldownHours,
          'is_enabled': isEnabled,
        },
      ),
    );
    return _map(data);
  }

  Future<Map<String, dynamic>> runMonitorRules({
    required String tenantId,
    String? locationId,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'business-brain-v2',
        action: 'monitor-run',
        payload: {'location_id': locationId},
      ),
    );
    return _map(data);
  }

  Future<Map<String, dynamic>> listIntelligenceActions({
    required String tenantId,
    String? locationId,
    String? status,
    int limit = 100,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'business-brain-v2',
        action: 'actions-list',
        payload: {
          'location_id': locationId,
          'status': status,
          'limit': limit,
        },
      ),
    );
    return _map(data);
  }

  Future<Map<String, dynamic>> prepareIntelligenceAction({
    required String tenantId,
    required String actionType,
    String? locationId,
    String? insightId,
    Map<String, dynamic> payload = const {},
    String previewSummary = '',
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'business-brain-v2',
        action: 'action-prepare',
        payload: {
          'action_type': actionType,
          'location_id': locationId,
          'insight_id': insightId,
          'payload': payload,
          'preview_summary': previewSummary,
        },
      ),
    );
    return _map(data);
  }

  Future<Map<String, dynamic>> decideIntelligenceAction({
    required String tenantId,
    required String actionId,
    required String decision,
    String note = '',
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'business-brain-v2',
        action: 'action-decide',
        payload: {'action_id': actionId, 'decision': decision, 'note': note},
      ),
    );
    return _map(data);
  }

  Future<Map<String, dynamic>> executeIntelligenceAction({
    required String tenantId,
    required String actionId,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'business-brain-v2',
        action: 'action-execute',
        payload: {'action_id': actionId},
      ),
    );
    return _map(data);
  }

  Future<Map<String, dynamic>> customerRadar({
    required String tenantId,
    String? locationId,
    int days = 180,
    int limit = 50,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'business-brain-v2',
        action: 'customer-radar',
        payload: {'location_id': locationId, 'days': days, 'limit': limit},
      ),
    );
    return _map(data);
  }

  Future<Map<String, dynamic>> purchasePlanner({
    required String tenantId,
    String? locationId,
    int horizonDays = 21,
    int limit = 60,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'business-brain-v2',
        action: 'purchase-planner',
        payload: {
          'location_id': locationId,
          'horizon_days': horizonDays,
          'limit': limit,
        },
      ),
    );
    return _map(data);
  }

  Future<Map<String, dynamic>> supplierNegotiation({
    required String tenantId,
    String? locationId,
    String? supplierId,
    int days = 180,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'business-brain-v2',
        action: 'supplier-negotiation',
        payload: {
          'location_id': locationId,
          'supplier_id': supplierId,
          'days': days,
        },
      ),
    );
    return _map(data);
  }

  Future<Map<String, dynamic>> materialYardIntelligence({
    required String tenantId,
    String? locationId,
    int days = 30,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'business-brain-v2',
        action: 'material-yard',
        payload: {'location_id': locationId, 'days': days},
      ),
    );
    return _map(data);
  }

  Future<Map<String, dynamic>> opportunityFinder({
    required String tenantId,
    String? locationId,
    int days = 60,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'business-brain-v2',
        action: 'opportunity-finder',
        payload: {'location_id': locationId, 'days': days},
      ),
    );
    return _map(data);
  }

  Future<Map<String, dynamic>> dnaEntityProfile({
    required String tenantId,
    required String entityType,
    required String entityId,
    String? locationId,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'business-dna',
        action: 'profile',
        payload: {
          'entity_type': entityType,
          'entity_id': entityId,
          'location_id': locationId,
        },
      ),
    );
    return _map(data);
  }

  Future<Map<String, dynamic>> dnaRelationshipGraph({
    required String tenantId,
    required String entityType,
    required String entityId,
    String? locationId,
    int depth = 2,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'business-dna',
        action: 'graph',
        payload: {
          'entity_type': entityType,
          'entity_id': entityId,
          'location_id': locationId,
          'depth': depth,
        },
      ),
    );
    return _map(data);
  }

  Future<Map<String, dynamic>> dnaTransactionLineage({
    required String tenantId,
    required String entityType,
    required String entityId,
    String? locationId,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'business-dna',
        action: 'lineage',
        payload: {
          'entity_type': entityType,
          'entity_id': entityId,
          'location_id': locationId,
        },
      ),
    );
    return _map(data);
  }

  Future<Map<String, dynamic>> dnaDetectiveScan({
    required String tenantId,
    String? locationId,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'business-dna',
        action: 'detective-scan',
        payload: {'location_id': locationId},
      ),
    );
    return _map(data);
  }

  Future<Map<String, dynamic>> dnaDetectiveList({
    required String tenantId,
    String? locationId,
    String status = 'open',
    int limit = 100,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'business-dna',
        action: 'detective-list',
        payload: {'location_id': locationId, 'status': status, 'limit': limit},
      ),
    );
    return _map(data);
  }

  Future<Map<String, dynamic>> dnaDetectiveCreateTask({
    required String tenantId,
    required String issueId,
    String? assignedTo,
    String? dueAt,
  }) async {
    final data = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'business-dna',
        action: 'detective-task',
        payload: {
          'issue_id': issueId,
          'assigned_to': assignedTo,
          'due_at': dueAt,
        },
      ),
    );
    return _map(data);
  }

  Map<String, dynamic> _map(dynamic data) =>
      data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};

  Map<String, dynamic> _normalizeSummary(Map<String, dynamic> raw) {
    final out = Map<String, dynamic>.from(raw);
    out['stock_value'] ??= out['inventory_value'];
    out['inventory_value'] ??= out['stock_value'];
    out['cogs'] ??= out['cost_of_goods_sold'] ?? 0;
    out['gross_margin'] ??= out['gross_margin_pct'];
    out['gross_margin_pct'] ??= out['gross_margin'];
    out['net_operating_profit'] ??= out['net_profit'];
    out['net_profit'] ??= out['net_operating_profit'];
    out['operating_expenses'] ??= out['expenses'];
    out['expenses'] ??= out['operating_expenses'];
    return out;
  }

  Map<String, dynamic> _normalizeFinancial(Map<String, dynamic> raw) {
    final out = Map<String, dynamic>.from(raw);
    out['performance'] ??= <String, dynamic>{};
    out['cash_flow'] ??= <String, dynamic>{};
    out['working_capital'] ??= <String, dynamic>{};
    out['gst_and_tax'] ??= <String, dynamic>{};
    out['accounting_health'] ??= <String, dynamic>{};
    out['projections'] ??= <String, dynamic>{};
    out['anomalies'] ??= const <dynamic>[];
    return out;
  }

  Map<String, dynamic> _normalizeSales(Map<String, dynamic> raw) {
    final out = Map<String, dynamic>.from(raw);
    out['performance'] ??= <String, dynamic>{};
    out['trends'] ??= <String, dynamic>{};
    out['products'] ??= <String, dynamic>{};
    out['categories'] ??= const <dynamic>[];
    out['customer_intelligence'] ??= <String, dynamic>{};
    out['anomalies'] ??= const <dynamic>[];
    return out;
  }

  Map<String, dynamic> _normalizeExpense(Map<String, dynamic> raw) {
    final out = Map<String, dynamic>.from(raw);
    out['categories'] ??= out['by_category'] ?? const <dynamic>[];
    out['by_category'] ??= out['categories'] ?? const <dynamic>[];
    out['anomalies'] ??= const <dynamic>[];
    return out;
  }

  Map<String, dynamic> _normalizeWorkforce(Map<String, dynamic> raw) {
    final out = Map<String, dynamic>.from(raw);
    out['summary'] ??= <String, dynamic>{};
    out['risks'] ??= const <dynamic>[];
    out['attendance_intelligence'] ??= <String, dynamic>{};
    out['branch_benchmarks'] ??= const <dynamic>[];
    return out;
  }

  Map<String, dynamic> _normalizePredictive(Map<String, dynamic> raw) {
    final out = Map<String, dynamic>.from(raw);
    out['summary'] ??= <String, dynamic>{};
    out['risks'] ??= const <dynamic>[];
    out['sales_demand_forecast'] ??= <String, dynamic>{};
    out['cash_flow_forecast'] ??= <String, dynamic>{};
    out['inventory_depletion_forecast'] ??= <String, dynamic>{};
    return out;
  }

  List<Map<String, dynamic>> _rows(dynamic data) => (data as List? ?? const [])
      .whereType<Map>()
      .map((row) => Map<String, dynamic>.from(row))
      .toList(growable: false);
}
