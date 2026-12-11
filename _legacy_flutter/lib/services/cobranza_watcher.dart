import 'dart:async';
import '../utils/app_visible.dart';
import 'package:flutter/foundation.dart';
import '../models/cobranza.dart';
import 'supabase_service.dart';

/// Vigila los cobros que esperan a Oficina (por confirmar + efectivo en tránsito).
/// Cada pocos segundos hace una consulta liviana (solo cuenta); si algo cambia, descarga la lista y avisa:
///  - [tick] sube cada vez que cambia el conjunto de pagos pendientes (la pantalla de Cobranza se recarga sola);
///  - [events] emite los pagos NUEVOS (para mostrar el aviso emergente de "pago recibido").
/// Se arranca con [start] desde el panel principal (administrador) o el tablero de Oficina y se detiene con [stop].
class CobranzaWatcher {
  CobranzaWatcher._();

  static const _every = Duration(seconds: 20);
  static const _everyVendor = Duration(seconds: 45);
  static String? _remoteSig; // última firma de los cobros del servidor (liviana)

  static final ValueNotifier<int> tick = ValueNotifier<int>(0);
  static final StreamController<List<CobranzaPago>> _events = StreamController<List<CobranzaPago>>.broadcast();
  static Stream<List<CobranzaPago>> get events => _events.stream;

  /// Emite cuántas verificaciones de Zelle enviadas esperan dar entrada, cada vez que llega una nueva.
  static final StreamController<int> _verif = StreamController<int>.broadcast();
  static Stream<int> get verifications => _verif.stream;
  static int? _lastVerif;

  /// Vendedor: su efectivo en tránsito que la oficina acaba de recibir.
  static final StreamController<List<CobranzaPago>> _received = StreamController<List<CobranzaPago>>.broadcast();
  static Stream<List<CobranzaPago>> get receivedEvents => _received.stream;
  static Map<int, String>? _vendorStatus;

  static Timer? _timer;
  static int _users = 0;
  static int? _lastCount;
  static Set<int>? _known;
  static bool _busy = false;
  static bool _vendor = false; // vendedor: vigila el estado de SUS cobros (aprobado/rechazado)
  static String? _sig;

  static void start({bool vendor = false}) {
    if (vendor) _vendor = true;
    _users++;
    if (_timer != null) return;
    _poll();
    _timer = Timer.periodic(_vendor ? _everyVendor : _every, (_) => _poll());
  }

  static void stop() {
    if (_users > 0) _users--;
    if (_users > 0) return;
    _timer?.cancel();
    _timer = null;
    _lastCount = null;
    _lastVerif = null;
    _known = null;
    _sig = null;
    _remoteSig = null;
    _vendorStatus = null;
    _vendor = false;
  }

  /// Fuerza una revisión ahora mismo (por ejemplo, al volver a la pestaña).
  static Future<void> refreshNow() => _poll();

  static Future<void> _poll() async {
    if (_busy || !appIsVisible()) return;
    _busy = true;
    try {
      if (_vendor) {
        // primero una consulta mínima (un texto): la lista completa solo se baja si algo cambió
        final remote = await SupabaseService.getCobranzaSig();
        if (remote != null && remote == _remoteSig) return;
        _remoteSig = remote;
        final mine = await SupabaseService.getRoleCobranzas();
        final sig = (mine.map((p) => '${p.id}:${p.status}').toList()..sort()).join('|');
        if (sig == _sig) return;
        final prev = _vendorStatus;
        _vendorStatus = {for (final p in mine) p.id: p.status};
        if (prev != null) {
          final got = mine.where((p) => p.status == 'recibido' && prev[p.id] == 'en_transito').toList();
          if (got.isNotEmpty && !_received.isClosed) _received.add(got);
        }
        final first = _sig == null;
        _sig = sig;
        if (!first) tick.value++;
        return;
      }
      final c = await SupabaseService.getCobranzaPendingCount();
      final total = c.porConfirmar + c.enTransito;
      final vNow = c.verificaciones;
      final vNew = _lastVerif != null && vNow > _lastVerif!;
      final vChanged = vNow != _lastVerif;
      _lastVerif = vNow;
      if (vNew && !_verif.isClosed) _verif.add(vNow);
      if (total == _lastCount && !vChanged) return;
      final first = _lastCount == null;
      _lastCount = total;
      final list = await SupabaseService.getRoleCobranzas();
      final pending = list.where((p) => p.status == 'por_confirmar' || p.status == 'en_transito').toList();
      final ids = {for (final p in pending) p.id};
      // la primera lectura solo registra lo que ya había (sin avisar)
      final fresh = _known == null ? <CobranzaPago>[] : pending.where((p) => !_known!.contains(p.id)).toList();
      _known = ids;
      if (!first) tick.value++;
      if (fresh.isNotEmpty && !_events.isClosed) _events.add(fresh);
    } catch (_) {
      // sin red o sin permiso: se vuelve a intentar en la próxima vuelta
    } finally {
      _busy = false;
    }
  }
}
