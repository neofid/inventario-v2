import '../utils/clipboard_safe.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'paste_icon.dart';

/// Botón de «Pegar» para cualquier campo de texto: pone en el campo lo que haya en el portapapeles (tal cual, o transformado).
/// Si el navegador no deja leer el portapapeles, abre un cuadro para pegarlo ahí.
class PasteFieldButton extends StatelessWidget {
  final TextEditingController controller;
  final String Function(String)? transform;
  final VoidCallback? onChanged;
  const PasteFieldButton({super.key, required this.controller, this.transform, this.onChanged});

  /// De un texto copiado saca solo el correo (por si viene «Correo: a@b.com» o con espacios).
  static String email(String raw) => RegExp(r'[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}').firstMatch(raw)?.group(0) ?? raw.trim();

  /// Deja el texto en una sola línea y sin espacios de sobra.
  static String oneLine(String raw) => raw.replaceAll(RegExp(r'\s+'), ' ').trim();

  Future<void> _paste(BuildContext context) async {
    final text = await readClipboardOrAsk(context);
    final v = (transform ?? oneLine)(text);
    if (v.isEmpty) return;
    controller.value = TextEditingValue(text: v, selection: TextSelection.collapsed(offset: v.length));
    onChanged?.call();
  }

  @override
  Widget build(BuildContext context) => IconButton(tooltip: 'Pegar', icon: const PasteIcon(), onPressed: () => _paste(context));
}
