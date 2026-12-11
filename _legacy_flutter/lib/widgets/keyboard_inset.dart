import 'package:flutter/material.dart';

/// Deja libre el espacio del teclado debajo de una hoja inferior: sin esto, el teclado del celular tapa los campos de abajo
/// y no se ve lo que se escribe.
class KeyboardInset extends StatelessWidget {
  final Widget child;
  const KeyboardInset({super.key, required this.child});

  @override
  Widget build(BuildContext context) => AnimatedPadding(
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: child,
      );
}
