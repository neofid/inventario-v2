import 'dart:async';
import 'package:flutter/material.dart';

/// Aviso emergente arriba a la derecha cuando llega un pedido nuevo (cuentas de Oficina). Se pone en el Overlay raíz,
/// así se ve en cualquier pantalla y por encima de los cuadros de diálogo; se va solo a los 10 segundos.
/// Solo hay uno a la vez: uno nuevo reemplaza al anterior.
class OrderToast {
  OrderToast._();

  static OverlayEntry? _entry;
  static Timer? _timer;

  static void dismiss() {
    _timer?.cancel();
    _timer = null;
    _entry?.remove();
    _entry = null;
  }

  static void show(
    BuildContext context, {
    required String title,
    required String detail,
    required VoidCallback onOpen,
    String buttonLabel = 'Ver pedido',
    Color accent = const Color(0xFFC4560A),
    double topOffset = 16,
  }) {
    dismiss();
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    final entry = OverlayEntry(
      builder: (ctx) => Positioned(
        top: topOffset,
        right: 16,
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
          builder: (_, t, child) => Opacity(opacity: t, child: Transform.translate(offset: Offset(30 * (1 - t), 0), child: child)),
          child: Material(
            color: Colors.transparent,
            child: Container(
              width: 290,
              padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border(left: BorderSide(color: accent, width: 4)),
                boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 18, offset: Offset(0, 6))],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(children: [
                    Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14, color: Color(0xFF1A1A18)))),
                    InkWell(
                      onTap: dismiss,
                      child: const Padding(padding: EdgeInsets.all(2), child: Icon(Icons.close_rounded, size: 16, color: Color(0xFF7A776F))),
                    ),
                  ]),
                  const SizedBox(height: 2),
                  Text(detail, style: const TextStyle(fontSize: 12.5, color: Color(0xFF5F5E5A))),
                  const SizedBox(height: 8),
                  FilledButton(
                    onPressed: () {
                      dismiss();
                      onOpen();
                    },
                    style: FilledButton.styleFrom(
                      backgroundColor: accent,
                      minimumSize: Size.zero,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    ),
                    child: Text(buttonLabel, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    overlay.insert(entry);
    _entry = entry;
    _timer = Timer(const Duration(seconds: 10), dismiss);
  }
}
