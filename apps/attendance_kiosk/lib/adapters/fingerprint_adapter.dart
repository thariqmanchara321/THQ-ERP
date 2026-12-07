import 'package:erp_core/erp_core.dart';

/// Dedicated Employee Identification Fingerprint Hardware Driver contract.
/// Note: Android's generic BiometricPrompt authenticates the *device owner*
/// and CANNOT identify arbitrary employees (1:N matching). Dedicated USB/OTG
/// or integrated serial biometric scanners (e.g. Mantra, SecuGen, Suprema,
/// DigitalPersona) plug in here.
abstract class DedicatedFingerprintSdkDriver {
  String get manufacturer;
  String get model;
  String get sdkVersion;
  bool get isConnected;
  Future<({String? matchedTemplateRefHash, double quality, String? error})>
  identifyEmployee(List<Map<String, dynamic>> activeEnrollments);
}

class UnattachedFingerprintDriver implements DedicatedFingerprintSdkDriver {
  @override
  String get manufacturer => 'Dedicated USB/Serial Fingerprint Slot';
  @override
  String get model => '1:N Employee Scanner';
  @override
  String get sdkVersion => 'adapter-contract-v1';
  @override
  bool get isConnected => false;

  @override
  Future<({String? error, String? matchedTemplateRefHash, double quality})>
  identifyEmployee(List<Map<String, dynamic>> activeEnrollments) async {
    return (
      matchedTemplateRefHash: null,
      quality: 0.0,
      error:
          'No dedicated employee fingerprint scanner detected. Device-lock fingerprint cannot identify multiple employees.',
    );
  }
}

class FingerprintAdapter implements AttendanceHardwareAdapter {
  final DedicatedFingerprintSdkDriver driver;

  FingerprintAdapter({DedicatedFingerprintSdkDriver? driver})
    : driver = driver ?? UnattachedFingerprintDriver();

  @override
  AttendanceRegistrationMethod get method =>
      AttendanceRegistrationMethod.fingerprint;

  @override
  String get adapterKey => 'fingerprint_dedicated_sdk_v1';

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
      supportsLiveness: false,
      supportsOffline: false,
      available: driver.isConnected,
      unavailableReason: driver.isConnected
          ? null
          : 'Connect a compatible external 1:N fingerprint scanner.',
    );
  }

  @override
  Future<AttendanceHardwareCapability> getCapabilities() => checkAvailability();

  @override
  Future<AttendanceVerificationResult> verifyEmployee(
    AttendanceVerificationRequest request,
  ) async {
    if (!driver.isConnected) {
      return AttendanceVerificationResult.rejected(
        method: method,
        reason:
            'Dedicated fingerprint scanner not connected. Use QR badge or NFC card.',
      );
    }

    final enrollments =
        (request.localDirectory['biometric_enrollments'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .where((b) => b['modality'] == 'fingerprint')
            .toList();

    final res = await driver.identifyEmployee(enrollments);
    if (res.matchedTemplateRefHash == null) {
      return AttendanceVerificationResult.rejected(
        method: method,
        reason: res.error ?? 'Fingerprint did not match any enrolled employee.',
      );
    }

    final match = enrollments.cast<Map<String, dynamic>?>().firstWhere(
      (b) => b?['template_ref_hash'] == res.matchedTemplateRefHash,
      orElse: () => null,
    );
    if (match == null) {
      return AttendanceVerificationResult.rejected(
        method: method,
        reason: 'Fingerprint matched template not active in this branch.',
      );
    }

    return AttendanceVerificationResult(
      matched: true,
      method: method,
      staffId: match['staff_id']?.toString(),
      confidenceScore: res.quality,
      verificationStatus: 'verified',
      metadata: {'adapter': adapterKey, 'quality': res.quality},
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
        error: 'Explicit employee consent is required before enrollment.',
      );
    }
    if (!driver.isConnected) {
      return const AttendanceEnrollmentResult(
        success: false,
        error: 'Connect a compatible 1:N fingerprint scanner to enroll.',
      );
    }
    return const AttendanceEnrollmentResult(
      success: false,
      error: 'Use connected vendor SDK enrollment flow.',
    );
  }

  @override
  Future<void> dispose() async {}
}
