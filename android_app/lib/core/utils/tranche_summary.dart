import '../models/basket_status.dart';

/// One row of the Dashboard's Live Monitor: every open EA position that
/// belongs to the same tranche, with their summed floating P&L.
class TrancheSummary {
  const TrancheSummary({required this.label, required this.legs, required this.floatingPnl});

  /// "A", "B", "C" or "Grid" -- never the raw wire name.
  final String label;
  final int legs;
  final double floatingPnl;
}

/// Buckets [positions] by tranche, in a fixed order (A, B, C, Grid) and only
/// for tranches that have at least one leg.
///
/// The tranche vocabulary is [BasketPosition.tranche]'s: "A-Scalp",
/// "B-Structure", "C-Runner" and "Grid-L`n`". Anything else (an older EA, or a
/// hand-opened position with an empty tranche) is left out rather than
/// guessed into a bucket: the monitor only reports what it can name.
List<TrancheSummary> summarizeTranches(Iterable<BasketPosition> positions) {
  const order = ['A', 'B', 'C', 'Grid'];
  final legs = <String, int>{};
  final pnl = <String, double>{};
  for (final position in positions) {
    final label = _labelFor(position.tranche);
    if (label == null) continue;
    legs[label] = (legs[label] ?? 0) + 1;
    pnl[label] = (pnl[label] ?? 0) + position.floatingPnl;
  }
  return [
    for (final label in order)
      if (legs.containsKey(label)) TrancheSummary(label: label, legs: legs[label]!, floatingPnl: pnl[label]!),
  ];
}

String? _labelFor(String tranche) {
  if (tranche.startsWith('A-')) return 'A';
  if (tranche.startsWith('B-')) return 'B';
  if (tranche.startsWith('C-')) return 'C';
  if (tranche.startsWith('Grid-L')) return 'Grid';
  return null;
}
