import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'attendance_models.dart';

class AttendanceHardwareCapability {
  final AttendanceRegistrationMethod method;
  final String adapterKey;
  final String manufacturer;
  final String model;
  final String sdkVersion;
  final bool supportsLiveness;
  final bool supportsOffline;
  final bool available;
  final String? unavailableReason;

  const AttendanceHardwareCapability({
    required this.method,
    required this.adapterKey,
    this.manufacturer = 'generic',
    this.model = 'standard',
    this.sdkVersion = '1.0.0',
    this.supportsLiveness = false,
    this.supportsOffline = false,
    this.available = false,
    this.unavailableReason,
  });

  Map<String, dynamic> toJson() => {
    'method': method.wire,
    'adapter_key': adapterKey,
    'manufacturer': manufacturer,
    'model': model,
    'sdk_version': sdkVersion,
    'supports_liveness': supportsLiveness,
    'supports_offline': supportsOffline,
    'enabled': available,
    'metadata': {
      if (unavailableReason != null) 'unavailable_reason': unavailableReason,
    },
  };
}

class AttendanceVerificationRequest {
  final String tenantId;
  final String locationId;
  final String deviceId;
  final bool isOffline;
  final String? presentedToken;
  final Map<String, dynamic> localDirectory;

  const AttendanceVerificationRequest({
    required this.tenantId,
    required this.locationId,
    required this.deviceId,
    required this.isOffline,
    this.presentedToken,
    this.localDirectory = const {},
  });
}

class AttendanceVerificationResult {
  final bool matched;
  final String? staffId;
  final String? credentialId;
  final AttendanceRegistrationMethod method;
  final bool livenessPassed;
  final double? confidenceScore;
  final String verificationStatus; // verified | offline_verified | liveness_failed | rejected
  final String? failureReason;
  final Map<String, dynamic> metadata;

  const AttendanceVerificationResult({
    required this.matched,
    required this.method,
    this.staffId,
    this.credentialId,
    this.livenessPassed = false,
    this.confidenceScore,
    this.verificationStatus = 'rejected',
    this.failureReason,
    this.metadata = const {},
  });

  factory AttendanceVerificationResult.rejected({
    required AttendanceRegistrationMethod method,
    required String reason,
    bool livenessFailed = false,
  }) => AttendanceVerificationResult(
    matched: false,
    method: method,
    livenessPassed: !livenessFailed,
    verificationStatus: livenessFailed ? 'liveness_failed' : 'rejected',
    failureReason: reason,
  );
}

class AttendanceEnrollmentResult {
  final bool success;
  final String? templateReference;
  final double? qualityScore;
  final bool livenessVerified;
  final String? error;

  const AttendanceEnrollmentResult({
    required this.success,
    this.templateReference,
    this.qualityScore,
    this.livenessVerified = false,
    this.error,
  });
}

/// Manufacturer-independent hardware adapter contract for Attendance Kiosks.
/// Every biometric / card / QR module implements this interface so hardware
/// vendors can be plugged in or swapped without coupling to the core engine.
abstract class AttendanceHardwareAdapter {
  AttendanceRegistrationMethod get method;
  String get adapterKey;

  Future<void> initialize();
  Future<AttendanceHardwareCapability> checkAvailability();
  Future<AttendanceHardwareCapability> getCapabilities();
  Future<AttendanceVerificationResult> verifyEmployee(
    AttendanceVerificationRequest request,
  );
  Future<AttendanceEnrollmentResult> enrollEmployee({
    required String staffId,
    required bool consentGiven,
  });
  Future<void> dispose();
}

/// Signed QR credential helper supporting expiry, replay protection (nonce),
/// and offline SHA-256 verification against the device's synced credential list.
class SignedAttendanceQrToken {
  final String version;
  final String tenantId;
  final String staffId;
  final String credentialId;
  final String nonce;
  final DateTime issuedAtUtc;
  final DateTime expiresAtUtc;
  final String signatureHex;

  const SignedAttendanceQrToken({
    this.version = 'THQATT1',
    required this.tenantId,
    required this.staffId,
    required this.credentialId,
    required this.nonce,
    required this.issuedAtUtc,
    required this.expiresAtUtc,
    required this.signatureHex,
  });

  static String computeSignature({
    required String secret,
    required String tenantId,
    required String staffId,
    required String credentialId,
    required String nonce,
    required int issuedEpochSec,
    required int expiresEpochSec,
  }) {
    final payload =
        'THQATT1|$tenantId|$staffId|$credentialId|$nonce|$issuedEpochSec|$expiresEpochSec';
    final hmac = Hmac(sha256, utf8.encode(secret));
    return hmac.convert(utf8.encode(payload)).toString();
  }

  String encode() =>
      '$version|$tenantId|$staffId|$credentialId|$nonce|${issuedAtUtc.millisecondsSinceEpoch ~/ 1000}|${expiresAtUtc.millisecondsSinceEpoch ~/ 1000}|$signatureHex';

  static SignedAttendanceQrToken? tryParse(String raw) {
    final parts = raw.trim().split('|');
    if (parts.length != 8 || parts[0] != 'THQATT1') return null;
    final issuedSec = int.tryParse(parts[5]);
    final expiresSec = int.tryParse(parts[6]);
    if (issuedSec == null || expiresSec == null) return null;
    return SignedAttendanceQrToken(
      version: parts[0],
      tenantId: parts[1],
      staffId: parts[2],
      credentialId: parts[3],
      nonce: parts[4],
      issuedAtUtc: DateTime.fromMillisecondsSinceEpoch(
        issuedSec * 1000,
        isUtc: true,
      ),
      expiresAtUtc: DateTime.fromMillisecondsSinceEpoch(
        expiresSec * 1000,
        isUtc: true,
      ),
      signatureHex: parts[7],
    );
  }

  bool isExpiredAt(DateTime nowUtc) => nowUtc.isAfter(expiresAtUtc);

  bool verifySignature(String secret) {
    final expected = computeSignature(
      secret: secret,
      tenantId: tenantId,
      staffId: staffId,
      credentialId: credentialId,
      nonce: nonce,
      issuedEpochSec: issuedAtUtc.millisecondsSinceEpoch ~/ 1000,
      expiresEpochSec: expiresAtUtc.millisecondsSinceEpoch ~/ 1000,
    );
    return expected == signatureHex;
  }
}

/// Evaluates hashed NFC/RFID or static badge tokens without relying on raw
/// unauthenticated card UIDs.
class CredentialTokenHasher {
  static String sha256Hex(String rawToken) =>
      sha256.convert(utf8.encode(rawToken.trim())).toString();
}
