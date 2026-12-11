import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../utils/scanner_video_fix_web.dart'
    if (dart.library.io) '../utils/scanner_video_fix_stub.dart';

/// Pantalla de escaneo compartida por Almacén (empacar) y Despachador
/// (verificar antes de entregar): escanea un código y lo devuelve al
/// cerrarse (Navigator.pop(code)), con opción de escribirlo a mano si
/// la cámara no responde.
class BarcodeScannerScreen extends StatefulWidget {
  final MobileScannerController controller;
  const BarcodeScannerScreen({super.key, required this.controller});

  @override
  State<BarcodeScannerScreen> createState() => _BarcodeScannerScreenState();
}

class _BarcodeScannerScreenState extends State<BarcodeScannerScreen> {
  MobileScannerController get _controller => widget.controller;
  bool _handled = false;

  @override
  void initState() {
    super.initState();
    patchScannerVideoElement();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_handled) return;
    final code = capture.barcodes.isNotEmpty ? capture.barcodes.first.rawValue : null;
    if (code == null || code.isEmpty) return;
    _handled = true;
    Navigator.of(context).pop(code);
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
          decoration: const InputDecoration(hintText: 'SKU del artículo'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('Usar')),
        ],
      ),
    );
    if (code != null && code.trim().isNotEmpty && mounted) {
      _handled = true;
      Navigator.of(context).pop(code.trim());
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Escanear código'),
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
      ),
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          MobileScanner(
            controller: _controller,
            onDetect: _onDetect,
            errorBuilder: (context, error, child) => Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.videocam_off_outlined, color: Colors.white, size: 40),
                    const SizedBox(height: 12),
                    const Text(
                      'No se pudo acceder a la cámara.\nTu navegador debe pedirte permiso al tocar '
                      '"Permitir cámara" — si no aparece el aviso, revisa en los ajustes del\n'
                      'navegador (o del celular) que la cámara esté permitida para este sitio.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white, fontSize: 13),
                    ),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: () => _controller.start(),
                      icon: const Icon(Icons.camera_alt_outlined),
                      label: const Text('Permitir cámara'),
                    ),
                    const SizedBox(height: 8),
                    Text('(${error.errorCode.name})',
                        style: const TextStyle(color: Colors.white54, fontSize: 11)),
                  ],
                ),
              ),
            ),
          ),
          Center(
            child: Container(
              width: 240,
              height: 240,
              decoration: BoxDecoration(
                border: Border.all(color: Colors.white, width: 2),
                borderRadius: BorderRadius.circular(16),
              ),
            ),
          ),
          const Positioned(
            bottom: 90, left: 0, right: 0,
            child: Text(
              'Apunta la cámara al código de barras o QR del artículo',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white, fontSize: 13),
            ),
          ),
          Positioned(
            bottom: 24, left: 0, right: 0,
            child: Center(
              child: TextButton.icon(
                onPressed: _enterManually,
                icon: const Icon(Icons.keyboard_outlined, color: Colors.white),
                label: const Text('Escribir código manualmente', style: TextStyle(color: Colors.white)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
