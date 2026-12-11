import 'package:flutter/material.dart';
import '../utils/viewport_fix_stub.dart' if (dart.library.js_interop) '../utils/viewport_fix_web.dart';

/// Mínimo de caracteres de una contraseña nueva.
const kMinPasswordLength = 8;

/// Mensaje de lo que falta para poder guardar la contraseña (null = todo bien).
String? passwordPairError(String pass, String confirm) {
  if (pass.length < kMinPasswordLength) return 'La contraseña debe tener al menos $kMinPasswordLength caracteres.';
  if (pass != confirm) return 'Las dos contraseñas no coinciden.';
  return null;
}

/// Contraseña + confirmación, cada una con su ojo para ver lo escrito: así quien la escribe comprueba que puso la que necesitaba.
class PasswordPairFields extends StatefulWidget {
  final TextEditingController pass;
  final TextEditingController confirm;
  final String passLabel;
  final String confirmLabel;
  final VoidCallback? onChanged;

  const PasswordPairFields({
    super.key,
    required this.pass,
    required this.confirm,
    this.passLabel = 'Contraseña',
    this.confirmLabel = 'Confirmar contraseña',
    this.onChanged,
  });

  @override
  State<PasswordPairFields> createState() => _PasswordPairFieldsState();
}

class _PasswordPairFieldsState extends State<PasswordPairFields> {
  bool _showPass = false;
  bool _showConfirm = false;
  final _passFocus = FocusNode();
  final _confirmFocus = FocusNode();
  final _eyeFocus = FocusNode(canRequestFocus: false, skipTraversal: true); // el ojo no le quita el foco al campo (el teclado del celular no se cierra)

  @override
  void initState() {
    super.initState();
    for (final f in [_passFocus, _confirmFocus]) {
      f.addListener(() {
        if (f.hasFocus) return;
        Future<void>.delayed(const Duration(milliseconds: 250), () {
          if (mounted && !_passFocus.hasFocus && !_confirmFocus.hasFocus) nudgeViewport();
        });
      });
    }
  }

  @override
  void dispose() {
    _passFocus.dispose();
    _confirmFocus.dispose();
    _eyeFocus.dispose();
    super.dispose();
  }

  void _toggle(bool pass) {
    final node = pass ? _passFocus : _confirmFocus;
    final had = node.hasFocus;
    setState(() => pass ? _showPass = !_showPass : _showConfirm = !_showConfirm);
    if (had) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) node.requestFocus();
      });
    }
  }

  Widget _eye(bool shown, VoidCallback toggle) => IconButton(
        focusNode: _eyeFocus,
        tooltip: shown ? 'Ocultar' : 'Ver lo que escribí',
        icon: Icon(shown ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 20),
        onPressed: toggle,
      );

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = widget.pass.text, c = widget.confirm.text;
    String? hint;
    Color hintColor = cs.onSurfaceVariant;
    if (c.isNotEmpty) {
      if (p == c) {
        hint = 'Las contraseñas coinciden';
        hintColor = const Color(0xFF16A34A);
      } else {
        hint = 'Las contraseñas no coinciden';
        hintColor = cs.error;
      }
    } else if (p.isNotEmpty && p.length < kMinPasswordLength) {
      hint = 'Mínimo $kMinPasswordLength caracteres (${p.length}/$kMinPasswordLength)';
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      TextField(
        controller: widget.pass,
        focusNode: _passFocus,
        obscureText: !_showPass,
        decoration: InputDecoration(labelText: '${widget.passLabel} (mín. $kMinPasswordLength caracteres)', suffixIcon: _eye(_showPass, () => _toggle(true))),
        onChanged: (_) {
          setState(() {});
          widget.onChanged?.call();
        },
      ),
      const SizedBox(height: 10),
      TextField(
        controller: widget.confirm,
        focusNode: _confirmFocus,
        obscureText: !_showConfirm,
        decoration: InputDecoration(labelText: widget.confirmLabel, suffixIcon: _eye(_showConfirm, () => _toggle(false))),
        onChanged: (_) {
          setState(() {});
          widget.onChanged?.call();
        },
      ),
      if (hint != null)
        Padding(
          padding: const EdgeInsets.only(top: 4, left: 2),
          child: Text(hint, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: hintColor)),
        ),
    ]);
  }
}

/// Cuadro para que el administrador ponga una contraseña nueva a una persona que la olvidó. Devuelve la contraseña, o null si cancela.
Future<String?> showAdminPasswordDialog(BuildContext context, String personName) {
  final pass = TextEditingController();
  final confirm = TextEditingController();
  String? error;
  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setD) => AlertDialog(
        title: Text('Nueva contraseña para $personName'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              PasswordPairFields(pass: pass, confirm: confirm, passLabel: 'Nueva contraseña', onChanged: () => setD(() => error = null)),
              if (error != null)
                Padding(padding: const EdgeInsets.only(top: 8), child: Text(error!, style: TextStyle(color: Theme.of(ctx).colorScheme.error, fontSize: 12.5))),
              const SizedBox(height: 10),
              Text('La persona podrá cambiarla cuando entre, desde su cuenta.', style: TextStyle(fontSize: 12, color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(
            onPressed: () {
              final e = passwordPairError(pass.text, confirm.text);
              if (e != null) {
                setD(() => error = e);
                return;
              }
              Navigator.pop(ctx, pass.text);
            },
            child: const Text('Guardar'),
          ),
        ],
      ),
    ),
  ).whenComplete(() {
    pass.dispose();
    confirm.dispose();
  });
}
