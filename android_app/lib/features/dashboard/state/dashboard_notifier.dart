import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/account_info.dart';
import '../../../core/models/alert_fired.dart';
import '../../../core/models/account_snapshot.dart';
import '../../../core/models/auto_strategy_status.dart';
import '../../../core/models/basket_control.dart';
import '../../../core/models/basket_status.dart';
import '../../../core/models/blocked_action.dart';
import '../../../core/models/grid_cycle.dart';
import '../../../core/models/grid_warning.dart';
import '../../../core/models/grid_zone_status.dart';
import '../../../core/models/bridge_inbound_message.dart';
import '../../../core/models/broker_profile.dart';
import '../../../core/models/broker_symbol.dart';
import '../../../core/models/cancel_pending_order.dart';
import '../../../core/models/close_position.dart';
import '../../../core/models/copy_trade.dart';
import '../../../core/models/deploy_strategy_x.dart';
import '../../../core/models/deploy_max_lot_ladder.dart';
import '../../../core/models/max_lot_ladder_status.dart';
import '../../../core/utils/max_lot_ladder_calculator.dart';
import '../../../core/models/deploy_strategy_n_night_scalp.dart';
import '../../../core/models/deploy_strategy_s_swing.dart';
import '../../../core/models/deploy_strategy_z_vwap.dart';
import '../../../core/models/stop_strategy_deploy.dart';
import '../../../core/models/strategy_deploys_status.dart';
import '../../../core/models/emergency_halt.dart';
import '../../../core/models/execute_order.dart';
import '../../../core/models/market_regime.dart';
import '../../../core/notifications/alert_notifier.dart';
import '../../../core/models/message_type.dart';
import '../../../core/models/modify_grid.dart';
import '../../../core/models/modify_pending_order.dart';
import '../../../core/models/profit_cycle.dart';
import '../../../core/models/profit_cycle_ended.dart';
import '../../../core/models/start_profit_cycle.dart';
import '../../../core/models/modify_sl_tp.dart';
import '../../../core/models/tp_ladder.dart';
import '../../../core/models/mtf_structure.dart';
import '../../../core/models/structure_analysis_error.dart';
import '../../../core/models/ea_config.dart';
import '../../../core/models/rescue_ended.dart';
import '../../../core/models/rescue_hedge.dart';
import '../../../core/models/set_ea_config.dart';
import '../../../core/models/rescue_status.dart';
import '../../../core/models/reset_zone.dart';
import '../../../core/models/set_global_breakeven.dart';
import '../../../core/models/set_global_breakeven_trail.dart';
import '../../../core/models/set_grid_run_mode.dart';
import '../../../core/models/set_runner_isolation.dart';
import '../../../core/models/strategy_recommendation.dart';
import '../../../core/models/symbol_exposure.dart';
import '../../../core/models/symbol_info.dart';
import '../../../core/models/tick.dart';
import '../../../core/models/trade_update.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/network/websocket_service.dart';
import '../../../core/security/nonce_generator.dart';
import '../../../core/utils/assistant_context.dart';
import '../../../core/utils/symbol_breakeven_calculator.dart';
import '../../../core/utils/wire_labels.dart';
import '../../../core/models/assistant_proposal.dart';
import '../../assistant/state/assistant_command_parser.dart';
import '../../assistant/state/assistant_proposal_staleness.dart';
import '../../assistant/state/assistant_turn.dart';
import 'copy_batch.dart';
import 'dashboard_state.dart';

/// Bridges the raw WebSocketService streams into UI-friendly, multi-account
/// dashboard state, and exposes the user-driven selections (mode, risk,
/// selected account). The broker profile is auto-detected from ACCOUNT_INFO
/// broadcasts, not user-driven. Every broadcast the bridge relays now
/// carries an `accountId` tag (see BridgeBroadcastMessage) identifying
/// which MT5 terminal it came from -- this notifier fans updates out into
/// [DashboardState.accounts] by that key instead of a single flat snapshot
/// (CLAUDE.md "simultaneous multi-account routing").
class DashboardNotifier extends StateNotifier<DashboardState> {
  DashboardNotifier(this._webSocketService, {NonceGenerator? nonceGenerator, AlertSyncController? alertSync})
      : _nonceGenerator = nonceGenerator ?? NonceGenerator(),
        _alertSync = alertSync,
        super(const DashboardState()) {
    _statusSubscription = _webSocketService.statusStream.listen((status) {
      // A fresh transition into connected counts as a heartbeat on its own
      // -- otherwise the watchdog below would see a null/stale
      // [_lastTelemetryAt] and immediately flag the brand new connection as
      // stale before the EA's first broadcast has had a chance to arrive.
      if (status == WebSocketConnectionStatus.connected) {
        _lastTelemetryAt = DateTime.now();
        // SUBSCRIBE_SYMBOLS replaces the EA's watch list wholesale -- it has
        // no memory of what this app asked for before a drop, so every
        // reconnect has to re-declare the full set or those symbols simply
        // stop streaming until something re-subscribes them by hand.
        _resendWatchList();
        // Same reasoning for alert rules: the bridge keeps its own copy, but
        // the app may have changed them while disconnected.
        _syncAlertRules();
      } else if (state.isAssistantResponding) {
        // The bridge answers a question on the connection that asked it, so
        // a drop means that answer is never coming -- not even after a
        // reconnect. Resolve the turn (its Retry button appears) rather than
        // leave the Assistant on "Thinking..." with its input disabled.
        _completeLastAssistantTurn(error: 'The connection dropped before the answer arrived.');
      }
      state = state.copyWith(connectionStatus: status, telemetryStale: false);
    });
    _errorSubscription = _webSocketService.errorStream.listen((error) {
      state = state.copyWith(lastConnectionError: error);
    });
    // Guarded: a single malformed or not-yet-understood broadcast (a status
    // or field a newer EA build sends that this app doesn't know) must not
    // take the message stream down with it. Parsing DORMANT used to throw
    // straight through here, dropping the message as an uncaught async
    // error -- the same stance vps_bridge already takes on EA payloads.
    _messageSubscription = _webSocketService.messages.listen((message) {
      try {
        _handleMessage(message);
      } catch (error, stackTrace) {
        debugPrint('DashboardNotifier: dropped an unparseable bridge message: $error\n$stackTrace');
      }
    });
    _latencySubscription = _webSocketService.latencyStream.listen((ms) {
      state = state.copyWith(latencyMs: ms);
    });
    // Error Handling & State Management: no telemetry packet (broadcast,
    // ACK, or error) in [_telemetryStaleAfter] while the socket still
    // reports connected means a half-open connection the transport layer
    // hasn't noticed yet -- see DashboardState.telemetryStale's doc comment.
    _startStaleWatchdog();
  }

  void _startStaleWatchdog() {
    _staleWatchdog?.cancel();
    _staleWatchdog = Timer.periodic(const Duration(seconds: 1), (_) {
      _checkTelemetryStaleness();
      _checkRiskReading();
      _checkAccountStaleness();
      _reportOverdueCopyBatches();
    });
  }

  final WebSocketService _webSocketService;
  final NonceGenerator _nonceGenerator;

  /// Bridge-side alerts: null in contexts that don't wire one up (most
  /// existing tests), in which case no SYNC_ALERT_RULES is ever sent and
  /// ALERT_FIRED/ALERT_RULES_STATE are ignored.
  final AlertSyncController? _alertSync;
  late final StreamSubscription<dynamic> _statusSubscription;
  late final StreamSubscription<dynamic> _errorSubscription;
  late final StreamSubscription<dynamic> _messageSubscription;
  late final StreamSubscription<dynamic> _latencySubscription;
  Timer? _staleWatchdog;

  static const Duration _telemetryStaleAfter = Duration(seconds: 5);
  DateTime? _lastTelemetryAt;

  /// The Automation card's two switches (Global Basket Breakeven,
  /// Auto-Strategy) are written optimistically and reconciled by the EA's
  /// own BASKET_STATUS / AUTO_STRATEGY_STATUS broadcast. That reconciliation
  /// is the whole safety net -- and it cannot arrive when there is no EA.
  ///
  /// A live bridge with no MT5 terminal attached still accepts the signed
  /// frame (so `sendX` returns true and the optimistic write lands), then
  /// answers TERMINAL_NOT_CONNECTED. Without this, the card sat there
  /// reading "Armed" for a command the EA never received -- an autonomous
  /// entry engine claiming to be running when nothing was.
  ///
  /// So each toggle stashes the pre-toggle values here, and the
  /// TERMINAL_NOT_CONNECTED arm in [_handleMessage] puts them back. Cleared
  /// the moment a real EA broadcast reconciles the state, since from then on
  /// the broadcast is the authority and an unrelated later undelivered
  /// command must not roll back a value the EA has since confirmed.
  ({
    String accountId,
    bool autoStrategyActive,
    bool globalBreakevenEnabled,
    bool globalBreakevenTrailEnabled,
    BreakevenTrailCoverage globalBreakevenTrailCoverage,
  })? _automationRevert;

  /// Captures the pre-toggle Automation state for [_automationRevert].
  /// `accountId` is null only when no account has been selected yet, in
  /// which case the optimistic write is skipped too and there is nothing to
  /// revert.
  void _rememberAutomationState(String? accountId) {
    if (accountId == null) {
      _automationRevert = null;
      return;
    }
    final snapshot = state.accounts[accountId] ?? const AccountSnapshot();
    _automationRevert = (
      accountId: accountId,
      autoStrategyActive: snapshot.autoStrategyActive,
      globalBreakevenEnabled: snapshot.globalBreakevenEnabled,
      globalBreakevenTrailEnabled: snapshot.globalBreakevenTrailEnabled,
      globalBreakevenTrailCoverage: snapshot.globalBreakevenTrailCoverage,
    );
  }

  /// After a delivered automation toggle: remembers the pre-toggle state for
  /// [_automationRevert], then applies [update] to the account optimistically.
  void _applyAutomationChange(String? accountId, AccountSnapshot Function(AccountSnapshot) update) {
    _rememberAutomationState(accountId);
    if (accountId != null) _updateAccount(accountId, update);
  }

  /// Ack types that are pure control-plane housekeeping, not something a
  /// trader submitted and is waiting on -- see the `case AckMessage` arm in
  /// [_handleMessage] for why this is an explicit deny-list rather than an
  /// allow-list.
  static const Set<String?> _silentAckTypes = {
    'PING',
    'SUBSCRIBE_SYMBOLS',
    'GET_AVAILABLE_SYMBOLS',
    'GET_REGIME_SNAPSHOT',
    'GET_STRUCTURE_SNAPSHOT',
    'GET_NEWS',
    // Unlike the reads above, this one is relayed to MT5 and so does get a
    // real ACK back. It still isn't order feedback -- it asks the EA to
    // re-measure structure, not to trade -- so it stays silent for exactly
    // the same reason.
    'REQUEST_STRUCTURE_ANALYSIS',
    // The Add account screen reports its own outcome (started, already
    // there) and the account's row shows the progress after that. The ACK
    // itself lands only once the terminal has launched, often well after
    // that screen closed, and its "starting" toast was wrong for an account
    // that was already there.
    'ADD_ACCOUNT',
  };

  void _checkTelemetryStaleness() {
    if (state.connectionStatus != WebSocketConnectionStatus.connected) {
      if (state.telemetryStale) state = state.copyWith(telemetryStale: false);
      return;
    }
    final lastAt = _lastTelemetryAt;
    final stale = lastAt == null || DateTime.now().difference(lastAt) > _telemetryStaleAfter;
    if (stale != state.telemetryStale) state = state.copyWith(telemetryStale: stale);
  }

  /// How long to wait before re-asking for a risk reading the Dashboard
  /// still hasn't received. Deliberately slow: this is background advice
  /// answered by the bridge's own cache, and the Dashboard renders an honest
  /// "--" in the meantime rather than anything misleading.
  static const Duration _riskReadingRetryAfter = Duration(seconds: 15);

  /// When the last GET_REGIME_SNAPSHOT actually went out on the Dashboard's
  /// behalf. Null re-arms the request immediately -- see [selectAccount].
  DateTime? _lastRiskReadingAt;

  /// Keeps [DashboardState.strategyRecommendation] populated for whichever
  /// account is selected, so the Dashboard's drawdown reading fills in on
  /// its own instead of waiting on a visit to the Execution tab.
  ///
  /// Runs off the existing watchdog tick rather than firing once on connect,
  /// because the symbol [refreshRiskReading] needs comes from exposure and
  /// tick data that lands *after* the socket opens -- a single connect-time
  /// attempt would almost always find nothing to ask about. It stops asking
  /// the moment a reading exists, and [refreshRiskReading] returns false
  /// without sending while no symbol is known, so the common cases cost
  /// nothing on the wire.
  void _checkRiskReading() {
    if (state.connectionStatus != WebSocketConnectionStatus.connected) return;
    if (state.strategyRecommendation != null) return;
    final last = _lastRiskReadingAt;
    if (last != null && DateTime.now().difference(last) < _riskReadingRetryAfter) return;
    if (refreshRiskReading()) _lastRiskReadingAt = DateTime.now();
  }

  void setRiskPreset(double percent) => state = state.copyWith(riskPresetPercent: percent);

  void dismissOrderFeedback() => state = state.copyWith(lastOrderFeedback: null);

  /// Switches which account's data the Dashboard/Execution/Positions/
  /// Activity tabs display (Multi-Account Selector, AppBar dropdown).
  void selectAccount(String accountId) {
    if (!state.accounts.containsKey(accountId)) return;
    // An explicit pick always wins over the default for the rest of this
    // session; the default only decides what a fresh launch lands on.
    _userPickedAccount = true;
    _applySelection(accountId);
  }

  /// Drops every account for [login] from the list, called once its terminal
  /// has been deleted (DELETE_TERMINAL): it can never report again, so
  /// leaving the row would only show a permanently "offline" account. If one
  /// of them was selected, moves to another account when there is one.
  void forgetLogin(String login) {
    final gone = [for (final id in state.accounts.keys) if (copyLoginOf(id) == login) id];
    if (gone.isEmpty) return;
    final accounts = Map<String, AccountSnapshot>.from(state.accounts)..removeWhere((id, _) => gone.contains(id));
    for (final id in gone) {
      _lastSeenByAccount.remove(id);
    }
    final selected = state.selectedAccountId;
    final moveTo = (selected != null && gone.contains(selected) && accounts.isNotEmpty) ? accounts.keys.first : null;
    state = state.copyWith(
      accounts: accounts,
      staleAccountIds: {...state.staleAccountIds}..removeAll(gone),
    );
    if (moveTo != null) _applySelection(moveTo);
  }

  /// The persisted default account (see `defaultAccountProvider`), or null.
  String? _defaultAccountId;
  bool _userPickedAccount = false;

  /// Tells the notifier which account is the default. If that account is
  /// already connected and the trader hasn't picked one this session, it is
  /// selected now; otherwise it is selected the moment its first broadcast
  /// arrives (see [_updateAccount]).
  void setDefaultAccount(String? accountId) {
    _defaultAccountId = accountId;
    _preferDefaultAccount();
  }

  void _preferDefaultAccount() {
    final preferred = _defaultAccountId;
    if (preferred == null || _userPickedAccount) return;
    if (state.selectedAccountId == preferred || !state.accounts.containsKey(preferred)) return;
    _applySelection(preferred);
  }

  void _applySelection(String accountId) {
    state = state.copyWith(selectedAccountId: accountId);
    // The newly selected account has its own risk reading, or none at all --
    // clearing this re-arms [_checkRiskReading] on the next tick instead of
    // making the trader wait out the previous account's retry window.
    _lastRiskReadingAt = null;
    // Position symbols are per-account and in that account's own broker
    // spelling, so the outgoing account's are meaningless to the incoming
    // terminal. Dropped rather than translated; the next BASKET_STATUS from
    // the newly selected account repopulates them (see [_syncPositionSymbols]).
    if (_positionSymbols.isNotEmpty) {
      _positionSymbols = {};
      _resendWatchList();
    }
  }

  /// Force-closes any position this EA owns (CLOSE_POSITION isn't
  /// tranche-restricted on the wire; see ClosePositionPayload). Used by
  /// the Positions tab's swipe-to-close for any tranche row. Returns
  /// false without sending if there is no live connection.
  bool closePosition(int ticket) {
    return _sendOrReportDisconnected(
      () => _webSocketService.sendClosePosition(
        ClosePositionPayload(ticket: ticket).toJson(),
        accountId: state.selectedAccountId,
      ),
    );
  }

  /// Alias kept for the Dashboard tab's Recent Activity panel, which only
  /// ever exposes this action for Runner (tranche C) rows at the UI level.
  bool closeRunner(int ticket) => closePosition(ticket);

  /// Toggles the EA's GlobalBreakevenManager. Updates state optimistically;
  /// the next BASKET_STATUS broadcast reconciles it with the EA's actual
  /// state, and an undelivered command rolls it back -- see
  /// [_automationRevert].
  void setGlobalBreakeven(bool enabled) {
    final accountId = state.selectedAccountId;
    final sent = _sendOrReportDisconnected(() => _webSocketService.sendSetGlobalBreakeven(
      SetGlobalBreakevenPayload(enabled: enabled).toJson(),
      accountId: accountId,
    ));
    if (!sent) return;
    _applyAutomationChange(accountId, (s) => s.copyWith(globalBreakevenEnabled: enabled));
  }

  /// Arms/disarms the fee-inclusive trailing stop layered on top of Global
  /// Basket Breakeven. Same optimistic-update-then-reconcile pattern as
  /// [setGlobalBreakeven]: has no visible effect until the base lock is also
  /// on and has actually locked a leg. An EA from 3.90 also persists it and
  /// answers with an EA_CONFIG, which reconciles it even while nothing is
  /// open; every other trail setting is the Settings card's (SET_EA_CONFIG).
  void setGlobalBreakevenTrail(bool enabled, {double? stepPips}) {
    final accountId = state.selectedAccountId;
    final sent = _sendOrReportDisconnected(() => _webSocketService.sendSetGlobalBreakevenTrail(
      SetGlobalBreakevenTrailPayload(enabled: enabled, stepPips: stepPips).toJson(),
      accountId: accountId,
    ));
    if (!sent) return;
    _applyAutomationChange(accountId, (s) => s.copyWith(globalBreakevenTrailEnabled: enabled));
  }

  /// Switches Trail Past Breakeven between trailing every locked leg and only
  /// the oldest half of each pair's. Re-sends the CURRENT `enabled` (the
  /// schema requires it) so changing coverage never arms or disarms the
  /// trail as a side effect; `stepPips` is omitted so the EA keeps its own.
  void setGlobalBreakevenTrailCoverage(BreakevenTrailCoverage coverage) {
    final accountId = state.selectedAccountId;
    final sent = _sendOrReportDisconnected(() => _webSocketService.sendSetGlobalBreakevenTrail(
      SetGlobalBreakevenTrailPayload(enabled: state.globalBreakevenTrailEnabled, coverage: coverage).toJson(),
      accountId: accountId,
    ));
    if (!sent) return;
    _applyAutomationChange(accountId, (s) => s.copyWith(globalBreakevenTrailCoverage: coverage));
  }

  /// Arms/disarms the EA's autonomous entry logic (Dashboard Auto-Strategy
  /// toggle -- Distance-Aware Grid Deployment Guard activation and VWAP Fade
  /// signal evaluation; switching it off also cancels any in-flight
  /// Staggered/TWAP slice queue. See BridgeEA.mq5's
  /// `if(g_AutoStrategyActive)` block in OnTick). Updates state
  /// optimistically; the EA's own AUTO_STRATEGY_STATUS reply reconciles it
  /// and an undelivered command rolls it back, same pattern as
  /// [setGlobalBreakeven]. Turning it off also has the EA instantly clear
  /// any in-flight staggered execution queue (Emergency Cancel).
  bool setAutoStrategy(bool enabled) {
    final accountId = state.selectedAccountId;
    final sent = _sendOrReportDisconnected(() => enabled
        ? _webSocketService.sendEnableAutoStrategy(accountId: accountId)
        : _webSocketService.sendDisableAutoStrategy(accountId: accountId));
    if (!sent) return false;
    _applyAutomationChange(accountId, (s) => s.copyWith(autoStrategyActive: enabled));
    return sent;
  }

  /// Skips the reconnect backoff and retries the WSS connection right away.
  /// Plain passthrough -- [WebSocketService.reconnectNow] already no-ops
  /// while an attempt is in flight, so there is nothing for the notifier to
  /// gate here.
  void reconnectNow() => _webSocketService.reconnectNow();

  /// Forces a fresh WSS connection regardless of the socket's current
  /// (possibly stale) status. Plain passthrough -- see
  /// [WebSocketService.reconnectAfterResume] for why the app-resumed hook
  /// needs this instead of [reconnectNow].
  void reconnectAfterResume() {
    _startStaleWatchdog();
    _webSocketService.reconnectAfterResume();
  }

  /// Closes the socket and pauses the 1s staleness watchdog once the app's
  /// background keep-alive window is over -- see
  /// [WebSocketService.suspendForBackground]. [reconnectAfterResume] undoes
  /// both.
  void suspendForBackground() {
    _staleWatchdog?.cancel();
    _staleWatchdog = null;
    _webSocketService.suspendForBackground();
  }

  /// Sends a Q_ASSISTANT for [question] with a freshly-built, redacted
  /// context snapshot (core/utils/assistant_context.dart) of whatever the
  /// app currently knows about the selected account. Appends a pending
  /// [AssistantTurn] immediately; the ASSISTANT_RESPONSE/ERROR arm of
  /// [_handleMessage] fills it in once the bridge replies.
  ///
  /// Buffered (v1): [isAssistantResponding] is a plain boolean, not a
  /// per-turn progress state, because at most one question is ever in
  /// flight -- the UI disables the send button while true (assistant_tab.dart).
  void askAssistant(String question, {bool proposalsEnabled = false}) {
    // With the settings-changes flag on, a strict local grammar answers short
    // commands ("auto sl 1%") instantly, with no bridge/LLM call. It only ever
    // builds a proposal (data); nothing is sent until the trader applies it.
    if (proposalsEnabled) {
      final now = DateTime.now();
      final parsed = parseSettingsCommand(question, state.eaConfig, accountId: state.selectedAccountId, now: now);
      if (parsed is! ParseNoMatch) {
        final turn = switch (parsed) {
          ParsedProposal(:final proposal, :final replyText) =>
            AssistantTurn(question: question, at: now, answer: replyText, proposals: [proposal]),
          ParsedReply(:final text) => AssistantTurn(question: question, at: now, answer: text),
          ParseNoMatch() => AssistantTurn(question: question, at: now, answer: ''),
        };
        state = state.copyWith(assistantConversation: [...state.assistantConversation, turn]);
        return;
      }
    }
    _pendingAssistantProposalsEnabled = proposalsEnabled;
    _pendingAssistantAccountId = state.selectedAccountId;

    // Captured before the new turn is appended, so it holds only earlier,
    // answered turns (see buildAssistantHistory).
    final history = buildAssistantHistory(state.assistantConversation);
    final turn = AssistantTurn(question: question, at: DateTime.now());
    state = state.copyWith(
      assistantConversation: [...state.assistantConversation, turn],
      isAssistantResponding: true,
    );

    final context = buildAssistantContext(state);
    final sent = _webSocketService.sendAssistantQuestion(
      question,
      context,
      accountId: state.selectedAccountId,
      history: history,
      allowProposals: proposalsEnabled,
    );
    if (!sent) {
      _completeLastAssistantTurn(error: 'Not connected to the bridge');
    }
  }

  /// Fills in whichever [AssistantTurn] is still pending (there is at most
  /// one, since [askAssistant] is the only writer and the UI serializes
  /// questions behind [isAssistantResponding]) and clears the loading flag.
  /// A reply arriving with no pending turn (a stale response after the
  /// conversation was somehow cleared) is dropped rather than guessed onto
  /// the wrong turn.
  void _completeLastAssistantTurn({
    String? answer,
    String? error,
    List<String> toolsUsed = const [],
    List<AssistantProposal> proposals = const [],
  }) {
    final conversation = state.assistantConversation;
    final pendingIndex = conversation.lastIndexWhere((t) => t.isPending);
    if (pendingIndex == -1) return;

    final updated = [...conversation];
    updated[pendingIndex] = conversation[pendingIndex].copyWith(answer: answer, error: error, toolsUsed: toolsUsed, proposals: proposals);
    state = state.copyWith(assistantConversation: updated, isAssistantResponding: false);
  }

  bool _pendingAssistantProposalsEnabled = false;
  String? _pendingAssistantAccountId;

  /// requestId -> proposal id for SET_EA_CONFIG writes awaiting the EA's echo.
  final Map<String, String> _proposalRequests = {};
  final List<Timer> _proposalTimers = [];

  /// Strictly parses the bridge's proposals, bound to the account the question
  /// was asked for. Ignored entirely unless this question opted in; any entry
  /// that fails validation is dropped, never shown.
  List<AssistantProposal> _parseAssistantProposals(Object? raw) {
    if (!_pendingAssistantProposalsEnabled || raw is! List) return const [];
    final now = DateTime.now();
    return [
      for (final item in raw.take(3))
        if (AssistantProposal.fromJson(item, accountId: _pendingAssistantAccountId, now: now) case final p?) p,
    ];
  }

  void _setProposalOutcome(String proposalId, ProposalOutcome outcome) {
    state = state.copyWith(proposalOutcomes: {...state.proposalOutcomes, proposalId: outcome});
  }

  /// The trader dismissed a proposal card.
  void dismissAssistantProposal(AssistantProposal p) =>
      _setProposalOutcome(p.id, const ProposalOutcome(ProposalStatus.dismissed));

  /// Sends a confirmed proposal through the normal signed-command methods.
  /// The card has already collected the confirmation (tick box / typed
  /// DISABLE). Re-checks staleness here so a card left open cannot apply a
  /// change to the wrong account or long after it was suggested. Returns
  /// whether a command was sent.
  bool applyAssistantProposal(AssistantProposal p) {
    final current = state.proposalOutcomes[p.id]?.status;
    if (current == ProposalStatus.applying || current == ProposalStatus.applied || current == ProposalStatus.dismissed) {
      return false;
    }
    final stale = assistantProposalIsStale(
      p,
      selectedAccountId: state.selectedAccountId,
      connected: state.connectionStatus == WebSocketConnectionStatus.connected,
      conversation: state.assistantConversation,
      now: DateTime.now(),
    );
    if (stale) {
      _setProposalOutcome(p.id, const ProposalOutcome(ProposalStatus.stale, 'This suggestion is out of date. Ask again.'));
      return false;
    }
    switch (p.command) {
      case ProposalCommand.setEaConfig:
        final requestId = 'ai-${p.id}';
        final payload = p.toSetEaConfigPayload(requestId);
        if (payload == null || !setEaConfig(payload)) {
          _setProposalOutcome(p.id, const ProposalOutcome(ProposalStatus.failed, 'Not connected to the bridge'));
          return false;
        }
        _proposalRequests[requestId] = p.id;
        _setProposalOutcome(p.id, const ProposalOutcome(ProposalStatus.applying));
        _proposalTimers.add(Timer(const Duration(seconds: 10), () {
          if (_proposalRequests.remove(requestId) != null && mounted) {
            _setProposalOutcome(
              p.id,
              const ProposalOutcome(ProposalStatus.timedOut, "The EA didn't confirm. Check Settings before trying again."),
            );
          }
        }));
        return true;
      case ProposalCommand.setGlobalBreakeven:
        setGlobalBreakeven(p.payload['enabled'] as bool);
      case ProposalCommand.setGlobalBreakevenTrail:
        setGlobalBreakevenTrail(p.payload['enabled'] as bool, stepPips: (p.payload['stepPips'] as num?)?.toDouble());
      case ProposalCommand.enableAutoStrategy:
        setAutoStrategy(true);
      case ProposalCommand.disableAutoStrategy:
        setAutoStrategy(false);
    }
    _setProposalOutcome(p.id, const ProposalOutcome(ProposalStatus.applied, 'Sent'));
    return true;
  }

  /// Settles a pending SET_EA_CONFIG proposal from the EA's echoed requestId.
  void _settleProposalFromEaConfig(EaConfigPayload config) {
    final id = config.requestId == null ? null : _proposalRequests.remove(config.requestId);
    if (id == null) return;
    _setProposalOutcome(
      id,
      ProposalOutcome(ProposalStatus.applied, config.notes.isEmpty ? null : config.notes.join(' ')),
    );
  }

  /// Cancels every pending order this EA owns. Returns false without
  /// sending if there is no live connection.
  bool cancelPendings() =>
      _sendOrReportDisconnected(() => _webSocketService.sendCancelPendings(accountId: state.selectedAccountId));

  /// Cancels ONE resting pending order (CANCEL_PENDING_ORDER). Returns false
  /// without sending if there is no live connection; the order disappears
  /// from the next BASKET_STATUS once the EA has removed it.
  bool cancelPendingOrder(int ticket) => _sendOrReportDisconnected(
        () => _webSocketService.sendCancelPendingOrder(
          CancelPendingOrderPayload(ticket: ticket).toJson(),
          accountId: state.selectedAccountId,
        ),
      );

  /// Edits ONE resting pending order (MODIFY_PENDING_ORDER) -- see
  /// [ModifyPendingOrderPayload] for the null/0 conventions. Returns false
  /// without sending if there is no live connection.
  bool modifyPendingOrder(ModifyPendingOrderPayload payload) => _sendOrReportDisconnected(
        () => _webSocketService.sendModifyPendingOrder(payload.toJson(), accountId: state.selectedAccountId),
      );

  /// Force-closes every open position this EA owns.
  bool closeAllPositions() =>
      _sendOrReportDisconnected(() => _webSocketService.sendCloseAll(accountId: state.selectedAccountId));

  /// CANCEL_PENDINGS + CLOSE_ALL in one call -- the whole-basket kill switch.
  bool nukeAll() => _sendOrReportDisconnected(() => _webSocketService.sendNukeAll(accountId: state.selectedAccountId));

  /// Closes every open position this EA owns and reopens the same volume on
  /// the opposite side, mirroring each one's SL distance onto the new entry.
  bool reverseAllPositions() =>
      _sendOrReportDisconnected(() => _webSocketService.sendReverseAll(accountId: state.selectedAccountId));

  /// Force-locks every currently-winning position to its own fee-inclusive
  /// breakeven right now, bypassing the Global Basket Breakeven money
  /// threshold arming.
  bool panicBreakeven() =>
      _sendOrReportDisconnected(() => _webSocketService.sendPanicBreakeven(accountId: state.selectedAccountId));

  /// Arms/disarms the EA's basket-target auto-flatten rule. Updates state
  /// optimistically -- there is no broadcast that reconciles this back (see
  /// AccountSnapshot.basketTargetEnabled's doc comment).
  bool setBasketTarget({required bool enabled, double? targetMoney}) {
    final accountId = state.selectedAccountId;
    final sent = _sendOrReportDisconnected(
      () => _webSocketService.sendSetBasketTarget(
        SetBasketTargetPayload(enabled: enabled, targetMoney: targetMoney).toJson(),
        accountId: accountId,
      ),
    );
    if (sent && accountId != null) {
      _updateAccount(accountId, (s) => s.copyWith(basketTargetEnabled: enabled, basketTargetMoney: targetMoney));
    }
    return sent;
  }

  /// Arms/disarms the EA's basket equity-trail auto-flatten rule. Same
  /// optimistic-state caveat as [setBasketTarget].
  bool setBasketEquityTrail({required bool enabled, double? trailMoney}) {
    final accountId = state.selectedAccountId;
    final sent = _sendOrReportDisconnected(
      () => _webSocketService.sendSetBasketEquityTrail(
        SetBasketEquityTrailPayload(enabled: enabled, trailMoney: trailMoney).toJson(),
        accountId: accountId,
      ),
    );
    if (sent && accountId != null) {
      _updateAccount(
        accountId,
        (s) => s.copyWith(basketEquityTrailEnabled: enabled, basketEquityTrailMoney: trailMoney),
      );
    }
    return sent;
  }

  /// Arms/disarms Symbol Breakeven Auto-Close for one symbol.
  ///
  /// Deliberately NOT optimistic, unlike [setBasketTarget]/
  /// [setBasketEquityTrail]: this rule's status (armed, live net, live
  /// buffer) is read straight from the EA's own BASKET_STATUS via
  /// [BasketStatusPayload.symbolBreakevenCloseFor] rather than mirrored into
  /// local state here. Those two siblings' own doc comments already flag the
  /// optimistic approach as a known weakness -- a one-shot rule that fires on
  /// its own can leave the switch showing "armed" after it already isn't.
  /// Reading the EA's own broadcast instead means the display can never go
  /// stale that way, at the cost of a brief lag (one BASKET_STATUS interval,
  /// well under a second) before the UI reflects a fresh arm/disarm.
  ///
  /// What IS recorded locally is the request itself, in
  /// [AccountSnapshot.symbolBreakevenIntent]. That does not make the switch
  /// optimistic -- it still reads the EA's broadcast -- it only preserves what
  /// was asked for, so the UI can name a DISAGREEMENT between the two. The EA
  /// keeps its arm list in RAM alone, so an EA restart disarms every symbol
  /// with nothing but an absence to show for it; without this set that is
  /// indistinguishable from never having armed.
  bool setSymbolBreakevenClose({
    required String symbol,
    required bool enabled,
    double? flatFloor,
    double? spreadMult,
    double? pctOfPrice,
    double? targetProfitMoney,
  }) {
    final accountId = state.selectedAccountId;
    final sent = _sendOrReportDisconnected(
      () => _webSocketService.sendSetSymbolBreakevenClose(
        SetSymbolBreakevenClosePayload(
          symbol: symbol,
          enabled: enabled,
          flatFloor: flatFloor,
          spreadMult: spreadMult,
          pctOfPrice: pctOfPrice,
          targetProfitMoney: targetProfitMoney,
        ).toJson(),
        accountId: accountId,
      ),
    );
    if (sent && accountId != null) {
      _updateAccount(accountId, (s) {
        final intent = Set<String>.of(s.symbolBreakevenIntent);
        if (enabled) {
          intent.add(symbol);
        } else {
          intent.remove(symbol);
        }
        return s.copyWith(symbolBreakevenIntent: intent);
      });
    }
    return sent;
  }

  /// Arms/disarms Symbol Breakeven SL-Lock for one symbol.
  ///
  /// Same "not optimistic, record the intent" shape as
  /// [setSymbolBreakevenClose] -- see that method's doc comment -- but
  /// tracked in its OWN [AccountSnapshot.symbolBreakevenLockIntent] set so
  /// arming/disarming one rule can never be misread as a disagreement on the
  /// other.
  bool setSymbolBreakevenLock({
    required String symbol,
    required bool enabled,
    double? thresholdMoney,
  }) {
    final accountId = state.selectedAccountId;
    final sent = _sendOrReportDisconnected(
      () => _webSocketService.sendSetSymbolBreakevenLock(
        SetSymbolBreakevenLockPayload(
          symbol: symbol,
          enabled: enabled,
          thresholdMoney: thresholdMoney,
        ).toJson(),
        accountId: accountId,
      ),
    );
    if (sent && accountId != null) {
      _updateAccount(accountId, (s) {
        final intent = Set<String>.of(s.symbolBreakevenLockIntent);
        if (enabled) {
          intent.add(symbol);
        } else {
          intent.remove(symbol);
        }
        return s.copyWith(symbolBreakevenLockIntent: intent);
      });
    }
    return sent;
  }

  /// One-shot: partially closes [percent] of every open position's volume.
  bool scaleOut(double percent) => _sendOrReportDisconnected(
        () => _webSocketService.sendScaleOut(ScaleOutPayload(percent: percent).toJson(), accountId: state.selectedAccountId),
      );

  /// One-shot: partially closes [percent] of ONE position's volume.
  ///
  /// Works on a position the EA owns, and on a hand-opened one that a rescue
  /// has adopted. On a netting account this is the only honest way to reduce
  /// a position, since a hedge cannot be opened there at all.
  bool reducePosition({required int ticket, required double percent}) => _sendOrReportDisconnected(
        () => _webSocketService.sendReducePosition(
          ReducePositionPayload(ticket: ticket, percent: percent).toJson(),
          accountId: state.selectedAccountId,
        ),
      );

  /// One-shot: fully closes exactly [tickets] -- the per-pair "Close Top /
  /// Bottom N" control. The caller has already ranked and shown these legs;
  /// the EA closes them as named and never re-ranks.
  bool closePositions(List<int> tickets, {String? reason}) => _sendOrReportDisconnected(
        () => _webSocketService.sendClosePositions(
          ClosePositionsPayload(tickets: tickets, reason: reason).toJson(),
          accountId: state.selectedAccountId,
        ),
      );

  /// Arms a Rescue Hedge on [ticket]: adopt the position, open an
  /// opposite-side hedge against it, and work that hedge toward
  /// [netTargetMoney].
  ///
  /// The EA re-checks the hedging-account requirement itself and answers
  /// RESCUE_REJECTED if it fails, so a stale local [DashboardState.canHedge]
  /// can never fire a command that would do something other than hedge.
  /// [deleverage] is the one argument here that closes part of the trader's
  /// own position rather than only opening a hedge against it, so it is
  /// never defaulted on: omitted means "use whatever the EA is configured
  /// for", and the EA ships that off.
  bool armRescue({
    required int ticket,
    double? hedgeRatio,
    double? hedgeSlDistance,
    double? harvestMoney,
    double? harvestGiveBackPct,
    bool? deleverage,
    double? deleverageReinvestPct,
    double? netTargetMoney,
    double? abortLossMoney,
    int? maxCycles,
  }) =>
      _sendOrReportDisconnected(
        () => _webSocketService.sendRescueHedge(
          RescueHedgePayload(
            mode: RescueMode.arm,
            ticket: ticket,
            hedgeRatio: hedgeRatio,
            hedgeSlDistance: hedgeSlDistance,
            harvestMoney: harvestMoney,
            harvestGiveBackPct: harvestGiveBackPct,
            deleverage: deleverage,
            deleverageReinvestPct: deleverageReinvestPct,
            netTargetMoney: netTargetMoney,
            abortLossMoney: abortLossMoney,
            maxCycles: maxCycles,
          ).toJson(),
          accountId: state.selectedAccountId,
        ),
      );

  /// Arms a Rescue Hedge on every ticket in [tickets] at once -- the "Hedge
  /// All" bulk action. There is no bulk wire command: this sends one
  /// ordinary ARM per ticket via [armRescue], so each rescue it starts is
  /// independent, gets its own slot, and can be stopped individually. All
  /// tuning fields are omitted (as with a single [armRescue] call), so the
  /// EA applies its own configured defaults to every one of them.
  ///
  /// Returns how many ARM commands were actually sent -- fewer than
  /// `tickets.length` only if the connection drops partway through.
  int armAllRescues({required List<int> tickets}) {
    var sent = 0;
    for (final ticket in tickets) {
      if (armRescue(ticket: ticket)) sent++;
    }
    return sent;
  }

  /// Ends a running rescue. [mode] picks which of the three endings --
  /// leave everything open, close just the hedge, or close both sides --
  /// because they differ enough that guessing would be guessing with the
  /// trader's money.
  bool endRescue({required int ticket, required RescueMode mode}) => _sendOrReportDisconnected(
        () => _webSocketService.sendRescueHedge(
          RescueHedgePayload(mode: mode, ticket: ticket).toJson(),
          accountId: state.selectedAccountId,
        ),
      );

  /// Starts a Profit Cycle on one losing position: a scalp ladder alongside
  /// it, spending most of each banked scalp partially closing it.
  ///
  /// Every tuning field is optional; omitting one takes the EA's own
  /// configured default, and the EA re-clamps whatever does arrive. As with
  /// [armRescue], the EA re-checks the hedging-account requirement and the
  /// rescue-conflict rule itself and answers PROFIT_CYCLE_REJECTED if either
  /// fails, so a stale local gate can never start something unintended.
  bool startProfitCycle({
    required int ticket,
    String? symbol,
    double? reinvestmentRatio,
    double? scalpVolume,
    double? maxScalpLossMoney,
  }) =>
      _sendOrReportDisconnected(
        () => _webSocketService.sendStartProfitCycle(
          StartProfitCyclePayload(
            targetTicket: ticket,
            symbol: symbol,
            reinvestmentRatio: reinvestmentRatio,
            scalpVolume: scalpVolume,
            maxScalpLossMoney: maxScalpLossMoney,
          ).toJson(),
          accountId: state.selectedAccountId,
        ),
      );

  /// Stops a running Profit Cycle.
  ///
  /// Closes the cycle's scalp legs only. The target position stays open at
  /// whatever size the shaves brought it down to -- stopping an
  /// amortization is not a request to realize what is left of the loss, and
  /// the wire has no field that could ask for that.
  bool stopProfitCycle({required int ticket}) => _sendOrReportDisconnected(
        () => _webSocketService.sendStopProfitCycle(
          StopProfitCyclePayload(targetTicket: ticket).toJson(),
          accountId: state.selectedAccountId,
        ),
      );

  /// Applies a runtime override of the EA's Rescue Hedge tuning.
  ///
  /// Deliberately does NOT update local state: the EA answers with an
  /// EA_CONFIG echoing this payload's requestId, and that confirmation is
  /// what the UI settles on. Writing the requested value into state on send
  /// would show a tuning the EA may have clamped, refused, or never received.
  bool setEaConfig(SetEaConfigPayload payload) => _sendOrReportDisconnected(
        () => _webSocketService.sendSetEaConfig(payload.toJson(), accountId: state.selectedAccountId),
      );

  /// Arms/disarms the EA's per-position max-age auto-close rule.
  bool setTimeExitRule({required bool enabled, int? maxMinutesOpen}) {
    final accountId = state.selectedAccountId;
    final sent = _sendOrReportDisconnected(
      () => _webSocketService.sendSetTimeExitRule(
        SetTimeExitRulePayload(enabled: enabled, maxMinutesOpen: maxMinutesOpen).toJson(),
        accountId: accountId,
      ),
    );
    if (sent && accountId != null) {
      _updateAccount(accountId, (s) => s.copyWith(timeExitEnabled: enabled, timeExitMaxMinutes: maxMinutesOpen));
    }
    return sent;
  }

  /// Modifies SL/TP for a single ticket, a whole grid/tranche group
  /// ([ModifySlTpPayload.orderId]), or every position on the active account
  /// ([ModifySlTpPayload.slPips]/[ModifySlTpPayload.tpPips]). Always scoped
  /// to [state.selectedAccountId] -- deliberately never offered as a
  /// broadcast to every connected account.
  bool modifySlTp(ModifySlTpPayload payload) => _sendOrReportDisconnected(
        () => _webSocketService.sendModifySlTp(payload.toJson(), accountId: state.selectedAccountId),
      );

  /// Arms (or, with an empty [TpLadderPayload.levels], clears) a Take-Profit
  /// Ladder for one hand-opened side. Always scoped to
  /// [state.selectedAccountId], same stance as [modifySlTp]. Optimistic-state
  /// caveat applies exactly as it does for [setRunnerIsolation]/
  /// [setSymbolBreakevenClose] -- the armed truth is whatever the next
  /// BASKET_STATUS's `tpLadders` reports, not this call succeeding.
  bool setTpLadder(TpLadderPayload payload) => _sendOrReportDisconnected(
        () => _webSocketService.sendSetTpLadder(payload.toJson(), accountId: state.selectedAccountId),
      );

  /// Arms/disarms the EA's Runner Isolation standing rule for one grid
  /// deploy ([orderId]) on the active account -- never account-wide, never
  /// broadcast. Same optimistic-state caveat as [setBasketTarget], plus
  /// the EA auto-disarms on its own once the grid has no open legs left
  /// (see [AccountSnapshot.runnerIsolationOrderIds]).
  bool setRunnerIsolation({required String orderId, required bool enabled}) {
    final accountId = state.selectedAccountId;
    final sent = _sendOrReportDisconnected(
      () => _webSocketService.sendSetRunnerIsolation(
        SetRunnerIsolationPayload(enabled: enabled, orderId: orderId).toJson(),
        accountId: accountId,
      ),
    );
    if (sent && accountId != null) {
      _updateAccount(accountId, (s) {
        final ids = Set<String>.of(s.runnerIsolationOrderIds);
        if (enabled) {
          ids.add(orderId);
        } else {
          ids.remove(orderId);
        }
        return s.copyWith(runnerIsolationOrderIds: ids);
      });
    }
    return sent;
  }

  /// "Let it run" for one grid deploy ([orderId]) on the active account --
  /// never account-wide, never broadcast.
  ///
  /// [letItRun] true suspends that grid's give-back lock, so the cycle runs
  /// on to its profit target or the outer SL instead of banking a percentage
  /// off the peak. [trailingStop] arms or disarms the EA's Chandelier ATR
  /// trail, which gives the open legs a stop that only ever tightens.
  ///
  /// The two are INDEPENDENT, and both are carried on every call because
  /// SET_GRID_RUN_MODE always sets both. "Let it run" used to pass its own
  /// value through as `trailingStop`, so switching it on armed the trail as a
  /// silent side effect -- a trader could then neither tell which of the two
  /// was moving their stops nor turn the trail off. Callers pass the grid's
  /// CURRENT trail state when changing only the give-back flag, and vice
  /// versa.
  ///
  /// Disarming the trail leaves every open leg on exactly the stop it already
  /// has (the EA's DisarmTrailingForDeploy never rewrites one) -- it only
  /// stops being tightened further.
  ///
  /// Same optimistic-state caveat as [setRunnerIsolation]: nothing reports
  /// either flag back, so [AccountSnapshot.letItRunOrderIds] and
  /// [AccountSnapshot.trailingOrderIds] are what this app last asked for, not
  /// what the EA confirmed.
  bool setGridRunMode({required String orderId, required bool letItRun, required bool trailingStop}) {
    final accountId = state.selectedAccountId;
    final sent = _sendOrReportDisconnected(
      () => _webSocketService.sendSetGridRunMode(
        SetGridRunModePayload(
          orderId: orderId,
          giveBackEnabled: !letItRun,
          trailingStop: trailingStop,
        ).toJson(),
        accountId: accountId,
      ),
    );
    if (sent && accountId != null) {
      _updateAccount(accountId, (s) {
        final letItRunIds = Set<String>.of(s.letItRunOrderIds);
        if (letItRun) {
          letItRunIds.add(orderId);
        } else {
          letItRunIds.remove(orderId);
        }
        final trailingIds = Set<String>.of(s.trailingOrderIds);
        if (trailingStop) {
          trailingIds.add(orderId);
        } else {
          trailingIds.remove(orderId);
        }
        return s.copyWith(letItRunOrderIds: letItRunIds, trailingOrderIds: trailingIds);
      });
    }
    return sent;
  }

  /// Records that a grid was deployed with its Chandelier trail already
  /// armed, so the grid card's Trailing stop switch shows ON for a trail the
  /// deploy form turned on rather than only for one switched on afterwards.
  ///
  /// Separate from [setGridRunMode] because deploying does not send
  /// SET_GRID_RUN_MODE at all -- `trailingStop` rides on the deploy payload.
  void noteGridTrailArmedOnDeploy(String orderId, {String? accountId}) {
    accountId ??= state.selectedAccountId;
    if (accountId == null || orderId.isEmpty) return;
    _updateAccount(accountId, (s) {
      final ids = Set<String>.of(s.trailingOrderIds);
      ids.add(orderId);
      return s.copyWith(trailingOrderIds: ids);
    });
  }

  /// Manually clears the EA's Zone Exhaustion Guard state for one grid
  /// deploy ([ResetZonePayload.orderId]) -- one level if
  /// [ResetZonePayload.level] is set, every currently-exhausted level in
  /// the grid otherwise. Always scoped to [state.selectedAccountId], never
  /// account-wide or broadcast, same as [modifySlTp]/[setRunnerIsolation].
  /// Fire-and-forget: unlike Runner Isolation there's no local exhaustion
  /// state to reconcile here, since the app never learns which levels are
  /// exhausted in the first place.
  bool resetZone(ResetZonePayload payload) => _sendOrReportDisconnected(
        () => _webSocketService.sendResetZone(payload.toJson(), accountId: state.selectedAccountId),
      );

  /// Edits a live Strategy X grid in place: its shared outer stop, its TP
  /// buckets, and/or the size of individual resting legs. Always scoped to
  /// [state.selectedAccountId], never account-wide or broadcast, same as
  /// [setRunnerIsolation]/[setGridRunMode].
  ///
  /// No optimistic state, deliberately -- unlike the Runner Isolation and
  /// "Let it run" switches, which the EA never broadcasts back, every field
  /// this changes is reported on the next BASKET_STATUS (within a second).
  /// Showing a new stop before the EA confirmed it would be showing a stop
  /// that may have been refused by the bridge's risk guard or by the broker.
  bool modifyGrid(ModifyGridPayload payload) => _sendOrReportDisconnected(
        () => _webSocketService.sendModifyGrid(payload.toJson(), accountId: state.selectedAccountId),
      );

  /// Unlatches the EA's equity kill-switch after a MAX_DRAWDOWN Safety
  /// Lockout, re-enabling trading on [state.selectedAccountId] only.
  ///
  /// Deliberately does *not* touch [AccountSnapshot.emergencyHalt] here.
  /// Unlike the optimistic Target/Trail/Runner-Isolation switches, clearing
  /// this one early would hide the lockout banner while the EA -- if it
  /// never got the command -- carries on rejecting every order, leaving no
  /// visible reason why. The banner clears only when the EA's own
  /// SAFETY_LOCKOUT_CLEARED broadcast arrives (see [_handleMessage]).
  /// Recent grid deploys keyed by deployId, so a rejection tagged with that
  /// id can be resubmitted verbatim with an override. Bounded -- a rejection
  /// arrives within moments of the send, so there is no reason to hold more
  /// than the last handful.
  final Map<String, DeployStrategyXPayload> _recentGridDeploys = {};
  static const int _maxRememberedDeploys = 10;

  /// Which account each recent grid deploy was sent to. A copy trade sends
  /// one deploy per account, and a rejection of one of them has to be filed
  /// under THAT account (where Trade Anyway will resend it), not whichever
  /// account happens to be selected.
  final Map<String, String> _deployAccount = {};

  /// Recent manual orders keyed by orderId, so a SLIPPAGE_EXCEEDED rejection
  /// can be resent with an override. Bounded like [_recentGridDeploys].
  final Map<String, ExecuteOrderPayload> _recentOrders = {};

  /// Every leg of every in-flight copy batch, orderId -> batch id, so an
  /// ACK/ERROR/TRADE_UPDATE naming a leg updates its batch.
  final Map<String, String> _copyLegIndex = {};
  static const int _maxCopyBatches = 5;

  /// A batch that has not heard back from every leg by then is reported
  /// with what is known (an older bridge doesn't tag ACKs with the leg's id).
  static const Duration _copyBatchReportAfter = Duration(seconds: 8);

  /// When each account last sent anything. An account is stale -- offline,
  /// most likely -- once this is older than [_accountStaleAfter]; the EA
  /// sends ACCOUNT_INFO every second while it is alive.
  final Map<String, DateTime> _lastSeenByAccount = {};
  static const Duration _accountStaleAfter = Duration(seconds: 12);

  /// Re-sends a rejected grid deploy with `overrideGuard` set to the guard
  /// that blocked it ("Trade Anyway"). Scoped by name: the bridge honours it
  /// only for that one guard, and only if it is on the bridge's own
  /// allow-list, so every other guard still runs.
  bool retryWithOverride(BlockedAction blocked) {
    final order = blocked.orderPayload;
    if (order != null && blocked.overridable) return retryOrderWithOverride(blocked) != null;
    final payload = blocked.gridPayload;
    if (payload == null || !blocked.overridable) return false;
    final sent = _sendOrReportDisconnected(
      () => _webSocketService.sendDeployStrategyX(
        payload.withOverrideGuard(blocked.code).toJson(),
        accountId: state.selectedAccountId,
      ),
    );
    if (sent) dismissBlockedAction(blocked);
    return sent;
  }

  /// Resends a manual order the bridge refused with `overrideGuard` naming
  /// that guard, at the CURRENT ask/bid (a retry on the old quote would just
  /// be stale again). Returns the new orderId to track, or null if nothing
  /// was sent.
  String? retryOrderWithOverride(BlockedAction blocked) {
    final order = blocked.orderPayload;
    if (order == null || !blocked.overridable) return null;
    final tick = state.tickForSymbol(order.symbol);
    final orderId = _nonceGenerator.generate();
    final payload = order.retryWithOverride(
      orderId: orderId,
      price: tick == null ? null : (order.side == OrderSide.buy ? tick.ask : tick.bid),
      guard: blocked.code,
    );
    final accountId = _deployAccount[blocked.deployId] ?? state.selectedAccountId;
    final sent = _sendOrReportDisconnected(() => _webSocketService.sendExecuteOrder(payload.toJson(), accountId: accountId));
    if (!sent) return null;
    _recentOrders[orderId] = payload;
    if (accountId != null) _deployAccount[orderId] = accountId;
    dismissBlockedAction(blocked);
    return orderId;
  }

  /// "Trade Anyway" for a grid the EA already parked as Dormant/Pending:
  /// places every leg now instead of waiting for price to reach the range
  /// and the trend to cool. The card clears when the resulting fills arrive,
  /// not optimistically -- an EA that never got the command leaves the
  /// pending entry visible.
  bool activateDormantGrid(String deployId) => _sendOrReportDisconnected(
        () => _webSocketService.sendActivateDormantGrid({'orderId': deployId}, accountId: state.selectedAccountId),
      );

  void dismissBlockedAction(BlockedAction blocked) {
    final id = state.selectedAccountId;
    if (id == null) return;
    _updateAccount(id, (s) => s.copyWith(blockedActions: s.blockedActions.where((b) => b != blocked).toList()));
  }

  void dismissPendingDeploy(String deployId) {
    final id = state.selectedAccountId;
    if (id == null) return;
    _updateAccount(id, (s) => s.copyWith(pendingDeploys: {...s.pendingDeploys}..remove(deployId)));
  }

  bool resetSafetyLockout() => _sendOrReportDisconnected(
        () => _webSocketService.sendResetSafetyLockout(accountId: state.selectedAccountId),
      );

  /// Clears the bridge's rolling 24h realized-loss ledger for the selected
  /// account so a DAILY_LOSS_LIMIT_EXCEEDED block lifts immediately instead
  /// of waiting out the 24h window. Bridge-answered (plain ACK, see
  /// websocket_service.dart's sendResetDailyLossLimit) -- there is no EA
  /// broadcast to wait for, unlike [resetSafetyLockout].
  bool resetDailyLossLimit() => _sendOrReportDisconnected(
        () => _webSocketService.sendResetDailyLossLimit(accountId: state.selectedAccountId),
      );

  /// Writes the bridge's control file with a restart command -- the
  /// app-facing twin of the EA panel's own "Restart Bridge" button.
  /// Disconnects every account this bridge serves, not just the selected
  /// one, momentarily; every device reconnects on its own once the new
  /// process is listening. No optimistic state change here: the socket
  /// drop and reconnect IS the confirmation, the same way the EA panel's
  /// own status label settles on "RUNNING" again after a restart.
  bool restartBridge() => _sendOrReportDisconnected(() => _webSocketService.sendRestartBridge());

  bool _sendOrReportDisconnected(bool Function() send) {
    final sent = send();
    if (!sent) {
      state = state.copyWith(
        lastOrderFeedback: const OrderFeedback(success: false, message: 'Not connected to the bridge'),
      );
    }
    return sent;
  }

  /// Signs and sends an EXECUTE_ORDER envelope to the selected account and,
  /// when [copy] carries any sendable legs, one more to each copy target --
  /// each with its own orderId and its own lot size (planned by
  /// core/models/copy_trade.dart's buildCopyLegs). `volume` is a LITERAL lot
  /// size on every EA, which is exactly why copies are sized here per
  /// account rather than broadcast: one identical payload would land the
  /// source account's lots everywhere. Each leg is routed by accountId, so
  /// every bridge pre-trade guard runs against that leg's own account.
  /// Returns the generated orderId so the
  /// caller can correlate it against later ACK/ERROR/TRADE_UPDATE
  /// messages, or null if there is no live connection.
  String? submitOrder({
    required String symbol,
    required OrderSide side,
    required double volume,
    required double stopLoss,
    double? takeProfit,
    String? comment,
    double? price,
    CopyPlan? copy,
  }) {
    final orderId = _nonceGenerator.generate();
    final payload = ExecuteOrderPayload(
      orderId: orderId,
      symbol: symbol,
      side: side,
      volume: volume,
      stopLoss: stopLoss,
      takeProfit: takeProfit,
      comment: comment,
      price: price,
    );
    final sourceAccountId = state.selectedAccountId;
    final sent = _sendOrReportDisconnected(() => _webSocketService.sendExecuteOrder(payload.toJson(), accountId: sourceAccountId));
    if (!sent) return null;
    _recentOrders[orderId] = payload;
    if (sourceAccountId != null) _deployAccount[orderId] = sourceAccountId;
    while (_recentOrders.length > _maxRememberedDeploys) {
      final oldest = _recentOrders.keys.first;
      _recentOrders.remove(oldest);
      _deployAccount.remove(oldest);
    }
    if (copy != null && copy.legs.isNotEmpty) {
      _startCopyBatch(
        title: '${side.wireValue} $symbol',
        source: _sourceLeg(sourceAccountId, orderId, '${volume.toStringAsFixed(2)} lots'),
        copy: copy,
        send: (leg, legId) => _webSocketService.sendExecuteOrder(
          ExecuteOrderPayload(
            orderId: legId,
            symbol: symbol,
            side: side,
            volume: leg.volume!,
            stopLoss: stopLoss,
            takeProfit: takeProfit,
            comment: comment,
            price: price,
            // Re-anchoring needs the source price as its reference; the
            // planner only asks for it when one was available.
            reanchorStops: leg.reanchorStops && price != null,
          ).toJson(),
          accountId: leg.accountId,
        ),
        sizeOf: (leg) => '${leg.volume!.toStringAsFixed(2)} lots',
      );
    }
    return orderId;
  }

  /// Signs and sends a DEPLOY_MAX_LOT_LADDER for [plan] to the selected
  /// account only -- never copied, since the plan was sized from this
  /// account's balance, margin and quote. Returns the ladderId, or null when
  /// there is no live connection.
  String? deployMaxLotLadder({
    required String symbol,
    required OrderSide direction,
    required double slPrice,
    required MaxLotRisk risk,
    required MaxLotLadderPlan plan,
  }) {
    final ladderId = _nonceGenerator.generate();
    final payload = DeployMaxLotLadderPayload(
      ladderId: ladderId,
      symbol: symbol,
      direction: direction,
      slPrice: slPrice,
      risk: risk,
      lotPerLevel: plan.lotPerLevel,
      levels: plan.levels,
      refPrice: plan.entry,
    );
    final sent = _sendOrReportDisconnected(() => _webSocketService.sendDeployMaxLotLadder(payload.toJson(), accountId: state.selectedAccountId));
    if (!sent) return null;
    return ladderId;
  }

  /// Signs and sends a DEPLOY_STRATEGY_X envelope to the selected account,
  /// plus one per sendable leg of [copy] (each EA sizes its grid from its own
  /// balance, so a copy only scales the Risk %). Returns the generated deployId so the caller can
  /// correlate it against later ACK/ERROR/TRADE_UPDATE messages, or null
  /// if there is no live connection.
  String? deployStrategyXGrid({
    required String symbol,
    required OrderSide direction,
    required double rangeStart,
    required double rangeEnd,
    required int gridLevels,
    required double outerSL,
    required double totalRiskPercent,
    double? tp1,
    double? tp2,
    double? tp3,
    double? gridTpPercent,
    double? gridTrailArmPercent,
    double? gridTrailGiveBackPercent,
    int? gridCycles,
    bool? autoRecenter,
    bool trailingStop = false,
    List<double>? lotWeights,
    double? lotPerLevel,
    int? tpParts,
    GridRiskTier? riskTier,
    CopyPlan? copy,
  }) {
    final deployId = _nonceGenerator.generate();
    final payload = DeployStrategyXPayload(
      deployId: deployId,
      symbol: symbol,
      direction: direction,
      rangeStart: rangeStart,
      rangeEnd: rangeEnd,
      gridLevels: gridLevels,
      outerSL: outerSL,
      totalRiskPercent: totalRiskPercent,
      tp1: tp1,
      tp2: tp2,
      tp3: tp3,
      trailingStop: trailingStop,
      gridTpPercent: gridTpPercent,
      gridTrailArmPercent: gridTrailArmPercent,
      gridTrailGiveBackPercent: gridTrailGiveBackPercent,
      gridCycles: gridCycles,
      autoRecenter: autoRecenter,
      lotWeights: lotWeights,
      lotPerLevel: lotPerLevel,
      tpParts: tpParts,
      riskTier: riskTier,
    );
    final sourceAccountId = state.selectedAccountId;
    _rememberGridDeploy(deployId, payload, sourceAccountId);
    final sent = _sendOrReportDisconnected(() => _webSocketService.sendDeployStrategyX(payload.toJson(), accountId: sourceAccountId));
    if (!sent) return null;
    // A trail armed by the deploy payload is armed just as much as one armed
    // by the grid card's switch -- record it either way, or the card would
    // show "off" for a grid that is in fact being trailed.
    if (trailingStop) noteGridTrailArmedOnDeploy(deployId);
    // A fixed-lot grid's order count was sized from this account's own
    // balance, margin and stop-out, so it is never fanned out to others.
    if (copy != null && copy.legs.isNotEmpty && lotPerLevel == null) {
      _startCopyBatch(
        title: 'Grid ${direction.wireValue} $symbol',
        source: _sourceLeg(sourceAccountId, deployId, '${totalRiskPercent.toStringAsFixed(2)}% risk'),
        copy: copy,
        send: (leg, legId) {
          final legPayload = payload.forCopyLeg(deployId: legId, totalRiskPercent: leg.riskPercent!);
          _rememberGridDeploy(legId, legPayload, leg.accountId);
          final legSent = _webSocketService.sendDeployStrategyX(legPayload.toJson(), accountId: leg.accountId);
          if (legSent && trailingStop) noteGridTrailArmedOnDeploy(legId, accountId: leg.accountId);
          return legSent;
        },
        sizeOf: (leg) => '${leg.riskPercent!.toStringAsFixed(2)}% risk',
      );
    }
    return deployId;
  }

  void _rememberGridDeploy(String deployId, DeployStrategyXPayload payload, String? accountId) {
    _recentGridDeploys[deployId] = payload;
    if (accountId != null) _deployAccount[deployId] = accountId;
    while (_recentGridDeploys.length > _maxRememberedDeploys) {
      final oldest = _recentGridDeploys.keys.first;
      _recentGridDeploys.remove(oldest);
      _deployAccount.remove(oldest);
    }
  }

  /// Signs and sends a DEPLOY_STRATEGY_Z_VWAP envelope (Strategy Z VWAP
  /// scalp deploy) to the selected account, plus one per sendable leg of
  /// [copy], same as [deployStrategyXGrid]. Returns the generated deployId,
  /// or null if there is no live connection.
  String? deployStrategyZVwap({
    required String symbol,
    required double totalRiskPercent,
    double? atrMultiplier,
    int? timeExitCandles,
    CopyPlan? copy,
  }) {
    final deployId = _nonceGenerator.generate();
    final payload = DeployStrategyZVwapPayload(
      deployId: deployId,
      symbol: symbol,
      totalRiskPercent: totalRiskPercent,
      atrMultiplier: atrMultiplier,
      timeExitCandles: timeExitCandles,
    );
    final sourceAccountId = state.selectedAccountId;
    final sent = _sendOrReportDisconnected(() => _webSocketService.sendDeployStrategyZVwap(payload.toJson(), accountId: sourceAccountId));
    if (!sent) return null;
    if (copy != null && copy.legs.isNotEmpty) {
      _startCopyBatch(
        title: 'VWAP Fade $symbol',
        source: _sourceLeg(sourceAccountId, deployId, '${totalRiskPercent.toStringAsFixed(2)}% risk'),
        copy: copy,
        send: (leg, legId) => _webSocketService.sendDeployStrategyZVwap(
          DeployStrategyZVwapPayload(
            deployId: legId,
            symbol: symbol,
            totalRiskPercent: leg.riskPercent!,
            atrMultiplier: atrMultiplier,
            timeExitCandles: timeExitCandles,
          ).toJson(),
          accountId: leg.accountId,
        ),
        sizeOf: (leg) => '${leg.riskPercent!.toStringAsFixed(2)}% risk',
      );
    }
    return deployId;
  }

  /// Signs and sends a DEPLOY_STRATEGY_N_NIGHT_SCALP envelope to the
  /// selected account. Returns the generated deployId, or null if there is
  /// no live connection. No copy-trade legs: a standing deploy lives on one
  /// terminal and is stopped there by its own deployId.
  String? deployStrategyNNightScalp({
    required String symbol,
    required double totalRiskPercent,
    String? timeframe,
    int? sessionStartHourGmt,
    int? sessionEndHourGmt,
    double? maxSpreadPips,
    double? takeProfitPips,
    double? stopLossAtrMult,
    int? maxTradesPerSession,
    double? adxMax,
  }) {
    final deployId = _nonceGenerator.generate();
    final payload = DeployStrategyNNightScalpPayload(
      deployId: deployId,
      symbol: symbol,
      totalRiskPercent: totalRiskPercent,
      timeframe: timeframe,
      sessionStartHourGmt: sessionStartHourGmt,
      sessionEndHourGmt: sessionEndHourGmt,
      maxSpreadPips: maxSpreadPips,
      takeProfitPips: takeProfitPips,
      stopLossAtrMult: stopLossAtrMult,
      maxTradesPerSession: maxTradesPerSession,
      adxMax: adxMax,
    );
    final sent = _webSocketService.sendDeployStrategyNNightScalp(payload.toJson(), accountId: state.selectedAccountId);
    return _standingDeploySent(sent, deployId);
  }

  /// Signs and sends a DEPLOY_STRATEGY_S_SWING envelope to the selected
  /// account. Returns the generated deployId, or null if not connected.
  String? deployStrategySSwing({
    required String symbol,
    required double totalRiskPercent,
    double? rewardRiskRatio,
    double? atrSlMultiplier,
    double? adxMin,
    int? maxHoldDays,
  }) {
    final deployId = _nonceGenerator.generate();
    final payload = DeployStrategySSwingPayload(
      deployId: deployId,
      symbol: symbol,
      totalRiskPercent: totalRiskPercent,
      rewardRiskRatio: rewardRiskRatio,
      atrSlMultiplier: atrSlMultiplier,
      adxMin: adxMin,
      maxHoldDays: maxHoldDays,
    );
    final sent = _webSocketService.sendDeployStrategySSwing(payload.toJson(), accountId: state.selectedAccountId);
    return _standingDeploySent(sent, deployId);
  }

  /// Ends a standing Strategy N/S deploy on the selected account. The card
  /// only drops it once the EA's next STRATEGY_DEPLOYS_STATUS no longer
  /// lists it -- never optimistically. Returns false if not connected.
  bool stopStrategyDeploy(String deployId, {bool closePositions = false}) {
    final payload = StopStrategyDeployPayload(deployId: deployId, closePositions: closePositions);
    return _sendOrReportDisconnected(
      () => _webSocketService.sendStopStrategyDeploy(payload.toJson(), accountId: state.selectedAccountId),
    );
  }

  String? _standingDeploySent(bool sent, String deployId) => _sendOrReportDisconnected(() => sent) ? deployId : null;

  // ---- Copy trading -------------------------------------------------------

  CopyLegStatus _sourceLeg(String? accountId, String orderId, String size) {
    final id = accountId ?? '';
    return CopyLegStatus(
      accountId: id,
      label: state.accounts[id]?.displayLabel(id) ?? id,
      orderId: orderId,
      state: CopyLegState.sending,
      size: size,
      isSource: true,
    );
  }

  /// Sends every sendable leg of [copy] through [send] (each with a fresh
  /// id) and starts tracking the order + its copies as one batch, so the
  /// trader gets one summary instead of a toast per account.
  void _startCopyBatch({
    required String title,
    required CopyLegStatus source,
    required CopyPlan copy,
    required bool Function(CopyLeg leg, String legId) send,
    required String Function(CopyLeg leg) sizeOf,
  }) {
    final batchId = _nonceGenerator.generate();
    final legs = <CopyLegStatus>[source];
    for (final leg in copy.legs) {
      if (!leg.sendable) {
        legs.add(CopyLegStatus(
          accountId: leg.accountId,
          label: leg.label,
          orderId: '',
          state: CopyLegState.skipped,
          detail: leg.skipReason,
        ));
        continue;
      }
      final legId = _nonceGenerator.generate();
      final sent = send(leg, legId);
      legs.add(CopyLegStatus(
        accountId: leg.accountId,
        label: leg.label,
        orderId: legId,
        state: sent ? CopyLegState.sending : CopyLegState.failed,
        size: sizeOf(leg),
        detail: sent ? leg.note : 'Not sent -- the bridge connection dropped',
      ));
    }
    for (final leg in legs) {
      if (leg.orderId.isNotEmpty) _copyLegIndex[leg.orderId] = batchId;
    }
    final batch = CopyBatch(id: batchId, title: title, legs: legs, startedAt: DateTime.now());
    final kept = [batch, ...state.copyBatches].take(_maxCopyBatches).toList();
    // Forget the legs of batches that just fell off the end.
    final keptIds = {for (final b in kept) b.id};
    _copyLegIndex.removeWhere((_, id) => !keptIds.contains(id));
    state = state.copyWith(copyBatches: kept);
    _maybeReportCopyBatch(batchId);
  }

  /// Applies [update] to whichever batch leg carries [orderId]. Returns
  /// whether one did -- i.e. whether this reply belongs to a copy batch.
  bool _updateCopyLeg(String? orderId, CopyLegStatus Function(CopyLegStatus) update) {
    if (orderId == null) return false;
    final batchId = _copyLegIndex[orderId];
    if (batchId == null) return false;
    state = state.copyWith(
      copyBatches: [for (final b in state.copyBatches) b.id == batchId ? b.updateLeg(orderId, update) : b],
    );
    _maybeReportCopyBatch(batchId);
    return true;
  }

  void _maybeReportCopyBatch(String batchId, {bool force = false}) {
    final batch = state.copyBatch(batchId);
    if (batch == null || batch.reported) return;
    if (!batch.allSettled && !force) return;
    final sent = batch.sentLegs.length;
    state = state.copyWith(
      copyBatches: [for (final b in state.copyBatches) b.id == batchId ? b.copyWith(reported: true) : b],
      lastOrderFeedback: OrderFeedback(
        success: batch.succeededCount == sent,
        message: batch.allSettled ? '${batch.title}: ${batch.summary}' : '${batch.title}: sent, still waiting on some accounts',
        copyBatchId: batchId,
      ),
    );
  }

  void _reportOverdueCopyBatches() {
    final now = DateTime.now();
    for (final b in state.copyBatches) {
      if (!b.reported && now.difference(b.startedAt) > _copyBatchReportAfter) {
        _maybeReportCopyBatch(b.id, force: true);
      }
    }
  }

  void _checkAccountStaleness() {
    final now = DateTime.now();
    final stale = <String>{
      for (final id in state.accounts.keys)
        if (_lastSeenByAccount[id] == null || now.difference(_lastSeenByAccount[id]!) > _accountStaleAfter) id,
    };
    if (!setEquals(stale, state.staleAccountIds)) state = state.copyWith(staleAccountIds: stale);

    // Every command, risk reading and symbol check is scoped to the selected
    // account, and the first account ever seen stays selected. If that
    // terminal was removed, the app kept addressing a dead account
    // (TERMINAL_NOT_CONNECTED, its stale symbol list, a fallback drawdown
    // ceiling). Move to the live account only when it is unambiguous, and say
    // so -- never silently re-aim trading at one of several accounts.
    final selected = state.selectedAccountId;
    if (selected != null && stale.contains(selected)) {
      final live = [for (final id in state.accounts.keys) if (!stale.contains(id)) id];
      if (live.length == 1) {
        selectAccount(live.single);
        state = state.copyWith(
          lastOrderFeedback: OrderFeedback(
            success: true,
            message: 'Account $selected went offline -- switched to ${live.single}.',
          ),
        );
      }
    }
  }

  /// Asks the bridge for a pre-trade market read on [symbol] plus a
  /// Grid-vs-Pullback recommendation (Smart Strategy Recommendation
  /// Engine). Fired by the deployment screen on open and whenever the
  /// trader changes symbol.
  ///
  /// Deliberately silent on failure, unlike every order-sending method
  /// here: this is background advice, and surfacing "Not connected to the
  /// bridge" order feedback for it would look to the trader like a trade
  /// they submitted was rejected. The screen already shows connection state
  /// on its own, and the card simply stays in its "no recommendation yet"
  /// form. Returns whether the request actually went out.
  bool requestRegimeSnapshot(String symbol) {
    final trimmed = symbol.trim();
    if (trimmed.isEmpty) return false;
    return _webSocketService.sendGetRegimeSnapshot(
      {'symbol': trimmed},
      accountId: state.selectedAccountId,
    );
  }

  /// Populates [DashboardState.strategyRecommendation] for the Dashboard's
  /// own sake.
  ///
  /// [strategyRecommendation] is only ever set from a REGIME_SNAPSHOT reply,
  /// and until this existed the sole caller of [requestRegimeSnapshot] was
  /// the Execution tab. That left the Dashboard's drawdown ring blank on a
  /// fresh launch until the trader happened to visit Execution -- a risk
  /// reading absent for no reason the trader could see. This asks on the
  /// Dashboard's behalf instead.
  ///
  /// The payload is per-symbol, so this picks the symbol the account has the
  /// most money riding on ([SymbolExposureEntry.activeRiskUsd]) and falls
  /// back to whatever symbol is currently streaming. With neither known
  /// there is nothing meaningful to ask about, so it sends nothing rather
  /// than guessing a symbol -- the ring stays honestly blank.
  ///
  /// Silent on failure for the same reason [requestRegimeSnapshot] is, and
  /// GET_REGIME_SNAPSHOT is already in [_silentAckTypes], so a reply never
  /// raises order feedback.
  bool refreshRiskReading() {
    final exposures = state.exposureBySymbol.values.toList();
    String? symbol;
    if (exposures.isNotEmpty) {
      exposures.sort((a, b) => b.activeRiskUsd.compareTo(a.activeRiskUsd));
      symbol = exposures.first.symbol;
    }
    symbol ??= state.symbolInfo?.name;
    if (symbol == null) return false;
    return requestRegimeSnapshot(symbol);
  }

  /// Cached structural map for [symbol] (Multi-Timeframe Structure & POI
  /// Engine). Fired by the Structure Map screen on open and on symbol
  /// change. Answered by the bridge from its own cache, so it costs MT5
  /// nothing.
  ///
  /// Deliberately silent on failure, same reasoning as
  /// [requestRegimeSnapshot]. Returns whether the request actually went out.
  bool requestStructureSnapshot(String symbol) {
    final trimmed = symbol.trim();
    if (trimmed.isEmpty) return false;
    return _webSocketService.sendGetStructureSnapshot(
      {'symbol': trimmed},
      accountId: state.selectedAccountId,
    );
  }

  /// Re-runs the structural read on a different timeframe preset, driven by
  /// the Structure Map screen's Re-run button.
  ///
  /// Unlike [requestStructureSnapshot] this reaches the EA, because the
  /// bridge caches only the default preset. It is still read-only -- the EA
  /// answers with an MTF_STRUCTURE broadcast and trades nothing.
  ///
  /// Returns the generated `requestId` on success, or null when the send
  /// failed. The caller holds that id and matches it against the `requestId`
  /// on arriving MTF_STRUCTURE broadcasts, so a late answer to a superseded
  /// request -- or the EA's own periodic broadcast -- can't be mistaken for
  /// the reply it is waiting on.
  String? requestStructureAnalysis(String symbol, StructurePreset preset) {
    final trimmed = symbol.trim();
    if (trimmed.isEmpty) return null;
    final requestId = 'sr${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
    final sent = _webSocketService.sendRequestStructureAnalysis(
      {'symbol': trimmed, 'preset': preset.wireValue, 'requestId': requestId},
      accountId: state.selectedAccountId,
    );
    return sent ? requestId : null;
  }

  /// Asks the bridge which symbols the selected account's MT5 terminal
  /// actually has in its Market Watch (Dynamic Symbol Synchronization).
  /// Fired when the symbol picker opens and on its pull-to-refresh.
  ///
  /// Deliberately silent on failure, same reasoning as
  /// [requestRegimeSnapshot]: this is a UI catalog refresh, and surfacing
  /// "Not connected to the bridge" order feedback for it would read to the
  /// trader like a submitted trade was rejected. The picker already shows
  /// its own unsynced state. The EA also pushes this list unprompted on
  /// every connect, so a failed refresh just means the picker keeps showing
  /// the last known list. Returns whether the request actually went out.
  bool requestAvailableSymbols() =>
      _webSocketService.sendGetAvailableSymbols(accountId: state.selectedAccountId);

  /// Multi-Symbol Price Streaming: the union of every symbol any screen has
  /// asked to watch (Execution's picked symbol, Positions' open symbols,
  /// ...). SUBSCRIBE_SYMBOLS replaces the EA's watch list *wholesale*
  /// (BridgeEA.mq5's `HandleSubscribeSymbols` does `ArrayResize(..., 0)`
  /// before adding the sent list), so sending just "the symbol I care
  /// about" from more than one screen means the second call silently drops
  /// the first screen's symbol. This set is the single source of truth the
  /// full list is always resent from -- see [watchSymbol]/[unwatchSymbol].
  final Set<String> _watchedSymbols = {};

  /// Symbols carried by the selected account's OPEN POSITIONS, derived from
  /// each BASKET_STATUS rather than requested by a screen.
  ///
  /// Kept separate from [_watchedSymbols] rather than merged into it, because
  /// the two have opposite lifecycles: [_watchedSymbols] is owned by paired
  /// [watchSymbol]/[unwatchSymbol] calls, so a position symbol living there
  /// would be dropped the moment the Execution tab's `dispose()` unwatches
  /// its own symbol, and would leak forever when the position closed. This
  /// set is recomputed wholesale instead, and is never mutated by a screen.
  ///
  /// Why this exists at all: before it, a position open on any pair other
  /// than the one the Execution tab happened to be showing had NO live price
  /// -- nothing subscribed it. See [_syncPositionSymbols].
  Set<String> _positionSymbols = {};

  /// Ceiling on the combined watch list sent to the EA.
  ///
  /// MUST match BridgeEA.mq5's SYMBOL_WATCHLIST_MAX and
  /// vps_bridge/src/schemas/subscribeSymbols.schema.ts's maxItems. The bridge
  /// cap is a HARD REJECTION -- one symbol over and the whole SUBSCRIBE_SYMBOLS
  /// envelope fails validation, so the EA keeps its previous list and every
  /// symbol the app wanted goes unstreamed, surfacing as an ERROR that reads
  /// like a rejected order. Truncating here means that rejection is a backstop
  /// that should never fire rather than the thing doing the limiting.
  static const int maxWatchedSymbols = 32;

  /// Starts (or keeps) watching [symbol] -- e.g. the Execution tab's picked
  /// symbol, or a position's symbol while its detail sheet is open. Safe to
  /// call repeatedly with the same symbol. Resends the *entire* watch set,
  /// not just this symbol, since the EA has no incremental "add one" verb.
  ///
  /// Deliberately silent on failure, same reasoning as
  /// [requestAvailableSymbols]: the Execution tab already shows its own
  /// "No live price" fallback state, and surfacing "Not connected to the
  /// bridge" order feedback for a background subscription would read like a
  /// submitted trade was rejected. Returns whether the request actually
  /// went out.
  bool watchSymbol(String symbol) {
    final trimmed = symbol.trim();
    if (trimmed.isEmpty) return false;
    _watchedSymbols.add(trimmed);
    return _resendWatchList();
  }

  /// Stops watching [symbol] once nothing on screen needs it any more (e.g.
  /// a position's detail sheet closed). No-op, and returns false, if it
  /// wasn't being watched or nothing is connected.
  bool unwatchSymbol(String symbol) {
    final trimmed = symbol.trim();
    if (!_watchedSymbols.remove(trimmed)) return false;
    return _resendWatchList();
  }

  /// Called whenever the trader's alert rules (or the Alerts feature flag)
  /// change: resends the full rule set to the bridge, which evaluates them,
  /// and the watch list, which now includes the rules' symbols.
  void onAlertRulesChanged() {
    _syncAlertRules();
    _resendWatchList();
  }

  /// Silent like [_resendWatchList]: a background sync is not something
  /// the trader did, so a failure isn't order feedback. The next connect
  /// or rule change resends the whole set anyway.
  bool _syncAlertRules() {
    final alertSync = _alertSync;
    if (alertSync == null) return false;
    return _webSocketService.sendSyncAlertRules(alertSync.syncPayload());
  }

  /// Re-declares the full watch set. Called after every add/remove, and
  /// after every reconnect (the EA starts each connection with an empty
  /// watch list, so a dropped-then-restored socket otherwise leaves every
  /// previously-watched symbol frozen on its last price forever).
  bool _resendWatchList() {
    final symbols = _effectiveWatchList();
    if (symbols.isEmpty) return false;
    return _webSocketService.sendSubscribeSymbols(symbols, accountId: state.selectedAccountId);
  }

  /// The full list actually sent to the EA: what screens explicitly asked for
  /// ([_watchedSymbols]) followed by the open positions' symbols
  /// ([_positionSymbols]), de-duplicated case-insensitively and truncated to
  /// [maxWatchedSymbols].
  ///
  /// **The ordering is load-bearing.** Screen-requested symbols come first so
  /// that when truncation bites, the symbol the trader is actively looking at
  /// on the Execution tab is never the one dropped -- a position's price going
  /// unstreamed degrades a row on the Positions tab, but the Execution symbol
  /// going unstreamed breaks the screen the trader is about to trade from.
  /// It also decides which symbols fall inside the EA's smaller
  /// REGIME_WATCHLIST_MAX prefix and so get a trend reading.
  List<String> _effectiveWatchList() {
    final ordered = <String>[];
    final seen = <String>{};
    for (final symbol in [..._watchedSymbols, ..._positionSymbols, ...?_alertSync?.watchedSymbols()]) {
      final trimmed = symbol.trim();
      if (trimmed.isEmpty) continue;
      if (!seen.add(trimmed.toUpperCase())) continue;
      ordered.add(trimmed);
      if (ordered.length == maxWatchedSymbols) break;
    }
    return ordered;
  }

  /// Folds the selected account's open-position symbols into the watch list.
  ///
  /// Called on every BASKET_STATUS, which broadcasts on a timer -- so the
  /// `setEquals` early return is what keeps this from resending
  /// SUBSCRIBE_SYMBOLS several times a second. The symbol set only actually
  /// changes when a position opens or closes.
  void _syncPositionSymbols(List<BasketPosition> positions) {
    final candidate = <String>{};
    for (final position in positions) {
      final symbol = position.symbol.trim();
      if (symbol.isNotEmpty) candidate.add(symbol);
    }
    if (setEquals(candidate, _positionSymbols)) return;
    _positionSymbols = candidate;
    _resendWatchList();
  }

  void _handleMessage(BridgeInboundMessage message) {
    _lastTelemetryAt = DateTime.now();
    if (message is BridgeBroadcastMessage && message.accountId != null) {
      _lastSeenByAccount[message.accountId!] = _lastTelemetryAt!;
    }
    switch (message) {
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId) when type == MessageType.accountInfo:
        final info = AccountInfoPayload.fromJson(payload);
        final id = _resolveAccountId(accountId ?? info.accountId);
        _updateAccount(
          id,
          (s) {
            final chartSymbolInfo = info.symbolInfo;
            final symbolInfoBySymbol = Map<String, SymbolInfo>.from(s.symbolInfoBySymbol);
            if (chartSymbolInfo != null) symbolInfoBySymbol[chartSymbolInfo.name] = chartSymbolInfo;
            return s.copyWith(
              balance: info.balance,
              equity: info.equity,
              // The only place a curve can come from: nothing on the wire
              // carries equity history, so it is accumulated here as
              // readings arrive. Bounded and session-local -- see
              // EquityHistory.
              equityHistory: s.equityHistory.append(info.equity, DateTime.now().millisecondsSinceEpoch),
              spread: info.spread,
              currency: info.currency,
              symbolInfo: chartSymbolInfo,
              symbolInfoBySymbol: symbolInfoBySymbol,
              detectedBrokerProfile: BrokerProfile.fromAccountCompany(info.broker),
              brokerCompanyRaw: info.broker,
              marginMode: info.marginMode,
              hedgingSupported: info.hedgingSupported,
              accountInfo: info,
            );
          },
        );
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId) when type == MessageType.tick:
        final tick = TickPayload.fromJson(payload);
        _updateAccount(_resolveAccountId(accountId), (s) {
          final ticksBySymbol = Map<String, TickPayload>.from(s.ticksBySymbol);
          ticksBySymbol[tick.symbol] = tick;
          // [AccountSnapshot.latestTick] is read together with [symbolInfo]
          // by widgets that assume both describe the EA's own attached
          // chart symbol (chart_order_overlay, strategy_z_vwap_form --
          // strategy_x_grid_form moved to the per-symbol [tickForSymbol]/
          // [symbolInfoForSymbol] lookup instead) -- only update it when
          // this tick actually is for that symbol, so a Multi-Symbol Price
          // Streaming subscription for a different symbol can't silently
          // swap the price shown against the chart symbol's own specs.
          final isChartSymbol = s.symbolInfo != null && s.symbolInfo!.name.toUpperCase() == tick.symbol.toUpperCase();
          return s.copyWith(ticksBySymbol: ticksBySymbol, latestTick: isChartSymbol ? tick : s.latestTick);
        });
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId) when type == MessageType.symbolInfo:
        // Multi-Symbol Price Streaming: specs for a symbol this app
        // subscribed to via SUBSCRIBE_SYMBOLS, additive only -- never
        // touches the chart-symbol-only [AccountSnapshot.symbolInfo], same
        // stance the TICK case above takes with [AccountSnapshot.latestTick].
        final info = SymbolInfo.fromJson(payload);
        _updateAccount(_resolveAccountId(accountId), (s) {
          final symbolInfoBySymbol = Map<String, SymbolInfo>.from(s.symbolInfoBySymbol);
          symbolInfoBySymbol[info.name] = info;
          return s.copyWith(symbolInfoBySymbol: symbolInfoBySymbol);
        });
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId) when type == MessageType.tradeUpdate:
        final update = TradeUpdatePayload.fromJson(payload);
        final id = _resolveAccountId(accountId);
        final current = state.accounts[id] ?? const AccountSnapshot();
        // A copy leg's own fill or refusal, for the batch's breakdown.
        if (update.status == TradeStatus.filled || update.status == TradeStatus.rejected) {
          _updateCopyLeg(
            update.orderId,
            (l) => l.copyWith(
              state: update.status == TradeStatus.filled ? CopyLegState.filled : CopyLegState.rejected,
              detail: update.status == TradeStatus.rejected ? update.reason : null,
            ),
          );
        }
        // Distance-Aware Grid Deployment Guard: a parked grid has no
        // positions and no pending orders, so this record is the only thing
        // that makes it visible anywhere in the app. A later FILLED on the
        // same deployId means it activated, so the entry goes away.
        if (update.status == TradeStatus.dormant) {
          _updateAccount(id, (s) {
            final pending = {...s.pendingDeploys};
            pending[update.orderId] = PendingDeploy(deployId: update.orderId, at: DateTime.now());
            return s.copyWith(pendingDeploys: pending);
          });
        } else if (update.status == TradeStatus.filled && current.pendingDeploys.containsKey(update.orderId)) {
          _updateAccount(id, (s) => s.copyWith(pendingDeploys: {...s.pendingDeploys}..remove(update.orderId)));
        }
        final updated = [update, ...current.recentTradeUpdates];
        _updateAccount(
          id,
          (s) => s.copyWith(
            recentTradeUpdates:
                updated.length > DashboardState.maxRecentTradeUpdates ? updated.sublist(0, DashboardState.maxRecentTradeUpdates) : updated,
          ),
        );
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId) when type == MessageType.basketStatus:
        final basketStatus = BasketStatusPayload.fromJson(payload);
        final basketAccountId = _resolveAccountId(accountId);
        // A symbol drops out of the intent set once the EA is not arming it
        // AND it has nothing open -- the one-shot rule having fired (or the
        // trader having closed the symbol by hand). Left in, a stale entry
        // would greet the NEXT trade on that symbol with a warning about an
        // arm from a basket that is already finished.
        final armedSymbols = {for (final s in basketStatus.symbolBreakevenClose) s.symbol};
        // Deliberately NOT gated on `!locked`: a locked-but-still-armed slot
        // stays reported by the EA (see SymbolBreakevenLockStatus's own doc
        // comment), so it must keep counting as "the EA agrees" here too --
        // otherwise a lock that already fired would look like a lost arm.
        final lockArmedSymbols = {for (final s in basketStatus.symbolBreakevenLock) s.symbol};
        final symbolsWithPositions = {for (final p in basketStatus.positions) p.symbol};
        _updateAccount(
          basketAccountId,
          (s) => s.copyWith(
            basketStatus: basketStatus,
            globalBreakevenEnabled: basketStatus.breakevenEnabled,
            globalBreakevenTrailEnabled: basketStatus.breakevenTrailEnabled,
            globalBreakevenTrailCoverage: basketStatus.breakevenTrailCoverage,
            symbolBreakevenIntent: pruneSymbolBreakevenIntent(
              intent: s.symbolBreakevenIntent,
              eaArmedSymbols: armedSymbols,
              symbolsWithPositions: symbolsWithPositions,
            ),
            symbolBreakevenLockIntent: pruneSymbolBreakevenIntent(
              intent: s.symbolBreakevenLockIntent,
              eaArmedSymbols: lockArmedSymbols,
              symbolsWithPositions: symbolsWithPositions,
            ),
          ),
        );
        // An EA has spoken, so this value is confirmed rather than assumed.
        _automationRevert = null;
        // Only the SELECTED account's symbols: _resendWatchList addresses
        // whatever selectedAccountId currently is, so folding another
        // terminal's positions in here would send that broker's own symbol
        // spellings to a terminal that has never heard of them -- which the
        // EA answers with "unknown symbol, skipped" for each one.
        if (basketAccountId == state.selectedAccountId) {
          _syncPositionSymbols(basketStatus.positions);
        }
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId) when type == MessageType.emergencyHalt:
        final halt = EmergencyHaltStatus.fromJson(payload);
        _updateAccount(_resolveAccountId(accountId), (s) => s.copyWith(emergencyHalt: halt));
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId) when type == MessageType.safetyLockoutCleared:
        // The EA confirming it actually unlatched (see [resetSafetyLockout])
        // -- the only path that clears the Safety Lockout banner. The
        // re-armed equity/floor is kept as [lastLockoutReset] purely for
        // display ("peak reset from $X to $Y") -- the guard itself needs
        // nothing further, it is already live again by the time this arrives.
        final resetInfo = SafetyLockoutResetInfo.fromJson(payload);
        _updateAccount(
          _resolveAccountId(accountId),
          (s) => s.copyWith(emergencyHalt: null, lastLockoutReset: resetInfo),
        );
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId) when type == MessageType.gridCycle:
        // A Scalp Grid banked a cycle: every leg closed and every pending
        // cancelled, deliberately, on its own target or its give-back lock.
        // Nothing else reports this -- the legs simply leave BASKET_STATUS,
        // and the closes carry the grid's magic rather than anything the
        // trader can tie back to the deploy -- so without this the grid
        // looks like it vanished on its own.
        final cycle = GridCycle.fromJson(payload);
        _updateAccount(_resolveAccountId(accountId), (s) {
          final cycles = [cycle, ...s.recentGridCycles];
          return s.copyWith(
            recentGridCycles: cycles.length > DashboardState.maxRecentGridCycles
                ? cycles.sublist(0, DashboardState.maxRecentGridCycles)
                : cycles,
          );
        });
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId) when type == MessageType.maxLotLadderStatus:
        final ladder = MaxLotLadderStatus.fromJson(payload);
        _updateAccount(
          _resolveAccountId(accountId),
          (s) => s.copyWith(maxLotLadders: {...s.maxLotLadders, ladder.ladderId: ladder}),
        );
        if (ladder.state == MaxLotLadderState.rejected) {
          state = state.copyWith(
            lastOrderFeedback: OrderFeedback(
              success: false,
              message: 'Max Lot ladder refused by the EA: ${ladder.reason ?? 'no reason given'}',
            ),
          );
        }
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId) when type == MessageType.rescueStatus:
        // Replaces wholesale rather than merging: the EA reports every
        // running rescue in each frame, so a rescue that has ended is
        // reported by its ABSENCE. Merging would leave finished rescues on
        // screen forever.
        final status = RescueStatusPayload.fromJson(payload);
        _updateAccount(_resolveAccountId(accountId), (s) => s.copyWith(
              rescues: status.rescues,
              hedgingSupported: status.hedgingSupported,
            ));
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId) when type == MessageType.eaConfig:
        // The EA's own report of its tuning. Replaces wholesale, and is the
        // ONLY thing that updates it: a SET_EA_CONFIG is never applied
        // optimistically on send, so what the section shows is always what
        // the EA last said it was running rather than what we asked for.
        final config = EaConfigPayload.fromJson(payload);
        if (config != null) {
          _settleProposalFromEaConfig(config);
          final configAccountId = _resolveAccountId(accountId);
          // Trail Past Breakeven's switch and coverage also live in this
          // frame, and it is the only confirmation the Dashboard's trail row
          // gets while nothing is open: BASKET_STATUS goes quiet then. So a
          // change from Settings, or a Dashboard toggle the EA answered, shows
          // on the Dashboard straight away.
          final trail = config.globalBreakevenTrailEffective;
          _updateAccount(
            configAccountId,
            (s) => s.copyWith(
              eaConfig: config,
              globalBreakevenTrailEnabled: trail?.enabled,
              globalBreakevenTrailCoverage: trail?.coverage,
            ),
          );
          // That EA has spoken about the trail, so its trail state is
          // confirmed rather than assumed: a later, unrelated
          // TERMINAL_NOT_CONNECTED must not roll it back. Only the trail
          // fields are replaced -- this frame says nothing about Auto-Strategy
          // or the base lock, whose optimistic values may still need undoing
          // -- and only for the account that answered.
          final revert = _automationRevert;
          if (trail != null && revert != null && revert.accountId == configAccountId) {
            _automationRevert = (
              accountId: revert.accountId,
              autoStrategyActive: revert.autoStrategyActive,
              globalBreakevenEnabled: revert.globalBreakevenEnabled,
              globalBreakevenTrailEnabled: trail.enabled,
              globalBreakevenTrailCoverage: trail.coverage,
            );
          }
        }
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId) when type == MessageType.rescueRejected:
        // Surfaced rather than swallowed: the app's own hedging gate can
        // only be as current as the last ACCOUNT_INFO it saw, so the EA's
        // refusal is the authoritative one and the trader needs its reason.
        final rejection = RescueRejectedPayload.fromJson(payload);
        _updateAccount(_resolveAccountId(accountId), (s) => s.copyWith(lastRescueRejection: rejection));
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId)
          when type == MessageType.profitCycleStatus:
        // Replaces wholesale, same reasoning as rescueStatus above: the EA
        // reports every running cycle in each frame, so one that has ended
        // is reported by its ABSENCE.
        final status = ProfitCycleStatusPayload.fromJson(payload);
        _updateAccount(_resolveAccountId(accountId), (s) => s.copyWith(
              profitCycles: status.cycles,
              hedgingSupported: status.hedgingSupported,
            ));
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId)
          when type == MessageType.profitCycleRejected:
        final rejection = ProfitCycleRejectedPayload.fromJson(payload);
        _updateAccount(_resolveAccountId(accountId), (s) => s.copyWith(lastProfitCycleRejection: rejection));
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId) when type == MessageType.rescueEnded:
        // The rescue itself already left `rescues` by absence in the same
        // RESCUE_STATUS frame this fires alongside -- this is the one place
        // TARGET_REACHED and LOSS_LIMIT stop looking identical.
        final ended = RescueEndedPayload.fromJson(payload);
        _updateAccount(_resolveAccountId(accountId), (s) => s.copyWith(lastRescueEnded: ended));
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId)
          when type == MessageType.profitCycleEnded:
        final ended = ProfitCycleEndedPayload.fromJson(payload);
        _updateAccount(_resolveAccountId(accountId), (s) => s.copyWith(lastProfitCycleEnded: ended));
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId)
          when type == MessageType.gridZoneStatus:
        // Replaces wholesale, same reasoning as rescueStatus/profitCycleStatus:
        // every grid's full level set is in each frame.
        final byDeploy = <String, GridZoneDeployStatus>{};
        for (final raw in (payload['deploys'] as List<dynamic>? ?? const [])) {
          final status = GridZoneDeployStatus.fromJson(raw as Map<String, dynamic>);
          byDeploy[status.deployId] = status;
        }
        _updateAccount(_resolveAccountId(accountId), (s) => s.copyWith(gridZoneStatus: byDeploy));
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId)
          when type == MessageType.resetZoneResult:
        // The ACK ("Zone guard reset") already fired and fires the same way
        // whether or not anything was exhausted -- this is the real outcome,
        // and it supersedes that toast with what actually happened.
        final result = ResetZoneResultPayload.fromJson(payload);
        _updateAccount(_resolveAccountId(accountId), (s) => s.copyWith(lastResetZoneResult: result));
        state = state.copyWith(lastOrderFeedback: OrderFeedback(success: true, message: result.summary));
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId) when type == MessageType.scaleOutResult:
        // The ACK ("Scaled out") already fired and fires the same way
        // whether every matched position closed or every one was skipped --
        // this is the real outcome, and it supersedes that toast with what
        // actually happened. Unlike RESET_ZONE_RESULT above, `success`
        // reflects whether anything was actually submitted: this command
        // moves real positions, and green feedback for a no-op is exactly
        // the false-positive this message type exists to stop showing.
        final scaleOutResult = ScaleOutResultPayload.fromJson(payload);
        _updateAccount(_resolveAccountId(accountId), (s) => s.copyWith(lastScaleOutResult: scaleOutResult));
        state = state.copyWith(
          lastOrderFeedback: OrderFeedback(success: scaleOutResult.submitted > 0, message: scaleOutResult.summary),
        );
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId)
          when type == MessageType.reducePositionResult:
        // Same reasoning as SCALE_OUT_RESULT above, for the single-ticket
        // counterpart -- `success` is true only when the leg was actually
        // submitted to the broker.
        final reduceResult = ReducePositionResultPayload.fromJson(payload);
        _updateAccount(_resolveAccountId(accountId), (s) => s.copyWith(lastReducePositionResult: reduceResult));
        state = state.copyWith(
          lastOrderFeedback: OrderFeedback(
            success: reduceResult.status == ReducePositionStatus.submitted,
            message: reduceResult.summary,
          ),
        );
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId)
          when type == MessageType.closePositionsResult:
        // Same reasoning as SCALE_OUT_RESULT above -- `success` is true only
        // when at least one leg was actually submitted to the broker.
        final closeResult = ClosePositionsResultPayload.fromJson(payload);
        _updateAccount(_resolveAccountId(accountId), (s) => s.copyWith(lastClosePositionsResult: closeResult));
        state = state.copyWith(
          lastOrderFeedback: OrderFeedback(success: closeResult.submitted > 0, message: closeResult.summary),
        );
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId) when type == MessageType.gridWarning:
        // Price reached a parked grid's range but the trend re-check still
        // blocked activation -- attach the reason to the pending entry so
        // the card can explain why nothing has happened yet.
        final warning = GridWarning.fromJson(payload);
        _updateAccount(_resolveAccountId(accountId), (s) {
          final existing = s.pendingDeploys[warning.deployId];
          if (existing == null) return s;
          final pending = {...s.pendingDeploys};
          pending[warning.deployId] =
              existing.copyWith(lastWarning: GridWarningSummary(reason: warning.reason, adx: warning.adx));
          return s.copyWith(pendingDeploys: pending);
        });
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId) when type == MessageType.marketRegime:
        final regime = MarketRegimeStatus.fromJson(payload);
        _updateAccount(_resolveAccountId(accountId), (s) {
          // Multi-Symbol Price Streaming: the EA broadcasts a distinct
          // MARKET_REGIME per watched symbol (its own attached chart symbol
          // plus every SUBSCRIBE_SYMBOLS entry), so this merges additively
          // into regimeBySymbol the same way the TICK/SYMBOL_INFO cases
          // build ticksBySymbol/symbolInfoBySymbol -- without it, a symbol
          // other than whichever most recently broadcast would never keep
          // its own ATR reading, since marketRegime/regimeHistory are a
          // single chart-symbol-only slot.
          final regimeBySymbol = Map<String, MarketRegimeStatus>.from(s.regimeBySymbol);
          regimeBySymbol[regime.symbol] = regime;
          return s.copyWith(
            marketRegime: regime,
            regimeBySymbol: regimeBySymbol,
            regimeHistory: s.regimeHistory.append(regime),
          );
        });
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId) when type == MessageType.mtfStructure:
        // Multi-Timeframe Structure & POI Engine. Covers both the EA's
        // periodic broadcast and the answer to a Structure Map re-run --
        // they are the same frame, distinguished only by `onDemand` and the
        // echoed `requestId`, and the screen (not this notifier) decides
        // whether a given arrival settles its in-flight request.
        final structure = MtfStructureMap.fromJson(payload);
        _updateAccount(_resolveAccountId(accountId), (s) => s.copyWith(mtfStructure: structure));
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId) when type == MessageType.structureAnalysisError:
        // The EA's explicit "could not run that" for a Structure Map re-run.
        // The screen matches it to its in-flight request by requestId.
        final structureError = StructureAnalysisError.fromJson(payload);
        _updateAccount(_resolveAccountId(accountId), (s) => s.copyWith(structureError: structureError));
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId) when type == MessageType.structureSnapshot:
        // Reply to this app's own GET_STRUCTURE_SNAPSHOT, not an EA
        // broadcast -- same routing as REGIME_SNAPSHOT below.
        final snapshot = MtfStructureSnapshot.fromJson(payload);
        _updateAccount(_resolveAccountId(accountId), (s) => s.copyWith(structureSnapshot: snapshot));
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId) when type == MessageType.autoStrategyStatus:
        final autoStrategy = AutoStrategyStatus.fromJson(payload);
        _updateAccount(_resolveAccountId(accountId), (s) => s.copyWith(autoStrategyActive: autoStrategy.active));
        // Confirmed by the EA -- see the BASKET_STATUS arm above.
        _automationRevert = null;
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId)
          when type == MessageType.strategyDeploysStatus:
        // Full current list from the EA -- replaced wholesale, never merged.
        final status = StrategyDeploysStatus.fromJson(payload);
        _updateAccount(_resolveAccountId(accountId), (s) => s.copyWith(strategyDeploys: status.deploys));
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId)
          when type == MessageType.marketWatchSymbols || type == MessageType.availableSymbols:
        // Dynamic Symbol Synchronization. Both carry the same catalog shape
        // (see SymbolCatalog.fromJson) and both are full snapshots, so
        // whichever arrived last wins outright -- the EA's unprompted push
        // on connect and the bridge's reply to the picker's own request are
        // describing the same Market Watch.
        final catalog = SymbolCatalog.fromJson(payload);
        _updateAccount(_resolveAccountId(accountId), (s) => s.copyWith(symbolCatalog: catalog));
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId) when type == MessageType.symbolExposure:
        // Cumulative Exposure & Risk Engine: a full per-symbol snapshot,
        // same replace-wholesale contract as MARKET_WATCH_SYMBOLS above --
        // rebuild the keyed map from vps_bridge's `entries` list rather than
        // merging into the previous one.
        final exposure = SymbolExposurePayload.fromJson(payload);
        final exposureBySymbol = <String, SymbolExposureEntry>{for (final entry in exposure.entries) entry.symbol: entry};
        _updateAccount(_resolveAccountId(accountId), (s) => s.copyWith(exposureBySymbol: exposureBySymbol));
      case BridgeBroadcastMessage(:final type, :final payload, :final accountId) when type == MessageType.regimeSnapshot:
        // Reply to this app's own GET_REGIME_SNAPSHOT, not an EA broadcast
        // -- it arrives on the same stream and carries the same
        // accountId tag, so it routes into the per-account snapshot the
        // same way everything else does.
        final recommendation = StrategyRecommendation.fromJson(payload);
        _updateAccount(_resolveAccountId(accountId), (s) => s.copyWith(strategyRecommendation: recommendation));
      case BridgeBroadcastMessage(:final type, :final payload) when type == MessageType.alertFired:
        _alertSync?.onAlertFired(AlertFired.fromJson(payload));
      case BridgeBroadcastMessage(:final type, :final payload) when type == MessageType.alertRulesState:
        _alertSync?.onRulesState(AlertRuleBridgeState.listFromPayload(payload));
      case BridgeBroadcastMessage(:final type, :final payload) when type == MessageType.assistantResponse:
        // Reply to this app's own Q_ASSISTANT, not an EA broadcast -- same
        // routing as REGIME_SNAPSHOT/STRUCTURE_SNAPSHOT above, but resolved
        // against the pending AssistantTurn rather than per-account state:
        // a conversation is a UI session concept, not account telemetry.
        _completeLastAssistantTurn(
          answer: payload['answer'] as String? ?? '',
          toolsUsed: (payload['toolsUsed'] as List<dynamic>?)?.whereType<String>().toList() ?? const [],
          proposals: _parseAssistantProposals(payload['proposals']),
        );
      // Real-Time Telemetry Fix / watch-list housekeeping: acks for the idle
      // app-level heartbeat and other background control-plane requests are
      // not order feedback -- surfacing "PING accepted" or "SUBSCRIBE_
      // SYMBOLS accepted" as a toast every time a screen watches a new
      // symbol would be pure noise (same no-toast stance as GET_REGIME_
      // SNAPSHOT's REGIME_SNAPSHOT reply above, which is a broadcast-shaped
      // reply rather than an ACK). The latency reading itself is already
      // updated off every ACK by [_latencySubscription], independent of
      // this switch, so PING's timing signal isn't lost by staying silent
      // here. An allow-list (only toast for known order commands) was
      // considered and rejected: a newly added order command would then
      // silently lose its confirmation, whereas a newly added control
      // message here just adds one extra toast that's easy to notice and
      // add to this set.
      // One leg of a copied order: fold it into its batch instead of
      // toasting it -- the batch reports once, for every account together.
      case AckMessage(:final orderId) when _copyLegIndex.containsKey(orderId):
        _updateCopyLeg(
          orderId,
          (l) => l.state == CopyLegState.sending ? l.copyWith(state: CopyLegState.delivered) : l,
        );
      case AckMessage(ackType: final ackType) when _silentAckTypes.contains(ackType):
        break;
      case AckMessage(:final ackType):
        state = state.copyWith(
          lastOrderFeedback: OrderFeedback(success: true, message: humanAckLabel(ackType)),
        );
      // AI Assistant failures (ASSISTANT_UNAVAILABLE/ASSISTANT_PROVIDER_ERROR)
      // resolve the pending AssistantTurn inline in the chat, not as a
      // generic order-feedback snackbar -- caught ahead of the general
      // BridgeErrorMessage arm below so they never fall through to it.
      case BridgeErrorMessage(:final code, :final detail) when code.startsWith('ASSISTANT_'):
        _completeLastAssistantTurn(error: humanGuardMessage(code, detail));
      // A background SYNC_ALERT_RULES the bridge can't take (no alert store,
      // or a scoped device): not order feedback, and it would otherwise
      // toast on every reconnect.
      case BridgeErrorMessage(:final code, :final detail) when code.startsWith('ALERTS_'):
        debugPrint('DashboardNotifier: bridge-side alerts unavailable: $code $detail');
      case BridgeErrorMessage(:final code, :final detail, :final orderId, accountId: final errorAccountId):
        final inCopyBatch = _updateCopyLeg(
          orderId,
          (l) => l.copyWith(state: CopyLegState.failed, detail: humanGuardMessage(code, detail)),
        );
        if (!inCopyBatch) {
          state = state.copyWith(
            lastOrderFeedback: OrderFeedback(success: false, message: humanGuardMessage(code, detail)),
          );
        }
        // Nothing reached an EA, so any Automation switch flipped
        // optimistically since the last EA broadcast is claiming a state no
        // EA holds. TERMINAL_NOT_CONNECTED means there is no terminal on
        // this account at all, so it is safe to roll both switches back
        // without knowing which command drew the error -- ENABLE_AUTO_
        // STRATEGY sends an empty payload, so the bridge's correlationIdFor
        // has no deployId/orderId to tag it with.
        if (code == 'TERMINAL_NOT_CONNECTED') _revertAutomationOptimism();
        // Beyond the transient snackbar above, keep a rejection around so
        // the trader can act on it instead of watching a snackbar
        // disappear -- either a "Trade Anyway" retry (overridable guards)
        // or, for the daily-loss cap specifically, a "Reset Daily Limit"
        // card even though that guard is deliberately NOT on
        // kOverridableGuardCodes (resetting the ledger is not a per-order
        // bypass, see BlockedActionCard.onResetDailyLossLimit).
        final blockedPayload = orderId == null ? null : _recentGridDeploys[orderId];
        final blockedOrder = orderId == null ? null : _recentOrders[orderId];
        final isDailyLossBlock = code == 'DAILY_LOSS_LIMIT_EXCEEDED';
        if ((blockedPayload != null || blockedOrder != null || isDailyLossBlock) &&
            (kOverridableGuardCodes.contains(code) || isDailyLossBlock)) {
          final blocked = BlockedAction(
            code: code,
            reason: humanGuardMessage(code, detail),
            at: DateTime.now(),
            deployId: orderId,
            gridPayload: blockedPayload,
            orderPayload: blockedOrder,
          );
          // Filed under the account the deploy went to -- for a copy leg that
          // is not the selected one, and Trade Anyway resends it there.
          final id = _deployAccount[orderId] ?? errorAccountId ?? state.selectedAccountId;
          if (id != null) {
            _updateAccount(id, (s) => s.copyWith(blockedActions: [blocked, ...s.blockedActions].take(5).toList()));
          }
        }
      case BridgeBroadcastMessage():
      case UnknownBridgeMessage():
        break;
    }
  }

  /// Puts the Automation switches back where they were before the last
  /// optimistic toggle, after the bridge reported the command reached no
  /// terminal. No-op once an EA broadcast has confirmed the state, or when
  /// nothing has been toggled since.
  void _revertAutomationOptimism() {
    final revert = _automationRevert;
    if (revert == null) return;
    _automationRevert = null;
    _updateAccount(
      revert.accountId,
      (s) => s.copyWith(
        autoStrategyActive: revert.autoStrategyActive,
        globalBreakevenEnabled: revert.globalBreakevenEnabled,
        globalBreakevenTrailEnabled: revert.globalBreakevenTrailEnabled,
        globalBreakevenTrailCoverage: revert.globalBreakevenTrailCoverage,
      ),
    );
  }

  /// Broadcasts always carry `accountId` from a current-build bridge; the
  /// fallback path only matters against an older/legacy bridge that
  /// doesn't tag broadcasts yet, in which case every account's data would
  /// collapse onto one synthetic key -- correct for the common single-EA
  /// setup, and at least consistent (not silently dropped) for multi-EA.
  static const _legacyFallbackAccountId = 'default';

  String _resolveAccountId(String? explicit) => explicit ?? _legacyFallbackAccountId;

  void _updateAccount(String accountId, AccountSnapshot Function(AccountSnapshot) update) {
    final current = state.accounts[accountId] ?? const AccountSnapshot();
    final accounts = Map<String, AccountSnapshot>.from(state.accounts);
    accounts[accountId] = update(current);
    state = state.copyWith(
      accounts: accounts,
      // First account ever seen becomes the initial selection; later
      // accounts joining (a second MT5 terminal connecting) don't yank
      // the trader's current view out from under them.
      selectedAccountId: state.selectedAccountId ?? accountId,
    );
    // The default account may connect after another one did; move to it
    // unless the trader already chose a view this session.
    _preferDefaultAccount();
  }

  @override
  void dispose() {
    _statusSubscription.cancel();
    _errorSubscription.cancel();
    _messageSubscription.cancel();
    _latencySubscription.cancel();
    _staleWatchdog?.cancel();
    for (final t in _proposalTimers) {
      t.cancel();
    }
    super.dispose();
  }
}
