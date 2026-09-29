/// Arms/disarms the fee-inclusive trailing stop layered on top of Global
/// Basket Breakeven (matches vps_bridge's SET_GLOBAL_BREAKEVEN_TRAIL schema).
/// Independent of [SetGlobalBreakevenPayload]'s own `enabled` -- has no
/// effect while the base lock is off or unarmed.
class SetGlobalBreakevenTrailPayload {
  const SetGlobalBreakevenTrailPayload({required this.enabled, this.stepPips, this.coverage});

  final bool enabled;
  final double? stepPips;

  /// Omitted (null) leaves the EA's current coverage unchanged, same as
  /// [stepPips].
  final BreakevenTrailCoverage? coverage;

  Map<String, Object?> toJson() => {
        'enabled': enabled,
        if (stepPips != null) 'stepPips': stepPips,
        if (coverage != null) 'coverage': coverage!.wireValue,
      };
}

/// Which locked legs Trail Past Breakeven moves (the schema's `coverage`).
enum BreakevenTrailCoverage {
  /// Every leg the breakeven lock has reached. The original behaviour, and
  /// the only one an EA build older than the option knows.
  all('ALL'),

  /// Only the oldest half (rounded up) of each pair+direction's locked legs;
  /// the newer ones stay parked at breakeven with room to run.
  half('HALF');

  const BreakevenTrailCoverage(this.wireValue);

  final String wireValue;

  /// Absent (older EA) and unknown both read as [all] -- that is what an EA
  /// that does not report the field actually does.
  static BreakevenTrailCoverage fromWire(String? wire) {
    for (final c in BreakevenTrailCoverage.values) {
      if (c.wireValue == wire) return c;
    }
    return BreakevenTrailCoverage.all;
  }
}
