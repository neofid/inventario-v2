import 'dart:async';
import 'package:flutter/material.dart';
import '../services/supabase_service.dart';

/// Aviso inmediato bajo el campo RIF: apenas se termina de escribir el RIF (letra + 9 dígitos) se mira si ya es de otro cliente,
/// para que el vendedor no pierda tiempo llenando datos de un cliente que ya existe (o que pertenece a otro vendedor).
class RifDupNotice extends StatefulWidget {
  final TextEditingController controller;
  final int? excludeId; // el cliente que se está editando (no cuenta como duplicado de sí mismo)
  /// Quién consulta (por defecto, el servidor); se puede cambiar en pruebas.
  final Future<Map<String, dynamic>> Function(String rif, int? excludeId)? checker;
  const RifDupNotice({super.key, required this.controller, this.excludeId, this.checker});

  @override
  State<RifDupNotice> createState() => _RifDupNoticeState();
}

class _RifDupNoticeState extends State<RifDupNotice> {
  Timer? _debounce;
  String _checked = '';
  Map<String, dynamic>? _found;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onText);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onText());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    widget.controller.removeListener(_onText);
    super.dispose();
  }

  String get _norm => widget.controller.text.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

  void _onText() {
    final n = _norm;
    if (!RegExp(r'^[VEJGP]\d{9}$').hasMatch(n)) {
      _debounce?.cancel();
      if (_found != null || _checked.isNotEmpty) setState(() { _found = null; _checked = ''; });
      return;
    }
    if (n == _checked) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () async {
      try {
        final r = widget.checker != null
            ? await widget.checker!(widget.controller.text, widget.excludeId)
            : await SupabaseService.checkClientRif(widget.controller.text, excludeId: widget.excludeId);
        if (!mounted || _norm != n) return;
        setState(() {
          _checked = n;
          _found = r['exists'] == true ? r : null;
        });
      } catch (_) {}
    });
  }

  @override
  Widget build(BuildContext context) {
    final f = _found;
    if (f == null) return const SizedBox.shrink();
    final cs = Theme.of(context).colorScheme;
    final mine = f['mine'] == true;
    final seller = (f['seller_name'] ?? '') as String;
    final name = (f['client_name'] ?? '') as String;
    final color = mine ? const Color(0xFFB45309) : cs.error;
    final text = mine
        ? 'Este RIF ya está registrado en tu cartera: $name.'
        : 'Este RIF ya pertenece a ${seller.isEmpty ? 'otro vendedor' : 'otro vendedor ($seller)'}: $name. No se puede registrar dos veces.';
    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: color.withAlpha(22), borderRadius: BorderRadius.circular(10), border: Border.all(color: color.withAlpha(110))),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.warning_amber_rounded, size: 18, color: color),
        const SizedBox(width: 8),
        Expanded(child: Text(text, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: color))),
      ]),
    );
  }
}
