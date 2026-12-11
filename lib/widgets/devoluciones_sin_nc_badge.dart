import '../utils/app_visible.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import '../services/supabase_service.dart';

/// Pone una insignia con la cantidad de devoluciones que todavía no tienen nota de
/// crédito emitida (y por lo tanto el vendedor sigue cobrando la factura completa)
/// sobre el botón que recibe como hijo.
class DevolucionesSinNcBadge extends StatefulWidget {
  final Widget? child;
  /// Alternativa a `child`: recibe la cantidad para dibujarla a su manera (p. ej. el punto del menú lateral).
  final Widget Function(int count)? builder;
  const DevolucionesSinNcBadge({super.key, this.child, this.builder}) : assert(child != null || builder != null);

  @override
  State<DevolucionesSinNcBadge> createState() => _DevolucionesSinNcBadgeState();
}

class _DevolucionesSinNcBadgeState extends State<DevolucionesSinNcBadge> {
  int _count = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 60), (_) {
      if (appIsVisible()) _load();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final c = await SupabaseService.getDevolucionesSinNcCount();
      if (mounted) setState(() => _count = c);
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
