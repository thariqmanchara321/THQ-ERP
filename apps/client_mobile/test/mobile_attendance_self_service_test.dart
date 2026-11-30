import 'package:client_mobile/models/mobile_session.dart';
import 'package:client_mobile/screens/workspace/mobile_attendance_self_service_page.dart';
import 'package:client_mobile/services/mobile_client_service.dart';
import 'package:erp_core/erp_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeMobileAttendanceService extends MobileClientService {
  final List<String> actions = [];

  @override
  Future<Map<String, dynamic>> attendanceSelfService(
    MobileSession s, {
    required String action,
    Map<String, dynamic> data = const {},
  }) async {
    actions.add(action);
    if (action == 'overview') {
      return {
        'employee': {
          'id': 'emp-1',
          'staff_code': 'EMP-001',
          'name': 'Rafi',
        },
        'current_shift': {
          'name': 'General Shift',
          'start_time': '09:00:00',
          'end_time': '18:00:00',
        },
        'summaries': [
          {
            'work_date': '2026-11-30',
            'attendance_status': 'present',
            'net_work_minutes': 495,
            'late_minutes': 0,
            'approved_overtime_minutes': 15,
            'overtime_approval_status': 'approved',
          },
        ],
        'leave_types': [
          {'id': 'lt-1', 'name': 'Casual Leave'},
        ],
        'leave_balances': [
          {'leave_type_name': 'Casual Leave', 'used_days': 1, 'allocated_days': 12, 'pending_days': 0},
        ],
        'leave_requests': [],
        'correction_requests': [],
      };
    }
    return {'submitted': true};
  }
}

void main() {
  const session = MobileSession(
    tenantId: 't1',
    businessName: 'THQ Biz',
    deviceId: 'd1',
    deviceCode: 'MOB-1',
    deviceName: 'Mobile',
    locationId: 'l1',
    locationCode: 'MAIN',
    locationName: 'Main Branch',
    currencyCode: 'INR',
    username: 'rafi',
    canViewAllLocations: false,
    canApprove: false,
    canReceiveCustomerPayment: false,
    canViewNotifications: true,
    canViewAudit: false,
    canViewTraceability: false,
    canViewWarranty: false,
    locations: [],
    release: ThqMobileReleaseStatus.unknown(),
  );

  testWidgets('MobileAttendanceSelfServicePage shows self-service history without mobile check-in punching', (tester) async {
    final service = _FakeMobileAttendanceService();
    await tester.pumpWidget(
      MaterialApp(
        home: MobileAttendanceSelfServicePage(session: session, service: service),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('My Attendance & Leave'), findsOneWidget);
    expect(find.textContaining('Rafi • EMP-001'), findsOneWidget);
    expect(find.textContaining('General Shift'), findsOneWidget);
    expect(find.textContaining('kiosk-only'), findsOneWidget);
    // Ensure no mobile Check-In / Check-Out punch buttons exist
    expect(find.widgetWithText(FilledButton, 'Check In'), findsNothing);
    expect(find.widgetWithText(FilledButton, 'Check Out'), findsNothing);
  });
}
