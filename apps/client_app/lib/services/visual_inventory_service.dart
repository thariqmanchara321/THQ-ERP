import 'package:erp_core/erp_core.dart';

import 'thq_api_service.dart';

class VisualInventoryService {
  final ThqApiService _api = ThqApiService();

  Future<Map<String, dynamic>> bootstrap({
    required String tenantId,
    required String locationId,
  }) async {
    final res = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'visual-inventory',
        action: 'list',
        payload: {'location_id': locationId},
      ),
    );
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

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
    final res = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'visual-inventory',
        action: 'node-save',
        payload: {
          'location_id': locationId,
          'layout_id': layoutId,
          'node_id': nodeId,
          'parent_node_id': parentNodeId,
          'node_type': nodeType,
          'code': code,
          'name': name,
          'barcode': barcode,
          'pos_x': posX,
          'pos_y': posY,
          'width': width,
          'height': height,
          'max_capacity_qty': maxCapacityQty,
          'capacity_unit': capacityUnit,
          'color_hex': colorHex,
          'is_fast_moving': isFastMoving,
          'status': status,
        },
      ),
    );
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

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
    final res = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'visual-inventory',
        action: 'bin-allocate',
        payload: {
          'location_id': locationId,
          'variant_id': variantId,
          'quantity': quantity,
          'movement_type': movementType,
          'to_node_id': toNodeId,
          'from_node_id': fromNodeId,
          'note': note,
          'device_id': deviceId,
          'idempotency_key': idempotencyKey,
        },
      ),
    );
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> heatmap({
    required String tenantId,
    required String locationId,
    required String metric,
  }) async {
    final res = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'visual-inventory',
        action: 'heatmap',
        payload: {'location_id': locationId, 'metric': metric},
      ),
    );
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> createPickTask({
    required String tenantId,
    required String locationId,
    String taskType = 'pick',
    String sourceDocRef = '',
    String notes = '',
    required List<Map<String, dynamic>> lines,
  }) async {
    final res = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'visual-inventory',
        action: 'pick-create',
        payload: {
          'location_id': locationId,
          'task_type': taskType,
          'source_doc_ref': sourceDocRef,
          'notes': notes,
          'lines': lines,
        },
      ),
    );
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> confirmPickLine({
    required String tenantId,
    required String lineId,
    required double qty,
    String? deviceId,
    String? idempotencyKey,
  }) async {
    final res = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'visual-inventory',
        action: 'pick-confirm',
        payload: {
          'line_id': lineId,
          'qty': qty,
          'device_id': deviceId,
          'idempotency_key': idempotencyKey,
        },
      ),
    );
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> saveStockpile({
    required String tenantId,
    required String locationId,
    String? stockpileId,
    String? nodeId,
    String? variantId,
    required String materialName,
    String unitCode = 'TON',
    required double estimatedVolumeQty,
    double? weighbridgeVerifiedQty,
    bool isEstimated = true,
    String estimationMethod = 'cone_volume',
    double posX = 80,
    double posY = 520,
    String notes = '',
  }) async {
    final res = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'visual-inventory',
        action: 'stockpile-save',
        payload: {
          'location_id': locationId,
          'stockpile_id': stockpileId,
          'node_id': nodeId,
          'variant_id': variantId,
          'material_name': materialName,
          'unit_code': unitCode,
          'estimated_volume_qty': estimatedVolumeQty,
          'weighbridge_verified_qty': weighbridgeVerifiedQty,
          'is_estimated': isEstimated,
          'estimation_method': estimationMethod,
          'pos_x': posX,
          'pos_y': posY,
          'notes': notes,
        },
      ),
    );
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }
}
