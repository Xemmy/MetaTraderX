import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/security/pin_hasher.dart';
import 'package:android_app/core/settings/app_lock_providers.dart';
import 'package:android_app/core/settings/app_lock_repository.dart';
import 'package:android_app/core/settings/app_lock_settings.dart';
import 'package:android_app/core/settings/secure_key_value_store.dart';
import 'package:android_app/core/theme/app_design.dart';
import 'package:android_app/core/theme/app_theme.dart';
import 'package:android_app/features/lock/screens/lock_screen.dart';
import 'package:android_app/features/positions/widgets/position_card.dart';
import 'package:android_app/widgets/charts/ring_progress_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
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

/// Accessibility fixes from the December UI review: non-gesture alternatives
/// and truthful screen-reader output on trade and safety controls.
void main() {
  setUp(() => SharedPreferences.setMockInitialValues(const {}));

  BasketPosition managed() => BasketPosition.fromJson({
        'ticket': 4242,
        'orderId': 'grid-1',
        'tranche': 'Grid-L0',
        'symbol': 'EURUSD',
        'floatingPnl': -10.0,
        'swap': 0.0,
        'commission': 0.0,
        'direction': 'BUY',
        'volume': 0.1,
        'isManaged': true,
      });

  group('closing one managed position is not swipe-only', () {
    testWidgets('the card offers a labelled Close button that calls back', (tester) async {
      var closed = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(body: PositionCard(position: managed(), pnl: -10, onClose: () => closed++)),
        ),
      );
      expect(find.byTooltip('Close position'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('position-close-4242')));
      expect(closed, 1);
    });

    testWidgets('no callback, no button', (tester) async {
      await tester.pumpWidget(
        MaterialApp(theme: AppTheme.dark(), home: Scaffold(body: PositionCard(position: managed(), pnl: -10))),
      );
      expect(find.byTooltip('Close position'), findsNothing);
    });
  });

  testWidgets('a ring with an unknown reading is announced as unknown, not "0.0 of 100.0"', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: const Scaffold(
          body: RingProgressChart(
            rings: [RingSpec(value: 0, max: 100, color: Colors.grey, label: 'Drawdown used')],
            semanticsLabel: 'Drawdown used: not reported yet',
            center: Text('--'),
          ),
        ),
      ),
    );
    expect(find.bySemanticsLabel('Drawdown used: not reported yet'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('0.0 of 100.0')), findsNothing);
    handle.dispose();
  });

  testWidgets('Chronograph PIN keys expose a tap action to assistive technology', (tester) async {
    final handle = tester.ensureSemantics();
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
        child: MaterialApp(theme: AppTheme.dark(AppDesign.chronograph), home: const LockScreen()),
      ),
    );
    await tester.pumpAndSettle();

    final node = tester.getSemantics(find.bySemanticsLabel('2'));
    expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue,
        reason: 'a button a screen reader cannot activate is worse than no button');
    handle.dispose();
  });
}
