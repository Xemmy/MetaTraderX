import 'account_info.dart';
import 'basket_control.dart';
import 'basket_status.dart';
import 'blocked_action.dart';
import 'broker_profile.dart';
import 'broker_symbol.dart';
import 'ea_config.dart';
import 'emergency_halt.dart';
import 'equity_history.dart';
import 'grid_cycle.dart';
import 'grid_zone_status.dart';
import 'market_regime.dart';
import 'max_lot_ladder_status.dart';
import 'mtf_structure.dart';
import 'structure_analysis_error.dart';
import 'profit_cycle.dart';
import 'profit_cycle_ended.dart';
import 'regime_history.dart';
import 'rescue_ended.dart';
import 'rescue_status.dart';
import 'reset_zone.dart';
import 'set_global_breakeven_trail.dart';
import 'strategy_deploys_status.dart';
import 'strategy_recommendation.dart';
import 'symbol_exposure.dart';
import 'symbol_info.dart';
import 'tick.dart';
import 'trade_update.dart';

/// Sentinel used by [AccountSnapshot.copyWith] to tell "no value passed,
/// keep the current one" apart from "explicitly clear this to null".
const Object _unset = Object();

/// Per-account (per MT5 terminal) live snapshot -- one of these exists per
/// `account_id` the bridge has ever relayed a broadcast for. The app keeps
/// one per connected terminal so the Multi-Account Selector can switch the
/// Dashboard/Positions/Activity tabs between them instantly, without
/// waiting on a fresh broadcast (CLAUDE.md "simultaneous multi-account
/// routing").
class AccountSnapshot {
  const AccountSnapshot({
    this.detectedBrokerProfile,
    this.brokerCompanyRaw,
    this.balance,
    this.equity,
    this.spread,
    this.currency,
    this.symbolInfo,
    this.latestTick,
    this.symbolInfoBySymbol = const {},
    this.ticksBySymbol = const {},
    this.recentTradeUpdates = const [],
    this.recentGridCycles = const [],
    this.accountInfo,
    this.maxLotLadders = const {},
    this.equityHistory = EquityHistory.empty,
    this.basketStatus,
    this.globalBreakevenEnabled = false,
    this.globalBreakevenTrailEnabled = false,
    this.globalBreakevenTrailCoverage = BreakevenTrailCoverage.all,
    this.basketTargetEnabled = false,
    this.basketTargetMoney,
    this.basketEquityTrailEnabled = false,
    this.basketEquityTrailMoney,
    this.timeExitEnabled = false,
    this.timeExitMaxMinutes,
    this.runnerIsolationOrderIds = const {},
    this.letItRunOrderIds = const {},
    this.trailingOrderIds = const {},
    this.symbolBreakevenIntent = const {},
    this.symbolBreakevenLockIntent = const {},
    this.emergencyHalt,
    this.lastLockoutReset,
    this.pendingDeploys = const {},
    this.blockedActions = const [],
    this.marketRegime,
    this.regimeBySymbol = const {},
    this.regimeHistory = RegimeHistory.empty,
    this.strategyRecommendation,
    this.mtfStructure,
    this.structureSnapshot,
    this.structureError,
    this.autoStrategyActive = false,
    this.strategyDeploys = const [],
    this.symbolCatalog = const SymbolCatalog(),
    this.exposureBySymbol = const {},
    this.marginMode,
    this.hedgingSupported,
    this.rescues = const [],
    this.eaConfig,
    this.lastRescueRejection,
    this.lastRescueEnded,
    this.profitCycles = const [],
    this.lastProfitCycleRejection,
    this.lastProfitCycleEnded,
    this.gridZoneStatus = const {},
    this.lastResetZoneResult,
    this.lastScaleOutResult,
    this.lastReducePositionResult,
    this.lastClosePositionsResult,
  });

  static const int maxRecentTradeUpdates = 50;
  static const int maxRecentGridCycles = 20;

  final BrokerProfile? detectedBrokerProfile;
  final String? brokerCompanyRaw;

  /// ACCOUNT_MARGIN_MODE as last reported in ACCOUNT_INFO: `HEDGING`,
  /// `NETTING`, `EXCHANGE` or `UNKNOWN`. Null until an EA build that reports
  /// it has been seen.
  final String? marginMode;

  /// Whether this account can hold opposite positions on one symbol. Null
  /// when unknown -- see [canHedge], which fails closed on that.
  final bool? hedgingSupported;

  /// Whether a hedge can be opened on this account at all.
  ///
  /// Fails CLOSED when unknown. Every other unknown in this app fails open,
  /// but an unknown margin mode means we cannot predict what an
  /// opposite-side order would do -- on a netting account it closes the
  /// position instead of hedging it -- and firing one blind would do
  /// something other than what the button says.
  bool get canHedge => hedgingSupported == true;

  /// Every Rescue Hedge currently running on this account.
  final List<RescueEntry> rescues;

  /// The EA's Rescue Hedge tuning as it is actually running, or null until
  /// the EA has reported it. Null is meaningful and must not be papered
  /// over with defaults: the Settings tab shows "waiting for the EA" rather
  /// than inventing values it would then look like it had applied.
  final EaConfigPayload? eaConfig;

  /// The most recent rescue the EA refused, so the reason can be shown
  /// rather than leaving a button that appeared to do nothing.
  final RescueRejectedPayload? lastRescueRejection;

  /// The most recent rescue that ENDED on this account (RESCUE_ENDED), with
  /// its outcome. A finished rescue leaves [rescues] by absence -- this is
  /// what lets the card say TARGET_REACHED and LOSS_LIMIT apart instead of
  /// just reverting to buttons with no explanation.
  final RescueEndedPayload? lastRescueEnded;

  /// Every Profit Cycle currently running on this account.
  final List<ProfitCycleEntry> profitCycles;

  /// The most recent Profit Cycle the EA refused, with its reason.
  final ProfitCycleRejectedPayload? lastProfitCycleRejection;

  /// The most recent Profit Cycle that ENDED on this account
  /// (PROFIT_CYCLE_ENDED), with its outcome. Same reasoning as
  /// [lastRescueEnded].
  final ProfitCycleEndedPayload? lastProfitCycleEnded;

  /// Zone Exhaustion Guard state per grid, keyed by deployId
  /// (GRID_ZONE_STATUS). Replaced wholesale each broadcast, same contract as
  /// [symbolInfoBySymbol].
  final Map<String, GridZoneDeployStatus> gridZoneStatus;

  /// What the most recent RESET_ZONE actually did on this account
  /// (RESET_ZONE_RESULT) -- the ACK fires the same way whether or not
  /// anything was exhausted, so this is the real outcome.
  final ResetZoneResultPayload? lastResetZoneResult;

  /// What the most recent SCALE_OUT actually did on this account
  /// (SCALE_OUT_RESULT) -- same reasoning as [lastResetZoneResult].
  final ScaleOutResultPayload? lastScaleOutResult;

  /// What the most recent REDUCE_POSITION actually did on this account
  /// (REDUCE_POSITION_RESULT) -- same reasoning as [lastResetZoneResult].
  final ReducePositionResultPayload? lastReducePositionResult;

  /// What the most recent CLOSE_POSITIONS actually did on this account
  /// (CLOSE_POSITIONS_RESULT) -- same reasoning as [lastResetZoneResult].
  final ClosePositionsResultPayload? lastClosePositionsResult;

  /// The running rescue on this position, or null if it has none.
  RescueEntry? rescueForTicket(int ticket) {
    for (final rescue in rescues) {
      if (rescue.hostTicket == ticket) return rescue;
    }
    return null;
  }

  /// The running Profit Cycle on this position, or null if it has none.
  ProfitCycleEntry? profitCycleForTicket(int ticket) {
    for (final cycle in profitCycles) {
      if (cycle.targetTicket == ticket) return cycle;
    }
    return null;
  }

  /// This grid's Zone Exhaustion Guard state, or null before the first
  /// GRID_ZONE_STATUS naming it has arrived.
  GridZoneDeployStatus? gridZoneForDeploy(String deployId) => gridZoneStatus[deployId];

  final double? balance;
  final double? equity;
  final double? spread;
  final String? currency;
  final SymbolInfo? symbolInfo;
  final TickPayload? latestTick;

  /// Multi-Symbol Price Streaming: every symbol's specs this account's
  /// terminal has reported, keyed by [SymbolInfo.name] -- [symbolInfo]'s own
  /// value (the chart symbol) plus one entry per symbol a SUBSCRIBE_SYMBOLS
  /// requested (SYMBOL_INFO broadcasts). Unlike [symbolInfo]/[latestTick],
  /// which describe only the EA's own attached chart symbol and are read
  /// together by several widgets (chart_order_overlay, strategy_x_grid_form,
  /// ...) that assume that pairing, this map is additive and never touches
  /// those two fields. Use [symbolInfoForSymbol] to look a symbol up.
  final Map<String, SymbolInfo> symbolInfoBySymbol;

  /// Multi-Symbol Price Streaming: every symbol's latest tick this account's
  /// terminal has reported, keyed by [TickPayload.symbol] -- same additive
  /// relationship to [latestTick] that [symbolInfoBySymbol] has to
  /// [symbolInfo]. Use [tickForSymbol] to look a symbol up.
  final Map<String, TickPayload> ticksBySymbol;

  /// Case-insensitive lookup into [symbolInfoBySymbol] -- a trader-typed
  /// symbol (the picker's manual-entry escape hatch) may not match the
  /// broker's own casing exactly, same tolerance the old chart-symbol-only
  /// lookup this replaces used to apply.
  SymbolInfo? symbolInfoForSymbol(String symbol) {
    final wanted = symbol.trim().toUpperCase();
    for (final entry in symbolInfoBySymbol.entries) {
      if (entry.key.toUpperCase() == wanted) return entry.value;
    }
    return null;
  }

  /// Case-insensitive lookup into [ticksBySymbol], same tolerance as
  /// [symbolInfoForSymbol].
  TickPayload? tickForSymbol(String symbol) {
    final wanted = symbol.trim().toUpperCase();
    for (final entry in ticksBySymbol.entries) {
      if (entry.key.toUpperCase() == wanted) return entry.value;
    }
    return null;
  }

  /// Newest first, capped at [maxRecentTradeUpdates]. Backs both the
  /// Positions tab's fill history and the Activity tab's realized ledger.
  final List<TradeUpdatePayload> recentTradeUpdates;

  /// Scalp Grid cycles this account's EA has banked, newest first, capped at
  /// [maxRecentGridCycles].
  ///
  /// A banked cycle closes every leg and cancels every pending of the grid,
  /// so it leaves no trace in [basketStatus] and produces no TRADE_UPDATE the
  /// trader can tie back to a grid -- from the Positions tab the grid simply
  /// vanishes. This list is the only record that the close was deliberate,
  /// what it banked, and whether another cycle follows.
  final List<GridCycle> recentGridCycles;

  /// The last ACCOUNT_INFO frame as sent, for readers that need the fields
  /// this snapshot doesn't copy out individually (free margin, leverage, the
  /// broker's stop-out level and pending-order cap -- the Max Lot ladder
  /// sizer reads all four). Null until the EA's first frame arrives.
  final AccountInfoPayload? accountInfo;

  /// Max Lot ladders the EA has reported on this session, keyed by
  /// ladderId, latest status each. A CLOSED or REJECTED entry stays so the
  /// form can show how the last one ended; [activeMaxLotLadders] filters to
  /// the live ones.
  final Map<String, MaxLotLadderStatus> maxLotLadders;

  /// Ladders the EA still reports as ACTIVE.
  Iterable<MaxLotLadderStatus> get activeMaxLotLadders =>
      maxLotLadders.values.where((l) => l.state == MaxLotLadderState.active);

  /// Whether a FULL ladder currently holds the EA's equity kill-switch paused.
  bool get killSwitchPausedByLadder => activeMaxLotLadders.any((l) => l.killSwitchPaused);

  /// Session-local equity readings for the dashboard's curve. Bounded and
  /// never persisted -- see [EquityHistory].
  final EquityHistory equityHistory;

  final BasketStatusPayload? basketStatus;
  final bool globalBreakevenEnabled;

  /// Mirrors the fee-inclusive trailing stop layered on top of Global Basket
  /// Breakeven (SET_GLOBAL_BREAKEVEN_TRAIL). Same optimistic-then-reconciled
  /// pattern as [globalBreakevenEnabled]/[BasketStatusPayload.breakevenTrailEnabled],
  /// and also reconciled from EA_CONFIG's `globalBreakevenTrail` group -- the
  /// Settings card writes this too, and EA_CONFIG still arrives while nothing
  /// is open and BASKET_STATUS has gone quiet.
  final bool globalBreakevenTrailEnabled;

  /// Trail Past Breakeven's All/Half option -- same optimistic-then-reconciled
  /// pattern as [globalBreakevenTrailEnabled], reconciled from
  /// [BasketStatusPayload.breakevenTrailCoverage] and EA_CONFIG alike.
  final BreakevenTrailCoverage globalBreakevenTrailCoverage;
  final bool basketTargetEnabled;
  final double? basketTargetMoney;
  final bool basketEquityTrailEnabled;
  final double? basketEquityTrailMoney;
  final bool timeExitEnabled;
  final int? timeExitMaxMinutes;

  /// deployIds of the grids Runner Isolation is currently armed for on
  /// this account. Optimistic-only, like the Target/Trail/Time-Exit
  /// switches: nothing reconciles it back from the EA, and the EA
  /// auto-disarms on its own once a grid empties -- by which point the
  /// grid's card (and its switch) is gone anyway.
  final Set<String> runnerIsolationOrderIds;

  /// deployIds of the grids "Let it run" is currently set for on this
  /// account -- their give-back lock is suspended, so the cycle runs to its
  /// profit target or the outer SL. Optimistic-only for the same reason
  /// [runnerIsolationOrderIds] is: nothing reports the flag back from the EA.
  final Set<String> letItRunOrderIds;

  /// deployIds of the grids whose Chandelier ATR trail is armed on this
  /// account, so their open legs get a stop that only ever tightens.
  ///
  /// Optimistic-only like the two sets above, but seeded from BOTH ways a
  /// trail can be armed -- the grid deploy form's `trailingStop` flag and the
  /// grid card's own switch -- since both are app-originated. An app restart
  /// still loses it, same caveat as the others.
  ///
  /// Kept separate from [letItRunOrderIds] on purpose: "Let it run" used to
  /// arm the trail as a side effect of suspending the give-back lock, which
  /// meant a trader could not tell which of the two they had turned on, and
  /// could not turn the trail off at all.
  final Set<String> trailingOrderIds;

  /// Symbols this app last asked to arm Symbol Breakeven Auto-Close on.
  ///
  /// NOT a mirror of the armed state -- that is read live from the EA's own
  /// BASKET_STATUS and stays the only thing the switch reflects. This set
  /// records only what was ASKED FOR, so the two can be COMPARED: the EA holds
  /// its arm list in RAM with no persistence, so a restart silently disarms
  /// every symbol, and a full arm table rejects with only an Experts-log line.
  /// Without a record of the request, both look identical to never having
  /// armed at all.
  ///
  /// A disagreement is only worth reporting while the symbol still has open
  /// positions: the rule is one-shot, so a normal fire leaves the symbol flat
  /// and the EA rightly stops reporting it. See the Positions tab's
  /// "you armed this, the EA is not running it" warning.
  final Set<String> symbolBreakevenIntent;

  /// Symbols this app ASKED to arm Symbol Breakeven SL-Lock on -- the same
  /// "record the request, compare against the EA's own broadcast" pattern
  /// as [symbolBreakevenIntent], kept in its OWN set because the two rules
  /// are independent (arming one must not affect the other's disagreement
  /// detection). Unlike Auto-Close, SL-Lock does not vanish once fired --
  /// see [SymbolBreakevenLockStatus.locked] -- so a symbol stays worth
  /// comparing for as long as it has open positions, fired or not.
  final Set<String> symbolBreakevenLockIntent;

  /// Phase RISK Safety Lockout: set once the EA's local hard equity
  /// kill-switch has fired for this account, and cleared only by the EA's
  /// SAFETY_LOCKOUT_CLEARED confirmation (see
  /// [MessageType.safetyLockoutCleared]) -- mirroring the EA's own latch,
  /// which a RESET_SAFETY_LOCKOUT or an EA restart is the only way out of.
  ///
  /// Because clearing this is meaningful, [copyWith] reads it through the
  /// [_unset] sentinel rather than `??`: passing an explicit null clears
  /// the lockout, omitting the argument keeps whatever is there.
  final EmergencyHaltStatus? emergencyHalt;

  /// The most recent SAFETY_LOCKOUT_CLEARED this session has seen for this
  /// account, kept (unlike [emergencyHalt]) purely so the danger-zone panel
  /// can show "peak reset from $X to $Y" after the fact. See
  /// [SafetyLockoutResetInfo].
  final SafetyLockoutResetInfo? lastLockoutReset;

  /// Strategy X grids the EA has registered but parked (Distance-Aware Grid
  /// Deployment Guard), keyed by deployId. These have no open positions and
  /// no pending orders, so they appear nowhere in the Positions tab's
  /// position groups -- this map is the only record that they exist.
  /// Entries clear when any leg of that deployId reports FILLED (the grid
  /// activated) or the trader dismisses it.
  final Map<String, PendingDeploy> pendingDeploys;

  /// Commands the bridge refused, newest first, retained so an overridable
  /// rejection can offer a "Trade Anyway" button instead of vanishing with
  /// a snackbar. Capped in the notifier; see [BlockedAction.overridable].
  final List<BlockedAction> blockedActions;

  /// Phase 13 Smart Market Regime Detection: the most recent MARKET_REGIME
  /// broadcast for this account, null until the EA's first post-connect
  /// candle close. See [MarketRegimeStatus].
  final MarketRegimeStatus? marketRegime;

  /// Multi-Symbol Price Streaming: every symbol's latest MARKET_REGIME
  /// reading this account's terminal has reported, keyed by
  /// [MarketRegimeStatus.symbol] -- [marketRegime]'s own value (the chart
  /// symbol's latest reading) plus one entry per symbol the EA broadcasts a
  /// regime for (its own attached chart symbol, and every SUBSCRIBE_SYMBOLS
  /// watchlist entry up to the EA's REGIME_WATCHLIST_MAX). Unlike
  /// [marketRegime], which several widgets read assuming it always describes
  /// the chart symbol, this map is additive and never touches that field --
  /// same relationship [symbolInfoBySymbol] has to [symbolInfo]. Use
  /// [regimeForSymbol] to look a symbol up.
  final Map<String, MarketRegimeStatus> regimeBySymbol;

  /// Case-insensitive lookup into [regimeBySymbol], same tolerance as
  /// [symbolInfoForSymbol].
  MarketRegimeStatus? regimeForSymbol(String symbol) {
    final wanted = symbol.trim().toUpperCase();
    for (final entry in regimeBySymbol.entries) {
      if (entry.key.toUpperCase() == wanted) return entry.value;
    }
    return null;
  }

  /// Phase 13b Analytics: [marketRegime] retained over the session, one
  /// symbol at a time. See [RegimeHistory] for why it is single-symbol and
  /// not persisted.
  final RegimeHistory regimeHistory;

  /// Smart Strategy Recommendation Engine: the bridge's most recent reply
  /// to a GET_REGIME_SNAPSHOT this app asked for on behalf of this account.
  /// Null until the deployment screen requests one. Unlike [marketRegime]
  /// (a push broadcast) this is strictly pull-based -- it only ever changes
  /// in response to a request the app made.
  final StrategyRecommendation? strategyRecommendation;

  /// Multi-Timeframe Structure & POI Engine: the most recent MTF_STRUCTURE
  /// broadcast for this account, null until the EA's first structural
  /// reading arrives. A push broadcast, same as [marketRegime] -- including
  /// the on-demand re-runs the Structure Map screen asks for, which arrive
  /// on this same channel carrying a `requestId`. See [MtfStructureMap].
  final MtfStructureMap? mtfStructure;

  /// The bridge's most recent STRUCTURE_SNAPSHOT reply for this account.
  /// Strictly pull-based like [strategyRecommendation] -- it only changes in
  /// response to a GET_STRUCTURE_SNAPSHOT the app sent, and it carries the
  /// bridge's own availability/freshness verdict alongside the map.
  final MtfStructureSnapshot? structureSnapshot;

  /// Latest STRUCTURE_ANALYSIS_ERROR: why the EA could not answer a Structure
  /// Map re-run. Matched to a request by `requestId` on the screen.
  final StructureAnalysisError? structureError;

  /// Dashboard Auto-Strategy toggle: mirrors the EA's confirmed
  /// g_AutoStrategyActive state (see [AutoStrategyStatus]). Updated
  /// optimistically on toggle, then reconciled by the next
  /// AUTO_STRATEGY_STATUS broadcast, same pattern as
  /// [globalBreakevenEnabled]/[BasketStatusPayload.breakevenEnabled].
  final bool autoStrategyActive;

  /// Standing Strategy N (Night Scalp) / Strategy S (Swing) deploys the EA
  /// reports for this account (STRATEGY_DEPLOYS_STATUS). Always replaced
  /// wholesale -- each broadcast is the EA's full list -- and never updated
  /// optimistically: a deploy only appears once the EA has accepted it, and
  /// only disappears once the EA has dropped it.
  final List<StrategyDeployStatus> strategyDeploys;

  /// Dynamic Symbol Synchronization: the Market Watch of the MT5 terminal
  /// behind this account, backing the symbol picker's list and its
  /// "exists on this broker" badges. Starts empty and unsynced; filled by
  /// the EA's MARKET_WATCH_SYMBOLS push on connect and refreshed by the
  /// bridge's AVAILABLE_SYMBOLS reply whenever the picker asks. Each message
  /// is a full snapshot, so this is always replaced wholesale, never merged.
  final SymbolCatalog symbolCatalog;

  /// Cumulative Exposure & Risk Engine: the most recent SYMBOL_EXPOSURE
  /// entry per symbol, keyed by [SymbolExposureEntry.symbol]. Replaced
  /// wholesale on every SYMBOL_EXPOSURE broadcast (each one is a full
  /// snapshot of every symbol with an open position), same contract as
  /// [symbolInfoBySymbol]. Use [exposureForSymbol] to look a symbol up.
  final Map<String, SymbolExposureEntry> exposureBySymbol;

  /// Case-insensitive lookup into [exposureBySymbol], same tolerance as
  /// [symbolInfoForSymbol]. Null (not [SymbolExposureEntry.zero]) when this
  /// symbol has no open exposure -- callers decide their own zero-state.
  SymbolExposureEntry? exposureForSymbol(String symbol) {
    final wanted = symbol.trim().toUpperCase();
    for (final entry in exposureBySymbol.entries) {
      if (entry.key.toUpperCase() == wanted) return entry.value;
    }
    return null;
  }

  AccountSnapshot copyWith({
    BrokerProfile? detectedBrokerProfile,
    String? brokerCompanyRaw,
    String? marginMode,
    bool? hedgingSupported,
    List<RescueEntry>? rescues,
    EaConfigPayload? eaConfig,
    RescueRejectedPayload? lastRescueRejection,
    RescueEndedPayload? lastRescueEnded,
    List<ProfitCycleEntry>? profitCycles,
    ProfitCycleRejectedPayload? lastProfitCycleRejection,
    ProfitCycleEndedPayload? lastProfitCycleEnded,
    Map<String, GridZoneDeployStatus>? gridZoneStatus,
    ResetZoneResultPayload? lastResetZoneResult,
    ScaleOutResultPayload? lastScaleOutResult,
    ReducePositionResultPayload? lastReducePositionResult,
    ClosePositionsResultPayload? lastClosePositionsResult,
    double? balance,
    double? equity,
    double? spread,
    String? currency,
    SymbolInfo? symbolInfo,
    TickPayload? latestTick,
    Map<String, SymbolInfo>? symbolInfoBySymbol,
    Map<String, TickPayload>? ticksBySymbol,
    List<TradeUpdatePayload>? recentTradeUpdates,
    List<GridCycle>? recentGridCycles,
    AccountInfoPayload? accountInfo,
    Map<String, MaxLotLadderStatus>? maxLotLadders,
    EquityHistory? equityHistory,
    BasketStatusPayload? basketStatus,
    bool? globalBreakevenEnabled,
    bool? globalBreakevenTrailEnabled,
    BreakevenTrailCoverage? globalBreakevenTrailCoverage,
    bool? basketTargetEnabled,
    Object? basketTargetMoney = _unset,
    bool? basketEquityTrailEnabled,
    Object? basketEquityTrailMoney = _unset,
    bool? timeExitEnabled,
    Object? timeExitMaxMinutes = _unset,
    Set<String>? runnerIsolationOrderIds,
    Set<String>? letItRunOrderIds,
    Set<String>? trailingOrderIds,
    Set<String>? symbolBreakevenIntent,
    Set<String>? symbolBreakevenLockIntent,
    Object? emergencyHalt = _unset,
    SafetyLockoutResetInfo? lastLockoutReset,
    Map<String, PendingDeploy>? pendingDeploys,
    List<BlockedAction>? blockedActions,
    MarketRegimeStatus? marketRegime,
    Map<String, MarketRegimeStatus>? regimeBySymbol,
    RegimeHistory? regimeHistory,
    StrategyRecommendation? strategyRecommendation,
    MtfStructureMap? mtfStructure,
    MtfStructureSnapshot? structureSnapshot,
    StructureAnalysisError? structureError,
    bool? autoStrategyActive,
    List<StrategyDeployStatus>? strategyDeploys,
    SymbolCatalog? symbolCatalog,
    Map<String, SymbolExposureEntry>? exposureBySymbol,
  }) {
    return AccountSnapshot(
      detectedBrokerProfile: detectedBrokerProfile ?? this.detectedBrokerProfile,
      brokerCompanyRaw: brokerCompanyRaw ?? this.brokerCompanyRaw,
      marginMode: marginMode ?? this.marginMode,
      hedgingSupported: hedgingSupported ?? this.hedgingSupported,
      rescues: rescues ?? this.rescues,
      eaConfig: eaConfig ?? this.eaConfig,
      lastRescueRejection: lastRescueRejection ?? this.lastRescueRejection,
      lastRescueEnded: lastRescueEnded ?? this.lastRescueEnded,
      profitCycles: profitCycles ?? this.profitCycles,
      lastProfitCycleRejection: lastProfitCycleRejection ?? this.lastProfitCycleRejection,
      lastProfitCycleEnded: lastProfitCycleEnded ?? this.lastProfitCycleEnded,
      gridZoneStatus: gridZoneStatus ?? this.gridZoneStatus,
      lastResetZoneResult: lastResetZoneResult ?? this.lastResetZoneResult,
      lastScaleOutResult: lastScaleOutResult ?? this.lastScaleOutResult,
      lastReducePositionResult: lastReducePositionResult ?? this.lastReducePositionResult,
      lastClosePositionsResult: lastClosePositionsResult ?? this.lastClosePositionsResult,
      balance: balance ?? this.balance,
      equity: equity ?? this.equity,
      spread: spread ?? this.spread,
      currency: currency ?? this.currency,
      symbolInfo: symbolInfo ?? this.symbolInfo,
      latestTick: latestTick ?? this.latestTick,
      symbolInfoBySymbol: symbolInfoBySymbol ?? this.symbolInfoBySymbol,
      ticksBySymbol: ticksBySymbol ?? this.ticksBySymbol,
      recentTradeUpdates: recentTradeUpdates ?? this.recentTradeUpdates,
      recentGridCycles: recentGridCycles ?? this.recentGridCycles,
      accountInfo: accountInfo ?? this.accountInfo,
      maxLotLadders: maxLotLadders ?? this.maxLotLadders,
      equityHistory: equityHistory ?? this.equityHistory,
      basketStatus: basketStatus ?? this.basketStatus,
      globalBreakevenEnabled: globalBreakevenEnabled ?? this.globalBreakevenEnabled,
      globalBreakevenTrailEnabled: globalBreakevenTrailEnabled ?? this.globalBreakevenTrailEnabled,
      globalBreakevenTrailCoverage: globalBreakevenTrailCoverage ?? this.globalBreakevenTrailCoverage,
      basketTargetEnabled: basketTargetEnabled ?? this.basketTargetEnabled,
      basketTargetMoney: identical(basketTargetMoney, _unset) ? this.basketTargetMoney : basketTargetMoney as double?,
      basketEquityTrailEnabled: basketEquityTrailEnabled ?? this.basketEquityTrailEnabled,
      basketEquityTrailMoney: identical(basketEquityTrailMoney, _unset)
          ? this.basketEquityTrailMoney
          : basketEquityTrailMoney as double?,
      timeExitEnabled: timeExitEnabled ?? this.timeExitEnabled,
      timeExitMaxMinutes: identical(timeExitMaxMinutes, _unset) ? this.timeExitMaxMinutes : timeExitMaxMinutes as int?,
      runnerIsolationOrderIds: runnerIsolationOrderIds ?? this.runnerIsolationOrderIds,
      letItRunOrderIds: letItRunOrderIds ?? this.letItRunOrderIds,
      trailingOrderIds: trailingOrderIds ?? this.trailingOrderIds,
      symbolBreakevenIntent: symbolBreakevenIntent ?? this.symbolBreakevenIntent,
      symbolBreakevenLockIntent: symbolBreakevenLockIntent ?? this.symbolBreakevenLockIntent,
      emergencyHalt: identical(emergencyHalt, _unset) ? this.emergencyHalt : emergencyHalt as EmergencyHaltStatus?,
      lastLockoutReset: lastLockoutReset ?? this.lastLockoutReset,
      pendingDeploys: pendingDeploys ?? this.pendingDeploys,
      blockedActions: blockedActions ?? this.blockedActions,
      marketRegime: marketRegime ?? this.marketRegime,
      regimeBySymbol: regimeBySymbol ?? this.regimeBySymbol,
      regimeHistory: regimeHistory ?? this.regimeHistory,
      strategyRecommendation: strategyRecommendation ?? this.strategyRecommendation,
      mtfStructure: mtfStructure ?? this.mtfStructure,
      structureSnapshot: structureSnapshot ?? this.structureSnapshot,
      structureError: structureError ?? this.structureError,
      autoStrategyActive: autoStrategyActive ?? this.autoStrategyActive,
      strategyDeploys: strategyDeploys ?? this.strategyDeploys,
      symbolCatalog: symbolCatalog ?? this.symbolCatalog,
      exposureBySymbol: exposureBySymbol ?? this.exposureBySymbol,
    );
  }

  /// Label for the AppBar account dropdown: the detected broker name (or
  /// raw company string when unrecognized), falling back to the
  /// account_id itself while still waiting for the first ACCOUNT_INFO.
  String displayLabel(String accountId) {
    final broker = detectedBrokerProfile == null
        ? null
        : (detectedBrokerProfile == BrokerProfile.unknown ? brokerCompanyRaw : detectedBrokerProfile!.displayName);
    return broker == null ? accountId : '$broker ($accountId)';
  }

  /// Equity as a percentage of balance -- i.e. how much of the account's
  /// closed balance the open floating P&L is currently adding or eating.
  /// 100% means nothing is floating, below 100% means open positions are
  /// underwater, above means they are ahead. Null until both figures are
  /// known (callers show "--" rather than guessing).
  ///
  /// This is deliberately **not** MT5's margin level. Margin level is
  /// `equity / margin-in-use * 100`, and no broadcast carries a
  /// "margin used" field, so it cannot be computed here. This getter used
  /// to be named `marginLevelEstimate` and was rendered on the Dashboard as
  /// "MARGIN LEVEL" against a 1000% full scale -- it sits near 100%
  /// permanently, so that ring read as ~10% filled forever and told the
  /// trader something false. Renamed to what it actually measures.
  double? get equityToBalancePercent {
    final bal = balance;
    final eq = equity;
    if (bal == null || eq == null || bal <= 0) return null;
    return (eq / bal) * 100;
  }
}
