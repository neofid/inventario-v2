import 'package:flutter/material.dart';

/// Placeholder rectangular con un brillo suave que se desliza de lado a lado, para mostrar mientras algo
/// carga en el mismo espacio y con la misma forma que va a tener el contenido real -- así la pantalla no
/// "salta" cuando ese contenido llega (en vez de mostrar ceros o vacío un instante).
class SkeletonBox extends StatefulWidget {
  final double? width;
  final double height;
  final BorderRadius borderRadius;
  const SkeletonBox({super.key, this.width, this.height = 14, this.borderRadius = const BorderRadius.all(Radius.circular(6))});

  @override
  State<SkeletonBox> createState() => _SkeletonBoxState();
}

class _SkeletonBoxState extends State<SkeletonBox> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 1300))..repeat();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final base = cs.surfaceContainerHighest;
    final sheen = cs.onSurface.withAlpha(20);
    return ClipRRect(
      borderRadius: widget.borderRadius,
      child: SizedBox(
        width: widget.width,
        height: widget.height,
        child: ColoredBox(
          color: base,
          child: LayoutBuilder(builder: (context, box) {
            final w = box.maxWidth.isFinite ? box.maxWidth : 200.0;
            return AnimatedBuilder(
              animation: _ctrl,
              builder: (context, _) => Stack(children: [
                Positioned(
                  left: -w + _ctrl.value * (w * 2.6),
                  top: 0,
                  bottom: 0,
                  width: w * 0.6,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                        colors: [base.withAlpha(0), sheen, base.withAlpha(0)],
                      ),
                    ),
                  ),
                ),
              ]),
            );
          }),
        ),
      ),
    );
  }
}
