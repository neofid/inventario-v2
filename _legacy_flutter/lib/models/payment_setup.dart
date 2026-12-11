import 'package:flutter/material.dart';
import 'cobranza.dart';

/// Una cuenta a la que se paga (p. ej. "Zelle – Cuenta 1"): se puede activar o desactivar.
class PaymentAccountCfg {
  final int id;
  final String label;
  final String? detail; // correo, teléfono o número de cuenta
  final String? bank; // banco (cuentas en bolívares): "0134 · Banesco"
  final String? docType; // V, E, J, G, P o C (cuentas en bolívares)
  final String? docNumber;
  final String? accountKind; // 'cuenta' (número de cuenta) o 'pago_movil' (teléfono); solo cuentas en bolívares
  final String? holder; // titular de la cuenta (cuentas en bolívares)
  final String? notes; // condiciones: monto mínimo, concepto, etc.
  final String? methodBase; // método al que pertenece (para nombrar el dato: en Binance es el ID de usuario)
  final bool active; // visible para clientes y vendedores en los datos de pago
  /// Desactivada (oculta) pero Cobranza y los vendedores todavía pueden registrar pagos con ella (clientes que aún usan ese método).
  final bool keepRegistrable;
  const PaymentAccountCfg({required this.id, required this.label, this.detail, this.bank, this.docType, this.docNumber, this.holder, this.accountKind, this.notes, this.methodBase, required this.active, this.keepRegistrable = false});

  factory PaymentAccountCfg.fromJson(Map<String, dynamic> j, {String? methodBase}) => PaymentAccountCfg(
        methodBase: methodBase,
        id: (j['id'] as num).toInt(),
        label: j['label'] as String? ?? '',
        detail: j['detail'] as String?,
        bank: j['bank'] as String?,
        docType: j['doc_type'] as String?,
        docNumber: j['doc_number'] as String?,
        holder: j['holder'] as String?,
        accountKind: j['account_kind'] as String?,
        notes: j['notes'] as String?,
        active: j['active'] as bool? ?? true,
        keepRegistrable: j['keep_registrable'] as bool? ?? false,
      );

  /// "V12345678" (cédula o RIF, sin guion), o null si no tiene.
  String? get docLabel => (docNumber ?? '').isEmpty || (docType ?? '').isEmpty ? null : '$docType$docNumber';

  /// Cuenta de Pago móvil.
  bool get isPagoMovil => accountKind == 'pago_movil';

  /// Nombre del banco sin el código ("Provincial (BBVA)").
  String get bankName => (bank ?? '').replaceFirst(RegExp(r'^\d{4} · '), '');

  /// Texto para elegir la cuenta destino al cobrar: banco, tipo (Cuenta o Pago móvil), dato y cédula/RIF.
  String get cobroLabel {
    if ((bank ?? '').isEmpty) {
      final id = idLabel;
      return label.isNotEmpty && id != label ? '$label - $id' : label;
    }
    final tipo = isPagoMovil ? 'Pago móvil' : (accountKind == 'cuenta' ? 'Cuenta' : '');
    return [bankName, if (tipo.isNotEmpty) tipo, if ((detail ?? '').isNotEmpty) detail!, if (docLabel != null) docLabel!].join(' · ');
  }

  /// ¿El dato es un número de cuenta (y no un teléfono de pago móvil)? Si no se indicó, se deduce por la cantidad de dígitos.
  bool get isAccountNumber => accountKind != null ? accountKind == 'cuenta' : (detail ?? '').replaceAll(RegExp(r'\D'), '').length >= 15;

  /// Datos de la cuenta para copiar uno por uno (a veces el cliente los pide para pagar): etiqueta, texto a mostrar y texto a copiar.
  List<({String label, String show, String copy})> get copyItems {
    final b = bank ?? '';
    final code = RegExp(r'^(\d{4}) · ').firstMatch(b)?.group(1);
    final name = b.replaceFirst(RegExp(r'^\d{4} · '), '');
    return [
      if (b.isNotEmpty) (label: 'Banco', show: b, copy: code == null ? name : '$name ($code)'),
      if ((detail ?? '').isNotEmpty) (label: methodBase == 'binance_pay' ? 'ID de usuario' : (bank == null ? 'Cuenta' : (isAccountNumber ? 'Cuenta' : 'Teléfono (pago móvil)')), show: detail!, copy: detail!),
      // la letra va separada del número para que se pueda copiar solo el número
      if (docLabel != null) (label: 'Cédula / RIF', show: '$docType $docNumber', copy: docNumber!),
      if ((holder ?? '').isNotEmpty) (label: 'Titular', show: holder!, copy: holder!),
    ];
  }

  /// Nombre, datos y condiciones en texto para mensajes.
  String get shareLines => [
        '- $label',
        for (final i in copyItems) '   *${i.label}:* ${i.label == 'Banco' ? bank!.replaceFirst(RegExp(r'^\d{4} · '), '') : i.show}',
        if ((notes ?? '').trim().isNotEmpty) for (final l in notes!.trim().split('\n')) '   *${l.trim()}*',
      ].join('\n');

  /// Todos los datos en texto, listo para pegar en un mensaje.
  String get copyAll => [
        for (final i in copyItems) '${i.label}: ${i.label == 'Banco' ? bank! : i.show}',
      ].join('\n');

  /// Solo los datos que identifican la cuenta (correo, teléfono, banco, cédula o RIF), sin el nombre: es lo que sirve para conciliar.
  /// Si no tiene datos, se usa el nombre.
  String get idLabel {
    final parts = [if ((bank ?? '').isNotEmpty) bank!.replaceFirst(RegExp(r'^\d{4} · '), ''), if ((detail ?? '').isNotEmpty) detail!, if (docLabel != null) docLabel!];
    return parts.isEmpty ? label : parts.join(' · ');
  }

  /// "Banco de Venezuela · Pago móvil 0414… · J-123456789"
  String get fullLabel => [label, if ((bank ?? '').isNotEmpty) bank!.replaceFirst(RegExp(r'^\d{4} · '), ''), if ((detail ?? '').isNotEmpty) detail!, if (docLabel != null) docLabel!].join(' · ');
}

/// Un método de pago del negocio (los de siempre y los que se agreguen), con sus cuentas.
class PaymentMethodCfg {
  final int id;
  final String label;
  final String base; // efectivo | zelle | binance_pay | transferencia_ves | bancolombia | otro
  final List<String> currencies;
  final bool cash;
  final bool active;
  final bool builtin;
  final List<PaymentAccountCfg> accounts;
  const PaymentMethodCfg({
    required this.id,
    required this.label,
    required this.base,
    required this.currencies,
    required this.cash,
    required this.active,
    required this.builtin,
    required this.accounts,
  });

  factory PaymentMethodCfg.fromJson(Map<String, dynamic> j) => PaymentMethodCfg(
        id: (j['id'] as num).toInt(),
        label: j['label'] as String? ?? '',
        base: j['base'] as String? ?? 'otro',
        currencies: [for (final c in (j['currencies'] as List? ?? const ['USD'])) '$c'],
        cash: j['cash'] as bool? ?? false,
        active: j['active'] as bool? ?? true,
        builtin: j['builtin'] as bool? ?? false,
        accounts: [for (final a in (j['accounts'] as List? ?? const [])) PaymentAccountCfg.fromJson(Map<String, dynamic>.from(a as Map), methodBase: j['base'] as String?)],
      );

  /// Cuentas activas con sus datos, listas para pegar en un mensaje (WhatsApp o correo).
  String get shareBlock => [
        '*$label*',
        for (final a in activeAccounts) a.shareLines,
      ].join('\n');

  /// Método en bolívares (la tasa del día se muestra y se envía debajo de sus cuentas).
  bool get isVes => base == 'transferencia_ves' || currencies.contains('VES');

  /// Método en pesos colombianos (la tasa del día se muestra y se envía debajo de sus cuentas, como con Bs).
  bool get isCop => base == 'bancolombia' || currencies.contains('COP');

  /// La línea de tasa que le toca a este método según su moneda (Bs o COP), o null si no aplica.
  String? _rateFor({String? vesRateLine, String? copRateLine}) => isVes ? vesRateLine : (isCop ? copRateLine : null);

  /// Igual que [shareBlock], con la tasa del día debajo de las cuentas (en bolívares o en pesos colombianos).
  String shareBlockWith({String? vesRateLine, String? copRateLine}) {
    final r = _rateFor(vesRateLine: vesRateLine, copRateLine: copRateLine);
    return [shareBlock, if (r != null && r.isNotEmpty) ...['', r]].join('\n');
  }

  /// Una sola cuenta, lista para mandar sola (con el nombre del método y el aviso de cuenta autorizada).
  /// En bolívares o en pesos colombianos lleva debajo la tasa del día y la nota de que varía.
  String shareOne(PaymentAccountCfg a, {String? vesRateLine, String? copRateLine}) {
    final r = _rateFor(vesRateLine: vesRateLine, copRateLine: copRateLine);
    return ['*$label*', a.shareLines, if (r != null && r.isNotEmpty) ...['', r], '', '*Cuenta autorizada. No pagues a ninguna otra.*'].join('\n');
  }

  List<PaymentAccountCfg> get activeAccounts => [for (final a in accounts) if (a.active) a];

  /// Cuentas con las que se puede registrar un pago: las activas y también los Pago móvil aunque estén desactivados
  /// (desactivarlos solo los oculta a los clientes). Ordenadas por banco, y dentro de cada banco la cuenta primero y el Pago móvil después.
  List<PaymentAccountCfg> get registrableAccounts {
    final l = [for (final a in accounts) if (a.active || a.keepRegistrable) a];
    final idx = {for (var i = 0; i < l.length; i++) l[i].id: i};
    l.sort((a, b) {
      final ba = a.bankName.toLowerCase(), bb = b.bankName.toLowerCase();
      if (ba.isEmpty || bb.isEmpty) return idx[a.id]!.compareTo(idx[b.id]!); // sin banco: queda en su orden
      final c = ba.compareTo(bb);
      if (c != 0) return c;
      final k = (a.isPagoMovil ? 1 : 0).compareTo(b.isPagoMovil ? 1 : 0);
      return k != 0 ? k : idx[a.id]!.compareTo(idx[b.id]!);
    });
    return l;
  }

  /// Para el diálogo de cobranza: el método con su nombre propio y su id.
  CobranzaMethod toCobranzaMethod() => CobranzaMethod(base, label, currencies, cash, methodByKey(base).icon, id: id);
}

/// Mensaje con las únicas cuentas autorizadas para pagar (sin efectivo ni métodos sin cuentas).
String paymentShareText(List<PaymentMethodCfg> methods, String company, {String? vesRateLine, String? copRateLine}) {
  final blocks = [for (final m in methods) if (m.active && !m.cash && m.activeAccounts.isNotEmpty) m.shareBlockWith(vesRateLine: vesRateLine, copRateLine: copRateLine)];
  return [
    '*${company.isEmpty ? 'CUENTAS' : company.toUpperCase()} · CUENTAS PARA PAGOS*',
    '',
    blocks.join('\n\n'),
    '',
    '*Estas son las ÚNICAS cuentas autorizadas para realizar pagos.* No pagues a ninguna otra cuenta.',
  ].join('\n');
}

class PaymentSetup {
  final bool manage; // Oficina / administrador / quien tenga Flujo de caja
  final List<PaymentMethodCfg> methods;
  const PaymentSetup({required this.manage, required this.methods});

  factory PaymentSetup.fromJson(Map<String, dynamic> j) => PaymentSetup(
        manage: j['manage'] as bool? ?? false,
        methods: [for (final m in (j['methods'] as List? ?? const [])) PaymentMethodCfg.fromJson(Map<String, dynamic>.from(m as Map))],
      );
}
