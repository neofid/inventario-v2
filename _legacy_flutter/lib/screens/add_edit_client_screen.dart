import '../widgets/rif_dup_notice.dart';
import '../widgets/autosave_marks.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:convert';
import 'dart:async';
import '../widgets/days_arrows.dart';
import '../utils/form_errors.dart';
import '../widgets/paste_field_button.dart';
import '../widgets/phone_paste_button.dart';
import 'dart:typed_data';
import '../widgets/rif_scan_card.dart';
import '../widgets/client_doc_field.dart';
import 'package:flutter/material.dart';
import '../utils/client_check.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../models/client.dart';
import '../models/seller.dart';
import '../models/zone.dart';
import '../widgets/zone_field.dart';
import '../providers/inventory_provider.dart';
import '../services/supabase_service.dart';
import '../widgets/client_changes_banner.dart';
import '../widgets/client_location_fields.dart';
import '../widgets/client_photo_field.dart';

class AddEditClientScreen extends StatefulWidget {
  final Client? client;

  /// Dentro de otra pantalla (con su barra lateral): no abre una ruta nueva,
  /// avisa con [onClose] cuando se guarda o se vuelve atrás.
  final bool embedded;
  final VoidCallback? onClose;

  const AddEditClientScreen({super.key, this.client, this.embedded = false, this.onClose});

  @override
  State<AddEditClientScreen> createState() => _AddEditClientScreenState();
}

class _AddEditClientScreenState extends State<AddEditClientScreen> with WidgetsBindingObserver {
  final _formKey = GlobalKey<FormState>();
  late String _name;
  late String _contactName;
  late String _phone;
  late String _phone2;
  late final TextEditingController _phoneCtrl;
  late final TextEditingController _phone2Ctrl;
  late final TextEditingController _emailCtrl;
  late final TextEditingController _contactCtrl;
  late String _email;
  late String _rif;
  final _addressCtrl = TextEditingController();
  final _fiscalCtrl = TextEditingController();
  final _latCtrl = TextEditingController();
  final _lngCtrl = TextEditingController();
  List<Seller> _sellers = [];
  int? _sellerId;
  String? _photoUrl;
  bool _active = true;
  List<Zone> _zones = [];
  int? _zoneId;
  final _creditCtrl = TextEditingController();
  final _daysCtrl = TextEditingController();
  bool _resolving = false;
  final _rifController = TextEditingController();
  final _nameCtrl = TextEditingController();
  String? _commercialUrl;
  ({Uint8List bytes, String ext})? _commercialFile;
  String? _rifDocUrl;
  ({Uint8List bytes, String ext})? _rifFile;
  String? _rifPrefixError;

  bool get _isEditing => widget.client != null;

  // ── Autoguardado ──
  // Cliente existente: contacto, teléfonos, correo, direcciones, coordenadas, zona y foto se guardan solos 1,4 s después de dejar de escribir
  // (el nombre, el RIF, el crédito, el vendedor y el estado siguen con el botón: piden revisar duplicados o son decisiones). Cliente nuevo: borrador local.
  late final AutoMarks _marks = AutoMarks(() {
    if (mounted && !_disposing) setState(() {});
  });
  Map<String, String> _lastVals = {};
  Map<String, String> _vals() => {
        'contact': _contactCtrl.text.trim(), 'phone': _phoneCtrl.text.trim(), 'phone2': _phone2Ctrl.text.trim(), 'email': _emailCtrl.text.trim(),
        'fiscal': _fiscalCtrl.text.trim(), 'address': _addressCtrl.text.trim(), 'lat': _latCtrl.text.trim(), 'lng': _lngCtrl.text.trim(),
      };
  Timer? _autoTimer;
  bool _chipVisible = false; // el indicador de la barra solo se usa para lo que no es un campo de texto (zona, foto) y para el borrador
  String _autoStatus = '';
  bool _autoError = false, _autoBusy = false, _disposing = false, _draftRestored = false;
  String _lastAutoSig = '';
  static final _emailRe = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]{2,}$');

  List<TextEditingController> get _allCtrls =>
      [_nameCtrl, _rifController, _contactCtrl, _phoneCtrl, _phone2Ctrl, _emailCtrl, _creditCtrl, _daysCtrl, _addressCtrl, _fiscalCtrl, _latCtrl, _lngCtrl];

  String _directSig() => jsonEncode([
        _contactCtrl.text.trim(), _phoneCtrl.text.trim(), _phone2Ctrl.text.trim(), _emailCtrl.text.trim(),
        _fiscalCtrl.text.trim(), _addressCtrl.text.trim(), _latCtrl.text.trim(), _lngCtrl.text.trim(), _zoneId, _photoUrl,
      ]);

  void _autoChanged() {
    if (_disposing || !mounted) return;
    _autoTimer?.cancel();
    _autoTimer = Timer(const Duration(milliseconds: 1400), _runAuto);
  }

  void _setAuto(String msg, {bool error = false}) {
    if (_disposing || !mounted) return;
    setState(() {
      _autoStatus = msg;
      _autoError = error;
    });
  }

  String _hhmm() {
    final n = DateTime.now();
    return '${n.hour.toString().padLeft(2, '0')}:${n.minute.toString().padLeft(2, '0')}';
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed || _disposing) return;
    if (_autoTimer?.isActive == true) {
      _autoTimer!.cancel();
      _runAuto();
    }
  }

  Future<void> _runAuto() async {
    if (_autoBusy) return;
    if (!_isEditing) return _saveDraft();
    final c = widget.client!;
    final sig = _directSig();
    if (sig == _lastAutoSig) return;
    final email = _emailCtrl.text.trim();
    final lat = ClientLocationFields.parseCoord(_latCtrl.text);
    final lng = ClientLocationFields.parseCoord(_lngCtrl.text);
    final deliv = _addressCtrl.text.trim();
    final phoneDigits = _phoneCtrl.text.replaceAll(RegExp(r'\D'), '');
    final problem = (email.isNotEmpty && !_emailRe.hasMatch(email))
        ? 'Revisa el correo'
        : ((lat == null) != (lng == null))
            ? 'Pon latitud y longitud juntas'
            : (deliv.isEmpty && (c.deliveryAddress ?? '').trim().isNotEmpty)
                ? 'La dirección de despacho no puede quedar vacía'
                : (phoneDigits.isNotEmpty && phoneDigits.length < 10 && _phoneCtrl.text.trim() != Client.displayPhone(c.phone))
                    ? 'Teléfono incompleto'
                    : null;
    final cur = _vals();
    final changed = [for (final k in cur.keys) if (cur[k] != _lastVals[k]) k];
    _chipVisible = changed.isEmpty;
    if (problem != null) {
      final bad = problem.contains('correo') ? ['email'] : problem.contains('latitud') ? ['lat', 'lng'] : problem.contains('despacho') ? ['address'] : ['phone'];
      _marks.set(bad, AutoState.error, message: problem);
      _chipVisible = false;
      return _setAuto('$problem: todavía no se guarda solo', error: true);
    }
    String? nz(String v) => v.trim().isEmpty ? null : v.trim();
    final fields = <String, dynamic>{
      'contact_name': nz(_contactCtrl.text),
      'phone': nz(_phoneCtrl.text),
      'phone2': nz(_phone2Ctrl.text),
      'email': nz(email),
      'address': nz(_fiscalCtrl.text),
      'delivery_address': nz(deliv),
      'lat': lat,
      'lng': lng,
      'zone_id': _zoneId,
      'photo_url': _photoUrl,
    };
    _autoBusy = true;
    _setAuto('Guardando…');
    _marks.set(changed, AutoState.saving);
    try {
      await SupabaseService.updateClientDirect(c.id!, fields);
      _lastAutoSig = sig;
      _lastVals = cur;
      _marks.set(changed, AutoState.saved);
      _setAuto('Guardado automáticamente ✓ ${_hhmm()}');
    } catch (e) {
      final msg = '$e'.replaceFirst(RegExp(r'^.*?message: '), '').replaceAll(RegExp(r', code:.*$'), '');
      _marks.set(changed, AutoState.error, message: msg);
      _setAuto('No se pudo guardar solo: $msg', error: true);
    } finally {
      _autoBusy = false;
    }
  }

  String get _draftKey => 'client_draft_admin_v1_${SupabaseService.currentUserId ?? ''}';

  Future<void> _saveDraft() async {
    final empty = _allCtrls.every((k) => k.text.trim().isEmpty) && _photoUrl == null && _zoneId == null;
    final data = jsonEncode({
      'name': _nameCtrl.text, 'rif': _rifController.text, 'contact': _contactCtrl.text, 'phone': _phoneCtrl.text, 'phone2': _phone2Ctrl.text,
      'email': _emailCtrl.text, 'credit': _creditCtrl.text, 'days': _daysCtrl.text, 'address': _addressCtrl.text, 'fiscal': _fiscalCtrl.text,
      'lat': _latCtrl.text, 'lng': _lngCtrl.text, 'zone': _zoneId, 'seller': _sellerId, 'photo': _photoUrl,
    });
    try {
      final sp = await SharedPreferences.getInstance();
      if (empty) {
        await sp.remove(_draftKey);
      } else {
        await sp.setString(_draftKey, data);
        _chipVisible = true;
        _setAuto('Borrador guardado en este equipo ✓ ${_hhmm()}');
      }
    } catch (_) {}
  }

  Future<void> _restoreDraft() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_draftKey);
      if (raw == null || !mounted || _isEditing) return;
      final m = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      setState(() {
        _nameCtrl.text = '${m['name'] ?? ''}';
        _rifController.text = '${m['rif'] ?? ''}';
        _contactCtrl.text = '${m['contact'] ?? ''}';
        _phoneCtrl.text = '${m['phone'] ?? ''}';
        _phone2Ctrl.text = '${m['phone2'] ?? ''}';
        _emailCtrl.text = '${m['email'] ?? ''}';
        _creditCtrl.text = '${m['credit'] ?? ''}';
        _daysCtrl.text = '${m['days'] ?? ''}';
        _addressCtrl.text = '${m['address'] ?? ''}';
        _fiscalCtrl.text = '${m['fiscal'] ?? ''}';
        _latCtrl.text = '${m['lat'] ?? ''}';
        _lngCtrl.text = '${m['lng'] ?? ''}';
        _zoneId = (m['zone'] as num?)?.toInt();
        _sellerId = (m['seller'] as num?)?.toInt();
        _photoUrl = m['photo'] as String?;
        _draftRestored = true;
      });
    } catch (_) {}
  }

  Future<void> _clearDraft() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.remove(_draftKey);
    } catch (_) {}
  }

  Future<void> _discardDraft() async {
    _autoTimer?.cancel();
    setState(() {
      for (final k in _allCtrls) {
        k.clear();
      }
      _zoneId = null;
      _sellerId = null;
      _photoUrl = null;
      _draftRestored = false;
      _autoStatus = '';
    });
    await _clearDraft();
  }

  Widget _autoChip() {
    final cs = Theme.of(context).colorScheme;
    final saving = _autoStatus.startsWith('Guardando');
    final draft = _autoStatus.startsWith('Borrador');
    final label = _autoError ? 'No guardado' : (saving ? 'Guardando…' : (draft ? 'Borrador ✓' : 'Guardado ✓'));
    final color = _autoError ? cs.error : cs.primary;
    return Padding(
      padding: const EdgeInsets.only(right: 12),
      child: Center(
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_autoStatus))),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(color: color.withAlpha(24), borderRadius: BorderRadius.circular(16), border: Border.all(color: color.withAlpha(90))),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              saving
                  ? SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2, color: color))
                  : Icon(_autoError ? Icons.error_outline_rounded : Icons.cloud_done_outlined, size: 14, color: color),
              const SizedBox(width: 5),
              Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: color)),
            ]),
          ),
        ),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _name = widget.client?.name ?? '';
    _contactName = widget.client?.contactName ?? '';
    _phone = Client.displayPhone(widget.client?.phone);
    _phone2 = (widget.client?.phone2 ?? '').trim(); // libre: se muestra tal cual se guardó
    _phoneCtrl = TextEditingController(text: _phone);
    _phone2Ctrl = TextEditingController(text: _phone2);
    _email = widget.client?.email ?? '';
    _emailCtrl = TextEditingController(text: _email);
    _contactCtrl = TextEditingController(text: _contactName);
    _rif = widget.client?.rif ?? '';
    _fiscalCtrl.text = widget.client?.address ?? '';
    _addressCtrl.text = widget.client?.deliveryAddress ?? widget.client?.address ?? '';
    _latCtrl.text = widget.client?.lat?.toStringAsFixed(6) ?? '';
    _lngCtrl.text = widget.client?.lng?.toStringAsFixed(6) ?? '';
    _sellerId = widget.client?.sellerId;
    _photoUrl = widget.client?.photoUrl;
    _active = widget.client?.active ?? true;
    _zoneId = widget.client?.zoneId;
    SupabaseService.getZones().then((l) {
      if (mounted) setState(() => _zones = l);
    });
    // cliente por aprobar: se propone el límite que pidió el vendedor (se puede aprobar o ajustar)
    final c0 = widget.client;
    final shownCredit = (c0 != null && c0.isPending && c0.creditLimit == null) ? c0.requestedCreditLimit : c0?.creditLimit;
    _creditCtrl.text = shownCredit?.toStringAsFixed(2) ?? '';
    _daysCtrl.text = widget.client?.creditDays?.toString() ?? '';
    SupabaseService.getSellers(onlyActive: true).then((l) {
      if (mounted) setState(() => _sellers = l);
    });
    _rifController.text = _rif;
    _nameCtrl.text = _name;
    _commercialUrl = widget.client?.commercialRef;
    _rifDocUrl = widget.client?.rifDocUrl;
    _lastAutoSig = _directSig();
    _lastVals = _vals();
    for (final k in _allCtrls) {
      k.addListener(_autoChanged);
    }
    WidgetsBinding.instance.addObserver(this);
    if (!_isEditing) _restoreDraft();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _disposing = true;
    _marks.dispose();
    // si quedaba un autoguardado por salir, se envía ya (los datos se leen aquí, antes de liberar los campos)
    if (_autoTimer?.isActive == true) {
      _autoTimer!.cancel();
      _runAuto();
    }
    _addressCtrl.dispose();
    _fiscalCtrl.dispose();
    _latCtrl.dispose();
    _lngCtrl.dispose();
    _creditCtrl.dispose();
    _daysCtrl.dispose();
    _rifController.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveForm({bool approve = false}) async {
    if (!_formKey.currentState!.validate()) {
      final err = scrollToFirstFormError(_formKey.currentContext);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se guardó: ${err ?? 'revisa los campos marcados en rojo'}')));
      return;
    }
    _formKey.currentState!.save();
    // los valores se toman directo de los campos (con onSaved solo, a veces se enviaba el valor anterior: ya pasó con los nombres de productos)
    _name = _nameCtrl.text.trim();
    _rif = _rifController.text.trim();
    _phone = _phoneCtrl.text.trim();
    _phone2 = _phone2Ctrl.text.trim();
    _email = _emailCtrl.text.trim();
    _contactName = _contactCtrl.text.trim();
    if (_isEditing) {
      SupabaseService.logClientError('cliente_guardar', 'admin id=${widget.client?.id} antes="${widget.client?.name}" campo="${_nameCtrl.text}" enviado="$_name"');
    }

    String? docUrl = _rifDocUrl;
    if (_rifFile != null) {
      docUrl = await SupabaseService.uploadRifDocument(_rifFile!.bytes, _rifFile!.ext);
      if (docUrl == null) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo subir el archivo del RIF. Intenta de nuevo.')));
        return;
      }
    }
    String? commercialUrl = _commercialUrl;
    if (_commercialFile != null) {
      commercialUrl = await SupabaseService.uploadRifDocument(_commercialFile!.bytes, _commercialFile!.ext, prefix: 'refcom');
      if (commercialUrl == null) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo subir la referencia comercial. Intenta de nuevo.')));
        return;
      }
    }

    final provider = Provider.of<InventoryProvider>(context, listen: false);

    // el nombre y el RIF deben cuadrar con los clientes que ya existen (evita guardar un cliente con el nombre de otro)
    final okToSave = await confirmClientDuplicates(context,
        selfId: widget.client?.id,
        name: _name,
        rif: _rif.isNotEmpty ? Client.formatRif(_rif) : null,
        existing: [for (final c in provider.clients) (id: c.id, name: c.name, rif: c.rif)]);
    if (!okToSave || !mounted) return;

    final newClient = Client(
      id: widget.client?.id,
      name: _name,
      contactName: _contactName,
      phone: _phone,
      phone2: _phone2,
      email: _email,
      rif: _rif.isNotEmpty ? Client.formatRif(_rif) : null,
      address: _fiscalCtrl.text.trim().isNotEmpty ? _fiscalCtrl.text.trim() : null,
      deliveryAddress: _addressCtrl.text.trim().isNotEmpty ? _addressCtrl.text.trim() : null,
      sellerId: _sellerId,
      photoUrl: _photoUrl,
      rifDocUrl: docUrl,
      commercialRef: commercialUrl,
      requestedCreditLimit: widget.client?.requestedCreditLimit,
      active: _active,
      zoneId: _zoneId,
      creditLimit: double.tryParse(_creditCtrl.text.trim().replaceAll(',', '.')),
      creditDays: int.tryParse(_daysCtrl.text.trim()),
      lat: ClientLocationFields.parseCoord(_latCtrl.text),
      lng: ClientLocationFields.parseCoord(_lngCtrl.text),
      status: approve ? 'aprobado' : (widget.client?.status ?? 'aprobado'),
    );

    if (!_isEditing) {
      await provider.addClient(newClient);
      await _clearDraft();
    } else {
      await provider.updateClient(newClient);
    }

    if (!mounted) return;
    _close();
  }

  Future<void> _resolveChanges(bool approve) async {
    setState(() => _resolving = true);
    try {
      await SupabaseService.resolveRoleClientChanges(widget.client!.id!, approve);
      if (!mounted) return;
      await Provider.of<InventoryProvider>(context, listen: false).loadProducts();
      if (!mounted) return;
      _close();
    } catch (e) {
      if (!mounted) return;
      setState(() => _resolving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  void _close() {
    if (widget.embedded) {
      widget.onClose?.call();
    } else {
      Navigator.of(context).pop();
    }
  }

  /// Campos en una misma línea solo si a cada uno le cabe su texto (ancho mínimo por campo); si no, de dos en dos, y apilados en pantallas angostas.
  Widget _line(List<Widget> fields, {List<int>? flex}) {
    const minW = 240.0, gap = 12.0;
    return LayoutBuilder(builder: (context, c) {
      final n = fields.length;
      Widget rowOf(List<int> idx) => Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var k = 0; k < idx.length; k++) ...[
                  if (k > 0) const SizedBox(width: gap),
                  Expanded(flex: flex != null && idx.length == n ? flex[idx[k]] : 1, child: fields[idx[k]]),
                ],
              ],
            ),
          );
      if (c.maxWidth >= n * minW + (n - 1) * gap) return rowOf([for (var i = 0; i < n; i++) i]);
      if (c.maxWidth >= 2 * minW + gap) {
        // de dos en dos (el último queda solo si sobra uno)
        return Column(children: [for (var i = 0; i < n; i += 2) rowOf([i, if (i + 1 < n) i + 1])]);
      }
      return Column(
        children: [
          for (final f in fields) Padding(padding: const EdgeInsets.only(bottom: 12), child: f),
        ],
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final upper = TextInputFormatter.withFunction(
        (oldValue, newValue) => newValue.copyWith(text: newValue.text.toUpperCase()));
    final pending = widget.client?.isPending == true;

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: !widget.embedded,
        leading: widget.embedded
            ? IconButton(icon: const Icon(Icons.arrow_back), tooltip: 'Volver a Clientes', onPressed: _close)
            : null,
        title: Text(_isEditing ? 'Editar Cliente' : 'Nuevo Cliente'),
        actions: [if (_autoStatus.isNotEmpty && _chipVisible) _autoChip()],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1240),
          child: Form(
            key: _formKey,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
              children: [
                if (_draftRestored)
                  Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
                    decoration: BoxDecoration(color: Theme.of(context).colorScheme.primaryContainer.withAlpha(110), borderRadius: BorderRadius.circular(12)),
                    child: Row(children: [
                      const Icon(Icons.restore_rounded, size: 18),
                      const SizedBox(width: 8),
                      const Expanded(child: Text('Recuperamos lo que estabas escribiendo.', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
                      TextButton(onPressed: _discardDraft, child: const Text('Empezar de cero')),
                    ]),
                  ),
                if (pending)
                  Container(
                    padding: const EdgeInsets.all(12),
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: Colors.amber.withAlpha(40),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.amber.shade700),
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.pending_actions_rounded, color: Color(0xFFB45309)),
                        SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Cliente creado por un vendedor: revisa y completa los datos. '
                            'Hasta que lo apruebes no se le pueden hacer pedidos ni ventas.',
                            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                  ),

                if (widget.client?.hasPendingChanges == true)
                  ClientChangesBanner(
                    changes: widget.client!.pendingChanges!,
                    current: {
                      'name': widget.client!.name,
                      'rif': widget.client!.rif,
                      'phone': widget.client!.phone,
                      'contact_name': widget.client!.contactName,
                    },
                    canResolve: true,
                    busy: _resolving,
                    onResolve: _resolveChanges,
                  ),
                RifScanCard(
                  docUrl: _rifDocUrl,
                  onFile: (f) => _rifFile = f,
                  onResult: (r) => setState(() {
                    if (r.rif.isNotEmpty) {
                      final f = Client.formatRif(r.rif);
                      _rifController.text = f;
                      _rif = f;
                      _rifPrefixError = null;
                    }
                    if (r.name.isNotEmpty) _nameCtrl.text = r.name.toUpperCase();
                    if (r.address.isNotEmpty) _fiscalCtrl.text = r.address.toUpperCase();
                  }),
                ),
                _buildSectionHeader(context, 'Información', Icons.person_outline_rounded),
                const SizedBox(height: 10),
                _line([
                  TextFormField(
                    controller: _nameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Razón Social',
                      prefixIcon: Icon(Icons.badge_outlined),
                    ),
                    textInputAction: TextInputAction.next,
                    textCapitalization: TextCapitalization.characters,
                    inputFormatters: [upper],
                    validator: (value) =>
                        (value == null || value.isEmpty) ? 'Ingrese la razón social' : null,
                    onSaved: (value) => _name = value!,
                  ),
                  Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  TextFormField(
                    controller: _rifController,
                    decoration: InputDecoration(
                      labelText: 'RIF *',
                      prefixIcon: const Icon(Icons.fingerprint_rounded),
                      hintText: 'ej. J-12345678-0',
                      errorText: _rifPrefixError,
                      suffixIcon: _rifController.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear_rounded, size: 18),
                              onPressed: () {
                                _rifController.clear();
                                setState(() {
                                  _rif = '';
                                  _rifPrefixError = null;
                                });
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
                        final formatted = Client.formatRif(text);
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
                    validator: Client.validateRif,
                    onSaved: (value) => _rif = value?.trim() ?? '',
                  ),
                  RifDupNotice(controller: _rifController, excludeId: widget.client?.id),
                  ]),
                  TextFormField(
                    controller: _creditCtrl,
                    decoration: InputDecoration(
                      helperText: widget.client?.requestedCreditLimit != null ? 'El vendedor solicitó \$${widget.client!.requestedCreditLimit!.toStringAsFixed(2)}. Puedes aprobarlo o ajustarlo.' : null,
                      helperMaxLines: 2,
                      labelText: 'Límite de crédito',
                      prefixIcon: Icon(Icons.credit_score_outlined),
                      prefixText: '\$ ',
                    ),
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  ),
                  TextFormField(
                    controller: _daysCtrl,
                    decoration: InputDecoration(
                      labelText: 'Días de crédito',
                      prefixIcon: const Icon(Icons.schedule_rounded),
                      hintText: '30',
                      suffixIcon: DaysArrows(controller: _daysCtrl, max: 365),
                      suffixIconConstraints: DaysArrows.constraints,
                    ),
                    keyboardType: TextInputType.number,
                  ),
                ], flex: [3, 2, 2, 2]),

                const SizedBox(height: 6),
                _buildSectionHeader(context, 'Contacto', Icons.contact_phone_outlined),
                const SizedBox(height: 10),
                _line([
                  TextFormField(
                    controller: _contactCtrl,
                    decoration: _marks.decorate('contact', const InputDecoration(
                      labelText: 'Persona de Contacto',
                      prefixIcon: Icon(Icons.person_outline_rounded),
                      hintText: 'Opcional',
                    )),
                    textInputAction: TextInputAction.next,
                    textCapitalization: TextCapitalization.characters,
                    inputFormatters: [upper],
                    onSaved: (value) => _contactName = value ?? '',
                  ),
                  TextFormField(
                    controller: _phoneCtrl,
                    decoration: _marks.decorate('phone', InputDecoration(
                      labelText: 'Teléfono',
                      prefixIcon: const Icon(Icons.phone_outlined),
                      hintText: '(0414)-6593211',
                      suffixIcon: PhonePasteButton(controller: _phoneCtrl),
                    )),
                    keyboardType: TextInputType.phone,
                    textInputAction: TextInputAction.next,
                    autovalidateMode: AutovalidateMode.onUserInteraction,
                    inputFormatters: [
                      TextInputFormatter.withFunction((oldValue, newValue) {
                        final formatted = Client.formatPhone(newValue.text);
                        return TextEditingValue(
                          text: formatted,
                          selection: TextSelection.collapsed(offset: formatted.length),
                        );
                      }),
                    ],
                    validator: (value) {
                      if (value == null || value.trim().isEmpty) return null;
                      final valid = RegExp(r'^\(0[24]\d{2}\)-\d{7}$').hasMatch(value.trim());
                      return valid ? null : 'Formato inválido. Ej: (0414)-6593211';
                    },
                    onSaved: (value) => _phone = value?.trim() ?? '',
                  ),
                  TextFormField(
                    controller: _phone2Ctrl,
                    decoration: _marks.decorate('phone2', InputDecoration(
                      labelText: 'Segundo teléfono',
                      prefixIcon: const Icon(Icons.phone_forwarded_outlined),
                      hintText: 'Cualquier formato (ej. +57 300 1234567)',
                      suffixIcon: PasteFieldButton(controller: _phone2Ctrl),
                    )),
                    keyboardType: TextInputType.phone,
                    textInputAction: TextInputAction.next,
                    // el segundo teléfono es libre: puede ser venezolano, colombiano o de otro país, sin validar ni cambiar el formato
                    onSaved: (value) => _phone2 = value?.trim() ?? '',
                  ),
                  TextFormField(
                    controller: _emailCtrl,
                    decoration: _marks.decorate('email', InputDecoration(
                      labelText: 'Email',
                      prefixIcon: const Icon(Icons.email_outlined),
                      hintText: 'Opcional',
                      suffixIcon: PasteFieldButton(controller: _emailCtrl, transform: PasteFieldButton.email),
                    )),
                    keyboardType: TextInputType.emailAddress,
                    textInputAction: TextInputAction.done,
                    validator: (value) {
                      if (value == null || value.trim().isEmpty) return null;
                      final valid = RegExp(r'^[a-zA-Z0-9._%+\-]+@[a-zA-Z0-9.\-]+\.[a-zA-Z]{2,}$')
                          .hasMatch(value.trim());
                      return valid ? null : 'Ingrese un email válido';
                    },
                    onSaved: (value) => _email = value?.trim() ?? '',
                  ),
                ]),

                const SizedBox(height: 6),
                _buildSectionHeader(context, 'Referencia comercial (opcional)', Icons.handshake_outlined),
                const SizedBox(height: 10),
                ClientDocField(url: _commercialUrl, onFile: (f) => _commercialFile = f),
                const SizedBox(height: 12),
                _buildSectionHeader(context, 'Vendedor, dirección y coordenadas', Icons.location_on_outlined),
                const SizedBox(height: 10),
                ClientLocationFields(
                  decorate: _marks.decorate,
                  requireDelivery: true,
                  fiscal: _fiscalCtrl,
                  address: _addressCtrl,
                  lat: _latCtrl,
                  lng: _lngCtrl,
                  leading: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      DropdownButtonFormField<int?>(
                    value: _sellers.any((x) => x.id == _sellerId) ? _sellerId : null,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Vendedor asignado',
                      prefixIcon: Icon(Icons.badge_outlined),
                    ),
                    items: [
                      const DropdownMenuItem<int?>(value: null, child: Text('— Sin vendedor —')),
                      ..._sellers.map((x) => DropdownMenuItem<int?>(value: x.id, child: Text(x.name))),
                    ],
                    onChanged: (v) {
                      setState(() => _sellerId = v);
                      _autoChanged();
                    },
                  ),
                      const SizedBox(height: 12),
                      ZoneField(
                        zones: _zones,
                        value: _zoneId,
                        onChanged: (v) {
                          setState(() => _zoneId = v);
                          _autoChanged();
                        },
                        onCreate: (n) async {
                          final z = await SupabaseService.createZone(n);
                          if (z != null) {
                            final l = await SupabaseService.getZones();
                            if (mounted) setState(() => _zones = l);
                          }
                          return z;
                        },
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 6),
                _buildSectionHeader(context, 'Foto del local', Icons.storefront_outlined),
                const SizedBox(height: 10),
                ClientPhotoField(
                    url: _photoUrl,
                    onChanged: (u) {
                      setState(() => _photoUrl = u);
                      _autoChanged();
                    }),
                if (_isEditing)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _active,
                    onChanged: (v) => setState(() => _active = v),
                    title: const Text('Cliente activo'),
                    subtitle: const Text('Si lo desactivas deja de aparecer al vender o hacer pedidos; su historial se conserva.'),
                  ),
                const SizedBox(height: 20),
                Align(
                  alignment: Alignment.centerRight,
                  child: SizedBox(
                    height: 48,
                    width: 320,
                    child: ElevatedButton.icon(
                      onPressed: () => _saveForm(approve: pending),
                      icon: Icon(_isEditing ? Icons.check_rounded : Icons.add_rounded),
                      label: Text(pending
                          ? 'Guardar y aprobar cliente'
                          : (_isEditing ? 'Actualizar Cliente' : 'Guardar Cliente')),
                    ),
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
        Icon(icon,
            size: 20, color: Theme.of(context).colorScheme.primary),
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
