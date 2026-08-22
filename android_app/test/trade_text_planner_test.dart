import 'package:android_app/core/models/broker_symbol.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/models/market_regime.dart';
import 'package:android_app/core/models/tick.dart';
import 'package:android_app/core/models/trade_intent.dart';
import 'package:android_app/core/settings/grid_preset_repository.dart';
import 'package:android_app/core/utils/grid_calculator.dart';
import 'package:android_app/core/utils/trade_text_planner.dart';
import 'package:flutter_test/flutter_test.dart';

final _presetBook = GridPresetBook.seeded();

final _catalog = const SymbolCatalog(
  symbols: [
    BrokerSymbol(broker: 'XAUUSD', canonical: 'XAUUSD'),
    BrokerSymbol(broker: 'EURUSD', canonical: 'EURUSD'),
    BrokerSymbol(broker: 'AUDUSD', canonical: 'AUDUSD'),
    BrokerSymbol(broker: 'USDJPY', canonical: 'USDJPY'),
  ],
  synced: true,
);

TickPayload _tick(String symbol, {double bid = 2400.0, double ask = 2400.2}) =>
    TickPayload(symbol: symbol, bid: bid, ask: ask, spreadPoints: 20, timestamp: 0);

MarketRegimeStatus _regime(String symbol, {double atr = 5.0}) => MarketRegimeStatus(
      symbol: symbol,
      regime: MarketRegime.ranging,
      adx: 15,
      atr: atr,
      smaSlopePips: 0,
      timestamp: 0,
    );

final _liveTicks = {'XAUUSD': _tick('XAUUSD'), 'EURUSD': _tick('EURUSD', bid: 1.1, ask: 1.1002)};
final _liveRegimes = {'XAUUSD': _regime('XAUUSD'), 'EURUSD': _regime('EURUSD', atr: 0.001)};

TradeIntentPayload _intent({
  required List<TradeIntentTrade> trades,
  TradeIntentRiskKind riskKind = TradeIntentRiskKind.percent,
  double riskValue = 2,
  TradeIntentRiskScope riskScope = TradeIntentRiskScope.perTrade,
  String? currency,
  List<String> unresolved = const [],
}) =>
    TradeIntentPayload(
      trades: trades,
      riskKind: riskKind,
      riskValue: riskValue,
      riskScope: riskScope,
      currency: currency,
      unresolved: unresolved,
    );

/// Builds a batch against [_catalog]/[_presetBook], defaulting price/ATR to
/// "nothing live yet" unless [ticks]/[regimes] are given -- callers that
/// need a `ready` plan pass [_liveTicks]/[_liveRegimes] (or a subset).
TradeTextPlanBatch _build(
  TradeIntentPayload intent, {
  double? balance = 10000,
  String? accountCurrency = 'USD',
  Map<String, TickPayload> ticks = const {},
  Map<String, MarketRegimeStatus> regimes = const {},
}) {
  return buildTradeTextPlanBatch(
    intent: intent,
    balance: balance,
    accountCurrency: accountCurrency,
    symbolCatalog: _catalog,
    presetBook: _presetBook,
    tickForSymbol: (symbol) => ticks[symbol],
    regimeForSymbol: (symbol) => regimes[symbol],
  );
}

/// Same as [_build] but with a live price+ATR for every symbol in
/// [_liveTicks]/[_liveRegimes] -- the common case for tests exercising risk
/// sizing rather than the readiness gate itself.
TradeTextPlanBatch _buildReady(
  TradeIntentPayload intent, {
  double? balance = 10000,
  String? accountCurrency = 'USD',
}) =>
    _build(intent, balance: balance, accountCurrency: accountCurrency, ticks: _liveTicks, regimes: _liveRegimes);

void main() {
  group('buildTradeTextPlanBatch: symbol resolution', () {
    test('excludes an unresolvable symbol and lists it verbatim', () {
      final intent = _intent(trades: [
        const TradeIntentTrade(symbolText: 'the loonie', symbolGuess: 'USDCAD', side: OrderSide.buy),
      ]);
      final batch = _build(intent);
      expect(batch.plans.single.status, TradeTextTradeStatus.unresolved);
      expect(batch.unresolvedPhrases, contains('the loonie'));
      expect(batch.readyPlans, isEmpty);
    });

    test('includes the model\'s own unresolved phrases verbatim, even with no matching trade', () {
      final intent = _intent(trades: const [], unresolved: const ['some ambiguous phrase']);
      final batch = _build(intent);
      expect(batch.unresolvedPhrases, ['some ambiguous phrase']);
    });
  });

  group('buildTradeTextPlanBatch: readiness gating', () {
    test('waits for a live price before sizing', () {
      final intent = _intent(trades: [
        const TradeIntentTrade(symbolText: 'gold', symbolGuess: 'XAUUSD', side: OrderSide.sell),
      ]);
      final batch = _build(intent, regimes: _liveRegimes); // ATR live, price not
      expect(batch.plans.single.status, TradeTextTradeStatus.waitingForPrice);
    });

    test('waits for an ATR reading once price is live', () {
      final intent = _intent(trades: [
        const TradeIntentTrade(symbolText: 'gold', symbolGuess: 'XAUUSD', side: OrderSide.sell),
      ]);
      final batch = _build(intent, ticks: _liveTicks); // price live, ATR not
      expect(batch.plans.single.status, TradeTextTradeStatus.waitingForAtr);
    });

    test('is ready once both price and ATR are live', () {
      final intent = _intent(trades: [
        const TradeIntentTrade(symbolText: 'gold', symbolGuess: 'XAUUSD', side: OrderSide.sell),
      ]);
      final batch = _buildReady(intent);
      expect(batch.plans.single.status, TradeTextTradeStatus.ready);
      expect(batch.plans.single.preset, isNotNull);
    });
  });

  group('buildTradeTextPlanBatch: risk resolution', () {
    test('a percent risk expression applies directly per trade', () {
      final intent = _intent(
        trades: [const TradeIntentTrade(symbolText: 'gold', symbolGuess: 'XAUUSD', side: OrderSide.sell)],
        riskKind: TradeIntentRiskKind.percent,
        riskValue: 2,
      );
      final batch = _buildReady(intent);
      expect(batch.plans.single.totalRiskPercent, 2);
      expect(batch.combinedRiskPercent, 2);
    });

    test('a money risk expression converts to percent using the known balance', () {
      final intent = _intent(
        trades: [const TradeIntentTrade(symbolText: 'gold', symbolGuess: 'XAUUSD', side: OrderSide.sell)],
        riskKind: TradeIntentRiskKind.money,
        riskValue: 500,
      );
      final batch = _buildReady(intent, balance: 10000);
      // 500 / 10000 * 100 = 5%
      expect(batch.plans.single.totalRiskPercent, closeTo(5.0, 1e-9));
      expect(batch.combinedRiskMoney, closeTo(500.0, 1e-6));
    });

    test('a money risk expression blocks the whole batch when balance is unknown', () {
      final intent = _intent(
        trades: [const TradeIntentTrade(symbolText: 'gold', symbolGuess: 'XAUUSD', side: OrderSide.sell)],
        riskKind: TradeIntentRiskKind.money,
        riskValue: 500,
      );
      final batch = _buildReady(intent, balance: null);
      expect(batch.blockedReason, isNotNull);
      expect(batch.readyPlans, isEmpty);
      expect(batch.plans.single.status, TradeTextTradeStatus.blocked);
    });

    test('a "total" risk scope splits evenly across every resolved leg, and the combined total is the stated amount', () {
      final intent = _intent(
        trades: [
          const TradeIntentTrade(symbolText: 'gold', symbolGuess: 'XAUUSD', side: OrderSide.sell),
          const TradeIntentTrade(symbolText: 'eurusd', symbolGuess: 'EURUSD', side: OrderSide.sell),
        ],
        riskKind: TradeIntentRiskKind.percent,
        riskValue: 6,
        riskScope: TradeIntentRiskScope.total,
      );
      final batch = _buildReady(intent);
      for (final plan in batch.plans) {
        expect(plan.totalRiskPercent, closeTo(3.0, 1e-9));
      }
      expect(batch.combinedRiskPercent, closeTo(6.0, 1e-9));
    });

    test('a "perTrade" risk scope does NOT divide -- combined total is N times the stated amount', () {
      final intent = _intent(
        trades: [
          const TradeIntentTrade(symbolText: 'gold', symbolGuess: 'XAUUSD', side: OrderSide.sell),
          const TradeIntentTrade(symbolText: 'eurusd', symbolGuess: 'EURUSD', side: OrderSide.sell),
        ],
        riskKind: TradeIntentRiskKind.percent,
        riskValue: 2,
        riskScope: TradeIntentRiskScope.perTrade,
      );
      final batch = _buildReady(intent);
      for (final plan in batch.plans) {
        expect(plan.totalRiskPercent, 2);
      }
      expect(batch.combinedRiskPercent, closeTo(4.0, 1e-9));
    });

    test('clamps a risk percent above the schema\'s 20% ceiling', () {
      final intent = _intent(
        trades: [const TradeIntentTrade(symbolText: 'gold', symbolGuess: 'XAUUSD', side: OrderSide.sell)],
        riskKind: TradeIntentRiskKind.percent,
        riskValue: 50,
      );
      final batch = _buildReady(intent);
      expect(batch.plans.single.totalRiskPercent, 20.0);
    });
  });

  group('buildTradeTextPlanBatch: currency', () {
    test('rejects the whole batch when the trader named a different currency, with no conversion', () {
      final intent = _intent(
        trades: [const TradeIntentTrade(symbolText: 'gold', symbolGuess: 'XAUUSD', side: OrderSide.sell)],
        currency: 'EUR',
      );
      final batch = _buildReady(intent, accountCurrency: 'USD');
      expect(batch.currencyMismatch, isNotNull);
      expect(batch.currencyMismatch, contains('USD'));
      expect(batch.currencyMismatch, contains('EUR'));
      expect(batch.readyPlans, isEmpty);
      expect(batch.plans.single.status, TradeTextTradeStatus.blocked);
    });

    test('is unaffected when the named currency matches the account\'s, case-insensitively', () {
      final intent = _intent(
        trades: [const TradeIntentTrade(symbolText: 'gold', symbolGuess: 'XAUUSD', side: OrderSide.sell)],
        currency: 'usd',
      );
      final batch = _buildReady(intent, accountCurrency: 'USD');
      expect(batch.currencyMismatch, isNull);
      expect(batch.plans.single.status, TradeTextTradeStatus.ready);
    });

    test('is unaffected when the trader named no currency at all', () {
      final intent = _intent(trades: [const TradeIntentTrade(symbolText: 'gold', symbolGuess: 'XAUUSD', side: OrderSide.sell)]);
      final batch = _buildReady(intent, accountCurrency: 'USD');
      expect(batch.currencyMismatch, isNull);
    });
  });

  group('buildTradeTextPlanBatch: outer-SL geometry per side', () {
    test('a BUY leg\'s ladder passes validateGridOuterStopLoss (stop below the whole range)', () {
      final intent = _intent(trades: [
        const TradeIntentTrade(symbolText: 'gold', symbolGuess: 'XAUUSD', side: OrderSide.buy),
      ]);
      final batch = _buildReady(intent);
      final preset = batch.plans.single.preset!;
      expect(
        validateGridOuterStopLoss(
          direction: OrderSide.buy,
          outerStopLoss: preset.outerStopLoss,
          rangeStart: preset.rangeStart,
          rangeEnd: preset.rangeEnd,
        ),
        isNull,
      );
    });

    test('a SELL leg\'s ladder passes validateGridOuterStopLoss (stop above the whole range)', () {
      final intent = _intent(trades: [
        const TradeIntentTrade(symbolText: 'gold', symbolGuess: 'XAUUSD', side: OrderSide.sell),
      ]);
      final batch = _buildReady(intent);
      final preset = batch.plans.single.preset!;
      expect(
        validateGridOuterStopLoss(
          direction: OrderSide.sell,
          outerStopLoss: preset.outerStopLoss,
          rangeStart: preset.rangeStart,
          rangeEnd: preset.rangeEnd,
        ),
        isNull,
      );
    });
  });
}
