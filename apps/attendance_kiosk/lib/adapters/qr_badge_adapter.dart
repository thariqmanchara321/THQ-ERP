import 'package:erp_core/erp_core.dart';

import '../services/kiosk_storage_service.dart';

/// QR Badge Adapter supporting:
/// 1. Short-lived HMAC-signed QR credentials (THQATT1|...) with signature + persistent nonce replay protection
/// 2. Server-issued revocable QR badge tokens verified by SHA-256 hash against the
///    kiosk's synced active credentials directory (with expiry & offline checks).
class QrBadgeAdapter implements AttendanceHardwareAdapter {
  QrBadgeAdapter({
    this.storage,
    this.isNonceConsumed,
    this.markNonceConsumed,
  });

  final KioskStorageService? storage;
  final Future<bool> Function(String nonce)? isNonceConsumed;
  final Future<void> Function(String nonce, DateTime expiresAtUtc)? markNonceConsumed;
  final Set<String> _consumedNonces = <String>{};

  @override
  AttendanceRegistrationMethod get method => AttendanceRegistrationMethod.qr;

  @override
  String get adapterKey => 'qr_camera_scanner_v1';

  @override
  Future<void> initialize() async {}

  @override
  Future<AttendanceHardwareCapability> checkAvailability() async {
    return const AttendanceHardwareCapability(
      method: AttendanceRegistrationMethod.qr,
      adapterKey: 'qr_camera_scanner_v1',
      manufacturer: 'Android CameraX / MLKit',
      model: 'MobileScanner',
      sdkVersion: '7.4.0',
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
        reason: 'Empty QR credential.',
      );
    }

    final nowUtc = DateTime.now().toUtc();
    final credentials = (request.localDirectory['credentials'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .where((c) => c['credential_type'] == 'qr_badge')
        .toList();

    // 1. Signed dynamic QR token path (replay-protected + expiry-checked)
    final signed = SignedAttendanceQrToken.tryParse(raw);
    if (signed != null) {
      if (signed.tenantId != request.tenantId) {
        return AttendanceVerificationResult.rejected(
          method: method,
          reason: 'QR credential belongs to a different business.',
        );
      }
      if (signed.isExpiredAt(nowUtc)) {
        return AttendanceVerificationResult.rejected(
          method: method,
          reason: 'QR credential has expired.',
        );
      }
      final alreadyUsed =
          _consumedNonces.contains(signed.nonce) ||
          await (isNonceConsumed?.call(signed.nonce) ??
              storage?.hasConsumedNonce(signed.nonce) ??
              Future.value(false));
      if (alreadyUsed) {
        return AttendanceVerificationResult.rejected(
          method: method,
          reason: 'QR token replay detected.',
        );
      }
      final match = credentials.cast<Map<String, dynamic>?>().firstWhere(
        (c) => c?['id'] == signed.credentialId && c?['staff_id'] == signed.staffId,
        orElse: () => null,
      );
      if (match == null) {
        return AttendanceVerificationResult.rejected(
          method: method,
          reason: 'QR credential is revoked or not active for this branch.',
        );
      }
      final signingSecret = match['signing_secret']?.toString().trim() ?? '';
      if (signingSecret.isEmpty || !signed.verifySignature(signingSecret)) {
        return AttendanceVerificationResult.rejected(
          method: method,
          reason: 'QR token signature verification failed.',
        );
      }
      if (request.isOffline && match['offline_allowed'] != true) {
        return AttendanceVerificationResult.rejected(
          method: method,
          reason: 'This QR credential requires online verification.',
        );
      }
      _consumedNonces.add(signed.nonce);
      if (markNonceConsumed != null) {
        await markNonceConsumed!(signed.nonce, signed.expiresAtUtc);
      } else if (storage != null) {
        await storage!.recordConsumedNonce(signed.nonce, signed.expiresAtUtc);
      }
      return AttendanceVerificationResult(
        matched: true,
        method: method,
        staffId: signed.staffId,
        credentialId: signed.credentialId,
        verificationStatus: request.isOffline ? 'offline_verified' : 'verified',
        confidenceScore: 1.0,
        metadata: {'nonce': signed.nonce, 'signed': true},
      );
    }

    // 2. Hashed revocable badge token path
    final hash = CredentialTokenHasher.sha256Hex(raw);
    final match = credentials.cast<Map<String, dynamic>?>().firstWhere(
      (c) => c?['token_hash'] == hash,
      orElse: () => null,
    );
    if (match == null) {
      return AttendanceVerificationResult.rejected(
        method: method,
        reason: 'Unrecognized, expired, or revoked QR badge.',
      );
    }
    final expRaw = match['expires_at']?.toString();
    if (expRaw != null && expRaw.isNotEmpty) {
      final exp = DateTime.tryParse(expRaw);
      if (exp != null && nowUtc.isAfter(exp.toUtc())) {
        return AttendanceVerificationResult.rejected(
          method: method,
          reason: 'QR badge has expired.',
        );
      }
    }
    if (request.isOffline && match['offline_allowed'] != true) {
      return AttendanceVerificationResult.rejected(
        method: method,
        reason: 'This QR badge is not permitted offline.',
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
      error: 'QR badges are issued centrally from Business Settings / Attendance.',
    );
  }

  @override
  Future<void> dispose() async {
    _consumedNonces.clear();
  }
}
