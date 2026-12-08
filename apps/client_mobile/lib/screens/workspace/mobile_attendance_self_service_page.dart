import 'package:flutter/material.dart';
import 'package:thq_ui/thq_ui.dart';

import '../../models/mobile_session.dart';
import '../../services/mobile_client_service.dart';

/// Employee Self-Service Attendance page.
/// Under the finalized kiosk-only location policy, employees use this screen
/// to view attendance history, working hours, shifts, overtime status, leave
/// balances, and submit leave or correction requests — never direct mobile punching.
class MobileAttendanceSelfServicePage extends StatefulWidget {
  final MobileSession session;
  final MobileClientService service;

  const MobileAttendanceSelfServicePage({
    super.key,
    required this.session,
    required this.service,
  });

  @override
  State<MobileAttendanceSelfServicePage> createState() =>
      _MobileAttendanceSelfServicePageState();
}

class _MobileAttendanceSelfServicePageState
    extends State<MobileAttendanceSelfServicePage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  late Future<Map<String, dynamic>> _overviewFuture;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 3, vsync: this);
    _reload();
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  void _reload() {
    _overviewFuture = widget.service.attendanceSelfService(
      widget.session,
      action: 'overview',
    );
  }

  Future<void> _refresh() async {
    setState(_reload);
    await _overviewFuture;
  }

  String _fmtMins(dynamic v) {
    final m = v is num ? v.toInt() : int.tryParse('$v') ?? 0;
    return '${m ~/ 60}h ${(m % 60).toString().padLeft(2, '0')}m';
  }

  Future<void> _submitLeaveDialog(List<Map<String, dynamic>> leaveTypes) async {
    if (leaveTypes.isEmpty) {
      ThqNotify.info(
        context,
        'No active leave types configured by your business.',
      );
      return;
    }
    var leaveTypeId = leaveTypes.first['id'].toString();
    final today = DateTime.now();
    final isoToday =
        '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
    final fromCtrl = TextEditingController(text: isoToday);
    final toCtrl = TextEditingController(text: isoToday);
    final reasonCtrl = TextEditingController();
    var isHalfDay = false;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Submit Leave Request'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: leaveTypeId,
                  decoration: const InputDecoration(labelText: 'Leave Type'),
                  items: leaveTypes
                      .map(
                        (lt) => DropdownMenuItem(
                          value: lt['id'].toString(),
                          child: Text('${lt['name']}'),
                        ),
                      )
                      .toList(),
                  onChanged: (v) =>
                      setLocal(() => leaveTypeId = v ?? leaveTypeId),
                ),
                TextField(
                  controller: fromCtrl,
                  decoration: const InputDecoration(
                    labelText: 'From Date (YYYY-MM-DD)',
                  ),
                ),
                TextField(
                  controller: toCtrl,
                  decoration: const InputDecoration(
                    labelText: 'To Date (YYYY-MM-DD)',
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: isHalfDay,
                  title: const Text('Half Day'),
                  onChanged: (v) => setLocal(() => isHalfDay = v),
                ),
                TextField(
                  controller: reasonCtrl,
                  maxLines: 2,
                  decoration: const InputDecoration(labelText: 'Reason *'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (reasonCtrl.text.trim().isEmpty) return;
                Navigator.pop(ctx, true);
              },
              child: const Text('Submit'),
            ),
          ],
        ),
      ),
    );

    if (ok == true && mounted) {
      try {
        await widget.service.attendanceSelfService(
          widget.session,
          action: 'leave_request',
          data: {
            'leave_type_id': leaveTypeId,
            'from_date': fromCtrl.text.trim(),
            'to_date': toCtrl.text.trim(),
            'is_half_day': isHalfDay,
            'reason': reasonCtrl.text.trim(),
          },
        );
        if (!mounted) return;
        ThqNotify.success(context, 'Leave Request Submitted');
        _refresh();
      } catch (e) {
        if (!mounted) return;
        ThqNotify.error(context, 'Submit Failed', message: '$e');
      }
    }
    fromCtrl.dispose();
    toCtrl.dispose();
    reasonCtrl.dispose();
  }

  Future<void> _submitCorrectionDialog() async {
    final today = DateTime.now();
    final isoToday =
        '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
    var kind = 'missing_out';
    final dateCtrl = TextEditingController(text: isoToday);
    final reasonCtrl = TextEditingController();

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Request Attendance Correction'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: kind,
                decoration: const InputDecoration(labelText: 'Request Kind'),
                items: const [
                  DropdownMenuItem(
                    value: 'missing_in',
                    child: Text('Missing Check-In'),
                  ),
                  DropdownMenuItem(
                    value: 'missing_out',
                    child: Text('Missing Check-Out'),
                  ),
                  DropdownMenuItem(
                    value: 'time_correction',
                    child: Text('Time Correction'),
                  ),
                ],
                onChanged: (v) => setLocal(() => kind = v ?? kind),
              ),
              TextField(
                controller: dateCtrl,
                decoration: const InputDecoration(
                  labelText: 'Work Date (YYYY-MM-DD)',
                ),
              ),
              TextField(
                controller: reasonCtrl,
                maxLines: 2,
                decoration: const InputDecoration(labelText: 'Reason *'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (reasonCtrl.text.trim().isEmpty) return;
                Navigator.pop(ctx, true);
              },
              child: const Text('Submit'),
            ),
          ],
        ),
      ),
    );

    if (ok == true && mounted) {
      try {
        await widget.service.attendanceSelfService(
          widget.session,
          action: 'correction_request',
          data: {
            'work_date': dateCtrl.text.trim(),
            'request_kind': kind,
            'reason': reasonCtrl.text.trim(),
          },
        );
        if (!mounted) return;
        ThqNotify.success(context, 'Correction Request Submitted');
        _refresh();
      } catch (e) {
        if (!mounted) return;
        ThqNotify.error(context, 'Submit Failed', message: '$e');
      }
    }
    dateCtrl.dispose();
    reasonCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('My Attendance & Leave'),
        actions: [
          IconButton(
            onPressed: _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
        bottom: TabBar(
          controller: _tabs,
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          tabs: const [
            Tab(text: 'History & Shift'),
            Tab(text: 'Leave'),
            Tab(text: 'Corrections'),
          ],
        ),
      ),
      body: FutureBuilder<Map<String, dynamic>>(
        future: _overviewFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('${snapshot.error}', textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: _refresh,
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            );
          }

          final data = snapshot.data ?? const {};
          final emp = Map<String, dynamic>.from(
            data['employee'] as Map? ?? const {},
          );
          final shift = Map<String, dynamic>.from(
            data['current_shift'] as Map? ?? const {},
          );
          final summaries = (data['summaries'] as List? ?? const [])
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
          final leaveTypes = (data['leave_types'] as List? ?? const [])
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
          final leaveBalances = (data['leave_balances'] as List? ?? const [])
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
          final leaveRequests = (data['leave_requests'] as List? ?? const [])
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
          final corrections = (data['correction_requests'] as List? ?? const [])
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();

          return TabBarView(
            controller: _tabs,
            children: [
              ListView(
                padding: const EdgeInsets.all(12),
                children: [
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.store_mall_directory_outlined),
                      title: Text(
                        '${emp['name'] ?? widget.session.username} • ${emp['staff_code'] ?? ''}',
                      ),
                      subtitle: Text(
                        'Shift: ${shift['name'] ?? 'Flexible / Unassigned'}'
                        '${shift['start_time'] != null ? ' (${shift['start_time']} - ${shift['end_time']})' : ''}\n'
                        'Attendance punching is kiosk-only at your authorized branch.',
                      ),
                      isThreeLine: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (summaries.isEmpty)
                    const Center(
                      child: Padding(
                        padding: EdgeInsets.all(24),
                        child: Text('No attendance records yet.'),
                      ),
                    )
                  else
                    ...summaries.map(
                      (s) => Card(
                        child: ListTile(
                          dense: true,
                          title: Text(
                            '${s['work_date']} • ${s['attendance_status']}',
                          ),
                          subtitle: Text(
                            'Net: ${_fmtMins(s['net_work_minutes'])} • Late: ${s['late_minutes'] ?? 0}m • OT: ${s['approved_overtime_minutes'] ?? 0}m (${s['overtime_approval_status'] ?? 'none'})',
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              ListView(
                padding: const EdgeInsets.all(12),
                children: [
                  FilledButton.icon(
                    onPressed: () => _submitLeaveDialog(leaveTypes),
                    icon: const Icon(Icons.add),
                    label: const Text('Apply for Leave'),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Leave Balances',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  ...leaveBalances.map(
                    (b) => ListTile(
                      dense: true,
                      title: Text('${b['leave_type_name']}'),
                      trailing: Text(
                        'Used ${b['used_days']} / ${b['allocated_days']} (Pending ${b['pending_days']})',
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'My Leave Requests',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  ...leaveRequests.map(
                    (r) => Card(
                      child: ListTile(
                        dense: true,
                        title: Text(
                          '${r['leave_type_name']} (${r['from_date']} → ${r['to_date']})',
                        ),
                        subtitle: Text('${r['reason']}'),
                        trailing: Chip(label: Text('${r['status']}')),
                      ),
                    ),
                  ),
                ],
              ),
              ListView(
                padding: const EdgeInsets.all(12),
                children: [
                  FilledButton.icon(
                    onPressed: _submitCorrectionDialog,
                    icon: const Icon(Icons.edit_calendar_outlined),
                    label: const Text('Request Correction'),
                  ),
                  const SizedBox(height: 12),
                  ...corrections.map(
                    (c) => Card(
                      child: ListTile(
                        dense: true,
                        title: Text('${c['work_date']} • ${c['request_kind']}'),
                        subtitle: Text('${c['reason']}'),
                        trailing: Chip(label: Text('${c['status']}')),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}
