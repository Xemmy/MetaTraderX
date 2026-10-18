import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/emergency_halt.dart';
import '../../../core/models/market_regime.dart';
import '../../../core/models/mtf_structure.dart';
import '../../../core/models/structure_analysis_error.dart';
import '../../dashboard/providers/dashboard_providers.dart';

/// Phase RISK: Account Capital Protection & Hard Emergency Kill-Switch --
/// the chart/trading-overlay-facing read of the Safety Lockout state the
/// EA's local hard equity kill-switch and the VPS bridge's floating-
/// drawdown/daily-loss guards can both trigger, plus the PANIC action.
///
/// True once the selected account has an [EmergencyHaltStatus] -- i.e. the
/// EA's equity kill-switch has fired. Drives the red "SAFETY LOCKOUT
/// ACTIVE" banner shown across the trading overlay/app header.
final safetyLockoutActiveProvider = Provider<bool>((ref) {
  return ref.watch(dashboardProvider.select((s) => s.emergencyHalt)) != null;
});

/// The full halt detail (reason/equity/peak/drawdown%) for the selected
/// account, null while no halt has been reported.
final emergencyHaltStatusProvider = Provider<EmergencyHaltStatus?>((ref) {
  return ref.watch(dashboardProvider.select((s) => s.emergencyHalt));
});

/// Phase 13 Smart Market Regime Detection: the chart-facing read of the
/// selected account's latest MARKET_REGIME broadcast (see
/// mt5_ea/MarketRegimeAnalyzer.mqh), null until the EA's first post-connect
/// candle close. Drives SmartAnalysisPanel's Market Regime Badge and Auto-
/// Grid Suggestion.
final marketRegimeStatusProvider = Provider<MarketRegimeStatus?>((ref) {
  return ref.watch(dashboardProvider.select((s) => s.marketRegime));
});

/// Multi-Timeframe Structure & POI Engine: the selected account's latest
/// MTF_STRUCTURE broadcast (see mt5_ea/MtfStructureAnalyzer.mqh), null until
/// the EA's first structural reading. Backs the Structure Map screen.
///
/// Advisory only -- unlike [marketRegimeStatusProvider], nothing derived
/// from this gates or pre-fills a trade.
final mtfStructureProvider = Provider<MtfStructureMap?>((ref) {
  return ref.watch(dashboardProvider.select((s) => s.mtfStructure));
});

/// The bridge's STRUCTURE_SNAPSHOT reply, carrying its own availability and
/// freshness verdict alongside the map. Pull-based: only changes in response
/// to a GET_STRUCTURE_SNAPSHOT the app sent.
final structureSnapshotProvider = Provider<MtfStructureSnapshot?>((ref) {
  return ref.watch(dashboardProvider.select((s) => s.structureSnapshot));
});

/// Backs the mobile UI header's "PANIC: CLOSE ALL POSITIONS" button.
/// Deliberately a thin wrapper over [dashboardProvider]'s notifier: it
/// holds no state of its own, so every consumer always agrees with
/// whatever the bridge/EA most recently reported for the selected account.
final chartTradingControllerProvider = Provider<ChartTradingController>((ref) {
  return ChartTradingController(ref);
});

class ChartTradingController {
  ChartTradingController(this._ref);

  final Ref _ref;

  /// PANIC: CLOSE ALL POSITIONS. Sends NUKE_ALL (cancels every pending
  /// order and force-closes every position this EA owns; see
  /// mt5_ea/BasketManager.mqh) -- the same immediate force-close signal
  /// the Basket & Execution Control panel's "Nuke All" button already
  /// uses.
  ///
  /// Deliberately bypasses any local Safety Lockout state check -- unlike
  /// order-submission actions (EXECUTE_ORDER/DEPLOY_STRATEGY_X), a
  /// close-everything action is never something a lockout should block,
  /// and the whole point of a panic button is that it still works even
  /// while the app's own lockout banner is showing, or if that state is
  /// stale/unknown. Returns false only if there is no live bridge
  /// connection to send it over -- the caller is expected to surface that
  /// the same way every other disconnected-send failure does (see
  /// DashboardState.lastOrderFeedback, which this already populates on a
  /// failed send).
  ///
  /// That bypass is about GATING, not about confirmation. Callers must still
  /// confirm with the user first: this closes every position and cancels
  /// every pending order the EA owns, and the AppBar button that calls it
  /// sits on all five tabs beside the account dropdown, where a mis-tap is
  /// entirely possible. See MainScreen._confirmPanicCloseAll, which names the
  /// live counts and P&L before firing. Nothing here re-checks that, because
  /// a lockout must never be able to block closing out -- but nothing should
  /// call it straight from an onPressed either.
  bool panicCloseAll() {
    return _ref.read(dashboardProvider.notifier).nukeAll();
  }
}

/// The EA's latest STRUCTURE_ANALYSIS_ERROR, if any. The Structure Map screen
/// settles its in-flight re-run with it only when the `requestId` matches.
final structureErrorProvider = Provider<StructureAnalysisError?>((ref) {
  return ref.watch(dashboardProvider.select((s) => s.structureError));
});
