import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/currency_provider.dart';

/// Banner de confirmación: misma tarjeta blanca arriba a la derecha (con franja de color a la
/// izquierda) que ya se usa para "nuevo pedido" y "pago recibido", para que se vea igual y no se
/// pierda abajo contra el fondo de la página.
class _SuccessBanner {
  _SuccessBanner._();
  static OverlayEntry? _entry;
  static Timer? _timer;

  static void dismiss() {
    _timer?.cancel();
    _timer = null;
    _entry?.remove();
    _entry = null;
  }
}

void showSuccessBanner(
  BuildContext context, {
  required String text,
  String? actionLabel,
  VoidCallback? onAction,
  Duration duration = const Duration(seconds: 6),
}) {
  _SuccessBanner.dismiss();
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;
  final accent = Provider.of<CurrencyProvider>(context, listen: false).accentColor ?? const Color(0xFFC4560A);
  final entry = OverlayEntry(
    builder: (ctx) => Positioned(
      top: 16,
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
                Row(
                  children: [
                    Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
                      child: const Icon(Icons.check_rounded, color: Colors.white, size: 14),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(text, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14, color: Color(0xFF1A1A18))),
                    ),
                    InkWell(
                      onTap: _SuccessBanner.dismiss,
                      child: const Padding(padding: EdgeInsets.all(2), child: Icon(Icons.close_rounded, size: 16, color: Color(0xFF7A776F))),
                    ),
                  ],
                ),
                if (actionLabel != null) ...[
                  const SizedBox(height: 8),
                  FilledButton(
                    onPressed: () {
                      _SuccessBanner.dismiss();
                      onAction?.call();
                    },
                    style: FilledButton.styleFrom(
                      backgroundColor: accent,
                      minimumSize: Size.zero,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    ),
                    child: Text(actionLabel, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    ),
  );
  overlay.insert(entry);
  _SuccessBanner._entry = entry;
  _SuccessBanner._timer = Timer(duration, _SuccessBanner.dismiss);
}
