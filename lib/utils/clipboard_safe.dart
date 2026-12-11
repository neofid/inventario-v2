import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Lee el texto copiado SIN quedarse esperando: en el navegador del iPhone la lectura del portapapeles pide un aviso nativo («Pegar»)
/// y, si se ignora, la promesa nunca termina; todo lo que esperaba esa lectura dejaba de responder hasta recargar la página.
Future<String> readClipboardText() async {
  try {
    final d = await Clipboard.getData(Clipboard.kTextPlain).timeout(const Duration(seconds: 2));
    return d?.text ?? '';
  } catch (_) {
    return '';
  }
}

/// Copia al portapapeles sin quedarse esperando; devuelve si se pudo.
Future<bool> writeClipboardText(String text) async {
  try {
    await Clipboard.setData(ClipboardData(text: text)).timeout(const Duration(seconds: 2));
    return true;
  } catch (_) {
    return false;
  }
}

/// Cuadro para pegar a mano lo copiado (el navegador no dejó leer el portapapeles): ahí el pegado nativo del campo siempre funciona.
Future<String> askPastedText(BuildContext context, {String title = 'Pega aquí lo copiado', String? hint, int maxLines = 4}) async {
  final c = TextEditingController();
  final r = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: c,
        autofocus: true,
        minLines: 1,
        maxLines: maxLines,
        decoration: InputDecoration(hintText: hint, border: const OutlineInputBorder()),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
        FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Aceptar')),
      ],
    ),
  );
  c.dispose();
  return r ?? '';
}

/// Lo copiado; si no se pudo leer o está vacío, abre el cuadro para pegarlo a mano.
Future<String> readClipboardOrAsk(BuildContext context, {String title = 'Pega aquí lo copiado', String? hint, int maxLines = 4}) async {
  final t = await readClipboardText();
  if (t.trim().isNotEmpty || !context.mounted) return t;
  return askPastedText(context, title: title, hint: hint, maxLines: maxLines);
}
