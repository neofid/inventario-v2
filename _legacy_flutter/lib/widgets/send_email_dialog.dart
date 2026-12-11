import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';

/// Resultado de un envío: a quién llegó (correo + tipo: client, seller o extra), a quién no, y el motivo si falló todo.
typedef EmailSendResult = ({List<({String email, String kind})> sent, List<String> failed, String? reason});

/// Correos disponibles para el envío: los del cliente y los del vendedor, tal como los tiene el sistema.
class EmailTargets {
  final String clientName;
  final String clientEmail;
  final String sellerName;
  final String sellerEmail;
  const EmailTargets({required this.clientName, required this.clientEmail, required this.sellerName, required this.sellerEmail});
}

/// Flujo completo de "enviar por correo": elegir cliente, vendedor y/u otro correo → envío con cuadro de progreso →
/// cuadro de confirmación (se cierra solo a los 3 s). El PDF [pdf] ya debe haber empezado a armarse al llamar
/// (así, mientras se elige a quién enviar, se va preparando).
Future<void> showSendDocumentEmail(
  BuildContext context, {
  required String dialogTitle,
  String clientFallbackName = '',
  String? sellerFallbackName,
  Future<EmailTargets?> Function()? loadTargets, // null: modo simple (solo se escribe el correo)
  required Future<Uint8List> pdf,
  required Future<EmailSendResult> Function(Uint8List pdf, bool client, bool seller, List<String> extra) send,
  String? myEmail, // correo de quien usa la app: se ofrece como atajo
}) async {
  final holder = _TargetsHolder();
  final sel = await showDialog<({bool client, bool seller, List<String> extra})>(
    context: context,
    builder: (_) => _SendEmailDialog(
      title: dialogTitle,
      clientFallbackName: clientFallbackName,
      sellerFallbackName: sellerFallbackName,
      loadTargets: loadTargets,
      holder: holder,
      myEmail: myEmail,
    ),
  );
  if (sel == null || !context.mounted) return;
  // cuadro de progreso (no se puede cerrar) mientras se termina el PDF y se envían los correos
  final nav = Navigator.of(context, rootNavigator: true);
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const AlertDialog(
      content: Row(mainAxisSize: MainAxisSize.min, children: [
        SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 3)),
        SizedBox(width: 18),
        Text('Enviando…'),
      ]),
    ),
  );
  EmailSendResult r;
  try {
    r = await send(await pdf, sel.client, sel.seller, sel.extra);
  } catch (_) {
    r = (sent: <({String email, String kind})>[], failed: <String>[], reason: 'error');
  }
  nav.pop(); // cierra el cuadro de progreso
  if (!context.mounted) return;
  await showEmailResultDialog(
    context,
    r,
    clientName: (holder.targets?.clientName ?? '').isEmpty ? clientFallbackName : holder.targets!.clientName,
    sellerName: (holder.targets?.sellerName ?? '').isEmpty ? (sellerFallbackName ?? '') : holder.targets!.sellerName,
  );
}

class _TargetsHolder {
  EmailTargets? targets;
}

/// Cuadro de confirmación: a quién llegó (nombre y correo) y, si algo falló, a quién no.
/// Si todo salió bien, se cierra solo a los 3 segundos; si hubo un error, se queda hasta que se cierre.
Future<void> showEmailResultDialog(BuildContext context, EmailSendResult r, {required String clientName, required String sellerName}) {
  String nameOf(String kind) => switch (kind) {
        'client' => clientName,
        'seller' => sellerName.isEmpty ? 'Vendedor' : sellerName,
        _ => 'Otro destinatario',
      };
  String kindLabel(String kind) => switch (kind) {
        'client' => 'Cliente',
        'seller' => 'Vendedor',
        _ => 'Correo adicional',
      };
  final ok = r.sent.isNotEmpty;
  final reasonText = switch (r.reason) {
    'sin_correo' => 'El cliente no tiene correo registrado.',
    'sin_correo_vendedor' => 'El vendedor no tiene correo registrado.',
    'correo_invalido' => 'Uno de los correos no es válido.',
    'demasiados' => 'Máximo 5 correos adicionales.',
    _ => 'No se pudo enviar. Intenta de nuevo.',
  };
  return showDialog<void>(
    context: context,
    builder: (ctx) {
      final cs = Theme.of(ctx).colorScheme;
      final dialog = AlertDialog(
        icon: Icon(ok ? Icons.mark_email_read_rounded : Icons.error_outline_rounded, size: 52, color: ok ? const Color(0xFF16A34A) : cs.error),
        title: Text(ok ? 'Correo enviado' : 'No se pudo enviar', textAlign: TextAlign.center),
        content: SizedBox(
          width: 380,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (ok) ...[
                const Text('El documento se envió a:', textAlign: TextAlign.center),
                const SizedBox(height: 12),
                for (final d in r.sent)
                  Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: const Color(0xFFEAF8EF), borderRadius: BorderRadius.circular(12)),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(kindLabel(d.kind), style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600)),
                      if (d.kind != 'extra') Text(nameOf(d.kind), style: const TextStyle(fontWeight: FontWeight.w800)),
                      SelectableText(d.email, style: const TextStyle(fontSize: 13)),
                    ]),
                  ),
                if (r.failed.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text('No se pudo enviar a: ${r.failed.join(', ')}', style: TextStyle(color: cs.error, fontSize: 13), textAlign: TextAlign.center),
                ] else ...[
                  // barra que avisa que el cuadro se cierra solo a los 3 segundos
                  const SizedBox(height: 6),
                  TweenAnimationBuilder<double>(
                    tween: Tween(begin: 1, end: 0),
                    duration: const Duration(seconds: 3),
                    builder: (_, v, __) => ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(value: v, minHeight: 3, color: const Color(0xFF16A34A), backgroundColor: const Color(0xFFD7F0DF)),
                    ),
                  ),
                ],
              ] else
                Text(reasonText, textAlign: TextAlign.center),
            ]),
          ),
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Aceptar'))],
      );
      return (ok && r.failed.isEmpty) ? _AutoClose(seconds: 3, child: dialog) : dialog;
    },
  );
}

/// Cierra el cuadro que lo contiene pasados [seconds] segundos (si la persona no lo cerró antes).
class _AutoClose extends StatefulWidget {
  final int seconds;
  final Widget child;
  const _AutoClose({required this.seconds, required this.child});

  @override
  State<_AutoClose> createState() => _AutoCloseState();
}

class _AutoCloseState extends State<_AutoClose> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(Duration(seconds: widget.seconds), () {
      if (mounted && (ModalRoute.of(context)?.isCurrent ?? false)) Navigator.of(context).pop();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Ventana para elegir a quién enviar: cliente, vendedor y/o otro correo.
/// Abre al instante con los nombres que ya se conocen; los correos aparecen en cuanto llegan.
class _SendEmailDialog extends StatefulWidget {
  final String title;
  final String clientFallbackName;
  final String? sellerFallbackName;
  final Future<EmailTargets?> Function()? loadTargets;
  final _TargetsHolder holder;
  final String? myEmail;
  const _SendEmailDialog({
    required this.title,
    required this.clientFallbackName,
    required this.sellerFallbackName,
    required this.loadTargets,
    required this.holder,
    required this.myEmail,
  });

  @override
  State<_SendEmailDialog> createState() => _SendEmailDialogState();
}

class _SendEmailDialogState extends State<_SendEmailDialog> {
  EmailTargets? _info;
  bool _loading = true;
  bool _toClient = false; // nada viene marcado: quien envía elige a quién (cliente, vendedor u otro correo)
  bool _toSeller = false;
  final _extra = TextEditingController();
  String? _error;

  static final _emailRe = RegExp(r'^[^\s@<>"]+@[^\s@<>"]+\.[^\s@<>"]{2,}$');

  @override
  void initState() {
    super.initState();
    final load = widget.loadTargets;
    if (load == null) {
      // modo simple: no hay cliente ni vendedor que buscar
      _loading = false;
      _toClient = false;
      return;
    }
    load().then((v) {
      if (!mounted) return;
      widget.holder.targets = v;
      setState(() {
        _info = v;
        _loading = false;
      });
    }, onError: (_) {
      if (mounted) setState(() => _loading = false);
    });
  }

  @override
  void dispose() {
    _extra.dispose();
    super.dispose();
  }

  List<String> get _extraList => _extra.text.split(RegExp(r'[,;\s]+')).map((e) => e.trim().toLowerCase()).where((e) => e.isNotEmpty).toList();

  void _send() {
    final extras = _extraList;
    final bad = extras.where((e) => !_emailRe.hasMatch(e)).toList();
    if (bad.isNotEmpty) {
      setState(() => _error = 'Correo no válido: ${bad.first}');
      return;
    }
    if (extras.length > 5) {
      setState(() => _error = 'Máximo 5 correos adicionales');
      return;
    }
    if (!_toClient && !_toSeller && extras.isEmpty) {
      setState(() => _error = widget.loadTargets == null ? 'Escribe el correo al que quieres enviarlo' : 'Elige a quién enviarlo o escribe un correo');
      return;
    }
    Navigator.pop(context, (client: _toClient, seller: _toSeller, extra: extras));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final info = _info;
    final clientName = (info?.clientName ?? '').isEmpty ? widget.clientFallbackName : info!.clientName;
    final sellerName = (info?.sellerName ?? '').isEmpty ? (widget.sellerFallbackName ?? '') : info!.sellerName;

    Widget option({required bool value, required ValueChanged<bool?> onChanged, required String title, required String email}) {
      return CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        controlAffinity: ListTileControlAffinity.leading,
        value: value,
        onChanged: email.isEmpty ? null : onChanged,
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text(_loading ? 'Buscando correo…' : (email.isEmpty ? 'Sin correo registrado' : email),
            style: TextStyle(color: (!_loading && email.isEmpty) ? cs.error : cs.onSurfaceVariant)),
      );
    }

    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Se envía el PDF por correo. Cada persona recibe su propio correo.'),
            const SizedBox(height: 8),
            if (widget.loadTargets != null) ...[
              option(
                value: _toClient,
                onChanged: (v) => setState(() => _toClient = v ?? false),
                title: 'Cliente${clientName.isEmpty ? '' : ' · $clientName'}',
                email: info?.clientEmail ?? '',
              ),
              option(
                value: _toSeller,
                onChanged: (v) => setState(() => _toSeller = v ?? false),
                title: 'Vendedor${sellerName.isEmpty ? '' : ' · $sellerName'}',
                email: info?.sellerEmail ?? '',
              ),
              const SizedBox(height: 8),
            ],
            // atajo: enviarse el documento a uno mismo
            if ((widget.myEmail ?? '').isNotEmpty && !_extraList.contains(widget.myEmail!.toLowerCase()))
              Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: ActionChip(
                    avatar: const Icon(Icons.person_outline_rounded, size: 18),
                    label: Text('Mi correo · ${widget.myEmail}', overflow: TextOverflow.ellipsis),
                    onPressed: () => setState(() {
                      final cur = _extra.text.trim();
                      _extra.text = cur.isEmpty ? widget.myEmail! : '$cur, ${widget.myEmail}';
                      _error = null;
                    }),
                  ),
                ),
              ),
            TextField(
              controller: _extra,
              keyboardType: TextInputType.emailAddress,
              onChanged: (_) => setState(() => _error = null),
              decoration: InputDecoration(
                labelText: widget.loadTargets == null ? 'Correo' : 'Otro correo (opcional)',
                hintText: 'nombre@correo.com',
                helperText: 'Puedes poner varios, separados por coma',
                border: const OutlineInputBorder(),
                errorText: _error,
              ),
            ),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
        FilledButton.icon(onPressed: _send, icon: const Icon(Icons.send_rounded, size: 18), label: const Text('Enviar')),
      ],
    );
  }
}
