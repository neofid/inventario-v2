import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/role_session.dart';
import '../services/supabase_service.dart';

String _err(Object e) => (e is PostgrestException ? e.message : '$e').replaceFirst(RegExp(r'^Exception: '), '');

/// Paso previo a registrar un cambio: se elige quién autoriza, le llega un código por correo (vence a los minutos configurados),
/// quien autoriza se lo da a quien pide el cambio y aquí se escribe. Devuelve el código ya verificado.
class ApproveCodeDialog extends StatefulWidget {
  final List<Map<String, dynamic>> approvers;
  final Map<String, dynamic> payload;
  final Map<String, String> summary;
  final bool isVoid; // anular un pago/abono (si no, un cambio entre cuentas)
  final bool isPedido; // aprobar un pedido con restricción de crédito
  final bool isDevolucion; // registrar una devolución
  final bool isAjuste; // ajuste de inventario
  final String headline; // lo que se autoriza, en una o dos líneas
  const ApproveCodeDialog({required this.approvers, required this.payload, required this.summary, this.isVoid = false, this.isPedido = false, this.isDevolucion = false, this.isAjuste = false, required this.headline});

  @override
  State<ApproveCodeDialog> createState() => _ApproveCodeDialogState();
}

class _ApproveCodeDialogState extends State<ApproveCodeDialog> {
  String? _approver;
  String? _codeId;
  String _approverName = '';
  DateTime? _expires;
  Timer? _timer;
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  int get _left => _expires == null ? 0 : _expires!.difference(DateTime.now()).inSeconds.clamp(0, 1800);
  bool get _expired => _codeId != null && _left <= 0;

  @override
  void dispose() {
    _timer?.cancel();
    _code.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_approver == null) return setState(() => _error = 'Elige quién va a autorizar');
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await SupabaseService.requestCambioCode(approverId: _approver!, payload: widget.payload, summary: widget.summary, companyName: RoleSession.companyName);
      _timer?.cancel();
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
      setState(() {
        _codeId = r.codeId;
        _expires = r.expiresAt;
        _approverName = r.approverName;
        _code.clear();
        _busy = false;
      });
    } catch (e) {
      setState(() {
        _busy = false;
        _error = _err(e);
      });
    }
  }

  Future<void> _confirm() async {
    final c = _code.text.trim();
    if (c.length != 6) return setState(() => _error = 'El código tiene 6 dígitos');
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await ((widget.isDevolucion || widget.isAjuste) ? SupabaseService.verifyDevolucionCode(_codeId!, c) : widget.isPedido ? SupabaseService.verifyPedidoCode(_codeId!, c) : widget.isVoid ? SupabaseService.verifyVoidCode(_codeId!, c) : SupabaseService.verifyCambioCode(_codeId!, c));
      if (!mounted) return;
      if (r.ok) {
        Navigator.pop(context, _codeId);
        return;
      }
      setState(() {
        _busy = false;
        _error = switch (r.reason) {
          'wrong' => 'Código incorrecto. Te quedan ${r.left} intento${r.left == 1 ? '' : 's'}.',
          'expired' => 'El código venció. Envía uno nuevo.',
          'locked' => 'Demasiados intentos. Envía un código nuevo.',
          _ => 'Ese código ya no sirve. Envía uno nuevo.',
        };
        if (r.reason != 'wrong') _expires = DateTime.now();
      });
    } catch (e) {
      setState(() {
        _busy = false;
        _error = _err(e);
      });
    }
  }

  String _mmss(int s) => '${(s ~/ 60).toString().padLeft(1, '0')}:${(s % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final waiting = _codeId != null && !_expired;
    return AlertDialog(
      title: Text(widget.isAjuste ? 'Autorizar el ajuste' : widget.isDevolucion ? 'Autorizar la devolución' : widget.isPedido ? 'Autorizar el pedido' : widget.isVoid ? 'Autorizar la anulación' : 'Autorizar el cambio'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: cs.surfaceContainerHighest.withAlpha(90), borderRadius: BorderRadius.circular(10)),
              child: Text(widget.headline, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
            ),
            const SizedBox(height: 12),
            if (!waiting) ...[
              Text(_expired ? 'El código venció. Elige a quien va a autorizar y envía uno nuevo.' : 'Elige quién va a autorizar ${widget.isAjuste ? 'este ajuste' : widget.isDevolucion ? 'esta devolución' : widget.isPedido ? 'este pedido' : widget.isVoid ? 'esta anulación' : 'este cambio'}. Confirma antes que esté disponible: recibirá un código por correo con tiempo limitado (verás cuánto le queda).',
                  style: TextStyle(fontSize: 13, color: _expired ? cs.error : cs.onSurfaceVariant)),
              const SizedBox(height: 6),
              for (final a in widget.approvers)
                RadioListTile<String>(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: '${a['account_id']}',
                  groupValue: _approver,
                  title: Text('${a['name']}'),
                  onChanged: _busy ? null : (v) => setState(() => _approver = v),
                ),
            ] else ...[
              Text('Le enviamos un código al correo de $_approverName. Pídeselo y escríbelo aquí.', style: const TextStyle(fontSize: 13)),
              const SizedBox(height: 10),
              TextField(
                controller: _code,
                autofocus: true,
                keyboardType: TextInputType.number,
                maxLength: 6,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 26, letterSpacing: 8, fontWeight: FontWeight.w800),
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(counterText: '', border: OutlineInputBorder(), isDense: true),
                onSubmitted: (_) => _confirm(),
              ),
              const SizedBox(height: 6),
              Center(child: Text('Vence en ${_mmss(_left)}', style: TextStyle(fontWeight: FontWeight.w700, color: _left <= 30 ? cs.error : cs.onSurfaceVariant))),
            ],
            if (_error != null)
              Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: TextStyle(fontSize: 12.5, color: cs.error, fontWeight: FontWeight.w700))),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancelar')),
        if (waiting) TextButton(onPressed: _busy ? null : () => setState(() { _timer?.cancel(); _codeId = null; _expires = null; _error = null; }), child: const Text('Elegir a otra persona')),
        FilledButton(
          onPressed: _busy ? null : (waiting ? _confirm : _send),
          child: _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : Text(waiting ? 'Confirmar' : (_expired ? 'Enviar otro código' : 'Enviar código')),
        ),
      ],
    );
  }
}

