import 'dart:async';

import 'package:flutter/material.dart';
import 'package:thq_ui/thq_ui.dart';
import 'package:erp_core/erp_core.dart';

import '../models/client_session.dart';
import '../models/customer.dart';
import '../models/inventory_product.dart';
import '../models/sale.dart';
import '../models/sale_invoice_context.dart';
import '../services/customer_service.dart';
import '../services/commercial_pricing_service.dart';
import '../services/inventory_service.dart';
import '../services/location_scope_service.dart';
import '../services/pricing_service.dart';
import '../services/sales_service.dart';
import '../services/tracking_service.dart';
import '../widgets/batch_allocation_dialog.dart';
import '../services/transaction_print_service.dart';
import 'sale_detail_screen.dart';
import 'invoice_preview_screen.dart';
import '../models/sale_detail.dart';
import '../widgets/searchable_select.dart';
import '../widgets/multi_payment_editor.dart';

class SalesScreen extends StatefulWidget {
  final ClientSession session;
  final bool startInCreate;
  final bool historyOnly;
  final String? titleOverride;

  const SalesScreen({
    super.key,
    required this.session,
    this.startInCreate = false,
    this.historyOnly = false,
    this.titleOverride,
  });

  @override
  State<SalesScreen> createState() => _SalesScreenState();
}

class _SalesScreenState extends State<SalesScreen> {
  final SalesService _service = SalesService();

  late Future<List<Sale>> _salesFuture;

  bool _creating = false;
  int _saleGeneration = 0;

  bool get _canManage => widget.session.hasPermission('sales.manage');
  bool get _showStandaloneNew => widget.session.showStandaloneNewSale;

  @override
  void initState() {
    super.initState();
    LocationScopeService.selectedLocationId.addListener(_locationChanged);
    _load();
    _creating =
        widget.startInCreate &&
        _canManage &&
        _showStandaloneNew &&
        LocationScopeService.selectedLocationId.value != null;
  }

  void _locationChanged() {
    if (!mounted) return;
    setState(() {
      _load();
      if (widget.startInCreate && _canManage && _showStandaloneNew) {
        _creating = LocationScopeService.selectedLocationId.value != null;
      }
    });
  }

  @override
  void dispose() {
    LocationScopeService.selectedLocationId.removeListener(_locationChanged);
    super.dispose();
  }

  void _load() {
    _salesFuture = _service.getSales(tenantId: widget.session.business.id);
  }

  Future<void> _refresh() async {
    setState(_load);

    await _salesFuture;
  }

  Future<void> _openSale(Sale sale) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            SaleDetailScreen(session: widget.session, saleId: sale.id),
      ),
    );

    if (!mounted) return;
    setState(_load);
  }

  Future<void> _newSale() async {
    if (LocationScopeService.selectedLocationId.value == null) {
      ThqNotify.showSnackBar(
        context,
        const SnackBar(
          content: Text(
            'Select a specific store before creating a transaction. All Stores is view-only.',
          ),
        ),
      );
      return;
    }
    setState(() => _creating = true);
  }

  void _finishNewSale(bool created) {
    if (!mounted) return;
    setState(() {
      if (created) {
        _load();
        _saleGeneration++;
        _creating =
            widget.startInCreate &&
            _canManage &&
            LocationScopeService.selectedLocationId.value != null;
      } else {
        _creating = false;
      }
    });
    if (created) {
      ThqNotify.success(context, 'Sale completed');
    }
  }

  String _money(double value) {
    if (widget.session.currencyCode == 'INR') {
      return '₹${value.toStringAsFixed(2)}';
    }

    return '${widget.session.currencyCode} '
        '${value.toStringAsFixed(2)}';
  }

  String _date(DateTime value) {
    return '${value.day.toString().padLeft(2, '0')}-'
        '${value.month.toString().padLeft(2, '0')}-'
        '${value.year}';
  }

  @override
  Widget build(BuildContext context) {
    if (widget.startInCreate && !_canManage) {
      return const Center(
        child: Text('You do not have permission to create sales.'),
      );
    }
    if (widget.startInCreate &&
        LocationScopeService.selectedLocationId.value == null) {
      return const Center(
        child: Text(
          'Select a specific store above to start a new sale. All Stores is view-only.',
        ),
      );
    }
    if (widget.startInCreate && !_creating) {
      return Center(
        child: FilledButton.icon(
          onPressed: _newSale,
          icon: const Icon(Icons.add),
          label: const Text('Start New Sale'),
        ),
      );
    }
    if (_creating) {
      return NewSaleScreen(
        key: ValueKey(_saleGeneration),
        session: widget.session,
        locationId: LocationScopeService.currentForCreate(widget.session),
        embedded: true,
        onFinished: _finishNewSale,
      );
    }

    final scheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      child: Column(
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Row(
              children: [
                Container(
                  width: 4,
                  height: 26,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.titleOverride ??
                            (widget.historyOnly ? 'Sales Details' : 'Sales'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        'Invoices, customer balances and payment status',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Refresh sales',
                  visualDensity: VisualDensity.compact,
                  onPressed: _refresh,
                  icon: const Icon(Icons.refresh_rounded, size: 19),
                ),
                if (_canManage &&
                    !widget.historyOnly &&
                    _showStandaloneNew) ...[
                  const SizedBox(width: 4),
                  FilledButton.icon(
                    onPressed: _newSale,
                    icon: const Icon(Icons.add, size: 17),
                    label: const Text('New Sale'),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: FutureBuilder<List<Sale>>(
              future: _salesFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) {
                  return Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.error_outline, size: 42),
                        const SizedBox(height: 10),
                        Text(
                          snapshot.error.toString(),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 10),
                        OutlinedButton.icon(
                          onPressed: _refresh,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Retry'),
                        ),
                      ],
                    ),
                  );
                }

                final sales = snapshot.data ?? const <Sale>[];
                if (sales.isEmpty) {
                  return Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.point_of_sale_outlined, size: 52),
                        const SizedBox(height: 8),
                        const Text(
                          'No sales yet',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (_canManage &&
                            !widget.historyOnly &&
                            _showStandaloneNew) ...[
                          const SizedBox(height: 10),
                          FilledButton.icon(
                            onPressed: _newSale,
                            icon: const Icon(Icons.add),
                            label: const Text('Create Sale'),
                          ),
                        ],
                      ],
                    ),
                  );
                }

                return LayoutBuilder(
                  builder: (context, constraints) {
                    final compact = constraints.maxWidth < 900;
                    final veryCompact = constraints.maxWidth < 720;
                    return Container(
                      decoration: BoxDecoration(
                        color: scheme.surface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: scheme.outlineVariant),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        children: [
                          Container(
                            height: 42,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            color: scheme.surfaceContainerHighest,
                            child: _salesRegisterHeader(
                              compact: compact,
                              veryCompact: veryCompact,
                            ),
                          ),
                          Divider(height: 1, color: scheme.outlineVariant),
                          Expanded(
                            child: RefreshIndicator(
                              onRefresh: _refresh,
                              child: ListView.builder(
                                physics: const AlwaysScrollableScrollPhysics(),
                                padding: EdgeInsets.zero,
                                itemCount: sales.length,
                                itemBuilder: (context, index) =>
                                    _salesRegisterRow(
                                      sales[index],
                                      compact: compact,
                                      veryCompact: veryCompact,
                                    ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _salesRegisterHeader({
    required bool compact,
    required bool veryCompact,
  }) {
    Widget cell(String value, int flex, {TextAlign align = TextAlign.left}) =>
        Expanded(
          flex: flex,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 3),
            child: Text(
              value,
              textAlign: align,
              maxLines: 1,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
        );

    return Row(
      children: [
        cell('Invoice', 2),
        if (!veryCompact) cell('Date', 2),
        cell('Customer', 4),
        cell('Total', 2, align: TextAlign.right),
        cell('Balance', 2, align: TextAlign.right),
        if (!compact) cell('Gross Profit', 2, align: TextAlign.right),
        const SizedBox(width: 12),
        const SizedBox(
          width: 104,
          child: Text(
            'Status',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(width: 28),
      ],
    );
  }

  Widget _salesRegisterRow(
    Sale sale, {
    required bool compact,
    required bool veryCompact,
  }) {
    final scheme = Theme.of(context).colorScheme;
    Widget cell(
      Widget child,
      int flex, {
      Alignment alignment = Alignment.centerLeft,
    }) => Expanded(
      flex: flex,
      child: Align(
        alignment: alignment,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3),
          child: child,
        ),
      ),
    );

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _openSale(sale),
        child: Container(
          constraints: const BoxConstraints(minHeight: 54),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: scheme.outlineVariant)),
          ),
          child: Row(
            children: [
              cell(
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      Sale.cleanTrackingNumber(
                        sale.number,
                        fallbackPrefix: 'SAL',
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (veryCompact)
                      Text(
                        _date(sale.saleDate),
                        style: TextStyle(
                          fontSize: 11,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
                2,
              ),
              if (!veryCompact)
                cell(
                  Text(
                    _date(sale.saleDate),
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  2,
                ),
              cell(
                Text(
                  sale.customerName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                4,
              ),
              cell(
                Text(
                  _money(sale.grandTotal),
                  maxLines: 1,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                2,
                alignment: Alignment.centerRight,
              ),
              cell(
                Text(
                  _money(sale.balanceDue),
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: sale.balanceDue > 0.005
                        ? scheme.error
                        : scheme.onSurface,
                  ),
                ),
                2,
                alignment: Alignment.centerRight,
              ),
              if (!compact)
                cell(
                  Text(
                    _money(sale.grossProfit),
                    maxLines: 1,
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  2,
                  alignment: Alignment.centerRight,
                ),
              const SizedBox(width: 12),
              SizedBox(
                width: 104,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: _SalePaymentBadge(status: sale.paymentStatus),
                ),
              ),
              const SizedBox(
                width: 28,
                child: Icon(Icons.chevron_right, size: 18),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class NewSaleScreen extends StatefulWidget {
  final ClientSession session;
  final String locationId;
  final bool embedded;
  final ValueChanged<bool>? onFinished;
  final ValueChanged<String>? onCreated;
  final String? initialCustomerId;
  final String? initialVariantId;
  final double? initialQuantity;
  final String? initialUnitCode;
  final double? initialUnitPrice;
  final String? initialNotes;
  final String? materialLoadId;
  final DateTime? loadUpdatedAt;

  const NewSaleScreen({
    super.key,
    required this.session,
    required this.locationId,
    this.embedded = false,
    this.onFinished,
    this.onCreated,
    this.initialCustomerId,
    this.initialVariantId,
    this.initialQuantity,
    this.initialUnitCode,
    this.initialUnitPrice,
    this.initialNotes,
    this.materialLoadId,
    this.loadUpdatedAt,
  });

  @override
  State<NewSaleScreen> createState() => _NewSaleScreenState();
}

class _NewSaleScreenState extends State<NewSaleScreen> {
  final SalesService _salesService = SalesService();

  final CustomerService _customerService = CustomerService();

  final PricingService _pricingService = PricingService();

  final InventoryService _inventoryService = InventoryService();
  final CommercialPricingService _commercialPricing =
      CommercialPricingService();
  final TransactionPrintService _printService = TransactionPrintService();

  final TextEditingController _notesController = TextEditingController();
  final ScrollController _invoiceScroll = ScrollController();
  final GlobalKey _detailsSectionKey = GlobalKey(debugLabel: 'sale-details');
  final GlobalKey _itemsSectionKey = GlobalKey(debugLabel: 'sale-items');
  final GlobalKey _paymentSectionKey = GlobalKey(debugLabel: 'sale-payment');
  final GlobalKey _paymentEditorKey = GlobalKey(
    debugLabel: 'sale-payment-allocations',
  );
  final TextEditingController _commercialChargeAmount = TextEditingController(
    text: '0.00',
  );

  bool _additionalChargesEnabled = true;
  List<Map<String, dynamic>> _commercialChargeCatalog = const [];
  String? _commercialChargeToAdd;
  List<Map<String, dynamic>> _commercialChargeSelections = const [];
  Map<String, dynamic>? _commercialQuote;
  bool _commercialQuoteLoading = false;
  String? _commercialQuoteError;
  int _commercialQuoteToken = 0;
  String? _placeOfSupplyCode;

  bool _loading = true;
  bool _saving = false;

  String? _error;

  List<Customer> _customers = [];

  List<InventoryProduct> _products = [];
  Map<String, Customer> _customerById = const {};
  List<SearchableSelectOption<String>> _customerOptions = const [];

  String? _customerId;

  DateTime _saleDate = DateTime.now();

  DateTime? _dueDate;

  List<Map<String, dynamic>> _paymentAllocations = const [];

  final List<_SaleLine> _lines = [];
  bool _initialPrefillApplied = false;
  SaleInvoiceContext? _invoiceContext;
  String? _invoiceContextError;
  bool get _gstApplicable => _invoiceContext?.gstApplicable == true;
  bool get _customerLocked => _invoiceContext?.lockedCustomerId != null;

  Future<void> _refreshInvoiceContext() async {
    try {
      final context = await _salesService.invoiceContext(
        tenantId: widget.session.business.id,
        locationId: widget.locationId,
        saleDate: _saleDate,
        materialLoadId: widget.materialLoadId,
      );
      if (!mounted) return;
      final locked = context.lockedCustomerId;
      if (locked != null && !_customerById.containsKey(locked)) {
        throw StateError(
          'The confirmed Load Ticket customer is inactive or unavailable. Update the Load Ticket customer before billing.',
        );
      }
      setState(() {
        if (_error == _invoiceContextError) {
          _error = null;
        }
        _invoiceContext = context;
        _invoiceContextError = null;
        if (locked != null && _customerId == null) _customerId = locked;
        if (!context.gstApplicable) _placeOfSupplyCode = null;
        for (var i = 0; i < _lines.length; i++) {
          _lines[i] = _lines[i].copyWith(
            taxRate: context.gstApplicable ? _lines[i].taxRate : 0,
            resetTax: true,
            clearTaxOverride: !context.gstApplicable,
          );
        }
      });
    } catch (error) {
      if (mounted) {
        setState(() => _invoiceContextError = error.toString());
      }
      rethrow;
    }
  }

  Customer? get _selectedCustomer {
    final id = _customerId;
    return id == null ? null : _customerById[id];
  }

  @override
  void initState() {
    super.initState();

    _loadData();
  }

  Future<void> _loadData() async {
    try {
      final customersFuture = _customerService.getCustomers(
        tenantId: widget.session.business.id,
      );

      final productsFuture = _inventoryService.getProducts(
        tenantId: widget.session.business.id,
        locationId: widget.locationId,
      );

      final customers = await customersFuture;

      final products = await productsFuture;

      var additionalChargesEnabled = false;
      var commercialChargeCatalog = <Map<String, dynamic>>[];
      try {
        additionalChargesEnabled = await _commercialPricing
            .additionalChargesEnabled(tenantId: widget.session.business.id);
        if (additionalChargesEnabled) {
          commercialChargeCatalog = await _commercialPricing.chargeCatalog(
            tenantId: widget.session.business.id,
            locationId: widget.locationId,
          );
        }
      } catch (_) {
        additionalChargesEnabled = false;
        commercialChargeCatalog = <Map<String, dynamic>>[];
      }

      if (!mounted) {
        return;
      }

      final activeCustomers = customers
          .where((customer) => customer.isActive)
          .toList();

      final activeProducts = products
          .where(
            (product) =>
                product.productStatus == 'active' &&
                product.variantStatus == 'active',
          )
          .toList();

      final customerById = <String, Customer>{
        for (final customer in activeCustomers) customer.id: customer,
      };
      final customerOptions = activeCustomers
          .map(
            (entry) => SearchableSelectOption<String>(
              value: entry.id,
              label: entry.isWalkIn
                  ? '${entry.name} \u2014 Counter Sale'
                  : entry.name,
              subtitle: [entry.publicId, entry.phone, entry.taxNumber]
                  .where((value) => value?.trim().isNotEmpty == true)
                  .join(' \u2022 '),
              searchText:
                  '${entry.name} ${entry.publicId} ${entry.phone ?? ''} '
                  '${entry.email ?? ''} ${entry.taxNumber ?? ''}',
            ),
          )
          .toList(growable: false);

      String? initialCustomer;

      for (final customer in activeCustomers) {
        if (customer.isWalkIn) {
          initialCustomer = customer.id;

          break;
        }
      }

      initialCustomer ??= activeCustomers.isEmpty
          ? null
          : activeCustomers.first.id;

      if (widget.initialVariantId != null) {
        initialCustomer = null;
      }
      final requestedCustomerId = widget.initialCustomerId;
      if (requestedCustomerId != null &&
          customerById.containsKey(requestedCustomerId)) {
        initialCustomer = requestedCustomerId;
      }

      setState(() {
        _customers = activeCustomers;

        _products = activeProducts;
        _customerById = Map<String, Customer>.unmodifiable(customerById);
        _customerOptions = List<SearchableSelectOption<String>>.unmodifiable(
          customerOptions,
        );

        _customerId = initialCustomer;

        _additionalChargesEnabled = additionalChargesEnabled;
        _commercialChargeCatalog = commercialChargeCatalog;
        if (_commercialChargeCatalog.isNotEmpty) {
          _commercialChargeToAdd = _commercialChargeCatalog.first['id']
              ?.toString();
          _commercialChargeAmount.text = _commercialNumber(
            _commercialChargeCatalog.first['selling_price'],
          ).toStringAsFixed(2);
        } else {
          _commercialChargeToAdd = null;
          _commercialChargeAmount.text = '0.00';
        }

        _loading = false;
      });

      await _refreshInvoiceContext();
      await _applyInitialSalePrefill(activeProducts);
      await _refreshCommercialQuote();
    } catch (error) {
      if (!mounted) {
        return;
      }

      setState(() {
        _error = error.toString();

        _loading = false;
      });
    }
  }

  Future<void> _applyInitialSalePrefill(List<InventoryProduct> products) async {
    if (_initialPrefillApplied || widget.initialVariantId == null) return;
    _initialPrefillApplied = true;

    final quantity = widget.initialQuantity ?? 0;
    if (quantity <= 0) {
      if (mounted) {
        setState(
          () => _error = 'Load Ticket quantity must be greater than zero.',
        );
      }
      return;
    }

    InventoryProduct? product;
    for (final candidate in products) {
      if (candidate.variantId == widget.initialVariantId) {
        product = candidate;
        break;
      }
    }

    if (product == null) {
      if (mounted) {
        setState(
          () => _error = 'Load Ticket material is not available for sale.',
        );
      }
      return;
    }

    if (product.itemType != 'stock') {
      if (mounted) {
        setState(
          () =>
              _error = 'Load Ticket material must be a stock-tracked product.',
        );
      }
      return;
    }

    ProductUnitOption? unit;
    final requestedUnit = widget.initialUnitCode?.trim().toUpperCase();
    if (requestedUnit == null || requestedUnit.isEmpty) {
      unit = product.defaultSaleUnit;
    } else if (product.baseUnitCode.toUpperCase() == requestedUnit) {
      unit = null;
    } else {
      for (final candidate in product.saleUnits) {
        if (candidate.code.toUpperCase() == requestedUnit) {
          unit = candidate;
          break;
        }
      }

      if (unit == null) {
        final productName = product.productName;
        if (mounted) {
          setState(
            () => _error =
                'Load Ticket uses $requestedUnit, but $productName '
                'is not configured to sell in that unit.',
          );
        }
        return;
      }
    }

    if (product.trackingMode != 'none') {
      if (!mounted) return;
      final material = product;
      final selected = await showThqDialog<_SaleLine>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _AddSaleItemDialog(
          gstApplicable: _gstApplicable,
          canEditTax:
              widget.session.hasRole('owner') ||
              widget.session.hasPermission('sales.tax_override'),
          products: [material],
          tenantId: widget.session.business.id,
          locationId: widget.locationId,
          saleDate: _saleDate,
          initialVariantId: material.variantId,
          initialQuantity: quantity,
          initialUnitCode: requestedUnit,
          initialUnitPrice: widget.initialUnitPrice,
        ),
      );
      if (selected != null && mounted) {
        final priced = await _resolvedLine(selected);
        if (!mounted) return;
        setState(() {
          _lines.add(priced);
          _notesController.text = widget.initialNotes ?? '';
        });
      }
      return;
    }

    var line = _SaleLine(
      product: product,
      unit: unit,
      quantity: quantity,
      unitPrice: widget.initialUnitPrice != null && widget.initialUnitPrice! > 0
          ? widget.initialUnitPrice!
          : (unit?.salePriceFor(product.sellingPrice) ?? product.sellingPrice),
      discount: 0,
      taxRate: _gstApplicable ? product.taxRate : 0,
      cuttingChargeApplied: false,
      manualPrice:
          widget.initialUnitPrice != null && widget.initialUnitPrice! > 0,
      pricingSource:
          widget.initialUnitPrice != null && widget.initialUnitPrice! > 0
          ? 'Negotiated Load Rate'
          : 'Material Yard load',
    );

    if (widget.initialUnitPrice == null || widget.initialUnitPrice! <= 0) {
      try {
        final price = await _pricingService.resolve(
          tenantId: widget.session.business.id,
          variantId: product.variantId,
          customerId: _customerId,
          unitId: line.unitId,
          quantity: quantity,
          locationId: widget.locationId,
        );
        line = line.copyWith(
          unitPrice: price.unitPrice,
          pricingSource: price.sourceLabel,
        );
      } catch (_) {
        // Keep the product/unit selling price. The authoritative Sale writer
        // still validates the transaction on confirmation.
      }
    }

    if (!mounted) return;
    setState(() {
      _lines.add(line);
      if (widget.initialNotes?.trim().isNotEmpty == true) {
        _notesController.text = widget.initialNotes!.trim();
      }
      _commercialQuote = null;
      _commercialQuoteError = null;
      _paymentAllocations = const [];
    });
  }

  List<Map<String, dynamic>> _commercialBaseItems() => _lines
      .map(
        (line) => <String, dynamic>{
          'variant_id': line.product.variantId,
          'tracking_revision': line.product.trackingRevision,
          'tracking_mode': line.product.trackingMode,
          'quantity': line.quantity,
          'unit_id': line.unitId,
          'unit_price': line.unitPrice,
          'discount_amount': line.discount,
          'tax_rate': _gstApplicable ? line.taxRate : 0,
          if (_gstApplicable && line.taxOverride != null)
            'thq_tax_override_v630': line.taxOverride,
          'thq_manual_price_v630': line.manualPrice,
          'invoice_description': ?line.invoiceDescription,
          if (line.serialNumbers.isNotEmpty)
            'serial_numbers': line.serialNumbers,
          if (line.batches.isNotEmpty) 'batches': line.batches,
        },
      )
      .toList(growable: false);

  double _commercialNumber(dynamic value) =>
      (value as num?)?.toDouble() ?? double.tryParse('$value') ?? 0.0;

  Map<String, dynamic> get _commercialQuoteTotals {
    final raw = _commercialQuote?['totals'];
    return raw is Map
        ? Map<String, dynamic>.from(raw)
        : const <String, dynamic>{};
  }

  double get _baseSubtotal =>
      _lines.fold(0, (total, line) => total + line.subtotal);

  double get _baseDiscount =>
      _lines.fold(0, (total, line) => total + line.discount);

  double get _baseTax => _lines.fold(0, (total, line) => total + line.tax);

  double get _subtotal => _baseSubtotal;

  double get _discount {
    if (_commercialQuote == null) return _baseDiscount;
    return _commercialNumber(_commercialQuoteTotals['discount']);
  }

  double get _classifiedChargeTotal => _commercialQuote == null
      ? 0.0
      : _commercialNumber(_commercialQuote?['classified_charge_total']);

  double get _tax {
    if (_commercialQuote == null) return _baseTax;
    return _commercialNumber(_commercialQuoteTotals['tax']);
  }

  double get _beforeRoundOff {
    if (_commercialQuote == null) return _subtotal - _discount + _tax;
    return _commercialNumber(_commercialQuoteTotals['before_round_off']);
  }

  double get _roundOff {
    if (_commercialQuote != null) {
      return _commercialNumber(_commercialQuoteTotals['automatic_round_off']);
    }
    final delta = _beforeRoundOff.roundToDouble() - _beforeRoundOff;
    return delta.abs() < 0.000001 ? 0 : delta;
  }

  double get _grandTotal {
    if (_commercialQuote != null) {
      return _commercialNumber(_commercialQuoteTotals['grand_total']);
    }
    return _beforeRoundOff + _roundOff;
  }

  Map<String, dynamic>? _commercialCatalogCharge(String? id) {
    if (id == null || id.isEmpty) return null;
    for (final row in _commercialChargeCatalog) {
      if (row['id']?.toString() == id) return row;
    }
    return null;
  }

  bool _commercialChargeSelected(String id) => _commercialChargeSelections.any(
    (row) => row['charge_id']?.toString() == id,
  );

  void _selectCommercialCharge(String? id) {
    final charge = _commercialCatalogCharge(id);
    setState(() {
      _commercialChargeToAdd = id;
      _commercialChargeAmount.text = charge == null
          ? '0.00'
          : _commercialNumber(charge['selling_price']).toStringAsFixed(2);
    });
  }

  Future<Map<String, dynamic>?> _refreshCommercialQuote({
    bool throwOnError = false,
  }) async {
    final token = ++_commercialQuoteToken;
    if (_lines.isEmpty || _customerId == null) {
      if (mounted) {
        setState(() {
          _commercialQuote = null;
          _commercialQuoteLoading = false;
          _commercialQuoteError = null;
        });
      }
      return null;
    }

    if (mounted) {
      setState(() {
        _commercialQuoteLoading = true;
        _commercialQuoteError = null;
      });
    }

    try {
      final previousTotal = _grandTotal;
      final quote = await _salesService.quote(
        tenantId: widget.session.business.id,
        locationId: widget.locationId,
        customerId: _customerId!,
        saleDate: _saleDate,
        materialLoadId: widget.materialLoadId,
        placeOfSupplyCode: _placeOfSupplyCode,
        items: _commercialBaseItems(),
        chargeSelections: _commercialChargeSelections,
      );

      if (!mounted || token != _commercialQuoteToken) return quote;

      setState(() {
        _commercialQuote = quote;
        final gst = quote['gst'];
        if (gst is Map) {
          _invoiceContext = SaleInvoiceContext.fromMap({
            'tax_mode': gst['tax_mode'],
            'locked_customer_id': _invoiceContext?.lockedCustomerId,
          });
        }
        final actualLines = gst is Map ? gst['lines'] : null;
        if (actualLines is List) {
          for (var i = 0; i < _lines.length; i++) {
            for (final actual in actualLines.whereType<Map>()) {
              if (actual['variant_id'] == _lines[i].product.variantId) {
                _lines[i] = _lines[i].copyWith(
                  taxRate: _commercialNumber(actual['applied_gst_rate']),
                  clearTaxOverride: !_gstApplicable,
                  quotedTax: _commercialNumber(actual['tax_amount']),
                  quotedTaxable: _commercialNumber(actual['taxable_value']),
                  quotedTotal: _commercialNumber(actual['line_total']),
                );
                break;
              }
            }
          }
        }
        _commercialQuoteLoading = false;
        final nextTotal = _grandTotal;
        if ((nextTotal - previousTotal).abs() > .005) {
          _paymentAllocations = const [];
        }
      });

      return quote;
    } catch (error) {
      if (mounted && token == _commercialQuoteToken) {
        setState(() {
          _commercialQuoteLoading = false;
          _commercialQuoteError = error.toString();
        });
      }
      if (throwOnError) rethrow;
      return null;
    }
  }

  void _addCommercialCharge() {
    final id = _commercialChargeToAdd;
    if (id == null || id.isEmpty) return;

    if (_commercialChargeSelected(id)) {
      ThqNotify.showSnackBar(
        context,
        const SnackBar(
          content: Text('This additional charge is already on the invoice.'),
        ),
      );
      return;
    }

    final amount = double.tryParse(_commercialChargeAmount.text.trim());
    if (amount == null || amount < 0) {
      ThqNotify.showSnackBar(
        context,
        const SnackBar(
          content: Text('Enter a valid non-negative charge amount.'),
        ),
      );
      return;
    }

    setState(() {
      _commercialChargeSelections = [
        ..._commercialChargeSelections,
        <String, dynamic>{'charge_id': id, 'quantity': 1.0, 'amount': amount},
      ];
      _commercialQuote = null;
      _commercialQuoteError = null;
      _paymentAllocations = const [];
    });
    unawaited(_refreshCommercialQuote());
  }

  void _removeCommercialCharge(String id) {
    setState(() {
      _commercialChargeSelections = _commercialChargeSelections
          .where((row) => row['charge_id']?.toString() != id)
          .map((row) => Map<String, dynamic>.from(row))
          .toList(growable: false);
      _commercialQuote = null;
      _commercialQuoteError = null;
      _paymentAllocations = const [];
    });

    if (_lines.isNotEmpty) {
      unawaited(_refreshCommercialQuote());
    }
  }

  void _removeSaleLineAt(int index) {
    setState(() {
      _lines.removeAt(index);
      _commercialQuote = null;
      _commercialQuoteError = null;
      _paymentAllocations = const [];
    });

    if (_lines.isNotEmpty) {
      unawaited(_refreshCommercialQuote());
    }
  }

  Widget _additionalChargesPanel() {
    final scheme = Theme.of(context).colorScheme;

    if (!_additionalChargesEnabled) {
      return const SizedBox.shrink();
    }

    if (_commercialChargeCatalog.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(9),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest.withValues(alpha: .45),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          'No Additional Charges are configured. Open Settings → '
          'Additional Charges to add Packaging, Delivery or custom charges.',
          style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
        ),
      );
    }

    String label(Map<String, dynamic> charge) {
      final kind = (charge['charge_kind']?.toString() ?? 'other')
          .replaceAll('_', ' ')
          .toUpperCase();
      final name =
          charge['name']?.toString() ?? charge['code']?.toString() ?? 'Charge';
      return '$kind • $name • ${_money(_commercialNumber(charge['selling_price']))}';
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(9),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: .34),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.add_card_outlined, size: 16, color: scheme.primary),
              const SizedBox(width: 6),
              const Expanded(
                child: Text(
                  'Additional Charges',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                ),
              ),
              if (_commercialQuoteLoading)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                Text(
                  'GST CLASSIFIED',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: scheme.primary,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 7),
          DropdownButtonFormField<String>(
            key: ValueKey(
              'client-charge-${_commercialChargeToAdd ?? ''}-'
              '${_commercialChargeCatalog.length}',
            ),
            initialValue: _commercialChargeToAdd,
            isExpanded: true,
            dropdownColor: scheme.surface,
            style: TextStyle(color: scheme.onSurface),
            decoration: const InputDecoration(
              labelText: 'Additional charge',
              hintText: 'Packaging / Delivery / Service...',
              isDense: true,
            ),
            items: _commercialChargeCatalog
                .map(
                  (charge) => DropdownMenuItem<String>(
                    value: charge['id']?.toString(),
                    child: Text(
                      label(charge),
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: scheme.onSurface),
                    ),
                  ),
                )
                .toList(),
            onChanged: _saving ? null : _selectCommercialCharge,
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _commercialChargeAmount,
                  enabled: !_saving,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    labelText: _gstApplicable
                        ? 'Charge amount before GST'
                        : 'Charge amount',
                    prefixIcon: Icon(Icons.currency_rupee, size: 16),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              FilledButton.tonalIcon(
                onPressed: _saving || _commercialChargeToAdd == null
                    ? null
                    : _addCommercialCharge,
                icon: const Icon(Icons.add, size: 16),
                label: const Text('Add'),
              ),
            ],
          ),
          if (_lines.isNotEmpty) ...[
            const SizedBox(height: 7),
            Wrap(
              spacing: 5,
              runSpacing: 5,
              children: _commercialChargeSelections.map((selection) {
                final id = selection['charge_id']?.toString() ?? '';
                final charge = _commercialCatalogCharge(id);
                final name =
                    charge?['name']?.toString() ??
                    charge?['code']?.toString() ??
                    'Charge';
                final amount =
                    (selection['amount'] as num?)?.toDouble() ??
                    double.tryParse('${selection['amount']}') ??
                    0.0;

                return InputChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(
                    '$name ${_money(amount)}',
                    style: TextStyle(color: scheme.onSurface),
                  ),
                  onDeleted: _saving ? null : () => _removeCommercialCharge(id),
                );
              }).toList(),
            ),
          ],
          if (_commercialQuoteError != null) ...[
            const SizedBox(height: 6),
            Text(
              _commercialQuoteError!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: scheme.error,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ],
      ),
    );
  }

  double get _allocatedTotal {
    var remaining = _grandTotal;
    var allocated = 0.0;
    for (final allocation in _paymentAllocations) {
      if (remaining <= 0) break;
      final amount =
          (allocation['tendered_amount'] as num?)?.toDouble() ??
          double.tryParse('${allocation['tendered_amount']}') ??
          0;
      if (amount <= 0) continue;
      final used = amount > remaining ? remaining : amount;
      allocated += used;
      remaining -= used;
    }
    return allocated;
  }

  double get _settledPayment {
    var remaining = _grandTotal;
    var settled = 0.0;
    for (final allocation in _paymentAllocations) {
      if (remaining <= 0) break;
      final amount =
          (allocation['tendered_amount'] as num?)?.toDouble() ??
          double.tryParse('${allocation['tendered_amount']}') ??
          0;
      if (amount <= 0) continue;
      final used = amount > remaining ? remaining : amount;
      if (allocation['method_code']?.toString() != 'credit') {
        settled += used;
      }
      remaining -= used;
    }
    return settled;
  }

  bool get _hasCredit => _paymentAllocations.any(
    (entry) =>
        entry['method_code']?.toString() == 'credit' &&
        (((entry['tendered_amount'] as num?)?.toDouble() ??
                double.tryParse('${entry['tendered_amount']}') ??
                0) >
            0),
  );

  double get _balanceDue =>
      (_grandTotal - _settledPayment).clamp(0.0, _grandTotal);

  bool get _requiresDueDate =>
      _selectedCustomer?.isWalkIn == false && _balanceDue > 0.005;

  double get _unallocatedAmount =>
      (_grandTotal - _allocatedTotal).clamp(0.0, _grandTotal).toDouble();

  List<Map<String, dynamic>> _paymentAllocationsForPost(Customer customer) {
    final allocations = _paymentAllocations
        .map((row) => Map<String, dynamic>.from(row))
        .toList(growable: true);

    final remainder = _unallocatedAmount;
    if (!customer.isWalkIn && remainder > 0.005) {
      allocations.add(<String, dynamic>{
        'method_code': 'credit',
        'tendered_amount': double.parse(remainder.toStringAsFixed(2)),
        'reference_number': '',
      });
    }

    return allocations;
  }

  double get _taxableAmount => _commercialQuote == null
      ? _subtotal - _discount
      : _commercialNumber(_commercialQuoteTotals['taxable']);

  String get _placeOfSupply {
    final value = _selectedCustomer?.state?.trim() ?? '';
    return value.isEmpty ? 'Not configured' : value;
  }

  bool? get _interstatePreview {
    final gst = _commercialQuote?['gst'];
    if (gst is Map && gst['interstate'] is bool) {
      return gst['interstate'] as bool;
    }
    final origin =
        widget.session.settings['business.state']
            ?.toString()
            .trim()
            .toLowerCase() ??
        '';
    final destination = _selectedCustomer?.state?.trim().toLowerCase() ?? '';
    if (origin.isEmpty || destination.isEmpty) return null;
    return origin != destination;
  }

  double get _cgstPreview => _commercialQuote == null
      ? (_interstatePreview == false ? _tax / 2 : 0)
      : _commercialNumber(_commercialQuoteTotals['cgst']);
  double get _sgstPreview => _commercialQuote == null
      ? (_interstatePreview == false ? _tax / 2 : 0)
      : _commercialNumber(_commercialQuoteTotals['sgst']) +
            _commercialNumber(_commercialQuoteTotals['utgst']);
  double get _igstPreview => _commercialQuote == null
      ? (_interstatePreview == true ? _tax : 0)
      : _commercialNumber(_commercialQuoteTotals['igst']);

  String _money(double value) {
    if (widget.session.currencyCode == 'INR') {
      return '₹${value.toStringAsFixed(2)}';
    }

    return '${widget.session.currencyCode} '
        '${value.toStringAsFixed(2)}';
  }

  String _date(DateTime value) {
    return '${value.day.toString().padLeft(2, '0')}-'
        '${value.month.toString().padLeft(2, '0')}-'
        '${value.year}';
  }

  Future<void> _chooseSaleDate() async {
    final date = await showDatePicker(
      context: context,
      initialDate: _saleDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );

    if (date != null && mounted) {
      setState(() {
        _saleDate = date;
        _commercialQuote = null;
        _paymentAllocations = const [];

        if (_dueDate != null && _dueDate!.isBefore(date)) {
          _dueDate = null;
        }
      });
      setState(() {
        _saving = true;
        _invoiceContext = null;
      });
      try {
        await _refreshInvoiceContext();
        await _refreshCommercialQuote();
      } catch (error) {
        if (mounted) setState(() => _error = error.toString());
      } finally {
        if (mounted) setState(() => _saving = false);
      }
    }
  }

  Future<void> _chooseDueDate() async {
    final date = await showDatePicker(
      context: context,
      initialDate: _dueDate ?? _saleDate,
      firstDate: _saleDate,
      lastDate: DateTime(2100),
    );

    if (date != null && mounted) {
      setState(() {
        _dueDate = date;
      });
    }
  }

  Future<_SaleLine> _resolvedLine(_SaleLine line) async {
    if (line.manualPrice) return line;
    final price = await _pricingService.resolve(
      tenantId: widget.session.business.id,
      variantId: line.product.variantId,
      customerId: _customerId,
      unitId: line.unitId,
      quantity: line.quantity,
      locationId: widget.locationId,
      batches: line.batches,
    );
    return line.copyWith(
      unitPrice: price.unitPrice,
      pricingSource: price.sourceLabel,
    );
  }

  Future<void> _repriceLines() async {
    if (_lines.isEmpty) return;
    try {
      final repriced = await Future.wait(_lines.map(_resolvedLine));
      if (!mounted) return;
      setState(() {
        _lines
          ..clear()
          ..addAll(repriced);
        _commercialQuote = null;
        _commercialQuoteError = null;
        _paymentAllocations = const [];
      });
      if (_lines.isNotEmpty) {
        await _refreshCommercialQuote();
      }
    } catch (error) {
      if (!mounted) return;
      ThqNotify.showSnackBar(
        context,
        SnackBar(content: Text('Could not refresh customer pricing: $error')),
      );
    }
  }

  Future<void> _addLine({String? initialVariantId}) async {
    try {
      await _refreshInvoiceContext();
      final products = await _inventoryService.getProducts(
        tenantId: widget.session.business.id,
        locationId: widget.locationId,
      );
      if (!mounted) return;
      _products = products
          .where(
            (p) => p.productStatus == 'active' && p.variantStatus == 'active',
          )
          .toList();
    } catch (error) {
      if (mounted) {
        ThqNotify.showSnackBar(
          context,
          SnackBar(content: Text('Could not refresh product prices: $error')),
        );
      }
      return;
    }
    final usedVariants = _lines.map((line) => line.product.variantId).toSet();
    final available = _products
        .where((product) => !usedVariants.contains(product.variantId))
        .toList();

    if (available.isEmpty) {
      ThqNotify.showSnackBar(
        context,
        const SnackBar(content: Text('No more products available to add.')),
      );
      return;
    }

    final initialAvailable =
        initialVariantId != null &&
        available.any((product) => product.variantId == initialVariantId);

    final line = await showThqDialog<_SaleLine>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _AddSaleItemDialog(
        gstApplicable: _gstApplicable,
        products: available,
        tenantId: widget.session.business.id,
        locationId: widget.locationId,
        initialVariantId: initialAvailable ? initialVariantId : null,
        saleDate: _saleDate,
        canEditTax:
            widget.session.hasRole('owner') ||
            widget.session.hasPermission('sales.tax_override'),
      ),
    );

    if (line == null || !mounted) {
      return;
    }

    try {
      final pricedLine = await _resolvedLine(line);
      if (!mounted) return;
      setState(() {
        _lines.add(pricedLine);
        _commercialQuote = null;
        _commercialQuoteError = null;
        _paymentAllocations = const [];
      });
      if (_lines.isNotEmpty) {
        await _refreshCommercialQuote();
      }
    } catch (error) {
      if (!mounted) return;
      ThqNotify.showSnackBar(
        context,
        SnackBar(content: Text('Could not resolve selling price: $error')),
      );
    }
  }

  Future<void> _editLine(int index) async {
    final current = _lines[index];
    final edited = await showThqDialog<_SaleLine>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _AddSaleItemDialog(
        gstApplicable: _gstApplicable,
        products: _products
            .where(
              (p) =>
                  p.variantId == current.product.variantId ||
                  !_lines.any((l) => l.product.variantId == p.variantId),
            )
            .toList(),
        tenantId: widget.session.business.id,
        locationId: widget.locationId,
        saleDate: _saleDate,
        initialVariantId: current.product.variantId,
        initialLine: current,
        canEditTax:
            widget.session.hasRole('owner') ||
            widget.session.hasPermission('sales.tax_override'),
      ),
    );
    if (edited == null || !mounted) return;
    try {
      final resolved = await _resolvedLine(edited);
      if (!mounted) return;
      setState(() {
        _lines[index] = resolved;
        _commercialQuote = null;
        _commercialQuoteError = null;
        _paymentAllocations = const [];
      });
      await _refreshCommercialQuote();
    } catch (error) {
      if (mounted) {
        ThqNotify.showSnackBar(context, SnackBar(content: Text('$error')));
      }
    }
  }

  String _friendlyPostError(Object error) {
    final message = error.toString();
    final productMatch = RegExp(
      r'Product\s+([^\s\]]+)\s+GST profile requires review',
      caseSensitive: false,
    ).firstMatch(message);
    if (productMatch != null) {
      return 'Cannot confirm this GST sale. Review and validate the GST profile '
          'for product ${productMatch.group(1)}, then retry this unchanged invoice.';
    }
    if (message.contains('GST Sale is not compliance-ready')) {
      return 'Cannot confirm this GST sale because one or more GST profiles are '
          'not compliance-ready. Review them in GST & Compliance, then retry '
          'this unchanged invoice.';
    }
    return message;
  }

  Future<void> _post({bool printAfter = false}) async {
    if (_saving) return;
    final customer = _selectedCustomer;

    if (customer == null) {
      setState(() {
        _error = 'Select a customer.';
      });

      return;
    }

    if (_lines.isEmpty) {
      setState(() {
        _error = 'Add at least one product.';
      });

      return;
    }

    if (_lines.isNotEmpty) {
      setState(() => _saving = true);
      try {
        await _refreshCommercialQuote(throwOnError: true);
      } catch (error) {
        if (mounted) {
          setState(() => _error = error.toString());
        }
        return;
      } finally {
        if (mounted) setState(() => _saving = false);
      }
    }

    if (customer.isWalkIn && _paymentAllocations.isEmpty) {
      setState(() {
        _error = 'Walk-in Customer sales must be fully settled.';
      });
      return;
    }
    if (customer.isWalkIn && _unallocatedAmount > 0.005) {
      setState(() {
        _error = 'Walk-in Customer sales must be fully settled.';
      });
      return;
    }
    if (customer.isWalkIn && _hasCredit) {
      setState(() {
        _error = 'Credit requires a named customer.';
      });
      return;
    }
    if (_requiresDueDate && _dueDate == null) {
      setState(() {
        _error =
            'Choose a due date because this invoice has an unpaid / credit balance.';
      });
      return;
    }

    // Keep the backend writer contract unchanged. For walk-in or fully
    // settled sales the Due Date UI is hidden, but the persisted technical
    // due date remains the sale date.
    if (!_requiresDueDate) {
      _dueDate = _saleDate;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final paymentAllocations = _paymentAllocationsForPost(customer);

      final result = await _salesService.createSale(
        tenantId: widget.session.business.id,

        customerId: customer.id,

        saleDate: _saleDate,

        dueDate: _dueDate,

        items: _commercialBaseItems(),

        paymentAllocations: paymentAllocations,

        notes: _notesController.text,
        locationId: widget.locationId,
        materialLoadId: widget.materialLoadId,
        loadUpdatedAt: widget.loadUpdatedAt,
        placeOfSupplyCode: _placeOfSupplyCode,
        chargeSelections: _additionalChargesEnabled
            ? _commercialChargeSelections
            : const <Map<String, dynamic>>[],
      );

      final createdSaleIdRawId =
          result['sale_id'] ??
          result['id'] ??
          (result['result'] is Map
              ? (result['result'] as Map)['sale_id']
              : null) ??
          (result['result'] is Map ? (result['result'] as Map)['id'] : null);
      final createdSaleId = createdSaleIdRawId?.toString() ?? '';
      if (createdSaleId.isNotEmpty) {
        widget.onCreated?.call(createdSaleId);
      }
      String? printWarning;
      if (printAfter) {
        try {
          final rawId =
              result['sale_id'] ??
              result['id'] ??
              (result['result'] is Map
                  ? (result['result'] as Map)['sale_id']
                  : null) ??
              (result['result'] is Map
                  ? (result['result'] as Map)['id']
                  : null);
          final saleId = rawId?.toString() ?? '';
          if (saleId.isEmpty) {
            throw StateError(
              'Sale is confirmed, but the response did not contain a sale ID.',
            );
          }
          final detail = await _salesService.getSaleDetail(
            tenantId: widget.session.business.id,
            saleId: saleId,
          );
          await _printService.printSale(session: widget.session, sale: detail);
        } catch (error) {
          printWarning =
              'Sale confirmed successfully, but printing failed: $error';
        }
      }

      if (!mounted) {
        return;
      }

      if (printWarning != null) {
        ThqNotify.showSnackBar(context, SnackBar(content: Text(printWarning)));
      }

      if (widget.embedded) {
        widget.onFinished?.call(true);
      } else {
        Navigator.of(context).pop(true);
      }
    } catch (error) {
      if (!mounted) {
        return;
      }

      setState(() {
        _error = _friendlyPostError(error);
      });
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _invoiceScroll.dispose();
    _notesController.dispose();
    _commercialChargeAmount.dispose();

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final invoiceError =
        _invoiceContextError ?? _error ?? _commercialQuoteError;
    final content = _loading
        ? const Center(child: CircularProgressIndicator())
        : _customers.isEmpty
        ? const Center(child: Text('No active customers available.'))
        : LayoutBuilder(
            builder: (context, constraints) => Column(
              children: [
                if (invoiceError != null)
                  ConstrainedBox(
                    key: const ValueKey('sale-error-banner'),
                    constraints: BoxConstraints(
                      maxHeight: constraints.maxHeight * .22,
                    ),
                    child: SingleChildScrollView(
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        color: Theme.of(context).colorScheme.errorContainer,
                        child: SelectableText(
                          invoiceError,
                          style: TextStyle(
                            color: Theme.of(
                              context,
                            ).colorScheme.onErrorContainer,
                          ),
                        ),
                      ),
                    ),
                  ),
                Expanded(
                  child: Scrollbar(
                    controller: _invoiceScroll,
                    thumbVisibility: true,
                    child: SingleChildScrollView(
                      key: const ValueKey('sale-invoice-scroll'),
                      controller: _invoiceScroll,
                      padding: EdgeInsets.fromLTRB(
                        constraints.maxWidth < 720 ? 10 : 14,
                        10,
                        constraints.maxWidth < 720 ? 10 : 14,
                        14,
                      ),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 1280),
                          child: Column(
                            children: [
                              _documentHeader(),
                              if (widget.materialLoadId != null) ...[
                                const SizedBox(height: 10),
                                _materialLoadNotice(),
                              ],
                              const SizedBox(height: 10),
                              KeyedSubtree(
                                key: _detailsSectionKey,
                                child: _customerCard(),
                              ),
                              const SizedBox(height: 10),
                              KeyedSubtree(
                                key: _itemsSectionKey,
                                child: _itemsCard(),
                              ),
                              const SizedBox(height: 10),
                              KeyedSubtree(
                                key: _paymentSectionKey,
                                child: _paymentCard(),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                SafeArea(top: false, child: _invoiceActions()),
              ],
            ),
          );

    if (widget.embedded) {
      return ColoredBox(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: content,
      );
    }

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text(
          'New Sale',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
      ),
      body: content,
    );
  }

  void _showInvoiceSection(GlobalKey key) {
    final target = key.currentContext;
    if (target != null) {
      unawaited(
        Scrollable.ensureVisible(
          target,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        ),
      );
    }
  }

  Widget _materialLoadNotice() {
    if (widget.materialLoadId == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final totalQty = _lines.fold<double>(0.0, (sum, l) => sum + l.quantity);
    final hasQtyDivergence =
        widget.initialQuantity != null &&
        (totalQty - widget.initialQuantity!).abs() > 0.001;
    final hasCustomerDivergence =
        _invoiceContext?.lockedCustomerId != null &&
        _customerId != _invoiceContext?.lockedCustomerId;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: (hasQtyDivergence || hasCustomerDivergence)
              ? Colors.amber.shade700
              : scheme.outlineVariant,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                (hasQtyDivergence || hasCustomerDivergence)
                    ? Icons.warning_amber_rounded
                    : Icons.link_rounded,
                size: 18,
                color: (hasQtyDivergence || hasCustomerDivergence)
                    ? Colors.amber.shade800
                    : scheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Linked Material Load: ${widget.materialLoadId}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: const Text(
                  'Draft Billing (Editable)',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          const Text(
            'All billing lines, rates, quantities, taxes, and customer details are editable before final posting. Changes will post to the authoritative invoice without rewriting physical load measurements.',
            style: TextStyle(fontSize: 12),
          ),
          if (hasQtyDivergence) ...[
            const SizedBox(height: 4),
            Text(
              '⚠️ Invoiced quantity ($totalQty) differs from physical load measurement (${widget.initialQuantity} ${widget.initialUnitCode ?? ''}).',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: Colors.amber.shade900,
              ),
            ),
          ],
          if (hasCustomerDivergence) ...[
            const SizedBox(height: 4),
            Text(
              '⚠️ Billing customer diverged from ticket customer. Divergence audit event will be recorded on posting.',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: Colors.amber.shade900,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _documentHeader() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Theme.of(context).colorScheme.outline),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final heading = Row(
            children: [
              if (widget.embedded) ...[
                IconButton.filledTonal(
                  tooltip: 'Back',
                  onPressed: _saving
                      ? null
                      : () => widget.onFinished?.call(false),
                  icon: const Icon(Icons.arrow_back),
                ),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'NEW SALE',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Sales Entry',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
          final sections = Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              TextButton.icon(
                onPressed: () => _showInvoiceSection(_detailsSectionKey),
                icon: const Icon(Icons.receipt_long_outlined, size: 17),
                label: const Text('Details'),
              ),
              TextButton.icon(
                onPressed: () => _showInvoiceSection(_itemsSectionKey),
                icon: const Icon(Icons.inventory_2_outlined, size: 17),
                label: const Text('Products'),
              ),
              TextButton.icon(
                onPressed: () => _showInvoiceSection(_paymentSectionKey),
                icon: const Icon(Icons.payments_outlined, size: 17),
                label: const Text('Payment'),
              ),
            ],
          );
          if (constraints.maxWidth < 740 ||
              MediaQuery.textScalerOf(context).scale(1) > 1.3) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [heading, const SizedBox(height: 4), sections],
            );
          }
          return Row(
            children: [
              Expanded(child: heading),
              sections,
            ],
          );
        },
      ),
    );
  }

  Widget _customerCard() {
    final customer = _selectedCustomer;

    return _SaleCard(
      title: 'SALES DETAILS',
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 760;
          final gap = compact ? 10.0 : 12.0;
          final fieldWidth = compact
              ? constraints.maxWidth
              : (constraints.maxWidth - gap * 2) / 3;

          return Wrap(
            spacing: gap,
            runSpacing: 10,
            children: [
              SizedBox(
                width: compact ? constraints.maxWidth : fieldWidth * 2 + gap,
                child: SearchableSelect<String>(
                  value: _customerId,
                  labelText: 'Customer',
                  isRequired: true,
                  enabled: !_saving && !_customerLocked,
                  hintText: _customerLocked
                      ? 'Customer from confirmed Load Ticket'
                      : 'Search customer name, ID or phone',
                  prefixIcon: Icons.person_search_outlined,
                  options: _customerOptions,
                  onChanged: _saving || _customerLocked
                      ? null
                      : (value) {
                          setState(() {
                            _customerId = value;
                            _error = null;
                          });
                          unawaited(_repriceLines());
                        },
                ),
              ),
              SizedBox(
                width: fieldWidth,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(44),
                    alignment: Alignment.centerLeft,
                  ),
                  onPressed: _saving ? null : _chooseSaleDate,
                  icon: const Icon(Icons.calendar_month_outlined),
                  label: Text('Invoice Date  ${_date(_saleDate)}'),
                ),
              ),
              SizedBox(
                width: fieldWidth,
                child: _invoiceReadOnlyField(
                  label: 'Invoice number',
                  value: 'Auto-generated on confirmation',
                  icon: Icons.numbers_outlined,
                ),
              ),
              SizedBox(
                width: fieldWidth,
                child: _invoiceReadOnlyField(
                  label: 'GST status',
                  value: _invoiceContext == null
                      ? 'GST setup not verified'
                      : _gstApplicable
                      ? 'GST registered'
                      : 'Non-GST · No GST charged',
                  icon: Icons.verified_outlined,
                ),
              ),
              if (!_requiresDueDate)
                SizedBox(
                  width: fieldWidth,
                  child: _invoiceReadOnlyField(
                    label: 'Due Date',
                    value: customer?.isWalkIn == true
                        ? 'Not required for counter sales'
                        : 'Required when a balance is unpaid',
                    icon: Icons.event_outlined,
                  ),
                ),
              SizedBox(
                width: fieldWidth,
                child: _invoiceReadOnlyField(
                  label: 'Customer GSTIN',
                  value: customer?.taxNumber?.trim().isNotEmpty == true
                      ? customer!.taxNumber!
                      : 'Not provided',
                  icon: Icons.receipt_long_outlined,
                ),
              ),
              if (_gstApplicable)
                SizedBox(
                  width: compact ? constraints.maxWidth : fieldWidth,
                  child: TextFormField(
                    key: const ValueKey('sale-place-of-supply'),
                    enabled: !_saving,
                    initialValue: _placeOfSupplyCode,
                    keyboardType: TextInputType.number,
                    maxLength: 2,
                    decoration: const InputDecoration(
                      labelText: 'State code (GST)',
                      helperText:
                          'Place of supply for GST service items. Example: 32 for Kerala.',
                      helperMaxLines: 3,
                    ),
                    onChanged: (v) {
                      _placeOfSupplyCode = v.trim().isEmpty ? null : v.trim();
                      _commercialQuote = null;
                      _paymentAllocations = const [];
                      _refreshCommercialQuote();
                    },
                  ),
                ),
              if (_gstApplicable)
                SizedBox(
                  width: fieldWidth,
                  child: _invoiceReadOnlyField(
                    label: 'Place of Supply',
                    value: _placeOfSupply,
                    icon: Icons.place_outlined,
                  ),
                ),
              if (_requiresDueDate)
                SizedBox(
                  width: fieldWidth,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(44),
                      alignment: Alignment.centerLeft,
                    ),
                    onPressed: _saving ? null : _chooseDueDate,
                    icon: const Icon(Icons.event_outlined),
                    label: Text(
                      _dueDate == null
                          ? 'Due Date  Required'
                          : 'Due Date  ${_date(_dueDate!)}',
                    ),
                  ),
                ),
              if (customer?.isWalkIn == true)
                SizedBox(
                  width: compact ? constraints.maxWidth : fieldWidth * 2 + gap,
                  child: Text(
                    'Walk-in sales must be fully paid before confirmation.',
                    style: TextStyle(color: context.thqSemanticColors.warning),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _invoiceReadOnlyField({
    required String label,
    required String value,
    required IconData icon,
  }) {
    return InputDecorator(
      key: ValueKey('sale-info-$label'),
      decoration: InputDecoration(
        labelText: label,
        prefixIcon: Icon(icon),
        border: const OutlineInputBorder(),
      ),
      child: SelectableText(value),
    );
  }

  Widget _itemsCard() {
    return _SaleCard(
      title: 'ADD PRODUCTS / CHARGES',
      trailing: Wrap(
        spacing: 8,
        children: [
          FilledButton.icon(
            onPressed: _saving ? null : _addLine,
            icon: const Icon(Icons.add),
            label: const Text('Add Product'),
          ),
        ],
      ),
      child: _lines.isEmpty
          ? const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: Text('Search or scan a product to start this invoice.'),
              ),
            )
          : Column(
              children: [
                LayoutBuilder(
                  builder: (context, constraints) =>
                      constraints.maxWidth >= 780 &&
                          MediaQuery.textScalerOf(context).scale(1) <= 1.3
                      ? Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 10,
                          ),
                          color: Theme.of(
                            context,
                          ).colorScheme.surfaceContainerHighest,
                          child: Row(
                            children: [
                              _saleHeaderCell('#', 1),
                              _saleHeaderCell('SKU', 2),
                              _saleHeaderCell('Product', 4),
                              _saleHeaderCell('Qty', 2),
                              _saleHeaderCell('Rate', 2),
                              _saleHeaderCell('Disc.', 2),
                              _saleHeaderCell('GST', 1),
                              _saleHeaderCell('Amount', 2),
                              const SizedBox(width: 88),
                            ],
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
                for (var i = 0; i < _lines.length; i++)
                  _SaleLineRow(
                    index: i + 1,
                    line: _lines[i],
                    money: _money,
                    onDelete: _saving ? null : () => _removeSaleLineAt(i),
                    onEdit: _saving ? null : () => _editLine(i),
                  ),
              ],
            ),
    );
  }

  Widget _saleHeaderCell(String label, int flex) {
    return Expanded(
      flex: flex,
      child: Text(
        label,
        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
      ),
    );
  }

  Widget _paymentCard() {
    final taxSummary = Column(
      children: [
        _SaleTotalRow(label: 'Subtotal', value: _money(_subtotal)),
        _SaleTotalRow(label: 'Discount', value: '- ${_money(_discount)}'),
        if (_commercialQuote != null)
          _SaleTotalRow(
            label: 'Taxable value (all items)',
            value: _money(
              _commercialNumber(_commercialQuoteTotals['taxable_value']),
            ),
          ),
        if (_classifiedChargeTotal > .005)
          _SaleTotalRow(
            label: 'Additional Charges',
            value: _money(_classifiedChargeTotal),
          ),
        _SaleTotalRow(
          label: _gstApplicable ? 'Taxable Amount' : 'Amount',
          value: _money(_taxableAmount),
        ),
        if (_gstApplicable && _interstatePreview == false) ...[
          _SaleTotalRow(label: 'CGST', value: _money(_cgstPreview)),
          _SaleTotalRow(label: 'SGST', value: _money(_sgstPreview)),
        ] else if (_gstApplicable && _interstatePreview == true)
          _SaleTotalRow(label: 'IGST', value: _money(_igstPreview))
        else if (_gstApplicable)
          _SaleTotalRow(label: 'GST / Tax', value: _money(_tax)),
        _SaleTotalRow(label: 'Round Off', value: _money(_roundOff)),
        const Divider(height: 24),
        _SaleTotalRow(
          label: 'GRAND TOTAL',
          value: _money(_grandTotal),
          bold: true,
        ),
        _SaleTotalRow(label: 'Settled', value: _money(_settledPayment)),
        _SaleTotalRow(
          label: 'Accounts Receivable',
          value: _money(_balanceDue),
          bold: true,
        ),
      ],
    );

    return _SaleCard(
      title: 'TOTALS & PAYMENT',
      child: Column(
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final payment = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_additionalChargesEnabled) ...[
                    _additionalChargesPanel(),
                    const SizedBox(height: 12),
                  ],
                  MultiPaymentEditor(
                    key: _paymentEditorKey,
                    tenantId: widget.session.business.id,
                    total: _grandTotal,
                    customerIsWalkIn: _selectedCustomer?.isWalkIn ?? true,
                    customerName: _selectedCustomer?.name ?? '',
                    enabled: !_saving,
                    onChanged: (value) {
                      setState(() {
                        _paymentAllocations = value;
                        _error = null;
                      });
                    },
                  ),
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Theme.of(
                        context,
                      ).colorScheme.onSurfaceVariant.withValues(alpha: .06),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      _invoiceContext == null
                          ? 'GST setup must be verified before billing. Round-off is automatic.'
                          : _gstApplicable
                          ? 'Round-off is automatic. Freight, cutting, installation '
                                'and other charges use GST-classified Service products.'
                          : 'Round-off is automatic. Add freight and other charges '
                                'as Service products. This store does not charge GST.',
                      style: TextStyle(fontSize: 11),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _notesController,
                    enabled: !_saving,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'Notes',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
              );
              if (constraints.maxWidth < 860) {
                return Column(
                  children: [payment, const SizedBox(height: 22), taxSummary],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 3, child: payment),
                  const SizedBox(width: 36),
                  Expanded(flex: 2, child: taxSummary),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  void _openEstimatePreview() {
    if (_lines.isEmpty) {
      setState(
        () => _error = 'Add at least one product to generate an Estimate.',
      );
      return;
    }
    final customer = _selectedCustomer;
    final items = <SaleDetailItem>[];
    for (var i = 0; i < _lines.length; i++) {
      final line = _lines[i];
      final cost = line.quantity * line.product.costPrice;
      items.add(
        SaleDetailItem(
          itemId: 'item-$i',
          variantId: line.product.variantId,
          productName: line.product.productName,
          sku: line.product.sku,
          partNumber: line.product.partNumber,
          unitCode: line.unitCode,
          hsnSac: null,
          quantity: line.quantity,
          unitPrice: line.unitPrice,
          discountAmount: line.discount,
          taxRate: line.taxRate,
          subtotal: line.subtotal,
          taxableAmount: line.taxable,
          taxAmount: line.tax,
          lineTotal: line.total,
          unitCost: line.product.costPrice,
          costTotal: cost,
          grossProfit: line.total - cost,
        ),
      );
    }

    final costTotal = _lines.fold(
      0.0,
      (sum, l) => sum + (l.quantity * l.product.costPrice),
    );
    final estimateSale = SaleDetail(
      saleId: 'estimate-draft',
      saleNumber:
          'EST-${DateTime.now().millisecondsSinceEpoch.toString().substring(7)}',
      saleDate: _saleDate,
      dueDate: _dueDate ?? _saleDate,
      customerId: customer?.id ?? 'walk-in',
      customerName: customer?.name ?? 'Walk-in Customer',
      customerPhone: customer?.phone,
      customerEmail: customer?.email,
      customerAddress: customer?.addressLine1,
      customerTaxNumber: customer?.gstGstin ?? customer?.taxNumber,
      status: 'estimate',
      subtotal: _subtotal,
      discountTotal: _discount,
      taxableTotal: _subtotal - _discount,
      taxTotal: _tax,
      additionalCharges: _classifiedChargeTotal,
      grandTotal: _grandTotal,
      costTotal: costTotal,
      grossProfit: _grandTotal - costTotal,
      paidAmount: 0,
      balanceDue: _grandTotal,
      items: items,
      payments: const [],
      createdAt: DateTime.now(),
      notes: _notesController.text.trim().isEmpty
          ? null
          : _notesController.text.trim(),
      gst: null,
    );

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => InvoicePreviewScreen(
          session: widget.session,
          sale: estimateSale,
          paperType: 'a4',
          documentType: 'estimate',
        ),
      ),
    );
  }

  Widget _invoiceActions() => Container(
    width: double.infinity,
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surface,
      border: Border(
        top: BorderSide(color: Theme.of(context).colorScheme.outline),
      ),
    ),
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1280),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact =
                constraints.maxWidth < 600 ||
                MediaQuery.textScalerOf(context).scale(1) > 1.3;
            final summary = Text(
              'Total ${_money(_grandTotal)} · ${_lines.length} item${_lines.length == 1 ? '' : 's'}',
              style: const TextStyle(fontWeight: FontWeight.w700),
            );
            final VoidCallback? cancel = _saving
                ? null
                : () {
                    if (widget.embedded) {
                      widget.onFinished?.call(false);
                    } else {
                      Navigator.of(context).pop();
                    }
                  };
            if (constraints.maxWidth < 400 &&
                MediaQuery.textScalerOf(context).scale(1) > 1.3) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Total ${_money(_grandTotal)}',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Cancel',
                        onPressed: cancel,
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  OutlinedButton(
                    onPressed: _saving ? null : () => _post(printAfter: false),
                    child: const Text('Just Confirm'),
                  ),
                  const SizedBox(height: 6),
                  FilledButton(
                    onPressed: _saving ? null : () => _post(printAfter: true),
                    child: Text(_saving ? 'Confirming...' : 'Print & Confirm'),
                  ),
                ],
              );
            }
            if (compact) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  summary,
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      IconButton(
                        tooltip: 'Cancel',
                        onPressed: cancel,
                        icon: const Icon(Icons.close),
                      ),
                      const SizedBox(width: 6),
                      OutlinedButton(
                        onPressed: _saving ? null : _openEstimatePreview,
                        child: const Text(
                          'Estimate',
                          textAlign: TextAlign.center,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: OutlinedButton(
                          onPressed: _saving
                              ? null
                              : () => _post(printAfter: false),
                          child: const Text(
                            'Just Confirm',
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: FilledButton(
                          onPressed: _saving
                              ? null
                              : () => _post(printAfter: true),
                          child: Text(
                            _saving ? 'Confirming...' : 'Print & Confirm',
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              );
            }
            return Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 6,
              children: [
                summary,
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  alignment: WrapAlignment.end,
                  children: [
                    OutlinedButton(
                      onPressed: cancel,
                      child: const Text('Cancel'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _saving ? null : _openEstimatePreview,
                      icon: const Icon(Icons.request_quote_outlined),
                      label: const Text('Estimate'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _saving
                          ? null
                          : () => _post(printAfter: false),
                      icon: const Icon(Icons.check_circle_outline),
                      label: const Text('Just Confirm'),
                    ),
                    FilledButton.icon(
                      onPressed: _saving ? null : () => _post(printAfter: true),
                      icon: _saving
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.print_outlined),
                      label: Text(
                        _saving ? 'Confirming...' : 'Print & Confirm',
                      ),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    ),
  );
}

class _SaleLine {
  final bool manualPrice;
  final double? quotedTax;
  final double? quotedTaxable;
  final double? quotedTotal;
  final String? invoiceDescription;
  final Map<String, dynamic>? taxOverride;
  final InventoryProduct product;

  final ProductUnitOption? unit;

  final double quantity;

  final double unitPrice;

  final double discount;

  final double taxRate;

  final bool cuttingChargeApplied;

  final String? pricingSource;
  final List<String> serialNumbers;
  final List<Map<String, dynamic>> batches;

  const _SaleLine({
    this.manualPrice = false,
    this.quotedTax,
    this.quotedTaxable,
    this.quotedTotal,
    this.invoiceDescription,
    this.taxOverride,
    required this.product,
    required this.unit,
    required this.quantity,
    required this.unitPrice,
    required this.discount,
    required this.taxRate,
    required this.cuttingChargeApplied,
    this.pricingSource,
    this.serialNumbers = const [],
    this.batches = const [],
  });

  String? get unitId {
    if (unit != null) {
      return unit!.unitId;
    }
    for (final option in product.saleUnits) {
      if (option.isBase) {
        return option.unitId;
      }
    }
    return null;
  }

  String get unitCode => unit?.code ?? product.baseUnitCode;
  double get baseQuantity => quantity * (unit?.conversionToBase ?? 1);
  double get subtotal => quantity * unitPrice;

  double get taxable => quotedTaxable ?? subtotal - discount;

  double get tax => quotedTax ?? taxable * taxRate / 100;

  double get cuttingCharge => 0;

  double get total => quotedTotal ?? taxable + tax;

  _SaleLine copyWith({
    double? unitPrice,
    String? pricingSource,
    double? taxRate,
    double? quotedTax,
    double? quotedTaxable,
    double? quotedTotal,
    bool clearTaxOverride = false,
    bool resetTax = false,
  }) => _SaleLine(
    manualPrice: manualPrice,
    quotedTax: !resetTax && unitPrice == null
        ? quotedTax ?? this.quotedTax
        : null,
    quotedTaxable: !resetTax && unitPrice == null
        ? quotedTaxable ?? this.quotedTaxable
        : null,
    quotedTotal: !resetTax && unitPrice == null
        ? quotedTotal ?? this.quotedTotal
        : null,
    invoiceDescription: invoiceDescription,
    taxOverride: clearTaxOverride ? null : taxOverride,
    product: product,
    unit: unit,
    quantity: quantity,
    unitPrice: unitPrice ?? this.unitPrice,
    discount: discount,
    taxRate: taxRate ?? this.taxRate,
    cuttingChargeApplied: cuttingChargeApplied,
    pricingSource: pricingSource ?? this.pricingSource,
    serialNumbers: serialNumbers,
    batches: batches,
  );
}

class _AddSaleItemDialog extends StatefulWidget {
  final _SaleLine? initialLine;
  final bool canEditTax;
  final bool gstApplicable;
  final List<InventoryProduct> products;
  final String tenantId;
  final String locationId;
  final DateTime saleDate;
  final String? initialVariantId;
  final String? initialUnitCode;
  final double? initialQuantity;
  final double? initialUnitPrice;

  const _AddSaleItemDialog({
    this.initialLine,
    this.canEditTax = false,
    required this.gstApplicable,
    required this.products,
    required this.tenantId,
    required this.locationId,
    required this.saleDate,
    this.initialVariantId,
    this.initialUnitCode,
    this.initialQuantity,
    this.initialUnitPrice,
  });

  @override
  State<_AddSaleItemDialog> createState() => _AddSaleItemDialogState();
}

class _AddSaleItemDialogState extends State<_AddSaleItemDialog> {
  bool _priceEdited = false;
  bool _taxEdited = false;
  String? _variantId;

  String? _unitId;
  bool _cuttingChargeApplied = false;

  final TextEditingController _quantityController = TextEditingController(
    text: '1',
  );

  final TextEditingController _priceController = TextEditingController();

  final TextEditingController _discountController = TextEditingController(
    text: '0',
  );

  final TextEditingController _taxController = TextEditingController();
  final TextEditingController _descriptionController = TextEditingController();
  final TextEditingController _serialsController = TextEditingController();
  final TrackingService _trackingService = TrackingService();
  List<Map<String, dynamic>> _serialOptions = const [];
  final Set<String> _selectedSerials = <String>{};
  bool _loadingSerials = false;
  List<Map<String, dynamic>> _batches = [];

  String? _error;
  late final Map<String, InventoryProduct> _productByVariantId;
  late final Map<String, String> _productSearchText;
  late final Map<String, List<String>> _productPrefixTokens;

  @override
  void initState() {
    super.initState();
    final byVariant = <String, InventoryProduct>{};
    final searchText = <String, String>{};
    final prefixTokens = <String, List<String>>{};

    for (final product in widget.products) {
      final name = product.productName.toLowerCase();
      final sku = product.sku.toLowerCase();
      final part = (product.partNumber ?? '').toLowerCase();
      final barcode = (product.barcode ?? '').toLowerCase();
      final codes = product.searchCodes.toLowerCase();

      byVariant[product.variantId] = product;
      searchText[product.variantId] = [
        name,
        sku,
        part,
        barcode,
        codes,
      ].join('\u0001');
      prefixTokens[product.variantId] = <String>[
        name,
        sku,
        part,
        barcode,
        ...codes.split(RegExp(r'\s+')).where((value) => value.isNotEmpty),
      ];
    }

    _productByVariantId = Map<String, InventoryProduct>.unmodifiable(byVariant);
    _productSearchText = Map<String, String>.unmodifiable(searchText);
    _productPrefixTokens = Map<String, List<String>>.unmodifiable(prefixTokens);

    _descriptionController.text = widget.initialLine?.invoiceDescription ?? "";
    final initialVariantId = widget.initialVariantId;
    if (initialVariantId != null &&
        _productByVariantId.containsKey(initialVariantId)) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        await _selectProduct(initialVariantId);
        if (!mounted) return;
        setState(() {
          if (widget.initialQuantity != null) {
            _quantityController.text = widget.initialQuantity.toString();
          }
          final requestedUnit = widget.initialUnitCode?.trim().toUpperCase();
          if (requestedUnit == _product?.baseUnitCode.toUpperCase()) {
            _unitId = null;
          }
          for (final unit in _product?.saleUnits ?? <ProductUnitOption>[]) {
            if (unit.code.toUpperCase() == requestedUnit) {
              _unitId = unit.unitId;
            }
          }
          final product = _product;
          if (product != null) {
            if (widget.initialUnitPrice != null &&
                widget.initialUnitPrice! > 0) {
              _priceController.text = widget.initialUnitPrice!.toStringAsFixed(
                2,
              );
              _priceEdited = true;
            } else {
              _priceController.text =
                  (_selectedUnit?.salePriceFor(product.sellingPrice) ??
                          product.sellingPrice)
                      .toStringAsFixed(2);
            }
          }
          final initial = widget.initialLine;
          if (initial != null) {
            _unitId = initial.unit?.unitId;
            _quantityController.text = '${initial.quantity}';
            _priceController.text = '${initial.unitPrice}';
            _discountController.text = '${initial.discount}';
            _taxController.text = widget.gstApplicable
                ? '${initial.taxOverride?['gst_rate'] ?? initial.taxRate}'
                : '0';
            _priceEdited = initial.manualPrice;
            _taxEdited = widget.gstApplicable && initial.taxOverride != null;
            _batches = initial.batches
                .map((row) => Map<String, dynamic>.from(row))
                .toList();
            _selectedSerials.addAll(initial.serialNumbers);
            _serialsController.text = initial.serialNumbers.join('\n');
          }
        });
      });
    }
  }

  Iterable<InventoryProduct> _searchProducts(String query, int limit) {
    if (query.isEmpty) return widget.products.take(limit);

    final starts = <InventoryProduct>[];
    final contains = <InventoryProduct>[];
    for (final product in widget.products) {
      final tokens =
          _productPrefixTokens[product.variantId] ?? const <String>[];
      if (tokens.any((token) => token.startsWith(query))) {
        if (starts.length < limit) starts.add(product);
      } else if ((_productSearchText[product.variantId] ?? '').contains(
        query,
      )) {
        if (contains.length < limit) contains.add(product);
      }
    }

    return <InventoryProduct>[...starts, ...contains].take(limit);
  }

  InventoryProduct? get _product {
    final id = _variantId;

    if (id == null) {
      return null;
    }

    return _productByVariantId[id];
  }

  ProductUnitOption? get _selectedUnit {
    final product = _product;
    if (product == null || _unitId == null) return null;
    for (final unit in product.saleUnits) {
      if (unit.unitId == _unitId) return unit;
    }
    return product.defaultSaleUnit;
  }

  Future<void> _selectProduct(String? value) async {
    setState(() {
      _variantId = value;
      _batches = [];
      _serialsController.clear();
      _serialOptions = const [];
      _selectedSerials.clear();
      _loadingSerials = false;

      final product = _product;
      if (product != null) {
        final unit = product.defaultSaleUnit;
        _unitId = unit?.unitId;
        _cuttingChargeApplied = false;
        _priceController.text =
            (unit?.salePriceFor(product.sellingPrice) ?? product.sellingPrice)
                .toStringAsFixed(2);
        _taxController.text = widget.gstApplicable
            ? product.taxRate.toStringAsFixed(2)
            : '0';
        _error = null;
        _loadingSerials = product.trackingMode == 'serial';
      }
    });

    final product = _product;
    if (product == null || product.trackingMode != 'serial') return;

    try {
      final rows = await _trackingService.searchSerials(
        tenantId: widget.tenantId,
        locationId: widget.locationId,
        limit: 500,
      );
      if (!mounted || _product?.variantId != product.variantId) return;
      setState(() {
        _serialOptions = rows
            .where(
              (row) =>
                  row['variant_id']?.toString() == product.variantId &&
                  row['status']?.toString() == 'in_stock',
            )
            .toList();
        _loadingSerials = false;
      });
    } catch (error) {
      if (!mounted || _product?.variantId != product.variantId) return;
      setState(() {
        _loadingSerials = false;
        _error =
            'Could not load available serials. You can still scan/type them manually. $error';
      });
    }
  }

  Future<void> _chooseBatches() async {
    final product = _product;
    final qty = double.tryParse(_quantityController.text.trim());
    if (product == null || qty == null || !qty.isFinite || qty <= 0) {
      setState(() => _error = 'Enter the sale quantity first.');
      return;
    }
    final selected = await showThqDialog<List<Map<String, dynamic>>>(
      context: context,
      builder: (_) => BatchAllocationDialog(
        tenantId: widget.tenantId,
        variantId: product.variantId,
        locationId: widget.locationId,
        baseUnit: product.baseUnitCode,
        saleDate: widget.saleDate,
        requiredQuantity: qty * (_selectedUnit?.conversionToBase ?? 1),
        initial: _batches,
      ),
    );
    if (selected != null && mounted) {
      setState(() {
        _batches = selected;
        _error = null;
      });
    }
  }

  String _stockText(InventoryProduct product) {
    if (product.itemType != 'stock') {
      return product.itemType == 'service' ? 'Service' : 'Non-stock';
    }

    return 'Stock: '
        '${product.stockQuantity.toStringAsFixed(2)} '
        '${product.baseUnitCode}';
  }

  List<String> _serialValues() {
    final values = <String>{..._selectedSerials};
    values.addAll(
      _serialsController.text
          .split(RegExp(r'[\n,;]+'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty),
    );
    return values.toList();
  }

  void _add() {
    final product = _product;

    final quantity = double.tryParse(_quantityController.text.trim());

    final price = double.tryParse(_priceController.text.trim());

    final discount = double.tryParse(_discountController.text.trim()) ?? 0;

    final tax = widget.gstApplicable
        ? double.tryParse(_taxController.text.trim()) ?? 0
        : 0.0;

    if (product == null) {
      setState(() {
        _error = 'Select a product.';
      });

      return;
    }

    if (quantity == null || !quantity.isFinite || quantity <= 0) {
      setState(() {
        _error = 'Quantity must be greater than zero.';
      });

      return;
    }

    final selectedUnit = _selectedUnit;
    if (selectedUnit != null && !selectedUnit.acceptsQuantity(quantity)) {
      setState(() {
        _error = selectedUnit.allowFractional
            ? '${selectedUnit.code} quantity must use increments of ${selectedUnit.quantityStep}.'
            : '${selectedUnit.code} only allows whole quantities in increments of ${selectedUnit.quantityStep}.';
      });
      return;
    }

    if (product.itemType == 'stock' &&
        quantity * (selectedUnit?.conversionToBase ?? 1) >
            product.stockQuantity + 0.0001) {
      setState(() {
        _error =
            'Insufficient stock. Available: '
            '${product.stockQuantity.toStringAsFixed(2)}';
      });

      return;
    }

    final baseQuantity = quantity * (selectedUnit?.conversionToBase ?? 1);
    final serialNumbers = _serialValues();
    if (product.trackingMode == 'batch') {
      final allocated = _batches.fold<double>(
        0,
        (total, batch) => total + (batch['quantity'] as num).toDouble(),
      );
      if (_batches.isEmpty || (allocated - baseQuantity).abs() > 0.000001) {
        setState(
          () => _error =
              'Choose batches totalling $baseQuantity ${product.baseUnitCode}.',
        );
        return;
      }
    }
    if (product.trackingMode == 'serial') {
      if (baseQuantity != baseQuantity.truncateToDouble()) {
        setState(
          () => _error =
              'Serial-tracked products require a whole base-unit quantity.',
        );
        return;
      }
      if (serialNumbers.length != baseQuantity.round()) {
        setState(
          () => _error =
              'Serial count must match the base quantity (${baseQuantity.toStringAsFixed(0)}).',
        );
        return;
      }
    }

    if (price == null || !price.isFinite || price < 0) {
      setState(() {
        _error = 'Enter a valid selling price.';
      });

      return;
    }

    if (discount < 0 || discount > quantity * price) {
      setState(() {
        _error = 'Invalid discount amount.';
      });

      return;
    }

    if (tax < 0 || tax > 100) {
      setState(() {
        _error = 'Tax must be between 0 and 100.';
      });

      return;
    }

    Navigator.of(context).pop(
      _SaleLine(
        product: product,
        invoiceDescription: _descriptionController.text.trim().isEmpty
            ? null
            : _descriptionController.text.trim(),
        manualPrice: _priceEdited,
        taxOverride: widget.gstApplicable && widget.canEditTax && _taxEdited
            ? {'gst_rate': tax}
            : null,

        unit: selectedUnit,

        quantity: quantity,

        unitPrice: price,

        discount: discount,

        taxRate: tax,
        cuttingChargeApplied: _cuttingChargeApplied,
        batches: List<Map<String, dynamic>>.unmodifiable(_batches),
        serialNumbers: product.trackingMode == 'serial'
            ? serialNumbers
            : const [],
      ),
    );
  }

  @override
  void dispose() {
    _quantityController.dispose();

    _priceController.dispose();

    _discountController.dispose();

    _taxController.dispose();
    _serialsController.dispose();
    _descriptionController.dispose();

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final product = _product;

    return AlertDialog(
      scrollable: true,
      title: const Text('Add Sale Item'),

      content: SizedBox(
        width: 680,

        child: Column(
          mainAxisSize: MainAxisSize.min,

          children: [
            Autocomplete<InventoryProduct>(
              displayStringForOption: (p) => '${p.productName} — ${p.sku}',
              optionsBuilder: (value) {
                final q = value.text.trim().toLowerCase();
                return _searchProducts(q, 30);
              },
              onSelected: (p) => unawaited(_selectProduct(p.variantId)),
              fieldViewBuilder: (context, controller, focusNode, onSubmitted) =>
                  TextField(
                    controller: controller,
                    focusNode: focusNode,
                    autofocus: true,
                    decoration: const InputDecoration(
                      labelText: 'Search Product',
                      hintText: 'Type name, SKU, part number or barcode',
                      prefixIcon: Icon(Icons.search),
                      border: OutlineInputBorder(),
                    ),
                  ),
            ),

            if (product != null) ...[
              const SizedBox(height: 10),

              Align(
                alignment: Alignment.centerLeft,

                child: Wrap(
                  spacing: 10,

                  children: [
                    Chip(label: Text(_stockText(product))),

                    if (product.partNumber != null)
                      Chip(label: Text('Part: ${product.partNumber}')),
                  ],
                ),
              ),
            ],

            if ((product?.saleUnits.length ?? 0) > 1) ...[
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: _unitId,
                decoration: const InputDecoration(
                  labelText: 'Sale Unit',
                  border: OutlineInputBorder(),
                ),
                items: product!.saleUnits
                    .map(
                      (u) => DropdownMenuItem(
                        value: u.unitId,
                        child: Text(
                          '${u.name} (${u.code}) • 1 = ${u.conversionToBase} ${product.baseUnitCode}',
                        ),
                      ),
                    )
                    .toList(),
                onChanged: (value) {
                  setState(() {
                    _unitId = value;
                    _cuttingChargeApplied = false;
                    final unit = _selectedUnit;
                    if (unit != null) {
                      _priceController.text = unit
                          .salePriceFor(product.sellingPrice)
                          .toStringAsFixed(2);
                    }
                  });
                },
              ),
            ],

            if ((_selectedUnit?.cuttingAllowed ?? false) &&
                (_selectedUnit?.cuttingCharge ?? 0) > 0) ...[
              const SizedBox(height: 12),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                value: _cuttingChargeApplied,
                onChanged: (value) =>
                    setState(() => _cuttingChargeApplied = value),
                title: Text(
                  'Add cutting charge ₹${(_selectedUnit?.cuttingCharge ?? 0).toStringAsFixed(2)}',
                ),
                subtitle: const Text(
                  'Optional charge added once for this line.',
                ),
              ),
            ],

            const SizedBox(height: 16),

            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _quantityController,

                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),

                    decoration: const InputDecoration(
                      labelText: 'Quantity',

                      border: OutlineInputBorder(),
                    ),
                  ),
                ),

                const SizedBox(width: 12),

                Expanded(
                  child: TextField(
                    controller: _priceController,
                    onChanged: (_) => _priceEdited = true,

                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),

                    decoration: const InputDecoration(
                      labelText: 'Selling Rate',

                      prefixText: '₹ ',

                      border: OutlineInputBorder(),
                      helperText: 'Your edited rate is kept for this invoice.',
                    ),
                  ),
                ),
              ],
            ),

            const SizedBox(height: 16),
            TextField(
              controller: _descriptionController,
              decoration: const InputDecoration(
                labelText: 'Invoice description (optional)',
                helperText:
                    'Saved on this invoice. Product master details stay available in Inventory.',
              ),
            ),
            const SizedBox(height: 16),

            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _discountController,

                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),

                    decoration: const InputDecoration(
                      labelText: 'Discount Amount',

                      prefixText: '₹ ',

                      border: OutlineInputBorder(),
                    ),
                  ),
                ),

                const SizedBox(width: 12),

                if (widget.gstApplicable)
                  Expanded(
                    child: TextField(
                      controller: _taxController,
                      readOnly: !widget.canEditTax,
                      onChanged: (_) => _taxEdited = true,

                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),

                      decoration: const InputDecoration(
                        labelText: 'Tax Rate',

                        suffixText: '%',

                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
              ],
            ),

            if (_product?.trackingMode == 'serial') ...[
              const SizedBox(height: 16),
              Align(
                alignment: Alignment.centerLeft,
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Select available serial numbers',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    if (_loadingSerials)
                      const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    if (!_loadingSerials)
                      Text(
                        '${_serialOptions.length} available',
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              if (!_loadingSerials && _serialOptions.isEmpty)
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'No selectable serials were returned. You can still scan or enter a serial manually.',
                  ),
                ),
              if (_serialOptions.isNotEmpty)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 140),
                  child: SingleChildScrollView(
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: _serialOptions.map((row) {
                        final serial = row['serial_number']?.toString() ?? '';
                        final selected = _selectedSerials.contains(serial);
                        return FilterChip(
                          label: Text(serial),
                          selected: selected,
                          onSelected: (value) => setState(() {
                            if (value) {
                              _selectedSerials.add(serial);
                            } else {
                              _selectedSerials.remove(serial);
                            }
                          }),
                        );
                      }).toList(),
                    ),
                  ),
                ),
              const SizedBox(height: 10),
              TextField(
                controller: _serialsController,
                minLines: 2,
                maxLines: 5,
                decoration: const InputDecoration(
                  labelText: 'Manual / scanned serial numbers',
                  hintText: 'Optional: scan or enter one serial per base unit',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
            if (_product?.trackingMode == 'batch') ...[
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _chooseBatches,
                icon: const Icon(Icons.layers_outlined),
                label: const Text('Choose batch / quality'),
              ),
              ..._batches.map(
                (batch) => Text(
                  '${batch['batch_number']} • ${batch['quality_label'] ?? ''}'
                  ' • ${batch['quantity']} ${_product?.baseUnitCode}'
                  ' • Rate ${batch['selling_price_base'] ?? 'standard price'}',
                ),
              ),
              const Text(
                'Selected quality rates are applied when the item is added.',
              ),
            ],

            if (_error != null) ...[
              const SizedBox(height: 14),

              Align(
                alignment: Alignment.centerLeft,

                child: Text(
                  _error!,

                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ],
          ],
        ),
      ),

      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),

          child: const Text('Cancel'),
        ),

        FilledButton(
          onPressed: _add,
          child: Text(widget.initialLine == null ? 'Add Item' : 'Save Item'),
        ),
      ],
    );
  }
}

class _SaleLineRow extends StatelessWidget {
  final int index;
  final _SaleLine line;
  final String Function(double) money;
  final VoidCallback? onDelete;
  final VoidCallback? onEdit;

  const _SaleLineRow({
    required this.index,
    required this.line,
    required this.money,
    required this.onDelete,
    this.onEdit,
  });

  String _quantity(double value) =>
      value % 1 == 0 ? value.toStringAsFixed(0) : value.toStringAsFixed(2);

  @override
  Widget build(BuildContext context) {
    Widget cell(Widget child, int flex) => Expanded(
      flex: flex,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: child,
      ),
    );

    final productDetails = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          line.product.productName,
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        Text('SKU ${line.product.sku}', style: const TextStyle(fontSize: 11)),
        if (line.invoiceDescription?.trim().isNotEmpty == true)
          Text(line.invoiceDescription!, style: const TextStyle(fontSize: 12)),
        ...line.batches.map(
          (batch) => Text(
            '${batch['batch_number']} · ${batch['quality_label'] ?? ''}'
            ' · ${batch['quantity']} ${line.product.baseUnitCode}'
            ' @ ${batch['selling_price_base'] ?? 'standard price'}',
            style: const TextStyle(fontSize: 11),
          ),
        ),
        if ((line.product.partNumber ?? '').isNotEmpty)
          Text(line.product.partNumber!, style: const TextStyle(fontSize: 11)),
        if (line.cuttingCharge > 0)
          Text(
            'Cutting ${money(line.cuttingCharge)}',
            style: const TextStyle(fontSize: 11),
          ),
      ],
    );
    final controls = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: 'Edit product details',
          onPressed: onEdit,
          icon: const Icon(Icons.edit_outlined),
        ),
        IconButton(
          tooltip: 'Remove product',
          onPressed: onDelete,
          icon: const Icon(Icons.delete_outline),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 780 ||
            MediaQuery.textScalerOf(context).scale(1) > 1.3) {
          Widget detail(String label, String value) => SizedBox(
            width: (constraints.maxWidth - 10) / 2,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 11,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                Text(
                  value,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ],
            ),
          );
          return Container(
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: Theme.of(context).colorScheme.outline,
                ),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('$index. '),
                    Expanded(child: productDetails),
                    controls,
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    detail(
                      'Qty',
                      '${_quantity(line.quantity)} ${line.unitCode}',
                    ),
                    detail('Rate', money(line.unitPrice)),
                    detail('Discount', money(line.discount)),
                    detail('GST', '${line.taxRate.toStringAsFixed(0)}%'),
                    detail('Amount', money(line.total)),
                  ],
                ),
              ],
            ),
          );
        }
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          child: Row(
            children: [
              cell(Text('$index'), 1),
              cell(
                Text(
                  line.product.sku,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                2,
              ),
              cell(
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      line.product.productName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    ...line.batches.map(
                      (batch) => Text(
                        '${batch['batch_number']} • ${batch['quality_label'] ?? ''}'
                        ' • ${batch['quantity']} ${line.product.baseUnitCode}'
                        ' @ ${batch['selling_price_base'] ?? 'standard price'}',
                        style: const TextStyle(fontSize: 11),
                      ),
                    ),
                    if ((line.product.partNumber ?? '').isNotEmpty)
                      Text(
                        line.product.partNumber!,
                        style: TextStyle(
                          fontSize: 11,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    if (line.cuttingCharge > 0)
                      Text(
                        'Cutting ${money(line.cuttingCharge)}',
                        style: TextStyle(
                          fontSize: 11,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
                4,
              ),
              cell(Text('${_quantity(line.quantity)} ${line.unitCode}'), 2),
              cell(Text(money(line.unitPrice)), 2),
              cell(Text(money(line.discount)), 2),
              cell(Text('${line.taxRate.toStringAsFixed(0)}%'), 1),
              cell(
                Text(
                  money(line.total),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                2,
              ),
              SizedBox(
                width: 44,
                child: IconButton(
                  tooltip: 'Edit product details',
                  onPressed: onEdit,
                  icon: const Icon(Icons.edit_outlined),
                ),
              ),
              SizedBox(
                width: 44,
                child: IconButton(
                  tooltip: 'Remove product',
                  onPressed: onDelete,
                  icon: const Icon(Icons.delete_outline),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SaleCard extends StatelessWidget {
  final String title;

  final Widget child;

  final Widget? trailing;

  const _SaleCard({required this.title, required this.child, this.trailing});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,

      padding: const EdgeInsets.all(14),

      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,

        borderRadius: BorderRadius.circular(18),

        border: Border.all(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),

      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,

        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final heading = Text(
                title,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              );
              if (constraints.maxWidth < 520 ||
                  MediaQuery.textScalerOf(context).scale(1) > 1.3) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    heading,
                    if (trailing != null) ...[
                      const SizedBox(height: 6),
                      Align(alignment: Alignment.centerLeft, child: trailing),
                    ],
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: heading),
                  ?trailing,
                ],
              );
            },
          ),

          const SizedBox(height: 10),

          child,
        ],
      ),
    );
  }
}

class _SaleTotalRow extends StatelessWidget {
  final String label;

  final String value;

  final bool bold;

  const _SaleTotalRow({
    required this.label,
    required this.value,
    this.bold = false,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),

      child: Row(
        children: [
          Expanded(
            child: Text(
              label,

              style: TextStyle(
                fontWeight: bold ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ),

          Text(
            value,

            style: TextStyle(
              fontSize: bold ? 17 : 14,

              fontWeight: bold ? FontWeight.bold : FontWeight.normal,
            ),
          ),
        ],
      ),
    );
  }
}

class _SalePaymentBadge extends StatelessWidget {
  final String status;

  const _SalePaymentBadge({required this.status});

  @override
  Widget build(BuildContext context) {
    Color background;
    Color foreground;

    switch (status) {
      case 'paid':
        background = Theme.of(context).colorScheme.primary;

      case 'partial':
        background = context.thqSemanticColors.warning;

      default:
        background = Theme.of(context).colorScheme.error;
    }
    foreground = background.computeLuminance() > .179
        ? Colors.black
        : Colors.white;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),

      decoration: BoxDecoration(
        color: background,

        borderRadius: BorderRadius.circular(20),
      ),

      child: Text(
        status.toUpperCase(),

        style: TextStyle(
          fontSize: 11,

          fontWeight: FontWeight.bold,

          color: foreground,
        ),
      ),
    );
  }
}
