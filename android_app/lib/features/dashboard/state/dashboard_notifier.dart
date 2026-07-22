import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/account_info.dart';
import '../../../core/models/bridge_inbound_message.dart';
import '../../../core/models/broker_profile.dart';
import '../../../core/models/message_type.dart';
import '../../../core/models/trade_mode.dart';
import '../../../core/network/websocket_service.dart';
import 'dashboard_state.dart';

/// Bridges the raw WebSocketService streams into UI-friendly dashboard
/// state, and exposes the user-driven selections (mode, risk). The broker
/// profile is auto-detected from ACCOUNT_INFO broadcasts, not user-driven.
class DashboardNotifier extends StateNotifier<DashboardState> {
  DashboardNotifier(this._webSocketService) : super(const DashboardState()) {
    _statusSubscription = _webSocketService.statusStream.listen((status) {
      state = state.copyWith(connectionStatus: status);
    });
    _errorSubscription = _webSocketService.errorStream.listen((error) {
      state = state.copyWith(lastConnectionError: error);
    });
    _messageSubscription = _webSocketService.messages.listen(_handleMessage);
  }

  final WebSocketService _webSocketService;
  late final StreamSubscription<dynamic> _statusSubscription;
  late final StreamSubscription<dynamic> _errorSubscription;
  late final StreamSubscription<dynamic> _messageSubscription;

  void setMode(TradeMode mode) => state = state.copyWith(mode: mode);

  void setRiskPreset(double percent) => state = state.copyWith(riskPresetPercent: percent);

  void _handleMessage(BridgeInboundMessage message) {
    if (message is BridgeBroadcastMessage && message.type == MessageType.accountInfo) {
      final info = AccountInfoPayload.fromJson(message.payload);
      state = state.copyWith(
        balance: info.balance,
        equity: info.equity,
        spread: info.spread,
        currency: info.currency,
        detectedBrokerProfile: BrokerProfile.fromAccountCompany(info.broker),
        brokerCompanyRaw: info.broker,
      );
    }
  }

  @override
  void dispose() {
    _statusSubscription.cancel();
    _errorSubscription.cancel();
    _messageSubscription.cancel();
    super.dispose();
  }
}
