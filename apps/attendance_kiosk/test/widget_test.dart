import 'dart:convert';

import 'package:attendance_kiosk/adapters/face_recognition_adapter.dart';
import 'package:attendance_kiosk/adapters/fingerprint_adapter.dart';
import 'package:attendance_kiosk/adapters/nfc_card_adapter.dart';
import 'package:attendance_kiosk/adapters/qr_badge_adapter.dart';
import 'package:attendance_kiosk/screens/kiosk_home_screen.dart';
import 'package:attendance_kiosk/services/kiosk_lock_service.dart';
import 'package:attendance_kiosk/services/kiosk_nfc_service.dart';
import 'package:attendance_kiosk/services/kiosk_storage_service.dart';
import 'package:attendance_kiosk/services/kiosk_sync_service.dart';
import 'package:erp_core/erp_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _InMemoryKioskStorage extends KioskStorageService {
  KioskBinding? _binding;
  Map<String, dynamic> _dir = {};
  final List<Map<String, dynamic>> _queue = [];
  int _seq = 0;
  String? _customPin;

  @override
  Future<bool> hasCustomAdminPin() async => _customPin != null;

  @override
  Future<bool> verifyAdminPin(String pin) async =>
      pin.trim() == (_customPin ?? '2580');

  @override
  Future<void> setAdminPin(String newPin) async {
    final clean = newPin.trim();
    if (clean.length < 4 || clean == '2580') {
      throw ArgumentError('Admin PIN must be at least 4 characters and not 2580.');
    }
    _customPin = clean;
  }

  @override
  Future<String> getInstallationId() async => 'inst-test-1';

  @override
  Future<KioskBinding?> readBinding() async => _binding;

  @override
  Future<void> saveBinding(KioskBinding binding) async => _binding = binding;

  @override
  Future<void> clearBinding({bool preserveQueue = true}) async {
    _binding = null;
    _dir = {};
    if (!preserveQueue) {
      _queue.clear();
    }
  }

  @override
  Future<void> saveDirectory(Map<String, dynamic> directory) async =>
      _dir = Map<String, dynamic>.from(directory);

  @override
  Future<Map<String, dynamic>> readDirectory() async => _dir;

  @override
  Future<int> nextSequenceNo() async => ++_seq;

  @override
  Future<List<Map<String, dynamic>>> readQueue() async => List.from(_queue);

  @override
  Future<void> enqueueEvent(Map<String, dynamic> event) async {
    if (_queue.any((e) => e['event_uuid'] == event['event_uuid'])) return;
    _queue.add(event);
  }

  @override
  Future<void> removeSyncedEvents(Set<String> settledUuids) async {
    _queue.removeWhere((e) => settledUuids.contains(e['event_uuid']));
  }
}

class _FakeFaceDriver implements FaceBiometricEngineDriver {
  final bool liveness;
  final String? hash;
  _FakeFaceDriver({this.liveness = true, this.hash});

  @override
  bool get isSdkLinked => true;
  @override
  String get manufacturer => 'TestFaceSDK';
  @override
  String get model => 'TestFace';
  @override
  String get sdkVersion => '1.0';

  @override
  Future<({double confidence, String? error, bool livenessPassed, String? templateHash})>
  captureAndMatch(List<Map<String, dynamic>> activeEnrollments) async => (
    livenessPassed: liveness,
    templateHash: hash,
    confidence: 0.95,
    error: liveness ? null : 'Spoof photo rejected',
  );
}

void main() {
  group('Hardware Adapters & Security Verification', () {
    test('QR badge adapter verifies active tokens, rejects replay, and rejects expired', () async {
      final persistedNonces = <String, DateTime>{};
      final adapter = QrBadgeAdapter(
        isNonceConsumed: (nonce) async =>
            persistedNonces[nonce]?.isAfter(DateTime.now().toUtc()) ?? false,
        markNonceConsumed: (nonce, exp) async => persistedNonces[nonce] = exp,
      );
      const rawToken = 'THQATT-VALID-123';
      final directory = {
        'credentials': [
          {
            'id': 'cred-1',
            'staff_id': 'emp-1',
            'credential_type': 'qr_badge',
            'credential_identifier': 'QR-001',
            'token_hash': CredentialTokenHasher.sha256Hex(rawToken),
            'signing_secret': 'k',
            'offline_allowed': true,
          },
        ],
      };

      final ok = await adapter.verifyEmployee(
        AttendanceVerificationRequest(
          tenantId: 't1',
          locationId: 'l1',
          deviceId: 'd1',
          isOffline: true,
          presentedToken: rawToken,
          localDirectory: directory,
        ),
      );
      expect(ok.matched, isTrue);
      expect(ok.staffId, 'emp-1');
      expect(ok.verificationStatus, 'offline_verified');

      // Signed QR token replay protection
      final issued = DateTime.now().toUtc().subtract(const Duration(seconds: 10));
      final expires = DateTime.now().toUtc().add(const Duration(minutes: 5));
      final sig = SignedAttendanceQrToken.computeSignature(
        secret: 'k',
        tenantId: 't1',
        staffId: 'emp-1',
        credentialId: 'cred-1',
        nonce: 'n-once',
        issuedEpochSec: issued.millisecondsSinceEpoch ~/ 1000,
        expiresEpochSec: expires.millisecondsSinceEpoch ~/ 1000,
      );
      final signedRaw = SignedAttendanceQrToken(
        tenantId: 't1',
        staffId: 'emp-1',
        credentialId: 'cred-1',
        nonce: 'n-once',
        issuedAtUtc: issued,
        expiresAtUtc: expires,
        signatureHex: sig,
      ).encode();

      final firstUse = await adapter.verifyEmployee(
        AttendanceVerificationRequest(
          tenantId: 't1',
          locationId: 'l1',
          deviceId: 'd1',
          isOffline: true,
          presentedToken: signedRaw,
          localDirectory: directory,
        ),
      );
      expect(firstUse.matched, isTrue);

      final replay = await adapter.verifyEmployee(
        AttendanceVerificationRequest(
          tenantId: 't1',
          locationId: 'l1',
          deviceId: 'd1',
          isOffline: true,
          presentedToken: signedRaw,
          localDirectory: directory,
        ),
      );
      expect(replay.matched, isFalse);
      expect(replay.failureReason, contains('replay'));

      // Simulated restart: fresh adapter instance still sees persisted consumed nonce
      final restartedAdapter = QrBadgeAdapter(
        isNonceConsumed: (nonce) async =>
            persistedNonces[nonce]?.isAfter(DateTime.now().toUtc()) ?? false,
        markNonceConsumed: (nonce, exp) async => persistedNonces[nonce] = exp,
      );
      final replayAfterRestart = await restartedAdapter.verifyEmployee(
        AttendanceVerificationRequest(
          tenantId: 't1',
          locationId: 'l1',
          deviceId: 'd1',
          isOffline: true,
          presentedToken: signedRaw,
          localDirectory: directory,
        ),
      );
      expect(replayAfterRestart.matched, isFalse);
      expect(replayAfterRestart.failureReason, contains('replay'));

      // Tampered HMAC signature must be rejected
      final tampered = SignedAttendanceQrToken(
        tenantId: 't1',
        staffId: 'emp-1',
        credentialId: 'cred-1',
        nonce: 'n-fresh',
        issuedAtUtc: issued,
        expiresAtUtc: expires,
        signatureHex: '0' * 64,
      ).encode();
      final badSig = await restartedAdapter.verifyEmployee(
        AttendanceVerificationRequest(
          tenantId: 't1',
          locationId: 'l1',
          deviceId: 'd1',
          isOffline: true,
          presentedToken: tampered,
          localDirectory: directory,
        ),
      );
      expect(badSig.matched, isFalse);
      expect(badSig.failureReason, contains('signature'));
    });

    test('NFC adapter rejects expired or offline-disallowed cards', () async {
      final adapter = NfcCardAdapter();
      const cardToken = 'CARD-SECRET-99';
      final directory = {
        'credentials': [
          {
            'id': 'c-nfc',
            'staff_id': 'emp-1',
            'credential_type': 'nfc_card',
            'token_hash': CredentialTokenHasher.sha256Hex(cardToken),
            'offline_allowed': false,
          },
        ],
      };

      final offlineDenied = await adapter.verifyEmployee(
        AttendanceVerificationRequest(
          tenantId: 't1',
          locationId: 'l1',
          deviceId: 'd1',
          isOffline: true,
          presentedToken: cardToken,
          localDirectory: directory,
        ),
      );
      expect(offlineDenied.matched, isFalse);

      final onlineAllowed = await adapter.verifyEmployee(
        AttendanceVerificationRequest(
          tenantId: 't1',
          locationId: 'l1',
          deviceId: 'd1',
          isOffline: false,
          presentedToken: cardToken,
          localDirectory: directory,
        ),
      );
      expect(onlineAllowed.matched, isTrue);
    });

    test('Face adapter rejects spoof when liveness fails and matches enrolled hash', () async {
      final spoofAdapter = FaceRecognitionAdapter(
        driver: _FakeFaceDriver(liveness: false),
      );
      final spoofRes = await spoofAdapter.verifyEmployee(
        const AttendanceVerificationRequest(
          tenantId: 't1',
          locationId: 'l1',
          deviceId: 'd1',
          isOffline: false,
        ),
      );
      expect(spoofRes.matched, isFalse);
      expect(spoofRes.verificationStatus, 'liveness_failed');

      final liveAdapter = FaceRecognitionAdapter(
        driver: _FakeFaceDriver(liveness: true, hash: 'tmpl-hash-1'),
      );
      final okRes = await liveAdapter.verifyEmployee(
        const AttendanceVerificationRequest(
          tenantId: 't1',
          locationId: 'l1',
          deviceId: 'd1',
          isOffline: false,
          localDirectory: {
            'biometric_enrollments': [
              {
                'staff_id': 'emp-1',
                'modality': 'face',
                'template_ref_hash': 'tmpl-hash-1',
              },
            ],
          },
        ),
      );
      expect(okRes.matched, isTrue);
      expect(okRes.staffId, 'emp-1');
    });

    test('Unattached fingerprint adapter clearly reports dedicated 1:N hardware requirement', () async {
      final adapter = FingerprintAdapter();
      final cap = await adapter.checkAvailability();
      expect(cap.available, isFalse);
      final res = await adapter.verifyEmployee(
        const AttendanceVerificationRequest(
          tenantId: 't1',
          locationId: 'l1',
          deviceId: 'd1',
          isOffline: false,
        ),
      );
      expect(res.matched, isFalse);
    });
  });

  group('Offline Queue & Sync Reliability', () {
    test('offline queue flushes idempotently and handles revoked device 403', () async {
      final storage = _InMemoryKioskStorage();
      const binding = KioskBinding(
        tenantId: 't1',
        tenantName: 'Test Biz',
        businessCode: 'TBIZ',
        deviceId: 'dev-1',
        deviceCode: 'KIOSK-1',
        deviceName: 'Main Gate',
        deviceSecret: 'sec-1',
        locationId: 'loc-1',
        locationName: 'Main Branch',
        locationCode: 'MAIN',
      );
      await storage.saveBinding(binding);
      await storage.enqueueEvent({
        'event_uuid': 'ev-1',
        'staff_id': 'emp-1',
        'event_type': 'CHECK_IN',
        'registration_method': 'qr',
        'event_timestamp': DateTime.now().toUtc().toIso8601String(),
        'device_sequence_no': 1,
      });

      final mockClient = MockClient((req) async {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        if (body['action'] == 'sync_events') {
          return http.Response(
            jsonEncode({
              'success': true,
              'inserted': 1,
              'duplicate': 0,
              'rejected': 0,
              'results': [
                {'event_uuid': 'ev-1', 'status': 'inserted'},
              ],
            }),
            200,
          );
        }
        return http.Response(jsonEncode({'employees': [], 'credentials': []}), 200);
      });

      final sync = KioskSyncService(storage: storage, client: mockClient);
      final res = await sync.flushQueue(binding);
      expect(res.inserted, 1);
      expect(await storage.readQueue(), isEmpty);

      // Server 500 must retain offline queued events without silent discard
      await storage.enqueueEvent({
        'event_uuid': 'ev-2',
        'staff_id': 'emp-1',
        'event_type': 'CHECK_OUT',
        'registration_method': 'qr',
        'event_timestamp': DateTime.now().toUtc().toIso8601String(),
        'device_sequence_no': 2,
      });
      final failingClient = MockClient(
        (_) async => http.Response(jsonEncode({'error': 'Transient outage'}), 500),
      );
      final failingSync = KioskSyncService(storage: storage, client: failingClient);
      await expectLater(failingSync.flushQueue(binding), throwsException);
      expect((await storage.readQueue()).length, 1);

      // Clear binding preserves offline queue by default so punches are not lost
      await storage.clearBinding();
      expect((await storage.readQueue()).length, 1);

      // Revoked device returns 403 -> throws KioskRevokedException
      final revokedClient = MockClient((_) async => http.Response(
        jsonEncode({'error': 'Kiosk revoked.'}),
        403,
      ));
      final revokedSync = KioskSyncService(storage: storage, client: revokedClient);
      await expectLater(
        revokedSync.refreshDirectory(binding),
        throwsA(isA<KioskRevokedException>()),
      );
    });

    test('KioskLockStatus distinguishes managed lock-task from standard pinning and NFC service safely degrades off-device', () async {
      final locked = KioskLockStatus.fromMap({
        'lockTaskActive': true,
        'deviceOwner': true,
        'lockTaskPermitted': true,
        'mode': 'locked',
        'autoStartEnabled': true,
      });
      expect(locked.lockTaskActive, isTrue);
      expect(locked.deviceOwner, isTrue);
      expect(locked.lockTaskPermitted, isTrue);
      expect(locked.mode, 'locked');
      expect(locked.autoStartEnabled, isTrue);

      final pinned = KioskLockStatus.fromMap({
        'lockTaskActive': true,
        'deviceOwner': false,
        'lockTaskPermitted': false,
        'mode': 'pinned',
        'autoStartEnabled': false,
      });
      expect(pinned.deviceOwner, isFalse);
      expect(pinned.lockTaskPermitted, isFalse);
      expect(pinned.mode, 'pinned');

      final nfc = KioskNfcService();
      final st = await nfc.checkStatus();
      expect(st.supported, isFalse);

      // Default Admin PIN rejection & custom PIN persistence
      final pinStorage = _InMemoryKioskStorage();
      expect(await pinStorage.hasCustomAdminPin(), isFalse);
      expect(await pinStorage.verifyAdminPin('2580'), isTrue);
      await expectLater(pinStorage.setAdminPin('2580'), throwsArgumentError);
      await expectLater(pinStorage.setAdminPin('12'), throwsArgumentError);
      await pinStorage.setAdminPin('7391');
      expect(await pinStorage.hasCustomAdminPin(), isTrue);
      expect(await pinStorage.verifyAdminPin('2580'), isFalse);
      expect(await pinStorage.verifyAdminPin('7391'), isTrue);
    });
  });

  testWidgets('KioskHomeScreen renders 4 large-touch methods and business/branch status', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final storage = _InMemoryKioskStorage();
    final mockClient = MockClient((_) async => http.Response(
      jsonEncode({'employees': [], 'credentials': [], 'biometric_enrollments': []}),
      200,
    ));
    final sync = KioskSyncService(storage: storage, client: mockClient);
    const binding = KioskBinding(
      tenantId: 't1',
      tenantName: 'THQ Traders',
      businessCode: 'THQ1',
      deviceId: 'dev-1',
      deviceCode: 'KIOSK-01',
      deviceName: 'Gate 1',
      deviceSecret: 'sec',
      locationId: 'loc-1',
      locationName: 'Main Yard',
      locationCode: 'MAIN',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: KioskHomeScreen(
          binding: binding,
          storage: storage,
          syncService: sync,
          adapters: [
            FaceRecognitionAdapter(),
            FingerprintAdapter(),
            NfcCardAdapter(),
            QrBadgeAdapter(),
          ],
          onRevokedOrUnbound: () {},
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.textContaining('THQ Traders'), findsOneWidget);
    expect(find.text('Face'), findsOneWidget);
    expect(find.text('Fingerprint'), findsOneWidget);
    expect(find.text('Tap Card'), findsOneWidget);
    expect(find.text('Scan QR'), findsOneWidget);
  });
}
