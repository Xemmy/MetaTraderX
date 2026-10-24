import 'deploy_strategy_x.dart';
import 'execute_order.dart';

/// The guard codes this build knows how to offer a "Trade Anyway" override
/// for. Mirrors vps_bridge's OVERRIDABLE_GUARDS
/// (src/risk/overridableGuards.ts) -- the bridge is the authority and will
/// ignore an override for anything not on its own list, so this set only
/// decides whether the *button* is offered.
///
/// Deliberately narrow. These are judgement calls (the market is trending, so
/// a range strategy is a bad fit; the quote moved, so a market order may fill
/// elsewhere), not capital protection. DRAWDOWN_LIMIT_EXCEEDED,
/// DAILY_LOSS_LIMIT_EXCEEDED, GRID_RISK_EXCEEDED and
/// MARGIN_REQUIREMENT_EXCEEDED are deliberately absent: those exist to stop an account being blown up or
/// margin-called, and stay hard blocks with no button.
const Set<String> kOverridableGuardCodes = {'MARKET_REGIME_TRENDING', 'SLIPPAGE_EXCEEDED'};

/// A command the bridge refused, retained so the trader can act on it
/// instead of watching a snackbar disappear.
///
/// Generic on purpose: adding a future overridable guard needs only its code
/// added to [kOverridableGuardCodes] here and to the bridge's own list -- the
/// card and its button are driven off [overridable] and need no change.
class BlockedAction {
  const BlockedAction({
    required this.code,
    required this.reason,
    required this.at,
    this.deployId,
    this.gridPayload,
    this.orderPayload,
  });

  /// The bridge's guard code, e.g. `MARKET_REGIME_TRENDING`.
  final String code;

  /// The guard's explanation, run through `wire_labels.dart`'s
  /// `humanGuardMessage`: a short plain-language label goes in front (or a
  /// humanized [code] stands in if the bridge sent no detail), but the
  /// bridge's own detail is never dropped or replaced, so a new guard's
  /// reasoning still shows up without an app change.
  final String reason;

  final DateTime at;

  /// The deployId/orderId the rejection refers to, when the bridge tagged it.
  final String? deployId;

  /// The original grid deploy, kept so [overridable] rejections can be
  /// resubmitted verbatim with `overrideGuard` set. Null for rejections of
  /// commands this build can't replay.
  final DeployStrategyXPayload? gridPayload;

  /// Whether to offer the Trade Anyway button. Requires both a guard on the
  /// overridable list and something to actually resend.
  bool get overridable => kOverridableGuardCodes.contains(code) && (gridPayload != null || orderPayload != null);

  /// The original manual order, kept so a SLIPPAGE_EXCEEDED rejection can be
  /// resent with `overrideGuard` set (Trade Anyway on the Manual ticket).
  final ExecuteOrderPayload? orderPayload;
}

/// A Strategy X grid the EA has registered but parked -- Distance-Aware Grid
/// Deployment Guard. It has no open positions and no pending orders, so it
/// appears nowhere in the Positions tab's position groups; this is the only
/// record that it exists at all.
class PendingDeploy {
  const PendingDeploy({
    required this.deployId,
    required this.at,
    this.lastWarning,
  });

  final String deployId;
  final DateTime at;

  /// The most recent GRID_WARNING for this deploy: price reached the range
  /// but the trend re-check still blocked activation. Null while price
  /// simply hasn't arrived yet.
  final GridWarningSummary? lastWarning;

  PendingDeploy copyWith({GridWarningSummary? lastWarning}) =>
      PendingDeploy(deployId: deployId, at: at, lastWarning: lastWarning ?? this.lastWarning);
}

/// The parts of a GRID_WARNING worth keeping on a [PendingDeploy].
class GridWarningSummary {
  const GridWarningSummary({required this.reason, required this.adx});

  final String reason;
  final double adx;
}
