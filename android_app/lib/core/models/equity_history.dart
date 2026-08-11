/// A bounded, session-local record of equity readings, so the dashboard can
/// draw a curve at all.
///
/// Nothing in the wire protocol carries history: `ACCOUNT_INFO` reports the
/// equity *now* and `BASKET_STATUS` is a snapshot. This keeps the last
/// [capacity] readings in memory so the shape of the session is visible.
///
/// **Not persisted, and the UI says so.** Reconstructing a real equity curve
/// would mean either storing it on the device (a new persistence concern for
/// data the broker already owns authoritatively) or a wire change to ask the
/// EA for history. Neither is worth it for a sparkline, and implying deeper
/// history than exists would be worse than showing none.
class EquityHistory {
  const EquityHistory({this.samples = const []});

  /// Roughly an hour at one reading every 30s. Same order as
  /// the AccountSnapshot's existing `maxRecentTradeUpdates` (50) and
  /// `maxRecentGridCycles` (20) caps -- bounded for the same reason: this
  /// grows on every broadcast, forever, on a phone.
  static const int capacity = 120;

  static const empty = EquityHistory();

  /// Oldest first, so `values` can be handed straight to a chart.
  final List<EquitySample> samples;

  List<double> get values => [for (final s in samples) s.equity];

  bool get isEmpty => samples.isEmpty;

  /// Change across the whole retained window, or null with fewer than two
  /// readings -- one point is not a trend.
  double? get change =>
      samples.length < 2 ? null : samples.last.equity - samples.first.equity;

  /// Returns a new history with [equity] appended, dropping the oldest when
  /// full.
  ///
  /// An unchanged reading is ignored: ACCOUNT_INFO repeats on a timer whether
  /// or not anything moved, and letting duplicates in would spend the whole
  /// window on a still market and shorten the visible history exactly when it
  /// is least interesting.
  ///
  /// Compares the equity value ALONE. It previously also required the
  /// timestamps to match, which made the guard dead code in practice: the
  /// caller stamps each append with `DateTime.now()`, so two readings ~30s
  /// apart never shared a millisecond and every repeat was retained. The
  /// timestamp of a suppressed duplicate is deliberately not refreshed --
  /// the retained sample keeps the moment the equity last actually changed,
  /// which is what makes a flat stretch legible as one.
  EquityHistory append(double equity, int timestampMs) {
    if (!equity.isFinite) return this;

    final last = samples.isEmpty ? null : samples.last;
    if (last != null && last.equity == equity) {
      return this;
    }

    final next = [...samples, EquitySample(equity: equity, timestampMs: timestampMs)];
    return EquityHistory(
      samples: next.length <= capacity ? next : next.sublist(next.length - capacity),
    );
  }
}

class EquitySample {
  const EquitySample({required this.equity, required this.timestampMs});

  final double equity;
  final int timestampMs;
}
