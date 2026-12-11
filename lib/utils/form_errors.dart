import 'package:flutter/material.dart';

/// Lleva la pantalla al primer campo con error de un formulario (y avisa). En el celular el formulario es largo: si el campo inválido queda fuera de
/// pantalla, el botón «Guardar» parecía no hacer nada. Devuelve el texto del error encontrado (o null si no hay).
String? scrollToFirstFormError(BuildContext? formContext) {
  if (formContext == null) return null;
  FormFieldState<dynamic>? found;
  void visit(Element e) {
    if (found != null) return;
    if (e is StatefulElement && e.state is FormFieldState && (e.state as FormFieldState).hasError) {
      found = e.state as FormFieldState;
      return;
    }
    e.visitChildren(visit);
  }

  (formContext as Element).visitChildren(visit);
  final f = found;
  if (f == null) return null;
  Scrollable.ensureVisible(f.context, alignment: 0.15, duration: const Duration(milliseconds: 300));
  return f.errorText;
}
