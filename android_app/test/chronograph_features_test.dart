import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/core/security/pin_hasher.dart';
import 'package:android_app/core/settings/app_lock_providers.dart';
import 'package:android_app/core/settings/app_lock_repository.dart';
import 'package:android_app/core/settings/app_lock_settings.dart';
import 'package:android_app/core/settings/secure_key_value_store.dart';
import 'package:android_app/core/theme/app_design.dart';
import 'package:android_app/core/theme/app_theme.dart';
import 'package:android_app/core/utils/price_track.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/execution/screens/execution_tab.dart';
import 'package:android_app/features/lock/screens/lock_screen.dart';
import 'package:android_app/widgets/price_track.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemoryStore implements SecureKeyValueStore {
  final Map<String, String> _data = {};
  @override
  Future<String?> read(String key) async => _data[key];
  @override
  Future<void> write(String key, String value) async => _data[key] = value;
  @override
  Future<void> delete(String key) async => _data.remove(key);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(const {}));

  group('PriceTrack geometry', () {
    test('places SL, entry, now and TP in price order, with a margin at the ends', () {
      final t = PriceTrack.from(entry: 100, now: 104, sl: 90, tp: 120)!;
      expect(t.stop!, lessThan(t.entry));
      expect(t.entry, lessThan(t.now));
      expect(t.now, lessThan(t.target!));
      expect(t.stop!, greaterThan(0));
      expect(t.target!, lessThan(1));
    });

    test('a SELL track (take profit below, stop above) runs the same way left to right', () {
      final t = PriceTrack.from(entry: 100, now: 98, sl: 110, tp: 90)!;
      expect(t.target!, lessThan(t.now));
      expect(t.now, lessThan(t.entry));
      expect(t.entry, lessThan(t.stop!));
    });

    test('a missing take profit stays missing -- it is never invented', () {
      final t = PriceTrack.from(entry: 100, now: 103, sl: 95)!;
      expect(t.target, isNull);
      expect(t.stop, isNotNull);
    });

    test('nothing honest to draw returns null', () {
      expect(PriceTrack.from(entry: 100, now: 101), isNull, reason: 'no SL and no TP');
      expect(PriceTrack.from(entry: null, now: 101, sl: 95), isNull);
      expect(PriceTrack.from(entry: 100, now: null, sl: 95), isNull);
      expect(PriceTrack.from(entry: 100, now: 100, sl: 100), isNull, reason: 'every level equal');
      expect(PriceTrack.from(entry: 100, now: double.nan, sl: 95), isNull);
    });
  });

  group('PositionPriceTrack', () {
    Widget host(ThemeData theme, {double? sl = 95, double? tp = 110}) => MaterialApp(
          theme: theme,
          home: Scaffold(
            body: PositionPriceTrack(entry: 100, now: 103, sl: sl, tp: tp, pnl: 3, digits: 2),
          ),
        );

    testWidgets('draws under Chronograph and announces its levels', (tester) async {
      await tester.pumpWidget(host(AppTheme.dark(AppDesign.chronograph)));
      expect(find.bySemanticsLabel(RegExp('Price track: stop loss 95.00, entry 100.00, now 103.00, take profit 110.00')), findsOneWidget);
    });

    testWidgets('renders nothing in the classic design, or with no SL and TP', (tester) async {
      await tester.pumpWidget(host(AppTheme.dark()));
      expect(find.byType(CustomPaint).evaluate().where((e) => e.widget is CustomPaint && (e.widget as CustomPaint).size.height == 16), isEmpty);

      await tester.pumpWidget(host(AppTheme.dark(AppDesign.chronograph), sl: null, tp: null));
      expect(find.byType(RepaintBoundary).evaluate().length, lessThan(3));
      expect(find.bySemanticsLabel(RegExp('Price track')), findsNothing);
    });
  });

  group('Execution quote cells', () {
    Widget execution(ThemeData theme) => ProviderScope(
          overrides: [webSocketServiceProvider.overrideWithValue(WebSocketService())],
          child: MaterialApp(theme: theme, home: const Scaffold(body: ExecutionTab())),
        );

    testWidgets('tapping the Sell or Buy cell sets the direction and the action follows', (tester) async {
      await tester.pumpWidget(execution(AppTheme.dark(AppDesign.chronograph)));
      await tester.pumpAndSettle();

      expect(find.byType(SegmentedButton<OrderSide>), findsNothing);
      expect(find.byKey(const ValueKey('quote-sell')), findsOneWidget);
      expect(find.byKey(const ValueKey('quote-buy')), findsOneWidget);
      // No tick yet: unknown stays unknown.
      expect(find.text('--'), findsWidgets);

      expect(find.text('BUY'), findsOneWidget, reason: 'buy is the default, as before');
      await tester.tap(find.byKey(const ValueKey('quote-sell')));
      await tester.pumpAndSettle();
      expect(find.text('SELL'), findsOneWidget);
      expect(find.text('BUY'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('quote-buy')));
      await tester.pumpAndSettle();
      expect(find.text('BUY'), findsOneWidget);
    });

    testWidgets('other designs keep the Buy / Sell switch', (tester) async {
      await tester.pumpWidget(execution(AppTheme.dark()));
      await tester.pumpAndSettle();
      expect(find.byType(SegmentedButton<OrderSide>), findsOneWidget);
      expect(find.byKey(const ValueKey('quote-sell')), findsNothing);
    });
  });

  group('Lock screen PIN pad', () {
    Future<ProviderContainer> pumpLock(WidgetTester tester, ThemeData theme) async {
      final store = _MemoryStore();
      final salt = generatePinSalt();
      await AppLockRepository(store: store).save(
        AppLockSettings(enabled: true, pinHash: hashPin('2468', salt), pinSalt: salt),
      );
      final container = ProviderContainer(
        overrides: [appLockRepositoryProvider.overrideWithValue(AppLockRepository(store: store))],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(theme: theme, home: const LockScreen()),
        ),
      );
      await tester.pumpAndSettle();
      return container;
    }

    Future<void> enter(WidgetTester tester, String digits) async {
      for (final d in digits.split('')) {
        await tester.tap(find.text(d));
        await tester.pump();
      }
    }

    testWidgets('the right PIN on the pad unlocks', (tester) async {
      final container = await pumpLock(tester, AppTheme.dark(AppDesign.chronograph));
      expect(find.byType(TextField), findsNothing, reason: 'no system keyboard field');
      expect(container.read(appLockProvider).locked, isTrue);

      await enter(tester, '2468');
      await tester.tap(find.text('Unlock'));
      // pump, not pumpAndSettle: on success the button keeps its spinner
      // until the real app swaps this screen out.
      await tester.pump(const Duration(milliseconds: 100));
      expect(container.read(appLockProvider).locked, isFalse);
    });

    testWidgets('a wrong PIN says so, clears, and stays locked; delete removes a digit', (tester) async {
      final container = await pumpLock(tester, AppTheme.dark(AppDesign.chronograph));

      await enter(tester, '1111');
      await tester.tap(find.text('Unlock'));
      await tester.pumpAndSettle();
      expect(find.text('Incorrect PIN'), findsOneWidget);
      expect(container.read(appLockProvider).locked, isTrue);

      // Typing again clears the message; delete takes one digit back off.
      await enter(tester, '24x'.substring(0, 2));
      expect(find.text('Incorrect PIN'), findsNothing);
      await tester.tap(find.bySemanticsLabel('Delete last digit'));
      await tester.pump();
      await enter(tester, '468');
      await tester.tap(find.text('Unlock'));
      // pump, not pumpAndSettle: on success the button keeps its spinner
      // until the real app swaps this screen out.
      await tester.pump(const Duration(milliseconds: 100));
      expect(container.read(appLockProvider).locked, isFalse);
    });

    testWidgets('other designs keep the PIN text field', (tester) async {
      await pumpLock(tester, AppTheme.dark());
      expect(find.byType(TextField), findsOneWidget);
    });
  });
}
