import 'package:flutter/material.dart';

/// Muestra un precio formateado (ej: "$25,0000") con el primer par de
/// decimales en el color normal y el segundo par atenuado, sin eliminar
/// ningun digito.
class PriceText extends StatelessWidget {
  final String formatted;
  final TextStyle style;
  final Color? decimalColor;
  final int? maxLines;
  final TextOverflow overflow;

  const PriceText({
    super.key,
    required this.formatted,
    required this.style,
    this.decimalColor,
    this.maxLines,
    this.overflow = TextOverflow.clip,
  });

  @override
  Widget build(BuildContext context) {
    final sepIndex = formatted.indexOf(',');
    if (sepIndex == -1) {
      return Text(formatted, style: style, maxLines: maxLines, overflow: overflow);
    }

    final integerPart = formatted.substring(0, sepIndex);
    final decimals = formatted.substring(sepIndex + 1);

    final firstPairEnd = decimals.length < 2 ? decimals.length : 2;
    final firstPair = decimals.substring(0, firstPairEnd);
    final secondPair = decimals.length > 2 ? decimals.substring(2) : '';

    final mutedColor = decimalColor ?? (style.color ?? Colors.black).withOpacity(0.5);

    return RichText(
      maxLines: maxLines,
      overflow: overflow,
      text: TextSpan(
        style: style,
        children: [
          TextSpan(text: integerPart + ',' + firstPair),
          if (secondPair.isNotEmpty)
            TextSpan(
              text: ' ' + secondPair,
              style: style.copyWith(color: mutedColor),
            ),
        ],
      ),
    );
  }
}
