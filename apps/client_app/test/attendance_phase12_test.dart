import 'dart:convert';

import 'package:client_app/models/client_session.dart';
import 'package:client_app/screens/attendance/attendance_screen.dart';
import 'package:client_app/services/attendance_report_service.dart';
import 'package:client_app/services/attendance_service.dart';
import 'package:excel/excel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Phase12FakeAttendanceService extends AttendanceService {
  final List<(String action, Map<String, dynamic> data)> workspaceCalls = [];
  final List<(String action, Map<String, dynamic> data)> closingCalls = [];

  @override
  Future<Map<String, dynamic>> workspace({
    required String tenantId,
    required String action,
    String? locationId,
    Map<String, dynamic> data = const {},
  }) async {
    workspaceCalls.add((action, Map<String, dynamic>.from(data)));
    return switch (action) {
      'dashboard' => {
        'kpis': {
          'expected_employees': 4,
          'present': 3,
          'absent': 1,
          'late': 1,
          'on_leave': 0,
          'currently_working': 2,
          'on_break': 0,
          'checked_out': 1,
          'missing_punches': 1,
          'overtime_pending': 1,
          'manual_adjusted_today': 1,
          'kiosks_online': 1,
          'kiosks_total': 1,
        },
      },
      'staff_list' => {
        'staff': [
          {
            'id': 'emp-1',
            'staff_code': 'EMP-001',
            'name': 'Amina Rahman',
            'department': 'Sales',
            'location_id': 'loc-1',
            'location_name': 'Main Branch',
            'wage_basis': 'daily',
            'base_rate': 800,
            'overtime_rate': 150,
            'active': true,
          },
          {
            'id': 'emp-2',
            'staff_code': 'EMP-002',
            'name': 'Bala Krishnan',
            'department': 'Warehouse',
            'location_id': 'loc-1',
            'location_name': 'Main Branch',
            'wage_basis': 'hourly',
            'base_rate': 120,
            'overtime_rate': 180,
            'active': true,
          },
        ],
      },
      'register' => {
        'rows': [
          {
            'staff_id': 'emp-1',
            'staff_name': 'Amina Rahman',
            'staff_code': 'EMP-001',
            'department': 'Sales',
            'location_id': 'loc-1',
            'location_name': 'Main Branch',
            'shift_name': 'General Shift',
            'work_date': '2026-11-30',
            'first_check_in': '2026-11-30T09:00:00+05:30',
            'last_check_out': '2026-11-30T18:00:00+05:30',
            'break_minutes': 30,
            'net_work_minutes': 510,
            'late_minutes': 0,
            'early_departure_minutes': 0,
            'eligible_overtime_minutes': 30,
            'approved_overtime_minutes': 30,
            'overtime_approval_status': 'approved',
            'attendance_status': 'present',
            'payable_day_fraction': 1.0,
            'payable_hours': 8.5,
            'source_summary': 'manual',
            'is_locked': false,
          },
          {
            'staff_id': 'emp-2',
            'staff_name': 'Bala Krishnan',
            'staff_code': 'EMP-002',
            'department': 'Warehouse',
            'location_id': 'loc-1',
            'location_name': 'Main Branch',
            'shift_name': 'General Shift',
            'work_date': '2026-11-30',
            'first_check_in': '2026-11-30T09:25:00+05:30',
            'last_check_out': null,
            'break_minutes': 0,
            'net_work_minutes': 0,
            'late_minutes': 25,
            'early_departure_minutes': 0,
            'eligible_overtime_minutes': 0,
            'approved_overtime_minutes': 0,
            'overtime_approval_status': 'none',
            'attendance_status': 'missing_punch',
            'missing_punch_type': 'missing_out',
            'payable_day_fraction': 0.0,
            'payable_hours': 0.0,
            'source_summary': 'kiosk',
            'is_locked': false,
          },
        ],
      },
      'shifts_list' => {
        'shifts': [
          {
            'id': 'sh-1',
            'shift_code': 'GEN',
            'name': 'General Shift',
            'shift_type': 'general',
            'start_time': '09:00:00',
            'end_time': '18:00:00',
            'full_day_minutes': 450,
            'half_day_minutes': 240,
            'overtime_after_minutes': 480,
          },
        ],
        'assignments': [],
      },
      'policies_list' => {
        'policies': [
          {
            'id': 'pol-1',
            'policy_name': 'Standard Policy',
            'version': 1,
            'is_default': true,
            'kiosk_only_punching': true,
            'grace_late_minutes': 10,
            'grace_early_minutes': 10,
            'half_day_threshold_minutes': 240,
            'full_day_threshold_minutes': 450,
            'overtime_threshold_minutes': 480,
            'min_overtime_block_minutes': 15,
            'overtime_requires_approval': true,
            'break_deduction_mode': 'actual_unpaid',
          },
        ],
      },
      'credentials_list' => {'staff': []},
      'approvals_list' => {'corrections': [], 'overtime_pending': []},
      'leave_list' => {
        'leave_types': [
          {'id': 'lt-1', 'code': 'CL', 'name': 'Casual Leave', 'is_paid': true, 'annual_allowance': 12},
        ],
        'leave_requests': [],
        'leave_balances': [],
      },
      'holidays_list' => {'holidays': []},
      'audit_list' => {
        'total': 1,
        'rows': [
          {
            'id': 'aud-1',
            'action': 'attendance.manual_entry',
            'entity_type': 'attendance_daily_summary',
            'staff_name': 'Amina Rahman',
            'staff_code': 'EMP-001',
            'location_name': 'Main Branch',
            'created_at': '2026-11-30T18:15:00Z',
            'actor_id': 'user-1',
            'before_state': null,
            'after_state': {'attendance_status': 'present'},
          },
        ],
      },
      'permissions_overview' => {
        'is_owner': false,
        'effective_permissions': ['attendance.view', 'attendance.manual_create'],
        'all_permissions': [
          {'key': 'attendance.manual_create', 'name': 'Manual Attendance Entry'},
          {'key': 'attendance.reopen', 'name': 'Reopen Attendance Periods'},
        ],
        'roles': [],
      },
      'reports' => {
        'employee_summary': [
          {
            'staff_id': 'emp-1',
            'staff_code': 'EMP-001',
            'staff_name': 'Amina Rahman',
            'department': 'Sales',
            'location_name': 'Main Branch',
            'present_days': 1,
            'half_days': 0,
            'absent_days': 0,
            'paid_leave_days': 0,
            'unpaid_leave_days': 0,
            'missing_punch_days': 0,
            'total_work_hours': 8.5,
            'approved_overtime_hours': 0.5,
            'payable_days': 1.0,
          },
        ],
        'daily_rows': [],
        'location_summary': [
          {'location_name': 'Main Branch', 'employees_count': 2, 'present_days': 1, 'absent_days': 0, 'leave_days': 0, 'missing_punch_days': 1, 'total_work_hours': 8.5, 'approved_overtime_hours': 0.5, 'payable_days': 1.0},
        ],
        'department_summary': [
          {'department': 'Sales', 'employees_count': 1, 'present_days': 1, 'absent_days': 0, 'total_work_hours': 8.5, 'approved_overtime_hours': 0.5, 'payable_days': 1.0},
        ],
        'manual_events': [
          {'work_date': '2026-11-30', 'staff_code': 'EMP-001', 'staff_name': 'Amina Rahman', 'event_type': 'CHECK_IN', 'registration_method': 'manual', 'event_timestamp': '2026-11-30T09:00:00+05:30', 'notes': 'Manual desk entry', 'is_voided': false},
        ],
        'device_events': [],
        'sync_logs': [],
        'audit_logs': [],
      },
      'manual_entry' || 'manual_edit' => {'saved': true, 'summary': {'attendance_status': 'present'}},
      'manual_bulk_entry' => {
        'succeeded': 1,
        'failed': 1,
        'results': [
          {'staff_id': 'emp-1', 'ok': true},
          {'staff_id': 'emp-2', 'ok': false, 'error': 'Pre-join date rejected'},
        ],
      },
      _ => {'ok': true},
    };
  }

  @override
  Future<Map<String, dynamic>> devices({
    required String tenantId,
    required String action,
    String? locationId,
    Map<String, dynamic> data = const {},
  }) async {
    return {
      'devices': [
        {
          'id': 'dev-1',
          'device_code': 'KSK-01',
          'device_name': 'Front Gate',
          'location_name': 'Main Branch',
          'status': 'active',
          'app_version': '8.4.5',
        },
      ],
    };
  }

  @override
  Future<Map<String, dynamic>> closing({
    required String tenantId,
    required String action,
    String? locationId,
    Map<String, dynamic> data = const {},
  }) async {
    closingCalls.add((action, Map<String, dynamic>.from(data)));
    return {
      'periods': [
        {
          'id': 'per-1',
          'period_from': '2026-11-01',
          'period_to': '2026-11-30',
          'location_name': 'Main Branch',
          'status': 'finalized',
          'entries': [
            {
              'staff_id': 'emp-1',
              'staff_code': 'EMP-001',
              'staff_name': 'Amina Rahman',
              'wage_basis': 'daily',
              'payable_days': 1.0,
              'regular_hours': 8.0,
              'approved_overtime_hours': 0.5,
              'computed_base_amount': 800.0,
              'computed_overtime_amount': 75.0,
              'transfer_status': 'pending',
            },
          ],
        },
      ],
    };
  }
}

ClientSession _buildSession({
  Set<String> roles = const {'owner'},
  Set<String> permissions = const {},
}) => ClientSession(
  business: const ClientBusiness(
    id: 'tenant-1',
    membershipId: 'mem-1',
    name: 'THQ Test Biz',
    slug: 'thq-test',
    businessType: 'retail',
    status: 'active',
  ),
  modules: const [
    ClientModule(
      key: 'attendance',
      name: 'Attendance & Workforce',
      description: 'Attendance',
      category: 'Operations',
      sortOrder: 66,
    ),
  ],
  roles: roles,
  permissions: permissions,
  currencyCode: 'INR',
  timezone: 'Asia/Kolkata',
  locale: 'en_IN',
  locations: const [
    ClientLocationAccess(
      id: 'loc-1',
      code: 'MAIN',
      name: 'Main Branch',
      type: 'store',
      trackingCode: null,
      accessLevel: 'manage',
    ),
  ],
);

void main() {
  test('AttendanceService date/time helpers format cleanly', () {
    final isoSame = AttendanceService.combineDateAndHhMmIso('2026-11-30', '09:15');
    final isoNext = AttendanceService.combineDateAndHhMmIso(
      '2026-11-30',
      '05:30',
      nextDay: true,
    );
    expect(isoSame, startsWith('2026-11-30T09:15:00'));
    expect(isoNext, startsWith('2026-12-01T05:30:00'));
    expect(AttendanceService.formatMinutes(510), '8h 30m');
    expect(AttendanceService.formatTimeLocal(isoSame), '09:15');
  });

  test('AttendanceReportService generates all 20 reports, reconciles totals, and produces CSV/XLSX/PDF bytes', () async {
    expect(AttendanceReportService.catalog.length, 20);
    final svc = AttendanceReportService();
    final fake = _Phase12FakeAttendanceService();
    final reports = await fake.workspace(tenantId: 't1', action: 'reports');
    final register = AttendanceService.rows(
      (await fake.workspace(tenantId: 't1', action: 'register'))['rows'],
    );
    final periods = AttendanceService.rows(
      (await fake.closing(tenantId: 't1', action: 'list'))['periods'],
    );
    final devices = AttendanceService.rows(
      (await fake.devices(tenantId: 't1', action: 'list'))['devices'],
    );

    for (final spec in AttendanceReportService.catalog) {
      final result = svc.buildReport(
        reportKey: spec.key,
        businessName: 'THQ Test Biz',
        locationLabel: 'Main Branch',
        from: DateTime(2026, 11, 1),
        to: DateTime(2026, 11, 30),
        reportsData: reports,
        registerRows: register,
        corrections: const [],
        overtimePending: const [],
        leaveRequests: const [],
        holidays: const [],
        devices: devices,
        periods: periods,
      );
      expect(result.columns, isNotEmpty, reason: '${spec.key} missing columns');
      final csvBytes = svc.buildCsvBytes(result);
      final csvText = utf8.decode(csvBytes);
      expect(csvText, contains(result.columns.first.label));

      final xlsxBytes = svc.buildExcelBytes(result);
      expect(xlsxBytes.length, greaterThan(100));
      expect(xlsxBytes[0], 0x50); // 'P'
      expect(xlsxBytes[1], 0x4B); // 'K' (ZIP container)

      final pdfBytes = await svc.buildPdfBytes(result);
      expect(pdfBytes.length, greaterThan(200));
      expect(ascii.decode(pdfBytes.take(5).toList()), '%PDF-');
    }

    // Verify reconciliation on Payroll Summary report
    final payroll = svc.buildReport(
      reportKey: 'payroll_summary',
      businessName: 'THQ Test Biz',
      locationLabel: 'Main Branch',
      from: DateTime(2026, 11, 1),
      to: DateTime(2026, 11, 30),
      reportsData: reports,
      registerRows: register,
      corrections: const [],
      overtimePending: const [],
      leaveRequests: const [],
      holidays: const [],
      devices: devices,
      periods: periods,
    );
    expect(payroll.rows.length, 1);
    expect(payroll.rows.first['estimated_gross'], 875.0);
    expect(payroll.totals['Estimated Payroll'], '875.00');

    // Phase 12.1: Decode XLSX & assert worksheet structure + numeric totals
    final xlsxBytes = svc.buildExcelBytes(payroll);
    final decoded = Excel.decodeBytes(xlsxBytes);
    expect(decoded.tables.keys, contains('payroll summary'));
    final sheet = decoded.tables['payroll summary']!;
    final lastRow = sheet.rows.last;
    bool isNumericValue(CellValue? v, num expected) {
      if (v is DoubleCellValue) return v.value == expected.toDouble();
      if (v is IntCellValue) return v.value == expected.toInt();
      return false;
    }

    expect(
      lastRow.any((c) => isNumericValue(c?.value, 875)),
      isTrue,
      reason: 'Estimated Payroll total must be stored as numeric CellValue in XLSX (${lastRow.map((c) => '${c?.value.runtimeType}:${c?.value}').toList()})',
    );

    // Phase 12.1: RFC-4180 CSV escaping (commas, quotes, newlines) & Unicode handling
    final unicodeReport = svc.buildReport(
      reportKey: 'manual_entries',
      businessName: 'THQ "Global", Co\nBranch 1',
      locationLabel: 'Kochi, Kerala',
      from: DateTime(2026, 11, 1),
      to: DateTime(2026, 11, 30),
      reportsData: {
        'manual_events': [
          {
            'staff_id': 'emp-1',
            'staff_code': 'EMP-001',
            'staff_name': 'അമീന, "Lead"',
            'location_name': 'Main Branch',
            'event_type': 'CHECK_IN',
            'registration_method': 'manual',
            'event_timestamp': '2026-11-30T09:00:00+05:30',
            'notes': 'Line1\nLine2',
            'is_voided': false,
          },
        ],
      },
      registerRows: const [],
      corrections: const [],
      overtimePending: const [],
      leaveRequests: const [],
      holidays: const [],
      devices: const [],
      periods: const [],
      employeeId: 'emp-1',
    );
    final escapedCsv = utf8.decode(svc.buildCsvBytes(unicodeReport));
    expect(escapedCsv, contains('"THQ ""Global"", Co\nBranch 1"'));
    expect(escapedCsv, contains('"അമീന, ""Lead"" (EMP-001)"'));
    expect(escapedCsv, contains('"Line1\nLine2"'));

    // Phase 12.1: Leave & Holiday report respects employeeId filter cleanly
    final leaveEmpOnly = svc.buildReport(
      reportKey: 'leave_holiday',
      businessName: 'THQ Test Biz',
      locationLabel: 'Main Branch',
      from: DateTime(2026, 11, 1),
      to: DateTime(2026, 11, 30),
      reportsData: const {},
      registerRows: const [],
      corrections: const [],
      overtimePending: const [],
      leaveRequests: [
        {'staff_id': 'emp-1', 'staff_name': 'Amina', 'staff_code': 'EMP-001', 'leave_type_name': 'CL', 'from_date': '2026-11-10', 'to_date': '2026-11-10', 'total_days': 1, 'status': 'approved', 'is_paid': true},
        {'staff_id': 'emp-2', 'staff_name': 'Bala', 'staff_code': 'EMP-002', 'leave_type_name': 'CL', 'from_date': '2026-11-12', 'to_date': '2026-11-12', 'total_days': 1, 'status': 'approved', 'is_paid': true},
      ],
      holidays: [
        {'holiday_date': '2026-11-01', 'name': 'State Day', 'active': true, 'is_paid': true},
      ],
      devices: const [],
      periods: const [],
      employeeId: 'emp-1',
    );
    expect(leaveEmpOnly.rows.length, 1);
    expect(leaveEmpOnly.rows.first['staff_name'], contains('Amina'));
  });

  testWidgets('Owner can open Add Manual modal, submit validated entry, and browse Reports & Audit tabs', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 960);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final service = _Phase12FakeAttendanceService();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AttendanceScreen(session: _buildSession(), service: service),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Add Manual'), findsOneWidget);
    expect(find.text('Bulk Entry'), findsOneWidget);
    expect(find.text('Reports & Print'), findsOneWidget);
    expect(find.text('Audit History'), findsOneWidget);

    // Open Add Manual dialog & verify live calculation preview
    await tester.tap(find.text('Add Manual'));
    await tester.pumpAndSettle();
    expect(find.text('Add Manual Attendance'), findsOneWidget);
    expect(find.textContaining('Preview: Present'), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextField, 'Mandatory Audit Reason *'),
      'Field service shift',
    );
    await tester.tap(find.text('Save Attendance'));
    await tester.pumpAndSettle();

    final savedCalls = service.workspaceCalls
        .where((c) => c.$1 == 'manual_entry')
        .toList();
    expect(savedCalls.length, 1);
    expect(savedCalls.first.$2['reason'], 'Field service shift');
    expect(savedCalls.first.$2['check_in_at'], isNotNull);
    expect(savedCalls.first.$2['check_out_at'], isNotNull);

    // Switch to Reports & Print tab and verify Export CSV / Excel / PDF / Print A4 buttons
    await tester.ensureVisible(find.text('Reports & Print'));
    await tester.tap(find.text('Reports & Print'));
    await tester.pumpAndSettle();
    expect(find.text('Export CSV'), findsOneWidget);
    expect(find.text('Export Excel'), findsOneWidget);
    expect(find.text('Export PDF'), findsOneWidget);
    expect(find.text('Print A4'), findsOneWidget);

    // Switch to Audit History tab
    await tester.ensureVisible(find.text('Audit History'));
    await tester.tap(find.text('Audit History'));
    await tester.pumpAndSettle();
    expect(find.text('attendance.manual_entry'), findsOneWidget);
    // Drain ThqNotify auto-dismiss timer cleanly before teardown
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('Restricted clerk respects granular permissions across UI', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 960);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final service = _Phase12FakeAttendanceService();
    final restrictedSession = _buildSession(
      roles: const {'employee'},
      permissions: const {'attendance.view', 'attendance.manual_create', 'attendance.reports_view'},
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AttendanceScreen(session: restrictedSession, service: service),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Clerk CAN add manual attendance
    expect(find.text('Add Manual'), findsOneWidget);
    expect(find.text('Bulk Entry'), findsOneWidget);
    // Clerk CANNOT recalculate (needs attendance.manage) or trigger audit_list RPC
    expect(find.text('Recalculate'), findsNothing);
    expect(service.workspaceCalls.where((c) => c.$1 == 'audit_list'), isEmpty);

    // Closing tab hides Transfer to Payroll & Reopen from unauthorized clerk
    await tester.ensureVisible(find.text('Closing & Payroll'));
    await tester.tap(find.text('Closing & Payroll'));
    await tester.pumpAndSettle();
    expect(find.text('Transfer to Payroll'), findsNothing);
    expect(find.text('Reopen'), findsNothing);

    // Audit History tab shows permission denial
    await tester.ensureVisible(find.text('Audit History'));
    await tester.tap(find.text('Audit History'));
    await tester.pumpAndSettle();
    expect(
      find.text('You do not have permission to view attendance audit history.'),
      findsOneWidget,
    );
  });

  testWidgets('Owner can add multi-session manual entry and review bulk partial failures', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 960);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final service = _Phase12FakeAttendanceService();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AttendanceScreen(session: _buildSession(), service: service),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Multi-session manual entry (+ Add Session)
    await tester.tap(find.text('Add Manual'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add Session'));
    await tester.pumpAndSettle();
    expect(find.text('Work Sessions (2)'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, 'Mandatory Audit Reason *'),
      'Split shift coverage',
    );
    await tester.tap(find.text('Save Attendance'));
    await tester.pumpAndSettle();

    final multiCall = service.workspaceCalls.lastWhere((c) => c.$1 == 'manual_entry');
    expect(multiCall.$2['sessions'], isA<List>());
    expect((multiCall.$2['sessions'] as List).length, 2);

    // Bulk Entry partial success + failure readout
    await tester.tap(find.text('Bulk Entry'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Select Filtered'));
    await tester.enterText(
      find.widgetWithText(TextField, 'Mandatory Bulk Reason *'),
      'Batch branch shift',
    );
    await tester.tap(find.text('Preview Bulk'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm & Apply Bulk'));
    await tester.pumpAndSettle();

    expect(find.text('Succeeded: 1'), findsOneWidget);
    expect(find.text('Failed: 1'), findsOneWidget);
    expect(find.text('Pre-join date rejected'), findsOneWidget);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
  });
}
