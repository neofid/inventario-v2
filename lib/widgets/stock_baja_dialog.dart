import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/product.dart';
import '../providers/inventory_provider.dart';
import '../screens/inventory_adjustments_screen.dart';
import '../utils/sku_label.dart';

const _bajaMotivos = [
  'Producto dañado',
  'Producto vencido',
  'Pérdida o robo',
  'Consumo interno',
  'Error de conteo',
  'Devolución al proveedor',
  'Otro',
];

/// La existencia no se edita a mano: solo baja con un motivo (queda en el
/// Historial como "Ajuste"), o cambia por compras, ventas y devoluciones.
/// Devuelve true si se registró la baja.
Future<bool> showStockBajaDialog(BuildContext context, Product product) async {
  // los ajustes pasan por el flujo con autorización y motivo obligatorio
  final result = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => InventoryAdjustmentsScreen(initialProduct: product)));
  return result == true;
}

class _BajaDialog extends StatefulWidget {
  final Product product;
  const _BajaDialog({required this.product});

  @override
  State<_BajaDialog> createState() => _BajaDialogState();
}

class _BajaDialogState extends State<_BajaDialog> {
  final _qtyCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();
  String? _motivo;
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _qtyCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final qty = int.tryParse(_qtyCtrl.text.trim());
    if (qty == null || qty <= 0) {
      setState(() => _error = 'Indica cuántas unidades das de baja.');
      return;
    }
    if (qty > widget.product.quantity) {
      setState(() => _error = 'Solo hay ${widget.product.quantity} en existencia.');
      return;
    }
    if (_motivo == null) {
      setState(() => _error = 'Elige el motivo de la baja.');
      return;
    }
    if (_motivo == 'Otro' && _noteCtrl.text.trim().isEmpty) {
      setState(() => _error = 'Escribe el motivo en la nota.');
      return;
    }
    setState(() {
      _error = null;
      _saving = true;
    });
    final note = _noteCtrl.text.trim();
    final ok = await context.read<InventoryProvider>().adjustStock(
          productId: widget.product.id!,
          quantityChange: -qty,
          type: 'Ajuste',
          notes: 'BAJA: $_motivo${note.isEmpty ? '' : ' - $note'}',
          unitPrice: widget.product.averageCost,
        );
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context, true);
    } else {
      setState(() {
        _saving = false;
        _error = 'No se pudo registrar la baja.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final qty = int.tryParse(_qtyCtrl.text.trim()) ?? 0;
    final remaining = widget.product.quantity - qty;
    return AlertDialog(
      title: const Text('Dar de baja'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(skuName(widget.product.sku, widget.product.name), style: const TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 2),
              Text('Existencia actual: ${widget.product.quantity}',
                  style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
              const SizedBox(height: 14),
              TextField(
                controller: _qtyCtrl,
                keyboardType: TextInputType.number,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Unidades a dar de baja *'),
                onChanged: (_) => setState(() => _error = null),
              ),
              if (qty > 0 && qty <= widget.product.quantity)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('Quedarán $remaining', style: const TextStyle(fontSize: 12)),
                ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _motivo,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Motivo *'),
                items: _bajaMotivos.map((m) => DropdownMenuItem(value: m, child: Text(m))).toList(),
                onChanged: (v) => setState(() {
                  _motivo = v;
                  _error = null;
                }),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _noteCtrl,
                decoration: InputDecoration(
                  labelText: _motivo == 'Otro' ? 'Nota *' : 'Nota (opcional)',
                ),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: 12.5)),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context, false), child: const Text('Cancelar')),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('Dar de baja'),
        ),
      ],
    );
  }
}
