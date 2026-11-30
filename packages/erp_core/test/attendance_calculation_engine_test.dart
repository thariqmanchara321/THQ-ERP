import 'package:erp_core/erp_core.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const engine = AttendanceCalculationEngine();
  const tzIst = Duration(hours: 5, minutes: 30);

  DateTime ist(int y, int m, int d, int hh, [int mm = 0]) =>
      DateTime.utc(y, m, d, hh, mm).subtract(tzIst);

  group('AttendanceCalculationEngine — Core Calculations', () {
    const generalShift = AttendanceShift(
      id: 'sh-gen',
      code: 'GEN',
      name: 'General Shift',
      type: AttendanceShiftType.general,
      startMinuteOfDay: 9 * 60, // 09:00
      endMinuteOfDay: 18 * 60, // 18:00
      minWorkingMinutes: 480,
      halfDayMinutes: 240,
      fullDayMinutes: 450,
      graceLateMinutes: 10,
      graceEarlyMinutes: 10,
      overtimeAfterMinutes: 480,
      weeklyWorkDays: {1, 2, 3, 4, 5, 6},
    );

    test('standard full-day check-in and check-out with unpaid break', () {
      final res = engine.calculateDay(
        workDate: DateTime.utc(2026, 11, 10),
        shift: generalShift,
        events: [
          AttendanceEventInput(
            eventUuid: 'e1',
            type: AttendanceEventType.checkIn,
            timestampUtc: ist(2026, 11, 10, 9, 5),
            sequenceNo: 1,
          ),
          AttendanceEventInput(
            eventUuid: 'e2',
            type: AttendanceEventType.breakStart,
            timestampUtc: ist(2026, 11, 10, 13, 0),
            sequenceNo: 2,
          ),
          AttendanceEventInput(
            eventUuid: 'e3',
            type: AttendanceEventType.breakEnd,
            timestampUtc: ist(2026, 11, 10, 13, 45),
            sequenceNo: 3,
          ),
          AttendanceEventInput(
            eventUuid: 'e4',
            type: AttendanceEventType.checkOut,
            timestampUtc: ist(2026, 11, 10, 18, 0),
            sequenceNo: 4,
          ),
        ],
      );

      expect(res.status, AttendanceDayStatus.present);
      expect(res.grossMinutes, 535);
      expect(res.breakMinutes, 45);
      expect(res.unpaidBreakMinutes, 45);
      expect(res.netWorkMinutes, 490);
      expect(res.lateMinutes, 0); // within 10m grace
      expect(res.earlyDepartureMinutes, 0);
      expect(res.payableDayFraction, 1.0);
    });

    test('multiple sessions and multiple breaks accumulate accurately', () {
      final res = engine.calculateDay(
        workDate: DateTime.utc(2026, 11, 10),
        shift: generalShift,
        events: [
          AttendanceEventInput(
            eventUuid: 'e1',
            type: AttendanceEventType.checkIn,
            timestampUtc: ist(2026, 11, 10, 9, 0),
          ),
          AttendanceEventInput(
            eventUuid: 'e2',
            type: AttendanceEventType.breakStart,
            timestampUtc: ist(2026, 11, 10, 11, 0),
          ),
          AttendanceEventInput(
            eventUuid: 'e3',
            type: AttendanceEventType.breakEnd,
            timestampUtc: ist(2026, 11, 10, 11, 15),
          ),
          AttendanceEventInput(
            eventUuid: 'e4',
            type: AttendanceEventType.checkOut,
            timestampUtc: ist(2026, 11, 10, 13, 0),
          ),
          AttendanceEventInput(
            eventUuid: 'e5',
            type: AttendanceEventType.checkIn,
            timestampUtc: ist(2026, 11, 10, 14, 0),
          ),
          AttendanceEventInput(
            eventUuid: 'e6',
            type: AttendanceEventType.checkOut,
            timestampUtc: ist(2026, 11, 10, 18, 0),
          ),
        ],
      );

      expect(res.status, AttendanceDayStatus.present);
      expect(res.breakMinutes, 15);
      expect(res.netWorkMinutes, 465); // (4h - 15m) + 4h = 7h45m
    });

    test('paid break mode does not deduct break minutes', () {
      final res = engine.calculateDay(
        workDate: DateTime.utc(2026, 11, 10),
        shift: generalShift,
        policy: const AttendancePolicyConfig(
          breakDeductionMode: BreakDeductionMode.paidAll,
        ),
        events: [
          AttendanceEventInput(
            eventUuid: 'e1',
            type: AttendanceEventType.checkIn,
            timestampUtc: ist(2026, 11, 10, 9, 0),
          ),
          AttendanceEventInput(
            eventUuid: 'e2',
            type: AttendanceEventType.breakStart,
            timestampUtc: ist(2026, 11, 10, 13, 0),
          ),
          AttendanceEventInput(
            eventUuid: 'e3',
            type: AttendanceEventType.breakEnd,
            timestampUtc: ist(2026, 11, 10, 13, 30),
          ),
          AttendanceEventInput(
            eventUuid: 'e4',
            type: AttendanceEventType.checkOut,
            timestampUtc: ist(2026, 11, 10, 17, 0),
          ),
        ],
      );

      expect(res.paidBreakMinutes, 30);
      expect(res.unpaidBreakMinutes, 0);
      expect(res.netWorkMinutes, 480);
    });

    test('late arrival and early departure outside grace periods', () {
      final res = engine.calculateDay(
        workDate: DateTime.utc(2026, 11, 10),
        shift: generalShift,
        events: [
          AttendanceEventInput(
            eventUuid: 'e1',
            type: AttendanceEventType.checkIn,
            timestampUtc: ist(2026, 11, 10, 9, 25),
          ),
          AttendanceEventInput(
            eventUuid: 'e2',
            type: AttendanceEventType.checkOut,
            timestampUtc: ist(2026, 11, 10, 17, 30),
          ),
        ],
      );

      expect(res.lateMinutes, 25);
      expect(res.earlyDepartureMinutes, 30);
      expect(res.status, AttendanceDayStatus.present);
    });

    test('half-day threshold classifies 4.5h work as half_day', () {
      final res = engine.calculateDay(
        workDate: DateTime.utc(2026, 11, 10),
        shift: generalShift,
        events: [
          AttendanceEventInput(
            eventUuid: 'e1',
            type: AttendanceEventType.checkIn,
            timestampUtc: ist(2026, 11, 10, 9, 0),
          ),
          AttendanceEventInput(
            eventUuid: 'e2',
            type: AttendanceEventType.checkOut,
            timestampUtc: ist(2026, 11, 10, 13, 30),
          ),
        ],
      );

      expect(res.status, AttendanceDayStatus.halfDay);
      expect(res.payableDayFraction, 0.5);
    });

    test('overnight shift maps next-morning checkout back to shift start date', () {
      const nightShift = AttendanceShift(
        id: 'sh-night',
        code: 'NIGHT',
        name: 'Night Shift',
        type: AttendanceShiftType.night,
        startMinuteOfDay: 22 * 60,
        endMinuteOfDay: 6 * 60,
        crossesMidnight: true,
        weeklyWorkDays: {1, 2, 3, 4, 5, 6, 7},
      );

      final checkOutDate = engine.resolveWorkDate(
        eventTimestampUtc: ist(2026, 11, 11, 6, 15),
        timezoneOffset: tzIst,
        previousDayShift: nightShift,
      );
      expect(checkOutDate, DateTime.utc(2026, 11, 10));

      final res = engine.calculateDay(
        workDate: checkOutDate,
        shift: nightShift,
        events: [
          AttendanceEventInput(
            eventUuid: 'n1',
            type: AttendanceEventType.checkIn,
            timestampUtc: ist(2026, 11, 10, 22, 0),
          ),
          AttendanceEventInput(
            eventUuid: 'n2',
            type: AttendanceEventType.checkOut,
            timestampUtc: ist(2026, 11, 11, 6, 15),
          ),
        ],
      );
      expect(res.status, AttendanceDayStatus.present);
      expect(res.netWorkMinutes, 495);
    });

    test('flexible shift ignores late/early penalties', () {
      const flexShift = AttendanceShift(
        id: 'sh-flex',
        code: 'FLEX',
        name: 'Flexible',
        type: AttendanceShiftType.flexible,
        fullDayMinutes: 450,
      );

      final res = engine.calculateDay(
        workDate: DateTime.utc(2026, 11, 10),
        shift: flexShift,
        events: [
          AttendanceEventInput(
            eventUuid: 'f1',
            type: AttendanceEventType.checkIn,
            timestampUtc: ist(2026, 11, 10, 11, 30),
          ),
          AttendanceEventInput(
            eventUuid: 'f2',
            type: AttendanceEventType.checkOut,
            timestampUtc: ist(2026, 11, 10, 19, 30),
          ),
        ],
      );
      expect(res.status, AttendanceDayStatus.present);
      expect(res.lateMinutes, 0);
      expect(res.earlyDepartureMinutes, 0);
    });

    test('missing check-out flags missingPunch with zero payable units', () {
      final res = engine.calculateDay(
        workDate: DateTime.utc(2026, 11, 10),
        shift: generalShift,
        events: [
          AttendanceEventInput(
            eventUuid: 'm1',
            type: AttendanceEventType.checkIn,
            timestampUtc: ist(2026, 11, 10, 9, 0),
          ),
        ],
      );
      expect(res.status, AttendanceDayStatus.missingPunch);
      expect(res.missingPunchType, MissingPunchType.missingOut);
      expect(res.payableDayFraction, 0.0);
      expect(res.payableHours, 0.0);
    });

    test('unapproved overtime is flagged pending and excluded from payable hours', () {
      final pending = engine.calculateDay(
        workDate: DateTime.utc(2026, 11, 10),
        shift: generalShift,
        events: [
          AttendanceEventInput(
            eventUuid: 'o1',
            type: AttendanceEventType.checkIn,
            timestampUtc: ist(2026, 11, 10, 9, 0),
          ),
          AttendanceEventInput(
            eventUuid: 'o2',
            type: AttendanceEventType.checkOut,
            timestampUtc: ist(2026, 11, 10, 19, 0), // 10h = 600m => 120m OT
          ),
        ],
      );
      expect(pending.eligibleOvertimeMinutes, 120);
      expect(pending.approvedOvertimeMinutes, 0);
      expect(pending.overtimeApprovalStatus, OvertimeApprovalStatus.pending);
      expect(pending.payableHours, 8.0);

      final approved = engine.calculateDay(
        workDate: DateTime.utc(2026, 11, 10),
        shift: generalShift,
        existingOvertimeStatus: OvertimeApprovalStatus.approved,
        existingApprovedOvertimeMinutes: 90,
        events: [
          AttendanceEventInput(
            eventUuid: 'o1',
            type: AttendanceEventType.checkIn,
            timestampUtc: ist(2026, 11, 10, 9, 0),
          ),
          AttendanceEventInput(
            eventUuid: 'o2',
            type: AttendanceEventType.checkOut,
            timestampUtc: ist(2026, 11, 10, 19, 0),
          ),
        ],
      );
      expect(approved.approvedOvertimeMinutes, 90);
      expect(approved.payableHours, 9.5);
    });

    test('holiday work and paid/unpaid leave rules work deterministically', () {
      final holidayWork = engine.calculateDay(
        workDate: DateTime.utc(2026, 11, 10),
        shift: generalShift,
        isHoliday: true,
        events: [
          AttendanceEventInput(
            eventUuid: 'h1',
            type: AttendanceEventType.checkIn,
            timestampUtc: ist(2026, 11, 10, 9, 0),
          ),
          AttendanceEventInput(
            eventUuid: 'h2',
            type: AttendanceEventType.checkOut,
            timestampUtc: ist(2026, 11, 10, 17, 0),
          ),
        ],
      );
      expect(holidayWork.isHolidayWork, isTrue);
      expect(holidayWork.status, AttendanceDayStatus.present);

      final paidLeave = engine.calculateDay(
        workDate: DateTime.utc(2026, 11, 11),
        shift: generalShift,
        hasApprovedPaidLeave: true,
        events: const [],
      );
      expect(paidLeave.status, AttendanceDayStatus.paidLeave);
      expect(paidLeave.payableDayFraction, 1.0);

      final unpaidLeave = engine.calculateDay(
        workDate: DateTime.utc(2026, 11, 12),
        shift: generalShift,
        hasApprovedUnpaidLeave: true,
        events: const [],
      );
      expect(unpaidLeave.status, AttendanceDayStatus.unpaidLeave);
      expect(unpaidLeave.payableDayFraction, 0.0);
    });

    test('kiosk state detection prevents invalid duplicate transitions', () {
      expect(
        engine.allowedNextEvents(null),
        const [AttendanceEventType.checkIn],
      );
      expect(
        engine.allowedNextEvents(AttendanceEventType.checkIn),
        const [AttendanceEventType.breakStart, AttendanceEventType.checkOut],
      );
      expect(
        engine.allowedNextEvents(AttendanceEventType.breakStart),
        const [AttendanceEventType.breakEnd, AttendanceEventType.checkOut],
      );
      expect(
        engine.inferPrimaryAction(AttendanceEventType.checkIn),
        AttendanceEventType.checkOut,
      );
    });
  });

  group('Payroll Calculation & Security Token Tests', () {
    test('daily, hourly, and monthly payroll calculations match policy', () {
      final days = [
        AttendanceDayCalculation(
          workDate: DateTime.utc(2026, 11, 1),
          firstCheckInUtc: null,
          lastCheckOutUtc: null,
          grossMinutes: 540,
          breakMinutes: 0,
          paidBreakMinutes: 0,
          unpaidBreakMinutes: 0,
          netWorkMinutes: 540,
          lateMinutes: 0,
          earlyDepartureMinutes: 0,
          eligibleOvertimeMinutes: 60,
          approvedOvertimeMinutes: 60,
          overtimeApprovalStatus: OvertimeApprovalStatus.approved,
          status: AttendanceDayStatus.present,
          missingPunchType: MissingPunchType.none,
          isHolidayWork: false,
          isWeeklyOffWork: false,
          payableDayFraction: 1.0,
          payableHours: 9.0,
          policyVersion: 1,
        ),
        AttendanceDayCalculation(
          workDate: DateTime.utc(2026, 11, 2),
          firstCheckInUtc: null,
          lastCheckOutUtc: null,
          grossMinutes: 240,
          breakMinutes: 0,
          paidBreakMinutes: 0,
          unpaidBreakMinutes: 0,
          netWorkMinutes: 240,
          lateMinutes: 0,
          earlyDepartureMinutes: 0,
          eligibleOvertimeMinutes: 0,
          approvedOvertimeMinutes: 0,
          overtimeApprovalStatus: OvertimeApprovalStatus.none,
          status: AttendanceDayStatus.halfDay,
          missingPunchType: MissingPunchType.none,
          isHolidayWork: false,
          isWeeklyOffWork: false,
          payableDayFraction: 0.5,
          payableHours: 4.0,
          policyVersion: 1,
        ),
      ];

      final daily = engine.calculatePayrollTotals(
        wageBasis: 'daily',
        baseRate: 800,
        overtimeRate: 150,
        days: days,
        calendarDaysInPeriod: 30,
      );
      expect(daily.units, 1.5);
      expect(daily.baseAmount, 1200.0);
      expect(daily.overtimeAmount, 150.0);
      expect(daily.totalAmount, 1350.0);

      final hourly = engine.calculatePayrollTotals(
        wageBasis: 'hourly',
        baseRate: 100,
        overtimeRate: 150,
        days: days,
        calendarDaysInPeriod: 30,
      );
      expect(hourly.units, 12.0); // 8h + 4h regular
      expect(hourly.baseAmount, 1200.0);
      expect(hourly.overtimeAmount, 150.0);
    });

    test('signed QR token verifies HMAC signature and detects tampering/expiry', () {
      const secret = 'kiosk-tenant-signing-secret';
      final issued = DateTime.utc(2026, 11, 30, 8, 0);
      final expires = DateTime.utc(2026, 11, 30, 8, 5);
      final sig = SignedAttendanceQrToken.computeSignature(
        secret: secret,
        tenantId: 't1',
        staffId: 's1',
        credentialId: 'c1',
        nonce: 'nonce-123',
        issuedEpochSec: issued.millisecondsSinceEpoch ~/ 1000,
        expiresEpochSec: expires.millisecondsSinceEpoch ~/ 1000,
      );
      final token = SignedAttendanceQrToken(
        tenantId: 't1',
        staffId: 's1',
        credentialId: 'c1',
        nonce: 'nonce-123',
        issuedAtUtc: issued,
        expiresAtUtc: expires,
        signatureHex: sig,
      );
      final parsed = SignedAttendanceQrToken.tryParse(token.encode());
      expect(parsed, isNotNull);
      expect(parsed!.verifySignature(secret), isTrue);
      expect(parsed.isExpiredAt(DateTime.utc(2026, 11, 30, 8, 2)), isFalse);
      expect(parsed.isExpiredAt(DateTime.utc(2026, 11, 30, 8, 6)), isTrue);

      final tampered = SignedAttendanceQrToken.tryParse(
        token.encode().replaceFirst('s1', 's2'),
      );
      expect(tampered!.verifySignature(secret), isFalse);
    });
  });
}
