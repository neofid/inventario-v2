import '../utils/form_errors.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../models/supplier.dart';
import '../providers/inventory_provider.dart';

class AddEditSupplierScreen extends StatefulWidget {
  final Supplier? supplier;

  const AddEditSupplierScreen({super.key, this.supplier});

  @override
  State<AddEditSupplierScreen> createState() => _AddEditSupplierScreenState();
}

class _AddEditSupplierScreenState extends State<AddEditSupplierScreen> {
  final _formKey = GlobalKey<FormState>();
  late String _name;
  late String _contactName;
  late String _phone;
  late String _email;
  late String _rif;
  final _rifController = TextEditingController();
  String? _rifPrefixError;

  bool get _isEditing => widget.supplier != null;

  /// Proveedor del exterior (importación): documento libre, obligatorio, sin validar.
  bool _foreign = false;
  String _kind = 'comercial';
  String _docType = 'RIF';
  static const _docTypes = ['RIF', 'ID', 'Pasaporte', 'Otro documento'];

  @override
  void initState() {
    super.initState();
    _name = widget.supplier?.name ?? '';
    _contactName = widget.supplier?.contactName ?? '';
    _phone = widget.supplier?.phone ?? '';
    _email = widget.supplier?.email ?? '';
    _rif = widget.supplier?.rif ?? '';
    _rifController.text = _rif;
    _foreign = widget.supplier?.isForeign ?? false;
    _kind = widget.supplier?.kind ?? 'comercial';
    _docType = _docTypes.contains(widget.supplier?.docType) ? widget.supplier!.docType! : 'RIF';
    _nameC.text = _name;
    _contactC.text = _contactName;
    _phoneC.text = _phone;
    _emailC.text = _email;
  }

  // los campos de texto se leen directo de sus controladores (con initialValue + onSaved a veces se enviaba el valor anterior)
  final _nameC = TextEditingController();
  final _contactC = TextEditingController();
  final _phoneC = TextEditingController();
  final _emailC = TextEditingController();

  @override
  void dispose() {
    _nameC.dispose();
    _contactC.dispose();
    _phoneC.dispose();
    _emailC.dispose();
    _rifController.dispose();
    super.dispose();
  }

  Future<void> _saveForm() async {
    if (!_formKey.currentState!.validate()) {
      final err = scrollToFirstFormError(_formKey.currentContext);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se guardó: ${err ?? 'revisa los campos marcados en rojo'}')));
      return;
    }
    _formKey.currentState!.save();
    _name = _nameC.text.trim();
    _contactName = _contactC.text.trim();
    _phone = _phoneC.text.trim();
    _email = _emailC.text.trim();
    _rif = _rifController.text.trim();

    final provider = Provider.of<InventoryProvider>(context, listen: false);

    final newSupplier = Supplier(
      id: widget.supplier?.id,
      name: _name,
      contactName: _contactName,
      phone: _phone,
      email: _email,
      rif: _rif.isNotEmpty ? (_foreign ? _rif : Supplier.formatRif(_rif)) : null,
      isForeign: _foreign,
      docType: _foreign ? _docType : null,
      kind: _kind,
    );

    if (!_isEditing) {
      await provider.addSupplier(newSupplier);
    } else {
      await provider.updateSupplier(newSupplier);
    }

    if (!mounted) return;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_isEditing ? 'Editar Proveedor' : 'Nuevo Proveedor'),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800),
          child: Form(
            key: _formKey,
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                // Avatar decorativo
                Center(
                  child: Container(
                    width: 80,
                    height: 80,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          const Color(0xFF5C6BC0),
                          const Color(0xFF5C6BC0).withAlpha(180),
                        ],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      borderRadius: BorderRadius.circular(22),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFF5C6BC0).withAlpha(40),
                          blurRadius: 12,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    child: Center(
                      child: _isEditing
                          ? Text(
                              _name.isNotEmpty ? _name[0].toUpperCase() : '?',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 32,
                                fontWeight: FontWeight.w700,
                              ),
                            )
                          : const Icon(Icons.local_shipping_outlined,
                              color: Colors.white, size: 36),
                    ),
                  ),
                ),
                const SizedBox(height: 28),

                // Sección: Datos del proveedor
                _buildSectionHeader(context, 'Información', Icons.business_rounded),
                const SizedBox(height: 12),

                // Razón Social
                TextFormField(
                  controller: _nameC,
                  decoration: const InputDecoration(
                    labelText: 'Razón Social',
                    prefixIcon: Icon(Icons.business_outlined),
                  ),
                  textInputAction: TextInputAction.next,
                  textCapitalization: TextCapitalization.characters,
                  inputFormatters: [
                    TextInputFormatter.withFunction(
                      (oldValue, newValue) =>
                          newValue.copyWith(text: newValue.text.toUpperCase()),
                    ),
                  ],
                  validator: (value) => (value == null || value.isEmpty)
                      ? 'Ingrese la razón social'
                      : null,
                  onSaved: (value) => _name = value!,
                ),
                const SizedBox(height: 14),

                // Tipo de proveedor: nacional (RIF validado) o del exterior (documento libre)
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: false, icon: Icon(Icons.home_work_outlined), label: Text('Nacional')),
                    ButtonSegment(value: true, icon: Icon(Icons.public_rounded), label: Text('Del exterior')),
                  ],
                  selected: {_foreign},
                  showSelectedIcon: false,
                  onSelectionChanged: (v) => setState(() => _foreign = v.first),
                ),
                const SizedBox(height: 14),

                // Comercial o organismo (Tesoro Nacional, SENIAT, aduana…): en la contabilidad el organismo va a impuestos y tasas por pagar
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'comercial', icon: Icon(Icons.storefront_outlined), label: Text('Comercial')),
                    ButtonSegment(value: 'organismo', icon: Icon(Icons.account_balance_outlined), label: Text('Organismo')),
                  ],
                  selected: {_kind},
                  showSelectedIcon: false,
                  onSelectionChanged: (v) => setState(() => _kind = v.first),
                ),
                const SizedBox(height: 14),

                if (_foreign) ...[
                  // proveedor del exterior: RIF, ID, pasaporte u otro documento; opcional y SIN validación ni formato
                  DropdownButtonFormField<String>(
                    value: _docType,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Tipo de documento', prefixIcon: Icon(Icons.badge_outlined)),
                    items: [for (final t in _docTypes) DropdownMenuItem(value: t, child: Text(t))],
                    onChanged: (v) => setState(() => _docType = v ?? 'RIF'),
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _rifController,
                    decoration: InputDecoration(
                      labelText: '$_docType (número o código)',
                      prefixIcon: const Icon(Icons.fingerprint_rounded),
                      helperText: 'Opcional. Se guarda tal cual, sin validar.',
                    ),
                    textInputAction: TextInputAction.next,
                    onSaved: (value) => _rif = value?.trim() ?? '',
                  ),
                ] else
                TextFormField(
                  controller: _rifController,
                  decoration: InputDecoration(
                    labelText: 'RIF',
                    prefixIcon: const Icon(Icons.fingerprint_rounded),
                    hintText: 'ej. J-12345678-0',
                    helperText: 'Prefijos: V · E · J · G · P',
                    errorText: _rifPrefixError,
                    suffixIcon: _rifController.text.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear_rounded, size: 18),
                            onPressed: () {
                              _rifController.clear();
                              setState(() { _rif = ''; _rifPrefixError = null; });
                            },
                          )
                        : null,
                  ),
                  textInputAction: TextInputAction.next,
                  textCapitalization: TextCapitalization.characters,
                  inputFormatters: [
                    TextInputFormatter.withFunction((oldValue, newValue) {
                      final text = newValue.text.toUpperCase();
                      if (text.isNotEmpty && !'VEJGP'.contains(text[0])) {
                        return oldValue;
                      }
                      final formatted = Supplier.formatRif(text);
                      return TextEditingValue(
                        text: formatted,
                        selection: TextSelection.collapsed(offset: formatted.length),
                      );
                    }),
                  ],
                  onChanged: (v) {
                    setState(() {
                      _rif = v;
                      if (v.isNotEmpty && !'VEJGP'.contains(v[0].toUpperCase())) {
                        _rifPrefixError = 'Prefijo inválido. Use: V, E, J, G o P';
                      } else {
                        _rifPrefixError = null;
                      }
                    });
                  },
                  validator: Supplier.validateRif,
                  onSaved: (value) => _rif = value?.trim() ?? '',
                ),
                const SizedBox(height: 14),

                // Persona de Contacto
                TextFormField(
                  controller: _contactC,
                  decoration: const InputDecoration(
                    labelText: 'Persona de Contacto',
                    prefixIcon: Icon(Icons.person_outline_rounded),
                    hintText: 'Opcional',
                  ),
                  textInputAction: TextInputAction.next,
                  textCapitalization: TextCapitalization.characters,
                  inputFormatters: [
                    TextInputFormatter.withFunction(
                      (oldValue, newValue) =>
                          newValue.copyWith(text: newValue.text.toUpperCase()),
                    ),
                  ],
                  onSaved: (value) => _contactName = value ?? '',
                ),

                const SizedBox(height: 24),

                // Sección: Contacto
                _buildSectionHeader(context, 'Contacto', Icons.contact_phone_outlined),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _phoneC,
                  decoration: const InputDecoration(
                    labelText: 'Teléfono',
                    prefixIcon: Icon(Icons.phone_outlined),
                    hintText: 'Opcional',
                  ),
                  keyboardType: TextInputType.phone,
                  textInputAction: TextInputAction.next,
                  onSaved: (value) => _phone = value ?? '',
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _emailC,
                  decoration: const InputDecoration(
                    labelText: 'Email',
                    prefixIcon: Icon(Icons.email_outlined),
                    hintText: 'Opcional',
                  ),
                  keyboardType: TextInputType.emailAddress,
                  textInputAction: TextInputAction.done,
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) return null;
                    final valid = RegExp(
                      r'^[a-zA-Z0-9._%+\-]+@[a-zA-Z0-9.\-]+\.[a-zA-Z]{2,}$',
                    ).hasMatch(value.trim());
                    return valid ? null : 'Ingrese un email válido';
                  },
                  onSaved: (value) => _email = value?.trim() ?? '',
                ),

                const SizedBox(height: 32),

                SizedBox(
                  height: 52,
                  child: ElevatedButton.icon(
                    onPressed: _saveForm,
                    icon: Icon(_isEditing ? Icons.check_rounded : Icons.add_rounded),
                    label: Text(
                        _isEditing ? 'Actualizar Proveedor' : 'Guardar Proveedor'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSectionHeader(BuildContext context, String title, IconData icon) {
    return Row(
      children: [
        Icon(icon, size: 20, color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 8),
        Text(
          title,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: Theme.of(context).colorScheme.primary,
            letterSpacing: 0.3,
          ),
        ),
      ],
    );
  }
}
