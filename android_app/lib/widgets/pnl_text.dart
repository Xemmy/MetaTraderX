import 'package:flutter/material.dart';

import '../core/theme/app_typography.dart';
import '../core/theme/theme_context.dart';
import '../core/utils/format_money.dart';

/// A profit/loss figure, coloured via `AppTokens.pnl` and (by default)
/// sign-prefixed -- the pattern `_EquityHero` and `ActivityTab`'s stats grid
/// used to spell out by hand with a bare green-or-red check.
///
/// Pass [currency] and the figure carries the account's own symbol via
/// `formatMoney`. Omit it and the figure stays a bare number, which is right
/// for a column whose header already names the unit -- but never assume USD,
/// which is the bug `formatMoney` exists to prevent.
class PnlText extends StatelessWidget {
  const PnlText(
    this.value, {
    super.key,
    this.style,
    this.decimals = 2,
    this.showSign = true,
    this.currency,
  });

  final num value;
  final TextStyle? style;

  /// Ignored when [currency] is set -- `formatMoney` picks the right number
  /// of places for the currency itself (yen has none).
  final int decimals;

  /// Whether a positive value gets a leading `+`. Off for figures that
  /// read oddly signed, e.g. a plain "Realized P/L" table cell that already
  /// has a minus sign for losses and no convention of a plus for gains.
  final bool showSign;

  /// ISO-ish account currency code, as the wire sends it.
  final String? currency;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final sign = showSign && value > 0 ? '+' : '';
    // formatMoney already places the minus ahead of the symbol, so only the
    // positive case needs a prefix here.
    final body = currency == null
        ? value.toStringAsFixed(decimals)
        : formatMoney(value.toDouble(), currency);
    // Tabular figures unless the caller's style already names its own
    // features: a ticking P&L in proportional digits re-flows on every update
    // and its decimal point wanders (docs/DESIGN_SYSTEM.md, rule 4).
    final base = style ?? DefaultTextStyle.of(context).style;
    return Text(
      '$sign$body',
      style: base.copyWith(color: tokens.pnl(value), fontFeatures: base.fontFeatures ?? AppTypography.numericFeatures),
    );
  }
}
