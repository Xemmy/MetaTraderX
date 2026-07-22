import 'risk_calculator.dart';

/// One leg of the tranche split (see CLAUDE.md "Lot Splitting").
class TrancheAllocation {
  const TrancheAllocation({required this.label, required this.percent, required this.lots});

  final String label;
  final double percent;
  final double lots;
}

class TrancheBreakdown {
  const TrancheBreakdown({
    required this.totalLots,
    required this.tranches,
    required this.isSplittable,
  });

  final double totalLots;
  final List<TrancheAllocation> tranches;

  /// False when the total lot size is too small to give every tranche at
  /// least `minLot` — the position can't actually be split three ways.
  final bool isSplittable;
}

/// Splits a total position size into the standard three tranches:
/// Scalp TP1 (50%), Structure TP2 (30%), Runner (20%, Chandelier trail).
class TrancheSplitter {
  const TrancheSplitter._();

  static const List<double> defaultWeights = [0.5, 0.3, 0.2];
  static const List<String> defaultLabels = ['Scalp TP1', 'Structure TP2', 'Runner'];

  static TrancheBreakdown split({
    required double totalLots,
    double lotStep = 0.01,
    double minLot = 0.01,
    List<double> weights = defaultWeights,
    List<String> labels = defaultLabels,
  }) {
    if (weights.length != labels.length) {
      throw ArgumentError('weights and labels must be the same length');
    }
    final weightSum = weights.fold<double>(0, (a, b) => a + b);
    if ((weightSum - 1.0).abs() > 0.0001) {
      throw ArgumentError('weights must sum to 1.0 (got $weightSum)');
    }
    if (totalLots <= 0) {
      throw ArgumentError.value(totalLots, 'totalLots', 'must be positive');
    }

    final stepped = <double>[
      for (final weight in weights) RiskCalculator.floorToStep(totalLots * weight, lotStep),
    ];

    // Reconcile rounding drift into the final tranche so the sum never
    // exceeds totalLots (under-allocating is safe; over-allocating isn't).
    final allocatedBeforeLast = stepped.take(stepped.length - 1).fold<double>(0, (a, b) => a + b);
    final remainder = RiskCalculator.floorToStep(totalLots - allocatedBeforeLast, lotStep);
    stepped[stepped.length - 1] = remainder < 0 ? 0 : remainder;

    final tranches = [
      for (var i = 0; i < weights.length; i++)
        TrancheAllocation(label: labels[i], percent: weights[i], lots: stepped[i]),
    ];

    final isSplittable = tranches.every((t) => t.lots >= minLot);

    return TrancheBreakdown(totalLots: totalLots, tranches: tranches, isSplittable: isSplittable);
  }
}
