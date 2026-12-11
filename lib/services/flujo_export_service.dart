import 'package:inventario/utils/pdf_doc.dart';
import 'dart:convert';
import 'dart:typed_data';
import 'package:csv/csv.dart';
import 'package:excel/excel.dart';
import 'package:flutter/widgets.dart' show BuildContext;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../models/petty_cash_movement.dart';
import '../utils/file_download.dart';
import '../utils/whatsapp_pdf.dart';
import '../utils/csv_bytes.dart';

/// Una "sinceración de saldo" (corrección interna por un bug del sistema, no un movimiento real del
/// banco) se registra como ingreso/egreso en bank_movements solo para que el saldo en pantalla quede
/// correcto, pero no debe aparecer en Resumen Financiero, en los reportes de Bancos ni en el filtro de
/// Concepto -- es un ajuste puramente interno, sin relación con la actividad real de la cuenta.
bool isSincerizacionConcept(String concepto) => concepto.startsWith('Sinceración de saldo real de');

/// Una línea del Flujo de caja (efectivo o bancos) lista para imprimir o exportar.
class FlujoRow {
  final DateTime date;
  final String tipo; // Ingreso | Retiro | Entrega a caja mayor
  final String cuenta; // Caja USD | Caja COP | Zelle | Bolívares (Bs) | Binance Pay | Otros
  final String currency; // USD | COP | VES
  final double amount; // siempre positivo
  final bool income;
  final double? rate;
  final double? usd; // equivalente en dólares, si se conoce
  final String concepto;
  final String persona;
  final String referencia;
  final String envia;
  final String comprobante; // n° de recibo (Caja)
  final String vendedor;
  final String status; // Bancos: confirmado | recibido | rechazado ...
  final bool unassigned; // Binance recibido que aún no se asignó a una cobranza
  final String sub; // cuenta concreta dentro del método (ej. Provincial · Cuenta, Bancamiga · Corriente)
  final String nota; // observación opcional del retiro/ingreso

  const FlujoRow({
    required this.date,
    required this.tipo,
    required this.cuenta,
    required this.currency,
    required this.amount,
    required this.income,
    this.rate,
    this.usd,
    this.concepto = '',
    this.persona = '',
    this.referencia = '',
    this.envia = '',
    this.comprobante = '',
    this.vendedor = '',
    this.status = 'confirmado',
    this.unassigned = false,
    this.sub = '',
    this.nota = '',
  });

  double get signed => income ? amount : -amount;

  static String bankAccountLabel(String key) => switch (key) {
        'bs' => 'Bolívares (Bs)',
        'zelle' => 'Zelle',
        'binance_pay' => 'Binance Pay',
        'bancolombia' => 'Bancolombia (COP)',
        'banco_usd' => 'Bancamiga USD',
        _ => 'Otros',
      };

  factory FlujoRow.fromCash(PettyCashMovement m) {
    final de = m.deliveredBy ?? m.deliveredBySellerName ?? m.sellerName;
    final a = m.receivedBy ?? m.receivedBySellerName;
    final personas = [
      if (de != null && de.isNotEmpty) 'De: $de',
      if (a != null && a.isNotEmpty) 'A: $a',
    ].join('  ');
    double? usd;
    if (m.currency == 'USD') {
      usd = m.amount;
    } else if (m.exchangeRate != null && m.exchangeRate! > 0) {
      usd = m.amount / m.exchangeRate!;
    }
    return FlujoRow(
      date: m.movementDate,
      tipo: m.type.label,
      cuenta: 'Caja ${m.currency}',
      currency: m.currency,
      amount: m.amount,
      income: m.type == PettyCashType.ingreso,
      rate: m.exchangeRate,
      usd: usd,
      concepto: m.concept ?? '',
      persona: personas,
      comprobante: m.receiptNumber == null ? '' : m.receiptNumber.toString().padLeft(4, '0'),
      nota: m.notes ?? '',
    );
  }

  /// Movimiento de la Caja mayor.
  factory FlujoRow.fromMayor(Map<String, dynamic> m) {
    final cur = m['currency'] as String? ?? 'USD';
    final amount = (m['amount'] as num?)?.toDouble() ?? 0;
    final rate = (m['exchange_rate'] as num?)?.toDouble();
    final de = m['delivered_by'] as String?;
    final a = m['received_by'] as String?;
    return FlujoRow(
      date: DateTime.tryParse('${m['movement_date']}') ?? DateTime.now(),
      tipo: m['type'] == 'retiro' ? 'Retiro' : 'Ingreso',
      cuenta: 'Caja mayor $cur',
      currency: cur,
      amount: amount,
      income: m['type'] != 'retiro',
      rate: rate,
      usd: cur == 'USD' ? amount : (rate != null && rate > 0 ? amount / rate : null),
      concepto: m['concept'] as String? ?? '',
      persona: [
        if (de != null && de.isNotEmpty) 'De: $de',
        if (a != null && a.isNotEmpty) 'A: $a',
      ].join('  '),
    );
  }

  factory FlujoRow.fromBank(Map<String, dynamic> m) {
    final pago = m['cobranza_pagos'];
    final seller = m['seller_name'] as String?;
    final client = m['client_name'] as String?;
    return FlujoRow(
      date: (m['movement_date'] == null ? null : DateTime.tryParse('${m['movement_date']}')) ?? DateTime.tryParse('${m['created_at']}')?.toLocal() ?? DateTime.now(),
      tipo: m['type'] == 'egreso' ? 'Egreso' : 'Ingreso',
      cuenta: bankAccountLabel(m['account'] as String? ?? 'otro'),
      currency: m['currency'] as String? ?? 'USD',
      amount: (m['amount'] as num?)?.toDouble() ?? 0,
      income: m['type'] != 'egreso',
      rate: (m['rate'] as num?)?.toDouble(),
      usd: (m['amount_usd'] as num?)?.toDouble(),
      concepto: m['concept'] as String? ?? '',
      persona: [
        if (seller != null && seller.isNotEmpty) 'Vendedor: $seller',
        if (client != null && client.isNotEmpty) 'Cliente: $client',
      ].join('  '),
      referencia: (pago is Map ? pago['reference'] as String? : null) ?? m['reference'] as String? ?? '',
      envia: (pago is Map ? pago['sender_name'] as String? : null) ?? m['sender_name'] as String? ?? '',
      vendedor: seller ?? '',
      status: (m['status'] as String?) ?? 'confirmado',
      unassigned: ((m['status'] as String?) ?? 'confirmado') == 'recibido' && m['account'] == 'binance_pay' && m['pago_id'] == null,
      sub: ((m['payment_accounts'] is Map ? (m['payment_accounts'] as Map)['label'] : null) as String?) ?? '',
      nota: m['notes'] as String? ?? '',
    );
  }
}

/// Una línea del resumen de saldos (una cuenta y su monto).
class BalanceLine {
  final String group; // Caja principal | Caja mayor | Bancos
  final String label;
  final String currency; // USD | COP | VES | USDT
  final double amount;
  const BalanceLine(this.group, this.label, this.currency, this.amount);
}

/// Filtros que tiene aplicados la pantalla de Bancos: la hoja de imprimir/exportar parte de ellos.
class BankExportHint {
  static String? account; // clave de cuenta (binance_pay, zelle...)
  static String? seller;
  static String? status; // conf | pend | rech | asig | noasig
  static DateTime? from;
  static DateTime? to;
}

/// Imprimir y exportar el Flujo de caja (efectivo o bancos) en PDF, Excel, CSV y TXT.
class FlujoExport {
  static final _num = NumberFormat('#,##0.00', 'es');
  static final _day = DateFormat('dd/MM/yyyy');
  static final _stamp0 = DateFormat('dd/MM/yyyy hh:mm a', 'es');
  static final _stamp = _StampFmt(_stamp0);

  /// La fuente del PDF no trae rayas largas, flechas ni comillas tipográficas: salían como cuadros.
  static String _pdfText(String t) => t
      .replaceAll(RegExp('[–—−]'), '-')
      .replaceAll('→', '->')
      .replaceAll(RegExp('[‘’]'), "'")
      .replaceAll(RegExp('[“”]'), '"')
      .replaceAll('…', '...');

  static String money(String currency, double v) => switch (currency) {
        'VES' => 'Bs. ${_num.format(v)}',
        'COP' => 'COP \$${_num.format(v)}',
        _ => '\$${_num.format(v)}',
      };

  /// Totales por cuenta: ingresos, egresos y neto.
  /// Ingresos, egresos y neto cuentan SOLO lo confirmado (el saldo real de la cuenta); lo que está por confirmar se muestra aparte
  /// y lo rechazado no suma. Así el reporte da el mismo saldo a cualquier usuario, con o sin filtros de estado.
  /// Todos los movimientos de la vista (sin filtros): de ahí sale el «saldo actual de la cuenta», igual para todos los usuarios.
  static List<FlujoRow> balanceBase = const [];

  /// Si el reporte incluye la columna «Saldo actual de la cuenta» (se elige al exportar; útil cuando el reporte es para un vendedor).
  static bool showSaldo = true;

  /// Estas tres se eligen al exportar, igual que showSaldo: útiles para no dar más información de la que
  /// corresponde en el reporte de un vendedor o de un tercero (ej. la observación interna de un retiro).
  static bool showNota = true;
  static bool showVendedor = true;
  static bool showConcepto = true;

  static String _key(FlujoRow r) => r.sub.isEmpty ? r.cuenta : '${r.cuenta} · ${r.sub}';

  static List<({String cuenta, String currency, int count, double ingresos, double egresos, double usdNeto, bool hasUsd, double pend, double saldo})> summary(List<FlujoRow> rows) {
    // una línea por cuenta concreta (ej. Bolívares: Provincial y Bancamiga por separado)
    final by = <String, List<FlujoRow>>{};
    for (final r in rows) {
      by.putIfAbsent(_key(r), () => []).add(r);
    }
    return [
      for (final e in by.entries)
        (
          cuenta: e.key,
          currency: e.value.first.currency,
          count: e.value.length,
          ingresos: e.value.where((r) => r.income && r.status == 'confirmado').fold(0.0, (s, r) => s + r.amount),
          egresos: e.value.where((r) => !r.income && r.status == 'confirmado').fold(0.0, (s, r) => s + r.amount),
          usdNeto: e.value.where((r) => r.status == 'confirmado').fold(0.0, (s, r) => s + (r.usd == null ? 0 : (r.income ? r.usd! : -r.usd!))),
          hasUsd: e.value.every((r) => r.usd != null),
          pend: e.value.where((r) => r.income && r.status == 'recibido').fold(0.0, (s, r) => s + r.amount),
          saldo: balanceBase.where((r) => _key(r) == e.key && r.status == 'confirmado').fold(0.0, (s, r) => s + r.signed),
        ),
    ];
  }

  /// Resumen de saldos: una línea por cuenta con su monto (sin movimientos).
  static Future<Uint8List> balancesPdf({required String company, required List<BalanceLine> lines}) async {
    final doc = newPdfDoc();
    final groups = <String>[];
    for (final l in lines) {
      if (!groups.contains(l.group)) groups.add(l.group);
    }
    final totals = <String, double>{};
    for (final l in lines) {
      totals[l.currency] = (totals[l.currency] ?? 0) + l.amount;
    }
    String cur(String c) => switch (c) { 'VES' => 'Bs', 'USDT' => 'USDT', _ => c };
    String fmt(BalanceLine l) => l.currency == 'VES' ? 'Bs. ${_num.format(l.amount)}' : l.currency == 'COP' ? 'COP \$${_num.format(l.amount)}' : l.currency == 'USDT' ? '${_num.format(l.amount)} USDT' : '\$${_num.format(l.amount)}';
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.letter,
      margin: const pw.EdgeInsets.all(28),
      header: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Text(_pdfText(company.isEmpty ? 'Diservenca' : company), style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold)),
        pw.Text('Resumen de saldos por cuenta', style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)),
        pw.Text(_stamp.format(DateTime.now()), style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700)),
        pw.Divider(),
      ]),
      build: (_) => [
        for (final g in groups) ...[
          pw.SizedBox(height: 8),
          pw.Text(_pdfText(g), style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 3),
          pw.TableHelper.fromTextArray(
            headers: ['Cuenta', 'Moneda', 'Saldo'],
            data: [for (final l in lines.where((x) => x.group == g)) [_pdfText(l.label), cur(l.currency), fmt(l)]],
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9, color: PdfColors.white),
            headerDecoration: const pw.BoxDecoration(color: PdfColors.blueGrey800),
            cellStyle: const pw.TextStyle(fontSize: 9.5),
            cellAlignments: {0: pw.Alignment.centerLeft, 1: pw.Alignment.center, 2: pw.Alignment.centerRight},
            columnWidths: {0: const pw.FlexColumnWidth(4), 1: const pw.FlexColumnWidth(1.2), 2: const pw.FlexColumnWidth(2.2)},
          ),
        ],
        pw.SizedBox(height: 14),
        pw.Text('Totales por moneda', style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 3),
        pw.TableHelper.fromTextArray(
          headers: ['Moneda', 'Total'],
          data: [for (final e in totals.entries) [cur(e.key), fmt(BalanceLine('', '', e.key, e.value))]],
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9, color: PdfColors.white),
          headerDecoration: const pw.BoxDecoration(color: PdfColors.blueGrey800),
          cellStyle: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold),
          cellAlignments: {0: pw.Alignment.centerLeft, 1: pw.Alignment.centerRight},
        ),
      ],
    ));
    return doc.save();
  }

  static Future<void> printBalances({required String company, required List<BalanceLine> lines}) async {
    final bytes = await balancesPdf(company: company, lines: lines);
    await Printing.layoutPdf(onLayout: (_) async => bytes, name: 'Resumen de saldos');
  }

  static Future<void> downloadBalances({required String company, required List<BalanceLine> lines}) async {
    final bytes = await balancesPdf(company: company, lines: lines);
    await saveBytes(bytes, '${_stampName('resumen_saldos')}.pdf', 'application/pdf');
  }

  static String _stampName(String base) => '${base}_${DateFormat('yyyyMMdd_HHmm').format(DateTime.now())}';

  /// Separa las filas (ya ordenadas) en un grupo por cuenta (Bancos: cada banco/cuenta; Caja: cada
  /// moneda), conservando el orden relativo dentro de cada grupo; las claves de grupo salen ordenadas
  /// alfabéticamente para que el reporte sea predecible.
  static List<({String label, List<FlujoRow> rows})> _grouped(List<FlujoRow> rows, bool groupByCuenta) {
    if (!groupByCuenta) return [(label: '', rows: rows)];
    final by = <String, List<FlujoRow>>{};
    for (final r in rows) {
      by.putIfAbsent(_key(r), () => []).add(r);
    }
    return [for (final k in by.keys.toList()..sort()) (label: k, rows: by[k]!)];
  }

  /// Subtotal de un grupo (solo lo confirmado, igual que summary()).
  static ({String currency, double ingresos, double egresos}) _subtotal(List<FlujoRow> rows) => (
        currency: rows.first.currency,
        ingresos: rows.where((r) => r.income && r.status == 'confirmado').fold(0.0, (s, r) => s + r.amount),
        egresos: rows.where((r) => !r.income && r.status == 'confirmado').fold(0.0, (s, r) => s + r.amount),
      );

  // ------------------------------------------------------------ PDF
  static Future<Uint8List> pdfBytes({
    required String title,
    required String company,
    required String filters,
    required List<FlujoRow> rows,
    bool groupByCuenta = false,
  }) async {
    final doc = newPdfDoc();
    final sums = summary(rows);
    final cash = rows.isNotEmpty && rows.every((r) => r.cuenta.startsWith('Caja'));
    final bold = pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9);
    final groups = _grouped(rows, groupByCuenta);
    // columnas fijas (ancho en puntos) o flexibles (peso), con su valor por fila; Concepto, Vendedor y
    // Nota se pueden ocultar al exportar (útil, por ejemplo, para no dar de más en el reporte de un
    // vendedor o de un tercero) -- movimientos en efectivo: sin Persona, Referencia ni Envía (el recibo
    // va dentro del concepto); en bancos sí.
    pw.Widget movementsTable(List<FlujoRow> rs) {
      final cols = <({String header, pw.TableColumnWidth width, bool right, String Function(FlujoRow) value})>[
        (header: 'Fecha', width: pw.FixedColumnWidth(cash ? 58 : 52), right: false, value: (r) => _day.format(r.date)),
        (header: 'Tipo', width: pw.FixedColumnWidth(cash ? 58 : 52), right: false, value: (r) => r.tipo),
        (header: 'Cuenta', width: pw.FixedColumnWidth(cash ? 70 : 62), right: false, value: (r) => r.cuenta),
        if (showConcepto)
          (
            header: 'Concepto',
            width: pw.FlexColumnWidth(cash ? 4 : 3),
            right: false,
            value: (r) => [cash ? r.concepto : r.concepto.replaceAll(RegExp(r'\s*\(\s*' + RegExp.escape(r.cuenta) + r'\s*\)', caseSensitive: false), '').trim(), if (r.comprobante.isNotEmpty && (cash || r.referencia.isEmpty)) 'Recibo N° ${r.comprobante}'].where((x) => x.isNotEmpty).join(' · '),
          ),
        if (!cash && showVendedor) (header: 'Vendedor', width: const pw.FlexColumnWidth(1.8), right: false, value: (r) => r.vendedor),
        if (!cash) (header: 'Referencia', width: const pw.FlexColumnWidth(1.9), right: false, value: (r) => r.referencia),
        if (!cash) (header: 'Envía', width: const pw.FlexColumnWidth(1.6), right: false, value: (r) => r.envia),
        if (showNota) (header: 'Nota', width: const pw.FlexColumnWidth(1.8), right: false, value: (r) => r.nota),
        (header: 'Monto', width: pw.FixedColumnWidth(cash ? 84 : 78), right: true, value: (r) => '${r.income ? '+' : '-'}${money(r.currency, r.amount)}'),
        if (cash) (header: 'Tasa', width: const pw.FixedColumnWidth(58), right: true, value: (r) => r.rate == null ? '' : _num.format(r.rate)),
        if (cash) (header: 'Equiv. USD', width: const pw.FixedColumnWidth(70), right: true, value: (r) => r.usd == null ? '' : money('USD', r.income ? r.usd! : -r.usd!)),
      ];
      return pw.TableHelper.fromTextArray(
        headers: [for (final c in cols) c.header],
        columnWidths: {for (var i = 0; i < cols.length; i++) i: cols[i].width},
        data: [
          for (final r in rs) [for (final c in cols) c.value(r)].map(_pdfText).toList(),
        ],
        headerStyle: bold,
        cellStyle: const pw.TextStyle(fontSize: 8),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
        cellAlignments: {for (var i = 0; i < cols.length; i++) if (cols[i].right) i: pw.Alignment.centerRight},
      );
    }
    pw.Widget subtotalLine(List<FlujoRow> rs) {
      final s = _subtotal(rs);
      return pw.Padding(
        padding: const pw.EdgeInsets.only(top: 3, bottom: 2),
        child: pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Text(
            _pdfText('Subtotal: ingresos ${money(s.currency, s.ingresos)} · egresos ${money(s.currency, s.egresos)} · neto ${money(s.currency, s.ingresos - s.egresos)}'),
            style: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold),
          ),
        ),
      );
    }

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.letter.landscape, // hoja carta (apaisada)
        margin: const pw.EdgeInsets.all(24),
        maxPages: 400,
        footer: (ctx) => pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Text('Página ${ctx.pageNumber} de ${ctx.pagesCount}', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
        ),
        build: (ctx) => [
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                pw.Text(company.isEmpty ? 'FLUJO DE CAJA' : company.toUpperCase(), style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 15)),
                pw.Text(title, style: pw.TextStyle(fontSize: 12, color: PdfColors.grey800)),
              ]),
              pw.Text('Emitido: ${_stamp.format(DateTime.now())}', style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700)),
            ],
          ),
          pw.SizedBox(height: 6),
          pw.Text('Filtros: $filters', style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey800)),
          pw.SizedBox(height: 10),
          pw.Text('Resumen', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11)),
          pw.SizedBox(height: 4),
          if (sums.isEmpty)
            pw.Text('Sin movimientos con estos filtros.', style: const pw.TextStyle(fontSize: 9))
          else
            pw.TableHelper.fromTextArray(
              headers: ['Cuenta', 'Movimientos', 'Ingresos', 'Egresos', 'Neto confirmado', 'Equivalente en USD', 'Por confirmar', if (showSaldo) 'Saldo actual de la cuenta'],
              data: [
                for (final s in sums)
                  [
                    s.cuenta,
                    '${s.count}',
                    money(s.currency, s.ingresos),
                    money(s.currency, s.egresos),
                    money(s.currency, s.ingresos - s.egresos),
                    s.hasUsd ? money('USD', s.usdNeto) : '-',
                    s.pend > 0 ? money(s.currency, s.pend) : '-',
                    if (showSaldo) balanceBase.isEmpty ? '-' : money(s.currency, s.saldo),
                  ],
              ],
              headerStyle: bold,
              cellStyle: const pw.TextStyle(fontSize: 8.5),
              headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
              // columnas de montos más anchas: los montos no se parten en dos líneas
              columnWidths: {
                0: const pw.FlexColumnWidth(2.6),
                1: const pw.FlexColumnWidth(1.7),
                2: const pw.FlexColumnWidth(2.7),
                3: const pw.FlexColumnWidth(2.5),
                4: const pw.FlexColumnWidth(2.7),
                5: const pw.FlexColumnWidth(2.5),
                6: const pw.FlexColumnWidth(1.7),
                if (showSaldo) 7: const pw.FlexColumnWidth(2.8),
              },
              cellAlignments: {
                for (var i = 2; i < (showSaldo ? 8 : 7); i++) i: pw.Alignment.centerRight,
              },
            ),
          pw.SizedBox(height: 14),
          pw.Text('Movimientos (${rows.length})', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11)),
          pw.SizedBox(height: 4),
          if (rows.isEmpty) pw.SizedBox() else
            for (final g in groups) ...[
              if (groupByCuenta) pw.Padding(padding: const pw.EdgeInsets.only(top: 8, bottom: 3), child: pw.Text(_pdfText(g.label), style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10, color: PdfColors.blueGrey800))),
              movementsTable(g.rows),
              if (groupByCuenta) subtotalLine(g.rows),
            ],
        ],
      ),
    );
    return doc.save();
  }

  static Future<void> printPdf({required String title, required String company, required String filters, required List<FlujoRow> rows, bool groupByCuenta = false}) async {
    final bytes = await pdfBytes(title: title, company: company, filters: filters, rows: rows, groupByCuenta: groupByCuenta);
    await Printing.layoutPdf(onLayout: (_) async => bytes, name: title);
  }

  static Future<void> downloadPdf({required String title, required String company, required String filters, required List<FlujoRow> rows, required String baseName, bool groupByCuenta = false}) async {
    final bytes = await pdfBytes(title: title, company: company, filters: filters, rows: rows, groupByCuenta: groupByCuenta);
    await saveBytes(bytes, '${_stampName(baseName)}.pdf', 'application/pdf');
  }

  static Future<void> shareWhatsApp(BuildContext context,
      {required String title, required String company, required String filters, required List<FlujoRow> rows, required String baseName, bool groupByCuenta = false}) async {
    final bytes = await pdfBytes(title: title, company: company, filters: filters, rows: rows, groupByCuenta: groupByCuenta);
    if (!context.mounted) return;
    await shareWhatsAppPdf(context, bytes: bytes, filename: '${_stampName(baseName)}.pdf', message: title);
  }

  // ------------------------------------------------------------ Excel (.xlsx)
  static Uint8List? xlsxBytes({required String title, required String filters, required List<FlujoRow> rows, bool groupByCuenta = false}) {
    final excel = Excel.createExcel();
    final det = excel['Movimientos'];
    final res = excel['Resumen'];
    excel.delete('Sheet1');

    CellStyle head = CellStyle(bold: true, backgroundColorHex: ExcelColor.fromHexString('#E5E7EB'));
    void headRow(Sheet s, List<String> h) {
      s.appendRow([for (final x in h) TextCellValue(x)]);
      for (var c = 0; c < h.length; c++) {
        s.cell(CellIndex.indexByColumnRow(columnIndex: c, rowIndex: s.maxRows - 1)).cellStyle = head;
      }
    }

    res.appendRow([TextCellValue(title)]);
    res.appendRow([TextCellValue('Filtros: $filters')]);
    res.appendRow([TextCellValue('Emitido: ${_stamp.format(DateTime.now())}')]);
    res.appendRow([]);
    headRow(res, ['Cuenta', 'Moneda', 'Movimientos', 'Ingresos (confirmados)', 'Egresos (confirmados)', 'Neto confirmado', 'Equivalente en USD', 'Por confirmar', if (showSaldo) 'Saldo actual de la cuenta']);
    for (final s in summary(rows)) {
      res.appendRow([
        TextCellValue(s.cuenta),
        TextCellValue(s.currency),
        IntCellValue(s.count),
        DoubleCellValue(s.ingresos),
        DoubleCellValue(s.egresos),
        DoubleCellValue(s.ingresos - s.egresos),
        s.hasUsd ? DoubleCellValue(s.usdNeto) : TextCellValue(''),
        DoubleCellValue(s.pend),
        if (showSaldo) DoubleCellValue(s.saldo),
      ]);
    }

    headRow(det, [
      'Fecha', 'Tipo', 'Cuenta', 'Moneda', 'Monto (+ ingreso / - egreso)', 'Tasa', 'Equivalente en USD',
      if (showConcepto) 'Concepto',
      if (showVendedor) 'Persona',
      'Referencia', 'Quién envía', 'N° recibo',
      if (showNota) 'Nota',
    ]);
    void dataRow(FlujoRow r) {
      det.appendRow([
        DateCellValue(year: r.date.year, month: r.date.month, day: r.date.day),
        TextCellValue(r.tipo),
        TextCellValue(r.cuenta),
        TextCellValue(r.currency),
        DoubleCellValue(r.signed),
        r.rate == null ? TextCellValue('') : DoubleCellValue(r.rate!),
        r.usd == null ? TextCellValue('') : DoubleCellValue(r.income ? r.usd! : -r.usd!),
        if (showConcepto) TextCellValue(r.concepto),
        if (showVendedor) TextCellValue(r.persona),
        TextCellValue(r.referencia),
        TextCellValue(r.envia),
        TextCellValue(r.comprobante),
        if (showNota) TextCellValue(r.nota),
      ]);
    }

    CellStyle groupStyle = CellStyle(bold: true, backgroundColorHex: ExcelColor.fromHexString('#EFF6FF'));
    for (final g in _grouped(rows, groupByCuenta)) {
      if (groupByCuenta) {
        det.appendRow([TextCellValue(g.label)]);
        det.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: det.maxRows - 1)).cellStyle = groupStyle;
      }
      for (final r in g.rows) {
        dataRow(r);
      }
      if (groupByCuenta) {
        final s = _subtotal(g.rows);
        det.appendRow([TextCellValue('Subtotal ${g.label}: ingresos ${money(s.currency, s.ingresos)} · egresos ${money(s.currency, s.egresos)} · neto ${money(s.currency, s.ingresos - s.egresos)}')]);
        det.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: det.maxRows - 1)).cellStyle = groupStyle;
      }
    }
    final bytes = excel.encode();
    return bytes == null ? null : Uint8List.fromList(bytes);
  }

  static Future<void> exportXlsx({required String title, required String filters, required List<FlujoRow> rows, required String baseName, bool groupByCuenta = false}) async {
    final bytes = xlsxBytes(title: title, filters: filters, rows: rows, groupByCuenta: groupByCuenta);
    if (bytes == null) return;
    await saveBytes(bytes, '${_stampName(baseName)}.xlsx', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
  }

  // ------------------------------------------------------------ CSV
  static Future<void> exportCsv({required List<FlujoRow> rows, required String baseName, bool groupByCuenta = false}) async {
    final orderedRows = groupByCuenta ? [for (final g in _grouped(rows, true)) ...g.rows] : rows;
    final data = <List<dynamic>>[
      [
        'Fecha', 'Tipo', 'Cuenta', 'Moneda', 'Monto', 'Tasa', 'Equivalente USD',
        if (showConcepto) 'Concepto',
        if (showVendedor) 'Persona',
        'Referencia', 'Quién envía', 'N° recibo',
        if (showNota) 'Nota',
      ],
      for (final r in orderedRows)
        [
          _day.format(r.date),
          r.tipo,
          r.cuenta,
          r.currency,
          r.signed.toStringAsFixed(2),
          r.rate?.toString() ?? '',
          r.usd == null ? '' : (r.income ? r.usd! : -r.usd!).toStringAsFixed(2),
          if (showConcepto) r.concepto,
          if (showVendedor) r.persona,
          r.referencia,
          r.envia,
          r.comprobante,
          if (showNota) r.nota,
        ],
    ];
    final csv = const ListToCsvConverter().convert(data);
    await saveBytes(csvBytes(csv), '${_stampName(baseName)}.csv', 'text/csv');
  }

  // ------------------------------------------------------------ TXT
  static Future<void> exportTxt({required String title, required String filters, required List<FlujoRow> rows, required String baseName, bool groupByCuenta = false}) async {
    final sb = StringBuffer()
      ..writeln(title.toUpperCase())
      ..writeln('Filtros: $filters')
      ..writeln('Emitido: ${_stamp.format(DateTime.now())}')
      ..writeln('=' * 78)
      ..writeln('RESUMEN');
    final sums = summary(rows);
    if (sums.isEmpty) sb.writeln('  Sin movimientos con estos filtros.');
    for (final s in sums) {
      sb.writeln('  ${s.cuenta}: ${s.count} mov. | Ingresos ${money(s.currency, s.ingresos)} | Egresos ${money(s.currency, s.egresos)} | Neto ${money(s.currency, s.ingresos - s.egresos)}${showSaldo ? ' | Saldo actual de la cuenta ${money(s.currency, s.saldo)}' : ''}');
    }
    sb
      ..writeln('=' * 78)
      ..writeln('MOVIMIENTOS (${rows.length})');
    for (final g in _grouped(rows, groupByCuenta)) {
      if (groupByCuenta) sb.writeln('-- ${g.label} --');
      for (final r in g.rows) {
        sb.writeln('${_day.format(r.date)} | ${r.tipo} | ${r.cuenta} | ${r.income ? '+' : '-'}${money(r.currency, r.amount)}'
            '${r.usd != null && r.currency != 'USD' ? ' (≈ ${money('USD', r.usd!)})' : ''}');
        final extra = [
          if (showConcepto && r.concepto.isNotEmpty) r.concepto,
          if (r.comprobante.isNotEmpty && r.referencia.isEmpty) 'Recibo N° ${r.comprobante}',
          if (showVendedor && r.persona.isNotEmpty) r.persona,
          if (r.referencia.isNotEmpty) 'Referencia: ${r.referencia}',
          if (r.envia.isNotEmpty) 'Envía: ${r.envia}',
          if (showNota && r.nota.isNotEmpty) 'Nota: ${r.nota}',
        ];
        if (extra.isNotEmpty) sb.writeln('    ${extra.join(' · ')}');
      }
      if (groupByCuenta) {
        final s = _subtotal(g.rows);
        sb.writeln('  Subtotal: ingresos ${money(s.currency, s.ingresos)} · egresos ${money(s.currency, s.egresos)} · neto ${money(s.currency, s.ingresos - s.egresos)}');
      }
    }
    await saveBytes(Uint8List.fromList(utf8.encode(sb.toString())), '${_stampName(baseName)}.txt', 'text/plain');
  }
}

/// Hora en español sin el espacio especial de intl (el tipo de letra del PDF no lo tiene).
class _StampFmt {
  final DateFormat f;
  _StampFmt(this.f);
  String format(DateTime d) => f.format(d).replaceAll(' ', ' ').replaceAll(' ', ' ');
}
