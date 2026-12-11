import 'package:flutter/material.dart';

/// Confirmación breve y visual (un check naranja + un mensaje corto), el mismo estilo usado
/// en los traspasos del mostrario. Se usa dentro de un diálogo, en vez de un SnackBar genérico.
class SuccessCheck extends StatelessWidget {
  final String message;
  const SuccessCheck(this.message, {super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: 56,
          height: 56,
          decoration: const BoxDecoration(color: Color(0xFFFFE9DA), shape: BoxShape.circle),
          child: const Icon(Icons.check_rounded, color: Color(0xFFF2600C), size: 30),
        ),
        const SizedBox(height: 14),
        Text(message, textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
      ]),
    );
  }
}

/// Muestra el check de éxito en un diálogo pequeño encima de lo que haya en pantalla,
/// y lo cierra solo después de [duration].
Future<void> flashSuccessCheck(BuildContext context, String message, {Duration duration = const Duration(milliseconds: 1400)}) async {
  if (!context.mounted) return;
  // no se espera este showDialog: el diálogo se cierra solo tras `duration`, más abajo
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => AlertDialog(content: SuccessCheck(message)),
  );
  await Future.delayed(duration);
  if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
}
