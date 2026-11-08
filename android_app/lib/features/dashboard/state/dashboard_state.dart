import '../../../core/models/account_info.dart';
import '../../../core/models/account_snapshot.dart';
import '../../../core/models/basket_control.dart';
import '../../../core/models/basket_status.dart';
import '../../../core/models/broker_profile.dart';
import '../../../core/models/broker_symbol.dart';
import '../../../core/models/ea_config.dart';
import '../../../core/models/emergency_halt.dart';
import '../../../core/models/equity_history.dart';
import '../../../core/models/grid_cycle.dart';
import '../../../core/models/grid_zone_status.dart';
import '../../../core/models/market_regime.dart';
import '../../../core/models/max_lot_ladder_status.dart';
import '../../../core/models/mtf_structure.dart';
import '../../../core/models/structure_analysis_error.dart';
import '../../../core/models/profit_cycle.dart';
import '../../../core/models/profit_cycle_ended.dart';
import '../../../core/models/regime_history.dart';
import '../../../core/models/rescue_ended.dart';
import '../../../core/models/rescue_status.dart';
import '../../../core/models/reset_zone.dart';
import '../../../core/models/set_global_breakeven_trail.dart';
import '../../../core/models/strategy_deploys_status.dart';
import '../../../core/models/strategy_recommendation.dart';
import '../../../core/models/symbol_exposure.dart';
import '../../../core/models/symbol_info.dart';
import '../../../core/models/tick.dart';
import '../../../core/models/trade_update.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/models/blocked_action.dart';
import '../../assistant/state/assistant_turn.dart';
import 'copy_batch.dart';

/// Sentinel used by [DashboardState.copyWith] to tell "no value passed,
/// keep the current one" apart from "explicitly clear this to null".
const Object _unset = Object();

/// Feedback for the most recently submitted order, from the bridge's
/// ACK/ERROR reply. Cleared once the user dismisses it.
///
/// Note this never carries an orderId -- vps_bridge's ACK/ERROR envelope
/// (`sendAck`, wsServer.ts) is `{type, ackType/code, timestamp}` only, with
/// nothing that ties it back to which order it answers. A screen that needs
/// to know "is this feedback about *my* in-flight order" (the Command Bar's
/// status strip) has to reason about that itself from local "am I waiting
/// on a submit right now" state, not from this class.
class OrderFeedback {
  const OrderFeedback({required this.success, required this.message, this.copyBatchId});

  final bool success;
  final String message;

  /// Set when this feedback summarises a copied order, so the snackbar can
  /// offer the per-account breakdown (see [DashboardState.copyBatches]).
  final String? copyBatchId;
}

/// Live state shown across the app's tabs: connection health to
/// vps_bridge (one WSS connection, shared by every account), the trader's
/// mode/risk selections (also shared), and a per-account_id map of
/// [AccountSnapshot]s -- one per connected MT5 terminal -- with
/// [selectedAccountId] picking which one the Dashboard/Execution/
/// Positions/Activity tabs currently display (Multi-Account Selector,
/// CLAUDE.md "simultaneous multi-account routing").
///
/// Everything that used to be a flat scalar here (balance, symbolInfo,
/// basketStatus, ...) is now a getter delegating to the selected
/// account's snapshot, so existing per-field consumers don't need to know
/// about the multi-account map at all.
class DashboardState {
  const DashboardState({
    this.connectionStatus = WebSocketConnectionStatus.disconnected,
    this.lastConnectionError,
    this.latencyMs,
    this.telemetryStale = false,
    this.riskPresetPercent = defaultRiskPreset,
    this.accounts = const {},
    this.selectedAccountId,
    this.lastOrderFeedback,
    this.assistantConversation = const [],
    this.isAssistantResponding = false,
    this.proposalOutcomes = const {},
    this.staleAccountIds = const {},
    this.copyBatches = const [],
  });

  static const List<double> riskPresets = [0.5, 1.0, 2.0];
  static const double defaultRiskPreset = 1.0;
  static const int maxRecentTradeUpdates = AccountSnapshot.maxRecentTradeUpdates;
  static const int maxRecentGridCycles = AccountSnapshot.maxRecentGridCycles;

  final WebSocketConnectionStatus connectionStatus;

  /// The most recent connection failure, if any -- e.g. a TLS handshake
  /// error, connection refused, or an unexpected close. Cleared once a
  /// connection actually succeeds. See WebSocketService.errorStream.
  final String? lastConnectionError;

  /// Most recent round-trip latency (app send -> bridge ACK) in
  /// milliseconds, for the Dashboard's VPS connection status indicator.
  /// Null until the first ACK is observed.
  final int? latencyMs;

  /// True when the socket still reports [connectionStatus] ==
  /// [WebSocketConnectionStatus.connected] but no inbound bridge message
  /// (broadcast, ACK, or error) has landed in over 5 seconds -- a half-open
  /// connection the transport layer hasn't noticed is dead yet. Distinct
  /// from an outright disconnect: the UI treats this the same as
  /// Reconnecting... (orange badge, BUY/SELL frozen) rather than surfacing
  /// stale prices as if they were live. See DashboardNotifier's telemetry
  /// watchdog.
  final bool telemetryStale;

  final double riskPresetPercent;

  /// account_id -> live snapshot, one entry per MT5 terminal the bridge
  /// has relayed at least one broadcast for since this connection opened.
  final Map<String, AccountSnapshot> accounts;

  /// Which account the Dashboard/Execution/Positions/Activity tabs
  /// currently display. Auto-set to the first account ever seen; null
  /// only before any ACCOUNT_INFO/TICK/TRADE_UPDATE/BASKET_STATUS has
  /// arrived for any account.
  final String? selectedAccountId;

  final OrderFeedback? lastOrderFeedback;

  /// AI Assistant session (features/assistant/): every question asked since
  /// the app started, in order. In-memory only, like the pre-set-question
  /// screen it replaces -- never persisted, never per-account (a
  /// conversation is a UI session concept, not account telemetry).
  final List<AssistantTurn> assistantConversation;

  /// True from the moment a question is sent until its ASSISTANT_RESPONSE
  /// or error arrives. Buffered (v1): the whole answer lands at once, so
  /// this is a simple boolean, not a streaming progress state.
  final bool isAssistantResponding;

  /// Apply progress per assistant proposal id (absent = still ready).
  final Map<String, ProposalOutcome> proposalOutcomes;

  /// Accounts that have sent nothing for a while (DashboardNotifier's
  /// watchdog). Shown as offline and never offered as copy targets.
  final Set<String> staleAccountIds;

  /// Recent copied orders, newest first, each with its per-account legs.
  final List<CopyBatch> copyBatches;

  CopyBatch? copyBatch(String id) {
    for (final b in copyBatches) {
      if (b.id == id) return b;
    }
    return null;
  }

  AccountSnapshot get _selected => selectedAccountId == null ? const AccountSnapshot() : (accounts[selectedAccountId] ?? const AccountSnapshot());

  /// Sorted for stable AppBar dropdown ordering.
  List<MapEntry<String, AccountSnapshot>> get sortedAccountEntries =>
      accounts.entries.toList()..sort((a, b) => a.key.compareTo(b.key));

  BrokerProfile? get detectedBrokerProfile => _selected.detectedBrokerProfile;
  String? get brokerCompanyRaw => _selected.brokerCompanyRaw;
  String? get marginMode => _selected.marginMode;
  bool? get hedgingSupported => _selected.hedgingSupported;

  /// Whether a hedge can be opened on the selected account. Fails closed on
  /// an unknown margin mode -- see [AccountSnapshot.canHedge].
  bool get canHedge => _selected.canHedge;

  /// Every Rescue Hedge currently running on the selected account.
  List<RescueEntry> get rescues => _selected.rescues;

  /// The most recent rescue the EA refused, with its reason.
  RescueRejectedPayload? get lastRescueRejection => _selected.lastRescueRejection;

  /// The most recent rescue that ENDED on the selected account, with its
  /// outcome -- a finished rescue leaves [rescues] by absence.
  RescueEndedPayload? get lastRescueEnded => _selected.lastRescueEnded;

  /// Every Profit Cycle currently running on the selected account.
  List<ProfitCycleEntry> get profitCycles => _selected.profitCycles;

  /// The most recent Profit Cycle the EA refused, with its reason.
  ProfitCycleRejectedPayload? get lastProfitCycleRejection => _selected.lastProfitCycleRejection;

  /// The most recent Profit Cycle that ENDED on the selected account, with
  /// its outcome -- same reasoning as [lastRescueEnded].
  ProfitCycleEndedPayload? get lastProfitCycleEnded => _selected.lastProfitCycleEnded;

  /// The EA's Rescue Hedge tuning as it is actually running, or null until
  /// the EA has reported it. Null means "not known yet", never "defaults".
  EaConfigPayload? get eaConfig => _selected.eaConfig;

  /// The running rescue on this position, or null if it has none.
  RescueEntry? rescueForTicket(int ticket) => _selected.rescueForTicket(ticket);

  /// The running Profit Cycle on this position, or null if it has none.
  ProfitCycleEntry? profitCycleForTicket(int ticket) => _selected.profitCycleForTicket(ticket);

  /// This grid's Zone Exhaustion Guard state, or null before the first
  /// GRID_ZONE_STATUS naming it has arrived.
  GridZoneDeployStatus? gridZoneForDeploy(String deployId) => _selected.gridZoneForDeploy(deployId);

  /// What the most recent RESET_ZONE on the selected account actually did.
  ResetZoneResultPayload? get lastResetZoneResult => _selected.lastResetZoneResult;

  /// What the most recent SCALE_OUT on the selected account actually did.
  ScaleOutResultPayload? get lastScaleOutResult => _selected.lastScaleOutResult;

  /// What the most recent REDUCE_POSITION on the selected account actually did.
  ReducePositionResultPayload? get lastReducePositionResult => _selected.lastReducePositionResult;

  /// What the most recent CLOSE_POSITIONS on the selected account actually did.
  ClosePositionsResultPayload? get lastClosePositionsResult => _selected.lastClosePositionsResult;

  double? get balance => _selected.balance;
  double? get equity => _selected.equity;
  double? get spread => _selected.spread;
  String? get currency => _selected.currency;
  SymbolInfo? get symbolInfo => _selected.symbolInfo;
  TickPayload? get latestTick => _selected.latestTick;

  /// Multi-Symbol Price Streaming: see [AccountSnapshot.symbolInfoForSymbol].
  SymbolInfo? symbolInfoForSymbol(String symbol) => _selected.symbolInfoForSymbol(symbol);

  /// Multi-Symbol Price Streaming: see [AccountSnapshot.tickForSymbol].
  TickPayload? tickForSymbol(String symbol) => _selected.tickForSymbol(symbol);

  /// Cumulative Exposure & Risk Engine: see [AccountSnapshot.exposureForSymbol].
  SymbolExposureEntry? exposureForSymbol(String symbol) => _selected.exposureForSymbol(symbol);
  List<TradeUpdatePayload> get recentTradeUpdates => _selected.recentTradeUpdates;

  /// Scalp Grid cycles banked on this account: see
  /// [AccountSnapshot.recentGridCycles].
  List<GridCycle> get recentGridCycles => _selected.recentGridCycles;
  BasketStatusPayload? get basketStatus => _selected.basketStatus;
  bool get globalBreakevenEnabled => _selected.globalBreakevenEnabled;
  bool get globalBreakevenTrailEnabled => _selected.globalBreakevenTrailEnabled;
  BreakevenTrailCoverage get globalBreakevenTrailCoverage => _selected.globalBreakevenTrailCoverage;
  /// EA_CONFIG first: from EA 3.90 it is re-sent after every trail write,
  /// while BASKET_STATUS goes quiet whenever nothing is open. An older EA has
  /// no trail group there, so BASKET_STATUS is the fallback.
  double? get globalBreakevenTrailStepPips =>
      _selected.eaConfig?.globalBreakevenTrailEffective?.stepPips ?? _selected.basketStatus?.breakevenTrailStepPips;

  /// Only EA_CONFIG carries the distance. Null on an EA older than 3.90,
  /// which runs the original trail -- the same as a distance of 0.
  double? get globalBreakevenTrailDistancePips => _selected.eaConfig?.globalBreakevenTrailEffective?.distancePips;
  bool get basketTargetEnabled => _selected.basketTargetEnabled;
  double? get basketTargetMoney => _selected.basketTargetMoney;
  bool get basketEquityTrailEnabled => _selected.basketEquityTrailEnabled;
  double? get basketEquityTrailMoney => _selected.basketEquityTrailMoney;
  bool get timeExitEnabled => _selected.timeExitEnabled;
  int? get timeExitMaxMinutes => _selected.timeExitMaxMinutes;
  Set<String> get runnerIsolationOrderIds => _selected.runnerIsolationOrderIds;

  /// Grids "Let it run" is set for: see [AccountSnapshot.letItRunOrderIds].
  Set<String> get letItRunOrderIds => _selected.letItRunOrderIds;

  /// Grids whose Chandelier ATR trail is armed: see
  /// [AccountSnapshot.trailingOrderIds].
  Set<String> get trailingOrderIds => _selected.trailingOrderIds;

  /// Symbols this app asked to arm Symbol Breakeven Auto-Close on -- what was
  /// REQUESTED, not what the EA confirmed. See
  /// [AccountSnapshot.symbolBreakevenIntent].
  Set<String> get symbolBreakevenIntent => _selected.symbolBreakevenIntent;

  /// Symbols this app asked to arm Symbol Breakeven SL-Lock on -- what was
  /// REQUESTED, not what the EA confirmed. See
  /// [AccountSnapshot.symbolBreakevenLockIntent].
  Set<String> get symbolBreakevenLockIntent => _selected.symbolBreakevenLockIntent;

  /// Dashboard Auto-Strategy toggle state for the currently selected
  /// account. See [AccountSnapshot.autoStrategyActive].
  bool get autoStrategyActive => _selected.autoStrategyActive;

  /// Standing Strategy N/S deploys on the currently selected account. See
  /// [AccountSnapshot.strategyDeploys].
  List<StrategyDeployStatus> get strategyDeploys => _selected.strategyDeploys;

  /// Market Watch of the currently selected account's terminal, backing the
  /// symbol picker. See [AccountSnapshot.symbolCatalog].
  SymbolCatalog get symbolCatalog => _selected.symbolCatalog;

  /// See [AccountSnapshot.equityToBalancePercent] -- same formula, for the
  /// currently selected account. Not MT5 margin level; see that doc comment.
  double? get equityToBalancePercent => _selected.equityToBalancePercent;

  /// Phase RISK Safety Lockout status for the currently selected account.
  /// See [AccountSnapshot.emergencyHalt].
  EmergencyHaltStatus? get emergencyHalt => _selected.emergencyHalt;

  /// The selected account's last ACCOUNT_INFO frame, see [AccountSnapshot.accountInfo].
  AccountInfoPayload? get accountInfo => _selected.accountInfo;

  /// See [AccountSnapshot.maxLotLadders].
  Map<String, MaxLotLadderStatus> get maxLotLadders => _selected.maxLotLadders;

  /// See [AccountSnapshot.killSwitchPausedByLadder].
  bool get killSwitchPausedByLadder => _selected.killSwitchPausedByLadder;

  /// The currently selected account's most recent Safety Lockout reset, if
  /// any -- see [AccountSnapshot.lastLockoutReset].
  SafetyLockoutResetInfo? get lastLockoutReset => _selected.lastLockoutReset;

  /// Strategy X grids the EA registered but parked -- see
  /// [AccountSnapshot.pendingDeploys]. Nothing else in the app surfaces
  /// these; they have no positions and no pending orders.
  Map<String, PendingDeploy> get pendingDeploys => _selected.pendingDeploys;

  /// Commands a bridge guard refused, newest first -- see
  /// [AccountSnapshot.blockedActions].
  List<BlockedAction> get blockedActions => _selected.blockedActions;

  /// What is left of the account's drawdown allowance for [symbol], as a
  /// percent, or null when it isn't known for *this* market.
  ///
  /// The figure rides on the Smart Strategy Recommendation snapshot, which
  /// is per-symbol: a reading for a market the trader has since switched
  /// away from says nothing about this one, so it is deliberately treated as
  /// unknown rather than reused. Callers fail open on null -- an unknown
  /// budget is not evidence of an exhausted one. Same staleness rule the
  /// Drawdown Left chip uses in execution_tab.dart.
  double? remainingDrawdownPercentFor(String? symbol) {
    final recommendation = strategyRecommendation;
    if (recommendation == null || symbol == null || symbol.trim().isEmpty) return null;
    if (recommendation.symbol.trim().toUpperCase() != symbol.trim().toUpperCase()) return null;
    if (!recommendation.risk.ceilingKnown) return null;
    return recommendation.risk.remainingDrawdownPercent;
  }

  /// Session-local equity readings for the currently selected account,
  /// backing the Dashboard's curve. See [AccountSnapshot.equityHistory].
  EquityHistory get equityHistory => _selected.equityHistory;

  /// Bridge-computed per-symbol exposure for the currently selected account.
  /// See [AccountSnapshot.exposureBySymbol].
  Map<String, SymbolExposureEntry> get exposureBySymbol => _selected.exposureBySymbol;

  /// Phase 13 Smart Market Regime Detection status for the currently
  /// selected account. See [AccountSnapshot.marketRegime].
  MarketRegimeStatus? get marketRegime => _selected.marketRegime;

  /// Multi-Symbol Price Streaming: see [AccountSnapshot.regimeForSymbol].
  MarketRegimeStatus? regimeForSymbol(String symbol) => _selected.regimeForSymbol(symbol);

  /// Phase 13b Analytics: [marketRegime] retained over the session for the
  /// currently selected account. See [AccountSnapshot.regimeHistory].
  RegimeHistory get regimeHistory => _selected.regimeHistory;

  /// Smart Strategy Recommendation Engine verdict for the currently
  /// selected account. See [AccountSnapshot.strategyRecommendation].
  StrategyRecommendation? get strategyRecommendation => _selected.strategyRecommendation;

  /// Multi-Timeframe Structure & POI Engine map for the currently selected
  /// account. See [AccountSnapshot.mtfStructure].
  MtfStructureMap? get mtfStructure => _selected.mtfStructure;

  /// See [AccountSnapshot.structureError].
  StructureAnalysisError? get structureError => _selected.structureError;

  /// The bridge's cached-map reply for the currently selected account. See
  /// [AccountSnapshot.structureSnapshot].
  MtfStructureSnapshot? get structureSnapshot => _selected.structureSnapshot;

  DashboardState copyWith({
    WebSocketConnectionStatus? connectionStatus,
    Object? lastConnectionError = _unset,
    Object? latencyMs = _unset,
    bool? telemetryStale,
    double? riskPresetPercent,
    Map<String, AccountSnapshot>? accounts,
    String? selectedAccountId,
    Object? lastOrderFeedback = _unset,
    List<AssistantTurn>? assistantConversation,
    bool? isAssistantResponding,
    Map<String, ProposalOutcome>? proposalOutcomes,
    Set<String>? staleAccountIds,
    List<CopyBatch>? copyBatches,
  }) {
    return DashboardState(
      connectionStatus: connectionStatus ?? this.connectionStatus,
      lastConnectionError:
          identical(lastConnectionError, _unset) ? this.lastConnectionError : lastConnectionError as String?,
      latencyMs: identical(latencyMs, _unset) ? this.latencyMs : latencyMs as int?,
      telemetryStale: telemetryStale ?? this.telemetryStale,
      riskPresetPercent: riskPresetPercent ?? this.riskPresetPercent,
      accounts: accounts ?? this.accounts,
      selectedAccountId: selectedAccountId ?? this.selectedAccountId,
      lastOrderFeedback:
          identical(lastOrderFeedback, _unset) ? this.lastOrderFeedback : lastOrderFeedback as OrderFeedback?,
      assistantConversation: assistantConversation ?? this.assistantConversation,
      isAssistantResponding: isAssistantResponding ?? this.isAssistantResponding,
      proposalOutcomes: proposalOutcomes ?? this.proposalOutcomes,
      staleAccountIds: staleAccountIds ?? this.staleAccountIds,
      copyBatches: copyBatches ?? this.copyBatches,
    );
  }
}
