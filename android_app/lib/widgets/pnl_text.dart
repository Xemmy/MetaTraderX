import 'package:flutter/material.dart';

import '../core/theme/theme_context.dart';

/// A profit/loss figure, coloured via `AppTokens.pnl` and (by default)
/// sign-prefixed -- the pattern `_EquityHero` and `ActivityTab`'s stats grid
/// used to spell out by hand with a bare green-or-red check.
class PnlText extends StatelessWidget {
  const PnlText(this.value, {super.key, this.style, this.decimals = 2, this.showSign = true});

  final num value;
  final TextStyle? style;
  final int decimals;

  /// Whether a non-negative value gets a leading `+`. Off for figures that
  /// read oddly signed, e.g. a plain "Realized P/L" table cell that already
  /// has a minus sign for losses and no convention of a plus for gains.
  final bool showSign;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final sign = showSign && value >= 0 ? '+' : '';
    return Text(
      '$sign${value.toStringAsFixed(decimals)}',
      style: (style ?? DefaultTextStyle.of(context).style).copyWith(color: tokens.pnl(value)),
    );
  }
}
