import 'package:android_app/core/models/account_snapshot.dart';
import 'package:android_app/core/models/blocked_action.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/models/symbol_info.dart';
import 'package:android_app/core/models/tick.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/dashboard/state/dashboard_state.dart';
import 'package:android_app/features/execution/screens/execution_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const order = ExecuteOrderPayload(orderId: 'o1', symbol: 'BTCUSD', side: OrderSide.buy, volume: 0.1, stopLoss: 99000, price: 100032);

  group('Trade anyway for a manual order', () {
    test('slippage rejections are overridable only when there is an order to resend', () {
      final withOrder = BlockedAction(code: 'SLIPPAGE_EXCEEDED', reason: 'r', at: DateTime(2026), deployId: 'o1', orderPayload: order);
      final without = BlockedAction(code: 'SLIPPAGE_EXCEEDED', reason: 'r', at: DateTime(2026));
      expect(withOrder.overridable, isTrue);
      expect(without.overridable, isFalse);
      // Capital protection stays a hard block.
      final drawdown = BlockedAction(code: 'DRAWDOWN_LIMIT_EXCEEDED', reason: 'r', at: DateTime(2026), orderPayload: order);
      expect(drawdown.overridable, isFalse);
    });

    test('retry names the waived guard, takes a new id and a fresh price', () {
      final retry = order.retryWithOverride(orderId: 'o2', price: 100040, guard: 'SLIPPAGE_EXCEEDED').toJson();
      expect(retry['overrideGuard'], 'SLIPPAGE_EXCEEDED');
      expect(retry['orderId'], 'o2');
      expect(retry['price'], 100040);
      expect(retry['stopLoss'], 99000);
      expect(order.toJson().containsKey('overrideGuard'), isFalse);
    });
  });

  testWidgets('tapping Buy/Sell re-seeds SL from the live price', (tester) async {
    SharedPreferences.setMockInitialValues(const {});
    const info = SymbolInfo(name: 'EURUSD', digits: 5, point: 0.00001, tickValue: 1, tickSize: 0.00001, volumeMin: 0.01, volumeMax: 100, volumeStep: 0.01, spreadPoints: 12, contractSize: 100000);
    TickPayload tick(double bid, double ask) => TickPayload(symbol: 'EURUSD', bid: bid, ask: ask, spreadPoints: 12, timestamp: 1);
    DashboardState stateWith(TickPayload t) => DashboardState(
          connectionStatus: WebSocketConnectionStatus.connected,
          selectedAccountId: 'a',
          accounts: {'a': AccountSnapshot(balance: 10000, equity: 10000, currency: 'USD', symbolInfoBySymbol: const {'EURUSD': info}, ticksBySymbol: {'EURUSD': t})},
        );
    final container = ProviderContainer(overrides: [webSocketServiceProvider.overrideWithValue(WebSocketService())]);
    final notifier = container.read(dashboardProvider.notifier);
    // ignore: invalid_use_of_protected_member
    notifier.state = stateWith(tick(1.08502, 1.08514));
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: Scaffold(body: ExecutionTab())),
    ));
    await tester.pumpAndSettle();

    // Pick EURUSD from the favorites in the picker (the harness has no saved symbol).
    await tester.tap(find.byKey(const ValueKey('symbol-field')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('favourite-EURUSD')));
    await tester.pumpAndSettle();
    String sl() => tester.widget<TextField>(find.byType(TextField).at(0)).controller!.text;
    final slField = find.byType(TextField).at(0);
    await tester.enterText(slField, '1.08314');
    await tester.pumpAndSettle();
    expect(sl(), '1.08314');

    // The market moves; tapping Sell re-anchors the stop to the new quote: a
    // Sell stop must sit above the NEW ask, not above the stale one.
    // ignore: invalid_use_of_protected_member
    notifier.state = stateWith(tick(1.09002, 1.09014));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sell'));
    await tester.pumpAndSettle();
    expect(double.parse(sl()), greaterThan(1.09014));

    await tester.pumpWidget(const SizedBox());
    container.dispose();
  });
}
