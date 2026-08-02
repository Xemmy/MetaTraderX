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

/// True when this trade shouldn't be sent as-is: either [slPips] is tighter
/// than the live spread -- an order that close almost certainly violates
/// the broker's minimum stop level (`SYMBOL_TRADE_STOPS_LEVEL`), which the
/// app has no live reading of, so the spread itself is the best available
/// proxy for "too tight" -- or the live spread has itself widened past
/// [dangerousSpreadPips], which alone makes any fresh entry a bad idea.
/// Callers gray out execution and flag the Cumulative Risk Pill red when
/// this is true.
bool isExecutionRiskDangerous({
  required double slPips,
  required double spreadPoints,
  required double point,
  required double pipSize,
  double dangerousSpreadPips = 3.0,
}) {
  if (pipSize <= 0) return false;
  final spreadPips = (spreadPoints * point) / pipSize;
  if (spreadPips >= dangerousSpreadPips) return true;
  return slPips > 0 && slPips <= spreadPips;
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
