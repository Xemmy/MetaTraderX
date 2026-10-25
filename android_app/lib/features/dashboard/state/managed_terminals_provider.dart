import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/bridge_inbound_message.dart';
import '../../../core/models/managed_terminal.dart';
import '../../../core/models/message_type.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/network/websocket_service.dart';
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
      if (status == WebSocketConnectionStatus.connected) refresh();
    });
    if (_service.status == WebSocketConnectionStatus.connected) refresh();
  }

  final WebSocketService _service;
  late final StreamSubscription<BridgeInboundMessage> _messageSubscription;
  late final StreamSubscription<WebSocketConnectionStatus> _statusSubscription;

  void refresh() => _service.sendListManagedTerminals();

  /// Sends ADD_ACCOUNT. Returns false when there is no live connection.
  bool addAccount(AddAccountRequest request) {
    final sent = _service.sendAddAccount(request);
    if (sent) state = state.copyWith(clearLastError: true);
    return sent;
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
      case BridgeErrorMessage(:final code, :final detail) when kTerminalManagementErrorCodes.contains(code):
        state = state.copyWith(
          lastError: detail ?? code,
          available: code == 'PROVISIONING_UNAVAILABLE' ? false : null,
        );
      default:
        break;
    }
  }

  @override
  void dispose() {
    _messageSubscription.cancel();
    _statusSubscription.cancel();
    super.dispose();
  }
}
