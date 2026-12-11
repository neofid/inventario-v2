import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/utils/sale_text_parser.dart';
import 'package:inventario/utils/import_match.dart';

void main() {
  test('lee una venta en columnas (Excel/CSV)', () {
    const t = 'PEDIDO N 5521\n'
        'Cliente\tANGEL JAVIER COLMENARES CONTRERAS\tRIF\tV-12.226.851-5\n'
        'Vendedor\tYohaliz Zambrano\n'
        'Condicion\tCredito 15 dias\n'
        'Limite de credito\t500\n'
        'Codigo\tDescripcion\tCant\tPrecio\tMonto\n'
        'RC-20\tACEITE MINERAL 20W50 SN/CF MARCA RASCH CAJA 1X12\t2\t60,00\t120,00\n'
        'R-ATF\tHIDRAULICO ATF DEXRON III MARCA RASCH CAJA 1X12\t1\t60\t60\n'
        'Total\t\t\t\t180\n';
    final r = SaleTextParser.parse(t, 'x.xlsx')!;
    expect(r.client, 'ANGEL JAVIER COLMENARES CONTRERAS');
    expect(r.rif, 'V-12.226.851-5');
    expect(r.seller, 'Yohaliz Zambrano');
    expect(r.payment, 'credito');
    expect(r.creditDays, 15);
    expect(r.creditLimit, 500);
    expect(r.lines.length, 2);
    expect(r.lines.first.code, 'RC-20');
    expect(r.lines.first.qty, 2);
    expect(r.lines.first.price, 60);
    expect(r.lines.first.amount, 120);
  });

  test('lee las líneas de un PDF', () {
    const t = 'Cliente: REPRESENTACIONES HML 2013 C.A.\nForma de pago: Contado\n'
        'RC-20 ACEITE MINERAL 20W50 SN/CF MARCA RASCH CAJA 1X12 2 60.00 120.00\n'
        'TOTAL 120.00\n';
    final r = SaleTextParser.parse(t, 'x.pdf', pdfLines: true)!;
    expect(r.payment, 'contado');
    expect(r.lines.single.code, 'RC-20');
    expect(r.lines.single.qty, 2);
    expect(r.lines.single.amount, 120);
  });

  test('compara códigos y nombres', () {
    expect(compact('RS-15W40 4L'), 'rs15w404l');
    expect(nameSim('ACEITE MINERAL 20W50 SN/CF MARCA RASCH CAJA 1X12', 'ACEITE MINERAL 20W50 SN/CF MARCA RASCH CAJA 1X12'), 1.0);
    expect(nameSim('ACEITE 20W50 RASCH', 'FILTRO AN 1234'), 0);
  });
}
