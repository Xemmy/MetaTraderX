import 'package:flutter/material.dart';

import '../core/theme/theme_context.dart';

/// A hero money figure. With the design's split-figures ornament
/// (Chronograph) the decimals -- and any trailing currency code -- are set
/// at half size in the secondary colour, so the whole amount reads first:
/// `24,600` large, `.00` small. Every other design gets a plain [Text],
/// exactly as before.
class SplitFigure extends StatelessWidget {
  const SplitFigure(this.text, {super.key, this.style});

  final String text;
  final TextStyle? style;

  /// Splits `$24,600.00` into (`$24,600`, `.00`) and `24,600.00 USD` into
  /// (`24,600`, `.00 USD`). Null when there are no decimals to set apart.
  static (String, String)? split(String text) {
    final match = RegExp(r'^(.*\d)(\.\d+.*)$').firstMatch(text);
    if (match == null) return null;
    return (match.group(1)!, match.group(2)!);
  }

  @override
  Widget build(BuildContext context) {
    final parts = context.ornament.splitFigures ? split(text) : null;
    if (parts == null) return Text(text, style: style);
    final size = style?.fontSize ?? DefaultTextStyle.of(context).style.fontSize ?? 14;
    return Text.rich(
      TextSpan(
        text: parts.$1,
        children: [
          TextSpan(
            text: parts.$2,
            style: TextStyle(fontSize: size * 0.5, color: context.tokens.textSecondary, letterSpacing: 0),
          ),
        ],
      ),
      style: style,
    );
  }
}
