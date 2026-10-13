import 'dart:math' as math;

import '../models/deploy_max_lot_ladder.dart';
import '../models/execute_order.dart';
import '../models/symbol_info.dart';

/// Why a Max Lot ladder stopped at the order count it did.
enum MaxLotLimit {
  /// One more order would lose more than the chosen share of balance at the stop.
  risk,

  /// One more order could not be filled: free margin would run out on the way
  /// down to the stop.
  margin,

  /// One more order would let the broker's stop-out close everything before
  /// the stop is reached.
  stopOut,

  /// The "Max ladder orders" setting, or the broker's pending-order cap.
  orderCap,

  /// The distance to the stop has no room for more orders one price tick apart.
  range,
}

/// Why no ladder could be built at all.
enum MaxLotLadderError {
  /// No usable bid/ask, symbol specs, balance or leverage yet.
  missingData,

  /// The stop is on the wrong side of the market for the chosen direction.
  slWrongSide,

  /// The stop is too close to the market to leave room for even one order.
  slTooClose,

  /// Even a single minimum-size order breaks the risk, margin or stop-out limit.
  tooSmall,
}

/// Everything the sizer needs, read from the live account and symbol.
class MaxLotLadderInput {
  const MaxLotLadderInput({
    required this.side,
    required this.slPrice,
    required this.risk,
    required this.balance,
    required this.equity,
    required this.freeMargin,
    required this.leverage,
    required this.bid,
    required this.ask,
    required this.symbol,
    required this.maxOrders,
    this.stopOutLevel = defaultStopOutPercent,
    this.stopOutIsMoney = false,
  });

  /// Assumed when the EA doesn't report ACCOUNT_MARGIN_SO_SO (an EA build
  /// older than 4.20): the most common retail stop-out. Assuming none would
  /// let the sizer build a Full ladder the broker closes halfway down.
  static const double defaultStopOutPercent = 50;

  final OrderSide side;
  final double slPrice;
  final MaxLotRisk risk;
  final double balance;
  final double equity;

  /// Null when the EA hasn't reported it; the sizer then treats the whole of
  /// [equity] as free, the same as an account with nothing open.
  final double? freeMargin;
  final int leverage;
  final double bid;
  final double ask;
  final SymbolInfo symbol;

  /// The smallest of the "Max ladder orders" setting, the broker's remaining
  /// pending-order allowance and 500 (the EA's magic-number width).
  final int maxOrders;

  /// Broker stop-out level: percent of margin, or account currency when
  /// [stopOutIsMoney].
  final double stopOutLevel;
  final bool stopOutIsMoney;
}

/// A sized ladder, ready to send.
class MaxLotLadderPlan {
  const MaxLotLadderPlan({
    required this.levels,
    required this.lotPerLevel,
    required this.lossAtSl,
    required this.marginAllFilled,
    required this.effectiveRiskPercent,
    required this.limitedBy,
    required this.entry,
    required this.lastLevel,
  });

  /// Entry prices, nearest the market first; `levels.first` is the market order.
  final List<double> levels;
  final double lotPerLevel;

  /// Money lost if every order fills and the stop is hit.
  final double lossAtSl;

  /// Estimated margin with every order filled.
  final double marginAllFilled;

  /// [lossAtSl] as a percent of balance -- below the chosen 100/50 whenever
  /// margin, stop-out or the order cap set the count.
  final double effectiveRiskPercent;
  final MaxLotLimit limitedBy;
  final double entry;
  final double lastLevel;

  int get orderCount => levels.length;
  double get totalLots => orderCount * lotPerLevel;
}

/// Either a plan or the reason there isn't one.
class MaxLotLadderResult {
  const MaxLotLadderResult.plan(MaxLotLadderPlan this.plan) : error = null;
  const MaxLotLadderResult.error(MaxLotLadderError this.error) : plan = null;

  final MaxLotLadderPlan? plan;
  final MaxLotLadderError? error;
}

/// Sizes a Max Lot ladder: minimum-size orders spaced evenly from the market
/// to just short of [MaxLotLadderInput.slPrice], as many as fit.
///
/// The count is the largest N for which all of these hold:
///  * the loss if every order fills and the stop hits is at most the chosen
///    share (100% or 50%) of balance;
///  * walking price from the entry to the stop, the account always has the
///    free margin to take the next fill;
///  * at the stop, with everything filled, the margin level is still above
///    the broker's stop-out -- so the stop, not the broker, ends the trade;
///  * N is within [MaxLotLadderInput.maxOrders], and the orders are at least
///    one price tick apart.
///
/// Money per price unit is tickValue / tickSize, and margin per lot at price p
/// is p * tickValue / tickSize / leverage: the notional converted to account
/// currency through the same tick value, so it holds for crosses and
/// JPY-quoted pairs where contractSize * price / leverage would be off by the
/// quote rate. It is still an estimate (some CFDs use their own margin rates);
/// the EA re-checks with OrderCalcMargin before placing anything. Positions
/// already open are assumed to hold their current P&L while the ladder fills.
MaxLotLadderResult computeMaxLotLadder(MaxLotLadderInput input) {
  final s = input.symbol;
  if (input.bid <= 0 ||
      input.ask <= 0 ||
      input.ask < input.bid ||
      input.balance <= 0 ||
      input.equity <= 0 ||
      input.leverage <= 0 ||
      s.tickSize <= 0 ||
      s.tickValue <= 0 ||
      input.slPrice <= 0 ||
      input.maxOrders < 1) {
    return const MaxLotLadderResult.error(MaxLotLadderError.missingData);
  }

  final isBuy = input.side == OrderSide.buy;
  final entry = isBuy ? input.ask : input.bid;
  // The market side the stop is measured against: a BUY stop triggers on the
  // bid, a SELL stop on the ask.
  final closeSide = isBuy ? input.bid : input.ask;
  if (isBuy ? input.slPrice >= closeSide : input.slPrice <= closeSide) {
    return const MaxLotLadderResult.error(MaxLotLadderError.slWrongSide);
  }

  // "Just above the stop by a little": the last order keeps the broker's
  // minimum stop distance from the stop, and never less than a pip.
  final stopsLevel = (s.stopsLevelPoints ?? 0) * s.point;
  final gap = math.max(stopsLevel, s.pipSize);
  final towardSl = isBuy ? -1.0 : 1.0;
  final lastLevel = _roundToTick(input.slPrice - towardSl * gap, s.tickSize, s.digits);
  final rangeTicks = ((entry - lastLevel) * -towardSl / s.tickSize).round();
  if (rangeTicks < 0) {
    return const MaxLotLadderResult.error(MaxLotLadderError.slTooClose);
  }

  final lot = math.max(0.01, s.volumeMin);
  final moneyPerPricePerLot = s.tickValue / s.tickSize;
  final moneyPerPrice = lot * moneyPerPricePerLot;
  final spread = input.ask - input.bid;
  final usedMargin = input.freeMargin == null ? 0.0 : math.max(0.0, input.equity - input.freeMargin!);
  final riskBudget = input.balance * input.risk.percent / 100;

  final cap = math.min(input.maxOrders, rangeTicks + 1);
  _Check? best;
  for (var n = 1; n <= cap; n++) {
    final check = _check(
      levels: _levels(entry, lastLevel, n, s.tickSize, s.digits),
      sl: input.slPrice,
      isBuy: isBuy,
      moneyPerPrice: moneyPerPrice,
      marginPerUnitPrice: moneyPerPricePerLot * lot / input.leverage,
      spread: spread,
      equity: input.equity,
      usedMargin: usedMargin,
      riskBudget: riskBudget,
      stopOutLevel: input.stopOutLevel,
      stopOutIsMoney: input.stopOutIsMoney,
    );
    if (check.failure == null) best = check;
  }
  if (best == null) {
    return const MaxLotLadderResult.error(MaxLotLadderError.tooSmall);
  }

  final n = best.levels.length;
  MaxLotLimit limitedBy;
  if (n == cap) {
    limitedBy = input.maxOrders <= rangeTicks + 1 ? MaxLotLimit.orderCap : MaxLotLimit.range;
  } else {
    limitedBy =
        _check(
          levels: _levels(entry, lastLevel, n + 1, s.tickSize, s.digits),
          sl: input.slPrice,
          isBuy: isBuy,
          moneyPerPrice: moneyPerPrice,
          marginPerUnitPrice: moneyPerPricePerLot * lot / input.leverage,
          spread: spread,
          equity: input.equity,
          usedMargin: usedMargin,
          riskBudget: riskBudget,
          stopOutLevel: input.stopOutLevel,
          stopOutIsMoney: input.stopOutIsMoney,
        ).failure ??
        MaxLotLimit.risk;
  }

  return MaxLotLadderResult.plan(
    MaxLotLadderPlan(
      levels: best.levels,
      lotPerLevel: lot,
      lossAtSl: best.loss,
      marginAllFilled: best.margin,
      effectiveRiskPercent: best.loss / input.balance * 100,
      limitedBy: limitedBy,
      entry: entry,
      lastLevel: best.levels.last,
    ),
  );
}

class _Check {
  _Check(this.levels, this.loss, this.margin, this.failure);
  final List<double> levels;
  final double loss;
  final double margin;
  final MaxLotLimit? failure;
}

List<double> _levels(double entry, double last, int n, double tickSize, int digits) {
  if (n == 1) return [entry];
  return [
    for (var i = 0; i < n; i++) i == 0 ? entry : _roundToTick(entry + (last - entry) * i / (n - 1), tickSize, digits),
  ];
}

_Check _check({
  required List<double> levels,
  required double sl,
  required bool isBuy,
  required double moneyPerPrice,
  required double marginPerUnitPrice,
  required double spread,
  required double equity,
  required double usedMargin,
  required double riskBudget,
  required double stopOutLevel,
  required bool stopOutIsMoney,
}) {
  double distance(double a, double b) => isBuy ? a - b : b - a;

  var loss = 0.0;
  var margin = 0.0;
  for (final p in levels) {
    loss += moneyPerPrice * distance(p, sl);
    margin += marginPerUnitPrice * p;
  }
  if (loss > riskBudget + 1e-9) return _Check(levels, loss, margin, MaxLotLimit.risk);

  // Walk the fills in order. Order k fills when the market reaches its price;
  // the orders before it are then underwater by their distance to it plus the
  // spread they are marked at.
  // distance(p_j, p_k) == distance(p_j, sl) - distance(p_k, sl), so a running
  // sum keeps this linear in the order count.
  var filledMargin = 0.0;
  var priorDistanceSum = 0.0;
  for (var k = 0; k < levels.length; k++) {
    final dk = distance(levels[k], sl);
    final floating = moneyPerPrice * (priorDistanceSum - k * dk + k * spread);
    priorDistanceSum += dk;
    final need = marginPerUnitPrice * levels[k];
    final free = equity - floating - usedMargin - filledMargin;
    if (free < need - 1e-9) return _Check(levels, loss, margin, MaxLotLimit.margin);
    filledMargin += need;
  }

  // Worst point for the stop-out: everything filled, price at the stop.
  final equityAtSl = equity - loss;
  final totalMargin = usedMargin + margin;
  final stopOutEquity = stopOutIsMoney ? stopOutLevel : stopOutLevel / 100 * totalMargin;
  if (equityAtSl <= stopOutEquity + 1e-9) return _Check(levels, loss, margin, MaxLotLimit.stopOut);

  return _Check(levels, loss, margin, null);
}

/// Snaps to the tick grid, then to the symbol's digits so the wire carries
/// 1.08519 rather than 1.0851899999999999.
double _roundToTick(double price, double tickSize, int digits) =>
    double.parse(((price / tickSize).round() * tickSize).toStringAsFixed(digits));
