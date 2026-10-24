import 'package:android_app/core/models/execution_preset.dart';
import 'package:android_app/core/settings/execution_preset_repository.dart';
import 'package:android_app/features/execution/screens/trade_styles_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('StyleSettings', () {
    test('falls back to the built-in numbers', () {
      const s = StyleSettings();
      expect(s.riskFor(ExecutionStrategy.intraday), 1.0);
      expect(s.ratioFor(ExecutionStrategy.intraday), 2.0);
    });

    test('round-trips through ExecutionPrefs JSON and ignores out-of-range values', () {
      final prefs = const ExecutionPrefs().copyWith(
        styles: const StyleSettings().withStyle(
          ExecutionStrategy.intraday,
          const StyleParams(riskPercent: 2, rewardRatio: 2.5),
        ),
      );
      final back = ExecutionPrefs.fromJson(prefs.toJson());
      expect(back.styles.riskFor(ExecutionStrategy.intraday), 2);
      expect(back.styles.ratioFor(ExecutionStrategy.intraday), 2.5);
      expect(back.styles.riskFor(ExecutionStrategy.scalper), 0.5);

      final corrupt = StyleSettings.fromJson({
        'intraday': {'risk': 99, 'ratio': 2},
        'position': {'risk': 'x'},
      });
      expect(corrupt.isDefault, isTrue);
      expect(const ExecutionPrefs().toJson().containsKey('styles'), isFalse);
    });
  });

  group('Trade styles screen', () {
    Future<ProviderContainer> open(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues(const {});
      tester.view.physicalSize = const Size(412, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final container = ProviderContainer();
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: TradeStylesScreen()),
      ));
      await tester.pumpAndSettle();
      return container;
    }

    testWidgets('saving stores the edited numbers', (tester) async {
      final container = await open(tester);
      await tester.enterText(find.byKey(const ValueKey('style-risk-intraday')), '2');
      await tester.enterText(find.byKey(const ValueKey('style-ratio-intraday')), '2.5');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('styles-save')));
      await tester.pumpAndSettle();

      final styles = container.read(executionSettingsProvider).prefs.styles;
      expect(styles.riskFor(ExecutionStrategy.intraday), 2);
      expect(styles.ratioFor(ExecutionStrategy.intraday), 2.5);
      expect(styles.riskFor(ExecutionStrategy.scalper), 0.5);
      container.dispose();
    });

    testWidgets('an out-of-range value disables Save; reset restores defaults', (tester) async {
      final container = await open(tester);
      FilledButton save() => tester.widget<FilledButton>(find.byKey(const ValueKey('styles-save')));

      await tester.enterText(find.byKey(const ValueKey('style-risk-scalper')), '50');
      await tester.pumpAndSettle();
      expect(save().onPressed, isNull);

      await tester.tap(find.byKey(const ValueKey('styles-reset')));
      await tester.pumpAndSettle();
      expect(save().onPressed, isNotNull);
      container.dispose();
    });
  });
}
