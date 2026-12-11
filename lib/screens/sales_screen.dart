import 'dart:async';
import '../widgets/method_icon.dart';
import 'package:flutter/material.dart';
import '../widgets/keyboard_inset.dart';
import '../widgets/client_favor.dart';
import '../models/seller.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../models/product.dart';
import '../models/stock_movement_detail.dart';
import '../providers/currency_provider.dart';
import '../providers/inventory_provider.dart';
import '../providers/cart_provider.dart';
import '../models/cuenta_por_cobrar.dart';
import '../utils/notification_helper.dart';
import '../utils/sale_draft.dart';
import '../widgets/approve_code_dialog.dart';
import '../utils/receipt_picker.dart';
import '../services/supabase_service.dart';
import '../services/role_session.dart';
import 'sale_invoice_screen.dart';
import '../utils/format_utils.dart';
import '../widgets/person_picker_screen.dart';
import '../widgets/price_text.dart';
import '../widgets/price_list_picker.dart';
import '../widgets/search_field_box.dart';
import '../widgets/qty_field.dart';
import '../widgets/client_credit_card.dart';
import '../models/role_ruta.dart' show fmtKg;
import '../services/sale_import_service.dart';
import '../services/invoice_import_service.dart' show InvoiceImportException;
import '../widgets/sale_import_dialog.dart';

class PreloadedSaleItem {
  final Product product;
  final int quantity;
  /// Precio del pedido por unidad de venta (por caja si el producto viene en cajas); null: el de la lista.
  final double? unitPrice;
  const PreloadedSaleItem({required this.product, required this.quantity, this.unitPrice});
}

class SalesScreen extends StatefulWidget {
  final List<PreloadedSaleItem>? preloadedItems;
  final int? preloadedClientId;
  final String? preloadedClientName;
  final String? preloadedClientRif;
  final int? sourcePedidoId;
  final int? preloadedSellerId;
  final String? preloadedSellerName;
  final String? preloadedPaymentType;
  final int? preloadedCreditDays;
  final String? preloadedPaymentMethod;
  final String? preloadedReceiptUrl;
  final double? preloadedDiscountPct;
  /// true: en vez de facturar (Realizar Venta), el botón envía el pedido
  /// a Almacén para que lo preparen — permite revisar/ajustar artículos,
  /// descuento y crédito antes, sin crear la venta todavía.
  final bool preApprovalMode;

  const SalesScreen({
    super.key,
    this.preloadedItems,
    this.preloadedClientId,
    this.preloadedClientName,
    this.preloadedClientRif,
    this.sourcePedidoId,
    this.preloadedSellerId,
    this.preloadedSellerName,
    this.preloadedPaymentType,
    this.preloadedCreditDays,
    this.preloadedPaymentMethod,
    this.preloadedReceiptUrl,
    this.preloadedDiscountPct,
    this.preApprovalMode = false,
  });

  @override
  State<SalesScreen> createState() => _SalesScreenState();
}

class _SalesScreenState extends State<SalesScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Limitado a los últimos 6 meses: traer todo el historial sin límite de fecha es la consulta
      // más pesada de la app (recorre todos los movimientos con sus datos de producto/cliente/vendedor).
      Provider.of<InventoryProvider>(context, listen: false)
          .loadStockMovements(fromDate: DateTime.now().subtract(const Duration(days: 180)));
      // Forzar regreso a tab 0 siempre que el carrito tenga items
      Provider.of<CartProvider>(context, listen: false).addListener(_onCartChanged);
    });
  }

  void _onCartChanged() {
    if (!mounted) return;
    final hasItems = Provider.of<CartProvider>(context, listen: false).hasItems;
    if (hasItems && _tabController.index != 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _tabController.animateTo(0);
      });
    }
  }

  @override
  void dispose() {
    try {
      Provider.of<CartProvider>(context, listen: false).removeListener(_onCartChanged);
    } catch (_) {}
    _tabController.dispose();
    super.dispose();
  }

  void _onTabTapped(int index, bool cartHasItems) {
    if (index == 1 && cartHasItems) {
      NotificationHelper.showWarning(context, message: 'Finaliza o cancela la venta en curso para ver el historial');
      return;
    }
    _tabController.animateTo(index);
  }

  @override
  Widget build(BuildContext context) {
    final cartHasItems = context.watch<CartProvider>().hasItems;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.preApprovalMode
            ? 'Revisar pedido #${widget.sourcePedidoId ?? ''}'
            : widget.preloadedItems != null ? 'Nueva Venta (desde Pedido)' : 'Ventas'),
        bottom: widget.preloadedItems != null
            ? null
            : cartHasItems
                ? PreferredSize(
                    preferredSize: const Size.fromHeight(48),
                    child: DefaultTabController(
                      length: 1,
                      child: TabBar(
                        tabs: const [
                          Tab(icon: Icon(Icons.add_rounded), text: 'Nueva Venta'),
                        ],
                      ),
                    ),
                  )
                : TabBar(
                    controller: _tabController,
                    onTap: (i) => _onTabTapped(i, cartHasItems),
                    tabs: const [
                      Tab(icon: Icon(Icons.add_rounded), text: 'Nueva Venta'),
                      Tab(icon: Icon(Icons.history_rounded), text: 'Historial'),
                    ],
                  ),
      ),
      body: widget.preloadedItems != null
          ? _NewSaleTab(
              onSaleCompleted: (sellerId) async {
                // facturar un pedido: queda "Listo p/ despacho" (lo marca la propia venta); no se entrega aquí
                if (context.mounted) Navigator.of(context).pop(true);
              },
              preloadedItems: widget.preloadedItems,
              preloadedClientId: widget.preloadedClientId,
              preloadedClientName: widget.preloadedClientName,
              preloadedClientRif: widget.preloadedClientRif,
              preloadedSellerId: widget.preloadedSellerId,
              preloadedSellerName: widget.preloadedSellerName,
              preloadedPaymentType: widget.preloadedPaymentType,
              preloadedCreditDays: widget.preloadedCreditDays,
              preloadedPaymentMethod: widget.preloadedPaymentMethod,
              preloadedReceiptUrl: widget.preloadedReceiptUrl,
              preloadedDiscountPct: widget.preloadedDiscountPct,
              preApprovalMode: widget.preApprovalMode,
              sourcePedidoId: widget.sourcePedidoId,
            )
          : TabBarView(
              controller: _tabController,
              physics: const NeverScrollableScrollPhysics(),
              children: [
                _NewSaleTab(
                  onSaleCompleted: (_) {
                    Provider.of<InventoryProvider>(context, listen: false)
                        .loadStockMovements(fromDate: DateTime.now().subtract(const Duration(days: 180)));
                    _tabController.animateTo(1);
                  },
                ),
                const _SalesHistoryTab(),
              ],
            ),
    );
  }
}

// --- Tab: Nueva Venta ---

class _NewSaleTab extends StatefulWidget {
  final void Function(int? sellerId) onSaleCompleted;
  final List<PreloadedSaleItem>? preloadedItems;
  final int? preloadedClientId;
  final String? preloadedClientName;
  final String? preloadedClientRif;
  final int? preloadedSellerId;
  final String? preloadedSellerName;
  final String? preloadedPaymentType;
  final int? preloadedCreditDays;
  final String? preloadedPaymentMethod;
  final String? preloadedReceiptUrl;
  final double? preloadedDiscountPct;
  final bool preApprovalMode;
  final int? sourcePedidoId;

  const _NewSaleTab({
    required this.onSaleCompleted,
    this.preloadedSellerId,
    this.preloadedSellerName,
    this.preloadedPaymentType,
    this.preloadedCreditDays,
    this.preloadedPaymentMethod,
    this.preloadedReceiptUrl,
    this.preloadedItems,
    this.preloadedClientId,
    this.preloadedClientName,
    this.preloadedClientRif,
    this.preloadedDiscountPct,
    this.preApprovalMode = false,
    this.sourcePedidoId,
  });

  @override
  State<_NewSaleTab> createState() => _NewSaleTabState();
}

class _NewSaleTabState extends State<_NewSaleTab>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  late final TextEditingController _globalDiscountCtrl;
  late final TextEditingController _creditDaysCtrl;
  Timer? _draftTimer;
  late final CartProvider _cartRef;
  bool _draftRestored = false;

  /// Guarda la venta en curso (artículos, cliente, vendedor, crédito, descuento y almacén) para recuperarla al recargar la pantalla.
  void _saveDraftSoon() {
    if (!_newPedido || !mounted) return;
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 500), () => SaleDraft.save(_cartRef, mostrario: _useMostrario, priceList: _priceList));
  }

  Future<void> _restoreDraft() async {
    if (_draftRestored || !_newPedido) return;
    _draftRestored = true;
    final cart = _cartRef;
    if (cart.hasItems || cart.selectedClientId != null) return; // ya hay una venta en pantalla
    final d = await SaleDraft.load();
    if (d == null || !mounted) return;
    final inv = Provider.of<InventoryProvider>(context, listen: false);
    // los productos pueden estar cargando todavía
    for (var i = 0; i < 40 && inv.products.isEmpty && mounted; i++) {
      await Future.delayed(const Duration(milliseconds: 250));
    }
    if (!mounted || inv.products.isEmpty) return;
    // los vendedores también cargan aparte
    for (var i = 0; i < 12 && _sellers.isEmpty && mounted; i++) {
      await Future.delayed(const Duration(milliseconds: 250));
    }
    if (!mounted) return;
    await _loadMostrario();
    if (!mounted) return;
    final useMos = d['mostrario'] == true && _mostrarioAccess;
    final office = _sellers.where((x) => x.name.trim().toLowerCase() == 'oficina').map((x) => x.id).firstOrNull;
    // cliente: debe seguir existiendo y activo (en el mostrario también sirven los clientes de otros vendedores)
    final cid = (d['clientId'] as num?)?.toInt();
    final cl = cid == null ? null : inv.clients.where((x) => x.id == cid && x.active && !x.isPending).firstOrNull;
    final clientOk = cl != null;
    final items = <CartItem>[];
    for (final it in (d['items'] as List? ?? const [])) {
      final m = Map<String, dynamic>.from(it as Map);
      final pid = (m['productId'] as num?)?.toInt();
      final prod = pid == null ? null : inv.products.where((x) => x.id == pid).firstOrNull;
      if (prod == null) continue;
      items.add(CartItem(
        product: prod,
        quantity: (m['quantity'] as num?)?.toInt() ?? 1,
        unitPrice: (m['unitPrice'] as num?)?.toDouble() ?? prod.price,
        itemDiscount: (m['itemDiscount'] as num?)?.toDouble() ?? 0,
        saleMode: m['saleMode'] as String?,
      ));
    }
    if (items.isEmpty && !clientOk) {
      await SaleDraft.clear();
      return;
    }
    cart.clear();
    for (final i in items) {
      cart.addItem(i);
    }
    if (clientOk) {
      cart.setClient(id: cl.id, name: cl.name, rif: cl.rif);
      final sl = cl.sellerId == null ? null : _sellers.where((x) => x.id == cl.sellerId).firstOrNull;
      if (sl != null) {
        cart.sellerId = sl.id;
        cart.sellerName = sl.name;
      }
    }
    if (cart.sellerId == null) {
      final sid = (d['sellerId'] as num?)?.toInt();
      final sl = sid == null ? null : _sellers.where((x) => x.id == sid).firstOrNull;
      if (sl != null) {
        cart.sellerId = sl.id;
        cart.sellerName = sl.name;
      } else if (useMos && office != null) {
        cart.sellerId = office;
        cart.sellerName = 'Oficina';
      }
    }
    cart.setCredit(isCredit: d['isCredit'] != false, days: (d['creditDays'] as num?)?.toInt() ?? 30);
    cart.setGlobalDiscount((d['discount'] as num?)?.toDouble() ?? 0);
    final pm = d['paymentMethod'] as String?;
    if (pm != null) cart.setPaymentMethod(pm);
    setState(() {
      _useMostrario = useMos;
      _priceList = useMos ? 'mayor1' : ((d['priceList'] as String?) ?? 'mayor1');
      _globalDiscountCtrl.text = cart.globalDiscountPct == cart.globalDiscountPct.roundToDouble() ? cart.globalDiscountPct.toStringAsFixed(0) : cart.globalDiscountPct.toString();
      _creditDaysCtrl.text = cart.creditDays.toString();
    });
    NotificationHelper.showInfo(context, message: 'Se recuperó la venta que tenías en curso.');
  }

  bool _isProcessing = false;
  bool _preloaded = false;
  // Guarda de venta repetida: varios casos reales mostraron la misma venta (mismo cliente,
  // mismo vendedor, mismos productos/cantidades) registrada 2 o 3 veces en minutos -- la persona
  // reintentó pensando que había fallado (conexión lenta, sin confirmación visible a tiempo), no
  // un doble-tap instantáneo (eso ya lo cubre _isProcessing). Es estático: debe sobrevivir aunque
  // se cierre y reabra esta pantalla durante la misma sesión de la app.
  static String? _lastSaleKey;
  static DateTime? _lastSaleAt;
  String _priceList = 'mayor1';
  Map<int, Map<String, double?>> _tiers = {};

  /// Precio por caja del producto en la lista elegida (Mayor 1, Mayor 2, Gran mayor o PDV). Todos los productos, también los que tienen
  /// unidades detalladas (mostrario), se pueden facturar con cualquier lista.
  double _tierFor(Product p) => tierPrice(_priceList, p.price, _tiers[p.id]);

  /// Precio por unidad real del producto en la lista elegida (el catálogo guarda el precio por caja).
  double _listUnitPrice(Product p) {
    final box = p.unitsPerBox > 1 ? p.unitsPerBox : 1;
    return _tierFor(p) / box;
  }

  /// Lo que verá quien autoriza el cambio de lista: vendedor, cliente, artículos con su precio en la lista nueva y el total antes y después.
  Map<String, String> _describirLista(String list, Map<int, Map<String, double?>> tiers) {
    final cart = Provider.of<CartProvider>(context, listen: false);
    double antes = 0, despues = 0;
    final lineas = <String>[];
    for (final i in cart.items) {
      final boxP = i.product.unitsPerBox > 1 ? i.product.unitsPerBox : 1; // el catálogo guarda el precio por caja
      final cajaNueva = tierPrice(list, i.product.price, tiers[i.product.id]);
      final nuevoUnit = cajaNueva / boxP;
      antes += i.unitPrice * i.quantity;
      despues += nuevoUnit * i.quantity;
      final porCaja = boxP > 1 && i.saleMode == 'caja' && i.quantity % boxP == 0;
      final cant = porCaja ? '${i.quantity ~/ boxP} caja${i.quantity ~/ boxP == 1 ? '' : 's'}' : '${i.quantity} u';
      if (lineas.length < 14) lineas.add('$cant × ${i.product.name} · \$${(porCaja ? cajaNueva : nuevoUnit).toStringAsFixed(2)}${porCaja ? ' c/caja' : ' c/u'}');
    }
    if (cart.items.length > 14) lineas.add('… y ${cart.items.length - 14} más');
    final dif = despues - antes;
    final seller = _sellers.where((x) => x.id == cart.sellerId).firstOrNull?.name ?? '';
    return {
      'seller': seller,
      'client': cart.selectedClientName ?? '',
      'items': lineas.join('\n'),
      'amount': '\$${despues.toStringAsFixed(2)} (antes \$${antes.toStringAsFixed(2)}, ${dif <= 0 ? 'baja' : 'sube'} \$${dif.abs().toStringAsFixed(2)})',
    };
  }

  void _setPriceList(String list, Map<int, Map<String, double?>> tiers) {
    final cart = Provider.of<CartProvider>(context, listen: false);
    setState(() {
      _priceList = list;
      _tiers = tiers;
    });
    final items = cart.items;
    for (var i = 0; i < items.length; i++) {
      cart.updateAt(i, items[i].copyWith(unitPrice: _listUnitPrice(items[i].product)));
    }
  }
  List<Seller> _sellers = [];
  DateTime _saleDate = DateTime.now();

  // Buscador de productos en línea (↑ ↓ para elegir, Enter para agregar y pasar a la cantidad)
  final _prodSearch = TextEditingController();
  final _prodFocus = FocusNode();
  final Map<int, FocusNode> _qtyFocus = {};
  final Map<int, GlobalKey> _resKeys = {};
  int _hi = 0;
  bool _showAll = false; // Enter (o ↓) con el buscador vacío despliega todos los productos
  int _creditRefresh = 0; // sube al editar el crédito para volver a consultarlo
  bool _canEditCredit = false; // solo el administrador o Cobranza cambia el límite y los días de crédito
  RoleClientCredit? _credit; // última consulta del crédito del cliente (se sigue mostrando mientras se actualiza: sin parpadeos)
  int? _creditClient;
  String _creditKey = '';
  Timer? _creditTimer;

  /// Consulta el crédito del cliente solo cuando cambia el cliente, el tipo de pago o el total (este último con una pausa de 0,7 s
  /// para no consultar en cada tecla al escribir cantidades). La tarjeta no desaparece mientras se actualiza.
  void _scheduleCredit(CartProvider cart) {
    final id = cart.selectedClientId;
    final key = '$id|$_creditRefresh|${cart.total.round()}';
    if (key == _creditKey) return;
    final clientChanged = id != _creditClient;
    _creditKey = key;
    _creditClient = id;
    _creditTimer?.cancel();
    if (id == null) {
      if (_credit != null) Future.microtask(() { if (mounted) setState(() => _credit = null); });
      return;
    }
    if (clientChanged && _credit != null) Future.microtask(() { if (mounted) setState(() => _credit = null); });
    _creditTimer = Timer(Duration(milliseconds: clientChanged ? 0 : 700), () async {
      try {
        // siempre como si fuera a crédito: así se sabe si el cliente tiene restricción aunque la venta sea de contado
        final r = await SupabaseService.getRoleClientCredit(id, total: cart.total, isCredit: true);
        if (mounted && _creditClient == id && r != null) setState(() => _credit = r);
      } catch (_) {}
    });
  }

  /// Flechas ↑ ↓ / Esc del buscador de productos: se atienden a nivel de teclado mientras el buscador tiene el cursor
  /// (así siguen funcionando aunque el cursor venga de otro campo, como la cantidad).
  bool _onProdKey(KeyEvent event) {
    if (!mounted) return false;
    final fe = FocusManager.instance.primaryFocus?.context?.findAncestorStateOfType<EditableTextState>() != null;
    // activo con el cursor en el buscador, o con la lista abierta y sin otro campo de texto en uso
    if (!(_prodFocus.hasFocus || ((_showAll || _prodSearch.text.trim().isNotEmpty) && !fe))) return false;
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    final res = _prodResults(Provider.of<InventoryProvider>(context, listen: false), Provider.of<CartProvider>(context, listen: false));
    final k = event.logicalKey;
    if (k == LogicalKeyboardKey.escape && (_showAll || _prodSearch.text.isNotEmpty)) {
      setState(() { _showAll = false; _prodSearch.clear(); _hi = 0; });
      return true;
    }
    if (res.isEmpty && _prodSearch.text.trim().isEmpty && k == LogicalKeyboardKey.arrowDown) {
      setState(() { _showAll = true; _hi = 0; });
      return true;
    }
    if (res.isEmpty) return false;
    if ((k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter) && !_prodFocus.hasFocus) {
      _quickAdd(res[_hi.clamp(0, res.length - 1)]);
      return true;
    }
    if (k == LogicalKeyboardKey.arrowDown) {
      _moveHi(res, 1);
      return true;
    }
    if (k == LogicalKeyboardKey.arrowUp) {
      _moveHi(res, -1);
      return true;
    }
    return false;
  }

  FocusNode _qtyNode(int id) => _qtyFocus.putIfAbsent(id, FocusNode.new);

  List<Product> _prodResults(InventoryProvider provider, CartProvider cart) {
    final q = _prodSearch.text.trim().toLowerCase();
    if (q.isEmpty && !_showAll) return const [];
    final inCart = cart.items.map((i) => i.product.id).toSet();
    if (_useMostrario) {
      // mostrario: solo los artículos con unidades sueltas, con la existencia de ese almacén
      return provider.activeProducts
          .where((p) => (_mosMap[p.id] ?? 0) > 0 && !inCart.contains(p.id))
          .where((p) => q.isEmpty || p.name.toLowerCase().contains(q) || p.sku.toLowerCase().contains(q))
          .map((p) => p.copyWith(quantity: _mosMap[p.id]!))
          .take(q.isEmpty ? 100 : 20)
          .toList();
    }
    return provider.activeProducts
        .where((p) => p.quantity > 0 && !inCart.contains(p.id))
        .where((p) => q.isEmpty || p.name.toLowerCase().contains(q) || p.sku.toLowerCase().contains(q))
        .take(q.isEmpty ? 100 : 20)
        .toList();
  }

  /// Agrega el producto con cantidad 1 (en caja si el producto maneja cajas, como piden los vendedores) y deja el cursor en la cantidad.
  void _quickAdd(Product p) {
    final box = p.unitsPerBox;
    final byBox = box > 1 && !_useMostrario; // en el mostrario solo se vende por unidad
    final realQty = byBox ? box : 1;
    if (realQty > _avail(p)) {
      NotificationHelper.showError(context, message: 'Existencia insuficiente (disponible: ${_stk(_avail(p), box)}${_otherReserved(p) > 0 ? ' · ${_stk(_otherReserved(p), box)} apartadas en pedidos' : ''})');
      return;
    }
    Provider.of<CartProvider>(context, listen: false).addItem(CartItem(
      product: p,
      quantity: realQty,
      unitPrice: box > 1 ? _tierFor(p) / box : _tierFor(p),
      itemDiscount: 0,
      saleMode: byBox ? 'caja' : (box > 1 ? 'unidad' : null),
    ));
    setState(() {
      _prodSearch.clear();
      _hi = 0;
      _showAll = false;
    });
    final id = p.id;
    if (id != null) {
      Future<void>.delayed(const Duration(milliseconds: 80), () {
        if (mounted) _qtyNode(id).requestFocus();
      });
    }
  }

  /// Importar una venta desde un PDF o Excel: se lee el archivo, se revisa con la persona y se carga el cliente, el vendedor, el pago y los productos.
  Future<void> _importSale() async {
    final provider = Provider.of<InventoryProvider>(context, listen: false);
    final nav = Navigator.of(context, rootNavigator: true);
    // avance de la lectura: los pasos reales fijan el porcentaje y, mientras la IA lee, sube poco a poco hasta 90 %
    final progress = ValueNotifier<({double? p, String msg, int secs})>((p: null, msg: 'Importando', secs: 0));
    final started = DateTime.now();
    final ticker = Timer.periodic(const Duration(milliseconds: 500), (_) {
      var cur = progress.value.p;
      if (cur != null && cur >= 0.3 && cur < 0.9) {
        cur = cur + (0.9 - cur) * 0.05; // se acerca a 90 % sin llegar hasta que termine
      }
      final secs = DateTime.now().difference(started).inSeconds;
      progress.value = (p: cur, msg: progress.value.msg, secs: secs);
    });
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: ValueListenableBuilder<({double? p, String msg, int secs})>(
            valueListenable: progress,
            builder: (_, v, __) => SizedBox(
              width: 320,
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(v.msg, style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 12),
                LinearProgressIndicator(value: v.p, minHeight: 8, borderRadius: BorderRadius.circular(6)),
                const SizedBox(height: 8),
                Text(v.p == null ? 'Esperando…' : '${(v.p! * 100).round()} %  ·  ${v.secs} s', style: const TextStyle(fontSize: 12.5)),
              ]),
            ),
          ),
        ),
      ),
    );
    SaleRead? read;
    String? err;
    try {
      read = await SaleImportService.pickAndRead(onProgress: (p, m) {
        progress.value = (p: p, msg: m, secs: DateTime.now().difference(started).inSeconds);
      });
      progress.value = (p: 1.0, msg: 'Importando', secs: DateTime.now().difference(started).inSeconds);
    } on InvoiceImportException catch (e) {
      err = e.message;
    } catch (_) {
      err = 'No se pudo leer el archivo.';
    }
    ticker.cancel();
    if (nav.canPop()) nav.pop(); // cierra el aviso de lectura
    Future<void>.delayed(const Duration(milliseconds: 300), progress.dispose);
    if (!mounted) return;
    if (err != null) {
      NotificationHelper.showError(context, message: err);
      return;
    }
    if (read == null) return;
    // se carga directo: lo que no cuadre se corrige a mano en la venta
    final auto = autoSaleImport(read: read, clients: provider.clients, products: provider.products, sellers: _sellers);
    final res = auto.result;
    if (res.items.isEmpty) {
      NotificationHelper.showError(context, message: 'No encontré en la app ningún producto de ese archivo (por código o nombre).');
      return;
    }
    final cart = Provider.of<CartProvider>(context, listen: false);
    if (res.clientId != null) cart.setClient(id: res.clientId, name: res.clientName, rif: res.clientRif);
    if (res.sellerId != null) {
      cart.sellerId = res.sellerId;
      cart.sellerName = res.sellerName;
    }
    cart.setCredit(isCredit: res.isCredit, days: res.creditDays);
    _creditDaysCtrl.text = res.creditDays.toString();
    if (res.discountPct > 0) {
      cart.setGlobalDiscount(res.discountPct);
      _globalDiscountCtrl.text = res.discountPct.toStringAsFixed(0);
    }
    var added = 0;
    for (final it in res.items) {
      final idx = cart.items.indexWhere((c) => c.product.id == it.product.id);
      if (idx >= 0) {
        final cur = cart.items[idx];
        cart.updateAt(idx, cur.copyWith(quantity: cur.quantity + it.qty));
      } else {
        cart.addItem(CartItem(product: it.product, quantity: it.qty, unitPrice: it.unitPrice, itemDiscount: 0, saleMode: it.saleMode));
      }
      added++;
    }
    setState(() {});
    if (auto.clientWarning != null) NotificationHelper.showError(context, message: auto.clientWarning!);
    final notes = [
      'Se cargaron $added producto${added == 1 ? '' : 's'} desde el archivo.',
      if (res.clientId == null && (read.client.isNotEmpty || read.rif.isNotEmpty)) 'No encontré el cliente (${read.client}): elígelo.',
      if (auto.unmatched.isNotEmpty) '${auto.unmatched.length} sin producto en la app: ${auto.unmatched.take(3).join('; ')}${auto.unmatched.length > 3 ? '…' : ''}.',
      if (auto.noStock > 0) '${auto.noStock} con existencia insuficiente.',
    ];
    NotificationHelper.showSuccess(context, message: notes.join(' '));
  }

  void _moveHi(List<Product> res, int d) {
    if (res.isEmpty) return;
    setState(() => _hi = (_hi.clamp(0, res.length - 1) + d).clamp(0, res.length - 1));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final id = res[_hi.clamp(0, res.length - 1)].id;
      final ctx = id == null ? null : _resKeys[id]?.currentContext;
      if (ctx != null) Scrollable.ensureVisible(ctx, duration: const Duration(milliseconds: 90), alignment: 0.5);
    });
  }

  // Almacén secundario «Mostrario» (solo unidades sueltas): lo ven oficina y administrador; el principal es el predeterminado
  bool _mostrarioAccess = false;
  bool _useMostrario = false;
  Map<int, int> _mosMap = {};
  // null = mostrario general; con un vendedor elegido, son las muestras que ESE vendedor tiene en la calle
  Seller? _mostrarioSeller;

  Future<void> _loadMostrario() async {
    try {
      final rows = await SupabaseService.getMostrario(sellerId: _mostrarioSeller?.id);
      if (!mounted) return;
      setState(() {
        _mostrarioAccess = true;
        _mosMap = {for (final r in rows) (r['product_id'] as num).toInt(): (r['mostrario'] as num?)?.toInt() ?? 0};
      });
    } catch (_) {
      // sin acceso: no ve el selector
    }
  }

  /// Existencia como se muestra: en el mostrario son unidades sueltas («16 u»); en el principal, cajas.
  String _stk(int qty, int box) => _useMostrario ? '$qty u' : fmtStockBoxes(qty, box);

  // ---- Existencia apartada por pedidos sin facturar ----
  Map<int, int> _reserved = {}; // unidades apartadas por producto (todos los pedidos sin facturar)
  Map<int, int> _ownReserved = {}; // unidades que aparta el pedido que se está facturando (no cuenta contra sí mismo)

  Future<void> _loadReserved() async {
    try {
      final m = await SupabaseService.getProductsReserved();
      final own = <int, int>{};
      if (widget.sourcePedidoId != null) {
        final items = await SupabaseService.getRolePedidoItems(widget.sourcePedidoId!);
        final prods = Provider.of<InventoryProvider>(context, listen: false).products;
        for (final it in items) {
          final id = it.productId;
          if (id == null) continue;
          final box = prods.where((x) => x.id == id).map((x) => x.unitsPerBox > 1 ? x.unitsPerBox : 1).firstOrNull ?? 1;
          own[id] = (own[id] ?? 0) + it.quantity * box;
        }
      }
      if (mounted) setState(() {
        _reserved = {for (final e in m.entries) e.key: e.value.reserved};
        _ownReserved = own;
      });
    } catch (_) {
      // sin acceso (no es Oficina ni administrador): no se descuenta nada
    }
  }

  /// Unidades apartadas por OTROS pedidos (el pedido que se factura no cuenta contra sí mismo).
  int _otherReserved(Product p) {
    if (_useMostrario || p.id == null) return 0;
    final v = (_reserved[p.id!] ?? 0) - (_ownReserved[p.id!] ?? 0);
    return v < 0 ? 0 : v;
  }

  /// Lo que realmente se puede vender: existencia menos lo apartado por otros pedidos.
  int _avail(Product p) {
    final v = p.quantity - _otherReserved(p);
    return v < 0 ? 0 : v;
  }

  String _sellerName(int? id) => _sellers.where((s) => s.id == id).map((s) => s.name).firstOrNull ?? 'otro vendedor';

  /// Regla: un cliente solo se factura con el vendedor que tiene asignado (para otro vendedor, primero se cambia el vendedor del cliente).
  /// Las unidades detalladas del mostrario las factura solo Oficina o un administrador (lo exige el servidor), pero con el vendedor del cliente. Devuelve el mensaje de error o null si todo está bien.
  String? _sellerConflict(CartProvider cart) {
    final provider = Provider.of<InventoryProvider>(context, listen: false);
    final matches = provider.clients.where((c) => c.id == cart.selectedClientId);
    final client = matches.isEmpty ? null : matches.first;
    final chosen = cart.sellerId;
    if (client != null && client.sellerId != null && chosen != null && client.sellerId != chosen) {
      return 'Este cliente pertenece a ${_sellerName(client.sellerId)}. No se puede facturar con ${_sellerName(chosen)}: para eso, primero cambia el vendedor del cliente.';
    }
    return null;
  }

  /// Pide el código OTP para el descuento con el que se va a facturar esta venta (mismo candado que en Oficina).
  Future<({bool ok, String? codeId})> _authorizeSaleDiscount(CartProvider cart, int saleNumber, double amount) async {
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
          payload: {'kind': 'descuento', 'ref': saleNumber},
          summary: {
            'what': 'Venta #$saleNumber',
            'client': cart.selectedClientName ?? '',
            'amount': '\$${amount.toStringAsFixed(2)}',
            'reason': 'Descuento aplicado por Oficina al facturar',
          },
          headline: 'Venta #$saleNumber · ${cart.selectedClientName ?? ''}\nDescuento de \$${amount.toStringAsFixed(2)}',
        ),
      );
      return (ok: id != null, codeId: id);
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo pedir la autorización del descuento. Intenta de nuevo.')));
      return (ok: false, codeId: null);
    }
  }

  /// Cobra unidades del mostrario: rebaja ese almacén, registra la factura y la cuenta por cobrar (contado o crédito).
  Future<void> _sellFromMostrario(CartProvider cart) async {
    if (!cart.hasItems) return;
    if (cart.selectedClientId == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Elige un cliente para continuar.')));
      return;
    }
    final conflict = _sellerConflict(cart);
    if (conflict != null) {
      NotificationHelper.showError(context, message: conflict);
      return;
    }
    if (_isProcessing) return;
    // cliente con restricción de crédito: a crédito o de contado necesita el código OTP de un autorizador (aunque no tenga dinero en tránsito)
    String? codeId;
    if (_credit?.blocked ?? false) {
      final approvers = await SupabaseService.getPedidoApprovers();
      if (approvers.isNotEmpty) {
        if (!mounted) return;
        final amount = '\$${cart.total.toStringAsFixed(2)}';
        codeId = await showDialog<String>(
          context: context,
          barrierDismissible: false,
          builder: (_) => ApproveCodeDialog(
            isPedido: true,
            approvers: approvers,
            payload: {'kind': 'pedido_credito', 'ref': cart.selectedClientId!, 'mostrario': true},
            summary: {
              'what': 'Venta del mostrario',
              'client': cart.selectedClientName ?? '',
              'amount': amount,
              'held': '',
              'reason': _credit?.reasons.join(' · ') ?? '',
              'note': cart.isCredit ? 'Venta a crédito del mostrario a cliente con restricción de crédito' : 'Venta de contado del mostrario a cliente con restricción de crédito',
            },
            headline: 'Venta del mostrario · ${cart.selectedClientName ?? ''}\n$amount · ${cart.isCredit ? 'a crédito' : 'de contado'} a cliente con restricción de crédito',
          ),
        );
        if (codeId == null) return; // canceló
      }
    }
    if (!mounted) return;
    setState(() => _isProcessing = true);
    try {
      final r = await SupabaseService.mostrarioSale(
        clientId: cart.selectedClientId!,
        items: [for (final i in cart.items) {'product_id': i.product.id, 'quantity': i.quantity, 'unit_price': cart.effectivePrice(i)}],
        credit: cart.isCredit,
        creditDays: cart.isCredit ? (cart.creditDays > 0 ? cart.creditDays : 30) : 0,
        paymentMethod: cart.isCredit ? null : cart.paymentMethod,
        sellerId: cart.sellerId,
        codeId: codeId,
        sourceSellerId: _mostrarioSeller?.id,
      );
      if (cart.isCredit) {
        try {
          await ClientFavor.applyToSale(salePurchaseId: '${r['purchase_id']}', clientId: cart.selectedClientId!);
        } catch (_) {}
      }
      if (!mounted) return;
      NotificationHelper.showSuccess(context, message: 'Venta #${r['sale_number']} del mostrario registrada.');
      cart.clear();
      _globalDiscountCtrl.text = '0';
      _creditDaysCtrl.text = '30';
      setState(() => _saleDate = DateTime.now());
      _loadMostrario();
      widget.onSaleCompleted(null);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: ${'$e'.replaceFirst('Exception: ', '')}')));
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  @override
  void initState() {
    super.initState();
    _loadMostrario();
    _loadReserved();
    HardwareKeyboard.instance.addHandler(_onProdKey);
    SupabaseService.canEditClientCredit().then((v) {
      if (mounted) setState(() => _canEditCredit = v);
    });
    SupabaseService.getSellers(onlyActive: true).then((list) {
      if (mounted) setState(() => _sellers = list);
    }).catchError((_) {});
    final cart = Provider.of<CartProvider>(context, listen: false);
    _globalDiscountCtrl = TextEditingController(
        text: cart.globalDiscountPct.toStringAsFixed(0));
    _creditDaysCtrl =
        TextEditingController(text: cart.creditDays.toString());
    _cartRef = cart;
    cart.addListener(_saveDraftSoon);
    WidgetsBinding.instance.addPostFrameCallback((_) => _restoreDraft());
    if (widget.preloadedItems != null && !_preloaded) {
      _preloaded = true;
      cart.clear();
      cart.setClient(
        id: widget.preloadedClientId,
        name: widget.preloadedClientName,
        rif: widget.preloadedClientRif,
      );
      for (final pi in widget.preloadedItems!) {
        // Los vendedores piden siempre en CAJAS: en un producto con caja,
        // la cantidad del pedido son cajas y el precio es por caja; el
        // carrito trabaja en unidades reales, igual que al vender por caja.
        final box = pi.product.unitsPerBox;
        final byBox = box > 1;
        cart.addItem(CartItem(
          product: pi.product,
          quantity: byBox ? pi.quantity * box : pi.quantity,
          // el precio acordado en el pedido (por caja si es caja); si no viene, el de la lista
          unitPrice: pi.unitPrice != null
              ? (byBox ? pi.unitPrice! / box : pi.unitPrice!)
              : (byBox ? pi.product.price / box : pi.product.price),
          saleMode: byBox ? 'caja' : null,
        ));
      }
      if (widget.preloadedDiscountPct != null && widget.preloadedDiscountPct! > 0) {
        cart.setGlobalDiscount(widget.preloadedDiscountPct!);
        _globalDiscountCtrl.text = widget.preloadedDiscountPct!.toStringAsFixed(0);
      }
      cart.sellerId = widget.preloadedSellerId;
      cart.sellerName = widget.preloadedSellerName;
      // Los pedidos cargados a Ventas parten en "Crédito" por defecto (en
      // vez de "Contado"), que es el método más usado para este flujo.
      // Si el pedido ya trae sus condiciones (las define el vendedor y las
      // ajusta Oficina), se respetan; si no, crédito.
      final contado = widget.preloadedPaymentType == 'contado';
      cart.setCredit(isCredit: !contado, days: widget.preloadedCreditDays ?? cart.creditDays);
      if (contado && widget.preloadedPaymentMethod != null) {
        cart.setPaymentMethod(widget.preloadedPaymentMethod);
        cart.setReceiptUrl(widget.preloadedReceiptUrl);
      }
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onProdKey);
    _creditTimer?.cancel();
    // la venta en curso se guarda al salir de la pantalla (si se estaba por guardar, se guarda ya)
    _cartRef.removeListener(_saveDraftSoon);
    if (_draftTimer?.isActive ?? false) {
      _draftTimer!.cancel();
      if (_newPedido) SaleDraft.save(_cartRef, mostrario: _useMostrario, priceList: _priceList);
    }
    _globalDiscountCtrl.dispose();
    _creditDaysCtrl.dispose();
    _prodSearch.dispose();
    _prodFocus.dispose();
    for (final n in _qtyFocus.values) {
      n.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final colorScheme = Theme.of(context).colorScheme;
    final provider = Provider.of<InventoryProvider>(context);
    final cp = Provider.of<CurrencyProvider>(context);
    final cart = Provider.of<CartProvider>(context);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1100),
        child: SingleChildScrollView(
          child: Column(
          children: [
            if (_newPedido)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: OutlinedButton.icon(
                    onPressed: _importSale,
                    icon: const Icon(Icons.upload_file_rounded, size: 18),
                    label: const Text('Importar venta (PDF / Excel)'),
                  ),
                ),
              ),
            if (_newPedido && _mostrarioAccess)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                child: SegmentedButton<bool>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: false, icon: Icon(Icons.warehouse_outlined), label: Text('Almacén principal')),
                    ButtonSegment(value: true, icon: Icon(Icons.storefront_outlined), label: Text('Mostrario (unidades sueltas)')),
                  ],
                  selected: {_useMostrario},
                  onSelectionChanged: (s) {
                    if (s.first == _useMostrario) return;
                    // los artículos del carrito pertenecen a un almacén: al cambiar se vacía
                    final c = Provider.of<CartProvider>(context, listen: false);
                    final keepId = c.selectedClientId, keepName = c.selectedClientName, keepRif = c.selectedClientRif;
                    c.clear();
                    // con las unidades detalladas, el vendedor predeterminado es Oficina
                    final of = _sellers.where((x) => x.name.trim().toLowerCase() == 'oficina');
                    if (s.first && of.isNotEmpty) c.sellerId = of.first.id;
                    // el cliente se conserva al cambiar de almacén (también en el mostrario) y la venta sale con el vendedor del cliente
                    if (keepId != null) {
                      final cl = provider.clients.where((x) => x.id == keepId).firstOrNull;
                      const ok = true;
                      if (ok) {
                        c.setClient(id: keepId, name: keepName, rif: keepRif);
                        final linked = cl?.sellerId;
                        final sl = linked == null ? null : _sellers.where((x) => x.id == linked).firstOrNull;
                        if (sl != null) {
                          c.sellerId = sl.id;
                          c.sellerName = sl.name;
                        }
                      }
                    }
                    // al entrar al mostrario se vende con Mayor 1; cualquier otra lista es opcional y pide el código de autorización (el selector de lista)
                    setState(() {
                      _useMostrario = s.first;
                      _mostrarioSeller = null;
                      if (s.first) _priceList = 'mayor1';
                    });
                    _loadMostrario();
                    _saveDraftSoon();
                  },
                ),
              ),
            if (_newPedido && _mostrarioAccess && _useMostrario)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                child: DropdownButtonFormField<Seller?>(
                  initialValue: _mostrarioSeller,
                  decoration: const InputDecoration(
                    labelText: 'Mostrario de',
                    helperText: 'Para facturar una muestra que un vendedor tiene en la calle, elígelo aquí',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    const DropdownMenuItem<Seller?>(value: null, child: Text('Mostrario detallados')),
                    for (final s in _sellers) DropdownMenuItem<Seller?>(value: s, child: Text(s.name)),
                  ],
                  onChanged: (s) {
                    if (s?.id == _mostrarioSeller?.id) return;
                    Provider.of<CartProvider>(context, listen: false).clear();
                    setState(() => _mostrarioSeller = s);
                    _loadMostrario();
                  },
                ),
              ),
            Padding(
              padding: EdgeInsets.fromLTRB(20, _newPedido ? 8 : 16, 20, 8),
              child: _buildClientField(context, provider, cart),
            ),
            if (_sellers.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: DropdownButtonFormField<int?>(
                  value: _sellers.any((s) => s.id == cart.sellerId) ? cart.sellerId : null,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: _newPedido ? 'Vendedor (opcional)' : 'Vendedor *',
                    isDense: true,
                    prefixIcon: const Icon(Icons.badge_outlined, size: 18),
                  ),
                  items: [
                    if (_newPedido) const DropdownMenuItem<int?>(value: null, child: Text('Sin vendedor')),
                    ..._sellers.map((s) => DropdownMenuItem<int?>(value: s.id, child: Text(s.name))),
                  ],
                  // si el cliente ya tiene vendedor asignado, el vendedor de la venta es ese y no se cambia aquí (se cambia en el cliente)
                  onChanged: provider.clients.where((c) => c.id == cart.selectedClientId).any((c) => c.sellerId != null)
                      ? null
                      : (v) {
                          cart.sellerId = v;
                          cart.sellerName = v == null ? null : _sellers.firstWhere((s) => s.id == v).name;
                          setState(() {});
                        },
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
              child: Builder(builder: (context) {
                final res = _prodResults(provider, cart);
                final hi = res.isEmpty ? 0 : _hi.clamp(0, res.length - 1);
                return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    const Text('Artículos', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                    const Spacer(),
                    Text('${cart.items.length} en la venta', style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant)),
                  ]),
                  const SizedBox(height: 8),
                  Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                    Expanded(
                      child: Focus(
                        onKeyEvent: (node, event) => KeyEventResult.ignored,
                        child: TextField(
                          controller: _prodSearch,
                          focusNode: _prodFocus,
                          onEditingComplete: () {}, // Enter no le quita el cursor al buscador (así se puede seguir con las flechas)
                          onChanged: (t) => setState(() {
                            _hi = 0;
                            if (t.trim().isNotEmpty) _showAll = false;
                          }),
                          onSubmitted: (_) {
                            if (res.isNotEmpty) {
                              _quickAdd(res[hi]);
                            } else if (_prodSearch.text.trim().isEmpty) {
                              // buscador vacío: Enter despliega todos los productos y el cursor se queda aquí para elegir con las flechas
                              setState(() { _showAll = true; _hi = 0; });
                              WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _prodFocus.requestFocus(); });
                            }
                          },
                          decoration: InputDecoration(
                            hintText: 'Buscar producto para agregar... (↑ ↓ para elegir, Enter para agregar; Enter vacío lista todos)',
                            prefixIcon: const Icon(Icons.search_rounded),
                            isDense: true,
                            suffixIcon: (_prodSearch.text.isNotEmpty || _showAll)
                                ? IconButton(icon: const Icon(Icons.close_rounded, size: 18), onPressed: () => setState(() { _prodSearch.clear(); _hi = 0; _showAll = false; }))
                                : null,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.outlined(
                      onPressed: () => _pasteWhatsAppOrder(provider),
                      icon: const Icon(Icons.content_paste_rounded),
                      tooltip: 'Pegar pedido de WhatsApp',
                      style: IconButton.styleFrom(visualDensity: VisualDensity.compact),
                    ),
                  ]),
                  if (_prodSearch.text.trim().isNotEmpty || _showAll) ...[
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: () => setState(() { _prodSearch.clear(); _hi = 0; _showAll = false; }),
                        icon: const Icon(Icons.close_rounded, size: 16),
                        label: const Text('Cerrar lista (Esc)'),
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                      ),
                    ),
                    if (res.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text('Sin resultados (solo productos con existencia que no estén ya en la venta).', style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant)),
                      )
                    else
                      Column(
                        children: List.generate(res.length, (i) {
                            final p = res[i];
                            final sel = i == hi;
                            final box = p.unitsPerBox;
                            return Container(
                              key: p.id == null ? null : _resKeys.putIfAbsent(p.id!, GlobalKey.new),
                              margin: const EdgeInsets.only(bottom: 6),
                              decoration: BoxDecoration(
                                color: sel ? colorScheme.primaryContainer.withAlpha(110) : colorScheme.surface,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: sel ? colorScheme.primary : colorScheme.outlineVariant.withAlpha(100), width: sel ? 1.6 : 1),
                              ),
                              child: Material(
                                type: MaterialType.transparency,
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(10),
                                  onTap: () => _quickAdd(p),
                                  child: Padding(
                                    padding: const EdgeInsets.all(10),
                                    child: Row(children: [
                                      Expanded(
                                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                          Text.rich(TextSpan(children: [
                                            TextSpan(text: '${p.sku}  ', style: TextStyle(fontWeight: FontWeight.w800, color: colorScheme.primary)),
                                            TextSpan(text: p.name),
                                          ]), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5)),
                                          Text('Existencia: ${_stk(p.quantity, box)}${_otherReserved(p) > 0 ? '  ·  apartado: ${_stk(_otherReserved(p), box)}  ·  disponible: ${_stk(_avail(p), box)}' : ''}  ·  \$${(_useMostrario && box > 1 ? p.price / box : p.price).priceField}${box > 1 && !_useMostrario ? ' /caja' : ' /u'}',
                                              style: TextStyle(fontSize: 11.5, color: colorScheme.onSurfaceVariant)),
                                        ]),
                                      ),
                                      Icon(Icons.add_circle_rounded, color: colorScheme.primary),
                                    ]),
                                  ),
                                ),
                              ),
                            );
                        }),
                      ),
                  ],
                ]);
              }),
            ),
            if (cart.items.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: () async {
                      final ok = await showDialog<bool>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: const Text('Eliminar venta'),
                          content: const Text(
                              '¿Quitar todos los productos de esta venta y salir de ella?'),
                          actions: [
                            TextButton(
                                onPressed: () => Navigator.pop(ctx, false),
                                child: const Text('Cancelar')),
                            FilledButton(
                                onPressed: () => Navigator.pop(ctx, true),
                                child: const Text('Eliminar todo')),
                          ],
                        ),
                      );
                      if (ok == true) cart.clear();
                    },
                    icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                    label: const Text('Eliminar venta'),
                    style: TextButton.styleFrom(
                        foregroundColor: colorScheme.error,
                        visualDensity: VisualDensity.compact),
                  ),
                ),
              ),
            Padding(
              padding: EdgeInsets.zero,
              child: cart.items.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: 40),
                      child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.shopping_cart_outlined,
                              size: 56, color: colorScheme.outlineVariant),
                          const SizedBox(height: 12),
                          Text('Agrega productos a la venta',
                              style: TextStyle(
                                  color: colorScheme.onSurfaceVariant)),
                        ],
                      ),
                    ),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      itemCount: cart.items.length,
                      itemBuilder: (context, index) {
                        final item = cart.items[index];
                        final disc = cart.resolvedDiscount(item);
                        final effPrice = cart.effectivePrice(item);
                        final hasDiscount = disc > 0;
                        final box = item.product.unitsPerBox;
                        final byBox = item.saleMode == 'caja' && box > 1;
                        final step = byBox ? box : 1;
                        final dispQty = byBox ? item.quantity ~/ box : item.quantity;
                        final unitWord = byBox ? '/caja' : '/u';
                        final isGlobal = item.itemDiscount == 0 && cart.globalDiscountPct > 0;
                        final cartRef = Provider.of<CartProvider>(context, listen: false);
                        // mismo aspecto que los artículos de Pedidos: en pantallas anchas todo en UNA línea
                        // (código y nombre con la existencia | precio | cantidad | subtotal | eliminar); en el celular, dos filas
                        final moneyFmt = NumberFormat('#,##0.00', 'es');
                        final over = item.quantity > _avail(item.product);
                        void setQty(int n) {
                          // existencia: lo que hay menos lo de otras líneas del mismo producto
                          final others = cartRef.items.asMap().entries
                              .where((e) => e.key != index && e.value.product.id == item.product.id)
                              .fold<int>(0, (a, e) => a + e.value.quantity);
                          final maxUnits = _avail(item.product) - others;
                          var units = n * step;
                          if (units > maxUnits) {
                            NotificationHelper.showError(context, message: 'Existencia insuficiente (disponible: ${_stk(maxUnits, box)})');
                            units = (maxUnits ~/ step) * step;
                            if (units < step) return;
                          }
                          cartRef.updateAt(index, item.copyWith(quantity: units));
                        }

                        Widget priceBtn() => InkWell(
                              onTap: () => _showEditItemDialog(index),
                              borderRadius: BorderRadius.circular(6),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
                                child: Row(mainAxisSize: MainAxisSize.min, children: [
                                  Text('\$${moneyFmt.format(effPrice * (byBox ? box : 1))}',
                                      style: TextStyle(fontSize: 12.5, color: colorScheme.primary, fontWeight: FontWeight.w700, decoration: TextDecoration.underline)),
                                  if (hasDiscount) Text(' -${disc.toStringAsFixed(0)}%', style: TextStyle(fontSize: 11, color: colorScheme.onSurfaceVariant)),
                                  const SizedBox(width: 3),
                                  Icon(Icons.edit_rounded, size: 13, color: colorScheme.primary),
                                ]),
                              ),
                            );
                        Widget stepper() => Row(mainAxisSize: MainAxisSize.min, children: [
                              IconButton(
                                onPressed: () {
                                  if (item.quantity <= step) {
                                    cartRef.removeAt(index);
                                  } else {
                                    cartRef.updateAt(index, item.copyWith(quantity: item.quantity - step));
                                  }
                                },
                                icon: const Icon(Icons.remove_circle_outline, size: 20),
                                visualDensity: VisualDensity.compact,
                              ),
                              QtyField(
                                value: dispQty,
                                focusNode: _qtyNode(item.product.id ?? index),
                                onChanged: setQty,
                                onSubmit: () => _prodFocus.requestFocus(),
                              ),
                              IconButton(
                                onPressed: () => cartRef.updateAt(index, item.copyWith(quantity: item.quantity + step)),
                                icon: const Icon(Icons.add_circle_outline, size: 20),
                                visualDensity: VisualDensity.compact,
                              ),
                            ]);
                        Widget deleteBtn() => IconButton(
                              onPressed: () => cartRef.removeAt(index),
                              icon: const Icon(Icons.delete_outline_rounded, size: 20),
                              tooltip: 'Quitar de la venta',
                              visualDensity: VisualDensity.compact,
                            );
                        Widget nameBlock() => Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text.rich(
                                  TextSpan(children: [
                                    TextSpan(text: '${item.product.sku}  ', style: TextStyle(fontWeight: FontWeight.w800, color: colorScheme.primary)),
                                    TextSpan(text: item.product.name),
                                  ]),
                                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5),
                                ),
                                Padding(
                                  padding: const EdgeInsets.only(top: 2),
                                  child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
                                    Text(
                                      'Existencia: ${_stk(item.product.quantity, box)}${_otherReserved(item.product) > 0 ? ' · apartado: ${_stk(_otherReserved(item.product), box)} · disponible: ${_stk(_avail(item.product), box)}' : ''}${over ? ' · ¡excede lo disponible!' : ''}',
                                      style: TextStyle(fontSize: 11.5, fontWeight: over ? FontWeight.w800 : FontWeight.w500, color: over ? colorScheme.error : colorScheme.onSurfaceVariant),
                                    ),
                                    // el almacén elegido arriba decide cómo se vende (principal: cajas; mostrario: unidades): ya no se cambia por línea
                                    if (item.saleMode != null && box > 1)
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                        decoration: BoxDecoration(color: byBox ? colorScheme.primaryContainer : colorScheme.tertiaryContainer, borderRadius: BorderRadius.circular(6)),
                                        child: Text(byBox ? 'CAJA x$box' : 'UNIDAD', style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w800)),
                                      ),
                                  ]),
                                ),
                              ],
                            );
                        return Container(
                          margin: const EdgeInsets.only(bottom: 6),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: colorScheme.primaryContainer.withAlpha(50),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: colorScheme.outlineVariant.withAlpha(100)),
                          ),
                          child: LayoutBuilder(builder: (context, bx) {
                            if (bx.maxWidth >= 600) {
                              return Row(children: [
                                Expanded(child: nameBlock()),
                                const SizedBox(width: 10),
                                SizedBox(width: 92, child: Align(alignment: Alignment.centerRight, child: priceBtn())),
                                stepper(),
                                SizedBox(
                                  width: 86,
                                  child: Text('\$${moneyFmt.format(effPrice * item.quantity)}',
                                      textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                                ),
                                deleteBtn(),
                              ]);
                            }
                            return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Padding(padding: const EdgeInsets.only(top: 4), child: nameBlock()),
                              Row(children: [priceBtn(), const Spacer(), stepper(), deleteBtn()]),
                            ]);
                          }),
                        );
                      },
                    ),
            ),
            // el panel de pago y totales se ve siempre (con la venta vacía, el botón de enviar queda desactivado)
            Container(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                decoration: BoxDecoration(
                  color: Theme.of(context).cardTheme.color ?? Colors.white,
                  borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(24),
                    topRight: Radius.circular(24),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withAlpha(10),
                      blurRadius: 10,
                      offset: const Offset(0, -4),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // ── Pago: crédito/contado, días o método, descuento y fecha (mismo orden que en Pedidos) ──
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: colorScheme.surfaceContainerHighest.withAlpha(70),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: colorScheme.outlineVariant.withAlpha(100)),
                      ),
                      child: Wrap(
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
                            selected: {cart.isCredit},
                            onSelectionChanged: (v) => Provider.of<CartProvider>(context, listen: false).setCredit(isCredit: v.first, days: cart.creditDays),
                          ),
                          if (cart.isCredit)
                            SizedBox(
                              width: 130,
                              child: TextField(
                                controller: _creditDaysCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: 'Días de crédito', isDense: true, border: OutlineInputBorder()),
                                onChanged: (v) => Provider.of<CartProvider>(context, listen: false).setCredit(isCredit: true, days: int.tryParse(v) ?? 30),
                              ),
                            )
                          else
                            Row(mainAxisSize: MainAxisSize.min, children: [
                        // Botón de método de pago compacto
                        Consumer<CurrencyProvider>(
                          builder: (context, cp2, _) {
                            final selected = cart.paymentMethod;
                            return InkWell(
                              borderRadius: BorderRadius.circular(20),
                              onTap: () => _showPaymentMethodPicker(context, cart, cp2),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                                decoration: BoxDecoration(
                                  color: selected != null ? colorScheme.primary : colorScheme.surfaceContainerHighest,
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                    color: selected != null ? colorScheme.primary : colorScheme.outlineVariant,
                                    width: 1.5,
                                  ),
                                ),
                                child: Row(mainAxisSize: MainAxisSize.min, children: [
                                  MethodIcon(
                                    selected ?? '',
                                    selected != null ? _paymentMethodIcon(selected) : Icons.account_balance_wallet_outlined,
                                    size: 14,
                                    color: selected != null ? colorScheme.onPrimary : colorScheme.onSurfaceVariant,
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    selected ?? 'Método de pago',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: selected != null ? FontWeight.w600 : FontWeight.normal,
                                      color: selected != null ? colorScheme.onPrimary : colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Icon(Icons.arrow_drop_down,
                                      size: 16,
                                      color: selected != null ? colorScheme.onPrimary : colorScheme.onSurfaceVariant),
                                ]),
                              ),
                            );
                          },
                        ),
                        IconButton(
                          icon: Icon(Icons.tune_outlined, size: 18, color: colorScheme.onSurfaceVariant),
                          tooltip: 'Gestionar métodos de pago',
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                          onPressed: () => _showManagePaymentMethodsSheet(context),
                        ),
                            ]),
                          PriceListPicker(value: _priceList, what: 'Venta nueva', onChanged: _setPriceList, describe: _describirLista, productIds: () => cart.items.map((i) => i.product.id).whereType<int>()),
                          SizedBox(
                            width: 120,
                            child: TextField(
                              controller: _globalDiscountCtrl,
                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              decoration: const InputDecoration(labelText: 'Descuento (%)', isDense: true, border: OutlineInputBorder()),
                              onChanged: (v) {
                                final pct = (double.tryParse(v) ?? 0.0).clamp(0.0, 100.0);
                                Provider.of<CartProvider>(context, listen: false).setGlobalDiscount(pct);
                              },
                            ),
                          ),
                          InkWell(
                            onTap: () async {
                              final picked = await showDatePicker(
                                context: context,
                                initialDate: _saleDate,
                                firstDate: DateTime(2020),
                                lastDate: DateTime.now(),
                              );
                              if (picked != null) setState(() => _saleDate = picked);
                            },
                            borderRadius: BorderRadius.circular(8),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
                              decoration: BoxDecoration(
                                border: Border.all(color: colorScheme.outline.withOpacity(0.5)),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Row(mainAxisSize: MainAxisSize.min, children: [
                                Icon(Icons.calendar_today_rounded, size: 14, color: colorScheme.primary),
                                const SizedBox(width: 4),
                                Text(
                                  '${_saleDate.day.toString().padLeft(2, '0')}/${_saleDate.month.toString().padLeft(2, '0')}/${_saleDate.year}',
                                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                                ),
                              ]),
                            ),
                          ),
                        ],
                      ),
                    ),
                    // Comprobante de pago (solo si hay método seleccionado; al
                    // revisar un pedido antes de enviarlo a Almacén, solo si es
                    // de contado: queda guardado en el pedido).
                    if (cart.paymentMethod != null && (!widget.preApprovalMode || !cart.isCredit))
                      ReceiptPickerWidget(
                        key: ValueKey(cart.paymentMethod),
                        currentUrl: cart.receiptUrl,
                        onUploaded: (url) => Provider.of<CartProvider>(context, listen: false).setReceiptUrl(url),
                        onRemoved: () => Provider.of<CartProvider>(context, listen: false).setReceiptUrl(null),
                      ),
                    // ── Crédito del cliente ──
                    Builder(builder: (context) {
                      _scheduleCredit(cart);
                      final c = _credit;
                      if (cart.selectedClientId == null || c == null) return const SizedBox.shrink();
                      return Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: ClientCreditCard(
                          credit: c,
                          isCredit: cart.isCredit,
                          orderTotal: cart.total,
                          onEdit: !_canEditCredit
                              ? null
                              : () async {
                                  final ok = await editClientCredit(context, cart.selectedClientId!, limit: c.creditLimit, days: c.creditDays);
                                  if (ok && mounted) setState(() => _creditRefresh++);
                                },
                        ),
                      );
                    }),
                    ClientFavorBanner(clientId: cart.selectedClientId, total: cart.total, isCredit: cart.isCredit, margin: const EdgeInsets.only(top: 12)),
                    const SizedBox(height: 12),
                    // ── Subtotal, peso y total ──
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(color: colorScheme.surfaceContainerHighest.withAlpha(70), borderRadius: BorderRadius.circular(12)),
                      child: Builder(builder: (context) {
                        final kg = cart.items.fold<double>(0, (a, i) => a + i.quantity * (i.product.unitWeightKg ?? 0));
                        Widget line(String k, Widget v, {bool bold = false}) => Padding(
                              padding: const EdgeInsets.symmetric(vertical: 2),
                              child: Row(children: [
                                Expanded(child: Text(k, style: TextStyle(fontSize: bold ? 14 : 13.5, fontWeight: bold ? FontWeight.w800 : FontWeight.w500))),
                                v,
                              ]),
                            );
                        return Column(children: [
                          line('Subtotal', PriceText(formatted: cp.format(cart.subtotal), style: const TextStyle(fontSize: 13.5))),
                          if (cart.subtotal > cart.total + 0.004)
                            line('Descuento', PriceText(formatted: '−${cp.format(cart.subtotal - cart.total)}', style: TextStyle(fontSize: 13.5, color: colorScheme.error))),
                          line('Peso total', Text(fmtKg(kg), style: const TextStyle(fontSize: 13.5))),
                          const Divider(height: 10),
                          line('Total', PriceText(formatted: cp.format(cart.total), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: colorScheme.primary)), bold: true),
                        ]);
                      }),
                    ),
                    const SizedBox(height: 12),
                    Row(children: [
                      // en el mostrario se vende por unidad y los pedidos se manejan en cajas: ahí solo se factura
                      if (_newPedido && !_useMostrario) ...[
                        Expanded(
                          child: SizedBox(
                            height: 50,
                            child: OutlinedButton(
                              onPressed: _isProcessing || cart.items.isEmpty ? null : () => _sendToAlmacen(cart, approve: false),
                              child: const Text('Guardar pedido'),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                      ],
                      Expanded(
                        child: SizedBox(
                      height: 50,
                      child: Builder(builder: (_) {
                        // cliente con restricción de crédito (también en el mostrario): a crédito o de contado se factura igual, con la autorización por código OTP, tenga o no dinero en tránsito
                        final restricted = (widget.preApprovalMode || _newPedido) && (_credit?.blocked ?? false);
                        final askOtp = restricted && _newPedido && !_useMostrario && widget.sourcePedidoId == null;
                        final askOtpMos = restricted && _newPedido && _useMostrario;
                        return ElevatedButton.icon(
                        onPressed: _isProcessing || cart.items.isEmpty
                            ? null
                            : askOtp
                                ? () => _requestCreditOtp(cart)
                            : askOtpMos
                                ? () => _sellFromMostrario(cart)
                            : (_newPedido && _useMostrario)
                                ? () => _sellFromMostrario(cart)
                                : (widget.preApprovalMode || _newPedido)
                                ? () => _sendToAlmacen(cart)
                                : () => _showConfirmDialog(provider, cart, _saleDate),
                        icon: _isProcessing
                            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                            : Icon((askOtp || askOtpMos) ? Icons.verified_user_outlined : (_newPedido && _useMostrario) ? Icons.receipt_long_rounded : (widget.preApprovalMode || _newPedido) ? Icons.warehouse_rounded : Icons.shopping_cart_checkout_rounded),
                        label: Text(_isProcessing
                            ? 'Procesando...'
                            : (askOtp || askOtpMos) ? 'Pedir autorización (código)' : (_newPedido && _useMostrario) ? 'Facturar desde el mostrario' : (widget.preApprovalMode || _newPedido) ? 'Enviar a Almacén' : 'Realizar Venta'),
                      );
                      }),
                    ),
                      ),
                    ]),
                  ],
                ),
              ),
          ],
        ),
        ),
      ),
    );
  }

  Widget _buildClientField(BuildContext context, InventoryProvider provider, CartProvider cart) {
    final colorScheme = Theme.of(context).colorScheme;
    final hasClient = provider.clients.any((c) => c.id == cart.selectedClientId);
    final selectedClient = hasClient
        ? provider.clients.firstWhere((c) => c.id == cart.selectedClientId)
        : null;
    final initials = selectedClient == null
        ? ''
        : selectedClient.name.trim().split(' ').take(2).map((w) => w.isNotEmpty ? w[0] : '').join().toUpperCase();

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colorScheme.outline.withAlpha(60)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        children: [
          if (selectedClient != null)
            Container(width: 4, color: colorScheme.primary),
          Expanded(
            child: InkWell(
              onTap: () => _showClientPickerSheet(context, provider, cart),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                child: selectedClient == null
                    ? Row(
                        children: [
                          Icon(Icons.person_outline_rounded, color: colorScheme.onSurfaceVariant),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text('Seleccionar cliente',
                                style: TextStyle(color: colorScheme.onSurfaceVariant, fontSize: 14)),
                          ),
                          Icon(Icons.arrow_drop_down_rounded, color: colorScheme.onSurfaceVariant),
                        ],
                      )
                    : Row(
                        children: [
                          Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(color: colorScheme.primaryContainer, shape: BoxShape.circle),
                            alignment: Alignment.center,
                            child: Text(initials, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: colorScheme.primary)),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(selectedClient.name,
                                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                                overflow: TextOverflow.ellipsis),
                          ),
                          if (selectedClient.rif != null && selectedClient.rif!.isNotEmpty) ...[
                            const SizedBox(width: 8),
                            Container(width: 1, height: 16, color: colorScheme.primary.withOpacity(0.4)),
                            const SizedBox(width: 8),
                            Text(selectedClient.rif!, style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant)),
                          ],
                          const SizedBox(width: 4),
                          Icon(Icons.arrow_drop_down_rounded, color: colorScheme.onSurfaceVariant),
                        ],
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showClientPickerSheet(BuildContext context, InventoryProvider provider, CartProvider cart) {
    bool elegido = false;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PersonPickerScreen(
          title: 'Seleccionar cliente',
          // Los clientes por aprobar (creados por un vendedor) aún no se pueden usar.
          people: provider.clients
              .where((c) => !c.isPending && c.active)
              .map((c) => PickablePerson(id: c.id!, name: c.name, rif: c.rif))
              .toList(),
          selectedId: cart.selectedClientId,
          onSelected: (person) {
            elegido = true;
            final c = Provider.of<CartProvider>(context, listen: false);
            c.setClient(
              id: person.id,
              name: person.name,
              rif: person.rif,
            );
            // Al elegir un cliente se pone el vendedor al que está enlazado.
            final linked = provider.clients.where((x) => x.id == person.id).firstOrNull?.sellerId;
            if (linked != null) {
              final seller = _sellers.where((s) => s.id == linked).firstOrNull;
              if (seller != null) {
                c.sellerId = seller.id;
                c.sellerName = seller.name;
                if (mounted) setState(() {});
              }
            }
          },
        ),
      ),
    ).then((_) {
      // al volver con un cliente recién elegido, el siguiente Enter ya va directo a buscar productos
      if (elegido && mounted) _prodFocus.requestFocus();
    });
  }

  void _showAddProductDialog(InventoryProvider provider) {
    final searchController = TextEditingController();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => KeyboardInset(child: Builder(builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            final query = searchController.text.toLowerCase();
            final available = _useMostrario
                ? provider.activeProducts
                    .where((p) => (_mosMap[p.id] ?? 0) > 0 && (query.isEmpty || p.name.toLowerCase().contains(query) || p.sku.toLowerCase().contains(query)))
                    .map((p) => p.copyWith(quantity: _mosMap[p.id]!)) // la existencia que se ve y se valida es la del mostrario
                    .toList()
                : provider.activeProducts.where((p) {
                    final matches = query.isEmpty ||
                        p.name.toLowerCase().contains(query) ||
                        p.sku.toLowerCase().contains(query);
                    return matches && p.quantity > 0;
                  }).toList();

            return DraggableScrollableSheet(
              initialChildSize: 0.85,
              maxChildSize: 0.95,
              minChildSize: 0.4,
              expand: false,
              builder: (context, scrollController) {
                return Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    children: [
                      Container(
                          width: 40,
                          height: 4,
                          decoration: BoxDecoration(
                              color: Theme.of(context)
                                  .colorScheme
                                  .outlineVariant,
                              borderRadius: BorderRadius.circular(2))),
                      const SizedBox(height: 16),
                      TextField(
                        controller: searchController,
                        decoration: const InputDecoration(
                            hintText: 'Buscar producto...',
                            prefixIcon: Icon(Icons.search_rounded)),
                        onChanged: (_) => setModalState(() {}),
                      ),
                      const SizedBox(height: 12),
                      Expanded(
                        child: ListView.builder(
                          controller: scrollController,
                          itemCount: available.length,
                          itemBuilder: (context, index) {
                            final product = available[index];
                            final cp = Provider.of<CurrencyProvider>(context,
                                listen: false);
                            final colorScheme = Theme.of(context).colorScheme;
                            final isLowStock = product.quantity <= product.minStock;
                            final stockColor = isLowStock ? const Color(0xFFEF9F27) : const Color(0xFF639922);
                            final badgeBg = isLowStock ? const Color(0xFFFAEEDA) : const Color(0xFFEAF3DE);
                            final badgeFg = isLowStock ? const Color(0xFF854F0B) : const Color(0xFF27500A);
                            return Container(
                              margin: const EdgeInsets.only(bottom: 8),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: colorScheme.outlineVariant.withAlpha(100)),
                              ),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(14),
                                onTap: () {
                                  Navigator.pop(ctx);
                                  _showQuantityDialog(product);
                                },
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                                  child: Row(
                                    children: [
                                      Container(
                                        width: 8, height: 8,
                                        margin: const EdgeInsets.only(right: 10),
                                        decoration: BoxDecoration(color: stockColor, shape: BoxShape.circle),
                                      ),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(product.name,
                                                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                                                maxLines: 1, overflow: TextOverflow.ellipsis),
                                            const SizedBox(height: 4),
                                            Row(
                                              children: [
                                                Text(_stk(product.quantity, product.unitsPerBox),
                                                    style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant)),
                                                const SizedBox(width: 6),
                                                Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                                  decoration: BoxDecoration(
                                                    color: badgeBg,
                                                    borderRadius: BorderRadius.circular(8),
                                                  ),
                                                  child: Text(isLowStock ? 'existencia baja' : 'en existencia',
                                                      style: TextStyle(fontSize: 10, color: badgeFg, fontWeight: FontWeight.w600)),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      PriceText(
                                        formatted: cp.format(product.price),
                                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: colorScheme.primary),
                                      ),
                                      const SizedBox(width: 10),
                                      Container(
                                        width: 30, height: 30,
                                        decoration: BoxDecoration(color: colorScheme.primary.withOpacity(0.1), shape: BoxShape.circle),
                                        child: Icon(Icons.add_rounded, size: 18, color: colorScheme.primary),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        );
      })),
    );
  }

  void _showQuantityDialog(Product product) {
    final qtyController = TextEditingController();
    final priceController = TextEditingController(
        text: (_tierFor(product) / (_useMostrario && product.unitsPerBox > 1 ? product.unitsPerBox : 1)).priceField);
    final discountController = TextEditingController(text: '0');
    // 'caja' o 'unidad'. Solo aplica si el producto se vende por caja
    // (unitsPerBox > 1); por defecto arranca en caja porque así es como
    // llegan normalmente del proveedor.
    String saleMode = product.unitsPerBox > 1 && !_useMostrario ? 'caja' : 'unidad';

    final qtyFocus = FocusNode();
    final priceFocus = FocusNode();
    final discountFocus = FocusNode();

    qtyFocus.addListener(() {
      if (qtyFocus.hasFocus) {
        qtyController.selection = TextSelection(
          baseOffset: 0,
          extentOffset: qtyController.text.length,
        );
      }
    });

    qtyFocus.onKeyEvent = (_, event) {
      if (event is KeyDownEvent &&
          event.logicalKey == LogicalKeyboardKey.arrowDown) {
        priceFocus.requestFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    };

    priceFocus.onKeyEvent = (_, event) {
      if (event is KeyDownEvent) {
        if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
          qtyFocus.requestFocus();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
          discountFocus.requestFocus();
          return KeyEventResult.handled;
        }
      }
      return KeyEventResult.ignored;
    };

    discountFocus.onKeyEvent = (_, event) {
      if (event is KeyDownEvent &&
          event.logicalKey == LogicalKeyboardKey.arrowUp) {
        priceFocus.requestFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    };

    WidgetsBinding.instance.addPostFrameCallback((_) {
      Future.delayed(const Duration(milliseconds: 500), () {
        if (qtyFocus.canRequestFocus) qtyFocus.requestFocus();
      });
    });

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final cp =
                Provider.of<CurrencyProvider>(context, listen: false);

            double effectivePrice() {
              final price = double.tryParse(priceController.text) ?? 0;
              final pct = (double.tryParse(discountController.text) ?? 0).clamp(0.0, 100.0);
              return price * (1.0 - pct / 100.0);
            }

            final sellsByBox = product.unitsPerBox > 1;

            // Existencia menos lo que ya hay de este producto en el carrito.
            int availableStock() {
              final inCart = Provider.of<CartProvider>(context, listen: false)
                  .items
                  .where((i) => i.product.id == product.id)
                  .fold<int>(0, (a, i) => a + i.quantity);
              return _avail(product) - inCart;
            }

            bool overStock() {
              final q = int.tryParse(qtyController.text.isEmpty ? '1' : qtyController.text) ?? 0;
              final req = sellsByBox && saleMode == 'caja' ? q * product.unitsPerBox : q;
              return req > availableStock();
            }

            void tryAdd() {
              final qty = int.tryParse(qtyController.text.isEmpty ? '1' : qtyController.text);
              final enteredPrice = double.tryParse(priceController.text);
              final disc = (double.tryParse(discountController.text) ?? 0.0).clamp(0.0, 100.0);
              if (sellsByBox && saleMode.isEmpty) return;
              if (qty == null || qty <= 0 || enteredPrice == null || enteredPrice < 0) return;
              // El precio ingresado es "por caja" o "por unidad" según el
              // modo elegido; el carrito siempre trabaja en unidades reales.
              final realQty = sellsByBox && saleMode == 'caja' ? qty * product.unitsPerBox : qty;
              final unitPrice = sellsByBox && saleMode == 'caja' ? enteredPrice / product.unitsPerBox : enteredPrice;
              if (realQty > availableStock()) {
                NotificationHelper.showError(context, message: 'Existencia insuficiente (disponible: ${_stk(availableStock(), product.unitsPerBox)})');
                return;
              }
              Provider.of<CartProvider>(context, listen: false).addItem(CartItem(
                product: product,
                quantity: realQty,
                unitPrice: unitPrice,
                itemDiscount: disc,
                saleMode: sellsByBox ? saleMode : null,
              ));
              Navigator.pop(ctx);
            }

            return AlertDialog(
              title: Text(product.name),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (sellsByBox) ...[
                      SegmentedButton<String>(
                        segments: [
                          if (!_useMostrario) ButtonSegment(value: 'caja', label: Text('Caja x${product.unitsPerBox}')),
                          if (_useMostrario) const ButtonSegment(value: 'unidad', label: Text('Unidad x1')),
                        ],
                        selected: saleMode.isEmpty ? <String>{} : {saleMode},
                        emptySelectionAllowed: true,
                        onSelectionChanged: (s) => setDialogState(() {
                          if (s.isEmpty) return;
                          saleMode = s.first;
                          priceController.text = (saleMode == 'caja'
                                  ? _tierFor(product)
                                  : _tierFor(product) / product.unitsPerBox)
                              .priceField;
                        }),
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (sellsByBox && saleMode.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        child: Text('Elige primero cómo se vende este producto: por caja o por unidad.',
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.error)),
                      )
                    else ...[
                    TextField(
                      controller: qtyController,
                      focusNode: qtyFocus,
                      decoration: InputDecoration(
                          labelText: sellsByBox && saleMode == 'caja' ? 'Cantidad de cajas' : 'Cantidad',
                          hintText: '1'),
                      keyboardType: TextInputType.number,
                      textInputAction: TextInputAction.next,
                      onSubmitted: (_) => priceFocus.requestFocus(),
                      onChanged: (_) => setDialogState(() {}),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Builder(builder: (_) {
                          final q = int.tryParse(qtyController.text.trim()) ?? 0;
                          final req = sellsByBox && saleMode == 'caja' ? q * product.unitsPerBox : q;
                          final remaining = availableStock() - req;
                          final err = Theme.of(context).colorScheme.error;
                          final eq = !sellsByBox || q == 0
                              ? ''
                              : saleMode == 'caja'
                                  ? '$q caja${q == 1 ? '' : 's'} = ${q * product.unitsPerBox} unidades\n'
                                  : '';
                          final String stockTxt;
                          if (q == 0) {
                            stockTxt = 'Existencia: ${_stk(availableStock(), product.unitsPerBox)}';
                          } else if (remaining < 0) {
                            stockTxt = 'Solo hay ${_stk(availableStock(), product.unitsPerBox)} disponibles. No puedes facturar más que la existencia.';
                          } else if (remaining == 0) {
                            stockTxt = 'Existencia: 0 — con esta cantidad el producto queda agotado.';
                          } else {
                            stockTxt = 'Existencia: ${_stk(remaining, product.unitsPerBox)} (de ${_stk(availableStock(), product.unitsPerBox)})';
                          }
                          return Text('$eq$stockTxt',
                              style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: q > 0 && remaining <= 0 ? err : null));
                        }),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: priceController,
                      focusNode: priceFocus,
                      decoration: InputDecoration(
                          labelText: sellsByBox
                              ? (saleMode == 'caja' ? 'Precio de venta (por caja)' : 'Precio de venta (por unidad)')
                              : 'Precio de venta',
                          prefixText: '\$ '),
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      textInputAction: TextInputAction.next,
                      onSubmitted: (_) => discountFocus.requestFocus(),
                      onChanged: (_) => setDialogState(() {}),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: discountController,
                      focusNode: discountFocus,
                      decoration: const InputDecoration(
                        labelText: 'Descuento por unidad',
                        suffixText: '%',
                        hintText: '0',
                      ),
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => tryAdd(),
                      onChanged: (_) => setDialogState(() {}),
                    ),
                    const SizedBox(height: 16),
                    // Vista previa del precio final
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        color: Theme.of(context)
                            .colorScheme
                            .primaryContainer
                            .withAlpha(100),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(sellsByBox && saleMode == 'caja' ? 'Precio final/caja:' : 'Precio final/u:',
                              style: TextStyle(
                                  fontSize: 13,
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant)),
                          Text(
                            cp.format(effectivePrice()),
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color:
                                  Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Cancelar')),
                ElevatedButton(
                  onPressed: (sellsByBox && saleMode.isEmpty) || overStock() ? null : tryAdd,
                  child: const Text('Agregar'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  void _showEditItemDialog(int index) {
    final cart = Provider.of<CartProvider>(context, listen: false);
    final item = cart.items[index];
    final qtyController =
        TextEditingController(text: '${item.quantity}');
    final priceController =
        TextEditingController(text: item.unitPrice.priceField);
    final discountController =
        TextEditingController(text: item.itemDiscount.toStringAsFixed(0));

    WidgetsBinding.instance.addPostFrameCallback((_) {
      qtyController.selection = TextSelection(baseOffset: 0, extentOffset: qtyController.text.length);
    });

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final cp =
                Provider.of<CurrencyProvider>(context, listen: false);

            double previewPrice() {
              final price = double.tryParse(priceController.text) ?? 0;
              final pct = (double.tryParse(discountController.text) ?? 0)
                  .clamp(0.0, 100.0);
              return price * (1.0 - pct / 100.0);
            }

            void trySave() {
              final qty = int.tryParse(qtyController.text);
              final price = double.tryParse(priceController.text);
              final disc = (double.tryParse(discountController.text) ?? 0.0)
                  .clamp(0.0, 100.0);
              if (qty == null || qty <= 0 || price == null || price < 0)
                return;
              if (qty > _avail(item.product)) {
                NotificationHelper.showError(context, message: 'Existencia insuficiente (disponible: ${fmtQty(_avail(item.product))})');
                return;
              }
              Provider.of<CartProvider>(context, listen: false).updateAt(index, CartItem(
                product: item.product,
                quantity: qty,
                unitPrice: price,
                itemDiscount: disc,
              ));
              Navigator.pop(ctx);
            }

            return AlertDialog(
              title: Text(item.product.name),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: qtyController,
                      decoration:
                          const InputDecoration(labelText: 'Cantidad'),
                      keyboardType: TextInputType.number,
                      autofocus: true,
                      onChanged: (_) => setDialogState(() {}),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: priceController,
                      decoration: const InputDecoration(
                          labelText: 'Precio de venta',
                          prefixText: '\$ '),
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      onChanged: (_) => setDialogState(() {}),
                    ),
                    if ((item.product.priceDeterioro ?? 0) > 0) ...[
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton.icon(
                          onPressed: () => setDialogState(() {
                            final box = item.product.unitsPerBox;
                            final perUnit = box > 1 ? item.product.priceDeterioro! / box : item.product.priceDeterioro!;
                            priceController.text = perUnit.priceField;
                            discountController.text = '0';
                          }),
                          icon: const Icon(Icons.broken_image_outlined, size: 16),
                          label: Text('Usar precio por deterioro (\$${item.product.priceDeterioro!.toStringAsFixed(2)})'),
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    TextField(
                      controller: discountController,
                      decoration: const InputDecoration(
                        labelText: 'Descuento por unidad',
                        suffixText: '%',
                        hintText: '0',
                      ),
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      onChanged: (_) => setDialogState(() {}),
                    ),
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        color: Theme.of(context)
                            .colorScheme
                            .primaryContainer
                            .withAlpha(100),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('Precio final/u:',
                              style: TextStyle(
                                  fontSize: 13,
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant)),
                          Text(
                            cp.format(previewPrice()),
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Cancelar')),
                ElevatedButton(
                  onPressed: trySave,
                  child: const Text('Guardar'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  /// Aviso de crédito disponible / facturas vencidas del cliente
  /// seleccionado — solo en el modo de revisión previa a Almacén, para
  /// que Oficina vea esto antes de aprobar el pedido, no después.
  Widget _buildCreditPanel(CartProvider cart, ColorScheme colorScheme) {
    final clientId = cart.selectedClientId;
    if (clientId == null) return const SizedBox.shrink();
    return FutureBuilder<List<dynamic>>(
      future: Future.wait([
        SupabaseService.getClientCreditLimit(clientId),
        SupabaseService.getCuentasPorCobrar(),
      ]),
      builder: (context, snapshot) {
        if (!snapshot.hasData) return const SizedBox.shrink();
        final creditLimit = snapshot.data![0] as double?;
        final cxc = (snapshot.data![1] as List<CuentaPorCobrar>)
            .where((c) => c.clientId == clientId)
            .toList();
        final balance = cxc.where((c) => !c.isPaid).fold(0.0, (s, c) => s + c.balance);
        final hasOverdue = cxc.any((c) => c.isOverdue);
        final available = creditLimit != null ? creditLimit - balance : null;
        if (creditLimit == null && !hasOverdue) return const SizedBox.shrink();
        return Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: hasOverdue ? const Color(0xFFFFEBEE) : colorScheme.surfaceContainerHighest.withAlpha(120),
            borderRadius: BorderRadius.circular(10),
            border: hasOverdue ? Border.all(color: const Color(0xFFE57373)) : null,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (creditLimit != null)
                Text('Crédito disponible: \$${available!.toStringAsFixed(2)} de \$${creditLimit.toStringAsFixed(2)}',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600,
                        color: available < 0 ? const Color(0xFFC62828) : null)),
              if (hasOverdue) ...[
                const SizedBox(height: 4),
                const Row(children: [
                  Icon(Icons.warning_amber_rounded, size: 16, color: Color(0xFFC62828)),
                  SizedBox(width: 6),
                  Expanded(child: Text('Este cliente tiene facturas vencidas.',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Color(0xFFC62828)))),
                ]),
              ],
            ],
          ),
        );
      },
    );
  }

  /// Venta nueva desde el panel: ya no factura; toma el pedido (con o sin vendedor) y lo envía a Almacén. Facturar ocurre después, sobre el pedido preparado.
  bool get _newPedido => !widget.preApprovalMode && widget.sourcePedidoId == null && widget.preloadedItems == null;

  /// Cliente con restricción de crédito y venta de contado: el pedido se guarda como Nuevo, se envía un código OTP al autorizador elegido
  /// (los que se configuran en Configuración > Seguridad > Autorizaciones con código) y, con el código, se aprueba y pasa a Almacén.
  Future<void> _requestCreditOtp(CartProvider cart) async {
    if (!cart.hasItems || cart.selectedClientId == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Elige un cliente y agrega artículos.')));
      return;
    }
    final conflict = _sellerConflict(cart);
    if (conflict != null) {
      NotificationHelper.showError(context, message: conflict);
      return;
    }
    for (final i in cart.items) {
      if (i.product.unitsPerBox > 1 && i.saleMode != 'caja') {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('"${i.product.name}": los pedidos se manejan en cajas. Cambia la línea a Caja.')));
        return;
      }
    }
    final reasons = _credit?.reasons.join(' · ') ?? '';
    final note = cart.isCredit ? 'Crédito autorizado con código' : 'Venta de contado a cliente con restricción de crédito';
    if (_isProcessing) return;
    setState(() => _isProcessing = true);
    try {
      final items = cart.items.map((i) {
        final box = i.product.unitsPerBox;
        final byBox = box > 1;
        return {
          'product_id': i.product.id,
          'product_name': i.product.name,
          'product_sku': i.product.sku,
          'quantity': byBox ? i.quantity ~/ box : i.quantity,
          'unit_price': byBox ? i.unitPrice * box : i.unitPrice,
        };
      }).toList();
      final sellerId = cart.sellerId;
      final r = await SupabaseService.createPedidoForAlmacen(
        clientId: cart.selectedClientId!,
        clientName: cart.selectedClientName ?? '',
        clientRif: cart.selectedClientRif,
        sellerId: sellerId,
        items: items,
        discountPercent: cart.globalDiscountPct,
        isCredit: cart.isCredit,
        creditDays: cart.isCredit ? cart.creditDays : null,
        paymentMethod: cart.paymentMethod,
        receiptUrl: cart.receiptUrl,
        total: cart.total,
        approve: false, // queda como Nuevo mientras llega la autorización
      );
      if (!mounted) return;
      final approvers = await SupabaseService.getPedidoApprovers();
      String? codeId;
      if (approvers.isNotEmpty) {
        if (!mounted) return;
        final amount = '\$${cart.total.toStringAsFixed(2)}';
        codeId = await showDialog<String>(
          context: context,
          barrierDismissible: false,
          builder: (_) => ApproveCodeDialog(
            isPedido: true,
            approvers: approvers,
            payload: {'kind': 'pedido_credito', 'ref': r.id},
            summary: {
              'what': 'Pedido #${r.id}',
              'client': cart.selectedClientName ?? '',
              'amount': amount,
              'held': '',
              'reason': reasons,
              'note': note,
            },
            headline: 'Pedido #${r.id} · ${cart.selectedClientName ?? ''}\n$amount · ${cart.isCredit ? 'a crédito' : 'de contado'} a cliente con restricción de crédito',
          ),
        );
        if (codeId == null) {
          // canceló: el pedido NUNCA se realiza sin autorización, así que se elimina (no queda como Nuevo)
          try {
            await SupabaseService.deleteRolePedido(r.id);
          } catch (_) {}
          if (!mounted) return;
          NotificationHelper.showInfo(context, message: 'No se autorizó: el pedido no se creó.');
          return;
        }
      }
      final inv = Provider.of<InventoryProvider>(context, listen: false);
      final cl = inv.clients.where((x) => x.id == cart.selectedClientId).firstOrNull;
      try {
        await SupabaseService.approveRolePedido(
          pedidoId: r.id,
          clientId: cart.selectedClientId,
          clientName: cart.selectedClientName ?? '',
          clientRif: cart.selectedClientRif,
          clientPhone: cl?.phone,
          clientAddress: cl?.address,
          creditLimit: cl?.creditLimit,
          override: true,
          overrideNote: note,
          codeId: codeId,
        );
      } catch (e) {
        // no quedó autorizado: tampoco queda el pedido a medias
        try {
          await SupabaseService.deleteRolePedido(r.id);
        } catch (_) {}
        rethrow;
      }
      if (!mounted) return;
      NotificationHelper.showSuccess(context, message: 'Pedido #${r.id} autorizado y enviado a Almacén${sellerId == null ? ' (sin vendedor)' : ''}.');
      cart.clear();
      _globalDiscountCtrl.text = '0';
      _creditDaysCtrl.text = '30';
      setState(() => _saleDate = DateTime.now());
      widget.onSaleCompleted(sellerId);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: ${'$e'.replaceFirst('Exception: ', '')}')));
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _sendToAlmacen(CartProvider cart, {bool approve = true}) async {
    if (!cart.hasItems) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Agrega al menos un artículo.')));
      return;
    }
    if (widget.sourcePedidoId == null && cart.selectedClientId == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Elige un cliente para continuar.')));
      return;
    }
    final conflict = _sellerConflict(cart);
    if (conflict != null) {
      NotificationHelper.showError(context, message: conflict);
      return;
    }
    if (_isProcessing) return;
    setState(() => _isProcessing = true);
    try {
      for (final i in cart.items) {
        if (i.product.unitsPerBox > 1 && i.saleMode != 'caja') {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text('"${i.product.name}": los pedidos se manejan en cajas. Cambia la línea a Caja.')));
          setState(() => _isProcessing = false);
          return;
        }
      }
      final items = cart.items.map((i) {
        final box = i.product.unitsPerBox;
        final byBox = box > 1;
        return {
          'product_id': i.product.id,
          'product_name': i.product.name,
          'product_sku': i.product.sku,
          'quantity': byBox ? i.quantity ~/ box : i.quantity,
          'unit_price': byBox ? i.unitPrice * box : i.unitPrice,
        };
      }).toList();
      if (widget.sourcePedidoId == null) {
        final sellerId = cart.sellerId;
        final r = await SupabaseService.createPedidoForAlmacen(
          clientId: cart.selectedClientId!,
          clientName: cart.selectedClientName ?? '',
          clientRif: cart.selectedClientRif,
          sellerId: sellerId,
          items: items,
          discountPercent: cart.globalDiscountPct,
          isCredit: cart.isCredit,
          creditDays: cart.isCredit ? cart.creditDays : null,
          paymentMethod: cart.paymentMethod,
          receiptUrl: cart.receiptUrl,
          total: cart.total,
          approve: approve,
        );
        if (!mounted) return;
        if (r.creditError != null) {
          NotificationHelper.showError(context,
              message: '${r.creditError}. El pedido #${r.id} quedó guardado como Nuevo: Oficina lo aprueba con excepción desde Pedidos.');
        } else {
          NotificationHelper.showSuccess(context, message: approve ? 'Pedido #${r.id} enviado a Almacén${sellerId == null ? ' (sin vendedor)' : ''}.' : 'Pedido #${r.id} guardado como Nuevo. Lo apruebas desde Pedidos.');
        }
        cart.clear();
        _globalDiscountCtrl.text = '0';
        _creditDaysCtrl.text = '30';
        setState(() => _saleDate = DateTime.now());
        widget.onSaleCompleted(sellerId);
        return;
      }
      await SupabaseService.sendPedidoToAlmacen(
        pedidoId: widget.sourcePedidoId!,
        clientId: cart.selectedClientId,
        clientName: cart.selectedClientName ?? '',
        clientRif: cart.selectedClientRif,
        items: items,
        discountPercent: cart.globalDiscountPct,
        isCredit: cart.isCredit,
        creditDays: cart.isCredit ? cart.creditDays : null,
        paymentMethod: cart.paymentMethod,
        receiptUrl: cart.receiptUrl,
        total: cart.total,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Pedido enviado a Almacén.')));
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _showConfirmDialog(InventoryProvider provider, CartProvider cart, DateTime saleDate) async {
    // Se marca "procesando" desde que se toca "Realizar Venta" (no solo cuando empieza a
    // registrarse): si no, mientras esta función consulta los vendedores y abre el diálogo
    // (un instante con red lenta), el botón de atrás sigue habilitado y un segundo toque
    // abre un segundo diálogo encimado -- así fue como se duplicaron ventas reales antes.
    if (_isProcessing) return;
    setState(() => _isProcessing = true);
    try {
      final cp = Provider.of<CurrencyProvider>(context, listen: false);
      final sellers = await SupabaseService.getSellers(onlyActive: true);
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) {
          bool showSellerError = false;
          bool confirming = false;
        return StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.shopping_cart_checkout_rounded),
            SizedBox(width: 10),
            Text('Confirmar Venta'),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Cliente: ${cart.selectedClientName ?? 'Sin cliente'}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            if (sellers.isNotEmpty) ...[
              const SizedBox(height: 10),
              DropdownButtonFormField<int>(
                initialValue: cart.sellerId,
                decoration: InputDecoration(
                  labelText: 'Vendedor *',
                  isDense: true,
                  prefixIcon: const Icon(Icons.badge_outlined, size: 18),
                  errorText: showSellerError ? 'Selecciona un vendedor' : null,
                ),
                items: sellers
                    .map((s) => DropdownMenuItem(value: s.id, child: Text(s.name)))
                    .toList(),
                onChanged: (v) {
                  setDialogState(() {
                    cart.sellerId = v;
                    cart.sellerName = sellers.firstWhere((s) => s.id == v).name;
                    showSellerError = false;
                  });
                },
              ),
            ],
            const SizedBox(height: 8),
            Text('${cart.items.length} producto${cart.items.length != 1 ? 's' : ''}'),
            const SizedBox(height: 4),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('Total: ', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                PriceText(
                  formatted: cp.format(cart.total),
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
              ],
            ),
            ClientFavorBanner(clientId: cart.selectedClientId, total: cart.total, isCredit: cart.isCredit, margin: const EdgeInsets.only(top: 8)),
            if (cart.isCredit) ...[
              const SizedBox(height: 4),
              Text('Pago: Crédito ${cart.creditDays} días',
                  style: TextStyle(color: Theme.of(ctx).colorScheme.secondary)),
            ],
            if (cart.paymentMethod != null) ...[
              const SizedBox(height: 4),
              Row(children: [
                Icon(Icons.account_balance_wallet_outlined, size: 14, color: Theme.of(ctx).colorScheme.secondary),
                const SizedBox(width: 4),
                Text('${cart.paymentMethod}${cart.receiptUrl != null ? ' · comprobante adjunto ✓' : ''}',
                    style: TextStyle(color: Theme.of(ctx).colorScheme.secondary, fontSize: 13)),
              ]),
            ],
            const SizedBox(height: 12),
            const Text('¿Deseas registrar esta venta?'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: confirming ? null : () => Navigator.of(ctx).pop(false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton.icon(
            // Una vez tocado, se deshabilita y muestra que está registrando -- antes se podía
            // volver a tocar mientras la venta se guardaba (red lenta) y se duplicaba.
            onPressed: confirming
                ? null
                : () {
                    if (sellers.isNotEmpty && cart.sellerId == null) {
                      setDialogState(() => showSellerError = true);
                      return;
                    }
                    setDialogState(() => confirming = true);
                    Navigator.of(ctx).pop(true);
                  },
            icon: confirming
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.check_rounded, size: 18),
            label: Text(confirming ? 'Registrando...' : 'Sí, realizar venta'),
          ),
        ],
        ),
      );
      },
    );
    if (confirmed == true) await _doConfirmSale(provider, saleDate);
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _doConfirmSale(InventoryProvider provider, DateTime saleDate) async {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final cart = Provider.of<CartProvider>(context, listen: false);
    if (cart.selectedClientId == null) {
      final screenWidth = MediaQuery.of(context).size.width;
      NotificationHelper.showError(context, message: 'Debes seleccionar un cliente para continuar');
      return;
    }
    final conflict = _sellerConflict(cart);
    if (conflict != null) {
      NotificationHelper.showError(context, message: conflict);
      return;
    }
    // un pedido ya facturado no se factura otra vez (aunque se haya retrocedido su estado): se revisa ANTES de registrar la venta
    if (widget.sourcePedidoId != null && !widget.preApprovalMode) {
      try {
        final info = await SupabaseService.pedidoInvoiceInfo(widget.sourcePedidoId!);
        if (info.saleNumber != null || info.invoicedAt != null) {
          if (mounted) NotificationHelper.showError(context, message: 'El pedido #${widget.sourcePedidoId} ya está facturado (venta #${info.saleNumber ?? '?'}). No se vuelve a facturar.');
          return;
        }
      } catch (_) {}
    }
    final saleId = DateTime.now().millisecondsSinceEpoch.toString();
    // facturar un pedido: la venta lleva el mismo número del pedido (si ese número ya lo usó otra venta, el siguiente consecutivo)
    final fromPedido = widget.sourcePedidoId != null && !widget.preApprovalMode;
    int saleNumber;
    try {
      // las dos consultas van juntas (cada una tarda ~0,4 s de ida y vuelta al servidor)
      final numLookups = await Future.wait<Object>([
        fromPedido ? SupabaseService.saleNumberExists(widget.sourcePedidoId!) : Future.value(true),
        fromPedido ? Future.value(0) : SupabaseService.getNextSaleNumber(),
      ]);
      saleNumber = (fromPedido && numLookups[0] == false)
          ? widget.sourcePedidoId!
          : (fromPedido ? await SupabaseService.getNextSaleNumber() : numLookups[1] as int);
    } catch (e) {
      if (mounted) NotificationHelper.showError(context, message: 'No se pudo calcular el número de venta (servidor lento o sin conexión). Intenta de nuevo. $e');
      return;
    }
    // Oficina facturando con descuento: hace falta el código OTP de un autorizador (igual que al editar el pedido)
    if (RoleSession.role == 'oficina' && cart.items.any((i) => cart.resolvedDiscount(i) > 0)) {
      final discountAmount = cart.subtotal - cart.total;
      final auth = await _authorizeSaleDiscount(cart, saleNumber, discountAmount);
      if (!auth.ok) return;
      if (auth.codeId != null) {
        try {
          await SupabaseService.consumeDescuentoCodeVenta(codeId: auth.codeId!, ref: saleNumber);
        } catch (e) {
          if (mounted) NotificationHelper.showError(context, message: 'No se pudo validar la autorización del descuento. $e');
          return;
        }
      }
    }
    final itemsSnapshot = List<CartItem>.from(cart.items);
    final total = cart.total;
    final isCredit = cart.isCredit;
    final creditDays = cart.creditDays;
    final paymentMethod = cart.paymentMethod;
    final receiptUrl = cart.receiptUrl;
    final clientId = cart.selectedClientId;
    final clientName = cart.selectedClientName;
    final clientRif = cart.selectedClientRif;
    final sellerId = cart.sellerId;

    // Aviso de venta repetida: mismo cliente+vendedor+productos/cantidades que la última venta
    // registrada hace menos de 10 minutos -- probablemente un reintento (no se vio la confirmación
    // a tiempo), no una segunda venta real. Se avisa y se pide confirmar, no se bloquea: si de
    // verdad es otra venta igual, la persona puede continuar.
    final saleKey = '$clientId|$sellerId|${(itemsSnapshot.map((i) => '${i.product.id}:${i.quantity}').toList()..sort()).join(',')}';
    final now = DateTime.now();
    if (_lastSaleKey == saleKey && _lastSaleAt != null && now.difference(_lastSaleAt!) < const Duration(minutes: 10)) {
      final mins = now.difference(_lastSaleAt!).inMinutes;
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Row(children: [
            Icon(Icons.warning_amber_rounded, color: Colors.orange),
            SizedBox(width: 10),
            Text('¿Venta repetida?'),
          ]),
          content: Text('Hace ${mins < 1 ? 'menos de un minuto' : '$mins minuto(s)'} ya registraste una venta igual a este cliente, con los mismos productos y cantidades. '
              '¿Es una venta nueva de verdad, o fue un reintento porque no viste la confirmación?'),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancelar, no registrar')),
            FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Sí, es otra venta')),
          ],
        ),
      );
      if (proceed != true) return;
    }

    bool allSuccess = true;
    // Todos los artículos se registran al mismo tiempo (antes uno tras otro: ~1,5 s por artículo)
    // (si un mismo producto va en dos líneas, se hacen en orden para que la existencia no se pise)
    Future<bool> registerItem(CartItem item) {
      final disc = cart.resolvedDiscount(item);
      final finalPrice = cart.effectivePrice(item);
      // Codifica precio original, descuento y modo (unidad/caja) en notes
      // para mostrarlo en el comprobante.
      final modeTag = item.saleMode == 'caja'
          ? '|mode:caja|box:${item.product.unitsPerBox}'
          : item.saleMode == 'unidad'
              ? '|mode:unidad'
              : '';
      final notes = disc > 0
          ? 'Venta|orig:${item.unitPrice.toStringAsFixed(4)}|disc:${disc.toStringAsFixed(4)}$modeTag'
          : 'Venta$modeTag';
      return provider.adjustStock(
        productId: item.product.id!,
        quantityChange: -item.quantity,
        type: 'Salida',
        notes: notes,
        unitPrice: finalPrice,
        clientId: clientId,
        purchaseId: saleId,
        saleNumber: saleNumber,
        timestamp: saleDate,
        paymentMethod: paymentMethod,
        receiptUrl: receiptUrl,
        sellerId: sellerId,
      );
    }

    final uniqueProducts = itemsSnapshot.map((i) => i.product.id).toSet().length == itemsSnapshot.length;
    if (uniqueProducts) {
      final results = await Future.wait(itemsSnapshot.map(registerItem));
      if (results.any((ok) => !ok)) allSuccess = false;
    } else {
      for (final item in itemsSnapshot) {
        if (!await registerItem(item)) allSuccess = false;
      }
    }
    if (!mounted) return;

    final screenWidth = MediaQuery.of(context).size.width;
    final snackWidth = screenWidth > 650 ? 600.0 : null;

    if (allSuccess) {
      _lastSaleKey = saleKey;
      _lastSaleAt = now;
      // la cuenta por cobrar y el cambio de estado del pedido no dependen una de otra: van al mismo tiempo
      Future<void> creditTask() async {
        try {
          // venta de contado (venga o no de un pedido): igual queda como factura por cobrar (de contado) para
          // que quede disponible en Cobranza y así se pueda registrar ahí el método con el que se cobró --
          // si no se crea esta cuenta, esa venta puntual nunca tiene dónde registrar su método de pago.
          if (!isCredit) {
            await SupabaseService.insertCuentaPorCobrar(CuentaPorCobrar(
              purchaseId: saleId,
              saleNumber: saleNumber,
              clientId: clientId,
              clientName: clientName,
              clientRif: clientRif,
              totalAmount: total,
              paidAmount: 0,
              creditDays: 0,
              issueDate: saleDate,
              dueDate: saleDate, // el contado no vence: la pantalla no la muestra
              status: 'pendiente',
              paymentType: 'contado',
            ));
            return;
          }
          final days = creditDays > 0 ? creditDays : 30;
          await SupabaseService.insertCuentaPorCobrar(CuentaPorCobrar(
            purchaseId: saleId,
            saleNumber: saleNumber,
            clientId: clientId,
            clientName: clientName,
            clientRif: clientRif,
            totalAmount: total,
            paidAmount: 0,
            creditDays: days,
            issueDate: saleDate,
            dueDate: saleDate.add(Duration(days: days)),
            status: 'pendiente',
          ));
          // si el cliente tiene saldo a favor, se aplica solo a esta factura (hasta cubrirla)
          if (clientId != null) {
            try {
              final applied = await ClientFavor.applyToSale(salePurchaseId: saleId, clientId: clientId);
              if (applied > 0.004 && mounted) {
                NotificationHelper.showSuccess(context, message: 'Se aplicó el saldo a favor del cliente: \$${applied.toStringAsFixed(2)}');
              }
            } catch (e) {
              if (mounted) NotificationHelper.showError(context, message: 'La venta se registró, pero no se pudo aplicar el saldo a favor: $e');
            }
          }
        } catch (e) {
          // si esto falla, la venta queda facturada pero SIN cuenta por cobrar (el dinero no queda registrado en ningún lado):
          // se avisa de inmediato en vez de dejarlo pasar en silencio (Cobranza también lo detecta después como anomalía).
          if (mounted) {
            NotificationHelper.showError(context,
                message: 'La venta #$saleNumber se registró, pero la cuenta por cobrar NO se pudo crear: $e. Avisa a un administrador para registrarla a mano.');
          }
        }
      }

      // el pedido queda facturado: pasa a "Listo p/ despacho" con el enlace a esta venta.
      // Se marca ANTES de crear la cuenta por cobrar (no en paralelo): si falla, la cuenta
      // no se crea — así, si alguien reintenta después de ver el error, no queda una cuenta
      // por cobrar duplicada (huérfana, sin pedido que la respalde) por el primer intento.
      Future<bool> markTask() async {
        if (!fromPedido) return true;
        try {
          await SupabaseService.markPedidoInvoiced(widget.sourcePedidoId!, saleNumber, saleId);
          return true;
        } catch (e) {
          if (mounted) NotificationHelper.showError(context, message: 'No se pudo marcar el pedido como facturado, la cuenta por cobrar no se creó: $e. Intenta de nuevo.');
          return false;
        }
      }

      if (await markTask()) await creditTask();
      if (!mounted) return;
      // Más tiempo visible y con el número de venta: el aviso corto de antes se perdía de vista
      // con la pantalla ya limpia para la siguiente venta, y eso llevaba a reintentar sin necesidad.
      NotificationHelper.showSuccess(
        context,
        message: 'Venta #$saleNumber registrada: ${itemsSnapshot.length} producto(s) por ${cp.format(total)}${isCredit ? ' (Crédito ${creditDays}d)' : ''}',
        duration: const Duration(seconds: 5),
      );
      cart.clear();
      _globalDiscountCtrl.text = '0';
      _creditDaysCtrl.text = '30';
      setState(() => _saleDate = DateTime.now());
      widget.onSaleCompleted(sellerId);
    } else {
      NotificationHelper.showError(context, message: provider.errorMessage ?? 'Error al procesar la venta');
    }
  }

  void _showPaymentMethodPicker(BuildContext context, CartProvider cart, CurrencyProvider cp) {
    final cs = Theme.of(context).colorScheme;
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.grey[300], borderRadius: BorderRadius.circular(2)))),
              const SizedBox(height: 12),
              const Text('Seleccionar método de pago', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  // Opción "Ninguno"
                  GestureDetector(
                    onTap: () {
                      Provider.of<CartProvider>(context, listen: false).setPaymentMethod(null);
                      Navigator.pop(ctx);
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 150),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: cart.paymentMethod == null ? cs.primary : cs.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: cart.paymentMethod == null ? cs.primary : cs.outlineVariant, width: 1.5),
                      ),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.block_outlined, size: 14, color: cart.paymentMethod == null ? cs.onPrimary : cs.onSurfaceVariant),
                        const SizedBox(width: 5),
                        Text('Ninguno', style: TextStyle(fontSize: 13, color: cart.paymentMethod == null ? cs.onPrimary : cs.onSurfaceVariant)),
                      ]),
                    ),
                  ),
                  ...cp.paymentMethods.map((m) {
                    final selected = cart.paymentMethod == m;
                    final icon = _paymentMethodIcon(m);
                    return GestureDetector(
                      onTap: () {
                        Provider.of<CartProvider>(context, listen: false).setPaymentMethod(m);
                        Navigator.pop(ctx);
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 150),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: selected ? cs.primary : cs.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: selected ? cs.primary : cs.outlineVariant, width: 1.5),
                          boxShadow: selected ? [BoxShadow(color: cs.primary.withOpacity(0.25), blurRadius: 6, offset: const Offset(0, 2))] : [],
                        ),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          MethodIcon(m, icon, size: 14, color: selected ? cs.onPrimary : cs.onSurfaceVariant),
                          const SizedBox(width: 5),
                          Text(m, style: TextStyle(fontSize: 13, fontWeight: selected ? FontWeight.w600 : FontWeight.normal, color: selected ? cs.onPrimary : cs.onSurfaceVariant)),
                        ]),
                      ),
                    );
                  }),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showQtyDialog(int index, CartItem item, CartProvider cartRef) {
    final box = item.product.unitsPerBox;
    final byBox = item.saleMode == 'caja' && box > 1;
    final ctrl = TextEditingController(text: '${byBox ? item.quantity ~/ box : item.quantity}');
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(item.product.name, style: const TextStyle(fontSize: 15)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(labelText: byBox ? 'Cantidad de cajas (x$box)' : 'Cantidad', border: const OutlineInputBorder()),
          onSubmitted: (_) {
            final qty = int.tryParse(ctrl.text.trim());
            if (qty != null && qty > 0) {
              cartRef.updateAt(index, item.copyWith(quantity: byBox ? qty * box : qty));
            }
            Navigator.pop(ctx);
          },
        ),
        actions: [
          TextButton.icon(
            onPressed: () { cartRef.removeAt(index); Navigator.pop(ctx); },
            icon: const Icon(Icons.delete_outline, color: Colors.red, size: 16),
            label: const Text('Eliminar', style: TextStyle(color: Colors.red)),
          ),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          ElevatedButton(
            onPressed: () {
              final qty = int.tryParse(ctrl.text.trim());
              if (qty != null && qty > 0) cartRef.updateAt(index, item.copyWith(quantity: byBox ? qty * box : qty));
              Navigator.pop(ctx);
            },
            child: const Text('Listo'),
          ),
        ],
      ),
    );
  }

  IconData _paymentMethodIcon(String method) {
    final lower = method.toLowerCase();
    if (lower.contains('efectivo') || lower.contains('cash')) return Icons.payments_outlined;
    if (lower.contains('transferencia') || lower.contains('transfer')) return Icons.swap_horiz_rounded;
    if (lower.contains('pago móvil') || lower.contains('pago movil') || lower.contains('móvil') || lower.contains('movil')) return Icons.phone_android_outlined;
    if (lower.contains('punto') || lower.contains('tarjeta') || lower.contains('card') || lower.contains('débito') || lower.contains('credito')) return Icons.credit_card_outlined;
    if (lower.contains('zelle')) return Icons.send_to_mobile_outlined;
    if (lower.contains('dólar') || lower.contains('dollar') || lower.contains('usd') || lower.contains('divisa')) return Icons.attach_money_rounded;
    if (lower.contains('crypto') || lower.contains('bitcoin') || lower.contains('usdt')) return Icons.currency_bitcoin_rounded;
    if (lower.contains('cheque')) return Icons.receipt_long_outlined;
    return Icons.account_balance_wallet_outlined;
  }

  void _showManagePaymentMethodsSheet(BuildContext context) {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => _ManagePaymentMethodsSheet(cp: cp),
    );
  }

  /// Lee un mensaje tipo WhatsApp (código + cantidad por línea), lo deja editar y agrega los productos a la venta.
  Future<void> _pasteWhatsAppOrder(InventoryProvider provider) async {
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
    final matches = _matchWhatsAppLines(controller.text, provider);
    if (matches.isEmpty) {
      NotificationHelper.showError(context, message: 'No se encontró ningún código de producto en el texto pegado.');
      return;
    }
    await _reviewWhatsAppMatches(matches);
  }

  /// Interpreta cada línea del texto pegado: busca un código (SKU) que exista en el catálogo
  /// y, aparte, un número en la misma línea para la cantidad (si no hay número, asume 1). El número
  /// se toma como cajas cuando el producto se vende por caja (igual que al agregarlo a mano aquí).
  List<_WaMatch> _matchWhatsAppLines(String texto, InventoryProvider provider) {
    final inCart = Provider.of<CartProvider>(context, listen: false).items.map((i) => i.product.id).toSet();
    final bySku = <String, Product>{
      for (final p in provider.activeProducts)
        if (p.sku.trim().isNotEmpty) p.sku.trim().toUpperCase(): p,
    };
    final qtyToken = RegExp(r'^[xX*]?(\d{1,5})$');
    final results = <_WaMatch>[];
    for (final raw in texto.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      Product? product;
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
      if (product == null) continue;
      if (inCart.contains(product.id)) continue; // ya está en la venta: se ajusta a mano en la lista de abajo
      final box = product.unitsPerBox;
      final porCaja = box > 1 && !_useMostrario;
      results.add(_WaMatch(raw: line, product: product, cantidad: qty ?? 1, porCaja: porCaja));
    }
    return results;
  }

  /// Lista los productos reconocidos (editables) antes de agregarlos a la venta.
  Future<void> _reviewWhatsAppMatches(List<_WaMatch> matches) async {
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
                  final box = m.product.unitsPerBox;
                  return CheckboxListTile(
                    value: m.incluir,
                    onChanged: (v) => setDialogState(() => m.incluir = v ?? false),
                    controlAffinity: ListTileControlAffinity.leading,
                    dense: true,
                    title: Text(m.product.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text('${m.product.sku} · disponible ${_stk(_avail(m.product), box)}', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                    secondary: SizedBox(
                      width: 70,
                      child: TextFormField(
                        initialValue: '${m.cantidad}',
                        textAlign: TextAlign.center,
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(isDense: true, contentPadding: const EdgeInsets.symmetric(vertical: 8), suffixText: m.porCaja ? 'caj' : null),
                        onChanged: (v) => m.cantidad = int.tryParse(v) ?? m.cantidad,
                      ),
                    ),
                  );
                },
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, null), child: const Text('Cancelar')),
              FilledButton(onPressed: () => Navigator.pop(ctx, matches), child: const Text('Agregar a la venta')),
            ],
          );
        },
      ),
    );
    if (confirmados == null || !mounted) return;
    final cart = Provider.of<CartProvider>(context, listen: false);
    var agregados = 0;
    var ajustados = 0;
    for (final m in confirmados) {
      if (!m.incluir || m.cantidad <= 0) continue;
      final box = m.product.unitsPerBox;
      var unidades = m.porCaja ? m.cantidad * box : m.cantidad;
      final max = _avail(m.product);
      if (unidades > max) {
        unidades = max;
        ajustados++;
      }
      if (unidades <= 0) continue;
      cart.addItem(CartItem(
        product: m.product,
        quantity: unidades,
        unitPrice: m.porCaja ? _tierFor(m.product) / box : _tierFor(m.product),
        saleMode: m.porCaja ? 'caja' : (box > 1 ? 'unidad' : null),
      ));
      agregados++;
    }
    if (!mounted) return;
    setState(() {});
    NotificationHelper.showSuccess(context, message: agregados == 0
        ? 'No se agregó ningún producto.'
        : 'Se agregaron $agregados producto${agregados == 1 ? '' : 's'} a la venta'
            '${ajustados > 0 ? ' ($ajustados ajustado${ajustados == 1 ? '' : 's'} a la existencia disponible)' : ''}.');
  }
}

/// Una línea del mensaje de WhatsApp ya interpretada: el producto que se reconoció y la cantidad pedida
/// ([porCaja] dice si esa cantidad es en cajas o en unidades sueltas, según cómo se vende el producto aquí).
class _WaMatch {
  final String raw;
  final Product product;
  int cantidad;
  final bool porCaja;
  bool incluir;
  _WaMatch({required this.raw, required this.product, required this.cantidad, required this.porCaja, this.incluir = true});
}

// --- Tab: Historial de Ventas ---

class _SalesHistoryTab extends StatefulWidget {
  const _SalesHistoryTab();

  @override
  State<_SalesHistoryTab> createState() => _SalesHistoryTabState();
}

class _SalesHistoryTabState extends State<_SalesHistoryTab> {
  final TextEditingController _searchCtrl = TextEditingController();
  DateTime? _fromDate;
  DateTime? _toDate;
  // null = todos, true = crédito, false = contado.
  bool? _creditFilter;
  String? _sellerFilter;
  bool? _sortAscending; // null = orden por fecha (el de siempre)
  Set<String> _creditPurchaseIds = {};

  @override
  void initState() {
    super.initState();
    _loadCreditPurchaseIds();
  }

  Future<void> _loadCreditPurchaseIds() async {
    try {
      final cuentas = await SupabaseService.getCuentasPorCobrar();
      if (mounted) {
        setState(() {
          _creditPurchaseIds = cuentas
              .where((c) => c.purchaseId != null)
              .map((c) => c.purchaseId!)
              .toSet();
        });
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Map<String, List<StockMovementDetail>> _groupEntries(
      List<StockMovementDetail> entries) {
    final Map<String, List<StockMovementDetail>> grouped = {};
    for (final m in entries) {
      String key;
      if (m.purchaseId != null && m.purchaseId!.isNotEmpty) {
        key = 'sid_${m.purchaseId}';
      } else {
        final ts = DateFormat('yyyyMMddHHmm').format(m.timestamp);
        key = 'ts_${ts}_${m.clientName ?? ''}';
      }
      grouped.putIfAbsent(key, () => []).add(m);
    }
    return grouped;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Consumer<InventoryProvider>(
      builder: (context, provider, child) {
        final entries =
            provider.movements.where((m) => m.type == 'Salida').toList();

        final batches = _groupEntries(entries).values.toList()
          ..sort((a, b) => b.first.timestamp.compareTo(a.first.timestamp));

        final cp = Provider.of<CurrencyProvider>(context, listen: false);
        final sellerNames = batches
            .map((items) => items.first.sellerName)
            .whereType<String>()
            .where((s) => s.isNotEmpty)
            .toSet()
            .toList()
          ..sort();

        final query = _searchCtrl.text.toLowerCase().trim();
        var filtered = batches.where((items) {
          final first = items.first;
          final total = items.fold<double>(
              0, (sum, m) => sum + (m.unitPrice ?? 0) * m.quantityChange.abs());
          final isCredit = first.purchaseId != null &&
              _creditPurchaseIds.contains(first.purchaseId);
          if (query.isNotEmpty) {
            final client = (first.clientName ?? '').toLowerCase();
            final seller = (first.sellerName ?? '').toLowerCase();
            final amount = cp.formatFixed(total, decimals: 2).toLowerCase();
            final matches = client.contains(query) ||
                seller.contains(query) ||
                amount.contains(query);
            if (!matches) return false;
          }
          if (_fromDate != null) {
            final from = DateTime(
                _fromDate!.year, _fromDate!.month, _fromDate!.day);
            if (first.timestamp.isBefore(from)) return false;
          }
          if (_toDate != null) {
            final to = DateTime(
                _toDate!.year, _toDate!.month, _toDate!.day, 23, 59, 59);
            if (first.timestamp.isAfter(to)) return false;
          }
          if (_creditFilter != null && isCredit != _creditFilter) return false;
          if (_sellerFilter != null && first.sellerName != _sellerFilter) {
            return false;
          }
          return true;
        }).toList();

        if (_sortAscending != null) {
          filtered.sort((a, b) {
            final totalA = a.fold<double>(
                0, (sum, m) => sum + (m.unitPrice ?? 0) * m.quantityChange.abs());
            final totalB = b.fold<double>(
                0, (sum, m) => sum + (m.unitPrice ?? 0) * m.quantityChange.abs());
            return _sortAscending!
                ? totalA.compareTo(totalB)
                : totalB.compareTo(totalA);
          });
        }

        return Column(
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1100),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                      child: SearchFieldBox(
                        controller: _searchCtrl,
                        hintText: 'Buscar por cliente, vendedor o monto...',
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: _SalesDateChip(
                              label: _fromDate == null
                                  ? 'Desde'
                                  : DateFormat('dd/MM/yy').format(_fromDate!),
                              active: _fromDate != null,
                              onTap: () async {
                                final p = await showDatePicker(
                                  context: context,
                                  initialDate: _fromDate ?? DateTime.now(),
                                  firstDate: DateTime(2020),
                                  lastDate: DateTime.now(),
                                );
                                if (p != null) setState(() => _fromDate = p);
                              },
                              onClear: _fromDate != null
                                  ? () => setState(() => _fromDate = null)
                                  : null,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _SalesDateChip(
                              label: _toDate == null
                                  ? 'Hasta'
                                  : DateFormat('dd/MM/yy').format(_toDate!),
                              active: _toDate != null,
                              onTap: () async {
                                final p = await showDatePicker(
                                  context: context,
                                  initialDate: _toDate ?? DateTime.now(),
                                  firstDate: DateTime(2020),
                                  lastDate: DateTime.now(),
                                );
                                if (p != null) setState(() => _toDate = p);
                              },
                              onClear: _toDate != null
                                  ? () => setState(() => _toDate = null)
                                  : null,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            ChoiceChip(
                              label: const Text('Todos'),
                              selected: _creditFilter == null,
                              onSelected: (_) => setState(() => _creditFilter = null),
                            ),
                            const SizedBox(width: 6),
                            ChoiceChip(
                              label: const Text('Contado'),
                              selected: _creditFilter == false,
                              onSelected: (_) => setState(() => _creditFilter = false),
                            ),
                            const SizedBox(width: 6),
                            ChoiceChip(
                              label: const Text('Crédito'),
                              selected: _creditFilter == true,
                              onSelected: (_) => setState(() => _creditFilter = true),
                            ),
                            if (sellerNames.isNotEmpty) ...[
                              const SizedBox(width: 10),
                              SizedBox(
                                height: 34,
                                child: DropdownButtonHideUnderline(
                                  child: DropdownButton<String?>(
                                    value: _sellerFilter,
                                    hint: const Text('Vendedor', style: TextStyle(fontSize: 13)),
                                    items: [
                                      const DropdownMenuItem<String?>(
                                          value: null, child: Text('Todos los vendedores')),
                                      ...sellerNames.map((s) =>
                                          DropdownMenuItem<String?>(value: s, child: Text(s))),
                                    ],
                                    onChanged: (v) => setState(() => _sellerFilter = v),
                                  ),
                                ),
                              ),
                            ],
                            const SizedBox(width: 10),
                            Tooltip(
                              message: _sortAscending == null
                                  ? 'Ordenar por monto'
                                  : (_sortAscending! ? 'Menor a mayor' : 'Mayor a menor'),
                              child: IconButton(
                                icon: Icon(_sortAscending == null
                                    ? Icons.swap_vert_rounded
                                    : (_sortAscending!
                                        ? Icons.arrow_upward_rounded
                                        : Icons.arrow_downward_rounded)),
                                onPressed: () => setState(() {
                                  _sortAscending = _sortAscending == null
                                      ? false
                                      : (_sortAscending! ? null : true);
                                }),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () => Provider.of<InventoryProvider>(context, listen: false).loadStockMovements(),
                child: filtered.isEmpty
                  ? ListView(
                      children: [
                        const SizedBox(height: 120),
                        Center(
                          child: Column(
                            children: [
                              Icon(Icons.point_of_sale_rounded,
                                  size: 56, color: colorScheme.outlineVariant),
                              const SizedBox(height: 12),
                              Text(
                                entries.isEmpty
                                    ? 'No hay ventas registradas'
                                    : 'Sin resultados para los filtros aplicados',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                    color: colorScheme.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                      ],
                    )
                  : Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1100),
                        child: ListView.builder(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 8),
                          itemCount: filtered.length,
                          itemBuilder: (context, index) =>
                              _buildSaleBatchCard(
                                  context, filtered[index], colorScheme),
                        ),
                      ),
                    ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildSaleBatchCard(
    BuildContext context,
    List<StockMovementDetail> items,
    ColorScheme colorScheme,
  ) {
    final first = items.first;
    final total = items.fold<double>(
        0, (sum, m) => sum + (m.unitPrice ?? 0) * m.quantityChange.abs());
    final formattedDate =
        DateFormat('dd MMM yyyy, hh:mm a', 'es').format(first.timestamp);
    final cp = Provider.of<CurrencyProvider>(context, listen: false);

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 5),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
        child: Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: colorScheme.tertiaryContainer.withAlpha(120),
                borderRadius: BorderRadius.circular(13),
              ),
              child: Icon(Icons.receipt_long_rounded,
                  color: colorScheme.tertiary, size: 22),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    first.clientName ?? 'Sin cliente',
                    style: const TextStyle(
                        fontWeight: FontWeight.w700, fontSize: 14),
                  ),
                  const SizedBox(height: 2),
                  if (first.saleNumber != null)
                    Text(
                      'NOTA DE ENTREGA: ${first.saleNumber!.toString().padLeft(4, '0')}',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: colorScheme.tertiary),
                    ),
                  Text(
                    formattedDate,
                    style: TextStyle(
                        fontSize: 12, color: colorScheme.onSurfaceVariant),
                  ),
                  Text(
                    '${items.length} producto${items.length != 1 ? 's' : ''}',
                    style: TextStyle(
                        fontSize: 12, color: colorScheme.onSurfaceVariant),
                  ),
                  if (first.sellerName != null && first.sellerName!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.badge_outlined, size: 12, color: colorScheme.onSurfaceVariant),
                          const SizedBox(width: 3),
                          Text(first.sellerName!,
                              style: TextStyle(fontSize: 11.5, color: colorScheme.onSurfaceVariant)),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  cp.formatFixed(total, decimals: 2),
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: colorScheme.tertiary),
                ),
                const SizedBox(height: 4),
                IconButton(
                  icon: Icon(Icons.article_outlined,
                      color: colorScheme.tertiary),
                  tooltip: 'Ver Nota de Entrega',
                  onPressed: () async {
                    final purchaseId = items.first.purchaseId;
                    bool isCredit = false;
                    int? creditDays;
                    if (purchaseId != null && purchaseId.isNotEmpty) {
                      final info = await SupabaseService.getCreditInfoByPurchaseId(purchaseId);
                      isCredit = info.isCredit;
                      creditDays = info.creditDays;
                    }
                    if (!context.mounted) return;
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => SaleInvoiceScreen(
                          items: items,
                          isCredit: isCredit,
                          creditDays: creditDays,
                        ),
                      ),
                    );
                  },
                ),
                // Comprobante de pago adjunto
                if (items.any((m) => m.receiptUrl != null))
                  IconButton(
                    icon: Icon(Icons.attach_money_rounded,
                        color: colorScheme.secondary),
                    tooltip: 'Ver comprobante de pago',
                    onPressed: () {
                      final receiptUrl = items.firstWhere((m) => m.receiptUrl != null).receiptUrl!;
                      showDialog(
                        context: context,
                        builder: (ctx) => Dialog(
                          child: Stack(
                            children: [
                              InteractiveViewer(child: Image.network(receiptUrl)),
                              Positioned(
                                top: 4, right: 4,
                                child: IconButton(
                                  icon: const Icon(Icons.close),
                                  onPressed: () => Navigator.pop(ctx),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ── Widget reutilizable: chip de fecha (ventas) ──
class _SalesDateChip extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;
  final VoidCallback? onClear;

  const _SalesDateChip({
    required this.label,
    required this.active,
    required this.onTap,
    this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return OutlinedButton.icon(
      onPressed: onTap,
      icon: Icon(
        Icons.calendar_today_rounded,
        size: 14,
        color: active ? colorScheme.tertiary : colorScheme.onSurfaceVariant,
      ),
      label: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: active
                    ? colorScheme.tertiary
                    : colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          if (onClear != null) ...[
            const SizedBox(width: 4),
            GestureDetector(
              onTap: onClear,
              child: Icon(Icons.close_rounded,
                  size: 14, color: colorScheme.onSurfaceVariant),
            ),
          ],
        ],
      ),
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        side: BorderSide(
          color: active ? colorScheme.tertiary : colorScheme.outlineVariant,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }
}


// --- Manage Payment Methods Sheet ---

class _ManagePaymentMethodsSheet extends StatefulWidget {
  final CurrencyProvider cp;
  const _ManagePaymentMethodsSheet({required this.cp});

  @override
  State<_ManagePaymentMethodsSheet> createState() => _ManagePaymentMethodsSheetState();
}

class _ManagePaymentMethodsSheetState extends State<_ManagePaymentMethodsSheet> {
  final TextEditingController _addCtrl = TextEditingController();

  @override
  void dispose() {
    _addCtrl.dispose();
    super.dispose();
  }

  IconData _iconForMethod(String method) {
    final lower = method.toLowerCase();
    if (lower.contains('efectivo') || lower.contains('cash')) return Icons.payments_outlined;
    if (lower.contains('transferencia') || lower.contains('transfer')) return Icons.swap_horiz_rounded;
    if (lower.contains('pago móvil') || lower.contains('pago movil') || lower.contains('móvil') || lower.contains('movil')) return Icons.phone_android_outlined;
    if (lower.contains('punto') || lower.contains('tarjeta') || lower.contains('card') || lower.contains('débito') || lower.contains('credito')) return Icons.credit_card_outlined;
    if (lower.contains('zelle')) return Icons.send_to_mobile_outlined;
    if (lower.contains('dólar') || lower.contains('dollar') || lower.contains('usd') || lower.contains('divisa')) return Icons.attach_money_rounded;
    if (lower.contains('crypto') || lower.contains('bitcoin') || lower.contains('usdt')) return Icons.currency_bitcoin_rounded;
    if (lower.contains('cheque')) return Icons.receipt_long_outlined;
    return Icons.account_balance_wallet_outlined;
  }

  void _showRenameDialog(String current) {
    final ctrl = TextEditingController(text: current);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Renombrar método'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Nombre'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          ElevatedButton(
            onPressed: () async {
              final newName = ctrl.text.trim();
              if (newName.isNotEmpty && newName != current) {
                await widget.cp.renamePaymentMethod(current, newName);
                if (ctx.mounted) {
                  Navigator.pop(ctx);
                  setState(() {});
                }
              }
            },
            child: const Text('Guardar'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final methods = widget.cp.paymentMethods;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      maxChildSize: 0.9,
      minChildSize: 0.4,
      builder: (_, scrollCtrl) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: Column(
          children: [
            const SizedBox(height: 12),
            Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.grey[300], borderRadius: BorderRadius.circular(2))),
            const SizedBox(height: 16),
            const Text('Métodos de Pago', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _addCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Nuevo método',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: () async {
                      final name = _addCtrl.text.trim();
                      if (name.isNotEmpty) {
                        await widget.cp.addPaymentMethod(name);
                        _addCtrl.clear();
                        setState(() {});
                      }
                    },
                    child: const Text('Añadir'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: ListView.builder(
                controller: scrollCtrl,
                itemCount: methods.length,
                itemBuilder: (_, i) {
                  final m = methods[i];
                  return ListTile(
                    leading: MethodIcon(m, _iconForMethod(m), size: 24),
                    title: Text(m),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.edit_outlined),
                          onPressed: () => _showRenameDialog(m),
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete_outline, color: Colors.red),
                          onPressed: () async {
                            await widget.cp.removePaymentMethod(m);
                            setState(() {});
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
    );
  }
}
