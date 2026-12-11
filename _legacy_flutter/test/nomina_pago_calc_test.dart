import 'package:flutter_test/flutter_test.dart';
import 'package:inventario/utils/nomina_pago_calc.dart';

void main() {
  const t = PagoTasas(ves: 1080, cop: 3300);

  test('60 % en Bs a la tasa y el resto en dólares', () {
    final r = calcularPago(const PagoEntrada(netoUsd: 450, bsPct: 60), t);
    expect(r.bsUsd, 270);
    expect(r.bs, 291600); // 270 x 1080
    expect(r.restoUsd, 180);
    expect(r.usd, 180);
    expect(r.cop, 0);
  });

  test('el resto íntegro en pesos', () {
    final r = calcularPago(const PagoEntrada(netoUsd: 450, bsPct: 60, restoModo: RestoModo.cop), t);
    expect(r.usd, 0);
    expect(r.copUsd, 180);
    expect(r.cop, 594000); // 180 x 3300
  });

  test('el resto mezclado: mitad pesos, mitad dólares', () {
    final r = calcularPago(const PagoEntrada(netoUsd: 450, bsPct: 60, restoModo: RestoModo.mixto, copPctDelResto: 50), t);
    expect(r.usd, 90);
    expect(r.copUsd, 90);
    expect(r.cop, 297000);
    // todo suma el neto
    expect(r.bsUsd + r.usd + r.copUsd, closeTo(450, 0.001));
  });

  test('los pesos se redondean al múltiplo de billetes y la suma en dólares sigue cuadrando', () {
    final r = calcularPago(const PagoEntrada(netoUsd: 333.33, bsPct: 60, restoModo: RestoModo.cop), const PagoTasas(ves: 1075.3, cop: 3287.5));
    expect(r.cop % 100, 0);
    expect(r.bsUsd + r.usd + r.copUsd, closeTo(333.33, 0.011));
    expect(r.bs, closeTo(r.bsUsd * 1075.3, 0.006));
  });

  test('100 % en Bs, 0 % en Bs y límites', () {
    expect(calcularPago(const PagoEntrada(netoUsd: 100, bsPct: 100), t).usd, 0);
    expect(calcularPago(const PagoEntrada(netoUsd: 100, bsPct: 100), t).bs, 108000);
    final cero = calcularPago(const PagoEntrada(netoUsd: 100, bsPct: 0), t);
    expect(cero.bs, 0);
    expect(cero.tieneBs, isFalse);
    expect(cero.usd, 100);
    expect(calcularPago(const PagoEntrada(netoUsd: 100, bsPct: 250), t).bsPct, 100); // nunca más de 100 %
    expect(calcularPago(const PagoEntrada(netoUsd: -5, bsPct: 60), t).netoUsd, 0);
  });

  test('la tasa cambia el monto en Bs, no el neto', () {
    final a = calcularPago(const PagoEntrada(netoUsd: 200, bsPct: 60), const PagoTasas(ves: 1000, cop: 3300));
    final b = calcularPago(const PagoEntrada(netoUsd: 200, bsPct: 60), const PagoTasas(ves: 1100, cop: 3300));
    expect(a.bs, 120000);
    expect(b.bs, 132000);
    expect(a.usd, b.usd);
  });
}
