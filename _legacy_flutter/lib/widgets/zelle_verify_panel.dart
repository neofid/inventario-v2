import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;
import 'package:url_launcher/url_launcher.dart';
import '../services/cobranza_watcher.dart';
import '../services/supabase_service.dart';

const _orange = Color(0xFFF2600C);
const _peach = Color(0xFFFFD2A8);
const _peachBg = Color(0xFFFFE9DA);

String zelleLinkUrl(String token) => 'https://app.diservenca.com/verificar/$token';

/// Sesión de verificación de Zelle tal como la devuelve el servidor.
class ZelleSession {
  final int id;
  final String token;
  final DateTime expiresAt;
  final DateTime? submittedAt;
  final String status; // activa | enviada | procesada | vencida | revocada
  final int total, verificados, noEncontrados, porMarcar;
  final bool partial; // envió una parte: el enlace sigue abierto para el resto
  ZelleSession.fromJson(Map<String, dynamic> j)
      : id = (j['id'] as num).toInt(),
        token = j['token'] as String? ?? '',
        expiresAt = DateTime.parse(j['expires_at'] as String).toLocal(),
        submittedAt = j['submitted_at'] == null ? null : DateTime.parse(j['submitted_at'] as String).toLocal(),
        status = j['status'] as String? ?? 'activa',
        total = (j['total'] as num?)?.toInt() ?? 0,
        verificados = (j['verificados'] as num?)?.toInt() ?? 0,
        noEncontrados = (j['no_encontrados'] as num?)?.toInt() ?? 0,
        porMarcar = (j['por_marcar'] as num?)?.toInt() ?? 0,
        partial = j['partial'] == true;
}

/// Panel de Oficina sobre la lista de pagos por confirmar: crea el enlace con PIN para la persona que verifica Zelle,
/// muestra el estado de cada enlace y permite dar entrada (acreditar) a lo que ella marcó como verificado.
class ZelleVerifyPanel extends StatelessWidget {
  final int zellePending; // pagos Zelle por confirmar ahora mismo
  final List<ZelleSession> sessions;
  final Future<void> Function() onCreate;
  final Future<void> Function(ZelleSession) onProcess;
  final Future<void> Function(ZelleSession) onRevoke;
  /// En la conciliación del banco se muestra siempre (aunque no haya pagos), para que se sepa dónde está la opción.
  final bool alwaysShow;
  const ZelleVerifyPanel({super.key, required this.zellePending, required this.sessions, required this.onCreate, required this.onProcess, required this.onRevoke, this.alwaysShow = false});

  static final _t = DateFormat('h:mm a', 'es');
  static final _tWithDate = DateFormat("h:mm a 'del' dd/MM", 'es');

  static String _expiryText(DateTime expiresAt) {
    final now = DateTime.now();
    final sameDay = expiresAt.year == now.year && expiresAt.month == now.month && expiresAt.day == now.day;
    return (sameDay ? _t : _tWithDate).format(expiresAt);
  }

  @override
  Widget build(BuildContext context) {
    final visible = sessions.where((s) => s.status == 'activa' || s.status == 'enviada').toList();
    if (zellePending == 0 && visible.isEmpty && !alwaysShow) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: _peach, width: 1.5)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.fact_check_outlined, color: _orange),
          const SizedBox(width: 8),
          const Expanded(child: Text('Verificación de Zelle', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15))),
          if (zellePending > 0)
            FilledButton.icon(
              onPressed: onCreate,
              icon: const Icon(Icons.link_rounded, size: 18),
              label: Text('Enviar $zellePending a verificar'),
              style: FilledButton.styleFrom(backgroundColor: _orange),
            ),
        ]),
        if (visible.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
                zellePending == 0
                    ? 'No hay pagos Zelle por confirmar ahora. Cuando los haya, aquí podrás enviar un enlace con código a la persona que ve el banco para que marque cada pago como verificado o no encontrado.'
                    : 'Crea un enlace con código para que la persona que ve el banco marque cada pago como verificado o no encontrado.',
                style: TextStyle(fontSize: 12.5, color: Color(0xFF6B6B66))),
          ),
        for (final s in visible) _session(context, s),
      ]),
    );
  }

  Widget _session(BuildContext context, ZelleSession s) {
    final sent = s.status == 'enviada';
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: sent ? const Color(0xFFF3FBF5) : _peachBg.withAlpha(120), borderRadius: BorderRadius.circular(12), border: Border.all(color: sent ? const Color(0xFF16A34A) : _peach)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(sent ? Icons.mark_email_read_outlined : Icons.hourglass_top_rounded, size: 18, color: sent ? const Color(0xFF16A34A) : _orange),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              sent
                  ? '${s.partial ? 'Confirmación parcial recibida' : 'Confirmación recibida'} · ${s.verificados} verificados · ${s.noEncontrados} no encontrados${s.partial ? ' · faltan ${s.porMarcar} por marcar' : ''}'
                  : 'Esperando a la persona · ${s.total} pagos · vence ${_expiryText(s.expiresAt)}',
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
            ),
          ),
        ]),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 6, children: [
          if (sent && s.verificados > 0)
            FilledButton.icon(
              onPressed: () => onProcess(s),
              icon: const Icon(Icons.done_all_rounded, size: 18),
              label: Text('Confirmar los ${s.verificados} verificados'),
              style: FilledButton.styleFrom(backgroundColor: const Color(0xFF16A34A)),
            ),
          if (sent && s.verificados == 0)
            OutlinedButton(onPressed: () => onProcess(s), child: const Text('Cerrar (nada que acreditar)')),
          if (!sent || s.partial)
            OutlinedButton.icon(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: zelleLinkUrl(s.token)));
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Enlace copiado')));
              },
              icon: const Icon(Icons.copy_rounded, size: 16),
              label: const Text('Copiar enlace'),
            ),
          if (!sent)
            OutlinedButton.icon(
              onPressed: () => onRevoke(s),
              icon: const Icon(Icons.block_rounded, size: 16),
              label: const Text('Revocar'),
              style: OutlinedButton.styleFrom(foregroundColor: const Color(0xFFC62828), side: const BorderSide(color: Color(0xFFC62828))),
            ),
        ]),
        if (sent && s.noEncontrados > 0)
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text('Los "no encontrados" se ven en rojo; al dar entrada quedan RECHAZADOS y los verás con ese estatus en la lista.',
                style: TextStyle(fontSize: 12, color: Color(0xFF6B6B66))),
          ),
        if (!sent) const Padding(padding: EdgeInsets.only(top: 6), child: Text('El código (PIN) solo se muestra al crear el enlace. Si se perdió, revoca este enlace y crea otro.', style: TextStyle(fontSize: 11.5, color: Color(0xFF6B6B66)))),
      ]),
    );
  }
}

/// Muestra el enlace y el PIN recién creados, con botones para copiar y enviar cada uno por separado.
Future<void> showZelleLinkDialog(BuildContext context, {required String token, required String pin, required DateTime expiresAt, required int count}) {
  final url = zelleLinkUrl(token);
  final exp = DateFormat("h:mm a 'del' dd/MM", 'es').format(expiresAt.toLocal());
  Future<void> whats(String text) => launchUrl(Uri.parse('https://wa.me/?text=${Uri.encodeComponent(text)}'), mode: LaunchMode.externalApplication);
  void copy(String t, String msg) {
    Clipboard.setData(ClipboardData(text: t));
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  return showDialog(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: Colors.white,
      constraints: const BoxConstraints(minWidth: 280, maxWidth: 560),
      title: Text('Verificación de $count pagos Zelle'),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('1. Envía este enlace a la persona que confirma:', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
          const SizedBox(height: 6),
          SelectableText(url, style: const TextStyle(fontSize: 12.5, color: Color(0xFF1565C0))),
          const SizedBox(height: 6),
          Wrap(spacing: 8, children: [
            OutlinedButton.icon(onPressed: () => copy(url, 'Enlace copiado'), icon: const Icon(Icons.copy_rounded, size: 16), label: const Text('Copiar enlace')),
            OutlinedButton.icon(onPressed: () => whats('Hola, aquí está el enlace para verificar los pagos Zelle:\n$url\n(El código te lo envío aparte.)'), icon: const Icon(Icons.send_rounded, size: 16), label: const Text('WhatsApp')),
          ]),
          const SizedBox(height: 16),
          const Text('2. Dale este código por un mensaje aparte:', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
          const SizedBox(height: 6),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 12),
            decoration: BoxDecoration(color: _peachBg, borderRadius: BorderRadius.circular(12), border: Border.all(color: _peach)),
            child: Center(child: SelectableText(pin, style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w800, letterSpacing: 8, color: _orange))),
          ),
          const SizedBox(height: 6),
          Wrap(spacing: 8, children: [
            OutlinedButton.icon(onPressed: () => copy(pin, 'Código copiado'), icon: const Icon(Icons.copy_rounded, size: 16), label: const Text('Copiar código')),
            OutlinedButton.icon(onPressed: () => whats('Código para abrir el enlace: $pin'), icon: const Icon(Icons.send_rounded, size: 16), label: const Text('WhatsApp')),
          ]),
          const SizedBox(height: 14),
          Text('El enlace y el código valen 72 horas: vencen el $exp, o antes si lo revocas. El código solo se muestra ahora; si se pierde, revoca el enlace y crea otro.', style: const TextStyle(fontSize: 12, color: Color(0xFF6B6B66))),
        ]),
      ),
      actions: [FilledButton(onPressed: () => Navigator.pop(ctx), style: FilledButton.styleFrom(backgroundColor: _orange), child: const Text('Listo'))],
    ),
  );
}

/// Versión autónoma del panel (carga y gestiona sus propios datos): se usa en la conciliación del banco, junto a la importación del estado de cuenta.
class ZelleVerifySection extends StatefulWidget {
  const ZelleVerifySection({super.key});

  @override
  State<ZelleVerifySection> createState() => _ZelleVerifySectionState();
}

class _ZelleVerifySectionState extends State<ZelleVerifySection> {
  List<ZelleSession> _sessions = [];
  int _pending = 0;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
    CobranzaWatcher.tick.addListener(_onTick); // se actualiza sola cuando llega una verificación o cambia un pago
  }

  @override
  void dispose() {
    CobranzaWatcher.tick.removeListener(_onTick);
    super.dispose();
  }

  void _onTick() {
    if (mounted) _load();
  }

  String _err(Object e) => e is PostgrestException ? e.message : '$e';
  void _snack(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _load() async {
    try {
      // las dos consultas salen juntas (cada viaje al servidor cuesta ~0,4 s)
      final (state, pagos) = await (SupabaseService.zelleVerificationState(), SupabaseService.getRoleCobranzas()).wait;
      if (!mounted) return;
      setState(() {
        _sessions = [for (final s in (state['sessions'] as List? ?? const [])) ZelleSession.fromJson(Map<String, dynamic>.from(s as Map))];
        _pending = pagos.where((p) => p.status == 'por_confirmar' && p.method == 'zelle').length;
        _loaded = true;
      });
    } catch (_) {
      if (mounted) setState(() => _loaded = true);
    }
  }

  Future<void> _create() async {
    try {
      final r = await SupabaseService.zelleVerificationCreate();
      await _load();
      if (!mounted) return;
      await showZelleLinkDialog(context,
          token: r['token'] as String, pin: r['pin'] as String, expiresAt: DateTime.parse(r['expires_at'] as String), count: (r['count'] as num).toInt());
    } catch (e) {
      if (mounted) _snack(_err(e));
    }
  }

  Future<void> _process(ZelleSession s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Dar entrada a la verificación'),
        content: Text(s.verificados > 0
            ? 'Se confirmarán ${s.verificados} pagos Zelle que la persona marcó como verificados (se acreditan a la cobranza y a Bancos).'
                '${s.noEncontrados > 0 ? '\n\nLos ${s.noEncontrados} "no encontrados" quedarán RECHAZADOS (los verás con ese estatus en la lista).' : ''}'
            : 'No hay pagos verificados que acreditar. Se cierra esta verificación.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Confirmar')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final r = await SupabaseService.zelleVerificationProcess(s.id);
      if (mounted) _snack('Listo: ${r['confirmados']} confirmados${(r['rechazados'] as num?) != 0 ? ' · ${r['rechazados']} rechazados' : ''}.');
    } catch (e) {
      if (mounted) _snack(_err(e));
    }
    await _load();
    CobranzaWatcher.refreshNow();
  }

  Future<void> _revoke(ZelleSession s) async {
    try {
      await SupabaseService.zelleVerificationRevoke(s.id);
    } catch (e) {
      if (mounted) _snack(_err(e));
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) return const Padding(padding: EdgeInsets.all(16), child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))));
    return ZelleVerifyPanel(zellePending: _pending, sessions: _sessions, onCreate: _create, onProcess: _process, onRevoke: _revoke, alwaysShow: true);
  }
}
