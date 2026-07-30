import 'symbol_info.dart';

/// Mirrors vps_bridge's ACCOUNT_INFO JSON schema
/// (src/schemas/accountInfo.schema.ts), plus two fields the EA actually
/// sends that aren't part of that schema (the bridge doesn't validate its
/// own outbound broadcasts, so extra fields are safe): `spread`, and a
/// nested `symbol` block with the EA's attached chart symbol's specs
/// (BridgeEA.mq5's `BuildAccountInfoJson`).
class AccountInfoPayload {
  const AccountInfoPayload({
    required this.broker,
    required this.accountId,
    required this.balance,
    required this.equity,
    required this.currency,
    required this.leverage,
    required this.server,
    this.spread,
    this.symbolInfo,
    this.marginFree,
  });

  factory AccountInfoPayload.fromJson(Map<String, dynamic> json) {
    final symbolJson = json['symbol'];
    return AccountInfoPayload(
      broker: json['broker'] as String,
      accountId: json['accountId'] as String,
      balance: (json['balance'] as num).toDouble(),
      equity: (json['equity'] as num).toDouble(),
      currency: json['currency'] as String,
      leverage: json['leverage'] as int,
      server: json['server'] as String,
      spread: (json['spread'] as num?)?.toDouble(),
      symbolInfo: symbolJson is Map
          ? SymbolInfo.fromJson(symbolJson.cast<String, dynamic>())
          : null,
      marginFree: (json['marginFree'] as num?)?.toDouble(),
    );
  }

  final String broker;
  final String accountId;
  final double balance;
  final double equity;
  final String currency;
  final int leverage;
  final String server;
  final double? spread;
  final SymbolInfo? symbolInfo;

  /// ACCOUNT_MARGIN_FREE (Phase RISK), as last reported by the EA. Null
  /// against an older EA build that doesn't send it yet.
  final double? marginFree;

  Map<String, Object?> toJson() => {
        'broker': broker,
        'accountId': accountId,
        'balance': balance,
        'equity': equity,
        'currency': currency,
        'leverage': leverage,
        'server': server,
        if (spread != null) 'spread': spread,
        if (marginFree != null) 'marginFree': marginFree,
      };
}
