import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/cobranza.dart';
import '../services/supabase_service.dart';

final _money = NumberFormat('#,##0.00', 'es');

/// Saldo a favor de los clientes (lo que pagaron de más y quedó como crédito para su próxima factura).
class ClientFavor {
  static Map<int, double> _cache = {};
  static DateTime? _at;

  static Future<double> of(int clientId, {bool force = false}) async {
    final at = _at;
    if (force || at == null || DateTime.now().difference(at) > const Duration(seconds: 20)) {
      _cache = await SupabaseService.getClientCredits();
      _at = DateTime.now();
    }
    return _cache[clientId] ?? 0;
  }

  static void invalidate() => _at = null;

  /// Al facturar a crédito, el saldo a favor se aplica solo a la nueva factura (hasta cubrirla). Devuelve lo aplicado.
  static Future<double> applyToSale({required String salePurchaseId, required int clientId}) async {
    final favor = await of(clientId, force: true);
    if (favor <= 0.004) return 0;
    final cuenta = await SupabaseService.getCuentaIdByPurchaseId(salePurchaseId);
    if (cuenta == null) return 0;
    final take = await SupabaseService.cuentaBalance(cuenta);
    final amount = (favor < take ? favor : take);
    if (amount <= 0.004) return 0;
    await SupabaseService.registerCobranzaMulti(
      [cuenta],
      [CobranzaDraftLine(method: 'saldo_favor', currency: 'USD', amount: double.parse(amount.toStringAsFixed(2)), photos: const [])],
      note: 'Saldo a favor aplicado al facturar',
      immediate: true,
    );
    invalidate();
    return amount;
  }
}

/// Franja verde con el saldo a favor del cliente y, si se conoce el total, lo que le queda por pagar con ese saldo.
class ClientFavorBanner extends StatefulWidget {
  final int? clientId;
  final double? total; // total del pedido o la factura
  final bool? isCredit; // si es false (contado) se avisa que el saldo no se descuenta solo
  final EdgeInsetsGeometry margin;
  const ClientFavorBanner({super.key, required this.clientId, this.total, this.isCredit, this.margin = EdgeInsets.zero});

  @override
  State<ClientFavorBanner> createState() => _ClientFavorBannerState();
}

class _ClientFavorBannerState extends State<ClientFavorBanner> {
  double _favor = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant ClientFavorBanner old) {
    super.didUpdateWidget(old);
    if (old.clientId != widget.clientId) _load();
  }

  Future<void> _load() async {
    final id = widget.clientId;
    if (id == null) {
      if (mounted) setState(() => _favor = 0);
      return;
    }
    try {
      final f = await ClientFavor.of(id);
      if (mounted && widget.clientId == id) setState(() => _favor = f);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    if (widget.clientId == null || _favor <= 0.004) return const SizedBox.shrink();
    const green = Color(0xFF16A34A);
    final total = widget.total;
    final net = total == null ? null : (total - _favor).clamp(0, double.infinity).toDouble();
    return Container(
      width: double.infinity,
      margin: widget.margin,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(color: green.withAlpha(22), borderRadius: BorderRadius.circular(10), border: Border.all(color: green.withAlpha(110))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.savings_outlined, size: 18, color: green),
          const SizedBox(width: 8),
          Flexible(child: Text('Saldo a favor de este cliente: \$${_money.format(_favor)}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13, color: green))),
        ]),
        if (net != null && total != null && total > 0)
          Padding(
            padding: const EdgeInsets.only(top: 4, left: 26),
            child: Text(
              'Total \$${_money.format(total)}  −  saldo \$${_money.format(_favor < total ? _favor : total)}  =  a pagar \$${_money.format(net)}',
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5),
            ),
          ),
        if (widget.isCredit == false && net != null)
          const Padding(
            padding: EdgeInsets.only(top: 2, left: 26),
            child: Text('En ventas de contado el saldo se descuenta al cobrar; a crédito se aplica solo.', style: TextStyle(fontSize: 11.5)),
          ),
      ]),
    );
  }
}


/// En toda la línea del pedido (cargado, aprobado, en Almacén, facturado, en ruta, entregado): si el cliente tiene saldo a favor,
/// muestra que el pedido se paga con él (o ya se pagó) y cuánto queda de ese saldo.
class PedidoFavorBanner extends StatefulWidget {
  final int? pedidoId;
  final EdgeInsetsGeometry margin;
  const PedidoFavorBanner({super.key, required this.pedidoId, this.margin = EdgeInsets.zero});

  @override
  State<PedidoFavorBanner> createState() => _PedidoFavorBannerState();
}

class _PedidoFavorBannerState extends State<PedidoFavorBanner> {
  Map<String, dynamic>? _d;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant PedidoFavorBanner old) {
    super.didUpdateWidget(old);
    if (old.pedidoId != widget.pedidoId) _load();
  }

  Future<void> _load() async {
    final id = widget.pedidoId;
    if (id == null) return;
    try {
      final d = await SupabaseService.getPedidoFavor(id);
      if (mounted && widget.pedidoId == id) setState(() => _d = d);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final d = _d;
    if (d == null) return const SizedBox.shrink();
    double n(String k) => (d[k] as num?)?.toDouble() ?? 0;
    final favor = n('favor'), applied = n('applied'), willUse = n('will_use'), remaining = n('remaining');
    final invoiced = d['invoiced'] == true;
    final isCredit = d['is_credit'] == true;
    final status = d['status'] as String?;
    String line1;
    String? line2;
    if (invoiced && applied > 0.004) {
      line1 = 'Pagado con saldo a favor: \$${_money.format(applied)}';
      line2 = 'Saldo a favor restante del cliente: \$${_money.format(favor)}';
    } else if (!invoiced && isCredit && willUse > 0.004) {
      line1 = 'Se pagará con saldo a favor: \$${_money.format(willUse)}';
      line2 = 'Saldo a favor restante del cliente: \$${_money.format(remaining)}';
    } else if (!invoiced && !isCredit && favor > 0.004 && status != 'entregado') {
      line1 = 'El cliente tiene saldo a favor: \$${_money.format(favor)}';
      line2 = 'En contado no se descuenta solo: se usa al cobrar.';
    } else {
      return const SizedBox.shrink();
    }
    const green = Color(0xFF16A34A);
    return Container(
      width: double.infinity,
      margin: widget.margin,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(color: green.withAlpha(22), borderRadius: BorderRadius.circular(10), border: Border.all(color: green.withAlpha(110))),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Padding(padding: EdgeInsets.only(top: 1), child: Icon(Icons.savings_outlined, size: 18, color: green)),
        const SizedBox(width: 8),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(line1, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13, color: green)),
            if (line2 != null) Text(line2, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5)),
          ]),
        ),
      ]),
    );
  }
}
