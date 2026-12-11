import 'dart:async';
import 'package:flutter/material.dart';

class NotificationType {
  static const success = 'success';
  static const error = 'error';
  static const warning = 'warning';
  static const info = 'info';
}

class NotificationHelper {
  static void showNotification(
    BuildContext context, {
    required String message,
    String subtitle = '',
    required String type,
    Duration duration = const Duration(seconds: 4),
  }) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    late Color bgColor;
    late Color borderColor;
    late Color titleColor;
    late Color subtitleColor;
    late IconData icon;
    late String title;

    switch (type) {
      case NotificationType.success:
        bgColor = isDark ? const Color(0xFFdbeafe) : const Color(0xFFecfdf5);
        borderColor = const Color(0xFF10b981);
        titleColor = const Color(0xFF065f46);
        subtitleColor = const Color(0xFF047857);
        icon = Icons.check_circle;
        title = '¡Perfecto!';
        break;

      case NotificationType.error:
        bgColor = isDark ? const Color(0xFFfef5f5) : const Color(0xFFfef2f2);
        borderColor = const Color(0xFFef4444);
        titleColor = const Color(0xFF7f1d1d);
        subtitleColor = const Color(0xFF991b1b);
        icon = Icons.warning_amber_rounded;
        title = '¡Atención!';
        break;

      case NotificationType.warning:
        bgColor = isDark ? const Color(0xFFfef3c7) : const Color(0xFFFEF3C7);
        borderColor = const Color(0xFFF59E0B);
        titleColor = const Color(0xFF78350F);
        subtitleColor = const Color(0xFF92400E);
        icon = Icons.info_rounded;
        title = 'Advertencia';
        break;

      case NotificationType.info:
      default:
        bgColor = isDark ? const Color(0xFFdbeafe) : const Color(0xFFEFF6FF);
        borderColor = const Color(0xFF3B82F6);
        titleColor = const Color(0xFF1E3A8A);
        subtitleColor = const Color(0xFF1E40AF);
        icon = Icons.info_rounded;
        title = 'Información';
        break;
    }

    final screenWidth = MediaQuery.of(context).size.width;
    final maxWidth = screenWidth > 480 ? 420.0 : screenWidth - 32;

    // Se descarta el aviso anterior (en vez de hacerlos cola) y se agrega un
    // temporizador propio: si la pantalla que lo mostraba se cierra (ej. el
    // carrito al enviar el pedido), Flutter pierde el temporizador interno
    // del SnackBar y el aviso se queda pegado para siempre.
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    final controller = messenger.showSnackBar(
      SnackBar(
        content: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: Container(
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: borderColor, width: 2),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: borderColor,
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, color: Colors.white, size: 24),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: titleColor,
                      ),
                    ),
                    if (message.isNotEmpty)
                      Text(
                        message,
                        style: TextStyle(
                          fontSize: 13,
                          color: subtitleColor,
                          height: 1.4,
                        ),
                      ),
                    if (subtitle.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          subtitle,
                          style: TextStyle(
                            fontSize: 12,
                            color: subtitleColor,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              // Cierra el aviso antes de que acabe su tiempo -- antes solo se podía esperar.
              InkWell(
                onTap: () => messenger.hideCurrentSnackBar(),
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: Icon(Icons.close_rounded, size: 18, color: subtitleColor),
                ),
              ),
            ],
          ),
            ),
          ),
        ),
        backgroundColor: Colors.transparent,
        elevation: 0,
        behavior: SnackBarBehavior.floating,
        // ancho explícito (con el tema, margin y width no pueden ir juntos): 16 px de margen en celular, 440 como máximo
        width: (MediaQuery.of(context).size.width - 32).clamp(0.0, 440.0).toDouble(),
        duration: duration,
        padding: EdgeInsets.zero,
      ),
    );
    Timer(duration + const Duration(milliseconds: 600), () {
      try {
        controller.close();
      } catch (_) {}
    });
  }

  static void showSuccess(
    BuildContext context, {
    required String message,
    String subtitle = '',
    Duration duration = const Duration(seconds: 4),
  }) {
    showNotification(
      context,
      message: message,
      subtitle: subtitle,
      type: NotificationType.success,
      duration: duration,
    );
  }

  static void showError(
    BuildContext context, {
    required String message,
    String subtitle = '',
  }) {
    showNotification(
      context,
      message: message,
      subtitle: subtitle,
      type: NotificationType.error,
    );
  }

  static void showWarning(
    BuildContext context, {
    required String message,
    String subtitle = '',
  }) {
    showNotification(
      context,
      message: message,
      subtitle: subtitle,
      type: NotificationType.warning,
    );
  }

  static void showInfo(
    BuildContext context, {
    required String message,
    String subtitle = '',
  }) {
    showNotification(
      context,
      message: message,
      subtitle: subtitle,
      type: NotificationType.info,
    );
  }
}
