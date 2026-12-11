import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import '../../providers/currency_provider.dart';
import '../../services/supabase_service.dart';
import '../../utils/cobros_relacion_export.dart';
import '../../utils/file_download.dart';
import '../../utils/notification_helper.dart';

/// Lo que pagó cada cliente, en un rango de fechas -- sin importar si la factura quedó pagada completa
/// o con abono. En Cuentas por Cobrar los filtros "Con abonos"/"Pagadas" clasifican el estado de la factura,
/// no el pago; esta pantalla es el historial real de cobros, agrupado por cliente, para imprimir o exportar.
class CobrosRelacionScreen extends StatefulWidget {
  const CobrosRelacionScreen({super.key});

  @override
  State<CobrosRelacionScreen> createState() => _CobrosRelacionScreenState();
}

class _CobrosRelacionScreenState extends State<CobrosRelacionScreen> {
  bool _loading = true;
  List<CobroRelacion> _rows = [];
  late DateTime _desde;
  late DateTime _hasta;
  bool _bySeller = false;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _hasta = DateTime(now.year, now.month, now.day);
    _desde = DateTime(now.year, now.month, 1);
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final maps = await SupabaseService.getCobrosRelacion(desde: _desde, hasta: _hasta);
      if (!mounted) return;
      setState(() {
        _rows = maps.map(CobroRelacion.fromMap).toList();
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      NotificationHelper.showInfo(context, message: 'No se pudo cargar: $e');
    }
  }

  Future<void> _pickRange() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      initialDateRange: DateTimeRange(start: _desde, end: _hasta),
    );
    if (picked == null) return;
    setState(() {
      _desde = picked.start;
      _hasta = picked.end;
    });
    _load();
  }

  Future<Uint8List> _pdfBytes() {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    return buildCobrosRelacionPdf(
      rows: _rows,
      company: cp.companyName,
      rif: cp.companyRif,
      logoUrl: cp.companyLogoUrl,
      desde: _desde,
      hasta: _hasta,
      groupBy: _bySeller ? 'vendedor' : 'cliente',
    );
  }

  Future<void> _print() async {
    try {
      final bytes = await _pdfBytes();
      await Printing.layoutPdf(name: 'relacion_cobros.pdf', onLayout: (_) async => bytes);
    } catch (e) {
      if (mounted) NotificationHelper.showInfo(context, message: 'No se pudo preparar la impresión: $e');
    }
  }

  Future<void> _export(String kind) async {
    final stamp = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());
    try {
      switch (kind) {
        case 'pdf':
          await saveBytes(await _pdfBytes(), 'relacion_cobros_$stamp.pdf', 'application/pdf');
        case 'xlsx':
          final bytes = cobrosRelacionXlsxBytes(_rows, desde: _desde, hasta: _hasta, groupBy: _bySeller ? 'vendedor' : 'cliente');
          if (bytes != null) await saveBytes(bytes, 'relacion_cobros_$stamp.xlsx', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
        case 'csv':
          await saveBytes(cobrosRelacionCsvBytes(_rows), 'relacion_cobros_$stamp.csv', 'text/csv');
      }
    } catch (e) {
      if (mounted) NotificationHelper.showInfo(context, message: 'No se pudo exportar: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final cp = Provider.of<CurrencyProvider>(context, listen: true);
    final colorScheme = Theme.of(context).colorScheme;
    final fmt = DateFormat('dd/MM/yyyy');
    final byGroup = _bySeller ? groupCobrosBySeller(_rows) : groupCobrosByClient(_rows);
    final groupNames = byGroup.keys.toList()..sort();
    final total = _rows.fold<double>(0, (s, r) => s + r.monto);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Relación de cobros'),
        actions: [
          IconButton(tooltip: 'Imprimir', onPressed: _rows.isEmpty ? null : _print, icon: const Icon(Icons.print_rounded)),
          PopupMenuButton<String>(
            tooltip: 'Exportar',
            enabled: _rows.isNotEmpty,
            onSelected: _export,
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'pdf', child: Text('Exportar PDF')),
              PopupMenuItem(value: 'xlsx', child: Text('Exportar Excel')),
              PopupMenuItem(value: 'csv', child: Text('Exportar CSV')),
            ],
            icon: const Icon(Icons.download_outlined),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _pickRange,
                        icon: const Icon(Icons.calendar_today_outlined, size: 18),
                        label: Text('${fmt.format(_desde)} — ${fmt.format(_hasta)}'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(color: const Color(0xFFEAF3DE), borderRadius: BorderRadius.circular(12)),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                        Text('Total cobrado', style: TextStyle(fontSize: 10, color: colorScheme.onSurfaceVariant)),
                        Text(cp.formatFixed(total, decimals: 2), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: Color(0xFF3B6D11))),
                      ]),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
                child: Row(children: [
                  ChoiceChip(
                    label: const Text('Por cliente'),
                    selected: !_bySeller,
                    onSelected: (_) => setState(() => _bySeller = false),
                    selectedColor: colorScheme.primaryContainer,
                  ),
                  const SizedBox(width: 8),
                  ChoiceChip(
                    label: const Text('Por vendedor'),
                    selected: _bySeller,
                    onSelected: (_) => setState(() => _bySeller = true),
                    selectedColor: colorScheme.primaryContainer,
                  ),
                ]),
              ),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _rows.isEmpty
                        ? Center(child: Text('Sin cobros en ese rango de fechas', style: TextStyle(color: colorScheme.onSurfaceVariant)))
                        : RefreshIndicator(
                            onRefresh: _load,
                            child: ListView.builder(
                              padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                              itemCount: groupNames.length,
                              itemBuilder: (context, index) {
                                final name = groupNames[index];
                                final list = byGroup[name]!;
                                final subtotal = list.fold<double>(0, (s, c) => s + c.monto);
                                return Container(
                                  margin: const EdgeInsets.only(bottom: 10),
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: colorScheme.outlineVariant.withAlpha(100)),
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Container(
                                        width: double.infinity,
                                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                                        decoration: const BoxDecoration(color: Color(0xFFFAEEDA), borderRadius: BorderRadius.vertical(top: Radius.circular(12))),
                                        child: Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                _bySeller ? name : [name, if ((list.first.clientRif ?? '').isNotEmpty) list.first.clientRif].join('   ·   '),
                                                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                                              ),
                                            ),
                                            Text(cp.formatFixed(subtotal, decimals: 2), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5, color: Color(0xFF854F0B))),
                                          ],
                                        ),
                                      ),
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                                        child: _CobrosTable(rows: list, bySeller: _bySeller, fmt: fmt, cp: cp, colorScheme: colorScheme),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Tabla con rejilla, igual en espíritu a como se ve impresa/exportada: encabezado gris y una fila por abono.
class _CobrosTable extends StatelessWidget {
  final List<CobroRelacion> rows;
  final bool bySeller;
  final DateFormat fmt;
  final CurrencyProvider cp;
  final ColorScheme colorScheme;

  const _CobrosTable({required this.rows, required this.bySeller, required this.fmt, required this.cp, required this.colorScheme});

  @override
  Widget build(BuildContext context) {
    final headers = [
      'Emisión',
      'Fecha de pago',
      if (bySeller) 'Cliente',
      'Factura',
      'Total',
      'Abonado',
      'Saldo',
      'Método',
    ];
    final headStyle = TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: colorScheme.onSurfaceVariant);
    final cellStyle = const TextStyle(fontSize: 11.5);
    final border = TableBorder.all(color: colorScheme.outlineVariant.withAlpha(140), width: 0.6);

    Widget cell(String text, {bool right = false, TextStyle? style}) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Text(text, style: style ?? cellStyle, textAlign: right ? TextAlign.right : TextAlign.left),
        );

    return Table(
      border: border,
      columnWidths: {
        0: const FlexColumnWidth(1.5),
        1: const FlexColumnWidth(1.5),
        if (bySeller) 2: const FlexColumnWidth(2),
        for (var i = (bySeller ? 3 : 2); i <= (bySeller ? 7 : 6); i++) i: FlexColumnWidth(i == (bySeller ? 3 : 2) ? 1.3 : 1.4),
      },
      children: [
        TableRow(
          decoration: BoxDecoration(color: colorScheme.surfaceContainerHighest.withAlpha(150)),
          children: [for (final h in headers) cell(h, right: false, style: headStyle)],
        ),
        for (final c in rows)
          TableRow(children: [
            cell(c.issueDate == null ? '—' : fmt.format(c.issueDate!)),
            cell(fmt.format(c.fecha)),
            if (bySeller) cell(c.clientName),
            cell(c.saleNumber == null ? '' : '#${c.saleNumber}'),
            cell(cp.formatFixed(c.totalFactura, decimals: 2), right: true),
            cell(cp.formatFixed(c.monto, decimals: 2), right: true),
            cell(cp.formatFixed(c.saldo, decimals: 2), right: true),
            cell(c.methodLabelText),
          ]),
      ],
    );
  }
}
