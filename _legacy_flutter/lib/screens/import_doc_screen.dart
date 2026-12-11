import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:printing/printing.dart';
import '../utils/file_download.dart';
import '../utils/csv_bytes.dart';

/// Un documento de importación (comprobante de carga, de pagos…) para verlo en pantalla,
/// con botones para imprimirlo, compartirlo en PDF o bajarlo a Excel (CSV).
class ImportDocScreen extends StatefulWidget {
  final String title;
  final String filename;
  final Future<Uint8List> Function() pdf;
  final String Function() csv;
  const ImportDocScreen({super.key, required this.title, required this.filename, required this.pdf, required this.csv});

  @override
  State<ImportDocScreen> createState() => _ImportDocScreenState();
}

class _ImportDocScreenState extends State<ImportDocScreen> {
  late final Future<Uint8List> _bytes = widget.pdf();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title, style: const TextStyle(fontSize: 16)),
        actions: [
          IconButton(
            tooltip: 'Imprimir',
            icon: const Icon(Icons.print_rounded),
            onPressed: () async => Printing.layoutPdf(onLayout: (_) => _bytes, name: widget.title),
          ),
          IconButton(
            tooltip: 'Compartir o descargar PDF',
            icon: const Icon(Icons.picture_as_pdf_rounded),
            onPressed: () async => Printing.sharePdf(bytes: await _bytes, filename: '${widget.filename}.pdf'),
          ),
          IconButton(
            tooltip: 'Exportar a Excel (CSV)',
            icon: const Icon(Icons.table_chart_rounded),
            onPressed: () async {
              await saveBytes(csvBytes(widget.csv()), '${widget.filename}.csv', 'text/csv');
            },
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: FutureBuilder<Uint8List>(
        future: _bytes,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
          if (snap.hasError || snap.data == null) return const Center(child: Text('No se pudo preparar el documento.'));
          return PdfPreview(
            build: (_) => snap.data!,
            canChangeOrientation: false,
            canChangePageFormat: false,
            canDebug: false,
            allowPrinting: false,
            allowSharing: false,
            useActions: false,
            pdfFileName: '${widget.filename}.pdf',
          );
        },
      ),
    );
  }
}
