import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:thq_ui/thq_ui.dart';

import '../../models/client_session.dart';
import '../../services/attendance_service.dart';
import '../../services/location_scope_service.dart';
import '../../services/operational_export_service.dart';
import 'attendance_dialogs.dart';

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
  final _export = OperationalExportService();
  late final TabController _tabs;

  DateTime _from = DateTime(DateTime.now().year, DateTime.now().month, 1);
  DateTime _to = DateTime.now();
  String _search = '';
  String _departmentFilter = '';
  String _statusFilter = '';

  bool _loading = true;
  String? _error;

  Map<String, dynamic> _dashboard = const {};
  List<Map<String, dynamic>> _registerRows = const [];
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
  String? get _writeLoc => LocationScopeService.currentForCreate(widget.session);

  bool get _canManage =>
      widget.session.hasRole('owner') ||
      widget.session.hasPermission('attendance.manage');
  bool get _canDevices =>
      widget.session.hasRole('owner') ||
      widget.session.hasPermission('attendance.devices');
  bool get _canApprove =>
      widget.session.hasRole('owner') ||
      widget.session.hasPermission('attendance.approve');
  bool get _canLeave =>
      widget.session.hasRole('owner') ||
      widget.session.hasPermission('attendance.leave');
  bool get _canClose =>
      widget.session.hasRole('owner') ||
      widget.session.hasPermission('attendance.close');
  bool get _canPayrollSync =>
      widget.session.hasRole('owner') ||
      widget.session.hasPermission('attendance.payroll_sync');

  @override
  void initState() {
    super.initState();
    _tabs = TabController(
      length: 10,
      vsync: this,
      initialIndex: widget.initialTab.clamp(0, 9),
    );
    LocationScopeService.selectedLocationId.addListener(_loadAll);
    _loadAll();
  }

  @override
  void dispose() {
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
        _service.workspace(
          tenantId: _tenantId,
          action: 'reports',
          locationId: _readLoc,
          data: {'from': fromIso, 'to': toIso},
        ),
      ]);
      if (!mounted) return;
      setState(() {
        _dashboard = results[0];
        _registerRows = AttendanceService.rows(results[1]['rows']);
        _shifts = AttendanceService.rows(results[2]['shifts']);
        _assignments = AttendanceService.rows(results[2]['assignments']);
        _policies = AttendanceService.rows(results[3]['policies']);
        _credentialsStaff = AttendanceService.rows(results[4]['staff']);
        _devices = AttendanceService.rows(results[5]['devices']);
        _corrections = AttendanceService.rows(results[6]['corrections']);
        _overtimePending = AttendanceService.rows(results[6]['overtime_pending']);
        _leaveTypes = AttendanceService.rows(results[7]['leave_types']);
        _leaveRequests = AttendanceService.rows(results[7]['leave_requests']);
        _leaveBalances = AttendanceService.rows(results[7]['leave_balances']);
        _holidays = AttendanceService.rows(results[8]['holidays']);
        _periods = AttendanceService.rows(results[9]['periods']);
        _reports = results[10];
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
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

  @override
  Widget build(BuildContext context) {
    final pendingApprovalsCount =
        _corrections.where((c) => c['status'] == 'pending').length +
        _overtimePending.length;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Row(
            children: [
              const Icon(Icons.fingerprint_rounded, size: 20),
              const SizedBox(width: 8),
              const Text(
                'Attendance & Workforce',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
              const Spacer(),
              OutlinedButton.icon(
                onPressed: _loading ? null : _pickDates,
                icon: const Icon(Icons.date_range_outlined, size: 16),
                label: Text(
                  '${AttendanceService.dateIso(_from)} — ${AttendanceService.dateIso(_to)}',
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 220,
                height: 36,
                child: TextField(
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: 'Search employee or code...',
                    prefixIcon: Icon(Icons.search, size: 16),
                  ),
                  onChanged: (v) => setState(() => _search = v.trim().toLowerCase()),
                ),
              ),
              const SizedBox(width: 8),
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
              const SizedBox(width: 6),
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
          tabs: [
            const Tab(text: 'Dashboard'),
            const Tab(text: 'Register'),
            const Tab(text: 'Shifts'),
            const Tab(text: 'Registration & Credentials'),
            const Tab(text: 'Kiosk Devices'),
            Tab(text: 'Approvals ($pendingApprovalsCount)'),
            const Tab(text: 'Leave & Holidays'),
            const Tab(text: 'Policies'),
            const Tab(text: 'Closing & Payroll'),
            const Tab(text: 'Reports'),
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
                    _buildShiftsTab(),
                    _buildCredentialsTab(),
                    _buildDevicesTab(),
                    _buildApprovalsTab(),
                    _buildLeaveAndHolidaysTab(),
                    _buildPoliciesTab(),
                    _buildClosingTab(),
                    _buildReportsTab(),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _kpiTile(String label, dynamic value, Color color) {
    return Container(
      width: 150,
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
    final kpis = Map<String, dynamic>.from(_dashboard['kpis'] as Map? ?? const {});
    final scheme = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            _kpiTile('Expected', kpis['expected_employees'] ?? 0, scheme.primary),
            _kpiTile('Present', kpis['present'] ?? 0, Colors.green.shade700),
            _kpiTile('Absent', kpis['absent'] ?? 0, Colors.red.shade700),
            _kpiTile('Late', kpis['late'] ?? 0, Colors.orange.shade800),
            _kpiTile('On Leave', kpis['on_leave'] ?? 0, Colors.blue.shade700),
            _kpiTile('Working Now', kpis['currently_working'] ?? 0, Colors.teal.shade700),
            _kpiTile('On Break', kpis['on_break'] ?? 0, Colors.amber.shade800),
            _kpiTile('Checked Out', kpis['checked_out'] ?? 0, scheme.secondary),
            _kpiTile('Missing Punches', kpis['missing_punches'] ?? 0, Colors.deepOrange),
            _kpiTile('OT Pending', kpis['overtime_pending'] ?? 0, Colors.purple.shade700),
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
            const Text('Today Attendance Snapshot', style: TextStyle(fontWeight: FontWeight.w700)),
            const Spacer(),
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
      return '${r['staff_name']} ${r['staff_code']} ${r['department']}'
          .toLowerCase()
          .contains(_search);
    }).toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            children: [
              DropdownButton<String>(
                value: _statusFilter,
                hint: const Text('All Statuses'),
                items: const [
                  DropdownMenuItem(value: '', child: Text('All Statuses')),
                  DropdownMenuItem(value: 'present', child: Text('Present')),
                  DropdownMenuItem(value: 'half_day', child: Text('Half Day')),
                  DropdownMenuItem(value: 'absent', child: Text('Absent')),
                  DropdownMenuItem(value: 'missing_punch', child: Text('Missing Punch')),
                  DropdownMenuItem(value: 'paid_leave', child: Text('Paid Leave')),
                  DropdownMenuItem(value: 'unpaid_leave', child: Text('Unpaid Leave')),
                ],
                onChanged: (v) {
                  setState(() => _statusFilter = v ?? '');
                  _loadAll();
                },
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 180,
                height: 36,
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
              const Spacer(),
              Text('${filtered.length} records', style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
        Expanded(child: _registerTable(filtered)),
      ],
    );
  }

  Widget _registerTable(List<Map<String, dynamic>> rows) {
    return ThqDenseTable(
      columns: const [
        ThqTableColumn(label: 'Date', width: 96),
        ThqTableColumn(label: 'Employee', width: 170),
        ThqTableColumn(label: 'Branch / Shift', width: 140),
        ThqTableColumn(label: 'In / Out', width: 140),
        ThqTableColumn(label: 'Break', width: 76),
        ThqTableColumn(label: 'Net Hrs', width: 82),
        ThqTableColumn(label: 'Late', width: 64),
        ThqTableColumn(label: 'OT (Appr)', width: 86),
        ThqTableColumn(label: 'Status', width: 112),
      ],
      rows: rows.map((r) {
        final inStr = r['first_check_in']?.toString();
        final outStr = r['last_check_out']?.toString();
        final inTime = inStr != null && inStr.length >= 16 ? inStr.substring(11, 16) : '--:--';
        final outTime = outStr != null && outStr.length >= 16 ? outStr.substring(11, 16) : '--:--';
        return ThqTableRow(
          onTap: () => showEmployeeAttendanceDetailDialog(
            context,
            service: _service,
            session: widget.session,
            staffId: r['staff_id'].toString(),
            from: _from,
            to: _to,
            canCorrect: _canApprove || _canManage,
            onChanged: _loadAll,
          ),
          cells: [
            Text('${r['work_date'] ?? ''}'),
            Text('${r['staff_name'] ?? ''} (${r['staff_code'] ?? ''})', overflow: TextOverflow.ellipsis),
            Text('${r['location_name'] ?? '-'} • ${r['shift_name'] ?? 'Default'}', overflow: TextOverflow.ellipsis),
            Text('$inTime → $outTime'),
            Text(AttendanceService.formatMinutes(r['break_minutes'])),
            Text(AttendanceService.formatMinutes(r['net_work_minutes'])),
            Text('${r['late_minutes'] ?? 0}m'),
            Text('${r['approved_overtime_minutes'] ?? 0}m'),
            Text('${r['attendance_status'] ?? ''}'),
          ],
        );
      }).toList(),
      empty: const Center(child: Text('No attendance records in selected scope.')),
    );
  }

  Widget _buildShiftsTab() {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Row(
          children: [
            const Text('Configured Shifts', style: TextStyle(fontWeight: FontWeight.w700)),
            const Spacer(),
            if (_canManage)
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
            const Text('Shift Assignments (Employee / Department / Branch)', style: TextStyle(fontWeight: FontWeight.w700)),
            const Spacer(),
            if (_canManage && _shifts.isNotEmpty)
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
              final target = a['staff_name'] ?? a['department'] ?? a['location_name'] ?? '-';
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

  Widget _buildCredentialsTab() {
    final supported = _supportedBranchMethods;
    final staffRows = _credentialsStaff.where((s) {
      if (_search.isEmpty) return true;
      return '${s['name']} ${s['staff_code']}'.toLowerCase().contains(_search);
    }).toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              Text(
                'Hardware-supported methods on active kiosks: ${supported.isEmpty ? "QR & Card (default) — register kiosks to advertise biometric adapters" : supported.join(", ").toUpperCase()}',
                style: Theme.of(context).textTheme.bodySmall,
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
              final creds = AttendanceService.rows(s['credentials']);
              final bios = AttendanceService.rows(s['biometrics']);
              return Card(
                margin: EdgeInsets.zero,
                child: ListTile(
                  dense: true,
                  title: Text('${s['name']} • ${s['staff_code']}'),
                  subtitle: Text(
                    'Active Cards/QR: ${creds.where((c) => c['status'] == 'active').length} • Biometric Enrollments: ${bios.where((b) => b['status'] == 'active').length}',
                  ),
                  trailing: _canManage
                      ? Wrap(
                          spacing: 6,
                          children: [
                            OutlinedButton(
                              onPressed: () => _issueCredentialDialog(s['id'].toString(), 'qr_badge'),
                              child: const Text('Issue QR'),
                            ),
                            OutlinedButton(
                              onPressed: () => _issueCredentialDialog(s['id'].toString(), 'nfc_card'),
                              child: const Text('Assign Card'),
                            ),
                            if (supported.contains('face'))
                              OutlinedButton(
                                onPressed: () => _enrollBiometricDialog(s['id'].toString(), 'face'),
                                child: const Text('Enroll Face'),
                              ),
                            if (supported.contains('fingerprint'))
                              OutlinedButton(
                                onPressed: () => _enrollBiometricDialog(s['id'].toString(), 'fingerprint'),
                                child: const Text('Enroll Finger'),
                              ),
                          ],
                        )
                      : null,
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildDevicesTab() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              const Text('Registered Android Attendance Kiosks', style: TextStyle(fontWeight: FontWeight.w700)),
              const Spacer(),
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
                  Text('${d['last_sync_at'] ?? 'Never'}', overflow: TextOverflow.ellipsis),
                  _canDevices
                      ? Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TextButton(
                              onPressed: () => _runAction('Activation Failed', () async {
                                final res = await _service.devices(
                                  tenantId: _tenantId,
                                  action: 'issue_activation',
                                  data: {'device_id': d['id']},
                                );
                                if (!mounted) return;
                                await showActivationCodeDialog(context, activationResult: res);
                                await _loadAll();
                              }),
                              child: const Text('Activate Code'),
                            ),
                            if (d['status'] != 'revoked')
                              TextButton(
                                onPressed: () => _runAction('Revoke Failed', () async {
                                  await _service.devices(
                                    tenantId: _tenantId,
                                    action: 'revoke',
                                    data: {'device_id': d['id'], 'reason': 'Revoked by manager'},
                                  );
                                  await _loadAll();
                                }, successTitle: 'Device revoked'),
                                child: const Text('Revoke'),
                              ),
                          ],
                        )
                      : const Text('-'),
                ],
              );
            }).toList(),
            empty: const Center(child: Text('No attendance kiosks registered yet.')),
          ),
        ),
      ],
    );
  }

  Widget _buildApprovalsTab() {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        const Text('Correction & Missing-Punch Requests', style: TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        if (_corrections.isEmpty)
          const Text('No correction requests.')
        else
          ..._corrections.map((c) {
            final pending = c['status'] == 'pending';
            return Card(
              child: ListTile(
                dense: true,
                title: Text('${c['staff_name']} • ${c['work_date']} • ${c['request_kind']} (${c['status']})'),
                subtitle: Text('Reason: ${c['reason']} • Branch: ${c['location_name'] ?? ''}'),
                trailing: pending && _canApprove
                    ? Wrap(
                        spacing: 6,
                        children: [
                          FilledButton(
                            onPressed: () => _runAction('Correction Decision Failed', () async {
                              await _service.workspace(
                                tenantId: _tenantId,
                                action: 'correction_decide',
                                data: {'id': c['id'], 'approve': true},
                              );
                              await _loadAll();
                            }, successTitle: 'Correction approved'),
                            child: const Text('Approve'),
                          ),
                          OutlinedButton(
                            onPressed: () => _runAction('Correction Decision Failed', () async {
                              await _service.workspace(
                                tenantId: _tenantId,
                                action: 'correction_decide',
                                data: {'id': c['id'], 'approve': false},
                              );
                              await _loadAll();
                            }, successTitle: 'Correction rejected'),
                            child: const Text('Reject'),
                          ),
                        ],
                      )
                    : null,
              ),
            );
          }),
        const SizedBox(height: 16),
        const Text('Overtime Pending Manager Approval', style: TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        if (_overtimePending.isEmpty)
          const Text('No pending overtime entries.')
        else
          ..._overtimePending.map((o) {
            return Card(
              child: ListTile(
                dense: true,
                title: Text('${o['staff_name']} • ${o['work_date']} • Eligible OT: ${o['eligible_overtime_minutes']} mins'),
                subtitle: Text('Branch: ${o['location_name'] ?? ''}'),
                trailing: _canApprove
                    ? Wrap(
                        spacing: 6,
                        children: [
                          FilledButton(
                            onPressed: () => _runAction('Overtime Decision Failed', () async {
                              await _service.workspace(
                                tenantId: _tenantId,
                                action: 'overtime_decide',
                                data: {
                                  'id': o['id'],
                                  'approve': true,
                                  'approved_minutes': o['eligible_overtime_minutes'],
                                },
                              );
                              await _loadAll();
                            }, successTitle: 'Overtime approved'),
                            child: const Text('Approve OT'),
                          ),
                          OutlinedButton(
                            onPressed: () => _runAction('Overtime Decision Failed', () async {
                              await _service.workspace(
                                tenantId: _tenantId,
                                action: 'overtime_decide',
                                data: {'id': o['id'], 'approve': false},
                              );
                              await _loadAll();
                            }, successTitle: 'Overtime rejected'),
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
        Row(
          children: [
            const Text('Leave Types & Balances', style: TextStyle(fontWeight: FontWeight.w700)),
            const Spacer(),
            if (_canManage)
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
              .map((lt) => Chip(label: Text('${lt['name']} (${lt['is_paid'] == true ? 'Paid' : 'Unpaid'} • ${lt['annual_allowance']}d)')))
              .toList(),
        ),
        const SizedBox(height: 12),
        const Text('Leave Requests', style: TextStyle(fontWeight: FontWeight.w700)),
        ..._leaveRequests.map((lr) {
          final pending = lr['status'] == 'pending';
          return Card(
            child: ListTile(
              dense: true,
              title: Text('${lr['staff_name']} • ${lr['leave_type_name']} (${lr['from_date']} → ${lr['to_date']}) [${lr['status']}]'),
              subtitle: Text('${lr['total_days']} day(s) • ${lr['reason']}'),
              trailing: pending && _canLeave
                  ? Wrap(
                      spacing: 6,
                      children: [
                        FilledButton(
                          onPressed: () => _runAction('Leave Decision Failed', () async {
                            await _service.workspace(
                              tenantId: _tenantId,
                              action: 'leave_decide',
                              data: {'id': lr['id'], 'approve': true},
                            );
                            await _loadAll();
                          }, successTitle: 'Leave approved'),
                          child: const Text('Approve'),
                        ),
                        OutlinedButton(
                          onPressed: () => _runAction('Leave Decision Failed', () async {
                            await _service.workspace(
                              tenantId: _tenantId,
                              action: 'leave_decide',
                              data: {'id': lr['id'], 'approve': false},
                            );
                            await _loadAll();
                          }, successTitle: 'Leave rejected'),
                          child: const Text('Reject'),
                        ),
                      ],
                    )
                  : null,
            ),
          );
        }),
        const SizedBox(height: 12),
        Text('Leave Balances (${_leaveBalances.length})', style: const TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 12),
        Row(
          children: [
            const Text('Holidays Calendar', style: TextStyle(fontWeight: FontWeight.w700)),
            const Spacer(),
            if (_canManage)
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
            subtitle: Text('${h['holiday_type']} • ${h['location_name'] ?? 'All Branches'}'),
          ),
        ),
      ],
    );
  }

  Widget _buildPoliciesTab() {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Row(
          children: [
            const Text('Attendance Policies', style: TextStyle(fontWeight: FontWeight.w700)),
            const Spacer(),
            if (_canManage)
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
              title: Text('${p['policy_name']} (v${p['version']})${p['is_default'] == true ? ' • Default' : ''}'),
              subtitle: Text(
                'Kiosk-only: ${p['kiosk_only_punching']} • Grace Late/Early: ${p['grace_late_minutes']}/${p['grace_early_minutes']}m • Half/Full: ${p['half_day_threshold_minutes']}/${p['full_day_threshold_minutes']}m • OT After: ${p['overtime_threshold_minutes']}m (Approval Req: ${p['overtime_requires_approval']})',
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildClosingTab() {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Row(
          children: [
            const Text('Attendance Closing & Payroll Integration', style: TextStyle(fontWeight: FontWeight.w700)),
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
              title: Text('${p['period_from']} → ${p['period_to']} • ${p['location_name'] ?? 'All Branches'} [$status]'),
              subtitle: Text('${entries.length} employee entries'),
              trailing: Wrap(
                spacing: 6,
                children: [
                  if (_canClose && (status == 'under_review' || status == 'reopened'))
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
                          if (mounted) ThqNotify.error(context, 'Cannot Finalize', message: '$e');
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
                            ThqNotify.success(context, 'Payroll Transferred', message: 'Transferred ${res['transferred']} payroll record(s).');
                          }
                          await _loadAll();
                        } catch (e) {
                          if (mounted) ThqNotify.error(context, 'Transfer Failed', message: '$e');
                        }
                      },
                      child: const Text('Transfer to Payroll'),
                    ),
                  if (_canClose && status == 'finalized')
                    OutlinedButton(
                      onPressed: () => _runAction('Reopen Failed', () async {
                        await _service.closing(
                          tenantId: _tenantId,
                          action: 'reopen',
                          data: {'period_id': p['id'], 'reason': 'Authorized review adjustment'},
                        );
                        await _loadAll();
                      }, successTitle: 'Period reopened'),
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

  Widget _buildReportsTab() {
    final summary = AttendanceService.rows(_reports['employee_summary']);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              const Text('Payroll-Ready & Operational Attendance Reports', style: TextStyle(fontWeight: FontWeight.w700)),
              const Spacer(),
              OutlinedButton.icon(
                onPressed: () => _export.saveExcel('Attendance_${AttendanceService.dateIso(_from)}', _reports),
                icon: const Icon(Icons.table_view_outlined, size: 16),
                label: const Text('Export Excel'),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: () => _export.printDataset('Attendance_${AttendanceService.dateIso(_from)}', _reports),
                icon: const Icon(Icons.print_outlined, size: 16),
                label: const Text('Print / PDF'),
              ),
            ],
          ),
        ),
        Expanded(
          child: ThqDenseTable(
            columns: const [
              ThqTableColumn(label: 'Code', width: 90),
              ThqTableColumn(label: 'Employee', width: 170),
              ThqTableColumn(label: 'Present', width: 70),
              ThqTableColumn(label: 'Half', width: 60),
              ThqTableColumn(label: 'Absent', width: 70),
              ThqTableColumn(label: 'Leave', width: 70),
              ThqTableColumn(label: 'Missing', width: 70),
              ThqTableColumn(label: 'Work Hrs', width: 80),
              ThqTableColumn(label: 'Appr OT', width: 80),
              ThqTableColumn(label: 'Payable Days', width: 95),
            ],
            rows: summary.map((r) {
              return ThqTableRow(
                cells: [
                  Text('${r['staff_code']}'),
                  Text('${r['staff_name']}'),
                  Text('${r['present_days']}'),
                  Text('${r['half_days']}'),
                  Text('${r['absent_days']}'),
                  Text('${(r['paid_leave_days'] ?? 0) + (r['unpaid_leave_days'] ?? 0)}'),
                  Text('${r['missing_punch_days']}'),
                  Text('${r['total_work_hours']}'),
                  Text('${r['approved_overtime_hours']}'),
                  Text('${r['payable_days']}'),
                ],
              );
            }).toList(),
            empty: const Center(child: Text('No attendance report rows.')),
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
                TextField(controller: codeCtrl, decoration: const InputDecoration(labelText: 'Shift Code *')),
                TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Shift Name *')),
                DropdownButtonFormField<String>(
                  initialValue: shiftType,
                  decoration: const InputDecoration(labelText: 'Shift Type'),
                  items: const [
                    DropdownMenuItem(value: 'general', child: Text('General')),
                    DropdownMenuItem(value: 'morning', child: Text('Morning')),
                    DropdownMenuItem(value: 'evening', child: Text('Evening')),
                    DropdownMenuItem(value: 'night', child: Text('Night / Overnight')),
                    DropdownMenuItem(value: 'flexible', child: Text('Flexible')),
                    DropdownMenuItem(value: 'split', child: Text('Split Shift')),
                    DropdownMenuItem(value: 'rotational', child: Text('Rotational')),
                  ],
                  onChanged: (v) => setLocal(() => shiftType = v ?? 'general'),
                ),
                TextField(controller: startCtrl, decoration: const InputDecoration(labelText: 'Start Time (HH:MM)')),
                TextField(controller: endCtrl, decoration: const InputDecoration(labelText: 'End Time (HH:MM)')),
                SwitchListTile(
                  value: crossesMidnight,
                  title: const Text('Crosses Midnight (Overnight)'),
                  onChanged: (v) => setLocal(() => crossesMidnight = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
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
                    if (shiftType != 'flexible') 'start_time': '${startCtrl.text.trim()}:00',
                    if (shiftType != 'flexible') 'end_time': '${endCtrl.text.trim()}:00',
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
        message: _shifts.isEmpty ? 'Create a shift first.' : 'No writable branch selected.',
      );
      return;
    }
    var shiftId = _shifts.first['id'].toString();
    var locId = writable.any((l) => l.id == _writeLoc) ? _writeLoc : writable.first.id;
    await showThqDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Assign Shift to Branch'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: shiftId,
                decoration: const InputDecoration(labelText: 'Shift'),
                items: _shifts.map((s) => DropdownMenuItem(value: s['id'].toString(), child: Text('${s['name']}'))).toList(),
                onChanged: (v) => setLocal(() => shiftId = v ?? shiftId),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                initialValue: locId,
                decoration: const InputDecoration(labelText: 'Branch'),
                items: writable
                    .map((l) => DropdownMenuItem(value: l.id, child: Text('${l.code} • ${l.name}')))
                    .toList(),
                onChanged: (v) => setLocal(() => locId = v),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => _runAction('Shift Assignment Failed', () async {
                await _service.workspace(
                  tenantId: _tenantId,
                  action: 'shift_assign',
                  locationId: locId,
                  data: {'shift_id': shiftId, 'scope_type': 'location', 'location_id': locId},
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
              TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Kiosk Name *')),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                initialValue: locId,
                decoration: const InputDecoration(labelText: 'Authorized Branch *'),
                items: LocationScopeService.writableLocations(widget.session)
                    .map((l) => DropdownMenuItem(value: l.id, child: Text('${l.code} • ${l.name}')))
                    .toList(),
                onChanged: (v) => setLocal(() => locId = v),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => _runAction('Failed to Register Kiosk', () async {
                final res = await _service.devices(
                  tenantId: _tenantId,
                  action: 'create',
                  locationId: locId,
                  data: {'device_name': nameCtrl.text.trim(), 'location_id': locId},
                );
                if (ctx.mounted) Navigator.pop(ctx);
                if (mounted) {
                  await showActivationCodeDialog(context, activationResult: res);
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
          title: Text(type == 'qr_badge' ? 'Issue QR Badge' : 'Issue NFC/RFID Card'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: idCtrl,
                  decoration: InputDecoration(
                    labelText: type == 'qr_badge' ? 'Badge Code / Label (optional)' : 'Card Print Number (optional)',
                  ),
                ),
                if (type == 'nfc_card') ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: tokenCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Physical Card UID / Token (leave blank to auto-generate)',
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
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => _runAction('Credential Issuance Failed', () async {
                issued = await _service.workspace(
                  tenantId: _tenantId,
                  action: 'credential_issue',
                  locationId: _writeLoc,
                  data: {
                    'staff_id': staffId,
                    'credential_type': type,
                    'offline_allowed': offlineAllowed,
                    if (idCtrl.text.trim().isNotEmpty) 'credential_identifier': idCtrl.text.trim(),
                    if (tokenCtrl.text.trim().isNotEmpty) 'raw_token': tokenCtrl.text.trim(),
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
        title: Text(type == 'qr_badge' ? 'QR Badge Issued' : 'NFC/RFID Card Token Issued'),
        content: SelectableText('Token (save onto card/QR): $token'),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: token));
              ThqNotify.success(context, 'Token copied');
            },
            child: const Text('Copy Token'),
          ),
          FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done')),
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
            title: const Text('Employee gave explicit biometric enrollment consent'),
            onChanged: (v) => setLocal(() => consent = v ?? false),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: consent
                  ? () => _runAction('Enrollment Failed', () async {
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
                    }, successTitle: 'Biometric enrollment recorded')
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
                TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Policy Name *')),
                TextField(controller: lateCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Grace Late Minutes')),
                TextField(controller: halfCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Half-Day Threshold (mins)')),
                TextField(controller: fullCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Full-Day Threshold (mins)')),
                TextField(controller: otCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Overtime Threshold (mins)')),
                SwitchListTile(
                  value: otApproval,
                  title: const Text('Overtime requires manager approval'),
                  onChanged: (v) => setLocal(() => otApproval = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => _runAction('Failed to Save Policy', () async {
                await _service.workspace(
                  tenantId: _tenantId,
                  action: 'policy_save',
                  locationId: _writeLoc,
                  data: {
                    'policy_name': nameCtrl.text.trim(),
                    'grace_late_minutes': int.tryParse(lateCtrl.text) ?? 10,
                    'half_day_threshold_minutes': int.tryParse(halfCtrl.text) ?? 240,
                    'full_day_threshold_minutes': int.tryParse(fullCtrl.text) ?? 450,
                    'overtime_threshold_minutes': int.tryParse(otCtrl.text) ?? 480,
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
              TextField(controller: codeCtrl, decoration: const InputDecoration(labelText: 'Code *')),
              TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Name *')),
              TextField(controller: allowCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Annual Allowance (Days)')),
              SwitchListTile(
                value: isPaid,
                title: const Text('Paid Leave'),
                onChanged: (v) => setLocal(() => isPaid = v),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => _runAction('Failed to Save Leave Type', () async {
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
              }, successTitle: 'Leave type saved'),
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
    final dateCtrl = TextEditingController(text: AttendanceService.dateIso(DateTime.now()));
    final nameCtrl = TextEditingController();
    await showThqDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add Holiday'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: dateCtrl, decoration: const InputDecoration(labelText: 'Holiday Date (YYYY-MM-DD)')),
            TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Holiday Name *')),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => _runAction('Failed to Save Holiday', () async {
              await _service.workspace(
                tenantId: _tenantId,
                action: 'holiday_save',
                locationId: _writeLoc,
                data: {'holiday_date': dateCtrl.text.trim(), 'name': nameCtrl.text.trim()},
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
