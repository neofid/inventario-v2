import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../providers/currency_provider.dart';
import '../services/supabase_service.dart';
import '../utils/file_download.dart';
import '../utils/nomina_banco_file.dart';
import '../utils/nomina_pago_calc.dart';
import '../utils/nomina_recibo_pdf.dart';
import '../utils/thousands_formatter.dart';
import '../widgets/autosave_marks.dart';
import '../utils/whatsapp_pdf.dart';
import 'nomina_recibo_preview_screen.dart';

final _f2 = NumberFormat('#,##0.00', 'es');
final _f0 = NumberFormat('#,##0', 'es');
double _d(Object? v) => (v as num?)?.toDouble() ?? 0;
String _err(Object e) => '$e'.replaceAll('PostgrestException(message: ', '').replaceAll(RegExp(r', code:.*'), '').replaceAll('FormatException: ', '').replaceAll('Exception: ', '');
const _meses = ['enero', 'febrero', 'marzo', 'abril', 'mayo', 'junio', 'julio', 'agosto', 'septiembre', 'octubre', 'noviembre', 'diciembre'];

({String tipo, String numero}) _cedula(String? c) {
  final r = cedulaABanco(c);
  return (tipo: r.tipo, numero: r.documento);
}

class _Fila {
  _Fila(this.emp, double neto)
      : incluir = true,
        neto = TextEditingController(text: formatNumberForInput(neto)),
        copPct = TextEditingController(text: '50') {
    // si el empleado tiene un reparto fijo (porcentajes en bolívares, pesos y dólares), el pago lo propone
    final m = emp['esquema_pago'];
    if (m is Map && m.isNotEmpty) {
      tieneEsquema = true;
      bsPct = _d(m['VES']);
      final usd = _d(m['USD']), cop = _d(m['COP']);
      if (cop > 0 && usd > 0) {
        modo = RestoModo.mixto;
        copPct.text = formatNumberForInput(cop / (cop + usd) * 100);
      } else if (cop > 0) {
        modo = RestoModo.cop;
      }
    }
  }
  final Map<String, dynamic> emp;
  bool tieneEsquema = false;
  bool porMonto = false; // true: los pesos se escriben como monto en COP; false: como % de lo que no va en bolívares
  final TextEditingController copMonto = TextEditingController();
  bool incluir;
  final TextEditingController neto;
  final TextEditingController horas = TextEditingController(); // horas extras del periodo
  final TextEditingController feriados = TextEditingController(); // días feriados trabajados en el periodo
  final TextEditingController faltas = TextEditingController(); // días no trabajados (se descuentan)
  final TextEditingController diaExtraHoras = TextEditingController(); // horas de un día extra (se paga, en dólares)
  final TextEditingController otroDesc = TextEditingController(); // otro descuento del sueldo, en USD
  final TextEditingController copPct;
  double? bsPct; // si es null, usa el % general
  RestoModo modo = RestoModo.usd;

  int get id => (emp['id'] as num).toInt();
}

/// Nómina → Pago: sueldo neto de cada empleado, qué parte va en bolívares (a la tasa de Binance, la del día o la que se escriba) y cómo se paga el resto
/// (dólares, pesos a la tasa que se escriba, o mezclado). Genera el archivo del banco (Bancamiga), el libro del banco y los recibos de cada empleado.
class NominaPagoTab extends StatefulWidget {
  const NominaPagoTab({super.key});
  @override
  State<NominaPagoTab> createState() => _NominaPagoTabState();
}

class _NominaPagoTabState extends State<NominaPagoTab> {
  bool _loading = true;
  bool _busy = false;
  String? _error;
  Map<String, dynamic> _tasas = {};
  Map<String, double> _caja = {}; // efectivo disponible en Caja (USD y COP)
  RestoModo _modoTodos = RestoModo.usd;
  final _copPctTodos = TextEditingController(text: '50');
  List<Map<String, dynamic>> _cuentas = [];
  List<_Fila> _filas = [];
  Map<int, double> _horasPendientes = {}; // horas extras apuntadas sin pagar, por empleado
  double _horaUsd = 0; // valor de la hora extra en dólares (Nómina > Parámetros)
  double _feriadoBasePct = 60; // % del sueldo mensual que sirve de base para el día feriado trabajado
  double _diasMes = 30; // días que se toman por mes para el valor de un día de sueldo
  bool _feriadoDoble = true; // un día feriado trabajado se paga doble (true) o simple (false)
  double _diaExtraJornada = 8; // horas de una jornada normal, para el valor de la hora de un día extra

  final _periodo = TextEditingController();
  final _bsPctCtrl = TextEditingController(text: '60');
  final _vesManual = TextEditingController();
  final _copCtrl = TextEditingController();
  final _nota = TextEditingController();
  String _periodicidad = 'quincenal';
  DateTime _fecha = DateTime.now();
  String _fuente = 'dia'; // dia | binance | manual
  int? _banco;
  int? _guardadoId;
  bool _pagado = false; // true: ya se marcó como pagado; queda congelado y no se puede volver a guardar ni editar
  DateTime? _pagadoAt;

  // ---- Borrador: se guarda en el servidor por PERÍODO (no por dispositivo), así si dos personas abren la
  // misma quincena en pantallas distintas, ambas ven y siguen sobre lo mismo —nunca "se borra" lo que puso
  // la otra—. Se restaura al abrir la pantalla y se borra cuando el pago queda guardado. ----
  bool _draftReady = false;
  Timer? _draftTimer;
  Timer? _periodicSaveTimer;
  Timer? _saveStatusTimer;
  // 'idle' | 'pending' | 'saved' — para la animación junto a los campos
  String _saveStatus = 'idle';
  // marca «Guardado ✓» en el borde del campo exacto que se acaba de autoguardar (igual que en Clientes)
  late final AutoMarks _marks = AutoMarks(() {
    if (mounted) super.setState(() {});
  });
  String? _pendingMarkKey;
  void _flash(int id, String field) => _flashKey('$field$id');
  void _flashKey(String key) {
    _pendingMarkKey = key;
    _marks.set([key], AutoState.saving);
  }

  // período al que corresponde el borrador que hay cargado ahora mismo (para no guardarlo bajo otro período
  // si el usuario cambia de quincena justo mientras el guardado automático está pendiente).
  String? _draftPeriodo, _draftPeriodicidad;

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _persistDraftSoon();
  }

  void _persistDraftSoon() {
    if (!_draftReady) return;
    _draftPeriodo = _periodo.text.trim();
    _draftPeriodicidad = _periodicidad;
    if (_saveStatus != 'pending') super.setState(() => _saveStatus = 'pending'); // no pasa por el setState de arriba: no reinicia el ciclo
    _saveStatusTimer?.cancel();
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 500), _persistDraft);
  }

  Map<String, dynamic> _borradorPayload() => {
        'fecha': _fecha.toIso8601String(),
        'bsPct': _bsPctCtrl.text,
        'vesManual': _vesManual.text,
        'copCtrl': _copCtrl.text,
        'fuente': _fuente,
        'nota': _nota.text,
        'banco': _banco,
        'modoTodos': _modoTodos.name,
        'copPctTodos': _copPctTodos.text,
        'filas': {
          for (final f in _filas)
            '${f.id}': {
              'incluir': f.incluir,
              'neto': f.neto.text,
              'horas': f.horas.text,
              'feriados': f.feriados.text,
              'faltas': f.faltas.text,
              'diaExtraHoras': f.diaExtraHoras.text,
              'otroDesc': f.otroDesc.text,
              'copPct': f.copPct.text,
              'copMonto': f.copMonto.text,
              'porMonto': f.porMonto,
              'bsPct': f.bsPct,
              'modo': f.modo.name,
            },
        },
      };

  Future<void> _persistDraft() async {
    try {
      final periodo = _draftPeriodo ?? _periodo.text.trim();
      final periodicidad = _draftPeriodicidad ?? _periodicidad;
      if (periodo.isNotEmpty) await SupabaseService.saveNominaBorrador(periodo, periodicidad, _borradorPayload());
      if (mounted) super.setState(() => _saveStatus = 'saved');
      if (_pendingMarkKey != null) {
        _marks.set([_pendingMarkKey!], AutoState.saved);
        _pendingMarkKey = null;
      }
    } catch (_) {
      if (mounted) super.setState(() => _saveStatus = 'idle');
    }
    _saveStatusTimer?.cancel();
    _saveStatusTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) super.setState(() => _saveStatus = 'idle');
    });
  }

  Future<void> _clearDraft() async {
    try {
      await SupabaseService.clearNominaBorrador(_periodo.text.trim(), _periodicidad);
    } catch (_) {}
  }

  /// Aplica sobre lo recién cargado del servidor (solo a los empleados que siguen existiendo) el borrador
  /// compartido de este período, si alguien (quien sea) ya había empezado a escribir uno.
  void _aplicarBorrador(Map<String, dynamic>? d) {
    if (d == null) return;
    try {
      final fecha = DateTime.tryParse('${d['fecha']}');
      if (fecha != null) _fecha = fecha;
      if (d['bsPct'] != null) _bsPctCtrl.text = '${d['bsPct']}';
      if (d['vesManual'] != null) _vesManual.text = '${d['vesManual']}';
      if (d['copCtrl'] != null) _copCtrl.text = '${d['copCtrl']}';
      if (d['fuente'] != null) _fuente = '${d['fuente']}';
      if (d['nota'] != null) _nota.text = '${d['nota']}';
      if (d['banco'] != null) _banco = (d['banco'] as num).toInt();
      if (d['modoTodos'] != null) _modoTodos = RestoModo.values.firstWhere((m) => m.name == d['modoTodos'], orElse: () => RestoModo.usd);
      if (d['copPctTodos'] != null) _copPctTodos.text = '${d['copPctTodos']}';
      final filas = d['filas'];
      if (filas is Map) {
        for (final f in _filas) {
          final g = filas['${f.id}'];
          if (g is! Map) continue;
          if (g['incluir'] != null) f.incluir = g['incluir'] as bool;
          if (g['neto'] != null) f.neto.text = '${g['neto']}';
          if (g['horas'] != null) f.horas.text = '${g['horas']}';
          if (g['feriados'] != null) f.feriados.text = '${g['feriados']}';
          if (g['faltas'] != null) f.faltas.text = '${g['faltas']}';
          if (g['diaExtraHoras'] != null) f.diaExtraHoras.text = '${g['diaExtraHoras']}';
          if (g['otroDesc'] != null) f.otroDesc.text = '${g['otroDesc']}';
          if (g['copPct'] != null) f.copPct.text = '${g['copPct']}';
          if (g['copMonto'] != null) f.copMonto.text = '${g['copMonto']}';
          if (g['porMonto'] != null) f.porMonto = g['porMonto'] as bool;
          if (g['bsPct'] != null) f.bsPct = (g['bsPct'] as num).toDouble();
          if (g['modo'] != null) f.modo = RestoModo.values.firstWhere((m) => m.name == g['modo'], orElse: () => RestoModo.usd);
        }
      }
    } catch (_) {}
  }

  /// Si nadie ha empezado un borrador para este período todavía, pero YA hay un pago guardado con este mismo
  /// período (lo que alguien guardó antes), se usa ese como punto de partida en vez de arrancar en blanco.
  void _aplicarUltimaCorridaGuardada(Map<String, dynamic> c) {
    try {
      _guardadoId = (c['id'] as num?)?.toInt();
      _pagado = c['pagado'] == true;
      _pagadoAt = DateTime.tryParse('${c['pagado_at']}');
      final fecha = DateTime.tryParse('${c['fecha_pago']}');
      if (fecha != null) _fecha = fecha;
      if (_d(c['bs_pct']) > 0) _bsPctCtrl.text = formatNumberForInput(_d(c['bs_pct']));
      if (_d(c['tasa_ves']) > 0) {
        _fuente = 'manual';
        _vesManual.text = formatNumberForInput(_d(c['tasa_ves']));
      }
      if (_d(c['tasa_cop']) > 0) _copCtrl.text = formatNumberForInput(_d(c['tasa_cop']));
      if (c['banco_cuenta_id'] != null) _banco = (c['banco_cuenta_id'] as num).toInt();
      if (c['nota'] != null) _nota.text = '${c['nota']}';
      final det = [for (final e in (c['detalle'] as List? ?? const [])) Map<String, dynamic>.from(e as Map)];
      final porId = {for (final e in det) (e['empleado_id'] as num).toInt(): e};
      for (final f in _filas) {
        final e = porId[f.id];
        f.incluir = e != null;
        if (e == null) continue;
        if (e['sueldo_usd'] != null) f.neto.text = formatNumberForInput(_d(e['sueldo_usd']));
        // se restaura tal cual quedó guardado: recalcularlo de nuevo contra "lo pendiente" es frágil (el
        // rango de fechas de la quincena puede no coincidir con cómo se armó originalmente este pago) y
        // termina mostrando un número distinto al que ya se guardó, se pagó y se imprimió en el recibo.
        f.horas.text = _d(e['horas_extras']) > 0 ? formatNumberForInput(_d(e['horas_extras'])) : '';
        f.feriados.text = _d(e['dias_feriados']) > 0 ? formatNumberForInput(_d(e['dias_feriados'])) : '';
        f.diaExtraHoras.text = _d(e['dia_extra_horas']) > 0 ? formatNumberForInput(_d(e['dia_extra_horas'])) : '';
        f.faltas.text = _d(e['dias_descuento']) > 0 ? formatNumberForInput(_d(e['dias_descuento'])) : '';
        f.otroDesc.text = _d(e['descuento_otro_usd']) > 0 ? formatNumberForInput(_d(e['descuento_otro_usd'])) : '';
        if (e['bs_pct'] != null) f.bsPct = _d(e['bs_pct']);
        if (e['resto_modo'] != null) f.modo = RestoModo.values.firstWhere((m) => m.name == e['resto_modo'], orElse: () => RestoModo.usd);
        if (e['cop_pct'] != null) f.copPct.text = formatNumberForInput(_d(e['cop_pct']));
      }
    } catch (_) {}
  }

  /// Trae lo que corresponde al período elegido. Si esta quincena YA tiene un pago guardado, ese pago manda
  /// siempre (se restaura tal cual quedó guardado): un borrador compartido puede quedar desactualizado o, por
  /// algún reintento, no reflejar ya lo que de verdad se guardó, y mostrar o volver a guardar esos números
  /// viejos encima de un pago real sería peor que ignorarlo. El borrador compartido solo se usa para arrancar
  /// un período que TODAVÍA no se ha guardado (para que dos personas no se pisen mientras arman el primer pago).
  Future<void> _cargarEstadoDelPeriodo() async {
    final periodo = _periodo.text.trim(), periodicidad = _periodicidad;
    _guardadoId = null;
    _pagado = false;
    _pagadoAt = null;
    Map<String, dynamic>? guardada;
    try {
      final todas = await SupabaseService.getNominaCorridas();
      final match = todas.where((c) => '${c['periodo']}'.trim() == periodo && '${c['periodicidad'] ?? ''}' == periodicidad).firstOrNull;
      if (match != null) guardada = await SupabaseService.getNominaCorrida((match['id'] as num).toInt());
    } catch (_) {}
    if (guardada != null) {
      _aplicarUltimaCorridaGuardada(guardada);
      return;
    }
    try {
      final borrador = await SupabaseService.getNominaBorrador(periodo, periodicidad);
      if (borrador != null) _aplicarBorrador(borrador);
    } catch (_) {}
  }

  @override
  void initState() {
    super.initState();
    _periodo.text = _periodoSugerido();
    _cargar();
  }

  @override
  void dispose() {
    _draftTimer?.cancel();
    _periodicSaveTimer?.cancel();
    _saveStatusTimer?.cancel();
    _marks.dispose();
    for (final c in [_periodo, _bsPctCtrl, _vesManual, _copCtrl, _nota, _copPctTodos]) {
      c.dispose();
    }
    for (final f in _filas) {
      f.neto.dispose();
      f.horas.dispose();
      f.feriados.dispose();
      f.faltas.dispose();
      f.diaExtraHoras.dispose();
      f.otroDesc.dispose();
      f.copPct.dispose();
    }
    super.dispose();
  }

  String _periodoSugerido() {
    final n = DateTime.now();
    if (_periodicidad == 'mensual') return '${_meses[n.month - 1][0].toUpperCase()}${_meses[n.month - 1].substring(1)} ${n.year}';
    if (_periodicidad == 'semanal') return 'Semana del ${DateFormat('dd/MM/yyyy').format(n.subtract(Duration(days: n.weekday - 1)))}';
    return 'Quincena ${n.day <= 15 ? 1 : 2} · ${_meses[n.month - 1][0].toUpperCase()}${_meses[n.month - 1].substring(1)} ${n.year}';
  }

  static String _mes(int m) => '${_meses[m - 1][0].toUpperCase()}${_meses[m - 1].substring(1)}';

  /// Periodos que se pueden pagar, del más reciente al más antiguo: el siguiente, el que está en curso (el de siempre) y los anteriores.
  /// Así se elige de una lista y no se escribe a mano.
  List<String> _periodos() {
    final n = DateTime.now();
    final out = <String>[];
    switch (_periodicidad) {
      case 'mensual':
        for (var i = 1; i >= -6; i--) {
          final d = DateTime(n.year, n.month + i, 1);
          out.add('${_mes(d.month)} ${d.year}');
        }
      case 'semanal':
        final lunes = DateTime(n.year, n.month, n.day).subtract(Duration(days: n.weekday - 1));
        for (var i = 1; i >= -8; i--) {
          out.add('Semana del ${DateFormat('dd/MM/yyyy').format(lunes.add(Duration(days: 7 * i)))}');
        }
      default:
        // quincenas: 1 = del 1 al 15, 2 = del 16 al fin de mes
        var idx = n.year * 24 + (n.month - 1) * 2 + (n.day <= 15 ? 0 : 1);
        for (var i = 1; i >= -11; i--) {
          final k = idx + i;
          final y = k ~/ 24, m = (k % 24) ~/ 2 + 1, q = k % 2 + 1;
          out.add('Quincena $q · ${_mes(m)} $y');
        }
    }
    return out;
  }

  /// Fechas exactas (desde-hasta) del período elegido, leídas del mismo texto que arma `_periodos()`. Las
  /// horas extras solo deben cruzarse con el pago de SU quincena, no con "la próxima que se guarde" sea cual
  /// sea: por eso hace falta saber las fechas, no solo el rótulo.
  ({DateTime from, DateTime to})? _rangoPeriodo() {
    final t = _periodo.text.trim();
    try {
      if (_periodicidad == 'semanal') {
        final m = RegExp(r'Semana del (\d{2})/(\d{2})/(\d{4})').firstMatch(t);
        if (m == null) return null;
        final from = DateTime(int.parse(m[3]!), int.parse(m[2]!), int.parse(m[1]!));
        return (from: from, to: from.add(const Duration(days: 6)));
      }
      if (_periodicidad == 'mensual') {
        final m = RegExp(r'^(\p{L}+)\s+(\d{4})$', unicode: true).firstMatch(t);
        if (m == null) return null;
        final mi = _meses.indexWhere((x) => x.toLowerCase() == m[1]!.toLowerCase());
        if (mi < 0) return null;
        final year = int.parse(m[2]!);
        return (from: DateTime(year, mi + 1, 1), to: DateTime(year, mi + 2, 0));
      }
      final m = RegExp(r'Quincena (\d)\s*·\s*(\p{L}+)\s+(\d{4})', unicode: true).firstMatch(t);
      if (m == null) return null;
      final q = int.parse(m[1]!);
      final mi = _meses.indexWhere((x) => x.toLowerCase() == m[2]!.toLowerCase());
      if (mi < 0) return null;
      final year = int.parse(m[3]!);
      if (q == 1) return (from: DateTime(year, mi + 1, 1), to: DateTime(year, mi + 1, 15));
      return (from: DateTime(year, mi + 1, 16), to: DateTime(year, mi + 2, 0));
    } catch (_) {
      return null;
    }
  }

  double get _factor => switch (_periodicidad) { 'mensual' => 1.0, 'semanal' => 7 / 30, _ => 0.5 };

  double get _bsPct => (parseFormattedNumber(_bsPctCtrl.text) ?? 60).clamp(0, 100).toDouble();
  double get _copRate => parseFormattedNumber(_copCtrl.text) ?? 0;
  double get _vesRate => switch (_fuente) {
        'binance' => _d(_tasas['binance']),
        'manual' => parseFormattedNumber(_vesManual.text) ?? 0,
        _ => _d(_tasas['ves_dia']),
      };
  String get _fuenteTxt => switch (_fuente) {
        'binance' => 'Binance P2P USDT/VES (tasa del momento)',
        'manual' => 'Tasa escrita a mano',
        _ => '${_tasas['ves_dia_fuente'] ?? 'Tasa del día'}',
      };

  Future<void> _cargar() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await Future.wait<Object?>([
        SupabaseService.getNominaEmpleados(),
        SupabaseService.getNominaTasas(),
        SupabaseService.getBsAccounts().catchError((_) => <String, dynamic>{}),
        SharedPreferences.getInstance(),
        SupabaseService.getPettyCashBalances().catchError((_) => <String, double>{}),
        SupabaseService.getNominaParametros().catchError((_) => <Map<String, dynamic>>[]),
        SupabaseService.getNominaHorasPendientes(from: _rangoPeriodo()?.from, to: _rangoPeriodo()?.to).catchError((_) => <int, double>{}),
      ]);
      if (!mounted) return;
      final emps = (r[0] as List<Map<String, dynamic>>).where((e) => '${e['estado']}' == 'activo').toList();
      final tasas = r[1] as Map<String, dynamic>;
      final cuentas = [for (final a in ((r[2] as Map)['accounts'] as List? ?? const [])) Map<String, dynamic>.from(a as Map)];
      final prefs = r[3] as SharedPreferences;
      _caja = Map<String, double>.from(r[4] as Map);
      final params = r[5] as List<Map<String, dynamic>>;
      _horaUsd = double.tryParse('${params.where((x) => x['clave'] == 'hora_extra_usd').firstOrNull?['valor'] ?? 0}'.replaceAll(',', '.')) ?? 0;
      _feriadoBasePct = double.tryParse('${params.where((x) => x['clave'] == 'feriado_base_pct').firstOrNull?['valor'] ?? 60}'.replaceAll(',', '.')) ?? 60;
      _diasMes = double.tryParse('${params.where((x) => x['clave'] == 'dias_mes').firstOrNull?['valor'] ?? 30}'.replaceAll(',', '.')) ?? 30;
      if (_diasMes <= 0) _diasMes = 30;
      _feriadoDoble = '${params.where((x) => x['clave'] == 'feriado_pago').firstOrNull?['valor'] ?? 'doble'}' != 'simple';
      _diaExtraJornada = double.tryParse('${params.where((x) => x['clave'] == 'dia_extra_horas_jornada').firstOrNull?['valor'] ?? 8}'.replaceAll(',', '.')) ?? 8;
      if (_diaExtraJornada <= 0) _diaExtraJornada = 8;
      _tasas = tasas;
      _cuentas = cuentas;
      _bsPctCtrl.text = formatNumberForInput(prefs.getDouble('nomina_bs_pct') ?? 60);
      _copCtrl.text = formatNumberForInput(_d(tasas['cop']));
      if (_d(tasas['ves_dia']) <= 0 && _d(tasas['binance']) > 0) _fuente = 'binance';
      _vesManual.text = formatNumberForInput(_d(tasas['binance']) > 0 ? _d(tasas['binance']) : _d(tasas['ves_dia']));
      final guardado = prefs.getInt('nomina_banco_pago');
      _banco = cuentas.any((c) => (c['id'] as num).toInt() == guardado)
          ? guardado
          : (cuentas.where((c) => '${c['label']}'.toLowerCase().contains('bancamiga')).firstOrNull ?? cuentas.firstOrNull)?['id'] as int?;
      _filas = [for (final e in emps) _Fila(e, _netoSugerido(e))];
      // horas extras apuntadas en el conteo y todavía sin pagar: entran solas a este pago
      final pendientes = r[6] as Map<int, double>;
      _horasPendientes = pendientes;
      for (final f in _filas) {
        final h = pendientes[f.id] ?? 0;
        if (h > 0) f.horas.text = formatNumberForInput(h);
      }
      // se trae lo que ya haya para este período: el último pago ya guardado con este mismo período (manda
      // siempre que exista) o, si no hay ninguno todavía, el borrador compartido (de quien sea).
      await _cargarEstadoDelPeriodo();
      await _refrescarHorasDelBorrador();
      _draftReady = true;
      // además del guardado al dejar de escribir, uno de respaldo cada 5 segundos (no solo al salir del campo)
      _periodicSaveTimer?.cancel();
      _periodicSaveTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        if (_draftReady) _persistDraft();
      });
      setState(() => _loading = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = _err(e);
        _loading = false;
      });
    }
  }

  /// Sueldo del periodo: el sueldo mensual del empleado según cómo se paga la nómina (quincenal, semanal o mensual).
  double _mensual(Map<String, dynamic> e) {
    final usd = _d(e['sueldo_usd']);
    final ves = _d(e['sueldo_ves']);
    return ('${e['sueldo_moneda']}' == 'VES' && ves > 0 && _vesRate > 0) ? ves / _vesRate : usd;
  }

  double _netoSugerido(Map<String, dynamic> e) => ((_mensual(e) * _factor) * 100).round() / 100;

  /// Valor de un día de sueldo: sueldo mensual entre los días por mes (Parámetros).
  double _valorDia(Map<String, dynamic> e) => _mensual(e) / _diasMes;

  /// Valor de un día feriado trabajado: un % (60 por defecto) del sueldo mensual entre los días por mes.
  double _valorDiaFeriado(Map<String, dynamic> e) => _mensual(e) * (_feriadoBasePct / 100) / _diasMes;

  /// Días feriados trabajados × valor del día feriado × 2 (doble) o × 1 (simple), en dólares. Se suma al sueldo del periodo.
  double _feriadoUsd(_Fila f) => (((parseFormattedNumber(f.feriados.text) ?? 0) * _valorDiaFeriado(f.emp) * (_feriadoDoble ? 2 : 1)) * 100).round() / 100;

  Future<void> _recalcularSueldos() async {
    // también se vuelven a traer las horas extras apuntadas desde que se abrió esta pantalla
    Map<int, double> pend = _horasPendientes;
    try {
      final r = _rangoPeriodo();
      pend = await SupabaseService.getNominaHorasPendientes(from: r?.from, to: r?.to, corridaId: _guardadoId);
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _horasPendientes = pend;
      for (final f in _filas) {
        f.neto.text = formatNumberForInput(_netoSugerido(f.emp));
        final h = pend[f.id] ?? 0;
        f.horas.text = h > 0 ? formatNumberForInput(h) : '';
      }
    });
  }

  /// `_cargarEstadoDelPeriodo()` restaura el campo de horas tal como quedó la última vez que se guardó: la
  /// fotografía de un pago ya guardado (`_aplicarUltimaCorridaGuardada`) o, si todavía no hay ninguno, la del
  /// borrador compartido que se autoguarda solo mientras alguien escribe (`_aplicarBorrador`) — y ese borrador
  /// puede llevar horas en cero desde antes de que se apuntara nada en el conteo. En ambos casos, cualquier hora
  /// apuntada DESPUÉS queda en la base de datos como "pendiente" pero nunca llega a la pantalla, porque siempre
  /// gana lo restaurado. Esto se salta solo cuando el pago YA se marcó como pagado (congelado a propósito): en
  /// cualquier otro caso se vuelve a traer lo pendiente de esta quincena —ya incluyendo lo que este mismo pago
  /// guardado, si existe, tenía enganchado (p_corrida)— para que el campo quede con el total real.
  Future<void> _refrescarHorasDelBorrador() async {
    if (_pagado) return;
    try {
      final r = _rangoPeriodo();
      final pend = await SupabaseService.getNominaHorasPendientes(from: r?.from, to: r?.to, corridaId: _guardadoId);
      if (!mounted) return;
      _horasPendientes = pend;
      for (final f in _filas) {
        final h = pend[f.id] ?? 0;
        f.horas.text = h > 0 ? formatNumberForInput(h) : '';
      }
    } catch (_) {}
  }

  /// Al cambiar de período (o de "cómo se paga"), se parte de cero (sueldos sugeridos, horas pendientes
  /// frescas) y se trae encima lo que ya haya para el período nuevo: el borrador compartido o el último pago
  /// ya guardado con ese período. Así cambiar de quincena no deja pegados los datos de la anterior.
  Future<void> _cambiarPeriodo() async {
    await _recalcularSueldos();
    if (!mounted) return;
    for (final f in _filas) {
      f.incluir = true;
      f.feriados.text = '';
      f.diaExtraHoras.text = '';
      f.faltas.text = '';
      f.otroDesc.text = '';
    }
    await _cargarEstadoDelPeriodo();
    await _refrescarHorasDelBorrador();
    if (mounted) setState(() {});
  }

  /// Horas extras de la fila × valor de la hora (dólares).
  double _extras(_Fila f) => (((parseFormattedNumber(f.horas.text) ?? 0) * _horaDe(f.emp)) * 100).round() / 100;

  /// Valor de la hora extra: el monto fijo de Parámetros, igual para todos.
  double _horaDe(Map<String, dynamic> e) => _horaUsd;

  /// Sueldo del periodo: se reparte entre bolívares (el %), dólares y pesos. Las horas extras y los feriados no entran aquí: se pagan completos en dólares.
  double _netoTotal(_Fila f) => parseFormattedNumber(f.neto.text) ?? 0;

  /// Qué parte (%) de lo que no va en bolívares se paga en pesos: la escrita, o la que resulta del monto en COP que se quiere entregar.
  double _copPctDe(_Fila f) {
    if (!f.porMonto) return parseFormattedNumber(f.copPct.text) ?? 0;
    final neto = _netoTotal(f);
    final resto = neto - neto * (f.bsPct ?? _bsPct).clamp(0, 100) / 100;
    if (resto <= 0 || _copRate <= 0) return 0;
    return ((parseFormattedNumber(f.copMonto.text) ?? 0) / _copRate / resto * 100).clamp(0, 100).toDouble();
  }

  /// Descuento por días no trabajados: días × valor del día sobre el % base del sueldo (60 % del sueldo mensual entre los días por mes).
  double _descDias(_Fila f) => (((parseFormattedNumber(f.faltas.text) ?? 0) * _valorDiaFeriado(f.emp)) * 100).round() / 100;

  /// Valor de la hora normal: sueldo mensual entre los días por mes entre las horas de la jornada (Parámetros > Día extra por horas).
  double _valorHoraNormal(Map<String, dynamic> e) => _mensual(e) / _diasMes / _diaExtraJornada;

  /// Día extra por horas: horas trabajadas × el valor de la hora normal, más el 50 % de recargo sobre ese monto
  /// (horas × valor hora, ese monto entre 2, y los dos se suman). En dólares; se suma al sueldo del periodo (igual que horas extras y feriados).
  double _diaExtraUsd(_Fila f) {
    final base = (((parseFormattedNumber(f.diaExtraHoras.text) ?? 0) * _valorHoraNormal(f.emp)) * 100).round() / 100;
    final recargo = (base / 2 * 100).round() / 100;
    return base + recargo;
  }

  /// Descuentos del sueldo (días no trabajados + otros). Se descuentan solo de lo que se paga en bolívares.
  double _descuentoPedido(_Fila f) => _descDias(f) + (parseFormattedNumber(f.otroDesc.text) ?? 0);

  PagoResultado _calc(_Fila f) => calcularPago(
        PagoEntrada(netoUsd: _netoTotal(f), bsPct: f.bsPct ?? _bsPct, restoModo: f.modo, copPctDelResto: _copPctDe(f), descuentoUsd: _descuentoPedido(f), extrasBsUsd: _extras(f) + _feriadoUsd(f) + _diaExtraUsd(f)),
        PagoTasas(ves: _vesRate, cop: _copRate),
      );

  /// Los datos de cada empleado tal como se guardan y se usan en el archivo del banco y en los recibos.
  Map<String, dynamic> _detalle(_Fila f) {
    final r = _calc(f);
    final c = _cedula('${f.emp['cedula'] ?? ''}');
    return {
      'empleado_id': f.id,
      'nombre': '${f.emp['nombre']}'.trim(),
      'cedula': '${f.emp['cedula'] ?? ''}',
      'tipo_doc': c.tipo,
      'documento': c.numero,
      'cargo': '${f.emp['cargo'] ?? ''}',
      'cuenta': '${f.emp['cuenta'] ?? ''}'.replaceAll(RegExp(r'\D'), ''),
      'telefono': '${f.emp['telefono'] ?? ''}',
      'neto_usd': r.netoUsd,
      // desglose del recibo: sueldo base + horas extras = neto
      'sueldo_usd': parseFormattedNumber(f.neto.text) ?? 0,
      'horas_extras': parseFormattedNumber(f.horas.text) ?? 0,
      'valor_hora_usd': _horaDe(f.emp),
      'extras_usd': _extras(f),
      'dias_feriados': parseFormattedNumber(f.feriados.text) ?? 0,
      'valor_dia_usd': _valorDia(f.emp),
      'valor_dia_feriado_usd': _valorDiaFeriado(f.emp),
      'feriado_modo': _feriadoDoble ? 'doble' : 'simple',
      'feriado_usd': _feriadoUsd(f),
      'dia_extra_horas': parseFormattedNumber(f.diaExtraHoras.text) ?? 0,
      'valor_hora_normal_usd': _valorHoraNormal(f.emp),
      'dia_extra_usd': _diaExtraUsd(f),
      'dias_descuento': parseFormattedNumber(f.faltas.text) ?? 0,
      'descuento_dias_usd': _descDias(f),
      'descuento_otro_usd': parseFormattedNumber(f.otroDesc.text) ?? 0,
      'descuento_usd': r.descuentoUsd,
      'bs_pct': r.bsPct,
      'bs_usd': r.bsUsd,
      'bs': r.bs,
      'resto_modo': f.modo.name,
      'cop_pct': _copPctDe(f),
      'usd': r.usd,
      'cop_usd': r.copUsd,
      'cop': r.cop,
    };
  }

  List<Map<String, dynamic>> get _incluidos => [for (final f in _filas) if (f.incluir) _detalle(f)];

  Map<String, dynamic> _corrida({int? id}) {
    final det = _incluidos;
    double s(String k) => det.fold<double>(0, (a, e) => a + _d(e[k]));
    final banco = _cuentas.where((c) => (c['id'] as num).toInt() == _banco).firstOrNull;
    final rango = _rangoPeriodo();
    return {
      if (id != null) 'id': id,
      'periodo': _periodo.text.trim(),
      'fecha_pago': DateFormat('yyyy-MM-dd').format(_fecha),
      'periodicidad': _periodicidad,
      // para que, al guardar, solo se marquen como pagadas las horas extras apuntadas DENTRO de esta quincena
      if (rango != null) 'rango_desde': DateFormat('yyyy-MM-dd').format(rango.from),
      if (rango != null) 'rango_hasta': DateFormat('yyyy-MM-dd').format(rango.to),
      'tasa_ves': _vesRate,
      'tasa_ves_fuente': _fuenteTxt,
      'tasa_cop': _copRate,
      'bs_pct': _bsPct,
      'banco_cuenta_id': _banco,
      'banco_label': banco == null ? null : '${banco['label']}',
      'total_neto_usd': s('neto_usd'),
      'total_bs': s('bs'),
      'total_usd': s('usd'),
      'total_cop': s('cop'),
      'detalle': det,
      'nota': _nota.text.trim(),
    };
  }

  // ───────────── archivos ─────────────

  void _aviso(String m) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  List<BancoPago> _bancoPagos(List<Map<String, dynamic>> det) => [
        for (final e in det)
          if (_d(e['bs']) > 0) BancoPago(tipoDoc: '${e['tipo_doc']}', documento: '${e['documento']}', cuenta: '${e['cuenta']}', nombre: '${e['nombre']}', monto: _d(e['bs'])),
      ];

  Future<void> _descargarTxt(List<Map<String, dynamic>> det, DateTime fecha) async {
    final pagos = _bancoPagos(det);
    final err = validarBancoPagos(pagos);
    if (err != null) {
      _aviso('El banco no aceptaría el archivo. $err');
      return;
    }
    await saveBytes(buildBancamigaTxtBytes(pagos), bancamigaTxtName(fecha), 'text/plain');
    _aviso('Archivo del banco listo: ${pagos.length} beneficiarios · Bs ${_f2.format(pagos.fold<double>(0, (s, p) => s + p.monto))}');
  }

  Future<void> _descargarLibro(List<Map<String, dynamic>> det, DateTime fecha) async {
    final pagos = _bancoPagos(det);
    final err = validarBancoPagos(pagos);
    if (err != null) {
      _aviso('El banco no aceptaría el archivo. $err');
      return;
    }
    final tpl = (await rootBundle.load('assets/nomina/Pago_Nomina_Bancamiga.xlsm')).buffer.asUint8List();
    await saveBytes(buildBancamigaXlsm(tpl, pagos), 'Pago Nomina - ${DateFormat('yyyy-MM-dd').format(fecha)}.xlsm', 'application/vnd.ms-excel.sheet.macroEnabled.12');
    _aviso('Libro del banco listo con el Monto Neto en Bs de cada empleado.');
  }

  Future<void> _recibos(Map<String, dynamic> corrida, List<Map<String, dynamic>> filas, {bool imprimir = false, String? whatsapp, String? telefono, String? nombreArchivo}) async {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final bytes = await buildNominaRecibosPdf(corrida: corrida, filas: filas, company: cp.companyName, rif: cp.companyRif, logoUrl: cp.companyLogoUrl);
    if (!mounted) return;
    if (whatsapp != null) {
      await shareWhatsAppPdf(context, bytes: bytes, filename: 'recibo-nomina-$whatsapp.pdf', message: 'Recibo de pago de nómina · ${corrida['periodo']}', phone: telefono);
    } else if (imprimir) {
      await Printing.layoutPdf(name: 'recibos-nomina.pdf', onLayout: (_) async => bytes);
    } else {
      await saveBytes(bytes, '${nombreArchivo ?? 'recibos-nomina-${corrida['fecha_pago']}'}.pdf', 'application/pdf');
    }
  }

  /// Resumen del pago (una tabla con el monto de cada empleado) para imprimir o guardar en PDF.
  Future<void> _resumen(Map<String, dynamic> corrida, List<Map<String, dynamic>> filas, {bool imprimir = false}) async {
    final cp = Provider.of<CurrencyProvider>(context, listen: false);
    final bytes = await buildNominaResumenPdf(corrida: corrida, filas: filas, company: cp.companyName, rif: cp.companyRif, logoUrl: cp.companyLogoUrl);
    if (!mounted) return;
    if (imprimir) {
      await Printing.layoutPdf(name: 'resumen-nomina.pdf', onLayout: (_) async => bytes);
    } else {
      await saveBytes(bytes, 'resumen-nomina-${corrida['fecha_pago']}.pdf', 'application/pdf');
    }
  }

  Future<void> _run(Future<void> Function() fn) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await fn();
    } catch (e) {
      _aviso(_err(e));
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _guardar() async {
    if (_pagado) {
      _aviso('Este pago ya se marcó como pagado: no se puede modificar.');
      return;
    }
    final c = _corrida();
    if ((c['detalle'] as List).isEmpty) {
      _aviso('Marca al menos un empleado.');
      return;
    }
    if (_vesRate <= 0 || _copRate <= 0) {
      _aviso('Revisa las tasas: deben ser mayores que cero.');
      return;
    }
    // si esta pantalla llevaba rato abierta, puede que alguien más ya haya guardado (o hasta marcado como
    // pagada) esta misma quincena mientras tanto: se revisa justo antes de guardar, no lo que había al abrir.
    try {
      final todas = await SupabaseService.getNominaCorridas();
      final periodo = _periodo.text.trim();
      final match = todas.where((x) => '${x['periodo']}'.trim() == periodo && '${x['periodicidad'] ?? ''}' == _periodicidad).firstOrNull;
      if (match != null) {
        final yaPagado = match['pagado'] == true;
        if (mounted) setState(() {
          _guardadoId = (match['id'] as num?)?.toInt();
          _pagado = yaPagado;
        });
        if (yaPagado) {
          _aviso('Esta quincena ya se marcó como pagada (pago N° ${'${match['id']}'.padLeft(4, '0')}): alguien se te adelantó. No se puede modificar.');
          return;
        }
      }
    } catch (_) {}
    await _run(() async {
      final id = await SupabaseService.saveNominaCorrida(c);
      final p = await SharedPreferences.getInstance();
      await p.setDouble('nomina_bs_pct', _bsPct);
      if (_banco != null) await p.setInt('nomina_banco_pago', _banco!);
      await _clearDraft();
      if (mounted) setState(() => _guardadoId = id);
      _aviso('Pago guardado (N° ${'$id'.padLeft(4, '0')}). Ya puedes bajar el archivo del banco y los recibos.');
    });
  }

  Future<void> _marcarPagado() async {
    if (_guardadoId == null || _pagado) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('¿Marcar este pago como pagado?'),
        content: const Text('Quedará congelado: ya no se podrá editar ni volver a guardar encima. Pasa a la contabilidad como un gasto de nómina en la próxima sincronización.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Marcar como pagado')),
        ],
      ),
    );
    if (ok != true) return;
    await _run(() async {
      await SupabaseService.markNominaCorridaPagada(_guardadoId!);
      if (mounted) setState(() {
        _pagado = true;
        _pagadoAt = DateTime.now();
      });
      _aviso('Pago marcado como pagado. Ya no se puede editar.');
    });
  }

  Future<void> _historial() async {
    await showDialog<void>(context: context, builder: (_) => _HistorialPagos(onAbrir: (c) => _verGuardado(c)));
  }

  Future<void> _buscarEmpleado() async {
    final empleados = [for (final f in _filas) f.emp];
    await showDialog<void>(context: context, builder: (_) => _HistorialEmpleado(empleados: empleados, onAbrir: (c) => _verGuardado(c)));
  }

  Future<void> _verGuardado(Map<String, dynamic> c) async {
    final det = [for (final e in (c['detalle'] as List)) Map<String, dynamic>.from(e as Map)];
    final fecha = DateTime.tryParse('${c['fecha_pago']}') ?? DateTime.now();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Pago N° ${'${c['id']}'.padLeft(4, '0')} · ${c['periodo']}'),
        content: SizedBox(
          width: 460,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${DateFormat('dd/MM/yyyy').format(fecha)} · ${det.length} empleados · tasa Bs ${_f2.format(_d(c['tasa_ves']))} · pesos ${_f0.format(_d(c['tasa_cop']))}'),
            const SizedBox(height: 4),
            Text('Bs ${_f2.format(_d(c['total_bs']))}   ·   USD ${_f2.format(_d(c['total_usd']))}   ·   COP ${_f0.format(_d(c['total_cop']))}', style: const TextStyle(fontWeight: FontWeight.w800)),
            const SizedBox(height: 14),
            Wrap(spacing: 8, runSpacing: 8, children: [
              OutlinedButton.icon(onPressed: () => _run(() => _descargarTxt(det, fecha)), icon: const Icon(Icons.description_outlined, size: 18), label: const Text('Archivo del banco (.txt)')),
              OutlinedButton.icon(onPressed: () => _run(() => _descargarLibro(det, fecha)), icon: const Icon(Icons.grid_on_outlined, size: 18), label: const Text('Libro del banco (.xlsm)')),
              OutlinedButton.icon(onPressed: () => _run(() => _recibos(c, det, imprimir: true)), icon: const Icon(Icons.print_outlined, size: 18), label: const Text('Imprimir recibos')),
              OutlinedButton.icon(onPressed: () => _run(() => _recibos(c, det)), icon: const Icon(Icons.picture_as_pdf_outlined, size: 18), label: const Text('Recibos en PDF')),
            ]),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cerrar'))],
      ),
    );
  }

  Future<void> _elegirFecha() async {
    final d = await showDatePicker(context: context, initialDate: _fecha, firstDate: DateTime(2024), lastDate: DateTime.now().add(const Duration(days: 365)), locale: const Locale('es'));
    if (d != null) setState(() => _fecha = d);
  }

  // ───────────── pantalla ─────────────

  InputDecoration _dec(String l, {String? helper, String? suffix, Widget? suffixIcon}) => InputDecoration(
        labelText: l,
        helperText: helper,
        helperMaxLines: 2,
        suffixText: suffix,
        suffixIcon: suffixIcon,
        isDense: true,
        floatingLabelBehavior: FloatingLabelBehavior.always,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        border: const OutlineInputBorder(),
      );

  /// Título de cada bloque, numerado, para que se lea en orden.
  Widget _seccion(String n, String titulo, {String? sub}) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 22, 2, 10),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        CircleAvatar(radius: 12, backgroundColor: cs.primary, child: Text(n, style: TextStyle(color: cs.onPrimary, fontSize: 12.5, fontWeight: FontWeight.w900))),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(titulo, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            if (sub != null) Padding(padding: const EdgeInsets.only(top: 2), child: Text(sub, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant))),
          ]),
        ),
      ]),
    );
  }

  /// Recuadro con un monto: arriba qué es, abajo cuánto.
  Widget _tile(String etiqueta, String valor, Color c, {bool grande = false}) => Container(
        padding: EdgeInsets.symmetric(horizontal: 12, vertical: grande ? 12 : 9),
        decoration: BoxDecoration(color: c.withAlpha(24), borderRadius: BorderRadius.circular(12), border: Border.all(color: c.withAlpha(70))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(etiqueta, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: c)),
          const SizedBox(height: 2),
          FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(valor, style: TextStyle(fontSize: grande ? 18 : 16, fontWeight: FontWeight.w900, color: c))),
        ]),
      );

  /// Opción de tasa: toda la tarjeta es tocable y muestra el valor a la vista.
  /// Campo compacto para escribir la tasa a mano, metido dentro de la misma tarjeta «Escribir otra»
  /// (en vez de ocupar una línea aparte debajo de las tres opciones). Con autoguardado, igual que los demás campos.
  Widget _campoTasaManual() => TextField(
        controller: _vesManual,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: [ThousandsInputFormatter()],
        onChanged: (_) => setState(() => _flashKey('tasaManual')),
        textAlign: TextAlign.right,
        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900),
        decoration: _marks.decorate('tasaManual', const InputDecoration(isDense: true, contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 10), border: OutlineInputBorder())),
      );

  Widget _opcionTasa(String clave, String titulo, double valor, {String? nota, Widget? campoManual}) {
    final cs = Theme.of(context).colorScheme;
    final sel = _fuente == clave;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: campoManual != null ? null : () => setState(() => _fuente = clave),
      child: Container(
        constraints: const BoxConstraints(minHeight: 58),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: sel ? cs.primaryContainer.withAlpha(150) : null,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: sel ? cs.primary : cs.outlineVariant, width: sel ? 1.8 : 1),
        ),
        child: Row(children: [
          InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: () => setState(() => _fuente = clave),
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Icon(sel ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded, size: 20, color: sel ? cs.primary : cs.onSurfaceVariant),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: GestureDetector(
              onTap: campoManual != null ? () => setState(() => _fuente = clave) : null,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(titulo, style: const TextStyle(fontWeight: FontWeight.w800)),
                if (nota != null) Text(nota, style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
              ]),
            ),
          ),
          if (campoManual != null && sel) SizedBox(width: 128, child: campoManual),
          if (valor > 0) Text(_f2.format(valor), style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900, color: sel ? cs.primary : null)),
        ]),
      ),
    );
  }


  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('No se pudo cargar el pago de nómina.\n$_error', textAlign: TextAlign.center),
          const SizedBox(height: 8),
          OutlinedButton(onPressed: _cargar, child: const Text('Reintentar')),
        ]),
      );
    }
    final det = _incluidos;
    double s(String k) => det.fold<double>(0, (a, e) => a + _d(e[k]));
    final totBs = s('bs');
    final banco = _cuentas.where((c) => (c['id'] as num).toInt() == _banco).firstOrNull;
    final saldoBanco = banco == null ? null : _d(banco['balance']);
    final faltaBanco = saldoBanco != null && totBs > saldoBanco + 0.004;
    final sinDatosBanco = [for (final e in det) if (_d(e['bs']) > 0 && validarBancoPago(BancoPago(tipoDoc: '${e['tipo_doc']}', documento: '${e['documento']}', cuenta: '${e['cuenta']}', nombre: '${e['nombre']}', monto: _d(e['bs']))) != null) '${e['nombre']}'];

    return LayoutBuilder(builder: (context, box) {
      final ancho = box.maxWidth;
      final angosto = ancho < 680;
      const gap = 12.0;

      /// Campos en fila cuando hay espacio; uno debajo del otro cuando no (nunca montados).
      Widget fila2(Widget a, Widget b, [Widget? c]) {
        final hijos = [a, b, if (c != null) c];
        if (angosto) return Column(children: [for (var i = 0; i < hijos.length; i++) ...[if (i > 0) const SizedBox(height: gap), hijos[i]]]);
        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [for (var i = 0; i < hijos.length; i++) ...[if (i > 0) const SizedBox(width: gap), Expanded(child: hijos[i])]]);
      }

      final periodo = Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Builder(builder: (_) {
              final lista = _periodos();
              if (!lista.contains(_periodo.text)) lista.insert(0, _periodo.text);
              return DropdownButtonFormField<String>(
                key: ValueKey('periodo$_periodicidad${_periodo.text}'),
                initialValue: _periodo.text,
                isExpanded: true,
                decoration: _dec('Periodo que se paga', helper: 'Viene el periodo en curso; elige otro de la lista si pagas uno atrasado'),
                items: [for (final p in lista) DropdownMenuItem(value: p, child: Text(p, overflow: TextOverflow.ellipsis))],
                onChanged: (v) {
                  setState(() => _periodo.text = v ?? _periodo.text);
                  _cambiarPeriodo();
                },
              );
            }),
            const SizedBox(height: gap),
            fila2(
              DropdownButtonFormField<String>(
                initialValue: _periodicidad,
                isExpanded: true,
                decoration: _dec('Cómo se paga'),
                items: const [DropdownMenuItem(value: 'quincenal', child: Text('Quincenal')), DropdownMenuItem(value: 'mensual', child: Text('Mensual')), DropdownMenuItem(value: 'semanal', child: Text('Semanal'))],
                onChanged: (v) {
                  setState(() {
                    _periodicidad = v ?? 'quincenal';
                    _periodo.text = _periodoSugerido();
                  });
                  _cambiarPeriodo();
                },
              ),
              InkWell(
                onTap: _elegirFecha,
                child: InputDecorator(decoration: _dec('Fecha de pago', suffixIcon: const Icon(Icons.event_rounded, size: 20)), child: Text(DateFormat('dd/MM/yyyy').format(_fecha), style: const TextStyle(fontSize: 16))),
              ),
              TextField(controller: _bsPctCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), onChanged: (_) => setState(() {}), decoration: _dec('Porcentaje en bolívares', suffix: '%', helper: 'Para quienes no tienen un reparto fijo en su ficha')),
            ),
          ]),
        ),
      );

      final tasas = Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Tasa del dólar para los bolívares', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: cs.onSurfaceVariant)),
            const SizedBox(height: 8),
            if (angosto)
              Column(children: [
                _opcionTasa('binance', 'Binance ahora', _d(_tasas['binance']), nota: _tasas['binance_at'] == null ? null : 'a las ${DateFormat('hh:mm a').format(DateTime.parse('${_tasas['binance_at']}').toLocal())}'),
                const SizedBox(height: 8),
                _opcionTasa('dia', 'Tasa del día', _d(_tasas['ves_dia']), nota: 'la de la empresa'),
                const SizedBox(height: 8),
                _opcionTasa('manual', 'Escribir otra', 0, campoManual: _campoTasaManual()),
              ])
            else
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: _opcionTasa('binance', 'Binance ahora', _d(_tasas['binance']), nota: _tasas['binance_at'] == null ? null : 'a las ${DateFormat('hh:mm a').format(DateTime.parse('${_tasas['binance_at']}').toLocal())}')),
                const SizedBox(width: gap),
                Expanded(child: _opcionTasa('dia', 'Tasa del día', _d(_tasas['ves_dia']), nota: 'la de la empresa')),
                const SizedBox(width: gap),
                Expanded(child: _opcionTasa('manual', 'Escribir otra', 0, campoManual: _campoTasaManual())),
              ]),
            const SizedBox(height: 8),
            Text(
              _fuente == 'binance'
                  ? 'Último precio de Binance P2P (USDT/Bs).'
                  : _fuente == 'dia'
                      ? '${_tasas['ves_dia_fuente'] ?? 'Tasa configurada por la empresa'}.'
                      : 'Escribe la tasa que quieres usar.',
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 18),
            fila2(
              TextField(controller: _copCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), inputFormatters: [ThousandsInputFormatter()], onChanged: (_) => setState(() {}), decoration: _dec('Tasa de pesos por dólar', helper: 'Se puede cambiar')),
              DropdownButtonFormField<int>(
                key: ValueKey('banco$_banco'),
                initialValue: _banco,
                isExpanded: true,
                decoration: _dec('Cuenta de donde sale el pago', helper: _cuentas.isEmpty ? 'No hay cuentas en Bs (créalas en Bancos)' : null),
                items: [for (final c in _cuentas) DropdownMenuItem(value: (c['id'] as num).toInt(), child: Text('${c['label']} · Bs ${_f2.format(_d(c['balance']))}', overflow: TextOverflow.ellipsis))],
                onChanged: (v) => setState(() => _banco = v),
              ),
            ),
            const SizedBox(height: 6),
            Align(alignment: Alignment.centerLeft, child: TextButton.icon(onPressed: _recalcularSueldos, icon: const Icon(Icons.refresh_rounded, size: 18), label: const Text('Volver a calcular los sueldos'))),
          ]),
        ),
      );

      Widget empleado(_Fila f) {
        final r = _calc(f);
        final c = _cedula('${f.emp['cedula']}');
        final inval = r.bs > 0 && validarBancoPago(BancoPago(tipoDoc: c.tipo, documento: c.numero, cuenta: '${f.emp['cuenta'] ?? ''}'.replaceAll(RegExp(r'\D'), ''), nombre: '${f.emp['nombre']}', monto: r.bs)) != null;
        final neto = TextField(controller: f.neto, enabled: f.incluir, keyboardType: const TextInputType.numberWithOptions(decimal: true), inputFormatters: [ThousandsInputFormatter()], onChanged: (_) => setState(() => _flash(f.id, 'neto')), decoration: _marks.decorate('neto${f.id}', _dec('Sueldo neto (USD)', suffix: 'USD')));
        final horasField = TextField(
          controller: f.horas,
          enabled: f.incluir,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [ThousandsInputFormatter()],
          onChanged: (_) => setState(() => _flash(f.id, 'horas')),
          decoration: _marks.decorate('horas${f.id}', _dec('Horas extras', suffix: 'h', helper: '${(_horasPendientes[f.id] ?? 0) > 0 ? '${_f2.format(_horasPendientes[f.id])} h apuntadas en el conteo · ' : ''}${_horaUsd > 0 ? 'A \$${_f2.format(_horaUsd)} por hora' : 'Define el valor de la hora en Parámetros'}')),
        );
        final extrasTile = _tile('Horas extras', '\$${_f2.format(_extras(f))}', Colors.deepOrange.shade700);
        final feriadosField = TextField(
          controller: f.feriados,
          enabled: f.incluir,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [ThousandsInputFormatter()],
          onChanged: (_) => setState(() => _flash(f.id, 'feriados')),
          decoration: _marks.decorate('feriados${f.id}', _dec('Feriados trabajados', suffix: 'días', helper: 'Pago ${_feriadoDoble ? 'doble' : 'simple'}: \$${_f2.format(_valorDiaFeriado(f.emp) * (_feriadoDoble ? 2 : 1))} por día (${_f2.format(_feriadoBasePct).replaceAll(',00', '')} % del sueldo mensual)')),
        );
        final diaExtraField = TextField(
          controller: f.diaExtraHoras,
          enabled: f.incluir,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [ThousandsInputFormatter()],
          onChanged: (_) => setState(() => _flash(f.id, 'diaExtra')),
          decoration: _marks.decorate('diaExtra${f.id}', _dec('Día extra x hora', suffix: 'h', helper: 'A \$${_f2.format(_valorHoraNormal(f.emp))} por hora + 50 % de recargo (sueldo ÷ ${_f2.format(_diasMes).replaceAll(',00', '')} días ÷ ${_f2.format(_diaExtraJornada).replaceAll(',00', '')} h)')),
        );
        final diaExtraTile = _tile('Día extra', '\$${_f2.format(_diaExtraUsd(f))}', Colors.deepOrange.shade700);
        final faltasField = TextField(
          controller: f.faltas,
          enabled: f.incluir,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [ThousandsInputFormatter()],
          onChanged: (_) => setState(() => _flash(f.id, 'faltas')),
          decoration: _marks.decorate('faltas${f.id}', _dec('Días no trabajados', suffix: 'días', helper: 'Se descuentan \$${_f2.format(_valorDiaFeriado(f.emp))} por día (${_f2.format(_feriadoBasePct).replaceAll(',00', '')} % del sueldo mensual), solo de lo que se paga en bolívares')),
        );
        final otroDescField = TextField(
          controller: f.otroDesc,
          enabled: f.incluir,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [ThousandsInputFormatter()],
          onChanged: (_) => setState(() => _flash(f.id, 'otroDesc')),
          decoration: _marks.decorate('otroDesc${f.id}', _dec('Otros descuentos (USD)', suffix: 'USD')),
        );
        final descTile = _tile('Descuentos', '-\$${_f2.format(r.descuentoUsd)}', Colors.red.shade700);
        final feriadoTile = _tile('Feriados', '\$${_f2.format(_feriadoUsd(f))}', Colors.deepOrange.shade700);
        final pct = TextFormField(
          key: ValueKey('pct${f.id}-${f.bsPct ?? _bsPct}'),
          initialValue: formatNumberForInput(f.bsPct ?? _bsPct),
          enabled: f.incluir,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          onChanged: (v) => setState(() => f.bsPct = parseFormattedNumber(v)),
          decoration: _dec('En bolívares', suffix: '%'),
        );
        final resto = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(padding: const EdgeInsets.only(bottom: 6), child: Text('Lo que no va en bolívares se paga en', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant))),
          SegmentedButton<RestoModo>(
            showSelectedIcon: false,
            expandedInsets: EdgeInsets.zero,
            segments: const [ButtonSegment(value: RestoModo.usd, label: Text('Dólares')), ButtonSegment(value: RestoModo.cop, label: Text('Pesos')), ButtonSegment(value: RestoModo.mixto, label: Text('Mixto'))],
            selected: {f.modo},
            onSelectionChanged: f.incluir ? (v) => setState(() => f.modo = v.first) : null,
          ),
          if (f.modo == RestoModo.mixto) ...[
            const SizedBox(height: gap),
            SegmentedButton<bool>(
              showSelectedIcon: false,
              expandedInsets: EdgeInsets.zero,
              segments: const [ButtonSegment(value: false, label: Text('Pesos por porcentaje')), ButtonSegment(value: true, label: Text('Pesos por monto'))],
              selected: {f.porMonto},
              onSelectionChanged: f.incluir
                  ? (v) => setState(() {
                        // al cambiar de forma, se conserva lo que ya estaba calculado
                        if (v.first) f.copMonto.text = formatNumberForInput(_calc(f).cop);
                        f.porMonto = v.first;
                      })
                  : null,
            ),
            const SizedBox(height: gap),
            if (f.porMonto)
              TextField(controller: f.copMonto, enabled: f.incluir, keyboardType: const TextInputType.numberWithOptions(decimal: true), inputFormatters: [ThousandsInputFormatter()], onChanged: (_) => setState(() => _flash(f.id, 'copMonto')), decoration: _marks.decorate('copMonto${f.id}', _dec('Pesos a entregar (COP)', suffix: 'COP', helper: 'Lo que sobre se paga en dólares')))
            else
              TextField(controller: f.copPct, enabled: f.incluir, keyboardType: const TextInputType.numberWithOptions(decimal: true), onChanged: (_) => setState(() => _flash(f.id, 'copPct')), decoration: _marks.decorate('copPct${f.id}', _dec('Parte del resto que va en pesos', suffix: '%', helper: 'Lo que sobre se paga en dólares'))),
          ],
        ]);
        final montos = Wrap(spacing: 10, runSpacing: 10, children: [
          SizedBox(width: angosto ? (ancho - 32 - 40 - 10) / 2 : 190, child: _tile('Bolívares', 'Bs ${_f2.format(r.bs)}', cs.primary, grande: true)),
          if (r.usd > 0.004) SizedBox(width: angosto ? (ancho - 32 - 40 - 10) / 2 : 160, child: _tile('Dólares', '\$${_f2.format(r.usd)}', Colors.green.shade700, grande: true)),
          if (r.cop > 0) SizedBox(width: angosto ? (ancho - 32 - 40 - 10) / 2 : 190, child: _tile('Pesos', 'COP ${_f0.format(r.cop)}', Colors.blue.shade700, grande: true)),
        ]);
        return Card(
          margin: const EdgeInsets.only(bottom: 12),
          color: f.incluir ? null : cs.surfaceContainerHighest.withAlpha(110),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 14, 14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Checkbox(value: f.incluir, onChanged: (v) => setState(() => f.incluir = v ?? true)),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${f.emp['nombre']}', style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800)),
                    if (f.tieneEsquema) Text('Reparto fijo de su ficha', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: cs.primary)),
                    Text([if ('${f.emp['cargo'] ?? ''}'.isNotEmpty) '${f.emp['cargo']}', if ('${f.emp['cedula'] ?? ''}'.isNotEmpty) 'C.I. ${f.emp['cedula']}'].join(' · '), style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                  ]),
                ),
                if (inval) Tooltip(message: 'Falta o está mal la cédula o la cuenta de 20 dígitos: el banco no aceptaría el pago en Bs.', child: Icon(Icons.warning_amber_rounded, color: cs.error)),
                IconButton(
                  tooltip: 'Ver e imprimir su recibo',
                  icon: const Icon(Icons.print_outlined),
                  onPressed: !f.incluir
                      ? null
                      : () {
                          final cp = Provider.of<CurrencyProvider>(context, listen: false);
                          final corrida = _corrida();
                          final detalle = _detalle(f);
                          Navigator.push(context, MaterialPageRoute(
                            builder: (_) => NominaReciboPreviewScreen(
                              title: 'Recibo · ${f.emp['nombre']}',
                              filename: 'recibo-${f.emp['nombre']}',
                              telefono: '${f.emp['telefono'] ?? ''}',
                              pdf: () => buildNominaRecibosPdf(corrida: corrida, filas: [detalle], company: cp.companyName, rif: cp.companyRif, logoUrl: cp.companyLogoUrl),
                            ),
                          ));
                        },
                ),
                IconButton(
                  tooltip: 'Enviar su recibo por WhatsApp',
                  icon: const Icon(Icons.chat_outlined),
                  onPressed: !f.incluir ? null : () => _run(() => _recibos(_corrida(), [_detalle(f)], whatsapp: '${f.id}', telefono: '${f.emp['telefono'] ?? ''}')),
                ),
              ]),
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  const SizedBox(height: 4),
                  fila2(neto, pct),
                  const SizedBox(height: gap),
                  fila2(horasField, extrasTile),
                  const SizedBox(height: gap),
                  fila2(feriadosField, feriadoTile),
                  const SizedBox(height: gap),
                  fila2(diaExtraField, diaExtraTile),
                  const SizedBox(height: gap),
                  fila2(faltasField, descTile),
                  const SizedBox(height: gap),
                  otroDescField,
                  if (r.descuentoExcede)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text('El descuento (\$${_f2.format(_descuentoPedido(f))}) es mayor que lo que se paga en bolívares: solo se descuenta hasta \$${_f2.format(r.descuentoUsd)}. Sube el % en bolívares de este empleado.',
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: cs.error)),
                    ),
                  if (_extras(f) > 0 || _feriadoUsd(f) > 0 || _diaExtraUsd(f) > 0 || r.descuentoUsd > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text('Total a pagar: \$${_f2.format(r.netoUsd)}  (sueldo \$${_f2.format(parseFormattedNumber(f.neto.text) ?? 0)}${_extras(f) > 0 ? ' + horas extras \$${_f2.format(_extras(f))}' : ''}${_feriadoUsd(f) > 0 ? ' + feriados \$${_f2.format(_feriadoUsd(f))}' : ''}${_diaExtraUsd(f) > 0 ? ' + día extra \$${_f2.format(_diaExtraUsd(f))}' : ''}${r.descuentoUsd > 0 ? ' − descuentos \$${_f2.format(r.descuentoUsd)}' : ''})', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: cs.primary)),
                    ),
                  const SizedBox(height: 14),
                  resto,
                  const SizedBox(height: 14),
                  montos,
                ]),
              ),
            ]),
          ),
        );
      }

      Widget boton(IconData i, String t, VoidCallback? f, {bool lleno = false}) => lleno
          ? FilledButton.icon(onPressed: f, icon: Icon(i, size: 19), label: Text(t), style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)))
          : OutlinedButton.icon(onPressed: f, icon: Icon(i, size: 18), label: Text(t, overflow: TextOverflow.ellipsis), style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(46)));
      final sinEmp = _busy || det.isEmpty;
      final btnTxt = boton(Icons.description_outlined, angosto ? 'Archivo .txt' : 'Archivo del banco (.txt)', sinEmp ? null : () => _run(() => _descargarTxt(det, _fecha)));
      final btnXlsm = boton(Icons.grid_on_outlined, angosto ? 'Libro .xlsm' : 'Libro del banco (.xlsm)', sinEmp ? null : () => _run(() => _descargarLibro(det, _fecha)));
      final btnImp = boton(Icons.print_outlined, 'Imprimir recibos', sinEmp ? null : () => _run(() => _recibos(_corrida(id: _guardadoId), det, imprimir: true)));
      final btnPdf = boton(Icons.picture_as_pdf_outlined, 'Recibos en PDF', sinEmp ? null : () => _run(() => _recibos(_corrida(id: _guardadoId), det)));
      final btnResumenImp = boton(Icons.print_outlined, 'Imprimir resumen', sinEmp ? null : () => _run(() => _resumen(_corrida(id: _guardadoId), det, imprimir: true)));
      final btnResumenPdf = boton(Icons.summarize_outlined, 'Resumen en PDF', sinEmp ? null : () => _run(() => _resumen(_corrida(id: _guardadoId), det)));

      final resumen = Card(
        margin: EdgeInsets.zero,
        color: cs.primaryContainer.withAlpha(80),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('${det.length} ${det.length == 1 ? 'empleado' : 'empleados'} en este pago', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
            const SizedBox(height: 10),
            LayoutBuilder(builder: (_, b) {
              final w = (b.maxWidth - 10) / 2;
              return Wrap(spacing: 10, runSpacing: 10, children: [
                SizedBox(width: w, child: _tile('Sueldo neto', '\$${_f2.format(s('neto_usd'))}', cs.onSurface)),
                SizedBox(width: w, child: _tile('Bolívares', 'Bs ${_f2.format(totBs)}', cs.primary)),
                SizedBox(width: w, child: _tile('Dólares', '\$${_f2.format(s('usd'))}', Colors.green.shade700)),
                SizedBox(width: w, child: _tile('Pesos', 'COP ${_f0.format(s('cop'))}', Colors.blue.shade700)),
              ]);
            }),
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text('Efectivo disponible en Caja: \$${_f2.format(_caja['USD'] ?? 0)} · COP ${_f0.format(_caja['COP'] ?? 0)}', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant, fontWeight: FontWeight.w700)),
            ),
            if (s('usd') > (_caja['USD'] ?? 0) + 0.004)
              Padding(padding: const EdgeInsets.only(top: 6), child: Text('No alcanzan los dólares de la Caja: faltan \$${_f2.format(s('usd') - (_caja['USD'] ?? 0))}. Pasa parte a pesos o a bolívares.', style: TextStyle(color: cs.error, fontWeight: FontWeight.w700, fontSize: 12.5))),
            if (s('cop') > (_caja['COP'] ?? 0) + 0.5)
              Padding(padding: const EdgeInsets.only(top: 6), child: Text('No alcanzan los pesos de la Caja: faltan COP ${_f0.format(s('cop') - (_caja['COP'] ?? 0))}. Pasa parte a dólares.', style: TextStyle(color: cs.error, fontWeight: FontWeight.w700, fontSize: 12.5))),
            if (faltaBanco)
              Padding(padding: const EdgeInsets.only(top: 10), child: Text('Ojo: ${banco!['label']} tiene Bs ${_f2.format(saldoBanco)} y este pago pide Bs ${_f2.format(totBs)}.', style: TextStyle(color: cs.error, fontWeight: FontWeight.w700, fontSize: 12.5))),
            if (sinDatosBanco.isNotEmpty)
              Padding(padding: const EdgeInsets.only(top: 10), child: Text('Sin cédula o cuenta válida: ${sinDatosBanco.join(', ')}. Complétalos en Empleados para generar el archivo del banco.', style: TextStyle(color: cs.error, fontSize: 12.5))),
            const SizedBox(height: 14),
            if (_pagado)
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: Colors.green.shade50, borderRadius: BorderRadius.circular(8), border: Border.all(color: Colors.green.shade200)),
                child: Row(children: [
                  Icon(Icons.lock_rounded, size: 18, color: Colors.green.shade800),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Pago N° ${'$_guardadoId'.padLeft(4, '0')} marcado como pagado${_pagadoAt != null ? ' el ${DateFormat('dd/MM/yyyy').format(_pagadoAt!)}' : ''}. Ya no se puede editar.',
                      style: TextStyle(fontWeight: FontWeight.w700, color: Colors.green.shade900, fontSize: 12.5),
                    ),
                  ),
                ]),
              )
            else ...[
              boton(Icons.save_outlined, _guardadoId == null ? 'Guardar el pago' : 'Guardado N° ${'$_guardadoId'.padLeft(4, '0')}', _busy ? null : _guardar, lleno: true),
              if (_guardadoId != null) ...[
                const SizedBox(height: 8),
                boton(Icons.lock_outline_rounded, 'Marcar como pagado', _busy ? null : _marcarPagado, lleno: true),
              ],
            ],
          ]),
        ),
      );

      final archivos = Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [Expanded(child: btnTxt), const SizedBox(width: gap), Expanded(child: btnXlsm)]),
            const SizedBox(height: gap),
            Row(children: [Expanded(child: btnImp), const SizedBox(width: gap), Expanded(child: btnPdf)]),
            const SizedBox(height: gap),
            Row(children: [Expanded(child: btnResumenImp), const SizedBox(width: gap), Expanded(child: btnResumenPdf)]),
            const SizedBox(height: 6),
            Row(children: [
              TextButton.icon(onPressed: _historial, icon: const Icon(Icons.history_rounded, size: 18), label: const Text('Ver pagos anteriores')),
              TextButton.icon(onPressed: _buscarEmpleado, icon: const Icon(Icons.person_search_rounded, size: 18), label: const Text('Buscar empleado')),
            ]),
          ]),
        ),
      );

      return Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1000),
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
            // el periodo nunca se bloquea: aunque esta quincena ya esté pagada, siempre se puede elegir otra
            // (por ejemplo la siguiente) desde aquí mismo.
            _seccion('1', 'Periodo y fecha', sub: 'Qué quincena o mes se paga y cuánto va en bolívares.'),
            periodo,
            AbsorbPointer(
              absorbing: _pagado,
              child: Opacity(
                opacity: _pagado ? 0.6 : 1,
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _seccion('2', 'Tasas y cuenta', sub: 'Con estas tasas se calculan los bolívares y los pesos.'),
            tasas,
            _seccion('3', 'Empleados', sub: 'Marca a quién se le paga y ajusta el sueldo de cada uno si hace falta.'),
            if (_filas.isNotEmpty)
              Card(
                margin: const EdgeInsets.only(bottom: 12),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Text('Lo que no va en bolívares: para todos a la vez', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: cs.onSurfaceVariant)),
                    const SizedBox(height: 8),
                    SegmentedButton<RestoModo>(
                      showSelectedIcon: false,
                      expandedInsets: EdgeInsets.zero,
                      segments: const [ButtonSegment(value: RestoModo.usd, label: Text('Dólares')), ButtonSegment(value: RestoModo.cop, label: Text('Pesos')), ButtonSegment(value: RestoModo.mixto, label: Text('Mixto'))],
                      selected: {_modoTodos},
                      onSelectionChanged: (v) => setState(() => _modoTodos = v.first),
                    ),
                    if (_modoTodos == RestoModo.mixto) ...[
                      const SizedBox(height: gap),
                      TextField(controller: _copPctTodos, keyboardType: const TextInputType.numberWithOptions(decimal: true), onChanged: (_) => setState(() {}), decoration: _dec('Parte del resto que va en pesos', suffix: '%')),
                    ],
                    const SizedBox(height: gap),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: FilledButton.tonalIcon(
                        onPressed: () => setState(() {
                          for (final f in _filas.where((x) => x.incluir)) {
                            f.modo = _modoTodos;
                            f.porMonto = false;
                            f.copPct.text = _copPctTodos.text;
                          }
                        }),
                        icon: const Icon(Icons.done_all_rounded, size: 18),
                        label: const Text('Aplicar a los marcados'),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text('Después puedes cambiar a cada empleado según lo que prefiera o lo que haya en caja.', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                  ]),
                ),
              ),
            if (_filas.isEmpty)
              const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('No hay empleados activos. Agrégalos en la pestaña Empleados, con su cédula y su cuenta de 20 dígitos.', textAlign: TextAlign.center)))
            else
              for (final f in _filas) empleado(f),
            TextField(controller: _nota, decoration: _dec('Nota del pago (opcional)')),
                ]),
              ),
            ),
            _seccion('4', 'Resumen y archivos', sub: 'Guarda el pago y baja el archivo para el banco y los recibos.'),
            resumen,
            const SizedBox(height: 12),
            archivos,
          ]),
        ),
      );
    });
  }
}

/// Pagos de nómina ya guardados: se pueden abrir para volver a bajar el archivo del banco o reimprimir los recibos.
class _HistorialPagos extends StatefulWidget {
  const _HistorialPagos({required this.onAbrir});
  final Future<void> Function(Map<String, dynamic> corrida) onAbrir;
  @override
  State<_HistorialPagos> createState() => _HistorialPagosState();
}

class _HistorialPagosState extends State<_HistorialPagos> {
  List<Map<String, dynamic>>? _rows;
  String? _error;
  final _buscar = TextEditingController();

  @override
  void initState() {
    super.initState();
    SupabaseService.getNominaCorridas().then((r) {
      if (mounted) setState(() => _rows = r);
    }).catchError((e) {
      if (mounted) setState(() => _error = _err(e));
    });
  }

  @override
  void dispose() {
    _buscar.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final q = _buscar.text.trim().toLowerCase();
    final filtrados = _rows == null ? null : [for (final c in _rows!) if (q.isEmpty || '${c['periodo']}'.toLowerCase().contains(q)) c];
    return AlertDialog(
      title: const Text('Pagos de nómina anteriores'),
      content: SizedBox(
        width: 520,
        height: 420,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TextField(
            controller: _buscar,
            decoration: const InputDecoration(labelText: 'Buscar quincena', isDense: true, border: OutlineInputBorder(), prefixIcon: Icon(Icons.search_rounded, size: 20)),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: _error != null
            ? Text(_error!)
            : filtrados == null
                ? const Center(child: CircularProgressIndicator())
                : filtrados.isEmpty
                    ? Center(child: Text(_rows!.isEmpty ? 'Todavía no hay pagos guardados.' : 'No hay quincenas que coincidan.'))
                    : ListView(children: [
                        for (final c in filtrados)
                          ListTile(
                            dense: true,
                            title: Row(children: [
                              Text('${c['periodo']}', style: const TextStyle(fontWeight: FontWeight.w800)),
                              if (c['pagado'] == true) ...[
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                  decoration: BoxDecoration(color: Colors.green.shade100, borderRadius: BorderRadius.circular(4)),
                                  child: Text('PAGADO', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: Colors.green.shade800)),
                                ),
                              ],
                            ]),
                            subtitle: Text('${DateFormat('dd/MM/yyyy').format(DateTime.parse('${c['fecha_pago']}'))} · ${c['n_empleados']} empleados · Bs ${_f2.format(_d(c['total_bs']))} · USD ${_f2.format(_d(c['total_usd']))} · COP ${_f0.format(_d(c['total_cop']))}'),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: () async {
                              try {
                                final full = await SupabaseService.getNominaCorrida((c['id'] as num).toInt());
                                if (context.mounted) Navigator.pop(context);
                                await widget.onAbrir(full);
                              } catch (e) {
                                if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
                              }
                            },
                          ),
                      ]),
          ),
        ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cerrar'))],
    );
  }
}

/// Buscador de empleados: elige uno y ve todas las quincenas en las que aparece (pagadas o no) con su propio
/// renglón del detalle, y el historial de sus horas extras (pendientes y ya pagadas, de cualquier quincena).
class _HistorialEmpleado extends StatefulWidget {
  const _HistorialEmpleado({required this.empleados, required this.onAbrir});
  final List<Map<String, dynamic>> empleados;
  final Future<void> Function(Map<String, dynamic> corrida) onAbrir;
  @override
  State<_HistorialEmpleado> createState() => _HistorialEmpleadoState();
}

class _HistorialEmpleadoState extends State<_HistorialEmpleado> {
  int? _empId;
  List<Map<String, dynamic>>? _corridas;
  List<Map<String, dynamic>>? _horas;
  String? _error;
  bool _cargando = false;

  Future<void> _elegir(int id) async {
    setState(() {
      _empId = id;
      _cargando = true;
      _error = null;
    });
    try {
      final r = await Future.wait([SupabaseService.getNominaCorridasDeEmpleado(id), SupabaseService.getNominaHorasExtras(empleadoId: id, todo: true)]);
      if (mounted) setState(() {
        _corridas = r[0];
        _horas = r[1];
        _cargando = false;
      });
    } catch (e) {
      if (mounted) setState(() {
        _error = _err(e);
        _cargando = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final empleados = [...widget.empleados]..sort((a, b) => '${a['nombre']}'.compareTo('${b['nombre']}'));
    return AlertDialog(
      title: const Text('Historial de un empleado'),
      content: SizedBox(
        width: 560,
        height: 460,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          DropdownButtonFormField<int>(
            initialValue: _empId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Empleado', isDense: true, border: OutlineInputBorder()),
            items: [for (final e in empleados) DropdownMenuItem(value: (e['id'] as num).toInt(), child: Text('${e['nombre']}', overflow: TextOverflow.ellipsis))],
            onChanged: (v) {
              if (v != null) _elegir(v);
            },
          ),
          const SizedBox(height: 12),
          if (_empId != null)
            Expanded(
              child: _cargando
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                      ? Text(_error!, style: TextStyle(color: cs.error))
                      : ListView(children: [
                          Text('Quincenas', style: TextStyle(fontWeight: FontWeight.w800, color: cs.onSurfaceVariant)),
                          const SizedBox(height: 4),
                          if ((_corridas ?? []).isEmpty) Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text('No aparece en ningún pago todavía.', style: TextStyle(color: cs.onSurfaceVariant))),
                          for (final c in _corridas ?? <Map<String, dynamic>>[])
                            ListTile(
                              dense: true,
                              title: Row(children: [
                                Text('${c['periodo']}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                  decoration: BoxDecoration(color: c['pagado'] == true ? Colors.green.shade100 : cs.surfaceContainerHighest, borderRadius: BorderRadius.circular(4)),
                                  child: Text(c['pagado'] == true ? 'PAGADO' : 'guardado', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: c['pagado'] == true ? Colors.green.shade800 : cs.onSurfaceVariant)),
                                ),
                              ]),
                              subtitle: Text('Neto \$${_f2.format(_d((c['detalle_empleado'] as Map?)?['neto_usd']))} · ${DateFormat('dd/MM/yyyy').format(DateTime.parse('${c['fecha_pago']}'))}'),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () async {
                                try {
                                  final full = await SupabaseService.getNominaCorrida((c['id'] as num).toInt());
                                  if (context.mounted) Navigator.pop(context);
                                  await widget.onAbrir(full);
                                } catch (e) {
                                  if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
                                }
                              },
                            ),
                          const SizedBox(height: 10),
                          Text('Horas extras', style: TextStyle(fontWeight: FontWeight.w800, color: cs.onSurfaceVariant)),
                          const SizedBox(height: 4),
                          if ((_horas ?? []).isEmpty) Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text('No tiene horas extras apuntadas.', style: TextStyle(color: cs.onSurfaceVariant))),
                          for (final h in _horas ?? <Map<String, dynamic>>[])
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 3),
                              child: Text(
                                '${DateFormat('dd/MM/yyyy').format(DateTime.parse('${h['fecha']}'))} · ${_f2.format(_d(h['horas']))} h'
                                '${h['corrida_id'] == null ? ' · pendiente' : ' · pagada en ${h['periodo'] ?? 'pago #${h['corrida_id']}'}'}',
                                style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                              ),
                            ),
                        ],
                      ),
            ),
        ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cerrar'))],
    );
  }
}
