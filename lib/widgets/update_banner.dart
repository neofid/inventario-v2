import 'dart:async';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/app_update_stub.dart' if (dart.library.js_interop) '../utils/app_update_web.dart';

/// Avisa cuando hay una versión nueva de la app publicada y la carga con un toque. Así nadie se queda usando una copia vieja
/// guardada por el navegador (en el celular era frecuente no ver los cambios recién publicados).
class UpdateBanner extends StatefulWidget {
  const UpdateBanner({super.key});

  @override
  State<UpdateBanner> createState() => _UpdateBannerState();
}

class _UpdateBannerState extends State<UpdateBanner> with WidgetsBindingObserver {
  final String? _mine = runningBuild();
  Timer? _timer;
  bool _newer = false;
  DateTime? _hiddenAt;
  DateTime _lastActivity = DateTime.now(); // último clic, toque o tecla: con la versión nueva lista, se actualiza sola cuando la persona deja de usar la app
  bool _visible = false; // el aviso se queda a la vista hasta que lo toquen (actualizar) o lo cierren con la X
  DateTime? _lastEditing; // última vez que hubo un campo de texto con el foco (formulario a medias)
  DateTime? _dismissedAt; // última vez que lo cerraron con la X sin actualizar

  /// Hubo un campo de texto en uso hace poco: la persona puede tener un formulario a medias (por ejemplo, fue a WhatsApp a copiar un dato).
  /// En ese caso NUNCA se recarga sola: recargar borra lo escrito y deja la pantalla en negro mientras carga.
  bool get _busy => _lastEditing != null && DateTime.now().difference(_lastEditing!) < const Duration(minutes: 20);

  void _onFocus() {
    if (FocusManager.instance.primaryFocus?.context?.findAncestorStateOfType<EditableTextState>() != null) _lastEditing = DateTime.now();
  }

  @override
  void initState() {
    super.initState();
    if (_mine == null) return; // solo en la versión web publicada
    WidgetsBinding.instance.addObserver(this);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    FocusManager.instance.addListener(_onFocus);
    Future<void>.delayed(const Duration(seconds: 15), _check);
    _timer = Timer.periodic(const Duration(minutes: 1), (_) => _tick());
  }

  void _onPointer(PointerEvent e) => _lastActivity = DateTime.now();

  int _ticks = 0;

  /// Cada minuto: revisa si hay versión nueva (cada 3). Si ya la hay y la persona no está escribiendo ni con un
  /// formulario a medias, el aviso aparece -- ya sea porque lleva un rato sin tocar la app, o porque lo había
  /// cerrado con la X hace más de 5 minutos sin llegar a actualizar (no se queda sin avisar para siempre).
  Future<void> _tick() async {
    _ticks++;
    if (_ticks % 3 == 0 || !_newer) await _check();
    if (!mounted || !_newer || _visible) return;
    final idle = DateTime.now().difference(_lastActivity);
    final typing = FocusManager.instance.primaryFocus?.context?.findAncestorStateOfType<EditableTextState>() != null;
    final dueToIdle = idle > const Duration(minutes: 2);
    final dueToDismiss = _dismissedAt != null && DateTime.now().difference(_dismissedAt!) > const Duration(minutes: 5);
    if ((dueToIdle || dueToDismiss) && !typing && !_busy) setState(() => _visible = true);
  }

  void _dismiss() => setState(() {
        _visible = false;
        _dismissedAt = DateTime.now();
      });

  @override
  void dispose() {
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    FocusManager.instance.removeListener(_onFocus);
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) {
      _hiddenAt ??= DateTime.now();
    } else if (state == AppLifecycleState.resumed) {
      final away = _hiddenAt == null ? Duration.zero : DateTime.now().difference(_hiddenAt!);
      _hiddenAt = null;
      // al volver a la pestaña o a la app; si estuvo fuera un rato y hay versión nueva, se carga sola, salvo que haya un formulario a medias
      // (en ese caso solo se muestra el aviso y la persona actualiza cuando termine)
      _check().then((_) {
        if (!mounted || !_newer || away <= const Duration(seconds: 45)) return;
        // NUNCA se recarga sola al volver: recargar deja la pantalla en negro y borra lo que la persona tenía a medias (por ejemplo, al ir a WhatsApp
        // a copiar un dato). Se muestra el aviso y se queda a la vista hasta que lo toque o lo cierre.
        setState(() => _visible = true);
      });
    }
  }

  Future<void> _check() async {
    final latest = await latestBuild();
    if (!mounted || latest == null || _mine == null) return;
    // en la pantalla de inicio de sesión no hay nada que perder: se actualiza de una vez
    if (latest != _mine && Supabase.instance.client.auth.currentSession == null) {
      reloadApp();
      return;
    }
    // Antes el aviso se ocultaba solo a los pocos segundos: si nadie alcanzaba a verlo (o a tocarlo), la
    // sesión seguía corriendo la copia vieja el resto del día -- sin enterarse de que ya no es la misma versión
    // que ve el resto (y, si el backend cambió algo en el medio, podía llegar a mostrar datos inconsistentes).
    // Ahora se queda a la vista hasta que alguien lo toca (para actualizar) o lo cierra con la X.
    if (latest != _mine && !_newer) {
      setState(() {
        _newer = true;
        _visible = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    return Directionality(
      textDirection: TextDirection.ltr,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Material(
            elevation: 6,
            color: const Color(0xFFF2600C),
            borderRadius: BorderRadius.circular(14),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: reloadApp,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                child: Row(children: [
                  const Icon(Icons.system_update_alt_rounded, color: Colors.white),
                  const SizedBox(width: 10),
                  const Expanded(child: Text('Hay una versión nueva de la app. Toca para actualizar.', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13.5))),
                  const Text('ACTUALIZAR', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 12.5)),
                  const SizedBox(width: 6),
                  InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: _dismiss,
                    child: const Padding(padding: EdgeInsets.all(4), child: Icon(Icons.close_rounded, color: Colors.white, size: 18)),
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
