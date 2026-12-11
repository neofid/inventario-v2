import 'package:flutter/material.dart';
import '../services/admin_mode.dart';

/// Botón para pasar de "modo administrador" a "modo vendedor" y volver. Solo aparece para un administrador con ficha de vendedor.
/// [dark]: para las barras laterales oscuras; si no, es una fila de menú normal (los cajones del celular).
class AdminModeTile extends StatelessWidget {
  final bool dark;
  final bool collapsed;
  const AdminModeTile({super.key, this.dark = false, this.collapsed = false});

  Future<void> _go(BuildContext context, bool vendor) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await AdminMode.switchTo(vendor: vendor);
    } catch (e) {
      messenger?.showSnackBar(SnackBar(content: Text('$e'.replaceFirst('Exception: ', ''))));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: AdminMode.canVendor,
      builder: (context, toVendor, _) => ValueListenableBuilder<bool>(
        valueListenable: AdminMode.canAdmin,
        builder: (context, toAdmin, _) {
          if (!toVendor && !toAdmin) return const SizedBox.shrink();
          final label = toVendor ? 'Cambiar a modo vendedor' : 'Cambiar a modo administrador';
          final icon = toVendor ? Icons.storefront_outlined : Icons.admin_panel_settings_outlined;
          void tap() {
            if (Scaffold.maybeOf(context)?.isDrawerOpen ?? false) Navigator.of(context).pop();
            _go(context, toVendor);
          }

          if (!dark) {
            return ListTile(leading: Icon(icon), title: Text(label), onTap: tap);
          }
          if (collapsed) {
            return Tooltip(
              message: label,
              child: IconButton(onPressed: tap, icon: Icon(icon, size: 18, color: const Color(0xFFF2600C))),
            );
          }
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: Material(
              color: const Color(0xFFFFE9DA),
              borderRadius: BorderRadius.circular(10),
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: tap,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  child: Row(children: [
                    Icon(icon, size: 17, color: const Color(0xFFF2600C)),
                    const SizedBox(width: 8),
                    Expanded(child: Text(label, style: const TextStyle(color: Color(0xFFB34A00), fontSize: 12, fontWeight: FontWeight.w700))),
                    const Icon(Icons.swap_horiz_rounded, size: 16, color: Color(0xFFB34A00)),
                  ]),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
