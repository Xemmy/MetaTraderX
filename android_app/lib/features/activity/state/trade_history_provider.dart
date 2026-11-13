import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/bridge_inbound_message.dart';
import '../../../core/models/message_type.dart';
import '../../../core/models/trade_history.dart';
import '../../../core/network/websocket_service.dart';
import '../../dashboard/providers/dashboard_providers.dart';

/// The last TRADE_HISTORY reply. The bridge answers one account at a time,
/// so [TradeHistory.accountId] says which account the entries belong to.
final tradeHistoryProvider = StateNotifierProvider<TradeHistoryNotifier, TradeHistory>((ref) {
  return TradeHistoryNotifier(ref.watch(webSocketServiceProvider));
});

class TradeHistoryNotifier extends StateNotifier<TradeHistory> {
  TradeHistoryNotifier(this._service) : super(TradeHistory.empty) {
    _subscription = _service.messages.listen((message) {
      try {
        if (message is BridgeBroadcastMessage && message.type == MessageType.tradeHistory) {
          state = TradeHistory.fromJson(message.payload);
        }
      } catch (error, stackTrace) {
        debugPrint('TradeHistoryNotifier: dropped an unparseable frame: $error\n$stackTrace');
      }
    });
  }

  final WebSocketService _service;
  late final StreamSubscription<dynamic> _subscription;

  /// Asks the bridge for the newest journal entries of [accountId].
  /// Returns false when the socket could not send.
  bool request({String? accountId, int limit = 1000}) => _service.sendGetTradeHistory(accountId: accountId, limit: limit);

  @override
  void dispose() {
    _subscription.cancel();
    super.dispose();
  }
}
