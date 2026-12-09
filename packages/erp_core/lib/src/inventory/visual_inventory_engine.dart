import 'dart:math' as math;

/// Supported node tiers in the Visual Inventory 2D hierarchy.
enum WarehouseNodeTier {
  warehouse,
  floor,
  zone,
  aisle,
  rack,
  shelf,
  bin,
  bay,
  position,
  stockpile,
  staging,
  receiving,
  dispatch,
  weighbridge;

  static WarehouseNodeTier parse(String? raw) {
    return WarehouseNodeTier.values.firstWhere(
      (v) => v.name == (raw ?? '').trim().toLowerCase(),
      orElse: () => WarehouseNodeTier.bin,
    );
  }

  String get displayLabel => switch (this) {
    WarehouseNodeTier.warehouse => 'Warehouse',
    WarehouseNodeTier.floor => 'Floor / Area',
    WarehouseNodeTier.zone => 'Storage Zone',
    WarehouseNodeTier.aisle => 'Aisle',
    WarehouseNodeTier.rack => 'Rack',
    WarehouseNodeTier.shelf => 'Shelf',
    WarehouseNodeTier.bin => 'Bin',
    WarehouseNodeTier.bay => 'Bay',
    WarehouseNodeTier.position => 'Position',
    WarehouseNodeTier.stockpile => 'Yard Stockpile',
    WarehouseNodeTier.staging => 'Staging',
    WarehouseNodeTier.receiving => 'Receiving Bay',
    WarehouseNodeTier.dispatch => 'Dispatch Dock',
    WarehouseNodeTier.weighbridge => 'Weighbridge',
  };

  int get hierarchyDepth => switch (this) {
    WarehouseNodeTier.warehouse => 0,
    WarehouseNodeTier.floor => 1,
    WarehouseNodeTier.zone => 2,
    WarehouseNodeTier.aisle => 3,
    WarehouseNodeTier.rack => 4,
    WarehouseNodeTier.shelf => 5,
    WarehouseNodeTier.bin ||
    WarehouseNodeTier.bay ||
    WarehouseNodeTier.position => 6,
    WarehouseNodeTier.stockpile ||
    WarehouseNodeTier.staging ||
    WarehouseNodeTier.receiving ||
    WarehouseNodeTier.dispatch ||
    WarehouseNodeTier.weighbridge => 2,
  };

  bool get isStorageTarget => const {
    WarehouseNodeTier.rack,
    WarehouseNodeTier.shelf,
    WarehouseNodeTier.bin,
    WarehouseNodeTier.bay,
    WarehouseNodeTier.position,
    WarehouseNodeTier.receiving,
    WarehouseNodeTier.staging,
    WarehouseNodeTier.dispatch,
    WarehouseNodeTier.stockpile,
  }.contains(this);

  bool get canContainChildren => hierarchyDepth <= 5;
}

/// Configurable location naming convention supporting hierarchical location codes
/// such as `WH01-Z01-A01-R01-S02-B03`.
class WarehouseNamingConvention {
  final String warehousePrefix;
  final String floorPrefix;
  final String zonePrefix;
  final String aislePrefix;
  final String rackPrefix;
  final String shelfPrefix;
  final String binPrefix;
  final int padWidth;
  final String separator;

  const WarehouseNamingConvention({
    this.warehousePrefix = 'WH',
    this.floorPrefix = 'F',
    this.zonePrefix = 'Z',
    this.aislePrefix = 'A',
    this.rackPrefix = 'R',
    this.shelfPrefix = 'S',
    this.binPrefix = 'B',
    this.padWidth = 2,
    this.separator = '-',
  });

  factory WarehouseNamingConvention.fromMap(Map<String, dynamic>? raw) {
    if (raw == null) return const WarehouseNamingConvention();
    return WarehouseNamingConvention(
      warehousePrefix: raw['warehousePrefix']?.toString() ?? 'WH',
      floorPrefix: raw['floorPrefix']?.toString() ?? 'F',
      zonePrefix: raw['zonePrefix']?.toString() ?? 'Z',
      aislePrefix: raw['aislePrefix']?.toString() ?? 'A',
      rackPrefix: raw['rackPrefix']?.toString() ?? 'R',
      shelfPrefix: raw['shelfPrefix']?.toString() ?? 'S',
      binPrefix: raw['binPrefix']?.toString() ?? 'B',
      padWidth: (raw['padWidth'] as num?)?.toInt().clamp(1, 4) ?? 2,
      separator: raw['separator']?.toString().isNotEmpty == true
          ? raw['separator'].toString()
          : '-',
    );
  }

  Map<String, dynamic> toJson() => {
    'warehousePrefix': warehousePrefix,
    'floorPrefix': floorPrefix,
    'zonePrefix': zonePrefix,
    'aislePrefix': aislePrefix,
    'rackPrefix': rackPrefix,
    'shelfPrefix': shelfPrefix,
    'binPrefix': binPrefix,
    'padWidth': padWidth,
    'separator': separator,
  };

  String prefixFor(WarehouseNodeTier tier) => switch (tier) {
    WarehouseNodeTier.warehouse => warehousePrefix,
    WarehouseNodeTier.floor => floorPrefix,
    WarehouseNodeTier.zone => zonePrefix,
    WarehouseNodeTier.aisle => aislePrefix,
    WarehouseNodeTier.rack => rackPrefix,
    WarehouseNodeTier.shelf => shelfPrefix,
    WarehouseNodeTier.bin => binPrefix,
    WarehouseNodeTier.bay => 'BAY',
    WarehouseNodeTier.position => 'P',
    WarehouseNodeTier.stockpile => 'SP',
    WarehouseNodeTier.staging => 'STG',
    WarehouseNodeTier.receiving => 'RCV',
    WarehouseNodeTier.dispatch => 'DSP',
    WarehouseNodeTier.weighbridge => 'WB',
  };

  String formatSegment(WarehouseNodeTier tier, int sequenceNumber) {
    final safeSeq = math.max(1, sequenceNumber);
    return '${prefixFor(tier)}${safeSeq.toString().padLeft(padWidth, '0')}';
  }

  String buildCanonicalCode({
    required WarehouseNodeTier tier,
    required int sequenceNumber,
    String? parentCode,
    String? warehouseSegment,
  }) {
    final seg = formatSegment(tier, sequenceNumber);
    final base = (parentCode ?? '').trim();
    if (base.isNotEmpty) {
      return '$base$separator$seg';
    }
    final wh = (warehouseSegment ?? '').trim();
    if (wh.isNotEmpty && tier != WarehouseNodeTier.warehouse) {
      return '$wh$separator$seg';
    }
    return seg;
  }
}

/// Alignment guide segment rendered on the 2D canvas when dragging/resizing.
class CanvasAlignmentGuide {
  final bool isVertical;
  final double offset;
  final double spanStart;
  final double spanEnd;

  const CanvasAlignmentGuide({
    required this.isVertical,
    required this.offset,
    required this.spanStart,
    required this.spanEnd,
  });
}

/// Multi-product occupancy breakdown for any warehouse node (rack, shelf, bin, etc.).
class NodeOccupancySummary {
  final String nodeId;
  final String nodeCode;
  final String nodeName;
  final WarehouseNodeTier tier;
  final int distinctProducts;
  final double totalQuantity;
  final double reservedQuantity;
  final double availableQuantity;
  final double maxCapacity;
  final String capacityUnit;
  final String status;

  const NodeOccupancySummary({
    required this.nodeId,
    required this.nodeCode,
    required this.nodeName,
    required this.tier,
    required this.distinctProducts,
    required this.totalQuantity,
    required this.reservedQuantity,
    required this.availableQuantity,
    required this.maxCapacity,
    required this.capacityUnit,
    required this.status,
  });

  double get utilizationRatio =>
      maxCapacity <= 0 ? 0.0 : (totalQuantity / maxCapacity).clamp(0.0, 2.0);

  double get utilizationPercent =>
      maxCapacity <= 0 ? 0.0 : (totalQuantity / maxCapacity) * 100;

  double get remainingCapacity => math.max(0.0, maxCapacity - totalQuantity);

  bool get isEmpty => totalQuantity <= 0.0001;
  bool get isOvercrowded => maxCapacity > 0 && totalQuantity > maxCapacity;
  bool get isFull => maxCapacity > 0 && totalQuantity >= maxCapacity * 0.95;

  String get occupancyBadge {
    if (status != 'active') return status.toUpperCase();
    if (isEmpty) return 'Empty';
    if (isOvercrowded) return 'Over Capacity';
    if (isFull) return 'Full';
    return 'Partial';
  }
}

/// Heatmap metrics supported by Visual Inventory v2.
enum VisualHeatmapMode {
  capacityUtilization('capacity_utilization', 'Capacity %'),
  stockQuantity('stock_quantity', 'Stock Qty'),
  availableCapacity('available_capacity', 'Available Space'),
  emptyLocations('empty_locations', 'Empty Locations'),
  lowStockShortage('low_stock_shortage', 'Low Stock'),
  overstock('overstock', 'Overstock'),
  fastMoving('fast_moving', 'Fast Moving'),
  slowMoving('slow_moving', 'Slow Moving'),
  stockAge('stock_age', 'Stock Age / Dead'),
  pickFrequency('pick_frequency', 'Pick Frequency'),
  stockValue('stock_value', 'Stock Value');

  final String apiKey;
  final String label;
  const VisualHeatmapMode(this.apiKey, this.label);
}

/// Deterministic recommendation produced from real inventory & capacity state.
class SmartLocationRecommendation {
  final String id;
  final String
  category; // putaway | consolidate | empty | overcrowded | fragmented | high_velocity
  final String title;
  final String subtitle;
  final String? variantId;
  final String? nodeId;
  final String? secondaryNodeId;
  final double? suggestedQty;

  const SmartLocationRecommendation({
    required this.id,
    required this.category,
    required this.title,
    required this.subtitle,
    this.variantId,
    this.nodeId,
    this.secondaryNodeId,
    this.suggestedQty,
  });
}

/// Unified result when scanning a product OR storage location barcode.
class VisualBarcodeLookupResult {
  final String matchType; // location | product | not_found
  final Map<String, dynamic>? node;
  final List<Map<String, dynamic>> nodeItems;
  final String? variantId;
  final List<Map<String, dynamic>> productLocations;
  final String query;

  const VisualBarcodeLookupResult({
    required this.matchType,
    this.node,
    this.nodeItems = const [],
    this.variantId,
    this.productLocations = const [],
    this.query = '',
  });
}

/// Pure, deterministic canvas geometry, undo/redo, collision, occupancy,
/// heatmap, and recommendation utilities shared across Visual Inventory UIs.
class VisualInventoryEngine {
  static double snapValue(double value, int gridSize, {bool enabled = true}) {
    if (!enabled || gridSize <= 1) return value;
    return (value / gridSize).round() * gridSize.toDouble();
  }

  /// Checks whether a candidate bounding box overlaps any peer node in the
  /// same layout tier (e.g., two racks overlapping or two bins inside the same container).
  static List<String> findCollisions({
    required String nodeId,
    required double x,
    required double y,
    required double width,
    required double height,
    required WarehouseNodeTier tier,
    required String? parentNodeId,
    required List<Map<String, dynamic>> allNodes,
  }) {
    final candidate = _rectFrom(x, y, width, height);
    final collisions = <String>[];
    for (final other in allNodes) {
      final oid = other['id']?.toString() ?? '';
      if (oid.isEmpty || oid == nodeId) continue;
      final oTier = WarehouseNodeTier.parse(other['node_type']?.toString());
      if (oTier.hierarchyDepth != tier.hierarchyDepth) continue;
      final oParent = other['parent_node_id']?.toString();
      if ((parentNodeId ?? '') != (oParent ?? '') &&
          oTier.hierarchyDepth >= 3) {
        // Containers in different parents don't collide logically unless geometry physically crosses
      }
      final ox = (other['pos_x'] as num?)?.toDouble() ?? 0;
      final oy = (other['pos_y'] as num?)?.toDouble() ?? 0;
      final ow = (other['width'] as num?)?.toDouble() ?? 110;
      final oh = (other['height'] as num?)?.toDouble() ?? 80;
      final oRect = _rectFrom(ox, oy, ow, oh);
      if (candidate.overlaps(oRect)) {
        collisions.add(oid);
      }
    }
    return collisions;
  }

  static _SimpleRect _rectFrom(double x, double y, double w, double h) =>
      _SimpleRect(x, y, x + w, y + h);

  /// Computes alignment snap delta & guide lines within [threshold] pixels.
  static ({double snappedX, double snappedY, List<CanvasAlignmentGuide> guides})
  computeAlignmentGuides({
    required String movingNodeId,
    required double x,
    required double y,
    required double width,
    required double height,
    required List<Map<String, dynamic>> allNodes,
    double threshold = 6.0,
  }) {
    double bestX = x;
    double bestY = y;
    double minDx = threshold + 0.001;
    double minDy = threshold + 0.001;
    CanvasAlignmentGuide? vGuide;
    CanvasAlignmentGuide? hGuide;

    final cx = x + width / 2;
    final cy = y + height / 2;

    for (final other in allNodes) {
      final oid = other['id']?.toString() ?? '';
      if (oid == movingNodeId) continue;
      final ox = (other['pos_x'] as num?)?.toDouble() ?? 0;
      final oy = (other['pos_y'] as num?)?.toDouble() ?? 0;
      final ow = (other['width'] as num?)?.toDouble() ?? 110;
      final oh = (other['height'] as num?)?.toDouble() ?? 80;
      final ocx = ox + ow / 2;
      final ocy = oy + oh / 2;

      for (final pair in <(double target, double current)>[
        (ox, x),
        (ox + ow, x),
        (ox, x + width),
        (ox + ow, x + width),
        (ocx, cx),
      ]) {
        final diff = pair.$1 - pair.$2;
        if (diff.abs() < minDx) {
          minDx = diff.abs();
          bestX = x + diff;
          vGuide = CanvasAlignmentGuide(
            isVertical: true,
            offset: pair.$1,
            spanStart: math.min(y, oy) - 12,
            spanEnd: math.max(y + height, oy + oh) + 12,
          );
        }
      }

      for (final pair in <(double target, double current)>[
        (oy, y),
        (oy + oh, y),
        (oy, y + height),
        (oy + oh, y + height),
        (ocy, cy),
      ]) {
        final diff = pair.$1 - pair.$2;
        if (diff.abs() < minDy) {
          minDy = diff.abs();
          bestY = y + diff;
          hGuide = CanvasAlignmentGuide(
            isVertical: false,
            offset: pair.$1,
            spanStart: math.min(x, ox) - 12,
            spanEnd: math.max(x + width, ox + ow) + 12,
          );
        }
      }
    }

    return (snappedX: bestX, snappedY: bestY, guides: [?vGuide, ?hGuide]);
  }

  /// Resolves the full ancestor breadcrumb path (e.g. `WH01 > Z01 > R01 > B03`).
  static List<Map<String, dynamic>> buildHierarchyPath(
    Map<String, dynamic> node,
    List<Map<String, dynamic>> allNodes,
  ) {
    final byId = {
      for (final n in allNodes)
        if (n['id'] != null) n['id'].toString(): n,
    };
    final path = <Map<String, dynamic>>[];
    final visited = <String>{};
    Map<String, dynamic>? cur = node;
    while (cur != null) {
      final id = cur['id']?.toString() ?? '';
      if (id.isNotEmpty && !visited.add(id)) break;
      path.insert(0, cur);
      final pid = cur['parent_node_id']?.toString();
      cur = (pid != null && pid.isNotEmpty) ? byId[pid] : null;
    }
    return path;
  }

  /// Generates unique next sibling code honoring [WarehouseNamingConvention].
  static String suggestNextNodeCode({
    required WarehouseNodeTier tier,
    required List<Map<String, dynamic>> existingNodes,
    Map<String, dynamic>? parentNode,
    WarehouseNamingConvention convention = const WarehouseNamingConvention(),
    String? warehouseCode,
  }) {
    final used = existingNodes
        .map((n) => (n['code']?.toString() ?? '').trim().toUpperCase())
        .where((c) => c.isNotEmpty)
        .toSet();
    final parentCode = parentNode?['code']?.toString().trim();
    for (var i = 1; i <= 9999; i++) {
      final candidate = convention.buildCanonicalCode(
        tier: tier,
        sequenceNumber: i,
        parentCode: parentCode,
        warehouseSegment: warehouseCode,
      );
      if (!used.contains(candidate.toUpperCase())) {
        return candidate;
      }
    }
    return '${convention.prefixFor(tier)}-${existingNodes.length + 1}';
  }

  /// Summarizes direct + descendant occupancy when inspecting any container
  /// (warehouse, zone, aisle, rack, shelf) or leaf node (bin, bay, stockpile).
  static NodeOccupancySummary summarizeNodeOccupancy({
    required Map<String, dynamic> node,
    required List<Map<String, dynamic>> allNodes,
    required List<Map<String, dynamic>> binBalances,
  }) {
    final nid = node['id']?.toString() ?? '';
    final nodeIds = <String>{nid, ...descendantNodeIds(nid, allNodes)};
    final matched = binBalances
        .where(
          (b) =>
              nodeIds.contains(b['node_id']?.toString()) &&
              ((b['quantity'] as num?)?.toDouble() ?? 0) > 0,
        )
        .toList(growable: false);

    final distinctVariants = <String>{};
    var totalQty = 0.0;
    var reservedQty = 0.0;
    for (final row in matched) {
      final vid = row['variant_id']?.toString();
      if (vid != null && vid.isNotEmpty) distinctVariants.add(vid);
      final q = (row['quantity'] as num?)?.toDouble() ?? 0.0;
      final r = (row['reserved_quantity'] as num?)?.toDouble() ?? 0.0;
      totalQty += q;
      reservedQty += r;
    }
    final maxCap = (node['max_capacity_qty'] as num?)?.toDouble() ?? 100.0;
    return NodeOccupancySummary(
      nodeId: nid,
      nodeCode: node['code']?.toString() ?? '',
      nodeName: node['name']?.toString() ?? '',
      tier: WarehouseNodeTier.parse(node['node_type']?.toString()),
      distinctProducts: distinctVariants.length,
      totalQuantity: totalQty,
      reservedQuantity: reservedQty,
      availableQuantity: math.max(0.0, totalQty - reservedQty),
      maxCapacity: maxCap,
      capacityUnit: node['capacity_unit']?.toString() ?? 'UNITS',
      status: node['status']?.toString() ?? 'active',
    );
  }

  static Set<String> descendantNodeIds(
    String parentId,
    List<Map<String, dynamic>> allNodes,
  ) {
    final result = <String>{};
    final frontier = <String>[parentId];
    while (frontier.isNotEmpty) {
      final cur = frontier.removeLast();
      for (final n in allNodes) {
        final nid = n['id']?.toString() ?? '';
        if (nid.isEmpty || result.contains(nid)) continue;
        if (n['parent_node_id']?.toString() == cur) {
          result.add(nid);
          frontier.add(nid);
        }
      }
    }
    return result;
  }

  /// Computes deterministic client-side heatmap intensity & raw value so all 10+
  /// visualization modes stay live even when offline or supplementing server RPC metrics.
  static Map<String, ({double intensity, String rawLabel})>
  computeHeatmapOverlay({
    required VisualHeatmapMode mode,
    required List<Map<String, dynamic>> nodes,
    required List<Map<String, dynamic>> balances,
    Map<String, Map<String, dynamic>> serverHeatmap = const {},
  }) {
    final out = <String, ({double intensity, String rawLabel})>{};
    for (final node in nodes) {
      final nid = node['id']?.toString() ?? '';
      if (nid.isEmpty) continue;
      final occ = summarizeNodeOccupancy(
        node: node,
        allNodes: nodes,
        binBalances: balances,
      );
      final serverEntry = serverHeatmap[nid];
      switch (mode) {
        case VisualHeatmapMode.stockQuantity:
          final q = occ.totalQuantity;
          out[nid] = (
            intensity: (q / math.max(1.0, occ.maxCapacity)).clamp(0.0, 1.0),
            rawLabel: _fmt(q),
          );
        case VisualHeatmapMode.availableCapacity:
          final rem = occ.remainingCapacity;
          final ratio = occ.maxCapacity <= 0
              ? 0.0
              : (rem / occ.maxCapacity).clamp(0.0, 1.0);
          out[nid] = (intensity: ratio, rawLabel: '${_fmt(rem)} free');
        case VisualHeatmapMode.emptyLocations:
          out[nid] = (
            intensity: occ.isEmpty ? 0.9 : 0.08,
            rawLabel: occ.isEmpty ? 'EMPTY' : '${occ.distinctProducts} SKU',
          );
        case VisualHeatmapMode.slowMoving:
          final vel = (serverEntry?['raw_value'] as num?)?.toDouble() ?? 0.0;
          final intensity = occ.isEmpty
              ? 0.05
              : (1.0 - (vel / 50.0).clamp(0.0, 0.95));
          out[nid] = (intensity: intensity, rawLabel: '${_fmt(vel)} /30d');
        default:
          if (serverEntry != null) {
            final i = (serverEntry['intensity_0_1'] as num?)?.toDouble() ?? 0.0;
            final r = serverEntry['raw_value'];
            out[nid] = (intensity: i, rawLabel: r == null ? '-' : '$r');
          } else {
            final ratio = occ.utilizationRatio.clamp(0.0, 1.0);
            out[nid] = (
              intensity: ratio,
              rawLabel: '${occ.utilizationPercent.toStringAsFixed(0)}%',
            );
          }
      }
    }
    return out;
  }

  /// Resolves a scanned barcode or location code locally across nodes & variants.
  static VisualBarcodeLookupResult lookupLocally({
    required String code,
    required List<Map<String, dynamic>> nodes,
    required List<Map<String, dynamic>> balances,
    List<Map<String, dynamic>> unassigned = const [],
  }) {
    final q = code.trim().toLowerCase();
    if (q.isEmpty) {
      return const VisualBarcodeLookupResult(matchType: 'not_found');
    }

    for (final n in nodes) {
      final bc = (n['barcode']?.toString() ?? '').trim().toLowerCase();
      final nc = (n['code']?.toString() ?? '').trim().toLowerCase();
      final cc = (n['canonical_code']?.toString() ?? '').trim().toLowerCase();
      if (bc == q || nc == q || (cc.isNotEmpty && cc == q)) {
        final nid = n['id']?.toString() ?? '';
        final scope = <String>{nid, ...descendantNodeIds(nid, nodes)};
        final items = balances
            .where((b) => scope.contains(b['node_id']?.toString()))
            .toList(growable: false);
        return VisualBarcodeLookupResult(
          matchType: 'location',
          node: n,
          nodeItems: items,
          query: code.trim(),
        );
      }
    }

    String? matchedVariantId;
    for (final b in balances) {
      final sku = (b['sku']?.toString() ?? '').trim().toLowerCase();
      final bc = (b['barcode']?.toString() ?? '').trim().toLowerCase();
      if (sku == q || bc == q) {
        matchedVariantId = b['variant_id']?.toString();
        break;
      }
    }
    if (matchedVariantId == null) {
      for (final u in unassigned) {
        final sku = (u['sku']?.toString() ?? '').trim().toLowerCase();
        final bc = (u['barcode']?.toString() ?? '').trim().toLowerCase();
        if (sku == q || bc == q) {
          matchedVariantId = u['variant_id']?.toString();
          break;
        }
      }
    }
    if (matchedVariantId != null) {
      final locs = balances
          .where((b) => b['variant_id']?.toString() == matchedVariantId)
          .toList(growable: false);
      return VisualBarcodeLookupResult(
        matchType: 'product',
        variantId: matchedVariantId,
        productLocations: locs,
        query: code.trim(),
      );
    }

    return VisualBarcodeLookupResult(
      matchType: 'not_found',
      query: code.trim(),
    );
  }

  /// Generates read-only deterministic recommendations (never silent mutations).
  static List<SmartLocationRecommendation> generateRecommendations({
    required List<Map<String, dynamic>> nodes,
    required List<Map<String, dynamic>> balances,
    required List<Map<String, dynamic>> unassigned,
  }) {
    final recs = <SmartLocationRecommendation>[];
    final leafNodes = nodes
        .where((n) {
          final tier = WarehouseNodeTier.parse(n['node_type']?.toString());
          return tier.isStorageTarget &&
              (n['status']?.toString() ?? 'active') == 'active';
        })
        .toList(growable: false);

    final occupancies = {
      for (final n in leafNodes)
        if (n['id'] != null)
          n['id'].toString(): summarizeNodeOccupancy(
            node: n,
            allNodes: nodes,
            binBalances: balances,
          ),
    };

    // 1. Putaway target for unassigned stock
    for (final u in unassigned.take(3)) {
      final freeQty = (u['unassigned_qty'] as num?)?.toDouble() ?? 0;
      if (freeQty <= 0) continue;
      final vid = u['variant_id']?.toString();
      NodeOccupancySummary? best;
      for (final occ in occupancies.values) {
        if (occ.remainingCapacity >= math.min(freeQty, 1.0)) {
          if (best == null || occ.remainingCapacity > best.remainingCapacity) {
            best = occ;
          }
        }
      }
      if (best != null) {
        recs.add(
          SmartLocationRecommendation(
            id: 'putaway:${vid ?? u['sku']}:${best.nodeId}',
            category: 'putaway',
            title:
                'Put away ${u['product_name']} (${u['sku']}) → ${best.nodeCode}',
            subtitle:
                '${_fmt(freeQty)} unassigned • ${best.nodeCode} has ${_fmt(best.remainingCapacity)} ${best.capacityUnit} capacity free',
            variantId: vid,
            nodeId: best.nodeId,
            suggestedQty: freeQty,
          ),
        );
      }
    }

    // 2. Fragmented SKUs spread across >= 3 bins -> consolidation suggestion
    final byVariant = <String, List<Map<String, dynamic>>>{};
    for (final b in balances) {
      final vid = b['variant_id']?.toString();
      if (vid == null || ((b['quantity'] as num?)?.toDouble() ?? 0) <= 0) {
        continue;
      }
      byVariant.putIfAbsent(vid, () => []).add(b);
    }
    for (final entry in byVariant.entries) {
      if (entry.value.length >= 2) {
        final sorted = [...entry.value]
          ..sort(
            (a, b) => ((b['quantity'] as num?)?.toDouble() ?? 0).compareTo(
              (a['quantity'] as num?)?.toDouble() ?? 0,
            ),
          );
        final primary = sorted.first;
        final smallest = sorted.last;
        final targetOcc = occupancies[primary['node_id']?.toString()];
        final smallQty = (smallest['quantity'] as num?)?.toDouble() ?? 0;
        if (targetOcc != null && targetOcc.remainingCapacity >= smallQty) {
          recs.add(
            SmartLocationRecommendation(
              id: 'consolidate:${entry.key}:${smallest['node_id']}:${primary['node_id']}',
              category: 'consolidate',
              title:
                  'Consolidate ${primary['product_name']} (${primary['sku']})',
              subtitle:
                  'Move ${_fmt(smallQty)} from ${smallest['node_code']} into ${primary['node_code']} (stored across ${sorted.length} bins)',
              variantId: entry.key,
              nodeId: primary['node_id']?.toString(),
              secondaryNodeId: smallest['node_id']?.toString(),
              suggestedQty: smallQty,
            ),
          );
        }
      }
    }

    // 3. Overcrowded & Empty capacity summary
    for (final occ in occupancies.values) {
      if (occ.isOvercrowded || occ.isFull) {
        recs.add(
          SmartLocationRecommendation(
            id: 'overcrowded:${occ.nodeId}',
            category: 'overcrowded',
            title: 'High occupancy in ${occ.nodeCode}',
            subtitle:
                '${_fmt(occ.totalQuantity)} / ${_fmt(occ.maxCapacity)} ${occ.capacityUnit} (${occ.utilizationPercent.toStringAsFixed(0)}%)',
            nodeId: occ.nodeId,
          ),
        );
      } else if (occ.isEmpty) {
        recs.add(
          SmartLocationRecommendation(
            id: 'empty:${occ.nodeId}',
            category: 'empty',
            title: 'Empty ready location: ${occ.nodeCode}',
            subtitle:
                '${occ.tier.displayLabel} has ${_fmt(occ.maxCapacity)} ${occ.capacityUnit} available',
            nodeId: occ.nodeId,
          ),
        );
      }
    }

    return recs;
  }

  static String _fmt(double v) =>
      v % 1 == 0 ? v.toStringAsFixed(0) : v.toStringAsFixed(2);
}

/// Generic immutable snapshot stack powering Undo/Redo in the 2D layout editor.
class LayoutUndoStack<T> {
  final int maxEntries;
  final List<T> _undo = [];
  final List<T> _redo = [];

  LayoutUndoStack({this.maxEntries = 40});

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  int get undoCount => _undo.length;
  int get redoCount => _redo.length;

  void recordBeforeMutation(T snapshot) {
    _undo.add(snapshot);
    if (_undo.length > maxEntries) {
      _undo.removeAt(0);
    }
    _redo.clear();
  }

  T? undo(T currentState) {
    if (_undo.isEmpty) return null;
    _redo.add(currentState);
    return _undo.removeLast();
  }

  T? redo(T currentState) {
    if (_redo.isEmpty) return null;
    _undo.add(currentState);
    return _redo.removeLast();
  }

  void clear() {
    _undo.clear();
    _redo.clear();
  }
}

class _SimpleRect {
  final double left;
  final double top;
  final double right;
  final double bottom;
  const _SimpleRect(this.left, this.top, this.right, this.bottom);

  bool overlaps(_SimpleRect other) {
    if (right <= other.left || other.right <= left) return false;
    if (bottom <= other.top || other.bottom <= top) return false;
    return true;
  }
}
