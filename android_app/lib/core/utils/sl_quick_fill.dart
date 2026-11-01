import 'dart:math' as math;

import '../models/execute_order.dart';

/// The percent-of-price distances offered as stop-loss quick-fill chips.
const List<double> kSlQuickFillPercents = [0.5, 1, 2];

/// A stop-loss price [percent]% away from the live quote, on the losing side
/// of a [side] position: below the bid for a BUY (a long is closed at the
/// bid), above the ask for a SELL.
///
/// Rounded to [digits] *away* from the market, so the stop is never nearer
/// than the chosen distance. This only pre-fills a field: the form's own
/// wrong-side check and the EA's broker-side validation still apply.
double quickFillStopLoss({
  required OrderSide side,
  required double bid,
  required double ask,
  required double percent,
  required int digits,
}) {
  final factor = math.pow(10, digits).toDouble();
  final p = percent / 100;
  // The epsilon keeps an exact grid value (e.g. 1.07425000000001) from being
  // pushed a whole point further by floating-point noise.
  if (side == OrderSide.buy) {
    return (bid * (1 - p) * factor + 1e-6).floorToDouble() / factor;
  }
  return (ask * (1 + p) * factor - 1e-6).ceilToDouble() / factor;
}

/// Chip label for a [kSlQuickFillPercents] entry: `0.5%`, `1%`, `2%`.
String slQuickFillLabel(double percent) =>
    '${percent == percent.roundToDouble() ? percent.toStringAsFixed(0) : percent.toString()}%';
