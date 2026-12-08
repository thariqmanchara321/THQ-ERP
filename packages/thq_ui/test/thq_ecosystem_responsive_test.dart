import 'package:erp_core/erp_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:thq_ui/thq_ui.dart';

const _viewports = <Size>[
  Size(360, 800),
  Size(390, 844),
  Size(430, 932),
  Size(768, 1024),
  Size(834, 1194),
  Size(1024, 600), // short desktop height
  Size(1024, 768),
  Size(1366, 768),
  Size(1440, 900),
  Size(1920, 1080),
];

void main() {
  testWidgets(
    'Shared thq_ui components render with zero overflow across all 9 viewports + short desktop',
    (tester) async {
      final candidate = ExternalProductCandidate(
        providerId: 'gs1_registry',
        sourceName: 'Verified by GS1 Enterprise Registry',
        barcode: '8901030383748999',
        format: SmartBarcodeFormat.ean13,
        productName: 'Premium Single-Origin Roasted Arabica Coffee Beans 500g',
        brand: 'THQ Estate Reserve',
        manufacturer: 'THQ Botanicals Ltd',
        category: 'Beverages & Specialty Groceries',
        description: 'Whole bean dark roast',
        specifications: const {'Origin': 'India', 'Weight': '500g'},
        matchConfidence: 0.98,
        isGs1Verified: true,
        fetchedAt: DateTime(2026, 12, 1),
      );
      final comparison = CatalogueComparison.build(
        existingProduct: const {
          'id': 'prod-1',
          'name': 'Arabica Coffee 500g',
          'barcode': '8901030383748999',
          'brand': 'THQ',
          'category': null,
          'cost_price': 250.0,
          'selling_price': 380.0,
          'quantity': 40,
        },
        candidate: candidate,
      );

      final searchCtrl = TextEditingController();
      addTearDown(searchCtrl.dispose);

      for (final size in _viewports) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final captured = <FlutterErrorDetails>[];
        final prevOnError = FlutterError.onError;
        FlutterError.onError = (details) {
          captured.add(details);
        };
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: ThqTheme.light(),
              home: MediaQuery(
                data: MediaQueryData(
                  size: size,
                  padding: const EdgeInsets.only(top: 24),
                  textScaler: const TextScaler.linear(1.2),
                ),
                child: Scaffold(
                  appBar: ThqTopBar(
                    title: 'Enterprise Operations & Financial Intelligence',
                    subtitle: 'Butterfly Portal • Main Store Warehouse',
                    scope: const Chip(label: Text('BIZ-A659B6DE885D')),
                    actions: [
                      ThqPrimaryButton(
                        label: 'Create Invoice',
                        icon: Icons.add,
                        onPressed: () {},
                      ),
                      IconButton(
                        icon: const Icon(Icons.refresh),
                        onPressed: () {},
                      ),
                    ],
                  ),
                  body: ListView(
                    padding: const EdgeInsets.all(10),
                    children: [
                      ThqFilterBar(
                        searchController: searchCtrl,
                        filters: [
                          SizedBox(
                            width: 150,
                            child: ThqDropdownField<String>(
                              label: 'Return Type',
                              value: 'purchase',
                              items: const [
                                DropdownMenuItem(
                                  value: 'all',
                                  child: Text(
                                    'All Transactions & Registers',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                DropdownMenuItem(
                                  value: 'purchase',
                                  child: Text(
                                    'Purchase Returns & Credit Notes',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                              onChanged: (_) {},
                            ),
                          ),
                          ThqFilterChip(
                            label: 'High Value Only',
                            selected: true,
                            onSelected: (_) {},
                          ),
                        ],
                        actions: [
                          ThqSecondaryButton(
                            label: 'Export CSV',
                            icon: Icons.download,
                            onPressed: () {},
                          ),
                          ThqPrimaryButton(
                            label: 'Sync Ledger Now',
                            icon: Icons.sync,
                            onPressed: () {},
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      ThqDateRangeSelector(
                        selectedRange: DateTimeRange(
                          start: DateTime(2026, 11, 1),
                          end: DateTime(2026, 12, 1),
                        ),
                        activePreset: ThqDatePreset.days30,
                        onRangeChanged: (_) {},
                      ),
                      const SizedBox(height: 8),
                      ThqCatalogueComparisonView(
                        comparison: comparison,
                        onApplyEnrichment: (_) {},
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: 'Uncaught exception at $size',
          );
          expect(
            captured,
            isEmpty,
            reason:
                'Render/FlutterError at $size: ${captured.map((e) => e.exceptionAsString()).join('\n')}',
          );
        } finally {
          FlutterError.onError = prevOnError;
        }
      }
    },
  );

  testWidgets(
    'ThqCompactDateRangeDialog fits cleanly on 360x800 and short 1024x600 viewports',
    (tester) async {
      for (final size in const [Size(360, 800), Size(1024, 600)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            theme: ThqTheme.light(),
            home: Scaffold(
              body: ThqCompactDateRangeDialog(
                title: 'Select Audit & Financial Reporting Period',
                initialRange: DateTimeRange(
                  start: DateTime(2026, 11, 1),
                  end: DateTime(2026, 12, 1),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.takeException(),
          isNull,
          reason: 'Dialog overflow at $size',
        );
        expect(find.text('Apply'), findsOneWidget);
      }
    },
  );
}
