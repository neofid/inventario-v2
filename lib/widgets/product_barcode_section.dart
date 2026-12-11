import 'dart:async';
import 'package:barcode_widget/barcode_widget.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart' show MobileScannerController;
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../providers/inventory_provider.dart';
import '../screens/barcode_scanner_screen.dart';
import '../utils/barcode_scanner_config.dart';

/// Código de barras / QR del producto. No se deriva del SKU: algunos
/// productos ya traen su propio código impreso, así que se puede escribir
/// o escanear el existente, o generar uno interno para los que no tienen.
/// Es el código que lee Almacén/Despacho al verificar un pedido.
class ProductBarcodeSection extends StatefulWidget {
  final TextEditingController controller;
  final int? productId;
  const ProductBarcodeSection({super.key, required this.controller, this.productId});

  @override
  State<ProductBarcodeSection> createState() => _ProductBarcodeSectionState();
}

class _ProductBarcodeSectionState extends State<ProductBarcodeSection> {
  String get _code => widget.controller.text.trim();

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_refresh);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() => setState(() {});

  Future<void> _scan() async {
    configureBarcodeLibraryUrlOnce();
    // La cámara se arranca en el mismo toque (iOS/Safari lo exige).
    final scannerController = MobileScannerController(autoStart: false);
    unawaited(scannerController.start());
    final code = await Navigator.of(context).push<String>(
      PageRouteBuilder(
        pageBuilder: (_, __, ___) => BarcodeScannerScreen(controller: scannerController),
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
      ),
    );
    if (code != null && code.trim().isNotEmpty) {
      widget.controller.text = code.trim();
    }
  }

  /// Código interno único: DSV + 10 dígitos (alfanumérico simple, legible
  /// por cualquier lector y válido en Code 128).
  void _generate() {
    final products = context.read<InventoryProvider>().products;
    final used = products.map((p) => p.barcode).whereType<String>().toSet();
    var seed = DateTime.now().millisecondsSinceEpoch;
    String next() {
      seed += 7919;
      return 'DSV${(seed % 10000000000).toString().padLeft(10, '0')}';
    }

    var code = next();
    while (used.contains(code)) {
      code = next();
    }
    widget.controller.text = code;
  }

  String? _duplicateOf() {
    if (_code.isEmpty) return null;
    final products = context.read<InventoryProvider>().products;
    for (final p in products) {
      if (p.id != widget.productId && (p.barcode ?? '').trim().toUpperCase() == _code.toUpperCase()) {
        return p.name;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dup = _duplicateOf();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextFormField(
          controller: widget.controller,
          decoration: InputDecoration(
            labelText: 'Código de barras / QR',
            prefixIcon: const Icon(Icons.qr_code_scanner_rounded),
            helperText: 'Si el producto ya trae su código, escríbelo o escanéalo. Si no, genera uno.',
            helperMaxLines: 2,
            suffixIcon: _code.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.close_rounded, size: 18),
                    tooltip: 'Quitar código',
                    onPressed: widget.controller.clear,
                  ),
          ),
          textInputAction: TextInputAction.next,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            OutlinedButton.icon(
              onPressed: _scan,
              icon: const Icon(Icons.photo_camera_outlined, size: 18),
              label: const Text('Escanear'),
            ),
            OutlinedButton.icon(
              onPressed: _generate,
              icon: const Icon(Icons.auto_awesome_outlined, size: 18),
              label: Text(_code.isEmpty ? 'Generar código' : 'Generar otro'),
            ),
            if (_code.isNotEmpty)
              OutlinedButton.icon(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: _code));
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Código copiado.')));
                },
                icon: const Icon(Icons.copy_rounded, size: 18),
                label: const Text('Copiar'),
              ),
          ],
        ),
        if (dup != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              children: [
                Icon(Icons.warning_amber_rounded, size: 16, color: cs.error),
                const SizedBox(width: 6),
                Expanded(
                  child: Text('Este código ya lo tiene "$dup". Debe ser único por producto.',
                      style: TextStyle(fontSize: 12.5, color: cs.error, fontWeight: FontWeight.w600)),
                ),
              ],
            ),
          ),
        if (_code.isNotEmpty) ...[
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: cs.outlineVariant),
            ),
            child: Wrap(
              spacing: 24,
              runSpacing: 14,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                QrImageView(data: _code, size: 110, padding: EdgeInsets.zero),
                SizedBox(
                  width: 240,
                  child: BarcodeWidget(
                    barcode: Barcode.code128(),
                    data: _code,
                    height: 70,
                    style: const TextStyle(fontSize: 12, color: Colors.black),
                    errorBuilder: (_, e) => Text('Este código no se puede dibujar como barras.',
                        style: TextStyle(fontSize: 12, color: cs.error)),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
