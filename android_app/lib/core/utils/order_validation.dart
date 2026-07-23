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
