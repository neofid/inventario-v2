import 'package:flutter/material.dart';

/// Acción de la barra de arriba, igual en todas las pantallas: icono + texto como enlace (nunca solo el icono).
/// En celular el texto es un poco más pequeño y el botón más compacto para que el título de la pantalla se siga viendo completo.
/// [iconOnNarrow] en false quita el icono solo en celular (para pantallas con varias acciones con texto).
Widget appBarAction(
  BuildContext context, {
  required IconData icon,
  required String label,
  required VoidCallback? onPressed,
  String? tooltip,
  bool iconOnNarrow = true,
  double breakpoint = 760,
}) {
  final narrow = MediaQuery.of(context).size.width < breakpoint;
  final style = TextButton.styleFrom(
    visualDensity: VisualDensity.compact,
    padding: EdgeInsets.symmetric(horizontal: narrow ? 6 : 12),
    minimumSize: const Size(0, 36),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );
  final text = Text(label, style: TextStyle(fontSize: narrow ? 12.5 : null), maxLines: 1, overflow: TextOverflow.ellipsis);
  return Tooltip(
    message: tooltip ?? label,
    child: narrow && !iconOnNarrow
        ? TextButton(onPressed: onPressed, style: style, child: text)
        : TextButton.icon(onPressed: onPressed, style: style, icon: Icon(icon, size: narrow ? 18 : 20), label: text),
  );
}

/// Igual que [appBarAction], pero abre un menú (Exportar, Compartir…): icono + texto como enlace, nunca solo el icono.
Widget appBarMenu<T>(
  BuildContext context, {
  required IconData icon,
  required String label,
  required List<PopupMenuEntry<T>> Function(BuildContext) itemBuilder,
  required ValueChanged<T> onSelected,
  String? tooltip,
  double breakpoint = 760,
  Color? iconColor,
}) {
  final narrow = MediaQuery.of(context).size.width < breakpoint;
  final color = iconColor ?? Theme.of(context).colorScheme.primary;
  return PopupMenuButton<T>(
    tooltip: tooltip ?? label,
    onSelected: onSelected,
    itemBuilder: itemBuilder,
    child: Padding(
      padding: EdgeInsets.symmetric(horizontal: narrow ? 6 : 12, vertical: 8),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: narrow ? 18 : 20, color: color),
        const SizedBox(width: 6),
        Text(label, style: TextStyle(color: color, fontWeight: FontWeight.w500, fontSize: narrow ? 12.5 : 14)),
      ]),
    ),
  );
}
