import '../utils/rif_search.dart';
import '../services/role_session.dart';
import 'dart:async';
import 'dart:convert';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException, Supabase;
import '../services/offline_store.dart';
import 'package:flutter/material.dart';
import '../widgets/app_bar_action.dart';
import '../widgets/client_favor.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../widgets/pager_bar.dart';
import '../models/role_product.dart';
import '../services/supabase_service.dart';
import '../widgets/product_gallery.dart';
import '../widgets/cached_photo.dart';
import '../widgets/role_sidebar_shell.dart';
import '../utils/format_utils.dart';
import 'role_clients_screen.dart';

/// Pantalla del Vendedor para armar un pedido nuevo: busca productos,
/// arma un carrito con cantidades, y lo envía a Oficina (queda en
/// estado "nuevo"). No permite elegir vendedor: siempre queda a nombre
/// de la cuenta que está logueada.
class VendorCreatePedidoScreen extends StatefulWidget {
  const VendorCreatePedidoScreen({super.key});

  @override
  State<VendorCreatePedidoScreen> createState() => _VendorCreatePedidoScreenState();
}

class _CartLine {
  final RoleProduct product;
  int quantity;
  _CartLine(this.product, this.quantity);
  double get subtotal => product.price * quantity;
}

class _VendorCreatePedidoScreenState extends State<VendorCreatePedidoScreen> {
  List<RoleProduct> _products = [];
  bool _loading = true;
  bool _saving = false;
  final _search = TextEditingController();
  final Map<int, _CartLine> _cart = {};

  List<RoleClient> _clients = [];
  RoleClient? _client;
  final _clientSearchCtrl = TextEditingController();
  final _clientSearchFocus = FocusNode();
  bool _isCredit = true; // crédito siempre por defecto
  // Crédito del cliente elegido: lo define Oficina; el vendedor solo lo consulta.
  RoleClientCredit? _credit;
  bool _creatingClient = false; // ficha de cliente nuevo, en esta misma pantalla
  final _notesCtrl = TextEditingController();
  final _daysCtrl = TextEditingController(text: '30'); // días de crédito del pedido: 30 por defecto, de 1 a 30

  /// Días de crédito escritos (1 a 30); null si el valor no es válido.
  int? get _creditDaysValue {
    final v = int.tryParse(_daysCtrl.text.trim());
    return (v != null && v >= 1 && v <= _maxDays) ? v : null;
  }

  /// Máximo de días de crédito: 30 para todos; solo un administrador puede ampliarlo.
  int get _maxDays => RoleSession.role == 'admin' ? 99 : 30;
  bool get _daysTooMany => (int.tryParse(_daysCtrl.text.trim()) ?? 0) > _maxDays;

  static final _fmt = NumberFormat('#,##0.00', 'es');

  final _daysFocus = FocusNode();

  /// Al tocar el campo de días queda todo seleccionado: lo que se escribe reemplaza el número (no se pega 1 al 30 -> 301).
  void _selectAllDays() => _daysCtrl.selection = TextSelection(baseOffset: 0, extentOffset: _daysCtrl.text.length);

  /// Flechas de subir/bajar: de 1 en 1, siempre entre 1 y 30.
  void _stepDays(int delta, void Function(VoidCallback) setModal) {
    final cur = _creditDaysValue ?? 30;
    final next = (cur + delta).clamp(1, _maxDays);
    setModal(() => _daysCtrl.text = '$next');
    _selectAllDays();
  }

  // ---- Borrador del pedido: si se recarga la página, el carrito, el cliente y las condiciones siguen donde estaban ----
  bool _draftReady = false; // hasta que se restaure (o se descarte) el borrador no se guarda nada
  Timer? _draftTimer;

  String get _draftKey => 'pedido_vendedor_borrador_v1_${SupabaseService.currentUserId ?? 'anon'}';

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _persistDraftSoon();
  }

  void _persistDraftSoon() {
    if (!_draftReady) return;
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 300), _persistDraft);
  }

  Future<void> _persistDraft() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_cart.isEmpty && _client == null) {
        await prefs.remove(_draftKey);
        return;
      }
      await prefs.setString(
        _draftKey,
        jsonEncode({
          'clientId': _client?.id,
          'isCredit': _isCredit,
          'days': _daysCtrl.text,
          'notes': _notesCtrl.text,
          'items': [for (final l in _cart.values) {'id': l.product.id, 'q': l.quantity}],
        }),
      );
    } catch (_) {}
  }

  Future<void> _clearDraft() async {
    _draftTimer?.cancel();
    _draftReady = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_draftKey);
    } catch (_) {}
  }

  Future<void> _restoreDraft() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_draftKey);
      if (raw != null && mounted) {
        final d = jsonDecode(raw) as Map<String, dynamic>;
        final byId = {for (final pr in _products) pr.id: pr};
        final client = _clients.where((c) => c.id == (d['clientId'] as num?)?.toInt() && !c.isPending).firstOrNull;
        setState(() {
          for (final it in (d['items'] as List? ?? const [])) {
            final pr = byId[(it['id'] as num).toInt()];
            if (pr == null) continue;
            final q = ((it['q'] as num).toInt()).clamp(0, _maxQty(pr));
            if (q > 0) _cart[pr.id] = _CartLine(pr, q);
          }
          _isCredit = d['isCredit'] as bool? ?? true;
          _daysCtrl.text = (d['days'] as String?) ?? '30';
          _notesCtrl.text = (d['notes'] as String?) ?? '';
        });
        if (client != null) _selectClient(client);
      }
    } catch (_) {}
    _draftReady = true;
  }

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      final v = p.getInt(_pageSizeKey);
      if (!mounted) return;
      setState(() {
        if (v != null && const [5, 10, 20, 50, 100].contains(v)) _pageSize = v;
        // los filtros se recuerdan hasta que el vendedor los limpie o cambie
        _category = p.getString('vendor_pedido_cat');
        _marca = p.getString('vendor_pedido_marca');
        _onlyStock = p.getBool('vendor_pedido_only_stock') ?? true;
        _prefsLoaded = true;
      });
    }).catchError((_) {});
    _daysFocus.addListener(() {
      if (_daysFocus.hasFocus) WidgetsBinding.instance.addPostFrameCallback((_) => _selectAllDays());
    });
    _load();
  }

  @override
  void dispose() {
    _draftTimer?.cancel();
    _cartSearch.dispose();
    _daysFocus.dispose();
    _search.dispose();
    _notesCtrl.dispose();
    _gridScroll.dispose();
    _clientSearchCtrl.dispose();
    _clientSearchFocus.dispose();
    super.dispose();
  }

  void _gridTop() {
    if (_gridScroll.hasClients) _gridScroll.jumpTo(0);
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final (data, clients) = await (SupabaseService.getRoleProducts(), SupabaseService.getRoleClients()).wait;
    if (!mounted) return;
    setState(() {
      _products = data;
      _clients = clients;
      if (_client != null) {
        _client = clients.where((c) => c.id == _client!.id && !c.isPending).firstOrNull;
      }
      _loading = false;
    });
    if (!_draftReady && _cart.isEmpty && _client == null) await _restoreDraft(); else _draftReady = true;
  }

  // Filtros del catálogo: categoría, marca, solo con existencia (y el buscador por nombre / SKU).
  static const _kNone = '__sin__'; // productos sin categoría / sin marca
  String? _category;
  String? _marca;
  bool _onlyStock = true; // por defecto solo se ven los productos con existencia (los agotados son opcionales)
  // Productos por página: 20 por defecto; el vendedor puede cambiarlo (10, 20, 50 o 100) y se recuerda en ese dispositivo.
  int _pageSize = 20;
  static const _pageSizeKey = 'vendor_pedido_page_size';
  int _page = 0;
  final ScrollController _gridScroll = ScrollController(); // al cambiar de página el listado vuelve al inicio
  String _filterSig = '';
  bool _prefsLoaded = false;

  void _saveFilters() {
    if (!_prefsLoaded) return;
    SharedPreferences.getInstance().then((p) {
      if (_category == null) {
        p.remove('vendor_pedido_cat');
      } else {
        p.setString('vendor_pedido_cat', _category!);
      }
      if (_marca == null) {
        p.remove('vendor_pedido_marca');
      } else {
        p.setString('vendor_pedido_marca', _marca!);
      }
      p.setBool('vendor_pedido_only_stock', _onlyStock);
    }).catchError((_) {});
  }

  List<String> _options(String Function(RoleProduct) get) {
    final set = <String>{for (final p in _products) get(p).trim()};
    final named = set.where((v) => v.isNotEmpty).toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return [...named, if (set.contains('')) _kNone];
  }

  String _label(String v) => v == _kNone ? 'Sin definir' : v;

  bool get _hasFilters => _category != null || _marca != null || !_onlyStock;

  List<RoleProduct> get _filtered {
    final q = _search.text.trim().toLowerCase();
    return _products.where((p) {
      if (q.isNotEmpty && !p.name.toLowerCase().contains(q) && !p.sku.toLowerCase().contains(q)) return false;
      if (_category != null && (p.category.trim().isEmpty ? _kNone : p.category.trim()) != _category) return false;
      if (_marca != null && (p.marca.trim().isEmpty ? _kNone : p.marca.trim()) != _marca) return false;
      if (_onlyStock && p.quantity <= 0) return false;
      return true;
    }).toList();
  }

  Widget _filterDrop(String label, String? value, List<String> options, ValueChanged<String?> onChanged) {
    return DropdownButtonFormField<String?>(
      value: options.contains(value) ? value : null,
      isExpanded: true,
      isDense: true,
      decoration: InputDecoration(labelText: label, isDense: true),
      items: [
        const DropdownMenuItem<String?>(value: null, child: Text('Todas')),
        for (final o in options) DropdownMenuItem<String?>(value: o, child: Text(_label(o), overflow: TextOverflow.ellipsis)),
      ],
      onChanged: onChanged,
    );
  }

  // Panel plegable (crédito + buscador + filtros): plegado deja ver más productos.
  bool _panelOpen = false; // el buscador y los filtros arrancan recogidos
  bool _filtersOpen = false; // categoría, marca y existencia arrancan recogidos detrás del botón Filtros

  Widget _collapsiblePanel(ColorScheme cs) {
    final active = [
      if (_category != null) _label(_category!),
      if (_marca != null) _label(_marca!),
      if (_onlyStock) 'con existencia' else 'incluye sin existencia',
      if (_search.text.trim().isNotEmpty) '"${_search.text.trim()}"',
    ];
    final c = _credit;
    final avail = c?.creditLimit == null ? null : (c!.creditLimit! - c.pending);
    final warn = c != null && (c.overdueCount > 0 || (avail != null && avail <= 0));
    return Column(
      children: [
        // Barra que abre el panel; con el panel abierto desaparece y se pliega con la flecha de abajo
        if (!_panelOpen)
        InkWell(
          onTap: () => setState(() => _panelOpen = !_panelOpen),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
            child: Row(
              children: [
                Icon(Icons.tune_rounded, size: 18, color: cs.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _panelOpen
                        ? 'Buscar y filtrar'
                        : [
                            if (active.isNotEmpty) active.join(' · ') else 'Buscar y filtrar',
                            if (c != null) 'Crédito: ${c.creditDays} d${avail == null ? '' : ' · disp. \$${NumberFormat('#,##0.00', 'es').format(avail < 0 ? 0 : avail)}'}',
                          ].join('   |   '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: warn && !_panelOpen ? cs.error : cs.primary),
                  ),
                ),
                if (!_loading)
                  Text('${_filtered.length} de ${_products.length}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600)),
                Icon(_panelOpen ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded, color: cs.primary),
              ],
            ),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          alignment: Alignment.topCenter,
          child: _panelOpen
              ? Column(
                  children: [
                    ClientFavorBanner(clientId: _client?.id, margin: const EdgeInsets.fromLTRB(16, 8, 16, 0)),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _search,
                              onChanged: (_) => setState(() {}),
                              decoration: const InputDecoration(
                                hintText: 'Buscar por nombre o SKU...',
                                prefixIcon: Icon(Icons.search_rounded),
                                isDense: true,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          IconButton.outlined(
                            onPressed: () => _pasteWhatsAppOrder(onAgregado: () => setState(() {})),
                            icon: const Icon(Icons.content_paste_rounded),
                            tooltip: 'Pegar pedido de WhatsApp',
                            style: IconButton.styleFrom(visualDensity: VisualDensity.compact),
                          ),
                          const SizedBox(width: 8),
                          Badge(
                            isLabelVisible: _hasFilters,
                            smallSize: 8,
                            child: IconButton.outlined(
                              onPressed: () => setState(() => _filtersOpen = !_filtersOpen),
                              icon: const Icon(Icons.tune_rounded),
                              tooltip: 'Filtros',
                              style: IconButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                side: BorderSide(color: _filtersOpen || _hasFilters ? cs.primary : cs.outlineVariant),
                                foregroundColor: _filtersOpen || _hasFilters ? cs.primary : null,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (!_loading && _filtersOpen) _filterBar(cs),
                    // plegar desde abajo: queda junto al dedo, sin subir hasta la barra de arriba (solo la flecha, sin texto)
                    InkWell(
                      onTap: () => setState(() => _panelOpen = false),
                      child: SizedBox(
                        width: double.infinity,
                        height: 34,
                        child: Center(child: Icon(Icons.keyboard_arrow_up_rounded, size: 30, color: cs.primary)),
                      ),
                    ),
                  ],
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }

  Widget _filterBar(ColorScheme cs) {
    final cats = _options((p) => p.category);
    final marcas = _options((p) => p.marca);
    // un filtro recordado que ya no existe en el catálogo se descarta
    if (_category != null && !cats.contains(_category)) _category = null;
    if (_marca != null && !marcas.contains(_marca)) _marca = null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: _filterDrop('Categoría', _category, cats, (v) => setState(() => _category = v))),
              const SizedBox(width: 10),
              Expanded(child: _filterDrop('Marca', _marca, marcas, (v) => setState(() => _marca = v))),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              _onlyStock
                  ? FilledButton.icon(
                      onPressed: () => setState(() => _onlyStock = false),
                      icon: const Icon(Icons.check_circle_rounded, size: 18),
                      label: const Text('Solo con existencia'),
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF16A34A),
                        visualDensity: VisualDensity.compact,
                      ),
                    )
                  : OutlinedButton.icon(
                      onPressed: () => setState(() => _onlyStock = true),
                      icon: const Icon(Icons.inventory_2_outlined, size: 18),
                      label: const Text('Con y sin existencia'),
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(color: cs.primary, width: 1.4),
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
              const Spacer(),
              Text('${_filtered.length} de ${_products.length}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600)),
              if (_hasFilters || _search.text.isNotEmpty)
                TextButton(
                  onPressed: () => setState(() {
                    _category = null;
                    _marca = null;
                    _onlyStock = true;
                    _search.clear();
                  }),
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                  child: const Text('Limpiar'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  void _addToCart(RoleProduct p) {
    if (p.quantity <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Producto agotado: solo se pueden pedir artículos con existencia.')));
      return;
    }
    if (_client == null) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Primero elige el cliente del pedido (arriba).')));
      return;
    }
    final cur = _cart[p.id]?.quantity ?? 0;
    if (cur + 1 > _maxQty(p)) {
      _snackMax(p);
      return;
    }
    setState(() {
      _cart.update(p.id, (line) => line..quantity += 1, ifAbsent: () => _CartLine(p, 1));
    });
  }

  /// Lo máximo que se puede pedir de un producto: su existencia (en cajas si viene en cajas).
  int _maxQty(RoleProduct p) => p.unitsPerBox > 1 ? p.quantity ~/ p.unitsPerBox : p.quantity;

  void _snackMax(RoleProduct p) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('Solo hay ${fmtStockBoxes(p.quantity, p.unitsPerBox)} ${RoleSession.role == 'vendedor' ? 'disponible' : 'en existencia'} de "${p.name}".'),
    ));
  }

  /// Cantidad escrita a mano: nunca más que la existencia ni menos que 0 (0 quita el producto del pedido).
  void _setQty(RoleProduct p, int qty) {
    if (_client == null) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Primero elige el cliente del pedido (arriba).')));
      return;
    }
    final max = _maxQty(p);
    if (qty > max) {
      _snackMax(p);
      qty = max;
    }
    setState(() {
      if (qty <= 0) {
        _cart.remove(p.id);
      } else {
        _cart.update(p.id, (line) => line..quantity = qty, ifAbsent: () => _CartLine(p, qty));
      }
    });
  }

  void _decrement(RoleProduct p) {
    setState(() {
      final line = _cart[p.id];
      if (line == null) return;
      if (line.quantity <= 1) {
        _cart.remove(p.id);
      } else {
        line.quantity -= 1;
      }
    });
  }

  double get _total => _cart.values.fold(0, (s, l) => s + l.subtotal);

  /// Devuelve el id del pedido creado, o null si falló/faltan datos. No
  /// cierra ninguna pantalla — eso lo decide quien lo llama, porque este
  /// método se invoca desde dentro de la hoja inferior del carrito, que
  /// es su propia ruta en el Navigator (si aquí se hiciera Navigator.pop
  /// directamente, cerraría esa hoja en vez de la pantalla completa).
  // Referencia del envío: se conserva mientras el pedido sea el mismo (mismo cliente, productos y condiciones). Así, aunque se pulse
  // varias veces o se reintente, el servidor reconoce que es UN solo pedido. Cambia solo si el vendedor cambia el pedido.
  String? _attemptKey;
  String? _attemptRef;

  Future<int?> _submit() async {
    if (_saving) return null; // ya se está enviando: ignorar toques repetidos
    if (_cart.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Agrega al menos un artículo.')));
      return null;
    }
    if (_client == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Elige un cliente de tu lista.')));
      return null;
    }
    if (_isCredit && _creditDaysValue == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_daysTooMany ? 'Solo hasta 30 días de crédito. Un administrador puede ampliarlo.' : 'Los días de crédito deben ser de 1 a 30.')));
      return null;
    }
    setState(() => _saving = true);
    final items = _cart.values.map((l) => {
      'product_id': l.product.id,
      'product_name': l.product.name,
      'product_sku': l.product.sku,
      'quantity': l.quantity,
      'unit_price': l.product.price,
    }).toList();
    final notes = _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim();
    final key = '${_client!.id}|$notes|$_isCredit|${_isCredit ? _creditDaysValue : 0}|${items.map((i) => '${i['product_id']}x${i['quantity']}x${i['unit_price']}').join(',')}';
    if (_attemptKey != key || _attemptRef == null) {
      _attemptKey = key;
      _attemptRef = OfflineStore.newId();
    }
    final ref = _attemptRef!; // el mismo id en cada reintento del mismo pedido: nunca se duplica
    try {
      Future<int> send(bool confirm) => SupabaseService.createRolePedido(
        clientRef: ref,
        clientId: _client!.id,
        clientName: _client!.name,
        clientRif: _client!.rif,
        clientPhone: _client!.phone,
        notes: notes,
        items: items,
        paymentType: _isCredit ? 'credito' : 'contado',
        creditDays: _isCredit ? _creditDaysValue : null,
        confirmDuplicate: confirm,
      );
      try {
        return await send(false);
      } on PostgrestException catch (e) {
        // el servidor avisa que ya se envió un pedido exactamente igual en las últimas 24 horas
        final m = RegExp(r'\[PEDIDO_REPETIDO\|(\d+)\|([^|]*)\|([^\]]*)\]').firstMatch(e.message);
        if (m == null) rethrow;
        final again = await _askRepeated(int.parse(m.group(1)!), m.group(2)!, m.group(3)!);
        if (!again) return null; // no lo envía: el pedido sigue en el carrito
        return await send(true);
      }
    } catch (e) {
      // Sin internet: el pedido se guarda en el teléfono y se envía solo al volver la conexión.
      if (OfflineStore.isNetworkError(e)) {
        await PendingPedidos.instance.add(PendingPedido(
          ref: ref,
          userId: Supabase.instance.client.auth.currentUser?.id ?? '',
          createdAt: DateTime.now(),
          clientId: _client!.id,
          clientName: _client!.name,
          clientRif: _client!.rif,
          clientPhone: _client!.phone,
          notes: notes,
          items: items,
          paymentType: _isCredit ? 'credito' : 'contado',
          creditDays: _isCredit ? _creditDaysValue : null,
        ));
        unawaited(PendingPedidos.instance.start());
        return 0; // 0 = guardado en el teléfono
      }
      if (!mounted) return null;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: ${e is PostgrestException ? e.message : e}')));
      return null;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Avisa que ya se envió un pedido exactamente igual (mismo cliente y mismos productos) en las últimas 24 horas y pregunta si lo envía de nuevo.
  Future<bool> _askRepeated(int pedidoId, String status, String createdIso) async {
    const labels = {
      'nuevo': 'enviado a Oficina',
      'aprobado': 'aprobado',
      'preparado': 'preparado',
      'listo_despacho': 'facturado, listo para despachar',
      'en_ruta': 'en ruta',
      'entregado': 'entregado',
    };
    final at = DateTime.tryParse(createdIso)?.toLocal();
    final mins = at == null ? null : DateTime.now().difference(at).inMinutes;
    final hace = mins == null ? 'hace poco' : (mins < 60 ? 'hace ${mins < 1 ? 1 : mins} minuto${mins <= 1 ? '' : 's'}' : 'hace ${(mins / 60).toStringAsFixed(1).replaceAll('.0', '')} horas');
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Este pedido ya se envió'),
        content: Text('Ya se envió un pedido exactamente igual (mismo cliente y mismos productos) $hace: pedido #$pedidoId, ${labels[status] ?? status}.\n\n¿Quieres enviarlo de nuevo?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('No enviar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Enviar de nuevo')),
        ],
      ),
    );
    return ok == true;
  }

  /// Solo los clientes del vendedor que ya están aprobados.
  Future<RoleClient?> _pickClient(BuildContext ctx) {
    final approved = _clients.where((c) => !c.isPending && c.active).toList();
    final pending = _clients.length - approved.length;
    final search = TextEditingController();
    return showDialog<RoleClient>(
      context: ctx,
      builder: (dctx) => StatefulBuilder(
        builder: (dctx, setD) {
          final q = search.text.trim().toLowerCase();
          final list = approved
              .where((c) => q.isEmpty || textMatches(c.name, q) || rifMatches(c.rif, q))
              .toList();
          return AlertDialog(
            title: const Text('Mis clientes'),
            content: SizedBox(
              width: 420,
              height: 420,
              child: Column(
                children: [
                  TextField(
                    controller: search,
                    autofocus: true,
                    onChanged: (_) => setD(() {}),
                    decoration: const InputDecoration(hintText: 'Buscar por nombre o RIF...', prefixIcon: Icon(Icons.search_rounded), isDense: true),
                  ),
                  if (pending > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text('$pending cliente${pending == 1 ? '' : 's'} tuyo${pending == 1 ? '' : 's'} esperando aprobación de Oficina.',
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                    ),
                  const SizedBox(height: 6),
                  Expanded(
                    child: list.isEmpty
                        ? const Center(child: Text('No hay clientes aprobados que coincidan.'))
                        : ListView.builder(
                            itemCount: list.length,
                            itemBuilder: (_, i) => ListTile(
                              dense: true,
                              title: Text(list[i].name, style: const TextStyle(fontWeight: FontWeight.w600)),
                              subtitle: (list[i].rif ?? '').isEmpty ? null : Text(list[i].rif!),
                              onTap: () => Navigator.pop(dctx, list[i]),
                            ),
                          ),
                  ),
                ],
              ),
            ),
            actions: [TextButton(onPressed: () => Navigator.pop(dctx), child: const Text('Cancelar'))],
          );
        },
      ),
    );
  }

  Future<void> _openCartSheet() async {
    // página aparte (no un modal): se puede volver atrás al catálogo para ver fotos o agregar productos
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) => Scaffold(
          appBar: AppBar(
            title: const Text('Pedido a Oficina'),
            actions: [
              if (_cart.isNotEmpty)
                TextButton.icon(
                  onPressed: _saving ? null : () => _deleteAll(ctx),
                  icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                  label: const Text('Eliminar venta'),
                  style: TextButton.styleFrom(foregroundColor: Theme.of(ctx).colorScheme.error, visualDensity: VisualDensity.compact),
                ),
              const SizedBox(width: 8),
            ],
          ),
          body: Padding(
          padding: const EdgeInsets.only(left: 16, right: 16, top: 12, bottom: 16),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Datos del cliente', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                const SizedBox(height: 10),
                InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () async {
                    final picked = await _pickClient(ctx);
                    if (picked != null) {
                      _selectClient(picked);
                      setModal(() {});
                    }
                  },
                  child: InputDecorator(
                    decoration: const InputDecoration(
                      labelText: 'Cliente *',
                      prefixIcon: Icon(Icons.person_outline_rounded),
                      suffixIcon: Icon(Icons.arrow_drop_down_rounded),
                    ),
                    child: Text(
                      _client == null ? 'Elegir de mis clientes' : _client!.name,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontWeight: _client == null ? FontWeight.w400 : FontWeight.w700,
                          color: _client == null ? Theme.of(ctx).hintColor : null),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                const SizedBox(height: 10),
                _cartSearchBox(ctx, setModal),
                // Crédito / Contado y los días de crédito, en una sola línea
                Row(children: [
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: true, label: Text('Crédito'), icon: Icon(Icons.schedule_rounded, size: 16)),
                      ButtonSegment(value: false, label: Text('Contado'), icon: Icon(Icons.payments_outlined, size: 16)),
                    ],
                    selected: {_isCredit},
                    onSelectionChanged: (s) {
                      setState(() => _isCredit = s.first);
                      setModal(() {});
                    },
                  ),
                  if (_isCredit) ...[
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _daysCtrl,
                        focusNode: _daysFocus,
                        keyboardType: TextInputType.number,
                        onTap: _selectAllDays,
                        inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(2)],
                        decoration: InputDecoration(
                          labelText: 'Días (1 a 30)',
                          isDense: true,
                          border: const OutlineInputBorder(),
                          errorText: _creditDaysValue == null ? (_daysTooMany ? 'Solo hasta 30 días' : '1 a 30') : null,
                          errorMaxLines: 2,
                          suffixIconConstraints: const BoxConstraints(minWidth: 34, minHeight: 0),
                          suffixIcon: Column(mainAxisSize: MainAxisSize.min, children: [
                            InkWell(onTap: () => _stepDays(1, setModal), child: const Icon(Icons.keyboard_arrow_up_rounded, size: 22)),
                            InkWell(onTap: () => _stepDays(-1, setModal), child: const Icon(Icons.keyboard_arrow_down_rounded, size: 22)),
                          ]),
                        ),
                        onChanged: (_) {
                          setModal(() {});
                          _persistDraftSoon();
                        },
                      ),
                    ),
                  ],
                ]),
                if (!_isCredit)
                  const Padding(
                    padding: EdgeInsets.only(top: 6),
                    child: Text('Oficina registrará el método de pago y el comprobante.', style: TextStyle(fontSize: 12)),
                  ),
                const SizedBox(height: 10),
                TextField(
                  controller: _notesCtrl,
                  decoration: const InputDecoration(labelText: 'Notas (opcional)'),
                  maxLines: 2,
                  onChanged: (_) => _persistDraftSoon(),
                ),
                const SizedBox(height: 20),
                const Divider(),
                const SizedBox(height: 4),
                ..._cart.values.toList().map((l) {
                  final max = _maxQty(l.product);
                  void change(int q) {
                    _setQty(l.product, q);
                    if (_cart.isEmpty && ctx.mounted) {
                      Navigator.of(ctx).pop(); // sin artículos ya no hay pedido que enviar
                    } else {
                      setModal(() {});
                    }
                  }
                  final lineW = Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    // la descripción ocupa lo que sobra y baja de línea; los botones quedan fijos a la derecha, alineados en todas las filas
                    child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                      _thumb(l.product, Theme.of(ctx).colorScheme),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          // primera línea: código a la izquierda y monto a la derecha; debajo, el nombre
                          Row(children: [
                            Expanded(child: Text(l.product.sku, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w900))),
                            Text('\$${_fmt.format(l.subtotal)}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                          ]),
                          Text(l.product.name, style: const TextStyle(fontSize: 12)),
                        ]),
                      ),
                      const SizedBox(width: 6),
                      SizedBox(
                        width: 154,
                        child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                          IconButton(
                            tooltip: 'Quitar del pedido',
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                            icon: Icon(Icons.delete_outline_rounded, size: 20, color: Theme.of(ctx).colorScheme.error),
                            onPressed: () => change(0),
                          ),
                          IconButton(
                            tooltip: 'Menos',
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                            icon: const Icon(Icons.remove_circle_outline_rounded),
                            onPressed: () => change(l.quantity - 1),
                          ),
                          _QtyField(key: ValueKey('q${l.product.id}'), value: l.quantity, max: max, onChanged: change),
                          IconButton(
                            tooltip: 'Más',
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                            icon: const Icon(Icons.add_circle_outline_rounded),
                            onPressed: l.quantity >= max ? null : () => change(l.quantity + 1),
                          ),
                        ]),
                      ),
                    ]),
                  );
                  if (_newId != l.product.id) return lineW;
                  // producto recién agregado: entra con un rebote y un resalte naranja que se apaga solo
                  return TweenAnimationBuilder<double>(
                    key: ValueKey('new${l.product.id}_$_newTick'),
                    tween: Tween(begin: 0.9, end: 1.0),
                    duration: const Duration(milliseconds: 550),
                    curve: Curves.elasticOut,
                    builder: (_, sc, child) => Transform.scale(scale: sc, child: child),
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(begin: 1.0, end: 0.0),
                      duration: const Duration(milliseconds: 1800),
                      builder: (_, t, child) => DecoratedBox(
                        decoration: BoxDecoration(color: Theme.of(ctx).colorScheme.primary.withAlpha((70 * t).round()), borderRadius: BorderRadius.circular(10)),
                        child: child,
                      ),
                      child: lineW,
                    ),
                  );
                }),
                const SizedBox(height: 8),
                ClientFavorBanner(clientId: _client?.id, total: _total, margin: const EdgeInsets.only(bottom: 8)),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Total', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                    Text('\$${_fmt.format(_total)}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                  ],
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: _saving ? null : () async {
                      final sending = _submit(); // marca «enviando» de inmediato
                      setModal(() {}); // repinta el botón de la hoja: desactivado y con el círculo de espera
                      final id = await sending;
                      if (id == null && ctx.mounted) setModal(() {}); // falló: vuelve a activarse
                      if (id != null && mounted) {
                        await _clearDraft(); // el pedido ya se envió: el borrador se borra
                        if (!ctx.mounted) return;
                        Navigator.of(ctx).pop(); // cierra la hoja del carrito
                        Navigator.of(context).pop(id); // cierra la pantalla completa
                      }
                    },
                    child: _saving
                        ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Text('Enviar pedido a Oficina'),
                  ),
                ),
              ],
            ),
          ),
          ),
        ),
      ),
    ));
  }

  final _cartSearch = TextEditingController();
  int? _tapId; // producto que se acaba de tocar en la búsqueda (se hunde)
  int? _newId; // producto recién agregado: su línea entra con rebote y un resalte naranja que se apaga
  int _newTick = 0;

  Future<void> _deleteAll(BuildContext ctx) async {
    final ok = await showDialog<bool>(
      context: ctx,
      builder: (dctx) => AlertDialog(
        title: const Text('Eliminar venta'),
        content: const Text('¿Quitar todos los productos de esta venta y salir de ella?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(dctx, true), child: const Text('Eliminar todo')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() {
      _cart.clear();
      _client = null;
      _credit = null;
      _notesCtrl.clear();
    });
    _clientSearchCtrl.clear();
    await _clearDraft();
    _draftReady = true; // el borrador vuelve a guardarse con lo que arme después
    if (ctx.mounted) Navigator.of(ctx).pop();
  }

  /// Buscador dentro de la página del pedido: encuentra productos por nombre o código y los agrega sin volver al catálogo.
  Widget _cartSearchBox(BuildContext ctx, void Function(VoidCallback) setModal) {
    final cs = Theme.of(ctx).colorScheme;
    final q = _cartSearch.text.trim().toLowerCase();
    final results = q.isEmpty
        ? const <RoleProduct>[]
        : _products.where((p) => p.quantity > 0 && (p.name.toLowerCase().contains(q) || p.sku.toLowerCase().contains(q))).take(8).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(
        children: [
          Expanded(
            child: TextField(
              controller: _cartSearch,
              decoration: InputDecoration(
                labelText: 'Buscar producto para agregar',
                prefixIcon: const Icon(Icons.search_rounded),
                isDense: true,
                border: const OutlineInputBorder(),
                suffixIcon: q.isEmpty ? null : IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => setModal(() => _cartSearch.clear())),
              ),
              onChanged: (_) => setModal(() {}),
            ),
          ),
          const SizedBox(width: 8),
          IconButton.outlined(
            onPressed: () => _pasteWhatsAppOrder(onAgregado: () => setModal(() {})),
            icon: const Icon(Icons.content_paste_rounded),
            tooltip: 'Pegar pedido de WhatsApp',
            style: IconButton.styleFrom(visualDensity: VisualDensity.compact),
          ),
        ],
      ),
      if (q.isNotEmpty && results.isEmpty)
        Padding(padding: const EdgeInsets.only(top: 8), child: Text('No hay productos con existencia que coincidan.', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant))),
      for (final p in results)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          // al tocar el producto se agrega al pedido y la búsqueda se cierra; las cantidades se ajustan en la lista de abajo
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () async {
              FocusManager.instance.primaryFocus?.unfocus();
              if (_cart.containsKey(p.id)) {
                ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(content: Text('Ese producto ya está en el pedido: ajusta la cantidad en la lista de abajo.')));
                setModal(() => _cartSearch.clear());
                return;
              }
              setModal(() => _tapId = p.id); // la fila se hunde y se pinta de naranja
              await Future.delayed(const Duration(milliseconds: 220));
              _addToCart(p);
              if (!ctx.mounted) return;
              setModal(() {
                _tapId = null;
                _cartSearch.clear();
                _newId = p.id;
                _newTick++;
              });
              final tick = _newTick;
              Future.delayed(const Duration(milliseconds: 2000), () {
                if (ctx.mounted && _newTick == tick) setModal(() => _newId = null);
              });
            },
            child: AnimatedScale(
              scale: _tapId == p.id ? 0.94 : 1,
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOut,
              child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              decoration: BoxDecoration(color: _tapId == p.id ? cs.primary.withAlpha(60) : Colors.transparent, borderRadius: BorderRadius.circular(10)),
              child: Row(children: [
            _thumb(p, cs),
            const SizedBox(width: 8),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text.rich(TextSpan(children: [
                  TextSpan(text: p.sku, style: const TextStyle(fontWeight: FontWeight.w900)),
                  TextSpan(text: ' · ${p.name}'),
                ]), style: const TextStyle(fontSize: 12)),
                Text('\$${_fmt.format(p.price)}  ·  en el pedido: ${_cart[p.id]?.quantity ?? 0}', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600)),
              ]),
            ),
          ]),
          ),
          ),
          ),
        ),
      const SizedBox(height: 6),
    ]);
  }

  /// Foto pequeña del producto; al tocarla se abre la galería (si tiene fotos).
  Widget _thumb(RoleProduct p, ColorScheme cs) {
    final has = p.imageUrls.isNotEmpty;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: has ? () => showProductGallery(context, name: p.name, urls: p.imageUrls, subtitle: '\$${_fmt.format(p.price)}') : null,
      child: Container(
        width: 46,
        height: 46,
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(8), border: Border.all(color: cs.outlineVariant.withAlpha(120))),
        clipBehavior: Clip.antiAlias,
        child: has
            ? CachedPhoto(p.imageUrls.first, cacheWidth: 140, placeholder: (_) => const SizedBox.shrink(), error: (_) => Icon(Icons.image_not_supported_outlined, size: 20, color: cs.outline))
            : Icon(Icons.image_outlined, size: 20, color: cs.outline),
      ),
    );
  }

  Widget _productCard(RoleProduct p, ColorScheme cs) {
    final line = _cart[p.id];
    final out = p.quantity <= 0;
    final hasPhotos = p.imageUrls.isNotEmpty;
    return Container(
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: line != null ? cs.primary : cs.outlineVariant.withAlpha(100), width: line != null ? 2 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Foto: al tocarla se abre la galería para mostrársela al cliente
          InkWell(
            onTap: hasPhotos
                ? () => showProductGallery(context, name: p.name, urls: p.imageUrls, subtitle: '\$${_fmt.format(p.price)}')
                : null,
            child: SizedBox(
              height: 150,
              width: double.infinity,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  hasPhotos
                      ? Container(
                          color: Colors.white,
                          padding: const EdgeInsets.all(6),
                          child: CachedPhoto(
                            p.imageUrls.first,
                            cacheWidth: 500,
                            placeholder: (_) => Container(color: cs.surfaceContainerHighest, child: const Center(child: CircularProgressIndicator(strokeWidth: 2))),
                            error: (_) => _noPhoto(cs),
                          ),
                        )
                      : _noPhoto(cs),
                  if (p.imageUrls.length > 1)
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                        decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(10)),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          const Icon(Icons.photo_library_outlined, size: 13, color: Colors.white),
                          const SizedBox(width: 4),
                          Text('${p.imageUrls.length}', style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700)),
                        ]),
                      ),
                    ),
                  if (out)
                    Container(
                      color: Colors.black45,
                      alignment: Alignment.center,
                      child: const Text('AGOTADO', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, letterSpacing: 1)),
                    ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  height: 34,
                  child: Text(p.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5, height: 1.2)),
                ),
                const SizedBox(height: 2),
                Text(p.sku, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant)),
                Text('\$${_fmt.format(p.price)}${p.unitsPerBox > 1 ? ' / caja' : ''}',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: cs.primary)),
                Text(
                  '${RoleSession.role == 'vendedor' ? 'Disponible' : 'Existencia'}: ${fmtStockBoxes(p.quantity, p.unitsPerBox)}${p.reserved > 0 ? ' · apartado ${fmtStockBoxes(p.reserved, p.unitsPerBox)}' : ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: out ? cs.error : cs.onSurface),
                ),
              ],
            ),
          ),
          const Spacer(),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: line == null
                ? SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: out ? null : () => _addToCart(p),
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('Agregar'),
                      style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
                    ),
                  )
                : Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      IconButton.outlined(onPressed: () => _decrement(p), icon: const Icon(Icons.remove_rounded, size: 18), visualDensity: VisualDensity.compact),
                      _QtyField(value: line.quantity, max: _maxQty(p), onChanged: (n) => _setQty(p, n)),
                      IconButton.filled(onPressed: out || line.quantity >= _maxQty(p) ? null : () => _addToCart(p), icon: const Icon(Icons.add_rounded, size: 18), visualDensity: VisualDensity.compact),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _noPhoto(ColorScheme cs) => Container(
        color: cs.surfaceContainerHighest,
        alignment: Alignment.center,
        child: Icon(Icons.image_not_supported_outlined, size: 36, color: cs.onSurfaceVariant.withAlpha(140)),
      );

  void _selectClient(RoleClient c) {
    setState(() {
      _client = c;
      _credit = null;
      _panelOpen = true;
    });
    _clientSearchCtrl.text = c.name;
    _clientSearchFocus.unfocus();
    SupabaseService.getRoleClientCredit(c.id).then((r) {
      if (mounted && _client?.id == c.id) setState(() => _credit = r);
    }).catchError((_) {});
  }

  /// Si el cliente tiene algo que amerite ponerse en rojo el botón de "Detalle del crédito".
  bool get _creditWarn {
    final c = _credit;
    if (c == null) return false;
    final available = c.creditLimit == null ? null : c.creditLimit! - c.pending;
    return c.blocked || (available != null && available <= 0);
  }

  /// Contenido del popover de crédito (no empuja nada hacia abajo: vive en el menú del AppBar).
  List<PopupMenuEntry<Never>> _creditDetailMenuItems(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final c = _credit;
    if (_client == null) {
      return [const PopupMenuItem(enabled: false, child: Text('Elige un cliente primero'))];
    }
    if (c == null) {
      return [const PopupMenuItem(enabled: false, child: Text('Cargando crédito...'))];
    }
    final limit = c.creditLimit;
    final available = limit == null ? null : limit - c.pending;
    final money = NumberFormat('#,##0.00', 'es');
    Widget item(String label, String value, {Color? color}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(label, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
              const SizedBox(width: 14),
              Text(value, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: color)),
            ],
          ),
        );
    return [
      PopupMenuItem(
        enabled: false,
        child: SizedBox(
          width: 220,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              item('Límite de crédito', limit == null ? 'Sin definir' : '\$${money.format(limit)}'),
              item('Días de crédito', '${c.creditDays} días'),
              item('Pendiente por cobrar', '\$${money.format(c.pending)}'),
              if (available != null)
                item('Disponible', '\$${money.format(available < 0 ? 0 : available)}', color: available <= 0 ? cs.error : const Color(0xFF16A34A)),
              item('Pedidos pendientes', '${c.openInvoices}${c.maxOpenInvoices == null ? '' : ' / máx. ${c.maxOpenInvoices}'}'),
              if (c.overdueCount > 0)
                item('Facturas vencidas', '${c.overdueCount} · \$${money.format(c.overdueAmount)}', color: cs.error),
              if (c.blocked)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    '${c.reasons.join(' · ')}. Para aprobarlo a crédito Oficina debe autorizar una excepción o registrarse el pago.',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: cs.error),
                  ),
                ),
            ],
          ),
        ),
      ),
    ];
  }

  Widget _clientBar(ColorScheme cs) {
    final pending = _clients.where((c) => c.isPending).length;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: _client == null ? cs.surface : cs.primaryContainer.withAlpha(90),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _client == null ? cs.outline.withAlpha(90) : cs.primary.withAlpha(80)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Autocomplete<RoleClient>(
            textEditingController: _clientSearchCtrl,
            focusNode: _clientSearchFocus,
            displayStringForOption: (c) => c.name,
            optionsBuilder: (v) {
              final q = v.text.trim().toLowerCase();
              if (q.isEmpty) return const Iterable<RoleClient>.empty();
              return _clients.where((c) => !c.isPending && c.active && (textMatches(c.name, q) || rifMatches(c.rif, q)));
            },
            onSelected: _selectClient,
            fieldViewBuilder: (fctx, ctrl, focus, onSubmit) => TextField(
              controller: ctrl,
              focusNode: focus,
              enabled: !_loading,
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5, color: _client == null ? null : cs.primary),
              decoration: InputDecoration(
                isDense: true,
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                disabledBorder: InputBorder.none,
                prefixIcon: Icon(
                  _client == null ? Icons.search_rounded : Icons.person_outline_rounded,
                  color: _client == null ? cs.onSurfaceVariant : cs.primary,
                  size: 19,
                ),
                prefixIconConstraints: const BoxConstraints(minWidth: 32),
                hintText: 'Buscar cliente por nombre o RIF',
                suffixIcon: ctrl.text.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.clear_rounded, size: 18),
                        onPressed: () {
                          ctrl.clear();
                          if (_client != null) {
                            setState(() {
                              _client = null;
                              _credit = null;
                            });
                          }
                        },
                      ),
              ),
            ),
          ),
          if (pending > 0)
            Padding(
              padding: const EdgeInsets.only(left: 4, top: 2),
              child: Text(
                '$pending cliente${pending == 1 ? '' : 's'} tuyo${pending == 1 ? '' : 's'} esperando aprobación de Oficina (aún no se les puede pedir).',
                style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_creatingClient) {
      return RoleClientFormScreen(
        onClose: (saved) async {
          setState(() => _creatingClient = false);
          if (saved) {
            await _load();
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                content: Text('Cliente creado. Oficina debe aprobarlo antes de que puedas hacerle el pedido.')));
          }
        },
      );
    }
    final itemCount = _cart.values.fold(0, (s, l) => s + l.quantity);
    // al cambiar el buscador o un filtro, se vuelve a la página 1
    final sig = '$_category|$_marca|$_onlyStock|${_search.text}';
    if (sig != _filterSig) {
      _filterSig = sig;
      _page = 0;
      _gridTop();
      _saveFilters();
    }
    final all = _filtered;
    final page = PagerBar.clampPage(_page, all.length, _pageSize);
    final paged = all.skip(page * _pageSize).take(_pageSize).toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Nuevo pedido'),
        actions: [
          appBarMenu<Never>(
            context,
            icon: Icons.credit_card_outlined,
            label: 'Detalle del crédito',
            itemBuilder: _creditDetailMenuItems,
            onSelected: (_) {},
            tooltip: 'Detalle del crédito',
            iconColor: _creditWarn ? Theme.of(context).colorScheme.error : null,
          ),
          const SizedBox(width: 2),
          appBarAction(context, icon: Icons.person_add_alt_1_rounded, label: 'Cliente nuevo', onPressed: _loading ? null : () => setState(() => _creatingClient = true)),
          const SizedBox(width: 6),
        ],
      ),
      body: Column(
        children: [
          _clientBar(cs),
          _collapsiblePanel(cs),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : RefreshIndicator(
                  onRefresh: _load,
                  child: LayoutBuilder(builder: (context, c) {
                    // Catálogo: dos por fila en celular; más columnas si hay ancho.
                    final cols = c.maxWidth < 700 ? 2 : (c.maxWidth < 1100 ? 3 : 4);
                    return GridView.builder(
                      controller: _gridScroll,
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 90),
                      physics: const AlwaysScrollableScrollPhysics(),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: cols,
                        mainAxisSpacing: 12,
                        crossAxisSpacing: 12,
                        mainAxisExtent: 318,
                      ),
                      itemCount: paged.length,
                      itemBuilder: (context, i) => _productCard(paged[i], cs),
                    );
                  }),
                ),
          ),
          if (!_loading && all.isNotEmpty)
            PagerBar(
              total: all.length,
              pageSize: _pageSize,
              page: page,
              itemsLabel: 'Productos',
              sizes: const [10, 20, 50, 100],
              endInset: itemCount > 0 && MediaQuery.of(context).size.width < 700 ? 150 : 0,
              onPageSizeChanged: (v) {
                setState(() {
                  _pageSize = v;
                  _page = 0;
                });
                _gridTop();
                SharedPreferences.getInstance().then((p) => p.setInt(_pageSizeKey, v)).catchError((_) => false);
              },
              onPageChanged: (pg) {
                setState(() => _page = pg);
                _gridTop();
              },
            ),
        ],
      ),
      floatingActionButton: itemCount == 0
          ? null
          : FloatingActionButton.extended(
              onPressed: _openCartSheet,
              icon: const Icon(Icons.shopping_cart_rounded),
              label: Text('$itemCount · \$${_fmt.format(_total)}'),
            ),
    );
  }

  /// Lee un mensaje tipo WhatsApp (código + cantidad por línea), lo deja editar y arma el pedido.
  /// [onAgregado] se llama tras agregar los productos, para que la pantalla que invoca refresque su propio estado.
  Future<void> _pasteWhatsAppOrder({VoidCallback? onAgregado}) async {
    if (_client == null) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Primero elige el cliente del pedido.')));
      return;
    }
    String texto = '';
    try {
      final data = await Clipboard.getData('text/plain');
      texto = data?.text ?? '';
    } catch (_) {}
    if (!mounted) return;
    final controller = TextEditingController(text: texto);
    final confirmado = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Pegar pedido de WhatsApp'),
        content: SizedBox(
          width: 420,
          child: TextField(
            controller: controller,
            autofocus: texto.isEmpty,
            maxLines: 10,
            minLines: 6,
            decoration: const InputDecoration(
              hintText: 'RS-10W30 x2\nRS-10W40 1\n2 RS-15W40...',
              border: OutlineInputBorder(),
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Procesar')),
        ],
      ),
    );
    if (confirmado != true || !mounted) return;
    final matches = _matchWhatsAppLines(controller.text);
    if (matches.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No se encontró ningún código de producto en el texto pegado.')));
      return;
    }
    await _reviewWhatsAppMatches(matches, onAgregado: onAgregado);
  }

  /// Interpreta cada línea del texto pegado: busca un código (SKU) que exista en el catálogo
  /// y, aparte, un número en la misma línea para la cantidad (si no hay número, asume 1).
  List<_WaMatch> _matchWhatsAppLines(String texto) {
    final bySku = <String, RoleProduct>{for (final p in _products) p.sku.trim().toUpperCase(): p};
    final qtyToken = RegExp(r'^[xX*]?(\d{1,5})$');
    final results = <_WaMatch>[];
    for (final raw in texto.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      RoleProduct? product;
      int? qty;
      for (final t in line.split(RegExp(r'\s+'))) {
        final clean = t.replaceAll(RegExp(r'^[^A-Za-z0-9]+|[^A-Za-z0-9]+$'), '');
        if (clean.isEmpty) continue;
        final upper = clean.toUpperCase();
        if (product == null && bySku.containsKey(upper)) {
          product = bySku[upper];
          continue;
        }
        if (qty == null) {
          final m = qtyToken.firstMatch(clean);
          if (m != null) qty = int.tryParse(m.group(1)!);
        }
      }
      if (product != null) results.add(_WaMatch(raw: line, product: product, qty: qty ?? 1));
    }
    return results;
  }

  /// Lista los productos reconocidos (editables) antes de montarlos en el carrito.
  Future<void> _reviewWhatsAppMatches(List<_WaMatch> matches, {VoidCallback? onAgregado}) async {
    final confirmados = await showDialog<List<_WaMatch>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final cs = Theme.of(ctx).colorScheme;
          return AlertDialog(
            title: Text('${matches.length} producto${matches.length == 1 ? '' : 's'} reconocido${matches.length == 1 ? '' : 's'}'),
            content: SizedBox(
              width: 420,
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: matches.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (_, i) {
                  final m = matches[i];
                  final max = _maxQty(m.product!);
                  return CheckboxListTile(
                    value: m.incluir,
                    onChanged: (v) => setDialogState(() => m.incluir = v ?? false),
                    controlAffinity: ListTileControlAffinity.leading,
                    dense: true,
                    title: Text(m.product!.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text('${m.product!.sku} · disponible $max', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                    secondary: SizedBox(
                      width: 56,
                      child: TextFormField(
                        initialValue: '${m.qty}',
                        textAlign: TextAlign.center,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(isDense: true, contentPadding: EdgeInsets.symmetric(vertical: 8)),
                        onChanged: (v) => m.qty = int.tryParse(v) ?? m.qty,
                      ),
                    ),
                  );
                },
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, null), child: const Text('Cancelar')),
              FilledButton(onPressed: () => Navigator.pop(ctx, matches), child: const Text('Agregar al carrito')),
            ],
          );
        },
      ),
    );
    if (confirmados == null || !mounted) return;
    var agregados = 0;
    var ajustados = 0;
    setState(() {
      for (final m in confirmados) {
        if (!m.incluir || m.qty <= 0) continue;
        final max = _maxQty(m.product!);
        var qty = m.qty;
        if (qty > max) {
          qty = max;
          ajustados++;
        }
        if (qty <= 0) continue;
        _cart[m.product!.id] = _CartLine(m.product!, qty);
        agregados++;
      }
    });
    onAgregado?.call();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(agregados == 0
          ? 'No se agregó ningún producto.'
          : 'Se agregaron $agregados producto${agregados == 1 ? '' : 's'} al pedido'
              '${ajustados > 0 ? ' ($ajustados ajustado${ajustados == 1 ? '' : 's'} a la existencia disponible)' : ''}.'),
    ));
  }
}

/// Una línea del mensaje de WhatsApp ya interpretada: el producto que se reconoció y la cantidad pedida.
class _WaMatch {
  final String raw;
  final RoleProduct? product;
  int qty;
  bool incluir;
  _WaMatch({required this.raw, required this.product, required this.qty, this.incluir = true});
}

/// Cantidad que se puede escribir a mano (solo números enteros). Al terminar (Enter o al salir del campo) se limita
/// a la existencia; 0 o vacío quita el producto del pedido. Se mantiene sincronizada con los botones − y +.
class _QtyField extends StatefulWidget {
  final int value;
  final int max;
  final ValueChanged<int> onChanged;
  const _QtyField({super.key, required this.value, required this.max, required this.onChanged});

  @override
  State<_QtyField> createState() => _QtyFieldState();
}

class _QtyFieldState extends State<_QtyField> {
  late final TextEditingController _ctrl = TextEditingController(text: '${widget.value}');
  final FocusNode _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) _commit();
    });
  }

  @override
  void didUpdateWidget(covariant _QtyField old) {
    super.didUpdateWidget(old);
    // el valor cambió por los botones (o porque se limitó): se refleja en el campo si no se está escribiendo
    if (!_focus.hasFocus && _ctrl.text != '${widget.value}') _ctrl.text = '${widget.value}';
  }

  void _commit() {
    final n = int.tryParse(_ctrl.text.trim()) ?? 0;
    final fixed = n > widget.max ? widget.max : n;
    _ctrl.text = '${fixed < 0 ? 0 : fixed}';
    widget.onChanged(n);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 54,
      child: TextField(
        controller: _ctrl,
        focusNode: _focus,
        textAlign: TextAlign.center,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
        style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
        decoration: const InputDecoration(isDense: true, contentPadding: EdgeInsets.symmetric(vertical: 6), border: InputBorder.none),
        onTap: () => _ctrl.selection = TextSelection(baseOffset: 0, extentOffset: _ctrl.text.length),
        onSubmitted: (_) => _commit(),
      ),
    );
  }
}
