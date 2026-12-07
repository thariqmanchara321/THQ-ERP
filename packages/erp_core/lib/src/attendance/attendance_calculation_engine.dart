import 'attendance_models.dart';

/// Deterministic attendance calculation engine shared by kiosk state detection,
/// client previews, offline verification, and payroll closing tests.
class AttendanceCalculationEngine {
  const AttendanceCalculationEngine();

  /// Returns valid next event types given the employee's latest non-voided event.
  List<AttendanceEventType> allowedNextEvents(AttendanceEventType? lastEvent) {
    return switch (lastEvent) {
      null || AttendanceEventType.checkOut => const [AttendanceEventType.checkIn],
      AttendanceEventType.checkIn || AttendanceEventType.breakEnd => const [
        AttendanceEventType.breakStart,
        AttendanceEventType.checkOut,
      ],
      AttendanceEventType.breakStart => const [
        AttendanceEventType.breakEnd,
        AttendanceEventType.checkOut,
      ],
    };
  }

  /// Infers the primary one-tap kiosk action from current attendance state.
  AttendanceEventType inferPrimaryAction(AttendanceEventType? lastEvent) {
    return switch (lastEvent) {
      null || AttendanceEventType.checkOut => AttendanceEventType.checkIn,
      AttendanceEventType.checkIn ||
      AttendanceEventType.breakEnd => AttendanceEventType.checkOut,
      AttendanceEventType.breakStart => AttendanceEventType.breakEnd,
    };
  }

  /// Resolves the assigned shift work date (YYYY-MM-DD in local time) so
  /// overnight shifts crossing midnight map back to the shift start date.
  DateTime resolveWorkDate({
    required DateTime eventTimestampUtc,
    required Duration timezoneOffset,
    AttendanceShift? previousDayShift,
  }) {
    final local = eventTimestampUtc.toUtc().add(timezoneOffset);
    final localDate = DateTime.utc(local.year, local.month, local.day);
    if (previousDayShift != null &&
        previousDayShift.crossesMidnight &&
        previousDayShift.endMinuteOfDay != null) {
      final minuteOfDay = local.hour * 60 + local.minute;
      if (minuteOfDay <= previousDayShift.endMinuteOfDay! + 240) {
        return localDate.subtract(const Duration(days: 1));
      }
    }
    return localDate;
  }

  /// Deterministically computes all attendance metrics for a single shift date.
  AttendanceDayCalculation calculateDay({
    required DateTime workDate,
    required List<AttendanceEventInput> events,
    AttendancePolicyConfig policy = const AttendancePolicyConfig(),
    AttendanceShift? shift,
    Duration timezoneOffset = const Duration(hours: 5, minutes: 30),
    bool isHoliday = false,
    bool hasApprovedPaidLeave = false,
    bool hasApprovedUnpaidLeave = false,
    bool isHalfDayLeave = false,
    OvertimeApprovalStatus existingOvertimeStatus = OvertimeApprovalStatus.none,
    int? existingApprovedOvertimeMinutes,
  }) {
    final activeEvents =
        events.where((e) => !e.isVoided).toList()
          ..sort((a, b) {
            final cmp = a.timestampUtc.compareTo(b.timestampUtc);
            return cmp != 0 ? cmp : a.sequenceNo.compareTo(b.sequenceNo);
          });

    DateTime? firstIn;
    DateTime? lastOut;
    DateTime? openIn;
    DateTime? openBreak;
    var workSeconds = 0;
    var breakSeconds = 0;
    var missing = MissingPunchType.none;

    for (final ev in activeEvents) {
      switch (ev.type) {
        case AttendanceEventType.checkIn:
          firstIn ??= ev.timestampUtc;
          if (openIn == null) {
            openIn = ev.timestampUtc;
          } else {
            missing = MissingPunchType.unpaired;
          }
        case AttendanceEventType.checkOut:
          lastOut = ev.timestampUtc;
          if (openIn != null) {
            if (openBreak != null) {
              final bSec = ev.timestampUtc.difference(openBreak).inSeconds;
              if (bSec > 0) breakSeconds += bSec;
              openBreak = null;
            }
            final wSec = ev.timestampUtc.difference(openIn).inSeconds;
            if (wSec > 0) workSeconds += wSec;
            openIn = null;
          } else {
            missing = firstIn == null
                ? MissingPunchType.missingIn
                : MissingPunchType.unpaired;
          }
        case AttendanceEventType.breakStart:
          if (openIn != null && openBreak == null) {
            openBreak = ev.timestampUtc;
          }
        case AttendanceEventType.breakEnd:
          if (openBreak != null) {
            final bSec = ev.timestampUtc.difference(openBreak).inSeconds;
            if (bSec > 0) breakSeconds += bSec;
            openBreak = null;
          }
      }
    }

    if (openIn != null && missing == MissingPunchType.none) {
      missing = MissingPunchType.missingOut;
    }

    final grossMinutes = (workSeconds / 60.0).round();
    final breakMinutes = (breakSeconds / 60.0).round();

    var paidBreakMinutes = 0;
    var unpaidBreakMinutes = 0;
    switch (policy.breakDeductionMode) {
      case BreakDeductionMode.paidAll:
        paidBreakMinutes = breakMinutes;
        unpaidBreakMinutes = 0;
      case BreakDeductionMode.fixedDeduct:
        if (shift != null && shift.breakRules.isNotEmpty) {
          for (final rule in shift.breakRules) {
            if (rule.isPaid) {
              paidBreakMinutes += rule.fixedDeductMinutes;
            } else {
              unpaidBreakMinutes += rule.fixedDeductMinutes;
            }
          }
          if (grossMinutes < unpaidBreakMinutes) {
            unpaidBreakMinutes = 0;
          }
        } else {
          unpaidBreakMinutes = breakMinutes;
        }
      case BreakDeductionMode.actualUnpaid:
        unpaidBreakMinutes = breakMinutes;
    }

    final netWorkMinutes = (grossMinutes - unpaidBreakMinutes).clamp(0, 1440);

    final graceLate = shift?.graceLateMinutes ?? policy.graceLateMinutes;
    final graceEarly = shift?.graceEarlyMinutes ?? policy.graceEarlyMinutes;
    final halfDayMin = shift?.halfDayMinutes ?? policy.halfDayThresholdMinutes;
    final fullDayMin = shift?.fullDayMinutes ?? policy.fullDayThresholdMinutes;
    final otThreshold =
        shift?.overtimeAfterMinutes ?? policy.overtimeThresholdMinutes;

    final isoDow = workDate.weekday; // 1=Mon .. 7=Sun
    final isWeeklyOff = shift != null
        ? !shift.weeklyWorkDays.contains(isoDow)
        : policy.weeklyOffDays.contains(isoDow);

    var lateMinutes = 0;
    var earlyMinutes = 0;
    if (shift != null &&
        shift.type != AttendanceShiftType.flexible &&
        shift.startMinuteOfDay != null &&
        shift.endMinuteOfDay != null) {
      final localDayStartUtc = DateTime.utc(
        workDate.year,
        workDate.month,
        workDate.day,
      ).subtract(timezoneOffset);
      final shiftStartUtc = localDayStartUtc.add(
        Duration(minutes: shift.startMinuteOfDay!),
      );
      final shiftEndUtc = shift.crossesMidnight
          ? localDayStartUtc.add(
              Duration(days: 1, minutes: shift.endMinuteOfDay!),
            )
          : localDayStartUtc.add(Duration(minutes: shift.endMinuteOfDay!));

      if (firstIn != null &&
          firstIn.isAfter(shiftStartUtc.add(Duration(minutes: graceLate)))) {
        lateMinutes = firstIn.difference(shiftStartUtc).inMinutes;
      }
      if (lastOut != null &&
          missing == MissingPunchType.none &&
          lastOut.isBefore(
            shiftEndUtc.subtract(Duration(minutes: graceEarly)),
          )) {
        earlyMinutes = shiftEndUtc.difference(lastOut).inMinutes;
      }
    }

    var eligibleOt = 0;
    if (missing == MissingPunchType.none && netWorkMinutes > otThreshold) {
      final rawOt = netWorkMinutes - otThreshold;
      if (rawOt >= policy.minOvertimeBlockMinutes) {
        eligibleOt = rawOt;
      }
    }

    var approvedOt = 0;
    var otStatus = OvertimeApprovalStatus.none;
    if (eligibleOt > 0) {
      if (!policy.overtimeRequiresApproval) {
        approvedOt = eligibleOt;
        otStatus = OvertimeApprovalStatus.approved;
      } else if (existingOvertimeStatus == OvertimeApprovalStatus.approved) {
        otStatus = OvertimeApprovalStatus.approved;
        approvedOt = (existingApprovedOvertimeMinutes ?? eligibleOt).clamp(
          0,
          eligibleOt,
        );
      } else if (existingOvertimeStatus == OvertimeApprovalStatus.rejected) {
        otStatus = OvertimeApprovalStatus.rejected;
        approvedOt = 0;
      } else {
        otStatus = OvertimeApprovalStatus.pending;
        approvedOt = 0;
      }
    }

    late final AttendanceDayStatus status;
    late final double payableDays;
    late final double payableHours;

    if (activeEvents.isNotEmpty) {
      if (missing != MissingPunchType.none) {
        status = AttendanceDayStatus.missingPunch;
        payableDays = 0.0;
        payableHours = 0.0;
      } else if (netWorkMinutes >= fullDayMin) {
        status = AttendanceDayStatus.present;
        payableDays = 1.0;
        final regularPayableMin = netWorkMinutes > otThreshold
            ? otThreshold
            : netWorkMinutes;
        payableHours = double.parse(
          ((regularPayableMin + approvedOt) / 60.0).toStringAsFixed(2),
        );
      } else if (netWorkMinutes >= halfDayMin) {
        status = AttendanceDayStatus.halfDay;
        payableDays = 0.5;
        payableHours = double.parse(
          ((netWorkMinutes + approvedOt) / 60.0).toStringAsFixed(2),
        );
      } else {
        status = AttendanceDayStatus.absent;
        payableDays = 0.0;
        payableHours = double.parse((netWorkMinutes / 60.0).toStringAsFixed(2));
      }
    } else if (hasApprovedPaidLeave) {
      status = AttendanceDayStatus.paidLeave;
      payableDays = isHalfDayLeave ? 0.5 : 1.0;
      payableHours = 0.0;
    } else if (hasApprovedUnpaidLeave) {
      status = AttendanceDayStatus.unpaidLeave;
      payableDays = 0.0;
      payableHours = 0.0;
    } else if (isHoliday) {
      status = AttendanceDayStatus.holiday;
      payableDays = 1.0;
      payableHours = 0.0;
    } else if (isWeeklyOff) {
      status = AttendanceDayStatus.weeklyOff;
      payableDays = 1.0;
      payableHours = 0.0;
    } else {
      status = AttendanceDayStatus.absent;
      payableDays = 0.0;
      payableHours = 0.0;
    }

    return AttendanceDayCalculation(
      workDate: workDate,
      firstCheckInUtc: firstIn,
      lastCheckOutUtc: lastOut,
      grossMinutes: grossMinutes,
      breakMinutes: breakMinutes,
      paidBreakMinutes: paidBreakMinutes,
      unpaidBreakMinutes: unpaidBreakMinutes,
      netWorkMinutes: netWorkMinutes,
      lateMinutes: lateMinutes,
      earlyDepartureMinutes: earlyMinutes,
      eligibleOvertimeMinutes: eligibleOt,
      approvedOvertimeMinutes: approvedOt,
      overtimeApprovalStatus: otStatus,
      status: status,
      missingPunchType: missing,
      isHolidayWork: isHoliday && activeEvents.isNotEmpty,
      isWeeklyOffWork: isWeeklyOff && activeEvents.isNotEmpty,
      payableDayFraction: payableDays,
      payableHours: payableHours,
      policyVersion: policy.version,
    );
  }

  /// Calculates payable base & overtime earnings for a period and wage basis.
  ({double units, double baseAmount, double overtimeAmount, double totalAmount})
  calculatePayrollTotals({
    required String wageBasis,
    required double baseRate,
    required double overtimeRate,
    required List<AttendanceDayCalculation> days,
    required int calendarDaysInPeriod,
  }) {
    final totalPayableDays = days.fold<double>(
      0.0,
      (sum, d) => sum + d.payableDayFraction,
    );
    final totalRegularHours = days.fold<double>(
      0.0,
      (sum, d) =>
          sum +
          ((d.netWorkMinutes - d.eligibleOvertimeMinutes).clamp(0, 1440) /
              60.0),
    );
    final totalApprovedOtHours = days.fold<double>(
      0.0,
      (sum, d) => sum + (d.approvedOvertimeMinutes / 60.0),
    );

    final otAmount = double.parse(
      (totalApprovedOtHours * overtimeRate).toStringAsFixed(2),
    );

    switch (wageBasis) {
      case 'monthly':
        final proRataUnits = double.parse(
          (totalPayableDays / (calendarDaysInPeriod > 0 ? calendarDaysInPeriod : 30))
              .clamp(0.0, 1.0)
              .toStringAsFixed(4),
        );
        final baseAmt = double.parse(
          (proRataUnits * baseRate).toStringAsFixed(2),
        );
        return (
          units: proRataUnits,
          baseAmount: baseAmt,
          overtimeAmount: otAmount,
          totalAmount: double.parse((baseAmt + otAmount).toStringAsFixed(2)),
        );
      case 'daily':
        final baseAmt = double.parse(
          (totalPayableDays * baseRate).toStringAsFixed(2),
        );
        return (
          units: totalPayableDays,
          baseAmount: baseAmt,
          overtimeAmount: otAmount,
          totalAmount: double.parse((baseAmt + otAmount).toStringAsFixed(2)),
        );
      case 'hourly':
        final regUnits = double.parse(totalRegularHours.toStringAsFixed(2));
        final baseAmt = double.parse((regUnits * baseRate).toStringAsFixed(2));
        return (
          units: regUnits,
          baseAmount: baseAmt,
          overtimeAmount: otAmount,
          totalAmount: double.parse((baseAmt + otAmount).toStringAsFixed(2)),
        );
      default:
        return (
          units: 0.0,
          baseAmount: 0.0,
          overtimeAmount: 0.0,
          totalAmount: 0.0,
        );
    }
  }
}
