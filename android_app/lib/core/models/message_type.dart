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

  /// Bridge's point-to-point reply to a GET_REGIME_SNAPSHOT request (Smart
  /// Strategy Recommendation Engine) -- unlike every other value here it
  /// isn't an EA broadcast, it answers one request from this app.
  regimeSnapshot('REGIME_SNAPSHOT'),

  /// Dashboard Auto-Strategy toggle: the EA's confirmation of its current
  /// g_AutoStrategyActive state, sent once after every
  /// ENABLE_AUTO_STRATEGY/DISABLE_AUTO_STRATEGY it processes (and cached by
  /// the bridge, replayed on connect like ACCOUNT_INFO/EMERGENCY_HALT).
  autoStrategyStatus('AUTO_STRATEGY_STATUS'),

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
  symbolExposure('SYMBOL_EXPOSURE');

  const MessageType(this.wireValue);

  final String wireValue;

  static MessageType? fromWireValue(String? value) {
    for (final type in MessageType.values) {
      if (type.wireValue == value) return type;
    }
    return null;
  }
}
