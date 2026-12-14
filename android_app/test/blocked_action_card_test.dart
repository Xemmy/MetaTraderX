import 'package:android_app/core/models/blocked_action.dart';
import 'package:android_app/core/models/deploy_strategy_x.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/features/positions/widgets/blocked_action_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget pumpable(Widget child) => MaterialApp(home: Scaffold(body: child));

  final gridPayload = DeployStrategyXPayload(
    deployId: 'deploy-1',
    symbol: 'XAUUSD',
    direction: OrderSide.buy,
    rangeStart: 4039.0,
    rangeEnd: 4046.797,
    gridLevels: 5,
    outerSL: 4030.0,
    totalRiskPercent: 2.0,
  );

  group('overridable gating', () {
    test('an allow-listed guard with a replayable payload is overridable', () {
      final blocked = BlockedAction(
        code: 'MARKET_REGIME_TRENDING',
        reason: 'trending',
        at: DateTime.now(),
        gridPayload: gridPayload,
      );
      expect(blocked.overridable, isTrue);
    });

    test('a capital-protection guard is never overridable', () {
      // Regression guard: drawdown/daily-loss/margin/grid-risk must
      // stay hard blocks -- adding one to kOverridableGuardCodes would let a
      // tap bypass account-blowup protection.
      for (final code in [
        'DRAWDOWN_LIMIT_EXCEEDED',
        'DAILY_LOSS_LIMIT_EXCEEDED',
        'GRID_RISK_EXCEEDED',
        'MARGIN_REQUIREMENT_EXCEEDED',
      ]) {
        expect(kOverridableGuardCodes.contains(code), isFalse, reason: code);
        final blocked = BlockedAction(code: code, reason: 'x', at: DateTime.now(), gridPayload: gridPayload);
        expect(blocked.overridable, isFalse, reason: code);
      }
    });

    test('slippage is allow-listed: a price sanity check on one order, not account protection', () {
      expect(kOverridableGuardCodes.contains('SLIPPAGE_EXCEEDED'), isTrue);
    });

    test('an allow-listed guard with nothing to replay is not overridable', () {
      final blocked = BlockedAction(code: 'MARKET_REGIME_TRENDING', reason: 'trending', at: DateTime.now());
      expect(blocked.overridable, isFalse);
    });
  });

  testWidgets('hides Trade Anyway when the guard is not overridable', (tester) async {
    await tester.pumpWidget(pumpable(BlockedActionCard.forBlocked(
      blocked: BlockedAction(code: 'DRAWDOWN_LIMIT_EXCEEDED', reason: 'too far down', at: DateTime.now()),
      onDismiss: () {},
      onTradeAnyway: () {},
    )));

    expect(find.text('too far down'), findsOneWidget);
    expect(find.text('Trade Anyway'), findsNothing);
    expect(find.text('Dismiss'), findsOneWidget);
  });

  testWidgets('Trade Anyway fires only after confirmation', (tester) async {
    var overrides = 0;
    await tester.pumpWidget(pumpable(BlockedActionCard.forBlocked(
      blocked: BlockedAction(
        code: 'MARKET_REGIME_TRENDING',
        reason: 'Market Regime is TRENDING (ADX 31.2)',
        at: DateTime.now(),
        gridPayload: gridPayload,
      ),
      onDismiss: () {},
      onTradeAnyway: () => overrides++,
    )));

    await tester.tap(find.text('Trade Anyway'));
    await tester.pumpAndSettle();

    expect(find.text('Trade anyway?'), findsOneWidget);
    expect(find.textContaining('Overriding: MARKET_REGIME_TRENDING'), findsOneWidget);
    expect(overrides, 0, reason: 'must not fire before the trader confirms');

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(overrides, 0);

    await tester.tap(find.text('Trade Anyway'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Trade Anyway').last);
    await tester.pumpAndSettle();
    expect(overrides, 1);
  });

  testWidgets('Reset Daily Limit shows only on a daily-loss block and fires only after confirmation', (tester) async {
    var resets = 0;
    await tester.pumpWidget(pumpable(BlockedActionCard.forBlocked(
      blocked: BlockedAction(code: 'DRAWDOWN_LIMIT_EXCEEDED', reason: 'too far down', at: DateTime.now()),
      onDismiss: () {},
      onResetDailyLossLimit: () => resets++,
    )));
    expect(find.text('Reset Daily Limit'), findsNothing);

    await tester.pumpWidget(pumpable(BlockedActionCard.forBlocked(
      blocked: BlockedAction(code: 'DAILY_LOSS_LIMIT_EXCEEDED', reason: 'lost too much today', at: DateTime.now()),
      onDismiss: () {},
      onResetDailyLossLimit: () => resets++,
    )));
    await tester.tap(find.text('Reset Daily Limit'));
    await tester.pumpAndSettle();
    expect(find.text('Reset daily loss limit?'), findsOneWidget);
    expect(resets, 0, reason: 'must not fire before the trader confirms');

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(resets, 0);

    await tester.tap(find.text('Reset Daily Limit'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Reset').last);
    await tester.pumpAndSettle();
    expect(resets, 1);
  });

  testWidgets('a parked grid explains itself and offers the override', (tester) async {
    await tester.pumpWidget(pumpable(BlockedActionCard.forPending(
      pending: PendingDeploy(deployId: 'deploy-1', at: DateTime.now()),
      onDismiss: () {},
      onTradeAnyway: () {},
    )));

    expect(find.textContaining('Grid pending'), findsOneWidget);
    expect(find.textContaining('still clear of price'), findsOneWidget);
    expect(find.text('Trade Anyway'), findsOneWidget);
  });
}
