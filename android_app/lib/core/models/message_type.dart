/// Wire message types shared with vps_bridge's JSON schemas
/// (src/schemas/types.ts). Values must match exactly.
enum MessageType {
  accountInfo('ACCOUNT_INFO'),
  executeOrder('EXECUTE_ORDER'),
  tradeUpdate('TRADE_UPDATE'),
  tick('TICK'),
  basketStatus('BASKET_STATUS');

  const MessageType(this.wireValue);

  final String wireValue;

  static MessageType? fromWireValue(String? value) {
    for (final type in MessageType.values) {
      if (type.wireValue == value) return type;
    }
    return null;
  }
}
