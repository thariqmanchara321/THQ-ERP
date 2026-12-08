import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:thq_ui/thq_ui.dart';

import '../../models/client_session.dart';
import '../../services/attendance_service.dart';
import '../../services/location_scope_service.dart';
import 'attendance_manual_dialogs.dart';

/// Opens a full Day Inspector showing effective vs original values, active &
/// voided immutable kiosk evidence, breaks, leave conflicts, and audit logs.
Future<void> showDayInspectorDialog(
  BuildContext context, {
  required AttendanceService service,
  required ClientSession session,
  required String staffId,
  required String workDate,
  required List<Map<String, dynamic>> staffList,
  required List<Map<String, dynamic>> shifts,
  required List<Map<String, dynamic>> policies,
  bool canCorrect = false,
  bool canManualAdjust = false,
  bool canBreakManage = false,
  bool canStatusChange = false,
  VoidCallback? onChanged,
}) async {
  var detail = await service.dayDetail(
    tenantId: session.business.id,
    staffId: staffId,
    workDate: workDate,
    locationId: LocationScopeService.currentForRead(session),
  );
  if (!context.mounted) return;

  await showThqDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) {
        final emp = Map<String, dynamic>.from(
          detail['employee'] as Map? ?? const {},
        );
        final summary = detail['summary'] is Map
            ? Map<String, dynamic>.from(detail['summary'] as Map)
            : null;
        final events = AttendanceService.rows(detail['events']);
        final corrections = AttendanceService.rows(detail['corrections']);
        final leaves = AttendanceService.rows(detail['leave_conflicts']);
        final holidays = AttendanceService.rows(detail['holidays']);
        final audits = AttendanceService.rows(detail['audit_logs']);
        final isLocked = summary?['is_locked'] == true;

        Future<void> reload() async {
          final fresh = await service.dayDetail(
            tenantId: session.business.id,
            staffId: staffId,
            workDate: workDate,
            locationId: LocationScopeService.currentForRead(session),
          );
          if (ctx.mounted) setLocal(() => detail = fresh);
          onChanged?.call();
        }

        return AlertDialog(
          title: Row(
            children: [
              Expanded(
                child: Text(
                  'Day Inspector • ${emp['name'] ?? 'Employee'} (${emp['staff_code'] ?? ''}) • $workDate',
                ),
              ),
              if (isLocked)
                const Chip(
                  label: Text('LOCKED'),
                  avatar: Icon(Icons.lock_outline, size: 16),
                ),
            ],
          ),
          content: SizedBox(
            width: 820,
            height: 520,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (summary != null) ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Theme.of(ctx).dividerColor),
                      ),
                      child: Wrap(
                        spacing: 16,
                        runSpacing: 6,
                        children: [
                          Text(
                            'Effective Status: ${summary['attendance_status'] ?? '-'}',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          Text(
                            'Source: ${summary['source_summary'] ?? 'kiosk'}',
                          ),
                          Text(
                            'In: ${AttendanceService.formatTimeLocal(summary['first_check_in'])}',
                          ),
                          Text(
                            'Out: ${AttendanceService.formatTimeLocal(summary['last_check_out'])}',
                          ),
                          Text(
                            'Net: ${AttendanceService.formatMinutes(summary['net_work_minutes'])}',
                          ),
                          Text(
                            'Break: ${AttendanceService.formatMinutes(summary['break_minutes'])}',
                          ),
                          Text(
                            'Payable: ${summary['payable_day_fraction'] ?? 0}d / ${summary['payable_hours'] ?? 0}h',
                          ),
                          Text(
                            'OT: ${summary['approved_overtime_minutes'] ?? 0}/${summary['eligible_overtime_minutes'] ?? 0}m (${summary['overtime_approval_status'] ?? 'none'})',
                          ),
                        ],
                      ),
                    ),
                    if (summary['original_status'] != null ||
                        summary['override_status'] != null ||
                        summary['manual_notes'] != null) ...[
                      const SizedBox(height: 6),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(8),
                          color: Theme.of(ctx).colorScheme.secondaryContainer
                              .withValues(alpha: 0.4),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Original vs Adjustment: Original Status=${summary['original_status'] ?? '-'}, Original Net=${AttendanceService.formatMinutes(summary['original_net_work_minutes'] ?? 0)}, Override Status=${summary['override_status'] ?? 'None'}',
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (summary['override_reason'] != null)
                              Text(
                                'Override Reason: ${summary['override_reason']}',
                              ),
                            if (summary['manual_notes'] != null)
                              Text('Manager Notes: ${summary['manual_notes']}'),
                          ],
                        ),
                      ),
                    ],
                  ] else
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        'No attendance summary recorded for this date yet.',
                      ),
                    ),
                  if (leaves.isNotEmpty || holidays.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      children: [
                        ...leaves.map(
                          (l) => Chip(
                            label: Text(
                              'Leave: ${l['leave_type_name']} (${l['is_paid'] == true ? 'Paid' : 'Unpaid'})',
                            ),
                          ),
                        ),
                        ...holidays.map(
                          (h) => Chip(label: Text('Holiday: ${h['name']}')),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 12),
                  const Text(
                    'Events & Immutable Kiosk Evidence',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 4),
                  if (events.isEmpty)
                    const Text('No punches recorded on this work date.')
                  else
                    ...events.map((e) {
                      final voided = e['is_voided'] == true;
                      return ListTile(
                        dense: true,
                        leading: Icon(
                          voided
                              ? Icons.cancel_outlined
                              : Icons.verified_user_outlined,
                          color: voided ? Colors.orange : Colors.green,
                          size: 18,
                        ),
                        title: Text(
                          '${e['event_type']} • ${AttendanceService.formatTimeLocal(e['event_timestamp'])} • ${e['registration_method']}${voided ? ' [VOIDED / PRESERVED]' : ''}',
                          style: TextStyle(
                            decoration: voided
                                ? TextDecoration.lineThrough
                                : null,
                          ),
                        ),
                        subtitle: Text(
                          'Device: ${e['device_name'] ?? 'Manual/Manager'} • Result: ${e['verification_result']}${e['notes'] != null ? ' • Note: ${e['notes']}' : ''}${e['voided_by_correction_id'] != null ? ' • Correction: ${e['voided_by_correction_id']}' : ''}',
                        ),
                      );
                    }),
                  if (corrections.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    const Text(
                      'Corrections on Date',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    ...corrections.map(
                      (c) => ListTile(
                        dense: true,
                        title: Text(
                          '${c['request_kind']} [${c['status']}] • ${c['reason']}',
                        ),
                        subtitle: Text(
                          'In: ${AttendanceService.formatTimeLocal(c['requested_check_in'])} • Out: ${AttendanceService.formatTimeLocal(c['requested_check_out'])} • ${c['decision_note'] ?? ''}',
                        ),
                      ),
                    ),
                  ],
                  if (audits.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    const Text(
                      'Recent Audit Trail',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    ...audits
                        .take(8)
                        .map(
                          (a) => ListTile(
                            dense: true,
                            title: Text('${a['action']} • ${a['created_at']}'),
                            subtitle: Text('${a['entity_type']}'),
                          ),
                        ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            if (!isLocked && canManualAdjust)
              FilledButton.tonalIcon(
                onPressed: () async {
                  await showManualAttendanceDialog(
                    context,
                    service: service,
                    session: session,
                    staffList: staffList,
                    shifts: shifts,
                    policies: policies,
                    preselectedStaffId: staffId,
                    preselectedDate: workDate,
                    isEdit: true,
                    existingSummary: summary,
                    existingEvents: events,
                    canStatusChange: canStatusChange,
                    onSaved: reload,
                  );
                },
                icon: const Icon(Icons.edit_outlined, size: 16),
                label: const Text('Edit Punches'),
              ),
            if (!isLocked && canBreakManage)
              OutlinedButton.icon(
                onPressed: () async {
                  await showBreakEditorDialog(
                    context,
                    service: service,
                    session: session,
                    staffId: staffId,
                    staffName: emp['name']?.toString() ?? 'Employee',
                    workDate: workDate,
                    locationId: emp['location_id']?.toString(),
                    onSaved: reload,
                  );
                },
                icon: const Icon(Icons.free_breakfast_outlined, size: 16),
                label: const Text('Manage Breaks'),
              ),
            if (!isLocked && canStatusChange)
              OutlinedButton.icon(
                onPressed: () async {
                  await showStatusOverrideDialog(
                    context,
                    service: service,
                    session: session,
                    staffId: staffId,
                    staffName: emp['name']?.toString() ?? 'Employee',
                    workDate: workDate,
                    summary: summary,
                    locationId: emp['location_id']?.toString(),
                    onSaved: reload,
                  );
                },
                icon: const Icon(Icons.tune_outlined, size: 16),
                label: const Text('Override Status'),
              ),
            if (!isLocked && canCorrect)
              OutlinedButton.icon(
                onPressed: () async {
                  await showCorrectionSubmitDialog(
                    context,
                    service: service,
                    session: session,
                    staffId: staffId,
                    workDate: workDate,
                    onSubmitted: reload,
                  );
                },
                icon: const Icon(Icons.edit_calendar_outlined, size: 16),
                label: const Text('Submit Correction'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Close'),
            ),
          ],
        );
      },
    ),
  );
}

Future<void> showEmployeeAttendanceDetailDialog(
  BuildContext context, {
  required AttendanceService service,
  required ClientSession session,
  required String staffId,
  required DateTime from,
  required DateTime to,
  required bool canCorrect,
  required VoidCallback onChanged,
  bool canManualAdjust = false,
  bool canBreakManage = false,
  bool canStatusChange = false,
  List<Map<String, dynamic>> staffList = const [],
  List<Map<String, dynamic>> shifts = const [],
  List<Map<String, dynamic>> policies = const [],
}) async {
  final detail = await service.workspace(
    tenantId: session.business.id,
    action: 'employee_detail',
    locationId: LocationScopeService.currentForRead(session),
    data: {
      'staff_id': staffId,
      'from': AttendanceService.dateIso(from),
      'to': AttendanceService.dateIso(to),
    },
  );
  if (!context.mounted) return;
  final emp = Map<String, dynamic>.from(detail['employee'] as Map? ?? const {});
  final summaries = AttendanceService.rows(detail['summaries']);
  final events = AttendanceService.rows(detail['events']);
  final corrections = AttendanceService.rows(detail['corrections']);
  final leaves = AttendanceService.rows(detail['leave_requests']);
  final auditLogs = AttendanceService.rows(detail['audit_logs']);

  await showThqDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('${emp['name'] ?? 'Employee'} • ${emp['staff_code'] ?? ''}'),
      content: SizedBox(
        width: 820,
        height: 490,
        child: DefaultTabController(
          length: 4,
          child: Column(
            children: [
              const TabBar(
                isScrollable: true,
                tabs: [
                  Tab(text: 'Daily Calculations'),
                  Tab(text: 'Events & Evidence'),
                  Tab(text: 'Corrections & Leaves'),
                  Tab(text: 'Audit Trail'),
                ],
              ),
              const SizedBox(height: 8),
              Expanded(
                child: TabBarView(
                  children: [
                    summaries.isEmpty
                        ? const Center(
                            child: Text('No daily summaries in range.'),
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
                                  'In ${AttendanceService.formatTimeLocal(s['first_check_in'])} Out ${AttendanceService.formatTimeLocal(s['last_check_out'])} • Net ${AttendanceService.formatMinutes(s['net_work_minutes'])} • Break ${AttendanceService.formatMinutes(s['break_minutes'])} • Late ${s['late_minutes']}m • OT ${s['approved_overtime_minutes']}/${s['eligible_overtime_minutes']}m',
                                ),
                                trailing: Wrap(
                                  spacing: 4,
                                  children: [
                                    TextButton(
                                      onPressed: () async {
                                        Navigator.pop(ctx);
                                        await showDayInspectorDialog(
                                          context,
                                          service: service,
                                          session: session,
                                          staffId: staffId,
                                          workDate: s['work_date'].toString(),
                                          staffList: staffList,
                                          shifts: shifts,
                                          policies: policies,
                                          canCorrect: canCorrect,
                                          canManualAdjust: canManualAdjust,
                                          canBreakManage: canBreakManage,
                                          canStatusChange: canStatusChange,
                                          onChanged: onChanged,
                                        );
                                      },
                                      child: const Text('Inspect'),
                                    ),
                                    if (canCorrect)
                                      TextButton(
                                        onPressed: () async {
                                          Navigator.pop(ctx);
                                          await showCorrectionSubmitDialog(
                                            context,
                                            service: service,
                                            session: session,
                                            staffId: staffId,
                                            workDate: s['work_date'].toString(),
                                            onSubmitted: onChanged,
                                          );
                                        },
                                        child: const Text('Correct'),
                                      ),
                                  ],
                                ),
                              );
                            },
                          ),
                    events.isEmpty
                        ? const Center(
                            child: Text('No attendance events recorded.'),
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
                                  '${e['event_type']} • ${e['registration_method']} (${e['verification_result']})${e['is_voided'] == true ? ' [VOIDED]' : ''}',
                                ),
                                subtitle: Text(
                                  '${e['event_timestamp']} • Kiosk: ${e['device_name'] ?? 'Manual/Correction'}${e['offline_captured'] == true ? ' • Offline synced' : ''}',
                                ),
                              );
                            },
                          ),
                    ListView(
                      children: [
                        const Text(
                          'Corrections',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                        if (corrections.isEmpty)
                          const ListTile(
                            dense: true,
                            title: Text('No corrections found.'),
                          )
                        else
                          ...corrections.map(
                            (c) => ListTile(
                              dense: true,
                              title: Text(
                                '${c['work_date']} • ${c['request_kind']} [${c['status']}]',
                              ),
                              subtitle: Text('${c['reason']}'),
                            ),
                          ),
                        const Divider(),
                        const Text(
                          'Leave History',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                        if (leaves.isEmpty)
                          const ListTile(
                            dense: true,
                            title: Text('No leave requests found.'),
                          )
                        else
                          ...leaves.map(
                            (l) => ListTile(
                              dense: true,
                              title: Text(
                                '${l['leave_type_name']} • ${l['from_date']} to ${l['to_date']} [${l['status']}]',
                              ),
                              subtitle: Text('${l['reason'] ?? ''}'),
                            ),
                          ),
                      ],
                    ),
                    auditLogs.isEmpty
                        ? const Center(
                            child: Text('No audit entries in range.'),
                          )
                        : ListView.separated(
                            itemCount: auditLogs.length,
                            separatorBuilder: (_, _) =>
                                const Divider(height: 1),
                            itemBuilder: (_, i) {
                              final a = auditLogs[i];
                              return ListTile(
                                dense: true,
                                title: Text('${a['action']}'),
                                subtitle: Text(
                                  '${a['created_at']} • ${a['entity_type']}',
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
      actions: [
        if (canCorrect)
          OutlinedButton.icon(
            onPressed: () async {
              Navigator.pop(ctx);
              await showCorrectionSubmitDialog(
                context,
                service: service,
                session: session,
                staffId: staffId,
                workDate: AttendanceService.dateIso(to),
                onSubmitted: onChanged,
              );
            },
            icon: const Icon(Icons.edit_calendar_outlined, size: 16),
            label: const Text('Submit Correction'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Close'),
        ),
      ],
    ),
  );
}

Future<void> showCorrectionSubmitDialog(
  BuildContext context, {
  required AttendanceService service,
  required ClientSession session,
  required String staffId,
  required String workDate,
  required VoidCallback onSubmitted,
}) async {
  await showThqDialog<void>(
    context: context,
    builder: (_) => _CorrectionSubmitDialog(
      service: service,
      session: session,
      staffId: staffId,
      workDate: workDate,
      onSubmitted: onSubmitted,
    ),
  );
}

class _CorrectionSubmitDialog extends StatefulWidget {
  final AttendanceService service;
  final ClientSession session;
  final String staffId;
  final String workDate;
  final VoidCallback onSubmitted;

  const _CorrectionSubmitDialog({
    required this.service,
    required this.session,
    required this.staffId,
    required this.workDate,
    required this.onSubmitted,
  });

  @override
  State<_CorrectionSubmitDialog> createState() =>
      _CorrectionSubmitDialogState();
}

class _CorrectionSubmitDialogState extends State<_CorrectionSubmitDialog> {
  String _kind = 'missing_out';
  late final TextEditingController _dateCtrl;
  final _inCtrl = TextEditingController();
  final _outCtrl = TextEditingController();
  final _reasonCtrl = TextEditingController();
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _dateCtrl = TextEditingController(text: widget.workDate);
  }

  @override
  void dispose() {
    _dateCtrl.dispose();
    _inCtrl.dispose();
    _outCtrl.dispose();
    _reasonCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Submit Attendance Correction'),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<String>(
              isExpanded: true,
              initialValue: _kind,
              decoration: const InputDecoration(labelText: 'Correction Type'),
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
              onChanged: (v) => setState(() => _kind = v ?? _kind),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _dateCtrl,
              decoration: const InputDecoration(
                labelText: 'Work Date (YYYY-MM-DD)',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _inCtrl,
              decoration: const InputDecoration(
                labelText:
                    'Check-In ISO or HH:MM (e.g. 09:00 or 2026-11-30T09:00:00+05:30)',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _outCtrl,
              decoration: const InputDecoration(
                labelText:
                    'Check-Out ISO or HH:MM (e.g. 18:00 or 2026-11-30T18:00:00+05:30)',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _reasonCtrl,
              maxLines: 2,
              decoration: const InputDecoration(labelText: 'Reason *'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving
              ? null
              : () async {
                  if (_reasonCtrl.text.trim().isEmpty) {
                    ThqNotify.error(context, 'Reason required');
                    return;
                  }
                  String? normalizeTime(String raw) {
                    final t = raw.trim();
                    if (t.isEmpty) return null;
                    if (RegExp(r'^([01]?\d|2[0-3]):([0-5]\d)$').hasMatch(t)) {
                      return AttendanceService.combineDateAndHhMmIso(
                        _dateCtrl.text.trim(),
                        t,
                      );
                    }
                    return t;
                  }

                  setState(() => _saving = true);
                  try {
                    final inIso = normalizeTime(_inCtrl.text);
                    final outIso = normalizeTime(_outCtrl.text);
                    await widget.service.workspace(
                      tenantId: widget.session.business.id,
                      action: 'correction_submit',
                      locationId: LocationScopeService.currentForCreate(
                        widget.session,
                      ),
                      data: {
                        'staff_id': widget.staffId,
                        'work_date': _dateCtrl.text.trim(),
                        'request_kind': _kind,
                        'requested_check_in': ?inIso,
                        'requested_check_out': ?outIso,
                        'reason': _reasonCtrl.text.trim(),
                      },
                    );
                    if (context.mounted) Navigator.pop(context);
                    widget.onSubmitted();
                  } catch (e) {
                    if (mounted) {
                      setState(() => _saving = false);
                      if (context.mounted) {
                        ThqNotify.error(context, 'Error', message: '$e');
                      }
                    }
                  }
                },
          child: const Text('Submit for Approval'),
        ),
      ],
    );
  }
}

Future<void> showActivationCodeDialog(
  BuildContext context, {
  required Map<String, dynamic> activationResult,
}) async {
  final bCode = activationResult['business_code']?.toString() ?? '';
  final aCode = activationResult['activation_code']?.toString() ?? '';
  final devCode = activationResult['device_code']?.toString() ?? '';
  await showThqDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Kiosk Activation Credentials'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Enter these one-time credentials on the Android Attendance Kiosk:',
          ),
          const SizedBox(height: 12),
          SelectableText(
            'Device Code: $devCode',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          SelectableText(
            'Business Code: $bCode',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          SelectableText(
            'Activation Code: $aCode',
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
        ],
      ),
      actions: [
        TextButton.icon(
          onPressed: () {
            Clipboard.setData(
              ClipboardData(text: 'Business: $bCode\nCode: $aCode'),
            );
            ThqNotify.success(context, 'Copied activation code');
          },
          icon: const Icon(Icons.copy, size: 16),
          label: const Text('Copy'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Done'),
        ),
      ],
    ),
  );
}
