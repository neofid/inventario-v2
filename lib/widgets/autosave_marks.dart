import 'dart:async';
import 'package:flutter/material.dart';

enum AutoState { idle, saving, saved, error }

/// Marca de autoguardado EN el campo: borde verde y un check al final, con la etiqueta «Email · Guardado ✓».
/// Mientras guarda, borde naranja y un círculo girando; si falla, borde rojo con «!» y el motivo debajo.
/// El verde se quita solo a los 6 segundos.
class AutoMarks {
  final VoidCallback onChange;
  AutoMarks(this.onChange);

  final Map<String, AutoState> _s = {};
  final Map<String, String> _m = {};
  final Map<String, Timer> _t = {};

  static const _green = Color(0xFF1E9E5A);
  static const _red = Color(0xFFD32F2F);
  static const _orange = Color(0xFFE96B10);

  void set(Iterable<String> keys, AutoState st, {String? message}) {
    for (final k in keys) {
      _t.remove(k)?.cancel();
      _s[k] = st;
      if (message != null) {
        _m[k] = message;
      } else {
        _m.remove(k);
      }
      if (st == AutoState.saved) {
        _t[k] = Timer(const Duration(seconds: 6), () {
          _s.remove(k);
          _t.remove(k);
          onChange();
        });
      }
    }
    onChange();
  }

  void dispose() {
    for (final t in _t.values) {
      t.cancel();
    }
    _t.clear();
  }

  InputDecoration decorate(String key, InputDecoration base) {
    final st = _s[key] ?? AutoState.idle;
    if (st == AutoState.idle) return base;
    final color = st == AutoState.saved ? _green : (st == AutoState.error ? _red : _orange);
    final tag = st == AutoState.saved ? 'Guardado ✓' : (st == AutoState.saving ? 'Guardando…' : 'No se guardó');
    final border = OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: color, width: 2));
    final Widget icon = st == AutoState.saving
        ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: color))
        : Container(
            width: 22,
            height: 22,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            child: st == AutoState.saved
                ? const Icon(Icons.check_rounded, size: 15, color: Colors.white)
                : const Center(child: Text('!', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 14, height: 1))),
          );
    final label = base.labelText;
    return base.copyWith(
      labelText: label == null ? null : '$label · $tag',
      labelStyle: TextStyle(color: color, fontWeight: FontWeight.w700),
      floatingLabelStyle: TextStyle(color: color, fontWeight: FontWeight.w700),
      filled: true,
      fillColor: color.withAlpha(st == AutoState.saved ? 20 : 12),
      enabledBorder: border,
      focusedBorder: border,
      errorBorder: border,
      focusedErrorBorder: border,
      errorText: st == AutoState.error ? (_m[key] ?? 'No se guardó') : null,
      suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
        Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: icon),
        if (base.suffixIcon != null) base.suffixIcon!,
      ]),
    );
  }
}
