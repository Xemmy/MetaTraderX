/// Risk preview for a MODIFY_GRID edit.
///
/// Mirrors vps_bridge/src/risk/gridModifyRiskGuard.ts exactly -- same
/// per-leg formula, same summation over open and pending legs together --
/// so the figure the Edit-grid sheet shows is the figure the bridge will
/// decide on. The same deliberate TS/Dart duplication that already exists
/// between grid_calculator.dart and gridRiskGuard.ts: the bridge enforces,
/// this previews, and the two are kept identical by hand.
///
/// Advisory only. The bridge's copy is the one that can refuse a modify.
library;

/// One leg of the grid being edited, filled or resting.
class GridLegRisk {
  const GridLegRisk({required this.isOpen, required this.entryPrice, required this.volume});

  /// True for a filled position, false for a resting order.
  final bool isOpen;

  /// The cost basis the stop distance is measured from: where an open leg
  /// actually filled, or where a resting one would.
  final double entryPrice;

  /// Post-modify volume -- the caller applies any per-leg resize before
  /// building this, so the projection never needs to know a resize happened.
  final double volume;
}

/// What moving a grid's shared stop would cost, before and after.
class GridModifyProjection {
  const GridModifyProjection({
    required this.currentRiskUsd,
    required this.projectedRiskUsd,
    required this.openLegRiskUsd,
    required this.pendingLegRiskUsd,
    required this.openLegCount,
    required this.pendingLegCount,
    this.projectedRiskPercent,
  });

  /// What the grid's legs risk against the stop they carry today.
  final double currentRiskUsd;

  /// What they would risk against the requested new stop.
  final double projectedRiskUsd;

  /// [projectedRiskUsd] split by leg kind, so the sheet can show that the
  /// already-filled legs are affected too -- the whole reason this
  /// calculation cannot be scoped to the resting orders alone.
  final double openLegRiskUsd;
  final double pendingLegRiskUsd;

  final int openLegCount;
  final int pendingLegCount;

  /// [projectedRiskUsd] as a percent of balance; null when balance is
  /// unknown, matching the guard's fail-open stance rather than showing a
  /// figure derived from a missing input.
  final double? projectedRiskPercent;

  double get deltaUsd => projectedRiskUsd - currentRiskUsd;

  /// True when the edit costs more than the current stop does. A tightening
  /// edit is never blocked by the bridge however far over the cap the grid
  /// already sits, so this is what decides whether to warn at all.
  bool get increasesRisk => deltaUsd > 0;

  static const zero = GridModifyProjection(
    currentRiskUsd: 0,
    projectedRiskUsd: 0,
    openLegRiskUsd: 0,
    pendingLegRiskUsd: 0,
    openLegCount: 0,
    pendingLegCount: 0,
  );
}

/// Projects a grid's total risk against a proposed new shared stop.
///
///   riskUsd(leg) = (|entryPrice - newOuterSl| / tickSize) * tickValue * volume
///
/// summed over **every** leg, open and pending. Because a grid's outer stop
/// is shared by the whole ladder, widening it re-prices the legs that have
/// already filled as well as the ones still resting -- a five-leg grid with
/// two fills has all five exposed to the new stop, and a preview scoped to
/// the pendings would understate the change by exactly the filled portion.
///
/// Returns [GridModifyProjection.zero] when the inputs needed to compute
/// anything aren't known (no legs, no tick meta), rather than throwing: the
/// sheet calls this on every keystroke, including states where the symbol's
/// specs haven't arrived yet.
GridModifyProjection projectGridRiskForNewStop({
  required List<GridLegRisk> legs,
  required double? currentOuterSl,
  required double newOuterSl,
  required double tickValue,
  required double tickSize,
  double? accountBalance,
}) {
  if (legs.isEmpty || tickSize <= 0 || tickValue <= 0 || newOuterSl <= 0) {
    return GridModifyProjection.zero;
  }

  var openRisk = 0.0;
  var pendingRisk = 0.0;
  var openCount = 0;
  var pendingCount = 0;

  for (final leg in legs) {
    if (leg.volume <= 0 || leg.entryPrice <= 0) continue;
    final risk = ((leg.entryPrice - newOuterSl).abs() / tickSize) * tickValue * leg.volume;
    if (leg.isOpen) {
      openRisk += risk;
      openCount++;
    } else {
      pendingRisk += risk;
      pendingCount++;
    }
  }

  final projected = openRisk + pendingRisk;
  final current = (currentOuterSl != null && currentOuterSl > 0)
      ? _sumLegRisk(legs, currentOuterSl, tickValue, tickSize)
      : projected; // no known current stop -- report no delta rather than a fabricated one

  return GridModifyProjection(
    currentRiskUsd: current,
    projectedRiskUsd: projected,
    openLegRiskUsd: openRisk,
    pendingLegRiskUsd: pendingRisk,
    openLegCount: openCount,
    pendingLegCount: pendingCount,
    projectedRiskPercent:
        (accountBalance != null && accountBalance > 0) ? (projected / accountBalance) * 100 : null,
  );
}

double _sumLegRisk(List<GridLegRisk> legs, double outerSl, double tickValue, double tickSize) {
  var total = 0.0;
  for (final leg in legs) {
    if (leg.volume <= 0 || leg.entryPrice <= 0) continue;
    total += ((leg.entryPrice - outerSl).abs() / tickSize) * tickValue * leg.volume;
  }
  return total;
}
