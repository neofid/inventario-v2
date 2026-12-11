import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// showDialog que se cierra con la tecla Esc aunque el foco no esté dentro del cuadro
/// (en la web, tras tocar un botón el foco a veces queda fuera y Esc no hacía nada).
Future<T?> showEscDialog<T>({required BuildContext context, required WidgetBuilder builder, bool barrierDismissible = true}) {
  return showDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    builder: (ctx) => CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.of(ctx).maybePop()},
      child: Focus(autofocus: true, child: builder(ctx)),
    ),
  );
}
