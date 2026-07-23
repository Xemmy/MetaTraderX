import 'package:android_app/core/settings/bridge_settings.dart';
import 'package:android_app/core/settings/settings_providers.dart';
import 'package:android_app/core/settings/settings_repository.dart';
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

  testWidgets('shows validation errors when required fields are empty', (tester) async {
    await tester.pumpWidget(pumpableSetupScreen());

    await tester.enterText(find.byType(TextFormField).at(0), '');
    await tester.enterText(find.byType(TextFormField).at(1), '');
    await tester.tap(find.text('Save & Connect'));
    await tester.pump();

    expect(find.text('Required'), findsNWidgets(2));
    expect(await repository.hasPersistedConfig(), isFalse);
  });

  testWidgets('rejects a non-wss:// URL', (tester) async {
    await tester.pumpWidget(pumpableSetupScreen());

    await tester.enterText(find.byType(TextFormField).at(0), 'http://not-secure.example.com');
    await tester.enterText(find.byType(TextFormField).at(1), 'a-secret');
    await tester.tap(find.text('Save & Connect'));
    await tester.pump();

    expect(find.text('Must be a wss:// URL'), findsOneWidget);
    expect(await repository.hasPersistedConfig(), isFalse);
  });

  testWidgets('valid input saves settings via the repository', (tester) async {
    await tester.pumpWidget(pumpableSetupScreen());

    await tester.enterText(find.byType(TextFormField).at(0), 'wss://my-vps.example.com:9443');
    await tester.enterText(find.byType(TextFormField).at(1), 'a-real-secret');
    await tester.tap(find.text('Save & Connect'));
    await tester.pumpAndSettle();

    final saved = await repository.load();
    expect(saved.wssUrl, 'wss://my-vps.example.com:9443');
    expect(saved.hmacSecret, 'a-real-secret');
    expect(saved.backgroundKeepAliveMinutes, BridgeSettings.defaultBackgroundKeepAliveMinutes);
  });

  testWidgets('saves the selected background keep-alive duration', (tester) async {
    await tester.pumpWidget(pumpableSetupScreen());

    await tester.enterText(find.byType(TextFormField).at(0), 'wss://my-vps.example.com:9443');
    await tester.enterText(find.byType(TextFormField).at(1), 'a-real-secret');

    await tester.tap(find.byType(DropdownButtonFormField<int>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Off').last);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Save & Connect'));
    await tester.pumpAndSettle();

    final saved = await repository.load();
    expect(saved.backgroundKeepAliveMinutes, 0);
  });
}
