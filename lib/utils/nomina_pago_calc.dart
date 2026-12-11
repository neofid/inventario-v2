/// Reparto del pago de un empleado: una parte en bolívares (a la tasa de Binance, de la empresa o la que se escriba) y el resto en dólares,
/// pesos colombianos (a la tasa que se escriba) o mezclado. Todo sale del sueldo neto en dólares.

/// Cómo se paga lo que no va en bolívares.
enum RestoModo { usd, cop, mixto }

class PagoTasas {
  const PagoTasas({required this.ves, required this.cop});

  /// Bolívares por dólar
  final double ves;

  /// Pesos por dólar
  final double cop;
}

class PagoEntrada {
  const PagoEntrada({required this.netoUsd, required this.bsPct, this.restoModo = RestoModo.usd, this.copPctDelResto = 0, this.descuentoUsd = 0, this.extrasBsUsd = 0});

  /// Horas extras y días feriados, en dólares: se pagan COMPLETOS en dólares (no van en bolívares ni en pesos)
  final double extrasBsUsd;

  /// Descuentos del sueldo (días no trabajados, etc.), en dólares. Se descuentan SOLO de la parte que se paga en bolívares.
  final double descuentoUsd;

  /// Sueldo neto del periodo, en dólares
  final double netoUsd;

  /// Qué parte (0 a 100) del neto va en bolívares
  final double bsPct;
  final RestoModo restoModo;

  /// Solo en «mixto»: qué parte (0 a 100) de lo que no va en bolívares se paga en pesos; el resto, en dólares
  final double copPctDelResto;
}

class PagoResultado {
  const PagoResultado({
    required this.netoUsd,
    required this.bsPct,
    required this.bsUsd,
    required this.bs,
    required this.restoUsd,
    required this.usd,
    required this.copUsd,
    required this.cop,
    this.descuentoUsd = 0,
    this.descuentoExcede = false,
  });

  /// Descuento aplicado a lo pagado en bolívares (en dólares)
  final double descuentoUsd;

  /// El descuento pedido es mayor que lo que se paga en bolívares: solo se aplicó hasta ese monto
  final bool descuentoExcede;

  final double netoUsd;
  final double bsPct;

  /// Lo que se paga en bolívares, expresado en dólares
  final double bsUsd;

  /// Monto en bolívares (es el «Monto Neto» del archivo del banco)
  final double bs;

  /// Lo que no va en bolívares, en dólares
  final double restoUsd;

  /// Dólares que se entregan en efectivo o transferencia
  final double usd;

  /// Pesos expresados en dólares
  final double copUsd;

  /// Pesos que se entregan
  final double cop;

  bool get tieneBs => bs > 0;
}

double _r2(double v) => (v * 100).round() / 100;

/// [copRedondeo]: los pesos se entregan en múltiplos de esta cantidad (por ejemplo 100), como se manejan los billetes.
PagoResultado calcularPago(PagoEntrada e, PagoTasas t, {double copRedondeo = 100}) {
  final neto = _r2(e.netoUsd < 0 ? 0 : e.netoUsd);
  final pct = e.bsPct.clamp(0, 100).toDouble();
  final extras = _r2(e.extrasBsUsd < 0 ? 0 : e.extrasBsUsd);
  final bsBase = _r2(neto * pct / 100); // solo el % del sueldo base va en bolívares
  final pedido = _r2(e.descuentoUsd < 0 ? 0 : e.descuentoUsd);
  final descuento = pedido > bsBase ? bsBase : pedido; // el descuento sale solo de lo que se paga en bolívares
  final bsUsd = _r2(bsBase - descuento);
  final bs = _r2(bsUsd * t.ves);
  final resto = _r2(neto - _r2(neto * pct / 100));
  double copUsd;
  switch (e.restoModo) {
    case RestoModo.usd:
      copUsd = 0;
    case RestoModo.cop:
      copUsd = resto;
    case RestoModo.mixto:
      copUsd = _r2(resto * e.copPctDelResto.clamp(0, 100) / 100);
  }
  var cop = copUsd * t.cop;
  if (copRedondeo > 0) cop = (cop / copRedondeo).round() * copRedondeo;
  return PagoResultado(netoUsd: _r2(neto + extras - descuento), bsPct: pct, bsUsd: bsUsd, bs: bs, restoUsd: _r2(resto + extras), usd: _r2(resto - copUsd + extras), copUsd: copUsd, cop: cop.roundToDouble(), descuentoUsd: descuento, descuentoExcede: pedido > bsBase + 0.004);
}
