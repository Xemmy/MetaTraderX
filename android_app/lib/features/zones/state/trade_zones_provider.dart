import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/bridge_inbound_message.dart';
import '../../../core/models/deploy_trade_zone.dart';
import '../../../core/models/message_type.dart';
import '../../../core/models/trade_zones_status.dart';
import '../../../core/network/websocket_service.dart';
import '../../dashboard/providers/dashboard_providers.dart';

/// The latest TRADE_ZONES_STATUS per account id. An account with no entry has
/// not sent one: either its EA predates Zones, or it has not connected yet.
/// Same shape as the trading plan's provider -- its own socket listener, so
/// Zones never grows DashboardNotifier.
final tradeZonesProvider = StateNotifierProvider<TradeZonesNotifier, Map<String, TradeZonesStatus>>((ref) {
  return TradeZonesNotifier(ref.watch(webSocketServiceProvider));
});

/// The selected account's zones, or null when its EA has not reported any
/// (null is "Zones are not available here", an empty list is "none yet").
final selectedTradeZonesProvider = Provider<TradeZonesStatus?>((ref) {
  final accountId = ref.watch(dashboardProvider.select((s) => s.selectedAccountId));
  if (accountId == null) return null;
  return ref.watch(tradeZonesProvider.select((all) => all[accountId]));
});

class TradeZonesNotifier extends StateNotifier<Map<String, TradeZonesStatus>> {
  TradeZonesNotifier(this._service) : super(const {}) {
    _subscription = _service.messages.listen((message) {
      try {
        if (message is BridgeBroadcastMessage && message.type == MessageType.tradeZonesStatus) {
          final accountId = message.accountId;
          if (accountId == null || accountId.isEmpty) return;
          state = {...state, accountId: TradeZonesStatus.fromJson(message.payload)};
        }
      } catch (error, stackTrace) {
        debugPrint('TradeZonesNotifier: dropped an unparseable frame: $error\n$stackTrace');
      }
    });
  }

  final WebSocketService _service;
  late final StreamSubscription<dynamic> _subscription;

  /// Each returns false when the socket could not send. The list is never
  /// updated optimistically: the EA's next status is the only thing that
  /// changes what is shown, so a card never claims something the EA did not do.
  bool deploy(String? accountId, DeployTradeZonePayload payload) => _service.sendDeployTradeZone(payload.toJson(), accountId: accountId);

  bool pause(String? accountId, String zoneId) => _service.sendPauseTradeZone(TradeZoneCommandPayload(zoneId: zoneId).toJson(), accountId: accountId);

  bool resume(String? accountId, String zoneId) => _service.sendResumeTradeZone(TradeZoneCommandPayload(zoneId: zoneId).toJson(), accountId: accountId);

  bool remove(String? accountId, String zoneId, {bool closePositions = false}) =>
      _service.sendRemoveTradeZone(TradeZoneCommandPayload(zoneId: zoneId, closePositions: closePositions).toJson(), accountId: accountId);

  @override
  void dispose() {
    _subscription.cancel();
    super.dispose();
  }
}
