import 'package:flutter/material.dart';
import '../models/role_ruta.dart';

/// Resumen del cálculo de una ruta: orden de las paradas, km y minutos por tramo, total y ahorro
/// frente al criterio base (vecino más cercano).
Future<void> showRoutePlanDialog(BuildContext context, RoutePlan plan, {String title = 'Ruta optimizada'}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) {
      final cs = Theme.of(ctx).colorScheme;
      final byRoad = plan.method == 'calles';
      final saved = plan.savedKm > 0.05 || plan.savedMin > 0;
      return AlertDialog(
        icon: Icon(Icons.route_rounded, size: 44, color: cs.primary),
        title: Text(title, textAlign: TextAlign.center),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: cs.primaryContainer.withAlpha(90), borderRadius: BorderRadius.circular(12)),
                child: Column(children: [
                  Text('${_km(plan.totalKm)} km · ${plan.totalMin} min',
                      style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                  Text(byRoad ? 'Recorrido total por calles' : 'Recorrido total en línea recta (estimado)',
                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                ]),
              ),
              const SizedBox(height: 10),
              for (final (i, s) in plan.stops.indexed)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(children: [
                    CircleAvatar(radius: 13, child: Text('${i + 1}', style: const TextStyle(fontSize: 12))),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(s.clientName, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                        Text('${_km(s.km)} km · ${s.min} min ${i == 0 ? 'desde el almacén' : 'desde la parada anterior'}',
                            style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                      ]),
                    ),
                  ]),
                ),
              if (plan.noCoords.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text('${plan.noCoords.length} parada(s) sin ubicación del cliente: quedaron al final, sin calcular.',
                    style: TextStyle(fontSize: 12, color: cs.error)),
              ],
              const Divider(height: 22),
              Text(
                saved
                    ? 'Ahorro frente al vecino más cercano: ${_km(plan.savedKm)} km · ${plan.savedMin} min'
                    : 'El orden por vecino más cercano ya era el mejor posible.',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: saved ? const Color(0xFF16A34A) : cs.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 4),
              Text(
                plan.exact ? 'Se compararon todos los órdenes posibles (resultado óptimo).' : 'Orden mejorado con 2-opt y Or-opt (muy cercano al óptimo).',
                style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
              if (!byRoad) ...[
                const SizedBox(height: 6),
                Text('El servicio de calles no respondió, así que se usó la línea recta. Puedes optimizar de nuevo más tarde.',
                    style: TextStyle(fontSize: 11.5, color: cs.error), textAlign: TextAlign.center),
              ],
            ]),
          ),
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Aceptar'))],
      );
    },
  );
}

String _km(double v) => v.toStringAsFixed(1).replaceAll('.', ',');
