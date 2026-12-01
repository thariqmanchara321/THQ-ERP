import 'dart:convert';
import 'dart:typed_data';

import 'package:excel/excel.dart';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import 'attendance_service.dart';

class AttendanceReportColumn {
  final String key;
  final String label;
  final bool numeric;
  final double width;

  const AttendanceReportColumn(
    this.key,
    this.label, {
    this.numeric = false,
    this.width = 110,
  });
}

class AttendanceReportSpec {
  final String key;
  final String title;
  final String category;

  const AttendanceReportSpec(this.key, this.title, this.category);
}

class AttendanceReportResult {
  final AttendanceReportSpec spec;
  final List<AttendanceReportColumn> columns;
  final List<Map<String, dynamic>> rows;
  final Map<String, String> totals;
  final String periodLabel;
  final String businessName;
  final String locationLabel;
  final String? employeeLabel;

  const AttendanceReportResult({
    required this.spec,
    required this.columns,
    required this.rows,
    required this.totals,
    required this.periodLabel,
    required this.businessName,
    required this.locationLabel,
    this.employeeLabel,
  });
}

/// Shared catalog, single-source-of-truth builders, and CSV / XLSX / PDF / A4 Print
/// exporters for all 20 required Attendance & Workforce reports.
class AttendanceReportService {
  static const List<AttendanceReportSpec> catalog = [
    AttendanceReportSpec('daily_register', '1. Daily Attendance Register', 'Registers'),
    AttendanceReportSpec('monthly_summary', '2. Monthly Attendance Summary', 'Summaries'),
    AttendanceReportSpec('employee_statement', '3. Employee-Wise Attendance Statement', 'Employees'),
    AttendanceReportSpec('location_wise', '4. Location-Wise Attendance', 'Operations'),
    AttendanceReportSpec('department_wise', '5. Department-Wise Attendance', 'Operations'),
    AttendanceReportSpec('present_absent', '6. Present / Absent Report', 'Compliance'),
    AttendanceReportSpec('late_arrival', '7. Late-Arrival Report', 'Compliance'),
    AttendanceReportSpec('early_departure', '8. Early-Departure Report', 'Compliance'),
    AttendanceReportSpec('missing_punch', '9. Missing-Punch Report', 'Exceptions'),
    AttendanceReportSpec('break_duration', '10. Break-Duration Report', 'Time'),
    AttendanceReportSpec('overtime', '11. Overtime Report', 'Payroll'),
    AttendanceReportSpec('leave_holiday', '12. Leave & Holiday Report', 'Time Off'),
    AttendanceReportSpec('shift_compliance', '13. Shift Compliance Report', 'Compliance'),
    AttendanceReportSpec('corrections', '14. Attendance Correction Report', 'Approvals'),
    AttendanceReportSpec('approvals_pending', '15. Approval-Pending Report', 'Approvals'),
    AttendanceReportSpec('manual_entries', '16. Manual Attendance Entry Report', 'Audit'),
    AttendanceReportSpec('kiosk_device', '17. Kiosk / Device Attendance Report', 'Hardware'),
    AttendanceReportSpec('payroll_summary', '18. Payroll Attendance Summary', 'Payroll'),
    AttendanceReportSpec('working_hours_statement', '19. Employee Working-Hours Statement', 'Employees'),
    AttendanceReportSpec('audit_changes', '20. Attendance Audit / Change Report', 'Audit'),
  ];

  AttendanceReportResult buildReport({
    required String reportKey,
    required String businessName,
    required String locationLabel,
    required DateTime from,
    required DateTime to,
    required Map<String, dynamic> reportsData,
    required List<Map<String, dynamic>> registerRows,
    required List<Map<String, dynamic>> corrections,
    required List<Map<String, dynamic>> overtimePending,
    required List<Map<String, dynamic>> leaveRequests,
    required List<Map<String, dynamic>> holidays,
    required List<Map<String, dynamic>> devices,
    required List<Map<String, dynamic>> periods,
    String? employeeId,
    String? employeeLabel,
    String? statusFilter,
    String? shiftFilter,
    String search = '',
  }) {
    final spec = catalog.firstWhere(
      (s) => s.key == reportKey,
      orElse: () => catalog.first,
    );
    final periodLabel = '${AttendanceService.dateIso(from)} to ${AttendanceService.dateIso(to)}';

    // Use backend single-source daily_rows when available, else fallback to registerRows
    final rawDaily = AttendanceService.rows(reportsData['daily_rows']);
    final baseDaily = rawDaily.isNotEmpty ? rawDaily : registerRows;

    bool matchDaily(Map<String, dynamic> r) {
      if (employeeId != null && employeeId.isNotEmpty && r['staff_id']?.toString() != employeeId) {
        return false;
      }
      if (statusFilter != null && statusFilter.isNotEmpty && r['attendance_status']?.toString() != statusFilter) {
        return false;
      }
      if (shiftFilter != null && shiftFilter.isNotEmpty && (r['shift_name'] ?? '').toString() != shiftFilter) {
        return false;
      }
      if (search.isNotEmpty) {
        final hay = '${r['staff_name']} ${r['staff_code']} ${r['department']} ${r['location_name']} ${r['shift_name']}'.toLowerCase();
        if (!hay.contains(search.toLowerCase())) return false;
      }
      return true;
    }

    final fromDay = DateTime(from.year, from.month, from.day);
    final toDay = DateTime(to.year, to.month, to.day);
    bool inDateRange(dynamic raw) {
      final s = (raw ?? '').toString().trim();
      if (s.length < 10) return true;
      final dt = DateTime.tryParse(s.substring(0, 10));
      if (dt == null) return true;
      final d = DateTime(dt.year, dt.month, dt.day);
      return !d.isBefore(fromDay) && !d.isAfter(toDay);
    }

    bool matchSearchFields(List<dynamic> fields) {
      if (search.isEmpty) return true;
      final hay = fields.map((e) => '${e ?? ''}').join(' ').toLowerCase();
      return hay.contains(search.toLowerCase());
    }

    final filteredDaily = baseDaily.where(matchDaily).toList();
    final empSummaryAll = AttendanceService.rows(reportsData['employee_summary']).where((r) {
      if (employeeId != null && employeeId.isNotEmpty && r['staff_id']?.toString() != employeeId) return false;
      if (search.isNotEmpty) {
        final hay = '${r['staff_name']} ${r['staff_code']} ${r['department']} ${r['location_name']}'.toLowerCase();
        if (!hay.contains(search.toLowerCase())) return false;
      }
      return true;
    }).toList();

    List<AttendanceReportColumn> cols;
    List<Map<String, dynamic>> rows;
    final totals = <String, String>{};

    switch (spec.key) {
      case 'daily_register':
      case 'employee_statement':
      case 'present_absent':
        final subset = spec.key == 'present_absent'
            ? filteredDaily.where((r) => {'present', 'half_day', 'absent', 'missing_punch'}.contains(r['attendance_status'])).toList()
            : filteredDaily;
        cols = const [
          AttendanceReportColumn('work_date', 'Date', width: 92),
          AttendanceReportColumn('staff_code', 'Code', width: 82),
          AttendanceReportColumn('staff_name', 'Employee', width: 145),
          AttendanceReportColumn('location_name', 'Branch', width: 110),
          AttendanceReportColumn('shift_name', 'Shift', width: 100),
          AttendanceReportColumn('in_time', 'Check In', width: 72),
          AttendanceReportColumn('out_time', 'Check Out', width: 72),
          AttendanceReportColumn('break_minutes', 'Break(m)', numeric: true, width: 68),
          AttendanceReportColumn('net_hours', 'Work(h)', numeric: true, width: 68),
          AttendanceReportColumn('approved_ot_hours', 'OT(h)', numeric: true, width: 62),
          AttendanceReportColumn('payable_day_fraction', 'Pay Days', numeric: true, width: 72),
          AttendanceReportColumn('attendance_status', 'Status', width: 95),
          AttendanceReportColumn('source_summary', 'Source', width: 78),
        ];
        rows = subset.map((r) => {
          'work_date': r['work_date'] ?? '',
          'staff_code': r['staff_code'] ?? '',
          'staff_name': r['staff_name'] ?? '',
          'location_name': r['location_name'] ?? '-',
          'shift_name': r['shift_name'] ?? 'Default',
          'in_time': AttendanceService.formatTimeLocal(r['first_check_in']),
          'out_time': AttendanceService.formatTimeLocal(r['last_check_out']),
          'break_minutes': _num(r['break_minutes']),
          'net_hours': _round2(_num(r['net_work_minutes']) / 60.0),
          'approved_ot_hours': _round2(_num(r['approved_overtime_minutes']) / 60.0),
          'payable_day_fraction': _round2(_num(r['payable_day_fraction'])),
          'attendance_status': r['attendance_status'] ?? '',
          'source_summary': r['source_summary'] ?? 'kiosk',
        }).toList();
        totals['Records'] = '${rows.length}';
        totals['Work Hours'] = _round2(rows.fold<double>(0, (a, b) => a + _num(b['net_hours']))).toStringAsFixed(2);
        totals['Approved OT Hours'] = _round2(rows.fold<double>(0, (a, b) => a + _num(b['approved_ot_hours']))).toStringAsFixed(2);
        totals['Payable Days'] = _round2(rows.fold<double>(0, (a, b) => a + _num(b['payable_day_fraction']))).toStringAsFixed(2);

      case 'monthly_summary':
      case 'working_hours_statement':
        cols = const [
          AttendanceReportColumn('staff_code', 'Code', width: 82),
          AttendanceReportColumn('staff_name', 'Employee', width: 150),
          AttendanceReportColumn('department', 'Dept', width: 95),
          AttendanceReportColumn('location_name', 'Branch', width: 110),
          AttendanceReportColumn('present_days', 'Present', numeric: true, width: 65),
          AttendanceReportColumn('half_days', 'Half', numeric: true, width: 55),
          AttendanceReportColumn('absent_days', 'Absent', numeric: true, width: 62),
          AttendanceReportColumn('leave_days', 'Leave', numeric: true, width: 62),
          AttendanceReportColumn('missing_punch_days', 'Missing', numeric: true, width: 65),
          AttendanceReportColumn('total_break_minutes', 'Break(m)', numeric: true, width: 70),
          AttendanceReportColumn('total_work_hours', 'Work(h)', numeric: true, width: 72),
          AttendanceReportColumn('approved_overtime_hours', 'Appr OT(h)', numeric: true, width: 78),
          AttendanceReportColumn('payable_days', 'Pay Days', numeric: true, width: 75),
        ];
        rows = empSummaryAll.map((r) => {
          'staff_code': r['staff_code'] ?? '',
          'staff_name': r['staff_name'] ?? '',
          'department': r['department'] ?? 'General',
          'location_name': r['location_name'] ?? '-',
          'present_days': _num(r['present_days']).toInt(),
          'half_days': _num(r['half_days']).toInt(),
          'absent_days': _num(r['absent_days']).toInt(),
          'leave_days': (_num(r['paid_leave_days']) + _num(r['unpaid_leave_days'])).toInt(),
          'missing_punch_days': _num(r['missing_punch_days']).toInt(),
          'total_break_minutes': _num(r['total_break_minutes']).toInt(),
          'total_work_hours': _round2(_num(r['total_work_hours'])),
          'approved_overtime_hours': _round2(_num(r['approved_overtime_hours'])),
          'payable_days': _round2(_num(r['payable_days'])),
        }).toList();
        totals['Employees'] = '${rows.length}';
        totals['Work Hours'] = _round2(rows.fold<double>(0, (a, b) => a + _num(b['total_work_hours']))).toStringAsFixed(2);
        totals['Approved OT Hours'] = _round2(rows.fold<double>(0, (a, b) => a + _num(b['approved_overtime_hours']))).toStringAsFixed(2);
        totals['Payable Days'] = _round2(rows.fold<double>(0, (a, b) => a + _num(b['payable_days']))).toStringAsFixed(2);

      case 'location_wise':
        cols = const [
          AttendanceReportColumn('location_name', 'Branch', width: 170),
          AttendanceReportColumn('staff_count', 'Staff', numeric: true, width: 70),
          AttendanceReportColumn('present_days', 'Present', numeric: true, width: 75),
          AttendanceReportColumn('half_days', 'Half', numeric: true, width: 65),
          AttendanceReportColumn('absent_days', 'Absent', numeric: true, width: 70),
          AttendanceReportColumn('missing_punch_days', 'Missing', numeric: true, width: 70),
          AttendanceReportColumn('total_work_hours', 'Work(h)', numeric: true, width: 85),
          AttendanceReportColumn('approved_overtime_hours', 'Appr OT(h)', numeric: true, width: 85),
          AttendanceReportColumn('payable_days', 'Pay Days', numeric: true, width: 85),
        ];
        rows = AttendanceService.rows(reportsData['location_summary'])
            .where((r) => matchSearchFields([r['location_name']]))
            .toList();
        totals['Locations'] = '${rows.length}';
        totals['Total Work Hours'] = _round2(rows.fold<double>(0, (a, b) => a + _num(b['total_work_hours']))).toStringAsFixed(2);
        totals['Total Payable Days'] = _round2(rows.fold<double>(0, (a, b) => a + _num(b['payable_days']))).toStringAsFixed(2);

      case 'department_wise':
        cols = const [
          AttendanceReportColumn('department', 'Department', width: 170),
          AttendanceReportColumn('staff_count', 'Staff', numeric: true, width: 70),
          AttendanceReportColumn('present_days', 'Present', numeric: true, width: 75),
          AttendanceReportColumn('absent_days', 'Absent', numeric: true, width: 70),
          AttendanceReportColumn('late_days', 'Late Days', numeric: true, width: 80),
          AttendanceReportColumn('total_work_hours', 'Work(h)', numeric: true, width: 85),
          AttendanceReportColumn('approved_overtime_hours', 'Appr OT(h)', numeric: true, width: 85),
          AttendanceReportColumn('payable_days', 'Pay Days', numeric: true, width: 85),
        ];
        rows = AttendanceService.rows(reportsData['department_summary'])
            .where((r) => matchSearchFields([r['department']]))
            .toList();
        totals['Departments'] = '${rows.length}';
        totals['Total Work Hours'] = _round2(rows.fold<double>(0, (a, b) => a + _num(b['total_work_hours']))).toStringAsFixed(2);

      case 'late_arrival':
      case 'early_departure':
        final isLate = spec.key == 'late_arrival';
        final subset = filteredDaily.where((r) => _num(r[isLate ? 'late_minutes' : 'early_departure_minutes']) > 0).toList();
        cols = [
          const AttendanceReportColumn('work_date', 'Date', width: 96),
          const AttendanceReportColumn('staff_code', 'Code', width: 84),
          const AttendanceReportColumn('staff_name', 'Employee', width: 160),
          const AttendanceReportColumn('shift_name', 'Shift', width: 120),
          const AttendanceReportColumn('in_time', 'Check In', width: 80),
          const AttendanceReportColumn('out_time', 'Check Out', width: 80),
          AttendanceReportColumn(isLate ? 'late_minutes' : 'early_departure_minutes', isLate ? 'Late (mins)' : 'Early (mins)', numeric: true, width: 95),
          const AttendanceReportColumn('attendance_status', 'Status', width: 95),
        ];
        rows = subset.map((r) => {
          'work_date': r['work_date'] ?? '',
          'staff_code': r['staff_code'] ?? '',
          'staff_name': r['staff_name'] ?? '',
          'shift_name': r['shift_name'] ?? 'Default',
          'in_time': AttendanceService.formatTimeLocal(r['first_check_in']),
          'out_time': AttendanceService.formatTimeLocal(r['last_check_out']),
          'late_minutes': _num(r['late_minutes']).toInt(),
          'early_departure_minutes': _num(r['early_departure_minutes']).toInt(),
          'attendance_status': r['attendance_status'] ?? '',
        }).toList();
        final colKey = isLate ? 'late_minutes' : 'early_departure_minutes';
        totals['Occurrences'] = '${rows.length}';
        totals['Total Minutes'] = '${rows.fold<int>(0, (a, b) => a + _num(b[colKey]).toInt())}m';

      case 'missing_punch':
        final subset = filteredDaily.where((r) => r['attendance_status'] == 'missing_punch' || (r['missing_punch_type'] != null && r['missing_punch_type'] != 'none')).toList();
        cols = const [
          AttendanceReportColumn('work_date', 'Date', width: 96),
          AttendanceReportColumn('staff_code', 'Code', width: 84),
          AttendanceReportColumn('staff_name', 'Employee', width: 160),
          AttendanceReportColumn('location_name', 'Branch', width: 120),
          AttendanceReportColumn('missing_punch_type', 'Missing Type', width: 110),
          AttendanceReportColumn('in_time', 'First In', width: 80),
          AttendanceReportColumn('out_time', 'Last Out', width: 80),
        ];
        rows = subset.map((r) => {
          'work_date': r['work_date'] ?? '',
          'staff_code': r['staff_code'] ?? '',
          'staff_name': r['staff_name'] ?? '',
          'location_name': r['location_name'] ?? '-',
          'missing_punch_type': r['missing_punch_type'] ?? 'missing_out',
          'in_time': AttendanceService.formatTimeLocal(r['first_check_in']),
          'out_time': AttendanceService.formatTimeLocal(r['last_check_out']),
        }).toList();
        totals['Missing Punch Days'] = '${rows.length}';

      case 'break_duration':
        final subset = filteredDaily.where((r) => _num(r['break_minutes']) > 0).toList();
        cols = const [
          AttendanceReportColumn('work_date', 'Date', width: 96),
          AttendanceReportColumn('staff_code', 'Code', width: 84),
          AttendanceReportColumn('staff_name', 'Employee', width: 160),
          AttendanceReportColumn('gross_minutes', 'Gross(m)', numeric: true, width: 80),
          AttendanceReportColumn('break_minutes', 'Break(m)', numeric: true, width: 80),
          AttendanceReportColumn('paid_break_minutes', 'Paid(m)', numeric: true, width: 75),
          AttendanceReportColumn('unpaid_break_minutes', 'Unpaid(m)', numeric: true, width: 80),
          AttendanceReportColumn('net_work_minutes', 'Net(m)', numeric: true, width: 80),
        ];
        rows = subset.map((r) => {
          'work_date': r['work_date'] ?? '',
          'staff_code': r['staff_code'] ?? '',
          'staff_name': r['staff_name'] ?? '',
          'gross_minutes': _num(r['gross_minutes']).toInt(),
          'break_minutes': _num(r['break_minutes']).toInt(),
          'paid_break_minutes': _num(r['paid_break_minutes']).toInt(),
          'unpaid_break_minutes': _num(r['unpaid_break_minutes']).toInt(),
          'net_work_minutes': _num(r['net_work_minutes']).toInt(),
        }).toList();
        totals['Days With Breaks'] = '${rows.length}';
        totals['Total Break Minutes'] = '${rows.fold<int>(0, (a, b) => a + _num(b['break_minutes']).toInt())}';

      case 'overtime':
        final subset = filteredDaily.where((r) => _num(r['eligible_overtime_minutes']) > 0 || _num(r['approved_overtime_minutes']) > 0).toList();
        cols = const [
          AttendanceReportColumn('work_date', 'Date', width: 96),
          AttendanceReportColumn('staff_code', 'Code', width: 84),
          AttendanceReportColumn('staff_name', 'Employee', width: 160),
          AttendanceReportColumn('net_work_minutes', 'Net(m)', numeric: true, width: 80),
          AttendanceReportColumn('eligible_overtime_minutes', 'Eligible OT(m)', numeric: true, width: 100),
          AttendanceReportColumn('approved_overtime_minutes', 'Approved OT(m)', numeric: true, width: 105),
          AttendanceReportColumn('overtime_approval_status', 'OT Status', width: 95),
        ];
        rows = subset.map((r) => {
          'work_date': r['work_date'] ?? '',
          'staff_code': r['staff_code'] ?? '',
          'staff_name': r['staff_name'] ?? '',
          'net_work_minutes': _num(r['net_work_minutes']).toInt(),
          'eligible_overtime_minutes': _num(r['eligible_overtime_minutes']).toInt(),
          'approved_overtime_minutes': _num(r['approved_overtime_minutes']).toInt(),
          'overtime_approval_status': r['overtime_approval_status'] ?? 'none',
        }).toList();
        totals['OT Records'] = '${rows.length}';
        totals['Eligible OT'] = AttendanceService.formatMinutes(rows.fold<int>(0, (a, b) => a + _num(b['eligible_overtime_minutes']).toInt()));
        totals['Approved OT'] = AttendanceService.formatMinutes(rows.fold<int>(0, (a, b) => a + _num(b['approved_overtime_minutes']).toInt()));

      case 'leave_holiday':
        cols = const [
          AttendanceReportColumn('kind', 'Category', width: 85),
          AttendanceReportColumn('staff_name', 'Employee / Scope', width: 160),
          AttendanceReportColumn('title', 'Leave Type / Holiday', width: 150),
          AttendanceReportColumn('from_date', 'From', width: 92),
          AttendanceReportColumn('to_date', 'To', width: 92),
          AttendanceReportColumn('days', 'Days', numeric: true, width: 65),
          AttendanceReportColumn('status', 'Status', width: 90),
        ];
        final filtLeaves = leaveRequests.where((l) {
          if (employeeId != null && employeeId.isNotEmpty && l['staff_id']?.toString() != employeeId) return false;
          if (!inDateRange(l['from_date']) && !inDateRange(l['to_date'])) return false;
          return matchSearchFields([l['staff_name'], l['staff_code'], l['leave_type_name'], l['reason']]);
        });
        final filtHolidays = holidays.where((h) {
          if (employeeId != null && employeeId.isNotEmpty) return false;
          if (!inDateRange(h['holiday_date'])) return false;
          return matchSearchFields([h['name'], h['location_name']]);
        });
        rows = [
          ...filtLeaves.map((l) => {
            'kind': l['is_paid'] == true ? 'Paid Leave' : 'Unpaid Leave',
            'staff_name': '${l['staff_name'] ?? ''} (${l['staff_code'] ?? ''})',
            'title': l['leave_type_name'] ?? 'Leave',
            'from_date': l['from_date'] ?? '',
            'to_date': l['to_date'] ?? '',
            'days': _num(l['total_days']),
            'status': l['status'] ?? '',
          }),
          ...filtHolidays.map((h) => {
            'kind': h['is_paid'] == true ? 'Paid Holiday' : 'Holiday',
            'staff_name': h['location_name'] ?? 'All Branches',
            'title': h['name'] ?? '',
            'from_date': h['holiday_date'] ?? '',
            'to_date': h['holiday_date'] ?? '',
            'days': 1,
            'status': h['active'] == true ? 'active' : 'inactive',
          }),
        ];
        totals['Entries'] = '${rows.length}';

      case 'shift_compliance':
        cols = const [
          AttendanceReportColumn('work_date', 'Date', width: 94),
          AttendanceReportColumn('staff_name', 'Employee', width: 155),
          AttendanceReportColumn('shift_name', 'Shift', width: 115),
          AttendanceReportColumn('late_minutes', 'Late(m)', numeric: true, width: 70),
          AttendanceReportColumn('early_departure_minutes', 'Early(m)', numeric: true, width: 70),
          AttendanceReportColumn('attendance_status', 'Status', width: 95),
          AttendanceReportColumn('compliance', 'Compliance', width: 120),
        ];
        rows = filteredDaily.map((r) {
          final late = _num(r['late_minutes']).toInt();
          final early = _num(r['early_departure_minutes']).toInt();
          final missing = r['attendance_status'] == 'missing_punch';
          final comp = missing
              ? 'Missing Punch'
              : (late == 0 && early == 0)
                  ? 'On Schedule'
                  : '${late > 0 ? 'Late ' : ''}${early > 0 ? 'Early' : ''}'.trim();
          return {
            'work_date': r['work_date'] ?? '',
            'staff_name': '${r['staff_name'] ?? ''} (${r['staff_code'] ?? ''})',
            'shift_name': r['shift_name'] ?? 'Default',
            'late_minutes': late,
            'early_departure_minutes': early,
            'attendance_status': r['attendance_status'] ?? '',
            'compliance': comp,
          };
        }).toList();
        final compliant = rows.where((r) => r['compliance'] == 'On Schedule').length;
        totals['On Schedule'] = '$compliant / ${rows.length}';

      case 'corrections':
      case 'approvals_pending':
        final subset = (spec.key == 'approvals_pending'
                ? corrections.where((c) => c['status'] == 'pending')
                : corrections)
            .where((c) {
              if (employeeId != null && employeeId.isNotEmpty && c['staff_id']?.toString() != employeeId) return false;
              if (!inDateRange(c['work_date'])) return false;
              return matchSearchFields([c['staff_name'], c['staff_code'], c['request_kind'], c['reason']]);
            })
            .toList();
        final otSubset = spec.key == 'approvals_pending'
            ? overtimePending.where((o) {
                if (employeeId != null && employeeId.isNotEmpty && o['staff_id']?.toString() != employeeId) return false;
                if (!inDateRange(o['work_date'])) return false;
                return matchSearchFields([o['staff_name'], o['staff_code']]);
              })
            : const <Map<String, dynamic>>[];
        cols = const [
          AttendanceReportColumn('work_date', 'Work Date', width: 94),
          AttendanceReportColumn('staff_name', 'Employee', width: 160),
          AttendanceReportColumn('request_kind', 'Kind', width: 115),
          AttendanceReportColumn('reason', 'Reason', width: 200),
          AttendanceReportColumn('status', 'Status', width: 90),
          AttendanceReportColumn('created_at', 'Created At', width: 130),
        ];
        rows = [
          ...subset.map((c) => {
            'work_date': c['work_date'] ?? '',
            'staff_name': '${c['staff_name'] ?? ''} (${c['staff_code'] ?? ''})',
            'request_kind': c['request_kind'] ?? '',
            'reason': c['reason'] ?? '',
            'status': c['status'] ?? '',
            'created_at': (c['created_at'] ?? '').toString().split('.').first,
          }),
          ...otSubset.map((o) => {
            'work_date': o['work_date'] ?? '',
            'staff_name': '${o['staff_name'] ?? ''} (${o['staff_code'] ?? ''})',
            'request_kind': 'overtime_pending',
            'reason': 'Eligible OT ${o['eligible_overtime_minutes']}m awaiting manager decision',
            'status': o['overtime_approval_status'] ?? 'pending',
            'created_at': o['calculated_at']?.toString().split('.').first ?? '',
          }),
        ];
        totals['Records'] = '${rows.length}';

      case 'manual_entries':
        final manualEv = AttendanceService.rows(reportsData['manual_events']).where((e) {
          if (employeeId != null && employeeId.isNotEmpty && e['staff_id']?.toString() != employeeId) return false;
          if (!inDateRange(e['event_timestamp'])) return false;
          return matchSearchFields([e['staff_name'], e['staff_code'], e['location_name'], e['notes'], e['registration_method']]);
        }).toList();
        cols = const [
          AttendanceReportColumn('staff_name', 'Employee', width: 160),
          AttendanceReportColumn('location_name', 'Branch', width: 115),
          AttendanceReportColumn('event_type', 'Event', width: 95),
          AttendanceReportColumn('registration_method', 'Method', width: 115),
          AttendanceReportColumn('event_timestamp', 'Timestamp', width: 150),
          AttendanceReportColumn('notes', 'Reason / Notes', width: 180),
          AttendanceReportColumn('is_voided', 'Voided', width: 65),
        ];
        rows = manualEv.map((e) => {
          'staff_name': '${e['staff_name'] ?? ''} (${e['staff_code'] ?? ''})',
          'location_name': e['location_name'] ?? '-',
          'event_type': e['event_type'] ?? '',
          'registration_method': e['registration_method'] ?? '',
          'event_timestamp': (e['event_timestamp'] ?? '').toString().split('.').first,
          'notes': e['notes'] ?? '',
          'is_voided': e['is_voided'] == true ? 'Yes' : 'No',
        }).toList();
        totals['Manual Events'] = '${rows.length}';

      case 'kiosk_device':
        final devStats = AttendanceService.rows(reportsData['device_events']);
        final src = (devStats.isNotEmpty ? devStats : devices)
            .where((d) => matchSearchFields([d['device_code'], d['device_name'], d['location_name'], d['status']]))
            .toList();
        cols = const [
          AttendanceReportColumn('device_code', 'Code', width: 100),
          AttendanceReportColumn('device_name', 'Kiosk Name', width: 165),
          AttendanceReportColumn('location_name', 'Branch', width: 120),
          AttendanceReportColumn('status', 'Status', width: 85),
          AttendanceReportColumn('total_punches', 'Punches', numeric: true, width: 80),
          AttendanceReportColumn('offline_punches', 'Offline', numeric: true, width: 80),
          AttendanceReportColumn('last_punch_at', 'Last Punch / Sync', width: 150),
        ];
        rows = src.map((d) => {
          'device_code': d['device_code'] ?? '',
          'device_name': d['device_name'] ?? '',
          'location_name': d['location_name'] ?? '-',
          'status': d['status'] ?? '',
          'total_punches': _num(d['total_punches']).toInt(),
          'offline_punches': _num(d['offline_punches']).toInt(),
          'last_punch_at': (d['last_punch_at'] ?? d['last_sync_at'] ?? 'Never').toString().split('.').first,
        }).toList();
        totals['Kiosks'] = '${rows.length}';

      case 'payroll_summary':
        cols = const [
          AttendanceReportColumn('staff_code', 'Code', width: 82),
          AttendanceReportColumn('staff_name', 'Employee', width: 150),
          AttendanceReportColumn('wage_basis', 'Wage Basis', width: 80),
          AttendanceReportColumn('base_rate', 'Rate', numeric: true, width: 75),
          AttendanceReportColumn('payable_days', 'Pay Days', numeric: true, width: 75),
          AttendanceReportColumn('regular_hours', 'Reg(h)', numeric: true, width: 72),
          AttendanceReportColumn('approved_overtime_hours', 'Appr OT(h)', numeric: true, width: 78),
          AttendanceReportColumn('estimated_gross', 'Est. Amount', numeric: true, width: 95),
          AttendanceReportColumn('period_status', 'Period Status', width: 95),
        ];
        final calDays = to.difference(from).inDays + 1;
        final periodEntriesByStaff = <String, Map<String, dynamic>>{};
        for (final p in periods) {
          for (final e in AttendanceService.rows(p['entries'])) {
            periodEntriesByStaff[e['staff_id'].toString()] = {
              ...e,
              'period_status': p['status'],
            };
          }
        }
        rows = empSummaryAll.map((r) {
          final sid = r['staff_id']?.toString() ?? '';
          final pe = periodEntriesByStaff[sid];
          final basis = pe?['wage_basis']?.toString() ?? r['wage_basis']?.toString() ?? 'daily';
          final rate = _num(r['base_rate']);
          final otRate = _num(r['overtime_rate']);
          final payDays = pe != null ? _num(pe['payable_days']) : _num(r['payable_days']);
          final regHrs = pe != null ? _num(pe['regular_hours']) : _num(r['regular_hours']);
          final otHrs = pe != null ? _num(pe['approved_overtime_hours']) : _num(r['approved_overtime_hours']);
          final double estBase = switch (basis) {
            'monthly' => rate * (payDays / (calDays > 0 ? calDays : 1)).clamp(0, 1),
            'daily' => rate * payDays,
            'hourly' => rate * regHrs,
            _ => 0,
          };
          final estTotal = pe != null
              ? _num(pe['computed_base_amount']) + _num(pe['computed_overtime_amount'])
              : estBase + (otHrs * otRate);
          return {
            'staff_code': r['staff_code'] ?? '',
            'staff_name': r['staff_name'] ?? '',
            'wage_basis': basis,
            'base_rate': _round2(rate),
            'payable_days': _round2(payDays),
            'regular_hours': _round2(regHrs),
            'approved_ot_hours': otHrs,
            'approved_overtime_hours': _round2(otHrs),
            'estimated_gross': _round2(estTotal),
            'period_status': pe?['period_status'] ?? 'open_preview',
          };
        }).toList();
        totals['Employees'] = '${rows.length}';
        totals['Estimated Payroll'] = _round2(rows.fold<double>(0, (a, b) => a + _num(b['estimated_gross']))).toStringAsFixed(2);
        totals['Approved OT Hours'] = _round2(rows.fold<double>(0, (a, b) => a + _num(b['approved_overtime_hours']))).toStringAsFixed(2);

      case 'audit_changes':
      default:
        final logs = AttendanceService.rows(reportsData['audit_logs']).where((a) {
          if (employeeId != null && employeeId.isNotEmpty && a['staff_id']?.toString() != employeeId) return false;
          if (!inDateRange(a['created_at'])) return false;
          return matchSearchFields([a['staff_name'], a['staff_code'], a['location_name'], a['entity_type'], a['action']]);
        }).toList();
        cols = const [
          AttendanceReportColumn('created_at', 'Timestamp', width: 145),
          AttendanceReportColumn('staff_name', 'Employee', width: 145),
          AttendanceReportColumn('location_name', 'Branch', width: 110),
          AttendanceReportColumn('entity_type', 'Entity', width: 130),
          AttendanceReportColumn('action', 'Action', width: 145),
          AttendanceReportColumn('reason', 'Reason / Note', width: 200),
        ];
        rows = logs.map((a) {
          final rawAfter = a['after_state'] ?? a['after_data'];
          final after = rawAfter is Map ? Map<String, dynamic>.from(rawAfter) : const <String, dynamic>{};
          return {
            'created_at': (a['created_at'] ?? '').toString().split('.').first,
            'staff_name': a['staff_name'] ?? '-',
            'location_name': a['location_name'] ?? '-',
            'entity_type': a['entity_type'] ?? '',
            'action': a['action'] ?? '',
            'reason': after['reason'] ?? after['override_reason'] ?? after['decision_note'] ?? '-',
          };
        }).toList();
        totals['Audit Entries'] = '${rows.length}';
    }

    return AttendanceReportResult(
      spec: spec,
      columns: cols,
      rows: rows,
      totals: totals,
      periodLabel: periodLabel,
      businessName: businessName,
      locationLabel: locationLabel,
      employeeLabel: employeeLabel,
    );
  }

  /// Builds RFC-4180 CSV bytes with UTF-8 BOM, business header, data rows, and totals.
  Uint8List buildCsvBytes(AttendanceReportResult report) {
    String esc(dynamic v) {
      final s = (v ?? '').toString();
      if (s.contains(',') || s.contains('"') || s.contains('\n') || s.contains('\r')) {
        return '"${s.replaceAll('"', '""')}"';
      }
      return s;
    }

    final lines = <String>[
      '${esc(report.spec.title)},${esc(report.businessName)}',
      'Period,${esc(report.periodLabel)},Branch,${esc(report.locationLabel)},Generated,${esc(DateFormat('yyyy-MM-dd HH:mm').format(DateTime.now()))}',
      if (report.employeeLabel != null) 'Employee,${esc(report.employeeLabel)}',
      '',
      report.columns.map((c) => esc(c.label)).join(','),
      for (final row in report.rows)
        report.columns.map((c) => esc(row[c.key])).join(','),
      '',
      if (report.totals.isNotEmpty)
        report.totals.entries.map((e) => '${esc(e.key)}:,${esc(e.value)}').join(','),
    ];

    final csv = '\uFEFF${lines.join('\r\n')}';
    return Uint8List.fromList(utf8.encode(csv));
  }

  /// Builds formatted XLSX workbook with sheet metadata, typed cells, and totals.
  Uint8List buildExcelBytes(AttendanceReportResult report) {
    final excel = Excel.createExcel();
    final def = excel.getDefaultSheet();
    final sheetName = report.spec.key.replaceAll('_', ' ');
    final safeName = sheetName.length > 30 ? sheetName.substring(0, 30) : sheetName;
    if (def != null) excel.rename(def, safeName);
    final sheet = excel[safeName];

    sheet.appendRow([TextCellValue(report.spec.title), TextCellValue(report.businessName)]);
    sheet.appendRow([
      TextCellValue('Period: ${report.periodLabel}'),
      TextCellValue('Branch: ${report.locationLabel}'),
      TextCellValue('Generated: ${DateFormat('yyyy-MM-dd HH:mm').format(DateTime.now())}'),
    ]);
    sheet.appendRow([]);
    sheet.appendRow(report.columns.map((c) => TextCellValue(c.label)).toList());

    CellValue excelVal(dynamic v) {
      if (v is int) return IntCellValue(v);
      if (v is num) return DoubleCellValue(v.toDouble());
      if (v is bool) return BoolCellValue(v);
      final raw = (v ?? '').toString().trim();
      final asInt = int.tryParse(raw);
      if (asInt != null && RegExp(r'^-?\d+$').hasMatch(raw)) {
        return IntCellValue(asInt);
      }
      final asDouble = double.tryParse(raw);
      if (asDouble != null && RegExp(r'^-?\d+\.\d+$').hasMatch(raw)) {
        return DoubleCellValue(asDouble);
      }
      return TextCellValue(raw);
    }

    for (final row in report.rows) {
      sheet.appendRow(
        report.columns.map((c) => excelVal(row[c.key])).toList(),
      );
    }

    if (report.totals.isNotEmpty) {
      sheet.appendRow([]);
      sheet.appendRow(
        report.totals.entries.expand((e) => [TextCellValue(e.key), excelVal(e.value)]).toList(),
      );
    }

    final bytes = excel.save();
    if (bytes == null) throw StateError('Failed to generate Excel workbook.');
    return Uint8List.fromList(bytes);
  }

  /// Builds clean A4 multi-page PDF document with page numbers, header, and totals.
  Future<Uint8List> buildPdfBytes(AttendanceReportResult report) async {
    pw.ThemeData? theme;
    try {
      final reg = await rootBundle.load('assets/report_fonts/ReportSans.ttf');
      final bold = await rootBundle.load('assets/report_fonts/ReportSans-Bold.ttf');
      final ml = await rootBundle.load('assets/report_fonts/NotoSansMalayalam.ttf');
      final hi = await rootBundle.load('assets/report_fonts/NotoSansDevanagari.ttf');
      theme = pw.ThemeData.withFont(
        base: pw.Font.ttf(reg),
        bold: pw.Font.ttf(bold),
        fontFallback: [pw.Font.ttf(ml), pw.Font.ttf(hi)],
      );
    } catch (_) {
      theme = pw.ThemeData.base();
    }

    final doc = pw.Document(theme: theme);
    final generatedAt = DateFormat('yyyy-MM-dd HH:mm').format(DateTime.now());
    final landscape = report.columns.length > 7;
    final pageFormat = landscape ? PdfPageFormat.a4.landscape : PdfPageFormat.a4;
    final colWidths = <int, pw.TableColumnWidth>{
      for (var i = 0; i < report.columns.length; i++)
        i: pw.FlexColumnWidth(report.columns[i].width),
    };
    final cellAligns = <int, pw.Alignment>{
      for (var i = 0; i < report.columns.length; i++)
        i: report.columns[i].numeric
            ? pw.Alignment.centerRight
            : pw.Alignment.centerLeft,
    };

    doc.addPage(
      pw.MultiPage(
        pageFormat: pageFormat,
        margin: const pw.EdgeInsets.all(24),
        maxPages: 500,
        header: (ctx) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(report.businessName, style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)),
                pw.Text(report.spec.title, style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
              ],
            ),
            pw.SizedBox(height: 2),
            pw.Text(
              'Branch: ${report.locationLabel} • Period: ${report.periodLabel}${report.employeeLabel != null ? ' • Employee: ${report.employeeLabel}' : ''} • Generated: $generatedAt',
              style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey700),
            ),
            pw.Divider(height: 8, thickness: 0.5),
          ],
        ),
        footer: (ctx) => pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text('THQ ERP Attendance Report • Single Calculation Engine Source', style: const pw.TextStyle(fontSize: 7, color: PdfColors.grey600)),
            pw.Text('Page ${ctx.pageNumber} of ${ctx.pagesCount}', style: const pw.TextStyle(fontSize: 7, color: PdfColors.grey600)),
          ],
        ),
        build: (ctx) => [
          if (report.totals.isNotEmpty) ...[
            pw.Wrap(
              spacing: 12,
              runSpacing: 4,
              children: report.totals.entries
                  .map(
                    (e) => pw.Container(
                      padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                      decoration: pw.BoxDecoration(
                        border: pw.Border.all(color: PdfColors.grey400, width: 0.5),
                        borderRadius: pw.BorderRadius.circular(3),
                      ),
                      child: pw.Text('${e.key}: ${e.value}', style: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold)),
                    ),
                  )
                  .toList(),
            ),
            pw.SizedBox(height: 8),
          ],
          if (report.rows.isEmpty)
            pw.Padding(
              padding: const pw.EdgeInsets.all(16),
              child: pw.Text('No attendance records matched the selected criteria.', style: const pw.TextStyle(fontSize: 9)),
            )
          else
            pw.TableHelper.fromTextArray(
              columnWidths: colWidths,
              cellAlignments: cellAligns,
              headers: report.columns.map((c) => c.label).toList(),
              data: report.rows
                  .map(
                    (r) => report.columns
                        .map((c) => '${r[c.key] ?? ''}')
                        .toList(),
                  )
                  .toList(),
              headerStyle: pw.TextStyle(fontSize: 7.5, fontWeight: pw.FontWeight.bold),
              headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
              cellStyle: const pw.TextStyle(fontSize: 7),
              cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
              border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.4),
            ),
        ],
      ),
    );

    return doc.save();
  }

  Future<void> exportCsv(AttendanceReportResult report) async {
    final bytes = buildCsvBytes(report);
    await FileSaver.instance.saveFile(
      name: '${report.spec.key}_${report.periodLabel.replaceAll(' ', '_')}',
      bytes: bytes,
      fileExtension: 'csv',
      mimeType: MimeType.csv,
    );
  }

  Future<void> exportExcel(AttendanceReportResult report) async {
    final bytes = buildExcelBytes(report);
    await FileSaver.instance.saveFile(
      name: '${report.spec.key}_${report.periodLabel.replaceAll(' ', '_')}',
      bytes: bytes,
      fileExtension: 'xlsx',
      mimeType: MimeType.microsoftExcel,
    );
  }

  Future<void> exportPdf(AttendanceReportResult report) async {
    final bytes = await buildPdfBytes(report);
    await FileSaver.instance.saveFile(
      name: '${report.spec.key}_${report.periodLabel.replaceAll(' ', '_')}',
      bytes: bytes,
      fileExtension: 'pdf',
      mimeType: MimeType.pdf,
    );
  }

  Future<void> printA4(AttendanceReportResult report) async {
    final bytes = await buildPdfBytes(report);
    await Printing.layoutPdf(
      name: '${report.spec.title} (${report.periodLabel})',
      onLayout: (_) async => bytes,
    );
  }

  static double _num(dynamic v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
  static double _round2(double v) => (v * 100).round() / 100;
}
