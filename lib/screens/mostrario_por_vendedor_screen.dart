import 'package:flutter/material.dart';
import '../services/supabase_service.dart';
import '../utils/sku_label.dart';

/// Qué tiene cada vendedor en su mostrario (muestras que dejó o tiene en la calle),
/// para que Oficina le haga seguimiento sin que eso implique crearle una cuenta
/// por cobrar: solo nace una factura real cuando se vende de verdad al cliente.
class MostrarioPorVendedorScreen extends StatefulWidget {
  /// true cuando vive como pestaña dentro de Inventario (ya tiene AppBar propio).
  final bool embedded;
  /// false para el vendedor viendo solo lo suyo ("Mis Muestras"): no hace falta repetir su propio nombre como encabezado.
  final bool showSellerHeader;
  final String title;
  const MostrarioPorVendedorScreen({super.key, this.embedded = false, this.showSellerHeader = true, this.title = 'Muestras por vendedor'});

  @override
  State<MostrarioPorVendedorScreen> createState() => _MostrarioPorVendedorScreenState();
}

class _MostrarioPorVendedorScreenState extends State<MostrarioPorVendedorScreen> {
  List<Map<String, dynamic>>? _rows;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final rows = await SupabaseService.getMostrarioPorVendedor();
      if (mounted) setState(() { _rows = rows; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  String _ago(DateTime? d) {
    if (d == null) return '';
    final days = DateTime.now().difference(d).inDays;
    if (days <= 0) return 'hoy';
    if (days == 1) return 'hace 1 día';
    return 'hace $days días';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final rows = _rows;
    final content = RefreshIndicator(
      onRefresh: _load,
      child: _error != null
          ? ListView(children: [
              Padding(padding: const EdgeInsets.all(24), child: Text('No se pudo cargar: $_error')),
            ])
          : rows == null
              ? const Center(child: CircularProgressIndicator())
              : rows.isEmpty
                  ? ListView(children: [
                      Padding(padding: const EdgeInsets.all(32), child: Center(child: Text(widget.showSellerHeader ? 'Ningún vendedor tiene muestras en su mostrario ahora mismo.' : 'No tienes muestras en tu mostrario ahora mismo.'))),
                    ])
                  : _groupedList(rows, cs),
    );
    if (widget.embedded) return content;
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: content,
    );
  }

  Widget _groupedList(List<Map<String, dynamic>> rows, ColorScheme cs) {
    final bySeller = <int, List<Map<String, dynamic>>>{};
    final sellerNames = <int, String>{};
    for (final r in rows) {
      final id = (r['seller_id'] as num).toInt();
      bySeller.putIfAbsent(id, () => []).add(r);
      sellerNames[id] = r['seller_name'] as String? ?? '—';
    }
    final sellerIds = bySeller.keys.toList()..sort((a, b) => (sellerNames[a] ?? '').compareTo(sellerNames[b] ?? ''));
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        for (final sid in sellerIds) ...[
          if (widget.showSellerHeader)
            Padding(
              padding: const EdgeInsets.only(top: 12, bottom: 6),
              child: Text(sellerNames[sid] ?? '—', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: cs.primary)),
            ),
          for (final r in bySeller[sid]!)
            Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(110), borderRadius: BorderRadius.circular(10)),
              child: Row(children: [
                Expanded(child: Text(skuName('${r['sku']}', '${r['name']}'), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
                const SizedBox(width: 8),
                Text('${r['quantity']} u', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
                const SizedBox(width: 10),
                Text(_ago(r['delivered_at'] == null ? null : DateTime.tryParse('${r['delivered_at']}')), style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
              ]),
            ),
        ],
      ],
    );
  }
}
