import 'grid_calculator.dart';
import 'trade_text_symbol_aliases.dart';
import '../models/broker_symbol.dart';
import '../models/market_regime.dart';
import '../models/symbol_category.dart';
import '../models/tick.dart';
import '../models/trade_intent.dart';
import '../settings/grid_preset_repository.dart';

/// Where one trade-text leg stands on the way to a reviewable
/// DEPLOY_STRATEGY_X card. Ordered roughly by how far along the leg is;
/// [ready] is the only status [TradeTextTradePlan.isReady] accepts.
enum TradeTextTradeStatus {
  /// The model's phrase could not be matched to a real symbol on this
  /// broker (docs/TEXT_TO_TRADES_PLAN.md's "Unresolvable input is shown,
  /// never guessed"). Excluded from the batch.
  unresolved,

  /// The symbol resolved, but the whole batch can't be sized yet -- a
  /// currency mismatch or an unknown balance for a money-denominated risk
  /// expression. See [TradeTextPlanBatch.currencyMismatch]/[blockedReason].
  blocked,

  /// Resolved and sizeable, but this account hasn't streamed a live
  /// bid/ask for it yet (Multi-Symbol Price Streaming hasn't caught up).
  waitingForPrice,

  /// Has a price but no ATR reading yet -- the EA's MARKET_REGIME broadcast
  /// for this symbol hasn't arrived (or this symbol was only just
  /// subscribed).
  waitingForAtr,

  /// The computed ladder's outer stop failed [validateGridOuterStopLoss] --
  /// should not happen in practice (the same geometry the Grid form itself
  /// builds), but shown rather than silently dropped if it ever does.
  invalidGeometry,

  /// Fully priced, sized, and validated -- ready to show on the
  /// confirmation card and, on Confirm, to send as a DEPLOY_STRATEGY_X.
  ready,
}

/// One resolved (or not) leg of a parsed trade-text batch, plus everything
/// needed to render its row on the confirmation card.
class TradeTextTradePlan {
  const TradeTextTradePlan({
    required this.intentIndex,
    required this.intent,
    required this.status,
    this.resolvedSymbol,
    this.category,
    this.preset,
    this.totalRiskPercent,
    this.errorMessage,
  });

  /// Index into the original [TradeIntentPayload.trades] list -- stable
  /// identity for this leg across rebuilds (a plan list is rebuilt fresh
  /// every time live price/ATR data changes).
  final int intentIndex;
  final TradeIntentTrade intent;
  final TradeTextTradeStatus status;
  final BrokerSymbol? resolvedSymbol;
  final SymbolCategory? category;

  /// The ladder this leg would deploy -- only set once [status] is [ready].
  final ScalpGridPreset? preset;

  /// This leg's own share of risk, already resolved from the intent's money
  /// or percent expression and clamped to the schema bound -- only set once
  /// [status] is [ready].
  final double? totalRiskPercent;

  /// Human-readable reason for [blocked]/[invalidGeometry], shown verbatim
  /// on the card row.
  final String? errorMessage;

  bool get isReady => status == TradeTextTradeStatus.ready;
}

/// Everything the confirmation card needs for one parsed sentence: every
/// leg's resolution state, the phrases nothing could be made of, and the
/// batch-wide risk total the locked design decision requires showing
/// (docs/TEXT_TO_TRADES_PLAN.md: "Show the combined total, let the trader
/// decide. Do not silently auto-scale.").
class TradeTextPlanBatch {
  const TradeTextPlanBatch({
    required this.plans,
    required this.unresolvedPhrases,
    required this.combinedRiskPercent,
    this.combinedRiskMoney,
    this.blockedReason,
    this.currencyMismatch,
  });

  final List<TradeTextTradePlan> plans;

  /// The model's own `unresolved` phrases plus every leg whose symbol
  /// couldn't be matched -- shown together as one honest "couldn't
  /// understand" list.
  final List<String> unresolvedPhrases;

  /// Sum of every [ready] leg's [TradeTextTradePlan.totalRiskPercent].
  final double combinedRiskPercent;

  /// [combinedRiskPercent] in account currency, or null while balance is
  /// unknown.
  final double? combinedRiskMoney;

  /// Set when nothing in the batch can be sized yet -- currently only "risk
  /// was given as money but balance isn't known". Distinct from
  /// [currencyMismatch], which is a hard rejection, not a wait state.
  final String? blockedReason;

  /// Set when the trader named a currency that doesn't match the account's
  /// -- a locked decision to reject rather than convert
  /// (docs/TEXT_TO_TRADES_PLAN.md: "No conversion (locked decision)").
  final String? currencyMismatch;

  List<TradeTextTradePlan> get readyPlans => [for (final p in plans) if (p.isReady) p];

  bool get hasBlockingIssue => blockedReason != null || currencyMismatch != null;
}

/// Turns a parsed [TradeIntentPayload] into a [TradeTextPlanBatch], doing
/// every bit of the deterministic math the plan requires stays app-side: no
/// price, lot size, or stop the model produced is ever used (it produced
/// none) -- everything here is computed the same way the Grid form computes
/// it, reusing [buildScalpGridPreset]/[validateGridOuterStopLoss] rather than
/// reimplementing them.
///
/// Pure and side-effect-free: callers (the confirmation card's `build()`)
/// call this fresh on every rebuild, so a live ATR/price arriving just
/// re-renders the card with an updated status -- no separate "recompute"
/// step to remember to call.
TradeTextPlanBatch buildTradeTextPlanBatch({
  required TradeIntentPayload intent,
  required double? balance,
  required String? accountCurrency,
  required SymbolCatalog symbolCatalog,
  required MarketRegimeStatus? Function(String symbol) regimeForSymbol,
  required TickPayload? Function(String symbol) tickForSymbol,
  required GridPresetBook presetBook,
}) {
  String? currencyMismatch;
  final intentCurrency = intent.currency?.trim();
  if (intentCurrency != null && intentCurrency.isNotEmpty && accountCurrency != null && accountCurrency.isNotEmpty) {
    if (intentCurrency.toUpperCase() != accountCurrency.toUpperCase()) {
      currencyMismatch =
          'This account trades in $accountCurrency, not $intentCurrency. No conversion is done -- '
          'state risk in $accountCurrency or as a percent instead.';
    }
  }

  String? blockedReason;
  double? resolvedPercent;
  if (intent.riskKind == TradeIntentRiskKind.percent) {
    resolvedPercent = intent.riskValue;
  } else if (balance != null && balance > 0) {
    resolvedPercent = intent.riskValue / balance * 100;
  } else {
    blockedReason = "Risk was given as a money amount but this account's balance isn't known yet.";
  }

  final tradeCount = intent.trades.length;
  final unresolvedPhrases = <String>[...intent.unresolved];
  final plans = <TradeTextTradePlan>[];

  for (var i = 0; i < tradeCount; i++) {
    final trade = intent.trades[i];
    final resolved = resolveTradeTextSymbol(trade.symbolText, symbolCatalog, modelGuess: trade.symbolGuess);
    if (resolved == null) {
      unresolvedPhrases.add(trade.symbolText);
      plans.add(TradeTextTradePlan(intentIndex: i, intent: trade, status: TradeTextTradeStatus.unresolved));
      continue;
    }

    final category = categorize(resolved);

    if (currencyMismatch != null || blockedReason != null) {
      plans.add(TradeTextTradePlan(
        intentIndex: i,
        intent: trade,
        status: TradeTextTradeStatus.blocked,
        resolvedSymbol: resolved,
        category: category,
        errorMessage: currencyMismatch ?? blockedReason,
      ));
      continue;
    }

    final tick = tickForSymbol(resolved.broker);
    if (tick == null || tick.bid <= 0 || tick.ask <= 0) {
      plans.add(TradeTextTradePlan(
        intentIndex: i,
        intent: trade,
        status: TradeTextTradeStatus.waitingForPrice,
        resolvedSymbol: resolved,
        category: category,
      ));
      continue;
    }

    final regime = regimeForSymbol(resolved.broker);
    if (regime == null || regime.atr <= 0) {
      plans.add(TradeTextTradePlan(
        intentIndex: i,
        intent: trade,
        status: TradeTextTradeStatus.waitingForAtr,
        resolvedSymbol: resolved,
        category: category,
      ));
      continue;
    }

    final config = presetBook.forCategory(category);
    // resolvedPercent is guaranteed non-null here: the blockedReason arm
    // above already handled the only case it can be null.
    final rawPercent = intent.riskScope == TradeIntentRiskScope.total ? resolvedPercent! / tradeCount : resolvedPercent!;
    // Schema bound is `exclusiveMinimum: 0, maximum: 20` -- the risk value
    // is already required positive by tradeIntent.schema.ts, this only
    // guards the upper end and a division-to-zero edge case.
    final clampedPercent = rawPercent <= 0 ? 0.01 : (rawPercent > 20 ? 20.0 : rawPercent);

    late final ScalpGridPreset preset;
    try {
      preset = buildScalpGridPreset(
        atr: regime.atr,
        bid: tick.bid,
        ask: tick.ask,
        direction: trade.side,
        gridLevels: config.gridLevels,
        stepAtrMultiplier: config.stepAtrMultiplier,
        slAtrMultiplier: config.slAtrMultiplier,
      );
    } on ArgumentError {
      plans.add(TradeTextTradePlan(
        intentIndex: i,
        intent: trade,
        status: TradeTextTradeStatus.invalidGeometry,
        resolvedSymbol: resolved,
        category: category,
        errorMessage: 'Could not build a ladder for this symbol from the current price/ATR.',
      ));
      continue;
    }

    final geometryError = validateGridOuterStopLoss(
      direction: trade.side,
      outerStopLoss: preset.outerStopLoss,
      rangeStart: preset.rangeStart,
      rangeEnd: preset.rangeEnd,
    );
    if (geometryError != null) {
      plans.add(TradeTextTradePlan(
        intentIndex: i,
        intent: trade,
        status: TradeTextTradeStatus.invalidGeometry,
        resolvedSymbol: resolved,
        category: category,
        errorMessage: geometryError,
      ));
      continue;
    }

    plans.add(TradeTextTradePlan(
      intentIndex: i,
      intent: trade,
      status: TradeTextTradeStatus.ready,
      resolvedSymbol: resolved,
      category: category,
      preset: preset,
      totalRiskPercent: clampedPercent,
    ));
  }

  final combinedRiskPercent = plans.fold<double>(0, (sum, p) => sum + (p.totalRiskPercent ?? 0));
  final combinedRiskMoney = (balance != null && balance > 0) ? balance * (combinedRiskPercent / 100) : null;

  return TradeTextPlanBatch(
    plans: plans,
    unresolvedPhrases: unresolvedPhrases,
    combinedRiskPercent: combinedRiskPercent,
    combinedRiskMoney: combinedRiskMoney,
    blockedReason: blockedReason,
    currencyMismatch: currencyMismatch,
  );
}
