import '../utils/sku_label.dart';
import '../widgets/client_favor.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import '../models/pedido_bulto.dart';
import '../models/role_pedido_item.dart';
import '../services/supabase_service.dart';
import '../utils/bulto_labels.dart';
import 'delivery_scan_screen.dart';

/// Detalle de un pedido en Almacén: lista de artículos a despachar, cada
/// uno se marca "listo" al escanear su código (SKU, código de barras
/// propio, o el QR generado si no tiene uno físico). Después se arman los
/// bultos: cada caja completa (o unidad de lo que no es filtro) es un bulto
/// automático, y los filtros sueltos se seleccionan y se "empaquetan" juntos
/// en un paquete. Cada bulto tiene su etiqueta ("Bulto 3/10").
class AlmacenPedidoDetailScreen extends StatefulWidget {
  final int pedidoId;
  final String? clientName;
  final String? notes;
  const AlmacenPedidoDetailScreen({super.key, required this.pedidoId, this.clientName, this.notes});

  @override
  State<AlmacenPedidoDetailScreen> createState() => _AlmacenPedidoDetailScreenState();
}

class _AlmacenPedidoDetailScreenState extends State<AlmacenPedidoDetailScreen> {
  List<RolePedidoItem> _items = [];
  List<PedidoBulto> _bultos = [];
  final Set<int> _selected = {}; // ids de renglones del pedido elegidos para empaquetar
  bool _loading = true;
  bool _busy = false;
  bool _scanRequired = true; // false: sin escaneo, se escribe la cantidad preparada de cada artículo
  LabelSize _labelSize = kLabelSizes.first; // 80 × 40 mm

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    // Las líneas del pedido se piden mientras se crean los bultos automáticos.
    final itemsFuture = SupabaseService.getRolePedidoItems(widget.pedidoId);
    final scanFuture = SupabaseService.getPedidoScanRequired();
    try {
      // Bultos automáticos (cajas / unidades que no son filtros); idempotente.
      await SupabaseService.ensureCajaBultos(widget.pedidoId);
    } catch (_) {}
    final items = await itemsFuture;
    final scanRequired = await scanFuture;
    List<PedidoBulto> bultos = [];
    try {
      bultos = await SupabaseService.getRolePedidoBultos(widget.pedidoId);
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _scanRequired = scanRequired;
      _items = items;
      _bultos = bultos;
      _selected.removeWhere((id) => _remaining(id, items, bultos) <= 0);
      _loading = false;
    });
  }

  int _packed(int itemId, [List<PedidoBulto>? bultos]) =>
      (bultos ?? _bultos).fold(0, (s, b) => s + b.lines.where((l) => l.itemId == itemId).fold(0, (a, l) => a + l.qty));

  /// Con escaneo, el artículo se completa con todas sus unidades; sin escaneo vale lo que Almacén escribió (puede ser menos).
  bool _done(RolePedidoItem i) => _scanRequired ? i.isComplete : i.reviewed;
  int _target(RolePedidoItem i) => _scanRequired ? i.quantity : i.scannedQty;

  int _remaining(int itemId, [List<RolePedidoItem>? items, List<PedidoBulto>? bultos]) {
    final it = (items ?? _items).where((i) => i.id == itemId).firstOrNull;
    if (it == null) return 0;
    return _target(it) - _packed(itemId, bultos);
  }

  bool get _allScanned => _items.isNotEmpty && _items.every(_done);
  int get _pendingToPack => _items.fold(0, (s, i) => s + (_target(i) - _packed(i.id)).clamp(0, 1 << 30));

  /// Artículos que salen con menos de lo pedido (solo sin escaneo): Oficina recibe el aviso al marcar preparado.
  List<RolePedidoItem> get _shortItems => _scanRequired ? const [] : _items.where((i) => i.reviewed && i.scannedQty < i.quantity).toList();

  String _statusText(RolePedidoItem it) {
    if (_scanRequired) return it.isComplete ? 'Escaneado ${it.quantity}/${it.quantity} ✓' : (it.scannedQty > 0 ? 'Escaneado ${it.scannedQty}/${it.quantity}' : 'Sin escanear · 0/${it.quantity}');
    if (!it.reviewed) return 'Sin preparar · 0/${it.quantity}';
    return it.scannedQty >= it.quantity ? 'Preparado ${it.quantity}/${it.quantity} ✓' : 'Preparado ${it.scannedQty}/${it.quantity} · faltan ${it.quantity - it.scannedQty}';
  }

  Color _statusColor(RolePedidoItem it) {
    if (_scanRequired) return it.isComplete ? const Color(0xFF047857) : (it.scannedQty > 0 ? const Color(0xFFB45309) : Colors.grey.shade700);
    if (!it.reviewed) return Colors.grey.shade700;
    return it.scannedQty >= it.quantity ? const Color(0xFF047857) : const Color(0xFFB45309);
  }
  bool get _readyToSend => _allScanned && _pendingToPack == 0;

  /// Sin escaneo: se escribe a mano la cantidad preparada de cada artículo, uno tras otro (o solo el que se tocó).
  Future<void> _prepareManual({RolePedidoItem? only}) async {
    if (_busy || _items.isEmpty) return;
    await _markPreparando();
    final list = only != null ? [only] : _items.where((i) => !_done(i)).toList();
    for (var k = 0; k < list.length; k++) {
      if (!mounted) return;
      final q = await _askQty(list[k], hasNext: only == null && k < list.length - 1);
      if (q == null) break;
      try {
        await SupabaseService.setRolePedidoItemQty(pedidoId: widget.pedidoId, itemId: list[k].id, qty: q);
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'.replaceFirst(RegExp(r'^.*?message: '), '').replaceAll(RegExp(r', code:.*$'), ''))));
        break;
      }
    }
    if (mounted) await _load();
  }

  Future<int?> _askQty(RolePedidoItem it, {required bool hasNext}) {
    final ctrl = TextEditingController(); // vacío a propósito: el almacenista escribe la cantidad que prepara
    String? error;
    return showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) {
          void save() {
            final v = int.tryParse(ctrl.text.trim());
            if (v == null || v < 0 || v > it.quantity) {
              setD(() => error = ctrl.text.trim().isEmpty ? 'Escribe la cantidad (0 si no sale)' : 'Escribe un número entre 0 y ${it.quantity}');
              return;
            }
            Navigator.pop(ctx, v);
          }

          return AlertDialog(
            title: Text(skuName(it.productSku, it.productName), style: const TextStyle(fontSize: 15)),
            content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('SKU ${it.productSku} · en el pedido: ${it.quantity}', style: TextStyle(fontSize: 12.5, color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                autofocus: true,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: 'Cantidad preparada',
                  border: const OutlineInputBorder(),
                  isDense: true,
                  errorText: error,
                  hintText: it.reviewed ? 'Antes: ${it.scannedQty}' : null,
                  helperText: 'Si despachas menos de ${it.quantity}, escribe lo que sí sale: Oficina recibirá un aviso.',
                  helperMaxLines: 2,
                ),
                onSubmitted: (_) => save(),
              ),
            ]),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: Text(hasNext ? 'Parar' : 'Cancelar')),
              FilledButton(onPressed: save, child: Text(hasNext ? 'Siguiente' : 'Guardar')),
            ],
          );
        },
      ),
    );
  }

  /// Escaneo continuo del pedido (misma pantalla que usa el despachador): la cámara queda abierta, cada lectura marca el
  /// artículo que corresponde (pitido + aviso verde) y pasa al siguiente. Al empezar, el pedido pasa a "Preparando".
  Future<void> _openScanner() async {
    if (_busy || _items.isEmpty) return;
    await _markPreparando();
    if (!mounted) return;
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => DeliveryScanScreen.packing(pedidoId: widget.pedidoId, clientName: widget.clientName ?? 'Cliente', items: _items),
      ),
    );
    if (mounted) await _load();
  }

  /// "Aprobado" -> "Preparando" apenas Almacén empieza a trabajar el pedido (si ya está en Preparando, no hace nada).
  Future<void> _markPreparando() async {
    try {
      await SupabaseService.advanceRolePedido(widget.pedidoId, 'preparando');
    } catch (_) {/* ya estaba en Preparando */}
  }

  // ---------------- empaquetar filtros
  Future<void> _pack() async {
    final chosen = _items.where((i) => _selected.contains(i.id)).toList();
    if (chosen.isEmpty) return;
    final ctrls = {for (final i in chosen) i.id: TextEditingController(text: '${_remaining(i.id)}')};
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Empaquetar en un solo paquete'),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Cantidad de cada producto que va en este paquete. Lo que no entre queda pendiente para otro paquete.',
                    style: TextStyle(fontSize: 12.5, color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
                const SizedBox(height: 10),
                for (final i in chosen)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(skuName(i.productSku, i.productName), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                              Text('${i.productSku} · por empacar: ${_remaining(i.id)}', style: const TextStyle(fontSize: 11.5)),
                            ],
                          ),
                        ),
                        SizedBox(
                          width: 80,
                          child: TextField(
                            controller: ctrls[i.id],
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(isDense: true, border: OutlineInputBorder()),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Empaquetar')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    final lines = <({int itemId, int qty})>[];
    for (final i in chosen) {
      final q = int.tryParse(ctrls[i.id]!.text.trim()) ?? 0;
      if (q > 0) lines.add((itemId: i.id, qty: q));
    }
    if (lines.isEmpty) return;
    setState(() => _busy = true);
    try {
      await SupabaseService.packRolePedido(widget.pedidoId, lines);
      _selected.clear();
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${e is Exception ? e : e}'.replaceFirst(RegExp(r'^.*?message: '), '').replaceAll(RegExp(r', code:.*$'), ''))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _unpack(PedidoBulto b) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Desarmar bulto ${b.number}'),
        content: const Text('Los productos vuelven a la lista para empaquetarlos de nuevo y los bultos se renumeran.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Desarmar')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      await SupabaseService.unpackRoleBulto(b.id);
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ---------------- etiquetas

  /// Productos que todavía no están en ningún bulto (p. ej. filtros sin empaquetar): una etiqueta "sin empaquetar" por producto.
  List<PedidoBulto> _looseLabels() => [
        for (final it in _items)
          if (_remaining(it.id) > 0)
            PedidoBulto(
              id: -it.id,
              number: 0,
              kind: 'suelto',
              lines: [BultoLine(itemId: it.id, name: it.productName, sku: it.productSku, qty: _remaining(it.id))],
            ),
      ];

  String _labelSummary(PedidoBulto b) {
    final first = b.lines.isEmpty ? '' : b.lines.first.name;
    return b.lines.length > 1 ? '$first y ${b.lines.length - 1} más' : first;
  }

  /// Imprime las etiquetas que elijas: una (`only`), varias o todas. Sin `only` se abre la lista para marcar cuáles.
  Future<void> _printLabels({PedidoBulto? only}) async {
    final loose = only == null ? _looseLabels() : <PedidoBulto>[];
    final entries = [..._bultos, ...loose];
    if (entries.isEmpty) return;
    var size = _labelSize;
    final sel = <int>{for (final b in _bultos) b.id};
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) {
          final cs = Theme.of(ctx).colorScheme;
          final allOn = entries.every((b) => sel.contains(b.id));
          return AlertDialog(
            title: Text(only == null ? 'Imprimir etiquetas' : 'Imprimir etiqueta del bulto ${only.number}'),
            content: SizedBox(
              width: 440,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Tamaño de la etiqueta', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                  const SizedBox(height: 6),
                  DropdownButtonFormField<LabelSize>(
                    value: size,
                    isExpanded: true,
                    decoration: const InputDecoration(isDense: true, border: OutlineInputBorder()),
                    items: [for (final s in kLabelSizes) DropdownMenuItem(value: s, child: Text(s.name, overflow: TextOverflow.ellipsis))],
                    onChanged: (v) => setD(() => size = v ?? size),
                  ),
                  if (only == null) ...[
                    const SizedBox(height: 10),
                    Row(children: [
                      const Expanded(child: Text('¿Cuáles imprimir?', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13))),
                      TextButton(
                        onPressed: () => setD(() {
                          if (allOn) {
                            sel.clear();
                          } else {
                            sel.addAll(entries.map((b) => b.id));
                          }
                        }),
                        child: Text(allOn ? 'Quitar todas' : 'Marcar todas'),
                      ),
                    ]),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 280),
                      child: ListView(shrinkWrap: true, children: [
                        for (final b in entries)
                          CheckboxListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            controlAffinity: ListTileControlAffinity.leading,
                            value: sel.contains(b.id),
                            onChanged: (v) => setD(() => v == true ? sel.add(b.id) : sel.remove(b.id)),
                            title: Text(
                              b.kind == 'suelto' ? 'Sin empaquetar · ${_labelSummary(b)}' : 'Bulto ${b.number} · ${_labelSummary(b)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 13),
                            ),
                            subtitle: Text(
                              b.kind == 'suelto'
                                  ? '${b.lines.first.qty} u por empacar'
                                  : (b.isPackage ? 'Paquete' : (b.lines.any((l) => l.byBox) ? 'Caja cerrada' : 'Unidad')),
                              style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                            ),
                          ),
                      ]),
                    ),
                  ],
                  const SizedBox(height: 6),
                  Text(
                    'Se abre la vista de impresión: elige tu impresora de etiquetas y en "Escala" deja 100 % '
                    '(sin márgenes) para que el tamaño salga exacto.',
                    style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
              FilledButton.icon(
                onPressed: only == null && sel.isEmpty ? null : () => Navigator.pop(ctx, true),
                icon: const Icon(Icons.print_outlined, size: 18),
                label: Text(only == null ? 'Imprimir (${sel.length})' : 'Imprimir'),
              ),
            ],
          );
        },
      ),
    );
    if (go != true) return;
    _labelSize = size;
    final list = only != null ? [only] : entries.where((b) => sel.contains(b.id)).toList();
    if (list.isEmpty) return;
    try {
      await printBultoLabels(
        pedidoId: widget.pedidoId,
        clientName: widget.clientName,
        bultos: list,
        totalBultos: _bultos.length,
        size: size,
      );
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo preparar la impresión: $e')));
    }
  }

  Future<void> _markReady() async {
    final short = _shortItems;
    if (short.isNotEmpty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Sale menos de lo pedido'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Vas a marcar el pedido como preparado con estas cantidades. Oficina recibirá un aviso de que hubo cambios y facturará solo lo que sale:', style: TextStyle(fontSize: 13)),
              const SizedBox(height: 10),
              for (final i in short)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text('• ${skuName(i.productSku, i.productName)}: pedido ${i.quantity}, sale ${i.scannedQty}', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Revisar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Marcar preparado')),
          ],
        ),
      );
      if (ok != true) return;
    }
    setState(() => _busy = true);
    try {
      await SupabaseService.advanceRolePedido(widget.pedidoId, 'preparado');
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ---------------- UI
  static const _packageColors = [Color(0xFF2563EB), Color(0xFF9333EA), Color(0xFFDB2777), Color(0xFF0D9488), Color(0xFFEA580C), Color(0xFF4F46E5)];
  Color _packageColor(PedidoBulto b) => _packageColors[(b.number - 1) % _packageColors.length];

  /// Paquetes (varios artículos juntos) en los que va este artículo.
  List<PedidoBulto> _packagesOf(RolePedidoItem it) => _bultos.where((b) => b.isPackage && b.lines.any((l) => l.itemId == it.id)).toList();

  /// Etiquetas "📦 Paquete N · va junto con …" para que se vea de un vistazo qué artículos van juntos.
  Widget _packageBadges(RolePedidoItem it) {
    final pkgs = _packagesOf(it);
    if (pkgs.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 5),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          for (final b in pkgs)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(color: _packageColor(b).withAlpha(30), borderRadius: BorderRadius.circular(8), border: Border.all(color: _packageColor(b).withAlpha(140))),
              child: Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(Icons.inventory_2_rounded, size: 13, color: _packageColor(b)),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    () {
                      final others = b.lines.where((l) => l.itemId != it.id).map((l) => l.sku).toSet().toList();
                      return 'Paquete ${b.number}${others.isEmpty ? '' : ' · junto con ${others.join(', ')}'}';
                    }(),
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: _packageColor(b)),
                  ),
                ),
              ]),
            ),
        ],
      ),
    );
  }

  Widget _itemTile(RolePedidoItem it, ColorScheme cs) {
    final packed = _packed(it.id);
    final done = _done(it);
    final remaining = _target(it) - packed;
    final packable = it.canPack && remaining > 0; // solo los filtros se agrupan en una caja; cajas, pimpinas y tambores van como bulto propio
    final selected = _selected.contains(it.id);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: done ? const Color(0xFFEAF8EF) : cs.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: selected ? cs.primary : (done ? const Color(0xFF10B981) : cs.outlineVariant), width: selected ? 2 : 1),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
        child: Row(
          children: [
            const SizedBox(width: 8),
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: _scanRequired ? (done ? null : _openScanner) : () => _prepareManual(only: it),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                  child: Row(
                    children: [
                      // sin escaneo, el botón "Preparar" de la derecha ya cumple esa función
                      if (done || _scanRequired) ...[
                        Icon(
                          done ? Icons.check_circle_rounded : Icons.qr_code_scanner_rounded,
                          color: done ? const Color(0xFF10B981) : cs.primary,
                        ),
                        const SizedBox(width: 10),
                      ],
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SkuNameText(sku: it.productSku, name: it.productName, fontSize: 13),
                            if ((it.barcode ?? '').isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text('QR ${it.barcode}', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                            ],
                            const SizedBox(height: 3),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(color: _statusColor(it).withAlpha(35), borderRadius: BorderRadius.circular(8)),
                              child: Row(mainAxisSize: MainAxisSize.min, children: [
                                Icon(done ? (_statusColor(it) == const Color(0xFF047857) ? Icons.check_circle_rounded : Icons.timelapse_rounded) : (it.scannedQty > 0 ? Icons.timelapse_rounded : (_scanRequired ? Icons.qr_code_scanner_rounded : Icons.edit_note_rounded)),
                                    size: 13, color: _statusColor(it)),
                                const SizedBox(width: 4),
                                Text(_statusText(it), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: _statusColor(it))),
                              ]),
                            ),
                            Text(
                              packed >= _target(it) ? 'En bultos: $packed/${_target(it)} ✓' : 'En bultos: $packed/${_target(it)} · por empacar $remaining',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: packed >= _target(it) ? const Color(0xFF10B981) : const Color(0xFFB45309),
                              ),
                            ),
                            _packageBadges(it),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // a la derecha, donde alcanza el pulgar: botón para escribir la cantidad y casilla para empacar
            if (!_scanRequired)
              Padding(
                padding: const EdgeInsets.only(left: 6),
                child: FilledButton.tonal(
                  onPressed: _busy ? null : () => _prepareManual(only: it),
                  child: Text(done ? 'Modificar' : 'Preparar'),
                ),
              ),
            if (packable)
              Checkbox(
                value: selected,
                onChanged: (v) => setState(() => v == true ? _selected.add(it.id) : _selected.remove(it.id)),
              )
            else
              const SizedBox(width: 12),
          ],
        ),
      ),
    );
  }

  Widget _bultoTile(PedidoBulto b, ColorScheme cs) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: b.isPackage ? _packageColor(b).withAlpha(170) : cs.outlineVariant, width: b.isPackage ? 1.6 : 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (b.isPackage) ...[
                Icon(Icons.inventory_2_rounded, size: 16, color: _packageColor(b)),
                const SizedBox(width: 5),
              ],
              Text('Bulto ${b.number}/${_bultos.length}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                decoration: BoxDecoration(
                  color: (b.isPackage ? cs.primary : Colors.grey).withAlpha(35),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(b.isPackage ? 'PAQUETE' : (b.lines.any((l) => l.byBox) ? 'CAJA CERRADA' : 'UNIDAD'),
                    style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w800, color: b.isPackage ? cs.primary : Colors.grey.shade700)),
              ),
              const Spacer(),
              if (_scanRequired)
                IconButton(
                  tooltip: 'Imprimir etiqueta',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.print_outlined, size: 19),
                  onPressed: _busy ? null : () => _printLabels(only: b),
                ),
              if (b.isPackage)
                IconButton(
                  tooltip: 'Desarmar paquete',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.unarchive_outlined, size: 19, color: cs.error),
                  onPressed: _busy ? null : () => _unpack(b),
                ),
            ],
          ),
          const SizedBox(height: 4),
          for (final l in b.lines)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 1),
              child: Row(
                children: [
                  Expanded(child: Text('${l.sku} · ${l.name}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12))),
                  Text(l.byBox ? l.qtyText : '×${l.qty}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _bultosPanel(ColorScheme cs) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('Bultos (${_bultos.length})', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
            const Spacer(),
            if (_scanRequired)
              OutlinedButton.icon(
                onPressed: _busy || (_bultos.isEmpty && _looseLabels().isEmpty) ? null : () => _printLabels(),
                icon: const Icon(Icons.print_outlined, size: 18),
                label: const Text('Imprimir etiquetas'),
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (_bultos.isEmpty)
          Text('Todavía no hay bultos.', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant))
        else
          for (final b in _bultos) _bultoTile(b, cs),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text('Pedido #${widget.pedidoId}${(widget.clientName ?? '').isEmpty ? '' : ' · ${widget.clientName}'}')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                PedidoFavorBanner(pedidoId: widget.pedidoId, margin: const EdgeInsets.fromLTRB(16, 8, 16, 0)),
                if ((widget.notes ?? '').isNotEmpty)
                  Container(width: double.infinity, margin: const EdgeInsets.fromLTRB(16, 8, 16, 0), padding: const EdgeInsets.all(8), decoration: BoxDecoration(color: Colors.amber.withAlpha(35), borderRadius: BorderRadius.circular(8)), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [const Icon(Icons.sticky_note_2_outlined, size: 16), const SizedBox(width: 6), Expanded(child: Text('Nota del vendedor: ${widget.notes}', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)))])),
                Expanded(
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1200),
                      child: LayoutBuilder(builder: (context, c) {
                        final items = Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Productos del pedido', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                            const SizedBox(height: 4),
                            Text(
                                _scanRequired
                                    ? 'Pulsa "Escanear" y apunta la cámara a cada producto: se marca solo y pasa al siguiente. Marca las casillas de los filtros que van juntos y pulsa "Empaquetar".'
                                    : 'Sin escaneo: toca cada artículo (o pulsa el botón de abajo) y escribe la cantidad que preparaste. Marca las casillas de los filtros que van juntos en una caja y pulsa "Empaquetar". Por ahora no se imprimen etiquetas.',
                                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                            const SizedBox(height: 10),
                            if (!_allScanned)
                              SizedBox(
                                width: double.infinity,
                                child: FilledButton.icon(
                                  onPressed: _busy ? null : (_scanRequired ? _openScanner : () => _prepareManual()),
                                  icon: Icon(_scanRequired ? Icons.qr_code_scanner_rounded : Icons.edit_note_rounded),
                                  label: Text(_scanRequired
                                      ? (_items.any((i) => i.scannedQty > 0)
                                          ? 'Seguir escaneando · ${_items.where((i) => i.isComplete).length}/${_items.length} artículos'
                                          : 'Escanear artículos')
                                      : (_items.any((i) => i.scannedQty > 0)
                                          ? 'Seguir preparando · ${_items.where((i) => i.isComplete).length}/${_items.length} artículos'
                                          : 'Preparar artículos (escribir cantidades)')),
                                ),
                              )
                            else
                              Row(children: [
                                const Icon(Icons.check_circle_rounded, color: Color(0xFF10B981), size: 20),
                                const SizedBox(width: 8),
                                Text(_scanRequired ? 'Todos los artículos escaneados' : 'Todos los artículos preparados', style: const TextStyle(fontWeight: FontWeight.w800, color: Color(0xFF047857))),
                              ]),
                            const SizedBox(height: 10),
                            for (final it in _items) _itemTile(it, cs),
                          ],
                        );
                        if (c.maxWidth >= 900) {
                          return RefreshIndicator(
                            onRefresh: _load,
                            child: SingleChildScrollView(
                              physics: const AlwaysScrollableScrollPhysics(),
                              padding: const EdgeInsets.all(16),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(flex: 3, child: items),
                                  const SizedBox(width: 20),
                                  Expanded(flex: 2, child: _bultosPanel(cs)),
                                ],
                              ),
                            ),
                          );
                        }
                        return RefreshIndicator(
                          onRefresh: _load,
                          child: ListView(
                            padding: const EdgeInsets.all(16),
                            children: [items, const SizedBox(height: 20), _bultosPanel(cs)],
                          ),
                        );
                      }),
                    ),
                  ),
                ),
                if (_selected.isNotEmpty)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                    color: cs.primaryContainer.withAlpha(120),
                    child: Row(
                      children: [
                        Expanded(child: Text('${_selected.length} producto${_selected.length == 1 ? '' : 's'} seleccionado${_selected.length == 1 ? '' : 's'}',
                            style: const TextStyle(fontWeight: FontWeight.w700))),
                        TextButton(onPressed: () => setState(_selected.clear), child: const Text('Quitar')),
                        const SizedBox(width: 6),
                        FilledButton.icon(
                          onPressed: _busy ? null : _pack,
                          icon: const Icon(Icons.inventory_2_outlined, size: 18),
                          label: const Text('Empaquetar'),
                        ),
                      ],
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
                  child: _readyToSend
                      ? SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            onPressed: _busy ? null : _markReady,
                            icon: const Icon(Icons.local_shipping_outlined),
                            label: Text('Marcar preparado · ${_bultos.length} bulto${_bultos.length == 1 ? '' : 's'}'),
                            style: FilledButton.styleFrom(backgroundColor: const Color(0xFF10B981)),
                          ),
                        )
                      : Text(
                          !_allScanned
                              ? (_scanRequired ? 'Faltan productos por escanear.' : 'Faltan productos por preparar.')
                              : 'Faltan $_pendingToPack producto${_pendingToPack == 1 ? '' : 's'} por empacar: selecciónalos y pulsa "Empaquetar".',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600),
                        ),
                ),
              ],
            ),
    );
  }
}
