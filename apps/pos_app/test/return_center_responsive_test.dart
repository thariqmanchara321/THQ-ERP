import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pos_app/models/client_session.dart';
import 'package:pos_app/screens/return_center_screen.dart';
import 'package:pos_app/screens/tracking_workspace_screen.dart';

const _viewports = <Size>[
  Size(360, 800),
  Size(390, 844),
  Size(430, 932),
  Size(768, 1024),
  Size(834, 1194),
  Size(1024, 600),
  Size(1024, 768),
  Size(1366, 768),
  Size(1440, 900),
  Size(1920, 1080),
];

const _posSession = ClientSession(
  business: ClientBusiness(
    id: 'a659b6de-885d-44ed-9fa7-93eefa7d47d2',
    membershipId: 'mem-1',
    name: 'Butterfly Portal',
    slug: 'butterfly',
    businessType: 'retail',
    status: 'active',
  ),
  username: 'Cashier',
  modules: [],
  roles: {'owner'},
  permissions: {'sales.return', 'purchases.return'},
  currencyCode: 'INR',
  timezone: 'Asia/Kolkata',
  locale: 'en_IN',
  settings: {},
);

void main() {
  testWidgets(
    'POS ReturnCenterScreen & TrackingWorkspaceScreen render without overflow across all viewports',
    (tester) async {
      for (final size in _viewports) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final errors = <FlutterErrorDetails>[];
        final prev = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          await tester.pumpWidget(
            const MaterialApp(
              home: Scaffold(body: ReturnCenterScreen(session: _posSession)),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: 'ReturnCenter on $size',
          );
          expect(errors, isEmpty, reason: 'ReturnCenter FlutterError on $size');

          await tester.pumpWidget(
            const MaterialApp(
              home: Scaffold(
                body: TrackingWorkspaceScreen(session: _posSession),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: 'Tracking on $size');
          expect(errors, isEmpty, reason: 'Tracking FlutterError on $size');
        } finally {
          FlutterError.onError = prev;
        }
      }
    },
  );
}
