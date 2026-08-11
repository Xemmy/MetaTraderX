import 'package:android_app/core/models/account_snapshot.dart';
import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/models/market_regime.dart';
import 'package:android_app/core/models/strategy_recommendation.dart';
import 'package:android_app/core/models/symbol_exposure.dart';
import 'package:android_app/features/assistant/state/assistant_answers.dart';
import 'package:android_app/features/dashboard/state/dashboard_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  DashboardState stateWith(AccountSnapshot snapshot) =>
      DashboardState(accounts: {'acct': snapshot}, selectedAccountId: 'acct');

  AssistantAnswer ask(AssistantQuery q, AccountSnapshot snapshot) =>
      AssistantAnswers.answer(q, stateWith(snapshot));

  StrategyRecommendation recommendation({double? used, double max = 20}) {
    return StrategyRecommendation(
      symbol: 'XAUUSD',
      regime: RecommendedRegime.ranging,
      recommended: RecommendedStrategy.gridStrategyX,
      adxValue: 18,
      message: '',
      eaRegime: RecommendedRegime.ranging,
      atr: 1.2,
      smaSlopePips: 4,
      asOfMs: 0,
      ageMs: 0,
      stale: false,
      risk: RecommendationRiskBudget(
        maxAccountDrawdownPercent: max,
        usedDrawdownPercent: used,
        // Clamped at zero, matching what the bridge actually sends
        // (strategyRecommender.ts's `Math.max(0, max - used)`). This fixture
        // previously used the bare subtraction, which is why an over-ceiling
        // reading could print negative headroom with the suite still green.
        remainingDrawdownPercent: used == null ? null : (max - used < 0 ? 0.0 : max - used),
        suggestedMaxRiskPercent: 1,
      ),
    );
  }

  BasketPosition position({
    required String symbol,
    required double pnl,
    double? volume,
    OrderSide? direction,
  }) {
    return BasketPosition(
      ticket: 1,
      orderId: 'o',
      tranche: 'A-Scalp',
      symbol: symbol,
      floatingPnl: pnl,
      swap: 0,
      commission: 0,
      volume: volume,
      direction: direction,
    );
  }

  group('every question answers safely with an empty account', () {
    test('says it has not heard, rather than implying all-clear', () {
      const empty = DashboardState();
      for (final query in AssistantQuery.values) {
        final answer = AssistantAnswers.answer(query, empty);
        expect(answer.text, isNotEmpty, reason: '${query.name} produced no text');
        expect(answer.text, isNot(contains('null')), reason: '${query.name} leaked a null');
      }
    });
  });

  group('drawdown', () {
    test('reports used, ceiling and headroom', () {
      final answer = ask(
        AssistantQuery.drawdown,
        AccountSnapshot(strategyRecommendation: recommendation(used: 6.4)),
      );
      expect(answer.text, contains('6.4%'));
      expect(answer.text, contains('20.0%'));
      expect(answer.text, contains('13.6%'));
    });

    test('escalates tone as the ceiling is approached', () {
      AnswerTone toneAt(double used) =>
          ask(AssistantQuery.drawdown, AccountSnapshot(strategyRecommendation: recommendation(used: used))).tone;

      expect(toneAt(2), AnswerTone.positive);
      expect(toneAt(12), AnswerTone.caution); // 60% of the ceiling
      expect(toneAt(18), AnswerTone.negative); // 90%
    });

    test('states the overshoot rather than negative headroom past the ceiling', () {
      // Reachable in normal operation: the kill-switch hedges instead of
      // closing on trip, so floating loss keeps accruing past the limit.
      final answer = ask(
        AssistantQuery.drawdown,
        AccountSnapshot(strategyRecommendation: recommendation(used: 23.2)),
      );
      expect(answer.text, isNot(contains('-')), reason: 'headroom must never read negative');
      expect(answer.text, contains('23.2%'));
      expect(answer.text, contains('3.2% past it'));
      expect(answer.text, contains('no headroom left'));
      expect(answer.tone, AnswerTone.negative);
    });

    test('says the ceiling but admits the usage is unknown', () {
      final answer = ask(
        AssistantQuery.drawdown,
        AccountSnapshot(strategyRecommendation: recommendation(used: null)),
      );
      expect(answer.text, contains('20.0%'));
      expect(answer.text, contains('has not come through'));
    });
  });

  group('what is costing me', () {
    test('names the worst leg and totals the rest', () {
      final answer = ask(
        AssistantQuery.costingMe,
        AccountSnapshot(
          basketStatus: BasketStatusPayload(
            totalFloatingPnl: -250,
            breakevenEnabled: false,
            breakevenLocked: false,
            timestamp: 0,
            positions: [
              position(symbol: 'EURUSD', pnl: 38.4),
              position(symbol: 'GBPJPY', pnl: -64.2),
              position(symbol: 'XAUUSD', pnl: -186.6, volume: 0.30, direction: OrderSide.buy),
            ],
          ),
        ),
      );
      expect(answer.text, contains('XAUUSD'));
      expect(answer.text, contains('186.60'));
      expect(answer.text, contains('0.30 lots'));
      expect(answer.tone, AnswerTone.negative);
      expect(answer.detail, contains('2 legs'));
      expect(answer.detail, contains('250.80'));
    });

    test('describes a leg whose volume and direction never arrived', () {
      // Both fields are optional on the wire; older EA builds omit them.
      final answer = ask(
        AssistantQuery.costingMe,
        AccountSnapshot(
          basketStatus: BasketStatusPayload(
            totalFloatingPnl: -50,
            breakevenEnabled: false,
            breakevenLocked: false,
            timestamp: 0,
            positions: [position(symbol: 'USDCAD', pnl: -50)],
          ),
        ),
      );
      expect(answer.text, contains('USDCAD'));
      expect(answer.text, isNot(contains('null')));
      expect(answer.detail, contains('only losing leg'));
    });

    test('is positive when nothing is underwater', () {
      final answer = ask(
        AssistantQuery.costingMe,
        AccountSnapshot(
          basketStatus: BasketStatusPayload(
            totalFloatingPnl: 38.4,
            breakevenEnabled: false,
            breakevenLocked: false,
            timestamp: 0,
            positions: [position(symbol: 'EURUSD', pnl: 38.4)],
          ),
        ),
      );
      expect(answer.tone, AnswerTone.positive);
    });
  });

  group('regime', () {
    MarketRegimeStatus regimeStatus(MarketRegime regime, {RegimeDirection? direction}) =>
        MarketRegimeStatus(
          symbol: 'XAUUSD',
          regime: regime,
          adx: 31.4,
          atr: 1.2,
          smaSlopePips: 8,
          timestamp: 0,
          direction: direction,
        );

    test('names the direction when the EA sent one', () {
      final answer = ask(
        AssistantQuery.regime,
        AccountSnapshot(marketRegime: regimeStatus(MarketRegime.trending, direction: RegimeDirection.down)),
      );
      expect(answer.text, contains('trending downward'));
      expect(answer.tone, AnswerTone.caution);
      expect(answer.detail, contains('Grid deploys are blocked'));
    });

    test('omits the direction rather than guessing when it is absent', () {
      // Older EA builds threw the sign away entirely.
      final answer = ask(
        AssistantQuery.regime,
        AccountSnapshot(marketRegime: regimeStatus(MarketRegime.trending)),
      );
      expect(answer.text, contains('is trending,'));
      expect(answer.text, isNot(contains('upward')));
      expect(answer.text, isNot(contains('downward')));
    });

    test('treats ranging as the safe case', () {
      final answer = ask(
        AssistantQuery.regime,
        AccountSnapshot(marketRegime: regimeStatus(MarketRegime.ranging)),
      );
      expect(answer.text, contains('ranging'));
      expect(answer.tone, AnswerTone.positive);
    });
  });

  group('exposure', () {
    test('names the largest and its share of the total', () {
      final answer = ask(
        AssistantQuery.exposure,
        const AccountSnapshot(
          exposureBySymbol: {
            'XAUUSD': SymbolExposureEntry(symbol: 'XAUUSD', openLots: 0.6, pendingLots: 0.2, activeRiskUsd: 412),
            'EURUSD': SymbolExposureEntry(symbol: 'EURUSD', openLots: 0.3, pendingLots: 0, activeRiskUsd: 186.5),
          },
        ),
      );
      expect(answer.text, contains('XAUUSD'));
      expect(answer.text, contains('412.00'));
      expect(answer.detail, contains('2 symbols'));
    });

    test('flags a concentrated book', () {
      final answer = ask(
        AssistantQuery.exposure,
        const AccountSnapshot(
          exposureBySymbol: {
            'XAUUSD': SymbolExposureEntry(symbol: 'XAUUSD', openLots: 2, pendingLots: 0, activeRiskUsd: 900),
            'EURUSD': SymbolExposureEntry(symbol: 'EURUSD', openLots: 0.1, pendingLots: 0, activeRiskUsd: 50),
          },
        ),
      );
      expect(answer.tone, AnswerTone.caution);
    });
  });

  group('standing rules', () {
    test('lists what is armed and warns that it acts unasked', () {
      final answer = ask(
        AssistantQuery.standing,
        const AccountSnapshot(
          globalBreakevenEnabled: true,
          basketTargetEnabled: true,
          basketTargetMoney: 50,
          timeExitEnabled: true,
          timeExitMaxMinutes: 90,
        ),
      );
      expect(answer.text, contains('Global Basket Breakeven'));
      expect(answer.text, contains('50.00'));
      expect(answer.text, contains('90 min'));
      expect(answer.tone, AnswerTone.caution);
      expect(answer.detail, contains('without asking'));
    });

    test('says plainly when nothing will act on its own', () {
      final answer = ask(AssistantQuery.standing, const AccountSnapshot());
      expect(answer.text, contains('No standing rules'));
      expect(answer.tone, AnswerTone.neutral);
    });
  });
}
