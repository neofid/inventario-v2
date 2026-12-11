/// Un renglón dentro de un bulto: qué producto y cuántas unidades.
class BultoLine {
  final int itemId;
  final String name;
  final String sku;
  final int qty;
  final int unitsPerBox; // >1: el producto viene en cajas y qty son cajas
  const BultoLine({required this.itemId, required this.name, required this.sku, required this.qty, this.unitsPerBox = 1});

  bool get byBox => unitsPerBox > 1;

  /// "1 caja (12 u)" / "3 u".
  String get qtyText => byBox ? '$qty ${qty == 1 ? 'caja' : 'cajas'} (${qty * unitsPerBox} u)' : '$qty u';
}

/// Bulto de un pedido armado en Almacén.
/// - 'paquete': filtros agrupados a mano en una caja aparte.
/// - 'caja': bulto automático (cada caja completa, o cada unidad de lo que no es filtro).
class PedidoBulto {
  final int id;
  final int number;
  final String kind;
  final List<BultoLine> lines;
  const PedidoBulto({required this.id, required this.number, required this.kind, required this.lines});

  bool get isPackage => kind == 'paquete';

  /// Agrupa las filas de get_role_pedido_bultos por bulto.
  static List<PedidoBulto> fromRows(List<dynamic> rows) {
    final byId = <int, PedidoBulto>{};
    final order = <int>[];
    for (final r in rows) {
      final m = r as Map<String, dynamic>;
      final id = (m['bulto_id'] as num).toInt();
      final line = BultoLine(
        itemId: (m['pedido_item_id'] as num).toInt(),
        name: m['product_name'] as String? ?? '',
        sku: m['product_sku'] as String? ?? '',
        qty: (m['quantity'] as num).toInt(),
        unitsPerBox: (m['units_per_box'] as num?)?.toInt() ?? 1,
      );
      final existing = byId[id];
      if (existing == null) {
        order.add(id);
        byId[id] = PedidoBulto(
          id: id,
          number: (m['number'] as num).toInt(),
          kind: m['kind'] as String? ?? 'paquete',
          lines: [line],
        );
      } else {
        existing.lines.add(line);
      }
    }
    return [for (final id in order) byId[id]!];
  }
}
