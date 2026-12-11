import 'package:flutter/material.dart';
import '../services/auth_service.dart';
import '../theme/app_theme.dart';
import '../utils/face_id_stub.dart' if (dart.library.js_interop) '../utils/face_id_web.dart';

class LockScreen extends StatefulWidget {
  final VoidCallback onUnlocked;

  const LockScreen({super.key, required this.onUnlocked});

  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> {
  String _enteredPin = '';
  bool _isError = false;
  bool _isVerifying = false;
  String? _faceCred; // llave de Face ID de este dispositivo
  bool _faceReady = false;

  @override
  void initState() {
    super.initState();
    _initFaceId();
  }

  Future<void> _initFaceId() async {
    final cred = await AuthService.getFaceIdCredential();
    if (cred == null) return;
    final ok = await faceIdSupported();
    if (!mounted || !ok) return;
    setState(() {
      _faceCred = cred;
      _faceReady = true;
    });
    _tryFaceId(); // si el navegador lo permite sin tocar nada, entra directo; si no, queda el botón
  }

  Future<void> _tryFaceId() async {
    final cred = _faceCred;
    if (cred == null) return;
    final ok = await faceIdAuthenticate(cred);
    if (ok && mounted) widget.onUnlocked();
  }

  void _onNumberTap(String number) {
    if (_enteredPin.length >= 4) return;

    setState(() {
      _enteredPin += number;
      _isError = false;
    });

    if (_enteredPin.length == 4) {
      // Pequeño delay para que se vea el último círculo lleno
      Future.delayed(const Duration(milliseconds: 300), () {
        setState(() => _isVerifying = true);
        _verifyPin();
      });
    }
  }

  void _onDelete() {
    if (_enteredPin.isEmpty) return;
    setState(() {
      _enteredPin = _enteredPin.substring(0, _enteredPin.length - 1);
      _isError = false;
    });
  }

  Future<void> _verifyPin() async {
    final isValid = await AuthService.verifyPin(_enteredPin);
    if (isValid) {
      widget.onUnlocked();
    } else {
      setState(() {
        _isError = true;
        _isVerifying = false;
        _enteredPin = '';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      body: Container(
        width: double.infinity,
        decoration: const BoxDecoration(gradient: AppTheme.primaryGradient),
        child: SafeArea(
          child: Column(
            children: [
              const Spacer(flex: 2),
              // Icono
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: Colors.white.withAlpha(20),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.lock_outline_rounded,
                    color: Colors.white, size: 48),
              ),
              const SizedBox(height: 24),
              const Text(
                'Ingresa tu PIN',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              if (_isError)
                const Text(
                  'PIN incorrecto, intenta de nuevo',
                  style: TextStyle(color: Colors.redAccent, fontSize: 14),
                )
              else
                const Text(
                  'Ingresa 4 dígitos para continuar',
                  style: TextStyle(color: Colors.white70, fontSize: 14),
                ),
              const SizedBox(height: 32),
              // Indicadores de PIN
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(4, (index) {
                  final isFilled = _isVerifying || index < _enteredPin.length;
                  return Container(
                    margin: const EdgeInsets.symmetric(horizontal: 10),
                    width: 18,
                    height: 18,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: isFilled
                          ? Colors.white
                          : Colors.white.withAlpha(40),
                      border: Border.all(
                          color: _isError
                              ? Colors.redAccent
                              : Colors.white.withAlpha(100),
                          width: 2),
                    ),
                  );
                }),
              ),
              const SizedBox(height: 24),
              // Loading mientras verifica
              if (_isVerifying)
                const Column(
                  children: [
                    SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.5,
                        valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                      ),
                    ),
                    SizedBox(height: 10),
                    Text(
                      'Verificando...',
                      style: TextStyle(color: Colors.white70, fontSize: 13),
                    ),
                  ],
                ),
              const Spacer(flex: 1),
              // Teclado numérico
              _buildNumpad(colorScheme),
              const SizedBox(height: 20),
              const Spacer(flex: 1),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildNumpad(ColorScheme colorScheme) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 48),
      child: Column(
        children: [
          for (var row in [
            ['1', '2', '3'],
            ['4', '5', '6'],
            ['7', '8', '9'],
            ['', '0', 'del'],
          ])
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: row.map((key) {
                  if (key.isEmpty) {
                    if (_faceReady) {
                      return _buildKeyButton(
                        child: const Icon(Icons.face_rounded, color: Colors.white, size: 30),
                        onTap: _tryFaceId,
                      );
                    }
                    return const SizedBox(width: 72, height: 72);
                  }
                  if (key == 'del') {
                    return _buildKeyButton(
                      child: const Icon(Icons.backspace_outlined,
                          color: Colors.white, size: 24),
                      onTap: _onDelete,
                    );
                  }
                  return _buildKeyButton(
                    child: Text(
                      key,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 28,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    onTap: () => _onNumberTap(key),
                  );
                }).toList(),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildKeyButton(
      {required Widget child, required VoidCallback onTap}) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(36),
      child: Container(
        width: 72,
        height: 72,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.white.withAlpha(15),
          border: Border.all(color: Colors.white.withAlpha(30)),
        ),
        child: Center(child: child),
      ),
    );
  }
}
