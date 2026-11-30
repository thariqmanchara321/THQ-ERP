enum AttendanceEventType {
  checkIn('CHECK_IN'),
  checkOut('CHECK_OUT'),
  breakStart('BREAK_START'),
  breakEnd('BREAK_END');

  final String wire;
  const AttendanceEventType(this.wire);

  static AttendanceEventType fromWire(String raw) {
    final normalized = raw.trim().toUpperCase();
    return AttendanceEventType.values.firstWhere(
      (e) => e.wire == normalized,
      orElse: () => AttendanceEventType.checkIn,
    );
  }
}

enum AttendanceRegistrationMethod {
  face('face'),
  fingerprint('fingerprint'),
  nfc('nfc'),
  qr('qr'),
  manualCorrection('manual_correction');

  final String wire;
  const AttendanceRegistrationMethod(this.wire);

  static AttendanceRegistrationMethod fromWire(String raw) {
    final normalized = raw.trim().toLowerCase();
    return AttendanceRegistrationMethod.values.firstWhere(
      (e) => e.wire == normalized,
      orElse: () => AttendanceRegistrationMethod.qr,
    );
  }
}

enum AttendanceShiftType {
  general('general'),
  morning('morning'),
  evening('evening'),
  night('night'),
  flexible('flexible'),
  split('split'),
  rotational('rotational');

  final String wire;
  const AttendanceShiftType(this.wire);
}

enum AttendanceDayStatus {
  present('present'),
  halfDay('half_day'),
  absent('absent'),
  paidLeave('paid_leave'),
  unpaidLeave('unpaid_leave'),
  holiday('holiday'),
  weeklyOff('weekly_off'),
  missingPunch('missing_punch');

  final String wire;
  const AttendanceDayStatus(this.wire);
}

enum MissingPunchType {
  none('none'),
  missingIn('missing_in'),
  missingOut('missing_out'),
  unpaired('unpaired');

  final String wire;
  const MissingPunchType(this.wire);
}

enum OvertimeApprovalStatus {
  none('none'),
  pending('pending'),
  approved('approved'),
  rejected('rejected');

  final String wire;
  const OvertimeApprovalStatus(this.wire);
}

enum BreakDeductionMode {
  actualUnpaid('actual_unpaid'),
  fixedDeduct('fixed_deduct'),
  paidAll('paid_all');

  final String wire;
  const BreakDeductionMode(this.wire);
}

class AttendanceBreakRule {
  final String name;
  final bool isPaid;
  final int maxDurationMinutes;
  final int fixedDeductMinutes;
  final bool autoDeduct;

  const AttendanceBreakRule({
    required this.name,
    this.isPaid = false,
    this.maxDurationMinutes = 60,
    this.fixedDeductMinutes = 0,
    this.autoDeduct = false,
  });
}

class AttendanceShift {
  final String id;
  final String code;
  final String name;
  final AttendanceShiftType type;
  final int? startMinuteOfDay;
  final int? endMinuteOfDay;
  final bool crossesMidnight;
  final int? splitStartMinuteOfDay;
  final int? splitEndMinuteOfDay;
  final int minWorkingMinutes;
  final int halfDayMinutes;
  final int fullDayMinutes;
  final int graceLateMinutes;
  final int graceEarlyMinutes;
  final int overtimeAfterMinutes;
  final Set<int> weeklyWorkDays; // ISO 1=Mon..7=Sun
  final List<AttendanceBreakRule> breakRules;

  const AttendanceShift({
    required this.id,
    required this.code,
    required this.name,
    this.type = AttendanceShiftType.general,
    this.startMinuteOfDay,
    this.endMinuteOfDay,
    this.crossesMidnight = false,
    this.splitStartMinuteOfDay,
    this.splitEndMinuteOfDay,
    this.minWorkingMinutes = 480,
    this.halfDayMinutes = 240,
    this.fullDayMinutes = 450,
    this.graceLateMinutes = 10,
    this.graceEarlyMinutes = 10,
    this.overtimeAfterMinutes = 480,
    this.weeklyWorkDays = const {1, 2, 3, 4, 5, 6},
    this.breakRules = const [],
  });
}

class AttendancePolicyConfig {
  final int version;
  final int graceLateMinutes;
  final int graceEarlyMinutes;
  final int halfDayThresholdMinutes;
  final int fullDayThresholdMinutes;
  final int overtimeThresholdMinutes;
  final int minOvertimeBlockMinutes;
  final bool overtimeRequiresApproval;
  final BreakDeductionMode breakDeductionMode;
  final Set<int> weeklyOffDays; // ISO 1=Mon..7=Sun
  final bool kioskOnlyPunching;

  const AttendancePolicyConfig({
    this.version = 1,
    this.graceLateMinutes = 10,
    this.graceEarlyMinutes = 10,
    this.halfDayThresholdMinutes = 240,
    this.fullDayThresholdMinutes = 450,
    this.overtimeThresholdMinutes = 480,
    this.minOvertimeBlockMinutes = 15,
    this.overtimeRequiresApproval = true,
    this.breakDeductionMode = BreakDeductionMode.actualUnpaid,
    this.weeklyOffDays = const {7},
    this.kioskOnlyPunching = true,
  });
}

class AttendanceEventInput {
  final String eventUuid;
  final AttendanceEventType type;
  final DateTime timestampUtc;
  final int sequenceNo;
  final bool isVoided;

  const AttendanceEventInput({
    required this.eventUuid,
    required this.type,
    required this.timestampUtc,
    this.sequenceNo = 0,
    this.isVoided = false,
  });
}

class AttendanceDayCalculation {
  final DateTime workDate;
  final DateTime? firstCheckInUtc;
  final DateTime? lastCheckOutUtc;
  final int grossMinutes;
  final int breakMinutes;
  final int paidBreakMinutes;
  final int unpaidBreakMinutes;
  final int netWorkMinutes;
  final int lateMinutes;
  final int earlyDepartureMinutes;
  final int eligibleOvertimeMinutes;
  final int approvedOvertimeMinutes;
  final OvertimeApprovalStatus overtimeApprovalStatus;
  final AttendanceDayStatus status;
  final MissingPunchType missingPunchType;
  final bool isHolidayWork;
  final bool isWeeklyOffWork;
  final double payableDayFraction;
  final double payableHours;
  final int policyVersion;

  const AttendanceDayCalculation({
    required this.workDate,
    required this.firstCheckInUtc,
    required this.lastCheckOutUtc,
    required this.grossMinutes,
    required this.breakMinutes,
    required this.paidBreakMinutes,
    required this.unpaidBreakMinutes,
    required this.netWorkMinutes,
    required this.lateMinutes,
    required this.earlyDepartureMinutes,
    required this.eligibleOvertimeMinutes,
    required this.approvedOvertimeMinutes,
    required this.overtimeApprovalStatus,
    required this.status,
    required this.missingPunchType,
    required this.isHolidayWork,
    required this.isWeeklyOffWork,
    required this.payableDayFraction,
    required this.payableHours,
    required this.policyVersion,
  });
}
