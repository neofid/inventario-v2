import 'package:inventario/utils/pdf_doc.dart';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/widgets.dart' show BuildContext;
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/cobranza.dart';
import 'file_download.dart';
import 'image_compress.dart';
import 'whatsapp_pdf.dart';

final _num = NumberFormat('#,##0.00', 'es');
final _day = DateFormat('dd/MM/yyyy');
final _stamp0 = DateFormat('dd/MM/yyyy hh:mm a', 'es');
const _stamp = _StampFmt();

/// Hora en español sin el espacio especial de intl (el tipo de letra del PDF no lo tiene).
class _StampFmt {
  const _StampFmt();
  String format(DateTime d) => _stamp0.format(d).replaceAll(' ', ' ').replaceAll(' ', ' ');
}


String _money(String c, double v) => switch (c) {
      'VES' => 'Bs. ${_num.format(v)}',
      'COP' => 'COP \$${_num.format(v)}',
      _ => '\$${_num.format(v)}',
    };

String _statusText(CobranzaPago p) => switch (p.status) {
      'por_confirmar' => 'Pago registrado: pendiente de confirmación',
      'en_transito' => 'Pago en efectivo registrado',
      'recibido' || 'confirmado' => 'Pago confirmado',
      'rechazado' => 'Pago rechazado',
      _ => p.status,
    };

/// Comprobante de "Cobranza recibida": facturas cubiertas, método, datos del pago y las fotos del comprobante.
Future<Uint8List> buildCobranzaReceiptPdf({required CobranzaPago pago, required String company, String rif = '', String? logoUrl}) async {
  // logo de la empresa (ya trae el nombre) y fotos del comprobante: todo se descarga al mismo tiempo.
  // Si algo no se puede descargar, se omite (el logo se reemplaza por el nombre en texto).
  // Las fotos se reducen antes de incrustarlas (se ven a ~230 pt de alto): el PDF y el correo pesan poco aunque la foto original sea grande.
  Future<pw.MemoryImage?> fetchImage(String url, int seconds, {bool shrink = false}) async {
    try {
      final r = await http.get(Uri.parse(url)).timeout(Duration(seconds: seconds));
      if (r.statusCode == 200 && r.bodyBytes.isNotEmpty) {
        if (!shrink) return pw.MemoryImage(r.bodyBytes);
        final ext = url.split('?').first.split('.').last.toLowerCase();
        final small = compressForUpload(r.bodyBytes, ext.length <= 4 ? ext : 'jpg', maxSide: 900, quality: 68, minBytes: 60 * 1024);
        return pw.MemoryImage(small.bytes);
      }
    } catch (_) {}
    return null;
  }

  final fetched = await Future.wait([
    if (logoUrl != null && logoUrl.isNotEmpty) fetchImage(logoUrl, 15) else Future<pw.MemoryImage?>.value(null),
    for (final url in pago.photos.take(3)) fetchImage(url, 20, shrink: true),
  ]);
  final pw.MemoryImage? logo = fetched.first;
  final photos = <pw.MemoryImage>[for (final img in fetched.skip(1)) if (img != null) img];

  const accent = PdfColor.fromInt(0xFFE96B10);
  const tint = PdfColor.fromInt(0xFFFCEBDD);
  final doc = newPdfDoc();
  final facturas = pago.invoices.where((i) => i.cuentaId != null).toList();
  final detail = <List<String>>[
    ['Método', pago.methodLabel],
    if ((pago.accountLabel ?? '').isNotEmpty) ['Cuenta', pago.accountLabel!],
    ['Monto', '${_money(pago.currency, pago.amount)}${pago.currency == 'USD' ? '' : '   (equivale a ${_money('USD', pago.amountUsd)} · tasa ${_num.format(pago.rate)})'}'],
    if ((pago.senderName ?? '').isNotEmpty) ['Quién envía', pago.senderName!],
    if ((pago.reference ?? '').isNotEmpty) ['Referencia', pago.reference!],
    if (pago.proofDate != null) ['Fecha del comprobante', _day.format(pago.proofDate!)],
    ['Registrado', _stamp.format(pago.createdAt)],
    if (pago.sellerName != null && pago.sellerName!.isNotEmpty) ['Atendido por', pago.sellerName!],
  ];

  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.letter,
      margin: const pw.EdgeInsets.all(34),
      build: (ctx) => [
        pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          crossAxisAlignment: pw.CrossAxisAlignment.center,
          children: [
            pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              if (logo != null)
                pw.Image(logo, width: 160, height: 56, fit: pw.BoxFit.contain, alignment: pw.Alignment.centerLeft)
              else
                pw.Text(company.isEmpty ? 'COBRANZA RECIBIDA' : company.toUpperCase(),
                    style: pw.TextStyle(color: accent, fontWeight: pw.FontWeight.bold, fontSize: 15)),
              if (rif.isNotEmpty) pw.Text(rif.startsWith('RIF') ? rif : 'RIF: $rif', style: const pw.TextStyle(color: PdfColors.grey700, fontSize: 9)),
            ]),
            pw.Text('COBRANZA RECIBIDA', style: pw.TextStyle(color: accent, fontWeight: pw.FontWeight.bold, fontSize: 14)),
          ],
        ),
        pw.SizedBox(height: 6),
        pw.Container(height: 2, color: accent),
        pw.SizedBox(height: 14),
        pw.Text('Cliente: ${pago.clientName}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 13)),
        pw.SizedBox(height: 2),
        pw.Text(_statusText(pago), style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey800)),
        pw.SizedBox(height: 14),
        pw.Text('Pedidos que cubre este pago', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11)),
        pw.SizedBox(height: 4),
        pw.TableHelper.fromTextArray(
          headers: ['Pedido', 'Monto aplicado (USD)'],
          data: [
            if (facturas.isEmpty)
              ['#${pago.saleNumber ?? pago.cuentaId}', _money('USD', pago.amountUsd)]
            else
              for (final f in facturas) ['#${f.saleNumber ?? f.cuentaId}', _money('USD', f.usd)],
            for (final e in pago.excessApplied) ['Excedente aplicado al pedido #${e.saleNumber ?? e.cuentaId}', _money('USD', e.usd)],
            if (pago.creditShown > 0.004) ['Quedó a favor del cliente', _money('USD', pago.creditShown)],
          ],
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10),
          cellStyle: const pw.TextStyle(fontSize: 10),
          headerDecoration: const pw.BoxDecoration(color: tint),
          cellAlignments: {1: pw.Alignment.centerRight},
        ),
        pw.SizedBox(height: 14),
        pw.Text('Detalle del pago', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11)),
        pw.SizedBox(height: 4),
        pw.TableHelper.fromTextArray(
          headers: null,
          headerCount: 0, // sin esto, la primera fila (Método) salía con letra de encabezado
          data: detail,
          cellStyle: const pw.TextStyle(fontSize: 10),
          cellAlignments: {0: pw.Alignment.centerLeft, 1: pw.Alignment.centerLeft},
          columnWidths: {0: const pw.FixedColumnWidth(120), 1: const pw.FlexColumnWidth()},
          border: pw.TableBorder.all(color: tint, width: 0.8),
        ),
        if (photos.isNotEmpty) ...[
          pw.SizedBox(height: 14),
          pw.Text(pago.isCash ? 'Fotos de los billetes' : 'Comprobante de pago', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11)),
          pw.SizedBox(height: 6),
          pw.Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [for (final img in photos) pw.Container(height: 230, child: pw.Image(img, fit: pw.BoxFit.contain))],
          ),
        ],
        pw.SizedBox(height: 18),
        pw.Text('Documento generado el ${_stamp.format(DateTime.now())}.', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
      ],
    ),
  );
  return doc.save();
}

String _fileName(CobranzaPago p) => 'cobranza_${(p.saleNumber ?? p.cuentaId)}_${DateFormat('yyyyMMdd').format(p.createdAt)}.pdf';

Future<void> downloadCobranzaReceipt(CobranzaPago pago, {required String company, String rif = '', String? logoUrl}) async {
  final bytes = await buildCobranzaReceiptPdf(pago: pago, company: company, rif: rif, logoUrl: logoUrl);
  await saveBytes(bytes, _fileName(pago), 'application/pdf');
}

Future<void> shareCobranzaReceiptWhatsApp(BuildContext context, CobranzaPago pago, {required String company, String rif = '', String? phone, String? logoUrl}) async {
  final bytes = await buildCobranzaReceiptPdf(pago: pago, company: company, rif: rif, logoUrl: logoUrl);
  if (!context.mounted) return;
  await shareWhatsAppPdf(
    context,
    bytes: bytes,
    filename: _fileName(pago),
    message: 'Cobranza recibida${company.isEmpty ? '' : ' - $company'}',
    phone: phone,
  );
}

/// Envía el comprobante por correo SOLO al cliente (si tiene correo). No interrumpe el flujo si falla.
/// Devuelve 'sent' si se envió, o el motivo: 'sin_correo' (el cliente no tiene correo), 'estado', 'resend' o 'error'.
Future<String> emailCobranzaReceipt(CobranzaPago pago, {required String company, String rif = '', String? logoUrl}) async {
  try {
    final bytes = await buildCobranzaReceiptPdf(pago: pago, company: company, rif: rif, logoUrl: logoUrl);
    final res = await Supabase.instance.client.functions.invoke('send-cobranza-receipt', body: {
      'pagoId': pago.id,
      'pdfBase64': base64Encode(bytes),
      'companyName': company,
      'filename': _fileName(pago),
    });
    final d = res.data;
    if (d is Map && d['sent'] == true) return 'sent';
    return d is Map ? '${d['reason'] ?? 'error'}' : 'error';
  } catch (_) {
    return 'error';
  }
}

/// Correos disponibles para enviar el comprobante (cliente y vendedor), tal como los tiene el sistema.
Future<({String clientName, String clientEmail, String sellerName, String sellerEmail})?> cobranzaEmailPreview(int pagoId) async {
  try {
    // consulta directa y liviana (una sola petición), sin pasar por la función de correo
    final d = await Supabase.instance.client.rpc('get_cobranza_email_targets', params: {'p_pago_id': pagoId});
    if (d is! Map) return null;
    final c = (d['client'] is Map) ? d['client'] as Map : const {};
    final v = (d['seller'] is Map) ? d['seller'] as Map : const {};
    return (
      clientName: '${c['name'] ?? ''}',
      clientEmail: '${c['email'] ?? ''}',
      sellerName: '${v['name'] ?? ''}',
      sellerEmail: '${v['email'] ?? ''}',
    );
  } catch (_) {
    return null;
  }
}

/// Envía el comprobante a los destinatarios elegidos: cliente, vendedor y/u otros correos.
/// Cada uno recibe su propio correo. Devuelve a quién se envió, a quién no, y el motivo si falló todo.
Future<({List<({String email, String kind})> sent, List<String> failed, String? reason})> emailCobranzaReceiptTo(
  CobranzaPago pago, {
  required String company,
  String rif = '',
  String? logoUrl,
  required bool client,
  required bool seller,
  List<String> extra = const [],
  Future<Uint8List>? prebuilt, // PDF que ya se empezó a armar mientras se elegían los destinatarios
}) async {
  try {
    final bytes = await (prebuilt ?? buildCobranzaReceiptPdf(pago: pago, company: company, rif: rif, logoUrl: logoUrl));
    final res = await Supabase.instance.client.functions.invoke('send-cobranza-receipt', body: {
      'pagoId': pago.id,
      'pdfBase64': base64Encode(bytes),
      'companyName': company,
      'filename': _fileName(pago),
      'recipients': {'client': client, 'seller': seller, 'extra': extra},
    });
    final d = res.data;
    if (d is! Map) return (sent: <({String email, String kind})>[], failed: <String>[], reason: 'error');
    final results = (d['results'] is List) ? d['results'] as List : const [];
    final sent = [for (final r in results) if (r is Map && r['ok'] == true) (email: '${r['to']}', kind: '${r['kind']}')];
    final failed = [for (final r in results) if (r is Map && r['ok'] != true) '${r['to']}'];
    return (sent: sent, failed: failed, reason: d['sent'] == true ? null : '${d['reason'] ?? 'error'}');
  } catch (_) {
    return (sent: <({String email, String kind})>[], failed: <String>[], reason: 'error');
  }
}

/// Despierta la función de correo (el primer llamado tarda más porque arranca en frío) sin esperar su respuesta.
void warmCobranzaEmail(int pagoId) {
  Supabase.instance.client.functions.invoke('send-cobranza-receipt', body: {'pagoId': pagoId, 'preview': true}).then((_) {}, onError: (_) {});
}
