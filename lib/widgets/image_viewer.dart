import 'package:flutter/material.dart';

/// Visor de una imagen (foto de entrega, firma): la ventana se ajusta a la forma de la imagen, sin estirarse a
/// todo lo alto de la pantalla. Se puede acercar con los dedos o la rueda.
Future<void> showImageViewer(BuildContext context, String url, String title, {bool white = false}) {
  final h = MediaQuery.of(context).size.height;
  final fg = white ? Colors.black87 : Colors.white;
  return showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      backgroundColor: white ? Colors.white : Colors.black,
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 620, maxHeight: h * 0.78),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 4, 0),
            child: Row(children: [
              Expanded(child: Text(title, style: TextStyle(color: fg, fontWeight: FontWeight.w700, fontSize: 13.5), maxLines: 2, overflow: TextOverflow.ellipsis)),
              IconButton(icon: Icon(Icons.close_rounded, color: fg), onPressed: () => Navigator.pop(ctx)),
            ]),
          ),
          Flexible(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
              child: InteractiveViewer(
                minScale: 0.8,
                maxScale: 6,
                child: Image.network(
                  url,
                  fit: BoxFit.contain,
                  loadingBuilder: (c, w, p) => p == null ? w : const SizedBox(height: 160, child: Center(child: CircularProgressIndicator())),
                  errorBuilder: (_, __, ___) => SizedBox(height: 120, child: Center(child: Text('No se pudo cargar la imagen', style: TextStyle(color: fg)))),
                ),
              ),
            ),
          ),
        ]),
      ),
    ),
  );
}
