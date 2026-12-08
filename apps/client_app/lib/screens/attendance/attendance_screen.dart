import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'package:thq_ui/thq_ui.dart';

import '../../models/client_session.dart';
import '../../services/attendance_report_service.dart';
import '../../services/attendance_service.dart';
import '../../services/browser_route_helper.dart';
import '../../services/location_scope_service.dart';
import 'attendance_dialogs.dart';
import 'attendance_manual_dialogs.dart';
import 'attendance_scanner_dialog.dart';

class AttendanceScreen extends StatefulWidget {
  final ClientSession session;
  final AttendanceService? service;
  final int initialTab;

  const AttendanceScreen({
    super.key,
    required this.session,
    this.service,
    this.initialTab = 0,
  });

  @override
  State<AttendanceScreen> createState() => _AttendanceScreenState();
}

class _AttendanceScreenState extends State<AttendanceScreen>
    with SingleTickerProviderStateMixin {
  late final AttendanceService _service = widget.service ?? AttendanceService();
  final _reportService = AttendanceReportService();
  late final TabController _tabs;

  DateTime _from = DateTime(DateTime.now().year, DateTime.now().month, 1);
  DateTime _to = DateTime.now();
  String _search = '';
  String _departmentFilter = '';
  String _statusFilter = '';
  String _sourceFilter = '';

  int _registerPage = 0;
  static const int _pageSize = 50;

  // Employee history tab state
  String? _historyStaffId;
  Map<String, dynamic> _historyDetail = const {};
  bool _historyLoading = false;

  // Reports & print tab state
  String _selectedReportKey = AttendanceReportService.catalog.first.key;
  String? _reportStaffId;
  String _reportStatusFilter = '';
  String _reportShiftFilter = '';
  bool _exporting = false;

  // Audit history tab state
  List<Map<String, dynamic>> _auditRows = const [];
  int _auditTotal = 0;
  int _auditPage = 0;
  String _auditActionFilter = '';

  // Permissions overview state
  Set<String> _effectivePermissions = const {};
  List<Map<String, dynamic>> _allPermissions = const [];
  List<Map<String, dynamic>> _rolePermissions = const [];

  bool _loading = true;
  String? _error;

  Map<String, dynamic> _dashboard = const {};
  List<Map<String, dynamic>> _registerRows = const [];
  List<Map<String, dynamic>> _staffList = const [];
  List<Map<String, dynamic>> _shifts = const [];
  List<Map<String, dynamic>> _assignments = const [];
  List<Map<String, dynamic>> _policies = const [];
  List<Map<String, dynamic>> _credentialsStaff = const [];
  List<Map<String, dynamic>> _devices = const [];
  List<Map<String, dynamic>> _corrections = const [];
  List<Map<String, dynamic>> _overtimePending = const [];
  List<Map<String, dynamic>> _leaveTypes = const [];
  List<Map<String, dynamic>> _leaveRequests = const [];
  List<Map<String, dynamic>> _leaveBalances = const [];
  List<Map<String, dynamic>> _holidays = const [];
  List<Map<String, dynamic>> _periods = const [];
  Map<String, dynamic> _reports = const {};

  String get _tenantId => widget.session.business.id;
  String? get _readLoc => LocationScopeService.currentForRead(widget.session);
  String? get _writeLoc =>
      LocationScopeService.currentForCreate(widget.session);

  bool _hasAnyPerm(List<String> keys) =>
      widget.session.hasRole('owner') ||
      keys.any(
        (k) =>
            widget.session.hasPermission(k) ||
            _effectivePermissions.contains(k),
      );

  bool get _canManage => _hasAnyPerm(['attendance.manage']);
  bool get _canManualCreate => _hasAnyPerm([
    'attendance.manual_create',
    'attendance.create',
    'attendance.manage',
  ]);
  bool get _canManualAdjust => _hasAnyPerm([
    'attendance.manual_adjust',
    'attendance.edit',
    'attendance.manage',
  ]);
  bool get _canStatusChange => _hasAnyPerm([
    'attendance.status_change',
    'attendance.manual_adjust',
    'attendance.edit',
    'attendance.manage',
  ]);
  bool get _canBreakManage => _hasAnyPerm([
    'attendance.break_manage',
    'attendance.manual_adjust',
    'attendance.edit',
    'attendance.manage',
  ]);
  bool get _canDevices => _hasAnyPerm([
    'attendance.kiosk_manage',
    'attendance.devices',
    'attendance.manage',
  ]);
  bool get _canApprove => _hasAnyPerm([
    'attendance.correction_approve',
    'attendance.overtime_approve',
    'attendance.approve',
    'attendance.manage',
  ]);
  bool get _canCorrectionSubmit => _hasAnyPerm([
    'attendance.correction_submit',
    'attendance.correction_approve',
    'attendance.manage',
  ]);
  bool get _canCorrectionApprove => _hasAnyPerm([
    'attendance.correction_approve',
    'attendance.approve',
    'attendance.manage',
  ]);
  bool get _canOvertimeApprove => _hasAnyPerm([
    'attendance.overtime_approve',
    'attendance.approve',
    'attendance.manage',
  ]);
  bool get _canLeave => _hasAnyPerm([
    'attendance.leave_manage',
    'attendance.leave',
    'attendance.manage',
  ]);
  bool get _canShiftManage =>
      _hasAnyPerm(['attendance.shift_manage', 'attendance.manage']);
  bool get _canSettingsManage =>
      _hasAnyPerm(['attendance.settings_manage', 'attendance.manage']);
  bool get _canClose => _hasAnyPerm(['attendance.close', 'attendance.manage']);
  bool get _canReopen =>
      _hasAnyPerm(['attendance.reopen', 'attendance.manage']);
  bool get _canPayrollSync => _hasAnyPerm([
    'attendance.payroll_transfer',
    'attendance.payroll_sync',
    'attendance.manage',
  ]);
  bool get _canReportsView => _hasAnyPerm([
    'attendance.reports_view',
    'attendance.view',
    'attendance.manage',
  ]);
  bool get _canReportsExport => _hasAnyPerm([
    'attendance.reports_export',
    'attendance.reports_view',
    'attendance.manage',
  ]);
  bool get _canAuditView =>
      _hasAnyPerm(['attendance.audit_view', 'attendance.manage']);

  void _onTabChanged() {
    if (_tabs.indexIsChanging) return;
    BrowserRouteHelper.syncBrowserUrl('attendance', tabIndex: _tabs.index);
  }

  @override
  void initState() {
    super.initState();
    _tabs = TabController(
      length: 11,
      vsync: this,
      initialIndex: widget.initialTab.clamp(0, 10),
    );
    _tabs.addListener(_onTabChanged);
    LocationScopeService.selectedLocationId.addListener(_loadAll);
    _loadAll();
  }

  @override
  void dispose() {
    _tabs.removeListener(_onTabChanged);
    LocationScopeService.selectedLocationId.removeListener(_loadAll);
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _loadAll() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final fromIso = AttendanceService.dateIso(_from);
      final toIso = AttendanceService.dateIso(_to);
      final results = await Future.wait([
        _service.workspace(
          tenantId: _tenantId,
          action: 'dashboard',
          locationId: _readLoc,
          data: {'from': toIso, 'to': toIso},
        ),
        _service.workspace(
          tenantId: _tenantId,
          action: 'register',
          locationId: _readLoc,
          data: {
            'from': fromIso,
            'to': toIso,
            if (_departmentFilter.isNotEmpty) 'department': _departmentFilter,
            if (_statusFilter.isNotEmpty) 'status': _statusFilter,
            if (_sourceFilter.isNotEmpty) 'source': _sourceFilter,
          },
        ),
        _service.workspace(
          tenantId: _tenantId,
          action: 'shifts_list',
          locationId: _readLoc,
        ),
        _service.workspace(
          tenantId: _tenantId,
          action: 'policies_list',
          locationId: _readLoc,
        ),
        _service.workspace(
          tenantId: _tenantId,
          action: 'credentials_list',
          locationId: _readLoc,
        ),
        _service.devices(
          tenantId: _tenantId,
          action: 'list',
          locationId: _readLoc,
        ),
        _service.workspace(
          tenantId: _tenantId,
          action: 'approvals_list',
          locationId: _readLoc,
        ),
        _service.workspace(
          tenantId: _tenantId,
          action: 'leave_list',
          locationId: _readLoc,
        ),
        _service.workspace(
          tenantId: _tenantId,
          action: 'holidays_list',
          locationId: _readLoc,
        ),
        _service.closing(
          tenantId: _tenantId,
          action: 'list',
          locationId: _readLoc,
        ),
        _canReportsView
            ? _service
                  .workspace(
                    tenantId: _tenantId,
                    action: 'reports',
                    locationId: _readLoc,
                    data: {'from': fromIso, 'to': toIso},
                  )
                  .catchError((_) => <String, dynamic>{})
            : Future<Map<String, dynamic>>.value(const <String, dynamic>{}),
        _service.staffList(tenantId: _tenantId, locationId: _readLoc),
        _canAuditView
            ? _service
                  .auditList(
                    tenantId: _tenantId,
                    locationId: _readLoc,
                    from: _from,
                    to: _to,
                    auditAction: _auditActionFilter,
                    limit: _pageSize,
                    offset: _auditPage * _pageSize,
                  )
                  .catchError((_) => <String, dynamic>{'total': 0, 'rows': []})
            : Future<Map<String, dynamic>>.value(const <String, dynamic>{
                'total': 0,
                'rows': [],
              }),
        _service.permissionsOverview(tenantId: _tenantId, locationId: _readLoc),
      ]);
      if (!mounted) return;
      final staffFromList = AttendanceService.rows(results[11]['staff']);
      final credStaff = AttendanceService.rows(results[4]['staff']);
      final resolvedStaff = staffFromList.isNotEmpty
          ? staffFromList
          : credStaff;
      final effPerms =
          (results[13]['effective_permissions'] as List? ?? const [])
              .map((e) => e.toString())
              .toSet();
      final hadAuditBefore = _canAuditView;
      final hadReportsBefore = _canReportsView;
      setState(() {
        _dashboard = results[0];
        _registerRows = AttendanceService.rows(results[1]['rows']);
        _registerPage = 0;
        _shifts = AttendanceService.rows(results[2]['shifts']);
        _assignments = AttendanceService.rows(results[2]['assignments']);
        _policies = AttendanceService.rows(results[3]['policies']);
        _credentialsStaff = credStaff;
        _staffList = resolvedStaff;
        if (_historyStaffId == null && resolvedStaff.isNotEmpty) {
          _historyStaffId = resolvedStaff.first['id']?.toString();
        }
        _devices = AttendanceService.rows(results[5]['devices']);
        _corrections = AttendanceService.rows(results[6]['corrections']);
        _overtimePending = AttendanceService.rows(
          results[6]['overtime_pending'],
        );
        _leaveTypes = AttendanceService.rows(results[7]['leave_types']);
        _leaveRequests = AttendanceService.rows(results[7]['leave_requests']);
        _leaveBalances = AttendanceService.rows(results[7]['leave_balances']);
        _holidays = AttendanceService.rows(results[8]['holidays']);
        _periods = AttendanceService.rows(results[9]['periods']);
        _reports = results[10];
        _auditRows = AttendanceService.rows(results[12]['rows']);
        _auditTotal =
            (results[12]['total'] as num?)?.toInt() ?? _auditRows.length;
        _effectivePermissions = effPerms;
        _allPermissions = AttendanceService.rows(
          results[13]['all_permissions'],
        );
        _rolePermissions = AttendanceService.rows(results[13]['roles']);
      });
      if (!hadReportsBefore && _canReportsView && mounted) {
        final rep = await _service
            .workspace(
              tenantId: _tenantId,
              action: 'reports',
              locationId: _readLoc,
              data: {'from': fromIso, 'to': toIso},
            )
            .catchError((_) => <String, dynamic>{});
        if (mounted) setState(() => _reports = rep);
      }
      if (!hadAuditBefore && _canAuditView && mounted) {
        final aud = await _service
            .auditList(
              tenantId: _tenantId,
              locationId: _readLoc,
              from: _from,
              to: _to,
              auditAction: _auditActionFilter,
              limit: _pageSize,
              offset: _auditPage * _pageSize,
            )
            .catchError((_) => <String, dynamic>{'total': 0, 'rows': []});
        if (mounted) {
          setState(() {
            _auditRows = AttendanceService.rows(aud['rows']);
            _auditTotal = (aud['total'] as num?)?.toInt() ?? _auditRows.length;
          });
        }
      }
      if (_historyStaffId != null && _tabs.index == 2) {
        await _loadEmployeeHistory();
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadEmployeeHistory() async {
    if (_historyStaffId == null) return;
    setState(() => _historyLoading = true);
    try {
      final res = await _service.workspace(
        tenantId: _tenantId,
        action: 'employee_detail',
        locationId: _readLoc,
        data: {
          'staff_id': _historyStaffId,
          'from': AttendanceService.dateIso(_from),
          'to': AttendanceService.dateIso(_to),
        },
      );
      if (mounted) setState(() => _historyDetail = res);
    } catch (e) {
      if (mounted)
        ThqNotify.error(context, 'History Load Failed', message: '$e');
    } finally {
      if (mounted) setState(() => _historyLoading = false);
    }
  }

  Future<void> _pickDates() async {
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2022),
      lastDate: DateTime(2100),
      initialDateRange: DateTimeRange(start: _from, end: _to),
    );
    if (range == null || !mounted) return;
    setState(() {
      _from = range.start;
      _to = range.end;
    });
    await _loadAll();
  }

  Set<String> get _supportedBranchMethods {
    final methods = <String>{};
    for (final dev in _devices) {
      if (dev['status'] != 'active') continue;
      for (final cap in AttendanceService.rows(dev['capabilities'])) {
        if (cap['enabled'] == true && cap['method'] != null) {
          methods.add(cap['method'].toString());
        }
      }
    }
    return methods;
  }

  String get _currentLocationLabel {
    final locId = _readLoc;
    if (locId == null) return 'All Authorized Branches';
    final locs = LocationScopeService.orderedLocations(widget.session);
    for (final l in locs) {
      if (l.id == locId) return '${l.code} • ${l.name}';
    }
    return 'Selected Branch';
  }

  List<Map<String, dynamic>> get _effectiveStaffPool {
    if (_staffList.isNotEmpty) return _staffList;
    final seen = <String, Map<String, dynamic>>{};
    for (final r in _registerRows) {
      final sid = r['staff_id']?.toString();
      if (sid == null) continue;
      seen[sid] = {
        'id': sid,
        'staff_code': r['staff_code'] ?? '',
        'name': r['staff_name'] ?? '',
        'department': r['department'] ?? '',
        'location_id': r['location_id'],
        'location_name': r['location_name'] ?? '',
        'active': true,
      };
    }
    return seen.values.toList();
  }

  Future<void> _openBadgeLookup({bool initialCameraTab = false}) async {
    final outcome = await showAttendanceScannerDialog(
      context,
      tenantId: _tenantId,
      staffList: _effectiveStaffPool,
      credentialsStaff: _credentialsStaff,
      initialCameraTab: initialCameraTab,
    );
    if (outcome == null || !mounted) return;
    if (outcome.action == AttendanceScannerAction.inspectToday) {
      await showDayInspectorDialog(
        context,
        service: _service,
        session: widget.session,
        staffId: outcome.staffId,
        workDate: AttendanceService.dateIso(DateTime.now()),
        staffList: _effectiveStaffPool,
        shifts: _shifts,
        policies: _policies,
        canCorrect: _canCorrectionSubmit,
        canManualAdjust: _canManualAdjust,
        canBreakManage: _canBreakManage,
        canStatusChange: _canStatusChange,
        onChanged: _loadAll,
      );
    } else if (outcome.action == AttendanceScannerAction.viewHistory) {
      setState(() => _historyStaffId = outcome.staffId);
      _tabs.animateTo(2);
      await _loadEmployeeHistory();
    }
  }

  @override
  Widget build(BuildContext context) {
    final pendingApprovalsCount =
        _corrections.where((c) => c['status'] == 'pending').length +
        _overtimePending.length;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: const [
                  Icon(Icons.fingerprint_rounded, size: 20),
                  SizedBox(width: 8),
                  Text(
                    'Attendance & Workforce',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                ],
              ),
              OutlinedButton.icon(
                onPressed: _loading ? null : _pickDates,
                icon: const Icon(Icons.date_range_outlined, size: 16),
                label: Text(
                  '${AttendanceService.dateIso(_from)} — ${AttendanceService.dateIso(_to)}',
                ),
              ),
              SizedBox(
                width: (MediaQuery.sizeOf(context).width - 28).clamp(
                  160.0,
                  220.0,
                ),
                child: TextField(
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: 'Search employee or code...',
                    prefixIcon: Icon(Icons.search, size: 16),
                  ),
                  onChanged: (v) => setState(() {
                    _search = v.trim().toLowerCase();
                    _registerPage = 0;
                  }),
                ),
              ),
              if (_canManualCreate)
                FilledButton.icon(
                  onPressed: _loading
                      ? null
                      : () => showManualAttendanceDialog(
                          context,
                          service: _service,
                          session: widget.session,
                          staffList: _effectiveStaffPool,
                          shifts: _shifts,
                          policies: _policies,
                          canStatusChange: _canStatusChange,
                          onSaved: _loadAll,
                        ),
                  icon: const Icon(Icons.add_circle_outline, size: 16),
                  label: const Text('Add Manual'),
                ),
              if (_canManualCreate)
                FilledButton.tonalIcon(
                  onPressed: _loading
                      ? null
                      : () => showBulkAttendanceDialog(
                          context,
                          service: _service,
                          session: widget.session,
                          staffList: _effectiveStaffPool,
                          onSaved: _loadAll,
                        ),
                  icon: const Icon(Icons.groups_outlined, size: 16),
                  label: const Text('Bulk Entry'),
                ),
              if (_canManage)
                FilledButton.tonalIcon(
                  onPressed: _loading
                      ? null
                      : () => _runAction('Recalculate Failed', () async {
                          await _service.workspace(
                            tenantId: _tenantId,
                            action: 'recalculate_range',
                            locationId: _readLoc,
                            data: {
                              'from': AttendanceService.dateIso(_from),
                              'to': AttendanceService.dateIso(_to),
                            },
                          );
                          await _loadAll();
                        }, successTitle: 'Attendance recalculated'),
                  icon: const Icon(Icons.calculate_outlined, size: 16),
                  label: const Text('Recalculate'),
                ),
              OutlinedButton.icon(
                onPressed: _loading ? null : _openBadgeLookup,
                icon: const Icon(Icons.qr_code_scanner, size: 16),
                label: const Text('Badge Lookup'),
              ),
              IconButton(
                tooltip: 'Refresh Attendance',
                onPressed: _loading ? null : _loadAll,
                icon: const Icon(Icons.refresh_rounded, size: 20),
              ),
            ],
          ),
        ),
        TabBar(
          controller: _tabs,
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          onTap: (idx) {
            if (idx == 2 && _historyStaffId != null && _historyDetail.isEmpty) {
              _loadEmployeeHistory();
            }
          },
          tabs: [
            const Tab(text: 'Dashboard'),
            const Tab(text: 'Register & Manual'),
            const Tab(text: 'Employee History'),
            const Tab(text: 'Shifts & Breaks'),
            const Tab(text: 'Credentials & Kiosks'),
            Tab(text: 'Approvals ($pendingApprovalsCount)'),
            const Tab(text: 'Leave & Holidays'),
            const Tab(text: 'Policies & Access'),
            const Tab(text: 'Closing & Payroll'),
            const Tab(text: 'Reports & Print'),
            const Tab(text: 'Audit History'),
          ],
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.all(8),
            child: SelectableText(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        Expanded(
          child: _loading && _dashboard.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : TabBarView(
                  controller: _tabs,
                  children: [
                    _buildDashboardTab(),
                    _buildRegisterTab(),
                    _buildEmployeeHistoryTab(),
                    _buildShiftsTab(),
                    _buildCredentialsAndKiosksTab(),
                    _buildApprovalsTab(),
                    _buildLeaveAndHolidaysTab(),
                    _buildPoliciesAndPermissionsTab(),
                    _buildClosingTab(),
                    _buildReportsTab(),
                    _buildAuditTab(),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _kpiTile(String label, dynamic value, Color color) {
    return Container(
      width: 146,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$value',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: Theme.of(context).textTheme.bodySmall,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  Widget _buildDashboardTab() {
    final kpis = Map<String, dynamic>.from(
      _dashboard['kpis'] as Map? ?? const {},
    );
    final scheme = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            _kpiTile(
              'Expected',
              kpis['expected_employees'] ?? 0,
              scheme.primary,
            ),
            _kpiTile('Present', kpis['present'] ?? 0, Colors.green.shade700),
            _kpiTile('Absent', kpis['absent'] ?? 0, Colors.red.shade700),
            _kpiTile('Late', kpis['late'] ?? 0, Colors.orange.shade800),
            _kpiTile('On Leave', kpis['on_leave'] ?? 0, Colors.blue.shade700),
            _kpiTile(
              'Working Now',
              kpis['currently_working'] ?? 0,
              Colors.teal.shade700,
            ),
            _kpiTile('On Break', kpis['on_break'] ?? 0, Colors.amber.shade800),
            _kpiTile('Checked Out', kpis['checked_out'] ?? 0, scheme.secondary),
            _kpiTile(
              'Missing Punches',
              kpis['missing_punches'] ?? 0,
              Colors.deepOrange,
            ),
            _kpiTile(
              'OT Pending',
              kpis['overtime_pending'] ?? 0,
              Colors.purple.shade700,
            ),
            _kpiTile(
              'Manual / Adj',
              kpis['manual_adjusted_today'] ?? 0,
              Colors.cyan.shade800,
            ),
            _kpiTile(
              'Kiosks Online',
              '${kpis['kiosks_online'] ?? 0}/${kpis['kiosks_total'] ?? 0}',
              Colors.indigo.shade700,
            ),
          ],
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            const Text(
              'Today Attendance Snapshot',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            const Spacer(),
            if (_canLeave)
              TextButton.icon(
                onPressed: () => showManagerLeaveApplyDialog(
                  context,
                  service: _service,
                  session: widget.session,
                  staffList: _effectiveStaffPool,
                  leaveTypes: _leaveTypes,
                  onSaved: _loadAll,
                ),
                icon: const Icon(Icons.event_available_outlined, size: 16),
                label: const Text('Enter Leave'),
              ),
            TextButton(
              onPressed: () => _tabs.animateTo(1),
              child: const Text('Open Full Register'),
            ),
          ],
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: 360,
          child: _registerTable(_registerRows.take(50).toList()),
        ),
      ],
    );
  }

  Widget _buildRegisterTab() {
    final filtered = _registerRows.where((r) {
      if (_search.isEmpty) return true;
      return '${r['staff_name']} ${r['staff_code']} ${r['department']} ${r['location_name'] ?? ''}'
          .toLowerCase()
          .contains(_search);
    }).toList();
    final totalPages = (filtered.length / _pageSize).ceil().clamp(1, 9999);
    final safePage = _registerPage.clamp(0, totalPages - 1);
    final pageRows = filtered
        .skip(safePage * _pageSize)
        .take(_pageSize)
        .toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Wrap(
            spacing: 10,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              DropdownButton<String>(
                value: _statusFilter,
                items: const [
                  DropdownMenuItem(value: '', child: Text('All Statuses')),
                  DropdownMenuItem(value: 'present', child: Text('Present')),
                  DropdownMenuItem(value: 'half_day', child: Text('Half Day')),
                  DropdownMenuItem(value: 'absent', child: Text('Absent')),
                  DropdownMenuItem(
                    value: 'missing_punch',
                    child: Text('Missing Punch'),
                  ),
                  DropdownMenuItem(
                    value: 'paid_leave',
                    child: Text('Paid Leave'),
                  ),
                  DropdownMenuItem(
                    value: 'unpaid_leave',
                    child: Text('Unpaid Leave'),
                  ),
                  DropdownMenuItem(value: 'holiday', child: Text('Holiday')),
                  DropdownMenuItem(
                    value: 'weekly_off',
                    child: Text('Weekly Off'),
                  ),
                ],
                onChanged: (v) {
                  setState(() => _statusFilter = v ?? '');
                  _loadAll();
                },
              ),
              DropdownButton<String>(
                value: _sourceFilter,
                items: const [
                  DropdownMenuItem(value: '', child: Text('All Sources')),
                  DropdownMenuItem(value: 'kiosk', child: Text('Kiosk')),
                  DropdownMenuItem(value: 'manual', child: Text('Manual')),
                  DropdownMenuItem(
                    value: 'mixed',
                    child: Text('Mixed (Kiosk+Manual)'),
                  ),
                  DropdownMenuItem(value: 'leave', child: Text('Leave')),
                  DropdownMenuItem(value: 'holiday', child: Text('Holiday')),
                  DropdownMenuItem(
                    value: 'weekly_off',
                    child: Text('Weekly Off'),
                  ),
                ],
                onChanged: (v) {
                  setState(() => _sourceFilter = v ?? '');
                  _loadAll();
                },
              ),
              SizedBox(
                width: (MediaQuery.sizeOf(context).width - 28).clamp(
                  150.0,
                  170.0,
                ),
                child: TextField(
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: 'Department filter',
                  ),
                  onSubmitted: (v) {
                    setState(() => _departmentFilter = v.trim());
                    _loadAll();
                  },
                ),
              ),
              Text(
                '${filtered.length} records (Page ${safePage + 1}/$totalPages)',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (safePage > 0)
                IconButton(
                  icon: const Icon(Icons.chevron_left, size: 18),
                  onPressed: () => setState(() => _registerPage = safePage - 1),
                ),
              if (safePage + 1 < totalPages)
                IconButton(
                  icon: const Icon(Icons.chevron_right, size: 18),
                  onPressed: () => setState(() => _registerPage = safePage + 1),
                ),
            ],
          ),
        ),
        Expanded(child: _registerTable(pageRows)),
      ],
    );
  }

  Widget _registerTable(List<Map<String, dynamic>> rows) {
    return ThqDenseTable(
      columns: const [
        ThqTableColumn(label: 'Date', width: 94),
        ThqTableColumn(label: 'Employee', width: 165),
        ThqTableColumn(label: 'Branch / Shift', width: 135),
        ThqTableColumn(label: 'In / Out', width: 120),
        ThqTableColumn(label: 'Break', width: 68),
        ThqTableColumn(label: 'Net Hrs', width: 76),
        ThqTableColumn(label: 'Late', width: 56),
        ThqTableColumn(label: 'OT', width: 62),
        ThqTableColumn(label: 'Status / Source', width: 130),
        ThqTableColumn(label: 'Actions', width: 185),
      ],
      rows: rows.map((r) {
        final inTime = AttendanceService.formatTimeLocal(r['first_check_in']);
        final outTime = AttendanceService.formatTimeLocal(r['last_check_out']);
        final staffId = r['staff_id'].toString();
        final workDate = r['work_date'].toString();
        final source = r['source_summary']?.toString() ?? 'kiosk';
        final locked = r['is_locked'] == true;
        return ThqTableRow(
          onTap: () => showDayInspectorDialog(
            context,
            service: _service,
            session: widget.session,
            staffId: staffId,
            workDate: workDate,
            staffList: _effectiveStaffPool,
            shifts: _shifts,
            policies: _policies,
            canCorrect: _canCorrectionSubmit,
            canManualAdjust: _canManualAdjust,
            canBreakManage: _canBreakManage,
            canStatusChange: _canStatusChange,
            onChanged: _loadAll,
          ),
          cells: [
            Text('$workDate${locked ? ' 🔒' : ''}'),
            Text(
              '${r['staff_name'] ?? ''} (${r['staff_code'] ?? ''})',
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              '${r['location_name'] ?? '-'} • ${r['shift_name'] ?? 'Default'}',
              overflow: TextOverflow.ellipsis,
            ),
            Text('$inTime → $outTime'),
            Text(AttendanceService.formatMinutes(r['break_minutes'])),
            Text(AttendanceService.formatMinutes(r['net_work_minutes'])),
            Text('${r['late_minutes'] ?? 0}m'),
            Text('${r['approved_overtime_minutes'] ?? 0}m'),
            Text(
              '${r['attendance_status'] ?? ''} ($source)',
              overflow: TextOverflow.ellipsis,
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: const Size(0, 28),
                  ),
                  onPressed: () => showEmployeeAttendanceDetailDialog(
                    context,
                    service: _service,
                    session: widget.session,
                    staffId: staffId,
                    from: _from,
                    to: _to,
                    canCorrect: _canCorrectionSubmit,
                    canManualAdjust: _canManualAdjust,
                    canBreakManage: _canBreakManage,
                    canStatusChange: _canStatusChange,
                    staffList: _effectiveStaffPool,
                    shifts: _shifts,
                    policies: _policies,
                    onChanged: _loadAll,
                  ),
                  child: const Text('Log'),
                ),
                if (!locked && (_canManualAdjust || _canStatusChange))
                  TextButton(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      minimumSize: const Size(0, 28),
                    ),
                    onPressed: () => showDayInspectorDialog(
                      context,
                      service: _service,
                      session: widget.session,
                      staffId: staffId,
                      workDate: workDate,
                      staffList: _effectiveStaffPool,
                      shifts: _shifts,
                      policies: _policies,
                      canCorrect: _canCorrectionSubmit,
                      canManualAdjust: _canManualAdjust,
                      canBreakManage: _canBreakManage,
                      canStatusChange: _canStatusChange,
                      onChanged: _loadAll,
                    ),
                    child: const Text('Edit'),
                  ),
              ],
            ),
          ],
        );
      }).toList(),
      empty: const Center(
        child: Text('No attendance records in selected scope.'),
      ),
    );
  }

  Widget _buildEmployeeHistoryTab() {
    final pool = _effectiveStaffPool;
    final summaries = AttendanceService.rows(_historyDetail['summaries']);
    final events = AttendanceService.rows(_historyDetail['events']);
    final validSelected = pool.any(
      (s) => s['id']?.toString() == _historyStaffId,
    );
    final selectedId = validSelected
        ? _historyStaffId
        : (pool.isNotEmpty ? pool.first['id']?.toString() : null);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(10),
          child: Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 300,
                child: DropdownButtonFormField<String>(
                  initialValue: selectedId,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Select Employee',
                    isDense: true,
                  ),
                  items: pool
                      .map(
                        (s) => DropdownMenuItem<String>(
                          value: s['id']?.toString(),
                          child: Text(
                            '${s['staff_code'] ?? ''} • ${s['name'] ?? ''}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (v) {
                    setState(() => _historyStaffId = v);
                    _loadEmployeeHistory();
                  },
                ),
              ),
              FilledButton.tonalIcon(
                onPressed: selectedId == null || _historyLoading
                    ? null
                    : _loadEmployeeHistory,
                icon: const Icon(Icons.sync, size: 16),
                label: const Text('Load History'),
              ),
              if (_canManualCreate && selectedId != null)
                FilledButton.icon(
                  onPressed: () => showManualAttendanceDialog(
                    context,
                    service: _service,
                    session: widget.session,
                    staffList: pool,
                    shifts: _shifts,
                    policies: _policies,
                    preselectedStaffId: selectedId,
                    canStatusChange: _canStatusChange,
                    onSaved: () async {
                      await _loadAll();
                      await _loadEmployeeHistory();
                    },
                  ),
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('Add Day for Employee'),
                ),
              if (_canReportsExport && selectedId != null)
                OutlinedButton.icon(
                  onPressed: () => _exportSpecificReport(
                    'employee_statement',
                    employeeId: selectedId,
                    format: 'pdf',
                  ),
                  icon: const Icon(Icons.picture_as_pdf_outlined, size: 16),
                  label: const Text('Employee Statement PDF'),
                ),
            ],
          ),
        ),
        if (summaries.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                Chip(
                  visualDensity: VisualDensity.compact,
                  label: Text(
                    'Present: ${summaries.where((s) => s['attendance_status'] == 'present').length}',
                  ),
                ),
                Chip(
                  visualDensity: VisualDensity.compact,
                  label: Text(
                    'Half: ${summaries.where((s) => s['attendance_status'] == 'half_day').length}',
                  ),
                ),
                Chip(
                  visualDensity: VisualDensity.compact,
                  label: Text(
                    'Absent: ${summaries.where((s) => s['attendance_status'] == 'absent').length}',
                  ),
                ),
                Chip(
                  visualDensity: VisualDensity.compact,
                  label: Text(
                    'Work: ${AttendanceService.formatMinutes(summaries.fold<int>(0, (a, s) => a + ((s['net_work_minutes'] as num?)?.toInt() ?? 0)))}',
                  ),
                ),
                Chip(
                  visualDensity: VisualDensity.compact,
                  label: Text(
                    'Payable Days: ${summaries.fold<double>(0, (a, s) => a + ((s['payable_day_fraction'] as num?)?.toDouble() ?? 0)).toStringAsFixed(2)}',
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: _historyLoading
              ? const Center(child: CircularProgressIndicator())
              : DefaultTabController(
                  length: 2,
                  child: Column(
                    children: [
                      const TabBar(
                        tabs: [
                          Tab(text: 'Daily Attendance History'),
                          Tab(text: 'Raw Kiosk & Manual Punches'),
                        ],
                      ),
                      Expanded(
                        child: TabBarView(
                          children: [
                            summaries.isEmpty
                                ? const Center(
                                    child: Text(
                                      'Select an employee and click Load History.',
                                    ),
                                  )
                                : ListView.separated(
                                    itemCount: summaries.length,
                                    separatorBuilder: (_, _) =>
                                        const Divider(height: 1),
                                    itemBuilder: (_, i) {
                                      final s = summaries[i];
                                      return ListTile(
                                        dense: true,
                                        title: Text(
                                          '${s['work_date']} • ${s['attendance_status']} (${s['source_summary'] ?? 'kiosk'}) • ${s['shift_name'] ?? 'Default'}',
                                        ),
                                        subtitle: Text(
                                          'In ${AttendanceService.formatTimeLocal(s['first_check_in'])} Out ${AttendanceService.formatTimeLocal(s['last_check_out'])} • Net ${AttendanceService.formatMinutes(s['net_work_minutes'])} • Break ${AttendanceService.formatMinutes(s['break_minutes'])} • Payable ${s['payable_day_fraction']}d / ${s['payable_hours']}h',
                                        ),
                                        trailing: OutlinedButton(
                                          onPressed: () =>
                                              showDayInspectorDialog(
                                                context,
                                                service: _service,
                                                session: widget.session,
                                                staffId: selectedId!,
                                                workDate: s['work_date']
                                                    .toString(),
                                                staffList: pool,
                                                shifts: _shifts,
                                                policies: _policies,
                                                canCorrect:
                                                    _canApprove || _canManage,
                                                canManualAdjust:
                                                    _canManualAdjust,
                                                canBreakManage: _canBreakManage,
                                                canStatusChange:
                                                    _canStatusChange,
                                                onChanged: () async {
                                                  await _loadAll();
                                                  await _loadEmployeeHistory();
                                                },
                                              ),
                                          child: const Text('Inspect / Edit'),
                                        ),
                                      );
                                    },
                                  ),
                            events.isEmpty
                                ? const Center(
                                    child: Text('No punches recorded.'),
                                  )
                                : ListView.separated(
                                    itemCount: events.length,
                                    separatorBuilder: (_, _) =>
                                        const Divider(height: 1),
                                    itemBuilder: (_, i) {
                                      final e = events[i];
                                      return ListTile(
                                        dense: true,
                                        leading: Icon(
                                          e['is_voided'] == true
                                              ? Icons.cancel_outlined
                                              : Icons.verified_user_outlined,
                                          size: 18,
                                        ),
                                        title: Text(
                                          '${e['event_type']} • ${e['event_timestamp']} • ${e['registration_method']}${e['is_voided'] == true ? ' [VOIDED]' : ''}',
                                        ),
                                        subtitle: Text(
                                          'Device: ${e['device_name'] ?? 'Manual'} • Result: ${e['verification_result']}${e['notes'] != null ? ' • ${e['notes']}' : ''}',
                                        ),
                                      );
                                    },
                                  ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildShiftsTab() {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Row(
          children: [
            const Text(
              'Configured Shifts & Schedules',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            const Spacer(),
            if (_canBreakManage && _effectiveStaffPool.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: OutlinedButton.icon(
                  onPressed: () => showBreakEditorDialog(
                    context,
                    service: _service,
                    session: widget.session,
                    staffId:
                        _historyStaffId ??
                        _effectiveStaffPool.first['id'].toString(),
                    staffName:
                        (_effectiveStaffPool.firstWhere(
                                  (e) =>
                                      e['id']?.toString() ==
                                      (_historyStaffId ??
                                          _effectiveStaffPool.first['id']
                                              .toString()),
                                  orElse: () => _effectiveStaffPool.first,
                                )['name'] ??
                                'Employee')
                            .toString(),
                    workDate: AttendanceService.dateIso(_to),
                    locationId: _writeLoc,
                    onSaved: _loadAll,
                  ),
                  icon: const Icon(Icons.free_breakfast_outlined, size: 16),
                  label: const Text('Manage Day Breaks'),
                ),
              ),
            if (_canShiftManage)
              FilledButton.icon(
                onPressed: _createShiftDialog,
                icon: const Icon(Icons.add, size: 16),
                label: const Text('Add Shift'),
              ),
          ],
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 240,
          child: ThqDenseTable(
            columns: const [
              ThqTableColumn(label: 'Code', width: 90),
              ThqTableColumn(label: 'Name', width: 160),
              ThqTableColumn(label: 'Type', width: 90),
              ThqTableColumn(label: 'Window', width: 130),
              ThqTableColumn(label: 'Full/Half', width: 110),
              ThqTableColumn(label: 'OT After', width: 90),
            ],
            rows: _shifts.map((s) {
              return ThqTableRow(
                cells: [
                  Text('${s['shift_code']}'),
                  Text('${s['name']}'),
                  Text('${s['shift_type']}'),
                  Text('${s['start_time'] ?? 'Flex'} - ${s['end_time'] ?? ''}'),
                  Text('${s['full_day_minutes']}m / ${s['half_day_minutes']}m'),
                  Text('${s['overtime_after_minutes']}m'),
                ],
              );
            }).toList(),
            empty: const Center(child: Text('No shifts configured yet.')),
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            const Text(
              'Shift Assignments (Employee / Department / Branch)',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            const Spacer(),
            if (_canShiftManage && _shifts.isNotEmpty)
              OutlinedButton.icon(
                onPressed: _assignShiftDialog,
                icon: const Icon(Icons.assignment_ind_outlined, size: 16),
                label: const Text('Assign Shift'),
              ),
          ],
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 220,
          child: ThqDenseTable(
            columns: const [
              ThqTableColumn(label: 'Scope', width: 100),
              ThqTableColumn(label: 'Target', width: 180),
              ThqTableColumn(label: 'Shift', width: 160),
              ThqTableColumn(label: 'Effective From', width: 120),
            ],
            rows: _assignments.map((a) {
              final target =
                  a['staff_name'] ??
                  a['department'] ??
                  a['location_name'] ??
                  '-';
              return ThqTableRow(
                cells: [
                  Text('${a['scope_type']}'),
                  Text('$target'),
                  Text('${a['shift_name']}'),
                  Text('${a['effective_from']}'),
                ],
              );
            }).toList(),
            empty: const Center(child: Text('No shift assignments yet.')),
          ),
        ),
      ],
    );
  }

  Widget _buildCredentialsAndKiosksTab() {
    final supported = _supportedBranchMethods;
    final staffRows = _credentialsStaff.where((s) {
      if (_search.isEmpty) return true;
      return '${s['name']} ${s['staff_code']}'.toLowerCase().contains(_search);
    }).toList();

    return DefaultTabController(
      length: 2,
      child: Column(
        children: [
          const TabBar(
            tabs: [
              Tab(text: 'Employee Credentials & Biometrics'),
              Tab(text: 'Registered Android Kiosks'),
            ],
          ),
          Expanded(
            child: TabBarView(
              children: [
                Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(10),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            'Active kiosk hardware methods: ${supported.isEmpty ? "QR & Card (default) — register kiosks to advertise biometric adapters" : supported.join(", ").toUpperCase()}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          if (kIsWeb)
                            Text(
                              '• Browser mode: Camera QR & USB HID Badge Lookup supported; direct NFC/biometric enrollment requires Android Kiosk.',
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurfaceVariant,
                                  ),
                            ),
                          OutlinedButton.icon(
                            onPressed: () =>
                                _openBadgeLookup(initialCameraTab: kIsWeb),
                            icon: const Icon(Icons.qr_code_scanner, size: 16),
                            label: const Text('Lookup Badge (QR / USB)'),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: ListView.separated(
                        padding: const EdgeInsets.all(12),
                        itemCount: staffRows.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 6),
                        itemBuilder: (_, i) {
                          final s = staffRows[i];
                          final creds = AttendanceService.rows(
                            s['credentials'],
                          );
                          final bios = AttendanceService.rows(s['biometrics']);
                          return Card(
                            margin: EdgeInsets.zero,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              child: LayoutBuilder(
                                builder: (ctx, box) {
                                  final compact = box.maxWidth < 720;
                                  final info = Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        '${s['name']} • ${s['staff_code']}',
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        'Active Cards/QR: ${creds.where((c) => c['status'] == 'active').length} • Biometric Enrollments: ${bios.where((b) => b['status'] == 'active').length}',
                                        style: Theme.of(
                                          ctx,
                                        ).textTheme.bodySmall,
                                      ),
                                    ],
                                  );
                                  final actions = Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: [
                                      OutlinedButton(
                                        onPressed: () => _issueCredentialDialog(
                                          s['id'].toString(),
                                          'qr_badge',
                                        ),
                                        child: const Text('Issue QR'),
                                      ),
                                      OutlinedButton(
                                        onPressed: () => _issueCredentialDialog(
                                          s['id'].toString(),
                                          'nfc_card',
                                        ),
                                        child: const Text('Assign Card'),
                                      ),
                                      if (supported.contains('face'))
                                        OutlinedButton(
                                          onPressed: () =>
                                              _enrollBiometricDialog(
                                                s['id'].toString(),
                                                'face',
                                              ),
                                          child: const Text('Enroll Face'),
                                        ),
                                      if (supported.contains('fingerprint'))
                                        OutlinedButton(
                                          onPressed: () =>
                                              _enrollBiometricDialog(
                                                s['id'].toString(),
                                                'fingerprint',
                                              ),
                                          child: const Text('Enroll Finger'),
                                        ),
                                    ],
                                  );
                                  if (!_canManage) return info;
                                  if (compact) {
                                    return Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        info,
                                        const SizedBox(height: 8),
                                        actions,
                                      ],
                                    );
                                  }
                                  return Row(
                                    children: [
                                      Expanded(child: info),
                                      const SizedBox(width: 8),
                                      Flexible(child: actions),
                                    ],
                                  );
                                },
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
                Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(10),
                      child: Row(
                        children: [
                          const Expanded(
                            child: Text(
                              'Registered Android Attendance Kiosks',
                              style: TextStyle(fontWeight: FontWeight.w700),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (_canDevices)
                            FilledButton.icon(
                              onPressed: _registerKioskDialog,
                              icon: const Icon(Icons.tablet_android, size: 16),
                              label: const Text('Register Kiosk'),
                            ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: ThqDenseTable(
                        columns: const [
                          ThqTableColumn(label: 'Code', width: 110),
                          ThqTableColumn(label: 'Kiosk Name', width: 160),
                          ThqTableColumn(label: 'Branch', width: 140),
                          ThqTableColumn(label: 'Status', width: 90),
                          ThqTableColumn(label: 'Version', width: 80),
                          ThqTableColumn(label: 'Last Sync', width: 140),
                          ThqTableColumn(label: 'Actions', width: 180),
                        ],
                        rows: _devices.map((d) {
                          return ThqTableRow(
                            cells: [
                              Text('${d['device_code']}'),
                              Text('${d['device_name']}'),
                              Text('${d['location_name']}'),
                              Text('${d['status']}'),
                              Text('${d['app_version'] ?? '-'}'),
                              Text(
                                '${d['last_sync_at'] ?? 'Never'}',
                                overflow: TextOverflow.ellipsis,
                              ),
                              _canDevices
                                  ? Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        TextButton(
                                          style: TextButton.styleFrom(
                                            visualDensity:
                                                VisualDensity.compact,
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                            ),
                                            minimumSize: const Size(0, 28),
                                          ),
                                          onPressed: () => _runAction(
                                            'Activation Failed',
                                            () async {
                                              final res = await _service
                                                  .devices(
                                                    tenantId: _tenantId,
                                                    action: 'issue_activation',
                                                    data: {
                                                      'device_id': d['id'],
                                                    },
                                                  );
                                              if (!mounted) return;
                                              await showActivationCodeDialog(
                                                context,
                                                activationResult: res,
                                              );
                                              await _loadAll();
                                            },
                                          ),
                                          child: const Text('Activate Code'),
                                        ),
                                        if (d['status'] != 'revoked')
                                          TextButton(
                                            style: TextButton.styleFrom(
                                              visualDensity:
                                                  VisualDensity.compact,
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 6,
                                                  ),
                                              minimumSize: const Size(0, 28),
                                            ),
                                            onPressed: () => _runAction(
                                              'Revoke Failed',
                                              () async {
                                                await _service.devices(
                                                  tenantId: _tenantId,
                                                  action: 'revoke',
                                                  data: {
                                                    'device_id': d['id'],
                                                    'reason':
                                                        'Revoked by manager',
                                                  },
                                                );
                                                await _loadAll();
                                              },
                                              successTitle: 'Device revoked',
                                            ),
                                            child: const Text('Revoke'),
                                          ),
                                      ],
                                    )
                                  : const Text('-'),
                            ],
                          );
                        }).toList(),
                        empty: const Center(
                          child: Text('No attendance kiosks registered yet.'),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildApprovalsTab() {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        const Text(
          'Correction & Missing-Punch Requests',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        if (_corrections.isEmpty)
          const Text('No correction requests.')
        else
          ..._corrections.map((c) {
            final pending = c['status'] == 'pending';
            return Card(
              child: ListTile(
                dense: true,
                title: Text(
                  '${c['staff_name']} • ${c['work_date']} • ${c['request_kind']} (${c['status']})',
                ),
                subtitle: Text(
                  'Reason: ${c['reason']} • Branch: ${c['location_name'] ?? ''}',
                ),
                trailing: pending && _canCorrectionApprove
                    ? Wrap(
                        spacing: 6,
                        children: [
                          FilledButton(
                            onPressed: () => _runAction(
                              'Correction Decision Failed',
                              () async {
                                await _service.workspace(
                                  tenantId: _tenantId,
                                  action: 'correction_decide',
                                  data: {'id': c['id'], 'approve': true},
                                );
                                await _loadAll();
                              },
                              successTitle: 'Correction approved',
                            ),
                            child: const Text('Approve'),
                          ),
                          OutlinedButton(
                            onPressed: () => _runAction(
                              'Correction Decision Failed',
                              () async {
                                await _service.workspace(
                                  tenantId: _tenantId,
                                  action: 'correction_decide',
                                  data: {'id': c['id'], 'approve': false},
                                );
                                await _loadAll();
                              },
                              successTitle: 'Correction rejected',
                            ),
                            child: const Text('Reject'),
                          ),
                        ],
                      )
                    : null,
              ),
            );
          }),
        const SizedBox(height: 16),
        const Text(
          'Overtime Pending Manager Approval',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        if (_overtimePending.isEmpty)
          const Text('No pending overtime entries.')
        else
          ..._overtimePending.map((o) {
            return Card(
              child: ListTile(
                dense: true,
                title: Text(
                  '${o['staff_name']} • ${o['work_date']} • Eligible OT: ${o['eligible_overtime_minutes']} mins',
                ),
                subtitle: Text('Branch: ${o['location_name'] ?? ''}'),
                trailing: _canOvertimeApprove
                    ? Wrap(
                        spacing: 6,
                        children: [
                          FilledButton(
                            onPressed: () => _runAction(
                              'Overtime Decision Failed',
                              () async {
                                await _service.workspace(
                                  tenantId: _tenantId,
                                  action: 'overtime_decide',
                                  data: {
                                    'id': o['id'],
                                    'approve': true,
                                    'approved_minutes':
                                        o['eligible_overtime_minutes'],
                                  },
                                );
                                await _loadAll();
                              },
                              successTitle: 'Overtime approved',
                            ),
                            child: const Text('Approve OT'),
                          ),
                          OutlinedButton(
                            onPressed: () => _runAction(
                              'Overtime Decision Failed',
                              () async {
                                await _service.workspace(
                                  tenantId: _tenantId,
                                  action: 'overtime_decide',
                                  data: {'id': o['id'], 'approve': false},
                                );
                                await _loadAll();
                              },
                              successTitle: 'Overtime rejected',
                            ),
                            child: const Text('Reject'),
                          ),
                        ],
                      )
                    : null,
              ),
            );
          }),
      ],
    );
  }

  Widget _buildLeaveAndHolidaysTab() {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Text(
              'Leave Types & Balances',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            if (_canLeave)
              FilledButton.icon(
                onPressed: () => showManagerLeaveApplyDialog(
                  context,
                  service: _service,
                  session: widget.session,
                  staffList: _effectiveStaffPool,
                  leaveTypes: _leaveTypes,
                  onSaved: _loadAll,
                ),
                icon: const Icon(Icons.event_available, size: 16),
                label: const Text('Enter Leave'),
              ),
            if (_canSettingsManage)
              OutlinedButton.icon(
                onPressed: _createLeaveTypeDialog,
                icon: const Icon(Icons.add, size: 16),
                label: const Text('Add Leave Type'),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          children: _leaveTypes
              .map(
                (lt) => Chip(
                  label: Text(
                    '${lt['name']} (${lt['is_paid'] == true ? 'Paid' : 'Unpaid'} • ${lt['annual_allowance']}d)',
                  ),
                ),
              )
              .toList(),
        ),
        const SizedBox(height: 12),
        const Text(
          'Leave Requests',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        ..._leaveRequests.map((lr) {
          final pending = lr['status'] == 'pending';
          return Card(
            child: ListTile(
              dense: true,
              title: Text(
                '${lr['staff_name']} • ${lr['leave_type_name']} (${lr['from_date']} → ${lr['to_date']}) [${lr['status']}]',
              ),
              subtitle: Text('${lr['total_days']} day(s) • ${lr['reason']}'),
              trailing: pending && _canLeave
                  ? Wrap(
                      spacing: 6,
                      children: [
                        FilledButton(
                          onPressed: () => _runAction(
                            'Leave Decision Failed',
                            () async {
                              await _service.workspace(
                                tenantId: _tenantId,
                                action: 'leave_decide',
                                data: {'id': lr['id'], 'approve': true},
                              );
                              await _loadAll();
                            },
                            successTitle: 'Leave approved',
                          ),
                          child: const Text('Approve'),
                        ),
                        OutlinedButton(
                          onPressed: () => _runAction(
                            'Leave Decision Failed',
                            () async {
                              await _service.workspace(
                                tenantId: _tenantId,
                                action: 'leave_decide',
                                data: {'id': lr['id'], 'approve': false},
                              );
                              await _loadAll();
                            },
                            successTitle: 'Leave rejected',
                          ),
                          child: const Text('Reject'),
                        ),
                      ],
                    )
                  : null,
            ),
          );
        }),
        const SizedBox(height: 12),
        Text(
          'Leave Balances (${_leaveBalances.length})',
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            const Text(
              'Holidays Calendar',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            const Spacer(),
            if (_canSettingsManage)
              OutlinedButton.icon(
                onPressed: _createHolidayDialog,
                icon: const Icon(Icons.event, size: 16),
                label: const Text('Add Holiday'),
              ),
          ],
        ),
        ..._holidays.map(
          (h) => ListTile(
            dense: true,
            title: Text('${h['holiday_date']} • ${h['name']}'),
            subtitle: Text(
              '${h['holiday_type']} • ${h['location_name'] ?? 'All Branches'}',
            ),
            trailing: _canSettingsManage
                ? IconButton(
                    tooltip: 'Delete Holiday',
                    icon: const Icon(Icons.delete_outline, size: 18),
                    onPressed: () =>
                        _runAction('Delete Holiday Failed', () async {
                          await _service.workspace(
                            tenantId: _tenantId,
                            action: 'holiday_delete',
                            locationId: _writeLoc,
                            data: {'id': h['id']},
                          );
                          await _loadAll();
                        }, successTitle: 'Holiday removed'),
                  )
                : null,
          ),
        ),
      ],
    );
  }

  Widget _buildPoliciesAndPermissionsTab() {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Row(
          children: [
            const Text(
              'Attendance Policies',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            const Spacer(),
            if (_canSettingsManage)
              FilledButton.icon(
                onPressed: _createPolicyDialog,
                icon: const Icon(Icons.add, size: 16),
                label: const Text('Configure Policy'),
              ),
          ],
        ),
        const SizedBox(height: 8),
        ..._policies.map(
          (p) => Card(
            child: ListTile(
              title: Text(
                '${p['policy_name']} (v${p['version']})${p['is_default'] == true ? ' • Default' : ''}',
              ),
              subtitle: Text(
                'Kiosk-only: ${p['kiosk_only_punching']} • Grace Late/Early: ${p['grace_late_minutes']}/${p['grace_early_minutes']}m • Half/Full: ${p['half_day_threshold_minutes']}/${p['full_day_threshold_minutes']}m • OT After: ${p['overtime_threshold_minutes']}m (Approval Req: ${p['overtime_requires_approval']})',
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),
        const Text(
          'Your Effective Attendance Permissions',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 6),
        if (_effectivePermissions.isEmpty && _allPermissions.isEmpty)
          const Text(
            'Role permissions follow business owner & assigned role rules.',
          )
        else
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: _allPermissions.map((p) {
              final key = p['key']?.toString() ?? '';
              final active =
                  widget.session.hasRole('owner') ||
                  _effectivePermissions.contains(key);
              return Chip(
                avatar: Icon(
                  active ? Icons.check_circle_outline : Icons.lock_outline,
                  size: 16,
                  color: active ? Colors.green : Colors.grey,
                ),
                label: Text('${p['name'] ?? key} ($key)'),
              );
            }).toList(),
          ),
        if (_rolePermissions.isNotEmpty) ...[
          const SizedBox(height: 16),
          const Text(
            'Role Permission Governance Matrix',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          ..._rolePermissions.map((r) {
            final perms = (r['permissions'] as List? ?? const [])
                .map((e) => e.toString())
                .toList();
            return Card(
              child: ListTile(
                dense: true,
                title: Text('${r['role_name']} (${r['role_key']})'),
                subtitle: Text(
                  perms.isEmpty
                      ? 'No attendance permissions assigned'
                      : perms.join(', '),
                ),
              ),
            );
          }),
        ],
      ],
    );
  }

  Widget _buildClosingTab() {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Row(
          children: [
            const Text(
              'Attendance Closing & Payroll Integration',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            const Spacer(),
            if (_canClose)
              FilledButton.icon(
                onPressed: () => _runAction('Period Review Failed', () async {
                  await _service.closing(
                    tenantId: _tenantId,
                    action: 'create_or_review',
                    locationId: _readLoc,
                    data: {
                      'period_from': AttendanceService.dateIso(_from),
                      'period_to': AttendanceService.dateIso(_to),
                    },
                  );
                  await _loadAll();
                }),
                icon: const Icon(Icons.fact_check_outlined, size: 16),
                label: const Text('Review Current Period'),
              ),
          ],
        ),
        const SizedBox(height: 8),
        ..._periods.map((p) {
          final status = p['status']?.toString() ?? 'open';
          final entries = AttendanceService.rows(p['entries']);
          return Card(
            child: ExpansionTile(
              title: Text(
                '${p['period_from']} → ${p['period_to']} • ${p['location_name'] ?? 'All Branches'} [$status]',
              ),
              subtitle: Text('${entries.length} employee entries'),
              trailing: Wrap(
                spacing: 6,
                children: [
                  if (_canClose &&
                      (status == 'under_review' || status == 'reopened'))
                    FilledButton(
                      onPressed: () async {
                        try {
                          await _service.closing(
                            tenantId: _tenantId,
                            action: 'finalize',
                            data: {'period_id': p['id']},
                          );
                          await _loadAll();
                        } catch (e) {
                          if (mounted) {
                            ThqNotify.error(
                              context,
                              'Cannot Finalize',
                              message: '$e',
                            );
                          }
                        }
                      },
                      child: const Text('Finalize'),
                    ),
                  if (_canPayrollSync && status == 'finalized')
                    FilledButton.tonal(
                      onPressed: () async {
                        try {
                          final res = await _service.closing(
                            tenantId: _tenantId,
                            action: 'transfer_to_payroll',
                            data: {'period_id': p['id']},
                          );
                          if (mounted) {
                            ThqNotify.success(
                              context,
                              'Payroll Transferred',
                              message:
                                  'Transferred ${res['transferred']} payroll record(s).',
                            );
                          }
                          await _loadAll();
                        } catch (e) {
                          if (mounted) {
                            ThqNotify.error(
                              context,
                              'Transfer Failed',
                              message: '$e',
                            );
                          }
                        }
                      },
                      child: const Text('Transfer to Payroll'),
                    ),
                  if (_canReopen && status == 'finalized')
                    OutlinedButton(
                      onPressed: () => _reopenPeriodDialog(p['id'].toString()),
                      child: const Text('Reopen'),
                    ),
                ],
              ),
              children: [
                ...entries.map(
                  (e) => ListTile(
                    dense: true,
                    title: Text('${e['staff_name']} (${e['wage_basis']})'),
                    subtitle: Text(
                      'Payable Days: ${e['payable_days']} • Reg Hrs: ${e['regular_hours']} • OT Hrs: ${e['approved_overtime_hours']} • Base: ${e['computed_base_amount']} + OT: ${e['computed_overtime_amount']}',
                    ),
                    trailing: Text('${e['transfer_status']}'),
                  ),
                ),
              ],
            ),
          );
        }),
      ],
    );
  }

  Future<void> _reopenPeriodDialog(String periodId) async {
    final reasonCtrl = TextEditingController();
    String? error;
    await showThqDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Reopen Finalized Period'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Reopening unlocks finalized attendance records for audited adjustments. An audit log entry will be created.',
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: reasonCtrl,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Mandatory Reopen Reason *',
                  ),
                ),
                if (error != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    error!,
                    style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                final reason = reasonCtrl.text.trim();
                if (reason.isEmpty) {
                  setLocal(() => error = 'Reopen reason is required.');
                  return;
                }
                await _runAction('Reopen Failed', () async {
                  await _service.closing(
                    tenantId: _tenantId,
                    action: 'reopen',
                    data: {'period_id': periodId, 'reason': reason},
                  );
                  if (ctx.mounted) Navigator.pop(ctx);
                  await _loadAll();
                }, successTitle: 'Period reopened');
              },
              child: const Text('Confirm Reopen'),
            ),
          ],
        ),
      ),
    );
    reasonCtrl.dispose();
  }

  AttendanceReportResult _buildCurrentReport({
    String? overrideKey,
    String? overrideEmployeeId,
  }) {
    final empId = overrideEmployeeId ?? _reportStaffId;
    String? empLabel;
    if (empId != null) {
      for (final s in _effectiveStaffPool) {
        if (s['id']?.toString() == empId) {
          empLabel = '${s['staff_code'] ?? ''} ${s['name'] ?? ''}'.trim();
          break;
        }
      }
    }
    return _reportService.buildReport(
      reportKey: overrideKey ?? _selectedReportKey,
      businessName: widget.session.business.name,
      locationLabel: _currentLocationLabel,
      from: _from,
      to: _to,
      reportsData: _reports,
      registerRows: _registerRows,
      corrections: _corrections,
      overtimePending: _overtimePending,
      leaveRequests: _leaveRequests,
      holidays: _holidays,
      devices: _devices,
      periods: _periods,
      employeeId: empId,
      employeeLabel: empLabel,
      statusFilter: _reportStatusFilter,
      shiftFilter: _reportShiftFilter,
      search: _search,
    );
  }

  Future<void> _exportSpecificReport(
    String reportKey, {
    String? employeeId,
    required String format,
  }) async {
    setState(() => _exporting = true);
    try {
      final result = _buildCurrentReport(
        overrideKey: reportKey,
        overrideEmployeeId: employeeId,
      );
      switch (format) {
        case 'csv':
          await _reportService.exportCsv(result);
        case 'xlsx':
          await _reportService.exportExcel(result);
        case 'pdf':
          await _reportService.exportPdf(result);
        case 'preview':
          final bytes = await _reportService.buildPdfBytes(result);
          if (!mounted) return;
          await showThqDialog<void>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: Row(
                children: [
                  const Icon(Icons.picture_as_pdf_outlined, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${result.spec.title} • A4 Preview',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              content: SizedBox(
                width: (MediaQuery.sizeOf(ctx).width - 48).clamp(260.0, 860.0),
                height: (MediaQuery.sizeOf(ctx).height - 120).clamp(
                  260.0,
                  620.0,
                ),
                child: PdfPreview(
                  build: (_) async => bytes,
                  initialPageFormat: PdfPageFormat.a4,
                  canChangeOrientation: false,
                  canChangePageFormat: false,
                  canDebug: false,
                  pdfFileName:
                      '${result.spec.key}_${result.periodLabel.replaceAll(' ', '_')}.pdf',
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Close'),
                ),
              ],
            ),
          );
        case 'print':
          await _reportService.printA4(result);
      }
      if (mounted && format != 'print' && format != 'preview') {
        ThqNotify.success(
          context,
          'Export Ready',
          message: '${result.spec.title} ($format)',
        );
      }
    } catch (e) {
      if (mounted) ThqNotify.error(context, 'Export Failed', message: '$e');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Widget _buildReportsTab() {
    if (!_canReportsView) {
      return const Center(
        child: Text('You do not have permission to view attendance reports.'),
      );
    }
    final result = _buildCurrentReport();
    final pool = _effectiveStaffPool;
    final shiftNames = _shifts
        .map((s) => s['name']?.toString() ?? '')
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: (MediaQuery.sizeOf(context).width - 28).clamp(
                  180.0,
                  280.0,
                ),
                child: DropdownButtonFormField<String>(
                  initialValue: _selectedReportKey,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Attendance Report (20 Standard)',
                    isDense: true,
                  ),
                  items: AttendanceReportService.catalog
                      .map(
                        (s) => DropdownMenuItem(
                          value: s.key,
                          child: Text(
                            '${s.category}: ${s.title}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setState(() => _selectedReportKey = v);
                  },
                ),
              ),
              SizedBox(
                width: (MediaQuery.sizeOf(context).width - 28).clamp(
                  160.0,
                  200.0,
                ),
                child: DropdownButtonFormField<String?>(
                  initialValue:
                      pool.any((s) => s['id']?.toString() == _reportStaffId)
                      ? _reportStaffId
                      : null,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Employee',
                    isDense: true,
                  ),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('All Employees'),
                    ),
                    ...pool.map(
                      (s) => DropdownMenuItem<String?>(
                        value: s['id']?.toString(),
                        child: Text(
                          '${s['staff_code'] ?? ''} • ${s['name'] ?? ''}',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ],
                  onChanged: (v) => setState(() => _reportStaffId = v),
                ),
              ),
              DropdownButton<String>(
                value: _reportStatusFilter,
                items: const [
                  DropdownMenuItem(value: '', child: Text('All Statuses')),
                  DropdownMenuItem(value: 'present', child: Text('Present')),
                  DropdownMenuItem(value: 'half_day', child: Text('Half Day')),
                  DropdownMenuItem(value: 'absent', child: Text('Absent')),
                  DropdownMenuItem(
                    value: 'missing_punch',
                    child: Text('Missing Punch'),
                  ),
                  DropdownMenuItem(
                    value: 'paid_leave',
                    child: Text('Paid Leave'),
                  ),
                ],
                onChanged: (v) => setState(() => _reportStatusFilter = v ?? ''),
              ),
              if (shiftNames.isNotEmpty)
                DropdownButton<String>(
                  value: shiftNames.contains(_reportShiftFilter)
                      ? _reportShiftFilter
                      : '',
                  items: [
                    const DropdownMenuItem(
                      value: '',
                      child: Text('All Shifts'),
                    ),
                    ...shiftNames.map(
                      (n) => DropdownMenuItem(value: n, child: Text(n)),
                    ),
                  ],
                  onChanged: (v) =>
                      setState(() => _reportShiftFilter = v ?? ''),
                ),
              if (_canReportsExport) ...[
                OutlinedButton.icon(
                  onPressed: _exporting
                      ? null
                      : () => _exportSpecificReport(
                          _selectedReportKey,
                          format: 'csv',
                        ),
                  icon: const Icon(Icons.description_outlined, size: 16),
                  label: const Text('Export CSV'),
                ),
                OutlinedButton.icon(
                  onPressed: _exporting
                      ? null
                      : () => _exportSpecificReport(
                          _selectedReportKey,
                          format: 'xlsx',
                        ),
                  icon: const Icon(Icons.table_view_outlined, size: 16),
                  label: const Text('Export Excel'),
                ),
                OutlinedButton.icon(
                  onPressed: _exporting
                      ? null
                      : () => _exportSpecificReport(
                          _selectedReportKey,
                          format: 'pdf',
                        ),
                  icon: const Icon(Icons.picture_as_pdf_outlined, size: 16),
                  label: const Text('Export PDF'),
                ),
                OutlinedButton.icon(
                  onPressed: _exporting
                      ? null
                      : () => _exportSpecificReport(
                          _selectedReportKey,
                          format: 'preview',
                        ),
                  icon: const Icon(Icons.preview_outlined, size: 16),
                  label: const Text('Preview A4'),
                ),
                FilledButton.tonalIcon(
                  onPressed: _exporting
                      ? null
                      : () => _exportSpecificReport(
                          _selectedReportKey,
                          format: 'print',
                        ),
                  icon: const Icon(Icons.print_outlined, size: 16),
                  label: const Text('Print A4'),
                ),
              ],
            ],
          ),
        ),
        if (result.totals.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                children: result.totals.entries
                    .map(
                      (e) => Chip(
                        label: Text('${e.key}: ${e.value}'),
                        visualDensity: VisualDensity.compact,
                      ),
                    )
                    .toList(),
              ),
            ),
          ),
        Expanded(
          child: ThqDenseTable(
            columns: result.columns
                .map((c) => ThqTableColumn(label: c.label, width: c.width))
                .toList(),
            rows: result.rows
                .map(
                  (r) => ThqTableRow(
                    cells: result.columns
                        .map(
                          (c) => Text(
                            '${r[c.key] ?? ''}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        )
                        .toList(),
                  ),
                )
                .toList(),
            empty: Center(child: Text('No rows for ${result.spec.title}.')),
          ),
        ),
      ],
    );
  }

  Widget _buildAuditTab() {
    if (!_canAuditView) {
      return const Center(
        child: Text(
          'You do not have permission to view attendance audit history.',
        ),
      );
    }
    final totalPages = (_auditTotal / _pageSize).ceil().clamp(1, 9999);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Wrap(
            spacing: 10,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text(
                'Attendance Audit & Modification Trail',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              DropdownButton<String>(
                value: _auditActionFilter,
                items: const [
                  DropdownMenuItem(value: '', child: Text('All Actions')),
                  DropdownMenuItem(
                    value: 'attendance.manual_entry',
                    child: Text('Manual Entry'),
                  ),
                  DropdownMenuItem(
                    value: 'attendance.manual_edit',
                    child: Text('Manual Edit'),
                  ),
                  DropdownMenuItem(
                    value: 'attendance.break_manage',
                    child: Text('Break Adjust'),
                  ),
                  DropdownMenuItem(
                    value: 'attendance.status_override',
                    child: Text('Status Override'),
                  ),
                  DropdownMenuItem(
                    value: 'correction.decide',
                    child: Text('Correction Decision'),
                  ),
                  DropdownMenuItem(
                    value: 'overtime.decide',
                    child: Text('Overtime Decision'),
                  ),
                  DropdownMenuItem(
                    value: 'leave.apply',
                    child: Text('Leave Apply'),
                  ),
                  DropdownMenuItem(
                    value: 'period.finalize',
                    child: Text('Period Finalize'),
                  ),
                  DropdownMenuItem(
                    value: 'period.reopen',
                    child: Text('Period Reopen'),
                  ),
                ],
                onChanged: (v) {
                  setState(() {
                    _auditActionFilter = v ?? '';
                    _auditPage = 0;
                  });
                  _loadAll();
                },
              ),
              Text('Total: $_auditTotal (Page ${_auditPage + 1}/$totalPages)'),
              if (_auditPage > 0)
                IconButton(
                  icon: const Icon(Icons.chevron_left, size: 18),
                  onPressed: () {
                    setState(() => _auditPage--);
                    _loadAll();
                  },
                ),
              if (_auditPage + 1 < totalPages)
                IconButton(
                  icon: const Icon(Icons.chevron_right, size: 18),
                  onPressed: () {
                    setState(() => _auditPage++);
                    _loadAll();
                  },
                ),
            ],
          ),
        ),
        Expanded(
          child: ThqDenseTable(
            columns: const [
              ThqTableColumn(label: 'Timestamp', width: 165),
              ThqTableColumn(label: 'Action', width: 170),
              ThqTableColumn(label: 'Employee', width: 170),
              ThqTableColumn(label: 'Branch', width: 130),
              ThqTableColumn(label: 'Entity', width: 150),
              ThqTableColumn(label: 'Details', width: 110),
            ],
            rows: _auditRows.map((a) {
              return ThqTableRow(
                cells: [
                  Text(
                    '${a['created_at'] ?? ''}',
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text('${a['action'] ?? ''}'),
                  Text(
                    '${a['staff_name'] ?? '-'} ${a['staff_code'] != null ? '(${a['staff_code']})' : ''}',
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text('${a['location_name'] ?? 'All'}'),
                  Text('${a['entity_type'] ?? ''}'),
                  TextButton(
                    onPressed: () => showThqDialog<void>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: Text('Audit Details • ${a['action']}'),
                        content: SizedBox(
                          width: 560,
                          child: SingleChildScrollView(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SelectableText('Actor ID: ${a['actor_id']}'),
                                const SizedBox(height: 8),
                                const Text(
                                  'Before State:',
                                  style: TextStyle(fontWeight: FontWeight.w700),
                                ),
                                SelectableText(
                                  '${a['before_state'] ?? 'None'}',
                                ),
                                const SizedBox(height: 8),
                                const Text(
                                  'After State:',
                                  style: TextStyle(fontWeight: FontWeight.w700),
                                ),
                                SelectableText('${a['after_state'] ?? 'None'}'),
                              ],
                            ),
                          ),
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx),
                            child: const Text('Close'),
                          ),
                        ],
                      ),
                    ),
                    child: const Text('View Diff'),
                  ),
                ],
              );
            }).toList(),
            empty: const Center(
              child: Text('No audit entries in selected range.'),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _runAction(
    String errorTitle,
    Future<void> Function() action, {
    String? successTitle,
    String? successMessage,
  }) async {
    try {
      await action();
      if (mounted && successTitle != null) {
        ThqNotify.success(context, successTitle, message: successMessage);
      }
    } catch (e) {
      if (mounted) ThqNotify.error(context, errorTitle, message: '$e');
    }
  }

  Future<void> _createShiftDialog() async {
    final codeCtrl = TextEditingController(text: 'GEN');
    final nameCtrl = TextEditingController(text: 'General Shift');
    var shiftType = 'general';
    final startCtrl = TextEditingController(text: '09:00');
    final endCtrl = TextEditingController(text: '18:00');
    var crossesMidnight = false;

    await showThqDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Create Shift'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: codeCtrl,
                  decoration: const InputDecoration(labelText: 'Shift Code *'),
                ),
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: 'Shift Name *'),
                ),
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: shiftType,
                  decoration: const InputDecoration(labelText: 'Shift Type'),
                  items: const [
                    DropdownMenuItem(value: 'general', child: Text('General')),
                    DropdownMenuItem(value: 'morning', child: Text('Morning')),
                    DropdownMenuItem(value: 'evening', child: Text('Evening')),
                    DropdownMenuItem(
                      value: 'night',
                      child: Text('Night / Overnight'),
                    ),
                    DropdownMenuItem(
                      value: 'flexible',
                      child: Text('Flexible'),
                    ),
                    DropdownMenuItem(
                      value: 'split',
                      child: Text('Split Shift'),
                    ),
                    DropdownMenuItem(
                      value: 'rotational',
                      child: Text('Rotational'),
                    ),
                  ],
                  onChanged: (v) => setLocal(() => shiftType = v ?? 'general'),
                ),
                TextField(
                  controller: startCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Start Time (HH:MM)',
                  ),
                ),
                TextField(
                  controller: endCtrl,
                  decoration: const InputDecoration(
                    labelText: 'End Time (HH:MM)',
                  ),
                ),
                SwitchListTile(
                  value: crossesMidnight,
                  title: const Text('Crosses Midnight (Overnight)'),
                  onChanged: (v) => setLocal(() => crossesMidnight = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => _runAction('Failed to Save Shift', () async {
                await _service.workspace(
                  tenantId: _tenantId,
                  action: 'shift_save',
                  locationId: _writeLoc,
                  data: {
                    'shift_code': codeCtrl.text.trim(),
                    'name': nameCtrl.text.trim(),
                    'shift_type': shiftType,
                    if (shiftType != 'flexible')
                      'start_time': '${startCtrl.text.trim()}:00',
                    if (shiftType != 'flexible')
                      'end_time': '${endCtrl.text.trim()}:00',
                    'crosses_midnight': crossesMidnight,
                  },
                );
                if (ctx.mounted) Navigator.pop(ctx);
                await _loadAll();
              }, successTitle: 'Shift saved'),
              child: const Text('Save Shift'),
            ),
          ],
        ),
      ),
    );
    codeCtrl.dispose();
    nameCtrl.dispose();
    startCtrl.dispose();
    endCtrl.dispose();
  }

  Future<void> _assignShiftDialog() async {
    final writable = LocationScopeService.writableLocations(widget.session);
    if (_shifts.isEmpty || writable.isEmpty) {
      ThqNotify.warning(
        context,
        'Cannot Assign Shift',
        message: _shifts.isEmpty
            ? 'Create a shift first.'
            : 'No writable branch selected.',
      );
      return;
    }
    var shiftId = _shifts.first['id'].toString();
    var scopeType = 'location';
    var locId = writable.any((l) => l.id == _writeLoc)
        ? _writeLoc
        : writable.first.id;
    String? empId = _effectiveStaffPool.isNotEmpty
        ? _effectiveStaffPool.first['id']?.toString()
        : null;
    final deptCtrl = TextEditingController();

    await showThqDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Assign Shift'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: shiftId,
                decoration: const InputDecoration(labelText: 'Shift'),
                items: _shifts
                    .map(
                      (s) => DropdownMenuItem(
                        value: s['id'].toString(),
                        child: Text('${s['name']}'),
                      ),
                    )
                    .toList(),
                onChanged: (v) => setLocal(() => shiftId = v ?? shiftId),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: scopeType,
                decoration: const InputDecoration(
                  labelText: 'Assignment Scope',
                ),
                items: const [
                  DropdownMenuItem(value: 'location', child: Text('Branch')),
                  DropdownMenuItem(
                    value: 'department',
                    child: Text('Department'),
                  ),
                  DropdownMenuItem(value: 'staff', child: Text('Employee')),
                ],
                onChanged: (v) => setLocal(() => scopeType = v ?? 'location'),
              ),
              const SizedBox(height: 8),
              if (scopeType == 'location')
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: locId,
                  decoration: const InputDecoration(labelText: 'Branch'),
                  items: writable
                      .map(
                        (l) => DropdownMenuItem(
                          value: l.id,
                          child: Text('${l.code} • ${l.name}'),
                        ),
                      )
                      .toList(),
                  onChanged: (v) => setLocal(() => locId = v),
                )
              else if (scopeType == 'staff')
                DropdownButtonFormField<String>(
                  initialValue: empId,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Employee'),
                  items: _effectiveStaffPool
                      .map(
                        (s) => DropdownMenuItem(
                          value: s['id']?.toString(),
                          child: Text('${s['staff_code']} • ${s['name']}'),
                        ),
                      )
                      .toList(),
                  onChanged: (v) => setLocal(() => empId = v),
                )
              else
                TextField(
                  controller: deptCtrl,
                  decoration: const InputDecoration(labelText: 'Department *'),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => _runAction('Shift Assignment Failed', () async {
                await _service.workspace(
                  tenantId: _tenantId,
                  action: 'shift_assign',
                  locationId: locId,
                  data: {
                    'shift_id': shiftId,
                    'scope_type': scopeType,
                    if (scopeType == 'location') 'location_id': locId,
                    if (scopeType == 'staff' && empId != null)
                      'staff_id': empId,
                    if (scopeType == 'department')
                      'department': deptCtrl.text.trim(),
                  },
                );
                if (ctx.mounted) Navigator.pop(ctx);
                await _loadAll();
              }, successTitle: 'Shift assigned'),
              child: const Text('Assign'),
            ),
          ],
        ),
      ),
    );
    deptCtrl.dispose();
  }

  Future<void> _registerKioskDialog() async {
    final nameCtrl = TextEditingController(text: 'Main Gate Kiosk');
    var locId = _writeLoc;
    await showThqDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Register Android Kiosk'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(labelText: 'Kiosk Name *'),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: locId,
                decoration: const InputDecoration(
                  labelText: 'Authorized Branch *',
                ),
                items: LocationScopeService.writableLocations(widget.session)
                    .map(
                      (l) => DropdownMenuItem(
                        value: l.id,
                        child: Text('${l.code} • ${l.name}'),
                      ),
                    )
                    .toList(),
                onChanged: (v) => setLocal(() => locId = v),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => _runAction('Failed to Register Kiosk', () async {
                final res = await _service.devices(
                  tenantId: _tenantId,
                  action: 'create',
                  locationId: locId,
                  data: {
                    'device_name': nameCtrl.text.trim(),
                    'location_id': locId,
                  },
                );
                if (ctx.mounted) Navigator.pop(ctx);
                if (mounted) {
                  await showActivationCodeDialog(
                    context,
                    activationResult: res,
                  );
                }
                await _loadAll();
              }),
              child: const Text('Create & Issue Code'),
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
  }

  Future<void> _issueCredentialDialog(String staffId, String type) async {
    final idCtrl = TextEditingController();
    final tokenCtrl = TextEditingController();
    var offlineAllowed = true;
    Map<String, dynamic>? issued;

    await showThqDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(
            type == 'qr_badge' ? 'Issue QR Badge' : 'Issue NFC/RFID Card',
          ),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: idCtrl,
                  decoration: InputDecoration(
                    labelText: type == 'qr_badge'
                        ? 'Badge Code / Label (optional)'
                        : 'Card Print Number (optional)',
                  ),
                ),
                if (type == 'nfc_card') ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: tokenCtrl,
                    decoration: const InputDecoration(
                      labelText:
                          'Physical Card UID / Token (leave blank to auto-generate)',
                    ),
                  ),
                ],
                const SizedBox(height: 6),
                SwitchListTile(
                  value: offlineAllowed,
                  title: const Text('Allow offline verification on kiosk'),
                  onChanged: (v) => setLocal(() => offlineAllowed = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () =>
                  _runAction('Credential Issuance Failed', () async {
                    issued = await _service.workspace(
                      tenantId: _tenantId,
                      action: 'credential_issue',
                      locationId: _writeLoc,
                      data: {
                        'staff_id': staffId,
                        'credential_type': type,
                        'offline_allowed': offlineAllowed,
                        if (idCtrl.text.trim().isNotEmpty)
                          'credential_identifier': idCtrl.text.trim(),
                        if (tokenCtrl.text.trim().isNotEmpty)
                          'raw_token': tokenCtrl.text.trim(),
                      },
                    );
                    if (ctx.mounted) Navigator.pop(ctx);
                  }),
              child: const Text('Issue'),
            ),
          ],
        ),
      ),
    );
    idCtrl.dispose();
    tokenCtrl.dispose();
    if (!mounted || issued == null) return;

    final token = issued!['raw_token']?.toString() ?? '';
    await showThqDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          type == 'qr_badge' ? 'QR Badge Issued' : 'NFC/RFID Card Token Issued',
        ),
        content: SelectableText('Token (save onto card/QR): $token'),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: token));
              ThqNotify.success(context, 'Token copied');
            },
            child: const Text('Copy Token'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Done'),
          ),
        ],
      ),
    );
    await _loadAll();
  }

  Future<void> _enrollBiometricDialog(String staffId, String modality) async {
    var consent = false;
    await showThqDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text('Enroll $modality'),
          content: CheckboxListTile(
            value: consent,
            title: const Text(
              'Employee gave explicit biometric enrollment consent',
            ),
            onChanged: (v) => setLocal(() => consent = v ?? false),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: consent
                  ? () => _runAction(
                      'Enrollment Failed',
                      () async {
                        await _service.workspace(
                          tenantId: _tenantId,
                          action: 'biometric_enroll',
                          locationId: _writeLoc,
                          data: {
                            'staff_id': staffId,
                            'modality': modality,
                            'adapter_key': '${modality}_kiosk_adapter',
                            'consent_given': true,
                            'liveness_verified': modality == 'face',
                          },
                        );
                        if (ctx.mounted) Navigator.pop(ctx);
                        await _loadAll();
                      },
                      successTitle: 'Biometric enrollment recorded',
                    )
                  : null,
              child: const Text('Record Enrollment'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _createPolicyDialog() async {
    final nameCtrl = TextEditingController(text: 'Standard Attendance Policy');
    final lateCtrl = TextEditingController(text: '10');
    final halfCtrl = TextEditingController(text: '240');
    final fullCtrl = TextEditingController(text: '450');
    final otCtrl = TextEditingController(text: '480');
    var otApproval = true;

    await showThqDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Configure Attendance Policy'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: 'Policy Name *'),
                ),
                TextField(
                  controller: lateCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Grace Late Minutes',
                  ),
                ),
                TextField(
                  controller: halfCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Half-Day Threshold (mins)',
                  ),
                ),
                TextField(
                  controller: fullCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Full-Day Threshold (mins)',
                  ),
                ),
                TextField(
                  controller: otCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Overtime Threshold (mins)',
                  ),
                ),
                SwitchListTile(
                  value: otApproval,
                  title: const Text('Overtime requires manager approval'),
                  onChanged: (v) => setLocal(() => otApproval = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => _runAction('Failed to Save Policy', () async {
                await _service.workspace(
                  tenantId: _tenantId,
                  action: 'policy_save',
                  locationId: _writeLoc,
                  data: {
                    'policy_name': nameCtrl.text.trim(),
                    'grace_late_minutes': int.tryParse(lateCtrl.text) ?? 10,
                    'half_day_threshold_minutes':
                        int.tryParse(halfCtrl.text) ?? 240,
                    'full_day_threshold_minutes':
                        int.tryParse(fullCtrl.text) ?? 450,
                    'overtime_threshold_minutes':
                        int.tryParse(otCtrl.text) ?? 480,
                    'overtime_requires_approval': otApproval,
                    'is_default': true,
                  },
                );
                if (ctx.mounted) Navigator.pop(ctx);
                await _loadAll();
              }, successTitle: 'Policy saved'),
              child: const Text('Save Policy'),
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
    lateCtrl.dispose();
    halfCtrl.dispose();
    fullCtrl.dispose();
    otCtrl.dispose();
  }

  Future<void> _createLeaveTypeDialog() async {
    final codeCtrl = TextEditingController(text: 'CL');
    final nameCtrl = TextEditingController(text: 'Casual Leave');
    final allowCtrl = TextEditingController(text: '12');
    var isPaid = true;

    await showThqDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Add Leave Type'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: codeCtrl,
                decoration: const InputDecoration(labelText: 'Code *'),
              ),
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(labelText: 'Name *'),
              ),
              TextField(
                controller: allowCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Annual Allowance (Days)',
                ),
              ),
              SwitchListTile(
                value: isPaid,
                title: const Text('Paid Leave'),
                onChanged: (v) => setLocal(() => isPaid = v),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => _runAction(
                'Failed to Save Leave Type',
                () async {
                  await _service.workspace(
                    tenantId: _tenantId,
                    action: 'leave_type_save',
                    data: {
                      'code': codeCtrl.text.trim(),
                      'name': nameCtrl.text.trim(),
                      'annual_allowance': double.tryParse(allowCtrl.text) ?? 12,
                      'is_paid': isPaid,
                    },
                  );
                  if (ctx.mounted) Navigator.pop(ctx);
                  await _loadAll();
                },
                successTitle: 'Leave type saved',
              ),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    codeCtrl.dispose();
    nameCtrl.dispose();
    allowCtrl.dispose();
  }

  Future<void> _createHolidayDialog() async {
    final dateCtrl = TextEditingController(
      text: AttendanceService.dateIso(DateTime.now()),
    );
    final nameCtrl = TextEditingController();
    await showThqDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add Holiday'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: dateCtrl,
              decoration: const InputDecoration(
                labelText: 'Holiday Date (YYYY-MM-DD)',
              ),
            ),
            TextField(
              controller: nameCtrl,
              decoration: const InputDecoration(labelText: 'Holiday Name *'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => _runAction('Failed to Save Holiday', () async {
              await _service.workspace(
                tenantId: _tenantId,
                action: 'holiday_save',
                locationId: _writeLoc,
                data: {
                  'holiday_date': dateCtrl.text.trim(),
                  'name': nameCtrl.text.trim(),
                },
              );
              if (ctx.mounted) Navigator.pop(ctx);
              await _loadAll();
            }, successTitle: 'Holiday saved'),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    dateCtrl.dispose();
    nameCtrl.dispose();
  }
}
