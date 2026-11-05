import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/core/theme/app_tokens.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/dashboard/state/dashboard_state.dart';
import 'package:android_app/features/main/screens/main_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  void emitBasket({int positions = 0}) {
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.basketStatus,
        payload: {
          'totalFloatingPnl': -10.0 * positions,
          'breakevenEnabled': false,
          'breakevenLocked': false,
          'timestamp': 1735689600000,
          'positions': [
            for (var i = 0; i < positions; i++)
              {
                'ticket': 100 + i,
                'orderId': 'o-$i',
                'tranche': 'A-Scalp',
                'symbol': 'XAUUSD',
                'floatingPnl': -10.0,
                'swap': 0.0,
                'commission': 0.0,
                'isManaged': true,
              },
          ],
          'pendingOrders': const [],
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

  Future<void> pump(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 2000));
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

  Finder title(String text) => find.widgetWithText(AppBar, text);
  Finder bar(Finder matching) => find.descendant(of: find.byType(BottomAppBar), matching: matching);

  /// The fade wrapped round the pages (the outermost FadeTransition above the
  /// PageView).
  FadeTransition pageFade(WidgetTester tester) => tester.widget<FadeTransition>(
    find.ancestor(of: find.byType(PageView), matching: find.byType(FadeTransition)).first,
  );

  group('tab switching', () {
    testWidgets('a tap goes straight there: no title in between, then settles', (tester) async {
      await pump(tester);
      expect(title('Dashboard'), findsOneWidget);

      await tester.tap(bar(find.text('Analytics')));
      // Step through the whole transition frame by frame: the old slide
      // passed through Execution and Positions on its way to Analytics.
      for (var i = 0; i < 25; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(title('Execution'), findsNothing);
        expect(title('Positions'), findsNothing);
      }
      await tester.pumpAndSettle();
      expect(title('Analytics'), findsOneWidget);
      expect(pageFade(tester).opacity.value, 1);
    });

    testWidgets('the new tab fades in once, and the fade ends', (tester) async {
      await pump(tester);
      await tester.tap(bar(find.text('Positions')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(pageFade(tester).opacity.value, lessThan(1));

      await tester.pumpAndSettle();
      expect(pageFade(tester).opacity.value, 1);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('reduce motion: the tab simply appears', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
        disableAnimations: true,
      );
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await pump(tester);

      await tester.tap(bar(find.text('Positions')));
      await tester.pump();
      expect(pageFade(tester).opacity.value, 1);
      expect(title('Positions'), findsOneWidget);
    });

    testWidgets('the current destination shows its filled icon', (tester) async {
      await pump(tester);
      expect(bar(find.byIcon(Icons.dashboard)), findsOneWidget);
      expect(bar(find.byIcon(Icons.list_alt_outlined)), findsOneWidget);

      await tester.tap(bar(find.text('Positions')));
      await tester.pumpAndSettle();
      expect(bar(find.byIcon(Icons.dashboard_outlined)), findsOneWidget);
      expect(bar(find.byIcon(Icons.list_alt)), findsOneWidget);
    });
  });

  group('open-positions badge', () {
    testWidgets('counts open positions on the Positions item, and hides at zero', (tester) async {
      await pump(tester);
      expect(bar(find.byType(Badge)), findsNothing);

      fake.emitBasket(positions: 3);
      await tester.pumpAndSettle();
      expect(bar(find.byType(Badge)), findsOneWidget);
      expect(bar(find.text('3')), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('Positions')), findsWidgets);

      fake.emitBasket(positions: 0);
      await tester.pumpAndSettle();
      expect(bar(find.byType(Badge)), findsNothing);
    });

    testWidgets('says the count in words to a screen reader', (tester) async {
      final semantics = tester.ensureSemantics();
      await pump(tester);
      fake.emitBasket(positions: 1);
      await tester.pumpAndSettle();
      final node = tester.getSemantics(
        find.ancestor(of: bar(find.text('Positions')), matching: find.byType(Semantics)).first,
      );
      expect(node.value, '1 open position');
      semantics.dispose();
    });
  });

  testWidgets('PANIC wears the loss colour', (tester) async {
    await pump(tester);
    final icon = tester.widget<Icon>(
      find.descendant(of: find.byKey(const ValueKey('panic-close-all')), matching: find.byType(Icon)),
    );
    expect(icon.color, AppTokens.dark.negative);
  });

  group('order feedback toast', () {
    Future<void> feedback(WidgetTester tester, OrderFeedback value) async {
      final notifier = ProviderScope.containerOf(
        tester.element(find.byType(MainScreen)),
      ).read(dashboardProvider.notifier);
      // ignore: invalid_use_of_protected_member
      notifier.state = notifier.state.copyWith(lastOrderFeedback: value);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 750));
    }

    testWidgets('a refusal: raised surface, error icon, stays dismissible by hand', (tester) async {
      await pump(tester);
      await feedback(tester, const OrderFeedback(success: false, message: 'Rejected: market closed'));

      final snack = tester.widget<SnackBar>(find.byType(SnackBar));
      expect(snack.backgroundColor, isNull, reason: 'the theme surface, not a solid red fill');
      expect(snack.showCloseIcon, isTrue);
      expect(snack.duration, const Duration(seconds: 6));
      expect(find.descendant(of: find.byType(SnackBar), matching: find.byIcon(Icons.error_outline)), findsOneWidget);
      expect(find.text('Rejected: market closed'), findsOneWidget);
    });

    testWidgets('an acceptance: check icon, no close button', (tester) async {
      await pump(tester);
      await feedback(tester, const OrderFeedback(success: true, message: 'Order placed'));

      final snack = tester.widget<SnackBar>(find.byType(SnackBar));
      expect(snack.backgroundColor, isNull);
      expect(snack.showCloseIcon, isFalse);
      expect(
        find.descendant(of: find.byType(SnackBar), matching: find.byIcon(Icons.check_circle_outline)),
        findsOneWidget,
      );
    });
  });
}
