import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import '../services/supabase_service.dart';
import '../utils/diag_stub.dart' if (dart.library.js_interop) '../utils/diag_web.dart';
import '../utils/viewport_fix_stub.dart' if (dart.library.js_interop) '../utils/viewport_fix_web.dart';

/// En el navegador del iPhone (Safari/Chrome), al volver de la cámara o de la galería el tamaño de la ventana puede quedar con el espacio
/// del teclado aunque ya no haya teclado: la pantalla se corta y queda una franja blanca. Si no hay un campo de texto activo en la página,
/// se ignora ese espacio de teclado residual para que todo se acomode a pantalla completa.
class KeyboardInsetGuard extends StatefulWidget {
  final Widget child;
  const KeyboardInsetGuard({super.key, required this.child});

  @override
  State<KeyboardInsetGuard> createState() => _KeyboardInsetGuardState();
}

class _KeyboardInsetGuardState extends State<KeyboardInsetGuard> {
  Timer? _timer;
  bool _open = true;
  DateTime _lastAct = DateTime.now(); // último toque: no se toca nada mientras la persona está usando la pantalla
  void _onPointer(PointerEvent e) => _lastAct = DateTime.now();

  @override
  void initState() {
    super.initState();
    if (!kIsWeb) return;
    _timer = Timer.periodic(const Duration(milliseconds: 350), (_) => _check());
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    FocusManager.instance.addListener(_onFocus);
  }

  @override
  void dispose() {
    _timer?.cancel();
    if (kIsWeb) {
      FocusManager.instance.removeListener(_onFocus);
      GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    }
    super.dispose();
  }

  void _onFocus() {
    _lastAct = DateTime.now();
    _check();
  }

  int _diagTick = 0;

  /// Envía al registro de errores lo que anotó el monitor de congelamientos (cada ~2 s, sin bloquear nada).
  void _flushDiag() {
    if (++_diagTick % 6 != 0) return;
    for (final r in takeDiagReports()) {
      SupabaseService.logClientError('diag', r);
    }
  }

  void _check() {
    _flushDiag();
    // Se ignora el espacio de teclado residual (iPhone, al volver de la cámara) solo si NO hay un campo de texto con el foco, la página no tiene
    // un input activo y la persona lleva un rato sin tocar. Mientras se usa la pantalla (cortar, pegar, cambiar de campo) no se toca nada.
    final flutterEditing = FocusManager.instance.primaryFocus?.context?.findAncestorStateOfType<EditableTextState>() != null;
    final idle = DateTime.now().difference(_lastAct) > const Duration(milliseconds: 1800);
    final now = flutterEditing || !idle;
    if (now != _open && mounted) setState(() => _open = now);
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    if (!kIsWeb || _open || mq.viewInsets.bottom == 0) return widget.child;
    return MediaQuery(data: mq.copyWith(viewInsets: mq.viewInsets.copyWith(bottom: 0)), child: widget.child);
  }
}
