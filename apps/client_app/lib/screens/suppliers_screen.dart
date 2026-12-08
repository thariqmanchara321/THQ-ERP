import 'package:flutter/material.dart';
import 'package:thq_ui/thq_ui.dart';

import '../models/client_session.dart';
import '../models/supplier.dart';
import '../services/supplier_service.dart';
import '../widgets/gst_party_master_fields.dart';
import 'party_statement_screen.dart';

class SuppliersScreen extends StatefulWidget {
  final ClientSession session;

  const SuppliersScreen({super.key, required this.session});

  @override
  State<SuppliersScreen> createState() => _SuppliersScreenState();
}

class _SuppliersScreenState extends State<SuppliersScreen> {
  final SupplierService _service = SupplierService();

  final TextEditingController _searchController = TextEditingController();

  late Future<List<Supplier>> _suppliersFuture;

  String _search = '';

  bool get _canManage => widget.session.hasPermission('suppliers.manage');

  @override
  void initState() {
    super.initState();

    _loadSuppliers();
  }

  void _loadSuppliers() {
    _suppliersFuture = _service.getSuppliers(
      tenantId: widget.session.business.id,
    );
  }

  Future<void> _refresh() async {
    setState(() {
      _loadSuppliers();
    });

    await _suppliersFuture;
  }

  List<Supplier> _filter(List<Supplier> suppliers) {
    final query = _search.trim().toLowerCase();

    if (query.isEmpty) {
      return suppliers;
    }

    return suppliers.where((supplier) {
      final searchable = [
        supplier.name,
        supplier.publicId,
        supplier.contactPerson ?? '',
        supplier.phone ?? '',
        supplier.email ?? '',
        supplier.taxNumber ?? '',
        supplier.city ?? '',
        supplier.state ?? '',
      ];

      return searchable.any((value) => value.toLowerCase().contains(query));
    }).toList();
  }

  Future<void> _addSupplier() async {
    final changed = await showThqDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _SupplierFormDialog(session: widget.session),
    );

    if (changed == true && mounted) {
      setState(() {
        _loadSuppliers();
      });

      ThqNotify.success(context, 'Supplier created successfully.');
    }
  }

  Future<void> _editSupplier(Supplier supplier) async {
    if (!_canManage) {
      return;
    }

    final changed = await showThqDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) =>
          _SupplierFormDialog(session: widget.session, supplier: supplier),
    );

    if (changed == true && mounted) {
      setState(() {
        _loadSuppliers();
      });

      ThqNotify.success(context, 'Supplier updated successfully.');
    }
  }

  @override
  void dispose() {
    _searchController.dispose();

    super.dispose();
  }

  Future<void> _openStatement(Supplier supplier) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PartyStatementScreen(
          session: widget.session,
          partyId: supplier.id,
          customer: false,
          title: 'Supplier Statement',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 9, 12, 12),
      child: Column(
        children: [
          SizedBox(
            height: 48,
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
                      const Text(
                        'Suppliers',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        'Vendor master, tax details and supplier statements',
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
                  tooltip: 'Refresh suppliers',
                  visualDensity: VisualDensity.compact,
                  onPressed: _refresh,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                ),
                if (_canManage)
                  FilledButton.icon(
                    onPressed: _addSupplier,
                    icon: const Icon(Icons.add, size: 16),
                    label: const Text('Add Supplier'),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Container(
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 7),
            decoration: BoxDecoration(
              color: scheme.surface,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: TextField(
              controller: _searchController,
              onChanged: (value) {
                setState(() {
                  _search = value;
                });
              },
              decoration: InputDecoration(
                hintText: 'Search supplier, phone, GSTIN, city...',
                prefixIcon: const Icon(Icons.search, size: 17),
                suffixIcon: _search.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear',
                        visualDensity: VisualDensity.compact,
                        onPressed: () {
                          _searchController.clear();
                          setState(() {
                            _search = '';
                          });
                        },
                        icon: const Icon(Icons.close, size: 17),
                      ),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
              ),
            ),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: FutureBuilder<List<Supplier>>(
              future: _suppliersFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }

                if (snapshot.hasError) {
                  return _SupplierErrorView(
                    message: snapshot.error.toString(),
                    onRetry: _refresh,
                  );
                }

                final all = snapshot.data ?? const <Supplier>[];
                final suppliers = _filter(all);

                if (all.isEmpty) {
                  return _EmptySuppliers(
                    canManage: _canManage,
                    onAdd: _addSupplier,
                  );
                }

                if (suppliers.isEmpty) {
                  return const Center(
                    child: Text('No suppliers match your search.'),
                  );
                }

                return LayoutBuilder(
                  builder: (context, constraints) {
                    final compact = constraints.maxWidth < 820;
                    final veryCompact = constraints.maxWidth < 620;

                    return Container(
                      decoration: BoxDecoration(
                        color: scheme.surface,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: scheme.outlineVariant),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        children: [
                          if (!veryCompact)
                            Container(
                              height: 40,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                              ),
                              color: scheme.surfaceContainerHighest,
                              child: _supplierHeader(compact: compact),
                            ),
                          Expanded(
                            child: RefreshIndicator(
                              onRefresh: _refresh,
                              child: ListView.builder(
                                physics: const AlwaysScrollableScrollPhysics(),
                                padding: EdgeInsets.zero,
                                itemCount: suppliers.length,
                                itemBuilder: (context, index) {
                                  final supplier = suppliers[index];
                                  return _SupplierCard(
                                    supplier: supplier,
                                    compact: compact,
                                    veryCompact: veryCompact,
                                    canManage: _canManage,
                                    onEdit: () => _editSupplier(supplier),
                                    onStatement: () => _openStatement(supplier),
                                  );
                                },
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

  Widget _supplierHeader({required bool compact}) {
    Widget cell(String label, int flex) => Expanded(
      flex: flex,
      child: Text(
        label,
        maxLines: 1,
        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
      ),
    );

    return Row(
      children: [
        cell('Supplier', 4),
        cell('Contact', 3),
        if (!compact) cell('Tax / Location', 3),
        const SizedBox(width: 72, child: Text('Status')),
        const SizedBox(width: 72),
      ],
    );
  }
}

class _SupplierCard extends StatelessWidget {
  final Supplier supplier;
  final bool compact;
  final bool veryCompact;
  final bool canManage;
  final VoidCallback onEdit;
  final VoidCallback onStatement;

  const _SupplierCard({
    required this.supplier,
    required this.compact,
    required this.veryCompact,
    required this.canManage,
    required this.onEdit,
    required this.onStatement,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final location = [
      supplier.city,
      supplier.state,
    ].where((value) => value != null && value.isNotEmpty).join(', ');

    if (veryCompact) {
      return Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onStatement,
          child: Container(
            constraints: const BoxConstraints(minHeight: 52),
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: scheme.outlineVariant)),
            ),
            child: Row(
              children: [
                const Icon(Icons.local_shipping_outlined, size: 17),
                const SizedBox(width: 7),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        supplier.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        [
                          supplier.publicId,
                          supplier.phone ?? '',
                          location,
                        ].where((value) => value.isNotEmpty).join(' | '),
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
                IconButton(
                  tooltip: 'Statement',
                  visualDensity: VisualDensity.compact,
                  onPressed: onStatement,
                  icon: const Icon(Icons.receipt_long_outlined, size: 15),
                ),
                if (canManage)
                  IconButton(
                    tooltip: 'Edit Supplier',
                    visualDensity: VisualDensity.compact,
                    onPressed: onEdit,
                    icon: const Icon(Icons.edit_outlined, size: 15),
                  ),
              ],
            ),
          ),
        ),
      );
    }

    Widget cell(Widget child, int flex) => Expanded(
      flex: flex,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: child,
      ),
    );

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onStatement,
        child: Container(
          constraints: const BoxConstraints(minHeight: 52),
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: scheme.outlineVariant)),
          ),
          child: Row(
            children: [
              cell(
                Row(
                  children: [
                    Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: scheme.primary.withValues(alpha: .08),
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: Icon(
                        Icons.local_shipping_outlined,
                        size: 15,
                        color: scheme.primary,
                      ),
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            supplier.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            supplier.publicId.isEmpty
                                ? supplier.contactPerson ?? ''
                                : '${supplier.publicId} | ${supplier.contactPerson ?? ''}',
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
                4,
              ),
              cell(
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      supplier.phone ?? 'No phone',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11),
                    ),
                    Text(
                      supplier.email ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                3,
              ),
              if (!compact)
                cell(
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        supplier.gstSummary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11),
                      ),
                      Text(
                        location,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  3,
                ),
              SizedBox(
                width: 72,
                child: Text(
                  supplier.status.toUpperCase(),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: supplier.isActive
                        ? scheme.primary
                        : scheme.onSurfaceVariant,
                  ),
                ),
              ),
              SizedBox(
                width: 72,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    IconButton(
                      tooltip: 'Statement',
                      visualDensity: VisualDensity.compact,
                      onPressed: onStatement,
                      icon: const Icon(Icons.receipt_long_outlined, size: 15),
                    ),
                    if (canManage)
                      IconButton(
                        tooltip: 'Edit Supplier',
                        visualDensity: VisualDensity.compact,
                        onPressed: onEdit,
                        icon: const Icon(Icons.edit_outlined, size: 15),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SupplierFormDialog extends StatefulWidget {
  final ClientSession session;
  final Supplier? supplier;

  const _SupplierFormDialog({required this.session, this.supplier});

  @override
  State<_SupplierFormDialog> createState() => _SupplierFormDialogState();
}

class _SupplierFormDialogState extends State<_SupplierFormDialog> {
  final SupplierService _service = SupplierService();

  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _nameController;

  late final TextEditingController _contactController;

  late final TextEditingController _phoneController;

  late final TextEditingController _emailController;

  late final GstPartyMasterController _gstController;

  late final TextEditingController _address1Controller;

  late final TextEditingController _address2Controller;

  late final TextEditingController _cityController;

  late final TextEditingController _stateController;

  late final TextEditingController _postalController;

  late final TextEditingController _countryController;

  late final TextEditingController _notesController;

  String _status = 'active';

  bool _saving = false;

  String? _error;

  bool get _editing => widget.supplier != null;

  @override
  void initState() {
    super.initState();

    final supplier = widget.supplier;

    _nameController = TextEditingController(text: supplier?.name ?? '');

    _contactController = TextEditingController(
      text: supplier?.contactPerson ?? '',
    );

    _phoneController = TextEditingController(text: supplier?.phone ?? '');

    _emailController = TextEditingController(text: supplier?.email ?? '');

    _gstController = GstPartyMasterController(
      registrationType: supplier?.gstRegistrationType ?? 'unregistered',
      gstin: supplier?.gstGstin ?? supplier?.taxNumber,
      initiallyConfigured: supplier?.gstConfigured ?? false,
    );

    _address1Controller = TextEditingController(
      text: supplier?.addressLine1 ?? '',
    );

    _address2Controller = TextEditingController(
      text: supplier?.addressLine2 ?? '',
    );

    _cityController = TextEditingController(text: supplier?.city ?? '');

    _stateController = TextEditingController(text: supplier?.state ?? 'Kerala');

    _postalController = TextEditingController(text: supplier?.postalCode ?? '');

    _countryController = TextEditingController(
      text: supplier?.country ?? 'India',
    );

    _notesController = TextEditingController(text: supplier?.notes ?? '');

    _status = supplier?.status ?? 'active';
  }

  String? _required(String? value) {
    if (value == null || value.trim().isEmpty) {
      return 'Supplier name is required.';
    }

    return null;
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) {
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      if (_editing) {
        await _service.updateSupplier(
          tenantId: widget.session.business.id,

          supplierId: widget.supplier!.id,

          name: _nameController.text,

          contactPerson: _contactController.text,

          phone: _phoneController.text,

          email: _emailController.text,

          gstin: _gstController.gstin,

          gstRegistrationType: _gstController.registrationType,

          addressLine1: _address1Controller.text,

          addressLine2: _address2Controller.text,

          city: _cityController.text,

          state: _stateController.text,

          postalCode: _postalController.text,

          country: _countryController.text,

          notes: _notesController.text,

          status: _status,
        );
      } else {
        await _service.createSupplier(
          tenantId: widget.session.business.id,

          name: _nameController.text,

          contactPerson: _contactController.text,

          phone: _phoneController.text,

          email: _emailController.text,

          gstin: _gstController.gstin,

          gstRegistrationType: _gstController.registrationType,

          addressLine1: _address1Controller.text,

          addressLine2: _address2Controller.text,

          city: _cityController.text,

          state: _stateController.text,

          postalCode: _postalController.text,

          country: _countryController.text,

          notes: _notesController.text,
        );
      }

      if (!mounted) {
        return;
      }

      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) {
        return;
      }

      setState(() {
        _error = error.toString();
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
    _nameController.dispose();
    _contactController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    _gstController.dispose();
    _address1Controller.dispose();
    _address2Controller.dispose();
    _cityController.dispose();
    _stateController.dispose();
    _postalController.dispose();
    _countryController.dispose();
    _notesController.dispose();

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(_editing ? 'Edit Supplier' : 'Add Supplier'),

      content: SizedBox(
        width: 760,

        child: SingleChildScrollView(
          child: Form(
            key: _formKey,

            child: Column(
              mainAxisSize: MainAxisSize.min,

              children: [
                _twoFields(
                  TextFormField(
                    controller: _nameController,

                    enabled: !_saving,

                    autofocus: !_editing,

                    validator: _required,

                    decoration: const InputDecoration(
                      labelText: 'Supplier Name *',

                      hintText: 'ABC Auto Electricals',

                      border: OutlineInputBorder(),
                    ),
                  ),

                  TextFormField(
                    controller: _contactController,

                    enabled: !_saving,

                    decoration: const InputDecoration(
                      labelText: 'Contact Person',

                      border: OutlineInputBorder(),
                    ),
                  ),
                ),

                const SizedBox(height: 16),

                _twoFields(
                  TextFormField(
                    controller: _phoneController,

                    enabled: !_saving,

                    keyboardType: TextInputType.phone,

                    decoration: const InputDecoration(
                      labelText: 'Phone',

                      border: OutlineInputBorder(),
                    ),
                  ),

                  TextFormField(
                    controller: _emailController,

                    enabled: !_saving,

                    keyboardType: TextInputType.emailAddress,

                    decoration: const InputDecoration(
                      labelText: 'Email',

                      border: OutlineInputBorder(),
                    ),
                  ),
                ),

                const SizedBox(height: 16),

                GstPartyMasterFields(
                  controller: _gstController,
                  enabled: !_saving,
                ),

                const SizedBox(height: 24),

                const Align(
                  alignment: Alignment.centerLeft,

                  child: Text(
                    'Address',

                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                  ),
                ),

                const SizedBox(height: 14),

                TextFormField(
                  controller: _address1Controller,

                  enabled: !_saving,

                  decoration: const InputDecoration(
                    labelText: 'Address Line 1',

                    border: OutlineInputBorder(),
                  ),
                ),

                const SizedBox(height: 14),

                TextFormField(
                  controller: _address2Controller,

                  enabled: !_saving,

                  decoration: const InputDecoration(
                    labelText: 'Address Line 2',

                    border: OutlineInputBorder(),
                  ),
                ),

                const SizedBox(height: 14),

                _twoFields(
                  TextFormField(
                    controller: _cityController,

                    enabled: !_saving,

                    decoration: const InputDecoration(
                      labelText: 'City',

                      border: OutlineInputBorder(),
                    ),
                  ),

                  TextFormField(
                    controller: _stateController,

                    enabled: !_saving,

                    decoration: const InputDecoration(
                      labelText: 'State',

                      border: OutlineInputBorder(),
                    ),
                  ),
                ),

                const SizedBox(height: 14),

                _twoFields(
                  TextFormField(
                    controller: _postalController,

                    enabled: !_saving,

                    decoration: const InputDecoration(
                      labelText: 'Postal Code',

                      border: OutlineInputBorder(),
                    ),
                  ),

                  TextFormField(
                    controller: _countryController,

                    enabled: !_saving,

                    decoration: const InputDecoration(
                      labelText: 'Country',

                      border: OutlineInputBorder(),
                    ),
                  ),
                ),

                const SizedBox(height: 16),

                TextFormField(
                  controller: _notesController,

                  enabled: !_saving,

                  maxLines: 3,

                  decoration: const InputDecoration(
                    labelText: 'Notes',

                    border: OutlineInputBorder(),
                  ),
                ),

                if (_editing) ...[
                  const SizedBox(height: 16),

                  DropdownButtonFormField<String>(
                    isExpanded: true,
                    initialValue: _status,

                    decoration: const InputDecoration(
                      labelText: 'Status',

                      border: OutlineInputBorder(),
                    ),

                    items: const [
                      DropdownMenuItem(value: 'active', child: Text('Active')),

                      DropdownMenuItem(
                        value: 'inactive',
                        child: Text('Inactive'),
                      ),
                    ],

                    onChanged: _saving
                        ? null
                        : (value) {
                            if (value == null) {
                              return;
                            }

                            setState(() {
                              _status = value;
                            });
                          },
                  ),
                ],

                if (_error != null) ...[
                  const SizedBox(height: 10),

                  Container(
                    width: double.infinity,

                    padding: const EdgeInsets.all(12),

                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.error,

                      borderRadius: BorderRadius.circular(8),
                    ),

                    child: Text(
                      _error!,

                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onError,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),

      actions: [
        TextButton(
          onPressed: _saving
              ? null
              : () {
                  Navigator.of(context).pop(false);
                },

          child: const Text('Cancel'),
        ),

        FilledButton.icon(
          onPressed: _saving ? null : _save,

          icon: _saving
              ? const SizedBox(
                  width: 17,
                  height: 17,

                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.save_outlined),

          label: Text(
            _saving
                ? 'Saving...'
                : _editing
                ? 'Save Changes'
                : 'Create Supplier',
          ),
        ),
      ],
    );
  }

  Widget _twoFields(Widget first, Widget second) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth > 520) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,

            children: [
              Expanded(child: first),

              const SizedBox(width: 14),

              Expanded(child: second),
            ],
          );
        }

        return Column(children: [first, const SizedBox(height: 14), second]);
      },
    );
  }
}

class _EmptySuppliers extends StatelessWidget {
  final bool canManage;
  final VoidCallback onAdd;

  const _EmptySuppliers({required this.canManage, required this.onAdd});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,

        children: [
          const Icon(Icons.local_shipping_outlined, size: 70),

          const SizedBox(height: 10),

          const Text(
            'No Suppliers Yet',

            style: TextStyle(fontSize: 23, fontWeight: FontWeight.bold),
          ),

          const SizedBox(height: 8),

          Text(
            canManage
                ? 'Create your first supplier to start recording purchases.'
                : 'No suppliers have been created yet.',

            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),

          if (canManage) ...[
            const SizedBox(height: 10),

            FilledButton.icon(
              onPressed: onAdd,

              icon: const Icon(Icons.add),

              label: const Text('Add First Supplier'),
            ),
          ],
        ],
      ),
    );
  }
}

class _SupplierErrorView extends StatelessWidget {
  final String message;

  final Future<void> Function() onRetry;

  const _SupplierErrorView({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,

        children: [
          const Icon(Icons.error_outline, size: 56),

          const SizedBox(height: 16),

          const Text(
            'Could not load suppliers',

            style: TextStyle(fontSize: 21, fontWeight: FontWeight.bold),
          ),

          const SizedBox(height: 10),

          Text(message, textAlign: TextAlign.center),

          const SizedBox(height: 10),

          OutlinedButton.icon(
            onPressed: () => onRetry(),

            icon: const Icon(Icons.refresh),

            label: const Text('Retry'),
          ),
        ],
      ),
    );
  }
}
