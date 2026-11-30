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
}
