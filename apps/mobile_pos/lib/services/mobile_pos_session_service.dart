import 'package:erp_core/erp_core.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/pos_session.dart';
import 'device_installation_service.dart';
import 'mobile_app_log_service.dart';

class MobilePosSessionService {
  SupabaseClient get _supabase => Supabase.instance.client;

  Future<PosSession> load() async {
    final activation = await DeviceInstallationService().readAndVerifyActivation();
    if (activation == null) {
      throw StateError('Mobile POS is not activated.');
    }
    final user = _supabase.auth.currentUser;
    if (user == null) throw StateError('User is not signed in.');

    final membership = await _supabase
        .from('tenant_memberships')
        .select('id')
        .eq('tenant_id', activation.tenantId)
        .eq('user_id', user.id)
        .eq('status', 'active')
        .maybeSingle();
    if (membership == null) {
      throw StateError('You do not have access to this business.');
    }

    MobileAppLogService.activeTenantId = activation.tenantId;

    final heartbeatRaw = await _supabase.rpc(
      'device_heartbeat_v4',
      params: {
        'p_tenant_id': activation.tenantId,
        'p_device_id': activation.deviceId,
        'p_app_key': 'pos',
        'p_platform': ThqPosMobileReleaseContract.platform,
        'p_version': ThqPosMobileReleaseContract.appVersion,
        'p_build': ThqPosMobileReleaseContract.buildNumber,
        'p_metadata': {
          'channel': 'mobile_pos',
          'release': ThqPosMobileReleaseContract.releaseName,
        },
      },
    );
    final release = ThqMobileReleaseStatus.fromMap(
      heartbeatRaw is Map
          ? Map<String, dynamic>.from(heartbeatRaw)
          : const <String, dynamic>{},
    );

    final settings = await _supabase
        .from('tenant_settings')
        .select('currency_code')
        .eq('tenant_id', activation.tenantId)
        .maybeSingle();

    final raw = await _supabase.rpc(
      'mobile_pos_terminal_context_v520',
      params: {
        'p_tenant_id': activation.tenantId,
        'p_device_id': activation.deviceId,
      },
    );
    final map = raw is Map
        ? Map<String, dynamic>.from(raw)
        : <String, dynamic>{};
    final modules = (map['allowed_modules'] as List? ?? const [])
        .map((value) => value.toString().trim().toLowerCase())
        .where((value) => value.isNotEmpty)
        .toSet();

    String logoUrl = '';
    try {
      final v2SettingsRaw = await _supabase.rpc(
        'tenant_settings_v2_get',
        params: {'p_tenant_id': activation.tenantId},
      );
      if (v2SettingsRaw is Map) {
        logoUrl = v2SettingsRaw['business.logo_url']?.toString() ?? '';
      }
    } catch (_) {}

    final roles = <String>{};
    final permissions = <String>{};
    try {
      final ctxRaw = await _supabase.rpc(
        'thq_effective_context_v860',
        params: {
          'p_tenant_id': activation.tenantId,
          'p_location_id': map['location_id']?.toString() ?? activation.locationId,
          'p_app_scope': 'mobile_pos',
        },
      );
      if (ctxRaw is Map) {
        for (final r in (ctxRaw['roles'] as List? ?? const [])) {
          roles.add(r.toString().trim().toLowerCase());
        }
        for (final p in (ctxRaw['permissions'] as List? ?? const [])) {
          permissions.add(p.toString().trim().toLowerCase());
        }
      }
    } catch (_) {}

    return PosSession(
      tenantId: activation.tenantId,
      businessName: activation.tenantName,
      logoUrl: logoUrl,
      deviceId: activation.deviceId,
      deviceCode: map['device_code']?.toString() ?? activation.deviceCode,
      deviceName: map['device_name']?.toString() ?? activation.deviceName,
      locationId: map['location_id']?.toString() ?? activation.locationId,
      locationCode: map['location_code']?.toString() ?? activation.locationCode,
      locationName: map['location_name']?.toString() ?? activation.locationName,
      currencyCode: settings?['currency_code']?.toString() ?? 'INR',
      username: map['username']?.toString() ?? user.email ?? 'User',
      restaurantEnabled: map['restaurant_enabled'] == true,
      allowedModules: Set<String>.unmodifiable(modules),
      roles: Set<String>.unmodifiable(roles),
      permissions: Set<String>.unmodifiable(permissions),
      release: release,
    );
  }
}
