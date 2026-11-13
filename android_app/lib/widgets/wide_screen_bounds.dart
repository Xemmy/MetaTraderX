import 'package:flutter/material.dart';

/// Widest a screen's content is allowed to get before it is centred instead of
/// stretched. Phones (and the 800 px test surface) are narrower, so they are
/// untouched; a tablet or landscape phone gets a readable column.
const double kMaxContentWidth = 840;

/// Centres [child] and caps its width at [maxWidth].
class WideScreenBounds extends StatelessWidget {
  const WideScreenBounds({super.key, required this.child, this.maxWidth = kMaxContentWidth});

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: child,
      ),
    );
  }
}
