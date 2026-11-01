import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/bridge_inbound_message.dart';
import '../../../core/models/managed_terminal.dart';
import '../../../core/models/message_type.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/network/websocket_service.dart';
import '../../../core/utils/wire_labels.dart';
import '../providers/dashboard_providers.dart';

/// Error codes vps_bridge's terminal provisioning answers with. Matched here
/// only to file the message under the right login; the transient toast for
/// them is DashboardNotifier's ordinary ERROR handling.
const Set<String> kTerminalManagementErrorCodes = {
  'TERMINAL_MANAGEMENT_NOT_AUTHORIZED',
  'PROVISIONING_UNAVAILABLE',
  'PROVISIONING_FAILED',
  'ACCOUNT_ALREADY_MANAGED',
  'ACCOUNT_ALREADY_CONNECTED',
  'TERMINAL_LIMIT_REACHED',
  'TERMINAL_BUSY',
  'TERMINAL_NOT_MANAGED',
  'TERMINAL_RATE_LIMITED',
};

/// Envelope-level rejections the bridge sends with no `accountId`. While an
/// ADD_ACCOUNT is waiting for its answer, one of these is that answer: the
/// message never reached terminal provisioning at all.
const Set<String> _kEnvelopeRejectionCodes = {
  'INVALID_JSON',
  'INVALID_ENVELOPE',
  'INVALID_PAYLOAD',
  'SIGNATURE_INVALID',
  'REPLAY_DETECTED',
};

/// How long the Add account screen waits for the bridge's first word on an
/// ADD_ACCOUNT. The bridge answers within a second or two (its first
/// TERMINAL_STATUS goes out before it starts copying anything); this only
/// bounds a bridge that has gone quiet.
const Duration kAddAccountAnswerTimeout = Duration(seconds: 20);

/// The bridge's first answer to one ADD_ACCOUNT, as the Add account screen
/// needs it: did something start, was the account already there, or was it
/// refused -- and in what words to tell the trader.
sealed class AddAccountOutcome {
  const AddAccountOutcome();
}

/// The bridge began setting the account up (copying or launching its
/// terminal). Everything after this arrives as TERMINAL_STATUS on the
/// account's row in the Accounts list.
class AddAccountStarted extends AddAccountOutcome {
  const AddAccountStarted();
}

/// The account was already on this bridge -- running, being set up from
/// another device, or (an older bridge) managed but down -- so nothing new
/// was started. [terminal] is the bridge's view of it, when it sent one.
class AddAccountAlreadyThere extends AddAccountOutcome {
  const AddAccountAlreadyThere(this.terminal);
  final ManagedTerminal? terminal;
}

/// Refused, or failed before anything was running; [message] says why.
class AddAccountRefused extends AddAccountOutcome {
  const AddAccountRefused(this.message);
  final String message;
}

/// Not sent: there is no live connection to the bridge.
class AddAccountNotSent extends AddAccountOutcome {
  const AddAccountNotSent();
}

/// Sent, but no answer came back -- the connection dropped
/// ([connectionLost]) or the bridge stayed quiet past
/// [kAddAccountAnswerTimeout]. The bridge may still have acted on it.
class AddAccountNoAnswer extends AddAccountOutcome {
  const AddAccountNoAnswer({required this.connectionLost});
  final bool connectionLost;
}

/// The one ADD_ACCOUNT the Add account screen is waiting on. Matched by
/// login: the bridge sends its replies to terminal management without the
/// envelope's msgId, but always names the login.
class _PendingAdd {
  _PendingAdd(this.login);
  final String login;
  final Completer<AddAccountOutcome> completer = Completer<AddAccountOutcome>();
  Timer? timer;
}

/// What the app knows about the bridge's managed terminals.
@immutable
class ManagedTerminalsState {
  const ManagedTerminalsState({
    this.available,
    this.unavailableReason,
    this.terminals = const {},
    this.lastError,
  });

  /// Null until the bridge has answered LIST_MANAGED_TERMINALS -- the UI
  /// shows no "Add account" control while it doesn't know, rather than one
  /// that might turn out to be unsupported.
  final bool? available;
  final String? unavailableReason;

  /// Keyed by login. A "failed" add stays here (with its reason) until the
  /// next full list replaces it, so the trader can read why it failed.
  final Map<String, ManagedTerminal> terminals;

  /// The latest refusal from the bridge (ERROR), e.g. "already set up".
  final String? lastError;

  List<ManagedTerminal> get sortedTerminals =>
      terminals.values.toList()..sort((a, b) => a.addedAt.compareTo(b.addedAt));

  ManagedTerminalsState copyWith({
    bool? available,
    String? unavailableReason,
    Map<String, ManagedTerminal>? terminals,
    String? lastError,
    bool clearLastError = false,
  }) {
    return ManagedTerminalsState(
      available: available ?? this.available,
      unavailableReason: unavailableReason ?? this.unavailableReason,
      terminals: terminals ?? this.terminals,
      lastError: clearLastError ? null : (lastError ?? this.lastError),
    );
  }
}

/// Bridge-wide, not per account -- same standalone-provider shape as
/// newsFeedProvider, since an account being added has no AccountSnapshot
/// yet to store anything in.
final managedTerminalsProvider = StateNotifierProvider<ManagedTerminalsNotifier, ManagedTerminalsState>((ref) {
  final service = ref.watch(webSocketServiceProvider);
  return ManagedTerminalsNotifier(service);
});

class ManagedTerminalsNotifier extends StateNotifier<ManagedTerminalsState> {
  ManagedTerminalsNotifier(this._service) : super(const ManagedTerminalsState()) {
    _messageSubscription = _service.messages.listen((message) {
      try {
        _handleMessage(message);
      } catch (error, stackTrace) {
        debugPrint('ManagedTerminalsNotifier: dropped an unparseable bridge message: $error\n$stackTrace');
      }
    });
    // Ask on every (re)connect: a bridge restart may have relaunched or
    // dropped terminals while the app was away.
    _statusSubscription = _service.statusStream.listen((status) {
      if (status == WebSocketConnectionStatus.connected) {
        refresh();
      } else {
        // Whatever the bridge answers now goes to a connection this app no
        // longer has.
        _resolvePendingAdd(const AddAccountNoAnswer(connectionLost: true));
      }
    });
    if (_service.status == WebSocketConnectionStatus.connected) refresh();
  }

  final WebSocketService _service;
  late final StreamSubscription<BridgeInboundMessage> _messageSubscription;
  late final StreamSubscription<WebSocketConnectionStatus> _statusSubscription;
  _PendingAdd? _pendingAdd;

  void refresh() => _service.sendListManagedTerminals();

  /// Sends ADD_ACCOUNT. Returns false when there is no live connection.
  bool addAccount(AddAccountRequest request) {
    final sent = _service.sendAddAccount(request);
    if (sent) state = state.copyWith(clearLastError: true);
    return sent;
  }

  /// Sends ADD_ACCOUNT and resolves with the bridge's first answer about
  /// [request]'s login, so the Add account screen can stay open on a
  /// refusal (keeping what the trader typed) and close only once the bridge
  /// has actually taken the account on:
  ///   - TERMINAL_STATUS "starting" -> [AddAccountStarted]
  ///   - TERMINAL_STATUS in any other live state, or an ACK with no status
  ///     before it -> [AddAccountAlreadyThere]
  ///   - TERMINAL_STATUS "failed", or a terminal-management / envelope ERROR
  ///     -> [AddAccountRefused]
  /// One add is awaited at a time; a second call supersedes the first,
  /// which then resolves as unanswered.
  Future<AddAccountOutcome> submitAddAccount(
    AddAccountRequest request, {
    Duration timeout = kAddAccountAnswerTimeout,
  }) {
    _resolvePendingAdd(const AddAccountNoAnswer(connectionLost: false));
    if (!addAccount(request)) return Future.value(const AddAccountNotSent());
    final pending = _PendingAdd(request.login);
    pending.timer = Timer(timeout, () {
      if (identical(_pendingAdd, pending)) _resolvePendingAdd(const AddAccountNoAnswer(connectionLost: false));
    });
    _pendingAdd = pending;
    return pending.completer.future;
  }

  /// A failed add stays listed with its reason until the next full list; this
  /// lets the trader clear it sooner. Only ever drops a failed entry.
  void dismissFailed(String login) {
    if (state.terminals[login]?.state != ManagedTerminalState.failed) return;
    state = state.copyWith(terminals: {...state.terminals}..remove(login));
  }

  void _resolvePendingAdd(AddAccountOutcome outcome) {
    final pending = _pendingAdd;
    if (pending == null) return;
    _pendingAdd = null;
    pending.timer?.cancel();
    if (!pending.completer.isCompleted) pending.completer.complete(outcome);
  }

  /// Settles the pending add from a TERMINAL_STATUS about its login.
  void _answerPendingAdd(ManagedTerminal terminal) {
    if (_pendingAdd?.login != terminal.login || terminal.removed) return;
    _resolvePendingAdd(switch (terminal.state) {
      ManagedTerminalState.starting => const AddAccountStarted(),
      ManagedTerminalState.failed =>
        AddAccountRefused(terminal.lastError ?? 'The bridge could not set this account up.'),
      _ => AddAccountAlreadyThere(terminal),
    });
  }

  bool restart(String login, {String? password}) {
    final sent = _service.sendRestartTerminal(login, password: password);
    if (sent) state = state.copyWith(clearLastError: true);
    return sent;
  }

  /// STOP_TERMINAL: power the terminal off and keep it off (standby).
  bool stop(String login) => _sendAndClear(_service.sendStopTerminal(login));

  /// START_TERMINAL: power a standby terminal back on.
  bool start(String login, {String? password}) =>
      _sendAndClear(_service.sendStartTerminal(login, password: password));

  /// DELETE_TERMINAL: kill the terminal and forget the account.
  bool delete(String login) => _sendAndClear(_service.sendDeleteTerminal(login));

  bool _sendAndClear(bool sent) {
    if (sent) state = state.copyWith(clearLastError: true);
    return sent;
  }

  void _handleMessage(BridgeInboundMessage message) {
    switch (message) {
      case BridgeBroadcastMessage(:final type, :final payload) when type == MessageType.managedTerminals:
        final list = ManagedTerminals.fromJson(payload);
        state = ManagedTerminalsState(
          available: list.available,
          unavailableReason: list.reason,
          terminals: {for (final t in list.terminals) t.login: t},
          lastError: state.lastError,
        );
      case BridgeBroadcastMessage(:final type, :final payload) when type == MessageType.terminalStatus:
        final terminal = ManagedTerminal.fromJson(payload);
        if (terminal.login.isEmpty) return;
        if (terminal.removed) {
          state = state.copyWith(terminals: {...state.terminals}..remove(terminal.login));
          return;
        }
        state = state.copyWith(terminals: {...state.terminals, terminal.login: terminal});
        _answerPendingAdd(terminal);
      // The bridge sends the TERMINAL_STATUS of anything it started (or found
      // already set up) before this ACK, so an ACK reaching a still-pending
      // add means the account was already connected and nothing was started.
      case AckMessage(:final ackType, :final accountId)
          when ackType == 'ADD_ACCOUNT' && accountId != null && accountId == _pendingAdd?.login:
        _resolvePendingAdd(AddAccountAlreadyThere(state.terminals[accountId]));
      case BridgeErrorMessage(:final code, :final detail, :final accountId)
          when kTerminalManagementErrorCodes.contains(code):
        state = state.copyWith(
          lastError: detail ?? code,
          available: code == 'PROVISIONING_UNAVAILABLE' ? false : null,
        );
        if (accountId == null || accountId == _pendingAdd?.login) {
          _resolvePendingAdd(AddAccountRefused(humanGuardMessage(code, detail)));
        }
      case BridgeErrorMessage(:final code, :final detail, accountId: null)
          when _pendingAdd != null && _kEnvelopeRejectionCodes.contains(code):
        _resolvePendingAdd(AddAccountRefused(humanGuardMessage(code, detail)));
      default:
        break;
    }
  }

  @override
  void dispose() {
    _resolvePendingAdd(const AddAccountNoAnswer(connectionLost: false));
    _messageSubscription.cancel();
    _statusSubscription.cancel();
    super.dispose();
  }
}
