/// Mirrors vps_bridge's ACCOUNT_INFO JSON schema
/// (src/schemas/accountInfo.schema.ts).
///
/// `spread` is not part of that schema (it's symbol-, not account-level)
/// but the bridge does not validate its own outbound broadcasts, so it's
/// read here optionally in anticipation of the EA including current-symbol
/// spread on future ACCOUNT_INFO updates.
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
  });

  factory AccountInfoPayload.fromJson(Map<String, dynamic> json) {
    return AccountInfoPayload(
      broker: json['broker'] as String,
      accountId: json['accountId'] as String,
      balance: (json['balance'] as num).toDouble(),
      equity: (json['equity'] as num).toDouble(),
      currency: json['currency'] as String,
      leverage: json['leverage'] as int,
      server: json['server'] as String,
      spread: (json['spread'] as num?)?.toDouble(),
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

  Map<String, Object?> toJson() => {
        'broker': broker,
        'accountId': accountId,
        'balance': balance,
        'equity': equity,
        'currency': currency,
        'leverage': leverage,
        'server': server,
        if (spread != null) 'spread': spread,
      };
}
