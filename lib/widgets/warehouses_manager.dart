import 'package:flutter/material.dart';
import 'keyboard_inset.dart';
import '../models/role_ruta.dart';
import '../services/supabase_service.dart';

/// Abre la administración de almacenes en una hoja (se usa desde "Planificar ruta" y la tarjeta de la ruta).
Future<void> showWarehousesSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.88, maxWidth: 640),
    builder: (_) => KeyboardInset(child: const SafeArea(child: WarehousesManager())),
  );
}

/// Almacenes de despacho (nombre + coordenadas). La ruta se ordena de la parada más cercana
/// al almacén elegido a la más lejana. El predeterminado es el que se propone al planificar.
class WarehousesManager extends StatefulWidget {
  /// Si va dentro de otra pantalla con scroll (Configuración): sin título propio ni altura fija.
  final bool embedded;
  const WarehousesManager({super.key, this.embedded = false});

  @override
  State<WarehousesManager> createState() => _WarehousesManagerState();
}

class _WarehousesManagerState extends State<WarehousesManager> {
  List<RoleWarehouse> _items = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final data = await SupabaseService.getRoleWarehouses(includeInactive: true);
      if (!mounted) return;
      setState(() {
        _items = data;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      _snack('Error: $e');
    }
  }

  void _snack(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _edit([RoleWarehouse? w]) async {
    final name = TextEditingController(text: w?.name ?? '');
    final coords = TextEditingController(text: w == null ? '' : '${w.lat}, ${w.lng}');
    final address = TextEditingController(text: w?.address ?? '');
    var isDefault = w?.isDefault ?? _items.isEmpty;
    final formKey = GlobalKey<FormState>();

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(w == null ? 'Nuevo almacén' : 'Editar almacén'),
          content: SizedBox(
            width: 420,
            child: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  TextFormField(
                    controller: name,
                    autofocus: true,
                    decoration: const InputDecoration(labelText: 'Nombre', border: OutlineInputBorder()),
                    validator: (v) => (v ?? '').trim().isEmpty ? 'Escribe el nombre' : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: coords,
                    decoration: const InputDecoration(
                      labelText: 'Coordenadas (latitud, longitud)',
                      hintText: '7.735077, -72.236832',
                      helperText: 'Pega aquí las coordenadas de Google Maps',
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) => parseLatLng(v ?? '') == null ? 'Formato: 7.735077, -72.236832' : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: address,
                    decoration: const InputDecoration(labelText: 'Dirección (opcional)', border: OutlineInputBorder()),
                  ),
                  const SizedBox(height: 4),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Almacén predeterminado'),
                    value: isDefault,
                    onChanged: (_items.isEmpty || (w?.isDefault ?? false)) ? null : (v) => setD(() => isDefault = v),
                  ),
                ]),
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(
              onPressed: () {
                if (formKey.currentState!.validate()) Navigator.pop(ctx, true);
              },
              child: const Text('Guardar'),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;
    final ll = parseLatLng(coords.text)!;
    try {
      await SupabaseService.saveRoleWarehouse(
        id: w?.id,
        name: name.text.trim(),
        lat: ll.$1,
        lng: ll.$2,
        address: address.text.trim(),
        isDefault: isDefault,
      );
      await _load();
    } catch (e) {
      _snack('Error: $e');
    }
  }

  Future<void> _toggleActive(RoleWarehouse w) async {
    try {
      await SupabaseService.setRoleWarehouseActive(w.id, !w.active);
      await _load();
    } catch (e) {
      _snack(e.toString().replaceAll('Exception: ', '').replaceAll(RegExp(r'^PostgrestException\(message: |, code:.*$'), ''));
    }
  }

  Future<void> _delete(RoleWarehouse w) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Eliminar almacén'),
        content: Text('¿Eliminar "${w.name}"? Las rutas ya creadas con este almacén se conservan, solo pierden la referencia.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Eliminar')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await SupabaseService.deleteRoleWarehouse(w.id);
      await _load();
    } catch (e) {
      _snack('Error: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final list = _loading
        ? const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
        : _items.isEmpty
            ? Padding(
                padding: const EdgeInsets.all(24),
                child: Text('Todavía no hay almacenes. Agrega uno para ordenar las rutas por cercanía.',
                    style: TextStyle(color: cs.onSurfaceVariant)),
              )
            : Column(children: [
                for (final w in _items)
                  ListTile(
                    enabled: w.active,
                    leading: Icon(Icons.warehouse_outlined, color: w.isDefault ? cs.primary : cs.onSurfaceVariant),
                    title: Row(children: [
                      Flexible(child: Text(w.name, style: const TextStyle(fontWeight: FontWeight.w700))),
                      if (w.isDefault) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(color: cs.primaryContainer, borderRadius: BorderRadius.circular(10)),
                          child: Text('Predeterminado', style: TextStyle(fontSize: 11, color: cs.onPrimaryContainer)),
                        ),
                      ],
                      if (!w.active) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(color: cs.surfaceContainerHighest, borderRadius: BorderRadius.circular(10)),
                          child: Text('Inactivo', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                        ),
                      ],
                    ]),
                    subtitle: SelectableText(
                      '${w.lat.toStringAsFixed(6)}, ${w.lng.toStringAsFixed(6)}${(w.address ?? '').isEmpty ? '' : '\n${w.address}'}',
                    ),
                    isThreeLine: (w.address ?? '').isNotEmpty,
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      IconButton(tooltip: 'Editar', icon: const Icon(Icons.edit_outlined), onPressed: () => _edit(w)),
                      if (w.used)
                        IconButton(
                          tooltip: w.active ? 'Ya tuvo despachos: no se elimina, solo se inactiva' : 'Activar',
                          icon: Icon(w.active ? Icons.toggle_on_rounded : Icons.toggle_off_outlined, size: 30, color: w.active ? cs.primary : null),
                          onPressed: () => _toggleActive(w),
                        )
                      else ...[
                        if (!w.isDefault)
                          IconButton(
                            tooltip: w.active ? 'Poner inactivo' : 'Activar',
                            icon: Icon(w.active ? Icons.toggle_on_rounded : Icons.toggle_off_outlined, size: 30, color: w.active ? cs.primary : null),
                            onPressed: () => _toggleActive(w),
                          ),
                        IconButton(tooltip: 'Eliminar', icon: const Icon(Icons.delete_outline_rounded), onPressed: () => _delete(w)),
                      ],
                    ]),
                  ),
              ]);

    final addBtn = Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      child: Align(
        alignment: Alignment.centerLeft,
        child: FilledButton.icon(onPressed: () => _edit(), icon: const Icon(Icons.add_rounded), label: const Text('Agregar almacén')),
      ),
    );

    if (widget.embedded) return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [list, addBtn]);
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Text('Almacenes de despacho', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
      ),
      Flexible(child: SingleChildScrollView(child: list)),
      addBtn,
    ]);
  }
}

/// Acepta "7.735077, -72.236832" (como lo copia Google Maps), con coma o espacio.
(double, double)? parseLatLng(String text) {
  final m = RegExp(r'^\s*(-?\d+(?:[.,]\d+)?)\s*[,;\s]\s*(-?\d+(?:[.,]\d+)?)\s*$').firstMatch(text.trim());
  if (m == null) return null;
  final lat = double.tryParse(m.group(1)!.replaceAll(',', '.'));
  final lng = double.tryParse(m.group(2)!.replaceAll(',', '.'));
  if (lat == null || lng == null || lat < -90 || lat > 90 || lng < -180 || lng > 180) return null;
  return (lat, lng);
}
