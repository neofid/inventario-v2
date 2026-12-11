import '../utils/login_name.dart';
import '../utils/viewport_fix_stub.dart' if (dart.library.js_interop) '../utils/viewport_fix_web.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show TextInput, AutofillHints;
import 'package:shared_preferences/shared_preferences.dart';
import '../services/auth_service.dart';
import '../theme/app_theme.dart';

const _kDiservencaOrange = Color(0xFFE96B10);

class LoginScreen extends StatefulWidget {
  final bool initialRegister;
  final String? whatsappPhone;
  const LoginScreen({super.key, this.initialRegister = false, this.whatsappPhone});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _emailCtrl       = TextEditingController();
  final _passCtrl        = TextEditingController();
  final _displayNameCtrl = TextEditingController();
  late bool _isRegister = widget.initialRegister;
  bool _loading    = false;
  bool _obscure    = true;
  final _emailFocus = FocusNode();
  final _passFocus = FocusNode();
  // el ojo no toma el foco: si lo tomara, el campo de la contraseña lo perdería, el teclado del celular se cerraría
  // y la pantalla se quedaría con la franja blanca del tamaño del teclado
  final _eyeFocus = FocusNode(canRequestFocus: false, skipTraversal: true);

  @override
  void initState() {
    super.initState();
    // al cerrarse el teclado (o salir de un campo) se reacomoda la pantalla: evita la franja blanca en Chrome del celular
    for (final f in [_emailFocus, _passFocus]) {
      f.addListener(() {
        if (f.hasFocus) return;
        // solo si ningún campo recibe el foco (al pasar de uno a otro no se toca la pantalla: el teclado se queda abierto)
        Future<void>.delayed(const Duration(milliseconds: 250), () {
          if (mounted && !_emailFocus.hasFocus && !_passFocus.hasFocus) nudgeViewport();
        });
      });
    }
  }

  /// El campo se queda siempre como contraseña (si cambiara a texto, el navegador lo recrea y en el celular el teclado se cierra):
  /// «ver» muestra lo escrito en una línea debajo del campo, sin tocar el teclado ni el foco.
  void _toggleObscure() => setState(() => _obscure = !_obscure);
  String? _error;
  String? _successMsg;

  @override
  void dispose() {
    _emailFocus.dispose();
    _passFocus.dispose();
    _eyeFocus.dispose();
    _emailCtrl.dispose();
    _passCtrl.dispose();
    _displayNameCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() { _loading = true; _error = null; _successMsg = null; });

    try {
      if (_isRegister) {
        final res = await AuthService.signUp(
          email: _emailCtrl.text.trim(),
          password: _passCtrl.text,
        );
        // Guardar nombre de usuario pendiente para cuando confirme el correo
        final name = _displayNameCtrl.text.trim();
        if (name.isNotEmpty) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString('pending_display_name', name);
        }
        if (widget.whatsappPhone != null && widget.whatsappPhone!.isNotEmpty) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString('pending_whatsapp_phone', widget.whatsappPhone!);
        }
        if (res.user == null && mounted) {
          setState(() => _error = 'Revisa tu correo para confirmar el registro.');
        }
      } else {
        await AuthService.signIn(
          email: loginToEmail(_emailCtrl.text), // sin @ = nombre de usuario (cuentas sin correo)
          password: _passCtrl.text,
        );
        TextInput.finishAutofillContext(); // el navegador ofrece guardar la contraseña (Llavero de iCloud)
      }
    } on Exception catch (e) {
      if (mounted) setState(() => _error = _translateAuthError(e.toString()));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _translateAuthError(String msg) {
    final m = msg.toLowerCase();
    if (m.contains('invalid login credentials')) {
      return 'Correo, usuario o contraseña incorrectos.';
    }
    if (m.contains('email not confirmed')) {
      return 'Confirma tu correo antes de iniciar sesión.';
    }
    if (m.contains('already registered') || m.contains('user already exists')) {
      return 'Este correo ya está registrado.';
    }
    if (m.contains('password') && m.contains('at least') && m.contains('character')) {
      return 'La contraseña es demasiado corta.';
    }
    if (m.contains('unable to validate email') || m.contains('invalid email')) {
      return 'El correo ingresado no es válido.';
    }
    if (m.contains('rate limit') || m.contains('too many requests')) {
      return 'Demasiados intentos. Espera unos minutos e intenta de nuevo.';
    }
    if (m.contains('network') || m.contains('failed host lookup') || m.contains('socketexception')) {
      return 'Sin conexión a internet. Verifica tu red e intenta de nuevo.';
    }
    if (m.contains('user not found')) {
      return 'No existe una cuenta con ese correo.';
    }
    return 'No se pudo completar la solicitud. Intenta de nuevo.';
  }

  Future<void> _forgotPassword() async {
    final email = _emailCtrl.text.trim();
    if (email.isNotEmpty && !email.contains('@')) {
      setState(() => _error = 'Las cuentas con usuario no tienen correo: pide a tu administrador que cambie tu contraseña.');
      return;
    }
    if (email.isEmpty) {
      setState(() => _error = 'Ingresa tu correo para recuperar la contraseña.');
      return;
    }
    setState(() { _loading = true; _error = null; _successMsg = null; });
    try {
      await AuthService.resetPassword(email);
      if (mounted) {
        setState(() => _successMsg = 'Revisa tu correo. Te enviamos un enlace para restablecer tu contraseña.');
      }
    } on Exception catch (e) {
      if (mounted) setState(() => _error = _translateAuthError(e.toString()));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Marca de Diservenca (logo "D" naranja + su paleta) en vez del look
    // genérico "Sistema de Inventario", para el acceso que se comparte
    // con clientes potenciales.
    return Theme(
      data: AppTheme.light(_kDiservencaOrange),
      child: Builder(builder: (context) => _buildBody(context)),
    );
  }

  Widget _buildBody(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      backgroundColor: Theme.of(context).brightness == Brightness.light ? Colors.white : colorScheme.surface,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                // Logo completo de Diservenca (incluye el nombre y "Calidad y servicio")
                Image.asset(
                  'assets/diservenca_logo.png',
                  width: 280,
                  fit: BoxFit.contain,
                  semanticLabel: 'Diservenca - Calidad y servicio',
                ),
                const SizedBox(height: 22),
                Text(
                  _isRegister ? 'Crea tu cuenta' : 'Inicia sesión para continuar',
                  style: TextStyle(fontSize: 14, color: colorScheme.onSurfaceVariant),
                ),
                const SizedBox(height: 36),

                Card(
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                    side: BorderSide(color: colorScheme.outlineVariant.withAlpha(80)),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: AutofillGroup(
                      child: Form(
                      key: _formKey,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Nombre de usuario (solo en registro)
                          if (_isRegister) ...[
                            TextFormField(
                              controller: _displayNameCtrl,
                              textInputAction: TextInputAction.next,
                              textCapitalization: TextCapitalization.words,
                              decoration: InputDecoration(
                                labelText: 'Nombre de usuario',
                                prefixIcon: const Icon(Icons.person_outline_rounded),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              validator: (v) {
                                if (_isRegister && (v == null || v.trim().isEmpty)) {
                                  return 'Ingresa tu nombre';
                                }
                                return null;
                              },
                            ),
                            const SizedBox(height: 16),
                          ],

                          // Email
                          TextFormField(
                            controller: _emailCtrl,
                            focusNode: _emailFocus,
                            keyboardType: TextInputType.emailAddress,
                            autofillHints: const [AutofillHints.username, AutofillHints.email],
                            textInputAction: TextInputAction.next,
                            decoration: InputDecoration(
                              labelText: _isRegister ? 'Correo electrónico' : 'Correo o usuario',
                              prefixIcon: Icon(_isRegister ? Icons.email_outlined : Icons.person_outline_rounded),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            validator: (v) {
                              if (v == null || v.trim().isEmpty) return _isRegister ? 'Ingresa tu correo' : 'Ingresa tu correo o usuario';
                              if (_isRegister && !v.contains('@')) return 'Correo inválido';
                              return null;
                            },
                          ),
                          const SizedBox(height: 16),

                          // Contraseña
                          TextFormField(
                            controller: _passCtrl,
                            focusNode: _passFocus,
                            obscureText: true,
                            onChanged: (_) {
                              if (!_obscure) setState(() {});
                            },
                            autofillHints: [_isRegister ? AutofillHints.newPassword : AutofillHints.password],
                            textInputAction: TextInputAction.done,
                            onFieldSubmitted: (_) => _submit(),
                            decoration: InputDecoration(
                              labelText: 'Contraseña',
                              helperText: _obscure || _passCtrl.text.isEmpty ? null : _passCtrl.text,
                              helperMaxLines: 2,
                              helperStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, letterSpacing: 1.2),
                              prefixIcon: const Icon(Icons.lock_outline_rounded),
                              suffixIcon: IconButton(
                                focusNode: _eyeFocus,
                                icon: Icon(_obscure
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined),
                                onPressed: _toggleObscure,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            validator: (v) {
                              if (v == null || v.isEmpty) return 'Ingresa tu contraseña';
                              if (_isRegister && v.length < 6) return 'Mínimo 6 caracteres';
                              return null;
                            },
                          ),

                          if (!_isRegister) ...[
                            Align(
                              alignment: Alignment.centerRight,
                              child: TextButton(
                                onPressed: _loading ? null : _forgotPassword,
                                style: TextButton.styleFrom(
                                  foregroundColor: colorScheme.primary,
                                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                                  minimumSize: Size.zero,
                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                ),
                                child: const Text('¿Olvidaste tu contraseña?',
                                    style: TextStyle(fontSize: 13)),
                              ),
                            ),
                          ],

                          if (_successMsg != null) ...[
                            const SizedBox(height: 14),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                              decoration: BoxDecoration(
                                color: colorScheme.secondaryContainer,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Row(
                                children: [
                                  Icon(Icons.check_circle_outline_rounded,
                                      size: 18, color: colorScheme.onSecondaryContainer),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      _successMsg!,
                                      style: TextStyle(
                                        color: colorScheme.onSecondaryContainer,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          if (_error != null) ...[
                            const SizedBox(height: 14),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                              decoration: BoxDecoration(
                                color: colorScheme.errorContainer,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Row(
                                children: [
                                  Icon(Icons.error_outline_rounded,
                                      size: 18, color: colorScheme.onErrorContainer),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      _error!,
                                      style: TextStyle(
                                        color: colorScheme.onErrorContainer,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],

                          const SizedBox(height: 24),

                          FilledButton(
                            onPressed: _loading ? null : _submit,
                            style: FilledButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            child: _loading
                                ? const SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2, color: Colors.white),
                                  )
                                : Text(
                                    _isRegister ? 'Crear cuenta' : 'Iniciar sesión',
                                    style: const TextStyle(
                                        fontSize: 16, fontWeight: FontWeight.w600),
                                  ),
                          ),
                        ],
                      ),
                    ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
