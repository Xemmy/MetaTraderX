import '../models/basket_status.dart';
import '../models/symbol_info.dart';

/// A position group's SL/TP exposure, in account currency, split by whether
/// still-resting legs are counted.
///
/// Mirrors the same per-leg formula grid_modify_calculator.dart's `riskUsd`
/// and vps_bridge/src/analysis/symbolExposure.ts already use --
/// `(|entry - stop| / tickSize) * tickValue * volume` -- summed once over
/// open positions alone and once over open positions plus pending orders.
class GroupExposureTotals {
  const GroupExposureTotals({
    required this.slOpenUsd,
    required this.slWithPendingUsd,
    required this.tpOpenUsd,
    required this.tpWithPendingUsd,
    required this.hasOpenSl,
    required this.hasPendingSl,
    required this.hasOpenTp,
    required this.hasPendingTp,
  });

  final double slOpenUsd;
  final double slWithPendingUsd;
  final double tpOpenUsd;
  final double tpWithPendingUsd;

  /// Whether at least one open position has an SL/TP set -- distinguishes
  /// "$0 exposure" from "nothing to compute yet".
  final bool hasOpenSl;
  final bool hasOpenTp;

  /// Whether at least one pending order (on top of any open positions) has
  /// an SL/TP set.
  final bool hasPendingSl;
  final bool hasPendingTp;

  static const zero = GroupExposureTotals(
    slOpenUsd: 0,
    slWithPendingUsd: 0,
    tpOpenUsd: 0,
    tpWithPendingUsd: 0,
    hasOpenSl: false,
    hasPendingSl: false,
    hasOpenTp: false,
    hasPendingTp: false,
  );
}

/// Computes a group's total SL and TP exposure, open-only and open+pending.
///
/// Skips any leg missing a price to measure from (`volume`/`openPrice` on a
/// [BasketPosition] can be null against an EA build older than those
/// BASKET_STATUS fields) or missing the stop itself (`sl`/`tp` null means
/// unset, not zero-distance). Rescue-adopted positions use their plain `sl`
/// field like any other leg -- `rescueSlDistance` is a separate synthetic
/// stop the Rescue Hedge machinery tracks on its own and isn't folded in
/// here.
///
/// Returns [GroupExposureTotals.zero] when the symbol's tick meta isn't
/// known yet (not yet streamed), rather than a fabricated figure.
GroupExposureTotals computeGroupExposureTotals({
  required List<BasketPosition> positions,
  required List<PendingOrder> pendingOrders,
  required SymbolInfo symbolInfo,
}) {
  if (symbolInfo.tickSize <= 0 || symbolInfo.tickValue <= 0) {
    return GroupExposureTotals.zero;
  }

  var slOpen = 0.0;
  var tpOpen = 0.0;
  var hasOpenSl = false;
  var hasOpenTp = false;

  for (final position in positions) {
    final volume = position.volume;
    final entry = position.openPrice;
    if (volume == null || volume <= 0 || entry == null || entry <= 0) continue;

    if (position.sl != null) {
      slOpen += _legUsd(entry, position.sl!, volume, symbolInfo);
      hasOpenSl = true;
    }
    if (position.tp != null) {
      tpOpen += _legUsd(entry, position.tp!, volume, symbolInfo);
      hasOpenTp = true;
    }
  }

  var slPending = 0.0;
  var tpPending = 0.0;
  var hasPendingSl = false;
  var hasPendingTp = false;

  for (final order in pendingOrders) {
    if (order.volume <= 0 || order.price <= 0) continue;

    if (order.sl != null) {
      slPending += _legUsd(order.price, order.sl!, order.volume, symbolInfo);
      hasPendingSl = true;
    }
    if (order.tp != null) {
      tpPending += _legUsd(order.price, order.tp!, order.volume, symbolInfo);
      hasPendingTp = true;
    }
  }

  return GroupExposureTotals(
    slOpenUsd: slOpen,
    slWithPendingUsd: slOpen + slPending,
    tpOpenUsd: tpOpen,
    tpWithPendingUsd: tpOpen + tpPending,
    hasOpenSl: hasOpenSl,
    hasPendingSl: hasPendingSl,
    hasOpenTp: hasOpenTp,
    hasPendingTp: hasPendingTp,
  );
}

double _legUsd(double entryPrice, double stopPrice, double volume, SymbolInfo symbolInfo) {
  return ((entryPrice - stopPrice).abs() / symbolInfo.tickSize) * symbolInfo.tickValue * volume;
}
