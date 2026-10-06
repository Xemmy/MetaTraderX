import '../models/execute_order.dart';

/// Converts a stop-loss distance in points into the absolute price the wire
/// protocol actually expects, using the same reference price the EA uses
/// for entry (ask for BUY, bid for SELL -- see BridgeEA.mq5's
/// `OpenTrancheGroup`).
double stopLossPriceFromPoints({
  required OrderSide side,
  required double points,
  required double point,
  required double bid,
  required double ask,
}) {
  final distance = points * point;
  return side == OrderSide.buy ? ask - distance : bid + distance;
}

double takeProfitPriceFromPoints({
  required OrderSide side,
  required double points,
  required double point,
  required double bid,
  required double ask,
}) {
  final distance = points * point;
  return side == OrderSide.buy ? ask + distance : bid - distance;
}

/// The price distance at which [lots] of a symbol gain/lose [money] (account
/// currency): `money / (lots * tickValue / tickSize)`. Rounded to the nearest
/// tick and never below one tick, mirroring `ModifyMoneyToPriceDistance` in
/// mt5_ea/BasketManager.mqh. Null when any input is unusable, so callers can
/// show an error instead of sending a nonsense stop.
double? priceDistanceFromMoney({
  required double money,
  required double lots,
  required double tickValue,
  required double tickSize,
}) {
  if (money <= 0 || lots <= 0 || tickValue <= 0 || tickSize <= 0) return null;
  final raw = money / (lots * (tickValue / tickSize));
  final ticks = (raw / tickSize).round();
  return (ticks < 1 ? 1 : ticks) * tickSize;
}

/// Stop-loss price at which this order loses [money] -- the money analogue of
/// [stopLossPriceFromPoints] (ask for BUY, bid for SELL).
double? stopLossPriceFromMoney({
  required OrderSide side,
  required double money,
  required double lots,
  required double tickValue,
  required double tickSize,
  required double bid,
  required double ask,
}) {
  final distance = priceDistanceFromMoney(money: money, lots: lots, tickValue: tickValue, tickSize: tickSize);
  if (distance == null) return null;
  return side == OrderSide.buy ? ask - distance : bid + distance;
}

/// Take-profit price at which this order makes [money] -- the money analogue
/// of [takeProfitPriceFromPoints].
double? takeProfitPriceFromMoney({
  required OrderSide side,
  required double money,
  required double lots,
  required double tickValue,
  required double tickSize,
  required double bid,
  required double ask,
}) {
  final distance = priceDistanceFromMoney(money: money, lots: lots, tickValue: tickValue, tickSize: tickSize);
  if (distance == null) return null;
  return side == OrderSide.buy ? ask + distance : bid - distance;
}

/// The inverse of [stopLossPriceFromPoints]: reads an absolute stop-loss
/// price back as a pips distance, inferring which side the trader must mean
/// from where the price sits relative to the market.
///
/// The Command Bar has no side selected until BUY or SELL is actually
/// tapped, so an exact price is the only thing that can disambiguate: a stop
/// *below* the market can only belong to a BUY, one *above* it only to a
/// SELL. Returns null when the price is unusable (non-positive, or the
/// symbol has no pip size yet), so callers can leave the pips box alone
/// rather than writing a nonsense distance.
({double pips, OrderSide side})? pipsFromStopLossPrice({
  required double price,
  required double pipSize,
  required double bid,
  required double ask,
}) {
  if (price <= 0 || pipSize <= 0) return null;
  // Mirrors stopLossPriceFromPoints' own reference prices (ask for BUY, bid
  // for SELL), so price -> pips -> price is lossless.
  if (price < ask) return (pips: (ask - price) / pipSize, side: OrderSide.buy);
  if (price > bid) return (pips: (price - bid) / pipSize, side: OrderSide.sell);
  return null;
}

/// The inverse of [takeProfitPriceFromPoints] -- see [pipsFromStopLossPrice]
/// for why the side has to be inferred. A take profit is on the opposite
/// side of the market from a stop, so the comparisons flip.
///
/// Unlike a stop, a take profit resting *inside* the spread is genuinely
/// ambiguous rather than merely tight (it is neither above the ask nor below
/// the bid), so that case returns null too.
({double pips, OrderSide side})? pipsFromTakeProfitPrice({
  required double price,
  required double pipSize,
  required double bid,
  required double ask,
}) {
  if (price <= 0 || pipSize <= 0) return null;
  if (price > ask) return (pips: (price - ask) / pipSize, side: OrderSide.buy);
  if (price < bid) return (pips: (bid - price) / pipSize, side: OrderSide.sell);
  return null;
}

/// Validates that a stop-loss price is actually on the correct side of the
/// market for the order's direction.
///
/// BridgeEA.mq5's own check (`slDistance = MathAbs(entryPrice - stopLoss);
/// if (slDistance <= 0) reject`) only catches an exact price match -- an
/// inverted stop (e.g. a BUY with its stop *above* entry) would sail
/// through the EA uncaught. This has to be validated client-side instead.
String? validateStopLossPrice({
  required OrderSide side,
  required double stopLossPrice,
  required double bid,
  required double ask,
}) {
  if (stopLossPrice <= 0) return 'Stop loss must be a positive price';
  if (side == OrderSide.buy && stopLossPrice >= ask) {
    return 'Stop loss must be below the current ask price for a BUY order';
  }
  if (side == OrderSide.sell && stopLossPrice <= bid) {
    return 'Stop loss must be above the current bid price for a SELL order';
  }
  return null;
}

/// Converts a stop-loss/take-profit distance in pips into the symbol's raw
/// point units -- the unit [SymbolInfo.tickValue] is actually priced in.
///
/// Feeding pips straight into a `points * tickValue` risk calculation (as
/// the Cumulative Risk Preview used to) understates risk by up to 10x on
/// 3/5-digit symbols, where one pip is 10 points: a 10-pip SL on 1 lot of a
/// 5-digit EURUSD is a $100 risk, not the $10 that math produced.
double pipsToPoints({required double pips, required double pipSize, required double point}) {
  if (point <= 0) return pips;
  return pips * pipSize / point;
}

/// Explains why this trade is worth a second look, or null when there's
/// nothing to flag. Never a reason to disable BUY/SELL -- the trader always
/// has the final call; a wide spread or a tight stop on a volatile symbol is
/// routine on gold/indices, not a broker error, and the previous hard block
/// left the buttons dead with no explanation at all whenever it fired. The
/// EA and vps_bridge still reject whatever the broker's own
/// `SYMBOL_TRADE_STOPS_LEVEL` won't accept; this is purely advisory.
String? describeExecutionRisk({
  required double slPips,
  required double spreadPoints,
  required double point,
  required double pipSize,
  double wideSpreadPips = 3.0,
}) {
  if (pipSize <= 0) return null;
  final spreadPips = (spreadPoints * point) / pipSize;
  final tightAgainstSpread = slPips > 0 && slPips <= spreadPips;
  final wideSpread = spreadPips >= wideSpreadPips;

  if (tightAgainstSpread && wideSpread) {
    return 'Spread is ${spreadPips.toStringAsFixed(1)} pips -- wider than your ${slPips.toStringAsFixed(1)} pip SL. The broker will likely reject this stop.';
  }
  if (tightAgainstSpread) {
    return 'Your ${slPips.toStringAsFixed(1)} pip SL is inside the ${spreadPips.toStringAsFixed(1)} pip spread -- the broker will likely reject this stop.';
  }
  if (wideSpread) {
    return 'Spread is ${spreadPips.toStringAsFixed(1)} pips, wider than usual -- entry price may slip.';
  }
  return null;
}

String? validateTakeProfitPrice({
  required OrderSide side,
  required double? takeProfitPrice,
  required double bid,
  required double ask,
}) {
  if (takeProfitPrice == null) return null;
  if (takeProfitPrice <= 0) return 'Take profit must be a positive price';
  if (side == OrderSide.buy && takeProfitPrice <= ask) {
    return 'Take profit must be above the current ask price for a BUY order';
  }
  if (side == OrderSide.sell && takeProfitPrice >= bid) {
    return 'Take profit must be below the current bid price for a SELL order';
  }
  return null;
}
