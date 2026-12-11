import '../widgets/days_arrows.dart';
import '../services/role_session.dart';
import '../utils/safe_pick.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import '../widgets/client_credit_card.dart' show unremittedMoneyLines, creditSummaryText, creditBlockedLines;
import '../widgets/approve_code_dialog.dart';
import '../widgets/price_list_picker.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;
import '../models/role_pedido.dart';
import '../models/role_product.dart';
import '../models/role_ruta.dart' show fmtKg;
import '../providers/currency_provider.dart';
import '../services/supabase_service.dart';
import '../widgets/client_favor.dart';
import '../widgets/qty_field.dart';
import '../utils/format_utils.dart';

/// Oficina edita un pedido ya creado: agregar/quitar artículos, cambiar
/// cantidades, aplicar un descuento, cambiar el cliente, o eliminarlo
/// por completo. Solo disponible mientras el pedido no haya salido a
/// ruta (nuevo/aprobado/listo_despacho).
class OficinaEditPedidoScreen extends StatefulWidget {
  final RolePedido pedido;

  /// Panel completo: ofrece "Guardar y aprobar" (sigue con la revisión y el
  /// envío a Almacén).
  final bool allowSendToAlmacen;
  const OficinaEditPedidoScreen({super.key, required this.pedido, this.allowSendToAlmacen = false});

  @override
  State<OficinaEditPedidoScreen> createState() => _OficinaEditPedidoScreenState();
}

class _CartLine {
  final RoleProduct product;
  int quantity;
  double unitPrice;
  _CartLine(this.product, this.quantity, {double? unitPrice}) : unitPrice = unitPrice ?? product.price;
  double get subtotal => (unitPrice * quantity * 100).round() / 100;
  /// Peso de la línea: la cantidad va en cajas (o unidades si no hay caja) y el peso del producto es el de esa misma unidad.
  double get weightKg => quantity * (product.weightKg ?? 0);
}

class _OficinaEditPedidoScreenState extends State<OficinaEditPedidoScreen> {
  String _err(Object e) => e is PostgrestException ? 'Error: ${e.message}' : 'Error: $e';

  List<RoleProduct> _products = [];
  List<RoleClient> _clients = [];
  bool _loading = true;
  bool _saving = false;
  String? _loadError;
  final _search = TextEditingController();
  final Map<int, _CartLine> _cart = {};

  final _clientNameCtrl = TextEditingController();
  final _clientRifCtrl = TextEditingController();
  final _clientPhoneCtrl = TextEditingController();
  final _discountCtrl = TextEditingController(text: '0');
  double _originalDiscount = 0; // el que ya tenía guardado el pedido, para saber si cambió y hace falta código
  RoleClient? _selectedClient;
  String _priceList = 'mayor1';
  Map<int, Map<String, double?>> _tiers = {};

  /// Lo que verá quien autoriza el cambio de lista: vendedor, cliente, artículos con su precio en la lista nueva y el total antes y después.
  Map<String, String> _describirLista(String list, Map<int, Map<String, double?>> tiers) {
    double antes = 0, despues = 0;
    final lineas = <String>[];
    for (final l in _cart.values) {
      final nuevo = tierPrice(list, l.product.price, tiers[l.product.id]);
      antes += l.unitPrice * l.quantity;
      despues += nuevo * l.quantity;
      if (lineas.length < 14) lineas.add('${l.quantity} × ${l.product.name} · \$${nuevo.toStringAsFixed(2)} c/u');
    }
    if (_cart.length > 14) lineas.add('… y ${_cart.length - 14} más');
    final dif = despues - antes;
    return {
      'seller': widget.pedido.sellerName ?? '',
      'client': _clientNameCtrl.text.trim(),
      'items': lineas.join('\n'),
      'amount': '\$${despues.toStringAsFixed(2)} (antes \$${antes.toStringAsFixed(2)}, ${dif <= 0 ? 'baja' : 'sube'} \$${dif.abs().toStringAsFixed(2)})',
    };
  }

  void _setPriceList(String list, Map<int, Map<String, double?>> tiers) => setState(() {
        _priceList = list;
        _tiers = tiers;
        for (final l in _cart.values) {
          l.unitPrice = tierPrice(list, l.product.price, tiers[l.product.id]);
        }
      });

  // Existencias y demanda de otros pedidos nuevos (para repartir lo que hay).
  Map<int, ({int qty, int pedidos})> _demand = {};

  // Crédito del cliente (límite, pendiente, vencidas) para decidir al aprobar.
  RoleClientCredit? _credit;
  double _creditTotal = -1; // total / tipo con los que se calculó el crédito (para refrescar)
  bool _creditWasCredit = true;
  Timer? _creditDebounce;

  // Condiciones de pago del pedido (Crédito por defecto).
  bool _isCredit = true;
  /// La condición de pago (contado / crédito, días, método, comprobante) solo se cambia si Oficina la toca: si no, se conserva tal como la dejó el vendedor.
  bool _paymentTouched = false;
  bool _hadSavedTerms = false; // el pedido ya traía una condición de pago elegida (por el vendedor o guardada antes): no se pisa
  bool _creditDefaultApplied = false; // para no forzar Contado más de una vez si el cliente luego lo cambia a mano
  Map<String, dynamic>? _claim; // comprobante de pago que envió el vendedor (solo lo ve el administrador)
  bool _claimBusy = false;
  final _daysCtrl = TextEditingController(text: '30');

  /// Más de 30 días de crédito: solo un administrador puede ampliarlo.
  bool get _daysOver => _isCredit && RoleSession.active && RoleSession.role != 'admin' && (int.tryParse(_daysCtrl.text.trim()) ?? 0) > 30;
  String? _method;
  String? _receiptUrl;
  bool _uploadingReceipt = false;

  static final _fmt = NumberFormat('#,##0.00', 'es');
  static final _fmtPrice = NumberFormat('#,##0.00##', 'es');

  /// Precio unitario: con los decimales que tenga (hasta 4); si son solo centavos, con 2. Así precio × cantidad cuadra con el subtotal.
  static String _price(double v) {
    final r = (v * 100).roundToDouble() / 100;
    return (v - r).abs() < 0.00005 ? _fmt.format(v) : _fmtPrice.format(v);
  }

  final _searchFocus = FocusNode();
  final Map<int, FocusNode> _qtyFocus = {};
  final Map<int, GlobalKey> _resKeys = {};
  bool _showAll = false; // Enter (o ↓) con el buscador vacío despliega todos los productos
  int _hi = 0; // resultado resaltado en el buscador (flechas arriba/abajo, Enter lo agrega)

  FocusNode _qtyNode(int id) => _qtyFocus.putIfAbsent(id, FocusNode.new);

  /// Flechas ↑ ↓ / Esc del buscador: se atienden a nivel de teclado mientras el buscador tiene el cursor.
  bool _onSearchKey(KeyEvent event) {
    if (!mounted) return false;
    final fe = FocusManager.instance.primaryFocus?.context?.findAncestorStateOfType<EditableTextState>() != null;
    if (!(_searchFocus.hasFocus || ((_showAll || _search.text.trim().isNotEmpty) && !fe))) return false;
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    final k = event.logicalKey;
    if (k == LogicalKeyboardKey.escape && (_showAll || _search.text.isNotEmpty)) {
      setState(() { _showAll = false; _search.clear(); _hi = 0; });
      return true;
    }
    if (_searchResults.isEmpty && _search.text.trim().isEmpty && k == LogicalKeyboardKey.arrowDown) {
      setState(() { _showAll = true; _hi = 0; });
      return true;
    }
    if (_searchResults.isEmpty) return false;
    if ((k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter) && !_searchFocus.hasFocus) {
      _addHighlighted();
      return true;
    }
    if (k == LogicalKeyboardKey.arrowDown) {
      _moveHighlight(1);
      return true;
    }
    if (k == LogicalKeyboardKey.arrowUp) {
      _moveHighlight(-1);
      return true;
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onSearchKey);
    _clientNameCtrl.text = widget.pedido.clientName ?? '';
    _clientRifCtrl.text = widget.pedido.clientRif ?? '';
    SupabaseService.canEditClientCredit().then((v) {
      if (mounted) setState(() => _canEditCredit = v);
    });
    _load();
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onSearchKey);
    _creditDebounce?.cancel();
    _search.dispose();
    _searchFocus.dispose();
    for (final n in _qtyFocus.values) {
      n.dispose();
    }
    _clientNameCtrl.dispose();
    _clientRifCtrl.dispose();
    _clientPhoneCtrl.dispose();
    _discountCtrl.dispose();
    _daysCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      // Las cinco consultas salen a la vez (antes una detrás de otra: ~2 s solo en espera).
      Future<Map<int, ({int qty, int pedidos})>> demandOrEmpty() async {
        try {
          return await SupabaseService.getRolePedidoDemand(widget.pedido.id);
        } catch (_) {
          return {};
        }
      }

      final (products, allClients, items, demand, terms) = await (
        SupabaseService.getRoleProducts(),
        SupabaseService.getRoleClients(),
        SupabaseService.getRolePedidoItems(widget.pedido.id),
        demandOrEmpty(),
        SupabaseService.getRolePedidoTerms(widget.pedido.id),
      ).wait;
      {
        try {
          final claims = await SupabaseService.getPedidoPayClaims();
          final cl = claims[widget.pedido.id];
          if (cl != null && cl['status'] == 'pendiente') _claim = cl;
        } catch (_) {}
      }
      final clients = allClients.where((c) => !c.isPending && c.active).toList();
      if (!mounted) return;
      setState(() {
        _demand = demand;
        if (terms != null) {
          _hadSavedTerms = true;
          _isCredit = terms.paymentType != 'contado';
          _daysCtrl.text = '${terms.creditDays ?? 30}';
          _method = terms.paymentMethod;
          _receiptUrl = terms.receiptUrl;
          _originalDiscount = terms.discountAmount;
          if (terms.discountAmount > 0) {
            _discountCtrl.text = terms.discountAmount == terms.discountAmount.roundToDouble()
                ? terms.discountAmount.toStringAsFixed(0)
                : terms.discountAmount.toStringAsFixed(2);
          }
        }
        _products = products;
        _clients = clients;
        for (final it in items) {
          final match = products.where((p) => p.id == it.productId).toList();
          final product = match.isNotEmpty
              ? match.first
              : RoleProduct(
                  id: it.productId ?? 0, name: it.productName, sku: it.productSku,
                  price: 0, quantity: 0, category: '', marca: '');
          _cart[product.id] = _CartLine(product, it.quantity, unitPrice: it.unitPrice > 0 ? it.unitPrice : null);
        }
        final rifMatch = _clients.where((c) => c.rif == widget.pedido.clientRif).toList();
        if (rifMatch.isNotEmpty) _selectedClient = rifMatch.first;
        _loadCredit();
        // Teléfono: el actual de la ficha del cliente (si se actualizó y se
        // aprobó) o, si no, el que traía el pedido.
        final phone = _selectedClient?.phone ?? widget.pedido.clientPhone;
        if (phone != null && phone.isNotEmpty && _clientPhoneCtrl.text.isEmpty) _clientPhoneCtrl.text = phone;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = '$e';
        _loading = false;
      });
    }
  }

  /// Resultados del buscador: solo aparecen mientras se escribe, y solo
  /// productos que todavía no están en el pedido (con el catálogo
  /// pudiendo tener cientos de artículos, listarlos todos de entrada no
  /// es manejable).
  List<RoleProduct> get _searchResults {
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty && !_showAll) return const [];
    return _products
        .where((p) => !_cart.containsKey(p.id))
        .where((p) => q.isEmpty || p.name.toLowerCase().contains(q) || p.sku.toLowerCase().contains(q))
        .take(q.isEmpty ? 100 : 20)
        .toList();
  }

  void _addToCart(RoleProduct p, {bool focusQty = false}) {
    setState(() {
      _cart.update(p.id, (line) => line..quantity += 1, ifAbsent: () => _CartLine(p, 1, unitPrice: tierPrice(_priceList, p.price, _tiers[p.id])));
      _search.clear();
      _hi = 0;
      _showAll = false;
    });
    // desde el buscador: el cursor pasa a la cantidad de ese artículo para escribirla de una vez
    if (focusQty) {
      Future<void>.delayed(const Duration(milliseconds: 80), () {
        if (mounted) _qtyNode(p.id).requestFocus();
      });
    }
  }

  void _addHighlighted() {
    final res = _searchResults;
    if (res.isEmpty) return;
    _addToCart(res[_hi.clamp(0, res.length - 1)], focusQty: true);
  }

  void _moveHighlight(int d) {
    final res = _searchResults;
    if (res.isEmpty) return;
    setState(() => _hi = (_hi.clamp(0, res.length - 1) + d).clamp(0, res.length - 1));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _resKeys[res[_hi.clamp(0, res.length - 1)].id]?.currentContext;
      if (ctx != null) Scrollable.ensureVisible(ctx, duration: const Duration(milliseconds: 90), alignment: 0.5);
    });
  }

  void _removeFromCart(int productId) {
    setState(() => _cart.remove(productId));
  }

  Future<void> _editPrice(_CartLine line) async {
    var t = line.unitPrice.toStringAsFixed(4);
    while (t.endsWith('0') && t.length - t.indexOf('.') > 3) {
      t = t.substring(0, t.length - 1);
    }
    final ctrl = TextEditingController(text: t);
    final value = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(line.product.name, maxLines: 2, overflow: TextOverflow.ellipsis),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Precio unitario (\$)', border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, double.tryParse(ctrl.text.trim().replaceAll(',', '.'))),
            child: const Text('Guardar'),
          ),
        ],
      ),
    );
    if (value != null && value >= 0) {
      setState(() => line.unitPrice = value);
    }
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

  double get _subtotal => _cart.values.fold(0, (s, l) => s + l.subtotal);
  double get _weight => _cart.values.fold(0, (s, l) => s + l.weightKg);
  int get _noWeightLines => _cart.values.where((l) => (l.product.weightKg ?? 0) <= 0).length;
  double get _discount => double.tryParse(_discountCtrl.text.trim()) ?? 0;
  double get _total => (_subtotal - _discount).clamp(0, double.infinity);

  Future<void> _loadCredit() async {
    final id = _selectedClient?.id;
    if (id == null) {
      if (mounted) setState(() => _credit = null);
      return;
    }
    try {
      _creditTotal = _total;
      _creditWasCredit = _isCredit;
      // siempre como si fuera a crédito: así se sabe si el cliente tiene restricción aunque el pedido sea de contado
      final r = await SupabaseService.getRoleClientCredit(id, total: _total, isCredit: true);
      // si la consulta no trae datos, se conserva lo último que se mostró (así la tarjeta no parpadea)
      if (mounted && r != null) {
        setState(() {
          _credit = r;
          // cliente con restricción de crédito y nadie eligió todavía la condición de pago (ni el
          // vendedor ni Oficina): se deja Contado puesto por defecto, para no tener que cambiarlo a mano.
          if (r.blocked && !_hadSavedTerms && !_paymentTouched && !_creditDefaultApplied) {
            _isCredit = false;
            _creditDefaultApplied = true;
          }
        });
      }
    } catch (_) {}
  }

  /// El crédito bloquea la aprobación: a crédito, no se aprueba si el pedido
  /// supera el crédito disponible o si el cliente tiene facturas vencidas.
  /// (Se destraba subiendo el límite, bajando el pedido o pasándolo a contado.)
  String? get _creditBlockReason {
    final c = _credit;
    if (c == null || !c.blocked) return null;
    return c.reasons.join(' · ');
  }

  bool _canEditCredit = false; // solo el administrador o Cobranza cambia el límite y los días de crédito (Oficina no)

  /// Con restricción de crédito el pedido solo pasa con una excepción: motivo obligatorio (compromiso de pago, autorización…) y código OTP de un autorizador.
  Future<void> _approveWithOtp() async {
    final c = _credit;
    final note = _isCredit ? 'Crédito autorizado con código' : 'Contado autorizado con código';
    final approvers = await SupabaseService.getPedidoApprovers();
    String? codeId;
    if (approvers.isNotEmpty) {
      if (!mounted) return;
      final amount = '\$${_fmt.format(_total)}';
      codeId = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => ApproveCodeDialog(
          isPedido: true,
          approvers: approvers,
          payload: {'kind': 'pedido_credito', 'ref': widget.pedido.id},
          summary: {
            'what': 'Pedido #${widget.pedido.id}',
            'client': _clientNameCtrl.text.trim(),
            'amount': amount,
            'held': c == null ? '' : '\$${_fmt.format(c.inTransit + c.porConfirmar)} (tránsito \$${_fmt.format(c.inTransit)} · por confirmar \$${_fmt.format(c.porConfirmar)})',
            'reason': c == null ? '' : c.reasons.join(' · '),
            'note': note,
          },
          headline: 'Pedido #${widget.pedido.id} · ${_clientNameCtrl.text.trim()}\n$amount · ${_isCredit ? 'a crédito' : 'de contado'} a cliente con restricción de crédito',
        ),
      );
      if (codeId == null) return; // canceló
    }
    await _save(send: true, override: true, overrideNote: note, codeId: codeId);
  }

  /// Pide el motivo de la excepción de crédito (obligatorio). Devuelve null si se cancela.
  Future<String?> _askExceptionNote() async {
    final ctrl = TextEditingController();
    final note = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Aprobar con excepción de crédito'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_creditBlockReason ?? '', style: TextStyle(color: Theme.of(ctx).colorScheme.error, fontWeight: FontWeight.w700, fontSize: 13)),
                const SizedBox(height: 12),
                TextField(
                  controller: ctrl,
                  autofocus: true,
                  maxLines: 3,
                  onChanged: (_) => setD(() {}),
                  decoration: const InputDecoration(
                    labelText: 'Motivo de la excepción (obligatorio)',
                    hintText: 'Ej: compromiso de pago del cliente para el viernes, autorizado por gerencia',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                const Text('Después se pedirá el código de autorización (OTP) y el motivo quedará guardado en el pedido.', style: TextStyle(fontSize: 12)),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
            FilledButton(onPressed: ctrl.text.trim().length < 5 ? null : () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Continuar')),
          ],
        ),
      ),
    );
    return note;
  }

  /// (Ya no se usa: la excepción manual sin código se quitó.)
  Future<void> _approveWithException() async {
    final ctrl = TextEditingController();
    final note = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Aprobar con excepción de crédito'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_creditBlockReason ?? '', style: TextStyle(color: Theme.of(ctx).colorScheme.error, fontWeight: FontWeight.w700, fontSize: 13)),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                autofocus: true,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Motivo de la excepción (obligatorio)',
                  hintText: 'Ej: el cliente paga mañana, confirmado con el vendedor',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Aprobar con excepción')),
        ],
      ),
    );
    if (note == null) return;
    if (note.isEmpty) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Escribe el motivo de la excepción.')));
      return;
    }
    await _save(send: true, override: true, overrideNote: note);
  }

  Future<void> _editCreditLimit() async {
    final c = _selectedClient;
    if (c == null) return;
    final ctrl = TextEditingController(text: _credit?.creditLimit?.toStringAsFixed(2) ?? '');
    final daysCtrl = TextEditingController(text: '${_credit?.creditDays ?? 30}');
    final value = await showDialog<({double? limit, int? days})>(
      context: context,
      builder: (ctx) {
        void done() => Navigator.pop(ctx, (limit: double.tryParse(ctrl.text.trim().replaceAll(',', '.')), days: int.tryParse(daysCtrl.text.trim())));
        return AlertDialog(
          title: Text('Crédito de ${c.name}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: ctrl,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Límite de crédito', prefixText: '\$ ', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: daysCtrl,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: 'Días de crédito',
                  border: const OutlineInputBorder(),
                  suffixIcon: DaysArrows(controller: daysCtrl, max: (RoleSession.role == 'admin' || !RoleSession.active) ? 365 : 30),
                  suffixIconConstraints: DaysArrows.constraints,
                ),
                onSubmitted: (_) => done(),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
            FilledButton(onPressed: done, child: const Text('Guardar')),
          ],
        );
      },
    );
    if (value == null || !mounted) return;
    try {
      await SupabaseService.updateRoleClient(
        id: c.id,
        name: c.name,
        rif: c.rif,
        phone: c.phone,
        email: c.email,
        contact: c.contactName,
        address: c.address,
        lat: c.lat,
        lng: c.lng,
        creditLimit: value.limit,
        creditDays: value.days,
        sellerId: c.sellerId,
        zoneId: c.zoneId,
      );
      final idx = _clients.indexWhere((x) => x.id == c.id);
      final updated = RoleClient(
        id: c.id, name: c.name, rif: c.rif, phone: c.phone, address: c.address, creditLimit: value.limit, creditDays: value.days ?? c.creditDays,
        contactName: c.contactName, email: c.email, lat: c.lat, lng: c.lng,
        sellerId: c.sellerId, sellerName: c.sellerName, status: c.status, active: c.active, photoUrl: c.photoUrl,
        zoneId: c.zoneId, zoneName: c.zoneName, createdAt: c.createdAt,
      );
      setState(() {
        if (idx >= 0) _clients[idx] = updated;
        _selectedClient = updated;
      });
      await _loadCredit();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo guardar el límite: $e')));
    }
  }

  Widget _creditPanel(ColorScheme cs) {
    final c = _credit;
    if (c == null) return const SizedBox.shrink();
    final limit = c.creditLimit;
    final available = limit == null ? null : limit - c.pending;
    final warn = _isCredit && c.blocked;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: (warn ? cs.error : cs.primary).withAlpha(18),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: (warn ? cs.error : cs.outlineVariant).withAlpha(120)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(child: Text('Crédito del cliente', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13))),
              if (_canEditCredit)
                TextButton.icon(
                  onPressed: _editCreditLimit,
                  icon: const Icon(Icons.edit_outlined, size: 16),
                  label: const Text('Editar crédito'),
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                ),
            ],
          ),
          const SizedBox(height: 4),
          creditSummaryText(context, c),
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              'Facturas pendientes: ${c.openInvoices}${c.maxOpenInvoices == null ? '' : ' (máximo ${c.maxOpenInvoices})'}'
              '${c.overdueCount > 0 ? ' · vencidas: ${c.overdueCount} por \$${_fmt.format(c.overdueAmount)}' : ''}',
              style: const TextStyle(fontSize: 12.5),
            ),
          ),
          ...unremittedMoneyLines(context, c, isCredit: _isCredit, orderTotal: _total),
          ...creditBlockedLines(context, c, isCredit: _isCredit),
        ],
      ),
    );
  }

  void _applyClient(RoleClient? c) {
    setState(() {
      _selectedClient = c;
      if (c != null) {
        _clientNameCtrl.text = c.name;
        _clientRifCtrl.text = c.rif ?? '';
        _clientPhoneCtrl.text = c.phone ?? '';
      }
    });
    _loadCredit();
  }

  /// Oficina (no Administración) aplicando o cambiando un descuento: pide el código OTP de un autorizador
  /// (Administración o Cobranza, configurados en Configuración > Seguridad). Si no hay autorizadores
  /// configurados, no hace falta código (igual que el resto de autorizaciones de la app).
  Future<({bool ok, String? codeId})> _authorizeDiscount(double amount) async {
    try {
      final approvers = await SupabaseService.getDescuentoApprovers();
      if (approvers.isEmpty) return (ok: true, codeId: null);
      if (!mounted) return (ok: false, codeId: null);
      final id = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => ApproveCodeDialog(
          isPedido: true,
          approvers: approvers,
          payload: {'kind': 'descuento', 'ref': widget.pedido.id},
          summary: {
            'what': 'Pedido #${widget.pedido.id}',
            'client': _clientNameCtrl.text.trim(),
            'amount': '\$${amount.toStringAsFixed(2)}',
            'reason': 'Descuento aplicado por Oficina',
          },
          headline: 'Pedido #${widget.pedido.id} · ${_clientNameCtrl.text.trim()}\nDescuento de \$${amount.toStringAsFixed(2)}',
        ),
      );
      return (ok: id != null, codeId: id);
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo pedir la autorización del descuento. Intenta de nuevo.')));
      return (ok: false, codeId: null);
    }
  }

  Future<void> _save({bool send = false, bool override = false, String? overrideNote, String? codeId}) async {
    if (_daysOver) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Solo hasta 30 días de crédito. Un administrador puede ampliarlo.')));
      return;
    }
    if (_cart.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Agrega al menos un artículo.')));
      return;
    }
    if (_clientNameCtrl.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('El cliente necesita un nombre.')));
      return;
    }
    setState(() => _saving = true);
    try {
      String? discountCodeId;
      if (RoleSession.role == 'oficina' && _discount > 0 && _discount != _originalDiscount) {
        final auth = await _authorizeDiscount(_discount);
        if (!auth.ok) {
          if (mounted) setState(() => _saving = false);
          return;
        }
        discountCodeId = auth.codeId;
      }
      final items = _cart.values.map((l) => {
        'product_id': l.product.id,
        'product_name': l.product.name,
        'product_sku': l.product.sku,
        'quantity': l.quantity,
        'unit_price': l.unitPrice,
      }).toList();
      await SupabaseService.updateRolePedido(
        pedidoId: widget.pedido.id,
        clientId: _selectedClient?.id,
        clientName: _clientNameCtrl.text.trim(),
        clientRif: _clientRifCtrl.text.trim().isEmpty ? null : _clientRifCtrl.text.trim(),
        clientPhone: _clientPhoneCtrl.text.trim().isEmpty ? null : _clientPhoneCtrl.text.trim(),
        discount: _discount,
        discountCodeId: discountCodeId,
        items: items,
        paymentType: !_paymentTouched ? null : (_isCredit ? 'credito' : 'contado'),
        creditDays: !_paymentTouched || !_isCredit ? null : (int.tryParse(_daysCtrl.text.trim()) ?? 30),
        paymentMethod: !_paymentTouched || _isCredit ? null : _method,
        receiptUrl: !_paymentTouched || _isCredit ? null : _receiptUrl,
      );
      if (send) {
        // Aprobar y enviar a Almacén directamente: esta misma pantalla ya
        // trae existencias, crédito, descuento y condiciones de pago.
        await SupabaseService.approveRolePedido(
          pedidoId: widget.pedido.id,
          clientId: _selectedClient?.id,
          clientName: _clientNameCtrl.text.trim(),
          clientRif: _clientRifCtrl.text.trim().isEmpty ? null : _clientRifCtrl.text.trim(),
          clientPhone: _clientPhoneCtrl.text.trim().isEmpty ? null : _clientPhoneCtrl.text.trim(),
          clientAddress: _selectedClient?.address,
          creditLimit: _selectedClient?.creditLimit,
          override: override,
          overrideNote: overrideNote,
          codeId: codeId,
        );
      }
      if (!mounted) return;
      if (send) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Pedido aprobado y enviado a Almacén.')));
      }
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Una línea pide más de lo que hay en existencia (el pedido va en cajas
  /// si el producto trae caja).
  bool _lineOver(_CartLine l) {
    if (!_products.any((p) => p.id == l.product.id)) return false; // fuera del catálogo activo
    final box = l.product.unitsPerBox > 1 ? l.product.unitsPerBox : 1;
    // lo disponible es la existencia menos lo que ya tienen apartado los demás pedidos sin facturar
    final apartado = (_demand[l.product.id]?.qty ?? 0) * box;
    return l.quantity * box > l.product.quantity - apartado;
  }

  bool get _anyOver => _cart.values.any(_lineOver);

  Widget _stockInfo(_CartLine l, ColorScheme cs) {
    final p = l.product;
    if (!_products.any((x) => x.id == p.id)) return const SizedBox.shrink();
    final box = p.unitsPerBox > 1 ? p.unitsPerBox : 1;
    final other = _demand[p.id];
    final over = _lineOver(l);
    final unit = box > 1 ? 'caja${(other?.qty ?? 0) == 1 ? '' : 's'}' : 'u';
    final txt = StringBuffer('Existencia: ${fmtStockBoxes(p.quantity, box)}');
    if (other != null) {
      final disp = (p.quantity - other.qty * box).clamp(0, p.quantity);
      txt.write(' · apartado en otros pedidos: ${other.qty} $unit (${other.pedidos} pedido${other.pedidos == 1 ? '' : 's'}) · disponible: ${fmtStockBoxes(disp, box)}');
    }
    if (over) txt.write(' · ¡excede lo disponible!');
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Text(txt.toString(),
          style: TextStyle(fontSize: 11.5, fontWeight: over ? FontWeight.w800 : FontWeight.w500, color: over ? cs.error : cs.onSurfaceVariant)),
    );
  }

  Future<void> _pickReceipt(ImageSource source) async {
    final file = await pickImageSafe(source: source, imageQuality: 70, maxWidth: 1600);
    if (file == null) return;
    setState(() => _uploadingReceipt = true);
    final url = await SupabaseService.uploadPedidoReceipt(file);
    if (!mounted) return;
    setState(() {
      _uploadingReceipt = false;
      if (url != null) {
        _receiptUrl = url;
        _paymentTouched = true;
      }
    });
    if (url == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo subir el comprobante.')));
    }
  }

  Widget _paymentSection(ColorScheme cs) {
    final methods = context.read<CurrencyProvider>().paymentMethods;
    // Todo en una línea (se acomoda en varias solo si no cabe): tipo de pago,
    // días o método + comprobante, y el descuento.
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withAlpha(70),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: cs.outlineVariant.withAlpha(100)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(
        spacing: 14,
        runSpacing: 10,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          const Text('Pago', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: true, label: Text('Crédito'), icon: Icon(Icons.schedule_rounded, size: 16)),
              ButtonSegment(value: false, label: Text('Contado'), icon: Icon(Icons.payments_outlined, size: 16)),
            ],
            selected: {_isCredit},
            onSelectionChanged: (s) => setState(() {
              _isCredit = s.first;
              _paymentTouched = true;
            }),
          ),
          if (_isCredit)
            SizedBox(
              width: 160,
              child: TextField(
                controller: _daysCtrl,
                keyboardType: TextInputType.number,
                onChanged: (_) => setState(() => _paymentTouched = true),
                decoration: InputDecoration(
                  labelText: 'Días de crédito',
                  isDense: true,
                  border: const OutlineInputBorder(),
                  errorText: _daysOver ? 'Solo hasta 30 días' : null,
                  suffixIcon: DaysArrows(controller: _daysCtrl, max: (RoleSession.role == 'admin' || !RoleSession.active) ? 365 : 30, onChanged: () => setState(() => _paymentTouched = true)),
                  suffixIconConstraints: DaysArrows.constraints,
                ),
              ),
            )
          else ...[
            SizedBox(
              width: 200,
              child: DropdownButtonFormField<String>(
                value: methods.contains(_method) ? _method : null,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Método de pago', isDense: true, border: OutlineInputBorder()),
                items: [for (final m in methods) DropdownMenuItem(value: m, child: Text(m))],
                onChanged: (v) => setState(() {
                  _method = v;
                  _paymentTouched = true;
                }),
              ),
            ),
            if ((_receiptUrl ?? '').isNotEmpty)
              InkWell(
                onTap: () => showDialog(
                  context: context,
                  builder: (_) => Dialog(child: InteractiveViewer(child: Image.network(_receiptUrl!))),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image.network(_receiptUrl!, height: 40, width: 40, fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => const Icon(Icons.receipt_long_outlined)),
                ),
              ),
            if (_canEditCredit) // solo Cobranza (o el administrador) agrega comprobantes; Oficina solo los ve
            OutlinedButton.icon(
              onPressed: _uploadingReceipt ? null : () => _pickReceipt(ImageSource.gallery),
              icon: _uploadingReceipt
                  ? const SizedBox(height: 16, width: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.attach_file_rounded, size: 18),
              label: Text((_receiptUrl ?? '').isEmpty ? 'Comprobante' : 'Cambiar'),
            ),
            if (_canEditCredit)
            OutlinedButton.icon(
              onPressed: _uploadingReceipt ? null : () => _pickReceipt(ImageSource.camera),
              icon: const Icon(Icons.photo_camera_outlined, size: 18),
              label: const Text('Foto'),
            ),
          ],
          PriceListPicker(value: _priceList, what: 'Pedido #${widget.pedido.id}', onChanged: _setPriceList, describe: _describirLista, productIds: () => _cart.values.map((l) => l.product.id)),
          SizedBox(
            width: 150,
            child: TextField(
              controller: _discountCtrl,
              onChanged: (_) => setState(() {}),
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Descuento (\$)', isDense: true, border: OutlineInputBorder()),
            ),
          ),
        ],
      ),
      if (_claim != null && _claim!['status'] == 'pendiente') _claimBox(cs),
      ]),
    );
  }

  /// Comprobante que envió el vendedor (por aprobar): se ve aquí, en la condición de pago, y se aprueba o se rechaza desde aquí.
  Widget _claimBox(ColorScheme cs) {
    final c = _claim!;
    final url = (c['url'] ?? '') as String;
    final by = (c['by_name'] ?? '') as String;
    final method = (c['method'] ?? '') as String;
    const amber = Color(0xFFB45309);
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: amber.withAlpha(22), borderRadius: BorderRadius.circular(10), border: Border.all(color: amber.withAlpha(90))),
      child: Row(children: [
        if (url.isNotEmpty)
          InkWell(
            onTap: () => showDialog<void>(context: context, builder: (_) => Dialog(child: InteractiveViewer(child: Image.network(url)))),
            child: ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.network(url, height: 46, width: 46, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.receipt_long_outlined))),
          ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Comprobante enviado · por aprobar', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13, color: amber)),
            Text('$method${by.isEmpty ? '' : ' · enviado por $by'}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
          ]),
        ),
        if (RoleSession.role == 'admin' || !RoleSession.active) ...[
          const SizedBox(width: 8),
          OutlinedButton(onPressed: _claimBusy ? null : () => _reviewClaim(false), child: const Text('Rechazar')),
          const SizedBox(width: 8),
          FilledButton(onPressed: _claimBusy ? null : () => _reviewClaim(true), child: const Text('Aprobar pago')),
        ],
      ]),
    );
  }

  Future<void> _reviewClaim(bool approve) async {
    final c = _claim;
    if (c == null) return;
    String? note;
    if (!approve) {
      final ctrl = TextEditingController();
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Rechazar comprobante'),
          content: TextField(controller: ctrl, autofocus: true, maxLines: 2, decoration: const InputDecoration(labelText: 'Motivo para el vendedor', border: OutlineInputBorder())),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')), FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Rechazar'))],
        ),
      );
      if (ok != true) return;
      note = ctrl.text.trim();
    }
    setState(() => _claimBusy = true);
    try {
      await SupabaseService.reviewPedidoPayClaim(widget.pedido.id, approve: approve, note: note);
      if (!mounted) return;
      setState(() {
        if (approve) {
          // el servidor ya pasó el método y el comprobante al pedido: aquí se muestran como condición de pago
          _isCredit = false;
          _method = c['method'] as String?;
          _receiptUrl = c['url'] as String?;
        }
        _claim = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(approve ? 'Pago aprobado' : 'Comprobante rechazado')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo completar la acción')));
    } finally {
      if (mounted) setState(() => _claimBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    // La regla de crédito depende del total y del tipo de pago: se recalcula al cambiarlos.
    if (_credit != null && (_creditTotal != _total || _creditWasCredit != _isCredit)) {
      _creditTotal = _total;
      _creditWasCredit = _isCredit;
      _creditDebounce?.cancel();
      _creditDebounce = Timer(const Duration(milliseconds: 500), _loadCredit);
    }
    return Scaffold(
      appBar: AppBar(
        title: Text('Editar pedido #${widget.pedido.id}'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _loadError != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.error_outline_rounded, color: Theme.of(context).colorScheme.error, size: 40),
                        const SizedBox(height: 12),
                        Text('No se pudo cargar el pedido.\n$_loadError', textAlign: TextAlign.center),
                        const SizedBox(height: 16),
                        FilledButton(onPressed: _load, child: const Text('Reintentar')),
                      ],
                    ),
                  ),
                )
              : Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 900),
                    child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Text('Cliente', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                const SizedBox(height: 6),
                DropdownButtonFormField<RoleClient?>(
                  initialValue: _selectedClient,
                  isExpanded: true,
                  decoration: const InputDecoration(isDense: true, border: OutlineInputBorder()),
                  items: [
                    const DropdownMenuItem<RoleClient?>(value: null, child: Text('— Mantener datos actuales —')),
                    ..._clients.map((c) => DropdownMenuItem<RoleClient?>(value: c, child: Text(c.name, overflow: TextOverflow.ellipsis))),
                  ],
                  onChanged: _applyClient,
                ),
                const SizedBox(height: 10),
                LayoutBuilder(builder: (context, c) {
                  final nameF = TextField(controller: _clientNameCtrl, decoration: const InputDecoration(labelText: 'Nombre / razón social *'));
                  final rifF = TextField(controller: _clientRifCtrl, decoration: const InputDecoration(labelText: 'RIF'));
                  final phoneF = TextField(controller: _clientPhoneCtrl, decoration: const InputDecoration(labelText: 'Teléfono'));
                  if (c.maxWidth < 640) {
                    return Column(children: [nameF, const SizedBox(height: 10), rifF, const SizedBox(height: 10), phoneF]);
                  }
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 4, child: nameF),
                      const SizedBox(width: 12),
                      Expanded(flex: 2, child: rifF),
                      const SizedBox(width: 12),
                      Expanded(flex: 2, child: phoneF),
                    ],
                  );
                }),
                if ((widget.pedido.notes ?? '').isNotEmpty)
                  Container(width: double.infinity, margin: const EdgeInsets.only(top: 12), padding: const EdgeInsets.all(8), decoration: BoxDecoration(color: Colors.amber.withAlpha(35), borderRadius: BorderRadius.circular(8)), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [const Icon(Icons.sticky_note_2_outlined, size: 16), const SizedBox(width: 6), Expanded(child: Text('Nota del vendedor: ${widget.pedido.notes}', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)))])),
                const SizedBox(height: 20),
                Row(
                  children: [
                    const Text('Artículos', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                    const Spacer(),
                    Text('${_cart.length} en el pedido', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                  ],
                ),
                const SizedBox(height: 8),
                Focus(
                  onKeyEvent: (node, event) => KeyEventResult.ignored,
                  child: TextField(
                    controller: _search,
                    focusNode: _searchFocus,
                    onEditingComplete: () {}, // Enter no le quita el cursor al buscador (así se puede seguir con las flechas)
                    onChanged: (t) => setState(() {
                      _hi = 0;
                      if (t.trim().isNotEmpty) _showAll = false;
                    }),
                    onSubmitted: (_) {
                      if (_searchResults.isNotEmpty) {
                        _addHighlighted();
                      } else if (_search.text.trim().isEmpty) {
                        // buscador vacío: Enter despliega todos los productos y el cursor se queda aquí para elegir con las flechas
                        setState(() { _showAll = true; _hi = 0; });
                        WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _searchFocus.requestFocus(); });
                      }
                    },
                    decoration: InputDecoration(
                      hintText: 'Buscar producto para agregar... (↑ ↓ para elegir, Enter para agregar; Enter vacío lista todos)',
                      prefixIcon: const Icon(Icons.search_rounded),
                      isDense: true,
                      suffixIcon: (_search.text.isNotEmpty || _showAll)
                          ? IconButton(icon: const Icon(Icons.close_rounded, size: 18), onPressed: () => setState(() { _search.clear(); _hi = 0; _showAll = false; }))
                          : null,
                    ),
                  ),
                ),
                if (_search.text.trim().isNotEmpty || _showAll) ...[
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: () => setState(() { _search.clear(); _hi = 0; _showAll = false; }),
                      icon: const Icon(Icons.close_rounded, size: 16),
                      label: const Text('Cerrar lista (Esc)'),
                      style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                    ),
                  ),
                  if (_searchResults.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text('Sin resultados.', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                    )
                  else
                    ..._searchResults.asMap().entries.map((e) {
                      final p = e.value;
                      final sel = e.key == _hi.clamp(0, _searchResults.length - 1);
                      return Container(
                        key: _resKeys.putIfAbsent(p.id, GlobalKey.new),
                        margin: const EdgeInsets.only(bottom: 6),
                        decoration: BoxDecoration(
                          color: sel ? cs.primaryContainer.withAlpha(110) : cs.surface,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: sel ? cs.primary : cs.outlineVariant.withAlpha(100), width: sel ? 1.6 : 1),
                        ),
                        child: Material(
                          type: MaterialType.transparency,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () => _addToCart(p, focusQty: true),
                            child: Padding(
                              padding: const EdgeInsets.all(10),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text.rich(TextSpan(children: [
                                          TextSpan(text: '${p.sku}  ', style: TextStyle(fontWeight: FontWeight.w800, color: cs.primary)),
                                          TextSpan(text: p.name),
                                        ]), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5)),
                                        Text('\$${_price(p.price)}', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                                      ],
                                    ),
                                  ),
                                  Icon(Icons.add_circle_rounded, color: cs.primary),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    }),
                ],
                const SizedBox(height: 12),
                if (_cart.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Text('Ningún artículo en el pedido todavía. Búscalo arriba para agregarlo.',
                        style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                  )
                else
                  ..._cart.values.map((line) {
                    final p = line.product;
                    // En pantallas anchas cada artículo va en UNA sola línea (nombre | precio | cantidad | subtotal | eliminar),
                    // con el botón de eliminar siempre en la misma columna; en el celular se acomoda en dos filas.
                    Widget priceBtn() => InkWell(
                          onTap: () => _editPrice(line),
                          borderRadius: BorderRadius.circular(6),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text('\$${_price(line.unitPrice)}',
                                    style: TextStyle(fontSize: 12.5, color: cs.primary, fontWeight: FontWeight.w700, decoration: TextDecoration.underline)),
                                const SizedBox(width: 3),
                                Icon(Icons.edit_rounded, size: 13, color: cs.primary),
                              ],
                            ),
                          ),
                        );
                    Widget stepper() => Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(onPressed: () => _decrement(p), icon: const Icon(Icons.remove_circle_outline, size: 20), visualDensity: VisualDensity.compact),
                            QtyField(
                              value: line.quantity,
                              focusNode: _qtyNode(p.id),
                              onChanged: (n) => setState(() => line.quantity = n),
                              onSubmit: () => _searchFocus.requestFocus(),
                            ),
                            IconButton(onPressed: () => _addToCart(p), icon: const Icon(Icons.add_circle_outline, size: 20), visualDensity: VisualDensity.compact),
                          ],
                        );
                    Widget deleteBtn() => IconButton(
                          onPressed: () => _removeFromCart(p.id),
                          icon: const Icon(Icons.delete_outline_rounded, size: 20),
                          tooltip: 'Quitar del pedido',
                          visualDensity: VisualDensity.compact,
                        );
                    Widget nameBlock() => Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text.rich(TextSpan(children: [
                              TextSpan(text: '${p.sku}  ', style: TextStyle(fontWeight: FontWeight.w800, color: cs.primary)),
                              TextSpan(text: p.name),
                            ]), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5)),
                            _stockInfo(line, cs),
                          ],
                        );
                    return Container(
                      margin: const EdgeInsets.only(bottom: 6),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: cs.primaryContainer.withAlpha(50),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: cs.outlineVariant.withAlpha(100)),
                      ),
                      child: LayoutBuilder(builder: (context, box) {
                        if (box.maxWidth >= 600) {
                          return Row(children: [
                            Expanded(child: nameBlock()),
                            const SizedBox(width: 10),
                            SizedBox(width: 92, child: Align(alignment: Alignment.centerRight, child: priceBtn())),
                            stepper(),
                            SizedBox(
                              width: 86,
                              child: Text('\$${_fmt.format(line.subtotal)}',
                                  textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                            ),
                            deleteBtn(),
                          ]);
                        }
                        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Padding(padding: const EdgeInsets.only(top: 4), child: nameBlock()),
                          Row(children: [
                            priceBtn(),
                            const Spacer(),
                            stepper(),
                            deleteBtn(),
                          ]),
                        ]);
                      }),
                    );
                  }),
                const SizedBox(height: 16),
                _paymentSection(cs),
                if (_credit != null) ...[
                  const SizedBox(height: 12),
                  _creditPanel(cs),
                ],
                ClientFavorBanner(clientId: _selectedClient?.id, total: _total, isCredit: _isCredit, margin: const EdgeInsets.only(top: 12)),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(100), borderRadius: BorderRadius.circular(12)),
                  child: Column(
                    children: [
                      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                        const Text('Subtotal'), Text('\$${_fmt.format(_subtotal)}'),
                      ]),
                      const SizedBox(height: 4),
                      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                        const Text('Peso total'),
                        Text(_weight > 0 ? fmtKg(_weight) : 'sin peso registrado'),
                      ]),
                      if (_weight > 0 && _noWeightLines > 0)
                        Align(
                          alignment: Alignment.centerRight,
                          child: Text('$_noWeightLines producto${_noWeightLines == 1 ? '' : 's'} sin peso (no suma)', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                        ),
                      if (_discount > 0) ...[
                        const SizedBox(height: 4),
                        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                          const Text('Descuento'), Text('- \$${_fmt.format(_discount)}'),
                        ]),
                      ],
                      const Divider(),
                      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                        const Text('Total', style: TextStyle(fontWeight: FontWeight.w800)),
                        Text('\$${_fmt.format(_total)}', style: const TextStyle(fontWeight: FontWeight.w800)),
                      ]),
                    ],
                  ),
                ),
                if (_anyOver)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text('Hay artículos que piden más de la existencia: baja la cantidad para poder aprobar el pedido.',
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: cs.error)),
                  ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _saving ? null : () => _save(),
                        style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                        child: _saving
                            ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Text('Guardar cambios'),
                      ),
                    ),
                    if (widget.allowSendToAlmacen && widget.pedido.status == 'nuevo') ...[
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton.icon(
                          // con restricción de crédito el pedido se aprueba a crédito o a contado igual, siempre con el código OTP de un autorizador
                          onPressed: _saving || _anyOver
                              ? null
                              : (_creditBlockReason != null ? _approveWithOtp : () => _save(send: true)),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(48),
                            backgroundColor: _creditBlockReason != null ? Colors.orange.shade800 : null,
                          ),
                          icon: Icon(_creditBlockReason != null ? Icons.gpp_maybe_outlined : Icons.warehouse_rounded, size: 18),
                          label: Text(_creditBlockReason != null ? 'Pedir autorización (código OTP)' : 'Aprobar y enviar a Almacén'),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
                  ),
                ),
    );
  }
}
