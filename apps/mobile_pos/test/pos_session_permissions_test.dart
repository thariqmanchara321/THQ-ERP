import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_pos/models/pos_session.dart';
import 'package:erp_core/erp_core.dart';

void main() {
  test('PosSession evaluates roles, exact permissions, and wildcard grants', () {
    const release = ThqMobileReleaseStatus.unknown();

    const cashier = PosSession(
      tenantId: 't1',
      businessName: 'Butterfly Portal',
      deviceId: 'd1',
      deviceCode: 'POS1',
      deviceName: 'Mobile POS 1',
      locationId: 'l1',
      locationCode: 'BFLY01',
      locationName: 'Branch 1',
      currencyCode: 'INR',
      username: 'cashier1',
      restaurantEnabled: false,
      release: release,
      allowedModules: {'pos', 'sales'},
      roles: {'cashier'},
      permissions: {'sales.create', 'inventory.*'},
    );

    expect(cashier.hasRole('cashier'), isTrue);
    expect(cashier.hasRole('owner'), isFalse);
    expect(cashier.hasPermission('sales.create'), isTrue);
    expect(cashier.hasPermission('inventory.view'), isTrue);
    expect(cashier.hasPermission('accounting.manage'), isFalse);

    const owner = PosSession(
      tenantId: 't1',
      businessName: 'Butterfly Portal',
      deviceId: 'd1',
      deviceCode: 'POS1',
      deviceName: 'Mobile POS 1',
      locationId: 'l1',
      locationCode: 'BFLY01',
      locationName: 'Branch 1',
      currencyCode: 'INR',
      username: 'owner1',
      restaurantEnabled: false,
      release: release,
      roles: {'owner'},
    );

    expect(owner.hasPermission('accounting.manage'), isTrue);
  });
}
