import 'open_maps.dart';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

/// Envía un documento por WhatsApp como PDF (nunca como texto editable).
///
/// 1) Abre el menú de compartir del dispositivo/navegador con el PDF adjunto
///    (ahí se elige WhatsApp y el contacto).
/// 2) Si el navegador no permite compartir archivos, descarga el PDF y abre
///    el chat de WhatsApp para que se adjunte (WhatsApp no deja adjuntar un
///    archivo desde un enlace).
Future<void> shareWhatsAppPdf(
  BuildContext context, {
  required Uint8List bytes,
  required String filename,
  String message = '',
  String? phone,
}) async {
  final name = filename.toLowerCase().endsWith('.pdf') ? filename : '$filename.pdf';
  try {
    await Share.shareXFiles(
      [XFile.fromData(bytes, mimeType: 'application/pdf', name: name)],
      fileNameOverrides: [name],
      text: message.isEmpty ? null : message,
    );
    return;
  } catch (_) {
    // sigue con la alternativa
  }

  await Printing.sharePdf(bytes: bytes, filename: name);
  final digits = (phone ?? '').replaceAll(RegExp(r'[^0-9]'), '');
  final uri = Uri.parse('https://wa.me/${digits.isEmpty ? '' : digits}${message.isEmpty ? '' : '?text=${Uri.encodeComponent(message)}'}');
  await openLinkSameTab(uri);
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 8),
        content: Text('Se descargó $name. En WhatsApp adjúntalo con el clip (Documento) y envíalo.'),
      ),
    );
  }
}
