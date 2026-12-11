import 'package:flutter/material.dart';
import '../models/product.dart';
import '../services/supabase_service.dart';

/// Orden de los productos en los catálogos (el del catálogo impreso de Diservenca): se reordena arrastrando.
/// Lo que no se ha ordenado va al final.
class ProductOrderScreen extends StatefulWidget {
  const ProductOrderScreen({super.key});

  @override
  State<ProductOrderScreen> createState() => _ProductOrderScreenState();
}

class _ProductOrderScreenState extends State<ProductOrderScreen> {
  List<Product> _all = [];
  bool _loading = true;
  bool _saving = false;
  bool _dirty = false;
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final l = [for (final p in await SupabaseService.getProducts()) if (p.active && p.id != null) p];
    l.sort((a, b) {
      final x = a.sortOrder ?? 1 << 30, y = b.sortOrder ?? 1 << 30;
      return x != y ? x.compareTo(y) : a.name.compareTo(b.name);
    });
    if (mounted) setState(() {
      _all = l;
      _loading = false;
    });
  }

  List<Product> get _shown {
    final q = _search.text.trim().toLowerCase();
    return q.isEmpty ? _all : [for (final p in _all) if (p.name.toLowerCase().contains(q) || p.sku.toLowerCase().contains(q) || p.marca.toLowerCase().contains(q)) p];
  }

  void _reorder(int o, int n) {
    final shown = _shown;
    if (n > o) n -= 1;
    final ids = [for (final p in shown) p.id!];
    final moved = ids.removeAt(o);
    ids.insert(n, moved);
    // con un filtro puesto, el orden se mueve entre los que se ven; los demás conservan su lugar
    final byId = {for (final p in _all) p.id!: p};
    final shownSet = {for (final p in shown) p.id!};
    var k = 0;
    setState(() {
      _all = [for (final p in _all) shownSet.contains(p.id) ? byId[ids[k++]]! : p];
      _dirty = true;
    });
  }

  void _moveToTop(Product p) {
    setState(() {
      _all = [p, for (final x in _all) if (x.id != p.id) x];
      _dirty = true;
    });
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await SupabaseService.setProductsOrder([for (final p in _all) p.id!]);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Orden guardado')));
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo guardar: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final shown = _shown;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Orden de los productos'),
        actions: [
          TextButton.icon(
            onPressed: _all.isEmpty
                ? null
                : () => setState(() {
                      _all = [..._all]..sort((a, b) => a.name.compareTo(b.name));
                      _dirty = true;
                    }),
            icon: const Icon(Icons.sort_by_alpha_rounded, size: 18),
            label: const Text('A–Z'),
          ),
          const SizedBox(width: 4),
          FilledButton(onPressed: _saving || !_dirty ? null : _save, child: _saving ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Guardar')),
          const SizedBox(width: 12),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 900),
                child: Column(children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                    child: TextField(
                      controller: _search,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(hintText: 'Buscar por nombre, código o marca', prefixIcon: Icon(Icons.search_rounded), isDense: true),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text('Arrastra ≡ para mover un producto, o toca la flecha para subirlo al principio. Este es el orden que ven el cliente y el vendedor en el catálogo.', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                    ),
                  ),
                  Expanded(
                    child: ReorderableListView.builder(
                      buildDefaultDragHandles: false,
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                      itemCount: shown.length,
                      onReorder: _reorder,
                      itemBuilder: (_, i) {
                        final p = shown[i];
                        final pos = _all.indexWhere((x) => x.id == p.id) + 1;
                        return Container(
                          key: ValueKey(p.id),
                          margin: const EdgeInsets.only(bottom: 6),
                          decoration: BoxDecoration(border: Border.all(color: cs.outlineVariant), borderRadius: BorderRadius.circular(12), color: cs.surface),
                          child: ListTile(
                            dense: true,
                            leading: CircleAvatar(radius: 16, backgroundColor: cs.primaryContainer, child: Text('$pos', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: cs.onPrimaryContainer))),
                            title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                            subtitle: Text('${p.sku}${p.marca.isEmpty ? '' : '  ·  ${p.marca}'}', style: const TextStyle(fontSize: 11.5)),
                            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                              IconButton(tooltip: 'Subir al principio', icon: const Icon(Icons.vertical_align_top_rounded, size: 19), onPressed: () => _moveToTop(p)),
                              ReorderableDragStartListener(index: i, child: const MouseRegion(cursor: SystemMouseCursors.grab, child: Padding(padding: EdgeInsets.all(8), child: Icon(Icons.drag_handle_rounded)))),
                            ]),
                          ),
                        );
                      },
                    ),
                  ),
                ]),
              ),
            ),
    );
  }
}
