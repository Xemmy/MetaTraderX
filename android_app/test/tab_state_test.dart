import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/activity/screens/activity_tab.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/dashboard/widgets/recent_activity_panel.dart';
import 'package:android_app/features/execution/screens/execution_tab.dart';
import 'package:android_app/features/main/screens/main_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// What survives a hop to another tab and back. The shell's PageView keeps
/// only the visible page, so before this every tab came back rebuilt from
/// scratch: the ticket back on Buy with its stop cleared, Positions' search
/// and filter gone, every section collapsed and every list at the top.
class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  void connect_() => _status.add(WebSocketConnectionStatus.connected);

  void emitBasket() {
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.basketStatus,
        payload: {
          'totalFloatingPnl': -5.0,
          'breakevenEnabled': false,
          'breakevenLocked': false,
          'timestamp': 1735689600000,
          'positions': [
            {
              'ticket': 101,
              'orderId': 'grid-eur',
              'tranche': 'A-Scalp',
              'symbol': 'EURUSD',
              'floatingPnl': -5.0,
              'swap': 0.0,
              'commission': 0.0,
              'isManaged': true,
            },
          ],
          'pendingOrders': [
            {
              'ticket': 501,
              'orderId': 'grid-eur',
              'tranche': 'B-Runner',
              'symbol': 'EURUSD',
              'type': 'BUY_LIMIT',
              'volume': 0.10,
              'price': 1.08,
            },
          ],
        },
        accountId: 'acct-1',
        timestamp: 1735689600000,
      ),
    );
  }

  Future<void> disposeFake() async {
    await _status.close();
    await _msgs.close();
    await _err.close();
    await _latency.close();
  }
}

void main() {
  late _FakeWebSocketService fake;

  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
    fake = _FakeWebSocketService();
  });

  tearDown(() async => fake.disposeFake());

  Future<void> pump(WidgetTester tester, {Size size = const Size(1000, 2000)}) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [webSocketServiceProvider.overrideWithValue(fake)],
        child: const MaterialApp(home: MainScreen()),
      ),
    );
    await tester.pumpAndSettle();
    fake.connect_();
    await tester.pumpAndSettle();
  }

  Future<void> goTo(WidgetTester tester, String label) async {
    if (label == 'Execution') {
      await tester.tap(find.byTooltip('Execution'));
    } else {
      await tester.tap(find.descendant(of: find.byType(BottomAppBar), matching: find.text(label)));
    }
    await tester.pumpAndSettle();
  }

  testWidgets('the manual ticket keeps its side after a hop to Positions and back', (tester) async {
    await pump(tester);
    await goTo(tester, 'Execution');
    expect(find.text('BUY'), findsOneWidget);

    await tester.tap(find.text('Sell'));
    await tester.pumpAndSettle();
    expect(find.text('SELL'), findsOneWidget);

    await goTo(tester, 'Positions');
    await goTo(tester, 'Execution');
    expect(find.text('SELL'), findsOneWidget, reason: 'the ticket used to come back reset to Buy');
    expect(find.text('BUY'), findsNothing);
  });

  testWidgets('Execution comes back in the mode it was left in', (tester) async {
    await pump(tester);
    await goTo(tester, 'Execution');
    await tester.tap(find.descendant(of: find.byType(SegmentedButton<DeployMode>), matching: find.text('Grid')));
    await tester.pumpAndSettle();

    await goTo(tester, 'Dashboard');
    await goTo(tester, 'Execution');
    final modes = tester.widget<SegmentedButton<DeployMode>>(find.byType(SegmentedButton<DeployMode>));
    expect(modes.selected, {DeployMode.grid});
  });

  testWidgets("Positions keeps its filter and search, without popping the keyboard", (tester) async {
    await pump(tester);
    fake.emitBasket();
    await tester.pumpAndSettle();
    await goTo(tester, 'Positions');

    await tester.tap(find.widgetWithText(FilterChip, 'Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Search symbol, ticket, or tranche'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'EUR');
    await tester.pumpAndSettle();

    await goTo(tester, 'Dashboard');
    await goTo(tester, 'Positions');

    expect(tester.widget<FilterChip>(find.widgetWithText(FilterChip, 'Open')).selected, isTrue);
    final search = tester.widget<TextField>(find.byType(TextField));
    expect(search.controller!.text, 'EUR');
    expect(search.focusNode!.hasFocus, isFalse, reason: 'a restored search must not grab focus');
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('an opened Analytics section is still open, at the same scroll offset, after a hop', (tester) async {
    await pump(tester, size: const Size(400, 800));
    await goTo(tester, 'Analytics');

    final list = find.descendant(of: find.byType(ActivityTab), matching: find.byType(Scrollable)).first;
    await tester.scrollUntilVisible(find.text('Execution Log'), 120, scrollable: list);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Execution Log'));
    await tester.pumpAndSettle();
    expect(find.byType(RecentActivityPanel), findsOneWidget);

    final offset = tester.state<ScrollableState>(list).position.pixels;
    expect(offset, greaterThan(0));

    await goTo(tester, 'Dashboard');
    await goTo(tester, 'Analytics');

    expect(find.byType(RecentActivityPanel), findsOneWidget);
    expect(
      tester
          .state<ScrollableState>(
            find.descendant(of: find.byType(ActivityTab), matching: find.byType(Scrollable)).first,
          )
          .position
          .pixels,
      offset,
    );
  });
}
