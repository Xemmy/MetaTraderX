import 'package:android_app/core/settings/bridge_settings.dart';
import 'package:android_app/core/settings/settings_providers.dart';
import 'package:android_app/core/settings/settings_repository.dart';
import 'package:android_app/core/theme/app_design.dart';
import 'package:android_app/core/theme/app_theme.dart';
import 'package:android_app/features/onboarding/screens/setup_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'settings_repository_test.dart' show InMemorySecureKeyValueStore;

void main() {
  late InMemorySecureKeyValueStore store;
  late SettingsRepository repository;

  setUp(() {
    store = InMemorySecureKeyValueStore();
    repository = SettingsRepository(store: store);
  });

  Widget pumpableSetupScreen() {
    return ProviderScope(
      overrides: [settingsRepositoryProvider.overrideWithValue(repository)],
      child: const MaterialApp(home: SetupScreen()),
    );
  }

  // The form's ListView only builds children within its viewport + default
  // cache extent -- the access-token field (and everything below it, incl.
  // the Save & Connect button) sits past that extent and isn't in the
  // widget tree yet when the screen first pumps, so a plain find/tap can't
  // see it. dragUntilVisible scrolls incrementally and re-checks the finder
  // after each step, which works even when the target isn't built yet
  // (unlike ensureVisible, which needs the element to already exist).
  Future<void> tapOnceVisible(WidgetTester tester, Finder finder) async {
    await tester.dragUntilVisible(finder, find.byType(Scrollable).first, const Offset(0, -200));
    // dragUntilVisible can stop with the widget's centre just past the
    // viewport on a short test screen; bring it fully into view first.
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
  }

  testWidgets('shows validation errors when required fields are empty', (tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(pumpableSetupScreen());

    await tester.enterText(find.byType(TextFormField).at(0), '');
    await tester.enterText(find.byType(TextFormField).at(1), '');
    await tapOnceVisible(tester, find.text('Save & Connect'));
    await tester.pump();

    expect(find.text('Required'), findsNWidgets(2));
    expect(await repository.hasPersistedConfig(), isFalse);
  });

  testWidgets('rejects a non-wss:// URL', (tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(pumpableSetupScreen());

    await tester.enterText(find.byType(TextFormField).at(0), 'http://not-secure.example.com');
    await tester.enterText(find.byType(TextFormField).at(1), 'a-secret');
    await tapOnceVisible(tester, find.text('Save & Connect'));
    await tester.pump();

    expect(find.text('Must be a wss:// URL'), findsOneWidget);
    expect(await repository.hasPersistedConfig(), isFalse);
  });

  testWidgets('valid input saves settings via the repository', (tester) async {
    await tester.pumpWidget(pumpableSetupScreen());

    await tester.enterText(find.byType(TextFormField).at(0), 'wss://my-vps.example.com:9443');
    await tester.enterText(find.byType(TextFormField).at(1), 'a-real-secret');
    await tapOnceVisible(tester, find.text('Save & Connect'));
    await tester.pumpAndSettle();

    final saved = await repository.load();
    expect(saved.wssUrl, 'wss://my-vps.example.com:9443');
    expect(saved.hmacSecret, 'a-real-secret');
    expect(saved.backgroundKeepAliveMinutes, BridgeSettings.defaultBackgroundKeepAliveMinutes);
  });

  testWidgets('auth token is optional -- blank still saves', (tester) async {
    await tester.pumpWidget(pumpableSetupScreen());

    await tester.enterText(find.byType(TextFormField).at(0), 'wss://my-vps.example.com:9443');
    await tester.enterText(find.byType(TextFormField).at(1), 'a-real-secret');
    await tapOnceVisible(tester, find.text('Save & Connect'));
    await tester.pumpAndSettle();

    final saved = await repository.load();
    expect(saved.authToken, '');
  });

  testWidgets('a provided auth token is persisted', (tester) async {
    await tester.pumpWidget(pumpableSetupScreen());

    await tester.enterText(find.byType(TextFormField).at(0), 'wss://my-vps.example.com:9443');
    await tester.enterText(find.byType(TextFormField).at(1), 'a-real-secret');
    await tester.enterText(find.byType(TextFormField).at(2), 'a-jwt-bearer-token');
    await tapOnceVisible(tester, find.text('Save & Connect'));
    await tester.pumpAndSettle();

    final saved = await repository.load();
    expect(saved.authToken, 'a-jwt-bearer-token');
  });

  testWidgets('saves the selected background keep-alive duration', (tester) async {
    await tester.pumpWidget(pumpableSetupScreen());

    await tester.enterText(find.byType(TextFormField).at(0), 'wss://my-vps.example.com:9443');
    await tester.enterText(find.byType(TextFormField).at(1), 'a-real-secret');

    await tapOnceVisible(tester, find.byType(DropdownButtonFormField<int>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Off').last);
    await tester.pumpAndSettle();

    await tapOnceVisible(tester, find.text('Save & Connect'));
    await tester.pumpAndSettle();

    final saved = await repository.load();
    expect(saved.backgroundKeepAliveMinutes, 0);
  });

  group('no notes about how credentials are stored or secured', () {
    // Notes like that are for the VPS operator (bridge log, .env), not for the
    // person using the app. Word boundaries, because the dev toggle on this
    // screen is itself labelled "insecure".
    final note = RegExp(r'\b(stored|saved|kept|encrypted|secure|securely)\b', caseSensitive: false);

    Future<void> pumpWithTheme(WidgetTester tester, ThemeData? theme) => tester.pumpWidget(
          ProviderScope(
            overrides: [settingsRepositoryProvider.overrideWithValue(repository)],
            child: MaterialApp(theme: theme, home: const SetupScreen()),
          ),
        );

    testWidgets('classic design', (tester) async {
      await pumpWithTheme(tester, null);

      expect(find.textContaining('Enter the WSS address and shared secret'), findsOneWidget);
      expect(find.textContaining(note), findsNothing);
    });

    testWidgets('new design, with its header', (tester) async {
      await pumpWithTheme(tester, AppTheme.dark(AppDesign.midnight, true));

      expect(find.byKey(const Key('exp_screen_header')), findsOneWidget);
      expect(find.textContaining(note), findsNothing);
    });
  });
}
