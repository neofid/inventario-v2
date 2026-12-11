import 'package:flutter/material.dart';

/// Flechas de subir y bajar para un campo de días (de 1 en 1, entre 1 y [max]). Se usa como suffixIcon del campo:
/// `suffixIcon: DaysArrows(controller: c, max: 30), suffixIconConstraints: DaysArrows.constraints`.
class DaysArrows extends StatelessWidget {
  final TextEditingController controller;
  final int max;
  final int start;
  final VoidCallback? onChanged;
  const DaysArrows({super.key, required this.controller, this.max = 30, this.start = 30, this.onChanged});

  static const constraints = BoxConstraints(minWidth: 34, minHeight: 0);

  void _step(int delta) {
    final cur = int.tryParse(controller.text.trim()) ?? start;
    final next = (cur + delta).clamp(1, max);
    controller.value = TextEditingValue(text: '$next', selection: TextSelection.collapsed(offset: '$next'.length));
    onChanged?.call();
  }

  @override
  Widget build(BuildContext context) => Column(mainAxisSize: MainAxisSize.min, children: [
        InkWell(onTap: () => _step(1), child: const Icon(Icons.keyboard_arrow_up_rounded, size: 22)),
        InkWell(onTap: () => _step(-1), child: const Icon(Icons.keyboard_arrow_down_rounded, size: 22)),
      ]);
}
