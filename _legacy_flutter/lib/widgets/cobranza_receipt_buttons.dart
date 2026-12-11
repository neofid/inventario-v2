import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/cobranza.dart';
import '../providers/currency_provider.dart';
import '../utils/cobranza_receipt_pdf.dart';
import 'send_email_dialog.dart';

/// Botones del comprobante de "Cobranza recibida" (PDF): enviarlo por WhatsApp o descargarlo.
class CobranzaReceiptButtons extends StatefulWidget {
  final CobranzaPago pago;
  const CobranzaReceiptButtons({super.key, required this.pago});

  @override
  State<CobranzaReceiptButtons> createState() => _CobranzaReceiptButtonsState();
}

class _CobranzaReceiptButtonsState extends State<CobranzaReceiptButtons> {
  bool _busy = false;

  Future<void> _run(Future<void> Function(CurrencyProvider cp) action) async {
    if (_busy) return;
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    setState(() => _busy = true);
    try {
      await action(cp);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo generar el PDF: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.pago.status == 'rechazado') return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          OutlinedButton.icon(
            onPressed: _busy
                ? null
                : () => _run((cp) => shareCobranzaReceiptWhatsApp(context, widget.pago, company: cp.companyName, rif: cp.companyRif, logoUrl: cp.companyLogoUrl)),
            icon: const Icon(Icons.chat_outlined, size: 16),
            label: const Text('Enviar por WhatsApp (PDF)'),
            style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, textStyle: const TextStyle(fontSize: 12)),
          ),
          OutlinedButton.icon(
            onPressed: _busy ? null : () => showSendReceiptDialog(context, widget.pago),
            icon: const Icon(Icons.mail_outline_rounded, size: 16),
            label: const Text('Enviar comprobante'),
            style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, textStyle: const TextStyle(fontSize: 12)),
          ),
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _run((cp) => downloadCobranzaReceipt(widget.pago, company: cp.companyName, rif: cp.companyRif, logoUrl: cp.companyLogoUrl)),
            icon: const Icon(Icons.picture_as_pdf_outlined, size: 16),
            label: const Text('Descargar PDF'),
            style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, textStyle: const TextStyle(fontSize: 12)),
          ),
          if (_busy) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
        ],
      ),
    );
  }
}

/// Diálogo "Enviar comprobante" de la cobranza: cliente, vendedor y/u otro correo.
Future<void> showSendReceiptDialog(BuildContext context, CobranzaPago pago) async {
  final cp = Provider.of<CurrencyProvider>(context, listen: false);
  // Mientras la persona elige a quién enviar, ya se va armando el PDF y se despierta la función de correo:
  // así, al pulsar Enviar, lo único que falta es mandar.
  final pdf = buildCobranzaReceiptPdf(pago: pago, company: cp.companyName, rif: cp.companyRif, logoUrl: cp.companyLogoUrl)..ignore();
  warmCobranzaEmail(pago.id);
  await showSendDocumentEmail(
    context,
    dialogTitle: 'Enviar comprobante',
    clientFallbackName: pago.clientName,
    sellerFallbackName: pago.sellerName,
    loadTargets: () async {
      final p = await cobranzaEmailPreview(pago.id);
      return p == null
          ? null
          : EmailTargets(clientName: p.clientName, clientEmail: p.clientEmail, sellerName: p.sellerName, sellerEmail: p.sellerEmail);
    },
    pdf: pdf,
    myEmail: Supabase.instance.client.auth.currentUser?.email,
    send: (bytes, client, seller, extra) => emailCobranzaReceiptTo(pago,
        company: cp.companyName, rif: cp.companyRif, logoUrl: cp.companyLogoUrl, client: client, seller: seller, extra: extra, prebuilt: Future.value(bytes)),
  );
}

/// Cuadro de confirmación del envío de una cobranza (lo usa también el envío automático al confirmar un pago).
Future<void> showReceiptResultDialog(BuildContext context, CobranzaPago pago, EmailSendResult r) =>
    showEmailResultDialog(context, r, clientName: pago.clientName, sellerName: pago.sellerName ?? '');
