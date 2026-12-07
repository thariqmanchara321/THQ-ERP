/// Shared permission & role evaluation contract across THQ ERP apps.
///
/// Mirrors PostgreSQL `private.erp_user_is_owner` and
/// `private.erp_has_permission` semantics: owner role grants module-level
/// capability access unless restricted by tenant subscription or module toggles.
class ThqPermissionEvaluator {
  final Set<String> roles;
  final Set<String> permissions;
  final Set<String> enabledModules;
  final Set<String>? entitledModules;
  final Set<String>? deviceAllowedModules;

  const ThqPermissionEvaluator({
    this.roles = const <String>{},
    this.permissions = const <String>{},
    this.enabledModules = const <String>{},
    this.entitledModules,
    this.deviceAllowedModules,
  });

  const ThqPermissionEvaluator.empty()
      : roles = const <String>{},
        permissions = const <String>{},
        enabledModules = const <String>{},
        entitledModules = null,
        deviceAllowedModules = null;

  bool get isOwner => roles.contains('owner') || permissions.contains('*');

  /// Evaluates a single permission key (`owner` satisfies permission checks).
  bool can(String permission) {
    if (permission.isEmpty) return true;
    if (isOwner) return true;
    if (permissions.contains(permission)) return true;
    final dot = permission.indexOf('.');
    if (dot > 0) {
      final prefix = '${permission.substring(0, dot)}.*';
      if (permissions.contains(prefix)) return true;
    }
    return false;
  }

  /// Evaluates whether the session holds at least one of [keys].
  bool canAny(Iterable<String> keys) {
    final list = keys.toList(growable: false);
    if (list.isEmpty) return true;
    if (isOwner) return true;
    return list.any(can);
  }

  /// Evaluates navigation/module gate matching `enabledModules`, subscription
  /// entitlement, role requirements, and permission requirements cleanly.
  bool allowsNode({
    String? moduleKey,
    Iterable<String> requiredRoles = const <String>[],
    Iterable<String> requiredPermissions = const <String>[],
  }) {
    if (moduleKey != null && moduleKey.isNotEmpty) {
      if (enabledModules.isNotEmpty && !enabledModules.contains(moduleKey)) {
        return false;
      }
      if (entitledModules != null &&
          entitledModules!.isNotEmpty &&
          !entitledModules!.contains(moduleKey)) {
        return false;
      }
      if (deviceAllowedModules != null &&
          deviceAllowedModules!.isNotEmpty &&
          !deviceAllowedModules!.contains(moduleKey)) {
        return false;
      }
    }
    if (isOwner) return true;
    final reqRoles = requiredRoles.toList(growable: false);
    if (reqRoles.isNotEmpty && !reqRoles.any(roles.contains)) {
      return false;
    }
    return canAny(requiredPermissions);
  }

  bool get canViewCost => canAny(const ['inventory.view_cost', 'inventory.manage']);
  bool get canViewFinance => canAny(const ['accounting.view', 'accounting.manage']);
  bool get canViewPayroll =>
      canAny(const ['staff.payroll', 'attendance.payroll_transfer', 'attendance.manage']);
  bool get canViewAudit => canAny(const ['audit.view', 'audit.manage']);
  bool get canManageInventory =>
      canAny(const ['inventory.manage', 'inventory.adjust']);
  bool get canViewYard => canAny(const ['material_yard.view', 'material_yard.manage']);
  bool get canApprove => canAny(const ['approvals.decide', 'approvals.manage']);
}
