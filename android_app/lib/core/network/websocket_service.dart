import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../config/app_config.dart';
import '../models/bridge_inbound_message.dart';
import '../models/managed_terminal.dart';
import '../models/queued_command.dart';
import '../security/hmac_signer.dart';
import 'command_queue_service.dart';
import 'connection_error_formatter.dart';
import 'connection_status.dart';
import 'queueable_commands.dart';

/// Owns the WSS connection to vps_bridge: connects, signs every outgoing
/// message with HMAC-SHA256, keeps a bidirectional ping/pong heartbeat, and
/// auto-reconnects with exponential backoff on drop. One connection is
/// shared across every MT5 account this app talks to -- multi-account
/// routing happens per-message via `accountId`/`broadcast` (see
/// vps_bridge/src/relay.ts), not via separate connections.
class WebSocketService implements CommandTransport {
  WebSocketService({
    String? url,
    String? hmacSecret,
    bool? allowInsecureCertificates,
    String? authToken,
    HmacSigner? signer,
  })  : _url = url ?? AppConfig.wssUrl,
        _allowInsecureCertificates = allowInsecureCertificates ?? AppConfig.allowInsecureCertificates,
        _authToken = authToken ?? AppConfig.authToken,
        _signer = signer ?? HmacSigner(secret: hmacSecret ?? AppConfig.hmacSecret);

  final String _url;
  final bool _allowInsecureCertificates;

  /// JWT bearer token presented on the handshake (Phase 8) -- see
  /// [BridgeSettings.authToken]'s doc comment. Empty omits the header
  /// entirely, which a bridge with JWT_SECRET configured will reject.
  final String _authToken;
  final HmacSigner _signer;

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _subscription;

  /// Offline command queue, when attached (see [attachCommandQueue]).
  CommandQueueService? _commandQueue;
  Timer? _reconnectTimer;
  Timer? _appPingTimer;
  Duration _reconnectDelay = AppConfig.initialReconnectDelay;
  bool _manuallyClosed = true;
  bool _disposed = false;

  final _statusController = StreamController<WebSocketConnectionStatus>.broadcast();
  final _errorController = StreamController<String?>.broadcast();
  final _messageController = StreamController<BridgeInboundMessage>.broadcast();
  final _latencyController = StreamController<int>.broadcast();

  WebSocketConnectionStatus _status = WebSocketConnectionStatus.disconnected;
  String? _lastError;

  /// Timestamp (app clock) of the most recently sent signed message, used
  /// to approximate round-trip latency off the next ACK's own timestamp.
  /// Approximate, not per-request-correlated: good enough for a live "ms"
  /// indicator without adding a dedicated ping/pong app-level message.
  int? _lastSendTimestamp;

  @override
  WebSocketConnectionStatus get status => _status;
  String? get lastError => _lastError;
  @override
  Stream<WebSocketConnectionStatus> get statusStream => _statusController.stream;

  /// The most recent connection failure, formatted for display. Sticky
  /// across reconnect attempts (not cleared just because a new attempt
  /// started) so the UI keeps showing "why it failed last time" while it
  /// retries; cleared only once a connection actually succeeds. See
  /// WebSocketService.errorStream.
  Stream<String?> get errorStream => _errorController.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _messageController.stream;

  /// Round-trip ms from send to the bridge's ACK. See [_lastSendTimestamp].
  Stream<int> get latencyStream => _latencyController.stream;

  /// The offline command queue this service routes queueable commands
  /// through, or null if none is attached.
  CommandQueueService? get commandQueue => _commandQueue;

  /// Routes queueable commands (see queueable_commands.dart) through [queue]
  /// while there is no live connection, and also while the queue still has
  /// undelivered items, so a fresh command can never overtake an older
  /// queued one (e.g. a stale SL edit landing after a newer one). Otherwise
  /// a live send goes straight out exactly as before, with no msgId, so a
  /// bridge older than 1.29 (which rejects the field) only ever affects
  /// commands that would have been dropped anyway. Non-queueable commands
  /// are unaffected and still fail fast while offline.
  void attachCommandQueue(CommandQueueService queue) {
    _commandQueue = queue;
  }

  void connect() {
    _manuallyClosed = false;
    _reconnectDelay = AppConfig.initialReconnectDelay;
    _openConnection();
  }

  /// Skips the exponential backoff and retries the connection right away.
  /// For the trader-facing "Retry now" affordance -- otherwise a drop after
  /// several failed attempts leaves them staring at a multi-minute wait with
  /// no way to shorten it. No-op while a connection attempt is already in
  /// flight (`connecting`) or after an explicit [disconnect]: this must not
  /// override a manual disconnect the trader asked for.
  @override
  void reconnectNow() {
    if (_manuallyClosed || _status == WebSocketConnectionStatus.connecting) return;
    _reconnectTimer?.cancel();
    _reconnectDelay = AppConfig.initialReconnectDelay;
    _openConnection();
  }

  /// Tears down the current socket (whatever it reports) and forces a fresh
  /// connection. For the app-resumed lifecycle hook (see main_screen.dart):
  /// a socket left open while the app was backgrounded can go stale --
  /// carrier NAT/idle timeout, the OS reclaiming the connection, or the
  /// Dart isolate itself being suspended mid-heartbeat -- without ever
  /// firing `onDone`/`onError` to tell us. Left alone, that leaves the
  /// trader staring at a "Connected" badge that is actually a zombie, with
  /// nothing flowing until some OS-level TCP timeout eventually surfaces
  /// the drop (which can take far longer than the trader's patience).
  /// Unlike [reconnectNow], this always tears down and reopens -- including
  /// while `connected` or `connecting` -- since either state may itself be
  /// the stale one. No-op after an explicit [disconnect].
  void reconnectAfterResume() {
    if (_manuallyClosed) return;
    _reconnectTimer?.cancel();
    _subscription?.cancel();
    _channel?.sink.close();
    _channel = null;
    _reconnectDelay = AppConfig.initialReconnectDelay;
    _openConnection();
  }

  /// Closes the socket once the app's background keep-alive window ends (see
  /// main_screen.dart). Without this an unfrozen backgrounded process keeps
  /// streaming every TICK/BASKET_STATUS and pinging every few seconds for as
  /// long as Android lets it live -- hours of CPU and radio for a screen
  /// nobody is looking at. Unlike [disconnect], this does not mark the close
  /// as manual, so [reconnectAfterResume] reopens it when the app returns.
  /// No-op after an explicit [disconnect] or [dispose].
  void suspendForBackground() {
    if (_manuallyClosed || _disposed) return;
    _reconnectTimer?.cancel();
    _stopAppPing();
    _subscription?.cancel();
    _channel?.sink.close();
    _channel = null;
    _setStatus(WebSocketConnectionStatus.disconnected);
  }

  void disconnect() {
    _manuallyClosed = true;
    _reconnectTimer?.cancel();
    _stopAppPing();
    _subscription?.cancel();
    _channel?.sink.close();
    _channel = null;
    _setStatus(WebSocketConnectionStatus.disconnected);
  }

  void dispose() {
    _disposed = true;
    disconnect();
    _statusController.close();
    _errorController.close();
    _messageController.close();
    _latencyController.close();
  }

  /// Signs and sends an EXECUTE_ORDER envelope. `broadcast: true` (Trade
  /// Copier mode) fans this order out to every connected MT5 terminal
  /// instead of routing it to `accountId`. Returns false without sending
  /// if there is no live connection.
  bool sendExecuteOrder(Map<String, Object?> payloadJson, {String? accountId, bool broadcast = false}) {
    return _sendSigned('EXECUTE_ORDER', payloadJson, accountId: accountId, broadcast: broadcast);
  }

  /// Signs and sends a CLOSE_POSITION envelope (manual force-close).
  bool sendClosePosition(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('CLOSE_POSITION', payloadJson, accountId: accountId);
  }

  /// Signs and sends a SET_GLOBAL_BREAKEVEN envelope.
  bool sendSetGlobalBreakeven(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('SET_GLOBAL_BREAKEVEN', payloadJson, accountId: accountId);
  }

  /// Signs and sends a SET_GLOBAL_BREAKEVEN_TRAIL envelope.
  bool sendSetGlobalBreakevenTrail(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('SET_GLOBAL_BREAKEVEN_TRAIL', payloadJson, accountId: accountId);
  }

  /// Signs and sends a DEPLOY_STRATEGY_X envelope (Strategy X grid deploy).
  /// `broadcast: true` fans this deploy out to every connected terminal
  /// (Trade Copier mode), same as [sendExecuteOrder].
  bool sendDeployStrategyX(Map<String, Object?> payloadJson, {String? accountId, bool broadcast = false}) {
    return _sendSigned('DEPLOY_STRATEGY_X', payloadJson, accountId: accountId, broadcast: broadcast);
  }

  /// Signs and sends a DEPLOY_MAX_LOT_LADDER envelope (Execution tab "Max
  /// Lot" mode). Always routed to the one account the ladder was sized for:
  /// its prices and order count come from that account's own balance,
  /// margin and quote, so fanning it out to another terminal would risk a
  /// different share of a different balance.
  bool sendDeployMaxLotLadder(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('DEPLOY_MAX_LOT_LADDER', payloadJson, accountId: accountId);
  }

  /// Signs and sends a DEPLOY_STRATEGY_Z_VWAP envelope (Strategy Z VWAP
  /// scalp deploy). `broadcast: true` fans this deploy out to every
  /// connected terminal (Trade Copier mode), same as [sendExecuteOrder].
  bool sendDeployStrategyZVwap(Map<String, Object?> payloadJson, {String? accountId, bool broadcast = false}) {
    return _sendSigned('DEPLOY_STRATEGY_Z_VWAP', payloadJson, accountId: accountId, broadcast: broadcast);
  }

  /// Signs and sends a DEPLOY_STRATEGY_N_NIGHT_SCALP envelope (standing
  /// night-session scalp). `broadcast: true` fans it out to every connected
  /// terminal (Trade Copier mode), same as [sendDeployStrategyZVwap].
  bool sendDeployStrategyNNightScalp(Map<String, Object?> payloadJson, {String? accountId, bool broadcast = false}) {
    return _sendSigned('DEPLOY_STRATEGY_N_NIGHT_SCALP', payloadJson, accountId: accountId, broadcast: broadcast);
  }

  /// Signs and sends a DEPLOY_STRATEGY_S_SWING envelope (standing swing
  /// strategy). `broadcast: true` fans it out like [sendDeployStrategyZVwap].
  bool sendDeployStrategySSwing(Map<String, Object?> payloadJson, {String? accountId, bool broadcast = false}) {
    return _sendSigned('DEPLOY_STRATEGY_S_SWING', payloadJson, accountId: accountId, broadcast: broadcast);
  }

  /// Signs and sends a STOP_STRATEGY_DEPLOY envelope for one standing
  /// Strategy N/S deploy. Never broadcast: a deployId belongs to one
  /// terminal, so there is deliberately no `broadcast` parameter.
  bool sendStopStrategyDeploy(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('STOP_STRATEGY_DEPLOY', payloadJson, accountId: accountId);
  }

  /// Zones (DEPLOY/PAUSE/RESUME/REMOVE_TRADE_ZONE). A zone belongs to one
  /// terminal and the bridge refuses the Trade Copier broadcast for all of
  /// them, so none of these has a `broadcast` parameter: the mistake is
  /// unrepresentable here rather than merely unlikely.
  bool sendDeployTradeZone(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('DEPLOY_TRADE_ZONE', payloadJson, accountId: accountId);
  }

  bool sendPauseTradeZone(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('PAUSE_TRADE_ZONE', payloadJson, accountId: accountId);
  }

  bool sendResumeTradeZone(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('RESUME_TRADE_ZONE', payloadJson, accountId: accountId);
  }

  bool sendRemoveTradeZone(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('REMOVE_TRADE_ZONE', payloadJson, accountId: accountId);
  }

  /// Signs and sends a CANCEL_PENDINGS envelope (no fields).
  bool sendCancelPendings({String? accountId}) =>
      _sendSigned('CANCEL_PENDINGS', const <String, Object?>{}, accountId: accountId);

  /// Signs and sends a CANCEL_PENDING_ORDER envelope: one resting order by
  /// ticket. Never broadcast -- a ticket belongs to one terminal.
  bool sendCancelPendingOrder(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('CANCEL_PENDING_ORDER', payloadJson, accountId: accountId);
  }

  /// Signs and sends a MODIFY_PENDING_ORDER envelope: any of one resting
  /// order's entry/SL/TP/expiry. Never broadcast, same as above.
  bool sendModifyPendingOrder(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('MODIFY_PENDING_ORDER', payloadJson, accountId: accountId);
  }

  /// Signs and sends a CLOSE_ALL envelope (no fields).
  bool sendCloseAll({String? accountId}) => _sendSigned('CLOSE_ALL', const <String, Object?>{}, accountId: accountId);

  /// Signs and sends a NUKE_ALL envelope (no fields).
  bool sendNukeAll({String? accountId}) => _sendSigned('NUKE_ALL', const <String, Object?>{}, accountId: accountId);

  /// Signs and sends a REVERSE_ALL envelope (no fields): closes every open
  /// position this EA owns and reopens the same volume on the opposite side.
  bool sendReverseAll({String? accountId}) => _sendSigned('REVERSE_ALL', const <String, Object?>{}, accountId: accountId);

  /// Signs and sends a PANIC_BREAKEVEN envelope (no fields): force-locks
  /// every currently-winning position to its own fee-inclusive breakeven now.
  bool sendPanicBreakeven({String? accountId}) =>
      _sendSigned('PANIC_BREAKEVEN', const <String, Object?>{}, accountId: accountId);

  /// Signs and sends a SET_BASKET_TARGET envelope.
  bool sendSetBasketTarget(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('SET_BASKET_TARGET', payloadJson, accountId: accountId);
  }

  /// Signs and sends a SET_BASKET_EQUITY_TRAIL envelope.
  bool sendSetBasketEquityTrail(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('SET_BASKET_EQUITY_TRAIL', payloadJson, accountId: accountId);
  }

  /// Signs and sends a SCALE_OUT envelope.
  bool sendScaleOut(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('SCALE_OUT', payloadJson, accountId: accountId);
  }

  /// Signs and sends a SET_SYMBOL_BREAKEVEN_CLOSE envelope.
  bool sendSetSymbolBreakevenClose(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('SET_SYMBOL_BREAKEVEN_CLOSE', payloadJson, accountId: accountId);
  }

  /// Signs and sends a SET_SYMBOL_BREAKEVEN_LOCK envelope.
  bool sendSetSymbolBreakevenLock(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('SET_SYMBOL_BREAKEVEN_LOCK', payloadJson, accountId: accountId);
  }

  /// Signs and sends a REDUCE_POSITION envelope. Always routed to a single
  /// account -- a ticket number means nothing on another terminal, so this
  /// must never be broadcast.
  bool sendReducePosition(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('REDUCE_POSITION', payloadJson, accountId: accountId);
  }

  /// Signs and sends a CLOSE_POSITIONS envelope (fully close an explicit
  /// ticket list). Always routed to a single account -- ticket numbers mean
  /// nothing on another terminal, so this must never be broadcast.
  bool sendClosePositions(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('CLOSE_POSITIONS', payloadJson, accountId: accountId);
  }

  /// Signs and sends a RESCUE_HEDGE envelope. Always routed to a single
  /// account -- a ticket number means nothing on another terminal, so this
  /// must never be broadcast.
  bool sendRescueHedge(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('RESCUE_HEDGE', payloadJson, accountId: accountId);
  }

  /// Signs and sends a START_PROFIT_CYCLE envelope: begin amortizing one
  /// losing position with scalp profits.
  ///
  /// Single-account only, same reason as [sendRescueHedge]: the payload
  /// names a ticket, and a ticket number means nothing on another terminal.
  bool sendStartProfitCycle(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('START_PROFIT_CYCLE', payloadJson, accountId: accountId);
  }

  /// Signs and sends a STOP_PROFIT_CYCLE envelope. Closes the cycle's scalp
  /// legs; the target position is left at whatever size the shaves reached.
  bool sendStopProfitCycle(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('STOP_PROFIT_CYCLE', payloadJson, accountId: accountId);
  }

  /// Signs and sends a SET_EA_CONFIG envelope: a runtime override of the
  /// EA's Rescue Hedge tuning.
  ///
  /// Deliberately has no `broadcast` parameter, unlike sendExecuteOrder.
  /// Retuning every connected terminal's trading behaviour from one settings
  /// screen is not something anyone means to do, and omitting the parameter
  /// is the enforcement.
  bool sendSetEaConfig(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('SET_EA_CONFIG', payloadJson, accountId: accountId);
  }

  /// Signs and sends a SET_TIME_EXIT_RULE envelope.
  bool sendSetTimeExitRule(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('SET_TIME_EXIT_RULE', payloadJson, accountId: accountId);
  }

  /// Signs and sends a MODIFY_SL_TP envelope. Always routed to a single
  /// `accountId` (never `broadcast`) -- granular TP/SL modification is
  /// deliberately scoped to one ticket, one grid/tranche group, or every
  /// position on this one account, never across every connected account.
  bool sendModifySlTp(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('MODIFY_SL_TP', payloadJson, accountId: accountId);
  }

  /// Signs and sends a SET_TP_LADDER envelope. Always routed to a single
  /// `accountId` (never `broadcast`), same stance as [sendModifySlTp] --
  /// this arms a standing rule against one hand-opened side on one account.
  bool sendSetTpLadder(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('SET_TP_LADDER', payloadJson, accountId: accountId);
  }

  /// Signs and sends a SET_RUNNER_ISOLATION envelope. Always routed to a
  /// single `accountId` (never `broadcast`) -- the rule is scoped to one
  /// grid on one account, same deliberate no-broadcast stance as
  /// [sendModifySlTp].
  bool sendSetRunnerIsolation(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('SET_RUNNER_ISOLATION', payloadJson, accountId: accountId);
  }

  /// Signs and sends a SET_GRID_RUN_MODE envelope: the "Let it run" control,
  /// which suspends one grid's give-back lock and/or arms its Chandelier
  /// trail. Always routed to a single `accountId` (never `broadcast`) --
  /// it names one grid's deployId, which means nothing on another terminal,
  /// same stance as [sendSetRunnerIsolation].
  bool sendSetGridRunMode(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('SET_GRID_RUN_MODE', payloadJson, accountId: accountId);
  }

  /// Signs and sends a MODIFY_GRID envelope: edits a live Strategy X grid's
  /// shared outer stop, its TP buckets, and/or the size of individual
  /// resting legs. Always routed to a single `accountId` (never
  /// `broadcast`) -- it names one grid's deployId, which means nothing on
  /// another terminal, same stance as [sendSetGridRunMode].
  ///
  /// The bridge may refuse this one: moving the shared stop is re-checked
  /// against the grid's combined open + pending risk before it is
  /// forwarded, and a rejection arrives as an ERROR frame
  /// (`GRID_RISK_EXCEEDED`) rather than as a return value here.
  bool sendModifyGrid(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('MODIFY_GRID', payloadJson, accountId: accountId);
  }

  /// Signs and sends a GET_REGIME_SNAPSHOT envelope: asks the bridge for
  /// its cached market-regime reading on [payloadJson]'s symbol plus a
  /// Grid-vs-Pullback recommendation. Read-only and answered by the bridge
  /// itself (never relayed to MT5), so it's cheap enough to fire on every
  /// deployment-screen open. The reply arrives asynchronously as a
  /// REGIME_SNAPSHOT message on [messages], not as a return value here.
  /// Never broadcast -- the answer is specific to one account's cache.
  bool sendGetRegimeSnapshot(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('GET_REGIME_SNAPSHOT', payloadJson, accountId: accountId);
  }

  /// Signs and sends a GET_STRUCTURE_SNAPSHOT envelope (Multi-Timeframe
  /// Structure & POI Engine): asks the bridge for its cached structural map
  /// of [payloadJson]'s symbol. Read-only and answered by the bridge from its
  /// own cache -- never relayed to MT5 -- so it's cheap enough to fire on
  /// every Structure Map screen open. The reply arrives asynchronously as a
  /// STRUCTURE_SNAPSHOT message on [messages].
  bool sendGetStructureSnapshot(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('GET_STRUCTURE_SNAPSHOT', payloadJson, accountId: accountId);
  }

  /// Signs and sends a Q_ASSISTANT envelope (AI Assistant): asks the bridge
  /// to answer [question] using [context] (built by
  /// core/utils/assistant_context.dart -- already redacted before this is
  /// ever called). Read-only and answered by the bridge itself, from an LLM
  /// call it makes server-side, never relayed to MT5 -- same "answered
  /// directly" stance as [sendGetStructureSnapshot] above. The reply arrives
  /// asynchronously as an ASSISTANT_RESPONSE message on [messages], or an
  /// ERROR (`ASSISTANT_UNAVAILABLE`/`ASSISTANT_PROVIDER_ERROR`) if the bridge
  /// has no provider configured or the call fails.
  ///
  /// [history] is the conversation so far (core/utils/assistant_context.dart's
  /// buildAssistantHistory), sent only when non-empty -- the bridge holds no
  /// conversation state of its own.
  bool sendAssistantQuestion(
    String question,
    Map<String, dynamic> context, {
    String? accountId,
    List<Map<String, String>> history = const [],
    bool allowProposals = false,
  }) {
    return _sendSigned(
      'Q_ASSISTANT',
      {
        'question': question,
        'context': context,
        if (history.isNotEmpty) 'history': history,
        if (allowProposals) 'allowProposals': true,
      },
      accountId: accountId,
    );
  }

  /// Signs and sends a REQUEST_STRUCTURE_ANALYSIS envelope: re-runs the
  /// structural read on a different timeframe preset.
  ///
  /// Unlike [sendGetStructureSnapshot] above, this one **is** relayed to MT5
  /// -- the bridge caches only the EA's default preset, so a re-run on
  /// SCALP needs bars the bridge has never seen. Still read-only: the EA
  /// answers with a single MTF_STRUCTURE broadcast and places nothing. The
  /// answer therefore arrives on the broadcast channel, not as a reply, and
  /// is matched to this request by the `requestId` in [payloadJson].
  bool sendRequestStructureAnalysis(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('REQUEST_STRUCTURE_ANALYSIS', payloadJson, accountId: accountId);
  }

  /// Signs and sends a GET_AVAILABLE_SYMBOLS envelope (Dynamic Symbol
  /// Synchronization): asks the bridge which symbols the connected MT5
  /// terminal actually carries in its Market Watch. No fields -- the
  /// envelope's `accountId` already says whose list is wanted. Read-only and
  /// answered by the bridge from its own cache (never relayed to MT5), so
  /// it's cheap enough to fire every time the symbol picker opens. The reply
  /// arrives asynchronously as an AVAILABLE_SYMBOLS message on [messages].
  bool sendGetAvailableSymbols({String? accountId}) =>
      _sendSigned('GET_AVAILABLE_SYMBOLS', const <String, Object?>{}, accountId: accountId);

  /// Signs and sends a GET_NEWS envelope (docs/NEWS_FEED_PLAN.md): asks the
  /// bridge for its cached economic calendar and headlines. No payload
  /// fields -- news is identical for every account, unlike every other
  /// `sendGetX` above, so the reply never varies by [accountId]. It is
  /// still worth passing when known: a device scoped to specific accounts
  /// (`checkAccountScope`, vps_bridge/src/ws/wsServer.ts) needs *some*
  /// accountId on the envelope to prove it, or the bridge cannot tell which
  /// of the device's authorized accounts is asking and rejects the request
  /// -- purely a scope-check formality, since the answer is the same either
  /// way. Read-only and answered by the bridge from its own process-wide
  /// cache, never relayed to MT5. The reply arrives asynchronously as a
  /// NEWS_FEED message on [messages], or an ERROR (`NEWS_UNAVAILABLE`) if
  /// the bridge has no provider configured.
  bool sendGetNews({String? accountId}) =>
      _sendSigned('GET_NEWS', const <String, Object?>{}, accountId: accountId);

  /// Signs and sends a GET_TRADE_HISTORY envelope: asks the bridge for what
  /// its trade journal recorded for [accountId]. All filters are optional.
  /// Answered by the bridge alone (never relayed to MT5) with a TRADE_HISTORY
  /// message on [messages].
  bool sendGetTradeHistory({String? accountId, String? symbol, int? since, int? limit}) => _sendSigned(
        'GET_TRADE_HISTORY',
        <String, Object?>{
          if (symbol != null) 'symbol': symbol,
          if (since != null) 'since': since,
          if (limit != null) 'limit': limit,
        },
        accountId: accountId,
      );

  /// Signs and sends a SET_TRADING_PLAN envelope: the WHOLE plan the trader
  /// wants for [accountId] ([TradingPlanSettings.toWireJson]). The bridge
  /// stores and enforces it and answers with TRADING_PLAN_STATE; it is never
  /// relayed to MT5. Never a broadcast -- a plan belongs to one account.
  bool sendSetTradingPlan(Map<String, Object?> plan, {required String accountId}) =>
      _sendSigned('SET_TRADING_PLAN', plan, accountId: accountId);

  /// Signs and sends a SYNC_ALERT_RULES envelope: the trader's full alert
  /// rule list ([AlertRule.toWireJson] each), replacing the bridge's copy.
  /// The bridge evaluates them against every EA frame from then on, app open
  /// or not, and answers with ALERT_RULES_STATE. No accountId -- one rule set
  /// for the whole bridge, which only an unrestricted device may replace.
  bool sendSyncAlertRules(List<Map<String, dynamic>> rules) =>
      _sendSigned('SYNC_ALERT_RULES', <String, Object?>{'rules': rules});

  /// Signs and sends an ADD_ACCOUNT envelope (terminal provisioning): asks
  /// the bridge to clone its template MT5 terminal, log it into
  /// [request]'s account and attach BridgeEA. Never routed by `accountId`
  /// or `broadcast` -- there is no terminal for this account yet. The ACK
  /// means "launched"; whether the login worked arrives later as
  /// TERMINAL_STATUS. Only an unrestricted device token may send it.
  bool sendAddAccount(AddAccountRequest request) => _sendSigned('ADD_ACCOUNT', request.toJson());

  /// Signs and sends a RESTART_TERMINAL envelope: the bridge stops and
  /// relaunches the terminal it started for [login]. [password] re-sends
  /// the credential (e.g. after a change at the broker); omitted, the
  /// terminal resumes the login it saved. Takes the EA offline for as long
  /// as the relaunch takes -- callers confirm first.
  bool sendRestartTerminal(String login, {String? password}) =>
      _sendSigned('RESTART_TERMINAL', {'login': login, if (password != null) 'password': password});

  /// Signs and sends a STOP_TERMINAL envelope: the bridge kills the terminal
  /// it started for [login] and keeps it off (standby) -- also across bridge
  /// restarts -- until START_TERMINAL. Open positions stay at the broker but
  /// nothing manages them while it is down, so callers confirm first.
  bool sendStopTerminal(String login) => _sendSigned('STOP_TERMINAL', {'login': login});

  /// Signs and sends a START_TERMINAL envelope: powers a standby terminal
  /// back on. Its EA reconnects and re-sends full state. [password] as in
  /// [sendRestartTerminal].
  bool sendStartTerminal(String login, {String? password}) =>
      _sendSigned('START_TERMINAL', {'login': login, if (password != null) 'password': password});

  /// Signs and sends a DELETE_TERMINAL envelope: the bridge kills the
  /// terminal and forgets the account (its folder stays on disk).
  bool sendDeleteTerminal(String login) => _sendSigned('DELETE_TERMINAL', {'login': login});

  /// Signs and sends a LIST_MANAGED_TERMINALS envelope. Answered by the
  /// bridge with MANAGED_TERMINALS, never relayed to MT5.
  bool sendListManagedTerminals() => _sendSigned('LIST_MANAGED_TERMINALS', const <String, Object?>{});

  /// Signs and sends a SUBSCRIBE_SYMBOLS envelope (Multi-Symbol Price
  /// Streaming): asks the EA to also stream TICK/SYMBOL_INFO for [symbols],
  /// beyond its own attached chart symbol, so the app can show live pricing
  /// for a symbol the trader picked even when the terminal's chart is on a
  /// different one. `symbols` should already be broker-native spellings --
  /// the symbol picker only ever hands those back (see
  /// SymbolSelectorWidget). Always routed to a single `accountId` (never
  /// `broadcast`) -- each terminal's Market Watch spelling for the "same"
  /// instrument can differ, and this command does no per-terminal
  /// resolution the way EXECUTE_ORDER's broadcast path does. The reply
  /// arrives asynchronously as SYMBOL_INFO/TICK messages on [messages].
  bool sendSubscribeSymbols(List<String> symbols, {String? accountId}) {
    return _sendSigned('SUBSCRIBE_SYMBOLS', {'symbols': symbols}, accountId: accountId);
  }

  /// Signs and sends a RESET_ZONE envelope: manually clears the EA's Zone
  /// Exhaustion Guard state for one grid level or (with `level` omitted)
  /// every currently-exhausted level in that grid, re-arming a fresh order
  /// at each. Always routed to a single `accountId` (never `broadcast`),
  /// same no-broadcast stance as [sendSetRunnerIsolation].
  bool sendResetZone(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('RESET_ZONE', payloadJson, accountId: accountId);
  }

  /// Signs and sends an ACTIVATE_DORMANT_GRID envelope: the "Trade Anyway"
  /// override for a Strategy X grid the EA parked as Dormant/Pending. Places
  /// every leg immediately instead of waiting for price to reach the range
  /// and the trend to cool. Single-`accountId` routing only, never
  /// `broadcast` -- same stance as [sendResetZone].
  bool sendActivateDormantGrid(Map<String, Object?> payloadJson, {String? accountId}) {
    return _sendSigned('ACTIVATE_DORMANT_GRID', payloadJson, accountId: accountId);
  }

  /// Signs and sends a RESET_SAFETY_LOCKOUT envelope (no fields): unlatches
  /// the EA's equity kill-switch after a MAX_DRAWDOWN halt, re-enabling
  /// trading. The EA confirms back with a SAFETY_LOCKOUT_CLEARED broadcast
  /// on [messages], which is the only thing that clears the app's Safety
  /// Lockout banner -- nothing here is applied optimistically, so a reset
  /// that never reached a disconnected EA leaves the banner up.
  ///
  /// Always routed to a single `accountId` (never `broadcast`): re-arming
  /// one terminal's capital protection must never fan out to the others.
  bool sendResetSafetyLockout({String? accountId}) =>
      _sendSigned('RESET_SAFETY_LOCKOUT', const <String, Object?>{}, accountId: accountId);

  /// Signs and sends a RESET_DAILY_LOSS_LIMIT envelope (no fields): clears
  /// the bridge's own rolling 24h realized-loss ledger for this account, so
  /// the next order is judged against a clean slate instead of the trailing
  /// losses that tripped DAILY_LOSS_LIMIT_EXCEEDED. Answered by the bridge
  /// with a plain ACK (never forwarded to the EA -- see relay.ts's
  /// forwardedToEa) rather than a broadcast like RESET_SAFETY_LOCKOUT, since
  /// there is no EA-side kill-switch state to confirm.
  ///
  /// Always routed to a single `accountId` (never `broadcast`): resetting
  /// one account's daily-loss memory must never fan out to the others.
  bool sendResetDailyLossLimit({String? accountId}) =>
      _sendSigned('RESET_DAILY_LOSS_LIMIT', const <String, Object?>{}, accountId: accountId);

  /// Signs and sends a RESTART_BRIDGE envelope (no fields): the app-facing
  /// twin of mt5_ea/ControlPanel.mqh's own "Restart Bridge" on-chart
  /// button. The bridge answers with a plain ACK confirming the command
  /// was written to its control file, not that the restart finished --
  /// the process answering is the one about to be killed, so there is no
  /// later point it could reply from. Disconnects every account routed
  /// through this bridge, not just one.
  bool sendRestartBridge() => _sendSigned('RESTART_BRIDGE', const <String, Object?>{});

  /// Signs and sends an ENABLE_AUTO_STRATEGY envelope (Dashboard
  /// Auto-Strategy toggle -- no fields). The EA confirms back with an
  /// AUTO_STRATEGY_STATUS broadcast on [messages].
  bool sendEnableAutoStrategy({String? accountId}) =>
      _sendSigned('ENABLE_AUTO_STRATEGY', const <String, Object?>{}, accountId: accountId);

  /// Signs and sends a DISABLE_AUTO_STRATEGY envelope. No fields; the EA
  /// also clears any in-flight Staggered/TWAP execution queue (Emergency
  /// Cancel) the instant it processes this.
  bool sendDisableAutoStrategy({String? accountId}) =>
      _sendSigned('DISABLE_AUTO_STRATEGY', const <String, Object?>{}, accountId: accountId);

  /// Signs and sends one command. A queueable command goes through the
  /// attached [CommandQueueService] instead, and true then means "queued"
  /// (the queue delivers it as soon as it can). False means nothing was sent
  /// or queued.
  bool _sendSigned(String type, Object? payload, {String? accountId, bool broadcast = false}) {
    final queue = _commandQueue;
    if (queue != null &&
        payload is Map<String, Object?> &&
        isQueueableCommand(type, broadcast: broadcast) &&
        (_status != WebSocketConnectionStatus.connected || queue.activeCount > 0)) {
      return queue.enqueue(type, payload, accountId: accountId);
    }
    return _transmit(type, payload, accountId: accountId, broadcast: broadcast);
  }

  /// The queue's own (re)send path. It never re-enqueues, and it signs with a
  /// fresh timestamp and nonce every time, keeping the command's msgId.
  @override
  bool sendQueued(QueuedCommand command) =>
      _transmit(command.type, command.payload, accountId: command.accountId, msgId: command.msgId);

  bool _transmit(String type, Object? payload, {String? accountId, bool broadcast = false, String? msgId}) {
    final channel = _channel;
    if (channel == null || _status != WebSocketConnectionStatus.connected) {
      return false;
    }
    final ts = DateTime.now().millisecondsSinceEpoch;
    final envelope = _signer.signEnvelope(
      type: type,
      payload: payload,
      timestamp: ts,
      accountId: accountId,
      broadcast: broadcast,
      msgId: msgId,
    );
    _lastSendTimestamp = ts;
    channel.sink.add(jsonEncode(envelope));
    return true;
  }

  void _openConnection() {
    _setStatus(
      _status == WebSocketConnectionStatus.disconnected || _status == WebSocketConnectionStatus.connecting
          ? WebSocketConnectionStatus.connecting
          : WebSocketConnectionStatus.reconnecting,
    );

    final client = HttpClient();
    if (_allowInsecureCertificates) {
      client.badCertificateCallback = (cert, host, port) => true;
    }

    final channel = IOWebSocketChannel.connect(
      Uri.parse(_url),
      pingInterval: AppConfig.heartbeatInterval,
      connectTimeout: const Duration(seconds: 10),
      customClient: client,
      headers: _authToken.isEmpty ? null : {'Authorization': 'Bearer $_authToken'},
    );
    _channel = channel;
    // Every callback below belongs to this one attempt. reconnectAfterResume
    // and _handleDisconnect null out `_channel` and open a replacement, but the
    // old attempt's `onDone`/`onError`/`ready` can still fire afterwards (and a
    // failed connect fires both `ready` and the stream error). Without the
    // identity check a stale one marks the new socket connected or tears it
    // down, and a failed connect backs off twice.
    bool isCurrent() => !_disposed && identical(channel, _channel);
    _subscription = channel.stream.listen(
      _handleData,
      onDone: () {
        if (isCurrent()) _handleDisconnect(describeCloseEvent(channel.closeCode, channel.closeReason));
      },
      onError: (Object error) {
        if (isCurrent()) _handleDisconnect(formatConnectionError(error));
      },
      cancelOnError: true,
    );

    channel.ready.then((_) {
      if (_manuallyClosed || !isCurrent()) return;
      _reconnectDelay = AppConfig.initialReconnectDelay;
      _setStatus(WebSocketConnectionStatus.connected);
    }).catchError((Object error) {
      if (isCurrent()) _handleDisconnect(formatConnectionError(error));
    });
  }

  void _handleData(dynamic data) {
    if (data is! String) return;
    try {
      final decoded = jsonDecode(data);
      if (decoded is Map<String, dynamic>) {
        _trackLatency(decoded);
        _messageController.add(BridgeInboundMessage.fromJson(decoded));
      }
    } catch (_) {
      // Malformed frame from the bridge; ignore rather than crash the app.
    }
  }

  /// Approximates round-trip latency from the most recent send's app-clock
  /// timestamp to the bridge's own send-time on the resulting ACK. Not
  /// correlated to a specific request (the bridge's ACK doesn't echo the
  /// nonce), so this is a best-effort "how responsive does the bridge feel
  /// right now" figure, not a precise per-order latency measurement.
  void _trackLatency(Map<String, dynamic> decoded) {
    if (decoded['type'] != 'ACK') return;
    final ackTimestamp = decoded['timestamp'];
    final sentAt = _lastSendTimestamp;
    if (ackTimestamp is! int || sentAt == null) return;
    _lastSendTimestamp = null;
    final latency = ackTimestamp - sentAt;
    if (latency >= 0) _latencyController.add(latency);
  }

  void _handleDisconnect([String? error]) {
    _subscription?.cancel();
    _channel = null;
    if (_manuallyClosed) {
      _setStatus(WebSocketConnectionStatus.disconnected);
      return;
    }
    _setStatus(WebSocketConnectionStatus.reconnecting, error: error);
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(_reconnectDelay, () {
      if (_manuallyClosed) return;
      _openConnection();
    });
    final nextDelayMs = _reconnectDelay.inMilliseconds * 2;
    _reconnectDelay = Duration(
      milliseconds: nextDelayMs.clamp(0, AppConfig.maxReconnectDelay.inMilliseconds),
    );
  }

  void _setStatus(WebSocketConnectionStatus status, {String? error}) {
    _status = status;
    _statusController.add(status);
    if (status == WebSocketConnectionStatus.connected) {
      _lastError = null;
      _errorController.add(null);
      _startAppPing();
    } else {
      _stopAppPing();
      if (error != null) {
        _lastError = error;
        _errorController.add(error);
      }
    }
  }

  /// Real-Time Telemetry Fix: keeps [latencyStream] alive while the trader
  /// is just watching the market rather than actively trading -- see
  /// [AppConfig.appPingInterval]'s doc comment.
  void _startAppPing() {
    _appPingTimer?.cancel();
    _appPingTimer = Timer.periodic(AppConfig.appPingInterval, (_) {
      _sendSigned('PING', const <String, Object?>{});
    });
  }

  void _stopAppPing() {
    _appPingTimer?.cancel();
    _appPingTimer = null;
  }
}
