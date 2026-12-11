import 'package:flutter/material.dart';

/// Icono de «Pegar»: un portapapeles con una hoja delante (el mismo en todos los campos que tienen botón de pegar).
class PasteIcon extends StatelessWidget {
  final double size;
  final Color? color;
  const PasteIcon({super.key, this.size = 20, this.color});

  @override
  Widget build(BuildContext context) {
    final c = color ?? IconTheme.of(context).color ?? Theme.of(context).colorScheme.onSurfaceVariant;
    final bg = Theme.of(context).colorScheme.surface;
    return SizedBox(
      width: size + 3,
      height: size + 3,
      child: Stack(clipBehavior: Clip.none, children: [
        Positioned(left: 0, top: 0, child: Icon(Icons.content_paste_rounded, size: size, color: c)),
        Positioned(
          right: 0,
          bottom: 0,
          child: Container(
            decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(2)),
            child: Icon(Icons.description_outlined, size: size * 0.66, color: c),
          ),
        ),
      ]),
    );
  }
}
