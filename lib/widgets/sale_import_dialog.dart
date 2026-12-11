import 'package:flutter/material.dart';
import '../models/client.dart';
import '../models/product.dart';
import '../models/seller.dart';
import '../services/sale_import_service.dart';
import 'package:intl/intl.dart';
import '../utils/import_match.dart';

String _usd(double v) => '\$${NumberFormat('#,##0.00', 'es').format(v)}';

/// Lo que la persona aprobó cargar a la venta tras revisar lo leído del archivo.
class SaleImportResult {
  final int? clientId;
  final String? clientName;
  final String? clientRif;
  final int? sellerId;
  final String? sellerName;
  final bool isCredit;
  final int creditDays;
  final double discountPct;
  final DateTime? date;
  final List<({Product product, int qty, double unitPrice, String? saleMode})> items;
  const SaleImportResult({
    required this.clientId,
    required this.clientName,
    required this.clientRif,
    required this.sellerId,
    required this.sellerName,
    required this.isCredit,
    required this.creditDays,
    required this.discountPct,
    this.date,
    required this.items,
  });
}

/// Carga directa (sin pantalla de revisión): usa lo mejor que se encontró para cliente, vendedor, pago y productos,
/// con las cantidades en cajas en los productos que se venden por caja. Lo que no se pudo emparejar se devuelve aparte.
({SaleImportResult result, List<String> unmatched, int noStock, String? clientWarning}) autoSaleImport({
  required SaleRead read,
  required List<Client> clients,
  required List<Product> products,
  required List<Seller> sellers,
}) {
  final cands = matchClients(read.client, read.rif, clients.where((c) => c.active && !c.isPending));
  var client = cands.isNotEmpty && cands.first.score >= 0.6 ? cands.first.item : null;
  // el RIF coincide pero el nombre del archivo no se parece al del cliente de la app: casi siempre es un cliente mal registrado; no se asigna y se avisa
  String? clientWarning;
  if (client != null && read.client.trim().isNotEmpty && nameSim(read.client, client.name) < 0.4) {
    clientWarning = 'Ojo: el archivo dice «${read.client}» (${read.rif.isEmpty ? 'sin RIF' : read.rif}) y en la app ese ${read.rif.isEmpty ? 'cliente' : 'RIF'} está a nombre de «${client.name}». No se asignó el cliente: revisa que no haya un cliente mal registrado.';
    client = null;
  }
  var seller = matchSeller(read.seller, sellers);
  if (seller == null && client?.sellerId != null) seller = sellers.where((s) => s.id == client!.sellerId).firstOrNull;
  final active = products.where((p) => p.active);
  final items = <({Product product, int qty, double unitPrice, String? saleMode})>[];
  final unmatched = <String>[];
  var noStock = 0;
  for (final l in read.lines) {
    final c = matchProducts(l.code, l.name, active);
    final p = c.isNotEmpty && c.first.score >= 0.75 ? c.first.item : null;
    if (p == null) {
      unmatched.add([if (l.code.isNotEmpty) l.code, l.name].where((x) => x.isNotEmpty).join(' · '));
      continue;
    }
    final box = p.unitsPerBox;
    final byBox = box > 1;
    final realQty = (byBox ? l.qty * box : l.qty).round();
    if (realQty <= 0) continue;
    var price = l.price;
    if (price <= 0 && l.amount > 0 && l.qty > 0) price = l.amount / l.qty;
    final unit = price > 0 ? (byBox ? price / box : price) : (byBox ? p.price / box : p.price);
    if (realQty > p.quantity) noStock++;
    items.add((product: p, qty: realQty, unitPrice: unit, saleMode: byBox ? 'caja' : null));
  }
  return (
    result: SaleImportResult(
      clientId: client?.id,
      clientName: client?.name,
      clientRif: client?.rif,
      sellerId: seller?.id,
      sellerName: seller?.name,
      isCredit: read.payment != 'contado',
      creditDays: read.creditDays > 0 ? read.creditDays : 30,
      discountPct: read.discountPct,
      date: read.date,
      items: items,
    ),
    unmatched: unmatched,
    noStock: noStock,
    clientWarning: clientWarning,
  );
}

/// Revisión de lo leído del archivo: se comparan cliente, vendedor y productos con los de la app, se pueden corregir y recién ahí se cargan.
Future<SaleImportResult?> showSaleImportReview(
  BuildContext context, {
  required SaleRead read,
  required List<Client> clients,
  required List<Product> products,
  required List<Seller> sellers,
}) {
  return showDialog<SaleImportResult>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _SaleImportReview(read: read, clients: clients, products: products, sellers: sellers),
  );
}

class _Line {
  final SaleLine src;
  final List<Scored<Product>> cands;
  Product? product;
  bool include;
  final TextEditingController qty;
  _Line(this.src, this.cands, this.product, this.include, this.qty);
}

class _SaleImportReview extends StatefulWidget {
  final SaleRead read;
  final List<Client> clients;
  final List<Product> products;
  final List<Seller> sellers;
  const _SaleImportReview({required this.read, required this.clients, required this.products, required this.sellers});

  @override
  State<_SaleImportReview> createState() => _SaleImportReviewState();
}

class _SaleImportReviewState extends State<_SaleImportReview> {
  late final List<Scored<Client>> _clientCands;
  late final List<_Line> _lines;
  int? _clientId;
  int? _sellerId;
  late bool _credit;
  late final TextEditingController _days;
  bool _boxMode = true; // las cantidades del archivo son cajas en los productos que se venden por caja
  bool _sellerFromFile = false;

  @override
  void initState() {
    super.initState();
    final r = widget.read;
    _clientCands = matchClients(r.client, r.rif, widget.clients.where((c) => c.active && !c.isPending));
    if (_clientCands.isNotEmpty && _clientCands.first.score >= 0.6) _clientId = _clientCands.first.item.id;
    final s = matchSeller(r.seller, widget.sellers);
    if (s != null) {
      _sellerId = s.id;
      _sellerFromFile = true;
    } else {
      _sellerId = _linkedSeller();
    }
    _credit = r.payment != 'contado';
    _days = TextEditingController(text: '${r.creditDays > 0 ? r.creditDays : 30}');
    final active = widget.products.where((p) => p.active);
    _lines = [
      for (final l in r.lines)
        () {
          final cands = matchProducts(l.code, l.name, active);
          final best = cands.isNotEmpty && cands.first.score >= 0.75 ? cands.first.item : null;
          final q = TextEditingController(text: _fmtQty(l.qty));
          return _Line(l, cands, best, best != null, q);
        }(),
    ];
    for (final l in _lines) {
      l.include = l.product != null && !_noStock(l);
    }
  }

  @override
  void dispose() {
    _days.dispose();
    for (final l in _lines) {
      l.qty.dispose();
    }
    super.dispose();
  }

  static String _fmtQty(double q) => q == q.roundToDouble() ? q.toInt().toString() : q.toString();

  int? _linkedSeller() {
    final c = widget.clients.where((x) => x.id == _clientId).firstOrNull;
    final sid = c?.sellerId;
    return widget.sellers.any((s) => s.id == sid) ? sid : null;
  }

  double _qtyOf(_Line l) => double.tryParse(l.qty.text.trim().replaceAll(',', '.')) ?? 0;

  /// Cantidad en unidades reales (si el producto se vende por caja y las cantidades son cajas, se multiplica).
  int _realQty(_Line l) {
    final p = l.product;
    if (p == null) return 0;
    final box = p.unitsPerBox;
    final q = _qtyOf(l);
    return ((box > 1 && _boxMode) ? q * box : q).round();
  }

  bool _noStock(_Line l) {
    final p = l.product;
    return p != null && _realQty(l) > p.quantity;
  }

  /// Precio por unidad real: el del archivo (por caja o por unidad según el modo), o el de la lista si el archivo no lo trae.
  double _unitPrice(_Line l) {
    final p = l.product!;
    final box = p.unitsPerBox;
    final perBox = box > 1 && _boxMode;
    final q = _qtyOf(l);
    var price = l.src.price;
    if (price <= 0 && l.src.amount > 0 && q > 0) price = l.src.amount / q;
    if (price > 0) return perBox ? price / box : price;
    return box > 1 ? p.price / box : p.price;
  }

  double get _total => _lines.where((l) => l.include && l.product != null).fold(0.0, (s, l) => s + _unitPrice(l) * _realQty(l));

  void _apply() {
    final c = widget.clients.where((x) => x.id == _clientId).firstOrNull;
    final s = widget.sellers.where((x) => x.id == _sellerId).firstOrNull;
    final items = <({Product product, int qty, double unitPrice, String? saleMode})>[];
    for (final l in _lines) {
      if (!l.include || l.product == null) continue;
      final q = _realQty(l);
      if (q <= 0) continue;
      final box = l.product!.unitsPerBox;
      items.add((product: l.product!, qty: q, unitPrice: _unitPrice(l), saleMode: box > 1 ? (_boxMode ? 'caja' : 'unidad') : null));
    }
    Navigator.pop(
      context,
      SaleImportResult(
        clientId: c?.id,
        clientName: c?.name,
        clientRif: c?.rif,
        sellerId: s?.id,
        sellerName: s?.name,
        isCredit: _credit,
        creditDays: int.tryParse(_days.text.trim()) ?? 30,
        discountPct: widget.read.discountPct,
        items: items,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final r = widget.read;
    final chosen = _lines.where((l) => l.include && l.product != null).length;
    final missing = _lines.where((l) => l.product == null).length;

    Widget section(String t) => Padding(padding: const EdgeInsets.only(top: 14, bottom: 6), child: Text(t, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)));

    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1000, maxHeight: 820),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 12, 0),
            child: Row(children: [
              const Icon(Icons.upload_file_rounded),
              const SizedBox(width: 8),
              Expanded(child: Text('Importar venta · ${r.fileName}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16), overflow: TextOverflow.ellipsis)),
              IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close_rounded)),
            ]),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Revisa lo que se leyó antes de cargarlo: el cliente y los productos se compararon con los de la app por RIF, código y nombre.',
                    style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                if (r.localRead)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text('Se leyó por las columnas del archivo (sin IA): revisa bien cliente, cantidades y precios.', style: TextStyle(color: const Color(0xFFB45309), fontWeight: FontWeight.w700, fontSize: 12.5)),
                  ),
                if (r.truncated)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text('El archivo es muy largo: puede faltar parte de los renglones.', style: TextStyle(color: cs.error, fontWeight: FontWeight.w700, fontSize: 12.5)),
                  ),
                section('Cliente'),
                if (r.client.isNotEmpty || r.rif.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text('En el archivo: ${[r.client, r.rif].where((x) => x.isNotEmpty).join(' · ')}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                  ),
                DropdownButtonFormField<int?>(
                  initialValue: _clientCands.any((c) => c.item.id == _clientId) ? _clientId : null,
                  isExpanded: true,
                  decoration: const InputDecoration(isDense: true, prefixIcon: Icon(Icons.person_outline_rounded, size: 18)),
                  items: [
                    const DropdownMenuItem<int?>(value: null, child: Text('Sin cliente (lo elijo después)')),
                    for (final c in _clientCands)
                      DropdownMenuItem<int?>(value: c.item.id, child: Text('${c.item.name}${(c.item.rif ?? '').isEmpty ? '' : ' · ${c.item.rif}'}  (${(c.score * 100).round()}%)', overflow: TextOverflow.ellipsis)),
                  ],
                  onChanged: (v) => setState(() {
                    _clientId = v;
                    if (!_sellerFromFile) _sellerId = _linkedSeller();
                  }),
                ),
                if (_clientCands.isEmpty && (r.client.isNotEmpty || r.rif.isNotEmpty))
                  Padding(padding: const EdgeInsets.only(top: 4), child: Text('No encontré un cliente parecido: elígelo en la venta.', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant))),
                section('Vendedor'),
                DropdownButtonFormField<int?>(
                  initialValue: widget.sellers.any((s) => s.id == _sellerId) ? _sellerId : null,
                  isExpanded: true,
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: const Icon(Icons.badge_outlined, size: 18),
                    helperText: _sellerFromFile ? 'Coincide con "${r.seller}" del archivo' : (_sellerId != null ? 'Es el vendedor enlazado al cliente' : (r.seller.isNotEmpty ? 'No encontré "${r.seller}" entre los vendedores' : null)),
                  ),
                  items: [
                    const DropdownMenuItem<int?>(value: null, child: Text('Sin vendedor')),
                    for (final s in widget.sellers) DropdownMenuItem<int?>(value: s.id, child: Text(s.name)),
                  ],
                  onChanged: (v) => setState(() {
                    _sellerId = v;
                    _sellerFromFile = false;
                  }),
                ),
                section('Pago'),
                Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  ChoiceChip(label: const Text('Crédito'), selected: _credit, onSelected: (_) => setState(() => _credit = true)),
                  ChoiceChip(label: const Text('Contado'), selected: !_credit, onSelected: (_) => setState(() => _credit = false)),
                  if (_credit)
                    SizedBox(
                      width: 130,
                      child: TextField(
                        controller: _days,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: 'Días de crédito', isDense: true),
                      ),
                    ),
                  if (r.creditLimit > 0) Text('Límite de crédito en el archivo: ${_usd(r.creditLimit)}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                  if (r.discountPct > 0) Text('Descuento del archivo: ${r.discountPct.toStringAsFixed(0)}%', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                ]),
                section('Cantidades del archivo'),
                SegmentedButton<bool>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: true, label: Text('Cajas (en productos con caja)')),
                    ButtonSegment(value: false, label: Text('Unidades')),
                  ],
                  selected: {_boxMode},
                  onSelectionChanged: (s) => setState(() {
                    _boxMode = s.first;
                    for (final l in _lines) {
                      l.include = l.product != null && !_noStock(l);
                    }
                  }),
                ),
                section('Productos ($chosen por cargar${missing > 0 ? ' · $missing sin producto' : ''})'),
                for (final l in _lines) _lineRow(context, cs, l),
              ]),
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.all(14),
            child: Row(children: [
              Expanded(child: Text('Total a cargar: ${_usd(_total)}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15))),
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: chosen == 0 ? null : _apply,
                icon: const Icon(Icons.download_done_rounded, size: 18),
                label: const Text('Cargar a la venta'),
              ),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _lineRow(BuildContext context, ColorScheme cs, _Line l) {
    final p = l.product;
    final noStock = _noStock(l);
    final fileText = [if (l.src.code.isNotEmpty) l.src.code, l.src.name].where((x) => x.isNotEmpty).join(' · ');
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(4, 6, 10, 6),
      decoration: BoxDecoration(
        color: p == null ? cs.errorContainer.withAlpha(60) : (noStock ? const Color(0xFFFFF3E6) : cs.surfaceContainerHighest.withAlpha(60)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: LayoutBuilder(builder: (context, box) {
        final narrow = box.maxWidth < 640;
        final picker = DropdownButtonFormField<Product?>(
          initialValue: l.cands.any((c) => c.item.id == p?.id) ? p : null,
          isExpanded: true,
          isDense: true,
          decoration: const InputDecoration(isDense: true, labelText: 'Producto de la app'),
          items: [
            const DropdownMenuItem<Product?>(value: null, child: Text('No cargar')),
            for (final c in l.cands) DropdownMenuItem<Product?>(value: c.item, child: Text('${c.item.sku} · ${c.item.name}', overflow: TextOverflow.ellipsis)),
          ],
          onChanged: (v) => setState(() {
            l.product = v;
            l.include = v != null && !_noStock(l);
          }),
        );
        final qty = SizedBox(
          width: 80,
          child: TextField(
            controller: l.qty,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(isDense: true, labelText: 'Cant.'),
            onChanged: (_) => setState(() {
              if (l.product != null) l.include = !_noStock(l);
            }),
          ),
        );
        final info = Text(
          p == null
              ? 'Sin producto parecido'
              : '${_usd(_unitPrice(l))} c/u${p.unitsPerBox > 1 && _boxMode ? ' · ${_realQty(l)} unid.' : ''}${noStock ? ' · existencia ${p.quantity}' : ''}',
          style: TextStyle(fontSize: 11.5, color: p == null ? cs.error : (noStock ? const Color(0xFFB45309) : cs.onSurfaceVariant), fontWeight: FontWeight.w600),
        );
        final head = Row(children: [
          Checkbox(
            value: l.include,
            visualDensity: VisualDensity.compact,
            onChanged: p == null ? null : (v) => setState(() => l.include = v ?? false),
          ),
          Expanded(child: Text(fileText, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600), maxLines: 2, overflow: TextOverflow.ellipsis)),
        ]);
        if (narrow) {
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            head,
            Padding(padding: const EdgeInsets.only(left: 8), child: picker),
            Padding(padding: const EdgeInsets.only(left: 8, top: 6), child: Row(children: [qty, const SizedBox(width: 10), Expanded(child: info)])),
          ]);
        }
        return Row(children: [
          Expanded(flex: 4, child: head),
          const SizedBox(width: 8),
          Expanded(flex: 5, child: picker),
          const SizedBox(width: 8),
          qty,
          const SizedBox(width: 10),
          SizedBox(width: 170, child: info),
        ]);
      }),
    );
  }
}
