import 'dart:async';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/supabase_service.dart';
import '../services/web_push_service.dart';

/// Invita a activar las notificaciones en la web (Chrome, escritorio y iPhone con la app instalada). En iPhone, dentro de Safari,
/// explica primero cómo instalarla. Se puede descartar y no vuelve a salir en unos días.
class PushPrompt extends StatefulWidget {
  const PushPrompt({super.key});

  @override
  State<PushPrompt> createState() => _PushPromptState();
}

class _PushPromptState extends State<PushPrompt> {
  static const _kDismiss = 'push_prompt_dismissed_at';
  bool _show = false;
  bool _busy = false;
  String? _msg;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 4), (_) => _check());
    Future<void>.delayed(const Duration(seconds: 3), _check);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _check() async {
    if (!mounted || _busy) return;
    final logged = SupabaseService.realUserId != null;
    var want = false;
    if (logged) {
      if (WebPushService.needsInstall) {
        want = true;
      } else if (WebPushService.available && WebPushService.permission == 'default') {
        want = true;
      }
    }
    if (want) {
      try {
        final at = (await SharedPreferences.getInstance()).getInt(_kDismiss);
        if (at != null && DateTime.now().millisecondsSinceEpoch - at < const Duration(days: 3).inMilliseconds) want = false;
      } catch (_) {}
    }
    if (mounted && want != _show) setState(() => _show = want);
  }

  Future<void> _dismiss() async {
    setState(() => _show = false);
    try {
      await (await SharedPreferences.getInstance()).setInt(_kDismiss, DateTime.now().millisecondsSinceEpoch);
    } catch (_) {}
  }

  Future<void> _enable() async {
    setState(() {
      _busy = true;
      _msg = null;
    });
    final err = await WebPushService.enable();
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (err == null) {
        _show = false;
      } else {
        _msg = err;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_show) return const SizedBox.shrink();
    final install = WebPushService.needsInstall;
    return Directionality(
      textDirection: TextDirection.ltr,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Material(
                elevation: 6,
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                child: Container(
                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0xFFFFD2A8), width: 1.5)),
                  padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Padding(padding: EdgeInsets.only(top: 2), child: Icon(Icons.notifications_active_outlined, color: Color(0xFFF2600C))),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                        Text(install ? 'Para recibir avisos en tu iPhone, instala la app' : 'Activa las notificaciones',
                            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14, color: Color(0xFF262626))),
                        const SizedBox(height: 2),
                        Text(
                          install
                              ? 'Toca el botón Compartir de Safari y elige "Añadir a pantalla de inicio". Luego abre la app desde su icono y activa los avisos.'
                              : 'Recibe un aviso cuando haya un pedido nuevo o te toque actuar, aunque tengas la app cerrada.',
                          style: const TextStyle(fontSize: 12.5, color: Color(0xFF6B6B66), height: 1.3),
                        ),
                        if (_msg != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text(_msg!, style: const TextStyle(fontSize: 12, color: Color(0xFFB3261E), fontWeight: FontWeight.w700))),
                        if (!install)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: FilledButton(
                              style: FilledButton.styleFrom(backgroundColor: const Color(0xFFF2600C), visualDensity: VisualDensity.compact),
                              onPressed: _busy ? null : _enable,
                              child: _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Text('Activar avisos'),
                            ),
                          ),
                      ]),
                    ),
                    // sin 'tooltip': este aviso está fuera del área de la app donde Flutter puede mostrar globos de ayuda y, al tocar la X, se rompía (recuadro gris)
                    Semantics(label: 'Ahora no', button: true, child: IconButton(visualDensity: VisualDensity.compact, onPressed: _dismiss, icon: const Icon(Icons.close_rounded, size: 20))),
                  ]),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
