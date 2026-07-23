import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/account_info.dart';
import '../../../core/models/basket_control.dart';
import '../../../core/models/basket_status.dart';
import '../../../core/models/bridge_inbound_message.dart';
import '../../../core/models/broker_profile.dart';
import '../../../core/models/close_position.dart';
import '../../../core/models/deploy_strategy_x.dart';
import '../../../core/models/execute_order.dart';
import '../../../core/models/message_type.dart';
import '../../../core/models/set_global_breakeven.dart';
import '../../../core/models/tick.dart';
import '../../../core/models/trade_mode.dart';
import '../../../core/models/trade_update.dart';
import '../../../core/network/websocket_service.dart';
import '../../../core/security/nonce_generator.dart';
import 'dashboard_state.dart';

/// Bridges the raw WebSocketService streams into UI-friendly dashboard
/// state, and exposes the user-driven selections (mode, risk). The broker
/// profile is auto-detected from ACCOUNT_INFO broadcasts, not user-driven.
class DashboardNotifier extends StateNotifier<DashboardState> {
  DashboardNotifier(this._webSocketService, {NonceGenerator? nonceGenerator})
      : _nonceGenerator = nonceGenerator ?? NonceGenerator(),
        super(const DashboardState()) {
    _statusSubscription = _webSocketService.statusStream.listen((status) {
      state = state.copyWith(connectionStatus: status);
    });
    _errorSubscription = _webSocketService.errorStream.listen((error) {
      state = state.copyWith(lastConnectionError: error);
    });
    _messageSubscription = _webSocketService.messages.listen(_handleMessage);
  }

  final WebSocketService _webSocketService;
  final NonceGenerator _nonceGenerator;
  late final StreamSubscription<dynamic> _statusSubscription;
  late final StreamSubscription<dynamic> _errorSubscription;
  late final StreamSubscription<dynamic> _messageSubscription;

  void setMode(TradeMode mode) => state = state.copyWith(mode: mode);

  void setRiskPreset(double percent) => state = state.copyWith(riskPresetPercent: percent);

  void dismissOrderFeedback() => state = state.copyWith(lastOrderFeedback: null);

  /// Force-closes a position this EA owns (used for the "Close Runner"
  /// action -- restricted to tranche C rows at the UI level, not the wire
  /// level). Returns false without sending if there is no live connection.
  bool closeRunner(int ticket) {
    final sent = _webSocketService.sendClosePosition(ClosePositionPayload(ticket: ticket).toJson());
    if (!sent) {
      state = state.copyWith(
        lastOrderFeedback: const OrderFeedback(success: false, message: 'Not connected to the bridge'),
      );
    }
    return sent;
  }

  /// Toggles the EA's GlobalBreakevenManager. Updates state optimistically;
  /// the next BASKET_STATUS broadcast reconciles it with the EA's actual state.
  void setGlobalBreakeven(bool enabled) {
    final sent = _webSocketService.sendSetGlobalBreakeven(SetGlobalBreakevenPayload(enabled: enabled).toJson());
    if (!sent) {
      state = state.copyWith(
        lastOrderFeedback: const OrderFeedback(success: false, message: 'Not connected to the bridge'),
      );
      return;
    }
    state = state.copyWith(globalBreakevenEnabled: enabled);
  }

  /// Cancels every pending order this EA owns. Returns false without
  /// sending if there is no live connection.
  bool cancelPendings() => _sendOrReportDisconnected(_webSocketService.sendCancelPendings);

  /// Force-closes every open position this EA owns.
  bool closeAllPositions() => _sendOrReportDisconnected(_webSocketService.sendCloseAll);

  /// CANCEL_PENDINGS + CLOSE_ALL in one call -- the whole-basket kill switch.
  bool nukeAll() => _sendOrReportDisconnected(_webSocketService.sendNukeAll);

  /// Arms/disarms the EA's basket-target auto-flatten rule. Updates state
  /// optimistically -- there is no broadcast that reconciles this back (see
  /// DashboardState.basketTargetEnabled's doc comment).
  bool setBasketTarget({required bool enabled, double? targetMoney}) {
    final sent = _sendOrReportDisconnected(
      () => _webSocketService.sendSetBasketTarget(SetBasketTargetPayload(enabled: enabled, targetMoney: targetMoney).toJson()),
    );
    if (sent) {
      state = state.copyWith(basketTargetEnabled: enabled, basketTargetMoney: targetMoney);
    }
    return sent;
  }

  /// Arms/disarms the EA's basket equity-trail auto-flatten rule. Same
  /// optimistic-state caveat as [setBasketTarget].
  bool setBasketEquityTrail({required bool enabled, double? trailMoney}) {
    final sent = _sendOrReportDisconnected(
      () => _webSocketService
          .sendSetBasketEquityTrail(SetBasketEquityTrailPayload(enabled: enabled, trailMoney: trailMoney).toJson()),
    );
    if (sent) {
      state = state.copyWith(basketEquityTrailEnabled: enabled, basketEquityTrailMoney: trailMoney);
    }
    return sent;
  }

  /// One-shot: partially closes [percent] of every open position's volume.
  bool scaleOut(double percent) =>
      _sendOrReportDisconnected(() => _webSocketService.sendScaleOut(ScaleOutPayload(percent: percent).toJson()));

  /// Arms/disarms the EA's per-position max-age auto-close rule.
  bool setTimeExitRule({required bool enabled, int? maxMinutesOpen}) {
    final sent = _sendOrReportDisconnected(
      () => _webSocketService
          .sendSetTimeExitRule(SetTimeExitRulePayload(enabled: enabled, maxMinutesOpen: maxMinutesOpen).toJson()),
    );
    if (sent) {
      state = state.copyWith(timeExitEnabled: enabled, timeExitMaxMinutes: maxMinutesOpen);
    }
    return sent;
  }

  bool _sendOrReportDisconnected(bool Function() send) {
    final sent = send();
    if (!sent) {
      state = state.copyWith(
        lastOrderFeedback: const OrderFeedback(success: false, message: 'Not connected to the bridge'),
      );
    }
    return sent;
  }

  /// Signs and sends an EXECUTE_ORDER envelope. Returns the generated
  /// orderId so the caller can correlate it against later ACK/ERROR/
  /// TRADE_UPDATE messages, or null if there is no live connection.
  String? submitOrder({
    required String symbol,
    required OrderSide side,
    required double volume,
    required double stopLoss,
    double? takeProfit,
    String? comment,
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
    );
    final sent = _webSocketService.sendExecuteOrder(payload.toJson());
    if (!sent) {
      state = state.copyWith(
        lastOrderFeedback: const OrderFeedback(success: false, message: 'Not connected to the bridge'),
      );
      return null;
    }
    return orderId;
  }

  /// Signs and sends a DEPLOY_STRATEGY_X envelope. Returns the generated
  /// deployId so the caller can correlate it against later ACK/ERROR/
  /// TRADE_UPDATE messages, or null if there is no live connection.
  String? deployStrategyXGrid({
    required String symbol,
    required OrderSide direction,
    required double rangeStart,
    required double rangeEnd,
    required int gridLevels,
    required double outerSL,
    required double totalRiskPercent,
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
    );
    final sent = _webSocketService.sendDeployStrategyX(payload.toJson());
    if (!sent) {
      state = state.copyWith(
        lastOrderFeedback: const OrderFeedback(success: false, message: 'Not connected to the bridge'),
      );
      return null;
    }
    return deployId;
  }

  void _handleMessage(BridgeInboundMessage message) {
    switch (message) {
      case BridgeBroadcastMessage(:final type, :final payload) when type == MessageType.accountInfo:
        final info = AccountInfoPayload.fromJson(payload);
        state = state.copyWith(
          balance: info.balance,
          equity: info.equity,
          spread: info.spread,
          currency: info.currency,
          symbolInfo: info.symbolInfo,
          detectedBrokerProfile: BrokerProfile.fromAccountCompany(info.broker),
          brokerCompanyRaw: info.broker,
        );
      case BridgeBroadcastMessage(:final type, :final payload) when type == MessageType.tick:
        state = state.copyWith(latestTick: TickPayload.fromJson(payload));
      case BridgeBroadcastMessage(:final type, :final payload) when type == MessageType.tradeUpdate:
        final update = TradeUpdatePayload.fromJson(payload);
        final updated = [update, ...state.recentTradeUpdates];
        state = state.copyWith(
          recentTradeUpdates: updated.length > DashboardState.maxRecentTradeUpdates
              ? updated.sublist(0, DashboardState.maxRecentTradeUpdates)
              : updated,
        );
      case BridgeBroadcastMessage(:final type, :final payload) when type == MessageType.basketStatus:
        final basketStatus = BasketStatusPayload.fromJson(payload);
        state = state.copyWith(basketStatus: basketStatus, globalBreakevenEnabled: basketStatus.breakevenEnabled);
      case AckMessage(:final ackType):
        state = state.copyWith(
          lastOrderFeedback: OrderFeedback(success: true, message: ackType == null ? 'Order accepted' : '$ackType accepted'),
        );
      case BridgeErrorMessage(:final code, :final detail):
        state = state.copyWith(
          lastOrderFeedback: OrderFeedback(success: false, message: detail == null ? code : '$code: $detail'),
        );
      case BridgeBroadcastMessage():
      case UnknownBridgeMessage():
        break;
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
