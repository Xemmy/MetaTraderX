import '../../../core/models/basket_status.dart';
import '../../../core/models/broker_profile.dart';
import '../../../core/models/symbol_info.dart';
import '../../../core/models/tick.dart';
import '../../../core/models/trade_mode.dart';
import '../../../core/models/trade_update.dart';
import '../../../core/network/connection_status.dart';

/// Sentinel used by [DashboardState.copyWith] to tell "no value passed,
/// keep the current one" apart from "explicitly clear this to null".
const Object _unset = Object();

/// Feedback for the most recently submitted order, from the bridge's
/// ACK/ERROR reply. Cleared once the user dismisses it.
class OrderFeedback {
  const OrderFeedback({required this.success, required this.message});

  final bool success;
  final String message;
}

/// Live state shown on the dashboard: connection health, account snapshot,
/// the EA's attached symbol/live price, recent trade activity, and the
/// trader's current mode/risk selections.
class DashboardState {
  const DashboardState({
    this.connectionStatus = WebSocketConnectionStatus.disconnected,
    this.lastConnectionError,
    this.mode = TradeMode.manualExecution,
    this.riskPresetPercent = defaultRiskPreset,
    this.detectedBrokerProfile,
    this.brokerCompanyRaw,
    this.balance,
    this.equity,
    this.spread,
    this.currency,
    this.symbolInfo,
    this.latestTick,
    this.recentTradeUpdates = const [],
    this.lastOrderFeedback,
    this.basketStatus,
    this.globalBreakevenEnabled = false,
    this.basketTargetEnabled = false,
    this.basketTargetMoney,
    this.basketEquityTrailEnabled = false,
    this.basketEquityTrailMoney,
    this.timeExitEnabled = false,
    this.timeExitMaxMinutes,
  });

  static const List<double> riskPresets = [0.5, 1.0, 2.0];
  static const double defaultRiskPreset = 1.0;
  static const int maxRecentTradeUpdates = 20;

  final WebSocketConnectionStatus connectionStatus;

  /// The most recent connection failure, if any -- e.g. a TLS handshake
  /// error, connection refused, or an unexpected close. Cleared once a
  /// connection actually succeeds. See WebSocketService.errorStream.
  final String? lastConnectionError;

  final TradeMode mode;
  final double riskPresetPercent;

  /// Null until the first ACCOUNT_INFO broadcast arrives from the bridge --
  /// there is no manual broker selection, only auto-detection.
  final BrokerProfile? detectedBrokerProfile;

  /// The EA's raw `AccountInfoString(ACCOUNT_COMPANY)` value, used for
  /// display when [detectedBrokerProfile] is [BrokerProfile.unknown].
  final String? brokerCompanyRaw;

  /// Null until the first ACCOUNT_INFO broadcast arrives from the bridge.
  final double? balance;
  final double? equity;
  final double? spread;
  final String? currency;

  /// Specs (point size, tick value, volume step, ...) for the EA's own
  /// attached chart symbol, from ACCOUNT_INFO's nested `symbol` block.
  /// There is no live data for any other symbol.
  final SymbolInfo? symbolInfo;

  /// The latest live bid/ask for [symbolInfo]'s symbol.
  final TickPayload? latestTick;

  /// Newest first, capped at [maxRecentTradeUpdates].
  final List<TradeUpdatePayload> recentTradeUpdates;

  final OrderFeedback? lastOrderFeedback;

  /// Null until the first BASKET_STATUS broadcast arrives -- i.e. until at
  /// least one of the EA's positions has been open at least once.
  final BasketStatusPayload? basketStatus;

  /// Optimistically set on toggle, then reconciled with
  /// [basketStatus]'s `breakevenEnabled` once a broadcast confirms it.
  final bool globalBreakevenEnabled;

  /// Basket Target / Basket Equity Trail / Time Exit Rule toggle state --
  /// unlike [globalBreakevenEnabled] there is no broadcast that reconciles
  /// these, so they're optimistic-only: set on the app's own SET_* command
  /// and never cleared by the EA. The first two are one-shot on the EA side
  /// (hitting the target/trail flattens the basket and disarms itself), so
  /// this toggle can go stale after it fires -- re-send to confirm the
  /// current state if that matters. Kept simple deliberately: adding a
  /// dedicated status broadcast for these was out of scope for this pass.
  final bool basketTargetEnabled;
  final double? basketTargetMoney;
  final bool basketEquityTrailEnabled;
  final double? basketEquityTrailMoney;
  final bool timeExitEnabled;
  final int? timeExitMaxMinutes;

  DashboardState copyWith({
    WebSocketConnectionStatus? connectionStatus,
    Object? lastConnectionError = _unset,
    TradeMode? mode,
    double? riskPresetPercent,
    BrokerProfile? detectedBrokerProfile,
    String? brokerCompanyRaw,
    double? balance,
    double? equity,
    double? spread,
    String? currency,
    SymbolInfo? symbolInfo,
    TickPayload? latestTick,
    List<TradeUpdatePayload>? recentTradeUpdates,
    Object? lastOrderFeedback = _unset,
    BasketStatusPayload? basketStatus,
    bool? globalBreakevenEnabled,
    bool? basketTargetEnabled,
    Object? basketTargetMoney = _unset,
    bool? basketEquityTrailEnabled,
    Object? basketEquityTrailMoney = _unset,
    bool? timeExitEnabled,
    Object? timeExitMaxMinutes = _unset,
  }) {
    return DashboardState(
      connectionStatus: connectionStatus ?? this.connectionStatus,
      lastConnectionError:
          identical(lastConnectionError, _unset) ? this.lastConnectionError : lastConnectionError as String?,
      mode: mode ?? this.mode,
      riskPresetPercent: riskPresetPercent ?? this.riskPresetPercent,
      detectedBrokerProfile: detectedBrokerProfile ?? this.detectedBrokerProfile,
      brokerCompanyRaw: brokerCompanyRaw ?? this.brokerCompanyRaw,
      balance: balance ?? this.balance,
      equity: equity ?? this.equity,
      spread: spread ?? this.spread,
      currency: currency ?? this.currency,
      symbolInfo: symbolInfo ?? this.symbolInfo,
      latestTick: latestTick ?? this.latestTick,
      recentTradeUpdates: recentTradeUpdates ?? this.recentTradeUpdates,
      lastOrderFeedback:
          identical(lastOrderFeedback, _unset) ? this.lastOrderFeedback : lastOrderFeedback as OrderFeedback?,
      basketStatus: basketStatus ?? this.basketStatus,
      globalBreakevenEnabled: globalBreakevenEnabled ?? this.globalBreakevenEnabled,
      basketTargetEnabled: basketTargetEnabled ?? this.basketTargetEnabled,
      basketTargetMoney:
          identical(basketTargetMoney, _unset) ? this.basketTargetMoney : basketTargetMoney as double?,
      basketEquityTrailEnabled: basketEquityTrailEnabled ?? this.basketEquityTrailEnabled,
      basketEquityTrailMoney: identical(basketEquityTrailMoney, _unset)
          ? this.basketEquityTrailMoney
          : basketEquityTrailMoney as double?,
      timeExitEnabled: timeExitEnabled ?? this.timeExitEnabled,
      timeExitMaxMinutes:
          identical(timeExitMaxMinutes, _unset) ? this.timeExitMaxMinutes : timeExitMaxMinutes as int?,
    );
  }
}
