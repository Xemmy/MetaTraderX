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
    this.marginMode,
    this.hedgingSupported,
    this.marginSoCall,
    this.marginSoStopOut,
    this.marginSoMode,
    this.limitOrders,
    this.tradeMode,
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
      marginMode: json['marginMode'] as String?,
      hedgingSupported: json['hedgingSupported'] as bool?,
      marginSoCall: (json['marginSoCall'] as num?)?.toDouble(),
      marginSoStopOut: (json['marginSoStopOut'] as num?)?.toDouble(),
      marginSoMode: json['marginSoMode'] as String?,
      limitOrders: json['limitOrders'] as int?,
      tradeMode: json['tradeMode'] as String?,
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

  /// ACCOUNT_MARGIN_MODE: `HEDGING`, `NETTING`, `EXCHANGE` or `UNKNOWN`.
  /// Null against an older EA build that predates the field.
  final String? marginMode;

  /// Whether this account can hold opposite positions on one symbol, i.e.
  /// whether a hedge is even possible here. Null when unknown.
  final bool? hedgingSupported;

  /// ACCOUNT_MARGIN_SO_CALL / ACCOUNT_MARGIN_SO_SO: the broker's margin-call
  /// and stop-out levels, in percent of margin when [marginSoMode] is
  /// `PERCENT` or in account currency when it is `MONEY`. Null against an EA
  /// build older than 4.20.
  final double? marginSoCall;
  final double? marginSoStopOut;

  /// `PERCENT` or `MONEY`; see [marginSoStopOut].
  final String? marginSoMode;

  /// ACCOUNT_LIMIT_ORDERS: the broker's cap on pending orders, 0 meaning no
  /// limit. Null when unknown (older EA build).
  final int? limitOrders;

  /// ACCOUNT_TRADE_MODE: `DEMO`, `CONTEST` or `REAL`. Null against an EA
  /// build older than 4.23, which the badge shows as unknown.
  final String? tradeMode;

  /// True for a demo or contest account (no real money at stake), false for
  /// a real one, null when the EA didn't say.
  bool? get isDemo => switch (tradeMode) {
        'DEMO' || 'CONTEST' => true,
        'REAL' => false,
        _ => null,
      };

  /// Whether the Rescue Hedge control may be offered at all.
  ///
  /// Fails CLOSED on null: an older EA build that doesn't report its margin
  /// mode leaves us unable to predict what an opposite-side order would do,
  /// and firing one blind is exactly the silently-different behaviour the
  /// gate exists to prevent. Every other unknown in this app fails open;
  /// this one must not.
  bool get canHedge => hedgingSupported == true;

  /// Why hedging is unavailable, or null when it is available. Drives the
  /// disabled control's label so the user is told which case they are in.
  String? get hedgeUnavailableReason {
    if (canHedge) return null;
    switch (marginMode) {
      case 'NETTING':
        return 'This is a netting account: a sell against your buy would '
            'close it, not hedge it.';
      case 'EXCHANGE':
        return 'This is an exchange-mode account: it holds one net position '
            'per symbol, so a hedge cannot be opened alongside.';
      default:
        return 'The account margin mode is unknown — update and restart '
            'the EA so it can report whether hedging is supported.';
    }
  }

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
        if (marginMode != null) 'marginMode': marginMode,
        if (hedgingSupported != null) 'hedgingSupported': hedgingSupported,
        if (marginSoCall != null) 'marginSoCall': marginSoCall,
        if (marginSoStopOut != null) 'marginSoStopOut': marginSoStopOut,
        if (marginSoMode != null) 'marginSoMode': marginSoMode,
        if (limitOrders != null) 'limitOrders': limitOrders,
        if (tradeMode != null) 'tradeMode': tradeMode,
      };
}
