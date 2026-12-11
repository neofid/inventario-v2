import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';

/// Pantalla completa para que el cliente firme con el dedo. Devuelve la firma como PNG liviano (fondo blanco,
/// trazo oscuro, ~600 px de ancho) o null si se cancela.
Future<Uint8List?> showSignatureDialog(BuildContext context, {String? clientName}) {
  return Navigator.of(context).push<Uint8List>(
    MaterialPageRoute(fullscreenDialog: true, builder: (_) => _SignatureScreen(clientName: clientName)),
  );
}

class _SignatureScreen extends StatefulWidget {
  final String? clientName;
  const _SignatureScreen({this.clientName});

  @override
  State<_SignatureScreen> createState() => _SignatureScreenState();
}

class _SignatureScreenState extends State<_SignatureScreen> {
  final List<List<Offset>> _strokes = [];
  final GlobalKey _padKey = GlobalKey();
  bool _saving = false;

  bool get _hasInk => _strokes.any((s) => s.length > 1);

  Future<void> _accept() async {
    if (!_hasInk || _saving) return;
    setState(() => _saving = true);
    try {
      final box = _padKey.currentContext!.findRenderObject() as RenderBox;
      final size = box.size;
      // PNG de ~600 px de ancho: nítido para verificar, pocos KB
      const outW = 600.0;
      final scale = outW / size.width;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.scale(scale);
      canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
      _SignaturePainter(_strokes, const Color(0xFF111827)).paint(canvas, size);
      final picture = recorder.endRecording();
      final image = await picture.toImage(outW.round(), (size.height * scale).round());
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (!mounted) return;
      Navigator.of(context).pop(data!.buffer.asUint8List());
    } catch (_) {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Firma del cliente')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(children: [
            Text(
              widget.clientName == null || widget.clientName!.isEmpty
                  ? 'Pide al cliente que firme dentro del recuadro para confirmar que recibió el pedido.'
                  : '${widget.clientName}: firma dentro del recuadro para confirmar que recibiste el pedido.',
              textAlign: TextAlign.center,
              style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: Center(
                // recuadro horizontal (como una firma en papel): en el celular no se estira a todo lo alto
                child: AspectRatio(
                  aspectRatio: 1.5,
                  child: Container(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: cs.outline, width: 1.5),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(13),
                  child: Stack(children: [
                    Positioned.fill(
                      child: GestureDetector(
                        // el trazo se dibuja con el dedo sin desplazar la pantalla
                        onPanStart: (d) => setState(() => _strokes.add([d.localPosition])),
                        onPanUpdate: (d) => setState(() => _strokes.last.add(d.localPosition)),
                        child: RepaintBoundary(
                          key: _padKey,
                          child: CustomPaint(painter: _SignaturePainter(_strokes, const Color(0xFF111827))),
                        ),
                      ),
                    ),
                    if (!_hasInk)
                      const IgnorePointer(
                        child: Center(child: Text('Firma aquí', style: TextStyle(fontSize: 22, color: Color(0xFFCBD5E1), fontWeight: FontWeight.w600))),
                      ),
                    Positioned(left: 24, right: 24, bottom: 36, child: IgnorePointer(child: Container(height: 1.2, color: const Color(0xFFCBD5E1)))),
                  ]),
                ),
              ),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _strokes.isEmpty ? null : () => setState(_strokes.clear),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Borrar', maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 2,
                child: FilledButton.icon(
                  onPressed: _hasInk && !_saving ? _accept : null,
                  icon: _saving ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.check_rounded, size: 18),
                  label: const Text('Aceptar firma', maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ),
            ]),
          ]),
        ),
      ),
    );
  }
}

class _SignaturePainter extends CustomPainter {
  final List<List<Offset>> strokes;
  final Color color;
  _SignaturePainter(this.strokes, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 3.2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    for (final s in strokes) {
      if (s.length == 1) {
        canvas.drawCircle(s.first, 1.6, Paint()..color = color);
        continue;
      }
      final path = Path()..moveTo(s.first.dx, s.first.dy);
      for (var i = 1; i < s.length - 1; i++) {
        // curva suave entre puntos
        final mid = Offset((s[i].dx + s[i + 1].dx) / 2, (s[i].dy + s[i + 1].dy) / 2);
        path.quadraticBezierTo(s[i].dx, s[i].dy, mid.dx, mid.dy);
      }
      path.lineTo(s.last.dx, s.last.dy);
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _SignaturePainter old) => true;
}
