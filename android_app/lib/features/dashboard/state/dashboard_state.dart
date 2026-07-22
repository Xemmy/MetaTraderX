import '../../../core/models/broker_profile.dart';
import '../../../core/models/trade_mode.dart';
import '../../../core/network/connection_status.dart';

/// Live state shown on the dashboard: connection health, account snapshot,
/// and the trader's current mode/risk selections.
class DashboardState {
  const DashboardState({
    this.connectionStatus = WebSocketConnectionStatus.disconnected,
    this.mode = TradeMode.manualExecution,
    this.riskPresetPercent = defaultRiskPreset,
    this.detectedBrokerProfile,
    this.brokerCompanyRaw,
    this.balance,
    this.equity,
    this.spread,
    this.currency,
  });

  static const List<double> riskPresets = [0.5, 1.0, 2.0];
  static const double defaultRiskPreset = 1.0;

  final WebSocketConnectionStatus connectionStatus;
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

  DashboardState copyWith({
    WebSocketConnectionStatus? connectionStatus,
    TradeMode? mode,
    double? riskPresetPercent,
    BrokerProfile? detectedBrokerProfile,
    String? brokerCompanyRaw,
    double? balance,
    double? equity,
    double? spread,
    String? currency,
  }) {
    return DashboardState(
      connectionStatus: connectionStatus ?? this.connectionStatus,
      mode: mode ?? this.mode,
      riskPresetPercent: riskPresetPercent ?? this.riskPresetPercent,
      detectedBrokerProfile: detectedBrokerProfile ?? this.detectedBrokerProfile,
      brokerCompanyRaw: brokerCompanyRaw ?? this.brokerCompanyRaw,
      balance: balance ?? this.balance,
      equity: equity ?? this.equity,
      spread: spread ?? this.spread,
      currency: currency ?? this.currency,
    );
  }
}
