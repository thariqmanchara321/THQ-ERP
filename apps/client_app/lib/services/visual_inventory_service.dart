import 'dart:convert';

import 'package:erp_core/erp_core.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import 'thq_api_service.dart';

/// Encrypted persistent offline outbox + snapshot/draft store for desktop & web Visual Inventory.
class ClientVisualInventoryOfflineStore implements ThqOfflineOperationStore {
  static const _queueKeyPrefix = 'thq.client_app.vi_queue.v2.';
  static const _cacheKeyPrefix = 'thq.client_app.vi_cache.v2.';
  static const _draftKeyPrefix = 'thq.client_app.vi_draft.v2.';

  final FlutterSecureStorage? secureStorage;
  final Map<String, ThqOfflineOperationRecord> _memory = {};
  final Map<String, String> _memoryBlobs = {};
  final Set<String> _loadedTenants = {};

  ClientVisualInventoryOfflineStore({this.secureStorage});

  String _qKey(String tenantId) => '$_queueKeyPrefix$tenantId';

  Future<void> _ensureTenantLoaded(String tenantId) async {
    if (_loadedTenants.contains(tenantId)) return;
    final storage = secureStorage;
    if (storage != null) {
      try {
        final raw = await storage.read(key: _qKey(tenantId));
        if (raw != null && raw.trim().isNotEmpty) {
          final list = jsonDecode(raw);
          if (list is List) {
            for (final item in list.whereType<Map>()) {
              final rec = ThqOfflineOperationRecord.fromJson(
                Map<String, dynamic>.from(item),
              );
              if (rec.requestId.isNotEmpty) {
                _memory[rec.requestId] = rec;
              }
            }
          }
        }
      } catch (_) {}
    }
    _loadedTenants.add(tenantId);
  }

  Future<void> _persistTenant(String tenantId) async {
    final storage = secureStorage;
    if (storage == null) return;
    final list = _memory.values
        .where((r) => r.tenantId == tenantId)
        .map((r) => r.toJson())
        .toList(growable: false);
    try {
      await storage.write(key: _qKey(tenantId), value: jsonEncode(list));
    } catch (_) {}
  }

  Future<void> writeBlob(String key, String value) async {
    _memoryBlobs[key] = value;
    final storage = secureStorage;
    if (storage == null) return;
    try {
      await storage.write(key: key, value: value);
    } catch (_) {}
  }

  Future<String?> readBlob(String key) async {
    final mem = _memoryBlobs[key];
    if (mem != null) return mem;
    final storage = secureStorage;
    if (storage == null) return null;
    try {
      final raw = await storage.read(key: key);
      if (raw != null) _memoryBlobs[key] = raw;
      return raw;
    } catch (_) {
      return null;
    }
  }

  Future<void> deleteBlob(String key) async {
    _memoryBlobs.remove(key);
    final storage = secureStorage;
    if (storage == null) return;
    try {
      await storage.delete(key: key);
    } catch (_) {}
  }

  @override
  Future<void> initialize() async {}

  @override
  Future<void> enqueue(ThqOfflineOperationRecord record) async {
    await _ensureTenantLoaded(record.tenantId);
    _memory[record.requestId] = record;
    await _persistTenant(record.tenantId);
  }

  @override
  Future<List<ThqOfflineOperationRecord>> fetchPending({
    required String tenantId,
    String? locationId,
    int limit = 100,
  }) async {
    await _ensureTenantLoaded(tenantId);
    final rows =
        _memory.values
            .where(
              (r) =>
                  r.tenantId == tenantId &&
                  (locationId == null || r.locationId == locationId) &&
                  (r.status == 'pending' || r.status == 'error'),
            )
            .toList(growable: false)
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return rows.take(limit).toList(growable: false);
  }

  @override
  Future<List<ThqOfflineOperationRecord>> fetchAll({
    required String tenantId,
    int limit = 200,
  }) async {
    await _ensureTenantLoaded(tenantId);
    final rows =
        _memory.values
            .where((r) => r.tenantId == tenantId)
            .toList(growable: false)
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return rows.take(limit).toList(growable: false);
  }

  @override
  Future<int> recoverInterrupted({required String tenantId}) async {
    await _ensureTenantLoaded(tenantId);
    var count = 0;
    for (final entry in _memory.entries.toList()) {
      final r = entry.value;
      if (r.tenantId == tenantId && r.status == 'syncing') {
        _memory[entry.key] = ThqOfflineOperationRecord(
          requestId: r.requestId,
          tenantId: r.tenantId,
          locationId: r.locationId,
          operationType: r.operationType,
          payload: r.payload,
          status: 'pending',
          attempts: r.attempts,
          lastError: 'Recovered interrupted sync',
          createdAt: r.createdAt,
          syncedAt: r.syncedAt,
        );
        count++;
      }
    }
    if (count > 0) await _persistTenant(tenantId);
    return count;
  }

  @override
  Future<void> markSyncing(String requestId) async {
    final r = _memory[requestId];
    if (r == null) return;
    _memory[requestId] = ThqOfflineOperationRecord(
      requestId: r.requestId,
      tenantId: r.tenantId,
      locationId: r.locationId,
      operationType: r.operationType,
      payload: r.payload,
      status: 'syncing',
      attempts: r.attempts + 1,
      lastError: r.lastError,
      createdAt: r.createdAt,
      syncedAt: r.syncedAt,
    );
    await _persistTenant(r.tenantId);
  }

  @override
  Future<void> markSynced(String requestId, DateTime syncedAt) async {
    final r = _memory[requestId];
    if (r == null) return;
    _memory[requestId] = ThqOfflineOperationRecord(
      requestId: r.requestId,
      tenantId: r.tenantId,
      locationId: r.locationId,
      operationType: r.operationType,
      payload: r.payload,
      status: 'synced',
      attempts: r.attempts,
      lastError: null,
      createdAt: r.createdAt,
      syncedAt: syncedAt,
    );
    await _persistTenant(r.tenantId);
  }

  @override
  Future<void> markFailed(
    String requestId,
    String error, {
    bool conflict = false,
  }) async {
    final r = _memory[requestId];
    if (r == null) return;
    _memory[requestId] = ThqOfflineOperationRecord(
      requestId: r.requestId,
      tenantId: r.tenantId,
      locationId: r.locationId,
      operationType: r.operationType,
      payload: r.payload,
      status: conflict ? 'conflict' : 'error',
      attempts: r.attempts,
      lastError: error,
      createdAt: r.createdAt,
      syncedAt: r.syncedAt,
    );
    await _persistTenant(r.tenantId);
  }

  Future<void> saveBootstrapCache({
    required String tenantId,
    required String locationId,
    required Map<String, dynamic> payload,
  }) async {
    final wrapped = {
      'cached_at': DateTime.now().toUtc().toIso8601String(),
      'payload': payload,
    };
    await writeBlob(
      '$_cacheKeyPrefix$tenantId.$locationId',
      jsonEncode(wrapped),
    );
  }

  Future<Map<String, dynamic>?> loadBootstrapCache({
    required String tenantId,
    required String locationId,
  }) async {
    final raw = await readBlob('$_cacheKeyPrefix$tenantId.$locationId');
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> saveLayoutDraft({
    required String tenantId,
    required String locationId,
    required String layoutId,
    required Map<String, dynamic> draft,
  }) async {
    await writeBlob(
      '$_draftKeyPrefix$tenantId.$locationId.$layoutId',
      jsonEncode(draft),
    );
  }

  Future<Map<String, dynamic>?> loadLayoutDraft({
    required String tenantId,
    required String locationId,
    required String layoutId,
  }) async {
    final raw = await readBlob(
      '$_draftKeyPrefix$tenantId.$locationId.$layoutId',
    );
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> clearLayoutDraft({
    required String tenantId,
    required String locationId,
    required String layoutId,
  }) async {
    await deleteBlob('$_draftKeyPrefix$tenantId.$locationId.$layoutId');
  }
}

class VisualInventoryService {
  static const _uuid = Uuid();

  final ThqApiService _api;
  final ClientVisualInventoryOfflineStore _offlineStore;
  final Future<dynamic> Function(String fn, {Map<String, dynamic>? params})?
  _customRpcFn;
  late final ThqOfflineOperationCoordinator _coordinator;

  VisualInventoryService({
    ThqApiService? api,
    ClientVisualInventoryOfflineStore? offlineStore,
    Future<dynamic> Function(String fn, {Map<String, dynamic>? params})?
    customRpc,
  }) : _api = api ?? ThqApiService(),
       _offlineStore =
           offlineStore ??
           ClientVisualInventoryOfflineStore(
             secureStorage: const FlutterSecureStorage(),
           ),
       _customRpcFn = customRpc {
    _coordinator = ThqOfflineOperationCoordinator(
      store: _offlineStore,
      uploader: _uploadOfflineRecord,
    );
  }

  ClientVisualInventoryOfflineStore get offlineStore => _offlineStore;

  SupabaseClient? get _supabaseOrNull {
    try {
      return Supabase.instance.client;
    } catch (_) {
      return null;
    }
  }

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
    final data = res is Map
        ? Map<String, dynamic>.from(res)
        : <String, dynamic>{};
    if (data.isNotEmpty) {
      await _offlineStore.saveBootstrapCache(
        tenantId: tenantId,
        locationId: locationId,
        payload: data,
      );
    }
    return data;
  }

  Future<Map<String, dynamic>?> loadCachedBootstrap({
    required String tenantId,
    required String locationId,
  }) => _offlineStore.loadBootstrapCache(
    tenantId: tenantId,
    locationId: locationId,
  );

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

  Future<void> deleteOrArchiveNode({
    required String tenantId,
    required String locationId,
    required Map<String, dynamic> node,
  }) async {
    final nid = node['id']?.toString() ?? '';
    if (nid.isEmpty) return;
    try {
      await _api.call(
        ThqApiRequest(
          tenantId: tenantId,
          resource: 'visual-inventory',
          action: 'node-delete',
          payload: {'location_id': locationId, 'node_id': nid},
        ),
      );
      return;
    } catch (e) {
      final msg = e.toString().toLowerCase();
      if (msg.contains('stocked units') || msg.contains('child nodes')) {
        rethrow;
      }
      await saveNode(
        tenantId: tenantId,
        locationId: locationId,
        layoutId: node['layout_id']?.toString() ?? '',
        nodeId: nid,
        parentNodeId: node['parent_node_id']?.toString(),
        nodeType: node['node_type']?.toString() ?? 'bin',
        code: node['code']?.toString() ?? '',
        name: node['name']?.toString() ?? '',
        barcode: node['barcode']?.toString(),
        posX: (node['pos_x'] as num?)?.toDouble() ?? 60,
        posY: (node['pos_y'] as num?)?.toDouble() ?? 60,
        width: (node['width'] as num?)?.toDouble() ?? 120,
        height: (node['height'] as num?)?.toDouble() ?? 80,
        maxCapacityQty: (node['max_capacity_qty'] as num?)?.toDouble() ?? 100,
        capacityUnit: node['capacity_unit']?.toString() ?? 'UNITS',
        colorHex: node['color_hex']?.toString(),
        isFastMoving: node['is_fast_moving'] == true,
        status: 'inactive',
      );
    }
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

  Future<List<Map<String, dynamic>>> fetchLayouts({
    required String tenantId,
    required String locationId,
  }) async {
    final client = _supabaseOrNull;
    if (client == null) return const [];
    try {
      final rows = await client
          .from('warehouse_layouts')
          .select('*')
          .eq('tenant_id', tenantId)
          .eq('location_id', locationId)
          .order('is_default', ascending: false)
          .order('created_at', ascending: true);
      return (rows as List? ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  Future<Map<String, dynamic>> saveLayout({
    required String tenantId,
    required String locationId,
    String? layoutId,
    String? name,
    String? layoutType,
    double? canvasWidth,
    double? canvasHeight,
    int? gridSize,
    String? layoutStatus,
    Map<String, dynamic>? namingConvention,
    bool? isDefault,
  }) async {
    final res = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'visual-inventory',
        action: 'layout-save',
        payload: {
          'location_id': locationId,
          'layout_id': layoutId,
          'name': name,
          'layout_type': layoutType,
          'canvas_width': canvasWidth,
          'canvas_height': canvasHeight,
          'grid_size': gridSize,
          'layout_status': layoutStatus,
          'naming_convention': namingConvention,
          'is_default': isDefault,
        },
      ),
    );
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> publishLayout({
    required String tenantId,
    required String locationId,
    required String layoutId,
  }) async {
    final res = await _api.call(
      ThqApiRequest(
        tenantId: tenantId,
        resource: 'visual-inventory',
        action: 'layout-publish',
        payload: {'location_id': locationId, 'layout_id': layoutId},
      ),
    );
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  Future<List<Map<String, dynamic>>> fetchMovements({
    required String tenantId,
    required String locationId,
    String? nodeId,
    String? variantId,
    int limit = 100,
  }) async {
    try {
      final res = await _api.call(
        ThqApiRequest(
          tenantId: tenantId,
          resource: 'visual-inventory',
          action: 'movements',
          payload: {
            'location_id': locationId,
            'node_id': nodeId,
            'variant_id': variantId,
            'limit': limit,
          },
        ),
      );
      if (res is Map && res['movements'] is List) {
        return (res['movements'] as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList(growable: false);
      }
    } catch (_) {}

    final client = _supabaseOrNull;
    if (client == null) return const [];
    try {
      dynamic q = client
          .from('warehouse_bin_movements')
          .select(
            'id, movement_type, variant_id, from_node_id, to_node_id, quantity, note, device_id, created_at',
          )
          .eq('tenant_id', tenantId)
          .eq('location_id', locationId);
      if (variantId != null && variantId.isNotEmpty) {
        q = q.eq('variant_id', variantId);
      }
      if (nodeId != null && nodeId.isNotEmpty) {
        q = q.or('from_node_id.eq.$nodeId,to_node_id.eq.$nodeId');
      }
      final rows = await q.order('created_at', ascending: false).limit(limit);
      return (rows as List? ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  Future<VisualBarcodeLookupResult> lookupBarcode({
    required String tenantId,
    required String locationId,
    required String code,
    required List<Map<String, dynamic>> localNodes,
    required List<Map<String, dynamic>> localBalances,
    List<Map<String, dynamic>> localUnassigned = const [],
  }) async {
    final trimmed = code.trim();
    if (trimmed.isEmpty) {
      return const VisualBarcodeLookupResult(matchType: 'not_found');
    }

    final local = VisualInventoryEngine.lookupLocally(
      code: trimmed,
      nodes: localNodes,
      balances: localBalances,
      unassigned: localUnassigned,
    );
    if (local.matchType != 'not_found') {
      return local;
    }

    try {
      final res = await _api.call(
        ThqApiRequest(
          tenantId: tenantId,
          resource: 'visual-inventory',
          action: 'lookup',
          payload: {'location_id': locationId, 'code': trimmed},
        ),
      );
      if (res is Map) {
        final mt = res['match_type']?.toString() ?? 'not_found';
        if (mt == 'location' && res['node'] is Map) {
          return VisualBarcodeLookupResult(
            matchType: 'location',
            node: Map<String, dynamic>.from(res['node'] as Map),
            nodeItems: (res['items'] as List? ?? const [])
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList(growable: false),
            query: trimmed,
          );
        }
        if (mt == 'product' && res['variant_id'] != null) {
          return VisualBarcodeLookupResult(
            matchType: 'product',
            variantId: res['variant_id'].toString(),
            productLocations: (res['locations'] as List? ?? const [])
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList(growable: false),
            query: trimmed,
          );
        }
      }
    } catch (_) {}

    try {
      final caller =
          _customRpcFn ??
          ((String fn, {Map<String, dynamic>? params}) =>
              Supabase.instance.client.rpc(fn, params: params));
      final raw = await caller(
        'inventory_product_lookup_v482',
        params: {'p_tenant_id': tenantId, 'p_query': trimmed},
      );
      if (raw is List && raw.isNotEmpty && raw.first is Map) {
        final match = Map<String, dynamic>.from(raw.first as Map);
        final vid = match['variant_id']?.toString();
        if (vid != null && vid.isNotEmpty) {
          final locs = localBalances
              .where((b) => b['variant_id']?.toString() == vid)
              .toList(growable: false);
          return VisualBarcodeLookupResult(
            matchType: 'product',
            variantId: vid,
            productLocations: locs,
            query: trimmed,
          );
        }
      }
    } catch (_) {}

    return VisualBarcodeLookupResult(matchType: 'not_found', query: trimmed);
  }

  Future<List<Map<String, dynamic>>> fetchProductBinDistribution({
    required String tenantId,
    required String variantId,
  }) async {
    final client = _supabaseOrNull;
    if (client == null) return const [];
    try {
      final rows = await client
          .from('warehouse_bin_balances')
          .select(
            'id, location_id, node_id, quantity, reserved_quantity, lot_number, updated_at, warehouse_nodes(id, code, name, node_type, barcode, parent_node_id), business_locations(id, location_code, name)',
          )
          .eq('tenant_id', tenantId)
          .eq('variant_id', variantId)
          .gt('quantity', 0);
      return (rows as List? ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  Future<List<Map<String, dynamic>>> fetchLocationStockSummary({
    required String tenantId,
    required String locationId,
  }) async {
    final client = _supabaseOrNull;
    if (client == null) return const [];
    try {
      final rows = await client
          .from('location_stock_balances')
          .select(
            'variant_id, quantity, reserved_quantity, product_variants(id, name, sku, barcode, products(id, name))',
          )
          .eq('tenant_id', tenantId)
          .eq('location_id', locationId);
      return (rows as List? ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  Future<ThqOfflineOperationRecord> queueOfflineMovement({
    required String tenantId,
    required String locationId,
    required String operationType,
    required Map<String, dynamic> payload,
  }) async {
    final rec = ThqOfflineOperationRecord(
      requestId: _uuid.v4(),
      tenantId: tenantId,
      locationId: locationId,
      operationType: operationType,
      payload: payload,
      createdAt: DateTime.now().toUtc(),
    );
    await _offlineStore.enqueue(rec);
    return rec;
  }

  Future<Map<String, dynamic>> syncOfflineQueue({
    required String tenantId,
    String? locationId,
  }) => _coordinator.syncPending(tenantId: tenantId, locationId: locationId);

  Future<void> _uploadOfflineRecord(ThqOfflineOperationRecord record) async {
    if (record.operationType == 'pick_confirm') {
      await confirmPickLine(
        tenantId: record.tenantId,
        lineId: record.payload['line_id']?.toString() ?? '',
        qty: (record.payload['qty'] as num?)?.toDouble() ?? 0,
        deviceId: record.payload['device_id']?.toString() ?? 'client_app',
        idempotencyKey: record.requestId,
      );
      return;
    }
    await allocateBinStock(
      tenantId: record.tenantId,
      locationId: record.locationId,
      variantId: record.payload['variant_id']?.toString() ?? '',
      quantity: (record.payload['quantity'] as num?)?.toDouble() ?? 0,
      movementType: record.payload['movement_type']?.toString() ?? 'putaway',
      toNodeId: record.payload['to_node_id']?.toString(),
      fromNodeId: record.payload['from_node_id']?.toString(),
      note: record.payload['note']?.toString() ?? 'Synced from offline queue',
      deviceId: record.payload['device_id']?.toString() ?? 'client_app',
      idempotencyKey: record.requestId,
    );
  }
}
