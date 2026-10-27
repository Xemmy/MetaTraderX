import 'package:android_app/core/models/account_snapshot.dart';
import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/models/market_regime.dart';
import 'package:android_app/core/models/profit_cycle.dart';
import 'package:android_app/core/models/rescue_status.dart';
import 'package:android_app/core/models/strategy_recommendation.dart';
import 'package:android_app/core/models/symbol_exposure.dart';
import 'package:android_app/core/utils/assistant_context.dart';
import 'package:android_app/features/assistant/state/assistant_turn.dart';
import 'package:android_app/features/dashboard/state/dashboard_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  DashboardState stateWith(AccountSnapshot snapshot) =>
      DashboardState(accounts: {'acct': snapshot}, selectedAccountId: 'acct');

  // Same fixture shape as assistant_answers_test.dart -- this builds the
  // context the same functions there read from, so the two share a fixture
  // vocabulary rather than drifting apart.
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
        remainingDrawdownPercent: used == null ? null : (max - used < 0 ? 0.0 : max - used),
        suggestedMaxRiskPercent: 1,
        drawdownGuardDisabled: false,
      ),
    );
  }

  BasketPosition position({
    required String symbol,
    required double pnl,
    double? volume,
    double? openPrice,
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
      openPrice: openPrice,
      direction: direction,
    );
  }

  RescueEntry rescueEntry() {
    return RescueEntry.fromJson({
      'rescueId': 'rescue-1',
      'hostTicket': 1,
      'hedgeTicket': 2,
      'symbol': 'XAUUSD',
      'state': 'FROZEN',
      'hostIsBuy': true,
      'hostVolume': 0.5,
      'hedgeVolume': 0.5,
      'bankedProfit': 0.0,
      'hostFloating': -200.0,
      'hedgeFloating': 0.0,
      'net': -120.0,
      'baselineNet': -200.0,
      'netTarget': 0.0,
      'cycles': 0,
      'maxCycles': 10,
      'hedgesOpened': 1,
    });
  }

  ProfitCycleEntry profitCycleEntry() {
    return ProfitCycleEntry.fromJson({
      'cycleId': 'pc-1',
      'targetTicket': 1,
      'symbol': 'XAUUSD',
      'state': 'RUNNING',
      'targetIsBuy': true,
      'targetVolumeAtStart': 1.0,
      'targetVolumeNow': 1.0,
      'shavedVolume': 0.0,
      'lossRealized': 0.0,
      'scalpPnl': 0.0,
      'netCashEffect': 0.0,
      'creditBuffer': 0.0,
      'equityBuffer': 0.0,
      'scalpsOpened': 0,
      'scalpsWon': 0,
      'scalpsLost': 0,
      'openScalps': 0,
      'reinvestmentRatio': 0.0,
      'maxScalpLossMoney': 0.0,
    });
  }

  group('buildAssistantContext', () {
    test('is entirely empty-shaped for an empty account, never null or a crash', () {
      final context = buildAssistantContext(const DashboardState());

      expect(context['balance'], isNull);
      expect(context['equity'], isNull);
      expect(context['currency'], isNull);
      expect(context['marginMode'], isNull);
      expect(context['brokerCompanyRaw'], isNull);
      expect(context['floatingPnl'], isNull);
      expect(context['drawdownUsedPercent'], isNull);
      expect(context['drawdownCeilingPercent'], isNull);
      expect(context['positions'], isEmpty);
      expect(context['exposure'], isEmpty);
      expect(context['regimes'], isEmpty);
      expect(context['rulesArmed'], {
        'rescueActive': false,
        'basketTargetArmed': false,
        'profitCycleActive': false,
      });
    });

    test('carries balance/equity/currency/marginMode/brokerCompanyRaw straight through', () {
      final context = buildAssistantContext(stateWith(const AccountSnapshot(
        balance: 10000,
        equity: 9800,
        currency: 'USD',
        marginMode: 'HEDGING',
        brokerCompanyRaw: 'Exness',
      )));

      expect(context['balance'], 10000);
      expect(context['equity'], 9800);
      expect(context['currency'], 'USD');
      expect(context['marginMode'], 'HEDGING');
      expect(context['brokerCompanyRaw'], 'Exness');
    });

    // The whole point of this builder: the raw MT5 account id
    // (DashboardState.selectedAccountId) must never appear anywhere in the
    // context, even though it's readily available to the function. Asserted
    // as a JSON-string search so a future field added to the map that
    // happens to carry the id would also be caught, not just the
    // known field names checked individually above.
    test('never includes the raw account id', () {
      final state = DashboardState(
        accounts: {'500123456': const AccountSnapshot(balance: 10000, brokerCompanyRaw: 'Exness')},
        selectedAccountId: '500123456',
      );
      final context = buildAssistantContext(state);
      expect(context.toString(), isNot(contains('500123456')));
    });

    // And the negative pin for the actual credentials: HMAC/JWT secrets and
    // the auth token live only in core/settings/, nowhere near
    // DashboardState, so there is no field on this class that could leak
    // them -- this test exists so that guarantee stays visible and would
    // fail loudly if DashboardState ever grew one.
    test('never includes anything secret-shaped', () {
      final context = buildAssistantContext(stateWith(const AccountSnapshot(balance: 10000)));
      final serialized = context.toString().toLowerCase();
      expect(serialized, isNot(contains('secret')));
      expect(serialized, isNot(contains('token')));
      expect(serialized, isNot(contains('password')));
    });

    test('computes floatingPnl from the basket\'s account-wide figure, including unmanaged legs', () {
      final context = buildAssistantContext(stateWith(AccountSnapshot(
        basketStatus: BasketStatusPayload(
          totalFloatingPnl: -100,
          unmanagedFloatingPnl: -25,
          breakevenEnabled: false,
          breakevenLocked: false,
          timestamp: 0,
          positions: const [],
        ),
      )));

      expect(context['floatingPnl'], -125);
    });

    test('reads drawdown used/ceiling from the strategy recommendation', () {
      final context = buildAssistantContext(stateWith(
        AccountSnapshot(strategyRecommendation: recommendation(used: 6.4, max: 20)),
      ));

      expect(context['drawdownUsedPercent'], 6.4);
      expect(context['drawdownCeilingPercent'], 20.0);
    });

    test('includes a position only once direction, volume and openPrice have all arrived', () {
      final context = buildAssistantContext(stateWith(AccountSnapshot(
        basketStatus: BasketStatusPayload(
          totalFloatingPnl: -50,
          breakevenEnabled: false,
          breakevenLocked: false,
          timestamp: 0,
          positions: [
            // Missing volume/direction/openPrice -- an older EA build's
            // partial report. Left out rather than sent with a guessed
            // value.
            position(symbol: 'USDCAD', pnl: -50),
            position(symbol: 'XAUUSD', pnl: -186.6, volume: 0.3, openPrice: 2400, direction: OrderSide.buy),
          ],
        ),
      )));

      final positions = context['positions'] as List;
      expect(positions, hasLength(1));
      expect(positions.single, {
        'symbol': 'XAUUSD',
        'direction': 'BUY',
        'volume': 0.3,
        'openPrice': 2400.0,
        'floatingPnl': -186.6,
      });
    });

    test('maps exposureBySymbol entries to symbol/netVolume pairs', () {
      final context = buildAssistantContext(stateWith(const AccountSnapshot(
        exposureBySymbol: {
          'XAUUSD': SymbolExposureEntry(symbol: 'XAUUSD', openLots: 0.6, pendingLots: 0.2, activeRiskUsd: 412),
        },
      )));

      expect(context['exposure'], [
        {'symbol': 'XAUUSD', 'netVolume': 0.6},
      ]);
    });

    test('reports the chart-attached symbol\'s regime when one has arrived', () {
      final context = buildAssistantContext(stateWith(AccountSnapshot(
        marketRegime: const MarketRegimeStatus(
          symbol: 'XAUUSD',
          regime: MarketRegime.trending,
          adx: 32,
          atr: 1.1,
          smaSlopePips: 5,
          timestamp: 0,
        ),
      )));

      expect(context['regimes'], [
        {'symbol': 'XAUUSD', 'regime': 'TRENDING'},
      ]);
    });

    test('rulesArmed reflects any rescue/profit cycle presence and the basket target toggle', () {
      final context = buildAssistantContext(stateWith(AccountSnapshot(
        rescues: [rescueEntry()],
        profitCycles: [profitCycleEntry()],
        basketTargetEnabled: true,
      )));

      expect(context['rulesArmed'], {
        'rescueActive': true,
        'basketTargetArmed': true,
        'profitCycleActive': true,
      });
    });

    test('is a pure function -- identical state produces identical output', () {
      final snapshot = AccountSnapshot(
        balance: 10000,
        strategyRecommendation: recommendation(used: 4),
        exposureBySymbol: const {'XAUUSD': SymbolExposureEntry(symbol: 'XAUUSD', openLots: 0.6, pendingLots: 0, activeRiskUsd: 400)},
      );
      final state = stateWith(snapshot);

      expect(buildAssistantContext(state), buildAssistantContext(state));
    });
  });

  group('buildAssistantHistory', () {
    AssistantTurn turn(String q, {String? answer, String? error}) =>
        AssistantTurn(question: q, at: DateTime(2026), answer: answer, error: error);

    test('is empty for an empty conversation', () {
      expect(buildAssistantHistory(const []), isEmpty);
    });

    test('keeps answered turns oldest first and skips errored and pending ones', () {
      final history = buildAssistantHistory([
        turn('q1', answer: 'a1'),
        turn('q2', error: 'Not connected to the bridge'),
        turn('q3', answer: 'a3'),
        turn('q4'),
      ]);
      expect(history, [
        {'question': 'q1', 'answer': 'a1'},
        {'question': 'q3', 'answer': 'a3'},
      ]);
    });

    test('skips an empty answer', () {
      expect(buildAssistantHistory([turn('q', answer: '')]), isEmpty);
    });

    test('keeps only the most recent $assistantHistoryMaxTurns turns', () {
      final history = buildAssistantHistory([
        for (var i = 0; i < assistantHistoryMaxTurns + 3; i++) turn('q$i', answer: 'a$i'),
      ]);
      expect(history, hasLength(assistantHistoryMaxTurns));
      expect(history.first['question'], 'q3');
      expect(history.last['question'], 'q${assistantHistoryMaxTurns + 2}');
    });

    test('trims texts to the bridge schema caps so the question is never refused', () {
      final history = buildAssistantHistory([
        turn('q' * 900, answer: 'a' * 5000),
      ]);
      expect(history.single['question']!.length, assistantHistoryMaxQuestionChars);
      expect(history.single['answer']!.length, assistantHistoryMaxAnswerChars);
    });
  });
}
