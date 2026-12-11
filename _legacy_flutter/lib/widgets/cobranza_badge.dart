import '../utils/app_visible.dart';
import '../services/cobranza_watcher.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import '../services/supabase_service.dart';

/// Pone una insignia con la cantidad de cobros que esperan a Oficina
/// (por confirmar + efectivo en tránsito) sobre el botón que recibe como hijo.
class CobranzaBadge extends StatefulWidget {
  final Widget? child;
  /// Alternativa a `child`: recibe la cantidad para dibujarla a su manera (p. ej. el punto del menú lateral).
  final Widget Function(int count)? builder;
  const CobranzaBadge({super.key, this.child, this.builder}) : assert(child != null || builder != null);

  @override
  State<CobranzaBadge> createState() => _CobranzaBadgeState();
}

class _CobranzaBadgeState extends State<CobranzaBadge> {
  int _count = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 45), (_) {
      if (appIsVisible()) _load();
    });
    CobranzaWatcher.tick.addListener(_load);
  }

  @override
  void dispose() {
    CobranzaWatcher.tick.removeListener(_load);
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final c = await SupabaseService.getCobranzaPendingCount();
      if (mounted) setState(() => _count = c.porConfirmar + c.enTransito);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    if (widget.builder != null) return widget.builder!(_count);
    return Badge(
      isLabelVisible: _count > 0,
      label: Text('$_count'),
      offset: const Offset(2, -4),
      child: widget.child!,
    );
  }
}
