import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Contabilidad: plan de cuentas, asientos, mayor, balance de comprobación, períodos y conciliación.
/// Todo se calcula en la base de datos; aquí solo se llaman las funciones.
class AccountingService {
  AccountingService._();
  static final _c = Supabase.instance.client;
  static final _iso = DateFormat('yyyy-MM-dd');

  static String? _d(DateTime? d) => d == null ? null : _iso.format(d);
  static List<Map<String, dynamic>> _maps(dynamic r) => [for (final x in (r as List? ?? const [])) Map<String, dynamic>.from(x as Map)];
  static Map<String, dynamic> _map(dynamic r) => Map<String, dynamic>.from(r as Map);

  static Future<Map<String, dynamic>> init() async => _map(await _c.rpc('acct_init'));
  static Future<Map<String, dynamic>> settings() async => _map(await _c.rpc('acct_get_settings'));
  static Future<void> setStartDate(DateTime d) async => _c.rpc('acct_set_start_date', params: {'p_date': _d(d)});
  static Future<Map<String, dynamic>> sync() async => _map(await _c.rpc('acct_sync'));

  static Future<List<Map<String, dynamic>>> accounts() async => _maps(await _c.rpc('acct_get_accounts'));

  static Future<void> saveAccount({int? id, required String code, required String name, required String type, int? parentId, required bool postable, required bool active}) async {
    await _c.rpc('acct_save_account', params: {
      'p_id': id, 'p_code': code, 'p_name': name, 'p_type': type, 'p_parent_id': parentId, 'p_postable': postable, 'p_active': active,
    });
  }

  static Future<Map<String, int>> mappings() async {
    final l = _maps(await _c.rpc('acct_get_mappings'));
    return {for (final m in l) m['key'] as String: (m['account_id'] as num).toInt()};
  }

  static Future<void> setMapping(String key, int account) async => _c.rpc('acct_set_mapping', params: {'p_key': key, 'p_account': account});

  static Future<List<Map<String, dynamic>>> concepts() async => _maps(await _c.rpc('acct_get_concepts'));
  static Future<void> setConceptAccount(int id, int? account) async => _c.rpc('acct_set_concept_account', params: {'p_id': id, 'p_account': account});

  static Future<Map<String, dynamic>> entries({DateTime? from, DateTime? to, String search = '', String kind = '', int limit = 20, int offset = 0, bool asc = false}) async =>
      _map(await _c.rpc('acct_get_entries', params: {'p_from': _d(from), 'p_to': _d(to), 'p_search': search, 'p_kind': kind, 'p_limit': limit, 'p_offset': offset, 'p_asc': asc}));

  static Future<Map<String, dynamic>> mayor(int account, DateTime? from, DateTime? to) async =>
      _map(await _c.rpc('acct_mayor', params: {'p_account': account, 'p_from': _d(from), 'p_to': _d(to)}));

  static Future<List<Map<String, dynamic>>> trial(DateTime? from, DateTime? to) async => _maps(await _c.rpc('acct_trial', params: {'p_from': _d(from), 'p_to': _d(to)}));

  static Future<List<Map<String, dynamic>>> periods() async => _maps(await _c.rpc('acct_get_periods'));
  static Future<void> setPeriod(int year, int month, bool closed) async => _c.rpc('acct_set_period', params: {'p_year': year, 'p_month': month, 'p_closed': closed});

  static Future<int> manualEntry({required DateTime date, required String description, required List<Map<String, dynamic>> lines, String kind = 'manual'}) async {
    final r = await _c.rpc('acct_manual_entry', params: {'p_date': _d(date), 'p_descr': description, 'p_lines': lines, 'p_kind': kind});
    return (r as num).toInt();
  }

  static Future<void> reverse(int id, String reason) async => _c.rpc('acct_reverse_entry', params: {'p_id': id, 'p_reason': reason});

  static Future<List<Map<String, dynamic>>> reconcile() async => _maps(await _c.rpc('acct_reconcile'));

  // Préstamos y cuentas por cobrar no comerciales (socios, personal, consumo interno, anticipos de clientes)
  static Future<Map<String, dynamic>> cxcInternas() async => _map(await _c.rpc('get_cxc_internas'));

  static Future<int> cxcInternaSave({required String kind, required String person, required DateTime date, String? description, required double amount, String? source, String? ref}) async {
    final r = await _c.rpc('cxc_interna_save', params: {
      'p_kind': kind, 'p_person': person, 'p_doc': null, 'p_date': _d(date), 'p_desc': description, 'p_amount': amount, 'p_account': null, 'p_source': source, 'p_ref': ref,
    });
    return (r as num).toInt();
  }

  /// Movimiento de un préstamo. Un pago por caja o banco crea además su ingreso real (con la tasa si entró en otra moneda).
  static Future<void> cxcInternaMov({
    required int id,
    required String kind,
    required double amount,
    required DateTime date,
    String? notes,
    Map<String, dynamic>? dest,
    double? srcAmount,
    double? rate,
    String? receivedBy,
    String? words,
    String? ref,
  }) async {
    final pay = kind == 'pago' && dest != null;
    await _c.rpc('cxc_interna_mov', params: {
      'p_id': id, 'p_kind': kind, 'p_amount': amount, 'p_date': _d(date), 'p_notes': notes,
      'p_dest_kind': pay ? dest['kind'] : null, 'p_currency': dest != null ? (dest['currency'] ?? 'USD') : 'USD', 'p_src_amount': srcAmount, 'p_rate': rate,
      'p_account_key': dest != null ? dest['account_key'] : null, 'p_payment_account_id': dest != null ? dest['payment_account_id'] : null,
      'p_received_by': receivedBy, 'p_words': words, 'p_ref': ref,
    });
  }

  /// Cruce de fin de año con el capital del socio: se aplica a sus préstamos abiertos, del más antiguo al más nuevo.
  static Future<Map<String, dynamic>> cxcInternaCruce({required String person, required double amount, required DateTime date, String? notes}) async =>
      _map(await _c.rpc('cxc_interna_cruce', params: {'p_person': person, 'p_amount': amount, 'p_date': _d(date), 'p_notes': notes}));

  /// Opciones reales de origen del dinero: caja chica (USD y COP) y las cuentas activas de Bancos.
  static Future<List<Map<String, dynamic>>> cxcInternaOrigenes() async => _maps(await _c.rpc('cxc_interna_origenes'));

  /// Crea el préstamo y, si sale de caja chica o de un banco, también su movimiento real (con tasa y equivalente en USD).
  static Future<int> cxcInternaPrestamo({
    required String kind,
    required String person,
    required DateTime date,
    String? description,
    required double amountUsd,
    required Map<String, dynamic> origin,
    double? srcAmount,
    double? rate,
    String? deliveredBy,
    String? words,
    String? ref,
  }) async {
    final r = await _c.rpc('cxc_interna_prestamo', params: {
      'p_kind': kind, 'p_person': person, 'p_date': _d(date), 'p_desc': description, 'p_amount_usd': amountUsd,
      'p_origin_kind': origin['kind'], 'p_origin_label': origin['label'], 'p_currency': origin['currency'] ?? 'USD',
      'p_src_amount': srcAmount, 'p_rate': rate, 'p_account_key': origin['account_key'], 'p_payment_account_id': origin['payment_account_id'],
      'p_delivered_by': deliveredBy, 'p_words': words, 'p_ref': ref,
    });
    return (r as num).toInt();
  }

  static Future<void> cxcInternaSource({required int id, String? source, String? ref}) async =>
      _c.rpc('cxc_interna_source', params: {'p_id': id, 'p_source': source, 'p_ref': ref});

  /// Texto limpio de un error de la base de datos.
  static String errorText(Object e) {
    if (e is PostgrestException) return e.message;
    return e.toString().replaceFirst('Exception: ', '');
  }
}
