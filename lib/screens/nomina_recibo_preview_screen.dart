import 'dart:async';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:printing/printing.dart';
import '../utils/file_download.dart';
import '../utils/whatsapp_pdf.dart';

/// Un recibo de nómina (o el lote completo) para verlo en pantalla antes de decidir qué hacer con él:
/// descargarlo, imprimirlo, exportarlo (compartir) o enviarlo por WhatsApp. Se puede acercar o alejar con los
/// botones − / % / + o con Ctrl + rueda del mouse: la página se vuelve a dibujar más grande en vez de estirar
/// una imagen, así se lee nítido sin importar el nivel de zoom. La rueda sola (sin Ctrl) sigue desplazando
/// la página hacia arriba/abajo como siempre.
class NominaReciboPreviewScreen extends StatefulWidget {
  final String title;
  final String filename;
  final Future<Uint8List> Function() pdf;
  final String? telefono; // si hay un teléfono, aparece el botón de WhatsApp

  const NominaReciboPreviewScreen({super.key, required this.title, required this.filename, required this.pdf, this.telefono});

  @override
  State<NominaReciboPreviewScreen> createState() => _NominaReciboPreviewScreenState();
}

class _NominaReciboPreviewScreenState extends State<NominaReciboPreviewScreen> {
  late final Future<Uint8List> _bytes = widget.pdf();
  bool _busy = false;
  double _zoom = 1.0; // 1.0 = 100 %
  static const _minZoom = 0.6, _maxZoom = 2.5, _basePageWidth = 700.0;

  Timer? _wheelDebounce;
  double _wheelAccum = 0;

  @override
  void dispose() {
    _wheelDebounce?.cancel();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() fn) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await fn();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo completar: $e')));
    }
    if (mounted) setState(() => _busy = false);
  }

  void _setZoom(double z) => setState(() => _zoom = z.clamp(_minZoom, _maxZoom));

  // Ctrl + rueda del mouse (o pellizco del trackpad, que el navegador reporta igual) hace zoom; la rueda sola
  // sigue desplazando la página normalmente. Se acumula un poquito antes de volver a dibujar la página, para
  // no reconstruirla en cada micro-evento.
  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    if (!HardwareKeyboard.instance.isControlPressed) return;
    _wheelAccum -= event.scrollDelta.dy * 0.0015;
    _wheelDebounce?.cancel();
    _wheelDebounce = Timer(const Duration(milliseconds: 80), () {
      if (!mounted) return;
      setState(() {
        _zoom = (_zoom + _wheelAccum).clamp(_minZoom, _maxZoom);
        _wheelAccum = 0;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title, style: const TextStyle(fontSize: 16)),
        // barra de zoom bien visible, como en un visor de PDF: − 100 % + (también funciona con Ctrl + rueda del mouse)
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(40),
          child: Container(
            height: 40,
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              IconButton(tooltip: 'Alejar', icon: const Icon(Icons.remove_rounded), onPressed: _zoom <= _minZoom + 0.01 ? null : () => _setZoom(_zoom - 0.15)),
              SizedBox(width: 48, child: Text('${(_zoom * 100).round()}%', textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w700))),
              IconButton(tooltip: 'Acercar', icon: const Icon(Icons.add_rounded), onPressed: _zoom >= _maxZoom - 0.01 ? null : () => _setZoom(_zoom + 0.15)),
            ]),
          ),
        ),
        actions: [
          IconButton(
            tooltip: 'Imprimir',
            icon: const Icon(Icons.print_rounded),
            onPressed: _busy ? null : () => _run(() async => Printing.layoutPdf(onLayout: (_) => _bytes, name: widget.title)),
          ),
          IconButton(
            tooltip: 'Descargar PDF',
            icon: const Icon(Icons.download_rounded),
            onPressed: _busy ? null : () => _run(() async => saveBytes(await _bytes, '${widget.filename}.pdf', 'application/pdf')),
          ),
          IconButton(
            tooltip: 'Exportar / compartir',
            icon: const Icon(Icons.ios_share_rounded),
            onPressed: _busy ? null : () => _run(() async => Printing.sharePdf(bytes: await _bytes, filename: '${widget.filename}.pdf')),
          ),
          if (widget.telefono != null && widget.telefono!.trim().isNotEmpty)
            IconButton(
              tooltip: 'Enviar por WhatsApp',
              icon: const Icon(Icons.chat_outlined),
              onPressed: _busy ? null : () => _run(() async {
                    if (!mounted) return;
                    await shareWhatsAppPdf(context, bytes: await _bytes, filename: '${widget.filename}.pdf', message: widget.title, phone: widget.telefono);
                  }),
            ),
          const SizedBox(width: 4),
        ],
      ),
      body: FutureBuilder<Uint8List>(
        future: _bytes,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
          if (snap.hasError || snap.data == null) return const Center(child: Text('No se pudo preparar el documento.'));
          final pageWidth = _basePageWidth * _zoom;
          return Listener(
            onPointerSignal: _onPointerSignal,
            child: Container(
            width: double.infinity,
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            // con zoom, la hoja puede quedar más ancha que la pantalla: se puede correr hacia los lados;
            // mientras quepa, se centra en vez de quedar pegada a la izquierda
            child: LayoutBuilder(
              builder: (context, constraints) {
                final trackWidth = pageWidth > constraints.maxWidth ? pageWidth : constraints.maxWidth;
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(
                    width: trackWidth,
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: SizedBox(
                        width: pageWidth,
                        child: PdfPreview(
                          key: ValueKey(pageWidth.round()), // al cambiar el ancho se vuelve a dibujar nítido, no se estira
                          build: (_) => snap.data!,
                          canChangeOrientation: false,
                          canChangePageFormat: false,
                          canDebug: false,
                          allowPrinting: false,
                          allowSharing: false,
                          useActions: false,
                          maxPageWidth: pageWidth,
                          scrollViewDecoration: const BoxDecoration(),
                          pdfFileName: '${widget.filename}.pdf',
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
            ),
          );
        },
      ),
    );
  }
}
