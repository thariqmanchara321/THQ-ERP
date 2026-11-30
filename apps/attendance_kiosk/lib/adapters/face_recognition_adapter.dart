import 'package:erp_core/erp_core.dart';

/// Manufacturer-independent Face Recognition & Liveness Adapter contract.
/// Supports plugging in any on-device face recognition & anti-spoofing SDK
/// (e.g. TFLite FaceNet + blink/head-pose liveness or vendor SDK) without
/// introducing a mandatory paid cloud biometric service.
abstract class FaceBiometricEngineDriver {
  String get manufacturer;
  String get model;
  String get sdkVersion;
  bool get isSdkLinked;
  Future<({bool livenessPassed, String? templateHash, double confidence, String? error})>
  captureAndMatch(List<Map<String, dynamic>> activeEnrollments);
}

class UnconfiguredFaceDriver implements FaceBiometricEngineDriver {
  @override
  String get manufacturer => 'On-Device Face Adapter';
  @override
  String get model => 'Liveness + Embedding Slot';
  @override
  String get sdkVersion => 'adapter-contract-v1';
  @override
  bool get isSdkLinked => false;

  @override
  Future<({double confidence, String? error, bool livenessPassed, String? templateHash})>
  captureAndMatch(List<Map<String, dynamic>> activeEnrollments) async {
    return (
      livenessPassed: false,
      templateHash: null,
      confidence: 0.0,
      error:
          'On-device Face Recognition & Liveness model is not bundled on this terminal. Use QR or NFC Card, or attach a vendor FaceBiometricEngineDriver.',
    );
  }
}

class FaceRecognitionAdapter implements AttendanceHardwareAdapter {
  final FaceBiometricEngineDriver driver;

  FaceRecognitionAdapter({FaceBiometricEngineDriver? driver})
    : driver = driver ?? UnconfiguredFaceDriver();

  @override
  AttendanceRegistrationMethod get method => AttendanceRegistrationMethod.face;

  @override
  String get adapterKey => 'face_liveness_adapter_v1';

  @override
  Future<void> initialize() async {}

  @override
  Future<AttendanceHardwareCapability> checkAvailability() async {
    return AttendanceHardwareCapability(
      method: method,
      adapterKey: adapterKey,
      manufacturer: driver.manufacturer,
      model: driver.model,
      sdkVersion: driver.sdkVersion,
      supportsLiveness: true,
      supportsOffline: false,
      available: driver.isSdkLinked,
      unavailableReason: driver.isSdkLinked
          ? null
          : 'No local face embedding model linked; fallback to QR/Card.',
    );
  }

  @override
  Future<AttendanceHardwareCapability> getCapabilities() => checkAvailability();

  @override
  Future<AttendanceVerificationResult> verifyEmployee(
    AttendanceVerificationRequest request,
  ) async {
    if (!driver.isSdkLinked) {
      return AttendanceVerificationResult.rejected(
        method: method,
        reason:
            'Face recognition SDK is not provisioned on this device. Please scan QR or tap NFC card.',
      );
    }

    final enrollments =
        (request.localDirectory['biometric_enrollments'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .where((b) => b['modality'] == 'face')
            .toList();

    final res = await driver.captureAndMatch(enrollments);
    if (!res.livenessPassed) {
      return AttendanceVerificationResult.rejected(
        method: method,
        livenessFailed: true,
        reason: res.error ?? 'Liveness check failed.',
      );
    }
    if (res.templateHash == null || res.confidence < 0.85) {
      return AttendanceVerificationResult.rejected(
        method: method,
        reason: res.error ?? 'Face did not match an enrolled employee.',
      );
    }

    final match = enrollments.cast<Map<String, dynamic>?>().firstWhere(
      (b) => b?['template_ref_hash'] == res.templateHash,
      orElse: () => null,
    );
    if (match == null) {
      return AttendanceVerificationResult.rejected(
        method: method,
        reason: 'No active face enrollment found for this branch.',
      );
    }

    return AttendanceVerificationResult(
      matched: true,
      method: method,
      staffId: match['staff_id']?.toString(),
      livenessPassed: true,
      confidenceScore: res.confidence,
      verificationStatus: 'verified',
      metadata: {'adapter': adapterKey, 'liveness': true},
    );
  }

  @override
  Future<AttendanceEnrollmentResult> enrollEmployee({
    required String staffId,
    required bool consentGiven,
  }) async {
    if (!consentGiven) {
      return const AttendanceEnrollmentResult(
        success: false,
        error: 'Explicit employee consent is required before biometric enrollment.',
      );
    }
    if (!driver.isSdkLinked) {
      return const AttendanceEnrollmentResult(
        success: false,
        error: 'On-device face embedding SDK is not linked on this hardware.',
      );
    }
    return const AttendanceEnrollmentResult(
      success: false,
      error: 'Use live camera enrollment with linked FaceBiometricEngineDriver.',
    );
  }

  @override
  Future<void> dispose() async {}
}
