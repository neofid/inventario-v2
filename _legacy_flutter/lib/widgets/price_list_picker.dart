import 'package:flutter/material.dart';
import '../services/role_session.dart';
import '../services/supabase_service.dart';
import 'approve_code_dialog.dart';

/// Listas de precio con las que se puede facturar. `mayor1` es el precio del producto.
const kPriceLists = <String, String>{
  'mayor1': 'Mayor 1',
  'mayor2': 'Mayor 2',
  'gran': 'Gran mayor',
  'pdv': 'PDV',
  'deterioro': 'Por deterioro',
};

/// Precio por caja de un producto en la lista elegida. Si aún no tiene ese precio guardado,
/// Mayor 2 y Gran mayor se calculan con la fórmula estándar (Mayor 1 − 4,5 % y Mayor 1 ÷ 1,1);
/// PDV y Por deterioro no tienen fórmula: sin precio guardado, quedan en el Mayor 1.
double tierPrice(String list, double mayor1, Map<String, double?>? tiers) {
  final v = switch (list) { 'mayor2' => tiers?['mayor2'], 'gran' => tiers?['gran'], 'pdv' => tiers?['pdv'], 'deterioro' => tiers?['deterioro'], _ => null };
  if (v != null && v > 0) return v;
  double r2(double x) => (x * 100).roundToDouble() / 100;
  return switch (list) { 'mayor2' => r2(mayor1 * (1 - 0.045)), 'gran' => r2(mayor1 / 1.1), _ => mayor1 };
}

/// Pide el código OTP de un autorizador para cambiar la lista de precios. Devuelve false si se cancela o falla.
Future<bool> authorizePriceListChange(BuildContext context, String what, String listKey, {Map<String, String>? detalle}) async {
  try {
    if (await SupabaseService.precioSelfAuthorized()) return true; // quien autoriza no se pide el código a sí mismo
    final approvers = await SupabaseService.getPrecioApprovers();
    if (approvers.isEmpty) return true;
    if (!context.mounted) return false;
    final id = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ApproveCodeDialog(
        isPedido: true,
        approvers: approvers,
        payload: {'kind': 'precio', 'ref': what},
        // además del documento y la lista, el correo lleva vendedor, cliente, artículos y total (si la pantalla los entrega)
        summary: {'what': what, 'reason': 'Facturar con la lista ${kPriceLists[listKey]}', ...?detalle},
        headline: '$what\nCambio de lista de precios: ${kPriceLists[listKey]}',
      ),
    );
    return id != null;
  } catch (_) {
    if (RoleSession.active) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo pedir la autorización. Intenta de nuevo.')));
      return false;
    }
    return true;
  }
}

/// Selector de la lista de precios para facturar. Solo lo ve el administrador;
/// cambiar a una lista distinta de Mayor 1 pide el código OTP de un autorizador.
class PriceListPicker extends StatefulWidget {
  final String value;
  final String what; // texto para el código (p. ej. "Pedido #12" o "Venta nueva")
  /// Se llama con la lista elegida y los precios alternos por producto (id → {mayor2, gran, pdv}).
  final void Function(String list, Map<int, Map<String, double?>> tiers) onChanged;

  /// Datos del pedido para que quien autoriza vea qué autoriza: claves `seller`, `client`, `items` (uno por línea) y `amount`.
  /// Recibe la lista a la que se quiere cambiar y los precios de cada una.
  final Map<String, String> Function(String list, Map<int, Map<String, double?>> tiers)? describe;
  /// Ids de los productos del pedido: el aviso de "sin precio guardado" cuenta solo estos y no todo el catálogo.
  final Iterable<int> Function()? productIds;
  const PriceListPicker({super.key, required this.value, required this.what, required this.onChanged, this.describe, this.productIds});

  @override
  State<PriceListPicker> createState() => _PriceListPickerState();
}

class _PriceListPickerState extends State<PriceListPicker> {
  Map<int, Map<String, double?>> _tiers = {};
  bool _visible = false;
  bool _busy = false;
  String _default = 'mayor1';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      if (RoleSession.active && RoleSession.role != 'admin') return;
      final (t, def) = await (SupabaseService.getTierPrices(), SupabaseService.getDefaultPriceList()).wait;
      if (!mounted) return;
      setState(() {
        _tiers = t;
        _default = def;
        _visible = true;
      });
      // arranca con la lista predeterminada (la que se eligió en Ajuste de precios)
      if (def != widget.value) widget.onChanged(def, t);
    } catch (_) {}
  }

  Future<void> _choose(String key) async {
    if (key == widget.value || _busy) return;
    if (key != _default) {
      setState(() => _busy = true);
      final ok = await authorizePriceListChange(context, widget.what, key, detalle: widget.describe?.call(key, _tiers));
      if (mounted) setState(() => _busy = false);
      if (!ok) return;
    }
    if (!mounted) return;
    widget.onChanged(key, _tiers);
    if (key != 'mayor1') {
      final ids = widget.productIds?.call();
      final missing = ids == null ? 0 : ids.where((id) { final v = _tiers[id]?[key]; return v == null || v <= 0; }).length;
      if (missing > 0) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(key == 'pdv' || key == 'deterioro'
              ? '${missing == 1 ? '1 producto del pedido aún no tiene' : '$missing productos del pedido aún no tienen'} ${kPriceLists[key]} guardado: se factura con su Mayor 1 hasta aplicar precios.'
              : '${missing == 1 ? '1 producto del pedido aún no tiene' : '$missing productos del pedido aún no tienen'} ${kPriceLists[key]} guardado: se calcula con la fórmula estándar hasta aplicar precios.'),
        ));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    return Tooltip(
      message: 'Lista de precios con la que se factura. Cambiar de la predeterminada (${kPriceLists[_default]}) pide un código de autorización.',
      child: SizedBox(
        width: 190,
        child: DropdownButtonFormField<String>(
          key: ValueKey(widget.value),
          initialValue: widget.value,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Facturar con', isDense: true, border: OutlineInputBorder()),
          items: [for (final e in kPriceLists.entries) DropdownMenuItem(value: e.key, child: Text(e.key == _default ? '${e.value} (predeterminada)' : e.value))],
          onChanged: _busy ? null : (v) {
            if (v != null) _choose(v);
          },
        ),
      ),
    );
  }
}
