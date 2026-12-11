import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:inventario/models/cobranza.dart';
import 'package:inventario/utils/cobranza_receipt_pdf.dart';

void main() {
  setUpAll(() async => initializeDateFormatting('es', null));

  CobranzaPago pago({List<({int? cuentaId, int? saleNumber, double usd})> invoices = const [], double credit = 0}) => CobranzaPago(
        id: 1,
        cobranzaId: 1,
        cuentaId: 62,
        saleNumber: 11672,
        clientName: 'JUAN CARLOS YONEKURA ARGUELLO',
        sellerName: 'Lisbeth Martinez',
        method: 'zelle',
        currency: 'USD',
        amount: 300,
        rate: 1,
        amountUsd: 300,
        photos: const [],
        status: 'confirmado',
        createdAt: DateTime(2026, 10, 6, 11, 54),
        invoiceTotal: 400,
        invoicePaid: 60,
        reference: 'I4EFE8GOK',
        senderName: 'MARÍA PÉREZ',
        proofDate: DateTime(2026, 10, 2),
        invoices: invoices,
        creditUsd: credit,
      );

  test('Comprobante de una factura', () async {
    final bytes = await buildCobranzaReceiptPdf(pago: pago(), company: 'Diservenca', rif: 'J-1325478-6');
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    expect(bytes.length, greaterThan(1500));
  });

  test('Comprobante de un pago que cubre varias facturas con saldo a favor', () async {
    final bytes = await buildCobranzaReceiptPdf(
      pago: pago(invoices: [(cuentaId: 1, saleNumber: 11881, usd: 100), (cuentaId: 2, saleNumber: 12060, usd: 100), (cuentaId: 3, saleNumber: 11883, usd: 100)], credit: 0),
      company: 'Diservenca',
    );
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
  });

  test('Pago en bolívares con tasa', () async {
    final p = CobranzaPago(
      id: 2,
      cobranzaId: 2,
      cuentaId: 5,
      clientName: 'CLIENTE',
      method: 'transferencia_ves',
      currency: 'VES',
      amount: 45402,
      rate: 990,
      amountUsd: 45.86,
      photos: const [],
      status: 'por_confirmar',
      createdAt: DateTime(2026, 10, 6),
      invoiceTotal: 100,
      invoicePaid: 0,
    );
    final bytes = await buildCobranzaReceiptPdf(pago: p, company: '');
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
  });
}
