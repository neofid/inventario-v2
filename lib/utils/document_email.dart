import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/widgets.dart' show BuildContext;
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../providers/currency_provider.dart';
import '../widgets/send_email_dialog.dart';

/// Correos del cliente y del vendedor de una venta (consulta directa, con los permisos de quien pregunta).
Future<EmailTargets?> saleEmailTargets(List<int> movementIds) async {
  try {
    final d = await Supabase.instance.client.rpc('get_sale_email_targets', params: {'p_ids': movementIds});
    if (d is! Map) return null;
    final c = (d['client'] is Map) ? d['client'] as Map : const {};
    final v = (d['seller'] is Map) ? d['seller'] as Map : const {};
    return EmailTargets(
      clientName: '${c['name'] ?? ''}',
      clientEmail: '${c['email'] ?? ''}',
      sellerName: '${v['name'] ?? ''}',
      sellerEmail: '${v['email'] ?? ''}',
    );
  } catch (_) {
    return null;
  }
}

/// Envía el comprobante de venta en PDF por correo: al cliente, al vendedor y/o a otros correos
/// (cada uno recibe su propio correo, con el logo y los colores de Diservenca).
Future<EmailSendResult> sendSaleEmail({
  required List<int> movementIds,
  required Uint8List pdf,
  required String filename,
  required String company,
  required String docTitle,
  required List<List<String>> summary,
  required bool client,
  required bool seller,
  List<String> extra = const [],
}) async {
  try {
    final res = await Supabase.instance.client.functions.invoke('send-document-email', body: {
      'docType': 'venta',
      'movementIds': movementIds,
      'pdfBase64': base64Encode(pdf),
      'filename': filename,
      'companyName': company,
      'docTitle': docTitle,
      'summary': summary,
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

/// Envía un PDF cualquiera (listado, comprobante) a los correos escritos, con el logo y los colores de Diservenca.
Future<EmailSendResult> sendGeneralEmail({
  required Uint8List pdf,
  required String filename,
  required String company,
  required String docTitle,
  List<List<String>> summary = const [],
  required List<String> extra,
}) async {
  try {
    final res = await Supabase.instance.client.functions.invoke('send-document-email', body: {
      'docType': 'general',
      'pdfBase64': base64Encode(pdf),
      'filename': filename,
      'companyName': company,
      'docTitle': docTitle,
      'summary': summary,
      'recipients': {'extra': extra},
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

/// "Enviar por correo" unificado: se escribe el correo (el propio o el de otra persona) y se envía el PDF.
/// [pdf] ya debe haber empezado a armarse al llamar: así se va preparando mientras se escribe el correo.
Future<void> showEmailPdf(
  BuildContext context, {
  required String docTitle,
  required Future<Uint8List> pdf,
  required String filename,
  List<List<String>> summary = const [],
}) {
  final company = Provider.of<CurrencyProvider>(context, listen: false).companyName;
  return showSendDocumentEmail(
    context,
    dialogTitle: 'Enviar por correo',
    pdf: pdf,
    myEmail: Supabase.instance.client.auth.currentUser?.email,
    send: (bytes, client, seller, extra) =>
        sendGeneralEmail(pdf: bytes, filename: filename, company: company, docTitle: docTitle, summary: summary, extra: extra),
  );
}
