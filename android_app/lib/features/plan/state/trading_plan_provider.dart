import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/bridge_inbound_message.dart';
import '../../../core/models/message_type.dart';
import '../../../core/models/trading_plan.dart';
import '../../../core/network/websocket_service.dart';
import '../../dashboard/providers/dashboard_providers.dart';

/// The latest TRADING_PLAN_STATE per account id. An account with no entry
/// has no plan on the bridge (or the bridge is too old to have plans).
final tradingPlanProvider = StateNotifierProvider<TradingPlanNotifier, Map<String, TradingPlanState>>((ref) {
  return TradingPlanNotifier(ref.watch(webSocketServiceProvider));
});

/// The selected account's plan state, or null.
final selectedTradingPlanProvider = Provider<TradingPlanState?>((ref) {
  final accountId = ref.watch(dashboardProvider.select((s) => s.selectedAccountId));
  if (accountId == null) return null;
  return ref.watch(tradingPlanProvider.select((plans) => plans[accountId]));
});

class TradingPlanNotifier extends StateNotifier<Map<String, TradingPlanState>> {
  TradingPlanNotifier(this._service) : super(const {}) {
    _subscription = _service.messages.listen((message) {
      try {
        if (message is BridgeBroadcastMessage && message.type == MessageType.tradingPlanState) {
          final plan = TradingPlanState.fromJson(message.payload);
          final accountId = plan.accountId.isNotEmpty ? plan.accountId : message.accountId;
          if (accountId == null || accountId.isEmpty) return;
          state = {...state, accountId: plan};
        }
      } catch (error, stackTrace) {
        debugPrint('TradingPlanNotifier: dropped an unparseable frame: $error\n$stackTrace');
      }
    });
  }

  final WebSocketService _service;
  late final StreamSubscription<dynamic> _subscription;

  /// Sends the whole plan for [accountId]. Returns false when the socket
  /// could not send. The bridge answers with a fresh state, which is what
  /// updates this provider -- the plan shown is always the one in force.
  bool save(String accountId, TradingPlanSettings plan) => _service.sendSetTradingPlan(plan.toWireJson(), accountId: accountId);

  @override
  void dispose() {
    _subscription.cancel();
    super.dispose();
  }
}
