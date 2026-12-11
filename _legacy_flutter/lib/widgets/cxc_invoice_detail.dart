import '../utils/safe_pick.dart';
import 'package:flutter/material.dart';
import '../utils/upper_case_formatter.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/cobranza.dart';
import '../models/cpc_abono.dart';
import '../models/cuenta_por_cobrar.dart';
import '../services/dashboard_access.dart';
import '../services/role_session.dart';
import '../services/supabase_service.dart';
import '../utils/image_compress.dart';
import 'cobranza_receipt_buttons.dart';
import 'change_pago_rate_dialog.dart';
import 'approve_code_dialog.dart';
import 'product_gallery.dart';
import '../screens/notas_credito_tab.dart' show NotaCreditoScreen;

final _money = NumberFormat('#,##0.00', 'es');
final _date = DateFormat('dd/MM/yyyy');
const _orange = Color(0xFFF2600C);
const _peach = Color(0xFFFFD2A8);
const _peachBg = Color(0xFFFFE9DA);

/// Detalle de una factura por cobrar: datos de la factura arriba y todos los pagos recibidos, en una ventana ancha
/// para verlo sin desplazarse. Los pagos no se eliminan: solo se corrigen (monto, comprobante, referencia).
Future<void> showCxcInvoiceDetail(BuildContext context, CuentaPorCobrar cuenta, {String? seller, VoidCallback? onChanged}) {
  return showDialog(
    context: context,
    builder: (_) => Dialog(
      // el tema de la app limita los diálogos a 480 px; este modal necesita todo el ancho
      constraints: const BoxConstraints(minWidth: 280, maxWidth: 760),
      backgroundColor: Colors.white,
      insetPadding: const EdgeInsets.all(10),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      // ancho fijo (casi toda la pantalla, hasta 1240 px): con solo un tope el diálogo se encogía al tamaño de su contenido
      child: SizedBox(
        width: (MediaQuery.of(context).size.width - 20).clamp(300.0, 760.0),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.95),
          child: _InvoiceDetail(cuenta: cuenta, seller: seller, onChanged: onChanged),
        ),
      ),
    ),
  );
}

class _InvoiceDetail extends StatefulWidget {
  final CuentaPorCobrar cuenta;
  final String? seller;
  final VoidCallback? onChanged;
  const _InvoiceDetail({required this.cuenta, this.seller, this.onChanged});

  @override
  State<_InvoiceDetail> createState() => _InvoiceDetailState();
}

class _InvoiceDetailState extends State<_InvoiceDetail> {
  List<({CobranzaPago pago, double usd})>? _items;
  bool _failed = false;
  bool _canVoid = false; // administrador o quien tenga el permiso de anular (lo decide el servidor)

  @override
  void initState() {
    super.initState();
    _load();
    SupabaseService.canVoidPagos().then((v) {
      if (mounted) setState(() => _canVoid = v);
    }).catchError((_) {});
  }

  /// El texto del abono de una nota de crédito trae "NC-0001"; de ahí se saca el número para poder abrirla.
  int? _ncNumber(String? notes) {
    final m = RegExp(r'NC-0*(\d+)').firstMatch(notes ?? '');
    return m == null ? null : int.tryParse(m.group(1)!);
  }

  Future<void> _openNotaCredito(int ncNumber) async {
    try {
      final notas = await SupabaseService.getNotasCredito();
      final n = notas.where((x) => (x['nc_number'] as num).toInt() == ncNumber).firstOrNull;
      if (!mounted) return;
      if (n == null) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se encontró esa nota de crédito.')));
        return;
      }
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => NotaCreditoScreen(nota: n)));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo abrir la nota de crédito.')));
    }
  }

  /// Pide el motivo y anula (un pago o un abono). Al terminar se cierra el detalle y la lista se actualiza.
  Future<void> _void({required String title, required String body, required String kind, required int ref, required String what, required String amount, required Future<void> Function(String reason, String? codeId) action}) async {
    final reasonCtrl = TextEditingController();
    String? error;
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: 440,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(body, style: const TextStyle(fontSize: 13, height: 1.4)),
              const SizedBox(height: 12),
              TextField(
                controller: reasonCtrl,
                autofocus: true,
                maxLines: 2,
                decoration: InputDecoration(labelText: 'Motivo (obligatorio)', hintText: 'Ej: se cargó a otra factura', border: const OutlineInputBorder(), errorText: error),
                onChanged: (_) => setD(() => error = null),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('No anular')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error),
              onPressed: () {
                if (reasonCtrl.text.trim().isEmpty) {
                  setD(() => error = 'Escribe el motivo');
                  return;
                }
                Navigator.pop(ctx, reasonCtrl.text.trim());
              },
              child: const Text('Anular'),
            ),
          ],
        ),
      ),
    );
    if (reason == null || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      // con autorizadores configurados (los mismos de los cambios entre cuentas), la anulación pide el código que les llega por correo
      String? codeId;
      final approvers = await SupabaseService.getVoidApprovers();
      if (approvers.isNotEmpty) {
        if (!mounted) return;
        codeId = await showDialog<String>(
          context: context,
          barrierDismissible: false,
          builder: (_) => ApproveCodeDialog(
            isVoid: true,
            approvers: approvers,
            payload: {'kind': kind, 'ref': ref},
            summary: {'what': what, 'client': widget.cuenta.clientName ?? '', 'amount': amount, 'reason': reason},
            headline: '$what\n$amount · ${widget.cuenta.clientName}',
          ),
        );
        if (codeId == null) return; // canceló
      }
      await action(reason, codeId);
      widget.onChanged?.call();
      if (!mounted) return;
      Navigator.of(context).pop(); // el detalle mostraba datos que ya cambiaron
      messenger.showSnackBar(const SnackBar(content: Text('Anulado. La factura recuperó su saldo.')));
    } catch (e) {
      final m = '$e'.contains('message: ') ? '$e'.split('message: ').last.split(', code').first : 'No se pudo anular. Intenta de nuevo.';
      messenger.showSnackBar(SnackBar(content: Text(m)));
    }
  }

  void _voidPago(CobranzaPago p) => _void(
        title: 'Anular este pago',
        body: 'Se quita el abono de las facturas que cubría y recuperan su saldo.'
            '${p.isCash && (p.status == 'recibido' || p.status == 'confirmado') ? ' El ingreso en Caja se compensa con un retiro.' : ''}'
            '${p.method != 'efectivo' && p.method != 'saldo_favor' ? ' El movimiento en Bancos queda rechazado.' : ''}'
            ' Queda registrado quién lo anuló y por qué. No se puede deshacer: para corregirlo, registra el pago de nuevo.',
        kind: 'void_pago',
        ref: p.id,
        what: 'Anular pago ${p.method} del ${_date.format(p.proofDate ?? p.createdAt)}',
        amount: '\$${_money.format(p.amount)} ${p.currency}',
        action: (r, c) => SupabaseService.voidCobranzaPago(p.id, r, codeId: c),
      );

  void _voidAbono(CpcAbono a) => _void(
        title: 'Anular este abono',
        body: 'Se quitan \$${_money.format(a.amount)} de esta factura y recupera su saldo. Si el abono vino de un pago, se anula el pago completo. '
            'Queda registrado quién lo anuló y por qué.',
        kind: 'void_abono',
        ref: a.id!,
        what: 'Anular abono del ${_date.format(a.paymentDate)}',
        amount: '\$${_money.format(a.amount)}',
        action: (r, c) => SupabaseService.voidCpcAbono(a.id!, r, codeId: c),
      );

  Map<int, List<PagoEdit>> _edits = {};

  Future<void> _load() async {
    try {
      final all = await SupabaseService.getRoleCobranzas();
      final id = widget.cuenta.id;
      final out = <({CobranzaPago pago, double usd})>[];
      for (final p in all) {
        if (p.status == 'rechazado') continue;
        if (p.invoices.isEmpty) {
          if (p.cuentaId == id) out.add((pago: p, usd: p.amountUsd));
        } else {
          for (final i in p.invoices) {
            if (i.cuentaId == id) out.add((pago: p, usd: i.usd));
          }
        }
      }
      out.sort((a, b) => b.pago.createdAt.compareTo(a.pago.createdAt));
      try {
        _edits = await SupabaseService.getPagoEdits([for (final x in out) x.pago.id]);
      } catch (_) {}
      if (mounted) setState(() => _items = out);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  static String _statusText(String st) => switch (st) {
        'por_confirmar' => 'Por aprobar',
        'en_transito' => 'En tránsito',
        'recibido' || 'confirmado' => 'Aprobado',
        _ => st,
      };

  Future<void> _edit(CobranzaPago p) async {
    final ok = await showDialog<bool>(context: context, builder: (_) => _EditPagoDialog(pago: p));
    if (ok == true) {
      setState(() => _items = null);
      await _load();
      widget.onChanged?.call();
    }
  }

  /// La comisión que cobra el banco (Provincial, Bancaribe…) solo se sabe al consultar la cuenta: se puede poner
  /// o corregir aquí en cualquier momento, aunque el pago ya esté aprobado.
  Future<void> _editCommission(CobranzaPago p) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Comisión del banco'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Pago de ${_money.format(p.amount)} ${p.currency}. Escribe lo que cobró el banco (Bs), según el Provincial o Bancaribe.',
              style: const TextStyle(fontSize: 12.5)),
          const SizedBox(height: 10),
          TextField(
            controller: ctrl,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Comisión (Bs)', border: OutlineInputBorder()),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar')),
        ],
      ),
    );
    if (ok != true) return;
    final commission = double.tryParse(ctrl.text.replaceAll(',', '.')) ?? 0;
    try {
      await SupabaseService.setCobranzaCommission(p.id, commission);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Comisión registrada.')));
      setState(() => _items = null);
      await _load();
      widget.onChanged?.call();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('${e is Exception ? e.toString().replaceFirst('Exception: ', '') : e}'.replaceAll(RegExp(r'^.*?message: '), '').replaceAll(RegExp(r', code:.*$'), ''))));
      }
    }
  }

  Widget _datum(String k, String v, {bool copy = false, bool bold = false}) {
    final t = Text.rich(TextSpan(children: [
      TextSpan(text: '$k: ', style: const TextStyle(fontSize: 11.5, color: Color(0xFF6B6B66))),
      TextSpan(text: v, style: TextStyle(fontSize: 12, fontWeight: bold ? FontWeight.w800 : FontWeight.w600, color: const Color(0xFF262626))),
    ]));
    if (!copy) return Padding(padding: const EdgeInsets.symmetric(vertical: 1.5), child: t);
    return Builder(
      builder: (ctx) => InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: () {
          Clipboard.setData(ClipboardData(text: v));
          ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text('Copiado: $v'), duration: const Duration(seconds: 2)));
        },
        child: Padding(padding: const EdgeInsets.symmetric(vertical: 1.5), child: Row(mainAxisSize: MainAxisSize.min, children: [Flexible(child: t), const SizedBox(width: 4), const Icon(Icons.copy_rounded, size: 12, color: Color(0xFF9A9A94))])),
      ),
    );
  }

  Widget _chip(IconData icon, String text, Color color, {bool filled = true}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(color: filled ? color.withAlpha(28) : Colors.transparent, borderRadius: BorderRadius.circular(20), border: Border.all(color: color.withAlpha(filled ? 90 : 150))),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 5),
          Text(text, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: color)),
        ]),
      );

  /// Un pago: encabezado en una línea, comprobantes uno al lado del otro y todos sus datos junto a ellos.
  Widget _pagoEntry(({CobranzaPago pago, double usd}) x) {
    final p = x.pago;
    final cur = p.currency == 'USD' ? '\$${_money.format(p.amount)}' : '${_money.format(p.amount)} ${p.currency}';
    final photos = p.photos;
    final datos = Wrap(spacing: 22, runSpacing: 2, children: [
      _datum('Registrado', _date.format(p.createdAt)),
      if ((p.sellerName ?? '').isNotEmpty) _datum('Vendedor', p.sellerName!),
      if ((p.accountLabel ?? '').isNotEmpty) _datum('Cuenta', p.accountLabel!),
      if ((p.senderName ?? '').isNotEmpty) _datum('Envía', p.senderName!),
      if ((p.reference ?? '').isNotEmpty) _datum('Referencia', p.reference!, copy: true, bold: true),
      if (p.proofDate != null) _datum('Fecha del comprobante', _date.format(p.proofDate!)),
      if (p.reviewedAt != null) _datum('Revisado', _date.format(p.reviewedAt!)),
      if (p.coversSeveral) _datum('Cubre los pedidos', p.invoices.map((i) => '#${i.saleNumber ?? i.cuentaId}').join(', ')),
      if (p.coversSeveral) _datum('A este pedido', '\$${_money.format(x.usd)}'),
      if (p.excessAppliedText != null) _datum('Excedente aplicado a', p.excessAppliedText!),
      if (p.sourcePagoId != null) _datum('Origen', 'Excedente de otro pago del cliente'),
      if (p.creditShown > 0.004) _datum('Quedó a favor', '\$${_money.format(p.creditShown)}'),
      if ((p.authorizedNote ?? '').isNotEmpty) _datum('Diferencia autorizada', p.authorizedNote!),
      if ((p.note ?? '').isNotEmpty) _datum('Nota', p.note!),
      for (final e in _edits[p.id] ?? const <PagoEdit>[])
        Container(
          margin: const EdgeInsets.only(top: 4),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: BoxDecoration(color: const Color(0xFFFFF3E6), borderRadius: BorderRadius.circular(8), border: Border.all(color: const Color(0xFFFFD2A8))),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.edit_note_rounded, size: 15, color: Color(0xFFB34A00)),
            const SizedBox(width: 5),
            Flexible(child: Text(e.text, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFF7A3A00)))),
          ]),
        ),
    ]);
    final acciones = Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
      CobranzaReceiptButtons(pago: p),
      if ((p.status == 'por_confirmar' || p.status == 'en_transito') && !DashboardAccess.cxcReadOnly)
        OutlinedButton.icon(
          onPressed: () => _edit(p),
          icon: const Icon(Icons.edit_outlined, size: 16),
          label: const Text('Corregir', style: TextStyle(fontSize: 12.5)),
          style: OutlinedButton.styleFrom(foregroundColor: _orange, side: const BorderSide(color: _orange), visualDensity: VisualDensity.compact),
        ),
      if (DashboardAccess.allows('cxc') && !DashboardAccess.cxcReadOnly && p.currency != 'USD' && p.method != 'saldo_favor' && !p.coversSeveral && p.status != 'rechazado')
        OutlinedButton.icon(
          onPressed: () async {
            if (await showChangePagoRateDialog(context, p)) {
              widget.onChanged?.call();
              await _load();
              if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Tasa cambiada. La factura quedó con el nuevo monto.')));
            }
          },
          icon: const Icon(Icons.currency_exchange_rounded, size: 16),
          label: const Text('Cambiar tasa', style: TextStyle(fontSize: 12.5)),
          style: OutlinedButton.styleFrom(foregroundColor: _orange, side: const BorderSide(color: _orange), visualDensity: VisualDensity.compact),
        ),
      if (p.currency == 'VES' && RoleSession.role != 'vendedor' && !DashboardAccess.cxcReadOnly)
        OutlinedButton.icon(
          onPressed: () => _editCommission(p),
          icon: const Icon(Icons.percent_rounded, size: 16),
          label: const Text('Comisión del banco', style: TextStyle(fontSize: 12.5)),
          style: OutlinedButton.styleFrom(foregroundColor: _orange, side: const BorderSide(color: _orange), visualDensity: VisualDensity.compact),
        ),
      if (_canVoid && !DashboardAccess.cxcReadOnly)
        OutlinedButton.icon(
          onPressed: () => _voidPago(p),
          icon: const Icon(Icons.block_rounded, size: 16),
          label: const Text('Anular pago', style: TextStyle(fontSize: 12.5)),
          style: OutlinedButton.styleFrom(foregroundColor: const Color(0xFFC62828), side: const BorderSide(color: Color(0xFFC62828)), visualDensity: VisualDensity.compact),
        ),
    ]);
    // comprobantes uno al lado del otro (hasta 3), del mismo tamaño
    Widget fotos(double w) => Wrap(spacing: 8, runSpacing: 8, children: [
          for (var i = 0; i < photos.length; i++)
            InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => showProductGallery(context, name: p.isCash ? 'Billetes cobrados' : 'Comprobante de pago', urls: photos, subtitle: p.clientName, initialIndex: i),
              child: Stack(children: [
                Container(
                  width: w,
                  height: w,
                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), border: Border.all(color: _peach, width: 1.5)),
                  clipBehavior: Clip.antiAlias,
                  child: Image.network(photos[i], fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Center(child: Icon(Icons.image_not_supported_outlined))),
                ),
                Positioned(
                  left: 6,
                  bottom: 6,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(color: Colors.black.withAlpha(150), borderRadius: BorderRadius.circular(6)),
                    child: Text(photos.length > 1 ? '${i + 1} · Ver' : 'Ver', style: const TextStyle(fontSize: 11, color: Colors.white, fontWeight: FontWeight.w700)),
                  ),
                ),
              ]),
            ),
        ]);
    return Container(
      width: double.infinity, // ocupa todo el ancho del modal, sin espacios a los lados
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: p.statusColor.withAlpha(130), width: 1.4)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(spacing: 10, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Text(_date.format(p.createdAt), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
            decoration: BoxDecoration(color: p.statusColor.withAlpha(32), borderRadius: BorderRadius.circular(8)),
            child: Text(_statusText(p.status), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: p.statusColor)),
          ),
          Text(p.methodLabel, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
          Text(cur, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: _orange)),
          if (p.currency != 'USD') Text('≈ \$${_money.format(p.amountUsd)} · tasa ${_money.format(p.rate)}', style: const TextStyle(fontSize: 12.5, color: Color(0xFF6B6B66))),
          // aviso de que aquí hay comprobante (o de que falta)
          if (photos.isNotEmpty)
            _chip(Icons.attach_file_rounded, photos.length == 1 ? (p.isCash ? '1 foto de billetes' : '1 comprobante adjunto') : '${photos.length} ${p.isCash ? 'fotos de billetes' : 'comprobantes adjuntos'}', const Color(0xFF16A34A))
          else if (!p.isCash && p.method != 'saldo_favor')
            _chip(Icons.warning_amber_rounded, 'Sin comprobante', const Color(0xFFB45309), filled: false),
          if (p.mismatch) _chip(Icons.error_outline_rounded, 'Monto no coincide con el comprobante', const Color(0xFFC62828)),
        ]),
        const SizedBox(height: 10),
        LayoutBuilder(builder: (ctx, bc) {
          final side = bc.maxWidth >= 640 && photos.isNotEmpty;
          // tamaño de cada comprobante: se reparten el ancho disponible, sin pasar de 170 px
          final w = side ? (photos.length >= 3 ? 130.0 : 160.0) : ((bc.maxWidth - 8 * (photos.length - 1)) / (photos.isEmpty ? 1 : photos.length)).clamp(70.0, 170.0);
          if (side) {
            return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [datos, const SizedBox(height: 10), acciones])),
              const SizedBox(width: 16),
              fotos(w), // el comprobante va a la derecha
            ]);
          }
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (photos.isNotEmpty) ...[fotos(w), const SizedBox(height: 10)],
            datos,
            const SizedBox(height: 10),
            acciones,
          ]);
        }),
      ]),
    );
  }

  /// Franja de datos de la factura: siempre en una sola línea; si el ancho es poco, los textos se achican en vez de pasar a otra fila.
  Widget _strip(CuentaPorCobrar c, String vence) {
    final cells = <(String, String, Color?)>[
      ('Total', '\$${_money.format(c.totalAmount)}', null),
      ('Abonado', '\$${_money.format(c.paidAmount)}', const Color(0xFF388E3C)),
      ('Saldo', '\$${_money.format(c.balance)}', c.isPaid ? Colors.grey : _orange),
      ('Emisión', _date.format(c.issueDate), null),
      ('Vencimiento', c.isContado ? 'Sin vencimiento' : _date.format(c.dueDate), null),
      ('Vence en', vence, c.isOverdue && !c.isPaid ? const Color(0xFFC62828) : (c.isPaid ? const Color(0xFF388E3C) : null)),
      ('Vendedor', widget.seller ?? c.sellerName ?? '—', null),
    ];
    // cada dato en un recuadro del tamaño de su contenido; todos en una línea (si no caben, el conjunto se achica un poco)
    Widget cell((String, String, Color?) x) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), border: Border.all(color: _peach)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(x.$1, style: const TextStyle(fontSize: 10.5, color: Color(0xFF6B6B66), fontWeight: FontWeight.w600)),
            Text(x.$2, maxLines: 1, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: x.$3 ?? const Color(0xFF262626))),
          ]),
        );
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        for (var i = 0; i < cells.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          cell(cells[i]),
        ],
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.cuenta;
    final items = _items;
    final vence = c.isPaid ? 'Pagado' : c.isContado ? 'Pago no recibido' : c.daysText;
    final pct = c.totalAmount <= 0 ? 0.0 : (c.paidAmount / c.totalAmount).clamp(0.0, 1.0);
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 6, 4),
        child: Row(children: [
          Expanded(
            child: Text.rich(TextSpan(children: [
              TextSpan(text: c.clientName ?? 'Sin cliente', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
              if ((c.clientRif ?? '').isNotEmpty) TextSpan(text: '   ${c.clientRif}', style: const TextStyle(fontSize: 13, color: Color(0xFF6B6B66), fontWeight: FontWeight.w600)),
            ])),
          ),
          if (c.saleNumber != null)
            Container(
              margin: const EdgeInsets.only(left: 8),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(color: _orange, borderRadius: BorderRadius.circular(10)),
              child: Text('Pedido #${c.saleNumber}', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: Colors.white)),
            ),
          IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close_rounded)),
        ]),
      ),
      Flexible(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 2, 20, 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _strip(c, vence),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: ClipRRect(borderRadius: BorderRadius.circular(5), child: LinearProgressIndicator(value: pct, minHeight: 7, backgroundColor: _peachBg, color: pct >= 1 ? const Color(0xFF388E3C) : _orange))),
              const SizedBox(width: 10),
              Text('Cobrado ${(pct * 100).round()}%', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: pct >= 1 ? const Color(0xFF388E3C) : _orange)),
            ]),
            const SizedBox(height: 14),
            const Text('Pagos recibidos', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: Color(0xFFB34A00))),
            const SizedBox(height: 6),
            if (_failed)
              const Text('No se pudieron cargar los pagos.')
            else if (items == null)
              const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
            else if (items.isEmpty)
              const Text('Todavía no hay pagos registrados en este pedido.', style: TextStyle(color: Color(0xFF6B6B66)))
            else
              for (final x in items) _pagoEntry(x),
            if (c.abonos.isNotEmpty) ...[
              const SizedBox(height: 10),
              const Text('Abonos aplicados al pedido', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: Color(0xFFB34A00))),
              const SizedBox(height: 6),
              // un abono por renglón: monto, fecha y detalle en una sola línea
              for (final a in c.abonos)
                Container(
                  margin: const EdgeInsets.only(bottom: 6),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(color: _peachBg.withAlpha(110), borderRadius: BorderRadius.circular(10), border: Border.all(color: _peach)),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(width: 130, child: Text('\$${_money.format(a.amount)}', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800))),
                    SizedBox(width: 130, child: Text(_date.format(a.paymentDate), style: const TextStyle(fontSize: 12.5, color: Color(0xFF6B6B66)))),
                    Expanded(child: Text(a.notes ?? '', style: const TextStyle(fontSize: 12.5, color: Color(0xFF3A3A38), height: 1.3))),
                    if (_ncNumber(a.notes) != null)
                      TextButton.icon(
                        onPressed: () => _openNotaCredito(_ncNumber(a.notes)!),
                        icon: const Icon(Icons.print_outlined, size: 15),
                        label: const Text('Ver / imprimir', style: TextStyle(fontSize: 12)),
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                      ),
                    if (_canVoid && !DashboardAccess.cxcReadOnly && a.id != null)
                      TextButton.icon(
                        onPressed: () => _voidAbono(a),
                        icon: const Icon(Icons.block_rounded, size: 15),
                        label: const Text('Anular', style: TextStyle(fontSize: 12)),
                        style: TextButton.styleFrom(foregroundColor: const Color(0xFFC62828), visualDensity: VisualDensity.compact),
                      ),
                  ]),
                ),
            ],
          ]),
        ),
      ),
    ]);
  }
}

/// Corrige un pago ya registrado. El monto solo cambia mientras no esté aprobado; los datos del comprobante siempre.
class _EditPagoDialog extends StatefulWidget {
  final CobranzaPago pago;
  const _EditPagoDialog({required this.pago});

  @override
  State<_EditPagoDialog> createState() => _EditPagoDialogState();
}

class _EditPagoDialogState extends State<_EditPagoDialog> {
  late final TextEditingController _amount;
  late final TextEditingController _ref;
  late final TextEditingController _sender;
  final _reason = TextEditingController();
  late List<String> _photos;
  DateTime? _proof;
  bool _busy = false, _uploading = false;
  String? _error;

  CobranzaPago get p => widget.pago;
  bool get _canAmount => (p.status == 'por_confirmar' || p.status == 'en_transito') && !p.coversSeveral && p.method != 'saldo_favor';

  @override
  void initState() {
    super.initState();
    _amount = TextEditingController(text: p.amount.toStringAsFixed(2));
    _ref = TextEditingController(text: p.reference ?? '');
    _sender = TextEditingController(text: p.senderName ?? '');
    _photos = [...p.photos];
    _proof = p.proofDate;
  }

  @override
  void dispose() {
    _amount.dispose();
    _ref.dispose();
    _sender.dispose();
    _reason.dispose();
    super.dispose();
  }

  Future<void> _addPhoto() async {
    if (_photos.length >= 3) return;
    final file = await pickImageSafe(source: ImageSource.gallery, imageQuality: 80, maxWidth: 1600);
    if (file == null) return;
    setState(() => _uploading = true);
    try {
      final up = compressForUpload(await file.readAsBytes(), file.name.contains('.') ? file.name.split('.').last : 'jpg');
      final path = 'receipts/${DateTime.now().millisecondsSinceEpoch}.${up.ext}';
      final st = Supabase.instance.client.storage.from('payment-receipts');
      await st.uploadBinary(path, up.bytes, fileOptions: FileOptions(contentType: up.contentType, upsert: true));
      setState(() => _photos.add(st.getPublicUrl(path)));
    } catch (e) {
      setState(() => _error = 'No se pudo subir la imagen: $e');
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _save() async {
    final amt = double.tryParse(_amount.text.trim().replaceAll(',', '.'));
    if (_canAmount && (amt == null || amt <= 0)) {
      setState(() => _error = 'Escribe un monto válido');
      return;
    }
    if (_reason.text.trim().isEmpty) {
      setState(() => _error = 'Escribe el motivo de la corrección');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await SupabaseService.editCobranzaPago(
        p.id,
        amount: _canAmount ? amt : null,
        reference: _ref.text,
        senderName: _sender.text,
        proofDate: _proof,
        photos: _photos,
        reason: _reason.text.trim(),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      final m = '$e';
      final i = m.indexOf('message:');
      setState(() {
        _busy = false;
        _error = i >= 0 ? m.substring(i + 8).split(',').first.trim() : m;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: Colors.white,
      title: Text('Corregir pago · ${p.methodLabel}'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: _peachBg, borderRadius: BorderRadius.circular(10)),
              child: Text(
                _canAmount
                    ? 'Este pago todavía no está aprobado: puedes corregir el monto y el comprobante. El cambio queda registrado.'
                    : 'Este pago cubre varios pedidos: solo se pueden corregir los datos del comprobante, no el monto. El cambio queda registrado.',
                style: const TextStyle(fontSize: 12, color: Color(0xFF7A3300)),
              ),
            ),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: TextField(
                  controller: _amount,
                  enabled: _canAmount,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(labelText: 'Monto (${p.currency})', isDense: true),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(child: TextField(controller: _ref, textCapitalization: TextCapitalization.characters, inputFormatters: const [UpperCaseTextFormatter()], decoration: const InputDecoration(labelText: 'Referencia', isDense: true))),
            ]),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: TextField(controller: _sender, decoration: const InputDecoration(labelText: 'Quién envía', isDense: true))),
              const SizedBox(width: 10),
              Expanded(
                child: InkWell(
                  onTap: () async {
                    final d = await showDatePicker(context: context, initialDate: _proof ?? DateTime.now(), firstDate: DateTime(2024), lastDate: DateTime.now().add(const Duration(days: 1)));
                    if (d != null) setState(() => _proof = d);
                  },
                  child: InputDecorator(
                    decoration: const InputDecoration(labelText: 'Fecha del comprobante', isDense: true),
                    child: Text(_proof == null ? '—' : _date.format(_proof!)),
                  ),
                ),
              ),
            ]),
            const SizedBox(height: 12),
            const Text('Comprobante', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final u in _photos)
                Stack(children: [
                  Container(
                    width: 76,
                    height: 76,
                    decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), border: Border.all(color: _peach)),
                    clipBehavior: Clip.antiAlias,
                    child: Image.network(u, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.image_outlined)),
                  ),
                  Positioned(
                    top: 0,
                    right: 0,
                    child: InkWell(
                      onTap: () => setState(() => _photos.remove(u)),
                      child: Container(decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle), child: const Icon(Icons.cancel, size: 20, color: Color(0xFFC62828))),
                    ),
                  ),
                ]),
              if (_photos.length < 3)
                InkWell(
                  onTap: _uploading ? null : _addPhoto,
                  child: Container(
                    width: 76,
                    height: 76,
                    decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), border: Border.all(color: _orange, width: 1.3)),
                    child: _uploading ? const Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))) : const Icon(Icons.add_a_photo_outlined, color: _orange),
                  ),
                ),
            ]),
            const SizedBox(height: 12),
            TextField(controller: _reason, decoration: const InputDecoration(labelText: 'Motivo de la corrección *', isDense: true), maxLines: 2),
            if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: const TextStyle(color: Color(0xFFC62828), fontSize: 12.5))),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context, false), child: const Text('Cancelar')),
        FilledButton(onPressed: _busy ? null : _save, child: _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Guardar corrección')),
      ],
    );
  }
}
