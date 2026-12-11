import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Cantidad del artículo: se puede escribir directamente (además de las flechas + y −). Al entrar se selecciona todo; Enter vuelve al buscador.
class QtyField extends StatefulWidget {
  final int value;
  final ValueChanged<int> onChanged;
  final FocusNode focusNode;
  final VoidCallback onSubmit;
  const QtyField({required this.value, required this.onChanged, required this.focusNode, required this.onSubmit});

  @override
  State<QtyField> createState() => _QtyFieldState();
}

class _QtyFieldState extends State<QtyField> {
  late final TextEditingController _c = TextEditingController(text: '${widget.value}');

  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_onFocus);
  }

  void _onFocus() {
    if (widget.focusNode.hasFocus) {
      _c.selection = TextSelection(baseOffset: 0, extentOffset: _c.text.length);
    } else {
      final n = int.tryParse(_c.text);
      if (n == null || n < 1) _c.text = '${widget.value}';
    }
  }

  @override
  void didUpdateWidget(covariant QtyField old) {
    super.didUpdateWidget(old);
    if (!widget.focusNode.hasFocus && _c.text != '${widget.value}') _c.text = '${widget.value}';
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_onFocus);
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 54,
        child: TextField(
          controller: _c,
          focusNode: widget.focusNode,
          textAlign: TextAlign.center,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(5)],
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
          decoration: const InputDecoration(isDense: true, contentPadding: EdgeInsets.symmetric(horizontal: 4, vertical: 8), border: OutlineInputBorder()),
          onChanged: (t) {
            final n = int.tryParse(t);
            if (n != null && n >= 1) widget.onChanged(n);
          },
          onEditingComplete: widget.onSubmit,
        ),
      );
}
