/// Geometry for the position card's price track: where the stop loss, take
/// profit, entry and current price sit along one horizontal line.
///
/// Pure arithmetic, no widgets, so it is unit-tested directly like the
/// other `core/utils` calculators.
class PriceTrack {
  const PriceTrack._({required this.entry, required this.now, this.stop, this.target});

  /// Each position is 0..1 along the track, lowest price on the left.
  final double entry;
  final double now;
  final double? stop;
  final double? target;

  /// Builds the track, or returns null when there is nothing honest to
  /// draw: no entry or current price, no stop or target to measure against,
  /// or every level at the same price.
  ///
  /// The bounds are the levels that are actually known. A missing take
  /// profit is simply absent -- it is never invented -- and the track gets a
  /// small margin so a marker at the end is not clipped.
  static PriceTrack? from({double? entry, double? now, double? sl, double? tp}) {
    if (entry == null || now == null) return null;
    if (sl == null && tp == null) return null;
    final levels = [entry, now, ?sl, ?tp];
    if (levels.any((v) => !v.isFinite)) return null;

    var lo = levels.first;
    var hi = levels.first;
    for (final v in levels) {
      if (v < lo) lo = v;
      if (v > hi) hi = v;
    }
    final span = hi - lo;
    if (span <= 0) return null;
    final margin = span * 0.06;
    lo -= margin;
    hi += margin;

    double at(double v) => (v - lo) / (hi - lo);
    return PriceTrack._(entry: at(entry), now: at(now), stop: sl == null ? null : at(sl), target: tp == null ? null : at(tp));
  }
}
