import 'package:supabase_flutter/supabase_flutter.dart';

class AttendanceService {
  SupabaseClient get _db => Supabase.instance.client;

  Future<Map<String, dynamic>> workspace({
    required String tenantId,
    required String action,
    String? locationId,
    Map<String, dynamic> data = const {},
  }) async {
    final result = await _db.rpc(
      'attendance_workspace_v840',
      params: {
        'p_tenant_id': tenantId,
        'p_action': action,
        'p_data': data,
        'p_location_id': locationId,
      },
    );
    if (result is! Map) throw StateError('Unexpected attendance response.');
    return Map<String, dynamic>.from(result);
  }

  Future<Map<String, dynamic>> devices({
    required String tenantId,
    required String action,
    String? locationId,
    Map<String, dynamic> data = const {},
  }) async {
    final result = await _db.rpc(
      'attendance_device_manage_v840',
      params: {
        'p_tenant_id': tenantId,
        'p_action': action,
        'p_data': data,
        'p_location_id': locationId,
      },
    );
    if (result is! Map) throw StateError('Unexpected kiosk device response.');
    return Map<String, dynamic>.from(result);
  }

  Future<Map<String, dynamic>> closing({
    required String tenantId,
    required String action,
    String? locationId,
    Map<String, dynamic> data = const {},
  }) async {
    final result = await _db.rpc(
      'attendance_period_close_v840',
      params: {
        'p_tenant_id': tenantId,
        'p_action': action,
        'p_data': data,
        'p_location_id': locationId,
      },
    );
    if (result is! Map) throw StateError('Unexpected closing response.');
    return Map<String, dynamic>.from(result);
  }

  Future<Map<String, dynamic>> staffList({
    required String tenantId,
    String? locationId,
  }) => workspace(tenantId: tenantId, action: 'staff_list', locationId: locationId);

  Future<Map<String, dynamic>> dayDetail({
    required String tenantId,
    required String staffId,
    required String workDate,
    String? locationId,
  }) => workspace(
    tenantId: tenantId,
    action: 'day_detail',
    locationId: locationId,
    data: {'staff_id': staffId, 'work_date': workDate},
  );

  Future<Map<String, dynamic>> manualEntry({
    required String tenantId,
    required bool isEdit,
    String? locationId,
    required Map<String, dynamic> payload,
  }) => workspace(
    tenantId: tenantId,
    action: isEdit ? 'manual_edit' : 'manual_entry',
    locationId: locationId,
    data: payload,
  );

  Future<Map<String, dynamic>> manualBulkEntry({
    required String tenantId,
    String? locationId,
    required List<Map<String, dynamic>> entries,
  }) => workspace(
    tenantId: tenantId,
    action: 'manual_bulk_entry',
    locationId: locationId,
    data: {'entries': entries},
  );

  Future<Map<String, dynamic>> breakManage({
    required String tenantId,
    String? locationId,
    required Map<String, dynamic> payload,
  }) => workspace(
    tenantId: tenantId,
    action: 'break_manage',
    locationId: locationId,
    data: payload,
  );

  Future<Map<String, dynamic>> statusOverride({
    required String tenantId,
    String? locationId,
    required Map<String, dynamic> payload,
  }) => workspace(
    tenantId: tenantId,
    action: 'status_override',
    locationId: locationId,
    data: payload,
  );

  Future<Map<String, dynamic>> auditList({
    required String tenantId,
    String? locationId,
    required DateTime from,
    required DateTime to,
    String? staffId,
    String? auditAction,
    int limit = 100,
    int offset = 0,
  }) => workspace(
    tenantId: tenantId,
    action: 'audit_list',
    locationId: locationId,
    data: {
      'from': dateIso(from),
      'to': dateIso(to),
      if (staffId != null && staffId.isNotEmpty) 'staff_id': staffId,
      if (auditAction != null && auditAction.isNotEmpty) 'audit_action': auditAction,
      'limit': limit,
      'offset': offset,
    },
  );

  Future<Map<String, dynamic>> permissionsOverview({
    required String tenantId,
    String? locationId,
  }) => workspace(
    tenantId: tenantId,
    action: 'permissions_overview',
    locationId: locationId,
  );

  static List<Map<String, dynamic>> rows(dynamic value) =>
      (value as List? ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();

  static String dateIso(DateTime dt) =>
      '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

  static String formatMinutes(dynamic value) {
    final mins = value is num ? value.toInt() : int.tryParse('$value') ?? 0;
    final h = mins ~/ 60;
    final m = mins % 60;
    return '${h}h ${m.toString().padLeft(2, '0')}m';
  }

  static String formatTimeLocal(dynamic iso) {
    final raw = iso?.toString() ?? '';
    if (raw.isEmpty) return '--:--';
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) {
      return raw.length >= 16 ? raw.substring(11, 16) : raw;
    }
    final local = parsed.toLocal();
    return '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  }

  /// Combines YYYY-MM-DD and HH:MM into a timezone-aware ISO-8601 timestamp string.
  static String combineDateAndHhMmIso(
    String dateIsoStr,
    String hhMm, {
    bool nextDay = false,
  }) {
    final baseDate = DateTime.parse(dateIsoStr);
    final parts = hhMm.trim().split(':');
    final h = int.parse(parts[0]);
    final m = parts.length > 1 ? int.parse(parts[1]) : 0;
    var dt = DateTime(baseDate.year, baseDate.month, baseDate.day, h, m);
    if (nextDay) dt = dt.add(const Duration(days: 1));
    final offset = dt.timeZoneOffset;
    final sign = offset.isNegative ? '-' : '+';
    final absMins = offset.inMinutes.abs();
    final oh = (absMins ~/ 60).toString().padLeft(2, '0');
    final om = (absMins % 60).toString().padLeft(2, '0');
    final y = dt.year.toString().padLeft(4, '0');
    final mo = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '$y-$mo-${d}T$hh:$mm:00$sign$oh:$om';
  }
}
