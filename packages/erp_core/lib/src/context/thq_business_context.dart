import 'thq_permission_evaluator.dart';

/// Canonical shared business context passed across all Four Pillars
/// (Business Brain, Universal Search & Command, Visual Inventory, Business DNA).
class ThqBusinessContext {
  final String tenantId;
  final String? locationId;
  final String? warehouseNodeId;
  final String? entityType;
  final String? entityId;
  final DateTime? periodFrom;
  final DateTime? periodTo;
  final String appScope;
  final bool isOwner;
  final bool canViewAllLocations;
  final ThqPermissionEvaluator permissions;
  final Set<String> enabledModules;

  const ThqBusinessContext({
    required this.tenantId,
    this.locationId,
    this.warehouseNodeId,
    this.entityType,
    this.entityId,
    this.periodFrom,
    this.periodTo,
    this.appScope = 'client',
    this.isOwner = false,
    this.canViewAllLocations = false,
    this.permissions = const ThqPermissionEvaluator.empty(),
    this.enabledModules = const <String>{},
  });

  bool can(String permission) => permissions.can(permission);
  bool canAny(Iterable<String> keys) => permissions.canAny(keys);
  bool hasModule(String moduleKey) => enabledModules.contains(moduleKey);

  ThqBusinessContext copyWith({
    String? tenantId,
    String? locationId,
    bool clearLocation = false,
    String? warehouseNodeId,
    bool clearWarehouseNode = false,
    String? entityType,
    String? entityId,
    bool clearEntity = false,
    DateTime? periodFrom,
    DateTime? periodTo,
    String? appScope,
    bool? isOwner,
    bool? canViewAllLocations,
    ThqPermissionEvaluator? permissions,
    Set<String>? enabledModules,
  }) {
    return ThqBusinessContext(
      tenantId: tenantId ?? this.tenantId,
      locationId: clearLocation ? null : (locationId ?? this.locationId),
      warehouseNodeId: clearWarehouseNode
          ? null
          : (warehouseNodeId ?? this.warehouseNodeId),
      entityType: clearEntity ? null : (entityType ?? this.entityType),
      entityId: clearEntity ? null : (entityId ?? this.entityId),
      periodFrom: periodFrom ?? this.periodFrom,
      periodTo: periodTo ?? this.periodTo,
      appScope: appScope ?? this.appScope,
      isOwner: isOwner ?? this.isOwner,
      canViewAllLocations: canViewAllLocations ?? this.canViewAllLocations,
      permissions: permissions ?? this.permissions,
      enabledModules: enabledModules ?? this.enabledModules,
    );
  }

  Map<String, dynamic> toPayloadJson() {
    String? fmtDate(DateTime? d) => d?.toIso8601String().split('T').first;
    return {
      'tenant_id': tenantId,
      if (locationId != null) 'location_id': locationId,
      if (warehouseNodeId != null) 'warehouse_node_id': warehouseNodeId,
      if (entityType != null) 'entity_type': entityType,
      if (entityId != null) 'entity_id': entityId,
      if (periodFrom != null) 'from': fmtDate(periodFrom),
      if (periodTo != null) 'to': fmtDate(periodTo),
      'app_scope': appScope,
    };
  }
}
