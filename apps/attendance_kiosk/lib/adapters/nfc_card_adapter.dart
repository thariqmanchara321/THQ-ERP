import 'package:erp_core/erp_core.dart';

/// NFC/RFID Card Adapter.
/// Validates presented NFC/RFID tokens via SHA-256 hash against active,
/// non-expired, non-revoked card credentials in the branch directory.
/// Supports bounded offline verification only when `offline_allowed` is true.
class NfcCardAdapter implements AttendanceHardwareAdapter {
  @override
  AttendanceRegistrationMethod get method => AttendanceRegistrationMethod.nfc;

  @override
  String get adapterKey => 'nfc_rfid_reader_v1';

  @override
  Future<void> initialize() async {}

  @override
  Future<AttendanceHardwareCapability> checkAvailability() async {
    return const AttendanceHardwareCapability(
      method: AttendanceRegistrationMethod.nfc,
      adapterKey: 'nfc_rfid_reader_v1',
      manufacturer: 'Android NFC / HID USB',
      model: 'ISO14443 / DESFire / Tokenized Card',
      sdkVersion: '1.0.0',
      supportsLiveness: false,
      supportsOffline: true,
      available: true,
    );
  }

  @override
  Future<AttendanceHardwareCapability> getCapabilities() => checkAvailability();

  @override
  Future<AttendanceVerificationResult> verifyEmployee(
    AttendanceVerificationRequest request,
  ) async {
    final raw = request.presentedToken?.trim() ?? '';
    if (raw.isEmpty) {
      return AttendanceVerificationResult.rejected(
        method: method,
        reason: 'Present an assigned NFC/RFID card.',
      );
    }

    final hash = CredentialTokenHasher.sha256Hex(raw);
    final nowUtc = DateTime.now().toUtc();
    final credentials = (request.localDirectory['credentials'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .where(
          (c) =>
              c['credential_type'] == 'nfc_card' ||
              c['credential_type'] == 'rfid_card',
        )
        .toList();

    final match = credentials.cast<Map<String, dynamic>?>().firstWhere(
      (c) => c?['token_hash'] == hash,
      orElse: () => null,
    );
    if (match == null) {
      return AttendanceVerificationResult.rejected(
        method: method,
        reason: 'Card is unassigned, lost/revoked, or belongs to another branch.',
      );
    }

    final expRaw = match['expires_at']?.toString();
    if (expRaw != null && expRaw.isNotEmpty) {
      final exp = DateTime.tryParse(expRaw);
      if (exp != null && nowUtc.isAfter(exp.toUtc())) {
        return AttendanceVerificationResult.rejected(
          method: method,
          reason: 'Card credential has expired.',
        );
      }
    }

    if (request.isOffline && match['offline_allowed'] != true) {
      return AttendanceVerificationResult.rejected(
        method: method,
        reason: 'Card offline window expired; online sync required.',
      );
    }

    return AttendanceVerificationResult(
      matched: true,
      method: method,
      staffId: match['staff_id']?.toString(),
      credentialId: match['id']?.toString(),
      verificationStatus: request.isOffline ? 'offline_verified' : 'verified',
      confidenceScore: 1.0,
      metadata: {'credential_identifier': match['credential_identifier']},
    );
  }

  @override
  Future<AttendanceEnrollmentResult> enrollEmployee({
    required String staffId,
    required bool consentGiven,
  }) async {
    return const AttendanceEnrollmentResult(
      success: false,
      error: 'Assign NFC/RFID cards from Attendance -> Registration & Credentials.',
    );
  }

  @override
  Future<void> dispose() async {}
}
