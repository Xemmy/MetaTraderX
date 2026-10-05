import 'package:android_app/core/models/strategy_recommendation.dart';
import 'package:android_app/features/execution/widgets/recommendation_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// A REGIME_SNAPSHOT payload as vps_bridge/src/analysis/strategyRecommender.ts
/// builds it. Kept as a raw map (rather than a constructor call) so these
/// tests fail if the wire contract between the two ever drifts.
Map<String, dynamic> snapshotJson({
  String symbol = 'EURUSD',
  String regime = 'RANGING',
  String recommended = 'STRATEGY_X_GRID',
  num? adx = 14.2,
  String message = 'Market is consolidating. Ideal for Grid deployment.',
  String? eaRegime = 'RANGING',
  bool stale = false,
  Map<String, dynamic>? risk,
}) {
  return {
    'symbol': symbol,
    'regime': regime,
    'recommended': recommended,
    'adx_value': adx,
    'message': message,
    'eaRegime': eaRegime,
    'atr': 0.00092,
    'smaSlopePips': 1.4,
    'asOfMs': 1700000000000,
    'ageMs': 30000,
    'stale': stale,
    'risk': risk ??
        {
          'maxAccountDrawdownPercent': 10,
          'usedDrawdownPercent': 2.5,
          'remainingDrawdownPercent': 7.5,
          'suggestedMaxRiskPercent': 7.5,
        },
  };
}

void main() {
  group('StrategyRecommendation.fromJson', () {
    test('parses a grid recommendation, including the snake_case adx_value', () {
      final result = StrategyRecommendation.fromJson(snapshotJson());

      expect(result.symbol, 'EURUSD');
      expect(result.regime, RecommendedRegime.ranging);
      expect(result.recommended, RecommendedStrategy.gridStrategyX);
      expect(result.adxValue, 14.2);
      expect(result.eaRegime, RecommendedRegime.ranging);
      expect(result.hasVerdict, isTrue);
      expect(result.warnsAgainstGrid, isFalse);
    });

    test('parses a pullback recommendation as a grid warning', () {
      final result = StrategyRecommendation.fromJson(
        snapshotJson(
          regime: 'TRENDING',
          recommended: 'STRATEGY_Y_PULLBACK',
          adx: 33.1,
          message: 'Strong trend detected. Grid deployment is high risk. Recommend Pullback strategy.',
          eaRegime: 'TRENDING',
        ),
      );

      expect(result.regime, RecommendedRegime.trending);
      expect(result.recommended, RecommendedStrategy.pullbackStrategyY);
      expect(result.warnsAgainstGrid, isTrue);
    });

    test('treats a no-data reply as "no verdict" rather than defaulting to a strategy', () {
      final result = StrategyRecommendation.fromJson(
        snapshotJson(
          regime: 'UNKNOWN',
          recommended: 'NONE',
          adx: null,
          eaRegime: null,
          message: 'Waiting for the first market-regime reading from MT5 -- no recommendation yet.',
        ),
      );

      expect(result.regime, RecommendedRegime.unknown);
      expect(result.recommended, RecommendedStrategy.none);
      expect(result.hasVerdict, isFalse);
      expect(result.warnsAgainstGrid, isFalse);
      expect(result.adxValue, isNull);
    });

    test('survives an unrecognized strategy from a newer bridge without crashing', () {
      final result = StrategyRecommendation.fromJson(snapshotJson(recommended: 'STRATEGY_Z_FUTURE'));
      expect(result.recommended, RecommendedStrategy.none);
    });

    test('parses a risk budget with no balance behind it', () {
      final result = StrategyRecommendation.fromJson(
        snapshotJson(
          risk: {
            'maxAccountDrawdownPercent': 10,
            'usedDrawdownPercent': null,
            'remainingDrawdownPercent': null,
            'suggestedMaxRiskPercent': 10,
          },
        ),
      );

      expect(result.risk.remainingDrawdownPercent, isNull);
      expect(result.risk.suggestedMaxRiskPercent, 10);
      expect(result.risk.maxAccountDrawdownPercent, 10);
    });

    test('falls back to safe defaults when the risk block is missing entirely', () {
      final json = snapshotJson()..remove('risk');
      final result = StrategyRecommendation.fromJson(json);

      // Never a made-up ceiling like the old hardcoded 20 -- that was
      // exactly the "0 = ignore" landmine this parsing was fixed to avoid.
      expect(result.risk.maxAccountDrawdownPercent, 0);
      expect(result.risk.suggestedMaxRiskPercent, 0);
      expect(result.risk.drawdownGuardDisabled, isFalse);
    });

    test('parses drawdownGuardDisabled: true as a real disabled state, not a 0% ceiling', () {
      final result = StrategyRecommendation.fromJson(
        snapshotJson(
          risk: {
            'maxAccountDrawdownPercent': 0,
            'usedDrawdownPercent': null,
            'remainingDrawdownPercent': null,
            'suggestedMaxRiskPercent': 15,
            'drawdownGuardDisabled': true,
          },
        ),
      );

      expect(result.risk.drawdownGuardDisabled, isTrue);
      expect(result.risk.remainingDrawdownPercent, isNull);
      expect(result.risk.suggestedMaxRiskPercent, 15);
    });

    test('parses ceilingKnown: false, and treats an absent field as known (older bridge)', () {
      RecommendationRiskBudget parse(Map<String, dynamic> extra) => StrategyRecommendation.fromJson(
            snapshotJson(
              risk: {
                'maxAccountDrawdownPercent': 80,
                'usedDrawdownPercent': 1.0,
                'remainingDrawdownPercent': 79.0,
                'suggestedMaxRiskPercent': 15,
                'drawdownGuardDisabled': false,
                ...extra,
              },
            ),
          ).risk;

      expect(parse({'ceilingKnown': false}).ceilingKnown, isFalse);
      expect(parse({}).ceilingKnown, isTrue);
    });
  });

  group('RecommendationCard', () {
    Widget wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

    RecommendationCard card({
      StrategyRecommendation? recommendation,
      String? symbol = 'EURUSD',
      bool overridden = false,
      VoidCallback? onOverride,
      VoidCallback? onRestore,
      VoidCallback? onRefresh,
    }) {
      return RecommendationCard(
        recommendation: recommendation,
        symbol: symbol,
        overridden: overridden,
        onOverride: onOverride ?? () {},
        onRestore: onRestore ?? () {},
        onRefresh: onRefresh ?? () {},
        onOpenGridTab: () {},
        onOpenMarketOrderTab: () {},
      );
    }

    testWidgets('shows a waiting state before the first snapshot arrives', (tester) async {
      await tester.pumpWidget(wrap(card()));

      expect(find.text('Analyzing market conditions'), findsOneWidget);
      expect(find.textContaining('Analyzing EURUSD'), findsOneWidget);
    });

    testWidgets('renders the grid recommendation with its ADX and drawdown headroom', (tester) async {
      await tester.pumpWidget(wrap(card(recommendation: StrategyRecommendation.fromJson(snapshotJson()))));

      expect(find.text('Ranging market -- Grid recommended'), findsOneWidget);
      expect(find.text('ADX 14.2'), findsOneWidget);
      expect(find.text('Drawdown left 7.5% of 10%'), findsOneWidget);
      expect(find.text('Open Grid'), findsOneWidget);
      // Nothing to override when the grid is what's being recommended.
      expect(find.text('Deploy grid anyway'), findsNothing);
    });

    testWidgets('renders the pullback warning with an override action', (tester) async {
      var overrode = false;
      await tester.pumpWidget(wrap(card(
        recommendation: StrategyRecommendation.fromJson(
          snapshotJson(regime: 'TRENDING', recommended: 'STRATEGY_Y_PULLBACK', adx: 33.1, eaRegime: 'TRENDING'),
        ),
        onOverride: () => overrode = true,
      )));

      expect(find.text('Trending market -- Pullback recommended'), findsOneWidget);
      expect(find.textContaining('placed by hand on the Market Order tab'), findsOneWidget);

      await tester.tap(find.text('Deploy grid anyway'));
      expect(overrode, isTrue);
    });

    testWidgets('shows the dormant-grid explanation once overridden', (tester) async {
      await tester.pumpWidget(wrap(card(
        recommendation: StrategyRecommendation.fromJson(
          snapshotJson(regime: 'TRENDING', recommended: 'STRATEGY_Y_PULLBACK', eaRegime: 'TRENDING'),
        ),
        overridden: true,
      )));

      expect(find.text('Trending market -- grid override active'), findsOneWidget);
      expect(find.textContaining('Dormant/Pending grid'), findsOneWidget);
      expect(find.text('Restore advice'), findsOneWidget);
      expect(find.text('Deploy grid anyway'), findsNothing);
    });

    testWidgets('flags a stale reading instead of presenting it as live', (tester) async {
      await tester.pumpWidget(wrap(card(recommendation: StrategyRecommendation.fromJson(snapshotJson(stale: true)))));

      expect(find.text('Stale reading'), findsOneWidget);
    });

    testWidgets('ignores a snapshot for a symbol the trader has since switched away from', (tester) async {
      await tester.pumpWidget(wrap(card(
        recommendation: StrategyRecommendation.fromJson(snapshotJson(symbol: 'EURUSD')),
        symbol: 'XAUUSD',
      )));

      // Falls back to the waiting state rather than showing EURUSD's verdict
      // against XAUUSD.
      expect(find.text('Analyzing market conditions'), findsOneWidget);
      expect(find.text('Ranging market -- Grid recommended'), findsNothing);
    });

    testWidgets('shows a warning chip instead of a 0% drawdown figure when the kill-switch is disabled', (tester) async {
      await tester.pumpWidget(wrap(card(
        recommendation: StrategyRecommendation.fromJson(
          snapshotJson(
            risk: {
              'maxAccountDrawdownPercent': 0,
              'usedDrawdownPercent': null,
              'remainingDrawdownPercent': null,
              'suggestedMaxRiskPercent': 15,
              'drawdownGuardDisabled': true,
            },
          ),
        ),
      )));

      expect(find.text('Kill-switch OFF -- sizing uncapped'), findsOneWidget);
      expect(find.textContaining('Drawdown left'), findsNothing);
      expect(find.textContaining('Max risk'), findsNothing);
    });

    testWidgets('re-analyze button asks for a fresh reading', (tester) async {
      var refreshed = false;
      await tester.pumpWidget(wrap(card(
        recommendation: StrategyRecommendation.fromJson(snapshotJson()),
        onRefresh: () => refreshed = true,
      )));

      await tester.tap(find.byTooltip('Re-analyze market'));
      expect(refreshed, isTrue);
    });
  });
}
