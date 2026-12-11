import '../utils/rif_search.dart';
import '../widgets/rif_dup_notice.dart';
import '../widgets/autosave_marks.dart';
import '../widgets/days_arrows.dart';
import '../utils/form_errors.dart';
import '../widgets/paste_field_button.dart';
import '../widgets/phone_paste_button.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/material.dart';
import '../utils/client_check.dart';
import 'package:flutter/services.dart';
import '../models/client.dart';
import '../models/zone.dart';
import '../widgets/client_filters.dart';
import '../widgets/zone_field.dart';
import '../models/role_product.dart';
import '../services/role_session.dart';
import '../services/supabase_service.dart';
import '../widgets/client_changes_banner.dart';
import '../widgets/client_location_fields.dart';
import '../widgets/client_photo_field.dart';
import '../widgets/pager_bar.dart';
import '../widgets/rif_scan_card.dart';
import '../widgets/client_doc_field.dart';
import '../widgets/role_sidebar_shell.dart';

bool get _isVendor => RoleSession.role == 'vendedor';

/// Clientes para las cuentas de rol. El vendedor ve y pre-crea SOLO los suyos
/// (quedan "por aprobar"); Oficina ve todos, con los pendientes primero, y los
/// revisa/completa/aprueba.
class RoleClientsScreen extends StatefulWidget {
  const RoleClientsScreen({super.key});

  @override
  State<RoleClientsScreen> createState() => _RoleClientsScreenState();
}

class _RoleClientsScreenState extends State<RoleClientsScreen> {
  List<RoleClient> _clients = [];
  bool _loading = true;
  String? _error;
  final _search = TextEditingController();
  ClientFilters _filters = const ClientFilters();
  int _pageSize = PagerBar.initialSize(10); // en celular abre en 5
  int _page = 0;
  List<Zone> _zones = [];
  List<({int id, String name})> _sellersList = [];
  // La ficha se muestra en esta misma pantalla, sin tapar la barra lateral.
  bool _formOpen = false;
  RoleClient? _formClient;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      List<Zone> zones = [];
      List<({int id, String name})> sellers = [];
      Future<void> loadZones() async {
        try {
          zones = await SupabaseService.getRoleZones();
        } catch (_) {}
      }

      Future<void> loadSellers() async {
        if (_isVendor) return;
        try {
          sellers = await SupabaseService.getRoleSellers();
        } catch (_) {}
      }

      // Clientes, zonas y vendedores salen a la vez.
      final results = await Future.wait<Object?>([SupabaseService.getRoleClients(), loadZones(), loadSellers()]);
      final data = results[0] as List<RoleClient>;
      if (!mounted) return;
      setState(() {
        _zones = zones;
        _sellersList = sellers;
        _clients = data;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  /// Solo los clientes de la página actual (se dibujan pocos a la vez).
  List<RoleClient> get _paged {
    final all = _filtered;
    final p = PagerBar.clampPage(_page, all.length, _pageSize);
    return all.skip(p * _pageSize).take(_pageSize).toList();
  }

  List<RoleClient> get _filtered {
    final q = _search.text.trim().toLowerCase();
    final base = q.isEmpty
        ? _clients
        : _clients.where((c) => textMatches(c.name, q) || rifMatches(c.rif, q)).toList();
    return _filters.apply<RoleClient>(
      base,
      zone: (c) => c.zoneId,
      seller: (c) => c.sellerId,
      created: (c) => c.createdAt,
      name: (c) => c.name,
      rank: (c) => c.isPending ? 0 : (c.hasPendingChanges ? 1 : 2), // por aprobar primero
      isActive: (c) => c.active,
    );
  }

  // ---- Escritorio: una fila por cliente, a lo ancho
  static const _flex = [6, 2, 2, 2, 6];

  Widget _wideHeader(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final style = TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: cs.onSurfaceVariant);
    Widget h(int i, String t) => Expanded(flex: _flex[i], child: Text(t, style: style));
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
      child: Row(children: [
        h(0, 'CLIENTE'),
        h(1, 'ZONA'),
        if (!_isVendor) h(2, 'VENDEDOR') else const Spacer(flex: 2),
        h(3, 'TELÉFONO'),
        h(4, 'DIRECCIÓN'),
        const SizedBox(width: 76),
      ]),
    );
  }

  Widget _wideRow(BuildContext context, RoleClient c) {
    final cs = Theme.of(context).colorScheme;
    final muted = TextStyle(fontSize: 13, color: cs.onSurfaceVariant);
    Widget cell(int i, String? t) => Expanded(
          flex: _flex[i],
          child: Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Text((t == null || t.isEmpty) ? '—' : t, style: muted, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        );
    Widget badge(String text, Color bg, Color fg) => Container(
          margin: const EdgeInsets.only(bottom: 2),
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
          decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(6)),
          child: Text(text, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: fg)),
        );
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 3),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.isPending ? Colors.amber.shade700 : cs.outlineVariant.withAlpha(100)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _open(c),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          child: Row(
            children: [
              Expanded(
                flex: _flex[0],
                child: Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (!c.active) badge('INACTIVO', Colors.grey.withAlpha(70), const Color(0xFF444444)),
                      if (c.isPending)
                        badge(_isVendor ? 'POR APROBAR' : 'POR APROBAR · ${c.sellerName ?? 'vendedor'}', Colors.amber.withAlpha(60), const Color(0xFF92400E)),
                      if (c.hasPendingChanges)
                        badge(_isVendor ? 'CAMBIOS EN ESPERA' : 'CAMPOS POR APROBAR', Colors.orange.withAlpha(50), const Color(0xFF9A3412)),
                      Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                      if ((c.rif ?? '').isNotEmpty) Text('RIF: ${c.rif}', style: TextStyle(fontSize: 12, color: cs.primary.withAlpha(190))),
                    ],
                  ),
                ),
              ),
              cell(1, c.zoneName),
              if (!_isVendor) cell(2, c.sellerName) else const Spacer(flex: 2),
              cell(3, c.phone),
              cell(4, c.address),
              SizedBox(
                width: 76,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (!_isVendor)
                      IconButton(
                        tooltip: c.active ? 'Desactivar cliente' : 'Activar cliente',
                        visualDensity: VisualDensity.compact,
                        icon: Icon(c.active ? Icons.block_rounded : Icons.check_circle_outline_rounded,
                            size: 20, color: c.active ? cs.error : const Color(0xFF10B981)),
                        onPressed: () => _toggleActive(c),
                      ),
                    Icon(Icons.chevron_right_rounded, color: cs.outlineVariant),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Activar / desactivar (Oficina). Desactivado: no aparece al vender ni al
  /// hacer pedidos, pero su historial se conserva.
  Future<void> _toggleActive(RoleClient c) async {
    final deactivate = c.active;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(deactivate ? 'Desactivar cliente' : 'Activar cliente'),
        content: Text(deactivate
            ? '${c.name} dejará de aparecer al vender y al hacer pedidos. Su historial se conserva y se puede volver a activar.'
            : '${c.name} volverá a aparecer al vender y al hacer pedidos.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(deactivate ? 'Desactivar' : 'Activar')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await SupabaseService.setRoleClientActive(c.id, !c.active);
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo actualizar el cliente: $e')));
    }
  }

  Future<void> _open([RoleClient? c]) async {
    setState(() {
      _formClient = c;
      _formOpen = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_formOpen) {
      return RoleClientFormScreen(
        key: ValueKey(_formClient?.id ?? 'nuevo'),
        client: _formClient,
        onClose: (saved) {
          setState(() => _formOpen = false);
          if (saved) _load();
        },
      );
    }
    final pendingCount = _clients.where((c) => c.isPending).length;
    return Scaffold(
      appBar: AppBar(title: Text(_isVendor ? 'Mis clientes' : 'Clientes')),
      // botón compacto: el grande se montaba sobre la paginación
      floatingActionButton: Theme(
        data: Theme.of(context).copyWith(
          // se conservan los colores del tema (naranja con letra blanca) y solo se reduce el tamaño
          floatingActionButtonTheme: Theme.of(context).floatingActionButtonTheme.copyWith(
                extendedSizeConstraints: const BoxConstraints.tightFor(height: 36),
                extendedPadding: const EdgeInsetsDirectional.only(start: 12, end: 14),
                extendedIconLabelSpacing: 6,
              ),
        ),
        child: FloatingActionButton.extended(
          onPressed: () => _open(),
          icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
          label: const Text('Nuevo cliente', style: TextStyle(fontSize: 13)),
        ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width >= 1000 ? 2000 : 800),
          child: Column(
            children: [
              ClientFilterBar(
                search: TextField(
                  controller: _search,
                  onChanged: (_) => setState(() => _page = 0),
                  decoration: InputDecoration(
                    labelText: 'Buscar',
                    hintText: 'Nombre o RIF',
                    prefixIcon: const Icon(Icons.search_rounded),
                    isDense: true,
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(icon: const Icon(Icons.close_rounded, size: 18), onPressed: () => setState(() => _search.clear())),
                  ),
                ),
                showStatus: !_isVendor,
                hideDatesOnMobile: true,
                zones: _zones,
                sellers: _isVendor ? null : _sellersList,
                filters: _filters,
                onChanged: (f) => setState(() {
                  _filters = f;
                  _page = 0;
                }),
                shown: _filtered.length,
                total: _clients.length,
              ),
              if (pendingCount > 0 && !_isVendor)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.amber.withAlpha(40),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text('$pendingCount cliente${pendingCount == 1 ? '' : 's'} por aprobar: revisa y completa sus datos.',
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                ),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                        ? Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text('No se pudieron cargar los clientes.\n$_error', textAlign: TextAlign.center),
                                const SizedBox(height: 8),
                                OutlinedButton(onPressed: _load, child: const Text('Reintentar')),
                              ],
                            ),
                          )
                        : Column(children: [
                            Expanded(child: RefreshIndicator(
                            onRefresh: _load,
                            child: ListView.builder(
                              padding: const EdgeInsets.fromLTRB(16, 4, 16, 90),
                              itemCount: _paged.length + (MediaQuery.of(context).size.width >= 1000 ? 1 : 0),
                              itemBuilder: (context, i) {
                                final wide = MediaQuery.of(context).size.width >= 1000;
                                if (wide && i == 0) return _wideHeader(context);
                                final c = _paged[wide ? i - 1 : i];
                                if (wide) return _wideRow(context, c);
                                return Container(
                                  margin: const EdgeInsets.only(bottom: 8),
                                  decoration: BoxDecoration(
                                    color: cs.surface,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                        color: c.isPending ? Colors.amber.shade700 : cs.outlineVariant.withAlpha(100)),
                                  ),
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(12),
                                    onTap: () => _open(c),
                                    child: Padding(
                                      padding: const EdgeInsets.all(12),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                if (c.isPending)
                                                  Container(
                                                    margin: const EdgeInsets.only(bottom: 4),
                                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                                    decoration: BoxDecoration(
                                                        color: Colors.amber.withAlpha(60),
                                                        borderRadius: BorderRadius.circular(6)),
                                                    child: Text(
                                                        _isVendor
                                                            ? 'POR APROBAR · Oficina lo está revisando'
                                                            : 'POR APROBAR · creado por ${c.sellerName ?? 'un vendedor'}',
                                                        style: const TextStyle(
                                                            fontSize: 10.5,
                                                            fontWeight: FontWeight.w800,
                                                            color: Color(0xFF92400E))),
                                                  ),
                                                if (!c.active)
                                                  Container(
                                                    margin: const EdgeInsets.only(bottom: 4),
                                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                                    decoration: BoxDecoration(
                                                        color: Colors.grey.withAlpha(70), borderRadius: BorderRadius.circular(6)),
                                                    child: const Text('INACTIVO',
                                                        style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: Color(0xFF444444))),
                                                  ),
                                                if (c.hasPendingChanges)
                                                  Container(
                                                    margin: const EdgeInsets.only(bottom: 4),
                                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                                    decoration: BoxDecoration(
                                                        color: Colors.orange.withAlpha(50),
                                                        borderRadius: BorderRadius.circular(6)),
                                                    child: Text(
                                                        _isVendor
                                                            ? 'CAMBIOS EN ESPERA DE APROBACIÓN'
                                                            : 'TIENE CAMPOS POR APROBAR',
                                                        style: const TextStyle(
                                                            fontSize: 10.5,
                                                            fontWeight: FontWeight.w800,
                                                            color: Color(0xFF9A3412))),
                                                  ),
                                                Text(c.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                                                const SizedBox(height: 2),
                                                Text(
                                                  [
                                                    if ((c.rif ?? '').isNotEmpty) 'RIF ${c.rif}',
                                                    if ((c.phone ?? '').isNotEmpty) c.phone!,
                                                    if ((c.phone2 ?? '').isNotEmpty) c.phone2!,
                                                    if ((c.zoneName ?? '').isNotEmpty) 'Zona: ${c.zoneName}',
                                                    if (!_isVendor && c.sellerName != null) 'Vendedor: ${c.sellerName}',
                                                  ].join(' · '),
                                                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                                                ),
                                                if ((c.address ?? '').isNotEmpty || c.lat != null)
                                                  Padding(
                                                    padding: const EdgeInsets.only(top: 2),
                                                    child: Row(
                                                      children: [
                                                        Icon(c.lat != null ? Icons.location_on : Icons.location_off_outlined,
                                                            size: 13,
                                                            color: c.lat != null ? cs.primary : cs.onSurfaceVariant),
                                                        const SizedBox(width: 4),
                                                        Expanded(
                                                          child: Text(
                                                            c.deliveryAddress ?? c.address ?? 'Con coordenadas',
                                                            maxLines: 1,
                                                            overflow: TextOverflow.ellipsis,
                                                            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                              ],
                                            ),
                                          ),
                                          if (!_isVendor)
                                            IconButton(
                                              tooltip: c.active ? 'Desactivar cliente' : 'Activar cliente',
                                              visualDensity: VisualDensity.compact,
                                              icon: Icon(c.active ? Icons.block_rounded : Icons.check_circle_outline_rounded,
                                                  size: 20, color: c.active ? cs.error : const Color(0xFF10B981)),
                                              onPressed: () => _toggleActive(c),
                                            ),
                                          Icon(Icons.chevron_right_rounded, color: cs.outlineVariant),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          )),
                            PagerBar(
                              total: _filtered.length,
                              pageSize: _pageSize,
                              page: PagerBar.clampPage(_page, _filtered.length, _pageSize),
                              itemsLabel: 'Clientes',
                              endInset: MediaQuery.of(context).size.width < 700 ? 150 : 0,
                              onPageSizeChanged: (v) => setState(() {
                                _pageSize = v;
                                _page = 0;
                              }),
                              onPageChanged: (p) => setState(() => _page = p),
                            ),
                          ]),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Ficha del cliente para cuentas de rol. Vendedor: pre-crea / corrige sus
/// pendientes. Oficina/Admin: completa todos los datos y aprueba.
class RoleClientFormScreen extends StatefulWidget {
  final RoleClient? client;

  /// Si se da, la ficha va embebida en otra pantalla y avisa con esto en vez
  /// de cerrar una ruta.
  final void Function(bool saved)? onClose;
  const RoleClientFormScreen({super.key, this.client, this.onClose});

  @override
  State<RoleClientFormScreen> createState() => _RoleClientFormScreenState();
}

class _RoleClientFormScreenState extends State<RoleClientFormScreen> with WidgetsBindingObserver {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _rif = TextEditingController();
  final _contact = TextEditingController();
  final _phone = TextEditingController();
  final _phone2 = TextEditingController();
  final _email = TextEditingController();
  final _credit = TextEditingController();
  final _creditDays = TextEditingController();
  final _address = TextEditingController();
  final _fiscal = TextEditingController();
  final _lat = TextEditingController();
  final _lng = TextEditingController();
  String? _photoUrl;
  String? _rifDocUrl;
  ({Uint8List bytes, String ext})? _rifFile;
  String? _commercialUrl;
  ({Uint8List bytes, String ext})? _commercialFile;
  bool _resolving = false;
  List<Zone> _zones = [];
  int? _zoneId;
  List<({int id, String name})> _sellers = [];
  int? _sellerId;
  bool _saving = false;

  bool get _editing => widget.client != null;
  bool get _pending => widget.client?.isPending == true;

  // ── Autoguardado ──
  // Cliente existente: los campos que se actualizan de inmediato (correo, segundo teléfono, direcciones, coordenadas, zona y foto) se guardan solos
  // poco después de dejar de escribir. Nombre, RIF, teléfono y contacto siguen con el botón (pasan por aprobación) y el autoguardado NO los toca.
  // Cliente nuevo: se guarda un borrador en este teléfono (por si se recarga la página o se sale de la app) y se recupera al volver.
  late final AutoMarks _marks = AutoMarks(() {
    if (mounted && !_disposing) setState(() {});
  });
  Map<String, String> _lastVals = {};
  Map<String, String> _vals() => {
        'contact': _contact.text.trim(), 'phone': _phone.text.trim(), 'phone2': _phone2.text.trim(), 'email': _email.text.trim(),
        'fiscal': _fiscal.text.trim(), 'address': _address.text.trim(), 'lat': _lat.text.trim(), 'lng': _lng.text.trim(),
      };
  Timer? _autoTimer;
  bool _chipVisible = false; // el indicador de la barra solo se usa para lo que no es un campo de texto (zona, foto) y para el borrador
  String _autoStatus = '';
  bool _autoError = false;
  bool _autoBusy = false;
  bool _disposing = false;
  bool _draftRestored = false;
  String _lastAutoSig = '';
  String _initPhone = '', _initContact = '';
  bool get _phoneTouched => _phone.text.trim() != _initPhone;
  bool get _contactTouched => _contact.text.trim() != _initContact;
  static final _emailRe = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]{2,}$');

  List<TextEditingController> get _allCtrls => [_name, _rif, _contact, _phone, _phone2, _email, _credit, _creditDays, _address, _fiscal, _lat, _lng];

  String _directSig() => jsonEncode([
        _email.text.trim(), _phone2.text.trim(), _fiscal.text.trim(), _address.text.trim(), _lat.text.trim(), _lng.text.trim(), _zoneId, _photoUrl,
        _phone.text.trim(), _contact.text.trim(), (_pending && _isVendor) ? _rif.text.trim() : '', (_pending && _isVendor) ? _credit.text.trim() : '',
      ]);

  /// Al salir de la app o de la pestaña (por ejemplo, ir a WhatsApp a copiar un dato) se guarda YA lo que estaba por guardarse:
  /// el teléfono puede suspender la página y el temporizador nunca llegaría a dispararse.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed || _disposing) return;
    if (_autoTimer?.isActive == true) {
      _autoTimer!.cancel();
      _runAuto();
    }
  }

  void _autoChanged() {
    if (_disposing || !mounted || _saving) return;
    _autoTimer?.cancel();
    _autoTimer = Timer(const Duration(milliseconds: 1400), _runAuto);
  }

  /// Indicador del autoguardado en la barra de arriba (siempre a la vista, aunque se esté escribiendo abajo en el formulario).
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

  Future<void> _runAuto() async {
    if (_saving || _autoBusy) return;
    if (!_editing) return _saveDraft();
    final c = widget.client!;
    final sig = _directSig();
    if (sig == _lastAutoSig) return;
    final email = _nn(_email);
    final lat = ClientLocationFields.parseCoord(_lat.text);
    final lng = ClientLocationFields.parseCoord(_lng.text);
    final deliv = _nn(_address) ?? '';
    final rifText = _rif.text.trim();
    final pendingByVendor = _pending && _isVendor; // cliente por aprobar: el vendedor lo edita directo (RIF y crédito solicitado incluidos)
    final phoneDigits = _phone.text.replaceAll(RegExp(r'\D'), '');
    final problem = (email != null && !_emailRe.hasMatch(email))
        ? 'Revisa el correo'
        : ((lat == null) != (lng == null))
            ? 'Pon latitud y longitud juntas'
            : (deliv.isEmpty && (c.deliveryAddress ?? '').trim().isNotEmpty)
                ? 'La dirección de despacho no puede quedar vacía'
                : (_phoneTouched && phoneDigits.isNotEmpty && phoneDigits.length < 10)
                    ? 'Teléfono incompleto'
                    : (pendingByVendor && rifText.isNotEmpty && Client.validateRif(rifText) != null)
                        ? 'RIF incompleto o inválido'
                        : null;
    final cur = _vals();
    final changed = [for (final k in cur.keys) if (cur[k] != _lastVals[k]) k];
    _chipVisible = changed.isEmpty;
    if (problem != null) {
      final bad = problem.contains('correo') ? ['email'] : problem.contains('latitud') ? ['lat', 'lng'] : problem.contains('despacho') ? ['address'] : problem.contains('Teléfono') ? ['phone'] : <String>[];
      _marks.set(bad, AutoState.error, message: problem);
      _chipVisible = bad.isEmpty;
      return _setAuto('$problem: todavía no se guarda solo', error: true);
    }
    final fiscal = _nn(_fiscal), phone2 = _phone2.text.trim(), zone = _zoneId, photo = _photoUrl;
    // lo que el vendedor ya pidió y espera aprobación se conserva si no lo vuelve a tocar; el nombre nunca se autoguarda (pide revisar duplicados)
    final pc = _isVendor ? (c.pendingChanges ?? const <String, dynamic>{}) : const <String, dynamic>{};
    final phoneVal = _phoneTouched ? _nn(_phone) : (pc.containsKey('phone') ? pc['phone'] as String? : c.phone);
    final contactVal = _contactTouched ? _nn(_contact) : (pc.containsKey('contact_name') ? pc['contact_name'] as String? : c.contactName);
    final rifVal = pendingByVendor ? (rifText.isEmpty ? null : Client.formatRif(rifText)) : (pc.containsKey('rif') ? pc['rif'] as String? : c.rif);
    final creditVal = pendingByVendor ? double.tryParse(_credit.text.trim().replaceAll(',', '.')) : (c.creditLimit ?? c.requestedCreditLimit);
    _autoBusy = true;
    _setAuto('Guardando…');
    _marks.set(changed, AutoState.saving);
    try {
      await SupabaseService.updateRoleClient(
        id: c.id,
        name: (pc['name'] as String?) ?? c.name,
        rif: rifVal,
        phone: phoneVal,
        contact: contactVal,
        email: email,
        phone2: phone2,
        address: fiscal,
        deliveryAddress: deliv,
        lat: lat,
        lng: lng,
        creditLimit: creditVal,
        creditDays: c.creditDays,
        sellerId: c.sellerId,
        approve: false,
        photoUrl: photo,
        zoneId: zone,
      );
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

  String get _draftKey => 'client_draft_v1_${SupabaseService.currentUserId ?? ''}';

  Future<void> _saveDraft() async {
    final empty = _allCtrls.every((k) => k.text.trim().isEmpty) && _photoUrl == null && _zoneId == null;
    final data = jsonEncode({
      'name': _name.text, 'rif': _rif.text, 'contact': _contact.text, 'phone': _phone.text, 'phone2': _phone2.text, 'email': _email.text,
      'credit': _credit.text, 'creditDays': _creditDays.text, 'address': _address.text, 'fiscal': _fiscal.text, 'lat': _lat.text, 'lng': _lng.text,
      'zone': _zoneId, 'seller': _sellerId, 'photo': _photoUrl,
    });
    try {
      final sp = await SharedPreferences.getInstance();
      if (empty) {
        await sp.remove(_draftKey);
      } else {
        await sp.setString(_draftKey, data);
        _chipVisible = true;
        _setAuto('Borrador guardado en este teléfono ✓ ${_hhmm()}');
      }
    } catch (_) {}
  }

  Future<void> _restoreDraft() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_draftKey);
      if (raw == null || !mounted || _editing) return;
      final m = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      setState(() {
        _name.text = '${m['name'] ?? ''}';
        _rif.text = '${m['rif'] ?? ''}';
        _contact.text = '${m['contact'] ?? ''}';
        _phone.text = '${m['phone'] ?? ''}';
        _phone2.text = '${m['phone2'] ?? ''}';
        _email.text = '${m['email'] ?? ''}';
        _credit.text = '${m['credit'] ?? ''}';
        _creditDays.text = '${m['creditDays'] ?? ''}';
        _address.text = '${m['address'] ?? ''}';
        _fiscal.text = '${m['fiscal'] ?? ''}';
        _lat.text = '${m['lat'] ?? ''}';
        _lng.text = '${m['lng'] ?? ''}';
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
      _sellerId = _isVendor ? _sellerId : null;
      _photoUrl = null;
      _draftRestored = false;
      _autoStatus = '';
    });
    await _clearDraft();
  }

  /// Con el cliente ya aprobado, nombre y RIF quedan de solo lectura. Oficina o el administrador pueden desbloquearlos con el candado
  /// (por si hay que corregir un error); el vendedor no.
  bool _unlocked = false;
  bool get _idLocked => _editing && widget.client!.status == 'aprobado' && !_unlocked;
  Widget? _lockIcon() => !_idLocked
      ? null
      : (_isVendor
          ? const Icon(Icons.lock_outline_rounded, size: 18)
          : IconButton(
              tooltip: 'Desbloquear para corregir',
              icon: const Icon(Icons.lock_open_rounded, size: 18),
              onPressed: () => setState(() => _unlocked = true),
            ));

  /// Solo Atilio (vendedor con permiso especial): fija el límite de crédito directamente, sin pedírselo a Oficina.
  bool _canSetCredit = false;

  @override
  void initState() {
    super.initState();
    if (_isVendor) {
      SupabaseService.canEditClientCredit().then((v) {
        if (mounted && v) setState(() => _canSetCredit = true);
      });
    }
    final c = widget.client;
    if (c != null) {
      _name.text = c.name;
      _rif.text = c.rif ?? '';
      // el vendedor ve lo que ya pidió y espera aprobación (si no, el formulario lo mostraría vacío y el siguiente guardado lo borraría)
      final pend = (_isVendor ? c.pendingChanges : null) ?? const <String, dynamic>{};
      _contact.text = (pend.containsKey('contact_name') ? pend['contact_name'] as String? : c.contactName) ?? '';
      _phone.text = Client.displayPhone(pend.containsKey('phone') ? pend['phone'] as String? : c.phone);
      _phone2.text = (c.phone2 ?? '').trim(); // libre: se muestra tal cual se guardó
      _email.text = c.email ?? '';
      // pendiente: se muestra lo que pidió el vendedor (Oficina lo aprueba o lo ajusta); aprobado: el límite aprobado
      final shownCredit = (c.isPending && c.creditLimit == null) ? c.requestedCreditLimit : c.creditLimit;
      _credit.text = shownCredit?.toStringAsFixed(2) ?? '';
      _creditDays.text = c.creditDays?.toString() ?? '';
      _fiscal.text = c.address ?? '';
      _address.text = c.deliveryAddress ?? c.address ?? '';
      _lat.text = c.lat?.toStringAsFixed(6) ?? '';
      _lng.text = c.lng?.toStringAsFixed(6) ?? '';
      _sellerId = c.sellerId;
      _photoUrl = c.photoUrl;
      _rifDocUrl = c.rifDocUrl;
      _commercialUrl = c.commercialRef;
      _zoneId = c.zoneId;
    }
    _initPhone = _phone.text.trim();
    _initContact = _contact.text.trim();
    _lastAutoSig = _directSig();
    _lastVals = _vals();
    for (final k in _allCtrls) {
      k.addListener(_autoChanged);
    }
    WidgetsBinding.instance.addObserver(this);
    if (!_editing) _restoreDraft();
    SupabaseService.getRoleZones().then((l) {
      if (mounted) setState(() => _zones = l);
    }).catchError((_) {});
    if (!_isVendor) {
      SupabaseService.getRoleSellers().then((l) {
        if (mounted) setState(() => _sellers = l);
      }).catchError((_) {});
    }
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
    for (final c in _allCtrls) {
      c.dispose();
    }
    super.dispose();
  }

  void _close(bool saved) {
    if (widget.onClose != null) {
      widget.onClose!(saved);
    } else {
      Navigator.of(context).pop(saved);
    }
  }

  String? _nn(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();

  /// Constancia de cada intento de guardar (para revisar por qué un cambio no aparece, sobre todo en el celular).
  void _logSave(String what) {
    if (!_editing) return;
    final c = widget.client!;
    SupabaseService.logClientError('cliente_guardar', '$what id=${c.id} antes="${c.name}" campo="${_name.text}" email="${_email.text}" rol=${RoleSession.role}');
  }

  Future<void> _save({bool approve = false}) async {
    if (!_formKey.currentState!.validate()) {
      final err = scrollToFirstFormError(_formKey.currentContext);
      _logSave('validacion_fallida(${err ?? '?'})');
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se guardó: ${err ?? 'revisa los campos marcados en rojo'}')));
      return;
    }
    final lat = ClientLocationFields.parseCoord(_lat.text);
    final lng = ClientLocationFields.parseCoord(_lng.text);
    if ((lat == null) != (lng == null)) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Pon latitud y longitud juntas (o deja ambas vacías).')));
      return;
    }
    // el nombre y el RIF deben cuadrar con los clientes que ya existen (evita guardar un cliente con el nombre de otro)
    try {
      final others = await SupabaseService.getRoleClients();
      if (!mounted) return;
      final okToSave = await confirmClientDuplicates(context,
          selfId: _editing ? widget.client!.id : null,
          name: _name.text.trim(),
          rif: _rif.text.trim().isEmpty ? null : Client.formatRif(_rif.text.trim()),
          existing: [for (final c in others) (id: c.id, name: c.name, rif: c.rif)]);
      if (!okToSave || !mounted) {
        _logSave('cancelado_por_duplicado');
        return;
      }
    } catch (_) {}
    setState(() => _saving = true);
    try {
      String? docUrl = _rifDocUrl;
      if (_rifFile != null) {
        docUrl = await SupabaseService.uploadRifDocument(_rifFile!.bytes, _rifFile!.ext, offlineOk: true);
        if (docUrl == null) throw 'message: No se pudo subir el archivo del RIF. Intenta de nuevo.';
      }
      String? commercialUrl = _commercialUrl;
      if (_commercialFile != null) {
        commercialUrl = await SupabaseService.uploadRifDocument(_commercialFile!.bytes, _commercialFile!.ext, prefix: 'refcom', offlineOk: true);
        if (commercialUrl == null) throw 'message: No se pudo subir la referencia comercial. Intenta de nuevo.';
      }
      final rif = _rif.text.trim().isEmpty ? null : Client.formatRif(_rif.text.trim());
      if (_editing) {
        await SupabaseService.updateRoleClient(
          id: widget.client!.id,
          name: _name.text.trim(),
          rif: rif,
          phone: _nn(_phone),
          phone2: _phone2.text.trim(),
          email: _nn(_email),
          contact: _nn(_contact),
          address: _nn(_fiscal),
          deliveryAddress: _nn(_address) ?? '',
          lat: lat,
          lng: lng,
          creditLimit: double.tryParse(_credit.text.trim().replaceAll(',', '.')),
          creditDays: int.tryParse(_creditDays.text.trim()),
          sellerId: _sellerId,
          approve: approve,
          photoUrl: _photoUrl,
          zoneId: _zoneId,
          rifDocUrl: docUrl,
          commercialRef: commercialUrl,
        );
      } else {
        await SupabaseService.createRoleClient(
          name: _name.text.trim(),
          rif: rif,
          phone: _nn(_phone),
          phone2: _nn(_phone2),
          address: _nn(_fiscal),
          deliveryAddress: _nn(_address),
          lat: lat,
          lng: lng,
          contact: _nn(_contact),
          email: _nn(_email),
          sellerId: _sellerId,
          photoUrl: _photoUrl,
          zoneId: _zoneId,
          rifDocUrl: docUrl,
          commercialRef: commercialUrl,
          creditLimit: double.tryParse(_credit.text.trim().replaceAll(',', '.')),
        );
      }
      if (!_editing) await _clearDraft();
      _logSave('guardado_ok');
      if (!mounted) return;
      _close(true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      final msg = '$e'.replaceFirst(RegExp(r'^.*?message: '), '').replaceAll(RegExp(r', code:.*$'), '');
      _logSave('error($msg)');
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  /// Campos en una misma línea cuando hay ancho; apilados en pantallas angostas.
  Widget _line(List<Widget> fields, {List<int>? flex}) {
    return LayoutBuilder(builder: (context, c) {
      if (c.maxWidth < 560) {
        return Column(children: [for (final f in fields) Padding(padding: const EdgeInsets.only(bottom: 12), child: f)]);
      }
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < fields.length; i++) ...[
              if (i > 0) const SizedBox(width: 12),
              Expanded(flex: flex != null ? flex[i] : 1, child: fields[i]),
            ],
          ],
        ),
      );
    });
  }

  Future<void> _resolve(bool approve) async {
    setState(() => _resolving = true);
    try {
      await SupabaseService.resolveRoleClientChanges(widget.client!.id, approve);
      if (!mounted) return;
      _close(true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _resolving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Widget _section(String t, IconData i) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 20, bottom: 10),
      child: Row(children: [
        Icon(i, size: 18, color: cs.primary),
        const SizedBox(width: 8),
        Text(t, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: cs.primary)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final upper = TextInputFormatter.withFunction((o, n) => n.copyWith(text: n.text.toUpperCase()));
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: widget.onClose == null,
        leading: widget.onClose == null
            ? null
            : IconButton(icon: const Icon(Icons.arrow_back), tooltip: 'Volver a Clientes', onPressed: () => _close(false)),
        title: Text(_editing ? 'Cliente' : 'Nuevo cliente'),
        actions: [if (_autoStatus.isNotEmpty && _chipVisible) _autoChip()],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 980),
          child: Form(
            key: _formKey,
            child: ListView(
              padding: const EdgeInsets.all(20),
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
                if (_autoStatus.isNotEmpty && _chipVisible)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(children: [
                      Icon(_autoError ? Icons.error_outline_rounded : Icons.cloud_done_outlined, size: 16, color: _autoError ? Theme.of(context).colorScheme.error : Theme.of(context).colorScheme.primary),
                      const SizedBox(width: 6),
                      Expanded(child: Text(_autoStatus, style: TextStyle(fontSize: 12.5, color: _autoError ? Theme.of(context).colorScheme.error : Theme.of(context).colorScheme.onSurfaceVariant))),
                    ]),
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
                    canResolve: !_isVendor,
                    busy: _resolving,
                    onResolve: _resolve,
                  ),
                if (_isVendor && _editing && !_pending)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 8),
                    child: Text(
                      'Cliente aprobado: la dirección, las coordenadas, la foto y el segundo teléfono se actualizan de inmediato. '
                      'El nombre y el RIF no se pueden cambiar (solo Oficina). Si cambias el teléfono o el contacto, quedan en espera de que Oficina los apruebe.',
                      style: TextStyle(fontSize: 13),
                    ),
                  ),
                if (_isVendor && !_editing)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 8),
                    child: Text(
                      'Se guarda como cliente por aprobar: Oficina revisa y completa los datos '
                      'antes de que puedas hacerle pedidos. Agrega la dirección y tu ubicación para el despacho.',
                      style: TextStyle(fontSize: 13),
                    ),
                  ),
                if (_pending && !_isVendor)
                  Container(
                    padding: const EdgeInsets.all(12),
                    margin: const EdgeInsets.only(bottom: 8),
                    decoration: BoxDecoration(
                      color: Colors.amber.withAlpha(40),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.amber.shade700),
                    ),
                    child: Text(
                      'Creado por ${widget.client!.sellerName ?? 'un vendedor'}: revisa y completa los datos. '
                      'No se le pueden hacer pedidos hasta que lo apruebes.',
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                  ),
                RifScanCard(
                    docUrl: _rifDocUrl,
                    onFile: (f) => _rifFile = f,
                    onResult: (r) => setState(() {
                      if (r.rif.isNotEmpty) _rif.text = Client.formatRif(r.rif);
                      if (r.name.isNotEmpty) _name.text = r.name.toUpperCase();
                      if (r.address.isNotEmpty) _fiscal.text = r.address.toUpperCase();
                    }),
                  ),
                _section('Información', Icons.person_outline_rounded),
                _line([
                TextFormField(
                  controller: _name,
                  readOnly: _idLocked,
                  decoration: InputDecoration(labelText: 'Razón social / nombre *', prefixIcon: const Icon(Icons.badge_outlined), suffixIcon: _lockIcon()),
                  textCapitalization: TextCapitalization.characters,
                  inputFormatters: [upper],
                  validator: (v) => (v == null || v.trim().isEmpty) ? 'Escribe el nombre' : null,
                ),
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                TextFormField(
                  controller: _rif,
                  readOnly: _idLocked,
                  decoration: InputDecoration(
                    labelText: 'RIF *',
                    prefixIcon: const Icon(Icons.fingerprint_rounded),
                    hintText: 'ej. J-12345678-0',
                    suffixIcon: _lockIcon(),
                  ),
                  textCapitalization: TextCapitalization.characters,
                  inputFormatters: [
                    TextInputFormatter.withFunction((o, n) {
                      final t = n.text.toUpperCase();
                      if (t.isNotEmpty && !'VEJGP'.contains(t[0])) return o;
                      final f = Client.formatRif(t);
                      return TextEditingValue(text: f, selection: TextSelection.collapsed(offset: f.length));
                    }),
                  ],
                  validator: Client.validateRif,
                ),
                if (!_idLocked) RifDupNotice(controller: _rif, excludeId: widget.client?.id),
                ]),
                const SizedBox(height: 12),
                ], flex: const [3, 2]),
                _section('Contacto', Icons.contact_phone_outlined),
                _line([
                TextFormField(
                  controller: _contact,
                  decoration: _marks.decorate('contact', const InputDecoration(labelText: 'Persona de contacto', prefixIcon: Icon(Icons.person_outline_rounded))),
                  textCapitalization: TextCapitalization.characters,
                  inputFormatters: [upper],
                ),
                TextFormField(
                  controller: _phone,
                  decoration: _marks.decorate('phone', InputDecoration(
                      labelText: 'Teléfono', prefixIcon: const Icon(Icons.phone_outlined), hintText: '(0414)-6593211', suffixIcon: PhonePasteButton(controller: _phone))),
                  keyboardType: TextInputType.phone,
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                  inputFormatters: [
                    TextInputFormatter.withFunction((o, n) {
                      final f = Client.formatPhone(n.text);
                      return TextEditingValue(text: f, selection: TextSelection.collapsed(offset: f.length));
                    }),
                  ],
                  validator: (v) {
                    if (v == null || v.trim().isEmpty) return null;
                    return RegExp(r'^\(0[24]\d{2}\)-\d{7}$').hasMatch(v.trim())
                        ? null
                        : 'Formato inválido. Ej: (0414)-6593211';
                  },
                ),
                TextFormField(
                  controller: _phone2,
                  decoration: _marks.decorate('phone2', InputDecoration(
                      labelText: 'Segundo teléfono', prefixIcon: const Icon(Icons.phone_forwarded_outlined), hintText: 'Cualquier formato (ej. +57 300 1234567)', suffixIcon: PasteFieldButton(controller: _phone2))),
                  keyboardType: TextInputType.phone,
                  // el segundo teléfono es libre: venezolano, colombiano o de otro país, sin validar ni cambiar el formato
                ),
                  TextFormField(
                    controller: _email,
                    decoration: _marks.decorate('email', InputDecoration(labelText: 'Email', prefixIcon: const Icon(Icons.email_outlined), suffixIcon: PasteFieldButton(controller: _email, transform: PasteFieldButton.email))),
                    keyboardType: TextInputType.emailAddress,
                    validator: (v) {
                      if (v == null || v.trim().isEmpty) return null;
                      return RegExp(r'^[a-zA-Z0-9._%+\-]+@[a-zA-Z0-9.\-]+\.[a-zA-Z]{2,}$').hasMatch(v.trim())
                          ? null
                          : 'Email inválido';
                    },
                  ),
                ]),
                if (_isVendor && (!_editing || _pending))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: TextFormField(
                      controller: _credit,
                      decoration: InputDecoration(
                        labelText: _canSetCredit ? 'Límite de crédito (USD)' : 'Límite de crédito que solicitas (USD)',
                        helperText: _canSetCredit ? 'Lo fijas tú: queda aplicado al cliente.' : 'Oficina lo aprueba o lo ajusta; luego lo verás aquí solo para consulta.',
                        helperMaxLines: 2,
                        prefixIcon: Icon(Icons.credit_score_outlined),
                        prefixText: '\$ ',
                      ),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      validator: (v) => (v == null || v.trim().isEmpty || (double.tryParse(v.trim().replaceAll(',', '.')) ?? -1) >= 0) ? null : 'Escribe un monto válido',
                    ),
                  ),
                if (_isVendor && _canSetCredit && _editing && !_pending)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: TextFormField(
                      controller: _credit,
                      decoration: const InputDecoration(
                        labelText: 'Límite de crédito (USD)',
                        helperText: 'Lo fijas tú: queda aplicado al cliente.',
                        prefixIcon: Icon(Icons.credit_score_outlined),
                        prefixText: '\$ ',
                      ),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      validator: (v) => (v == null || v.trim().isEmpty || (double.tryParse(v.trim().replaceAll(',', '.')) ?? -1) >= 0) ? null : 'Escribe un monto válido',
                    ),
                  ),
                if (_isVendor && !_canSetCredit && _editing && !_pending)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                    decoration: BoxDecoration(color: Theme.of(context).colorScheme.surfaceContainerHighest.withAlpha(140), borderRadius: BorderRadius.circular(12)),
                    child: Row(children: [
                      const Icon(Icons.credit_score_outlined, size: 20),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          (widget.client?.creditLimit ?? 0) > 0
                              ? 'Límite de crédito aprobado: \$${widget.client!.creditLimit!.toStringAsFixed(2)}'
                              : 'Sin límite de crédito aprobado',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                      const Text('Solo lectura', style: TextStyle(fontSize: 11.5)),
                    ]),
                  ),
                if (!_isVendor)
                  _line([
                    TextFormField(
                    controller: _credit,
                    decoration: InputDecoration(
                        labelText: 'Límite de crédito (USD)',
                        helperText: widget.client?.requestedCreditLimit != null ? 'El vendedor solicitó \$${widget.client!.requestedCreditLimit!.toStringAsFixed(2)}. Puedes aprobarlo o ajustarlo.' : null,
                        helperMaxLines: 2,
                        prefixIcon: const Icon(Icons.credit_score_outlined),
                        prefixText: '\$ '),
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  ),
                    TextFormField(
                      controller: _creditDays,
                      validator: (v) => (RoleSession.role != 'admin' && (int.tryParse((v ?? '').trim()) ?? 0) > 30 && (int.tryParse((v ?? '').trim()) ?? 0) != widget.client?.creditDays)
                          ? 'Solo hasta 30 días: un administrador puede ampliarlo'
                          : null,
                      decoration: InputDecoration(
                        labelText: 'Días de crédito',
                        prefixIcon: const Icon(Icons.schedule_rounded),
                        hintText: '30',
                        suffixIcon: DaysArrows(controller: _creditDays, max: RoleSession.role == 'admin' ? 365 : 30),
                        suffixIconConstraints: DaysArrows.constraints,
                      ),
                      keyboardType: TextInputType.number,
                    ),
                    DropdownButtonFormField<int?>(
                    value: _sellers.any((s) => s.id == _sellerId) ? _sellerId : null,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Vendedor', prefixIcon: Icon(Icons.badge_outlined)),
                    items: [
                      const DropdownMenuItem<int?>(value: null, child: Text('— Sin vendedor —')),
                      ..._sellers.map((s) => DropdownMenuItem<int?>(value: s.id, child: Text(s.name))),
                    ],
                    onChanged: (v) {
                      setState(() => _sellerId = v);
                      _autoChanged();
                    },
                  ),
                  ]),
                _section('Dirección y coordenadas', Icons.location_on_outlined),
                ZoneField(
                  zones: _zones,
                  value: _zoneId,
                  onChanged: (v) {
                    setState(() => _zoneId = v);
                    _autoChanged();
                  },
                  onCreate: (n) async {
                    final z = await SupabaseService.createRoleZone(n);
                    if (z != null) {
                      final l = await SupabaseService.getRoleZones();
                      if (mounted) setState(() => _zones = l);
                    }
                    return z;
                  },
                ),
                const SizedBox(height: 12),
                ClientLocationFields(decorate: _marks.decorate, fiscal: _fiscal, address: _address, lat: _lat, lng: _lng, requireDelivery: true),
                _section('Referencia comercial (opcional)', Icons.handshake_outlined),
                ClientDocField(url: _commercialUrl, onFile: (f) => _commercialFile = f),
                const SizedBox(height: 8),
                _section('Foto del local', Icons.storefront_outlined),
                ClientPhotoField(
                    url: _photoUrl,
                    onChanged: (u) {
                      setState(() => _photoUrl = u);
                      _autoChanged();
                    }),
                const SizedBox(height: 28),
                if (_pending && !_isVendor)
                  SizedBox(
                    height: 50,
                    child: FilledButton.icon(
                      onPressed: _saving ? null : () => _save(approve: true),
                      icon: const Icon(Icons.verified_outlined),
                      label: const Text('Guardar y aprobar cliente'),
                    ),
                  )
                else
                  SizedBox(
                    height: 50,
                    child: FilledButton.icon(
                      onPressed: _saving ? null : _save,
                      icon: const Icon(Icons.check_rounded),
                      label: Text(_editing ? 'Guardar cambios' : (_isVendor ? 'Guardar (queda por aprobar)' : 'Guardar cliente')),
                    ),
                  ),
                if (_pending && !_isVendor) ...[
                  const SizedBox(height: 8),
                  OutlinedButton(
                    onPressed: _saving ? null : _save,
                    child: const Text('Guardar sin aprobar todavía'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
