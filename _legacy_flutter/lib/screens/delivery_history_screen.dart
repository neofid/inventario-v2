import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/role_delivery_item.dart';
import '../services/supabase_service.dart';
import 'despachador_pedido_detail_screen.dart';
import '../widgets/pager_bar.dart';
import '../widgets/role_sidebar_shell.dart';

/// Historial de pedidos ya entregados por el despachador — antes
/// desaparecían del todo al marcarlos como entregados.
class DeliveryHistoryScreen extends StatefulWidget {
  const DeliveryHistoryScreen({super.key});

  @override
  State<DeliveryHistoryScreen> createState() => _DeliveryHistoryScreenState();
}

class _DeliveryHistoryScreenState extends State<DeliveryHistoryScreen> {
  List<RoleDeliveryRecord> _records = [];
  bool _loading = true;
  String? _error;
  int _pageSize = 5; // siempre abre en 5
  int _page = 0;

  List<RoleDeliveryRecord> get _paged {
    final p = PagerBar.clampPage(_page, _records.length, _pageSize);
    return _records.skip(p * _pageSize).take(_pageSize).toList();
  }
  static final _fmt = NumberFormat('#,##0.00', 'es');
  static final _dateFmt = DateFormat('d MMM yyyy, hh:mm a', 'es');

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await SupabaseService.getRoleDeliveryHistory();
      if (!mounted) return;
      setState(() {
        _records = data;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudo cargar el historial. Desliza hacia abajo para reintentar.';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Historial de entregas')),
      body: Column(children: [
        Expanded(child: RefreshIndicator(
        onRefresh: _load,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? ListView(
                    children: [
                      const SizedBox(height: 120),
                      Center(
                        child: Column(
                          children: [
                            Icon(Icons.error_outline_rounded, size: 56, color: cs.error),
                            const SizedBox(height: 12),
                            Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: cs.onSurfaceVariant)),
                          ],
                        ),
                      ),
                    ],
                  )
                : _records.isEmpty
                ? ListView(
                    children: [
                      const SizedBox(height: 120),
                      Center(
                        child: Column(
                          children: [
                            Icon(Icons.history_rounded, size: 56, color: cs.outlineVariant),
                            const SizedBox(height: 12),
                            Text('Todavía no has entregado ningún pedido.',
                                style: TextStyle(color: cs.onSurfaceVariant)),
                          ],
                        ),
                      ),
                    ],
                  )
                : ListView.builder(
                    padding: const EdgeInsets.all(16),
                    itemCount: _paged.length,
                    itemBuilder: (context, i) {
                      final r = _paged[i];
                      return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        decoration: BoxDecoration(
                          color: cs.surface,
                          borderRadius: BorderRadius.circular(12),
                          border: Border(left: BorderSide(color: const Color(0xFF10B981), width: 4)),
                        ),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => pushRoleScreen(context, DespachadorPedidoDetailScreen(pedidoId: r.id)),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Row(
                          children: [
                            if (r.deliveryPhotoUrl != null)
                              ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: Image.network(r.deliveryPhotoUrl!, width: 48, height: 48, fit: BoxFit.cover),
                              )
                            else
                              Container(
                                width: 48, height: 48,
                                decoration: BoxDecoration(
                                  color: const Color(0xFFEAF8EF),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: const Icon(Icons.check_circle_rounded, color: Color(0xFF10B981)),
                              ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('Pedido #${r.id} · ${r.clientName ?? 'Cliente'}',
                                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                                  const SizedBox(height: 2),
                                  if (r.deliveredAt != null)
                                    Text(_dateFmt.format(r.deliveredAt!),
                                        style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                                  if (r.clientAddress != null && r.clientAddress!.isNotEmpty)
                                    Text(r.clientAddress!,
                                        style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                                        maxLines: 1, overflow: TextOverflow.ellipsis),
                                ],
                              ),
                            ),
                            Text('\$${_fmt.format(r.total)}', style: const TextStyle(fontWeight: FontWeight.w800)),
                            Icon(Icons.chevron_right_rounded, color: cs.onSurfaceVariant),
                          ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
      )),
        if (!_loading && _records.isNotEmpty)
          PagerBar(
            total: _records.length,
            pageSize: _pageSize,
            page: PagerBar.clampPage(_page, _records.length, _pageSize),
            itemsLabel: 'Entregas',
            sizes: const [5, 10, 20, 50],
            onPageSizeChanged: (v) => setState(() {
              _pageSize = v;
              _page = 0;
            }),
            onPageChanged: (pg) => setState(() => _page = pg),
          ),
      ]),
    );
  }
}
