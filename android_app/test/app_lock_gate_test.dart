import 'package:android_app/core/security/pin_hasher.dart';
import 'package:android_app/core/settings/app_lock_providers.dart';
import 'package:android_app/core/settings/app_lock_repository.dart';
import 'package:android_app/core/settings/app_lock_settings.dart';
import 'package:android_app/core/settings/secure_key_value_store.dart';
import 'package:android_app/features/lock/screens/lock_screen.dart';
import 'package:android_app/features/lock/widgets/app_lock_gate.dart';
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

/// The lock used to be a branch inside the home route, so a pushed route
/// (Settings, the chart order builder) or an open dialog stayed usable after
/// the app re-locked. AppLockGate sits in MaterialApp.builder, above them all.
/// The classic lock screen autofocuses its PIN field, and the blinking
/// cursor never lets pumpAndSettle settle: pump route transitions out by time.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(const {}));

  Future<ProviderContainer> pumpApp(WidgetTester tester, {required bool lockEnabled}) async {
    final store = _MemoryStore();
    final salt = generatePinSalt();
    await AppLockRepository(store: store).save(
      AppLockSettings(enabled: lockEnabled, pinHash: lockEnabled ? hashPin('2468', salt) : null, pinSalt: lockEnabled ? salt : null),
    );
    final container = ProviderContainer(
      overrides: [appLockRepositoryProvider.overrideWithValue(AppLockRepository(store: store))],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          builder: (context, child) => AppLockGate(child: child!),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (routeContext) => Scaffold(
                        appBar: AppBar(title: const Text('Pushed settings')),
                        body: Center(
                          child: FilledButton(
                            onPressed: () => showDialog<void>(
                              context: routeContext,
                              builder: (_) => const AlertDialog(content: Text('Apply kill switch?')),
                            ),
                            child: const Text('open dialog'),
                          ),
                        ),
                      ),
                    ),
                  ),
                  child: const Text('push'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await settle(tester);
    return container;
  }

  testWidgets('starts covered by the lock screen when App Lock is on', (tester) async {
    final container = await pumpApp(tester, lockEnabled: true);
    expect(container.read(appLockProvider).locked, isTrue);
    expect(find.byType(LockScreen), findsOneWidget);
    expect(find.text('push'), findsNothing, reason: 'content behind the lock is offstage');
  });

  testWidgets('a pushed route and an open dialog are covered after a re-lock, and restored on unlock', (tester) async {
    final container = await pumpApp(tester, lockEnabled: true);
    container.read(appLockProvider.notifier).unlock();
    await settle(tester);

    await tester.tap(find.text('push'));
    await settle(tester);
    await tester.tap(find.text('open dialog'));
    await settle(tester);
    expect(find.text('Apply kill switch?'), findsOneWidget);

    // What didChangeAppLifecycleState(paused) does in the real app.
    container.read(appLockProvider.notifier).lock();
    await settle(tester);

    expect(find.byType(LockScreen), findsOneWidget);
    expect(find.text('Pushed settings'), findsNothing);
    expect(find.text('Apply kill switch?'), findsNothing);
    expect(find.text('Pushed settings', skipOffstage: false), findsOneWidget, reason: 'route state is kept, only hidden');

    container.read(appLockProvider.notifier).unlock();
    await settle(tester);
    expect(find.byType(LockScreen), findsNothing);
    expect(find.text('Apply kill switch?'), findsOneWidget, reason: 'the trader returns to where they were');
  });

  testWidgets('with App Lock off nothing is covered', (tester) async {
    await pumpApp(tester, lockEnabled: false);
    expect(find.byType(LockScreen), findsNothing);
    expect(find.text('push'), findsOneWidget);
  });
}
