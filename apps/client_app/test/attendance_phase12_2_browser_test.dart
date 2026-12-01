import 'package:client_app/models/client_session.dart';
import 'package:client_app/screens/attendance/attendance_scanner_dialog.dart';
import 'package:client_app/screens/attendance/attendance_screen.dart';
import 'package:client_app/services/attendance_service.dart';
import 'package:client_app/services/browser_route_helper.dart';
import 'package:erp_core/erp_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Phase122FakeAttendanceService extends AttendanceService {
  @override
  Future<Map<String, dynamic>> workspace({
    required String tenantId,
    required String action,
    String? locationId,
    Map<String, dynamic> data = const {},
  }) async {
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
            'active': true,
          },
          {
            'id': 'emp-2',
            'staff_code': 'EMP-002',
            'name': 'Bala Krishnan',
            'department': 'Warehouse',
            'location_id': 'loc-1',
            'location_name': 'Main Branch',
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
            'work_date': '2026-12-01',
            'first_check_in': '2026-12-01T09:00:00+05:30',
            'last_check_out': '2026-12-01T18:00:00+05:30',
            'break_minutes': 30,
            'net_work_minutes': 510,
            'late_minutes': 0,
            'early_departure_minutes': 0,
            'eligible_overtime_minutes': 30,
            'approved_overtime_minutes': 30,
            'overtime_approval_status': 'approved',
            'attendance_status': 'present',
            'payable_day_fraction': 1.0,
            'source_summary': 'mixed',
            'is_locked': false,
          },
        ],
      },
      'employee_detail' => {
        'summaries': [
          {
            'work_date': '2026-12-01',
            'attendance_status': 'present',
            'source_summary': 'mixed',
            'shift_name': 'General Shift',
            'net_work_minutes': 510,
            'break_minutes': 30,
            'payable_day_fraction': 1.0,
          },
        ],
        'events': [
          {
            'id': 'ev-1',
            'work_date': '2026-12-01',
            'event_type': 'CHECK_IN',
            'registration_method': 'qr',
            'verification_result': 'verified',
            'event_timestamp': '2026-12-01T09:00:00+05:30',
            'notes': 'Synced from gate kiosk',
          },
        ],
      },
      'shifts_list' => {
        'shifts': [
          {
            'id': 'sh-1',
            'name': 'General Shift',
            'start_time': '09:00',
            'end_time': '18:00',
            'is_overnight': false,
          },
        ],
        'assignments': [
          {
            'staff_id': 'emp-1',
            'staff_name': 'Amina Rahman',
            'staff_code': 'EMP-001',
            'shift_name': 'General Shift',
          },
        ],
      },
      'policies_list' => {
        'policies': [
          {
            'id': 'pol-1',
            'policy_name': 'Standard Policy',
            'version': 1,
            'is_default': true,
            'kiosk_only_punching': false,
            'grace_late_minutes': 10,
            'grace_early_minutes': 10,
            'half_day_threshold_minutes': 240,
            'full_day_threshold_minutes': 480,
            'overtime_threshold_minutes': 480,
            'overtime_requires_approval': true,
          },
        ],
      },
      'credentials_list' => {
        'staff': [
          {
            'id': 'emp-1',
            'staff_code': 'EMP-001',
            'name': 'Amina Rahman',
            'active': true,
            'credentials': [
              {
                'id': 'cred-1',
                'credential_type': 'qr_badge',
                'credential_identifier': 'QR-AMINA-001',
                'status': 'active',
              },
              {
                'id': 'cred-2',
                'credential_type': 'nfc_card',
                'credential_identifier': 'NFC-OLD-999',
                'status': 'revoked',
              },
            ],
            'biometrics': [],
          },
        ],
      },
      'approvals_list' => {
        'corrections': [
          {
            'id': 'corr-1',
            'staff_name': 'Amina Rahman',
            'work_date': '2026-12-01',
            'request_kind': 'manual_edit',
            'status': 'pending',
            'reason': 'Traffic delay adjustment',
            'location_name': 'Main Branch',
          },
        ],
        'overtime_pending': [
          {
            'staff_id': 'emp-1',
            'staff_name': 'Amina Rahman',
            'work_date': '2026-12-01',
            'eligible_overtime_minutes': 30,
            'location_name': 'Main Branch',
          },
        ],
      },
      'leave_list' => {
        'leave_types': [{'id': 'lt-1', 'name': 'Casual Leave', 'is_paid': true}],
        'leave_requests': [],
        'leave_balances': [],
      },
      'holidays_list' => {
        'holidays': [
          {
            'id': 'hol-1',
            'holiday_date': '2026-12-25',
            'name': 'Christmas',
            'holiday_type': 'public',
          },
        ],
      },
      'audit_list' => {
        'total': 1,
        'rows': [
          {
            'created_at': '2026-12-01T09:15:00Z',
            'action': 'attendance.manual_edit',
            'actor_name': 'Manager',
            'staff_name': 'Amina Rahman',
            'work_date': '2026-12-01',
            'reason': 'Corrected punch on laptop browser',
          },
        ],
      },
      'permissions_overview' => {
        'is_owner': true,
        'effective_permissions': [
          'attendance.view',
          'attendance.manage',
          'attendance.reports_view',
          'attendance.reports_export',
          'attendance.audit_view',
        ],
        'all_permissions': [
          {'key': 'attendance.view', 'name': 'View Attendance'},
          {'key': 'attendance.manage', 'name': 'Manage Attendance'},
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
        'location_summary': [],
        'department_summary': [],
        'manual_events': [],
        'device_events': [],
        'sync_logs': [],
        'audit_logs': [],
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
  }) async => {
    'devices': [
      {
        'id': 'dev-1',
        'device_code': 'KSK-01',
        'device_name': 'Front Gate',
        'location_name': 'Main Branch',
        'status': 'active',
        'capabilities': [
          {'method': 'qr', 'enabled': true},
          {'method': 'face', 'enabled': true},
          {'method': 'fingerprint', 'enabled': true},
        ],
      },
    ],
  };

  @override
  Future<Map<String, dynamic>> closing({
    required String tenantId,
    required String action,
    String? locationId,
    Map<String, dynamic> data = const {},
  }) async => {
    'periods': [
      {
        'id': 'per-1',
        'period_from': '2026-12-01',
        'period_to': '2026-12-31',
        'location_name': 'Main Branch',
        'status': 'under_review',
        'entries': [],
      },
    ],
  };
}

ClientSession _sessionFixture({
  Set<String> roles = const {'owner'},
  Set<String> permissions = const {},
}) => ClientSession(
  business: const ClientBusiness(
    id: 'tenant-1',
    membershipId: 'mem-1',
    name: 'THQ Browser Biz',
    slug: 'thq-browser',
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
  test('BrowserRouteHelper parses query, fragment, and path deep links safely', () {
    final fromQuery = BrowserRouteHelper.parseInitialRoute(
      Uri.parse('https://thq.app/?module=attendance&tab=4'),
    );
    expect(fromQuery.moduleKey, 'attendance');
    expect(fromQuery.tabIndex, 4);

    final fromFrag = BrowserRouteHelper.parseInitialRoute(
      Uri.parse('http://localhost:8080/#/attendance?tab=9'),
    );
    expect(fromFrag.moduleKey, 'attendance');
    expect(fromFrag.tabIndex, 9);

    final fromPath = BrowserRouteHelper.parseInitialRoute(
      Uri.parse('http://localhost:8080/attendance'),
    );
    expect(fromPath.moduleKey, 'attendance');
    expect(fromPath.tabIndex, isNull);

    final rootOnly = BrowserRouteHelper.parseInitialRoute(
      Uri.parse('http://localhost:8080/index.html'),
    );
    expect(rootOnly.moduleKey, isNull);
  });

  test('AttendanceBadgeResolver validates signed QR tokens, active identifiers, revoked tokens, and tenant mismatches', () {
    final staffList = [
      {'id': 'emp-1', 'staff_code': 'EMP-001', 'name': 'Amina Rahman', 'active': true},
    ];
    final credStaff = [
      {
        'id': 'emp-1',
        'staff_code': 'EMP-001',
        'name': 'Amina Rahman',
        'credentials': [
          {
            'id': 'cred-1',
            'credential_type': 'qr_badge',
            'credential_identifier': 'QR-AMINA-001',
            'status': 'active',
          },
          {
            'id': 'cred-2',
            'credential_type': 'nfc_card',
            'credential_identifier': 'NFC-REVOKED-01',
            'status': 'revoked',
          },
        ],
      },
    ];

    final nowUtc = DateTime.utc(2026, 12, 1, 10, 0);
    final validToken = SignedAttendanceQrToken(
      tenantId: 'tenant-1',
      staffId: 'emp-1',
      credentialId: 'cred-1',
      nonce: 'n-123',
      issuedAtUtc: nowUtc.subtract(const Duration(minutes: 2)),
      expiresAtUtc: nowUtc.add(const Duration(minutes: 5)),
      signatureHex: 'sig123',
    ).encode();

    final okQr = AttendanceBadgeResolver.resolveToken(
      rawInput: validToken,
      tenantId: 'tenant-1',
      staffList: staffList,
      credentialsStaff: credStaff,
      nowUtc: nowUtc,
    );
    expect(okQr.matched, isTrue);
    expect(okQr.staffId, 'emp-1');

    final wrongTenant = AttendanceBadgeResolver.resolveToken(
      rawInput: validToken,
      tenantId: 'tenant-other',
      staffList: staffList,
      credentialsStaff: credStaff,
      nowUtc: nowUtc,
    );
    expect(wrongTenant.matched, isFalse);

    final expired = AttendanceBadgeResolver.resolveToken(
      rawInput: validToken,
      tenantId: 'tenant-1',
      staffList: staffList,
      credentialsStaff: credStaff,
      nowUtc: nowUtc.add(const Duration(minutes: 10)),
    );
    expect(expired.matched, isFalse);
    expect(expired.credentialStatus, 'expired');

    final revokedCard = AttendanceBadgeResolver.resolveToken(
      rawInput: 'NFC-REVOKED-01',
      tenantId: 'tenant-1',
      staffList: staffList,
      credentialsStaff: credStaff,
    );
    expect(revokedCard.matched, isFalse);
    expect(revokedCard.credentialStatus, 'revoked');

    final byCode = AttendanceBadgeResolver.resolveToken(
      rawInput: 'emp-001',
      tenantId: 'tenant-1',
      staffList: staffList,
      credentialsStaff: credStaff,
    );
    expect(byCode.matched, isTrue);
    expect(byCode.staffId, 'emp-1');
  });

  testWidgets('USB HID scanner dialog isolates input, displays browser capability chips, and returns inspect outcome', (tester) async {
    AttendanceScannerDialogOutcome? outcome;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () async {
                outcome = await showAttendanceScannerDialog(
                  ctx,
                  tenantId: 'tenant-1',
                  staffList: const [
                    {'id': 'emp-1', 'staff_code': 'EMP-001', 'name': 'Amina Rahman', 'active': true},
                  ],
                  credentialsStaff: const [
                    {
                      'id': 'emp-1',
                      'staff_code': 'EMP-001',
                      'name': 'Amina Rahman',
                      'credentials': [
                        {
                          'id': 'cred-1',
                          'credential_type': 'qr_badge',
                          'credential_identifier': 'QR-AMINA-001',
                          'status': 'active',
                        },
                      ],
                    },
                  ],
                );
              },
              child: const Text('Open Scanner'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open Scanner'));
    await tester.pumpAndSettle();

    expect(find.text('USB HID Scanner: Ready'), findsOneWidget);
    expect(find.text('Direct NFC / Biometrics: Android Kiosk Only'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'QR-AMINA-001');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();

    expect(find.text('Amina Rahman (EMP-001)'), findsOneWidget);
    final inspectBtn = find.text("Inspect Today's Attendance");
    await tester.ensureVisible(inspectBtn);
    await tester.tap(inspectBtn);
    await tester.pumpAndSettle();

    expect(outcome, isNotNull);
    expect(outcome!.staffId, 'emp-1');
    expect(outcome!.action, AttendanceScannerAction.inspectToday);
  });

  for (final size in const [
    Size(1126, 768), // 1366x768 with expanded sidebar (~240px)
    Size(1366, 768),
    Size(1440, 900),
    Size(1920, 1080),
  ]) {
    testWidgets('AttendanceScreen renders all 11 tabs cleanly with zero overflow at ${size.width.toInt()}x${size.height.toInt()}', (tester) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final fake = _Phase122FakeAttendanceService();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AttendanceScreen(session: _sessionFixture(), service: fake),
          ),
        ),
      );
      await tester.pumpAndSettle();

      const tabLabels = [
        'Dashboard',
        'Register & Manual',
        'Employee History',
        'Shifts & Breaks',
        'Credentials & Kiosks',
        'Approvals (2)',
        'Leave & Holidays',
        'Policies & Access',
        'Closing & Payroll',
        'Reports & Print',
        'Audit History',
      ];

      for (final label in tabLabels) {
        final finder = find.text(label);
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'Unexpected layout error on $label at $size');
        if (label == 'Reports & Print') {
          expect(find.text('Preview A4'), findsOneWidget);
        }
      }

      expect(find.text('Badge Lookup'), findsOneWidget);
    });
  }
}
