import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../utils/cash_denominations.dart';
import '../utils/thousands_formatter.dart';

/// Campo expandible para capturar el conteo de billetes por denominación
/// (ej: "5 billetes de 100.000 pesos"), y calcular el total automáticamente.
class BillBreakdownField extends StatefulWidget {
  final String currency;
  final ValueChanged<Map<int, int>> onChanged;
  final ValueChanged<double>? onUseTotal;
  final double? amount;
  /// Permite que el diálogo que contiene este campo lo recoja
  /// programáticamente (por ejemplo, al pasar el foco a otro campo del
  /// formulario) sin depender de que el usuario toque el título de nuevo.
  final ExpansibleController? expansionController;
  final bool optional; // sin el asterisco de obligatorio
  final bool initiallyExpanded;
  final VoidCallback? onInputFocus; // se avisa cuando el usuario entra a escribir en una denominación

  /// Conteo con el que arranca (para retomar uno guardado): cuántos billetes de cada denominación.
  final Map<int, int>? initialCounts;

  const BillBreakdownField({
    super.key,
    required this.currency,
    required this.onChanged,
    this.onUseTotal,
    this.amount,
    this.expansionController,
    this.optional = false,
    this.initiallyExpanded = true,
    this.onInputFocus,
    this.initialCounts,
  });

  @override
  State<BillBreakdownField> createState() => _BillBreakdownFieldState();
}

class _BillBreakdownFieldState extends State<BillBreakdownField> {
  late Map<int, TextEditingController> _controllers;
  late Map<int, FocusNode> _focusNodes;

  @override
  void initState() {
    super.initState();
    _rebuildControllers();
  }

  @override
  void didUpdateWidget(covariant BillBreakdownField old) {
    super.didUpdateWidget(old);
    if (old.currency != widget.currency) {
      for (final c in _controllers.values) {
        c.dispose();
      }
      for (final f in _focusNodes.values) {
        f.dispose();
      }
      setState(_rebuildControllers);
    }
  }

  void _rebuildControllers() {
    _controllers = {
      for (final d in denominationsFor(widget.currency))
        d: TextEditingController(text: (widget.initialCounts?[d] ?? 0) > 0 ? '${widget.initialCounts![d]}' : '')
    };
    _focusNodes = {
      for (final d in denominationsFor(widget.currency))
        d: FocusNode()..addListener(() {
            if (_focusNodes[d]?.hasFocus ?? false) widget.onInputFocus?.call();
          })
    };
  }

  void _moveFocus(int denom, int direction) {
    final denoms = denominationsFor(widget.currency);
    final index = denoms.indexOf(denom);
    final targetIndex = index + direction;
    if (targetIndex < 0 || targetIndex >= denoms.length) return;
    final targetNode = _focusNodes[denoms[targetIndex]];
    if (targetNode != null) {
      targetNode.requestFocus();
      final ctrl = _controllers[denoms[targetIndex]]!;
      ctrl.selection = TextSelection(baseOffset: 0, extentOffset: ctrl.text.length);
    }
  }

  Map<int, int> get _counts {
    final counts = <int, int>{};
    _controllers.forEach((d, c) {
      final v = int.tryParse(c.text.replaceAll('.', '')) ?? 0;
      if (v > 0) counts[d] = v;
    });
    return counts;
  }

  double get _total => breakdownTotal(_counts);

  void _handleChange() {
    setState(() {});
    widget.onChanged(_counts);
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    for (final f in _focusNodes.values) {
      f.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final symbol = widget.currency == 'COP' ? 'COP \$' : '\$';
    final intFmt = NumberFormat('#,##0', 'es');
    final decFmt = NumberFormat('#,##0.00', 'es');

    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        controller: widget.expansionController,
        initiallyExpanded: widget.initiallyExpanded,
        maintainState: true, // al cerrarlo no se pierde lo contado
        // Al abrir el detalle de billetes se cierra el teclado (si estaba
        // abierto por otro campo), para que en celular no se coman entre sí
        // el teclado y el desglose de billetes.
        onExpansionChanged: (expanded) {
          if (expanded) FocusManager.instance.primaryFocus?.unfocus();
        },
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 8),
        title: Text(widget.optional ? 'Detalle de billetes y monedas (opcional)' : 'Detalle de billetes y monedas *',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
        children: [
          LayoutBuilder(builder: (context, constraints) {
            const itemWidth = 132.0;
            const spacing = 8.0;
            final perRow = ((constraints.maxWidth + spacing) / (itemWidth + spacing))
                .floor()
                .clamp(2, _controllers.length);
            final cardWidth =
                (constraints.maxWidth - spacing * (perRow - 1)) / perRow;
            return Wrap(
              spacing: spacing,
              runSpacing: spacing,
              children: _controllers.entries.map((e) {
                return SizedBox(
                  width: cardWidth,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          _BillChip(currency: widget.currency, denom: e.key),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text('$symbol${intFmt.format(e.key)}', style: const TextStyle(fontSize: 11), overflow: TextOverflow.ellipsis),
                              if (denominationNote(widget.currency, e.key).isNotEmpty)
                                Text(denominationNote(widget.currency, e.key), style: const TextStyle(fontSize: 9.5, color: Color(0xFF6B6B66)), overflow: TextOverflow.ellipsis),
                            ]),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Focus(
                        onKeyEvent: (node, event) {
                          if (event is KeyDownEvent) {
                            if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
                              _moveFocus(e.key, perRow);
                              return KeyEventResult.handled;
                            }
                            if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
                              _moveFocus(e.key, -perRow);
                              return KeyEventResult.handled;
                            }
                            // izquierda/derecha mueven el cursor dentro del número (con Shift seleccionan);
                            // solo saltan a la otra denominación cuando el cursor ya está en el borde
                            final sel = e.value.selection;
                            final shift = HardwareKeyboard.instance.isShiftPressed;
                            if (!shift && event.logicalKey == LogicalKeyboardKey.arrowRight && sel.isCollapsed && sel.extentOffset >= e.value.text.length) {
                              _moveFocus(e.key, 1);
                              return KeyEventResult.handled;
                            }
                            if (!shift && event.logicalKey == LogicalKeyboardKey.arrowLeft && sel.isCollapsed && sel.extentOffset <= 0) {
                              _moveFocus(e.key, -1);
                              return KeyEventResult.handled;
                            }
                          }
                          return KeyEventResult.ignored;
                        },
                        child: TextField(
                          controller: e.value,
                          focusNode: _focusNodes[e.key],
                          keyboardType: TextInputType.number,
                          textAlign: TextAlign.center,
                          textInputAction: TextInputAction.next,
                          inputFormatters: [ThousandsInputFormatter(allowDecimal: false)],
                          decoration: const InputDecoration(
                            isDense: true,
                            hintText: '0',
                            contentPadding: EdgeInsets.symmetric(vertical: 8),
                          ),
                          onChanged: (_) => _handleChange(),
                          // Enter pasa a la siguiente denominación (100 → 50 → 20 → ...)
                          onEditingComplete: () => _moveFocus(e.key, 1),
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
            );
          }),
          const SizedBox(height: 8),
          if (_total > 0)
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Total: $symbol${decFmt.format(_total)}',
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                if (widget.onUseTotal != null)
                  TextButton(
                    onPressed: () => widget.onUseTotal!(_total),
                    child: const Text('Usar como monto'),
                  ),
              ],
            ),
          if (widget.amount != null && widget.amount! > 0 && (_total - widget.amount!).abs() > 0.01 && (!widget.optional || _total > 0))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                _total > widget.amount!
                    ? 'El conteo de billetes ($symbol${decFmt.format(_total)}) supera el monto '
                        'ingresado ($symbol${decFmt.format(widget.amount!)})'
                    : 'El conteo de billetes ($symbol${decFmt.format(_total)}) no coincide con el monto '
                        'ingresado ($symbol${decFmt.format(widget.amount!)}): faltan $symbol${decFmt.format(widget.amount! - _total)} por detallar',
                style: const TextStyle(
                    color: Colors.red, fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ),
        ],
      ),
    );
  }
}

/// Pequeño ícono de billete (no es una foto real) para identificar cada
/// denominación de un vistazo por su color.
class _BillChip extends StatelessWidget {
  final String currency;
  final int denom;
  const _BillChip({required this.currency, required this.denom});

  @override
  Widget build(BuildContext context) {
    final color = colorForDenomination(currency, denom);
    final shortLabel = denom >= 1000 ? '${denom ~/ 1000}K' : '$denom';
    return Container(
      width: 30,
      height: 20,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: Colors.white, width: 1),
        boxShadow: [BoxShadow(color: color.withAlpha(80), blurRadius: 2)],
      ),
      alignment: Alignment.center,
      child: Text(
        shortLabel,
        style: const TextStyle(color: Colors.white, fontSize: 8, fontWeight: FontWeight.w800),
      ),
    );
  }
}
