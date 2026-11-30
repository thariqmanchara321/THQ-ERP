import 'package:client_app/models/client_session.dart';
import 'package:client_app/screens/attendance/attendance_screen.dart';
import 'package:client_app/services/attendance_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeAttendanceService extends AttendanceService {
  final List<String> calls = [];

  @override
  Future<Map<String, dynamic>> workspace({
    required String tenantId,
    required String action,
    String? locationId,
    Map<String, dynamic> data = const {},
  }) async {
    calls.add('workspace:$action');
    return switch (action) {
      'dashboard' => {
        'kpis': {
          'expected_employees': 12,
          'present': 10,
          'absent': 1,
          'late': 2,
          'on_leave': 1,
          'currently_working': 9,
          'on_break': 1,
          'checked_out': 0,
          'missing_punches': 0,
          'overtime_pending': 1,
          'kiosks_online': 1,
          'kiosks_total': 1,
        },
      },
      'register' => {
        'rows': [
          {
            'staff_id': 'emp-1',
            'staff_name': 'Amina',
            'staff_code': 'EMP-001',
            'location_name': 'Main Branch',
            'shift_name': 'General Shift',
            'work_date': '2026-11-30',
            'first_check_in': '2026-11-30T09:02:00+05:30',
            'last_check_out': '2026-11-30T18:10:00+05:30',
            'break_minutes': 30,
            'net_work_minutes': 518,
            'late_minutes': 0,
            'approved_overtime_minutes': 0,
            'attendance_status': 'present',
          },
        ],
      },
      'shifts_list' => {'shifts': [], 'assignments': []},
      'policies_list' => {'policies': []},
      'credentials_list' => {'staff': []},
      'approvals_list' => {'corrections': [], 'overtime_pending': []},
      'leave_list' => {
        'leave_types': [],
        'leave_requests': [],
        'leave_balances': [],
      },
      'holidays_list' => {'holidays': []},
      'reports' => {'employee_summary': []},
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
    calls.add('devices:$action');
    return {'devices': []};
  }

  @override
  Future<Map<String, dynamic>> closing({
    required String tenantId,
    required String action,
    String? locationId,
    Map<String, dynamic> data = const {},
  }) async {
    calls.add('closing:$action');
    return {'periods': []};
  }
}

const _session = ClientSession(
  business: ClientBusiness(
    id: 'tenant-1',
    membershipId: 'mem-1',
    name: 'THQ Test Biz',
    slug: 'thq-test',
    businessType: 'retail',
    status: 'active',
  ),
  modules: [
    ClientModule(
      key: 'attendance',
      name: 'Attendance & Workforce',
      description: 'Attendance',
      category: 'Operations',
      sortOrder: 66,
    ),
  ],
  roles: {'owner'},
  permissions: {},
  currencyCode: 'INR',
  timezone: 'Asia/Kolkata',
  locale: 'en_IN',
  locations: [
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
  testWidgets('AttendanceScreen renders dashboard KPIs, tabs, and register row', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 960);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final service = _FakeAttendanceService();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AttendanceScreen(session: _session, service: service),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Attendance & Workforce'), findsOneWidget);
    expect(find.text('12'), findsOneWidget); // expected employees
    expect(find.text('10'), findsOneWidget); // present
    expect(find.textContaining('Amina'), findsOneWidget);
    expect(service.calls, contains('workspace:dashboard'));
    expect(service.calls, contains('devices:list'));
    expect(service.calls, contains('closing:list'));
  });
}
