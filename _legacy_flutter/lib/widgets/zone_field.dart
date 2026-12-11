import 'package:flutter/material.dart';
import '../models/zone.dart';

const _kNewZone = -1;

/// Selector de zona del cliente, con la opción de crear una zona nueva al
/// momento (si ya existe una con ese nombre, usa la existente).
class ZoneField extends StatelessWidget {
  final List<Zone> zones;
  final int? value;
  final ValueChanged<int?> onChanged;

  /// Crea la zona y devuelve su id (o null si no se pudo).
  final Future<Zone?> Function(String name) onCreate;

  const ZoneField({super.key, required this.zones, required this.value, required this.onChanged, required this.onCreate});

  Future<void> _newZone(BuildContext context) async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Nueva zona'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Nombre de la zona', border: OutlineInputBorder()),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Crear')),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    final z = await onCreate(name);
    if (z == null) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo crear la zona.')));
      }
      return;
    }
    onChanged(z.id);
  }

  @override
  Widget build(BuildContext context) {
    return DropdownButtonFormField<int>(
      value: zones.any((z) => z.id == value) ? value : null,
      isExpanded: true,
      decoration: const InputDecoration(labelText: 'Zona', prefixIcon: Icon(Icons.map_outlined)),
      items: [
        for (final z in zones) DropdownMenuItem<int>(value: z.id, child: Text(z.name, overflow: TextOverflow.ellipsis)),
        const DropdownMenuItem<int>(
          value: _kNewZone,
          child: Row(children: [Icon(Icons.add_rounded, size: 18), SizedBox(width: 6), Text('Nueva zona…')]),
        ),
      ],
      onChanged: (v) {
        if (v == _kNewZone) {
          _newZone(context);
        } else {
          onChanged(v);
        }
      },
    );
  }
}
