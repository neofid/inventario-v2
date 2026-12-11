import '../utils/clipboard_safe.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/client.dart';
import 'paste_icon.dart';

/// Botón de «Pegar» para un campo de teléfono: toma lo que haya en el portapapeles, en el formato que venga
/// (+58 424-7164578, 04149857788, 0414-6589977, 4247164578…) y lo deja como (0414)-6593211.
/// Si el navegador no deja leer el portapapeles, abre un cuadro para pegarlo ahí.
class PhonePasteButton extends StatelessWidget {
  final TextEditingController controller;
  final VoidCallback? onChanged;
  const PhonePasteButton({super.key, required this.controller, this.onChanged});

  Future<void> _paste(BuildContext context) async {
    final text = await readClipboardOrAsk(context, title: 'Pega aquí el teléfono', hint: '+58 424-7164578', maxLines: 1);
    final f = Client.formatPhone(text);
    if (f.isEmpty) return;
    controller.value = TextEditingValue(text: f, selection: TextSelection.collapsed(offset: f.length));
    onChanged?.call();
  }

  @override
  Widget build(BuildContext context) => IconButton(tooltip: 'Pegar teléfono', icon: const PasteIcon(), onPressed: () => _paste(context));
}
