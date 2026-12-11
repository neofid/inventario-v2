import '../utils/sku_label.dart';
import 'dart:async';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../models/role_pedido_item.dart';
import '../models/role_delivery_item.dart';
import '../services/offline_actions.dart';
import '../services/offline_despachador.dart';
import '../services/offline_store.dart';
import '../services/supabase_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;
import '../utils/barcode_scanner_config.dart';
import '../utils/scan_feedback.dart';
import '../utils/scanner_video_fix_web.dart' if (dart.library.io) '../utils/scanner_video_fix_stub.dart';

/// Separadores de un QR con texto o enlace (para encontrar el código como palabra completa).
final _codeSeparators = RegExp(r'[\s/:?=&#,;|"\\]+');

/// Un artículo por escanear (entrega o empaque).
class ScanLine {
  final int id;
  final String productName;
  final String productSku;
  final String? barcode;
  final int quantity;
  final int doneQty;
  const ScanLine({required this.id, required this.productName, required this.productSku, this.barcode, required this.quantity, required this.doneQty});

  bool get isComplete => doneQty >= quantity;
  String get scanCode => (barcode != null && barcode!.isNotEmpty) ? barcode! : productSku;
  /// ¿Este código escaneado es de este artículo? Igual a su SKU o código de barras, o un QR/enlace que lo trae
  /// como palabra completa. Nunca por coincidencia parcial.
  bool matches(String code) {
    final c = code.trim().toUpperCase();
    if (c.isEmpty) return false;
    final sku = productSku.trim().toUpperCase();
    final bar = (barcode ?? '').trim().toUpperCase();
    if (c == sku || c == bar) return true;
    final words = c.split(_codeSeparators).where((w) => w.isNotEmpty);
    return words.any((w) => (bar.isNotEmpty && w == bar) || (sku.isNotEmpty && w == sku));
  }

  /// El código "limpio" (código de barras o SKU) que se manda al servidor cuando el QR traía el código dentro de un enlace.
  String canonicalFor(String code) {
    final c = code.trim().toUpperCase();
    final bar = (barcode ?? '').trim().toUpperCase();
    if (bar.isNotEmpty && (c == bar || c.split(_codeSeparators).contains(bar))) return barcode!.trim();
    return productSku.trim();
  }

  ScanLine withDone(int d) => ScanLine(id: id, productName: productName, productSku: productSku, barcode: barcode, quantity: quantity, doneQty: d);
}

typedef ScanCallback = Future<({bool ok, String message, int qty})> Function(ScanLine item, String code);

/// Escaneo continuo (verificar antes de entregar / empacar en Almacén).
///
/// La cámara queda abierta: se escanea cada artículo sin tocar nada. Cada lectura se compara con TODOS los
/// artículos pendientes del pedido, marca el que corresponde (pitido + vibración + aviso verde "✓ escaneado")
/// y la lista avanza sola al siguiente. Un código que no es del pedido da aviso rojo. Al completar todo, se cierra.
/// Los artículos ya escaneados se distinguen en la lista (verde, "✓ Escaneado"). También funciona con un lector
/// físico (USB/Bluetooth): lo que "teclea" termina en Enter y se toma como lectura.
class DeliveryScanScreen extends StatefulWidget {
  final String title;
  final List<ScanLine> items;
  final ScanCallback onScan;
  final String doneDetail;
  const DeliveryScanScreen({super.key, required this.title, required this.items, required this.onScan, this.doneDetail = 'Todos los artículos fueron escaneados'});

  /// Verificación antes de entregar (despachador).
  factory DeliveryScanScreen.delivery({Key? key, required int pedidoId, required String clientName, required List<RoleDeliveryItem> items}) {
    return DeliveryScanScreen(
      key: key,
      title: 'Pedido #$pedidoId · $clientName',
      items: [for (final i in items) ScanLine(id: i.id, productName: i.productName, productSku: i.productSku, barcode: i.barcode, quantity: i.quantity, doneQty: i.deliveredQty)],
      onScan: (item, code) async {
        try {
          final r = await SupabaseService.scanRoleDeliveryItem(pedidoId: pedidoId, itemId: item.id, code: code);
          return (ok: r.ok, message: r.message, qty: r.deliveredQty);
        } catch (e) {
          if (!OfflineStore.isNetworkError(e)) rethrow;
          // sin señal: se suma localmente (lo mismo que haría el servidor) y se sincroniza solo al volver internet
          final qty = (item.doneQty + 1).clamp(0, item.quantity);
          await DeliveryOverrides.setItem(pedidoId, item.id, qty: qty, reason: null, confirmed: false);
          await PendingActions.instance.add(
            PendingAction(
              ref: OfflineStore.newId(),
              userId: SupabaseService.currentUserId ?? '',
              kind: 'delivery_item_qty',
              label: 'Pedido #$pedidoId · ${item.productName}',
              createdAt: DateTime.now(),
              payload: {'pedidoId': pedidoId, 'itemId': item.id, 'qty': qty, 'reason': null},
            ),
            replaceKey: 'ditem_${pedidoId}_${item.id}',
          );
          return (ok: true, message: '', qty: qty);
        }
      },
    );
  }

  /// Empaque en Almacén: cada lectura suma una unidad del artículo.
  factory DeliveryScanScreen.packing({Key? key, required int pedidoId, required String clientName, required List<RolePedidoItem> items}) {
    return DeliveryScanScreen(
      key: key,
      title: 'Pedido #$pedidoId · $clientName',
      doneDetail: 'Todo el pedido fue escaneado',
      items: [for (final i in items) ScanLine(id: i.id, productName: i.productName, productSku: i.productSku, barcode: i.barcode, quantity: i.quantity, doneQty: i.scannedQty)],
      onScan: (item, code) async {
        final r = await SupabaseService.scanRolePedidoItem(pedidoId: pedidoId, itemId: item.id, code: code);
        return (ok: r.ok, message: r.message, qty: r.scannedQty);
      },
    );
  }

  @override
  State<DeliveryScanScreen> createState() => _DeliveryScanScreenState();
}

enum _Flash { none, ok, error, done }

class _DeliveryScanScreenState extends State<DeliveryScanScreen> {
  late MobileScannerController _controller;
  late List<ScanLine> _items;
  bool _busy = false;
  _Flash _flash = _Flash.none;
  String _flashTitle = '';
  String _flashDetail = '';
  Timer? _flashTimer;
  String _lastCode = '';
  DateTime _lastAt = DateTime.fromMillisecondsSinceEpoch(0);
  String _wedgeBuffer = ''; // lectores físicos que "teclean" el código
  final FocusNode _focus = FocusNode();
  bool _torch = false;
  String _lastRead = ''; // último código que la cámara leyó (para saber que sí está leyendo)
  int _reads = 0;

  @override
  void initState() {
    super.initState();
    _items = List.of(widget.items);
    configureBarcodeLibraryUrlOnce();
    patchScannerVideoElement();
    _controller = MobileScannerController(
      autoStart: false,
      facing: CameraFacing.back,
      cameraResolution: const Size(1280, 720), // más resolución: lee mejor las barras finas de las etiquetas
      formats: const [
        BarcodeFormat.code128, BarcodeFormat.code39, BarcodeFormat.code93, BarcodeFormat.ean13, BarcodeFormat.ean8,
        BarcodeFormat.upcA, BarcodeFormat.upcE, BarcodeFormat.itf, BarcodeFormat.codabar, BarcodeFormat.qrCode,
        BarcodeFormat.dataMatrix, BarcodeFormat.pdf417,
      ],
    );
    unawaited(_controller.start());
  }

  @override
  void dispose() {
    _flashTimer?.cancel();
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  bool get _allDone => _items.isNotEmpty && _items.every((i) => i.isComplete);
  int get _doneCount => _items.where((i) => i.isComplete).length;
  ScanLine? get _next => _items.where((i) => !i.isComplete).firstOrNull;

  void _show(_Flash f, String title, [String detail = '']) {
    _flashTimer?.cancel();
    setState(() {
      _flash = f;
      _flashTitle = title;
      _flashDetail = detail;
    });
    if (f != _Flash.done) {
      _flashTimer = Timer(Duration(milliseconds: f == _Flash.error ? 3200 : 1800), () {
        if (mounted) setState(() => _flash = _Flash.none);
      });
    }
  }

  Future<void> _onCode(String raw) async {
    final code = raw.trim();
    if (code.isEmpty || _busy || _allDone) return;
    final now = DateTime.now();
    // el mismo código sostenido frente a la cámara no cuenta varias veces
    if (code.toUpperCase() == _lastCode && now.difference(_lastAt).inMilliseconds < 1800) {
      _lastAt = now;
      return;
    }
    _lastCode = code.toUpperCase();
    _lastAt = now;

    final matching = _items.where((i) => i.matches(code)).toList();
    final pending = matching.where((i) => !i.isComplete).firstOrNull;
    if (matching.isEmpty) {
      ScanFeedback.error();
      final nxt = _next;
      _show(_Flash.error, 'Código incorrecto', 'Ese código no es de este pedido. Intenta de nuevo${nxt == null ? '' : ' con: ${nxt.productName}'}\n(leído: $code)');
      return;
    }
    if (pending == null) {
      ScanFeedback.error();
      final m = matching.first;
      _show(_Flash.error, 'Ya está completo', '${m.productName} · ${m.doneQty}/${m.quantity}');
      return;
    }

    _busy = true;
    try {
      final r = await widget.onScan(pending, pending.canonicalFor(code));
      if (!mounted) return;
      if (!r.ok) {
        ScanFeedback.error();
        _show(_Flash.error, 'Código incorrecto', '${r.message}\nIntenta de nuevo con: ${pending.productName}');
        return;
      }
      ScanFeedback.ok();
      setState(() {
        final i = _items.indexWhere((x) => x.id == pending.id);
        _items[i] = pending.withDone(r.qty);
      });
      if (_allDone) {
        _show(_Flash.done, '¡Pedido completo!', widget.doneDetail);
        await Future<void>.delayed(const Duration(milliseconds: 1400));
        if (mounted) Navigator.of(context).pop(true);
        return;
      }
      final got = _items.firstWhere((x) => x.id == pending.id);
      final nxt = _next;
      _show(_Flash.ok, '✓ Escaneado', '${got.productName} · ${got.doneQty}/${got.quantity}${nxt == null ? '' : '\nSiguiente: ${nxt.productName}'}');
    } catch (e) {
      ScanFeedback.error();
      if (mounted) {
        _show(_Flash.error, 'No se pudo registrar',
            OfflineStore.isNetworkError(e) ? 'Revisa tu conexión e intenta de nuevo' : (e is PostgrestException ? e.message : '$e'));
      }
    } finally {
      _busy = false;
    }
  }

  void _onDetect(BarcodeCapture capture) {
    final values = [for (final b in capture.barcodes) if ((b.rawValue ?? '').isNotEmpty) b.rawValue!];
    if (values.isEmpty) return;
    // una etiqueta puede traer QR y barras: se usa el que corresponde a un artículo pendiente (si ninguno, se avisa del primero)
    final v = values.firstWhere((x) => _items.any((i) => !i.isComplete && i.matches(x)), orElse: () => values.first);
    if (mounted) {
      setState(() {
        _lastRead = v;
        _reads++;
      });
    }
    _onCode(v);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    if (e.logicalKey == LogicalKeyboardKey.enter || e.logicalKey == LogicalKeyboardKey.numpadEnter) {
      final code = _wedgeBuffer;
      _wedgeBuffer = '';
      if (code.length >= 3) _onCode(code);
      return KeyEventResult.handled;
    }
    final ch = e.character;
    if (ch != null && ch.length == 1 && ch.codeUnitAt(0) >= 32) {
      _wedgeBuffer += ch;
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _enterManually() async {
    final ctrl = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Escribir código'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textCapitalization: TextCapitalization.characters,
          decoration: const InputDecoration(hintText: 'Código de barras o SKU'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('Usar')),
        ],
      ),
    );
    if (code != null && code.trim().isNotEmpty) await _onCode(code);
    if (mounted) _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final next = _next;
    final flashColor = switch (_flash) {
      _Flash.ok || _Flash.done => const Color(0xFF10B981),
      _Flash.error => const Color(0xFFDC2626),
      _Flash.none => Colors.transparent,
    };
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.title, overflow: TextOverflow.ellipsis),
          actions: [
            IconButton(
              tooltip: 'Linterna',
              icon: Icon(_torch ? Icons.flashlight_on_rounded : Icons.flashlight_off_rounded),
              onPressed: () async {
                final want = !_torch;
                var ok = false;
                if (kIsWeb) {
                  ok = await setCameraTorch(want); // web: se aplica directo a la cámara
                } else {
                  try {
                    await _controller.toggleTorch();
                    ok = true;
                  } catch (_) {}
                }
                if (!mounted) return;
                if (ok) {
                  setState(() => _torch = want);
                } else {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                    content: Text('Este teléfono/navegador no permite encender la linterna desde la web (iPhone/Safari no la ofrece; en Android usa Chrome). En la app instalada sí funciona.'),
                    duration: Duration(seconds: 6),
                  ));
                }
              },
            ),
          ],
        ),
        body: Column(children: [
          // cámara
          Expanded(
            flex: 5,
            child: Stack(fit: StackFit.expand, children: [
              Container(color: Colors.black),
              MobileScanner(
                controller: _controller,
                onDetect: _onDetect,
                errorBuilder: (context, error, child) => Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.videocam_off_outlined, color: Colors.white, size: 40),
                      const SizedBox(height: 12),
                      const Text('No se pudo acceder a la cámara. Permite la cámara para este sitio, o escribe el código.',
                          textAlign: TextAlign.center, style: TextStyle(color: Colors.white, fontSize: 13)),
                      const SizedBox(height: 14),
                      FilledButton.icon(onPressed: () => _controller.start(), icon: const Icon(Icons.camera_alt_outlined), label: const Text('Permitir cámara')),
                    ]),
                  ),
                ),
              ),
              // marco y color de respuesta
              IgnorePointer(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  decoration: BoxDecoration(border: Border.all(color: _flash == _Flash.none ? Colors.white24 : flashColor, width: _flash == _Flash.none ? 2 : 8)),
                ),
              ),
              Center(
                child: IgnorePointer(
                  child: Container(
                    width: 240,
                    height: 160,
                    decoration: BoxDecoration(border: Border.all(color: Colors.white70, width: 2), borderRadius: BorderRadius.circular(16)),
                  ),
                ),
              ),
              // última lectura de la cámara: confirma que sí está leyendo códigos
              Positioned(
                left: 12,
                right: 12,
                bottom: 10,
                child: IgnorePointer(
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
                      child: Text(
                        _lastRead.isEmpty ? 'Buscando código… acerca la etiqueta y mantenla quieta' : 'Leído: $_lastRead  (#$_reads)',
                        style: const TextStyle(color: Colors.white70, fontSize: 11.5),
                      ),
                    ),
                  ),
                ),
              ),
              // aviso del último escaneo
              Positioned(
                left: 12,
                right: 12,
                top: 12,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 150),
                  child: _flash == _Flash.none
                      ? Container(
                          key: const ValueKey('hint'),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(10)),
                          child: Text(
                            next == null ? 'Todo escaneado' : 'Escanea: ${next.productName}',
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
                          ),
                        )
                      : Container(
                          key: ValueKey('$_flashTitle$_flashDetail'),
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          decoration: BoxDecoration(color: flashColor, borderRadius: BorderRadius.circular(12)),
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            Text(_flashTitle, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800)),
                            if (_flashDetail.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(_flashDetail, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 13)),
                              ),
                          ]),
                        ),
                ),
              ),
            ]),
          ),
          // lista de artículos: el siguiente a escanear va resaltado
          Expanded(
            flex: 4,
            child: Container(
              color: cs.surface,
              child: Column(children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                  child: Row(children: [
                    Text('$_doneCount de ${_items.length} artículos', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: LinearProgressIndicator(value: _items.isEmpty ? 0 : _doneCount / _items.length, minHeight: 8, color: const Color(0xFF10B981)),
                      ),
                    ),
                  ]),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                    children: [
                      for (final it in _items)
                        Container(
                          margin: const EdgeInsets.only(bottom: 6),
                          decoration: BoxDecoration(
                            color: it.isComplete ? const Color(0xFFEAF8EF) : (identical(it, next) ? const Color(0xFFFFF8E6) : cs.surface),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                                color: it.isComplete ? const Color(0xFF10B981) : (identical(it, next) ? const Color(0xFFF59E0B) : cs.outlineVariant),
                                width: identical(it, next) ? 2 : 1),
                          ),
                          child: ListTile(
                            dense: true,
                            leading: Icon(
                              it.isComplete ? Icons.check_circle_rounded : (identical(it, next) ? Icons.arrow_circle_right_rounded : Icons.radio_button_unchecked_rounded),
                              color: it.isComplete ? const Color(0xFF10B981) : (identical(it, next) ? const Color(0xFFF59E0B) : cs.outline),
                            ),
                            title: Text(skuName(it.productSku, it.productName), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                            subtitle: Text(
                              'SKU ${it.productSku} · ${it.isComplete ? '✓ Escaneado' : (it.doneQty > 0 ? 'Escaneado ${it.doneQty} de ${it.quantity}' : 'Sin escanear')}',
                              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: it.isComplete ? const Color(0xFF047857) : (it.doneQty > 0 ? const Color(0xFFB45309) : cs.onSurfaceVariant)),
                            ),
                            trailing: Text('${it.doneQty}/${it.quantity}', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: it.isComplete ? const Color(0xFF10B981) : cs.onSurface)),
                            // sin código legible: se confirma a mano, una unidad por toque
                            onLongPress: it.isComplete ? null : () => _onCode(it.scanCode),
                          ),
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                  child: Row(children: [
                    Expanded(
                      child: OutlinedButton.icon(onPressed: _enterManually, icon: const Icon(Icons.keyboard_outlined), label: const Text('Escribir código')),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton(
                        onPressed: () => Navigator.of(context).pop(_allDone),
                        child: Text(_allDone ? 'Listo' : 'Cerrar'),
                      ),
                    ),
                  ]),
                ),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}
