import 'execute_order.dart';

/// One symbol/side pair extracted from a trade-text sentence (matches
/// vps_bridge's TradeIntentTrade, src/schemas/types.ts). [symbolText] is
/// what the trader actually typed for this leg, kept verbatim so an
/// unresolved entry can still be shown honestly. [symbolGuess] is the
/// model's own canonical guess and is advisory only -- the app resolves the
/// real broker symbol itself via SymbolCatalog (see
/// core/utils/trade_text_symbol_aliases.dart), never trusting this field
/// directly (docs/TEXT_TO_TRADES_PLAN.md's "safety invariants": the model
/// extracts intent only).
class TradeIntentTrade {
  const TradeIntentTrade({required this.symbolText, required this.symbolGuess, required this.side});

  factory TradeIntentTrade.fromJson(Map<String, dynamic> json) {
    return TradeIntentTrade(
      symbolText: json['symbolText'] as String? ?? '',
      symbolGuess: json['symbolGuess'] as String? ?? '',
      side: (json['side'] as String?) == 'SELL' ? OrderSide.sell : OrderSide.buy,
    );
  }

  final String symbolText;
  final String symbolGuess;
  final OrderSide side;
}

/// How the trader expressed risk in their sentence -- a percent of balance
/// directly, or a money amount the app must convert (see
/// core/utils/trade_text_planner.dart's money->percent conversion).
enum TradeIntentRiskKind {
  percent,
  money;

  static TradeIntentRiskKind fromWireValue(String? value) => value == 'money' ? money : percent;
}

/// Whether [TradeIntentPayload.riskValue] applies to each leg independently
/// or is split across the whole batch.
enum TradeIntentRiskScope {
  perTrade,
  total;

  static TradeIntentRiskScope fromWireValue(String? value) => value == 'total' ? total : perTrade;
}

/// Bridge->app reply to PARSE_TRADE_TEXT (matches vps_bridge's
/// TradeIntentPayload, src/schemas/types.ts). Carries intent only -- symbols,
/// sides, and the risk expression -- and deliberately no price, lot size, or
/// stop: every number that reaches the wire as a DEPLOY_STRATEGY_X is
/// computed by this app's own tested code from this intent, never by the
/// model. [unresolved] lists phrases the model could not map to a symbol or
/// side; the app shows these, never guesses them away.
class TradeIntentPayload {
  const TradeIntentPayload({
    required this.trades,
    required this.riskKind,
    required this.riskValue,
    required this.riskScope,
    this.currency,
    this.unresolved = const [],
    this.notes,
  });

  factory TradeIntentPayload.fromJson(Map<String, dynamic> json) {
    final riskJson = (json['risk'] as Map?)?.cast<String, dynamic>();
    return TradeIntentPayload(
      trades: [
        for (final entry in (json['trades'] as List? ?? const []))
          if (entry is Map) TradeIntentTrade.fromJson(entry.cast<String, dynamic>()),
      ],
      riskKind: TradeIntentRiskKind.fromWireValue(riskJson?['kind'] as String?),
      riskValue: (riskJson?['value'] as num?)?.toDouble() ?? 0,
      riskScope: TradeIntentRiskScope.fromWireValue(json['riskScope'] as String?),
      currency: json['currency'] as String?,
      unresolved: [
        for (final phrase in (json['unresolved'] as List? ?? const []))
          if (phrase is String) phrase,
      ],
      notes: json['notes'] as String?,
    );
  }

  final List<TradeIntentTrade> trades;
  final TradeIntentRiskKind riskKind;
  final double riskValue;
  final TradeIntentRiskScope riskScope;
  final String? currency;
  final List<String> unresolved;
  final String? notes;
}
