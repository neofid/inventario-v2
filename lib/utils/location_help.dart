import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';

/// Explica cómo activar el permiso de ubicación cuando el teléfono lo tiene bloqueado (la app no puede cambiarlo por su cuenta).
Future<void> showLocationHelp(BuildContext context) {
  final ios = defaultTargetPlatform == TargetPlatform.iOS;
  final steps = ios
      ? const [
          'Ajustes › Privacidad y seguridad › Servicios de localización: debe estar activado.',
          'En esa misma lista entra a Safari (o a Chrome, según el navegador con el que abres la app) y elige «Al usar la app» o «Preguntar», con «Ubicación precisa» activada.',
          'En Safari: toca «aA» en la barra de direcciones › Configuración del sitio web › Ubicación › Permitir. En Chrome: toca el ícono a la izquierda de la dirección › Permisos › Ubicación › Permitir.',
          'Vuelve a la app, recárgala y toca «Usar mi ubicación» otra vez.',
          'Si usas el ícono que agregaste a la pantalla de inicio y aun así no funciona: bórralo, abre la app en Safari directo, acepta el permiso ahí, y luego vuelve a agregarla a la pantalla de inicio.',
        ]
      : const [
          'Activa la ubicación del teléfono (el GPS) en los ajustes rápidos.',
          'En los ajustes del navegador o de la app, en Permisos › Ubicación, elige «Permitir».',
          'Vuelve a la app, recárgala y toca «Usar mi ubicación» otra vez.',
        ];
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Permiso de ubicación'),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('El teléfono no dejó usar la ubicación. Eso lo controla el teléfono, no la app; se activa así:', style: TextStyle(fontSize: 13)),
          const SizedBox(height: 10),
          for (var i = 0; i < steps.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${i + 1}. ', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                Expanded(child: Text(steps[i], style: const TextStyle(fontSize: 13))),
              ]),
            ),
          const SizedBox(height: 4),
          const Text('Mientras tanto puedes escribir las coordenadas, pegar un enlace de Google Maps o usar «Buscar por la dirección».', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
        ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Entendido'))],
    ),
  );
}
