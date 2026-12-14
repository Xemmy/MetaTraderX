// Turns the raw wire vocabulary (vps_bridge's ACK `ackType` and ERROR
// `code`/`detail`) into plain sentences for the trader, following the same
// pure-function shape as `core/network/connection_error_formatter.dart`
// does for socket errors.
//
// `code` stays machine-stable on the wire and inside the app --
// `kOverridableGuardCodes` (`blocked_action.dart`) matches on it, and
// nothing here renames it. Only the text a trader reads changes.

/// Confirmation text for an accepted command, keyed by the wire's
/// `ackType` (the same string as the command's own `type`). Deliberately a
/// short past-tense phrase ("Closed everything") rather than a restatement
/// of the command name.
///
/// Several command types cover more than one outcome (`enabled: true/false`
/// toggles, RESCUE_HEDGE's ARM/RELEASE/FLATTEN_HEDGE/FLATTEN_BOTH modes) and
/// the ACK carries no payload to tell them apart -- so those get one
/// mode-neutral label ("updated"/"sent") rather than a guess that would be
/// wrong half the time. The specific outcome is what the following
/// BASKET_STATUS/RESCUE_STATUS broadcast is for.
const Map<String, String> _ackLabels = {
  'EXECUTE_ORDER': 'Order placed',
  'CLOSE_POSITION': 'Position closed',
  'SET_GLOBAL_BREAKEVEN': 'Breakeven-lock setting updated',
  'SET_GLOBAL_BREAKEVEN_TRAIL': 'Breakeven trail setting updated',
  'DEPLOY_STRATEGY_X': 'Grid deployed',
  'DEPLOY_MAX_LOT_LADDER': 'Max Lot ladder sent',
  'DEPLOY_STRATEGY_Z_VWAP': 'VWAP Fade deployed',
  'DEPLOY_STRATEGY_N_NIGHT_SCALP': 'Night Scalp deployed',
  'DEPLOY_STRATEGY_S_SWING': 'Swing strategy deployed',
  'DEPLOY_TRADE_ZONE': 'Zone placed',
  'PAUSE_TRADE_ZONE': 'Zone paused',
  'RESUME_TRADE_ZONE': 'Zone resumed',
  'REMOVE_TRADE_ZONE': 'Zone removed',
  'STOP_STRATEGY_DEPLOY': 'Strategy stop sent',
  'CANCEL_PENDINGS': 'Pending orders cancelled',
  'CANCEL_PENDING_ORDER': 'Pending order cancelled',
  'MODIFY_PENDING_ORDER': 'Pending order updated',
  'CLOSE_ALL': 'All positions closed',
  'NUKE_ALL': 'Closed everything',
  'REVERSE_ALL': 'All positions reversed',
  'PANIC_BREAKEVEN': 'Breakeven locked in on eligible positions',
  'SET_BASKET_TARGET': 'Basket target updated',
  'SET_BASKET_EQUITY_TRAIL': 'Equity trail updated',
  'SET_SYMBOL_BREAKEVEN_CLOSE': 'Breakeven auto-close updated',
  'SET_SYMBOL_BREAKEVEN_LOCK': 'Breakeven SL-lock updated',
  'SCALE_OUT': 'Scaled out',
  'REDUCE_POSITION': 'Position reduced',
  'CLOSE_POSITIONS': 'Close request sent',
  'RESCUE_HEDGE': 'Rescue command sent',
  'SET_TIME_EXIT_RULE': 'Time exit rule updated',
  'MODIFY_SL_TP': 'Stop loss / take profit updated',
  'SET_TP_LADDER': 'Take-profit ladder updated',
  'MODIFY_GRID': 'Grid updated',
  'SET_RUNNER_ISOLATION': 'Runner isolation updated',
  'SET_GRID_RUN_MODE': 'Grid run mode updated',
  'RESET_ZONE': 'Zone guard reset',
  'RESET_SAFETY_LOCKOUT': 'Safety lockout reset',
  'RESET_DAILY_LOSS_LIMIT': 'Daily loss limit reset',
  'RESTART_BRIDGE': 'Bridge restart requested',
  'ACTIVATE_DORMANT_GRID': 'Grid activated',
  'ENABLE_AUTO_STRATEGY': 'Auto-strategy enabled',
  'DISABLE_AUTO_STRATEGY': 'Auto-strategy disabled',
  'SET_EA_CONFIG': 'EA settings updated',
  'START_PROFIT_CYCLE': 'Profit cycle started',
  'STOP_PROFIT_CYCLE': 'Profit cycle stopped',
  'ADD_ACCOUNT': 'MetaTrader 5 is starting for the new account',
  'RESTART_TERMINAL': 'Terminal restarting',
  'STOP_TERMINAL': 'Terminal powered off (standby)',
  'START_TERMINAL': 'Terminal powering on',
  'DELETE_TERMINAL': 'Account removed',
};

/// Short, scannable label for a guard `code`, prefixed onto its `detail`
/// sentence below. The detail itself already spells out the specific
/// numbers (see vps_bridge's risk guards) -- this only adds the "what kind
/// of block is this" a trader would otherwise get from reading the whole
/// sentence.
const Map<String, String> _guardLabels = {
  'ACCOUNT_NOT_AUTHORIZED': 'Not authorized for this account',
  'DRAWDOWN_LIMIT_EXCEEDED': 'Blocked by the drawdown limit',
  'DAILY_LOSS_LIMIT_EXCEEDED': 'Blocked by the daily loss limit',
  'MARKET_REGIME_TRENDING': 'Blocked -- market is trending',
  'GRID_RISK_EXCEEDED': 'Blocked by the grid risk limit',
  'MARGIN_REQUIREMENT_EXCEEDED': 'Blocked by the margin requirement',
  'ZVWAP_CONSECUTIVE_LOSS_LIMIT': 'Blocked by the consecutive-loss limit',
  'TRADE_ZONE_INVALID': 'This zone cannot be placed',
  'EA_CAPABILITY_MISSING': 'This account\'s EA does not support Zones yet',
  'BROADCAST_NOT_ALLOWED': 'Zones cannot be sent to every account',
  'TREND_REGIME_BLOCKED': 'Blocked -- market is ranging',
  'SLIPPAGE_EXCEEDED': 'Blocked -- price moved too far',
  'TERMINAL_NOT_CONNECTED': 'Not delivered -- terminal offline',
  'SYMBOL_NOT_AVAILABLE': 'Blocked -- symbol not on this broker',
  'PLAN_DAILY_LOSS': 'Blocked by your plan -- daily loss limit',
  'PLAN_WEEKLY_LOSS': 'Blocked by your plan -- weekly loss limit',
  'PLAN_DAY_LOCKED_IN': 'Blocked by your plan -- day locked in',
  'PLAN_OUTSIDE_HOURS': 'Blocked by your plan -- outside trading hours',
  'PLAN_COOLDOWN': 'Blocked by your plan -- pause after losses',
  'PLAN_MAX_ENTRIES': 'Blocked by your plan -- entry limit',
  'PLAN_RISK_PER_ORDER': 'Blocked by your plan -- risk per order',
  'PLAN_NOT_AUTHORIZED': 'Not authorized to change the trading plan',
  'PLAN_UNAVAILABLE': 'Trading plans need a newer bridge',
  'PLAN_ACCOUNT_UNKNOWN': 'Plan not saved -- account not known to the bridge',
  'INVALID_JSON': 'Message was rejected',
  'INVALID_ENVELOPE': 'Message was rejected',
  'REPLAY_DETECTED': 'Message was rejected',
  'SIGNATURE_INVALID': 'Message was rejected',
  'INVALID_PAYLOAD': 'Message was rejected',
  'ASSISTANT_UNAVAILABLE': 'Assistant is unavailable',
  'ASSISTANT_PROVIDER_ERROR': 'Assistant could not answer',
  'TERMINAL_MANAGEMENT_NOT_AUTHORIZED': 'Not authorized to manage terminals',
  'PROVISIONING_UNAVAILABLE': 'Adding accounts is not set up',
  'PROVISIONING_FAILED': 'Could not start the terminal',
};

/// `SOME_WIRE_TOKEN` -> `Some wire token`. Used only as the deny-list
/// fallback below, so a command or guard this build doesn't recognise yet
/// still reads as a sentence instead of a shouted enum value.
String _humanizeToken(String token) {
  final lower = token.toLowerCase().replaceAll('_', ' ').trim();
  if (lower.isEmpty) return token;
  return lower[0].toUpperCase() + lower.substring(1);
}

/// Confirmation text for an ACK, e.g. for [OrderFeedback.message]. `null`
/// covers a bridge that didn't echo `ackType` at all (heartbeat/legacy).
///
/// Never returns a bare wire token: an [ackType] this build doesn't have a
/// label for still comes back as a readable "Humanized accepted" rather
/// than being dropped, so a newly added command can never silently lose its
/// confirmation toast (the same reasoning `_silentAckTypes` in
/// dashboard_notifier.dart already documents for the allow/deny-list
/// choice there).
String humanAckLabel(String? ackType) {
  if (ackType == null) return 'Order accepted';
  return _ackLabels[ackType] ?? '${_humanizeToken(ackType)} accepted';
}

/// Display name for a wire command type, e.g. 'MODIFY_SL_TP' ->
/// 'Modify sl tp'. Used by the offline command queue's list
/// (command_queue_indicator.dart).
String humanCommandLabel(String type) => _humanizeToken(type);

/// Trader-facing text for a BridgeErrorMessage's `code`/`detail`, e.g. for
/// [OrderFeedback.message] and [BlockedAction.reason]. `code` is untouched
/// by this -- callers that gate on it (`kOverridableGuardCodes`) keep
/// reading the machine-stable value straight off [BridgeErrorMessage.code].
///
/// An unmapped `code` falls back to its own `detail` when the bridge sent
/// one (every guard on the bridge does, post-Phase-5b audit), and only
/// resorts to humanizing the bare code when even that is missing -- never a
/// silent drop, same deny-list reasoning as [humanAckLabel].
String humanGuardMessage(String code, String? detail) {
  final label = _guardLabels[code];
  final hasDetail = detail != null && detail.isNotEmpty;
  if (label == null) return hasDetail ? detail : _humanizeToken(code);
  return hasDetail ? '$label: $detail' : label;
}
