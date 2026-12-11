import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/seller.dart';
import '../services/supabase_service.dart';
import '../utils/sku_label.dart';

final _n = NumberFormat('#,##0', 'es');
int _i(dynamic v) => (v as num?)?.toInt() ?? 0;

/// Una transferencia posible: de dónde a dónde, ya decidido antes de elegir el
/// producto. Solo hay dos tramos reales (nunca Principal <-> un vendedor directo):
///   Almacén Principal  <->  Mostrario detallados  <->  Vendedor
class _Route {
  final String fromLabel;
  final String toLabel;
  final bool toMostrario; // como lo espera mostrario_transfer: true = hacia el vendedor o hacia el mostrario; false = al revés
  final Seller? seller; // null = tramo Principal <-> Mostrario detallados
  final String fromField; // columna de get_mostrario que trae la existencia del ORIGEN
  final bool onlyFullBoxes;
  const _Route({required this.fromLabel, required this.toLabel, required this.toMostrario, required this.seller, required this.fromField, required this.onlyFullBoxes});
}

/// Transferir unidades detalladas (solo oficina y administrador): primero se elige
/// de dónde a dónde (Principal <-> Mostrario detallados <-> Vendedor), y recién ahí
/// se elige el producto y la cantidad — así nunca se ven dos existencias a la vez
/// sin saber cuál es el origen.
Future<void> showMostrarioTransfer(BuildContext context) async {
  List<Seller> sellers;
  try {
    sellers = await SupabaseService.getSellers(onlyActive: true);
  } catch (_) {
    sellers = const [];
  }
  if (!context.mounted) return;

  // Paso 1: Desde -> Hacia.
  var usaVendedor = false;
  Seller? seller;
  var toMostrario = true; // sentido dentro del tramo elegido
  final route = await showDialog<_Route>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
      _Route buildRoute() {
        if (!usaVendedor) {
          return toMostrario
              ? const _Route(fromLabel: 'Almacén Principal', toLabel: 'Mostrario detallados', toMostrario: true, seller: null, fromField: 'principal', onlyFullBoxes: true)
              : const _Route(fromLabel: 'Mostrario detallados', toLabel: 'Almacén Principal', toMostrario: false, seller: null, fromField: 'mostrario', onlyFullBoxes: true);
        }
        final nombre = seller?.name ?? '';
        return toMostrario
            ? _Route(fromLabel: 'Mostrario detallados', toLabel: nombre, toMostrario: true, seller: seller, fromField: 'mostrario_general', onlyFullBoxes: false)
            : _Route(fromLabel: nombre, toLabel: 'Mostrario detallados', toMostrario: false, seller: seller, fromField: 'mostrario', onlyFullBoxes: false);
      }

      final puedeContinuar = !usaVendedor || seller != null;
      return AlertDialog(
        title: const Text('Transferir unidades detalladas'),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(value: false, label: FittedBox(fit: BoxFit.scaleDown, child: const Text('Principal ⇄ Mostrario', softWrap: false))),
                  ButtonSegment(value: true, label: FittedBox(fit: BoxFit.scaleDown, child: const Text('Mostrario ⇄ Vendedor', softWrap: false))),
                ],
                selected: {usaVendedor},
                onSelectionChanged: (s) => setD(() {
                  usaVendedor = s.first;
                  toMostrario = true;
                }),
              ),
              const SizedBox(height: 14),
              if (usaVendedor) ...[
                const Text('Vendedor', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                const SizedBox(height: 6),
                DropdownButtonFormField<Seller>(
                  initialValue: seller,
                  isExpanded: true,
                  decoration: const InputDecoration(isDense: true, border: OutlineInputBorder(), hintText: 'Elige un vendedor'),
                  items: [for (final s in sellers) DropdownMenuItem(value: s, child: Text(s.name, overflow: TextOverflow.ellipsis))],
                  onChanged: (v) => setD(() => seller = v),
                ),
                const SizedBox(height: 10),
              ],
              const Text('Dirección', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
              const SizedBox(height: 6),
              if (!usaVendedor) ...[
                RadioListTile<bool>(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Almacén Principal  →  Mostrario detallados'),
                  value: true,
                  groupValue: toMostrario,
                  onChanged: (v) => setD(() => toMostrario = v!),
                ),
                RadioListTile<bool>(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Mostrario detallados  →  Almacén Principal'),
                  value: false,
                  groupValue: toMostrario,
                  onChanged: (v) => setD(() => toMostrario = v!),
                ),
              ] else ...[
                RadioListTile<bool>(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('Mostrario detallados  →  ${seller?.name ?? '…'}'),
                  value: true,
                  groupValue: toMostrario,
                  onChanged: seller == null ? null : (v) => setD(() => toMostrario = v!),
                ),
                RadioListTile<bool>(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('${seller?.name ?? '…'}  →  Mostrario detallados'),
                  value: false,
                  groupValue: toMostrario,
                  onChanged: seller == null ? null : (v) => setD(() => toMostrario = v!),
                ),
              ],
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(onPressed: puedeContinuar ? () => Navigator.pop(ctx, buildRoute()) : null, child: const Text('Continuar')),
        ],
      );
    }),
  );
  if (route == null || !context.mounted) return;

  // Paso 2: elegir el producto, mostrando solo la existencia del ORIGEN elegido.
  List<Map<String, dynamic>> rows;
  try {
    rows = await SupabaseService.getMostrario(sellerId: route.seller?.id);
  } catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo cargar: $e')));
    return;
  }
  if (!context.mounted) return;
  final search = TextEditingController();
  final picked = await showDialog<Map<String, dynamic>>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
      final q = search.text.trim().toLowerCase();
      final list = rows.where((r) => q.isEmpty || '${r['sku']} ${r['name']}'.toLowerCase().contains(q)).take(60).toList();
      return AlertDialog(
        title: Text('${route.fromLabel}  →  ${route.toLabel}', style: const TextStyle(fontSize: 15)),
        content: SizedBox(
          width: 480,
          height: 480,
          child: Column(children: [
            TextField(controller: search, autofocus: true, onChanged: (_) => setD(() {}), decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Buscar producto o SKU', border: OutlineInputBorder(), isDense: true)),
            const SizedBox(height: 8),
            Expanded(
              child: ListView(children: [
                for (final r in list)
                  ListTile(
                    dense: true,
                    title: Text(skuName('${r['sku']}', '${r['name']}'), maxLines: 2, overflow: TextOverflow.ellipsis),
                    subtitle: Text('${route.fromLabel}: ${_n.format(_i(r[route.fromField]))} u'),
                    onTap: () => Navigator.pop(ctx, r),
                  ),
                if (list.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('No hay productos con ese filtro.')),
              ]),
            ),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cerrar'))],
      );
    }),
  );
  if (picked == null || !context.mounted) return;

  // Paso 3: cantidad.
  final upb = _i(picked['units_per_box']) > 1 ? _i(picked['units_per_box']) : 1;
  final disponible = _i(picked[route.fromField]);
  var inBoxes = false;
  final ctrl = TextEditingController();
  String? error;
  var success = false;
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
      final onlyFull = route.onlyFullBoxes && upb > 1;
      if (success) {
        return AlertDialog(
          content: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Container(
                width: 56,
                height: 56,
                decoration: const BoxDecoration(color: Color(0xFFFFE9DA), shape: BoxShape.circle),
                child: const Icon(Icons.check_rounded, color: Color(0xFFF2600C), size: 30),
              ),
              const SizedBox(height: 14),
              Text('Transferido de ${route.fromLabel} a ${route.toLabel}', textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
            ]),
          ),
        );
      }
      return AlertDialog(
        title: Text(skuName('${picked['sku']}', '${picked['name']}'), style: const TextStyle(fontSize: 15)),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${route.fromLabel}  →  ${route.toLabel}', style: const TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              Text('Disponible en ${route.fromLabel}: ${_n.format(disponible)} u${upb > 1 && route.onlyFullBoxes ? ' (${_n.format(disponible ~/ upb)} cajas)' : ''}', style: const TextStyle(fontSize: 12.5)),
              const SizedBox(height: 10),
              if (onlyFull)
                SegmentedButton<bool>(
                  showSelectedIcon: false,
                  segments: [const ButtonSegment(value: false, label: Text('Unidades')), ButtonSegment(value: true, label: Text('Cajas de $upb'))],
                  selected: {inBoxes},
                  onSelectionChanged: (s) => setD(() => inBoxes = s.first),
                ),
              if (onlyFull) const SizedBox(height: 8),
              TextField(
                controller: ctrl,
                autofocus: true,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(labelText: inBoxes ? 'Cajas a pasar' : 'Unidades a pasar', helperText: 'Máximo ${_n.format(disponible)} unidades${onlyFull ? ' · solo de $upb en $upb' : ''}', border: const OutlineInputBorder(), errorText: error),
              ),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(
            onPressed: () async {
              final v = int.tryParse(ctrl.text.trim());
              if (v == null || v <= 0) {
                setD(() => error = 'Escribe una cantidad');
                return;
              }
              final units = inBoxes ? v * upb : v;
              if (onlyFull && units % upb != 0) {
                setD(() => error = 'Solo se pasan cajas completas: escribe múltiplos de $upb unidades');
                return;
              }
              if (units > disponible) {
                setD(() => error = 'Solo hay ${_n.format(disponible)} unidades disponibles');
                return;
              }
              try {
                await SupabaseService.mostrarioTransfer(productId: (picked['product_id'] as num).toInt(), units: units, toMostrario: route.toMostrario, sellerId: route.seller?.id);
                if (!ctx.mounted) return;
                setD(() => success = true);
                await Future.delayed(const Duration(milliseconds: 1400));
                if (ctx.mounted) Navigator.pop(ctx);
              } catch (e) {
                setD(() => error = '$e'.replaceFirst('Exception: ', ''));
              }
            },
            child: const Text('Transferir'),
          ),
        ],
      );
    }),
  );
}
