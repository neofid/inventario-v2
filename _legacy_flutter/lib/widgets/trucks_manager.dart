import 'package:flutter/material.dart';
import '../models/role_ruta.dart';
import '../services/supabase_service.dart';

String _cleanErr(Object e) => '$e'.replaceFirst(RegExp(r'^.*?message: '), '').replaceAll(RegExp(r', code:.*$'), '').replaceFirst('Exception: ', '');

/// Camiones (nombre, placa, características, capacidad en kg y despachador). Cada ruta va anclada a un camión
/// y no puede pasar de su capacidad. Un camión que ya tuvo rutas no se elimina: se pone inactivo.
class TrucksManager extends StatefulWidget {
  const TrucksManager({super.key});

  @override
  State<TrucksManager> createState() => _TrucksManagerState();
}

class _TrucksManagerState extends State<TrucksManager> {
  List<RoleTruck> _items = [];
  List<RoleDriver> _drivers = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final (trucks, drivers) = await (
        SupabaseService.getRoleTrucks(includeInactive: true),
        SupabaseService.getRoleDrivers(),
      ).wait;
      if (!mounted) return;
      setState(() {
        _items = trucks;
        _drivers = drivers;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      _snack('Error: ${_cleanErr(e)}');
    }
  }

  void _snack(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _edit([RoleTruck? t]) async {
    final name = TextEditingController(text: t?.name ?? '');
    final plate = TextEditingController(text: t?.plate ?? '');
    final desc = TextEditingController(text: t?.description ?? '');
    final cap = TextEditingController(text: t == null ? '' : t.capacityKg.toString().replaceAll(RegExp(r'\.0+$'), '').replaceAll('.', ','));
    String? driver = t?.driverAccountId;
    final formKey = GlobalKey<FormState>();

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(t == null ? 'Nuevo camión' : 'Editar camión'),
          content: SizedBox(
            width: 440,
            child: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  TextFormField(
                    controller: name,
                    autofocus: true,
                    decoration: const InputDecoration(labelText: 'Nombre', hintText: 'Ej: Camión 1', border: OutlineInputBorder()),
                    validator: (v) => (v ?? '').trim().isEmpty ? 'Escribe el nombre' : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: plate,
                    textCapitalization: TextCapitalization.characters,
                    decoration: const InputDecoration(labelText: 'Placa (opcional)', border: OutlineInputBorder()),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: cap,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                      labelText: 'Capacidad de carga',
                      suffixText: 'kg',
                      helperText: 'La ruta no podrá pasar de este peso',
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) {
                      final n = double.tryParse((v ?? '').trim().replaceAll(',', '.'));
                      return (n == null || n <= 0) ? 'Escribe una capacidad mayor a 0' : null;
                    },
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: desc,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'Características (opcional)',
                      hintText: 'Ej: Furgón cerrado, 2022, con refrigeración',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String?>(
                    initialValue: driver,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Despachador', border: OutlineInputBorder()),
                    items: [
                      const DropdownMenuItem<String?>(value: null, child: Text('Sin despachador')),
                      for (final d in _drivers) DropdownMenuItem<String?>(value: d.accountId, child: Text(d.displayName)),
                    ],
                    onChanged: (v) => setD(() => driver = v),
                  ),
                  const SizedBox(height: 4),
                  const Text('Un despachador maneja un solo camión: si ya tiene otro, pasa a este.', style: TextStyle(fontSize: 12)),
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
    try {
      await SupabaseService.saveRoleTruck(
        id: t?.id,
        name: name.text.trim(),
        plate: plate.text.trim(),
        description: desc.text.trim(),
        capacityKg: double.parse(cap.text.trim().replaceAll(',', '.')),
        driverAccountId: driver,
      );
      await _load();
    } catch (e) {
      _snack('Error: ${_cleanErr(e)}');
    }
  }

  Future<void> _toggleActive(RoleTruck t) async {
    try {
      await SupabaseService.setRoleTruckActive(t.id, !t.active);
      await _load();
    } catch (e) {
      _snack(_cleanErr(e));
    }
  }

  Future<void> _delete(RoleTruck t) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Eliminar camión'),
        content: Text('¿Eliminar "${t.name}"?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Eliminar')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await SupabaseService.deleteRoleTruck(t.id);
      await _load();
    } catch (e) {
      _snack(_cleanErr(e));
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
                child: Text('Todavía no hay camiones. Agrega uno para poder planificar rutas.', style: TextStyle(color: cs.onSurfaceVariant)),
              )
            : Column(children: [
                for (final t in _items)
                  ListTile(
                    enabled: t.active,
                    leading: Icon(Icons.local_shipping_outlined, color: t.active ? cs.primary : cs.onSurfaceVariant),
                    title: Row(children: [
                      Flexible(child: Text(t.label, style: const TextStyle(fontWeight: FontWeight.w700))),
                      if (!t.active) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(color: cs.surfaceContainerHighest, borderRadius: BorderRadius.circular(10)),
                          child: Text('Inactivo', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                        ),
                      ],
                    ]),
                    subtitle: Text(
                      [
                        'Capacidad ${fmtKg(t.capacityKg)}',
                        t.driverName == null ? 'Sin despachador' : 'Despachador: ${t.driverName}',
                        if ((t.description ?? '').isNotEmpty) t.description!,
                      ].join('\n'),
                    ),
                    isThreeLine: (t.description ?? '').isNotEmpty,
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      IconButton(tooltip: 'Editar', icon: const Icon(Icons.edit_outlined), onPressed: () => _edit(t)),
                      if (t.used)
                        IconButton(
                          tooltip: t.active ? 'Ya tuvo rutas: no se elimina, solo se inactiva' : 'Activar',
                          icon: Icon(t.active ? Icons.toggle_on_rounded : Icons.toggle_off_outlined, size: 30, color: t.active ? cs.primary : null),
                          onPressed: () => _toggleActive(t),
                        )
                      else ...[
                        IconButton(
                          tooltip: t.active ? 'Poner inactivo' : 'Activar',
                          icon: Icon(t.active ? Icons.toggle_on_rounded : Icons.toggle_off_outlined, size: 30, color: t.active ? cs.primary : null),
                          onPressed: () => _toggleActive(t),
                        ),
                        IconButton(tooltip: 'Eliminar', icon: const Icon(Icons.delete_outline_rounded), onPressed: () => _delete(t)),
                      ],
                    ]),
                  ),
              ]);

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      list,
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        child: Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.icon(onPressed: () => _edit(), icon: const Icon(Icons.add_rounded), label: const Text('Agregar camión')),
        ),
      ),
    ]);
  }
}

/// Despachadores y el camión que maneja cada uno (se puede cambiar o quitar).
class DriversManager extends StatefulWidget {
  const DriversManager({super.key});

  @override
  State<DriversManager> createState() => _DriversManagerState();
}

class _DriversManagerState extends State<DriversManager> {
  List<RoleTruck> _trucks = [];
  List<RoleDriver> _drivers = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final (trucks, drivers) = await (
        SupabaseService.getRoleTrucks(),
        SupabaseService.getRoleDrivers(),
      ).wait;
      if (!mounted) return;
      setState(() {
        _trucks = trucks;
        _drivers = drivers;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: ${_cleanErr(e)}')));
    }
  }

  Future<void> _assign(RoleDriver d, int? truckId) async {
    try {
      await SupabaseService.setRoleDriverTruck(d.accountId, truckId);
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_cleanErr(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_loading) return const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()));
    if (_drivers.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Text('No hay cuentas de despachador. Se crean en Configuración → Usuarios y roles.', style: TextStyle(color: cs.onSurfaceVariant)),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: Text('Cada despachador maneja un camión. Al crear una ruta se elige el camión y el despachador va con él.',
            style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
      ),
      for (final d in _drivers)
        Builder(builder: (_) {
          final mine = _trucks.where((t) => t.driverAccountId == d.accountId).firstOrNull;
          return ListTile(
            leading: Icon(Icons.badge_outlined, color: cs.primary),
            title: Text(d.displayName, style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(mine == null ? 'Sin camión asignado' : 'Camión asignado'),
            trailing: SizedBox(
              width: 270,
              child: DropdownButtonFormField<int?>(
                key: ValueKey('${d.accountId}-${mine?.id}'),
                initialValue: mine?.id,
                isExpanded: true,
                decoration: const InputDecoration(isDense: true, border: OutlineInputBorder(), labelText: 'Camión'),
                items: [
                  const DropdownMenuItem<int?>(value: null, child: Text('Sin camión')),
                  for (final t in _trucks)
                    DropdownMenuItem<int?>(
                      value: t.id,
                      child: Text(
                        '${t.label} · ${fmtKg(t.capacityKg)}${t.driverAccountId != null && t.driverAccountId != d.accountId ? ' (de ${t.driverName ?? 'otro'})' : ''}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (v) => _assign(d, v),
              ),
            ),
          );
        }),
    ]);
  }
}
