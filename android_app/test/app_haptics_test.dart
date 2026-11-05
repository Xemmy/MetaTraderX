import 'package:android_app/app.dart';
import 'package:android_app/core/feedback/app_haptics.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/core/settings/bridge_settings.dart';
import 'package:android_app/core/settings/settings_providers.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/widgets/confirm_destructive_action.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Records every `HapticFeedback.vibrate` the app asks the platform for, by
/// its HapticFeedbackType name (e.g. `HapticFeedbackType.heavyImpact`).
List<String> _recordHaptics(WidgetTester tester) {
  final calls = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'HapticFeedback.vibrate') calls.add('${call.arguments}');
    return null;
  });
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
  return calls;
}

Widget _confirmHost({required bool danger, required ValueChanged<bool> onResult}) => MaterialApp(
  home: Scaffold(
    body: Builder(
      builder: (context) => TextButton(
        onPressed: () async => onResult(
          await confirmDestructiveAction(
            context,
            title: 'Close everything',
            body: 'Closes 3 positions.',
            danger: danger,
          ),
        ),
        child: const Text('open'),
      ),
    ),
  ),
);

void main() {
  testWidgets('each meaning maps to one platform haptic', (tester) async {
    final calls = _recordHaptics(tester);
    await AppHaptics.selection();
    await AppHaptics.tap();
    await AppHaptics.commit();
    await AppHaptics.alarm();
    expect(calls, [
      'HapticFeedbackType.selectionClick',
      'HapticFeedbackType.lightImpact',
      'HapticFeedbackType.mediumImpact',
      'HapticFeedbackType.heavyImpact',
    ]);
  });

  group('confirmDestructiveAction', () {
    testWidgets('confirming a destructive action gives the heavy pulse', (tester) async {
      final calls = _recordHaptics(tester);
      bool? result;
      await tester.pumpWidget(_confirmHost(danger: true, onResult: (r) => result = r));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(calls, isEmpty, reason: 'opening the dialog is not the decision');

      await tester.tap(find.widgetWithText(FilledButton, 'Close everything'));
      await tester.pumpAndSettle();
      expect(result, isTrue);
      expect(calls, ['HapticFeedbackType.heavyImpact']);
    });

    testWidgets('cancelling is silent', (tester) async {
      final calls = _recordHaptics(tester);
      bool? result;
      await tester.pumpWidget(_confirmHost(danger: true, onResult: (r) => result = r));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(result, isFalse);
      expect(calls, isEmpty);
    });

    testWidgets('a routine (non-danger) confirmation gives the lighter "sent" pulse', (tester) async {
      final calls = _recordHaptics(tester);
      await tester.pumpWidget(_confirmHost(danger: false, onResult: (_) {}));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Close everything'));
      await tester.pumpAndSettle();
      expect(calls, ['HapticFeedbackType.mediumImpact']);
    });
  });

  testWidgets('switching tab from the bottom bar clicks once; re-tapping the current tab does not', (tester) async {
    SharedPreferences.setMockInitialValues(const {});
    final calls = _recordHaptics(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(
            (ref) async => const BridgeSettings(
              wssUrl: 'wss://test.invalid:8443',
              hmacSecret: 'test-secret',
              allowInsecureCertificates: false,
            ),
          ),
          webSocketServiceProvider.overrideWithValue(WebSocketService()),
        ],
        child: const MetaTraderXApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.descendant(of: find.byType(BottomAppBar), matching: find.text('Dashboard')));
    await tester.pumpAndSettle();
    expect(calls, isEmpty);

    await tester.tap(find.text('Positions'));
    await tester.pumpAndSettle();
    expect(calls, ['HapticFeedbackType.selectionClick']);
  });
}
