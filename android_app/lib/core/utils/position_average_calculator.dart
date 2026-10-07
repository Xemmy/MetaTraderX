/// Volume-weighted average entry price per symbol and side.
///
/// Pure helpers, no widgets -- same arrangement as rescue_calculator.dart and
/// grid_calculator.dart, and tested the same way.
///
/// The whole computation runs app-side off what BASKET_STATUS already
/// reports (`symbol`, `direction`, `volume`, `openPrice`, `floatingPnl`,
/// `swap`, `commission`), so nothing here needs a wire or EA change.
///
/// TWO THINGS THIS DELIBERATELY DOES NOT DO:
///
///  - It never blends BUY and SELL into one average. A buy at 20 averaged
///    with a sell at 10 produces 15, which describes no exposure anyone
///    holds -- those legs make money in opposite directions. Sides are
///    grouped separately and both are shown at once.
///  - It never blends managed and unmanaged positions. Callers pass one or
///    the other. The app keeps that split everywhere else (totalFloatingPnl
///    deliberately excludes hand-opened trades), and quietly merging them
///    here would make one number disagree with the rest of the screen.
library;

import '../models/basket_status.dart';
import '../models/execute_order.dart';

/// How one stop field (SL or TP) looks across every leg on a side.
///
/// Hand-opened fills are never forced onto one shared stop the way a grid's
/// legs are, so a side can easily be half-stopped or carry several different
/// prices. Collapsing that into a single number would just be wrong; this
/// says instead how many legs carry a value and, when they agree, what it is.
class SideStopSummary {
  const SideStopSummary({required this.legsSet, required this.legCount, this.uniformValue});

  /// How many legs on this side carry a value for this stop.
  final int legsSet;

  /// Legs on this side, total -- including ones with no value for this stop.
  final int legCount;

  /// The shared price, when every leg that carries a value for this stop
  /// carries the SAME one. Null when none is set, or when they disagree.
  final double? uniformValue;

  bool get noneSet => legsSet == 0;
  bool get allSet => legsSet == legCount;
}

/// One side of one symbol: every BUY on XAUUSD, or every SELL on it.
class PositionSideAverage {
  const PositionSideAverage({
    required this.symbol,
    required this.direction,
    required this.legCount,
    required this.totalVolume,
    required this.weightedAverageEntry,
    required this.grossPnl,
    required this.costs,
    required this.currentPrice,
    required this.excludedLegs,
    required this.sl,
    required this.tp,
    this.riskToSlUsd,
    this.profitToTpUsd,
    this.pendingCount = 0,
    this.pendingRiskToSlUsd,
    this.pendingProfitToTpUsd,
  });

  final String symbol;
  final OrderSide direction;

  /// How many positions went into the average.
  final int legCount;

  /// Summed lots.
  final double totalVolume;

  /// `sum(openPrice * volume) / sum(volume)` -- the price at which the whole
  /// side, taken together, would show zero PRICE profit.
  final double weightedAverageEntry;

  /// Floating P&L before costs. This is MT5's POSITION_PROFIT, which excludes
  /// swap and commission -- which is exactly why [weightedAverageEntry] is
  /// not the price that gets you out flat. See [netPnl].
  final double grossPnl;

  /// Swap + commission, signed as MT5 reports them (normally negative).
  final double costs;

  /// Last reported price, for [distanceToBreakeven]. Null on an EA build that
  /// does not report it.
  final double? currentPrice;

  /// Legs skipped because the EA did not report an `openPrice` or `volume`
  /// for them (an older build). Non-zero means the average covers only part
  /// of the position, and the UI must say so rather than presenting a
  /// partial figure as the whole.
  final int excludedLegs;

  /// Stop loss / take profit across every leg on this side. See
  /// [SideStopSummary] for why this is not just one price.
  final SideStopSummary sl;
  final SideStopSummary tp;

  /// What every leg's own SL/TP is actually worth in account currency, summed
  /// per leg -- `(|openPrice - stop| / tickSize) * tickValue * volume`, same
  /// formula group_exposure_calculator.dart's `_legUsd` and
  /// grid_modify_calculator.dart's `riskUsd` already use. Computed per LEG's
  /// own entry and stop rather than off [weightedAverageEntry], so this stays
  /// correct even when [sl]/[tp] disagree across fills -- unlike the summary
  /// price, a dollar sum never needed the legs to share one stop.
  ///
  /// Null when no leg on this side carries that stop, or the symbol's tick
  /// value/size hadn't streamed yet -- never a fabricated $0.
  final double? riskToSlUsd;
  final double? profitToTpUsd;

  /// Resting (not yet filled) orders on this same symbol and side, and what
  /// their own SL/TP would be worth if they all filled -- same per-order
  /// formula as [riskToSlUsd], measured from each order's entry price. Null
  /// when no resting order carries that stop or tick meta is missing.
  final int pendingCount;
  final double? pendingRiskToSlUsd;
  final double? pendingProfitToTpUsd;

  /// Open risk plus what the resting orders add -- the whole grid's money at
  /// risk if every level fills and stops out. Null only when both are null.
  double? get totalRiskToSlUsd =>
      riskToSlUsd == null && pendingRiskToSlUsd == null ? null : (riskToSlUsd ?? 0) + (pendingRiskToSlUsd ?? 0);
  double? get totalProfitToTpUsd => profitToTpUsd == null && pendingProfitToTpUsd == null
      ? null
      : (profitToTpUsd ?? 0) + (pendingProfitToTpUsd ?? 0);

  /// What the side is really worth right now, costs included. This is the
  /// number that reaching zero actually means "out flat".
  double get netPnl => grossPnl + costs;

  /// How far price still has to move IN THIS SIDE'S FAVOUR to reach
  /// [weightedAverageEntry], in the symbol's own price units.
  ///
  /// Positive means "not there yet"; negative means price is already past it.
  /// A BUY needs price to rise to its average, a SELL needs it to fall, so
  /// the sign is flipped per side rather than reported as a bare difference
  /// that would read backwards on one of them.
  double? get distanceToBreakeven {
    final price = currentPrice;
    if (price == null) return null;
    return direction == OrderSide.buy
        ? weightedAverageEntry - price
        : price - weightedAverageEntry;
  }

  /// True once this side is showing a profit net of its own costs.
  bool get isNetPositive => netPnl > 0;
}

/// `sum(openPrice * volume) / sum(volume)` over [legs].
///
/// Returns null when nothing usable is left -- no legs, no reported entry
/// prices, or zero total volume. Null rather than 0: a 0 average would render
/// as a real price and be believed.
double? weightedAverageEntry(Iterable<BasketPosition> legs) {
  var weighted = 0.0;
  var volume = 0.0;
  for (final leg in legs) {
    final price = leg.openPrice;
    final lots = leg.volume;
    if (price == null || lots == null || lots <= 0) continue;
    weighted += price * lots;
    volume += lots;
  }
  if (volume <= 0) return null;
  return weighted / volume;
}

/// Groups [positions] into one entry per (symbol, side).
///
/// Sorted by symbol then side (buys before sells) so the panel's ordering is
/// stable across rebuilds rather than following whatever order the EA
/// happened to walk its position list in.
///
/// [tickInfoForSymbol] supplies each symbol's tick value/size for
/// [PositionSideAverage.riskToSlUsd]/[profitToTpUsd]. Null (the default)
/// leaves both unset for every side -- callers that don't have live tick
/// meta yet (or don't want the $ figures at all) get exactly the prior
/// behaviour.
///
/// [pendingOrders] are resting orders (unfilled grid legs). They never enter
/// the average, P&L or stop summaries -- they have no fill -- but those on a
/// side that already has fills feed its pending* risk/profit figures.
List<PositionSideAverage> averagesBySymbolAndSide(
  Iterable<BasketPosition> positions, {
  ({double tickValue, double tickSize})? Function(String symbol)? tickInfoForSymbol,
  Iterable<PendingOrder> pendingOrders = const [],
}) {
  final pendingBuckets = <String, List<PendingOrder>>{};
  for (final order in pendingOrders) {
    final side = order.direction;
    if (side == null) continue;
    pendingBuckets.putIfAbsent('${order.symbol}|${side.name}', () => []).add(order);
  }

  final buckets = <String, List<BasketPosition>>{};
  for (final position in positions) {
    // A leg with no side cannot be assigned to one; an older EA build simply
    // doesn't get this panel for that position rather than being guessed at.
    final side = position.direction;
    if (side == null) continue;
    buckets.putIfAbsent('${position.symbol}|${side.name}', () => []).add(position);
  }

  final result = <PositionSideAverage>[];
  for (final entry in buckets.entries) {
    final legs = entry.value;
    final average = weightedAverageEntry(legs);
    if (average == null) continue;

    var volume = 0.0;
    var gross = 0.0;
    var costs = 0.0;
    var excluded = 0;
    double? current;
    var slSet = 0;
    double? slUniform;
    var slDisagrees = false;
    var tpSet = 0;
    double? tpUniform;
    var tpDisagrees = false;

    final tickInfo = tickInfoForSymbol?.call(legs.first.symbol);
    final hasTickInfo = tickInfo != null && tickInfo.tickValue > 0 && tickInfo.tickSize > 0;
    var riskUsd = 0.0;
    var profitUsd = 0.0;

    for (final leg in legs) {
      gross += leg.floatingPnl;
      costs += leg.swap + leg.commission;
      if (leg.openPrice == null || leg.volume == null || leg.volume! <= 0) {
        excluded++;
      } else {
        volume += leg.volume!;
      }
      current ??= leg.currentPrice;
      if (leg.sl != null) {
        slSet++;
        if (slUniform == null) {
          slUniform = leg.sl;
        } else if (slUniform != leg.sl) {
          slDisagrees = true;
        }
      }
      if (leg.tp != null) {
        tpSet++;
        if (tpUniform == null) {
          tpUniform = leg.tp;
        } else if (tpUniform != leg.tp) {
          tpDisagrees = true;
        }
      }
      // Each leg's own entry/stop/volume, not the side's averaged/summed
      // figures -- a $ risk sum stays correct leg by leg even when the SL/TP
      // themselves disagree across fills.
      if (hasTickInfo && leg.openPrice != null && leg.volume != null && leg.volume! > 0) {
        if (leg.sl != null) {
          riskUsd += (leg.openPrice! - leg.sl!).abs() / tickInfo.tickSize * tickInfo.tickValue * leg.volume!;
        }
        if (leg.tp != null) {
          profitUsd += (leg.openPrice! - leg.tp!).abs() / tickInfo.tickSize * tickInfo.tickValue * leg.volume!;
        }
      }
    }

    final resting = pendingBuckets[entry.key] ?? const <PendingOrder>[];
    var pendingRiskUsd = 0.0;
    var pendingProfitUsd = 0.0;
    var pendingSlSet = 0;
    var pendingTpSet = 0;
    if (hasTickInfo) {
      for (final order in resting) {
        if (order.volume <= 0 || order.price <= 0) continue;
        if (order.sl != null) {
          pendingSlSet++;
          pendingRiskUsd += (order.price - order.sl!).abs() / tickInfo.tickSize * tickInfo.tickValue * order.volume;
        }
        if (order.tp != null) {
          pendingTpSet++;
          pendingProfitUsd += (order.price - order.tp!).abs() / tickInfo.tickSize * tickInfo.tickValue * order.volume;
        }
      }
    }

    result.add(PositionSideAverage(
      symbol: legs.first.symbol,
      direction: legs.first.direction!,
      legCount: legs.length,
      totalVolume: volume,
      weightedAverageEntry: average,
      grossPnl: gross,
      costs: costs,
      currentPrice: current,
      excludedLegs: excluded,
      sl: SideStopSummary(
        legsSet: slSet,
        legCount: legs.length,
        uniformValue: slDisagrees ? null : slUniform,
      ),
      tp: SideStopSummary(
        legsSet: tpSet,
        legCount: legs.length,
        uniformValue: tpDisagrees ? null : tpUniform,
      ),
      riskToSlUsd: hasTickInfo && slSet > 0 ? riskUsd : null,
      profitToTpUsd: hasTickInfo && tpSet > 0 ? profitUsd : null,
      pendingCount: resting.length,
      pendingRiskToSlUsd: pendingSlSet > 0 ? pendingRiskUsd : null,
      pendingProfitToTpUsd: pendingTpSet > 0 ? pendingProfitUsd : null,
    ));
  }

  result.sort((a, b) {
    final bySymbol = a.symbol.compareTo(b.symbol);
    if (bySymbol != 0) return bySymbol;
    return a.direction == b.direction ? 0 : (a.direction == OrderSide.buy ? -1 : 1);
  });
  return result;
}

/// Legs whose (symbol, side) appears in BOTH [managed] and [unmanaged].
///
/// The one deliberate exception to this file's "never blend managed and
/// unmanaged" rule: a caller that wants a blended view for exactly the pairs
/// where both provenances actually coexist (the rest of the app still shows
/// each provenance's own average separately). A leg with no [BasketPosition.
/// direction] can't be matched to a side, same as [averagesBySymbolAndSide].
List<BasketPosition> positionsWithBothManagedAndHandOpened(
  Iterable<BasketPosition> managed,
  Iterable<BasketPosition> unmanaged,
) {
  String? keyFor(BasketPosition p) {
    final side = p.direction;
    if (side == null) return null;
    return '${p.symbol}|${side.name}';
  }

  final managedList = managed.toList();
  final unmanagedList = unmanaged.toList();

  final managedKeys = managedList.map(keyFor).whereType<String>().toSet();
  final unmanagedKeys = unmanagedList.map(keyFor).whereType<String>().toSet();
  final overlapKeys = managedKeys.intersection(unmanagedKeys);
  if (overlapKeys.isEmpty) return const [];

  return [
    ...managedList.where((p) => overlapKeys.contains(keyFor(p))),
    ...unmanagedList.where((p) => overlapKeys.contains(keyFor(p))),
  ];
}
