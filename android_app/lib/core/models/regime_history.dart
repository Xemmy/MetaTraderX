import 'market_regime.dart';

/// One retained MARKET_REGIME reading, stripped to what a timeline needs to
/// draw a segment.
class RegimeSample {
  const RegimeSample({required this.regime, required this.direction, required this.timestampMs});

  final MarketRegime regime;
  final RegimeDirection? direction;
  final int timestampMs;
}

/// A bounded, session-local record of regime readings for **one symbol**, so
/// the Analytics tab can draw a timeline at all.
///
/// Mirrors [EquityHistory]'s contract exactly, for the same reason: nothing
/// in the wire protocol carries history, `MARKET_REGIME` reports the regime
/// *now*, and reconstructing real history would mean a wire change or
/// on-device persistence for data the EA already owns. This keeps the last
/// [capacity] readings in memory so the shape of the session is visible, and
/// is not persisted.
///
/// **Single-symbol, unlike [EquityHistory].** Phase 4a extended the EA's
/// regime analyzer to every watchlist symbol, so broadcasts for several
/// symbols can interleave -- mixing them into one buffer would draw a
/// timeline that jumps between unrelated pairs. Instead this tracks whichever
/// symbol most recently reported, discarding the prior symbol's readings the
/// moment a different one arrives -- the same "latest symbol wins" contract
/// [AccountSnapshot.marketRegime] itself already has, just retained over time
/// instead of collapsed to one reading.
class RegimeHistory {
  const RegimeHistory({this.symbol, this.samples = const []});

  /// `MARKET_REGIME` fires once per candle close, not on a timer -- already
  /// far sparser than `ACCOUNT_INFO`. 60 readings is the same order as
  /// [EquityHistory.capacity] and the other per-account caps, bounded for the
  /// same reason: this grows on every broadcast, forever, on a phone.
  static const int capacity = 60;

  static const empty = RegimeHistory();

  final String? symbol;

  /// Oldest first, so the timeline can be drawn left to right without
  /// reversing.
  final List<RegimeSample> samples;

  bool get isEmpty => samples.isEmpty;

  /// Returns a new history with [status] appended. Starts a fresh buffer
  /// when [status] names a different symbol than the one this history has
  /// been tracking.
  RegimeHistory append(MarketRegimeStatus status) {
    final continuing = symbol == null || symbol == status.symbol;
    final base = continuing ? samples : const <RegimeSample>[];

    final next = [
      ...base,
      RegimeSample(regime: status.regime, direction: status.direction, timestampMs: status.timestamp),
    ];

    return RegimeHistory(
      symbol: status.symbol,
      samples: next.length <= capacity ? next : next.sublist(next.length - capacity),
    );
  }
}
