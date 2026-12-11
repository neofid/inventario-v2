import 'package:flutter/material.dart';

const _fieldLabels = {
  'name': 'Nombre',
  'rif': 'RIF',
  'phone': 'Teléfono',
  'contact_name': 'Contacto',
};

/// Cambios que el vendedor pidió sobre un cliente ya aprobado. Oficina los
/// aprueba o rechaza; el vendedor solo ve que están en espera.
class ClientChangesBanner extends StatelessWidget {
  final Map<String, dynamic> changes;
  final Map<String, String?> current; // valores actuales por clave
  final bool canResolve;
  final bool busy;
  final void Function(bool approve)? onResolve;

  const ClientChangesBanner({
    super.key,
    required this.changes,
    required this.current,
    required this.canResolve,
    this.busy = false,
    this.onResolve,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.amber.withAlpha(40),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.amber.shade700),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            canResolve ? 'El vendedor pidió estos cambios:' : 'Tus cambios están en espera de aprobación de Oficina:',
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
          ),
          const SizedBox(height: 6),
          for (final e in changes.entries)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 1),
              child: Text(
                e.key == 'coords'
                    // informativo: la dirección y las coordenadas se aplican de inmediato, no quedan por aprobar
                    ? 'Coordenadas: ${e.value == 'added' ? 'las agregó' : 'las cambió'}'
                    : '${_fieldLabels[e.key] ?? e.key}: ${(current[e.key] ?? '').isEmpty ? '—' : current[e.key]}  →  ${(e.value ?? '').toString().isEmpty ? '—' : e.value}',
                style: const TextStyle(fontSize: 12.5),
              ),
            ),
          if (canResolve) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                FilledButton.icon(
                  onPressed: busy ? null : () => onResolve?.call(true),
                  icon: const Icon(Icons.check_rounded, size: 18),
                  label: const Text('Aprobar cambios'),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: busy ? null : () => onResolve?.call(false),
                  child: const Text('Rechazar'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
