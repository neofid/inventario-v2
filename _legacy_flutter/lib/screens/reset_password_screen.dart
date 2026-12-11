import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../widgets/password_fields.dart';

/// Abre el cambio de contraseña de la persona que tiene la sesión iniciada (cualquier rol).
void openChangeMyPassword(BuildContext context) {
  Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ResetPasswordScreen()));
}

/// Pantalla para establecer una nueva contraseña.
///
/// Se usa en dos escenarios:
/// - [isRecovery] = true: el usuario llegó desde el enlace de "olvidé mi
///   contraseña" del correo. No hay forma de volver atrás sin completar
///   el cambio (o cerrar sesión).
/// - [isRecovery] = false: el usuario ya tiene sesión iniciada y entra
///   desde Configuración > Cuenta > Cambiar contraseña. Se puede cancelar.
class ResetPasswordScreen extends StatefulWidget {
  final bool isRecovery;
  final VoidCallback? onDone;

  const ResetPasswordScreen({
    super.key,
    this.isRecovery = false,
    this.onDone,
  });

  @override
  State<ResetPasswordScreen> createState() => _ResetPasswordScreenState();
}

class _ResetPasswordScreenState extends State<ResetPasswordScreen> {
  final _formKey = GlobalKey<FormState>();
  final _passCtrl = TextEditingController();
  final _confirmCtrl = TextEditingController();
  bool _obscure = true;
  bool _loading = false;
  String? _error;

  @override
  void dispose() {
    _passCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final bad = passwordPairError(_passCtrl.text, _confirmCtrl.text);
    if (bad != null) {
      setState(() => _error = bad);
      return;
    }
    setState(() { _loading = true; _error = null; });
    try {
      await Supabase.instance.client.auth
          .updateUser(UserAttributes(password: _passCtrl.text));
      if (!mounted) return;
      if (widget.onDone != null) {
        widget.onDone!();
      } else {
        Navigator.of(context).pop(true);
      }
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = _translateError(e.message));
    } catch (e) {
      if (mounted) setState(() => _error = 'Error: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _translateError(String message) {
    final m = message.toLowerCase();
    if (m.contains('should be different from the old password')) {
      return 'La nueva contraseña debe ser distinta a la anterior.';
    }
    if (m.contains('password') && m.contains('at least') && m.contains('character')) {
      return 'La contraseña es demasiado corta.';
    }
    if (m.contains('should contain') || m.contains('required characters')) {
      return 'La contraseña no cumple los requisitos de seguridad.';
    }
    if (m.contains('same password')) {
      return 'La nueva contraseña debe ser distinta a la anterior.';
    }
    if (m.contains('token has expired') || m.contains('invalid') && m.contains('token')) {
      return 'El enlace expiró o ya fue usado. Solicita uno nuevo.';
    }
    if (m.contains('session') && (m.contains('expired') || m.contains('not found') || m.contains('missing'))) {
      return 'La sesión expiró. Vuelve a intentar el proceso.';
    }
    if (m.contains('network') || m.contains('failed host lookup')) {
      return 'Sin conexión a internet. Verifica tu red e intenta de nuevo.';
    }
    return 'No se pudo cambiar la contraseña. Intenta de nuevo.';
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      backgroundColor: colorScheme.surface,
      appBar: widget.isRecovery
          ? null
          : AppBar(title: const Text('Cambiar contraseña')),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Form(
              key: _formKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.isRecovery) ...[
                    const SizedBox(height: 40),
                    Icon(Icons.lock_reset_rounded,
                        size: 56, color: colorScheme.primary),
                    const SizedBox(height: 16),
                    Text('Restablecer contraseña',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.headlineSmall),
                    const SizedBox(height: 8),
                    Text(
                      'Ingresa tu nueva contraseña para continuar.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: colorScheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 32),
                  ] else
                    const SizedBox(height: 12),
                  PasswordPairFields(
                    pass: _passCtrl,
                    confirm: _confirmCtrl,
                    passLabel: 'Nueva contraseña',
                    onChanged: () => setState(() => _error = null),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(_error!,
                        style: TextStyle(color: colorScheme.error, fontSize: 13)),
                  ],
                  const SizedBox(height: 24),
                  FilledButton(
                    onPressed: _loading ? null : _submit,
                    style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14)),
                    child: _loading
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : Text(widget.isRecovery
                            ? 'Guardar y continuar'
                            : 'Guardar cambios'),
                  ),
                  if (!widget.isRecovery) ...[
                    const SizedBox(height: 8),
                    TextButton(
                      onPressed: _loading ? null : () => Navigator.of(context).pop(false),
                      child: const Text('Cancelar'),
                    ),
                  ],
                  if (widget.isRecovery) ...[
                    const SizedBox(height: 8),
                    TextButton(
                      onPressed: _loading
                          ? null
                          : () async {
                              await Supabase.instance.client.auth.signOut();
                            },
                      child: const Text('Cancelar e iniciar sesión de nuevo'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
