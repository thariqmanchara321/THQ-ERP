import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:thq_ui/thq_ui.dart';

import '../../models/client_session.dart';
import '../../services/attendance_service.dart';
import '../../services/location_scope_service.dart';

Future<void> showEmployeeAttendanceDetailDialog(
  BuildContext context, {
  required AttendanceService service,
  required ClientSession session,
  required String staffId,
  required DateTime from,
  required DateTime to,
  required bool canCorrect,
  required VoidCallback onChanged,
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

  await showThqDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('${emp['name'] ?? 'Employee'} • ${emp['staff_code'] ?? ''}'),
      content: SizedBox(
        width: 780,
        height: 460,
        child: DefaultTabController(
          length: 2,
          child: Column(
            children: [
              const TabBar(
                tabs: [
                  Tab(text: 'Daily Calculations'),
                  Tab(text: 'Immutable Kiosk Events'),
                ],
              ),
              const SizedBox(height: 8),
              Expanded(
                child: TabBarView(
                  children: [
                    summaries.isEmpty
                        ? const Center(child: Text('No daily summaries in range.'))
                        : ListView.separated(
                            itemCount: summaries.length,
                            separatorBuilder: (_, _) => const Divider(height: 1),
                            itemBuilder: (_, i) {
                              final s = summaries[i];
                              return ListTile(
                                dense: true,
                                title: Text(
                                  '${s['work_date']} • ${s['attendance_status']} (${s['shift_name'] ?? 'Default'})',
                                ),
                                subtitle: Text(
                                  'Net ${AttendanceService.formatMinutes(s['net_work_minutes'])} • Break ${AttendanceService.formatMinutes(s['break_minutes'])} • Late ${s['late_minutes']}m • OT ${s['approved_overtime_minutes']}/${s['eligible_overtime_minutes']}m (${s['overtime_approval_status']})',
                                ),
                                trailing: canCorrect
                                    ? TextButton(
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
                                      )
                                    : null,
                              );
                            },
                          ),
                    events.isEmpty
                        ? const Center(child: Text('No kiosk events recorded.'))
                        : ListView.separated(
                            itemCount: events.length,
                            separatorBuilder: (_, _) => const Divider(height: 1),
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
                                  '${e['event_type']} • ${e['registration_method']} (${e['verification_result']})',
                                ),
                                subtitle: Text(
                                  '${e['event_timestamp']} • Kiosk: ${e['device_name'] ?? 'Manual/Correction'}${e['offline_captured'] == true ? ' • Offline synced' : ''}',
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
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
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
  var kind = 'missing_out';
  final dateCtrl = TextEditingController(text: workDate);
  final inCtrl = TextEditingController();
  final outCtrl = TextEditingController();
  final reasonCtrl = TextEditingController();

  await showThqDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        title: const Text('Submit Attendance Correction'),
        content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: kind,
                decoration: const InputDecoration(labelText: 'Correction Type'),
                items: const [
                  DropdownMenuItem(value: 'missing_in', child: Text('Missing Check-In')),
                  DropdownMenuItem(value: 'missing_out', child: Text('Missing Check-Out')),
                  DropdownMenuItem(value: 'time_correction', child: Text('Time Correction')),
                ],
                onChanged: (v) => setLocal(() => kind = v ?? kind),
              ),
              const SizedBox(height: 8),
              TextField(controller: dateCtrl, decoration: const InputDecoration(labelText: 'Work Date (YYYY-MM-DD)')),
              const SizedBox(height: 8),
              TextField(controller: inCtrl, decoration: const InputDecoration(labelText: 'Check-In ISO (optional, e.g. 2026-11-30T09:00:00+05:30)')),
              const SizedBox(height: 8),
              TextField(controller: outCtrl, decoration: const InputDecoration(labelText: 'Check-Out ISO (optional, e.g. 2026-11-30T18:00:00+05:30)')),
              const SizedBox(height: 8),
              TextField(controller: reasonCtrl, maxLines: 2, decoration: const InputDecoration(labelText: 'Reason *')),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              if (reasonCtrl.text.trim().isEmpty) {
                ThqNotify.error(context, 'Reason required');
                return;
              }
              try {
                await service.workspace(
                  tenantId: session.business.id,
                  action: 'correction_submit',
                  locationId: LocationScopeService.currentForCreate(session),
                  data: {
                    'staff_id': staffId,
                    'work_date': dateCtrl.text.trim(),
                    'request_kind': kind,
                    if (inCtrl.text.trim().isNotEmpty) 'requested_check_in': inCtrl.text.trim(),
                    if (outCtrl.text.trim().isNotEmpty) 'requested_check_out': outCtrl.text.trim(),
                    'reason': reasonCtrl.text.trim(),
                  },
                );
                if (ctx.mounted) Navigator.pop(ctx);
                onSubmitted();
              } catch (e) {
                if (context.mounted) ThqNotify.error(context, 'Error', message: '$e');
              }
            },
            child: const Text('Submit for Approval'),
          ),
        ],
      ),
    ),
  );
  dateCtrl.dispose();
  inCtrl.dispose();
  outCtrl.dispose();
  reasonCtrl.dispose();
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
          const Text('Enter these one-time credentials on the Android Attendance Kiosk:'),
          const SizedBox(height: 12),
          SelectableText('Device Code: $devCode', style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          SelectableText('Business Code: $bCode', style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          SelectableText('Activation Code: $aCode', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        ],
      ),
      actions: [
        TextButton.icon(
          onPressed: () {
            Clipboard.setData(ClipboardData(text: 'Business: $bCode\nCode: $aCode'));
            ThqNotify.success(context, 'Copied activation code');
          },
          icon: const Icon(Icons.copy, size: 16),
          label: const Text('Copy'),
        ),
        FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done')),
      ],
    ),
  );
}
