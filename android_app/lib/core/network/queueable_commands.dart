/// Wire types the offline command queue may hold and deliver later.
///
/// An explicit allowlist, not a denylist: anything not named here fails fast
/// while offline, exactly as before the queue existed. The bar is that a
/// late delivery can only protect or stop -- tighten an exit, adjust a
/// protective setting, cancel pendings, stop a strategy. Nothing here opens
/// a position or adds exposure, because a command that does (EXECUTE_ORDER,
/// DEPLOY_*, RESCUE_HEDGE, REVERSE_ALL, START_PROFIT_CYCLE, a grid run-mode
/// resume ...) would fire minutes later at a price the trader never saw.
/// NUKE_ALL/CLOSE_ALL are left out too: an emergency the trader could not
/// deliver must stay visibly undelivered, not quietly fire on reconnect.
///
/// Every type here reaches vps_bridge's plain delivery path, which answers
/// with an ACK/ERROR carrying the envelope's msgId -- the queue needs that
/// reply to know the item is done. Do not add a type the bridge answers
/// itself with a reply frame instead of an ACK (GET_*, SYNC_ALERT_RULES,
/// terminal management).
const Set<String> kQueueableCommandTypes = {
  'MODIFY_SL_TP',
  'SET_TP_LADDER',
  'SET_GLOBAL_BREAKEVEN',
  'SET_GLOBAL_BREAKEVEN_TRAIL',
  'SET_SYMBOL_BREAKEVEN_CLOSE',
  'SET_SYMBOL_BREAKEVEN_LOCK',
  'SET_BASKET_TARGET',
  'SET_BASKET_EQUITY_TRAIL',
  'SET_EA_CONFIG',
  'SET_TIME_EXIT_RULE',
  'STOP_STRATEGY_DEPLOY',
  // A late pause only ever cancels resting limits. REMOVE is left out: with
  // closePositions it would be a delayed close, which is a surprise close.
  'PAUSE_TRADE_ZONE',
  'STOP_PROFIT_CYCLE',
  'DISABLE_AUTO_STRATEGY',
  'CANCEL_PENDINGS',
  'CANCEL_PENDING_ORDER',
};

/// Whether a command may go through the offline queue. A Trade Copier
/// broadcast never does: it fans out per terminal and is not idempotent as
/// one unit.
bool isQueueableCommand(String type, {bool broadcast = false}) =>
    !broadcast && kQueueableCommandTypes.contains(type);
