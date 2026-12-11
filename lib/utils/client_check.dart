import 'package:flutter/material.dart';
import 'import_match.dart';

/// Un cliente ya registrado, con lo mínimo para compararlo.
typedef ExistingClient = ({int? id, String name, String? rif});

/// Antes de guardar un cliente se revisa que no se repita:
///  · mismo RIF que otro cliente → no se guarda (el RIF es único);
///  · mismo nombre (razón social) que otro cliente → no se guarda;
///  · nombre casi igual al de otro cliente con otro RIF → se avisa y se puede seguir, si de verdad son clientes distintos.
/// Devuelve true si se puede seguir guardando.
Future<bool> confirmClientDuplicates(
  BuildContext context, {
  required int? selfId,
  required String name,
  required String? rif,
  required Iterable<ExistingClient> existing,
}) async {
  final myRif = compact(rif ?? '');
  final myName = compact(name);
  final blockers = <String>[];
  final warnings = <String>[];
  for (final c in existing) {
    if (c.id != null && c.id == selfId) continue;
    final cRif = compact(c.rif ?? '');
    final sameRif = myRif.length >= 6 && cRif == myRif;
    final sameName = myName.isNotEmpty && compact(c.name) == myName;
    final sim = nameSim(name, c.name);
    if (sameRif) {
      blockers.add('El RIF $rif ya está registrado a nombre de «${c.name}». Un RIF no se puede repetir: usa ese cliente o corrige el RIF.');
    } else if (sameName) {
      blockers.add('Ya existe un cliente con el mismo nombre: «${c.name}» (RIF ${(c.rif ?? '').isEmpty ? 'sin RIF' : c.rif}). Revisa que no estés repitiendo el nombre de otro cliente.');
    } else if (sim >= 0.8 && myName.isNotEmpty) {
      warnings.add('Hay un cliente con el nombre casi igual: «${c.name}» (RIF ${(c.rif ?? '').isEmpty ? 'sin RIF' : c.rif}), y este tiene otro RIF. ¿Seguro que son clientes distintos?');
    }
    if (blockers.length + warnings.length >= 3) break;
  }
  if (blockers.isEmpty && warnings.isEmpty) return true;
  if (!context.mounted) return false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(blockers.isNotEmpty ? 'No se puede guardar así' : 'Revisa antes de guardar'),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final p in [...blockers, ...warnings]) Padding(padding: const EdgeInsets.only(bottom: 10), child: Text(p, style: const TextStyle(fontSize: 14))),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Volver y corregir')),
        if (blockers.isEmpty) TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar de todos modos')),
      ],
    ),
  );
  return blockers.isEmpty && ok == true;
}
