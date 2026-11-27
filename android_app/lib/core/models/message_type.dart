/// Wire message types shared with vps_bridge's JSON schemas
/// (src/schemas/types.ts). Values must match exactly.
enum MessageType {
  accountInfo('ACCOUNT_INFO'),
  executeOrder('EXECUTE_ORDER'),
  tradeUpdate('TRADE_UPDATE'),
  tick('TICK'),
  basketStatus('BASKET_STATUS'),
  emergencyHalt('EMERGENCY_HALT'),

  /// The EA's confirmation that its equity kill-switch has been unlatched,
  /// sent once per RESET_SAFETY_LOCKOUT it processes (BridgeEA.mq5's
  /// SendSafetyLockoutCleared). Receiving this is the *only* thing that
  /// clears [AccountSnapshot.emergencyHalt] -- the app never clears it
  /// optimistically on send, so a reset that never reached a disconnected
  /// EA correctly leaves the Safety Lockout banner up. The bridge also
  /// drops its cached EMERGENCY_HALT when it sees this, so the halt stops
  /// being replayed on connect.
  safetyLockoutCleared('SAFETY_LOCKOUT_CLEARED'),

  marketRegime('MARKET_REGIME'),

  /// Multi-Timeframe Structure & POI Engine: the EA's structural map of its
  /// attached chart symbol -- macro corridor, swing range, session window,
  /// and the points of interest between them
  /// (mt5_ea/MtfStructureAnalyzer.mqh's BroadcastStructure). Cached and
  /// replayed by the bridge like [accountInfo]/[marketRegime], so the
  /// Structure Map screen is populated the moment it opens.
  ///
  /// Arrives on two paths: the EA's own periodic broadcast, and a one-off
  /// answer to a REQUEST_STRUCTURE_ANALYSIS re-run (which carries
  /// `onDemand: true` and echoes the app's `requestId`). Purely advisory --
  /// unlike [marketRegime], no guard on either side reads it.
  mtfStructure('MTF_STRUCTURE'),

  /// The EA's explicit failure answer to a REQUEST_STRUCTURE_ANALYSIS it could
  /// not satisfy (mt5_ea/MtfStructureAnalyzer.mqh's SendStructureError):
  /// engine disabled, unknown symbol, throttled, or no history yet. Echoes the
  /// request's `requestId`. Point-in-time -- not cached or replayed.
  structureAnalysisError('STRUCTURE_ANALYSIS_ERROR'),

  /// Bridge's point-to-point reply to a GET_STRUCTURE_SNAPSHOT -- the cached
  /// [mtfStructure] for one symbol plus availability and freshness. Not an EA
  /// broadcast, same status as [regimeSnapshot]/[availableSymbols].
  structureSnapshot('STRUCTURE_SNAPSHOT'),

  /// Bridge's point-to-point reply to a Q_ASSISTANT (AI Assistant): the
  /// LLM's answer to the trader's question, buffered as one complete string
  /// -- not streamed, see [DashboardNotifier.askAssistant]. Not an EA
  /// broadcast either, same status as [structureSnapshot]/[regimeSnapshot].
  assistantResponse('ASSISTANT_RESPONSE'),

  /// Distance-Aware Grid Deployment Guard: fired once per touch when price
  /// reaches a Dormant/Pending grid's range but the regime re-check still
  /// says trending, so the grid stays parked (StrategyXGrid.mqh's
  /// SendGridWarning). Explains why a grid that looks ready still has no
  /// legs; the way past it is the Trade Anyway override.
  gridWarning('GRID_WARNING'),

  /// Scalp Grid mode: one cycle of a grid finished on its own profit target
  /// or give-back lock, and the grid is now verifiably flat
  /// (StrategyXGrid.mqh's SendGridCycle). Carries what the cycle banked and
  /// whether another one follows. A grid emptied any other way -- legs
  /// stopped out, a manual CLOSE_ALL/NUKE_ALL, the equity kill-switch --
  /// never produces this, which is exactly what keeps those cases from
  /// triggering a redeploy.
  gridCycle('GRID_CYCLE'),

  /// Max Lot ladder lifecycle (mt5_ea/MaxLotLadder.mqh's SendLadderStatus):
  /// placed, fill counts changed, rejected, or closed with its remaining
  /// limit orders cancelled. Point-in-time, so the bridge does not replay it
  /// on connect -- see [MaxLotLadderStatus].
  maxLotLadderStatus('MAX_LOT_LADDER_STATUS'),

  /// Rescue Hedge state, broadcast on the BASKET_STATUS cadence and again
  /// on every state change (RescueHedge.mqh's SendRescueStatus). Carries
  /// what each running rescue has banked, what is still floating on both
  /// legs, and how far that is from the target.
  rescueStatus('RESCUE_STATUS'),

  /// A RESCUE_HEDGE the EA refused, with the reason -- a netting account, a
  /// position already managed by the EA, no free slot, and so on. Surfaced
  /// rather than swallowed, because the app's own gate can only be as
  /// current as the last ACCOUNT_INFO it saw.
  rescueRejected('RESCUE_REJECTED'),

  /// What every running Profit Cycle is doing (ProfitCycle.mqh's
  /// SendProfitCycleStatus), on the same cadence as BASKET_STATUS and again
  /// on every state change. Carries the volume shaved off the target so far
  /// AND the net cash effect that says whether it was actually earned.
  profitCycleStatus('PROFIT_CYCLE_STATUS'),

  /// A START_PROFIT_CYCLE the EA refused, with the reason -- a netting
  /// account, a position that is not losing, one that already has a rescue
  /// running, and so on.
  profitCycleRejected('PROFIT_CYCLE_REJECTED'),

  /// A one-shot terminal frame for a rescue that just ended
  /// (RescueHedge.mqh's SendRescueEnded, from RescueFinish). RESCUE_STATUS
  /// alone cannot carry this: the rescue is already `!active` by the time it
  /// fires, so a finished rescue otherwise just vanishes from the list.
  /// Carries the same TARGET_REACHED/LOSS_LIMIT/etc reason the Experts log
  /// already got, so the phone can finally tell those apart too.
  rescueEnded('RESCUE_ENDED'),

  /// A one-shot terminal frame for a Profit Cycle that just ended
  /// (ProfitCycle.mqh's SendProfitCycleEnded, from ProfitCycleFinish). Same
  /// reasoning as [rescueEnded]: ProfitCycleFinish sets `active = false`
  /// before broadcasting PROFIT_CYCLE_STATUS, whose builder skips inactive
  /// slots, so DONE/ABORTED were otherwise unreachable states on the wire.
  profitCycleEnded('PROFIT_CYCLE_ENDED'),

  /// Zone Exhaustion Guard state per grid level -- rearm count, cap, and
  /// whether it is exhausted (StrategyXGrid.mqh's SendGridZoneStatus), on
  /// the same cadence as RESCUE_STATUS/PROFIT_CYCLE_STATUS. Before this
  /// existed, "Reset Zone" was a blind button: no way to see which levels
  /// were exhausted, how many, or how close any level was to its cap.
  gridZoneStatus('GRID_ZONE_STATUS'),

  /// What a RESET_ZONE actually did (StrategyXGrid.mqh's HandleResetZone).
  /// The command's ACK ("Zone guard reset") only means it reached the
  /// terminal -- it fires the same way whether or not anything was
  /// exhausted. This is the real outcome.
  resetZoneResult('RESET_ZONE_RESULT'),

  /// What a SCALE_OUT actually did (BasketManager.mqh's HandleScaleOut). The
  /// command's ACK ("Scaled out") only means it reached the terminal -- it
  /// fires the same way whether every matched position closed or every one
  /// was skipped. This is the real outcome.
  scaleOutResult('SCALE_OUT_RESULT'),

  /// What a REDUCE_POSITION actually did (BasketManager.mqh's
  /// HandleReducePosition). Same reasoning as [scaleOutResult], for the
  /// single-ticket counterpart to SCALE_OUT.
  reducePositionResult('REDUCE_POSITION_RESULT'),

  /// What a CLOSE_POSITIONS actually did (BasketManager.mqh's
  /// HandleClosePositions). Same reasoning as [scaleOutResult], for the
  /// per-pair "Close Top / Bottom N" control's explicit ticket list.
  closePositionsResult('CLOSE_POSITIONS_RESULT'),

  /// The EA's Rescue Hedge tuning as it is actually running
  /// (RescueHedge.mqh's SendEaConfig), sent on the connect handshake and
  /// after every accepted SET_EA_CONFIG. Carries `effective` beside `seed`
  /// so a runtime override is visible as an override, and echoes a write's
  /// `requestId` -- the Settings tab settles a change on that confirmation,
  /// never optimistically on send.
  eaConfig('EA_CONFIG'),

  /// Bridge's point-to-point reply to a GET_REGIME_SNAPSHOT request (Smart
  /// Strategy Recommendation Engine) -- unlike every other value here it
  /// isn't an EA broadcast, it answers one request from this app.
  regimeSnapshot('REGIME_SNAPSHOT'),

  /// Dashboard Auto-Strategy toggle: the EA's confirmation of its current
  /// g_AutoStrategyActive state, sent once after every
  /// ENABLE_AUTO_STRATEGY/DISABLE_AUTO_STRATEGY it processes (and cached by
  /// the bridge, replayed on connect like ACCOUNT_INFO/EMERGENCY_HALT).
  autoStrategyStatus('AUTO_STRATEGY_STATUS'),

  /// Standing Strategy N (Night Scalp) / Strategy S (Swing) deploys: the
  /// EA's full current list, sent on its status cadence and on every
  /// deploy/stop (and cached by the bridge, replayed on connect).
  strategyDeploysStatus('STRATEGY_DEPLOYS_STATUS'),

  /// Zones: every Buy/Sell zone the EA holds (mt5_ea/TradeZones.mqh's
  /// SendTradeZonesStatus). Current state, cached and replayed by the bridge.
  /// It is also how the app learns the EA supports Zones at all: an EA that
  /// predates them never sends one, and the bridge then refuses new zones
  /// with EA_CAPABILITY_MISSING.
  tradeZonesStatus('TRADE_ZONES_STATUS'),

  /// Dynamic Symbol Synchronization: the connected terminal's Market Watch,
  /// pushed unprompted by the EA on every connect (and replayed by the
  /// bridge to each newly connecting client, like ACCOUNT_INFO).
  marketWatchSymbols('MARKET_WATCH_SYMBOLS'),

  /// The bridge's point-to-point reply to a GET_AVAILABLE_SYMBOLS request --
  /// same catalog as [marketWatchSymbols], but pulled on demand rather than
  /// waiting for the EA's next connect. Not an EA broadcast, same as
  /// [regimeSnapshot].
  availableSymbols('AVAILABLE_SYMBOLS'),

  /// Multi-Symbol Price Streaming: one symbol's trading specs, sent
  /// unprompted by the EA immediately after this app sends
  /// SUBSCRIBE_SYMBOLS for it (and again whenever it changes). Same shape as
  /// [accountInfo]'s embedded `symbol` block, but keyed by [SymbolInfo.name]
  /// rather than tied to the EA's own attached chart symbol -- see
  /// [DashboardState.symbolInfoForSymbol].
  symbolInfo('SYMBOL_INFO'),

  /// Cumulative Exposure & Risk Engine: bridge-derived (not an EA broadcast)
  /// per-symbol open_lots/pending_lots/active_risk_usd snapshot, pushed
  /// immediately after every BASKET_STATUS relay (vps_bridge's
  /// SymbolExposurePayload). Backs [CumulativeRiskPreview] on the Command
  /// Bar Execution screen and the Positions screen's Scale-In modal.
  symbolExposure('SYMBOL_EXPOSURE'),

  /// Bridge's point-to-point reply to a GET_NEWS: the economic calendar and
  /// headlines from the bridge's own process-wide cache -- identical for
  /// every account, unlike every other reply type above. Not an EA
  /// broadcast; the EA has no concept of news at all
  /// (docs/NEWS_FEED_PLAN.md).
  newsFeed('NEWS_FEED'),

  /// Bridge's point-to-point reply to GET_TRADE_HISTORY: the entries its
  /// own trade journal recorded for one account, newest first.
  tradeHistory('TRADE_HISTORY'),

  /// Bridge push with one account's trading plan and where the account
  /// stands against it (vps_bridge's plan/tradingPlanStore.ts). Current
  /// state: sent when the plan, a lock or a counter changes, and replayed on
  /// connect. Not an EA broadcast -- the EA never sees a plan.
  tradingPlanState('TRADING_PLAN_STATE'),

  /// Bridge's point-to-point reply to LIST_MANAGED_TERMINALS: the MT5
  /// terminals it launched for accounts added from this app, and whether it
  /// can add more at all. Not an EA broadcast -- see managed_terminal.dart.
  managedTerminals('MANAGED_TERMINALS'),

  /// Bridge push whenever one managed terminal changes state (starting ->
  /// running once its EA connects, or failed). Sent only to unrestricted
  /// devices, the same ones allowed to add accounts.
  terminalStatus('TERMINAL_STATUS'),

  /// Bridge push when one of the trader's alert rules fires
  /// (vps_bridge's alerts/alertRuleStore.ts, which evaluates them against
  /// every EA frame around the clock). Point-in-time -- not cached or
  /// replayed. Sent only to unrestricted devices, the ones allowed to sync
  /// rules.
  alertFired('ALERT_FIRED'),

  /// Bridge's point-to-point reply to SYNC_ALERT_RULES: its merged view of
  /// each rule, so an app that was closed while rules fired catches up
  /// (last fire time, a one-shot now disabled) without a notification
  /// per missed fire.
  alertRulesState('ALERT_RULES_STATE');

  const MessageType(this.wireValue);

  final String wireValue;

  static MessageType? fromWireValue(String? value) {
    for (final type in MessageType.values) {
      if (type.wireValue == value) return type;
    }
    return null;
  }
}
