import 'package:erp_core/erp_core.dart';
import 'package:flutter/material.dart';
import 'package:thq_ui/thq_ui.dart';

import '../models/client_session.dart';
import '../models/customer.dart';
import '../models/inventory_product.dart';
import '../services/customer_service.dart';
import '../services/commercial_pricing_service.dart';
import '../services/inventory_service.dart';
import '../services/restaurant_service.dart';
import '../services/pos_completion_service.dart';
import '../services/pos_hardware_service.dart';
import '../widgets/multi_payment_editor.dart';

class RestaurantScreen extends StatefulWidget {
  final ClientSession session;
  final String workspace;

  const RestaurantScreen({
    super.key,
    required this.session,
    this.workspace = 'operations',
  });

  @override
  State<RestaurantScreen> createState() => _RestaurantScreenState();
}

class _RestaurantScreenState extends State<RestaurantScreen> {
  final RestaurantService _restaurant = RestaurantService();
  final CommercialPricingService _commercial = CommercialPricingService();
  final InventoryService _inventory = InventoryService();
  final CustomerService _customers = CustomerService();
  final PosCompletionService _completion = PosCompletionService();
  final PosHardwareService _hardware = PosHardwareService();

  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _tables = [];
  List<Map<String, dynamic>> _orders = [];
  List<Map<String, dynamic>> _waiters = [];
  List<InventoryProduct> _products = [];
  List<Customer> _customerRows = [];

  String? _restaurantFloorFilter;
  String _restaurantOrderFilter = 'all';
  DateTime _restaurantReportFrom = DateTime.now().subtract(
    const Duration(days: 30),
  );
  DateTime _restaurantReportTo = DateTime.now();
  Future<Map<String, dynamic>>? _restaurantAnalyticsFuture;

  String? get _locationId => widget.session.device?.locationId;
  String? get _deviceId => widget.session.device?.deviceId;

  Customer? get _walkIn {
    for (final customer in _customerRows) {
      if (customer.isWalkIn) return customer;
    }
    return _customerRows.isEmpty ? null : _customerRows.first;
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final locationId = _locationId;
    final deviceId = _deviceId;
    if (locationId == null || deviceId == null) {
      setState(() {
        _loading = false;
        _error =
            'This installation is not linked to a registered POS location.';
      });
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final results = await Future.wait([
        _restaurant.tables(widget.session.business.id, locationId, deviceId),
        _restaurant.orders(widget.session.business.id, locationId, deviceId),
        _restaurant.waiters(widget.session.business.id, locationId, deviceId),
        _inventory.getProducts(
          tenantId: widget.session.business.id,
          locationId: widget.session.device?.locationId,
        ),
        _customers.getCustomers(tenantId: widget.session.business.id),
      ]);

      if (!mounted) return;

      setState(() {
        _tables = results[0] as List<Map<String, dynamic>>;
        _orders = results[1] as List<Map<String, dynamic>>;
        _waiters = results[2] as List<Map<String, dynamic>>;
        _products = (results[3] as List<InventoryProduct>)
            .where(
              (product) =>
                  product.variantStatus == 'active' &&
                  product.productStatus == 'active',
            )
            .toList();
        _customerRows = (results[4] as List<Customer>)
            .where((customer) => customer.isActive)
            .toList();
      });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _message(String text) {
    if (!mounted) return;
    ThqNotify.showSnackBar(context, SnackBar(content: Text(text)));
  }

  String _money(dynamic value) {
    final amount =
        (value as num?)?.toDouble() ?? double.tryParse('$value') ?? 0.0;
    if (widget.session.currencyCode == 'INR') {
      return '₹${amount.toStringAsFixed(2)}';
    }
    return '${widget.session.currencyCode} ${amount.toStringAsFixed(2)}';
  }

  String _restaurantProductLabel(String? variantId) {
    if (variantId == null || variantId.isEmpty) return 'Menu item';
    for (final product in _products) {
      if (product.variantId == variantId) {
        return product.productName;
      }
    }
    return 'Menu item';
  }

  Map<String, dynamic> _restaurantItemPayload(_RestaurantLine line) =>
      <String, dynamic>{
        'variant_id': line.product.variantId,
        'quantity': line.quantity,
        'unit_id': line.unit?.unitId,
        'unit_price': line.unitPrice,
        'discount_amount': 0.0,
        'tax_rate': line.product.taxRate,
        'item_note': '',
      };

  Map<String, dynamic>? _tableOrder(String tableId) {
    for (final order in _orders) {
      if (order['table_id']?.toString() == tableId &&
          !const {
            'billed',
            'cancelled',
          }.contains(order['status']?.toString())) {
        return order;
      }
    }
    return null;
  }

  Widget _restaurantDashboardStrip() {
    final locationId = _locationId;
    final deviceId = _deviceId;
    final scheme = Theme.of(context).colorScheme;

    if (locationId == null || deviceId == null) {
      return const SizedBox.shrink();
    }

    return FutureBuilder<Map<String, dynamic>>(
      future: _restaurant.dashboardSummary(
        tenantId: widget.session.business.id,
        locationId: locationId,
        deviceId: deviceId,
      ),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return Container(
            height: 58,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: scheme.surface,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          );
        }

        if (snapshot.hasError) {
          return Container(
            height: 42,
            padding: const EdgeInsets.symmetric(horizontal: 9),
            decoration: BoxDecoration(
              color: scheme.errorContainer,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.warning_amber_rounded,
                  size: 16,
                  color: scheme.onErrorContainer,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Restaurant dashboard unavailable: ${snapshot.error}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: scheme.onErrorContainer,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Retry dashboard',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => setState(() {}),
                  icon: const Icon(Icons.refresh_rounded, size: 15),
                ),
              ],
            ),
          );
        }

        final data = snapshot.data ?? const <String, dynamic>{};
        final tables = Map<String, dynamic>.from(
          data['tables'] as Map? ?? const {},
        );
        final orders = Map<String, dynamic>.from(
          data['orders'] as Map? ?? const {},
        );
        final kitchen = Map<String, dynamic>.from(
          data['kitchen'] as Map? ?? const {},
        );
        final waitlist = Map<String, dynamic>.from(
          data['waitlist'] as Map? ?? const {},
        );
        final reservations = Map<String, dynamic>.from(
          data['reservations'] as Map? ?? const {},
        );
        final sales = Map<String, dynamic>.from(
          data['sales'] as Map? ?? const {},
        );

        String count(dynamic value) =>
            ((value as num?)?.toInt() ?? int.tryParse('$value') ?? 0)
                .toString();

        Widget metric({
          required IconData icon,
          required String label,
          required String value,
          required String detail,
          bool alert = false,
        }) {
          return Container(
            height: 58,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              color: alert
                  ? scheme.errorContainer.withValues(alpha: .55)
                  : scheme.surface,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: alert ? scheme.error : scheme.outlineVariant,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: 17,
                  color: alert ? scheme.error : scheme.primary,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: scheme.onSurfaceVariant,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        value,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        }

        final overdue =
            (kitchen['overdue'] as num?)?.toInt() ??
            int.tryParse('${kitchen['overdue']}') ??
            0;

        final cards = <Widget>[
          metric(
            icon: Icons.table_restaurant_outlined,
            label: 'TABLES',
            value:
                '${count(tables['available'])} free / '
                '${count(tables['occupied'])} occupied',
            detail:
                '${count(tables['reserved'])} reserved • '
                '${count(tables['cleaning'])} cleaning',
          ),
          metric(
            icon: Icons.receipt_long_outlined,
            label: 'LIVE ORDERS',
            value:
                '${count(orders['live'])} orders • '
                '${count(orders['live_guests'])} guests',
            detail:
                '${count(orders['dine_in'])} dine-in • '
                '${count(orders['takeaway'])} takeaway • '
                '${count(orders['delivery'])} delivery',
          ),
          metric(
            icon: Icons.soup_kitchen_outlined,
            label: 'KITCHEN',
            value:
                '${count(kitchen['queued'])} queue • '
                '${count(kitchen['preparing'])} preparing',
            detail:
                '${count(kitchen['ready'])} ready • '
                '${count(kitchen['avg_prep_minutes_today'])} min avg',
            alert: overdue > 0,
          ),
          metric(
            icon: Icons.groups_2_outlined,
            label: 'WAITLIST',
            value:
                '${count(waitlist['waiting'])} waiting • '
                '${count(waitlist['notified'])} notified',
            detail:
                '${count(waitlist['waiting_guests'])} guests waiting • '
                '${count(reservations['next_24h'])} reservations / 24h',
          ),
          metric(
            icon: Icons.payments_outlined,
            label: 'TODAY',
            value: _money(sales['sales_today']),
            detail:
                '${count(sales['bills_today'])} bills • '
                'avg ${_money(sales['avg_ticket_today'])}',
          ),
        ];

        return LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth >= 980) {
              return Row(
                children: [
                  for (var i = 0; i < cards.length; i++) ...[
                    if (i > 0) const SizedBox(width: 5),
                    Expanded(child: cards[i]),
                  ],
                ],
              );
            }

            return Column(
              children: [
                Row(
                  children: [
                    Expanded(child: cards[0]),
                    const SizedBox(width: 5),
                    Expanded(child: cards[1]),
                    const SizedBox(width: 5),
                    Expanded(child: cards[2]),
                  ],
                ),
                const SizedBox(height: 5),
                Row(
                  children: [
                    Expanded(child: cards[3]),
                    const SizedBox(width: 5),
                    Expanded(child: cards[4]),
                  ],
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _addTable() async {
    if (!widget.session.hasPermission('restaurant.manage')) {
      _message('restaurant.manage permission required.');
      return;
    }
    final locationId = _locationId;
    if (locationId == null) return;

    final code = TextEditingController();
    final name = TextEditingController();
    final capacity = TextEditingController(text: '4');
    final area = TextEditingController();

    await showThqDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Add Restaurant Table'),
        content: SizedBox(
          width: 500,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: code,
                decoration: const InputDecoration(labelText: 'Table code (T1)'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: name,
                decoration: const InputDecoration(labelText: 'Display name'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: capacity,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Capacity'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: area,
                decoration: const InputDecoration(labelText: 'Area / floor'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              try {
                await _restaurant.saveTable(
                  tenantId: widget.session.business.id,
                  locationId: locationId,
                  deviceId: _deviceId!,
                  code: code.text,
                  name: name.text.trim().isEmpty ? code.text : name.text,
                  capacity: int.tryParse(capacity.text) ?? 4,
                  area: area.text,
                );
                if (dialogContext.mounted) Navigator.pop(dialogContext);
                await _load();
              } catch (error) {
                _message(error.toString());
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );

    code.dispose();
    name.dispose();
    capacity.dispose();
    area.dispose();
  }

  Future<void> _newOrder() async {
    if (!widget.session.hasPermission('restaurant.order') &&
        !widget.session.hasPermission('restaurant.manage')) {
      _message('Restaurant order permission required.');
      return;
    }

    final locationId = _locationId;
    final deviceId = _deviceId;
    if (locationId == null || deviceId == null) {
      _message('This system must be activated before restaurant ordering.');
      return;
    }

    if (_products.isEmpty) {
      _message('Add products/menu items first.');
      return;
    }

    String orderType = 'dine_in';

    final activeTables = _tables
        .where((table) => table['active'] != false)
        .toList();

    String? tableId = activeTables.isEmpty
        ? null
        : activeTables.first['id']?.toString();

    String? customerId = _walkIn?.id;
    String waiterUserId = '';
    String selectedCategory = 'All';
    String productSort = 'name';
    bool inStockOnly = false;
    bool saving = false;

    final guests = TextEditingController(text: '1');
    final orderNote = TextEditingController();
    final prep = TextEditingController(text: '15');
    final chefNote = TextEditingController();
    final deliveryAddress = TextEditingController();
    final search = TextEditingController();
    final cart = <_RestaurantLine>[];

    final categories = <String>{
      for (final product in _products)
        if ((product.categoryName ?? '').trim().isNotEmpty)
          product.categoryName!.trim(),
    }.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

    await showThqDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setLocalState) {
          final scheme = Theme.of(context).colorScheme;
          final media = MediaQuery.sizeOf(context);

          void addProduct(InventoryProduct product) {
            setLocalState(() {
              final index = cart.indexWhere(
                (line) => line.product.variantId == product.variantId,
              );
              if (index >= 0) {
                cart[index].quantity += cart[index].quantityStep;
              } else {
                cart.add(_RestaurantLine(product));
              }
            });
          }

          List<InventoryProduct> filteredProducts() {
            final query = search.text.trim().toLowerCase();

            final rows = _products.where((product) {
              final category = (product.categoryName ?? '').trim();
              final categoryMatches =
                  selectedCategory == 'All' || category == selectedCategory;
              if (!categoryMatches) return false;

              final stockMatches =
                  !inStockOnly ||
                  product.itemType != 'stock' ||
                  product.stockQuantity > 0;
              if (!stockMatches) return false;

              if (query.isEmpty) return true;

              return product.productName.toLowerCase().contains(query) ||
                  product.variantName.toLowerCase().contains(query) ||
                  product.sku.toLowerCase().contains(query) ||
                  (product.barcode ?? '').toLowerCase().contains(query) ||
                  (product.partNumber ?? '').toLowerCase().contains(query) ||
                  (product.brandName ?? '').toLowerCase().contains(query) ||
                  product.searchCodes.toLowerCase().contains(query);
            }).toList();

            rows.sort((a, b) {
              if (productSort == 'price_low') {
                final ap =
                    a.defaultSaleUnit?.salePriceFor(a.sellingPrice) ??
                    a.sellingPrice;
                final bp =
                    b.defaultSaleUnit?.salePriceFor(b.sellingPrice) ??
                    b.sellingPrice;
                return ap.compareTo(bp);
              }
              if (productSort == 'price_high') {
                final ap =
                    a.defaultSaleUnit?.salePriceFor(a.sellingPrice) ??
                    a.sellingPrice;
                final bp =
                    b.defaultSaleUnit?.salePriceFor(b.sellingPrice) ??
                    b.sellingPrice;
                return bp.compareTo(ap);
              }
              return a.productName.toLowerCase().compareTo(
                b.productName.toLowerCase(),
              );
            });

            return rows;
          }

          double lineNet(_RestaurantLine line) {
            return line.quantity * line.unitPrice;
          }

          double lineTax(_RestaurantLine line) {
            return lineNet(line) * line.product.taxRate / 100.0;
          }

          double subtotal() {
            return cart.fold<double>(0, (sum, line) => sum + lineNet(line));
          }

          double taxTotal() {
            return cart.fold<double>(0, (sum, line) => sum + lineTax(line));
          }

          double orderTotal() => subtotal() + taxTotal();

          String quantityText(double value) {
            if ((value - value.roundToDouble()).abs() < 0.000001) {
              return value.toStringAsFixed(0);
            }
            return value.toStringAsFixed(2);
          }

          Widget fieldBox({required double width, required Widget child}) {
            return SizedBox(width: width, child: child);
          }

          Widget buildSetupBar() {
            return Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  fieldBox(
                    width: 180,
                    child: DropdownButtonFormField<String>(
                      initialValue: orderType,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Order type',
                        isDense: true,
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: 'dine_in',
                          child: Text('Dine In'),
                        ),
                        DropdownMenuItem(
                          value: 'takeaway',
                          child: Text('Take Away'),
                        ),
                        DropdownMenuItem(
                          value: 'delivery',
                          child: Text('Delivery'),
                        ),
                      ],
                      onChanged: (value) {
                        if (value != null) {
                          setLocalState(() => orderType = value);
                        }
                      },
                    ),
                  ),
                  if (orderType == 'dine_in')
                    fieldBox(
                      width: 220,
                      child: DropdownButtonFormField<String?>(
                        initialValue: tableId,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Table',
                          isDense: true,
                        ),
                        items: activeTables
                            .map(
                              (table) => DropdownMenuItem<String?>(
                                value: table['id']?.toString(),
                                child: Text(
                                  '${table['table_code'] ?? ''} - '
                                  '${table['name'] ?? ''}',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            )
                            .toList(),
                        onChanged: (value) =>
                            setLocalState(() => tableId = value),
                      ),
                    ),
                  fieldBox(
                    width: 240,
                    child: DropdownButtonFormField<String?>(
                      initialValue: customerId,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Customer',
                        isDense: true,
                      ),
                      items: _customerRows
                          .map(
                            (customer) => DropdownMenuItem<String?>(
                              value: customer.id,
                              child: Text(
                                customer.isWalkIn
                                    ? '${customer.name} (Default)'
                                    : customer.name,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (value) =>
                          setLocalState(() => customerId = value),
                    ),
                  ),
                  if (orderType == 'dine_in')
                    fieldBox(
                      width: 105,
                      child: TextField(
                        controller: guests,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Guests',
                          isDense: true,
                        ),
                      ),
                    ),
                  fieldBox(
                    width: 210,
                    child: DropdownButtonFormField<String>(
                      initialValue: waiterUserId,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Waiter / server',
                        isDense: true,
                      ),
                      items: [
                        const DropdownMenuItem(
                          value: '',
                          child: Text('Unassigned'),
                        ),
                        ..._waiters.map(
                          (waiter) => DropdownMenuItem<String>(
                            value: waiter['user_id']?.toString() ?? '',
                            child: Text(
                              waiter['display_name']?.toString() ??
                                  waiter['user_id']?.toString() ??
                                  'Staff',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                      onChanged: (value) =>
                          setLocalState(() => waiterUserId = value ?? ''),
                    ),
                  ),
                  fieldBox(
                    width: 115,
                    child: TextField(
                      controller: prep,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Prep min',
                        isDense: true,
                      ),
                    ),
                  ),
                  fieldBox(
                    width: 260,
                    child: TextField(
                      controller: orderNote,
                      decoration: const InputDecoration(
                        labelText: 'Order / guest note',
                        isDense: true,
                      ),
                    ),
                  ),
                  fieldBox(
                    width: 260,
                    child: TextField(
                      controller: chefNote,
                      decoration: const InputDecoration(
                        labelText: 'Chef / kitchen note',
                        isDense: true,
                      ),
                    ),
                  ),
                  if (orderType == 'delivery')
                    fieldBox(
                      width: 360,
                      child: TextField(
                        controller: deliveryAddress,
                        decoration: const InputDecoration(
                          labelText: 'Delivery address',
                          isDense: true,
                        ),
                      ),
                    ),
                ],
              ),
            );
          }

          Widget buildProductBrowser() {
            final products = filteredProducts();

            return Container(
              decoration: BoxDecoration(
                color: scheme.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 10, 10, 7),
                    child: TextField(
                      controller: search,
                      autofocus: true,
                      onChanged: (_) => setLocalState(() {}),
                      onSubmitted: (_) {
                        if (products.length == 1) {
                          addProduct(products.first);
                          search.clear();
                          setLocalState(() {});
                        }
                      },
                      decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.search_rounded),
                        hintText:
                            'Product, SKU, barcode, part number or code...',
                        suffixIcon: search.text.isEmpty
                            ? null
                            : IconButton(
                                tooltip: 'Clear search',
                                onPressed: () {
                                  search.clear();
                                  setLocalState(() {});
                                },
                                icon: const Icon(Icons.close_rounded),
                              ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            initialValue: selectedCategory,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Category',
                              isDense: true,
                            ),
                            items: [
                              const DropdownMenuItem(
                                value: 'All',
                                child: Text('All'),
                              ),
                              ...categories.map(
                                (category) => DropdownMenuItem(
                                  value: category,
                                  child: Text(
                                    category,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                            ],
                            onChanged: (value) {
                              if (value != null) {
                                setLocalState(() => selectedCategory = value);
                              }
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            initialValue: productSort,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Sort',
                              isDense: true,
                            ),
                            items: const [
                              DropdownMenuItem(
                                value: 'name',
                                child: Text('Name A-Z'),
                              ),
                              DropdownMenuItem(
                                value: 'price_low',
                                child: Text('Price low-high'),
                              ),
                              DropdownMenuItem(
                                value: 'price_high',
                                child: Text('Price high-low'),
                              ),
                            ],
                            onChanged: (value) {
                              if (value != null) {
                                setLocalState(() => productSort = value);
                              }
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilterChip(
                          selected: inStockOnly,
                          label: const Text('In stock'),
                          avatar: const Icon(
                            Icons.inventory_2_outlined,
                            size: 15,
                          ),
                          onSelected: (value) =>
                              setLocalState(() => inStockOnly = value),
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, color: scheme.outlineVariant),
                  Expanded(
                    child: products.isEmpty
                        ? Center(
                            child: Text(
                              'No matching products.',
                              style: TextStyle(
                                color: scheme.onSurfaceVariant,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          )
                        : LayoutBuilder(
                            builder: (context, constraints) {
                              final columns = constraints.maxWidth >= 900
                                  ? 4
                                  : constraints.maxWidth >= 650
                                  ? 3
                                  : constraints.maxWidth >= 420
                                  ? 2
                                  : 1;

                              return GridView.builder(
                                padding: const EdgeInsets.all(8),
                                itemCount: products.length,
                                gridDelegate:
                                    SliverGridDelegateWithFixedCrossAxisCount(
                                      crossAxisCount: columns,
                                      mainAxisSpacing: 8,
                                      crossAxisSpacing: 8,
                                      childAspectRatio: 1.45,
                                    ),
                                itemBuilder: (context, index) {
                                  final product = products[index];
                                  final price =
                                      product.defaultSaleUnit?.salePriceFor(
                                        product.sellingPrice,
                                      ) ??
                                      product.sellingPrice;
                                  final stockBlocked =
                                      product.itemType == 'stock' &&
                                      product.stockQuantity <= 0;
                                  final category = (product.categoryName ?? '')
                                      .trim();

                                  return Material(
                                    color: stockBlocked
                                        ? scheme.surfaceContainerHighest
                                              .withValues(alpha: .45)
                                        : scheme.surface,
                                    borderRadius: BorderRadius.circular(10),
                                    child: InkWell(
                                      onTap: stockBlocked
                                          ? null
                                          : () => addProduct(product),
                                      borderRadius: BorderRadius.circular(10),
                                      child: Container(
                                        padding: const EdgeInsets.all(9),
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(
                                            10,
                                          ),
                                          border: Border.all(
                                            color: stockBlocked
                                                ? scheme.error.withValues(
                                                    alpha: .35,
                                                  )
                                                : scheme.outlineVariant,
                                          ),
                                        ),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              children: [
                                                Expanded(
                                                  child: Text(
                                                    category.isEmpty
                                                        ? 'Product'
                                                        : category,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontSize: 11,
                                                      color: scheme
                                                          .onSurfaceVariant,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                    ),
                                                  ),
                                                ),
                                                Text(
                                                  product.itemType == 'stock'
                                                      ? '${quantityText(product.stockQuantity)} ${product.baseUnitCode}'
                                                      : 'SERVICE',
                                                  maxLines: 1,
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w600,
                                                    color: stockBlocked
                                                        ? scheme.error
                                                        : scheme.primary,
                                                  ),
                                                ),
                                              ],
                                            ),
                                            const SizedBox(height: 5),
                                            Expanded(
                                              child: Text(
                                                product.productName,
                                                maxLines: 3,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  color: scheme.onSurface,
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ),
                                            Text(
                                              'SKU ${product.sku}',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: scheme.onSurfaceVariant,
                                                fontSize: 11,
                                              ),
                                            ),
                                            const SizedBox(height: 4),
                                            Row(
                                              children: [
                                                Expanded(
                                                  child: Text(
                                                    _money(price),
                                                    style: TextStyle(
                                                      color: scheme.onSurface,
                                                      fontSize: 12.5,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                    ),
                                                  ),
                                                ),
                                                Container(
                                                  width: 28,
                                                  height: 28,
                                                  decoration: BoxDecoration(
                                                    color: stockBlocked
                                                        ? scheme
                                                              .surfaceContainerHighest
                                                        : scheme.primary,
                                                    shape: BoxShape.circle,
                                                  ),
                                                  child: Icon(
                                                    stockBlocked
                                                        ? Icons.block
                                                        : Icons.add_rounded,
                                                    size: 18,
                                                    color: stockBlocked
                                                        ? scheme.error
                                                        : scheme.onPrimary,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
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

          Widget buildCart() {
            return Container(
              decoration: BoxDecoration(
                color: scheme.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: Column(
                children: [
                  Container(
                    height: 48,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerLowest,
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(12),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.shopping_basket_outlined,
                          size: 18,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            'Order Cart | ${cart.length} item(s)',
                            style: TextStyle(
                              color: scheme.onSurface,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (cart.isNotEmpty)
                          TextButton(
                            onPressed: () => setLocalState(() => cart.clear()),
                            child: const Text('Clear'),
                          ),
                      ],
                    ),
                  ),
                  Divider(height: 1, color: scheme.outlineVariant),
                  Expanded(
                    child: cart.isEmpty
                        ? Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.shopping_basket_outlined,
                                  size: 42,
                                  color: scheme.outlineVariant,
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  'Search or tap a product',
                                  style: TextStyle(
                                    color: scheme.onSurfaceVariant,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.all(8),
                            itemCount: cart.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: 7),
                            itemBuilder: (context, index) {
                              final line = cart[index];
                              final lineTotal = lineNet(line) + lineTax(line);

                              return Container(
                                padding: const EdgeInsets.all(9),
                                decoration: BoxDecoration(
                                  color: scheme.surfaceContainerLowest,
                                  borderRadius: BorderRadius.circular(9),
                                  border: Border.all(
                                    color: scheme.outlineVariant,
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                line.product.productName,
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  color: scheme.onSurface,
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                              Text(
                                                '${line.product.sku} | '
                                                'Tax ${line.product.taxRate.toStringAsFixed(0)}%',
                                                style: TextStyle(
                                                  color:
                                                      scheme.onSurfaceVariant,
                                                  fontSize: 11,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        IconButton(
                                          tooltip: 'Remove item',
                                          visualDensity: VisualDensity.compact,
                                          onPressed: () => setLocalState(
                                            () => cart.removeAt(index),
                                          ),
                                          icon: Icon(
                                            Icons.close_rounded,
                                            size: 16,
                                            color: scheme.error,
                                          ),
                                        ),
                                      ],
                                    ),
                                    if (line.product.saleUnits.length > 1) ...[
                                      const SizedBox(height: 5),
                                      DropdownButtonFormField<
                                        ProductUnitOption
                                      >(
                                        initialValue: line.unit,
                                        isExpanded: true,
                                        decoration: const InputDecoration(
                                          labelText: 'Unit',
                                          isDense: true,
                                        ),
                                        items: line.product.saleUnits
                                            .map(
                                              (unit) => DropdownMenuItem(
                                                value: unit,
                                                child: Text(
                                                  '${unit.code} | '
                                                  '${_money(unit.salePriceFor(line.product.sellingPrice))}',
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                ),
                                              ),
                                            )
                                            .toList(),
                                        onChanged: (unit) {
                                          if (unit == null) return;
                                          setLocalState(() {
                                            line.unit = unit;
                                            line.quantity =
                                                unit.quantityStep > 0
                                                ? unit.quantityStep
                                                : 1;
                                          });
                                        },
                                      ),
                                    ],
                                    const SizedBox(height: 7),
                                    Row(
                                      children: [
                                        IconButton.filledTonal(
                                          tooltip: 'Decrease quantity',
                                          visualDensity: VisualDensity.compact,
                                          onPressed: () {
                                            setLocalState(() {
                                              line.quantity -=
                                                  line.quantityStep;
                                              if (line.quantity <= 0) {
                                                cart.removeAt(index);
                                              }
                                            });
                                          },
                                          icon: const Icon(
                                            Icons.remove_rounded,
                                            size: 16,
                                          ),
                                        ),
                                        SizedBox(
                                          width: 48,
                                          child: Text(
                                            quantityText(line.quantity),
                                            textAlign: TextAlign.center,
                                            style: TextStyle(
                                              color: scheme.onSurface,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                        IconButton.filled(
                                          tooltip: 'Increase quantity',
                                          visualDensity: VisualDensity.compact,
                                          onPressed: () => setLocalState(
                                            () => line.quantity +=
                                                line.quantityStep,
                                          ),
                                          icon: const Icon(
                                            Icons.add_rounded,
                                            size: 16,
                                          ),
                                        ),
                                        const Spacer(),
                                        Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.end,
                                          children: [
                                            Text(
                                              _money(
                                                line.quantity * line.unitPrice,
                                              ),
                                              style: TextStyle(
                                                color: scheme.onSurfaceVariant,
                                                fontSize: 11,
                                              ),
                                            ),
                                            Text(
                                              _money(lineTotal),
                                              style: TextStyle(
                                                color: scheme.onSurface,
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                  ),
                  Divider(height: 1, color: scheme.outlineVariant),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 9, 12, 12),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Text(
                              'Subtotal',
                              style: TextStyle(color: scheme.onSurfaceVariant),
                            ),
                            const Spacer(),
                            Text(
                              _money(subtotal()),
                              style: TextStyle(
                                color: scheme.onSurface,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Text(
                              'Tax',
                              style: TextStyle(color: scheme.onSurfaceVariant),
                            ),
                            const Spacer(),
                            Text(
                              _money(taxTotal()),
                              style: TextStyle(
                                color: scheme.onSurface,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                        const Divider(height: 16),
                        Row(
                          children: [
                            Text(
                              'Total',
                              style: TextStyle(
                                color: scheme.onSurface,
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const Spacer(),
                            Text(
                              _money(orderTotal()),
                              style: TextStyle(
                                color: scheme.onSurface,
                                fontSize: 18,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          width: double.infinity,
                          height: 44,
                          child: FilledButton.icon(
                            onPressed: saving || cart.isEmpty
                                ? null
                                : () async {
                                    if (orderType == 'dine_in' &&
                                        (tableId == null || tableId!.isEmpty)) {
                                      ThqNotify.showSnackBar(
                                        dialogContext,
                                        const SnackBar(
                                          content: Text(
                                            'Choose a table for dine-in.',
                                          ),
                                        ),
                                      );
                                      return;
                                    }

                                    setLocalState(() => saving = true);

                                    try {
                                      final result = await _restaurant
                                          .createOrder(
                                            tenantId:
                                                widget.session.business.id,
                                            locationId: locationId,
                                            deviceId: deviceId,
                                            orderType: orderType,
                                            tableId: orderType == 'dine_in'
                                                ? tableId
                                                : null,
                                            customerId: customerId,
                                            preparationMinutes:
                                                int.tryParse(prep.text) ?? 15,
                                            chefNote: chefNote.text,
                                            deliveryAddress:
                                                deliveryAddress.text,
                                            guestCount:
                                                (int.tryParse(
                                                          guests.text.trim(),
                                                        ) ??
                                                        1)
                                                    .clamp(1, 999),
                                            waiterUserId: waiterUserId.isEmpty
                                                ? null
                                                : waiterUserId,
                                            orderNote: orderNote.text,
                                            items: cart
                                                .map(_restaurantItemPayload)
                                                .toList(),
                                          );

                                      final kot = await _restaurant.sendKot(
                                        widget.session.business.id,
                                        result['order_id'].toString(),
                                        deviceId,
                                        chefNote.text,
                                      );

                                      String? kotPrintWarning;

                                      if (kot['kot_created'] == true) {
                                        try {
                                          final profiles = await _completion
                                              .printerProfiles(
                                                tenantId:
                                                    widget.session.business.id,
                                                deviceId: deviceId,
                                              );

                                          final kotProfiles = profiles
                                              .where(
                                                (row) =>
                                                    row['purpose']
                                                            ?.toString() ==
                                                        'kot' &&
                                                    row['active'] != false &&
                                                    row['auto_print'] == true,
                                              )
                                              .toList();

                                          String? tableName;
                                          if (orderType == 'dine_in' &&
                                              tableId != null) {
                                            for (final table in activeTables) {
                                              if (table['id']?.toString() ==
                                                  tableId) {
                                                tableName =
                                                    '${table['table_code'] ?? ''} '
                                                            '${table['name'] ?? ''}'
                                                        .trim();
                                                break;
                                              }
                                            }
                                          }

                                          final kotItems =
                                              (kot['items'] as List? ??
                                                      const [])
                                                  .map(
                                                    (raw) =>
                                                        Map<
                                                          String,
                                                          dynamic
                                                        >.from(raw as Map),
                                                  )
                                                  .map(
                                                    (item) => <String, dynamic>{
                                                      'name':
                                                          item['product_name']
                                                              ?.toString() ??
                                                          item['variant_name']
                                                              ?.toString() ??
                                                          item['sku']
                                                              ?.toString() ??
                                                          'Item',
                                                      'quantity':
                                                          item['quantity'] ?? 1,
                                                    },
                                                  )
                                                  .toList();

                                          await _hardware.printKot(
                                            profiles: kotProfiles,
                                            orderNumber:
                                                kot['kot_number']?.toString() ??
                                                result['order_number']
                                                    ?.toString() ??
                                                result['order_id'].toString(),
                                            orderType: orderType,
                                            tableName: tableName,
                                            prepMinutes:
                                                int.tryParse(prep.text) ?? 15,
                                            chefNote: chefNote.text,
                                            items: kotItems.isEmpty
                                                ? cart
                                                      .map(
                                                        (line) =>
                                                            <String, dynamic>{
                                                              'name': line
                                                                  .product
                                                                  .productName,
                                                              'quantity':
                                                                  line.quantity,
                                                            },
                                                      )
                                                      .toList()
                                                : kotItems,
                                          );
                                        } catch (error) {
                                          kotPrintWarning = error.toString();
                                        }
                                      }

                                      if (!dialogContext.mounted) return;
                                      Navigator.pop(dialogContext);

                                      if (kotPrintWarning == null) {
                                        _message(
                                          '${result['order_number']} sent to kitchen.',
                                        );
                                      } else {
                                        _message(
                                          '${result['order_number']} saved and KOT queued. '
                                          'Printer: $kotPrintWarning',
                                        );
                                      }

                                      await _load();
                                    } catch (error) {
                                      if (dialogContext.mounted) {
                                        ThqNotify.showSnackBar(
                                          dialogContext,
                                          SnackBar(
                                            content: Text(error.toString()),
                                          ),
                                        );
                                        setLocalState(() => saving = false);
                                      }
                                    }
                                  },
                            icon: saving
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.soup_kitchen_outlined),
                            label: Text(
                              saving ? 'Placing Order...' : 'Place Order + KOT',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          }

          final dialogWidth = (media.width * .94)
              .clamp(840.0, 1360.0)
              .toDouble();
          final dialogHeight = (media.height * .90)
              .clamp(620.0, 900.0)
              .toDouble();

          return Dialog(
            insetPadding: const EdgeInsets.all(18),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              width: dialogWidth,
              height: dialogHeight,
              child: Column(
                children: [
                  Container(
                    height: 58,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    decoration: BoxDecoration(
                      color: scheme.surface,
                      border: Border(
                        bottom: BorderSide(color: scheme.outlineVariant),
                      ),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 4,
                          height: 28,
                          decoration: BoxDecoration(
                            color: scheme.primary,
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Restaurant POS Order Entry',
                                style: TextStyle(
                                  color: scheme.onSurface,
                                  fontSize: 17,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                'Select products like normal POS billing, then send the confirmed order to the kitchen.',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: scheme.onSurfaceVariant,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Close',
                          onPressed: saving
                              ? null
                              : () => Navigator.pop(dialogContext),
                          icon: const Icon(Icons.close_rounded),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 9, 10, 8),
                    child: buildSetupBar(),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          if (constraints.maxWidth >= 980) {
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(
                                  flex: 64,
                                  child: buildProductBrowser(),
                                ),
                                const SizedBox(width: 8),
                                Expanded(flex: 36, child: buildCart()),
                              ],
                            );
                          }

                          return Column(
                            children: [
                              Expanded(flex: 58, child: buildProductBrowser()),
                              const SizedBox(height: 8),
                              Expanded(flex: 42, child: buildCart()),
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    guests.dispose();
    orderNote.dispose();
    prep.dispose();
    chefNote.dispose();
    deliveryAddress.dispose();
    search.dispose();
  }

  Future<void> _editOrder(Map<String, dynamic> order) async {
    if (!widget.session.hasPermission('restaurant.order') &&
        !widget.session.hasPermission('restaurant.manage')) {
      _message('Restaurant order permission required.');
      return;
    }

    final deviceId = _deviceId;
    if (deviceId == null) {
      _message('This system is not registered.');
      return;
    }

    try {
      final detail = await _restaurant.detail(
        widget.session.business.id,
        order['id'].toString(),
        deviceId,
      );
      if (!mounted) return;

      final orderMap = Map<String, dynamic>.from(detail['order'] as Map);
      final currentTableId = orderMap['table_id']?.toString();
      final availableTables = _tables.where((table) {
        if (table['active'] == false) return false;
        final id = table['id']?.toString() ?? '';
        final liveOrder = _tableOrder(id);
        return liveOrder == null || id == currentTableId;
      }).toList();

      String? tableId = currentTableId;
      String? customerId = orderMap['customer_id']?.toString();
      String waiterUserId = orderMap['waiter_user_id']?.toString() ?? '';
      final guests = TextEditingController(
        text: '${orderMap['guest_count'] ?? 1}',
      );
      final orderNote = TextEditingController(
        text: orderMap['order_note']?.toString() ?? '',
      );
      final chefNote = TextEditingController(
        text: orderMap['chef_note']?.toString() ?? '',
      );
      final deliveryAddress = TextEditingController(
        text: orderMap['delivery_address']?.toString() ?? '',
      );

      final saved = await showThqDialog<bool>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setLocalState) => AlertDialog(
            title: Text(
              'Edit ${orderMap['order_number'] ?? 'Restaurant Order'}',
            ),
            content: SizedBox(
              width: 720,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      if (orderMap['order_type']?.toString() == 'dine_in')
                        Expanded(
                          child: DropdownButtonFormField<String?>(
                            initialValue: tableId,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Table',
                            ),
                            items: availableTables
                                .map(
                                  (table) => DropdownMenuItem<String?>(
                                    value: table['id']?.toString(),
                                    child: Text(
                                      '${table['table_code']} • ${table['name']}',
                                    ),
                                  ),
                                )
                                .toList(),
                            onChanged: (value) =>
                                setLocalState(() => tableId = value),
                          ),
                        ),
                      if (orderMap['order_type']?.toString() == 'dine_in')
                        const SizedBox(width: 8),
                      Expanded(
                        child: DropdownButtonFormField<String?>(
                          initialValue: customerId,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Customer',
                          ),
                          items: _customerRows
                              .map(
                                (customer) => DropdownMenuItem<String?>(
                                  value: customer.id,
                                  child: Text(customer.name),
                                ),
                              )
                              .toList(),
                          onChanged: (value) =>
                              setLocalState(() => customerId = value),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      SizedBox(
                        width: 120,
                        child: TextField(
                          controller: guests,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Guests',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          initialValue: waiterUserId,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Waiter / server',
                          ),
                          items: [
                            const DropdownMenuItem(
                              value: '',
                              child: Text('Unassigned'),
                            ),
                            ..._waiters.map(
                              (waiter) => DropdownMenuItem<String>(
                                value: waiter['user_id']?.toString() ?? '',
                                child: Text(
                                  waiter['display_name']?.toString() ??
                                      waiter['user_id']?.toString() ??
                                      'Staff',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          ],
                          onChanged: (value) =>
                              setLocalState(() => waiterUserId = value ?? ''),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: orderNote,
                    decoration: const InputDecoration(
                      labelText: 'Order / guest note',
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: chefNote,
                    decoration: const InputDecoration(
                      labelText: 'Chef / kitchen note',
                    ),
                  ),
                  if (orderMap['order_type']?.toString() == 'delivery') ...[
                    const SizedBox(height: 8),
                    TextField(
                      controller: deliveryAddress,
                      decoration: const InputDecoration(
                        labelText: 'Delivery address',
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              FilledButton.icon(
                onPressed: () async {
                  final guestCount = int.tryParse(guests.text.trim()) ?? 1;
                  if (guestCount < 1 || guestCount > 999) {
                    ThqNotify.showSnackBar(
                      dialogContext,
                      const SnackBar(
                        content: Text('Guest count must be between 1 and 999.'),
                      ),
                    );
                    return;
                  }

                  try {
                    await _restaurant.updateOrder(
                      tenantId: widget.session.business.id,
                      orderId: order['id'].toString(),
                      deviceId: deviceId,
                      tableId: tableId,
                      customerId: customerId,
                      guestCount: guestCount,
                      waiterUserId: waiterUserId.isEmpty ? null : waiterUserId,
                      orderNote: orderNote.text,
                      chefNote: chefNote.text,
                      deliveryAddress: deliveryAddress.text,
                    );
                    if (dialogContext.mounted) {
                      Navigator.pop(dialogContext, true);
                    }
                  } catch (error) {
                    if (!dialogContext.mounted) return;
                    ThqNotify.showSnackBar(
                      dialogContext,
                      SnackBar(content: Text(error.toString())),
                    );
                  }
                },
                icon: const Icon(Icons.save_outlined),
                label: const Text('Save Changes'),
              ),
            ],
          ),
        ),
      );

      guests.dispose();
      orderNote.dispose();
      chefNote.dispose();
      deliveryAddress.dispose();

      if (saved == true) {
        _message('Restaurant order updated.');
        await _load();
      }
    } catch (error) {
      _message(error.toString());
    }
  }

  Future<void> _addItemsToOrder(Map<String, dynamic> order) async {
    if (!widget.session.hasPermission('restaurant.order') &&
        !widget.session.hasPermission('restaurant.manage')) {
      _message('Restaurant order permission required.');
      return;
    }

    final deviceId = _deviceId;
    if (deviceId == null) {
      _message('This system is not registered.');
      return;
    }
    if (_products.isEmpty) {
      _message('Add products/menu items first.');
      return;
    }

    final search = TextEditingController();
    final cart = <_RestaurantLine>[];

    final added = await showThqDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setLocalState) {
          final query = search.text.trim().toLowerCase();
          final filtered = _products
              .where(
                (product) =>
                    query.isEmpty ||
                    product.productName.toLowerCase().contains(query) ||
                    product.sku.toLowerCase().contains(query) ||
                    (product.barcode ?? '').toLowerCase().contains(query),
              )
              .take(30)
              .toList();

          return AlertDialog(
            title: Text(
              'Add Items • ${order['order_number'] ?? 'Restaurant Order'}',
            ),
            content: SizedBox(
              width: 760,
              height: 520,
              child: Column(
                children: [
                  TextField(
                    controller: search,
                    autofocus: true,
                    onChanged: (_) => setLocalState(() {}),
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      labelText: 'Search menu / SKU / barcode',
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 120,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      children: filtered
                          .map(
                            (product) => Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: ActionChip(
                                label: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 180,
                                  ),
                                  child: Text(
                                    '${product.productName}\n'
                                    '${_money(product.defaultSaleUnit?.salePriceFor(product.sellingPrice) ?? product.sellingPrice)}',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                onPressed: () {
                                  setLocalState(() {
                                    final index = cart.indexWhere(
                                      (line) =>
                                          line.product.variantId ==
                                          product.variantId,
                                    );
                                    if (index >= 0) {
                                      cart[index].quantity +=
                                          cart[index].quantityStep;
                                    } else {
                                      cart.add(_RestaurantLine(product));
                                    }
                                  });
                                },
                              ),
                            ),
                          )
                          .toList(),
                    ),
                  ),
                  const Divider(),
                  Expanded(
                    child: cart.isEmpty
                        ? const Center(child: Text('Choose items to add'))
                        : ListView.separated(
                            itemCount: cart.length,
                            separatorBuilder: (_, _) => const Divider(),
                            itemBuilder: (context, index) {
                              final line = cart[index];
                              return Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      line.product.productName,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  if (line.product.saleUnits.length > 1)
                                    SizedBox(
                                      width: 150,
                                      child: DropdownButton<ProductUnitOption>(
                                        value: line.unit,
                                        isExpanded: true,
                                        items: line.product.saleUnits
                                            .map(
                                              (unit) => DropdownMenuItem(
                                                value: unit,
                                                child: Text(unit.code),
                                              ),
                                            )
                                            .toList(),
                                        onChanged: (unit) {
                                          if (unit == null) return;
                                          setLocalState(() {
                                            line.unit = unit;
                                            line.quantity =
                                                unit.quantityStep > 0
                                                ? unit.quantityStep
                                                : 1;
                                          });
                                        },
                                      ),
                                    ),
                                  IconButton(
                                    onPressed: () {
                                      setLocalState(() {
                                        line.quantity -= line.quantityStep;
                                        if (line.quantity <= 0) {
                                          cart.removeAt(index);
                                        }
                                      });
                                    },
                                    icon: const Icon(
                                      Icons.remove_circle_outline,
                                    ),
                                  ),
                                  Text(line.quantity.toStringAsFixed(0)),
                                  IconButton(
                                    onPressed: () => setLocalState(
                                      () => line.quantity += line.quantityStep,
                                    ),
                                    icon: const Icon(Icons.add_circle_outline),
                                  ),
                                  SizedBox(
                                    width: 110,
                                    child: Text(
                                      _money(line.quantity * line.unitPrice),
                                      textAlign: TextAlign.end,
                                    ),
                                  ),
                                ],
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              FilledButton.icon(
                onPressed: cart.isEmpty
                    ? null
                    : () async {
                        try {
                          await _restaurant.addItems(
                            tenantId: widget.session.business.id,
                            orderId: order['id'].toString(),
                            deviceId: deviceId,
                            items: cart.map(_restaurantItemPayload).toList(),
                          );
                          if (dialogContext.mounted) {
                            Navigator.pop(dialogContext, true);
                          }
                        } catch (error) {
                          if (!dialogContext.mounted) return;
                          ThqNotify.showSnackBar(
                            dialogContext,
                            SnackBar(content: Text(error.toString())),
                          );
                        }
                      },
                icon: const Icon(Icons.add_shopping_cart_outlined),
                label: const Text('Add to Order'),
              ),
            ],
          );
        },
      ),
    );

    search.dispose();

    if (added == true) {
      String? kotWarning;
      String? kotNumber;
      var kotCreated = false;

      try {
        final kot = await _restaurant.sendKot(
          widget.session.business.id,
          order['id'].toString(),
          deviceId,
          '',
        );

        kotCreated =
            kot['kot_created'] == true ||
            kot['kot_id']?.toString().isNotEmpty == true;
        kotNumber = kot['kot_number']?.toString();

        if (kotCreated) {
          final profiles = await _completion.printerProfiles(
            tenantId: widget.session.business.id,
            deviceId: deviceId,
          );
          final kotProfiles = profiles
              .where(
                (row) =>
                    row['purpose']?.toString() == 'kot' &&
                    row['active'] != false &&
                    row['auto_print'] == true,
              )
              .toList();

          final deltaItems = (kot['items'] as List? ?? const [])
              .map((raw) => Map<String, dynamic>.from(raw as Map))
              .map(
                (item) => <String, dynamic>{
                  'name':
                      item['product_name']?.toString() ??
                      item['variant_name']?.toString() ??
                      item['sku']?.toString() ??
                      'Item',
                  'quantity': item['quantity'] ?? 1,
                },
              )
              .toList();

          await _hardware.printKot(
            profiles: kotProfiles,
            orderNumber:
                kotNumber ??
                order['order_number']?.toString() ??
                order['id'].toString(),
            orderType: order['order_type']?.toString() ?? 'dine_in',
            tableName: order['table_name']?.toString(),
            prepMinutes:
                (order['preparation_minutes'] as num?)?.toInt() ??
                int.tryParse('${order['preparation_minutes']}'),
            chefNote: order['chef_note']?.toString(),
            items: deltaItems,
          );
        }
      } catch (error) {
        kotWarning = error.toString();
      }

      if (kotWarning != null) {
        _message('Items added, but kitchen KOT needs attention: $kotWarning');
      } else if (!kotCreated) {
        _message('Items added. No unsent kitchen quantity was found.');
      } else {
        _message('${kotNumber ?? 'Delta KOT'} sent to kitchen.');
      }

      await _load();
    }
  }

  Future<void> _reserveRestaurantTable(Map<String, dynamic> table) async {
    if (!widget.session.hasPermission('restaurant.order') &&
        !widget.session.hasPermission('restaurant.manage')) {
      _message('Restaurant reservation permission required.');
      return;
    }

    final deviceId = _deviceId;
    if (deviceId == null) {
      _message('This system is not registered.');
      return;
    }

    var reservationAt = DateTime.now().add(const Duration(hours: 1));
    final name = TextEditingController(
      text: table['reservation_name']?.toString() ?? '',
    );
    final phone = TextEditingController(
      text: table['reservation_phone']?.toString() ?? '',
    );
    final note = TextEditingController(
      text: table['reservation_note']?.toString() ?? '',
    );

    final saved = await showThqDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setLocalState) {
          Future<void> chooseDate() async {
            final picked = await showDatePicker(
              context: dialogContext,
              initialDate: reservationAt,
              firstDate: DateTime.now(),
              lastDate: DateTime.now().add(const Duration(days: 730)),
            );
            if (picked == null || !dialogContext.mounted) return;
            setLocalState(() {
              reservationAt = DateTime(
                picked.year,
                picked.month,
                picked.day,
                reservationAt.hour,
                reservationAt.minute,
              );
            });
          }

          Future<void> chooseTime() async {
            final picked = await showTimePicker(
              context: dialogContext,
              initialTime: TimeOfDay.fromDateTime(reservationAt),
            );
            if (picked == null || !dialogContext.mounted) return;
            setLocalState(() {
              reservationAt = DateTime(
                reservationAt.year,
                reservationAt.month,
                reservationAt.day,
                picked.hour,
                picked.minute,
              );
            });
          }

          return AlertDialog(
            title: Text(
              'Reserve ${table['table_code'] ?? ''} • ${table['name'] ?? 'Table'}',
            ),
            content: SizedBox(
              width: 600,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: name,
                    autofocus: true,
                    decoration: const InputDecoration(
                      labelText: 'Guest / reservation name',
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: phone,
                    keyboardType: TextInputType.phone,
                    decoration: const InputDecoration(labelText: 'Phone'),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: chooseDate,
                          icon: const Icon(Icons.calendar_month_outlined),
                          label: Text(
                            '${reservationAt.year.toString().padLeft(4, '0')}-'
                            '${reservationAt.month.toString().padLeft(2, '0')}-'
                            '${reservationAt.day.toString().padLeft(2, '0')}',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: chooseTime,
                          icon: const Icon(Icons.schedule_outlined),
                          label: Text(
                            '${reservationAt.hour.toString().padLeft(2, '0')}:'
                            '${reservationAt.minute.toString().padLeft(2, '0')}',
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: note,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'Reservation note',
                      hintText: 'Optional',
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              FilledButton.icon(
                onPressed: () async {
                  if (name.text.trim().isEmpty) {
                    ThqNotify.showSnackBar(
                      dialogContext,
                      const SnackBar(
                        content: Text('Reservation name is required.'),
                      ),
                    );
                    return;
                  }

                  try {
                    await _restaurant.reserveTable(
                      tenantId: widget.session.business.id,
                      tableId: table['id'].toString(),
                      deviceId: deviceId,
                      reservationName: name.text,
                      reservationPhone: phone.text,
                      reservationAt: reservationAt,
                      reservationNote: note.text,
                    );
                    if (!dialogContext.mounted) return;
                    Navigator.pop(dialogContext, true);
                  } catch (error) {
                    if (!dialogContext.mounted) return;
                    ThqNotify.showSnackBar(
                      dialogContext,
                      SnackBar(content: Text(error.toString())),
                    );
                  }
                },
                icon: const Icon(Icons.event_available_outlined),
                label: const Text('Save Reservation'),
              ),
            ],
          );
        },
      ),
    );

    name.dispose();
    phone.dispose();
    note.dispose();

    if (saved == true) {
      _message('Table reservation saved.');
      await _load();
    }
  }

  Future<void> _clearRestaurantTableReservation(
    Map<String, dynamic> table,
  ) async {
    final deviceId = _deviceId;
    if (deviceId == null) return;

    try {
      await _restaurant.clearTableReservation(
        tenantId: widget.session.business.id,
        tableId: table['id'].toString(),
        deviceId: deviceId,
      );
      _message('Table reservation cleared.');
      await _load();
    } catch (error) {
      _message(error.toString());
    }
  }

  Future<void> _setRestaurantTableStatus(
    Map<String, dynamic> table,
    String status,
  ) async {
    if (!widget.session.hasPermission('restaurant.manage')) {
      _message('restaurant.manage permission required.');
      return;
    }

    final deviceId = _deviceId;
    if (deviceId == null) return;

    try {
      await _restaurant.setTableOperationalStatus(
        tenantId: widget.session.business.id,
        tableId: table['id'].toString(),
        deviceId: deviceId,
        status: status,
      );
      _message('Table status changed to ${status.replaceAll('_', ' ')}.');
      await _load();
    } catch (error) {
      _message(error.toString());
    }
  }

  Future<void> _manageRestaurantTable(Map<String, dynamic> table) async {
    final status = table['operational_status']?.toString() ?? 'available';
    final hasReservation =
        table['reservation_at'] != null ||
        (table['reservation_name']?.toString().trim().isNotEmpty ?? false);

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.table_restaurant_outlined),
                title: Text(
                  '${table['table_code'] ?? ''} • ${table['name'] ?? 'Table'}',
                ),
                subtitle: Text(
                  'Status: ${status.replaceAll('_', ' ')}'
                  '${hasReservation ? ' • Reserved for ${table['reservation_name'] ?? ''}' : ''}',
                ),
              ),
              if (_tableOrder(table['id']?.toString() ?? '') == null &&
                  status != 'cleaning' &&
                  status != 'out_of_service')
                ListTile(
                  leading: const Icon(Icons.event_available_outlined),
                  title: Text(
                    hasReservation ? 'Edit Reservation' : 'Reserve Table',
                  ),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _reserveRestaurantTable(table);
                  },
                ),
              if (hasReservation)
                ListTile(
                  leading: const Icon(Icons.event_busy_outlined),
                  title: const Text('Clear Reservation'),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _clearRestaurantTableReservation(table);
                  },
                ),
              if (widget.session.hasPermission('restaurant.manage')) ...[
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.check_circle_outline),
                  title: const Text('Mark Available'),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _setRestaurantTableStatus(table, 'available');
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.cleaning_services_outlined),
                  title: const Text('Mark Cleaning'),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _setRestaurantTableStatus(table, 'cleaning');
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.block_outlined),
                  title: const Text('Mark Out of Service'),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _setRestaurantTableStatus(table, 'out_of_service');
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _addWaitlistGuest() async {
    if (!widget.session.hasPermission('restaurant.order') &&
        !widget.session.hasPermission('restaurant.manage')) {
      _message('Restaurant order permission required.');
      return;
    }

    final locationId = _locationId;
    final deviceId = _deviceId;
    if (locationId == null || deviceId == null) {
      _message('This system is not registered.');
      return;
    }

    final guestName = TextEditingController();
    final phone = TextEditingController();
    final guestCount = TextEditingController(text: '2');
    final waitMinutes = TextEditingController(text: '15');
    final preferredArea = TextEditingController();
    final note = TextEditingController();

    final saved = await showThqDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Add Guest to Waitlist'),
        content: SizedBox(
          width: 620,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: guestName,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Guest name'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: phone,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: 'Phone'),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: guestCount,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Guests'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: waitMinutes,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Estimated wait (minutes)',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: preferredArea,
                decoration: const InputDecoration(
                  labelText: 'Preferred area / floor',
                  hintText: 'Optional',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: note,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Note',
                  hintText: 'Optional',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            onPressed: () async {
              final name = guestName.text.trim();
              final guests = int.tryParse(guestCount.text.trim()) ?? 0;
              final estimate = int.tryParse(waitMinutes.text.trim()) ?? -1;

              if (name.isEmpty) {
                ThqNotify.showSnackBar(
                  dialogContext,
                  const SnackBar(content: Text('Guest name is required.')),
                );
                return;
              }
              if (guests < 1 || guests > 999) {
                ThqNotify.showSnackBar(
                  dialogContext,
                  const SnackBar(
                    content: Text('Guest count must be between 1 and 999.'),
                  ),
                );
                return;
              }
              if (estimate < 0 || estimate > 1440) {
                ThqNotify.showSnackBar(
                  dialogContext,
                  const SnackBar(
                    content: Text(
                      'Estimated wait must be between 0 and 1440 minutes.',
                    ),
                  ),
                );
                return;
              }

              try {
                await _restaurant.addWaitlistGuest(
                  tenantId: widget.session.business.id,
                  locationId: locationId,
                  deviceId: deviceId,
                  guestName: name,
                  phone: phone.text,
                  guestCount: guests,
                  estimatedWaitMinutes: estimate,
                  preferredArea: preferredArea.text,
                  note: note.text,
                );
                if (!dialogContext.mounted) return;
                Navigator.pop(dialogContext, true);
              } catch (error) {
                if (!dialogContext.mounted) return;
                ThqNotify.showSnackBar(
                  dialogContext,
                  SnackBar(content: Text(error.toString())),
                );
              }
            },
            icon: const Icon(Icons.person_add_alt_1_outlined),
            label: const Text('Add to Waitlist'),
          ),
        ],
      ),
    );

    guestName.dispose();
    phone.dispose();
    guestCount.dispose();
    waitMinutes.dispose();
    preferredArea.dispose();
    note.dispose();

    if (saved == true) {
      _message('Guest added to restaurant waitlist.');
      await _load();
    }
  }

  Future<void> _setWaitlistStatus(
    Map<String, dynamic> entry,
    String status, {
    String? tableId,
    String note = '',
  }) async {
    final deviceId = _deviceId;
    if (deviceId == null) {
      _message('This system is not registered.');
      return;
    }

    try {
      final result = await _restaurant.setWaitlistStatus(
        tenantId: widget.session.business.id,
        waitlistId: entry['id'].toString(),
        deviceId: deviceId,
        status: status,
        tableId: tableId,
        note: note,
      );
      if (!mounted) return;

      if (status == 'seated') {
        _message(
          '${entry['guest_name'] ?? 'Guest'} seated at '
          '${result['table_name'] ?? 'selected table'}. '
          'Open that table to start the order.',
        );
      } else {
        _message(
          '${entry['guest_name'] ?? 'Guest'} â†’ '
          '${status.replaceAll('_', ' ').toUpperCase()}',
        );
      }
      setState(() {});
      await _load();
    } catch (error) {
      _message(error.toString());
    }
  }

  Future<void> _seatWaitlistGuest(Map<String, dynamic> entry) async {
    final guests =
        (entry['guest_count'] as num?)?.toInt() ??
        int.tryParse('${entry['guest_count']}') ??
        1;

    final availableTables = _tables.where((table) {
      if (table['active'] == false) return false;
      if ((table['operational_status']?.toString() ?? 'available') !=
          'available') {
        return false;
      }

      final id = table['id']?.toString() ?? '';
      if (id.isEmpty || _tableOrder(id) != null) return false;

      final capacity =
          (table['capacity'] as num?)?.toInt() ??
          int.tryParse('${table['capacity']}') ??
          0;
      return capacity >= guests;
    }).toList();

    if (availableTables.isEmpty) {
      _message('No available table can currently seat $guests guest(s).');
      return;
    }

    String tableId = availableTables.first['id'].toString();

    final selected = await showThqDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setLocalState) => AlertDialog(
          title: Text(
            'Seat ${entry['guest_name'] ?? 'Guest'} • $guests guest(s)',
          ),
          content: SizedBox(
            width: 560,
            child: DropdownButtonFormField<String>(
              initialValue: tableId,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Available table'),
              items: availableTables
                  .map(
                    (table) => DropdownMenuItem<String>(
                      value: table['id'].toString(),
                      child: Text(
                        '${table['table_code'] ?? ''} • '
                        '${table['name'] ?? ''} • '
                        '${table['capacity'] ?? 0} seats',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  )
                  .toList(),
              onChanged: (value) {
                if (value != null) {
                  setLocalState(() => tableId = value);
                }
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.pop(dialogContext, tableId),
              icon: const Icon(Icons.event_seat_outlined),
              label: const Text('Seat Guest'),
            ),
          ],
        ),
      ),
    );

    if (selected == null) return;

    await _setWaitlistStatus(entry, 'seated', tableId: selected);
  }

  Future<void> _setKitchenKotStatus(
    Map<String, dynamic> kot,
    String status,
  ) async {
    final deviceId = _deviceId;
    if (deviceId == null) {
      _message('This system is not registered.');
      return;
    }

    try {
      final result = await _restaurant.setKotStatus(
        tenantId: widget.session.business.id,
        kotId: kot['kot_id'].toString(),
        deviceId: deviceId,
        status: status,
      );
      if (!mounted) return;
      _message(
        '${result['kot_number'] ?? kot['kot_number'] ?? 'KOT'} â†’ '
        '${status.replaceAll('_', ' ').toUpperCase()}',
      );
      setState(() {});
    } catch (error) {
      _message(error.toString());
    }
  }

  Future<void> _moveItemsToExistingOrder(Map<String, dynamic> order) async {
    if (!widget.session.hasPermission('restaurant.order') &&
        !widget.session.hasPermission('restaurant.manage')) {
      _message('Restaurant order permission required.');
      return;
    }

    if (order['order_type']?.toString() != 'dine_in') {
      _message('Only dine-in orders can move items between tables.');
      return;
    }

    final deviceId = _deviceId;
    if (deviceId == null) {
      _message('This system is not registered.');
      return;
    }

    final sourceOrderId = order['id']?.toString();
    if (sourceOrderId == null || sourceOrderId.isEmpty) {
      _message('Source restaurant order is missing.');
      return;
    }

    final targetOrders = _orders.where((candidate) {
      final id = candidate['id']?.toString();
      final status = candidate['status']?.toString() ?? '';
      return id != null &&
          id.isNotEmpty &&
          id != sourceOrderId &&
          candidate['order_type']?.toString() == 'dine_in' &&
          candidate['table_id'] != null &&
          status != 'billed' &&
          status != 'cancelled';
    }).toList();

    if (targetOrders.isEmpty) {
      _message(
        'No other active dine-in table order is available to receive items.',
      );
      return;
    }

    try {
      final detail = await _restaurant.detail(
        widget.session.business.id,
        sourceOrderId,
        deviceId,
      );
      if (!mounted) return;

      final activeItems = (detail['items'] as List? ?? const [])
          .map((raw) => Map<String, dynamic>.from(raw as Map))
          .where((item) {
            final quantity =
                (item['quantity'] as num?)?.toDouble() ??
                double.tryParse('${item['quantity']}') ??
                0;
            final cancelled =
                (item['cancelled_quantity'] as num?)?.toDouble() ??
                double.tryParse('${item['cancelled_quantity']}') ??
                0;
            return quantity - cancelled > 0.000001;
          })
          .toList();

      if (activeItems.isEmpty) {
        _message('This order has no active items to move.');
        return;
      }

      double activeQuantity(Map<String, dynamic> item) {
        final quantity =
            (item['quantity'] as num?)?.toDouble() ??
            double.tryParse('${item['quantity']}') ??
            0;
        final cancelled =
            (item['cancelled_quantity'] as num?)?.toDouble() ??
            double.tryParse('${item['cancelled_quantity']}') ??
            0;
        return (quantity - cancelled).clamp(0, double.infinity).toDouble();
      }

      String itemName(Map<String, dynamic> item) {
        final variantId = item['variant_id']?.toString();
        for (final product in _products) {
          if (product.variantId == variantId) {
            return product.productName;
          }
        }
        return 'Item ${variantId ?? item['id'] ?? ''}';
      }

      String quantityText(double value) {
        if ((value - value.roundToDouble()).abs() < 0.000001) {
          return value.toInt().toString();
        }
        return value
            .toStringAsFixed(3)
            .replaceFirst(RegExp(r'0+$'), '')
            .replaceFirst(RegExp(r'\.$'), '');
      }

      final quantityControllers = <String, TextEditingController>{};
      for (final item in activeItems) {
        quantityControllers[item['id'].toString()] = TextEditingController(
          text: '0',
        );
      }

      final note = TextEditingController();
      var targetOrderId = targetOrders.first['id'].toString();
      var sendTargetUnsentToKitchen = true;
      Map<String, dynamic>? moveResult;
      Map<String, dynamic>? selectedTarget;

      final saved = await showThqDialog<bool>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setLocalState) {
            selectedTarget = targetOrders.firstWhere(
              (candidate) => candidate['id']?.toString() == targetOrderId,
              orElse: () => targetOrders.first,
            );

            return AlertDialog(
              title: const Text('Move Selected Items to Existing Table'),
              content: SizedBox(
                width: 760,
                height: 600,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: Theme.of(context)
                            .colorScheme
                            .surfaceContainerHighest
                            .withValues(alpha: .45),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        'From ${order['table_name'] ?? 'current table'} - '
                        '${order['order_number'] ?? 'order'}. '
                        'Choose an existing occupied table/order and the exact '
                        'item quantities to move.',
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(height: 9),
                    DropdownButtonFormField<String>(
                      initialValue: targetOrderId,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Move items to',
                      ),
                      items: targetOrders
                          .map(
                            (target) => DropdownMenuItem<String>(
                              value: target['id'].toString(),
                              child: Text(
                                '${target['table_name'] ?? 'Table'} - '
                                '${target['order_number'] ?? 'Order'} - '
                                '${target['guest_count'] ?? 1} guest(s)',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (value) {
                        if (value != null) {
                          setLocalState(() => targetOrderId = value);
                        }
                      },
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Items to move',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Expanded(
                      child: ListView.separated(
                        itemCount: activeItems.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (context, index) {
                          final item = activeItems[index];
                          final itemId = item['id'].toString();
                          final active = activeQuantity(item);
                          final sent =
                              (item['kot_sent_quantity'] as num?)?.toDouble() ??
                              double.tryParse('${item['kot_sent_quantity']}') ??
                              0;

                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        itemName(item),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      Text(
                                        'Available ${quantityText(active)}'
                                        '${sent > 0 ? ' - KOT sent ${quantityText(sent)}' : ''}',
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: Theme.of(
                                            context,
                                          ).colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                SizedBox(
                                  width: 145,
                                  child: TextField(
                                    controller: quantityControllers[itemId],
                                    keyboardType:
                                        const TextInputType.numberWithOptions(
                                          decimal: true,
                                        ),
                                    decoration: InputDecoration(
                                      isDense: true,
                                      labelText: 'Move qty',
                                      suffixText: '/ ${quantityText(active)}',
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: sendTargetUnsentToKitchen,
                      title: const Text(
                        'Send target table unsent items to kitchen',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: const Text(
                        'Recommended. This queues all currently unsent items '
                        'on the destination order after the move.',
                        style: TextStyle(fontSize: 11),
                      ),
                      onChanged: (value) {
                        setLocalState(() => sendTargetUnsentToKitchen = value);
                      },
                    ),
                    const SizedBox(height: 4),
                    TextField(
                      controller: note,
                      maxLines: 2,
                      decoration: const InputDecoration(
                        labelText: 'Move note',
                        hintText: 'Optional reason / instruction',
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: const Text('Cancel'),
                ),
                FilledButton.icon(
                  onPressed: () async {
                    final items = <Map<String, dynamic>>[];
                    var sourceQuantity = 0.0;
                    var movedQuantity = 0.0;

                    for (final item in activeItems) {
                      final active = activeQuantity(item);
                      sourceQuantity += active;
                      final itemId = item['id'].toString();
                      final quantity =
                          double.tryParse(
                            quantityControllers[itemId]!.text.trim(),
                          ) ??
                          0;

                      if (quantity < 0 || quantity > active + 0.000001) {
                        ThqNotify.showSnackBar(
                          dialogContext,
                          SnackBar(
                            content: Text(
                              '${itemName(item)} move quantity must be '
                              'between 0 and ${quantityText(active)}.',
                            ),
                          ),
                        );
                        return;
                      }

                      if (quantity > 0.000001) {
                        items.add({
                          'order_item_id': itemId,
                          'quantity': quantity,
                        });
                        movedQuantity += quantity;
                      }
                    }

                    if (items.isEmpty) {
                      ThqNotify.showSnackBar(
                        dialogContext,
                        const SnackBar(
                          content: Text(
                            'Enter a quantity for at least one item.',
                          ),
                        ),
                      );
                      return;
                    }

                    if (movedQuantity >= sourceQuantity - 0.000001) {
                      ThqNotify.showSnackBar(
                        dialogContext,
                        const SnackBar(
                          content: Text(
                            'This would empty the source order. Use '
                            'Merge Tables / Orders instead.',
                          ),
                        ),
                      );
                      return;
                    }

                    try {
                      moveResult = await _restaurant.moveItems(
                        tenantId: widget.session.business.id,
                        sourceOrderId: sourceOrderId,
                        targetOrderId: targetOrderId,
                        deviceId: deviceId,
                        items: items,
                        note: note.text,
                      );
                      if (!dialogContext.mounted) return;
                      Navigator.pop(dialogContext, true);
                    } catch (error) {
                      if (!dialogContext.mounted) return;
                      ThqNotify.showSnackBar(
                        dialogContext,
                        SnackBar(content: Text(error.toString())),
                      );
                    }
                  },
                  icon: const Icon(Icons.compare_arrows_rounded),
                  label: const Text('Move Items'),
                ),
              ],
            );
          },
        ),
      );

      for (final controller in quantityControllers.values) {
        controller.dispose();
      }
      note.dispose();

      if (saved != true || !mounted) return;

      final target =
          selectedTarget ??
          targetOrders.firstWhere(
            (candidate) => candidate['id']?.toString() == targetOrderId,
            orElse: () => targetOrders.first,
          );

      if (!sendTargetUnsentToKitchen) {
        _message(
          'Moved ${moveResult?['quantity_moved'] ?? ''} item quantity to '
          '${moveResult?['target_table_name'] ?? target['table_name'] ?? 'target table'}.',
        );
        await _load();
        return;
      }

      Map<String, dynamic>? kotResult;
      String? kotError;
      String? printWarning;

      try {
        final rawKot = await _restaurant.sendKot(
          widget.session.business.id,
          targetOrderId,
          deviceId,
          'Items moved from ${order['order_number'] ?? 'restaurant order'}',
        );
        kotResult = Map<String, dynamic>.from(rawKot);
      } catch (error) {
        kotError = error.toString();
      }

      if (kotError == null && kotResult?['kot_created'] == true && mounted) {
        try {
          final profiles = await _completion.printerProfiles(
            tenantId: widget.session.business.id,
            deviceId: deviceId,
          );
          final kotProfiles = profiles
              .where(
                (row) =>
                    row['purpose']?.toString() == 'kot' &&
                    row['active'] != false &&
                    row['auto_print'] == true,
              )
              .toList();

          final kotItems = (kotResult?['items'] as List? ?? const []).map((
            raw,
          ) {
            final item = Map<String, dynamic>.from(raw as Map);
            return <String, dynamic>{
              'name':
                  item['product_name']?.toString() ??
                  item['variant_name']?.toString() ??
                  item['sku']?.toString() ??
                  'Item',
              'quantity':
                  (item['quantity'] as num?)?.toDouble() ??
                  double.tryParse('${item['quantity']}') ??
                  0,
            };
          }).toList();

          await _hardware.printKot(
            profiles: kotProfiles,
            orderNumber: target['order_number']?.toString() ?? targetOrderId,
            orderType: 'dine_in',
            tableName: target['table_name']?.toString(),
            prepMinutes:
                (target['preparation_minutes'] as num?)?.toInt() ??
                int.tryParse('${target['preparation_minutes']}') ??
                0,
            chefNote:
                'Items moved from ${order['order_number'] ?? 'restaurant order'}',
            items: kotItems,
          );
        } catch (error) {
          printWarning = error.toString();
        }
      }

      if (!mounted) return;

      if (kotError != null) {
        _message('Items moved successfully, but KOT send failed: $kotError');
      } else if (kotResult?['kot_created'] == true) {
        final kotNumber = kotResult?['kot_number']?.toString() ?? 'KOT';
        if (printWarning == null) {
          _message('Items moved and $kotNumber sent to kitchen.');
        } else {
          _message('Items moved and $kotNumber queued. Printer: $printWarning');
        }
      } else {
        _message(
          'Items moved. No new KOT was required for the destination order.',
        );
      }

      await _load();
    } catch (error) {
      _message(error.toString());
    }
  }

  Future<void> _splitRestaurantOrder(Map<String, dynamic> order) async {
    if (!widget.session.hasPermission('restaurant.order') &&
        !widget.session.hasPermission('restaurant.manage')) {
      _message('Restaurant order permission required.');
      return;
    }

    if (order['order_type']?.toString() != 'dine_in') {
      _message('Only dine-in orders can be split to another table.');
      return;
    }

    final sourceGuests =
        (order['guest_count'] as num?)?.toInt() ??
        int.tryParse('${order['guest_count']}') ??
        1;
    if (sourceGuests <= 1) {
      _message('At least 2 guests are required to split a table.');
      return;
    }

    final deviceId = _deviceId;
    if (deviceId == null) {
      _message('This system is not registered.');
      return;
    }

    final sourceTableId = order['table_id']?.toString();
    if (sourceTableId == null || sourceTableId.isEmpty) {
      _message('This dine-in order is not assigned to a table.');
      return;
    }

    try {
      final detail = await _restaurant.detail(
        widget.session.business.id,
        order['id'].toString(),
        deviceId,
      );
      if (!mounted) return;

      final activeItems = (detail['items'] as List? ?? const [])
          .map((raw) => Map<String, dynamic>.from(raw as Map))
          .where((item) {
            final quantity =
                (item['quantity'] as num?)?.toDouble() ??
                double.tryParse('${item['quantity']}') ??
                0;
            final cancelled =
                (item['cancelled_quantity'] as num?)?.toDouble() ??
                double.tryParse('${item['cancelled_quantity']}') ??
                0;
            return quantity - cancelled > 0.000001;
          })
          .toList();

      if (activeItems.isEmpty) {
        _message('This order has no active items to split.');
        return;
      }

      final availableTables = _tables.where((table) {
        if (table['active'] == false) return false;
        final tableId = table['id']?.toString() ?? '';
        if (tableId.isEmpty || tableId == sourceTableId) return false;
        if ((table['operational_status']?.toString() ?? 'available') !=
            'available') {
          return false;
        }
        return _tableOrder(tableId) == null;
      }).toList();

      if (availableTables.isEmpty) {
        _message('No available destination table is free.');
        return;
      }

      double activeQuantity(Map<String, dynamic> item) {
        final quantity =
            (item['quantity'] as num?)?.toDouble() ??
            double.tryParse('${item['quantity']}') ??
            0;
        final cancelled =
            (item['cancelled_quantity'] as num?)?.toDouble() ??
            double.tryParse('${item['cancelled_quantity']}') ??
            0;
        return (quantity - cancelled).clamp(0, double.infinity).toDouble();
      }

      String itemName(Map<String, dynamic> item) {
        final variantId = item['variant_id']?.toString();
        for (final product in _products) {
          if (product.variantId == variantId) {
            return product.productName;
          }
        }
        return 'Item ${variantId ?? item['id'] ?? ''}';
      }

      String quantityText(double value) {
        if ((value - value.roundToDouble()).abs() < 0.000001) {
          return value.toInt().toString();
        }
        return value
            .toStringAsFixed(3)
            .replaceFirst(RegExp(r'0+$'), '')
            .replaceFirst(RegExp(r'\.$'), '');
      }

      final quantityControllers = <String, TextEditingController>{};
      for (final item in activeItems) {
        quantityControllers[item['id'].toString()] = TextEditingController(
          text: '0',
        );
      }

      final note = TextEditingController();
      var movingGuests = 1;
      var destinationTableId = availableTables.first['id'].toString();
      Map<String, dynamic>? splitResult;

      final saved = await showThqDialog<bool>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setLocalState) {
            final destination = availableTables.firstWhere(
              (table) => table['id']?.toString() == destinationTableId,
              orElse: () => availableTables.first,
            );
            final capacity =
                (destination['capacity'] as num?)?.toInt() ??
                int.tryParse('${destination['capacity']}') ??
                0;

            return AlertDialog(
              title: Text(
                'Split ${order['order_number'] ?? 'Restaurant Order'}',
              ),
              content: SizedBox(
                width: 760,
                height: 590,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: Theme.of(context)
                            .colorScheme
                            .surfaceContainerHighest
                            .withValues(alpha: .45),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        'Source: ${order['table_name'] ?? 'Current table'} - '
                        '$sourceGuests guest(s). Select the guests and item '
                        'quantities moving to the new table.',
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          flex: 2,
                          child: DropdownButtonFormField<String>(
                            initialValue: destinationTableId,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Destination table',
                            ),
                            items: availableTables
                                .map(
                                  (table) => DropdownMenuItem<String>(
                                    value: table['id'].toString(),
                                    child: Text(
                                      '${table['table_code'] ?? ''} - '
                                      '${table['name'] ?? ''} - '
                                      '${table['capacity'] ?? 0} seats',
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                )
                                .toList(),
                            onChanged: (value) {
                              if (value != null) {
                                setLocalState(() => destinationTableId = value);
                              }
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: DropdownButtonFormField<int>(
                            isExpanded: true,
                            initialValue: movingGuests,
                            decoration: const InputDecoration(
                              labelText: 'Guests moving',
                            ),
                            items: [
                              for (
                                var guests = 1;
                                guests < sourceGuests;
                                guests++
                              )
                                DropdownMenuItem<int>(
                                  value: guests,
                                  child: Text('$guests'),
                                ),
                            ],
                            onChanged: (value) {
                              if (value != null) {
                                setLocalState(() => movingGuests = value);
                              }
                            },
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      capacity < movingGuests
                          ? 'Selected table has only $capacity seat(s). Choose '
                                'another table or move fewer guests.'
                          : '$capacity seats available at the destination.',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: capacity < movingGuests
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: capacity < movingGuests
                            ? Theme.of(context).colorScheme.error
                            : Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Items to move',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Expanded(
                      child: ListView.separated(
                        itemCount: activeItems.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (context, index) {
                          final item = activeItems[index];
                          final itemId = item['id'].toString();
                          final active = activeQuantity(item);
                          final sent =
                              (item['kot_sent_quantity'] as num?)?.toDouble() ??
                              double.tryParse('${item['kot_sent_quantity']}') ??
                              0;

                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        itemName(item),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      Text(
                                        'Available ${quantityText(active)}'
                                        '${sent > 0 ? ' - KOT sent ${quantityText(sent)}' : ''}',
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: Theme.of(
                                            context,
                                          ).colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                SizedBox(
                                  width: 145,
                                  child: TextField(
                                    controller: quantityControllers[itemId],
                                    keyboardType:
                                        const TextInputType.numberWithOptions(
                                          decimal: true,
                                        ),
                                    decoration: InputDecoration(
                                      isDense: true,
                                      labelText: 'Move qty',
                                      suffixText: '/ ${quantityText(active)}',
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: note,
                      maxLines: 2,
                      decoration: const InputDecoration(
                        labelText: 'Split note',
                        hintText: 'Optional',
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: const Text('Cancel'),
                ),
                FilledButton.icon(
                  onPressed: () async {
                    final selectedTable = availableTables.firstWhere(
                      (table) => table['id']?.toString() == destinationTableId,
                      orElse: () => availableTables.first,
                    );
                    final selectedCapacity =
                        (selectedTable['capacity'] as num?)?.toInt() ??
                        int.tryParse('${selectedTable['capacity']}') ??
                        0;

                    if (selectedCapacity < movingGuests) {
                      ThqNotify.showSnackBar(
                        dialogContext,
                        SnackBar(
                          content: Text(
                            'Destination table has only '
                            '$selectedCapacity seat(s).',
                          ),
                        ),
                      );
                      return;
                    }

                    final items = <Map<String, dynamic>>[];
                    var sourceQuantity = 0.0;
                    var movedQuantity = 0.0;

                    for (final item in activeItems) {
                      final active = activeQuantity(item);
                      sourceQuantity += active;
                      final itemId = item['id'].toString();
                      final quantity =
                          double.tryParse(
                            quantityControllers[itemId]!.text.trim(),
                          ) ??
                          0;

                      if (quantity < 0 || quantity > active + 0.000001) {
                        ThqNotify.showSnackBar(
                          dialogContext,
                          SnackBar(
                            content: Text(
                              '${itemName(item)} move quantity must be '
                              'between 0 and ${quantityText(active)}.',
                            ),
                          ),
                        );
                        return;
                      }

                      if (quantity > 0.000001) {
                        items.add({
                          'order_item_id': itemId,
                          'quantity': quantity,
                        });
                        movedQuantity += quantity;
                      }
                    }

                    if (items.isEmpty) {
                      ThqNotify.showSnackBar(
                        dialogContext,
                        const SnackBar(
                          content: Text(
                            'Enter a quantity for at least one item.',
                          ),
                        ),
                      );
                      return;
                    }

                    if (movedQuantity >= sourceQuantity - 0.000001) {
                      ThqNotify.showSnackBar(
                        dialogContext,
                        const SnackBar(
                          content: Text(
                            'A split must leave at least one active item on '
                            'the source table. Use Move to Another Table when '
                            'moving the whole order.',
                          ),
                        ),
                      );
                      return;
                    }

                    try {
                      splitResult = await _restaurant.splitOrder(
                        tenantId: widget.session.business.id,
                        sourceOrderId: order['id'].toString(),
                        deviceId: deviceId,
                        toTableId: destinationTableId,
                        items: items,
                        guestCount: movingGuests,
                        note: note.text,
                      );
                      if (!dialogContext.mounted) return;
                      Navigator.pop(dialogContext, true);
                    } catch (error) {
                      if (!dialogContext.mounted) return;
                      ThqNotify.showSnackBar(
                        dialogContext,
                        SnackBar(content: Text(error.toString())),
                      );
                    }
                  },
                  icon: const Icon(Icons.call_split_rounded),
                  label: const Text('Split to Table'),
                ),
              ],
            );
          },
        ),
      );

      for (final controller in quantityControllers.values) {
        controller.dispose();
      }
      note.dispose();

      if (saved == true && mounted) {
        final targetOrderId = splitResult?['target_order_id']?.toString();
        final targetOrderNumber =
            splitResult?['target_order_number']?.toString() ?? 'new order';
        final targetTableName =
            splitResult?['target_table_name']?.toString() ??
            'destination table';

        if (targetOrderId == null || targetOrderId.isEmpty) {
          _message(
            'Split complete: $targetOrderNumber to $targetTableName. '
            'Target order ID was not returned, so KOT follow-up was skipped.',
          );
          await _load();
          return;
        }

        Map<String, dynamic>? kotResult;
        String? kotError;
        String? printWarning;

        try {
          kotResult = await _restaurant.sendKot(
            widget.session.business.id,
            targetOrderId,
            deviceId,
            'Split from ${order['order_number'] ?? 'restaurant order'}',
          );
        } catch (error) {
          kotError = error.toString();
        }

        if (kotError == null && kotResult?['kot_created'] == true && mounted) {
          try {
            final profiles = await _completion.printerProfiles(
              tenantId: widget.session.business.id,
              deviceId: deviceId,
            );

            final kotProfiles = profiles
                .where(
                  (row) =>
                      row['purpose']?.toString() == 'kot' &&
                      row['active'] != false &&
                      row['auto_print'] == true,
                )
                .toList();

            final kotItems = (kotResult?['items'] as List? ?? const [])
                .map((raw) => Map<String, dynamic>.from(raw as Map))
                .map(
                  (item) => <String, dynamic>{
                    'name':
                        item['product_name']?.toString() ??
                        item['variant_name']?.toString() ??
                        item['sku']?.toString() ??
                        'Item',
                    'quantity':
                        (item['quantity'] as num?)?.toDouble() ??
                        double.tryParse('${item['quantity']}') ??
                        0,
                  },
                )
                .toList();

            await _hardware.printKot(
              profiles: kotProfiles,
              orderNumber:
                  kotResult?['kot_number']?.toString() ?? targetOrderNumber,
              orderType: 'dine_in',
              tableName: targetTableName,
              prepMinutes:
                  (order['preparation_minutes'] as num?)?.toInt() ??
                  int.tryParse('${order['preparation_minutes']}') ??
                  0,
              chefNote:
                  'Split from ${order['order_number'] ?? 'restaurant order'}',
              items: kotItems,
            );
          } catch (error) {
            printWarning = error.toString();
          }
        }

        if (!mounted) return;

        if (kotError != null) {
          _message(
            'Split saved: $targetOrderNumber to $targetTableName, '
            'but kitchen KOT needs attention: $kotError',
          );
        } else if (kotResult?['kot_created'] == true) {
          final kotNumber = kotResult?['kot_number']?.toString() ?? 'Delta KOT';
          if (printWarning == null) {
            _message(
              'Split complete: $targetOrderNumber to $targetTableName. '
              '$kotNumber sent to kitchen.',
            );
          } else {
            _message(
              'Split saved and $kotNumber queued. '
              'Printer needs attention: $printWarning',
            );
          }
        } else {
          _message(
            'Split complete: $targetOrderNumber to $targetTableName. '
            'No new kitchen quantity required.',
          );
        }

        await _load();
      }
    } catch (error) {
      _message(error.toString());
    }
  }

  Future<void> _mergeRestaurantOrder(Map<String, dynamic> targetOrder) async {
    if (!widget.session.hasPermission('restaurant.order') &&
        !widget.session.hasPermission('restaurant.manage')) {
      _message('Restaurant order permission required.');
      return;
    }

    if (targetOrder['order_type']?.toString() != 'dine_in') {
      _message('Only dine-in restaurant orders can be merged.');
      return;
    }

    final deviceId = _deviceId;
    if (deviceId == null) {
      _message('This system is not registered.');
      return;
    }

    final targetId = targetOrder['id']?.toString();
    if (targetId == null || targetId.isEmpty) return;

    final candidates = _orders.where((order) {
      final id = order['id']?.toString();
      final status = order['status']?.toString() ?? '';
      return id != null &&
          id.isNotEmpty &&
          id != targetId &&
          order['order_type']?.toString() == 'dine_in' &&
          order['table_id'] != null &&
          status != 'billed' &&
          status != 'cancelled';
    }).toList();

    if (candidates.isEmpty) {
      _message('No other active dine-in table order is available to merge.');
      return;
    }

    String sourceOrderId = candidates.first['id'].toString();
    final note = TextEditingController();

    final result = await showThqDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setLocalState) {
          final targetLabel =
              '${targetOrder['table_name'] ?? 'Table'} • '
              '${targetOrder['order_number'] ?? 'Order'}';

          return AlertDialog(
            title: const Text('Merge Tables / Orders'),
            content: SizedBox(
              width: 640,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Keep as target: $targetLabel',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: sourceOrderId,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Merge this table/order into target',
                    ),
                    items: candidates
                        .map(
                          (order) => DropdownMenuItem<String>(
                            value: order['id'].toString(),
                            child: Text(
                              '${order['table_name'] ?? 'Table'} • '
                              '${order['order_number'] ?? 'Order'} • '
                              '${_money(order['total'])}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (value) {
                      if (value != null) {
                        setLocalState(() => sourceOrderId = value);
                      }
                    },
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: note,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'Merge note',
                      hintText: 'Optional',
                    ),
                  ),
                  const SizedBox(height: 10),
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'The selected source order will be absorbed into the '
                      'target order. Its items and KOT history move to the '
                      'target, its table becomes free, and final billing '
                      'continues only from the target order.',
                      style: TextStyle(fontSize: 11),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Cancel'),
              ),
              FilledButton.icon(
                onPressed: () async {
                  try {
                    final merge = await _restaurant.mergeOrders(
                      tenantId: widget.session.business.id,
                      targetOrderId: targetId,
                      sourceOrderId: sourceOrderId,
                      deviceId: deviceId,
                      note: note.text,
                    );
                    if (!dialogContext.mounted) return;
                    Navigator.pop(
                      dialogContext,
                      Map<String, dynamic>.from(merge),
                    );
                  } catch (error) {
                    if (!dialogContext.mounted) return;
                    ThqNotify.showSnackBar(
                      dialogContext,
                      SnackBar(content: Text(error.toString())),
                    );
                  }
                },
                icon: const Icon(Icons.merge_type),
                label: const Text('Merge Into Target'),
              ),
            ],
          );
        },
      ),
    );

    note.dispose();

    if (result == null) return;

    _message(
      '${result['source_order_number'] ?? 'Source order'} merged into '
      '${result['target_order_number'] ?? 'target order'}.',
    );
    await _load();
  }

  Future<void> _transferOrderTable(Map<String, dynamic> order) async {
    if (!widget.session.hasPermission('restaurant.order') &&
        !widget.session.hasPermission('restaurant.manage')) {
      _message('Restaurant order permission required.');
      return;
    }

    if (order['order_type']?.toString() != 'dine_in') {
      _message('Only dine-in orders can be moved between tables.');
      return;
    }

    final deviceId = _deviceId;
    if (deviceId == null) {
      _message('This system is not registered.');
      return;
    }

    final currentTableId = order['table_id']?.toString();
    if (currentTableId == null || currentTableId.isEmpty) {
      _message('This restaurant order has no current table.');
      return;
    }

    final availableTables = _tables.where((table) {
      if (table['active'] == false) return false;

      final id = table['id']?.toString() ?? '';
      if (id.isEmpty || id == currentTableId) return false;

      final operationalStatus =
          table['operational_status']?.toString() ?? 'available';
      if (operationalStatus != 'available') return false;

      return _tableOrder(id) == null;
    }).toList();

    if (availableTables.isEmpty) {
      _message('No available destination table was found.');
      return;
    }

    String toTableId = availableTables.first['id'].toString();
    final note = TextEditingController();

    final result = await showThqDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setLocalState) => AlertDialog(
          title: Text(
            'Move Table • ${order['order_number'] ?? 'Restaurant Order'}',
          ),
          content: SizedBox(
            width: 560,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  initialValue: toTableId,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Move to table'),
                  items: availableTables
                      .map(
                        (table) => DropdownMenuItem<String>(
                          value: table['id'].toString(),
                          child: Text(
                            '${table['table_code'] ?? ''} • '
                            '${table['name'] ?? ''} '
                            '(Capacity ${table['capacity'] ?? '-'})',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (value) {
                    if (value != null) {
                      setLocalState(() => toTableId = value);
                    }
                  },
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: note,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Transfer note',
                    hintText: 'Optional',
                  ),
                ),
                const SizedBox(height: 10),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'The destination must be active, available and have no '
                    'other live restaurant order.',
                    style: TextStyle(fontSize: 11),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton.icon(
              onPressed: () async {
                try {
                  final transfer = await _restaurant.transferTable(
                    tenantId: widget.session.business.id,
                    orderId: order['id'].toString(),
                    deviceId: deviceId,
                    toTableId: toTableId,
                    note: note.text,
                  );
                  if (!dialogContext.mounted) return;
                  Navigator.pop(
                    dialogContext,
                    Map<String, dynamic>.from(transfer),
                  );
                } catch (error) {
                  if (!dialogContext.mounted) return;
                  ThqNotify.showSnackBar(
                    dialogContext,
                    SnackBar(content: Text(error.toString())),
                  );
                }
              },
              icon: const Icon(Icons.swap_horiz),
              label: const Text('Move Table'),
            ),
          ],
        ),
      ),
    );

    note.dispose();

    if (result == null) return;

    _message(
      'Order moved from '
      '${result['from_table_name'] ?? 'previous table'} to '
      '${result['to_table_name'] ?? 'new table'}.',
    );
    await _load();
  }

  Future<void> _voidOrderItem(Map<String, dynamic> order) async {
    if (!widget.session.hasPermission('restaurant.order') &&
        !widget.session.hasPermission('restaurant.manage')) {
      _message('Restaurant order permission required.');
      return;
    }

    final deviceId = _deviceId;
    if (deviceId == null) {
      _message('This system is not registered.');
      return;
    }

    try {
      final detail = await _restaurant.detail(
        widget.session.business.id,
        order['id'].toString(),
        deviceId,
      );
      if (!mounted) return;

      final rawItems = detail['items'] as List? ?? const [];
      final activeItems = rawItems
          .map((raw) => Map<String, dynamic>.from(raw as Map))
          .where((item) {
            final quantity =
                (item['quantity'] as num?)?.toDouble() ??
                double.tryParse('${item['quantity']}') ??
                0;
            final cancelled =
                (item['cancelled_quantity'] as num?)?.toDouble() ??
                double.tryParse('${item['cancelled_quantity']}') ??
                0;
            return quantity - cancelled > 0.000001;
          })
          .toList();

      if (activeItems.isEmpty) {
        _message('This order has no active item quantity to cancel.');
        return;
      }

      String selectedItemId = activeItems.first['id'].toString();
      final cancelQuantity = TextEditingController(text: '1');
      final reason = TextEditingController();

      Map<String, dynamic> selectedItem() => activeItems.firstWhere(
        (item) => item['id'].toString() == selectedItemId,
      );

      double remainingFor(Map<String, dynamic> item) {
        final quantity =
            (item['quantity'] as num?)?.toDouble() ??
            double.tryParse('${item['quantity']}') ??
            0;
        final cancelled =
            (item['cancelled_quantity'] as num?)?.toDouble() ??
            double.tryParse('${item['cancelled_quantity']}') ??
            0;
        return (quantity - cancelled).clamp(0, double.infinity).toDouble();
      }

      final voidResult = await showThqDialog<Map<String, dynamic>>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setLocalState) {
            final item = selectedItem();
            final remaining = remainingFor(item);
            final productName = _restaurantProductLabel(
              item['variant_id']?.toString(),
            );

            return AlertDialog(
              title: Text(
                'Void / Cancel Item • ${order['order_number'] ?? 'Order'}',
              ),
              content: SizedBox(
                width: 620,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DropdownButtonFormField<String>(
                      initialValue: selectedItemId,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Order item',
                      ),
                      items: activeItems
                          .map(
                            (row) => DropdownMenuItem<String>(
                              value: row['id'].toString(),
                              child: Text(
                                '${_restaurantProductLabel(row['variant_id']?.toString())} '
                                '• Remaining ${remainingFor(row).toStringAsFixed(2)}',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (value) {
                        if (value == null) return;
                        setLocalState(() {
                          selectedItemId = value;
                          final next = selectedItem();
                          final nextRemaining = remainingFor(next);
                          cancelQuantity.text = nextRemaining >= 1
                              ? '1'
                              : nextRemaining.toString();
                        });
                      },
                    ),
                    const SizedBox(height: 10),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        '$productName • Active quantity ${remaining.toStringAsFixed(2)}',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: cancelQuantity,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: const InputDecoration(
                              labelText: 'Quantity to cancel',
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton(
                          onPressed: () {
                            setLocalState(() {
                              cancelQuantity.text = remaining.toString();
                            });
                          },
                          child: const Text('Cancel All Remaining'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: reason,
                      maxLines: 2,
                      decoration: const InputDecoration(
                        labelText: 'Cancellation / void reason',
                        hintText: 'Required',
                      ),
                    ),
                    const SizedBox(height: 10),
                    const Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'If this quantity was already sent to the kitchen, '
                        'THQ will create and print a VOID KOT. Unsent quantity '
                        'is cancelled without generating a kitchen void.',
                        style: TextStyle(fontSize: 11),
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Close'),
                ),
                FilledButton.icon(
                  onPressed: () async {
                    final value =
                        double.tryParse(cancelQuantity.text.trim()) ?? 0;
                    final reasonText = reason.text.trim();

                    if (value <= 0 || value > remaining) {
                      ThqNotify.showSnackBar(
                        dialogContext,
                        SnackBar(
                          content: Text(
                            'Enter a quantity between 0 and '
                            '${remaining.toStringAsFixed(2)}.',
                          ),
                        ),
                      );
                      return;
                    }
                    if (reasonText.isEmpty) {
                      ThqNotify.showSnackBar(
                        dialogContext,
                        const SnackBar(
                          content: Text('Cancellation reason is required.'),
                        ),
                      );
                      return;
                    }

                    try {
                      final result = await _restaurant.cancelItem(
                        tenantId: widget.session.business.id,
                        orderId: order['id'].toString(),
                        orderItemId: selectedItemId,
                        deviceId: deviceId,
                        cancelQuantity: value,
                        reason: reasonText,
                      );
                      if (!dialogContext.mounted) return;
                      Navigator.pop(
                        dialogContext,
                        Map<String, dynamic>.from(result),
                      );
                    } catch (error) {
                      if (!dialogContext.mounted) return;
                      ThqNotify.showSnackBar(
                        dialogContext,
                        SnackBar(content: Text(error.toString())),
                      );
                    }
                  },
                  icon: const Icon(Icons.remove_shopping_cart_outlined),
                  label: const Text('Confirm Void / Cancel'),
                ),
              ],
            );
          },
        ),
      );

      cancelQuantity.dispose();
      reason.dispose();

      if (voidResult == null) return;

      String? printWarning;
      final voidKotCreated = voidResult['void_kot_created'] == true;

      if (voidKotCreated) {
        try {
          final profiles = await _completion.printerProfiles(
            tenantId: widget.session.business.id,
            deviceId: deviceId,
          );
          final kotProfiles = profiles
              .where(
                (row) =>
                    row['purpose']?.toString() == 'kot' &&
                    row['active'] != false &&
                    row['auto_print'] == true,
              )
              .toList();

          final voidItems = (voidResult['void_items'] as List? ?? const [])
              .map((raw) => Map<String, dynamic>.from(raw as Map))
              .map(
                (item) => <String, dynamic>{
                  'name':
                      item['product_name']?.toString() ??
                      item['variant_name']?.toString() ??
                      item['sku']?.toString() ??
                      'Item',
                  'quantity': item['quantity'] ?? 1,
                },
              )
              .toList();

          await _hardware.printKot(
            profiles: kotProfiles,
            title: 'VOID KOT',
            orderNumber:
                voidResult['void_kot_number']?.toString() ??
                order['order_number']?.toString() ??
                order['id'].toString(),
            orderType: order['order_type']?.toString() ?? 'dine_in',
            tableName: order['table_name']?.toString(),
            prepMinutes:
                (order['preparation_minutes'] as num?)?.toInt() ??
                int.tryParse('${order['preparation_minutes']}'),
            chefNote: 'VOID: ${voidResult['reason'] ?? ''}',
            items: voidItems,
          );
        } catch (error) {
          printWarning = error.toString();
        }
      }

      if (printWarning != null) {
        _message(
          'Item cancellation saved. VOID KOT printer needs attention: '
          '$printWarning',
        );
      } else if (voidKotCreated) {
        _message(
          '${voidResult['void_kot_number'] ?? 'VOID KOT'} sent to kitchen.',
        );
      } else {
        _message('Item quantity cancelled before kitchen send.');
      }

      await _load();
    } catch (error) {
      _message(error.toString());
    }
  }

  Future<void> _setStatus(Map<String, dynamic> order, String status) async {
    try {
      await _restaurant.setStatus(
        widget.session.business.id,
        order['id'].toString(),
        _deviceId!,
        status,
      );
      await _load();
    } catch (error) {
      _message(error.toString());
    }
  }

  Future<List<Map<String, dynamic>>?> _restaurantTrackingAssignments(
    List<Map<String, dynamic>> itemRows,
  ) async {
    final locationId = _locationId;
    final deviceId = _deviceId;
    if (locationId == null || deviceId == null) {
      _message('This POS is not registered to a restaurant location.');
      return null;
    }

    final assignments = <Map<String, dynamic>>[];

    for (final item in itemRows) {
      final variantId = item['variant_id']?.toString() ?? '';
      if (variantId.isEmpty) continue;

      InventoryProduct? product;
      for (final row in _products) {
        if (row.variantId == variantId) {
          product = row;
          break;
        }
      }
      if (product == null || product.trackingMode != 'serial') continue;

      final quantity =
          (item['quantity'] as num?)?.toDouble() ??
          double.tryParse('${item['quantity']}') ??
          0;
      final cancelled =
          (item['cancelled_quantity'] as num?)?.toDouble() ??
          double.tryParse('${item['cancelled_quantity']}') ??
          0;
      final factor =
          (item['conversion_to_base'] as num?)?.toDouble() ??
          double.tryParse('${item['conversion_to_base']}') ??
          1;

      final requiredDouble =
          ((quantity - cancelled).clamp(0.0, double.infinity) * factor)
              .toDouble();

      if ((requiredDouble - requiredDouble.roundToDouble()).abs() > .000001) {
        _message(
          '${product.productName} is serial tracked and requires whole units.',
        );
        return null;
      }

      final required = requiredDouble.round();
      if (required <= 0) continue;

      final available = await _restaurant.availableSerials(
        tenantId: widget.session.business.id,
        locationId: locationId,
        deviceId: deviceId,
        variantId: variantId,
        limit: 500,
      );

      if (available.length < required) {
        _message(
          '${product.productName} requires $required serial number(s), '
          'but only ${available.length} are available at this store.',
        );
        return null;
      }

      final search = TextEditingController();
      final selected = <String>{};

      if (!mounted) {
        search.dispose();
        return null;
      }

      final chosen = await showThqDialog<List<String>>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setLocalState) {
            final query = search.text.trim().toLowerCase();
            final visible = available.where((row) {
              final serial = row['serial_number']?.toString() ?? '';
              return query.isEmpty || serial.toLowerCase().contains(query);
            }).toList();

            return AlertDialog(
              title: Text('Select Serial Number${required == 1 ? '' : 's'}'),
              content: SizedBox(
                width: 560,
                height: 480,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      product!.productName,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'Select exactly $required available serial '
                      'number${required == 1 ? '' : 's'}.',
                      style: TextStyle(
                        fontSize: 11,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 9),
                    TextField(
                      controller: search,
                      onChanged: (_) => setLocalState(() {}),
                      decoration: const InputDecoration(
                        labelText: 'Search serial number',
                        prefixIcon: Icon(Icons.search_rounded),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: ListView.builder(
                        itemCount: visible.length,
                        itemBuilder: (context, index) {
                          final serial =
                              visible[index]['serial_number']?.toString() ?? '';
                          final checked = selected.contains(serial);
                          final blocked =
                              !checked && selected.length >= required;
                          return CheckboxListTile(
                            dense: true,
                            value: checked,
                            onChanged: blocked
                                ? null
                                : (value) {
                                    setLocalState(() {
                                      if (value == true) {
                                        selected.add(serial);
                                      } else {
                                        selected.remove(serial);
                                      }
                                    });
                                  },
                            title: Text(
                              serial,
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '${selected.length} / $required selected',
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: selected.length == required
                            ? Theme.of(context).colorScheme.primary
                            : Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Cancel'),
                ),
                FilledButton.icon(
                  onPressed: selected.length == required
                      ? () => Navigator.pop(
                          dialogContext,
                          selected.toList(growable: false),
                        )
                      : null,
                  icon: const Icon(Icons.check_rounded, size: 16),
                  label: const Text('Use Selected Serials'),
                ),
              ],
            );
          },
        ),
      );

      search.dispose();

      if (chosen == null) return null;

      assignments.add({
        'order_item_id': item['id']?.toString(),
        'serial_numbers': chosen,
        'batches': const <Map<String, dynamic>>[],
      });
    }

    return assignments;
  }

  Future<void> _bill(Map<String, dynamic> order) async {
    final deviceId = _deviceId;
    if (deviceId == null) {
      _message('This POS is not registered.');
      return;
    }

    try {
      final detail = await _restaurant.detail(
        widget.session.business.id,
        order['id'].toString(),
        deviceId,
      );
      if (!mounted) return;

      final orderMap = Map<String, dynamic>.from(detail['order'] as Map);
      final itemRows = (detail['items'] as List? ?? const [])
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();

      double subtotal = 0;
      double discount = 0;
      double tax = 0;

      for (final item in itemRows) {
        final quantity =
            (item['quantity'] as num?)?.toDouble() ??
            double.tryParse('${item['quantity']}') ??
            0;
        final cancelled =
            (item['cancelled_quantity'] as num?)?.toDouble() ??
            double.tryParse('${item['cancelled_quantity']}') ??
            0;
        final activeQuantity = (quantity - cancelled)
            .clamp(0.0, double.infinity)
            .toDouble();
        final unitPrice =
            (item['unit_price'] as num?)?.toDouble() ??
            double.tryParse('${item['unit_price']}') ??
            0;
        final storedDiscount =
            (item['discount_amount'] as num?)?.toDouble() ??
            double.tryParse('${item['discount_amount']}') ??
            0;
        final taxRate =
            (item['tax_rate'] as num?)?.toDouble() ??
            double.tryParse('${item['tax_rate']}') ??
            0;

        final activeDiscount = quantity <= 0
            ? 0.0
            : storedDiscount * (activeQuantity / quantity);
        final gross = activeQuantity * unitPrice;
        final taxable = (gross - activeDiscount)
            .clamp(0.0, double.infinity)
            .toDouble();

        subtotal += gross;
        discount += activeDiscount;
        tax += taxable * taxRate / 100.0;
      }

      subtotal = double.parse(subtotal.toStringAsFixed(2));
      discount = double.parse(discount.toStringAsFixed(2));
      tax = double.parse(tax.toStringAsFixed(2));
      final storedTotal = double.parse(
        (subtotal - discount + tax).toStringAsFixed(2),
      );

      final initialCustomerId =
          orderMap['customer_id']?.toString() ?? _walkIn?.id;
      if (initialCustomerId == null) {
        throw Exception('Choose a customer before billing.');
      }

      final choice = await _restaurantBillingDialog(
        order: orderMap,
        orderNumber: order['order_number']?.toString() ?? 'Restaurant Order',
        itemRows: itemRows,
        subtotal: subtotal,
        discount: discount,
        tax: tax,
        total: storedTotal,
        initialCustomerId: initialCustomerId,
        initialNote: orderMap['order_note']?.toString() ?? '',
      );
      if (choice == null || !mounted) return;

      final trackingAssignments = await _restaurantTrackingAssignments(
        itemRows,
      );
      if (trackingAssignments == null || !mounted) return;

      if (choice.customerId != initialCustomerId ||
          choice.note.trim() !=
              (orderMap['order_note']?.toString().trim() ?? '')) {
        await _restaurant.updateOrder(
          tenantId: widget.session.business.id,
          orderId: order['id'].toString(),
          deviceId: deviceId,
          customerId: choice.customerId,
          orderNote: choice.note.trim(),
        );
      }

      final sale = await _restaurant.billOrderCommercialV610(
        tenantId: widget.session.business.id,
        orderId: order['id'].toString(),
        deviceId: deviceId,
        customerId: choice.customerId,
        dueDate: choice.dueDate,
        paymentAllocations: choice.paymentAllocations,
        trackingAssignments: trackingAssignments,
        discountType: choice.discountType,
        discountValue: choice.discountValue,
        chargeSelections: choice.chargeSelections,
        notes: choice.note,
      );

      final saleNumber =
          sale['sale_number']?.toString() ?? sale['number']?.toString() ?? '';
      final saleId = sale['sale_id']?.toString() ?? '';
      final snapshotId = sale['gst_snapshot_id']?.toString() ?? '';
      final journalId = sale['journal_id']?.toString() ?? '';

      if (saleNumber.isEmpty ||
          saleId.isEmpty ||
          snapshotId.isEmpty ||
          journalId.isEmpty) {
        throw Exception(
          'Restaurant sale did not return complete Sales / GST / '
          'Accounting evidence.',
        );
      }

      final payments = sale['payments'] is Map
          ? Map<String, dynamic>.from(sale['payments'] as Map)
          : <String, dynamic>{};

      final settled =
          (payments['settled_amount'] as num?)?.toDouble() ??
          double.tryParse('${payments['settled_amount']}') ??
          0;
      final credit =
          (payments['credit_amount'] as num?)?.toDouble() ??
          double.tryParse('${payments['credit_amount']}') ??
          0;
      final change =
          (payments['change_amount'] as num?)?.toDouble() ??
          double.tryParse('${payments['change_amount']}') ??
          0;

      if (!mounted) return;

      _message(
        credit > .005
            ? '$saleNumber posted. Paid ${_money(settled)} | '
                  'Credit ${_money(credit)}.'
            : change > .005
            ? '$saleNumber posted. Cash change ${_money(change)}.'
            : '$saleNumber posted to Sales, GST and Accounts.',
      );

      await _load();
    } catch (error) {
      _message(error.toString());
    }
  }

  Future<_RestaurantBillingChoice?> _restaurantBillingDialog({
    required Map<String, dynamic> order,
    required String orderNumber,
    required List<Map<String, dynamic>> itemRows,
    required double subtotal,
    required double discount,
    required double tax,
    required double total,
    required String initialCustomerId,
    required String initialNote,
  }) async {
    final locationId = _locationId;
    final deviceId = _deviceId;
    if (locationId == null || deviceId == null) {
      _message('This POS is not registered to a Restaurant location.');
      return null;
    }

    double number(dynamic value, [double fallback = 0]) =>
        (value as num?)?.toDouble() ?? double.tryParse('$value') ?? fallback;

    double activeQuantity(Map<String, dynamic> item) {
      final quantity = number(item['quantity']);
      final cancelled = number(item['cancelled_quantity']);
      return (quantity - cancelled).clamp(0.0, double.infinity).toDouble();
    }

    final commercialItems = <Map<String, dynamic>>[];
    for (final item in itemRows) {
      final quantity = activeQuantity(item);
      if (quantity <= 0.000001) continue;

      final originalQuantity = number(item['quantity']);
      final originalDiscount = number(item['discount_amount']);
      final proratedDiscount = originalQuantity <= 0
          ? 0.0
          : originalDiscount * (quantity / originalQuantity);

      commercialItems.add(<String, dynamic>{
        'variant_id': item['variant_id']?.toString(),
        'quantity': quantity,
        'unit_price': number(item['unit_price']),
        'discount_amount': proratedDiscount,
        'tax_rate': number(item['tax_rate']),
      });
    }

    if (commercialItems.isEmpty) {
      _message('Restaurant order has no billable items.');
      return null;
    }

    String orderType =
        order['order_type']?.toString().trim().toLowerCase() ?? 'dine_in';
    if (!const {
      'dine_in',
      'takeaway',
      'delivery',
      'sale',
    }.contains(orderType)) {
      orderType = 'dine_in';
    }

    bool additionalChargesEnabled;
    List<Map<String, dynamic>> catalog;
    try {
      additionalChargesEnabled = await _commercial.additionalChargesEnabled(
        tenantId: widget.session.business.id,
      );
      catalog = additionalChargesEnabled
          ? await _commercial.chargeCatalog(
              tenantId: widget.session.business.id,
              locationId: locationId,
              deviceId: deviceId,
            )
          : const <Map<String, dynamic>>[];
    } catch (error) {
      _message('Commercial charge catalogue unavailable: $error');
      return null;
    }

    if (!mounted) return null;

    final noteController = TextEditingController(text: initialNote);
    final discountController = TextEditingController(text: '0.00');
    final chargeAmountController = TextEditingController(text: '0.00');

    String customerId = initialCustomerId;
    DateTime dueDate = DateTime.now().add(const Duration(days: 30));
    List<Map<String, dynamic>> allocations = const [];

    String discountType = 'none';
    List<Map<String, dynamic>> chargeSelections = const [];
    String? chargeToAdd = catalog.isNotEmpty
        ? catalog.first['id']?.toString()
        : null;
    if (catalog.isNotEmpty) {
      chargeAmountController.text = number(
        catalog.first['selling_price'],
      ).toStringAsFixed(2);
    }

    Map<String, dynamic>? quote;
    String? quoteError;
    var quoteBusy = false;
    var quoteToken = 0;

    String quantityText(double value) {
      if ((value - value.roundToDouble()).abs() < .000001) {
        return value.toStringAsFixed(0);
      }
      return value.toStringAsFixed(2);
    }

    Customer? selectedCustomer() {
      for (final customer in _customerRows) {
        if (customer.id == customerId) return customer;
      }
      return null;
    }

    Future<Map<String, dynamic>> fetchQuote() async {
      final result = await _commercial.quote(
        tenantId: widget.session.business.id,
        locationId: locationId,
        deviceId: deviceId,
        orderType: orderType,
        items: commercialItems,
        discountType: discountType,
        discountValue: double.tryParse(discountController.text.trim()) ?? 0.0,
        chargeSelections: chargeSelections,
      );
      return result;
    }

    try {
      quote = await fetchQuote();
    } catch (error) {
      quoteError = error.toString();
    }

    if (!mounted) {
      noteController.dispose();
      discountController.dispose();
      chargeAmountController.dispose();
      return null;
    }

    final result = await showThqDialog<_RestaurantBillingChoice>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final scheme = Theme.of(context).colorScheme;
          final media = MediaQuery.sizeOf(context);

          Future<void> refreshQuote() async {
            final token = ++quoteToken;
            setDialogState(() {
              quoteBusy = true;
              quoteError = null;
            });

            try {
              final next = await fetchQuote();
              if (!dialogContext.mounted || token != quoteToken) return;
              setDialogState(() {
                quote = next;
                quoteBusy = false;
                allocations = const [];
              });
            } catch (error) {
              if (!dialogContext.mounted || token != quoteToken) return;
              setDialogState(() {
                quoteBusy = false;
                quoteError = error.toString();
              });
            }
          }

          bool selectedCharge(String id) =>
              chargeSelections.any((row) => row['charge_id']?.toString() == id);

          void addSelectedCharge() {
            final id = chargeToAdd;
            if (id == null || id.isEmpty || selectedCharge(id)) return;

            final amount =
                double.tryParse(chargeAmountController.text.trim()) ?? -1;
            if (amount < 0) {
              ScaffoldMessenger.of(dialogContext).showSnackBar(
                const SnackBar(
                  content: Text(
                    'Enter a valid non-negative additional charge amount.',
                  ),
                ),
              );
              return;
            }

            final next = chargeSelections
                .map((row) => Map<String, dynamic>.from(row))
                .toList();
            next.add(<String, dynamic>{
              'charge_id': id,
              'quantity': 1.0,
              'amount': amount,
            });

            setDialogState(() => chargeSelections = next);
            refreshQuote();
          }

          void removeCharge(String id) {
            setDialogState(() {
              chargeSelections = chargeSelections
                  .where((row) => row['charge_id']?.toString() != id)
                  .map((row) => Map<String, dynamic>.from(row))
                  .toList(growable: false);
            });
            refreshQuote();
          }

          final totalsRaw = quote?['totals'];
          final quoteTotals = totalsRaw is Map
              ? Map<String, dynamic>.from(totalsRaw)
              : const <String, dynamic>{};

          final currentSubtotal = number(quoteTotals['subtotal'], subtotal);
          final currentDiscount = number(quoteTotals['discount'], discount);
          final currentTax = number(quoteTotals['tax'], tax);
          final beforeRoundOff = number(quoteTotals['before_round_off'], total);
          final roundOff = number(
            quoteTotals['automatic_round_off'],
            double.parse(
              (beforeRoundOff.roundToDouble() - beforeRoundOff).toStringAsFixed(
                2,
              ),
            ),
          );
          final finalTotal = number(
            quoteTotals['grand_total'],
            double.parse((beforeRoundOff + roundOff).toStringAsFixed(2)),
          );

          final classifiedChargeTotal = number(
            quote?['classified_charge_total'],
          );
          final documentDiscount = number(quote?['document_discount_total']);
          final chargeBreakdown =
              (quote?['charge_breakdown'] as List? ?? const [])
                  .whereType<Map>()
                  .map((row) => Map<String, dynamic>.from(row))
                  .toList(growable: false);

          final customer = selectedCustomer();

          var remaining = finalTotal;
          var cashChange = 0.0;
          var creditAmount = 0.0;
          var nonCashOverpayment = false;

          for (final allocation in allocations) {
            final method = allocation['method_code']?.toString() ?? '';
            final tendered =
                (allocation['tendered_amount'] as num?)?.toDouble() ??
                double.tryParse('${allocation['tendered_amount']}') ??
                0;
            if (tendered <= 0) continue;

            final used = tendered > remaining ? remaining : tendered;
            if (method == 'cash' && tendered > used) {
              cashChange += tendered - used;
            } else if (method != 'cash' &&
                method != 'credit' &&
                tendered > remaining + .005) {
              nonCashOverpayment = true;
            }
            if (method == 'credit') creditAmount += used;
            remaining = (remaining - used).clamp(0.0, finalTotal).toDouble();
          }

          final creditBlocked =
              creditAmount > .005 && (customer?.isWalkIn ?? true);
          final canConfirm =
              quote != null &&
              !quoteBusy &&
              quoteError == null &&
              finalTotal >= 0 &&
              allocations.isNotEmpty &&
              remaining <= .005 &&
              !creditBlocked &&
              !nonCashOverpayment;

          Future<void> chooseDueDate() async {
            final picked = await showDatePicker(
              context: dialogContext,
              initialDate: dueDate,
              firstDate: DateTime.now(),
              lastDate: DateTime.now().add(const Duration(days: 3650)),
              helpText: 'Credit due date',
            );
            if (picked != null) {
              setDialogState(() => dueDate = picked);
            }
          }

          String dueText() {
            final day = dueDate.day.toString().padLeft(2, '0');
            final month = dueDate.month.toString().padLeft(2, '0');
            return '$day/$month/${dueDate.year}';
          }

          Widget amountRow(
            String label,
            double value, {
            bool strong = false,
            Color? valueColor,
          }) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      color: strong
                          ? scheme.onSurface
                          : scheme.onSurfaceVariant,
                      fontSize: strong ? 12 : 11,
                      fontWeight: strong ? FontWeight.w600 : FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    _money(value),
                    style: TextStyle(
                      color: valueColor ?? scheme.onSurface,
                      fontSize: strong ? 15 : 11,
                      fontWeight: strong ? FontWeight.w600 : FontWeight.w700,
                    ),
                  ),
                ],
              ),
            );
          }

          Widget itemPanel() {
            return Container(
              decoration: BoxDecoration(
                color: scheme.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: scheme.outlineVariant),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    height: 46,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    color: scheme.surfaceContainerLowest,
                    child: Row(
                      children: [
                        Icon(
                          Icons.receipt_long_outlined,
                          size: 18,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            'Order $orderNumber',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: scheme.onSurface,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, color: scheme.outlineVariant),
                  Expanded(
                    child: ListView.separated(
                      padding: const EdgeInsets.all(10),
                      itemCount: itemRows.length,
                      separatorBuilder: (_, _) =>
                          Divider(height: 12, color: scheme.outlineVariant),
                      itemBuilder: (context, index) {
                        final item = itemRows[index];
                        final quantity = number(item['quantity']);
                        final cancelled = number(item['cancelled_quantity']);
                        final activeQty = (quantity - cancelled)
                            .clamp(0.0, double.infinity)
                            .toDouble();
                        final unitPrice = number(item['unit_price']);
                        final storedDiscount = number(item['discount_amount']);
                        final activeDiscount = quantity <= 0
                            ? 0.0
                            : storedDiscount * (activeQty / quantity);
                        final taxRate = number(item['tax_rate']);
                        final taxable = (activeQty * unitPrice - activeDiscount)
                            .clamp(0.0, double.infinity)
                            .toDouble();
                        final lineTotal = taxable * (1 + taxRate / 100.0);

                        final name =
                            item['product_name']?.toString() ??
                            item['variant_name']?.toString() ??
                            _restaurantProductLabel(
                              item['variant_id']?.toString(),
                            );

                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              width: 42,
                              height: 42,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: scheme.primaryContainer,
                                borderRadius: BorderRadius.circular(9),
                              ),
                              child: Text(
                                '${quantityText(activeQty)}x',
                                style: TextStyle(
                                  color: scheme.onPrimaryContainer,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(width: 9),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    name,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: scheme.onSurface,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${_money(unitPrice)} | '
                                    'Tax ${taxRate.toStringAsFixed(0)}%',
                                    style: TextStyle(
                                      color: scheme.onSurfaceVariant,
                                      fontSize: 11,
                                    ),
                                  ),
                                  if (activeDiscount > .005)
                                    Text(
                                      'Line discount ${_money(activeDiscount)}',
                                      style: TextStyle(
                                        color: scheme.primary,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              _money(lineTotal),
                              style: TextStyle(
                                color: scheme.onSurface,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                  Divider(height: 1, color: scheme.outlineVariant),
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      children: [
                        amountRow('Subtotal', currentSubtotal),
                        if (currentDiscount > .005)
                          amountRow(
                            'Total discount',
                            -currentDiscount,
                            valueColor: scheme.primary,
                          ),
                        if (documentDiscount > .005)
                          amountRow(
                            'Order discount',
                            -documentDiscount,
                            valueColor: scheme.primary,
                          ),
                        if (classifiedChargeTotal > .005)
                          amountRow(
                            'Additional charges',
                            classifiedChargeTotal,
                            valueColor: scheme.tertiary,
                          ),
                        amountRow('Tax', currentTax),
                        if (roundOff.abs() > .0001)
                          amountRow('Round off', roundOff),
                        const Divider(height: 16),
                        amountRow('Final Total', finalTotal, strong: true),
                      ],
                    ),
                  ),
                ],
              ),
            );
          }

          Widget pricingSection() {
            String chargeLabel(Map<String, dynamic> charge) {
              final kind = (charge['charge_kind']?.toString() ?? 'other')
                  .replaceAll('_', ' ')
                  .toUpperCase();
              final name =
                  charge['name']?.toString() ??
                  charge['code']?.toString() ??
                  'Charge';
              final price = number(charge['selling_price']);
              return '$kind â€¢ $name â€¢ ${_money(price)}';
            }

            void selectCharge(String? value) {
              Map<String, dynamic>? charge;
              for (final row in catalog) {
                if (row['id']?.toString() == value) {
                  charge = row;
                  break;
                }
              }
              setDialogState(() {
                chargeToAdd = value;
                chargeAmountController.text = charge == null
                    ? '0.00'
                    : number(charge['selling_price']).toStringAsFixed(2);
              });
            }

            return Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.price_change_outlined,
                        size: 17,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 7),
                      const Expanded(
                        child: Text(
                          'Discount & Additional Charges',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (quoteBusy)
                        const SizedBox(
                          width: 15,
                          height: 15,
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
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      SizedBox(
                        width: 132,
                        child: DropdownButtonFormField<String>(
                          isExpanded: true,
                          initialValue: discountType,
                          dropdownColor: scheme.surface,
                          style: TextStyle(color: scheme.onSurface),
                          decoration: const InputDecoration(
                            labelText: 'Discount',
                            isDense: true,
                          ),
                          items: const [
                            DropdownMenuItem(
                              value: 'none',
                              child: Text('None'),
                            ),
                            DropdownMenuItem(
                              value: 'fixed',
                              child: Text('Fixed â‚¹'),
                            ),
                            DropdownMenuItem(
                              value: 'percent',
                              child: Text('Percent %'),
                            ),
                          ],
                          onChanged: quoteBusy
                              ? null
                              : (value) {
                                  if (value == null) return;
                                  setDialogState(() {
                                    discountType = value;
                                    allocations = const [];
                                    if (value == 'none') {
                                      discountController.text = '0.00';
                                    }
                                  });
                                  refreshQuote();
                                },
                        ),
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: TextField(
                          controller: discountController,
                          enabled: !quoteBusy && discountType != 'none',
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: InputDecoration(
                            labelText: discountType == 'percent'
                                ? 'Discount %'
                                : 'Discount amount',
                            isDense: true,
                          ),
                          onSubmitted: (_) => refreshQuote(),
                        ),
                      ),
                      const SizedBox(width: 7),
                      IconButton.filledTonal(
                        tooltip: 'Recalculate',
                        onPressed: quoteBusy ? null : refreshQuote,
                        icon: const Icon(Icons.calculate_outlined, size: 17),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    key: ValueKey(
                      'restaurant-additional-${chargeToAdd ?? ''}-'
                      '${catalog.length}',
                    ),
                    initialValue: chargeToAdd,
                    isExpanded: true,
                    dropdownColor: scheme.surface,
                    style: TextStyle(
                      color: scheme.onSurface,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Additional charge',
                      hintText: 'Packaging / Delivery / Service...',
                      isDense: true,
                    ),
                    items: catalog
                        .map(
                          (charge) => DropdownMenuItem<String>(
                            value: charge['id']?.toString(),
                            child: Text(
                              chargeLabel(charge),
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: scheme.onSurface),
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: catalog.isEmpty || quoteBusy
                        ? null
                        : selectCharge,
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: chargeAmountController,
                          enabled: !quoteBusy && catalog.isNotEmpty,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Charge amount before GST',
                            prefixIcon: Icon(Icons.currency_rupee, size: 16),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 7),
                      FilledButton.tonalIcon(
                        onPressed:
                            catalog.isEmpty ||
                                quoteBusy ||
                                chargeToAdd == null ||
                                selectedCharge(chargeToAdd!)
                            ? null
                            : addSelectedCharge,
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('Add'),
                      ),
                    ],
                  ),
                  if (catalog.isEmpty) ...[
                    const SizedBox(height: 5),
                    Text(
                      additionalChargesEnabled
                          ? 'No additional charge is configured yet. Add one '
                                'from Products â†’ Additional Charges.'
                          : 'Additional Charges are disabled in Business Settings.',
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  if (chargeSelections.isNotEmpty) ...[
                    const SizedBox(height: 7),
                    Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      children: chargeSelections.map((selection) {
                        final id = selection['charge_id']?.toString() ?? '';
                        Map<String, dynamic>? charge;
                        for (final row in catalog) {
                          if (row['id']?.toString() == id) {
                            charge = row;
                            break;
                          }
                        }
                        final label =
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
                            '$label ${_money(amount)}',
                            style: TextStyle(color: scheme.onSurface),
                          ),
                          onDeleted: quoteBusy ? null : () => removeCharge(id),
                        );
                      }).toList(),
                    ),
                  ],
                  if (chargeBreakdown.isNotEmpty) ...[
                    const SizedBox(height: 7),
                    Text(
                      'Applied including GST: ${chargeBreakdown.map((row) {
                        final name = row['name']?.toString() ?? row['code']?.toString() ?? 'Charge';
                        return '$name ${_money(row['line_total'])}';
                      }).join(' â€¢ ')}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  if (quoteError != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      quoteError!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: scheme.error,
                      ),
                    ),
                  ],
                ],
              ),
            );
          }

          Widget paymentPanel() {
            return Container(
              decoration: BoxDecoration(
                color: scheme.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Customer & Payment',
                      style: TextStyle(
                        color: scheme.onSurface,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      initialValue: customerId,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Customer',
                        prefixIcon: Icon(Icons.person_outline),
                      ),
                      items: _customerRows
                          .map(
                            (row) => DropdownMenuItem<String>(
                              value: row.id,
                              child: Text(
                                row.isWalkIn
                                    ? '${row.name} (Default)'
                                    : row.name,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (value) {
                        if (value == null) return;
                        setDialogState(() {
                          customerId = value;
                          allocations = const [];
                        });
                      },
                    ),
                    const SizedBox(height: 9),
                    pricingSection(),
                    const SizedBox(height: 9),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerLowest,
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(color: scheme.outlineVariant),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.exposure_zero_outlined,
                            size: 17,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text(
                              'Automatic Round Off',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          Text(
                            _money(roundOff),
                            style: TextStyle(
                              color: scheme.onSurface,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    MultiPaymentEditor(
                      key: ValueKey(
                        'restaurant-pay-'
                        '${customerId}_${finalTotal.toStringAsFixed(2)}',
                      ),
                      tenantId: widget.session.business.id,
                      total: finalTotal,
                      customerIsWalkIn: customer?.isWalkIn ?? true,
                      customerName: customer?.name ?? '',
                      initialAllocations: allocations,
                      onChanged: (value) {
                        setDialogState(() {
                          allocations = value
                              .map((row) => Map<String, dynamic>.from(row))
                              .toList(growable: false);
                        });
                      },
                    ),
                    if (creditAmount > .005) ...[
                      const SizedBox(height: 10),
                      OutlinedButton.icon(
                        onPressed: chooseDueDate,
                        icon: const Icon(Icons.event_outlined, size: 16),
                        label: Text('Credit due: ${dueText()}'),
                      ),
                    ],
                    const SizedBox(height: 10),
                    TextField(
                      controller: noteController,
                      minLines: 2,
                      maxLines: 3,
                      decoration: const InputDecoration(
                        labelText: 'Invoice / order notes',
                        prefixIcon: Icon(Icons.sticky_note_2_outlined),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerLowest,
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(color: scheme.outlineVariant),
                      ),
                      child: Column(
                        children: [
                          amountRow('Invoice total', finalTotal, strong: true),
                          if (creditAmount > .005)
                            amountRow(
                              'Account credit',
                              creditAmount,
                              valueColor: scheme.primary,
                            ),
                          if (cashChange > .005)
                            amountRow(
                              'Cash change',
                              cashChange,
                              valueColor: Theme.of(context).colorScheme.primary,
                            ),
                          if (remaining > .005)
                            amountRow(
                              'Remaining',
                              remaining,
                              valueColor: scheme.error,
                            ),
                        ],
                      ),
                    ),
                    if (creditBlocked) ...[
                      const SizedBox(height: 8),
                      Text(
                        'Credit requires a named customer.',
                        style: TextStyle(
                          color: scheme.error,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                    if (nonCashOverpayment) ...[
                      const SizedBox(height: 8),
                      Text(
                        'Electronic payment cannot exceed the remaining total.',
                        style: TextStyle(
                          color: scheme.error,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          }

          return Dialog(
            insetPadding: const EdgeInsets.all(18),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              width: (media.width * .94).clamp(920.0, 1450.0).toDouble(),
              height: (media.height * .90).clamp(650.0, 920.0).toDouble(),
              child: Column(
                children: [
                  Container(
                    height: 62,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    decoration: BoxDecoration(
                      color: scheme.surface,
                      border: Border(
                        bottom: BorderSide(color: scheme.outlineVariant),
                      ),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 4,
                          height: 30,
                          decoration: BoxDecoration(
                            color: scheme.primary,
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Restaurant POS Checkout',
                            style: TextStyle(
                              color: scheme.onSurface,
                              fontSize: 17,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        _RestaurantCheckoutStep(
                          number: '1',
                          label: 'Order',
                          active: false,
                          complete: true,
                        ),
                        const SizedBox(width: 6),
                        _RestaurantCheckoutStep(
                          number: '2',
                          label: 'Bill & Pay',
                          active: true,
                          complete: false,
                        ),
                        const SizedBox(width: 6),
                        _RestaurantCheckoutStep(
                          number: '3',
                          label: 'Confirm',
                          active: false,
                          complete: false,
                        ),
                        const SizedBox(width: 10),
                        IconButton(
                          tooltip: 'Close',
                          onPressed: () => Navigator.pop(dialogContext),
                          icon: const Icon(Icons.close_rounded),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          if (constraints.maxWidth >= 980) {
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(flex: 54, child: itemPanel()),
                                const SizedBox(width: 9),
                                Expanded(flex: 46, child: paymentPanel()),
                              ],
                            );
                          }

                          return Column(
                            children: [
                              Expanded(flex: 43, child: itemPanel()),
                              const SizedBox(height: 8),
                              Expanded(flex: 57, child: paymentPanel()),
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.fromLTRB(14, 9, 14, 12),
                    decoration: BoxDecoration(
                      color: scheme.surface,
                      border: Border(
                        top: BorderSide(color: scheme.outlineVariant),
                      ),
                    ),
                    child: Row(
                      children: [
                        TextButton(
                          onPressed: () => Navigator.pop(dialogContext),
                          child: const Text('Cancel'),
                        ),
                        const Spacer(),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              'Final total',
                              style: TextStyle(
                                color: scheme.onSurfaceVariant,
                                fontSize: 11,
                              ),
                            ),
                            Text(
                              _money(finalTotal),
                              style: TextStyle(
                                color: scheme.onSurface,
                                fontSize: 17,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(width: 12),
                        FilledButton.icon(
                          onPressed: canConfirm
                              ? () => Navigator.pop(
                                  dialogContext,
                                  _RestaurantBillingChoice(
                                    customerId: customerId,
                                    paymentAllocations: allocations
                                        .map(
                                          (row) =>
                                              Map<String, dynamic>.from(row),
                                        )
                                        .toList(growable: false),
                                    dueDate: creditAmount > .005
                                        ? dueDate
                                        : null,
                                    roundOff: roundOff,
                                    note: noteController.text,
                                    discountType: discountType,
                                    discountValue:
                                        double.tryParse(
                                          discountController.text.trim(),
                                        ) ??
                                        0.0,
                                    chargeSelections: chargeSelections
                                        .map(
                                          (row) =>
                                              Map<String, dynamic>.from(row),
                                        )
                                        .toList(growable: false),
                                  ),
                                )
                              : null,
                          icon: const Icon(
                            Icons.check_circle_outline,
                            size: 17,
                          ),
                          label: const Text('Confirm & Create Sales Invoice'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    noteController.dispose();
    discountController.dispose();
    chargeAmountController.dispose();
    return result;
  }

  Widget _orderCard(Map<String, dynamic> order, {bool compact = false}) {
    final scheme = Theme.of(context).colorScheme;
    final status = (order['status'] ?? 'open').toString();
    final orderType = order['order_type']?.toString() ?? 'dine_in';
    final isClosed = status == 'billed' || status == 'cancelled';
    final tableName = order['table_name']?.toString().trim() ?? '';
    final tableOrType = tableName.isNotEmpty
        ? tableName
        : orderType.replaceAll('_', ' ');

    Color statusColor() {
      switch (status) {
        case 'preparing':
          return context.thqSemanticColors.warning;
        case 'ready':
          return Theme.of(context).colorScheme.primary;
        case 'served':
          return const Color(0xFF0F8B8D);
        case 'cancelled':
          return scheme.error;
        case 'billed':
          return scheme.outline;
        case 'sent_to_kitchen':
          return const Color(0xFF3D63DD);
        default:
          return scheme.primary;
      }
    }

    String statusLabel() => status.replaceAll('_', ' ').toUpperCase();

    String nextActionLabel() {
      if (status == 'open' || status == 'sent_to_kitchen') {
        return 'Start Prep';
      }
      if (status == 'preparing') return 'Mark Ready';
      if (status == 'ready') return 'Mark Served';
      return '';
    }

    IconData nextActionIcon() {
      if (status == 'open' || status == 'sent_to_kitchen') {
        return Icons.soup_kitchen_outlined;
      }
      if (status == 'preparing') return Icons.task_alt_rounded;
      return Icons.room_service_outlined;
    }

    Future<void> advanceStatus() async {
      if (status == 'open' || status == 'sent_to_kitchen') {
        await _setStatus(order, 'preparing');
      } else if (status == 'preparing') {
        await _setStatus(order, 'ready');
      } else if (status == 'ready') {
        await _setStatus(order, 'served');
      }
    }

    final waiter = order['waiter_name']?.toString().trim() ?? '';
    final customer = order['customer_name']?.toString().trim() ?? '';
    final guests =
        (order['guest_count'] as num?)?.toInt() ??
        int.tryParse('${order['guest_count']}') ??
        1;
    final prep =
        (order['preparation_minutes'] as num?)?.toInt() ??
        int.tryParse('${order['preparation_minutes']}') ??
        0;
    final note = order['order_note']?.toString().trim() ?? '';
    final color = statusColor();

    if (compact) {
      return Container(
        margin: const EdgeInsets.only(bottom: 4),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: scheme.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '${order['order_number'] ?? 'Order'} - $tableOrType',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: scheme.onSurface,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: color.withValues(alpha: .12),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                statusLabel(),
                style: TextStyle(
                  color: color,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 7),
            Text(
              _money(order['total']),
              style: TextStyle(
                color: scheme.onSurface,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.outlineVariant),
        boxShadow: const [
          BoxShadow(
            blurRadius: 5,
            offset: Offset(0, 1),
            color: Color(0x10000000),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 9),
            decoration: BoxDecoration(
              color: color.withValues(alpha: .055),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(12),
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: .12),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Icon(
                    orderType == 'dine_in'
                        ? Icons.table_restaurant_outlined
                        : orderType == 'delivery'
                        ? Icons.delivery_dining_outlined
                        : Icons.takeout_dining_outlined,
                    size: 18,
                    color: color,
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              '${order['order_number'] ?? 'Order'}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: scheme.onSurface,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(width: 7),
                          Flexible(
                            child: Text(
                              tableOrType,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: scheme.onSurfaceVariant,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        [
                          if (customer.isNotEmpty) customer,
                          '$guests guest${guests == 1 ? '' : 's'}',
                          if (waiter.isNotEmpty) 'Waiter $waiter',
                          'Prep $prep min',
                        ].join(' | '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: scheme.onSurfaceVariant,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: .13),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: color.withValues(alpha: .25)),
                  ),
                  child: Text(
                    statusLabel(),
                    style: TextStyle(
                      color: color,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  _money(order['total']),
                  style: TextStyle(
                    color: scheme.onSurface,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          if (note.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 7, 12, 0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.sticky_note_2_outlined,
                    size: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      note,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (!isClosed)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => _editOrder(order),
                    icon: const Icon(Icons.edit_outlined, size: 15),
                    label: const Text('Edit'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: () => _addItemsToOrder(order),
                    icon: const Icon(
                      Icons.add_shopping_cart_outlined,
                      size: 15,
                    ),
                    label: const Text('Add Items'),
                  ),
                  if (nextActionLabel().isNotEmpty)
                    FilledButton.tonalIcon(
                      onPressed: advanceStatus,
                      icon: Icon(nextActionIcon(), size: 15),
                      label: Text(nextActionLabel()),
                    ),
                  FilledButton.icon(
                    onPressed: () => _bill(order),
                    icon: const Icon(Icons.point_of_sale_outlined, size: 15),
                    label: const Text('Bill'),
                  ),
                  PopupMenuButton<String>(
                    tooltip: 'More order actions',
                    onSelected: (value) {
                      if (value == 'transfer_table') {
                        _transferOrderTable(order);
                      } else if (value == 'merge_order') {
                        _mergeRestaurantOrder(order);
                      } else if (value == 'split_order') {
                        _splitRestaurantOrder(order);
                      } else if (value == 'move_items') {
                        _moveItemsToExistingOrder(order);
                      } else if (value == 'void_item') {
                        _voidOrderItem(order);
                      } else if (value == 'cancelled') {
                        _setStatus(order, 'cancelled');
                      }
                    },
                    itemBuilder: (_) => [
                      if (orderType == 'dine_in')
                        const PopupMenuItem(
                          value: 'transfer_table',
                          child: Text('Move to Another Table'),
                        ),
                      if (orderType == 'dine_in')
                        const PopupMenuItem(
                          value: 'merge_order',
                          child: Text('Merge Tables / Orders'),
                        ),
                      if (orderType == 'dine_in')
                        const PopupMenuItem(
                          value: 'split_order',
                          child: Text('Split Table / Order'),
                        ),
                      if (orderType == 'dine_in')
                        const PopupMenuItem(
                          value: 'move_items',
                          child: Text('Move Selected Items'),
                        ),
                      const PopupMenuItem(
                        value: 'void_item',
                        child: Text('Void / Cancel Item'),
                      ),
                      const PopupMenuDivider(),
                      const PopupMenuItem(
                        value: 'cancelled',
                        child: Text('Cancel Order'),
                      ),
                    ],
                    child: IgnorePointer(
                      child: OutlinedButton.icon(
                        onPressed: () {},
                        icon: const Icon(Icons.more_horiz_rounded, size: 16),
                        label: const Text('More'),
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _editRestaurantFloorLayout(
    List<Map<String, dynamic>> sourceTables,
  ) async {
    if (!widget.session.hasPermission('restaurant.manage')) {
      _message('Restaurant manage permission required.');
      return;
    }

    final locationId = _locationId;
    final deviceId = _deviceId;
    if (locationId == null || deviceId == null) {
      _message('This system is not registered to a restaurant location.');
      return;
    }

    final working = sourceTables
        .map((table) => Map<String, dynamic>.from(table))
        .where((table) => table['active'] != false)
        .toList();

    String floorOf(Map<String, dynamic> table) {
      final floor = table['floor_name']?.toString().trim() ?? '';
      if (floor.isNotEmpty) return floor;
      final area = table['area']?.toString().trim() ?? '';
      return area.isEmpty ? 'Main Floor' : area;
    }

    double number(dynamic value, double fallback) {
      if (value is num) return value.toDouble();
      return double.tryParse('$value') ?? fallback;
    }

    bool flag(dynamic value, {bool fallback = false}) {
      if (value is bool) return value;
      if (value?.toString().toLowerCase() == 'true') return true;
      if (value?.toString().toLowerCase() == 'false') return false;
      return fallback;
    }

    void ensureAdvancedDefaults(Map<String, dynamic> table) {
      final shape = table['shape']?.toString() ?? 'rect';
      final square = shape == 'square' || shape == 'round';
      table['width_percent'] ??= square ? 11.0 : 14.0;
      table['height_percent'] ??= square ? 11.0 : 12.0;
      table['rotation_degrees'] ??= 0.0;
      table['layout_locked'] ??= false;
      table['layout_note'] ??= '';
    }

    for (final table in working) {
      ensureAdvancedDefaults(table);
    }

    final knownFloors = <String>{
      for (final table in working) floorOf(table),
    }.toList()..sort();

    if (knownFloors.isEmpty) {
      knownFloors.add('Main Floor');
    }

    var currentFloor =
        _restaurantFloorFilter != null &&
            knownFloors.contains(_restaurantFloorFilter)
        ? _restaurantFloorFilter!
        : knownFloors.first;

    bool showGrid = true;
    bool snapToGrid = true;
    String? selectedId;

    void ensureDefaultsForFloor(String floor) {
      final rows = working.where((table) => floorOf(table) == floor).toList();
      if (rows.isEmpty) return;

      final columns = rows.length <= 3
          ? rows.length
          : rows.length <= 8
          ? 4
          : 5;
      final safeColumns = columns <= 0 ? 1 : columns;
      final rowCount = (rows.length / safeColumns).ceil();

      for (var index = 0; index < rows.length; index++) {
        final table = rows[index];
        ensureAdvancedDefaults(table);
        if (table['position_x'] != null && table['position_y'] != null) {
          continue;
        }
        final column = index % safeColumns;
        final row = index ~/ safeColumns;
        table['position_x'] = safeColumns == 1
            ? 50.0
            : 6.0 + (88.0 * column / (safeColumns - 1));
        table['position_y'] = rowCount <= 1
            ? 45.0
            : 8.0 + (82.0 * row / (rowCount - 1));
      }
    }

    for (final floor in knownFloors) {
      ensureDefaultsForFloor(floor);
    }

    final initialRows = working
        .where((table) => floorOf(table) == currentFloor)
        .toList();
    if (initialRows.isNotEmpty) {
      selectedId = initialRows.first['id']?.toString();
    }

    double snap(double value) {
      final safe = value.clamp(0.0, 100.0).toDouble();
      if (!snapToGrid) return safe;
      return ((safe / 2).round() * 2).clamp(0, 100).toDouble();
    }

    final saved = await showThqDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setLocalState) {
          final scheme = Theme.of(context).colorScheme;

          final floorRows =
              working.where((table) => floorOf(table) == currentFloor).toList()
                ..sort((a, b) {
                  final aSort =
                      (a['sort_order'] as num?)?.toInt() ??
                      int.tryParse('${a['sort_order']}') ??
                      0;
                  final bSort =
                      (b['sort_order'] as num?)?.toInt() ??
                      int.tryParse('${b['sort_order']}') ??
                      0;
                  if (aSort != bSort) return aSort.compareTo(bSort);
                  return '${a['table_code']}'.compareTo('${b['table_code']}');
                });

          Map<String, dynamic>? selectedTable;
          for (final table in working) {
            if (table['id']?.toString() == selectedId) {
              selectedTable = table;
              break;
            }
          }

          Future<void> refreshWorking({String? selectTableId}) async {
            final rows = await _restaurant.tables(
              widget.session.business.id,
              locationId,
              deviceId,
            );
            if (!dialogContext.mounted) return;
            setLocalState(() {
              working
                ..clear()
                ..addAll(
                  rows
                      .where((table) => table['active'] != false)
                      .map((table) => Map<String, dynamic>.from(table)),
                );
              for (final table in working) {
                ensureAdvancedDefaults(table);
                final floor = floorOf(table);
                if (!knownFloors.contains(floor)) knownFloors.add(floor);
              }
              knownFloors.sort();
              if (selectTableId != null) selectedId = selectTableId;
              if (!knownFloors.contains(currentFloor) &&
                  knownFloors.isNotEmpty) {
                currentFloor = knownFloors.first;
              }
            });
          }

          Future<void> createFloor() async {
            final controller = TextEditingController();
            final result = await showThqDialog<String>(
              context: dialogContext,
              builder: (nameContext) => AlertDialog(
                title: const Text('New Floor / Area'),
                content: TextField(
                  controller: controller,
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: 'Floor name',
                    hintText: 'Example: Ground Floor',
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(nameContext),
                    child: const Text('Cancel'),
                  ),
                  FilledButton(
                    onPressed: () {
                      final value = controller.text.trim();
                      if (value.isNotEmpty) {
                        Navigator.pop(nameContext, value);
                      }
                    },
                    child: const Text('Add Floor'),
                  ),
                ],
              ),
            );
            controller.dispose();

            if (!dialogContext.mounted ||
                result == null ||
                result.trim().isEmpty) {
              return;
            }

            final value = result.trim();
            setLocalState(() {
              if (!knownFloors.contains(value)) {
                knownFloors.add(value);
                knownFloors.sort();
              }
              currentFloor = value;
              selectedId = null;
            });
          }

          Future<void> editTableDetails(Map<String, dynamic>? table) async {
            final creating = table == null;
            final code = TextEditingController(
              text: table?['table_code']?.toString() ?? '',
            );
            final name = TextEditingController(
              text: table?['name']?.toString() ?? '',
            );
            final capacity = TextEditingController(
              text: '${table?['capacity'] ?? 4}',
            );
            final area = TextEditingController(
              text: table?['area']?.toString() ?? currentFloor,
            );
            final note = TextEditingController(
              text: table?['layout_note']?.toString() ?? '',
            );

            String floor = table == null ? currentFloor : floorOf(table);
            String status =
                table?['operational_status']?.toString() ?? 'available';
            String shape = table?['shape']?.toString() ?? 'rect';

            final confirmed = await showThqDialog<bool>(
              context: dialogContext,
              builder: (detailsContext) => StatefulBuilder(
                builder: (context, setDetailsState) => AlertDialog(
                  title: Text(creating ? 'Add Restaurant Table' : 'Edit Table'),
                  content: SizedBox(
                    width: 620,
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: code,
                                  decoration: const InputDecoration(
                                    labelText: 'Table code',
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: TextField(
                                  controller: name,
                                  decoration: const InputDecoration(
                                    labelText: 'Display name',
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              SizedBox(
                                width: 120,
                                child: TextField(
                                  controller: capacity,
                                  keyboardType: TextInputType.number,
                                  decoration: const InputDecoration(
                                    labelText: 'Capacity',
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 9),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: area,
                                  decoration: const InputDecoration(
                                    labelText: 'Area / section',
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: DropdownButtonFormField<String>(
                                  initialValue: floor,
                                  isExpanded: true,
                                  decoration: const InputDecoration(
                                    labelText: 'Floor',
                                  ),
                                  items: knownFloors
                                      .map(
                                        (value) => DropdownMenuItem<String>(
                                          value: value,
                                          child: Text(value),
                                        ),
                                      )
                                      .toList(),
                                  onChanged: (value) {
                                    if (value != null) {
                                      setDetailsState(() => floor = value);
                                    }
                                  },
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 9),
                          Row(
                            children: [
                              Expanded(
                                child: DropdownButtonFormField<String>(
                                  isExpanded: true,
                                  initialValue: status,
                                  decoration: const InputDecoration(
                                    labelText: 'Operational status',
                                  ),
                                  items: const [
                                    DropdownMenuItem(
                                      value: 'available',
                                      child: Text('Available'),
                                    ),
                                    DropdownMenuItem(
                                      value: 'reserved',
                                      child: Text('Reserved'),
                                    ),
                                    DropdownMenuItem(
                                      value: 'cleaning',
                                      child: Text('Cleaning'),
                                    ),
                                    DropdownMenuItem(
                                      value: 'out_of_service',
                                      child: Text('Out of service'),
                                    ),
                                  ],
                                  onChanged: (value) {
                                    if (value != null) {
                                      setDetailsState(() => status = value);
                                    }
                                  },
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: DropdownButtonFormField<String>(
                                  isExpanded: true,
                                  initialValue: shape,
                                  decoration: const InputDecoration(
                                    labelText: 'Shape',
                                  ),
                                  items: const [
                                    DropdownMenuItem(
                                      value: 'rect',
                                      child: Text('Rectangle'),
                                    ),
                                    DropdownMenuItem(
                                      value: 'square',
                                      child: Text('Square'),
                                    ),
                                    DropdownMenuItem(
                                      value: 'round',
                                      child: Text('Round'),
                                    ),
                                  ],
                                  onChanged: (value) {
                                    if (value != null) {
                                      setDetailsState(() => shape = value);
                                    }
                                  },
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 9),
                          TextField(
                            controller: note,
                            minLines: 2,
                            maxLines: 3,
                            decoration: const InputDecoration(
                              labelText: 'Layout / service note',
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(detailsContext, false),
                      child: const Text('Cancel'),
                    ),
                    FilledButton.icon(
                      onPressed: () {
                        if (code.text.trim().isEmpty ||
                            name.text.trim().isEmpty ||
                            (int.tryParse(capacity.text.trim()) ?? 0) <= 0) {
                          return;
                        }
                        Navigator.pop(detailsContext, true);
                      },
                      icon: const Icon(Icons.save_outlined, size: 16),
                      label: Text(creating ? 'Add Table' : 'Save Changes'),
                    ),
                  ],
                ),
              ),
            );

            if (!dialogContext.mounted) {
              code.dispose();
              name.dispose();
              capacity.dispose();
              area.dispose();
              note.dispose();
              return;
            }

            if (confirmed == true) {
              try {
                final result = await _restaurant.saveAdvancedTable(
                  tenantId: widget.session.business.id,
                  tableId: table?['id']?.toString(),
                  locationId: locationId,
                  deviceId: deviceId,
                  code: code.text,
                  name: name.text,
                  capacity: int.tryParse(capacity.text.trim()) ?? 4,
                  area: area.text,
                  floorName: floor,
                  operationalStatus: status,
                  shape: shape,
                  positionX: table == null
                      ? 50
                      : number(table['position_x'], 50),
                  positionY: table == null
                      ? 50
                      : number(table['position_y'], 50),
                  widthPercent: table == null
                      ? (shape == 'rect' ? 14 : 11)
                      : number(table['width_percent'], 14),
                  heightPercent: table == null
                      ? (shape == 'rect' ? 12 : 11)
                      : number(table['height_percent'], 12),
                  rotationDegrees: table == null
                      ? 0
                      : number(table['rotation_degrees'], 0),
                  layoutLocked: table == null
                      ? false
                      : flag(table['layout_locked']),
                  layoutNote: note.text,
                );

                final savedTable = result['table'] is Map
                    ? Map<String, dynamic>.from(result['table'] as Map)
                    : <String, dynamic>{};
                final savedId = savedTable['id']?.toString();

                if (!dialogContext.mounted) return;
                await refreshWorking(selectTableId: savedId);
                if (!dialogContext.mounted) return;
                setLocalState(() {
                  currentFloor = floor;
                  if (!knownFloors.contains(floor)) {
                    knownFloors.add(floor);
                    knownFloors.sort();
                  }
                });
              } catch (error) {
                if (!dialogContext.mounted) return;
                ThqNotify.showSnackBar(
                  dialogContext,
                  SnackBar(content: Text(error.toString())),
                );
              }
            }

            code.dispose();
            name.dispose();
            capacity.dispose();
            area.dispose();
            note.dispose();
          }

          Future<void> duplicateSelected(Map<String, dynamic> table) async {
            final code = TextEditingController(
              text: '${table['table_code'] ?? 'TABLE'}_COPY',
            );
            final name = TextEditingController(
              text: '${table['name'] ?? 'Table'} Copy',
            );

            final confirmed = await showThqDialog<bool>(
              context: dialogContext,
              builder: (copyContext) => AlertDialog(
                title: const Text('Duplicate Table'),
                content: SizedBox(
                  width: 480,
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: code,
                          decoration: const InputDecoration(
                            labelText: 'New table code',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: name,
                          decoration: const InputDecoration(
                            labelText: 'New table name',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(copyContext, false),
                    child: const Text('Cancel'),
                  ),
                  FilledButton.icon(
                    onPressed: () {
                      if (code.text.trim().isNotEmpty &&
                          name.text.trim().isNotEmpty) {
                        Navigator.pop(copyContext, true);
                      }
                    },
                    icon: const Icon(Icons.copy_all_outlined, size: 16),
                    label: const Text('Duplicate'),
                  ),
                ],
              ),
            );

            if (!dialogContext.mounted) {
              code.dispose();
              name.dispose();
              return;
            }

            if (confirmed == true) {
              try {
                final result = await _restaurant.duplicateTable(
                  tenantId: widget.session.business.id,
                  tableId: table['id'].toString(),
                  deviceId: deviceId,
                  newCode: code.text,
                  newName: name.text,
                );

                final copied = result['table'] is Map
                    ? Map<String, dynamic>.from(result['table'] as Map)
                    : <String, dynamic>{};

                if (!dialogContext.mounted) return;
                await refreshWorking(selectTableId: copied['id']?.toString());
              } catch (error) {
                if (!dialogContext.mounted) return;
                ThqNotify.showSnackBar(
                  dialogContext,
                  SnackBar(content: Text(error.toString())),
                );
              }
            }

            code.dispose();
            name.dispose();
          }

          Future<void> deactivateSelected(Map<String, dynamic> table) async {
            final confirmed = await showThqDialog<bool>(
              context: dialogContext,
              builder: (confirmContext) => AlertDialog(
                title: const Text('Delete / Deactivate Table?'),
                content: Text(
                  '${table['table_code']} - ${table['name']}\n\n'
                  'This is a safe soft delete. Historical orders, invoices, '
                  'GST and accounting links are preserved. The table cannot '
                  'be deleted while it has a live order, reservation, or '
                  'active waitlist assignment.',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(confirmContext, false),
                    child: const Text('Cancel'),
                  ),
                  FilledButton.icon(
                    onPressed: () => Navigator.pop(confirmContext, true),
                    icon: const Icon(Icons.delete_outline, size: 16),
                    label: const Text('Deactivate Table'),
                  ),
                ],
              ),
            );

            if (confirmed != true || !dialogContext.mounted) return;

            try {
              await _restaurant.deactivateTable(
                tenantId: widget.session.business.id,
                tableId: table['id'].toString(),
                deviceId: deviceId,
                reason: 'Deleted from advanced floor editor',
              );
              if (!dialogContext.mounted) return;
              await refreshWorking();
              if (!dialogContext.mounted) return;
              setLocalState(() {
                selectedId = floorRows.isEmpty
                    ? null
                    : floorRows.first['id']?.toString();
              });
            } catch (error) {
              if (!dialogContext.mounted) return;
              ThqNotify.showSnackBar(
                dialogContext,
                SnackBar(content: Text(error.toString())),
              );
            }
          }

          void autoArrange() {
            final rows = working
                .where((table) => floorOf(table) == currentFloor)
                .toList();
            final movable = rows
                .where((table) => !flag(table['layout_locked']))
                .toList();

            if (movable.isEmpty) return;

            final columns = movable.length <= 3
                ? movable.length
                : movable.length <= 8
                ? 4
                : 5;
            final safeColumns = columns <= 0 ? 1 : columns;
            final rowCount = (movable.length / safeColumns).ceil();

            setLocalState(() {
              for (var index = 0; index < movable.length; index++) {
                final column = index % safeColumns;
                final row = index ~/ safeColumns;
                movable[index]['position_x'] = safeColumns == 1
                    ? 50.0
                    : snap(6.0 + (88.0 * column / (safeColumns - 1)));
                movable[index]['position_y'] = rowCount <= 1
                    ? 45.0
                    : snap(8.0 + (82.0 * row / (rowCount - 1)));
                movable[index]['sort_order'] = index;
              }
            });
          }

          return Dialog(
            insetPadding: const EdgeInsets.all(18),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              width: 1320,
              height: 820,
              child: Column(
                children: [
                  Container(
                    height: 58,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(
                      color: scheme.surface,
                      border: Border(
                        bottom: BorderSide(color: scheme.outlineVariant),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.dashboard_customize_outlined,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Advanced Restaurant Floor Editor',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                'Drag, resize, rotate, lock, duplicate, edit or safely deactivate tables',
                                style: TextStyle(fontSize: 11),
                              ),
                            ],
                          ),
                        ),
                        FilterChip(
                          selected: showGrid,
                          label: const Text('Grid'),
                          avatar: const Icon(Icons.grid_4x4, size: 15),
                          onSelected: (value) {
                            setLocalState(() => showGrid = value);
                          },
                        ),
                        const SizedBox(width: 5),
                        FilterChip(
                          selected: snapToGrid,
                          label: const Text('Snap'),
                          avatar: const Icon(Icons.control_camera, size: 15),
                          onSelected: (value) {
                            setLocalState(() => snapToGrid = value);
                          },
                        ),
                        const SizedBox(width: 5),
                        OutlinedButton.icon(
                          onPressed: createFloor,
                          icon: const Icon(Icons.layers_outlined, size: 15),
                          label: const Text('New Floor'),
                        ),
                        const SizedBox(width: 5),
                        OutlinedButton.icon(
                          onPressed: autoArrange,
                          icon: const Icon(
                            Icons.auto_awesome_mosaic_outlined,
                            size: 15,
                          ),
                          label: const Text('Auto Arrange'),
                        ),
                        const SizedBox(width: 5),
                        FilledButton.icon(
                          onPressed: () => editTableDetails(null),
                          icon: const Icon(Icons.add_rounded, size: 16),
                          label: const Text('Add Table'),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              children: [
                                SizedBox(
                                  height: 40,
                                  child: ListView.separated(
                                    scrollDirection: Axis.horizontal,
                                    itemCount: knownFloors.length,
                                    separatorBuilder: (_, _) =>
                                        const SizedBox(width: 5),
                                    itemBuilder: (context, index) {
                                      final floor = knownFloors[index];
                                      return ChoiceChip(
                                        label: Text(floor),
                                        selected: floor == currentFloor,
                                        onSelected: (_) {
                                          setLocalState(() {
                                            currentFloor = floor;
                                            ensureDefaultsForFloor(floor);
                                            final rows = working
                                                .where(
                                                  (table) =>
                                                      floorOf(table) ==
                                                      currentFloor,
                                                )
                                                .toList();
                                            selectedId = rows.isEmpty
                                                ? null
                                                : rows.first['id']?.toString();
                                          });
                                        },
                                      );
                                    },
                                  ),
                                ),
                                const SizedBox(height: 7),
                                Expanded(
                                  child: LayoutBuilder(
                                    builder: (context, constraints) {
                                      final gridColor = scheme.outlineVariant
                                          .withValues(alpha: .35);
                                      return Container(
                                        clipBehavior: Clip.antiAlias,
                                        decoration: BoxDecoration(
                                          color: scheme.surfaceContainerLowest,
                                          borderRadius: BorderRadius.circular(
                                            10,
                                          ),
                                          border: Border.all(
                                            color: scheme.outlineVariant,
                                          ),
                                        ),
                                        child: Stack(
                                          children: [
                                            if (showGrid)
                                              for (var i = 1; i < 10; i++)
                                                Positioned(
                                                  left:
                                                      constraints.maxWidth *
                                                      i /
                                                      10,
                                                  top: 0,
                                                  bottom: 0,
                                                  child: Container(
                                                    width: 1,
                                                    color: gridColor,
                                                  ),
                                                ),
                                            if (showGrid)
                                              for (var i = 1; i < 10; i++)
                                                Positioned(
                                                  top:
                                                      constraints.maxHeight *
                                                      i /
                                                      10,
                                                  left: 0,
                                                  right: 0,
                                                  child: Container(
                                                    height: 1,
                                                    color: gridColor,
                                                  ),
                                                ),
                                            Positioned(
                                              left: 10,
                                              top: 8,
                                              child: Text(
                                                '$currentFloor | '
                                                '${floorRows.length} table(s)',
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w600,
                                                  color:
                                                      scheme.onSurfaceVariant,
                                                ),
                                              ),
                                            ),
                                            for (final table in floorRows)
                                              Builder(
                                                builder: (context) {
                                                  ensureAdvancedDefaults(table);
                                                  final id =
                                                      table['id']?.toString() ??
                                                      '';
                                                  final shape =
                                                      table['shape']
                                                          ?.toString() ??
                                                      'rect';
                                                  final isRound =
                                                      shape == 'round';
                                                  final selected =
                                                      selectedId == id;
                                                  final locked = flag(
                                                    table['layout_locked'],
                                                  );

                                                  final widthPercent = number(
                                                    table['width_percent'],
                                                    shape == 'rect' ? 14 : 11,
                                                  ).clamp(4.0, 40.0).toDouble();
                                                  final heightPercent = number(
                                                    table['height_percent'],
                                                    shape == 'rect' ? 12 : 11,
                                                  ).clamp(4.0, 40.0).toDouble();

                                                  final width =
                                                      (constraints.maxWidth *
                                                              widthPercent /
                                                              100)
                                                          .clamp(62.0, 260.0)
                                                          .toDouble();
                                                  final height =
                                                      (constraints.maxHeight *
                                                              heightPercent /
                                                              100)
                                                          .clamp(48.0, 210.0)
                                                          .toDouble();

                                                  final maxLeft =
                                                      (constraints.maxWidth -
                                                              width)
                                                          .clamp(
                                                            1.0,
                                                            double.infinity,
                                                          )
                                                          .toDouble();
                                                  final maxTop =
                                                      (constraints.maxHeight -
                                                              height)
                                                          .clamp(
                                                            1.0,
                                                            double.infinity,
                                                          )
                                                          .toDouble();

                                                  final x =
                                                      number(
                                                            table['position_x'],
                                                            50,
                                                          )
                                                          .clamp(0.0, 100.0)
                                                          .toDouble();
                                                  final y =
                                                      number(
                                                            table['position_y'],
                                                            50,
                                                          )
                                                          .clamp(0.0, 100.0)
                                                          .toDouble();
                                                  final rotation = number(
                                                    table['rotation_degrees'],
                                                    0,
                                                  );

                                                  return Positioned(
                                                    left: maxLeft * x / 100,
                                                    top: maxTop * y / 100,
                                                    child: GestureDetector(
                                                      onTap: () {
                                                        setLocalState(
                                                          () => selectedId = id,
                                                        );
                                                      },
                                                      onPanUpdate: locked
                                                          ? null
                                                          : (details) {
                                                              setLocalState(() {
                                                                table['position_x'] = snap(
                                                                  x +
                                                                      details
                                                                              .delta
                                                                              .dx /
                                                                          maxLeft *
                                                                          100,
                                                                );
                                                                table['position_y'] = snap(
                                                                  y +
                                                                      details
                                                                              .delta
                                                                              .dy /
                                                                          maxTop *
                                                                          100,
                                                                );
                                                                selectedId = id;
                                                              });
                                                            },
                                                      child: Transform.rotate(
                                                        angle:
                                                            rotation *
                                                            3.141592653589793 /
                                                            180,
                                                        child: AnimatedContainer(
                                                          duration:
                                                              const Duration(
                                                                milliseconds:
                                                                    100,
                                                              ),
                                                          width: width,
                                                          height: height,
                                                          padding:
                                                              const EdgeInsets.all(
                                                                7,
                                                              ),
                                                          decoration: BoxDecoration(
                                                            color: selected
                                                                ? scheme
                                                                      .primaryContainer
                                                                : scheme
                                                                      .surface,
                                                            borderRadius:
                                                                BorderRadius.circular(
                                                                  isRound
                                                                      ? 999
                                                                      : 10,
                                                                ),
                                                            border: Border.all(
                                                              width: selected
                                                                  ? 2
                                                                  : 1,
                                                              color: selected
                                                                  ? scheme
                                                                        .primary
                                                                  : scheme
                                                                        .outlineVariant,
                                                            ),
                                                            boxShadow: const [
                                                              BoxShadow(
                                                                blurRadius: 3,
                                                                offset: Offset(
                                                                  0,
                                                                  1,
                                                                ),
                                                                color: Color(
                                                                  0x18000000,
                                                                ),
                                                              ),
                                                            ],
                                                          ),
                                                          child: Stack(
                                                            children: [
                                                              Center(
                                                                child: Column(
                                                                  mainAxisSize:
                                                                      MainAxisSize
                                                                          .min,
                                                                  children: [
                                                                    Text(
                                                                      '${table['table_code'] ?? ''}',
                                                                      maxLines:
                                                                          1,
                                                                      overflow:
                                                                          TextOverflow
                                                                              .ellipsis,
                                                                      style: TextStyle(
                                                                        fontSize:
                                                                            11,
                                                                        fontWeight:
                                                                            FontWeight.w600,
                                                                      ),
                                                                    ),
                                                                    Text(
                                                                      '${table['name'] ?? ''}',
                                                                      maxLines:
                                                                          1,
                                                                      overflow:
                                                                          TextOverflow
                                                                              .ellipsis,
                                                                      style: TextStyle(
                                                                        fontSize:
                                                                            11,
                                                                      ),
                                                                    ),
                                                                    Text(
                                                                      '${table['capacity'] ?? 0} seats',
                                                                      style: TextStyle(
                                                                        fontSize:
                                                                            11,
                                                                        color: scheme
                                                                            .onSurfaceVariant,
                                                                      ),
                                                                    ),
                                                                  ],
                                                                ),
                                                              ),
                                                              if (locked)
                                                                Positioned(
                                                                  right: 0,
                                                                  top: 0,
                                                                  child: Icon(
                                                                    Icons
                                                                        .lock_outline,
                                                                    size: 12,
                                                                    color: scheme
                                                                        .primary,
                                                                  ),
                                                                ),
                                                            ],
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  );
                                                },
                                              ),
                                          ],
                                        ),
                                      );
                                    },
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),
                          SizedBox(
                            width: 300,
                            child: Container(
                              padding: const EdgeInsets.all(11),
                              decoration: BoxDecoration(
                                color: scheme.surface,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: scheme.outlineVariant,
                                ),
                              ),
                              child: selectedTable == null
                                  ? Center(
                                      child: Text(
                                        'Select a table to edit its layout.',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: scheme.onSurfaceVariant,
                                        ),
                                      ),
                                    )
                                  : SingleChildScrollView(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          Text(
                                            '${selectedTable['table_code']} | '
                                            '${selectedTable['name']}',
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          const SizedBox(height: 3),
                                          Text(
                                            '${selectedTable['capacity']} seats | '
                                            '${selectedTable['operational_status'] ?? 'available'}',
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: scheme.onSurfaceVariant,
                                            ),
                                          ),
                                          const SizedBox(height: 12),
                                          DropdownButtonFormField<String>(
                                            key: ValueKey(
                                              'floor-${selectedTable['id']}-'
                                              '${floorOf(selectedTable)}',
                                            ),
                                            initialValue: floorOf(
                                              selectedTable,
                                            ),
                                            isExpanded: true,
                                            decoration: const InputDecoration(
                                              labelText: 'Floor',
                                            ),
                                            items: knownFloors
                                                .map(
                                                  (floor) =>
                                                      DropdownMenuItem<String>(
                                                        value: floor,
                                                        child: Text(floor),
                                                      ),
                                                )
                                                .toList(),
                                            onChanged: (value) {
                                              if (value == null) return;
                                              setLocalState(() {
                                                selectedTable!['floor_name'] =
                                                    value;
                                                currentFloor = value;
                                              });
                                            },
                                          ),
                                          const SizedBox(height: 9),
                                          DropdownButtonFormField<String>(
                                            isExpanded: true,
                                            key: ValueKey(
                                              'shape-${selectedTable['id']}-'
                                              '${selectedTable['shape']}',
                                            ),
                                            initialValue:
                                                selectedTable['shape']
                                                    ?.toString() ??
                                                'rect',
                                            decoration: const InputDecoration(
                                              labelText: 'Shape',
                                            ),
                                            items: const [
                                              DropdownMenuItem(
                                                value: 'rect',
                                                child: Text('Rectangle'),
                                              ),
                                              DropdownMenuItem(
                                                value: 'square',
                                                child: Text('Square'),
                                              ),
                                              DropdownMenuItem(
                                                value: 'round',
                                                child: Text('Round'),
                                              ),
                                            ],
                                            onChanged: (value) {
                                              if (value == null) return;
                                              setLocalState(
                                                () => selectedTable!['shape'] =
                                                    value,
                                              );
                                            },
                                          ),
                                          const SizedBox(height: 10),
                                          Text(
                                            'Width '
                                            '${number(selectedTable['width_percent'], 14).toStringAsFixed(0)}%',
                                            style: const TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          Slider(
                                            min: 4,
                                            max: 30,
                                            divisions: 26,
                                            value: number(
                                              selectedTable['width_percent'],
                                              14,
                                            ).clamp(4, 30).toDouble(),
                                            onChanged: (value) {
                                              setLocalState(
                                                () =>
                                                    selectedTable!['width_percent'] =
                                                        value,
                                              );
                                            },
                                          ),
                                          Text(
                                            'Height '
                                            '${number(selectedTable['height_percent'], 12).toStringAsFixed(0)}%',
                                            style: const TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          Slider(
                                            min: 4,
                                            max: 30,
                                            divisions: 26,
                                            value: number(
                                              selectedTable['height_percent'],
                                              12,
                                            ).clamp(4, 30).toDouble(),
                                            onChanged: (value) {
                                              setLocalState(
                                                () =>
                                                    selectedTable!['height_percent'] =
                                                        value,
                                              );
                                            },
                                          ),
                                          Text(
                                            'Rotation '
                                            '${number(selectedTable['rotation_degrees'], 0).toStringAsFixed(0)}Â°',
                                            style: const TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          Slider(
                                            min: 0,
                                            max: 345,
                                            divisions: 23,
                                            value: number(
                                              selectedTable['rotation_degrees'],
                                              0,
                                            ).clamp(0, 345).toDouble(),
                                            onChanged: (value) {
                                              setLocalState(
                                                () =>
                                                    selectedTable!['rotation_degrees'] =
                                                        value,
                                              );
                                            },
                                          ),
                                          SwitchListTile(
                                            contentPadding: EdgeInsets.zero,
                                            dense: true,
                                            value: flag(
                                              selectedTable['layout_locked'],
                                            ),
                                            title: const Text(
                                              'Lock position',
                                              style: TextStyle(fontSize: 11),
                                            ),
                                            subtitle: const Text(
                                              'Prevents accidental dragging',
                                              style: TextStyle(fontSize: 11),
                                            ),
                                            onChanged: (value) {
                                              setLocalState(
                                                () =>
                                                    selectedTable!['layout_locked'] =
                                                        value,
                                              );
                                            },
                                          ),
                                          const SizedBox(height: 6),
                                          Text(
                                            'X ${number(selectedTable['position_x'], 0).toStringAsFixed(1)}%  |  '
                                            'Y ${number(selectedTable['position_y'], 0).toStringAsFixed(1)}%',
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: scheme.onSurfaceVariant,
                                            ),
                                          ),
                                          const SizedBox(height: 12),
                                          FilledButton.tonalIcon(
                                            onPressed: () =>
                                                editTableDetails(selectedTable),
                                            icon: const Icon(
                                              Icons.edit_outlined,
                                              size: 15,
                                            ),
                                            label: const Text('Edit Details'),
                                          ),
                                          const SizedBox(height: 6),
                                          OutlinedButton.icon(
                                            onPressed: () => duplicateSelected(
                                              selectedTable!,
                                            ),
                                            icon: const Icon(
                                              Icons.copy_all_outlined,
                                              size: 15,
                                            ),
                                            label: const Text('Duplicate'),
                                          ),
                                          const SizedBox(height: 6),
                                          OutlinedButton.icon(
                                            onPressed: () => deactivateSelected(
                                              selectedTable!,
                                            ),
                                            icon: Icon(
                                              Icons.delete_outline,
                                              size: 15,
                                              color: scheme.error,
                                            ),
                                            label: Text(
                                              'Delete / Deactivate',
                                              style: TextStyle(
                                                color: scheme.error,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.fromLTRB(12, 9, 12, 11),
                    decoration: BoxDecoration(
                      color: scheme.surface,
                      border: Border(
                        top: BorderSide(color: scheme.outlineVariant),
                      ),
                    ),
                    child: Row(
                      children: [
                        Text(
                          'Positions use responsive percentages. '
                          'Delete is a safe soft-delete and preserves history.',
                          style: TextStyle(
                            fontSize: 11,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const Spacer(),
                        TextButton(
                          onPressed: () => Navigator.pop(dialogContext, false),
                          child: const Text('Cancel'),
                        ),
                        const SizedBox(width: 6),
                        FilledButton.icon(
                          onPressed: () async {
                            final payload = <Map<String, dynamic>>[];
                            for (
                              var index = 0;
                              index < working.length;
                              index++
                            ) {
                              final table = working[index];
                              payload.add({
                                'table_id': table['id']?.toString(),
                                'floor_name': floorOf(table),
                                'position_x': number(table['position_x'], 50),
                                'position_y': number(table['position_y'], 50),
                                'shape': table['shape']?.toString() ?? 'rect',
                                'sort_order': index,
                                'width_percent': number(
                                  table['width_percent'],
                                  14,
                                ),
                                'height_percent': number(
                                  table['height_percent'],
                                  12,
                                ),
                                'rotation_degrees': number(
                                  table['rotation_degrees'],
                                  0,
                                ),
                                'layout_locked': flag(table['layout_locked']),
                              });
                            }

                            try {
                              await _restaurant.saveAdvancedTableLayoutBatch(
                                tenantId: widget.session.business.id,
                                locationId: locationId,
                                deviceId: deviceId,
                                tables: payload,
                              );
                              if (!dialogContext.mounted) return;
                              Navigator.pop(dialogContext, true);
                            } catch (error) {
                              if (!dialogContext.mounted) return;
                              ThqNotify.showSnackBar(
                                dialogContext,
                                SnackBar(content: Text(error.toString())),
                              );
                            }
                          },
                          icon: const Icon(Icons.save_outlined, size: 16),
                          label: const Text('Save Advanced Layout'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    if (saved == true && mounted) {
      _restaurantFloorFilter = currentFloor;
      _message('Advanced restaurant floor layout saved.');
      await _load();
    }
  }

  Widget _floorView() {
    final active = _tables.where((table) => table['active'] != false).toList();
    final scheme = Theme.of(context).colorScheme;

    if (active.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.table_restaurant_outlined,
              size: 36,
              color: scheme.outline,
            ),
            const SizedBox(height: 7),
            const Text(
              'No restaurant tables configured.',
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            if (widget.session.hasPermission('restaurant.manage'))
              FilledButton.icon(
                onPressed: _addTable,
                icon: const Icon(Icons.add, size: 15),
                label: const Text('Add First Table'),
              ),
          ],
        ),
      );
    }

    String floorOf(Map<String, dynamic> table) {
      final floor = table['floor_name']?.toString().trim() ?? '';
      if (floor.isNotEmpty) return floor;
      final area = table['area']?.toString().trim() ?? '';
      return area.isEmpty ? 'Main Floor' : area;
    }

    double number(dynamic value, double fallback) {
      if (value is num) return value.toDouble();
      return double.tryParse('$value') ?? fallback;
    }

    final floors = <String>{for (final table in active) floorOf(table)}.toList()
      ..sort();

    final selectedFloor =
        _restaurantFloorFilter != null &&
            floors.contains(_restaurantFloorFilter)
        ? _restaurantFloorFilter!
        : floors.first;

    final visible =
        active.where((table) => floorOf(table) == selectedFloor).toList()
          ..sort((a, b) {
            final aSort =
                (a['sort_order'] as num?)?.toInt() ??
                int.tryParse('${a['sort_order']}') ??
                0;
            final bSort =
                (b['sort_order'] as num?)?.toInt() ??
                int.tryParse('${b['sort_order']}') ??
                0;
            if (aSort != bSort) return aSort.compareTo(bSort);
            return '${a['table_code']}'.compareTo('${b['table_code']}');
          });

    return Column(
      children: [
        Container(
          height: 42,
          padding: const EdgeInsets.symmetric(horizontal: 5),
          decoration: BoxDecoration(
            color: scheme.surface,
            border: Border(bottom: BorderSide(color: scheme.outlineVariant)),
          ),
          child: Row(
            children: [
              Expanded(
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: floors.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 4),
                  itemBuilder: (context, index) {
                    final floor = floors[index];
                    return ChoiceChip(
                      visualDensity: const VisualDensity(
                        horizontal: -2,
                        vertical: -3,
                      ),
                      label: Text(
                        floor,
                        style: TextStyle(
                          color: floor == selectedFloor
                              ? Theme.of(context).colorScheme.onSurface
                              : scheme.onSurface,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      selectedColor: scheme.primary,
                      backgroundColor: scheme.surfaceContainerHighest,
                      selected: floor == selectedFloor,
                      onSelected: (_) {
                        setState(() => _restaurantFloorFilter = floor);
                      },
                    );
                  },
                ),
              ),
              if (widget.session.hasPermission('restaurant.manage')) ...[
                const SizedBox(width: 5),
                OutlinedButton.icon(
                  onPressed: () => _editRestaurantFloorLayout(active),
                  icon: const Icon(Icons.grid_view_rounded, size: 14),
                  label: const Text('Edit Layout'),
                ),
                const SizedBox(width: 4),
                IconButton(
                  tooltip: 'Add table',
                  visualDensity: VisualDensity.compact,
                  onPressed: _addTable,
                  icon: const Icon(Icons.add_circle_outline, size: 18),
                ),
              ],
            ],
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              return Container(
                margin: const EdgeInsets.all(5),
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLowest,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: scheme.outlineVariant),
                ),
                child: Stack(
                  children: [
                    Positioned(
                      top: 8,
                      left: 10,
                      child: Text(
                        '$selectedFloor • ${visible.length} table(s)',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    for (var index = 0; index < visible.length; index++)
                      Builder(
                        builder: (context) {
                          final table = visible[index];
                          final id = table['id']?.toString() ?? '';
                          final order = _tableOrder(id);
                          final occupied = order != null;
                          final operationalStatus =
                              table['operational_status']?.toString() ??
                              'available';
                          final reserved = operationalStatus == 'reserved';
                          final blocked =
                              operationalStatus == 'cleaning' ||
                              operationalStatus == 'out_of_service';
                          final shape = table['shape']?.toString() ?? 'rect';
                          final isRound = shape == 'round';
                          final isSquare = shape == 'square' || isRound;
                          final width = isSquare ? 92.0 : 126.0;
                          const height = 82.0;
                          final maxLeft = (constraints.maxWidth - width)
                              .clamp(1.0, double.infinity)
                              .toDouble();
                          final maxTop = (constraints.maxHeight - height)
                              .clamp(1.0, double.infinity)
                              .toDouble();

                          final fallbackColumns = visible.length <= 3
                              ? visible.length
                              : 4;
                          final safeColumns = fallbackColumns <= 0
                              ? 1
                              : fallbackColumns;
                          final fallbackRows = (visible.length / safeColumns)
                              .ceil();
                          final fallbackColumn = index % safeColumns;
                          final fallbackRow = index ~/ safeColumns;
                          final fallbackX = safeColumns == 1
                              ? 50.0
                              : 6.0 + 88.0 * fallbackColumn / (safeColumns - 1);
                          final fallbackY = fallbackRows <= 1
                              ? 45.0
                              : 8.0 + 82.0 * fallbackRow / (fallbackRows - 1);

                          final x = number(
                            table['position_x'],
                            fallbackX,
                          ).clamp(0.0, 100.0).toDouble();
                          final y = number(
                            table['position_y'],
                            fallbackY,
                          ).clamp(0.0, 100.0).toDouble();

                          Color statusColor;
                          if (occupied) {
                            statusColor = scheme.error;
                          } else if (reserved) {
                            statusColor = scheme.tertiary;
                          } else if (blocked) {
                            statusColor = scheme.outline;
                          } else {
                            statusColor = scheme.primary;
                          }

                          return Positioned(
                            left: maxLeft * x / 100,
                            top: maxTop * y / 100,
                            child: Material(
                              color: scheme.surface,
                              borderRadius: BorderRadius.circular(
                                isRound ? 999 : 10,
                              ),
                              child: InkWell(
                                onTap: occupied
                                    ? () => _editOrder(order)
                                    : (reserved || blocked)
                                    ? () => _manageRestaurantTable(table)
                                    : _newOrder,
                                onLongPress: () =>
                                    _manageRestaurantTable(table),
                                borderRadius: BorderRadius.circular(
                                  isRound ? 999 : 10,
                                ),
                                child: Container(
                                  width: width,
                                  height: height,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    border: Border.all(
                                      color: statusColor.withValues(alpha: .65),
                                      width: 1.4,
                                    ),
                                    borderRadius: BorderRadius.circular(
                                      isRound ? 999 : 10,
                                    ),
                                  ),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Text(
                                        '${table['table_code'] ?? ''}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      Text(
                                        '${table['name'] ?? ''}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 11),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        occupied
                                            ? '${order['order_number']} • ${_money(order['total'])}'
                                            : reserved
                                            ? 'RESERVED'
                                            : operationalStatus
                                                  .replaceAll('_', ' ')
                                                  .toUpperCase(),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                          color: statusColor,
                                        ),
                                      ),
                                      Text(
                                        occupied
                                            ? '${order['guest_count'] ?? 1} guest(s)'
                                            : '${table['capacity'] ?? 0} seats',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: scheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _ordersView() {
    final scheme = Theme.of(context).colorScheme;

    bool matchesFilter(Map<String, dynamic> order) {
      final status = order['status']?.toString() ?? 'open';
      switch (_restaurantOrderFilter) {
        case 'open':
          return status == 'open' || status == 'sent_to_kitchen';
        case 'preparing':
          return status == 'preparing';
        case 'ready':
          return status == 'ready';
        case 'served':
          return status == 'served';
        default:
          return true;
      }
    }

    final visibleOrders = _orders.where(matchesFilter).toList();

    int countFor(String filter) {
      return _orders.where((order) {
        final status = order['status']?.toString() ?? 'open';
        switch (filter) {
          case 'open':
            return status == 'open' || status == 'sent_to_kitchen';
          case 'preparing':
            return status == 'preparing';
          case 'ready':
            return status == 'ready';
          case 'served':
            return status == 'served';
          default:
            return true;
        }
      }).length;
    }

    Widget filterChip({
      required String value,
      required String label,
      required IconData icon,
    }) {
      final selected = _restaurantOrderFilter == value;

      return ChoiceChip(
        selected: selected,
        selectedColor: scheme.primary,
        backgroundColor: scheme.surface,
        avatar: Icon(
          icon,
          size: 15,
          color: selected ? scheme.onPrimary : scheme.onSurfaceVariant,
        ),
        label: Text(
          '$label ${countFor(value)}',
          style: TextStyle(
            color: selected ? scheme.onPrimary : scheme.onSurface,
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
        onSelected: (_) {
          setState(() => _restaurantOrderFilter = value);
        },
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          margin: const EdgeInsets.fromLTRB(4, 0, 4, 5),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: scheme.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: Row(
            children: [
              Icon(
                Icons.receipt_long_outlined,
                size: 19,
                color: scheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Live Restaurant Orders',
                      style: TextStyle(
                        color: scheme.onSurface,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      '${_orders.length} active order(s) - common actions are visible below',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              FilledButton.icon(
                onPressed: _newOrder,
                icon: const Icon(Icons.add_rounded, size: 16),
                label: const Text('New Order'),
              ),
              const SizedBox(width: 5),
              IconButton(
                tooltip: 'Refresh orders',
                visualDensity: VisualDensity.compact,
                onPressed: _load,
                icon: const Icon(Icons.refresh_rounded, size: 18),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 42,
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            scrollDirection: Axis.horizontal,
            children: [
              filterChip(
                value: 'all',
                label: 'All',
                icon: Icons.view_list_outlined,
              ),
              const SizedBox(width: 5),
              filterChip(
                value: 'open',
                label: 'Open',
                icon: Icons.receipt_outlined,
              ),
              const SizedBox(width: 5),
              filterChip(
                value: 'preparing',
                label: 'Preparing',
                icon: Icons.soup_kitchen_outlined,
              ),
              const SizedBox(width: 5),
              filterChip(
                value: 'ready',
                label: 'Ready',
                icon: Icons.task_alt_rounded,
              ),
              const SizedBox(width: 5),
              filterChip(
                value: 'served',
                label: 'Served',
                icon: Icons.room_service_outlined,
              ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        Expanded(
          child: visibleOrders.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.receipt_long_outlined,
                        size: 38,
                        color: scheme.outline,
                      ),
                      const SizedBox(height: 7),
                      Text(
                        _orders.isEmpty
                            ? 'No live restaurant orders.'
                            : 'No orders match this status filter.',
                        style: TextStyle(
                          color: scheme.onSurfaceVariant,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView.builder(
                    padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
                    itemCount: visibleOrders.length,
                    itemBuilder: (context, index) =>
                        _orderCard(visibleOrders[index]),
                  ),
                ),
        ),
      ],
    );
  }

  Future<Map<String, dynamic>> _fetchRestaurantAnalytics() {
    final locationId = _locationId;
    final deviceId = _deviceId;
    if (locationId == null || deviceId == null) {
      return Future<Map<String, dynamic>>.error(
        'This installation is not linked to a registered POS location.',
      );
    }

    final from = DateTime(
      _restaurantReportFrom.year,
      _restaurantReportFrom.month,
      _restaurantReportFrom.day,
    );
    final to = DateTime(
      _restaurantReportTo.year,
      _restaurantReportTo.month,
      _restaurantReportTo.day,
      23,
      59,
      59,
      999,
    );

    return _restaurant.restaurantAnalytics(
      tenantId: widget.session.business.id,
      locationId: locationId,
      deviceId: deviceId,
      from: from,
      to: to,
      topLimit: 25,
    );
  }

  void _reloadRestaurantAnalytics() {
    setState(() {
      _restaurantAnalyticsFuture = _fetchRestaurantAnalytics();
    });
  }

  Future<void> _pickRestaurantReportRange() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000, 1, 1),
      lastDate: DateTime.now().add(const Duration(days: 1)),
      initialDateRange: DateTimeRange(
        start: _restaurantReportFrom,
        end: _restaurantReportTo,
      ),
      helpText: 'Restaurant report date range',
      confirmText: 'Search',
      saveText: 'Search',
    );

    if (picked == null || !mounted) return;

    setState(() {
      _restaurantReportFrom = picked.start;
      _restaurantReportTo = picked.end;
      _restaurantAnalyticsFuture = _fetchRestaurantAnalytics();
    });
  }

  Widget _restaurantAnalyticsView() {
    _restaurantAnalyticsFuture ??= _fetchRestaurantAnalytics();

    String reportDate(DateTime value) {
      final day = value.day.toString().padLeft(2, '0');
      final month = value.month.toString().padLeft(2, '0');
      return '$day/$month/${value.year}';
    }

    Map<String, dynamic> asMap(dynamic value) {
      if (value is Map) return Map<String, dynamic>.from(value);
      return <String, dynamic>{};
    }

    List<Map<String, dynamic>> asRows(dynamic value) {
      if (value is! List) return const <Map<String, dynamic>>[];
      return value
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
    }

    num number(dynamic value) {
      if (value is num) return value;
      return num.tryParse('$value') ?? 0;
    }

    String compactNumber(dynamic value, {int decimals = 0}) {
      final n = number(value).toDouble();
      return n.toStringAsFixed(decimals);
    }

    Widget metricCard({
      required IconData icon,
      required String label,
      required String value,
      required String detail,
      bool alert = false,
    }) {
      final scheme = Theme.of(context).colorScheme;
      return Container(
        width: 210,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: scheme.surface,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
            color: alert ? scheme.error : scheme.outlineVariant,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: .08),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(icon, size: 17, color: scheme.primary),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    detail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    Widget rankingPanel({
      required String title,
      required IconData icon,
      required List<Map<String, dynamic>> rows,
      required String Function(Map<String, dynamic>) titleFor,
      required String Function(Map<String, dynamic>) valueFor,
      String Function(Map<String, dynamic>)? subtitleFor,
    }) {
      final scheme = Theme.of(context).colorScheme;
      return Container(
        decoration: BoxDecoration(
          color: scheme.surface,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: scheme.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            Container(
              height: 36,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              color: scheme.surfaceContainerHighest.withValues(alpha: .42),
              child: Row(
                children: [
                  Icon(icon, size: 16, color: scheme.primary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: rows.isEmpty
                  ? Center(
                      child: Text(
                        'No data for this period.',
                        style: TextStyle(
                          fontSize: 11,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      itemCount: rows.length > 6 ? 6 : rows.length,
                      separatorBuilder: (_, _) =>
                          const Divider(height: 1, indent: 9, endIndent: 9),
                      itemBuilder: (context, index) {
                        final row = rows[index];
                        final subtitle = subtitleFor?.call(row);
                        return ListTile(
                          dense: true,
                          visualDensity: const VisualDensity(
                            horizontal: -2,
                            vertical: -3,
                          ),
                          minLeadingWidth: 22,
                          leading: CircleAvatar(
                            radius: 11,
                            child: Text(
                              '${index + 1}',
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          title: Text(
                            titleFor(row),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          subtitle: subtitle == null || subtitle.isEmpty
                              ? null
                              : Text(
                                  subtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 11),
                                ),
                          trailing: Text(
                            valueFor(row),
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      );
    }

    final scheme = Theme.of(context).colorScheme;

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: scheme.surface,
            border: Border(bottom: BorderSide(color: scheme.outlineVariant)),
          ),
          child: Row(
            children: [
              Icon(Icons.assessment_outlined, size: 18, color: scheme.primary),
              const SizedBox(width: 7),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Restaurant Reports',
                      style: TextStyle(
                        color: scheme.onSurface,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      'Sales, guests, orders, kitchen time, profit, voids, top items and table performance',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: _pickRestaurantReportRange,
                icon: const Icon(Icons.date_range_outlined, size: 15),
                label: Text(
                  '${reportDate(_restaurantReportFrom)} - '
                  '${reportDate(_restaurantReportTo)}',
                ),
              ),
              const SizedBox(width: 4),
              FilledButton.tonalIcon(
                onPressed: _pickRestaurantReportRange,
                icon: const Icon(Icons.search_rounded, size: 15),
                label: const Text('Search Dates'),
              ),
              const SizedBox(width: 2),
              IconButton(
                tooltip: 'Refresh report',
                visualDensity: VisualDensity.compact,
                onPressed: _reloadRestaurantAnalytics,
                icon: const Icon(Icons.refresh, size: 17),
              ),
            ],
          ),
        ),
        Expanded(
          child: FutureBuilder<Map<String, dynamic>>(
            future: _restaurantAnalyticsFuture,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }

              if (snapshot.hasError) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.error_outline, size: 30),
                        const SizedBox(height: 8),
                        Text(
                          snapshot.error.toString(),
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 11),
                        ),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          onPressed: _reloadRestaurantAnalytics,
                          icon: const Icon(Icons.refresh, size: 15),
                          label: const Text('Retry'),
                        ),
                      ],
                    ),
                  ),
                );
              }

              final data = snapshot.data ?? const <String, dynamic>{};
              final sales = asMap(data['sales']);
              final orders = asMap(data['orders']);
              final kitchen = asMap(data['kitchen']);
              final audit = asMap(data['audit']);
              final topItems = asRows(data['top_items']);
              final tables = asRows(data['tables']);
              final waiters = asRows(data['waiters']);
              final orderTypes = asRows(data['order_types']);

              return Padding(
                padding: const EdgeInsets.all(6),
                child: Column(
                  children: [
                    Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      children: [
                        metricCard(
                          icon: Icons.payments_outlined,
                          label: 'Sales',
                          value: _money(sales['sales']),
                          detail:
                              '${compactNumber(sales['bills'])} bills • avg ${_money(sales['avg_ticket'])}',
                        ),
                        metricCard(
                          icon: Icons.groups_2_outlined,
                          label: 'Dine-in guests',
                          value: compactNumber(sales['dine_in_guests']),
                          detail:
                              '${_money(sales['sales_per_dine_in_guest'])} / guest',
                        ),
                        metricCard(
                          icon: Icons.receipt_long_outlined,
                          label: 'Orders',
                          value: compactNumber(orders['opened']),
                          detail:
                              '${compactNumber(orders['billed'])} billed • ${compactNumber(orders['cancelled'])} cancelled',
                        ),
                        metricCard(
                          icon: Icons.timer_outlined,
                          label: 'Kitchen',
                          value:
                              '${compactNumber(kitchen['avg_send_to_ready_minutes'], decimals: 1)} min',
                          detail:
                              '${compactNumber(kitchen['ready_within_target_pct'], decimals: 1)}% within target',
                        ),
                        metricCard(
                          icon: Icons.trending_up_outlined,
                          label: 'Gross profit',
                          value: _money(sales['gross_profit']),
                          detail:
                              '${compactNumber(orders['avg_order_cycle_minutes'], decimals: 1)} min avg cycle',
                        ),
                        metricCard(
                          icon: Icons.warning_amber_rounded,
                          label: 'Voids / cancellations',
                          value: compactNumber(
                            audit['cancelled_quantity'],
                            decimals: 1,
                          ),
                          detail:
                              '${compactNumber(audit['cancelled_orders'])} cancelled orders',
                          alert:
                              number(audit['cancelled_orders']) > 0 ||
                              number(audit['cancelled_quantity']) > 0,
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final columns = constraints.maxWidth >= 1180
                              ? 4
                              : constraints.maxWidth >= 760
                              ? 2
                              : 1;
                          return GridView.count(
                            crossAxisCount: columns,
                            crossAxisSpacing: 6,
                            mainAxisSpacing: 6,
                            childAspectRatio: columns >= 4 ? 1.18 : 1.55,
                            children: [
                              rankingPanel(
                                title: 'Top Items',
                                icon: Icons.restaurant_menu,
                                rows: topItems,
                                titleFor: (row) =>
                                    row['product_name']?.toString() ?? 'Item',
                                valueFor: (row) => _money(row['revenue']),
                                subtitleFor: (row) =>
                                    'Qty ${compactNumber(row['quantity'], decimals: 1)}',
                              ),
                              rankingPanel(
                                title: 'Table Performance',
                                icon: Icons.table_restaurant_outlined,
                                rows: tables,
                                titleFor: (row) =>
                                    row['table_name']?.toString() ?? 'Table',
                                valueFor: (row) => _money(row['sales']),
                                subtitleFor: (row) =>
                                    '${compactNumber(row['bills'])} bills • ${compactNumber(row['guests'])} guests',
                              ),
                              rankingPanel(
                                title: 'Waiter Performance',
                                icon: Icons.badge_outlined,
                                rows: waiters,
                                titleFor: (row) =>
                                    row['waiter_name']?.toString() ??
                                    'Unassigned',
                                valueFor: (row) => _money(row['sales']),
                                subtitleFor: (row) =>
                                    '${compactNumber(row['bills'])} bills • avg ${_money(row['avg_ticket'])}',
                              ),
                              rankingPanel(
                                title: 'Order Types',
                                icon: Icons.pie_chart_outline,
                                rows: orderTypes,
                                titleFor: (row) =>
                                    (row['order_type']?.toString() ?? 'order')
                                        .replaceAll('_', ' ')
                                        .toUpperCase(),
                                valueFor: (row) => _money(row['sales']),
                                subtitleFor: (row) =>
                                    '${compactNumber(row['bills'])} bills • avg ${_money(row['avg_ticket'])}',
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _waitlistView() {
    final locationId = _locationId;
    final deviceId = _deviceId;
    final scheme = Theme.of(context).colorScheme;

    if (locationId == null || deviceId == null) {
      return const Center(
        child: Text(
          'This POS is not registered to a restaurant location.',
          style: TextStyle(fontSize: 11),
        ),
      );
    }

    return FutureBuilder<List<Map<String, dynamic>>>(
      future: _restaurant.waitlist(
        tenantId: widget.session.business.id,
        locationId: locationId,
        deviceId: deviceId,
      ),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }

        if (snapshot.hasError) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    snapshot.error.toString(),
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 11, color: scheme.error),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: () => setState(() {}),
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('Retry Waitlist'),
                  ),
                ],
              ),
            ),
          );
        }

        final rows = snapshot.data ?? const <Map<String, dynamic>>[];

        return Column(
          children: [
            SizedBox(
              height: 38,
              child: Row(
                children: [
                  Text(
                    '${rows.length} waiting guest group(s)',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  OutlinedButton.icon(
                    onPressed: () => setState(() {}),
                    icon: const Icon(Icons.refresh_rounded, size: 15),
                    label: const Text('Refresh'),
                  ),
                  const SizedBox(width: 5),
                  FilledButton.icon(
                    onPressed: _addWaitlistGuest,
                    icon: const Icon(Icons.person_add_alt_1_outlined, size: 15),
                    label: const Text('Add Guest'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 5),
            Expanded(
              child: rows.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.groups_2_outlined,
                            size: 38,
                            color: scheme.outline,
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            'No guests are currently waiting.',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 8),
                          FilledButton.icon(
                            onPressed: _addWaitlistGuest,
                            icon: const Icon(
                              Icons.person_add_alt_1_outlined,
                              size: 15,
                            ),
                            label: const Text('Add First Guest'),
                          ),
                        ],
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.all(5),
                      itemCount: rows.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 5),
                      itemBuilder: (context, index) {
                        final entry = rows[index];
                        final status = entry['status']?.toString() ?? 'waiting';
                        final waited =
                            (entry['waiting_minutes'] as num?)?.toInt() ??
                            int.tryParse('${entry['waiting_minutes']}') ??
                            0;
                        final estimate =
                            (entry['estimated_wait_minutes'] as num?)
                                ?.toInt() ??
                            int.tryParse(
                              '${entry['estimated_wait_minutes']}',
                            ) ??
                            0;
                        final guests =
                            (entry['guest_count'] as num?)?.toInt() ??
                            int.tryParse('${entry['guest_count']}') ??
                            1;
                        final overdue = estimate > 0 && waited >= estimate;

                        return Card(
                          margin: EdgeInsets.zero,
                          child: Padding(
                            padding: const EdgeInsets.all(10),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                CircleAvatar(
                                  radius: 19,
                                  child: Text(
                                    '$guests',
                                    style: const TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              entry['guest_name']?.toString() ??
                                                  'Guest',
                                              style: const TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 7,
                                              vertical: 3,
                                            ),
                                            decoration: BoxDecoration(
                                              color: status == 'notified'
                                                  ? scheme.tertiaryContainer
                                                  : scheme.primaryContainer,
                                              borderRadius:
                                                  BorderRadius.circular(999),
                                            ),
                                            child: Text(
                                              status
                                                  .replaceAll('_', ' ')
                                                  .toUpperCase(),
                                              style: const TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 3),
                                      Text(
                                        [
                                          '$guests guest(s)',
                                          if (entry['phone']
                                                  ?.toString()
                                                  .trim()
                                                  .isNotEmpty ??
                                              false)
                                            entry['phone'].toString(),
                                          if (entry['preferred_area']
                                                  ?.toString()
                                                  .trim()
                                                  .isNotEmpty ??
                                              false)
                                            entry['preferred_area'].toString(),
                                        ].join(' • '),
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: scheme.onSurfaceVariant,
                                        ),
                                      ),
                                      const SizedBox(height: 5),
                                      Row(
                                        children: [
                                          Icon(
                                            Icons.schedule_outlined,
                                            size: 14,
                                            color: overdue
                                                ? scheme.error
                                                : scheme.onSurfaceVariant,
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            'Waiting $waited min • estimate $estimate min',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: overdue
                                                  ? FontWeight.w600
                                                  : FontWeight.w600,
                                              color: overdue
                                                  ? scheme.error
                                                  : scheme.onSurfaceVariant,
                                            ),
                                          ),
                                        ],
                                      ),
                                      if (entry['note']
                                              ?.toString()
                                              .trim()
                                              .isNotEmpty ??
                                          false) ...[
                                        const SizedBox(height: 5),
                                        Text(
                                          entry['note'].toString(),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 11,
                                            fontStyle: FontStyle.italic,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Wrap(
                                  spacing: 5,
                                  runSpacing: 5,
                                  alignment: WrapAlignment.end,
                                  children: [
                                    if (status == 'waiting')
                                      OutlinedButton(
                                        onPressed: () => _setWaitlistStatus(
                                          entry,
                                          'notified',
                                        ),
                                        child: const Text('Notify'),
                                      ),
                                    if (status == 'waiting' ||
                                        status == 'notified')
                                      FilledButton.icon(
                                        onPressed: () =>
                                            _seatWaitlistGuest(entry),
                                        icon: const Icon(
                                          Icons.event_seat_outlined,
                                          size: 15,
                                        ),
                                        label: const Text('Seat'),
                                      ),
                                    if (status == 'notified')
                                      OutlinedButton(
                                        onPressed: () => _setWaitlistStatus(
                                          entry,
                                          'no_show',
                                        ),
                                        child: const Text('No Show'),
                                      ),
                                    if (status == 'waiting' ||
                                        status == 'notified')
                                      TextButton(
                                        onPressed: () => _setWaitlistStatus(
                                          entry,
                                          'cancelled',
                                        ),
                                        child: const Text('Cancel'),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }

  Future<void> _reprintRestaurantKot(Map<String, dynamic> kot) async {
    final deviceId = _deviceId;
    if (deviceId == null) {
      _message('This POS is not registered.');
      return;
    }

    try {
      final profiles = await _completion.printerProfiles(
        tenantId: widget.session.business.id,
        deviceId: deviceId,
      );

      final kotProfiles = profiles
          .where(
            (row) =>
                row['purpose']?.toString() == 'kot' && row['active'] != false,
          )
          .toList();

      if (kotProfiles.isEmpty) {
        throw Exception('No active KOT printer profile is configured.');
      }

      final items = (kot['items'] as List? ?? const [])
          .map((raw) => Map<String, dynamic>.from(raw as Map))
          .map(
            (item) => <String, dynamic>{
              'name':
                  item['product_name']?.toString() ??
                  item['variant_name']?.toString() ??
                  item['sku']?.toString() ??
                  'Item',
              'quantity':
                  (item['quantity'] as num?)?.toDouble() ??
                  double.tryParse('${item['quantity']}') ??
                  0,
            },
          )
          .toList();

      if (items.isEmpty) {
        throw Exception('This historical KOT has no printable item snapshot.');
      }

      final kind = kot['kind']?.toString() ?? 'items';
      final originalNote = kot['note']?.toString().trim() ?? '';
      final chefNote = kot['chef_note']?.toString().trim() ?? '';
      final reprintNote = <String>[
        'REPRINT',
        if (chefNote.isNotEmpty) chefNote,
        if (originalNote.isNotEmpty) originalNote,
      ].join(' | ');

      await _hardware.printKot(
        profiles: kotProfiles,
        title: kind == 'void' ? 'VOID KOT REPRINT' : 'KOT REPRINT',
        orderNumber:
            kot['kot_number']?.toString() ??
            kot['order_number']?.toString() ??
            'KOT',
        orderType: kot['order_type']?.toString() ?? 'dine_in',
        tableName: kot['table_name']?.toString(),
        prepMinutes:
            (kot['preparation_minutes'] as num?)?.toInt() ??
            int.tryParse('${kot['preparation_minutes']}'),
        chefNote: reprintNote,
        items: items,
      );

      if (!mounted) return;
      _message('${kot['kot_number'] ?? 'KOT'} reprinted successfully.');
    } catch (error) {
      if (!mounted) return;
      _message('KOT reprint failed: $error');
    }
  }

  Future<void> _showRestaurantKotHistory() async {
    final locationId = _locationId;
    final deviceId = _deviceId;

    if (locationId == null || deviceId == null) {
      _message('This POS is not registered to a restaurant location.');
      return;
    }

    var days = 30;

    Future<List<Map<String, dynamic>>> loadHistory() {
      final to = DateTime.now();
      final from = to.subtract(Duration(days: days));
      return _restaurant.kotHistory(
        tenantId: widget.session.business.id,
        locationId: locationId,
        deviceId: deviceId,
        from: from,
        to: to,
        limit: 200,
      );
    }

    var historyFuture = loadHistory();

    String displayTime(dynamic value) {
      final raw = value?.toString() ?? '';
      if (raw.isEmpty) return '';
      final parsed = DateTime.tryParse(raw)?.toLocal();
      if (parsed == null) {
        return raw.length > 16 ? raw.substring(0, 16) : raw;
      }
      String two(int value) => value.toString().padLeft(2, '0');
      return '${parsed.year}-${two(parsed.month)}-${two(parsed.day)} '
          '${two(parsed.hour)}:${two(parsed.minute)}';
    }

    String itemSummary(Map<String, dynamic> kot) {
      final items = (kot['items'] as List? ?? const [])
          .map((raw) => Map<String, dynamic>.from(raw as Map))
          .toList();
      if (items.isEmpty) return 'No item snapshot';
      return items
          .take(3)
          .map((item) {
            final name =
                item['product_name']?.toString() ??
                item['variant_name']?.toString() ??
                item['sku']?.toString() ??
                'Item';
            final quantity = item['quantity'] ?? 1;
            return '$quantity x $name';
          })
          .join(' • ');
    }

    await showThqDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setLocalState) {
          return AlertDialog(
            titlePadding: const EdgeInsets.fromLTRB(14, 12, 10, 4),
            contentPadding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
            title: Row(
              children: [
                const Icon(Icons.history_rounded, size: 19),
                const SizedBox(width: 7),
                const Expanded(
                  child: Text(
                    'KOT History / Reprint',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                ),
                for (final range in const [7, 30, 90]) ...[
                  ChoiceChip(
                    visualDensity: const VisualDensity(
                      horizontal: -3,
                      vertical: -3,
                    ),
                    label: Text('${range}D'),
                    selected: days == range,
                    onSelected: (_) {
                      setLocalState(() {
                        days = range;
                        historyFuture = loadHistory();
                      });
                    },
                  ),
                  const SizedBox(width: 4),
                ],
                IconButton(
                  tooltip: 'Refresh KOT history',
                  visualDensity: VisualDensity.compact,
                  onPressed: () {
                    setLocalState(() {
                      historyFuture = loadHistory();
                    });
                  },
                  icon: const Icon(Icons.refresh_rounded, size: 17),
                ),
              ],
            ),
            content: SizedBox(
              width: 920,
              height: 620,
              child: FutureBuilder<List<Map<String, dynamic>>>(
                future: historyFuture,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Center(child: CircularProgressIndicator());
                  }

                  if (snapshot.hasError) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.error_outline, size: 30),
                            const SizedBox(height: 8),
                            Text(
                              snapshot.error.toString(),
                              textAlign: TextAlign.center,
                              style: const TextStyle(fontSize: 11),
                            ),
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              onPressed: () {
                                setLocalState(() {
                                  historyFuture = loadHistory();
                                });
                              },
                              icon: const Icon(Icons.refresh_rounded, size: 15),
                              label: const Text('Retry'),
                            ),
                          ],
                        ),
                      ),
                    );
                  }

                  final rows = snapshot.data ?? const <Map<String, dynamic>>[];

                  if (rows.isEmpty) {
                    return const Center(
                      child: Text(
                        'No KOT history was found for this period.',
                        style: TextStyle(fontSize: 11),
                      ),
                    );
                  }

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        '${rows.length} historical KOT(s) • last $days day(s)',
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Expanded(
                        child: ListView.separated(
                          itemCount: rows.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 5),
                          itemBuilder: (context, index) {
                            final kot = rows[index];
                            final kind = kot['kind']?.toString() ?? 'items';
                            final isVoid = kind == 'void';
                            final status = kot['status']?.toString() ?? '';
                            final waiter = kot['waiter_name']?.toString() ?? '';
                            final table = kot['table_name']?.toString() ?? '';

                            return Container(
                              padding: const EdgeInsets.all(9),
                              decoration: BoxDecoration(
                                color: Theme.of(context).colorScheme.surface,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: isVoid
                                      ? Theme.of(context).colorScheme.error
                                            .withValues(alpha: .55)
                                      : Theme.of(
                                          context,
                                        ).colorScheme.outlineVariant,
                                ),
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Container(
                                    width: 72,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: isVoid
                                          ? Theme.of(
                                              context,
                                            ).colorScheme.errorContainer
                                          : Theme.of(
                                              context,
                                            ).colorScheme.primaryContainer,
                                      borderRadius: BorderRadius.circular(7),
                                    ),
                                    child: Column(
                                      children: [
                                        Text(
                                          isVoid ? 'VOID' : 'KOT',
                                          style: const TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        Text(
                                          kot['kot_number']?.toString() ?? '-',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                '${kot['order_number'] ?? 'Order'}'
                                                '${table.isNotEmpty ? ' • $table' : ''}',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ),
                                            Text(
                                              displayTime(kot['sent_at']),
                                              style: TextStyle(
                                                fontSize: 11,
                                                color: Theme.of(
                                                  context,
                                                ).colorScheme.onSurfaceVariant,
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          itemSummary(kot),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          [
                                            if (status.isNotEmpty)
                                              status
                                                  .replaceAll('_', ' ')
                                                  .toUpperCase(),
                                            if (waiter.isNotEmpty)
                                              'Waiter: $waiter',
                                            if ((kot['note']
                                                    ?.toString()
                                                    .trim()
                                                    .isNotEmpty ??
                                                false))
                                              'Note: ${kot['note']}',
                                          ].join(' • '),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: Theme.of(
                                              context,
                                            ).colorScheme.onSurfaceVariant,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  OutlinedButton.icon(
                                    onPressed: () => _reprintRestaurantKot(kot),
                                    icon: const Icon(
                                      Icons.print_outlined,
                                      size: 14,
                                    ),
                                    label: const Text('Reprint'),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Close'),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _operationsView() {
    final scheme = Theme.of(context).colorScheme;

    return DefaultTabController(
      length: 2,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            height: 44,
            margin: const EdgeInsets.fromLTRB(4, 0, 4, 5),
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLowest,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: TabBar(
              dividerColor: Colors.transparent,
              indicator: BoxDecoration(
                color: scheme.primary,
                borderRadius: BorderRadius.circular(8),
              ),
              labelColor: scheme.onPrimary,
              unselectedLabelColor: scheme.onSurface,
              labelStyle: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
              tabs: const [
                Tab(
                  icon: Icon(Icons.table_restaurant_outlined, size: 15),
                  text: 'Tables',
                ),
                Tab(
                  icon: Icon(Icons.receipt_long_outlined, size: 15),
                  text: 'Orders',
                ),
              ],
            ),
          ),
          Expanded(child: TabBarView(children: [_floorView(), _ordersView()])),
        ],
      ),
    );
  }

  Widget _kitchenView() {
    final locationId = _locationId;
    final deviceId = _deviceId;
    final scheme = Theme.of(context).colorScheme;

    if (locationId == null || deviceId == null) {
      return const Center(
        child: Text(
          'This POS is not registered to a restaurant location.',
          style: TextStyle(fontSize: 11),
        ),
      );
    }

    return FutureBuilder<List<Map<String, dynamic>>>(
      future: _restaurant.kitchenQueue(
        tenantId: widget.session.business.id,
        locationId: locationId,
        deviceId: deviceId,
      ),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }

        if (snapshot.hasError) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    snapshot.error.toString(),
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 11, color: scheme.error),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: () => setState(() {}),
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('Retry Kitchen Queue'),
                  ),
                ],
              ),
            ),
          );
        }

        final rows = snapshot.data ?? const <Map<String, dynamic>>[];
        final groups = <String, List<Map<String, dynamic>>>{
          'QUEUED': rows
              .where((kot) => kot['status']?.toString() == 'queued')
              .toList(),
          'PREPARING': rows
              .where((kot) => kot['status']?.toString() == 'preparing')
              .toList(),
          'READY': rows
              .where((kot) => kot['status']?.toString() == 'ready')
              .toList(),
        };

        Widget kotCard(Map<String, dynamic> kot) {
          final kind = kot['kind']?.toString() ?? 'items';
          final status = kot['status']?.toString() ?? 'queued';
          final items = (kot['items'] as List? ?? const [])
              .map((raw) => Map<String, dynamic>.from(raw as Map))
              .toList();
          final elapsed =
              (kot['elapsed_minutes'] as num?)?.toInt() ??
              int.tryParse('${kot['elapsed_minutes']}') ??
              0;
          final isVoid = kind == 'void';
          final tableName = kot['table_name']?.toString().trim() ?? '';
          final orderType =
              kot['order_type']?.toString().replaceAll('_', ' ') ?? '';

          String modifiersText(Map<String, dynamic> item) {
            final modifiers = (item['modifiers'] as List? ?? const [])
                .map((raw) => Map<String, dynamic>.from(raw as Map))
                .map((modifier) => modifier['name']?.toString() ?? '')
                .where((name) => name.trim().isNotEmpty)
                .toList();
            return modifiers.join(', ');
          }

          Widget actionButton() {
            if (status == 'queued') {
              return FilledButton.icon(
                onPressed: () => _setKitchenKotStatus(kot, 'preparing'),
                icon: const Icon(Icons.play_arrow_rounded, size: 16),
                label: const Text('Start Preparing'),
              );
            }
            if (status == 'preparing') {
              return FilledButton.icon(
                onPressed: () => _setKitchenKotStatus(kot, 'ready'),
                icon: const Icon(Icons.check_circle_outline, size: 16),
                label: const Text('Mark Ready'),
              );
            }
            if (status == 'ready') {
              return FilledButton.icon(
                onPressed: () => _setKitchenKotStatus(kot, 'served'),
                icon: const Icon(Icons.room_service_outlined, size: 16),
                label: const Text('Mark Served'),
              );
            }
            return const SizedBox.shrink();
          }

          return Card(
            margin: const EdgeInsets.only(bottom: 6),
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.all(9),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: isVoid
                              ? scheme.errorContainer
                              : scheme.primaryContainer,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          isVoid ? 'VOID KOT' : kind.toUpperCase(),
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: isVoid
                                ? scheme.onErrorContainer
                                : scheme.onPrimaryContainer,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '${kot['kot_number'] ?? 'KOT'} • '
                          '${kot['order_number'] ?? 'Order'}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Text(
                        '$elapsed min',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: elapsed >= 20
                              ? FontWeight.w600
                              : FontWeight.w700,
                          color: elapsed >= 20
                              ? scheme.error
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(
                    [
                      if (tableName.isNotEmpty) tableName,
                      if (orderType.isNotEmpty) orderType.toUpperCase(),
                      if ((kot['guest_count'] as num?) != null)
                        '${kot['guest_count']} guest(s)',
                    ].join(' • '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  if ((kot['chef_note']?.toString().trim().isNotEmpty ??
                          false) ||
                      (kot['note']?.toString().trim().isNotEmpty ?? false)) ...[
                    const SizedBox(height: 5),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest.withValues(
                          alpha: .45,
                        ),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        [
                          if (kot['chef_note']?.toString().trim().isNotEmpty ??
                              false)
                            'Chef: ${kot['chef_note']}',
                          if (kot['note']?.toString().trim().isNotEmpty ??
                              false)
                            'KOT: ${kot['note']}',
                        ].join('\n'),
                        style: const TextStyle(fontSize: 11),
                      ),
                    ),
                  ],
                  const SizedBox(height: 6),
                  ...items.map((item) {
                    final modifiers = modifiersText(item);
                    final itemNote = item['item_note']?.toString().trim() ?? '';
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 5),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 42,
                            child: Text(
                              '${item['quantity'] ?? 1} x',
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item['product_name']?.toString() ??
                                      item['variant_name']?.toString() ??
                                      item['sku']?.toString() ??
                                      'Item',
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (modifiers.isNotEmpty)
                                  Text(
                                    '+ $modifiers',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                if (itemNote.isNotEmpty)
                                  Text(
                                    itemNote,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontStyle: FontStyle.italic,
                                      color: isVoid
                                          ? scheme.error
                                          : scheme.onSurfaceVariant,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  }),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      Text(
                        status.replaceAll('_', ' ').toUpperCase(),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: scheme.primary,
                        ),
                      ),
                      const Spacer(),
                      actionButton(),
                    ],
                  ),
                ],
              ),
            ),
          );
        }

        Widget column(String label, List<Map<String, dynamic>> columnRows) {
          return Container(
            decoration: BoxDecoration(
              color: scheme.surface,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: scheme.outlineVariant),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                Container(
                  height: 38,
                  padding: const EdgeInsets.symmetric(horizontal: 9),
                  color: scheme.surfaceContainerHighest.withValues(alpha: .45),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          label,
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Text(
                        '${columnRows.length}',
                        style: TextStyle(
                          fontSize: 11,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: columnRows.isEmpty
                      ? Center(
                          child: Text(
                            'No ${label.toLowerCase()} KOTs',
                            style: TextStyle(
                              fontSize: 11,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.all(6),
                          itemCount: columnRows.length,
                          itemBuilder: (context, index) =>
                              kotCard(columnRows[index]),
                        ),
                ),
              ],
            ),
          );
        }

        return Column(
          children: [
            SizedBox(
              height: 34,
              child: Row(
                children: [
                  Text(
                    '${rows.length} live kitchen ticket(s)',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  OutlinedButton.icon(
                    onPressed: _showRestaurantKotHistory,
                    icon: const Icon(Icons.history_rounded, size: 15),
                    label: const Text('History / Reprint'),
                  ),
                  const SizedBox(width: 5),
                  OutlinedButton.icon(
                    onPressed: () => setState(() {}),
                    icon: const Icon(Icons.refresh_rounded, size: 15),
                    label: const Text('Refresh Kitchen'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 5),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  if (constraints.maxWidth < 820) {
                    return ListView(
                      padding: EdgeInsets.zero,
                      children: [
                        SizedBox(
                          height: 360,
                          child: column('QUEUED', groups['QUEUED']!),
                        ),
                        const SizedBox(height: 5),
                        SizedBox(
                          height: 360,
                          child: column('PREPARING', groups['PREPARING']!),
                        ),
                        const SizedBox(height: 5),
                        SizedBox(
                          height: 360,
                          child: column('READY', groups['READY']!),
                        ),
                      ],
                    );
                  }

                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: column('QUEUED', groups['QUEUED']!)),
                      const SizedBox(width: 5),
                      Expanded(
                        child: column('PREPARING', groups['PREPARING']!),
                      ),
                      const SizedBox(width: 5),
                      Expanded(child: column('READY', groups['READY']!)),
                    ],
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }

  Future<void> _showRestaurantWaitlist() async {
    await showThqDialog<void>(
      context: context,
      builder: (dialogContext) {
        final size = MediaQuery.sizeOf(dialogContext);
        return Dialog(
          insetPadding: const EdgeInsets.all(24),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            width: (size.width * .86).clamp(760.0, 1280.0).toDouble(),
            height: (size.height * .82).clamp(540.0, 820.0).toDouble(),
            child: Column(
              children: [
                Container(
                  height: 52,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                    color: Theme.of(dialogContext).colorScheme.surface,
                    border: Border(
                      bottom: BorderSide(
                        color: Theme.of(
                          dialogContext,
                        ).colorScheme.outlineVariant,
                      ),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.groups_2_outlined,
                        size: 18,
                        color: Theme.of(dialogContext).colorScheme.primary,
                      ),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'Restaurant Waitlist',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Close',
                        onPressed: () => Navigator.pop(dialogContext),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: _waitlistView(),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());

    final scheme = Theme.of(context).colorScheme;
    final occupied = _tables
        .where(
          (table) =>
              table['active'] != false &&
              _tableOrder(table['id']?.toString() ?? '') != null,
        )
        .length;
    final ready = _orders
        .where((order) => order['status']?.toString() == 'ready')
        .length;

    final workspace = widget.workspace;
    final isKitchen = workspace == 'kitchen';
    final isReports = workspace == 'reports';

    final title = isKitchen
        ? 'Restaurant Kitchen'
        : isReports
        ? 'Restaurant Reports'
        : 'Restaurant Operations';

    final subtitle = isKitchen
        ? 'Live KOT queue and kitchen status'
        : isReports
        ? 'Custom-date restaurant performance and audit reporting'
        : '${_orders.length} live | $occupied occupied | $ready ready';

    Widget workspaceBody() {
      if (isKitchen) return _kitchenView();
      if (isReports) return _restaurantAnalyticsView();
      return _operationsView();
    }

    return Padding(
      padding: const EdgeInsets.all(6),
      child: Column(
        children: [
          Container(
            height: 48,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              color: scheme.surface,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: Row(
              children: [
                Container(
                  width: 4,
                  height: 25,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          color: scheme.onSurface,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (!isKitchen && !isReports) ...[
                  if (widget.session.hasPermission('restaurant.manage'))
                    OutlinedButton.icon(
                      onPressed: _addTable,
                      icon: const Icon(
                        Icons.table_restaurant_outlined,
                        size: 15,
                      ),
                      label: const Text('Tables'),
                    ),
                  const SizedBox(width: 4),
                  OutlinedButton.icon(
                    onPressed: _showRestaurantWaitlist,
                    icon: const Icon(Icons.groups_2_outlined, size: 15),
                    label: const Text('Waitlist'),
                  ),
                  const SizedBox(width: 4),
                  FilledButton.icon(
                    onPressed: _newOrder,
                    icon: const Icon(Icons.add, size: 15),
                    label: const Text('New Order'),
                  ),
                ],
                const SizedBox(width: 2),
                IconButton(
                  tooltip: 'Refresh',
                  visualDensity: VisualDensity.compact,
                  onPressed: isReports ? _reloadRestaurantAnalytics : _load,
                  icon: const Icon(Icons.refresh_rounded, size: 17),
                ),
              ],
            ),
          ),
          if (!isKitchen && !isReports) ...[
            const SizedBox(height: 5),
            _restaurantDashboardStrip(),
          ],
          if (_error != null) ...[
            const SizedBox(height: 5),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(
                color: scheme.errorContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                _error!,
                maxLines: 2,
                style: TextStyle(fontSize: 11, color: scheme.onErrorContainer),
              ),
            ),
          ],
          const SizedBox(height: 5),
          Expanded(child: workspaceBody()),
        ],
      ),
    );
  }
}

class _RestaurantBillingChoice {
  final String customerId;
  final List<Map<String, dynamic>> paymentAllocations;
  final DateTime? dueDate;
  final double roundOff;
  final String note;
  final String discountType;
  final double discountValue;
  final List<Map<String, dynamic>> chargeSelections;

  const _RestaurantBillingChoice({
    required this.customerId,
    required this.paymentAllocations,
    required this.dueDate,
    required this.roundOff,
    required this.note,
    required this.discountType,
    required this.discountValue,
    required this.chargeSelections,
  });
}

class _RestaurantCheckoutStep extends StatelessWidget {
  final String number;
  final String label;
  final bool active;
  final bool complete;

  const _RestaurantCheckoutStep({
    required this.number,
    required this.label,
    required this.active,
    required this.complete,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final background = active || complete
        ? scheme.primary
        : scheme.surfaceContainerHighest;
    final foreground = active || complete
        ? scheme.onPrimary
        : scheme.onSurfaceVariant;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            complete ? '\u2713' : number,
            style: TextStyle(
              color: foreground,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              color: foreground,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _RestaurantLine {
  final InventoryProduct product;
  ProductUnitOption? unit;
  double quantity;

  _RestaurantLine(this.product)
    : unit = product.defaultSaleUnit,
      quantity = product.defaultSaleUnit?.quantityStep ?? product.quantityStep;

  double get unitPrice =>
      unit?.salePriceFor(product.sellingPrice) ?? product.sellingPrice;
  double get quantityStep => (unit?.quantityStep ?? product.quantityStep) > 0
      ? (unit?.quantityStep ?? product.quantityStep)
      : 1;
}
