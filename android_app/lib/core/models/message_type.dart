/// Wire message types shared with vps_bridge's JSON schemas
/// (src/schemas/types.ts). Values must match exactly.
enum MessageType {
  accountInfo('ACCOUNT_INFO'),
  executeOrder('EXECUTE_ORDER'),
  tradeUpdate('TRADE_UPDATE'),
  tick('TICK'),
  basketStatus('BASKET_STATUS'),
  emergencyHalt('EMERGENCY_HALT'),
  marketRegime('MARKET_REGIME'),

  /// Bridge's point-to-point reply to a GET_REGIME_SNAPSHOT request (Smart
  /// Strategy Recommendation Engine) -- unlike every other value here it
  /// isn't an EA broadcast, it answers one request from this app.
  regimeSnapshot('REGIME_SNAPSHOT');

  const MessageType(this.wireValue);

  final String wireValue;

  static MessageType? fromWireValue(String? value) {
    for (final type in MessageType.values) {
      if (type.wireValue == value) return type;
    }
    return null;
  }
}
