import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/features/activity/state/chart_order_draft.dart';
import 'package:android_app/features/activity/widgets/floating_trade_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Covers FloatingTradeBar's LOT SIZE / RISK $ / R:R readout (the
/// "chart_trading_provider" equivalent in this codebase: there's no
/// separate provider class, this stateless widget recomputes both metrics
/// straight from RiskCalculator every time [ChartOrderDraft] changes) --
/// verifying the numbers actually move when the draggable SL/TP bounds or
/// risk % change, matching the same engine execution_tab.dart submits with.
void main() {
  Widget host({
    required ChartOrderDraft draft,
    double? entryPrice = 1.1000,
    double? bid = 1.0999,
    double? ask = 1.1001,
    double? pipSize = 0.0001,
    double balance = 10000,
    double tickValue = 1.0,
    double tickSize = 0.0001,
    double lotStep = 0.01,
    double minLot = 0.01,
    double maxLot = 100.0,
    bool hasLivePrice = true,
    bool connected = true,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: FloatingTradeBar(
          symbol: 'EURUSD',
          draft: draft,
          hasLivePrice: hasLivePrice,
          entryPrice: entryPrice,
          bid: bid,
          ask: ask,
          pipSize: pipSize,
          digits: 5,
          balance: balance,
          tickValue: tickValue,
          tickSize: tickSize,
          lotStep: lotStep,
          minLot: minLot,
          maxLot: maxLot,
          connected: connected,
          submitting: false,
          submitError: null,
          outerSlController: TextEditingController(),
          gridLevelsController: TextEditingController(text: '5'),
          onRiskChanged: (_) {},
          onOuterSlChanged: (_) {},
          onGridLevelsChanged: (_) {},
          onSubmitMarketOrder: () {},
          onSubmitGrid: () {},
        ),
      ),
    );
  }

  group('FloatingTradeBar market-order metrics', () {
    testWidgets('sizes a 5-digit symbol from ticks, not pips (was ~10x too large)', (tester) async {
      // Realistic EURUSD: tick 0.00001 worth \$1 per lot, pip 0.0001.
      // 0.02 stop distance = 2000 ticks; 1% of 10000 = 100 -> 0.05 lots.
      // Dividing by the pip size gave 200 "points" and 0.50 lots.
      await tester.pumpWidget(
        host(
          draft: const ChartOrderDraft(side: OrderSide.buy, stopLoss: 1.0800, riskPercent: 1.0),
          tickSize: 0.00001,
        ),
      );

      expect(find.text('0.05'), findsOneWidget);
      expect(find.text('0.50'), findsNothing);
      expect(find.text('100.00'), findsOneWidget);
    });

    testWidgets('shows the placeholder until a stop loss is set', (tester) async {
      await tester.pumpWidget(host(draft: const ChartOrderDraft(side: OrderSide.buy)));

      expect(find.text('Set a stop loss to preview lot size.'), findsOneWidget);
      expect(find.textContaining('LOT SIZE'), findsNothing);
    });

    testWidgets('computes lot size and R:R for a BUY with SL and TP set', (tester) async {
      // entry 1.1000, SL 1.0800 -> 0.02 price distance / 0.0001 pipSize = 200
      // points; 1% of 10000 = 100 risk; 100 / (200 * 1.0) = 0.50 lots.
      // TP 1.1400 -> reward distance 0.04, twice the risk distance -> 2:1.
      await tester.pumpWidget(
        host(draft: const ChartOrderDraft(side: OrderSide.buy, stopLoss: 1.0800, takeProfit: 1.1400, riskPercent: 1.0)),
      );

      expect(find.text('0.50'), findsOneWidget);
      expect(find.text('100.00'), findsOneWidget);
      expect(find.text('1:2.00'), findsOneWidget);
    });

    testWidgets('shows -- for R:R when no take profit is set yet', (tester) async {
      await tester.pumpWidget(
        host(draft: const ChartOrderDraft(side: OrderSide.buy, stopLoss: 1.0800, riskPercent: 1.0)),
      );

      expect(find.text('0.50'), findsOneWidget);
      expect(find.text('--'), findsOneWidget);
    });

    testWidgets('dragging the SL further away lowers the lot size (same risk \$, wider stop)', (tester) async {
      await tester.pumpWidget(
        host(draft: const ChartOrderDraft(side: OrderSide.buy, stopLoss: 1.0800, riskPercent: 1.0)),
      );
      expect(find.text('0.50'), findsOneWidget);

      // Widen the stop from 200 to 400 points -> lot size halves to 0.25.
      await tester.pumpWidget(
        host(draft: const ChartOrderDraft(side: OrderSide.buy, stopLoss: 1.0600, riskPercent: 1.0)),
      );
      expect(find.text('0.25'), findsOneWidget);
      expect(find.text('0.50'), findsNothing);
    });

    testWidgets('dragging the TP further away increases the R:R', (tester) async {
      await tester.pumpWidget(
        host(draft: const ChartOrderDraft(side: OrderSide.buy, stopLoss: 1.0800, takeProfit: 1.1200, riskPercent: 1.0)),
      );
      expect(find.text('1:1.00'), findsOneWidget);

      await tester.pumpWidget(
        host(draft: const ChartOrderDraft(side: OrderSide.buy, stopLoss: 1.0800, takeProfit: 1.1600, riskPercent: 1.0)),
      );
      expect(find.text('1:3.00'), findsOneWidget);
    });

    testWidgets('raising risk % scales the risk \$ and lot size up', (tester) async {
      await tester.pumpWidget(
        host(draft: const ChartOrderDraft(side: OrderSide.buy, stopLoss: 1.0800, riskPercent: 1.0)),
      );
      expect(find.text('100.00'), findsOneWidget);
      expect(find.text('0.50'), findsOneWidget);

      await tester.pumpWidget(
        host(draft: const ChartOrderDraft(side: OrderSide.buy, stopLoss: 1.0800, riskPercent: 2.0)),
      );
      expect(find.text('200.00'), findsOneWidget);
      expect(find.text('1.00'), findsOneWidget);
    });

    testWidgets('a SELL computes symmetric R:R off the same distances', (tester) async {
      await tester.pumpWidget(
        host(draft: const ChartOrderDraft(side: OrderSide.sell, stopLoss: 1.1200, takeProfit: 1.0600, riskPercent: 1.0)),
      );

      expect(find.text('1:2.00'), findsOneWidget);
    });
  });

  group('FloatingTradeBar grid metrics', () {
    testWidgets('shows the grid placeholder until range/outerSL are valid', (tester) async {
      await tester.pumpWidget(
        host(draft: const ChartOrderDraft(strategy: ChartTradeStrategy.grid, side: OrderSide.buy)),
      );

      expect(find.text('Set a valid range, grid levels, and outer SL to preview lot size.'), findsOneWidget);
    });

    testWidgets('computes total lots and risk once range/outerSL/levels are set', (tester) async {
      await tester.pumpWidget(
        host(
          draft: const ChartOrderDraft(
            strategy: ChartTradeStrategy.grid,
            side: OrderSide.buy,
            rangeStart: 1.0950,
            rangeEnd: 1.1050,
            outerSL: 1.0900,
            gridLevels: 5,
            riskPercent: 2.0,
          ),
        ),
      );

      expect(find.textContaining('LOT SIZE'), findsOneWidget);
      expect(find.text('200.00'), findsOneWidget); // totalRiskMoney = 10000 * 2%
      expect(find.text('5/5'), findsOneWidget);
    });

    testWidgets(r'widening the risk % increases the grid total risk $', (tester) async {
      await tester.pumpWidget(
        host(
          draft: const ChartOrderDraft(
            strategy: ChartTradeStrategy.grid,
            side: OrderSide.buy,
            rangeStart: 1.0950,
            rangeEnd: 1.1050,
            outerSL: 1.0900,
            gridLevels: 5,
            riskPercent: 1.0,
          ),
        ),
      );
      expect(find.text('100.00'), findsOneWidget);

      await tester.pumpWidget(
        host(
          draft: const ChartOrderDraft(
            strategy: ChartTradeStrategy.grid,
            side: OrderSide.buy,
            rangeStart: 1.0950,
            rangeEnd: 1.1050,
            outerSL: 1.0900,
            gridLevels: 5,
            riskPercent: 3.0,
          ),
        ),
      );
      expect(find.text('300.00'), findsOneWidget);
    });

    testWidgets('an outer SL on the wrong side of the range falls back to the placeholder', (tester) async {
      await tester.pumpWidget(
        host(
          draft: const ChartOrderDraft(
            strategy: ChartTradeStrategy.grid,
            side: OrderSide.buy,
            rangeStart: 1.0950,
            rangeEnd: 1.1050,
            outerSL: 1.1000, // inside the range -- invalid for a BUY grid
            gridLevels: 5,
          ),
        ),
      );

      expect(find.text('Set a valid range, grid levels, and outer SL to preview lot size.'), findsOneWidget);
    });
  });
}
