import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// En los campos de texto con relleno alrededor (todos los de la app), solo el renglón del texto recibía el clic: tocar el borde de arriba o de
/// abajo del recuadro no hacía nada y había que insistir. Aquí, cuando un toque cae dentro del recuadro de un campo pero fuera de su renglón,
/// se le da el foco a ese campo, como se espera al tocar cualquier parte del recuadro.
class TapToFocusFix extends StatefulWidget {
  final Widget child;
  const TapToFocusFix({super.key, required this.child});

  @override
  State<TapToFocusFix> createState() => _TapToFocusFixState();
}

class _TapToFocusFixState extends State<TapToFocusFix> {
  static RenderEditable? _findEditable(RenderObject o, int depth) {
    RenderEditable? found;
    o.visitChildren((c) {
      if (found != null) return;
      if (c is RenderEditable) {
        found = c;
      } else if (depth > 0) {
        found = _findEditable(c, depth - 1);
      }
    });
    return found;
  }

  /// El campo de texto (su estado) sobre el que cae el puntero: el renglón del texto o CUALQUIER parte de su recuadro (bordes, iconos, relleno).
  /// Todo TextField de Material va envuelto en una región de toque propia (TextFieldTapRegion) que cubre su recuadro completo; con ella se sabe
  /// exactamente cuándo el clic cayó dentro de un campo, también si está vacío (los buscadores): ahí el renglón de texto casi no mide nada.
  static EditableTextState? _fieldAt(PointerEvent e) {
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(result, e.position, e.viewId);
    for (final entry in result.path) {
      final t = entry.target;
      RenderEditable? ed;
      if (t is RenderEditable) {
        ed = t;
      } else if (t is RenderTapRegion && t.groupId == EditableText && t.hasSize) {
        ed = _findEditable(t, 14);
      }
      var d = ed?.textSelectionDelegate;
      if (d is EditableTextState && !d.widget.readOnly) return d;
      // Un campo VACÍO con título flotante y texto de ayuda: su región de toque solo aparece en la lista de impactos si algún hijo recibe el toque
      // (la etiqueta, o el renglón del texto cuando ya tiene algo escrito). El detector de gestos translúcido de adentro sí aparece siempre:
      // se sube desde cada impacto hasta la región del campo, así cualquier parte del recuadro cuenta, esté vacío o no.
      RenderObject? up = t is RenderObject ? t.parent : null;
      for (var depth = 0; up != null && depth < 40; depth++, up = up.parent) {
        if (up is RenderTapRegion && up.groupId == EditableText && up.hasSize) {
          d = _findEditable(up, 14)?.textSelectionDelegate;
          if (d is EditableTextState && !d.widget.readOnly) return d;
          break;
        }
      }
    }
    return null;
  }

  EditableTextState? _pending; // campo sobre el que se presionó el mouse o el dedo
  Offset? _downAt;

  void _onDown(PointerDownEvent e) {
    // Con el dedo no se pide nada al presionar: en el celular el teclado solo se abre con el toque completo (pedirlo antes lo abría y lo cerraba);
    // se espera a soltar y solo se interviene si el campo no se quedó con el foco.
    // Con el mouse tampoco se pide el foco al presionar: el navegador, al presionar, mueve el foco a la página y le quitaba el foco al campo
    // (el cursor parpadeaba un instante y se iba). Se pide al SOLTAR, cuando el navegador ya terminó con el clic.
    final primary = e.kind == PointerDeviceKind.mouse ? e.buttons == kPrimaryButton : true;
    _pending = primary ? _fieldAt(e) : null;
    _downAt = e.position;
  }

  void _onUp(PointerUpEvent e) {
    final pending = _pending;
    _pending = null;
    if (pending == null || !pending.mounted) return;
    // solo si se soltó sobre el mismo campo (arrastrar de un campo a otro no cambia el foco)
    if (!identical(_fieldAt(e), pending)) return;
    if (e.kind == PointerDeviceKind.mouse) {
      pending.requestKeyboard();
      return;
    }
    // dedo o lápiz: solo un toque (no un arrastre para desplazar la pantalla) y solo si el campo no recibió el foco por sí solo
    final moved = _downAt == null ? 0.0 : (e.position - _downAt!).distance;
    if (moved > 18) return;
    Future.delayed(const Duration(milliseconds: 120), () {
      if (pending.mounted && !pending.widget.focusNode.hasFocus) pending.requestKeyboard();
    });
  }

  @override
  Widget build(BuildContext context) => Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _onDown,
        onPointerUp: _onUp,
        onPointerCancel: (_) => _pending = null,
        child: widget.child,
      );
}
