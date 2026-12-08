import 'package:erp_core/erp_core.dart';
import 'package:flutter/material.dart';
import 'package:thq_ui/thq_ui.dart';

import '../../models/client_session.dart';
import '../../services/attendance_service.dart';
import '../../services/location_scope_service.dart';

class _ManualBreakDraft {
  final TextEditingController startCtrl;
  final TextEditingController endCtrl;
  bool nextDay = false;

  _ManualBreakDraft({String start = '13:00', String end = '13:30'})
    : startCtrl = TextEditingController(text: start),
      endCtrl = TextEditingController(text: end);

  void dispose() {
    startCtrl.dispose();
    endCtrl.dispose();
  }
}

const List<String> _attendanceStatuses = [
  'present',
  'half_day',
  'absent',
  'paid_leave',
  'unpaid_leave',
  'holiday',
  'weekly_off',
  'missing_punch',
];

String _statusLabel(String raw) => raw
    .split('_')
    .map((w) => w.isEmpty ? '' : '${w[0].toUpperCase()}${w.substring(1)}')
    .join(' ');

DateTime? _tryParseHhMmDate(
  String dateIsoStr,
  String hhMm, {
  bool nextDay = false,
}) {
  final trimmed = hhMm.trim();
  if (trimmed.isEmpty) return null;
  final m = RegExp(r'^([01]?\d|2[0-3]):([0-5]\d)$').firstMatch(trimmed);
  if (m == null) return null;
  final iso = AttendanceService.combineDateAndHhMmIso(
    dateIsoStr,
    trimmed,
    nextDay: nextDay,
  );
  return DateTime.tryParse(iso)?.toUtc();
}

AttendancePolicyConfig _policyFromMap(Map<String, dynamic>? row) {
  if (row == null || row.isEmpty) return const AttendancePolicyConfig();
  final rawMode = row['break_deduction_mode']?.toString() ?? 'actual_unpaid';
  final mode = BreakDeductionMode.values.firstWhere(
    (e) => e.wire == rawMode,
    orElse: () => BreakDeductionMode.actualUnpaid,
  );
  return AttendancePolicyConfig(
    graceLateMinutes: (row['grace_late_minutes'] as num?)?.toInt() ?? 10,
    graceEarlyMinutes: (row['grace_early_minutes'] as num?)?.toInt() ?? 10,
    halfDayThresholdMinutes:
        (row['half_day_threshold_minutes'] as num?)?.toInt() ?? 240,
    fullDayThresholdMinutes:
        (row['full_day_threshold_minutes'] as num?)?.toInt() ?? 450,
    overtimeThresholdMinutes:
        (row['overtime_threshold_minutes'] as num?)?.toInt() ?? 480,
    minOvertimeBlockMinutes:
        (row['min_overtime_block_minutes'] as num?)?.toInt() ?? 15,
    overtimeRequiresApproval: row['overtime_requires_approval'] != false,
    breakDeductionMode: mode,
  );
}

Future<void> _pickHhMm(BuildContext context, TextEditingController ctrl) async {
  final parts = ctrl.text.trim().split(':');
  final initial = TimeOfDay(
    hour: (int.tryParse(parts.isNotEmpty ? parts[0] : '') ?? 9).clamp(0, 23),
    minute: (int.tryParse(parts.length > 1 ? parts[1] : '') ?? 0).clamp(0, 59),
  );
  final picked = await showTimePicker(context: context, initialTime: initial);
  if (picked != null) {
    ctrl.text =
        '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
  }
}

/// Opens a complete dialog for creating or editing a manual attendance record,
/// supporting punch + break entry, overnight shifts, status-only overrides, and
/// live deterministic calculation previews via [AttendanceCalculationEngine].
Future<bool> showManualAttendanceDialog(
  BuildContext context, {
  required AttendanceService service,
  required ClientSession session,
  required List<Map<String, dynamic>> staffList,
  required List<Map<String, dynamic>> shifts,
  required List<Map<String, dynamic>> policies,
  String? preselectedStaffId,
  String? preselectedDate,
  bool isEdit = false,
  Map<String, dynamic>? existingSummary,
  List<Map<String, dynamic>> existingEvents = const [],
  bool canStatusChange = true,
  VoidCallback? onSaved,
}) async {
  final res = await showThqDialog<bool>(
    context: context,
    builder: (_) => _ManualAttendanceDialog(
      service: service,
      session: session,
      staffList: staffList,
      shifts: shifts,
      policies: policies,
      preselectedStaffId: preselectedStaffId,
      preselectedDate: preselectedDate,
      isEdit: isEdit,
      existingSummary: existingSummary,
      existingEvents: existingEvents,
      canStatusChange: canStatusChange,
      onSaved: onSaved,
    ),
  );
  return res ?? false;
}

class _ManualAttendanceDialog extends StatefulWidget {
  final AttendanceService service;
  final ClientSession session;
  final List<Map<String, dynamic>> staffList;
  final List<Map<String, dynamic>> shifts;
  final List<Map<String, dynamic>> policies;
  final String? preselectedStaffId;
  final String? preselectedDate;
  final bool isEdit;
  final Map<String, dynamic>? existingSummary;
  final List<Map<String, dynamic>> existingEvents;
  final bool canStatusChange;
  final VoidCallback? onSaved;

  const _ManualAttendanceDialog({
    required this.service,
    required this.session,
    required this.staffList,
    required this.shifts,
    required this.policies,
    required this.preselectedStaffId,
    required this.preselectedDate,
    required this.isEdit,
    required this.existingSummary,
    required this.existingEvents,
    required this.canStatusChange,
    required this.onSaved,
  });

  @override
  State<_ManualAttendanceDialog> createState() =>
      _ManualAttendanceDialogState();
}

class _ManualAttendanceDialogState extends State<_ManualAttendanceDialog> {
  late final List<Map<String, dynamic>> _activeStaff;
  late final List<ClientLocationAccess> _writableLocs;
  String? _staffId;
  String? _locId;
  late String _workDate;

  late final TextEditingController _dateCtrl;
  late final TextEditingController _inCtrl;
  late final TextEditingController _outCtrl;
  late final TextEditingController _payDaysCtrl;
  late final TextEditingController _payHoursCtrl;
  late final TextEditingController _otCtrl;
  late final TextEditingController _reasonCtrl;
  late final TextEditingController _notesCtrl;
  final List<_ManualBreakDraft> _extraSessions = [];
  final List<_ManualBreakDraft> _breakDrafts = [];

  bool _outNextDay = false;
  bool _statusOnlyMode = false;
  bool _replaceExisting = false;
  bool _isOffsite = false;
  bool _allowConflict = false;
  bool _applyStatusOverride = false;
  bool _clearOverride = false;
  String _overrideStatus = 'present';
  bool _saving = false;
  String? _formError;

  @override
  void initState() {
    super.initState();
    _activeStaff = widget.staffList
        .where((s) => s['active'] != false && s['id'] != null)
        .toList();
    _writableLocs = LocationScopeService.writableLocations(widget.session);
    _staffId =
        widget.preselectedStaffId ??
        widget.existingSummary?['staff_id']?.toString() ??
        (_activeStaff.isNotEmpty ? _activeStaff.first['id']?.toString() : null);
    _locId =
        widget.existingSummary?['location_id']?.toString() ??
        LocationScopeService.currentForCreate(widget.session);

    _workDate =
        widget.preselectedDate ??
        widget.existingSummary?['work_date']?.toString() ??
        AttendanceService.dateIso(DateTime.now());
    _dateCtrl = TextEditingController(text: _workDate);

    final existingInIso =
        widget.existingSummary?['first_check_in']?.toString() ?? '';
    final existingOutIso =
        widget.existingSummary?['last_check_out']?.toString() ?? '';
    _inCtrl = TextEditingController(
      text: existingInIso.isNotEmpty
          ? AttendanceService.formatTimeLocal(existingInIso)
          : '09:00',
    );
    _outCtrl = TextEditingController(
      text: existingOutIso.isNotEmpty
          ? AttendanceService.formatTimeLocal(existingOutIso)
          : '18:00',
    );

    if (existingInIso.isNotEmpty && existingOutIso.isNotEmpty) {
      final inDt = DateTime.tryParse(existingInIso)?.toLocal();
      final outDt = DateTime.tryParse(existingOutIso)?.toLocal();
      if (inDt != null &&
          outDt != null &&
          DateTime(
            outDt.year,
            outDt.month,
            outDt.day,
          ).isAfter(DateTime(inDt.year, inDt.month, inDt.day))) {
        _outNextDay = true;
      }
    }

    final activeBreaks = widget.existingEvents
        .where(
          (e) =>
              e['is_voided'] != true &&
              (e['event_type'] == 'BREAK_START' ||
                  e['event_type'] == 'BREAK_END'),
        )
        .toList();
    String? openStart;
    for (final ev in activeBreaks) {
      if (ev['event_type'] == 'BREAK_START') {
        openStart = ev['event_timestamp']?.toString();
      } else if (ev['event_type'] == 'BREAK_END' && openStart != null) {
        _breakDrafts.add(
          _ManualBreakDraft(
            start: AttendanceService.formatTimeLocal(openStart),
            end: AttendanceService.formatTimeLocal(ev['event_timestamp']),
          ),
        );
        openStart = null;
      }
    }

    // Populate additional work sessions if editing a split/multi-session day
    final activeWork = widget.existingEvents
        .where(
          (e) =>
              e['is_voided'] != true &&
              (e['event_type'] == 'CHECK_IN' || e['event_type'] == 'CHECK_OUT'),
        )
        .toList();
    final sessionPairs = <(String?, String?)>[];
    String? sessIn;
    for (final ev in activeWork) {
      if (ev['event_type'] == 'CHECK_IN') {
        if (sessIn != null) sessionPairs.add((sessIn, null));
        sessIn = ev['event_timestamp']?.toString();
      } else if (ev['event_type'] == 'CHECK_OUT') {
        sessionPairs.add((sessIn, ev['event_timestamp']?.toString()));
        sessIn = null;
      }
    }
    if (sessIn != null) sessionPairs.add((sessIn, null));
    if (sessionPairs.length > 1) {
      _inCtrl.text = sessionPairs.first.$1 != null
          ? AttendanceService.formatTimeLocal(sessionPairs.first.$1!)
          : '';
      _outCtrl.text = sessionPairs.first.$2 != null
          ? AttendanceService.formatTimeLocal(sessionPairs.first.$2!)
          : '';
      for (var i = 1; i < sessionPairs.length; i++) {
        _extraSessions.add(
          _ManualBreakDraft(
            start: sessionPairs[i].$1 != null
                ? AttendanceService.formatTimeLocal(sessionPairs[i].$1!)
                : '14:00',
            end: sessionPairs[i].$2 != null
                ? AttendanceService.formatTimeLocal(sessionPairs[i].$2!)
                : '18:00',
          ),
        );
      }
    }

    _statusOnlyMode =
        widget.isEdit &&
        widget.existingSummary != null &&
        widget.existingSummary!['first_check_in'] == null &&
        widget.existingSummary!['last_check_out'] == null &&
        (widget.existingSummary!['override_status'] != null ||
            widget.existingSummary!['attendance_status'] != null ||
            widget.existingSummary!['status'] != null);
    _replaceExisting = widget.isEdit;
    _applyStatusOverride =
        _statusOnlyMode || widget.existingSummary?['override_status'] != null;
    _overrideStatus =
        widget.existingSummary?['override_status']?.toString() ??
        widget.existingSummary?['attendance_status']?.toString() ??
        widget.existingSummary?['status']?.toString() ??
        'present';

    _payDaysCtrl = TextEditingController(
      text:
          widget.existingSummary?['override_payable_day_fraction']
              ?.toString() ??
          '',
    );
    _payHoursCtrl = TextEditingController(
      text: widget.existingSummary?['override_payable_hours']?.toString() ?? '',
    );
    _otCtrl = TextEditingController(
      text:
          widget.existingSummary?['override_overtime_minutes']?.toString() ??
          '',
    );
    _reasonCtrl = TextEditingController();
    _notesCtrl = TextEditingController(
      text: widget.existingSummary?['manual_notes']?.toString() ?? '',
    );
  }

  @override
  void dispose() {
    _dateCtrl.dispose();
    _inCtrl.dispose();
    _outCtrl.dispose();
    _payDaysCtrl.dispose();
    _payHoursCtrl.dispose();
    _otCtrl.dispose();
    _reasonCtrl.dispose();
    _notesCtrl.dispose();
    for (final s in _extraSessions) {
      s.dispose();
    }
    for (final b in _breakDrafts) {
      b.dispose();
    }
    super.dispose();
  }

  AttendanceDayCalculation? _buildPreview() {
    if (_statusOnlyMode) return null;
    final d = _dateCtrl.text.trim();
    if (DateTime.tryParse(d) == null) return null;
    final inUtc = _tryParseHhMmDate(d, _inCtrl.text);
    final outUtc = _tryParseHhMmDate(d, _outCtrl.text, nextDay: _outNextDay);
    final evs = <AttendanceEventInput>[];
    var seq = 0;
    if (inUtc != null) {
      evs.add(
        AttendanceEventInput(
          eventUuid: 'preview-in',
          type: AttendanceEventType.checkIn,
          timestampUtc: inUtc,
          sequenceNo: seq++,
        ),
      );
    }
    for (var i = 0; i < _breakDrafts.length; i++) {
      final b = _breakDrafts[i];
      final bs = _tryParseHhMmDate(d, b.startCtrl.text, nextDay: b.nextDay);
      final be = _tryParseHhMmDate(d, b.endCtrl.text, nextDay: b.nextDay);
      if (bs != null && be != null && be.isAfter(bs)) {
        evs.add(
          AttendanceEventInput(
            eventUuid: 'preview-bs-$i',
            type: AttendanceEventType.breakStart,
            timestampUtc: bs,
            sequenceNo: seq++,
          ),
        );
        evs.add(
          AttendanceEventInput(
            eventUuid: 'preview-be-$i',
            type: AttendanceEventType.breakEnd,
            timestampUtc: be,
            sequenceNo: seq++,
          ),
        );
      }
    }
    if (outUtc != null) {
      evs.add(
        AttendanceEventInput(
          eventUuid: 'preview-out',
          type: AttendanceEventType.checkOut,
          timestampUtc: outUtc,
          sequenceNo: seq++,
        ),
      );
    }
    for (var i = 0; i < _extraSessions.length; i++) {
      final s = _extraSessions[i];
      final si = _tryParseHhMmDate(d, s.startCtrl.text, nextDay: s.nextDay);
      final so = _tryParseHhMmDate(d, s.endCtrl.text, nextDay: s.nextDay);
      if (si != null) {
        evs.add(
          AttendanceEventInput(
            eventUuid: 'preview-in-$i',
            type: AttendanceEventType.checkIn,
            timestampUtc: si,
            sequenceNo: seq++,
          ),
        );
      }
      if (so != null) {
        evs.add(
          AttendanceEventInput(
            eventUuid: 'preview-out-$i',
            type: AttendanceEventType.checkOut,
            timestampUtc: so,
            sequenceNo: seq++,
          ),
        );
      }
    }
    final policyRow = widget.policies.cast<Map<String, dynamic>?>().firstWhere(
      (p) => p?['location_id']?.toString() == _locId,
      orElse: () => widget.policies.isNotEmpty ? widget.policies.first : null,
    );
    final shiftId = widget.existingSummary?['shift_id']?.toString();
    final shiftRow = shiftId != null
        ? widget.shifts.cast<Map<String, dynamic>?>().firstWhere(
            (s) => s?['id']?.toString() == shiftId,
            orElse: () => null,
          )
        : null;
    AttendanceShift? shiftModel;
    if (shiftRow != null) {
      int? parseTime(dynamic v) {
        final raw = v?.toString() ?? '';
        final parts = raw.split(':');
        if (parts.length < 2) return null;
        final h = int.tryParse(parts[0]);
        final m = int.tryParse(parts[1]);
        if (h == null || m == null) return null;
        return h * 60 + m;
      }

      shiftModel = AttendanceShift(
        id: shiftRow['id'].toString(),
        code: shiftRow['shift_code']?.toString() ?? 'SH',
        name: shiftRow['name']?.toString() ?? 'Shift',
        type: AttendanceShiftType.values.firstWhere(
          (e) => e.wire == shiftRow['shift_type']?.toString(),
          orElse: () => AttendanceShiftType.general,
        ),
        startMinuteOfDay: parseTime(shiftRow['start_time']),
        endMinuteOfDay: parseTime(shiftRow['end_time']),
        crossesMidnight: shiftRow['crosses_midnight'] == true,
        halfDayMinutes: (shiftRow['half_day_minutes'] as num?)?.toInt() ?? 240,
        fullDayMinutes: (shiftRow['full_day_minutes'] as num?)?.toInt() ?? 450,
        graceLateMinutes:
            (shiftRow['grace_late_minutes'] as num?)?.toInt() ?? 10,
        graceEarlyMinutes:
            (shiftRow['grace_early_minutes'] as num?)?.toInt() ?? 10,
        overtimeAfterMinutes:
            (shiftRow['overtime_after_minutes'] as num?)?.toInt() ?? 480,
      );
    }
    return const AttendanceCalculationEngine().calculateDay(
      workDate: DateTime.parse(d),
      events: evs,
      policy: _policyFromMap(policyRow),
      shift: shiftModel,
      timezoneOffset: DateTime.now().timeZoneOffset,
    );
  }

  Future<void> _submit() async {
    final reason = _reasonCtrl.text.trim();
    final d = _dateCtrl.text.trim();
    if (_staffId == null || _staffId!.isEmpty) {
      setState(() => _formError = 'Please select an employee.');
      return;
    }
    if (DateTime.tryParse(d) == null) {
      setState(() => _formError = 'Enter a valid YYYY-MM-DD work date.');
      return;
    }
    if (reason.isEmpty) {
      setState(() => _formError = 'An audit reason is mandatory.');
      return;
    }

    final payload = <String, dynamic>{
      'staff_id': _staffId,
      'work_date': d,
      if (_locId != null && _locId!.isNotEmpty) 'location_id': _locId,
      'reason': reason,
      if (_notesCtrl.text.trim().isNotEmpty) 'notes': _notesCtrl.text.trim(),
      'replace_existing': _replaceExisting,
      'is_offsite': _isOffsite,
      'allow_conflict': _allowConflict,
    };

    if (_statusOnlyMode) {
      if (_replaceExisting) {
        payload['clear_punches'] = true;
      }
    } else {
      final inRaw = _inCtrl.text.trim();
      final outRaw = _outCtrl.text.trim();
      if (inRaw.isEmpty && outRaw.isEmpty) {
        setState(
          () => _formError =
              'Enter at least Check-In or Check-Out (or switch to Status Only).',
        );
        return;
      }
      if (inRaw.isNotEmpty && _tryParseHhMmDate(d, inRaw) == null) {
        setState(() => _formError = 'Check-In must be HH:MM.');
        return;
      }
      if (outRaw.isNotEmpty &&
          _tryParseHhMmDate(d, outRaw, nextDay: _outNextDay) == null) {
        setState(() => _formError = 'Check-Out must be HH:MM.');
        return;
      }
      if (inRaw.isNotEmpty && outRaw.isNotEmpty) {
        final tIn = _tryParseHhMmDate(d, inRaw)!;
        final tOut = _tryParseHhMmDate(d, outRaw, nextDay: _outNextDay)!;
        if (!tOut.isAfter(tIn)) {
          setState(
            () => _formError =
                'Check-Out must be strictly after Check-In (enable Next Day Out for overnight).',
          );
          return;
        }
      }
      if (_extraSessions.isEmpty) {
        if (inRaw.isNotEmpty) {
          payload['check_in_at'] = AttendanceService.combineDateAndHhMmIso(
            d,
            inRaw,
          );
        }
        if (outRaw.isNotEmpty) {
          payload['check_out_at'] = AttendanceService.combineDateAndHhMmIso(
            d,
            outRaw,
            nextDay: _outNextDay,
          );
        }
      } else {
        final sessionsPayload = <Map<String, dynamic>>[
          {
            if (inRaw.isNotEmpty)
              'check_in_at': AttendanceService.combineDateAndHhMmIso(d, inRaw),
            if (outRaw.isNotEmpty)
              'check_out_at': AttendanceService.combineDateAndHhMmIso(
                d,
                outRaw,
                nextDay: _outNextDay,
              ),
          },
        ];
        for (final s in _extraSessions) {
          final siRaw = s.startCtrl.text.trim();
          final soRaw = s.endCtrl.text.trim();
          if (siRaw.isEmpty && soRaw.isEmpty) {
            setState(
              () => _formError = 'Extra session needs Start or End (HH:MM).',
            );
            return;
          }
          final si = siRaw.isNotEmpty
              ? _tryParseHhMmDate(d, siRaw, nextDay: s.nextDay)
              : null;
          final so = soRaw.isNotEmpty
              ? _tryParseHhMmDate(d, soRaw, nextDay: s.nextDay)
              : null;
          if ((siRaw.isNotEmpty && si == null) ||
              (soRaw.isNotEmpty && so == null)) {
            setState(() => _formError = 'Extra session times must be HH:MM.');
            return;
          }
          if (si != null && so != null && !so.isAfter(si)) {
            setState(
              () =>
                  _formError = 'Extra session Check-Out must follow Check-In.',
            );
            return;
          }
          sessionsPayload.add({
            if (siRaw.isNotEmpty)
              'check_in_at': AttendanceService.combineDateAndHhMmIso(
                d,
                siRaw,
                nextDay: s.nextDay,
              ),
            if (soRaw.isNotEmpty)
              'check_out_at': AttendanceService.combineDateAndHhMmIso(
                d,
                soRaw,
                nextDay: s.nextDay,
              ),
          });
        }
        payload['sessions'] = sessionsPayload;
      }
      final breaksPayload = <Map<String, dynamic>>[];
      for (final b in _breakDrafts) {
        final bs = _tryParseHhMmDate(d, b.startCtrl.text, nextDay: b.nextDay);
        final be = _tryParseHhMmDate(d, b.endCtrl.text, nextDay: b.nextDay);
        if (bs == null || be == null || !be.isAfter(bs)) {
          setState(
            () => _formError = 'Each break needs valid Start < End (HH:MM).',
          );
          return;
        }
        breaksPayload.add({
          'break_start': AttendanceService.combineDateAndHhMmIso(
            d,
            b.startCtrl.text,
            nextDay: b.nextDay,
          ),
          'break_end': AttendanceService.combineDateAndHhMmIso(
            d,
            b.endCtrl.text,
            nextDay: b.nextDay,
          ),
        });
      }
      if (breaksPayload.isNotEmpty) {
        payload['breaks'] = breaksPayload;
      }
    }

    if (widget.canStatusChange && (_applyStatusOverride || _statusOnlyMode)) {
      payload['clear_override'] = _clearOverride;
      if (!_clearOverride) {
        payload['override_status'] = _overrideStatus;
        if (_payDaysCtrl.text.trim().isNotEmpty) {
          final pd = double.tryParse(_payDaysCtrl.text.trim());
          if (pd == null || pd < 0 || pd > 1.0) {
            setState(
              () => _formError = 'Payable Days must be between 0 and 1.0.',
            );
            return;
          }
          payload['override_payable_day_fraction'] = pd;
        }
        if (_payHoursCtrl.text.trim().isNotEmpty) {
          final ph = double.tryParse(_payHoursCtrl.text.trim());
          if (ph == null || ph < 0 || ph > 24.0) {
            setState(
              () => _formError = 'Payable Hours must be between 0 and 24.',
            );
            return;
          }
          payload['override_payable_hours'] = ph;
        }
        if (_otCtrl.text.trim().isNotEmpty) {
          final ot = int.tryParse(_otCtrl.text.trim());
          if (ot == null || ot < 0) {
            setState(() => _formError = 'Approved OT Mins must be >= 0.');
            return;
          }
          payload['approved_overtime_minutes'] = ot;
        }
      }
    }

    setState(() {
      _saving = true;
      _formError = null;
    });
    try {
      await widget.service.manualEntry(
        tenantId: widget.session.business.id,
        isEdit: widget.isEdit || _replaceExisting,
        locationId: _locId,
        payload: payload,
      );
      if (mounted) {
        ThqNotify.success(
          context,
          widget.isEdit ? 'Attendance updated' : 'Manual attendance saved',
        );
        Navigator.pop(context, true);
      }
      widget.onSaved?.call();
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _formError = '$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final preview = _buildPreview();
    return AlertDialog(
      title: Text(
        widget.isEdit
            ? 'Edit Attendance Record ($_workDate)'
            : 'Add Manual Attendance',
      ),
      content: SizedBox(
        width: 640,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: DropdownButtonFormField<String>(
                      initialValue: _staffId,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Employee *',
                        isDense: true,
                      ),
                      items: _activeStaff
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
                      onChanged: widget.isEdit
                          ? null
                          : (v) {
                              final selected = _activeStaff
                                  .cast<Map<String, dynamic>?>()
                                  .firstWhere(
                                    (s) => s?['id']?.toString() == v,
                                    orElse: () => null,
                                  );
                              setState(() {
                                _staffId = v;
                                if (selected?['location_id'] != null) {
                                  _locId = selected!['location_id'].toString();
                                }
                              });
                            },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 2,
                    child: DropdownButtonFormField<String>(
                      initialValue: _writableLocs.any((l) => l.id == _locId)
                          ? _locId
                          : (_writableLocs.isNotEmpty
                                ? _writableLocs.first.id
                                : null),
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Branch',
                        isDense: true,
                      ),
                      items: _writableLocs
                          .map(
                            (l) => DropdownMenuItem<String>(
                              value: l.id,
                              child: Text(
                                '${l.code} • ${l.name}',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (v) => setState(() => _locId = v),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _dateCtrl,
                      readOnly: widget.isEdit,
                      decoration: InputDecoration(
                        labelText: 'Work Date (YYYY-MM-DD) *',
                        isDense: true,
                        suffixIcon: widget.isEdit
                            ? null
                            : IconButton(
                                icon: const Icon(
                                  Icons.calendar_today,
                                  size: 16,
                                ),
                                onPressed: () async {
                                  final init =
                                      DateTime.tryParse(_dateCtrl.text) ??
                                      DateTime.now();
                                  final picked = await showDatePicker(
                                    context: context,
                                    initialDate: init,
                                    firstDate: DateTime.now().subtract(
                                      const Duration(days: 365),
                                    ),
                                    lastDate: DateTime.now().add(
                                      const Duration(days: 30),
                                    ),
                                  );
                                  if (picked != null && mounted) {
                                    setState(
                                      () => _dateCtrl.text =
                                          AttendanceService.dateIso(picked),
                                    );
                                  }
                                },
                              ),
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  const SizedBox(width: 10),
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: false, label: Text('Punches')),
                      ButtonSegment(value: true, label: Text('Status Only')),
                    ],
                    selected: {_statusOnlyMode},
                    onSelectionChanged: widget.canStatusChange
                        ? (s) => setState(() {
                            _statusOnlyMode = s.first;
                            if (_statusOnlyMode) _applyStatusOverride = true;
                          })
                        : null,
                  ),
                ],
              ),
              if (!_statusOnlyMode) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _inCtrl,
                        decoration: InputDecoration(
                          labelText: 'Check-In (HH:MM)',
                          isDense: true,
                          suffixIcon: IconButton(
                            icon: const Icon(Icons.schedule, size: 16),
                            onPressed: () async {
                              await _pickHhMm(context, _inCtrl);
                              if (mounted) setState(() {});
                            },
                          ),
                        ),
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _outCtrl,
                        decoration: InputDecoration(
                          labelText: 'Check-Out (HH:MM)',
                          isDense: true,
                          suffixIcon: IconButton(
                            icon: const Icon(Icons.schedule, size: 16),
                            onPressed: () async {
                              await _pickHhMm(context, _outCtrl);
                              if (mounted) setState(() {});
                            },
                          ),
                        ),
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilterChip(
                      label: const Text('Next Day Out'),
                      selected: _outNextDay,
                      onSelected: (v) => setState(() => _outNextDay = v),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Work Sessions (${1 + _extraSessions.length})',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    TextButton.icon(
                      onPressed: () => setState(
                        () => _extraSessions.add(
                          _ManualBreakDraft(start: '14:00', end: '18:00'),
                        ),
                      ),
                      icon: const Icon(Icons.add, size: 16),
                      label: const Text('Add Session'),
                    ),
                  ],
                ),
                for (var i = 0; i < _extraSessions.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _extraSessions[i].startCtrl,
                            decoration: const InputDecoration(
                              labelText: 'Session In (HH:MM)',
                              isDense: true,
                            ),
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: _extraSessions[i].endCtrl,
                            decoration: const InputDecoration(
                              labelText: 'Session Out (HH:MM)',
                              isDense: true,
                            ),
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                        Checkbox(
                          value: _extraSessions[i].nextDay,
                          onChanged: (v) => setState(
                            () => _extraSessions[i].nextDay = v ?? false,
                          ),
                        ),
                        const Text('+1d', style: TextStyle(fontSize: 12)),
                        IconButton(
                          tooltip: 'Remove session',
                          icon: const Icon(Icons.delete_outline, size: 18),
                          onPressed: () => setState(() {
                            final removed = _extraSessions.removeAt(i);
                            removed.dispose();
                          }),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'Break Sessions',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    TextButton.icon(
                      onPressed: () =>
                          setState(() => _breakDrafts.add(_ManualBreakDraft())),
                      icon: const Icon(Icons.add, size: 16),
                      label: const Text('Add Break'),
                    ),
                  ],
                ),
                for (var i = 0; i < _breakDrafts.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _breakDrafts[i].startCtrl,
                            decoration: const InputDecoration(
                              labelText: 'Break Start (HH:MM)',
                              isDense: true,
                            ),
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: _breakDrafts[i].endCtrl,
                            decoration: const InputDecoration(
                              labelText: 'Break End (HH:MM)',
                              isDense: true,
                            ),
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                        Checkbox(
                          value: _breakDrafts[i].nextDay,
                          onChanged: (v) => setState(
                            () => _breakDrafts[i].nextDay = v ?? false,
                          ),
                        ),
                        const Text('+1d', style: TextStyle(fontSize: 12)),
                        IconButton(
                          tooltip: 'Remove break',
                          icon: const Icon(Icons.delete_outline, size: 18),
                          onPressed: () => setState(() {
                            final removed = _breakDrafts.removeAt(i);
                            removed.dispose();
                          }),
                        ),
                      ],
                    ),
                  ),
                if (preview != null) ...[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      color: Theme.of(context)
                          .colorScheme
                          .surfaceContainerHighest
                          .withValues(alpha: 0.55),
                    ),
                    child: Wrap(
                      spacing: 14,
                      runSpacing: 6,
                      children: [
                        Text(
                          'Preview: ${_statusLabel(preview.status.wire)}',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        Text(
                          'Gross: ${AttendanceService.formatMinutes(preview.grossMinutes)}',
                        ),
                        Text(
                          'Break: ${AttendanceService.formatMinutes(preview.breakMinutes)}',
                        ),
                        Text(
                          'Net Work: ${AttendanceService.formatMinutes(preview.netWorkMinutes)}',
                        ),
                        Text(
                          'Payable: ${preview.payableDayFraction}d / ${preview.payableHours}h',
                        ),
                        if (preview.lateMinutes > 0)
                          Text('Late: ${preview.lateMinutes}m'),
                        if (preview.eligibleOvertimeMinutes > 0)
                          Text(
                            'Eligible OT: ${AttendanceService.formatMinutes(preview.eligibleOvertimeMinutes)}',
                          ),
                      ],
                    ),
                  ),
                ],
              ],
              if (widget.canStatusChange) ...[
                const SizedBox(height: 8),
                if (!_statusOnlyMode)
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: _applyStatusOverride,
                    title: const Text(
                      'Apply explicit status / payable override',
                    ),
                    onChanged: (v) => setState(() => _applyStatusOverride = v),
                  ),
                if (_applyStatusOverride || _statusOnlyMode) ...[
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          isExpanded: true,
                          initialValue:
                              _attendanceStatuses.contains(_overrideStatus)
                              ? _overrideStatus
                              : 'present',
                          decoration: const InputDecoration(
                            labelText: 'Effective Status',
                            isDense: true,
                          ),
                          items: _attendanceStatuses
                              .map(
                                (s) => DropdownMenuItem(
                                  value: s,
                                  child: Text(_statusLabel(s)),
                                ),
                              )
                              .toList(),
                          onChanged: (v) => setState(
                            () => _overrideStatus = v ?? _overrideStatus,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _payDaysCtrl,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Payable Days (opt)',
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _payHoursCtrl,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Payable Hours (opt)',
                            isDense: true,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _otCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Approved OT Mins (opt)',
                            isDense: true,
                          ),
                        ),
                      ),
                      if (widget.isEdit &&
                          widget.existingSummary?['override_status'] != null)
                        Expanded(
                          child: CheckboxListTile(
                            dense: true,
                            value: _clearOverride,
                            title: const Text('Clear Existing Override'),
                            onChanged: (v) =>
                                setState(() => _clearOverride = v ?? false),
                          ),
                        ),
                    ],
                  ),
                ],
              ],
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  FilterChip(
                    label: const Text('Replace Existing Day Punches'),
                    selected: _replaceExisting,
                    onSelected: (v) => setState(() => _replaceExisting = v),
                  ),
                  FilterChip(
                    label: const Text('Off-site Approved Duty'),
                    selected: _isOffsite,
                    onSelected: (v) => setState(() => _isOffsite = v),
                  ),
                  FilterChip(
                    label: const Text('Override Leave Conflict'),
                    selected: _allowConflict,
                    onSelected: (v) => setState(() => _allowConflict = v),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _reasonCtrl,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Mandatory Audit Reason *',
                  hintText:
                      'e.g. Field client visit, kiosk power outage, forgotten out punch',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _notesCtrl,
                decoration: const InputDecoration(
                  labelText: 'Additional Remarks (optional)',
                  isDense: true,
                ),
              ),
              if (_formError != null) ...[
                const SizedBox(height: 8),
                Text(
                  _formError!,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving ? null : _submit,
          child: Text(
            _saving
                ? 'Saving...'
                : (widget.isEdit ? 'Save Adjustment' : 'Save Attendance'),
          ),
        ),
      ],
    );
  }
}

/// Bulk manual attendance dialog with preview confirmation and per-employee error reporting.
Future<bool> showBulkAttendanceDialog(
  BuildContext context, {
  required AttendanceService service,
  required ClientSession session,
  required List<Map<String, dynamic>> staffList,
  String? preselectedDate,
  VoidCallback? onSaved,
}) async {
  final res = await showThqDialog<bool>(
    context: context,
    builder: (_) => _BulkAttendanceDialog(
      service: service,
      session: session,
      staffList: staffList,
      preselectedDate: preselectedDate,
      onSaved: onSaved,
    ),
  );
  return res ?? false;
}

class _BulkAttendanceDialog extends StatefulWidget {
  final AttendanceService service;
  final ClientSession session;
  final List<Map<String, dynamic>> staffList;
  final String? preselectedDate;
  final VoidCallback? onSaved;

  const _BulkAttendanceDialog({
    required this.service,
    required this.session,
    required this.staffList,
    required this.preselectedDate,
    required this.onSaved,
  });

  @override
  State<_BulkAttendanceDialog> createState() => _BulkAttendanceDialogState();
}

class _BulkAttendanceDialogState extends State<_BulkAttendanceDialog> {
  late final List<Map<String, dynamic>> _activeStaff;
  late final Map<String, String> _staffNames;
  final Set<String> _selectedIds = {};
  String _search = '';

  late final TextEditingController _dateCtrl;
  late final TextEditingController _inCtrl;
  late final TextEditingController _outCtrl;
  late final TextEditingController _breakStartCtrl;
  late final TextEditingController _breakEndCtrl;
  late final TextEditingController _reasonCtrl;

  bool _statusOnly = false;
  String _overrideStatus = 'present';
  bool _outNextDay = false;
  bool _includeBreak = false;
  bool _replaceExisting = false;
  bool _isOffsite = false;
  bool _allowConflict = false;

  bool _previewStep = false;
  bool _running = false;
  String? _formError;
  Map<String, dynamic>? _bulkResult;

  @override
  void initState() {
    super.initState();
    _activeStaff = widget.staffList
        .where((s) => s['active'] != false && s['id'] != null)
        .toList();
    _staffNames = {
      for (final s in _activeStaff)
        s['id'].toString(): '${s['staff_code'] ?? ''} • ${s['name'] ?? ''}',
    };
    _dateCtrl = TextEditingController(
      text: widget.preselectedDate ?? AttendanceService.dateIso(DateTime.now()),
    );
    _inCtrl = TextEditingController(text: '09:00');
    _outCtrl = TextEditingController(text: '18:00');
    _breakStartCtrl = TextEditingController(text: '13:00');
    _breakEndCtrl = TextEditingController(text: '13:30');
    _reasonCtrl = TextEditingController();
  }

  @override
  void dispose() {
    _dateCtrl.dispose();
    _inCtrl.dispose();
    _outCtrl.dispose();
    _breakStartCtrl.dispose();
    _breakEndCtrl.dispose();
    _reasonCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final d = _dateCtrl.text.trim();
    final reason = _reasonCtrl.text.trim();
    if (_selectedIds.isEmpty) {
      setState(() => _formError = 'Select at least one employee.');
      return;
    }
    if (DateTime.tryParse(d) == null) {
      setState(() => _formError = 'Valid YYYY-MM-DD required.');
      return;
    }
    if (reason.isEmpty) {
      setState(() => _formError = 'Reason is required.');
      return;
    }
    if (!_previewStep) {
      setState(() {
        _formError = null;
        _previewStep = true;
      });
      return;
    }

    setState(() => _running = true);
    try {
      final entries = _selectedIds.map((id) {
        final emp = _activeStaff.firstWhere((e) => e['id'].toString() == id);
        final row = <String, dynamic>{
          'staff_id': id,
          if (emp['location_id'] != null) 'location_id': emp['location_id'],
          'work_date': d,
          'reason': reason,
          'replace_existing': _replaceExisting,
          'is_offsite': _isOffsite,
          'allow_conflict': _allowConflict,
        };
        if (_statusOnly) {
          row['override_status'] = _overrideStatus;
          if (_replaceExisting) row['clear_punches'] = true;
        } else {
          if (_inCtrl.text.trim().isNotEmpty) {
            row['check_in_at'] = AttendanceService.combineDateAndHhMmIso(
              d,
              _inCtrl.text,
            );
          }
          if (_outCtrl.text.trim().isNotEmpty) {
            row['check_out_at'] = AttendanceService.combineDateAndHhMmIso(
              d,
              _outCtrl.text,
              nextDay: _outNextDay,
            );
          }
          if (_includeBreak) {
            row['breaks'] = [
              {
                'break_start': AttendanceService.combineDateAndHhMmIso(
                  d,
                  _breakStartCtrl.text,
                ),
                'break_end': AttendanceService.combineDateAndHhMmIso(
                  d,
                  _breakEndCtrl.text,
                ),
              },
            ];
          }
        }
        return row;
      }).toList();

      final res = await widget.service.manualBulkEntry(
        tenantId: widget.session.business.id,
        locationId: LocationScopeService.currentForCreate(widget.session),
        entries: entries,
      );
      if (mounted) {
        setState(() {
          _running = false;
          _bulkResult = res;
        });
      }
      if (((res['succeeded'] as num?)?.toInt() ?? 0) > 0) {
        widget.onSaved?.call();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _running = false;
          _previewStep = false;
          _formError = '$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _activeStaff.where((s) {
      if (_search.isEmpty) return true;
      final hay = '${s['name']} ${s['staff_code']} ${s['department'] ?? ''}'
          .toLowerCase();
      return hay.contains(_search);
    }).toList();

    return AlertDialog(
      title: const Text('Bulk Manual Attendance Entry'),
      content: SizedBox(
        width: 680,
        child: SingleChildScrollView(
          child: _bulkResult != null
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Chip(
                          label: Text(
                            'Succeeded: ${_bulkResult!['succeeded'] ?? 0}',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Chip(
                          label: Text('Failed: ${_bulkResult!['failed'] ?? 0}'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    ...AttendanceService.rows(_bulkResult!['results']).map((r) {
                      final ok = r['ok'] == true;
                      final sid = r['staff_id']?.toString() ?? '';
                      return ListTile(
                        dense: true,
                        leading: Icon(
                          ok ? Icons.check_circle : Icons.error_outline,
                          color: ok ? Colors.green : Colors.red,
                          size: 18,
                        ),
                        title: Text(_staffNames[sid] ?? sid),
                        subtitle: Text(
                          ok ? 'Saved successfully' : '${r['error']}',
                        ),
                      );
                    }),
                  ],
                )
              : _previewStep
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Confirm Bulk Attendance (${_selectedIds.length} employees)',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    Text('Date: ${_dateCtrl.text.trim()}'),
                    Text(
                      _statusOnly
                          ? 'Mode: Status Override -> ${_statusLabel(_overrideStatus)}'
                          : 'Punches: ${_inCtrl.text.trim()} -> ${_outCtrl.text.trim()}${_outNextDay ? ' (+1 day)' : ''}${_includeBreak ? ' (Break ${_breakStartCtrl.text.trim()}-${_breakEndCtrl.text.trim()})' : ''}',
                    ),
                    Text(
                      'Replace Existing: ${_replaceExisting ? 'Yes' : 'No'}',
                    ),
                    Text('Reason: ${_reasonCtrl.text.trim()}'),
                    const SizedBox(height: 8),
                    const Text(
                      'Selected Employees:',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: _selectedIds
                          .map((id) => Chip(label: Text(_staffNames[id] ?? id)))
                          .toList(),
                    ),
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _dateCtrl,
                            decoration: const InputDecoration(
                              labelText: 'Work Date (YYYY-MM-DD) *',
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SegmentedButton<bool>(
                          segments: const [
                            ButtonSegment(value: false, label: Text('Punches')),
                            ButtonSegment(value: true, label: Text('Status')),
                          ],
                          selected: {_statusOnly},
                          onSelectionChanged: (s) =>
                              setState(() => _statusOnly = s.first),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (_statusOnly)
                      DropdownButtonFormField<String>(
                        isExpanded: true,
                        initialValue: _overrideStatus,
                        decoration: const InputDecoration(
                          labelText: 'Assign Status *',
                          isDense: true,
                        ),
                        items: _attendanceStatuses
                            .map(
                              (s) => DropdownMenuItem(
                                value: s,
                                child: Text(_statusLabel(s)),
                              ),
                            )
                            .toList(),
                        onChanged: (v) => setState(
                          () => _overrideStatus = v ?? _overrideStatus,
                        ),
                      )
                    else ...[
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _inCtrl,
                              decoration: const InputDecoration(
                                labelText: 'Check-In (HH:MM)',
                                isDense: true,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller: _outCtrl,
                              decoration: const InputDecoration(
                                labelText: 'Check-Out (HH:MM)',
                                isDense: true,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilterChip(
                            label: const Text('Next Day Out'),
                            selected: _outNextDay,
                            onSelected: (v) => setState(() => _outNextDay = v),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Checkbox(
                            value: _includeBreak,
                            onChanged: (v) =>
                                setState(() => _includeBreak = v ?? false),
                          ),
                          const Text('Include Break'),
                          if (_includeBreak) ...[
                            const SizedBox(width: 8),
                            SizedBox(
                              width: 110,
                              child: TextField(
                                controller: _breakStartCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'Start',
                                  isDense: true,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            SizedBox(
                              width: 110,
                              child: TextField(
                                controller: _breakEndCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'End',
                                  isDense: true,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      children: [
                        FilterChip(
                          label: const Text('Replace Existing'),
                          selected: _replaceExisting,
                          onSelected: (v) =>
                              setState(() => _replaceExisting = v),
                        ),
                        FilterChip(
                          label: const Text('Off-site Duty'),
                          selected: _isOffsite,
                          onSelected: (v) => setState(() => _isOffsite = v),
                        ),
                        FilterChip(
                          label: const Text('Override Leave Conflict'),
                          selected: _allowConflict,
                          onSelected: (v) => setState(() => _allowConflict = v),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _reasonCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Mandatory Bulk Reason *',
                        isDense: true,
                      ),
                    ),
                    const Divider(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            decoration: const InputDecoration(
                              isDense: true,
                              hintText: 'Filter employees...',
                              prefixIcon: Icon(Icons.search, size: 16),
                            ),
                            onChanged: (v) => setState(
                              () => _search = v.trim().toLowerCase(),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          onPressed: () => setState(
                            () => _selectedIds.addAll(
                              filtered.map((s) => s['id'].toString()),
                            ),
                          ),
                          child: const Text('Select Filtered'),
                        ),
                        TextButton(
                          onPressed: () => setState(() => _selectedIds.clear()),
                          child: const Text('Clear'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    SizedBox(
                      height: 190,
                      child: ListView.builder(
                        itemCount: filtered.length,
                        itemBuilder: (_, idx) {
                          final emp = filtered[idx];
                          final id = emp['id'].toString();
                          return CheckboxListTile(
                            dense: true,
                            value: _selectedIds.contains(id),
                            title: Text(
                              '${emp['staff_code'] ?? ''} • ${emp['name'] ?? ''}',
                            ),
                            subtitle: Text(
                              '${emp['location_name'] ?? ''} ${emp['department'] ?? ''}',
                            ),
                            onChanged: (v) => setState(() {
                              if (v == true) {
                                _selectedIds.add(id);
                              } else {
                                _selectedIds.remove(id);
                              }
                            }),
                          );
                        },
                      ),
                    ),
                    if (_formError != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        _formError!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
        ),
      ),
      actions: _bulkResult != null
          ? [
              FilledButton(
                onPressed: () => Navigator.pop(
                  context,
                  ((_bulkResult!['succeeded'] as num?)?.toInt() ?? 0) > 0,
                ),
                child: const Text('Done'),
              ),
            ]
          : [
              if (_previewStep)
                TextButton(
                  onPressed: _running
                      ? null
                      : () => setState(() => _previewStep = false),
                  child: const Text('Back'),
                )
              else
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Cancel'),
                ),
              FilledButton(
                onPressed: _running ? null : _submit,
                child: Text(
                  _running
                      ? 'Applying...'
                      : (_previewStep
                            ? 'Confirm & Apply Bulk'
                            : 'Preview Bulk'),
                ),
              ),
            ],
    );
  }
}

/// Dialog for adding, replacing, or removing break sessions on an attendance day.
Future<bool> showBreakEditorDialog(
  BuildContext context, {
  required AttendanceService service,
  required ClientSession session,
  required String staffId,
  required String staffName,
  required String workDate,
  String? locationId,
  VoidCallback? onSaved,
}) async {
  final res = await showThqDialog<bool>(
    context: context,
    builder: (_) => _BreakEditorDialog(
      service: service,
      session: session,
      staffId: staffId,
      staffName: staffName,
      workDate: workDate,
      locationId: locationId,
      onSaved: onSaved,
    ),
  );
  return res ?? false;
}

class _BreakEditorDialog extends StatefulWidget {
  final AttendanceService service;
  final ClientSession session;
  final String staffId;
  final String staffName;
  final String workDate;
  final String? locationId;
  final VoidCallback? onSaved;

  const _BreakEditorDialog({
    required this.service,
    required this.session,
    required this.staffId,
    required this.staffName,
    required this.workDate,
    required this.locationId,
    required this.onSaved,
  });

  @override
  State<_BreakEditorDialog> createState() => _BreakEditorDialogState();
}

class _BreakEditorDialogState extends State<_BreakEditorDialog> {
  String _subAction = 'add';
  final _startCtrl = TextEditingController(text: '13:00');
  final _endCtrl = TextEditingController(text: '13:30');
  final _reasonCtrl = TextEditingController();
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _startCtrl.dispose();
    _endCtrl.dispose();
    _reasonCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_reasonCtrl.text.trim().isEmpty) {
      setState(() => _error = 'Reason is required.');
      return;
    }
    final payload = <String, dynamic>{
      'staff_id': widget.staffId,
      'work_date': widget.workDate,
      'sub_action': _subAction,
      'reason': _reasonCtrl.text.trim(),
    };
    if (_subAction != 'remove') {
      final bs = _tryParseHhMmDate(widget.workDate, _startCtrl.text);
      final be = _tryParseHhMmDate(widget.workDate, _endCtrl.text);
      if (bs == null || be == null || !be.isAfter(bs)) {
        setState(() => _error = 'Break end must be after start.');
        return;
      }
      payload['break_start'] = AttendanceService.combineDateAndHhMmIso(
        widget.workDate,
        _startCtrl.text,
      );
      payload['break_end'] = AttendanceService.combineDateAndHhMmIso(
        widget.workDate,
        _endCtrl.text,
      );
    }
    setState(() => _saving = true);
    try {
      await widget.service.breakManage(
        tenantId: widget.session.business.id,
        locationId: widget.locationId,
        payload: payload,
      );
      if (mounted) Navigator.pop(context, true);
      widget.onSaved?.call();
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Manage Breaks • ${widget.staffName} (${widget.workDate})'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'add', label: Text('Add')),
                ButtonSegment(value: 'replace', label: Text('Replace')),
                ButtonSegment(value: 'remove', label: Text('Remove All')),
              ],
              selected: {_subAction},
              onSelectionChanged: (s) => setState(() => _subAction = s.first),
            ),
            if (_subAction != 'remove') ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _startCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Break Start (HH:MM)',
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _endCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Break End (HH:MM)',
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 8),
            TextField(
              controller: _reasonCtrl,
              decoration: const InputDecoration(
                labelText: 'Mandatory Reason *',
                isDense: true,
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving ? null : _submit,
          child: const Text('Apply Break Change'),
        ),
      ],
    );
  }
}

/// Dialog for audited status/payable days/hours/OT override while preserving originals.
Future<bool> showStatusOverrideDialog(
  BuildContext context, {
  required AttendanceService service,
  required ClientSession session,
  required String staffId,
  required String staffName,
  required String workDate,
  Map<String, dynamic>? summary,
  String? locationId,
  VoidCallback? onSaved,
}) async {
  final res = await showThqDialog<bool>(
    context: context,
    builder: (_) => _StatusOverrideDialog(
      service: service,
      session: session,
      staffId: staffId,
      staffName: staffName,
      workDate: workDate,
      summary: summary,
      locationId: locationId,
      onSaved: onSaved,
    ),
  );
  return res ?? false;
}

class _StatusOverrideDialog extends StatefulWidget {
  final AttendanceService service;
  final ClientSession session;
  final String staffId;
  final String staffName;
  final String workDate;
  final Map<String, dynamic>? summary;
  final String? locationId;
  final VoidCallback? onSaved;

  const _StatusOverrideDialog({
    required this.service,
    required this.session,
    required this.staffId,
    required this.staffName,
    required this.workDate,
    required this.summary,
    required this.locationId,
    required this.onSaved,
  });

  @override
  State<_StatusOverrideDialog> createState() => _StatusOverrideDialogState();
}

class _StatusOverrideDialogState extends State<_StatusOverrideDialog> {
  bool _clearOverride = false;
  late String _status;
  late final TextEditingController _daysCtrl;
  late final TextEditingController _hoursCtrl;
  late final TextEditingController _otCtrl;
  final _reasonCtrl = TextEditingController();
  late final TextEditingController _notesCtrl;
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _status =
        widget.summary?['override_status']?.toString() ??
        widget.summary?['attendance_status']?.toString() ??
        widget.summary?['status']?.toString() ??
        'present';
    _daysCtrl = TextEditingController(
      text:
          (widget.summary?['override_payable_day_fraction'] ??
                  widget.summary?['payable_day_fraction'] ??
                  '')
              .toString(),
    );
    _hoursCtrl = TextEditingController(
      text:
          (widget.summary?['override_payable_hours'] ??
                  widget.summary?['payable_hours'] ??
                  '')
              .toString(),
    );
    _otCtrl = TextEditingController(
      text:
          (widget.summary?['override_overtime_minutes'] ??
                  widget.summary?['approved_overtime_minutes'] ??
                  '')
              .toString(),
    );
    _notesCtrl = TextEditingController(
      text: widget.summary?['manual_notes']?.toString() ?? '',
    );
  }

  @override
  void dispose() {
    _daysCtrl.dispose();
    _hoursCtrl.dispose();
    _otCtrl.dispose();
    _reasonCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_reasonCtrl.text.trim().isEmpty) {
      setState(() => _error = 'Reason is required.');
      return;
    }
    double? pd;
    double? ph;
    int? ot;
    if (!_clearOverride) {
      if (_daysCtrl.text.trim().isNotEmpty) {
        pd = double.tryParse(_daysCtrl.text.trim());
        if (pd == null || pd < 0 || pd > 1.0) {
          setState(() => _error = 'Payable Days must be between 0 and 1.0.');
          return;
        }
      }
      if (_hoursCtrl.text.trim().isNotEmpty) {
        ph = double.tryParse(_hoursCtrl.text.trim());
        if (ph == null || ph < 0 || ph > 24.0) {
          setState(() => _error = 'Payable Hours must be between 0 and 24.');
          return;
        }
      }
      if (_otCtrl.text.trim().isNotEmpty) {
        ot = int.tryParse(_otCtrl.text.trim());
        if (ot == null || ot < 0) {
          setState(() => _error = 'Approved OT (mins) must be >= 0.');
          return;
        }
      }
    }
    setState(() => _saving = true);
    try {
      await widget.service.statusOverride(
        tenantId: widget.session.business.id,
        locationId: widget.locationId,
        payload: {
          'staff_id': widget.staffId,
          'work_date': widget.workDate,
          'clear_override': _clearOverride,
          if (!_clearOverride) 'override_status': _status,
          'payable_day_fraction': ?pd,
          'payable_hours': ?ph,
          'approved_overtime_minutes': ?ot,
          'reason': _reasonCtrl.text.trim(),
          if (_notesCtrl.text.trim().isNotEmpty)
            'notes': _notesCtrl.text.trim(),
        },
      );
      if (mounted) Navigator.pop(context, true);
      widget.onSaved?.call();
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final summary = widget.summary;
    return AlertDialog(
      title: Text(
        'Status & Payable Override • ${widget.staffName} (${widget.workDate})',
      ),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (summary != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    'Original Calculated: ${summary['original_status'] ?? summary['attendance_status'] ?? summary['status'] ?? '-'} • Original Net: ${AttendanceService.formatMinutes(summary['original_net_work_minutes'] ?? summary['net_work_minutes'] ?? 0)}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: _clearOverride,
                title: const Text(
                  'Clear manual override & restore calculated status',
                ),
                onChanged: (v) => setState(() => _clearOverride = v ?? false),
              ),
              if (!_clearOverride) ...[
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: _attendanceStatuses.contains(_status)
                      ? _status
                      : 'present',
                  decoration: const InputDecoration(
                    labelText: 'Override Status',
                    isDense: true,
                  ),
                  items: _attendanceStatuses
                      .map(
                        (s) => DropdownMenuItem(
                          value: s,
                          child: Text(_statusLabel(s)),
                        ),
                      )
                      .toList(),
                  onChanged: (v) => setState(() => _status = v ?? _status),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _daysCtrl,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Payable Days',
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _hoursCtrl,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Payable Hours',
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _otCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Approved OT (mins)',
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              TextField(
                controller: _reasonCtrl,
                decoration: const InputDecoration(
                  labelText: 'Mandatory Override Reason *',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _notesCtrl,
                decoration: const InputDecoration(
                  labelText: 'Notes (optional)',
                  isDense: true,
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving ? null : _submit,
          child: const Text('Save Override'),
        ),
      ],
    );
  }
}

/// Manager leave entry dialog calling `leave_apply`.
Future<bool> showManagerLeaveApplyDialog(
  BuildContext context, {
  required AttendanceService service,
  required ClientSession session,
  required List<Map<String, dynamic>> staffList,
  required List<Map<String, dynamic>> leaveTypes,
  VoidCallback? onSaved,
}) async {
  final res = await showThqDialog<bool>(
    context: context,
    builder: (_) => _ManagerLeaveApplyDialog(
      service: service,
      session: session,
      staffList: staffList,
      leaveTypes: leaveTypes,
      onSaved: onSaved,
    ),
  );
  return res ?? false;
}

class _ManagerLeaveApplyDialog extends StatefulWidget {
  final AttendanceService service;
  final ClientSession session;
  final List<Map<String, dynamic>> staffList;
  final List<Map<String, dynamic>> leaveTypes;
  final VoidCallback? onSaved;

  const _ManagerLeaveApplyDialog({
    required this.service,
    required this.session,
    required this.staffList,
    required this.leaveTypes,
    required this.onSaved,
  });

  @override
  State<_ManagerLeaveApplyDialog> createState() =>
      _ManagerLeaveApplyDialogState();
}

class _ManagerLeaveApplyDialogState extends State<_ManagerLeaveApplyDialog> {
  late final List<Map<String, dynamic>> _activeStaff;
  String? _staffId;
  String? _leaveTypeId;
  late final TextEditingController _fromCtrl;
  late final TextEditingController _toCtrl;
  final _reasonCtrl = TextEditingController();
  bool _isHalfDay = false;
  bool _autoApprove = true;
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _activeStaff = widget.staffList
        .where((s) => s['active'] != false && s['id'] != null)
        .toList();
    _staffId = _activeStaff.isNotEmpty
        ? _activeStaff.first['id']?.toString()
        : null;
    _leaveTypeId = widget.leaveTypes.isNotEmpty
        ? widget.leaveTypes.first['id']?.toString()
        : null;
    final today = AttendanceService.dateIso(DateTime.now());
    _fromCtrl = TextEditingController(text: today);
    _toCtrl = TextEditingController(text: today);
  }

  @override
  void dispose() {
    _fromCtrl.dispose();
    _toCtrl.dispose();
    _reasonCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_staffId == null || _leaveTypeId == null) {
      setState(() => _error = 'Employee and leave type required.');
      return;
    }
    if (_reasonCtrl.text.trim().isEmpty) {
      setState(() => _error = 'Reason is required.');
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.service.workspace(
        tenantId: widget.session.business.id,
        action: 'leave_apply',
        locationId: LocationScopeService.currentForCreate(widget.session),
        data: {
          'staff_id': _staffId,
          'leave_type_id': _leaveTypeId,
          'from': _fromCtrl.text.trim(),
          'to': _toCtrl.text.trim(),
          'is_half_day': _isHalfDay,
          'auto_approve': _autoApprove,
          'reason': _reasonCtrl.text.trim(),
        },
      );
      if (mounted) Navigator.pop(context, true);
      widget.onSaved?.call();
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Enter Employee Leave'),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<String>(
              initialValue: _staffId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Employee *',
                isDense: true,
              ),
              items: _activeStaff
                  .map(
                    (s) => DropdownMenuItem(
                      value: s['id']?.toString(),
                      child: Text(
                        '${s['staff_code'] ?? ''} • ${s['name'] ?? ''}',
                      ),
                    ),
                  )
                  .toList(),
              onChanged: (v) => setState(() => _staffId = v),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              initialValue: _leaveTypeId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Leave Type *',
                isDense: true,
              ),
              items: widget.leaveTypes
                  .map(
                    (lt) => DropdownMenuItem(
                      value: lt['id']?.toString(),
                      child: Text('${lt['code'] ?? ''} • ${lt['name'] ?? ''}'),
                    ),
                  )
                  .toList(),
              onChanged: (v) => setState(() => _leaveTypeId = v),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _fromCtrl,
                    decoration: const InputDecoration(
                      labelText: 'From (YYYY-MM-DD)',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _toCtrl,
                    decoration: const InputDecoration(
                      labelText: 'To (YYYY-MM-DD)',
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: _isHalfDay,
              title: const Text('Half Day Leave'),
              onChanged: (v) => setState(() => _isHalfDay = v ?? false),
            ),
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: _autoApprove,
              title: const Text('Auto-approve & recalculate attendance days'),
              onChanged: (v) => setState(() => _autoApprove = v ?? true),
            ),
            TextField(
              controller: _reasonCtrl,
              decoration: const InputDecoration(
                labelText: 'Reason *',
                isDense: true,
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving ? null : _submit,
          child: const Text('Save Leave'),
        ),
      ],
    );
  }
}
