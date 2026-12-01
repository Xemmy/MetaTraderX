import 'dart:math' as math;

import '../models/execute_order.dart';
import '../models/symbol_info.dart';
import 'grid_calculator.dart';
import 'max_lot_ladder_calculator.dart';

/// Why a fixed-lot grid stopped at the order count it did.
enum FixedLotGridLimit {
  /// One more order would lose more than the chosen risk at the stop.
  risk,

  /// One more order could not be filled: free margin would run out on the
  /// way down to the stop.
  margin,

  /// One more order would let the broker's stop-out close everything before
  /// the stop is reached.
  stopOut,

  /// The order cap (500, the EA's grid width, or the broker's remaining
  /// pending-order allowance).
  orderCap,

  /// The range has no room for more orders one price tick apart.
  spacing,
}

/// Why no grid could be built at all.
enum FixedLotGridError {
  /// No usable quote, symbol specs, balance or leverage yet.
  missingData,

  /// The range's two edges are equal or missing.
  badRange,

  /// The stop is not beyond the whole range on the side the direction needs.
  slWrongSide,

  /// The lot is under the broker minimum, over its maximum (or the 1-lot
  /// per-order bound), or not a whole number of volume steps.
  invalidLot,

  /// Fewer than two orders of this lot fit the risk, margin and stop-out
  /// limits (a grid needs at least two).
  tooFew,
}

class FixedLotGridInput {
  const FixedLotGridInput({
    required this.side,
    required this.rangeStart,
    required this.rangeEnd,
    required this.slPrice,
    required this.lotPerLevel,
    required this.riskPercent,
    required this.balance,
    required this.equity,
    required this.freeMargin,
    required this.leverage,
    required this.bid,
    required this.ask,
    required this.symbol,
    this.tpParts = 3,
    this.maxOrders = maxFixedLotGridOrders,
    this.stopOutLevel = MaxLotLadderInput.defaultStopOutPercent,
    this.stopOutIsMoney = false,
  });

  final OrderSide side;
  final double rangeStart;
  final double rangeEnd;
  final double slPrice;
  final double lotPerLevel;

  /// The most the grid may lose at the stop, percent of balance.
  final double riskPercent;
  final double balance;
  final double equity;

  /// Null when the EA hasn't reported it; the whole of [equity] is then free.
  final double? freeMargin;
  final int leverage;
  final double bid;
  final double ask;
  final SymbolInfo symbol;

  /// 3 (TP thirds) or 4 (quarters, the last a runner), for [FixedLotGridPlan.partCounts].
  final int tpParts;
  final int maxOrders;

  /// Broker stop-out: percent of margin, or account currency when [stopOutIsMoney].
  final double stopOutLevel;
  final bool stopOutIsMoney;
}

class FixedLotGridPlan {
  const FixedLotGridPlan({
    required this.levels,
    required this.lotPerLevel,
    required this.lossAtSl,
    required this.marginAllFilled,
    required this.effectiveRiskPercent,
    required this.limitedBy,
    required this.partCounts,
  });

  /// Entry prices ascending from the range's low edge, exactly the EA's
  /// `lo + step * level` (StrategyXGrid.mqh's PlaceGridLevels).
  final List<double> levels;
  final double lotPerLevel;

  /// Money lost if every order fills and the stop is hit.
  final double lossAtSl;

  /// Estimated margin with every order filled.
  final double marginAllFilled;

  /// [lossAtSl] as a percent of balance.
  final double effectiveRiskPercent;
  final FixedLotGridLimit limitedBy;

  /// Orders per TP part, TP1 first (gridBucketForLevel). With four parts the
  /// last entry is the runner with no TP.
  final List<int> partCounts;

  int get gridLevels => levels.length;
  double get totalLots => gridLevels * lotPerLevel;
}

class FixedLotGridResult {
  const FixedLotGridResult.plan(FixedLotGridPlan this.plan) : error = null;
  const FixedLotGridResult.error(FixedLotGridError this.error) : plan = null;

  final FixedLotGridPlan? plan;
  final FixedLotGridError? error;
}

/// DEPLOY_STRATEGY_X's `gridLevels` ceiling and the EA's InpMaxGridLevels.
const int maxFixedLotGridOrders = 500;

/// DEPLOY_STRATEGY_X's `lotPerLevel` maximum.
const double maxFixedLotPerOrder = 1.0;

/// Sizes a fixed-lot grid ("0.05 per order, as many orders as fit"): the
/// largest N >= 2 of evenly spaced orders across the range, each of
/// [FixedLotGridInput.lotPerLevel], that passes [checkLadderSurvival] -- the
/// loss at the stop is within the chosen risk, every fill on the way down has
/// the free margin it needs, and at the stop the account is still above the
/// broker's stop-out ("it survives the range"). The EA re-checks the loss and
/// margin before placing anything and refuses the whole grid rather than trim
/// it.
///
/// The order nearest the market fills first (the top of a BUY range, the
/// bottom of a SELL range). A level within a spread of the live price goes at
/// market on the EA (SubmitGridLevel), so its loss is measured from the quote,
/// as the EA does.
FixedLotGridResult computeFixedLotGrid(FixedLotGridInput input) {
  final s = input.symbol;
  if (input.bid <= 0 ||
      input.ask <= 0 ||
      input.ask < input.bid ||
      input.balance <= 0 ||
      input.equity <= 0 ||
      input.leverage <= 0 ||
      s.tickSize <= 0 ||
      s.tickValue <= 0 ||
      input.riskPercent <= 0 ||
      input.maxOrders < 2) {
    return const FixedLotGridResult.error(FixedLotGridError.missingData);
  }
  final lo = math.min(input.rangeStart, input.rangeEnd);
  final hi = math.max(input.rangeStart, input.rangeEnd);
  if (!(lo > 0) || !(hi > lo)) return const FixedLotGridResult.error(FixedLotGridError.badRange);

  final isBuy = input.side == OrderSide.buy;
  if (input.slPrice <= 0 || (isBuy ? input.slPrice >= lo : input.slPrice <= hi)) {
    return const FixedLotGridResult.error(FixedLotGridError.slWrongSide);
  }
  if (!isValidFixedLot(input.lotPerLevel, s)) return const FixedLotGridResult.error(FixedLotGridError.invalidLot);

  final rangeTicks = ((hi - lo) / s.tickSize).floor();
  final cap = math.min(input.maxOrders, math.min(maxFixedLotGridOrders, rangeTicks + 1));
  final moneyPerPrice = input.lotPerLevel * s.tickValue / s.tickSize;
  final marginPerUnitPrice = moneyPerPrice / input.leverage;
  final spread = input.ask - input.bid;
  final usedMargin = input.freeMargin == null ? 0.0 : math.max(0.0, input.equity - input.freeMargin!);
  final riskBudget = input.balance * input.riskPercent / 100;

  ({double loss, double margin, MaxLotLimit? failure, List<double> levels}) checkAt(int n) {
    final ascending = fixedLotGridLevels(lo, hi, n, s.tickSize, s.digits);
    final fillOrder = [
      for (final p in (isBuy ? ascending.reversed : ascending)) _entryFor(p, isBuy, input.bid, input.ask, s.point),
    ];
    final c = checkLadderSurvival(
      levels: fillOrder,
      sl: input.slPrice,
      isBuy: isBuy,
      moneyPerPrice: moneyPerPrice,
      marginPerUnitPrice: marginPerUnitPrice,
      spread: spread,
      equity: input.equity,
      usedMargin: usedMargin,
      riskBudget: riskBudget,
      stopOutLevel: input.stopOutLevel,
      stopOutIsMoney: input.stopOutIsMoney,
    );
    return (loss: c.loss, margin: c.margin, failure: c.failure, levels: ascending);
  }

  // Not assumed monotonic in N (spacing rounds to the tick), so every count
  // is tried and the largest that passes wins, as computeMaxLotLadder does.
  ({double loss, double margin, MaxLotLimit? failure, List<double> levels})? best;
  for (var n = 2; n <= cap; n++) {
    final c = checkAt(n);
    if (c.failure == null) best = c;
  }
  if (best == null) return const FixedLotGridResult.error(FixedLotGridError.tooFew);

  final n = best.levels.length;
  final FixedLotGridLimit limitedBy;
  if (n == cap) {
    limitedBy = cap == rangeTicks + 1 ? FixedLotGridLimit.spacing : FixedLotGridLimit.orderCap;
  } else {
    limitedBy = switch (checkAt(n + 1).failure) {
      MaxLotLimit.margin => FixedLotGridLimit.margin,
      MaxLotLimit.stopOut => FixedLotGridLimit.stopOut,
      _ => FixedLotGridLimit.risk,
    };
  }
  final parts = input.tpParts == 4 ? 4 : 3;
  final partCounts = List<int>.filled(parts, 0);
  for (var level = 0; level < n; level++) {
    partCounts[gridBucketForLevel(level, n, parts)]++;
  }
  return FixedLotGridResult.plan(
    FixedLotGridPlan(
      levels: best.levels,
      lotPerLevel: input.lotPerLevel,
      lossAtSl: best.loss,
      marginAllFilled: best.margin,
      effectiveRiskPercent: best.loss / input.balance * 100,
      limitedBy: limitedBy,
      partCounts: partCounts,
    ),
  );
}

/// Whether [lot] is a size the EA will place unchanged: at least the broker
/// minimum, at most its maximum and [maxFixedLotPerOrder], and a whole number
/// of volume steps (the EA's NormalizeVolume floors to the step, and a
/// fixed-lot grid is refused rather than placed smaller).
bool isValidFixedLot(double lot, SymbolInfo s) {
  if (!(lot > 0) || lot > maxFixedLotPerOrder + 1e-9) return false;
  if (s.volumeMin > 0 && lot < s.volumeMin - 1e-9) return false;
  if (s.volumeMax > 0 && lot > s.volumeMax + 1e-9) return false;
  final step = s.volumeStep > 0 ? s.volumeStep : 0.01;
  final steps = lot / step;
  return (steps - steps.round()).abs() < 1e-6;
}

/// The EA's level prices: `lo + step * level`, both edges included, snapped
/// to the tick grid and the symbol's digits (NormalizePrice).
List<double> fixedLotGridLevels(double lo, double hi, int n, double tickSize, int digits) {
  final step = (hi - lo) / (n - 1);
  return [for (var i = 0; i < n; i++) _roundToTick(lo + step * i, tickSize, digits)];
}

/// SubmitGridLevel's at-market rule: a level within a spread (plus a point)
/// of the price that fills it enters at that price instead.
double _entryFor(double level, bool isBuy, double bid, double ask, double point) {
  final spread = ask - bid;
  final quote = isBuy ? ask : bid;
  return (level - quote).abs() <= spread + point ? quote : level;
}

double _roundToTick(double price, double tickSize, int digits) =>
    double.parse(((price / tickSize).round() * tickSize).toStringAsFixed(digits));
