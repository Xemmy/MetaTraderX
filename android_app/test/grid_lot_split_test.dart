import 'package:android_app/core/models/deploy_strategy_x.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/models/grid_lot_split.dart';
import 'package:android_app/core/utils/grid_calculator.dart';
import 'package:android_app/features/dashboard/widgets/grid_lot_split_section.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The grid lot split (50/50, 33/33/33, ramps, custom). The invariant every
/// test here protects: a split changes WHERE the risk budget sits, never how
/// much of it there is.
void main() {
  group('GridLotSplit.weightsFor', () {
    test('equal risk (the default) sends no weights at all', () {
      expect(const GridLotSplit().weightsFor(3), isNull);
    });

    test('equal lots is 50/50 on two levels and 33/33/33 on three', () {
      final two = const GridLotSplit(mode: GridLotSplitMode.equalLots).weightsFor(2)!;
      final three = const GridLotSplit(mode: GridLotSplitMode.equalLots).weightsFor(3)!;
      expect(two, [50, 50]);
      for (final w in three) {
        expect(w, closeTo(33.333, 0.001));
      }
    });

    test('near-heavy ramps down from the level nearest price', () {
      final w = const GridLotSplit(mode: GridLotSplitMode.nearHeavy).weightsFor(3)!;
      expect(w[0], greaterThan(w[1]));
      expect(w[1], greaterThan(w[2]));
    });

    test('far-heavy ramps up away from price', () {
      final w = const GridLotSplit(mode: GridLotSplitMode.farHeavy).weightsFor(3)!;
      expect(w[0], lessThan(w[1]));
      expect(w[1], lessThan(w[2]));
    });

    test('weights are percentages: each within the schema\'s (0, 100] and summing to 100, even on a long ramp', () {
      for (final mode in [GridLotSplitMode.equalLots, GridLotSplitMode.nearHeavy, GridLotSplitMode.farHeavy]) {
        final w = GridLotSplit(mode: mode).weightsFor(500)!;
        expect(w.length, 500);
        expect(w.every((x) => x > 0 && x <= 100), isTrue, reason: mode.label);
        expect(w.fold<double>(0, (a, b) => a + b), closeTo(100, 1e-6), reason: mode.label);
      }
    });

    test('a custom split that does not fit the ladder is refused, never reshaped', () {
      const split = GridLotSplit(mode: GridLotSplitMode.custom, customPercents: [50, 50]);
      expect(split.weightsFor(3), isNull);
      expect(split.validate(3), isNotNull);
      expect(split.validate(2), isNull);
    });

    test('a custom split with a zero share is refused', () {
      const split = GridLotSplit(mode: GridLotSplitMode.custom, customPercents: [60, 0, 40]);
      expect(split.weightsFor(3), isNull);
      expect(split.validate(3), isNotNull);
    });

    test('a preset loads as a custom split with its level count', () {
      final preset = kGridLotSplitPresets.firstWhere((p) => p.label == '50/30/20');
      final split = GridLotSplit.fromPreset(preset);
      expect(preset.levels, 3);
      expect(split.mode, GridLotSplitMode.custom);
      expect(split.percentsFor(3), [50, 30, 20]);
    });
  });

  group('GridLotSplit JSON', () {
    test('round-trips', () {
      const split = GridLotSplit(mode: GridLotSplitMode.custom, customPercents: [40, 30, 20, 10]);
      expect(GridLotSplit.fromJson(split.toJson()), split);
    });

    test('anything malformed falls back to the equal-risk default', () {
      expect(GridLotSplit.fromJson(null), const GridLotSplit());
      expect(GridLotSplit.fromJson({'mode': 'from-the-future'}).mode, GridLotSplitMode.equalRisk);
    });
  });

  group('calculateGridPlan with a lot split', () {
    GridPlan plan({List<double>? weights, OrderSide direction = OrderSide.buy}) => calculateGridPlan(
          balance: 10000,
          totalRiskPercent: 3,
          rangeStart: 1.0900,
          rangeEnd: 1.1000,
          gridLevels: 3,
          outerStopLoss: 1.0800,
          tickValue: 1,
          tickSize: 0.00001,
          lotStep: 0.0001,
          minLot: 0.0001,
          lotWeights: weights,
          direction: direction,
        );

    double totalRisk(GridPlan p) => p.levels.fold<double>(0, (sum, l) => sum + (l.riskMoney ?? 0));

    test('equal risk: every level risks the same money', () {
      final p = plan();
      expect(p.levels[0].riskMoney!, closeTo(p.levels[2].riskMoney!, 1));
    });

    test('33/33/33: every level gets the same lots', () {
      final p = plan(weights: [1, 1, 1]);
      expect(p.levels[0].lots, closeTo(p.levels[1].lots, 0.0001));
      expect(p.levels[1].lots, closeTo(p.levels[2].lots, 0.0001));
    });

    test('any split spends the same total risk as the equal-risk default (to lot-step rounding)', () {
      final budget = totalRisk(plan());
      for (final w in [
        [1.0, 1.0, 1.0],
        [50.0, 30.0, 20.0],
        [20.0, 30.0, 50.0],
      ]) {
        expect(totalRisk(plan(weights: w)), closeTo(budget, 2), reason: '$w');
        expect(totalRisk(plan(weights: w)), lessThanOrEqualTo(300.0 + 1e-6), reason: 'never over the 3% budget');
      }
    });

    test('BUY: the first weight lands on the TOP of the range (nearest the ask)', () {
      final p = plan(weights: [50, 30, 20]);
      final top = p.levels.firstWhere((l) => l.index == 2);
      final bottom = p.levels.firstWhere((l) => l.index == 0);
      expect(top.lots / bottom.lots, closeTo(50 / 20, 0.01));
    });

    test('SELL: the first weight lands on the BOTTOM of the range (nearest the bid)', () {
      final p = calculateGridPlan(
        balance: 10000,
        totalRiskPercent: 3,
        rangeStart: 1.1000,
        rangeEnd: 1.1100,
        gridLevels: 3,
        outerStopLoss: 1.1200,
        tickValue: 1,
        tickSize: 0.00001,
        lotStep: 0.0001,
        minLot: 0.0001,
        lotWeights: [50, 30, 20],
        direction: OrderSide.sell,
      );
      final bottom = p.levels.firstWhere((l) => l.index == 0);
      final top = p.levels.firstWhere((l) => l.index == 2);
      expect(bottom.lots / top.lots, closeTo(50 / 20, 0.01));
    });
  });

  group('DeployStrategyXPayload.lotWeights', () {
    DeployStrategyXPayload payload({List<double>? w}) => DeployStrategyXPayload(
          deployId: 'd',
          symbol: 'EURUSD',
          direction: OrderSide.buy,
          rangeStart: 1.09,
          rangeEnd: 1.10,
          gridLevels: 3,
          outerSL: 1.08,
          totalRiskPercent: 2,
          lotWeights: w,
        );

    test('omitted from the wire when unset (older EA builds keep the equal-risk split)', () {
      expect(payload().toJson().containsKey('lotWeights'), isFalse);
    });

    test('sent when set', () {
      expect(payload(w: [50, 30, 20]).toJson()['lotWeights'], [50, 30, 20]);
    });

    test('survives Trade Anyway, which rebuilds the payload', () {
      expect(payload(w: [1, 1, 1]).withOverrideGuard('MARKET_REGIME_TRENDING').toJson()['lotWeights'], [1, 1, 1]);
    });
  });

  group('GridLotSplitSection', () {
    Future<List<Object>> pump(WidgetTester tester, GridLotSplit split, {int levels = 3}) async {
      final events = <Object>[];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: GridLotSplitSection(
              split: split,
              levels: levels,
              onModeChanged: events.add,
              onPreset: events.add,
              onCustomChanged: events.add,
            ),
          ),
        ),
      ));
      return events;
    }

    testWidgets('tapping a quick-load preset hands the preset back', (tester) async {
      final events = await pump(tester, const GridLotSplit());
      await tester.tap(find.byKey(const ValueKey('lot-split-preset-33/33/33')));
      expect((events.single as GridLotSplitPreset).levels, 3);
    });

    testWidgets('tapping a mode chip hands the mode back', (tester) async {
      final events = await pump(tester, const GridLotSplit());
      await tester.tap(find.byKey(const ValueKey('lot-split-mode-equalLots')));
      expect(events.single, GridLotSplitMode.equalLots);
    });

    testWidgets('shows the resulting shares nearest-first', (tester) async {
      await pump(tester, const GridLotSplit(mode: GridLotSplitMode.custom, customPercents: [50, 30, 20]));
      expect(find.textContaining('50 / 30 / 20'), findsOneWidget);
    });

    testWidgets('flags a custom split that no longer fits the level count', (tester) async {
      await pump(tester, const GridLotSplit(mode: GridLotSplitMode.custom, customPercents: [50, 50]), levels: 3);
      expect(find.textContaining('has 2 share(s) but the grid has 3'), findsOneWidget);
    });
  });
}
