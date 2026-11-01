import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:android_app/core/settings/feature_flags_providers.dart';
import 'package:android_app/core/settings/feature_flags_repository.dart';
import 'package:android_app/core/theme/app_design.dart';
import 'package:android_app/core/theme/app_experimental.dart';
import 'package:android_app/core/theme/app_theme.dart';
import 'package:android_app/widgets/exp/exp_tab_headers.dart';
import 'package:android_app/widgets/exp/exp_widgets.dart';

void main() {
  group('AppTheme experimental mode', () {
    test('off by default, on when asked', () {
      expect(AppTheme.dark().extension<AppExperimental>()!.enabled, isFalse);
      expect(AppTheme.dark(AppDesign.midnight, true).extension<AppExperimental>()!.enabled, isTrue);
    });

    test('classic components are untouched when off', () {
      expect(AppTheme.dark().segmentedButtonTheme.style, isNull);
      expect(AppTheme.dark().switchTheme.thumbColor, isNull);
    });

    test('restyles components for every design and brightness when on', () {
      for (final design in AppDesign.values) {
        for (final theme in [AppTheme.light(design, true), AppTheme.dark(design, true)]) {
          expect(theme.segmentedButtonTheme.style, isNotNull);
          expect(theme.cardTheme.elevation, 0);
        }
      }
    });
  });

  group('context.isExperimental', () {
    testWidgets('is false without a theme extension', (tester) async {
      late bool value;
      await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
        value = c.isExperimental;
        return const SizedBox();
      })));
      expect(value, isFalse);
    });

    testWidgets('follows the theme', (tester) async {
      late bool value;
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.dark(AppDesign.classic, true),
        home: Builder(builder: (c) {
          value = c.isExperimental;
          return const SizedBox();
        }),
      ));
      expect(value, isTrue);
    });
  });

  testWidgets('ExpScreenHeader shows the title and every figure', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark(AppDesign.midnight, true),
      home: const Scaffold(
        body: ExpScreenHeader(
          icon: Icons.list_alt_outlined,
          title: 'Positions',
          subtitle: 'Everything open',
          stats: [ExpStat('Floating', '--'), ExpStat('Open', '3')],
        ),
      ),
    ));
    expect(find.text('Positions'), findsOneWidget);
    expect(find.text('Floating'), findsOneWidget);
    expect(find.text('--'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
  });

  testWidgets('ExpTabHeader renders nothing while the flag is off', (tester) async {
    // The new design ships ON, so "off" has to be set explicitly -- both the
    // stored value and the first frame's state, which FeatureFlagsNotifier
    // would otherwise build with the shipped default before its load lands.
    SharedPreferences.setMockInitialValues({'feature_new_design_v2': false});
    await tester.pumpWidget(
      ProviderScope(
        overrides: [featureFlagsProvider.overrideWith((ref) => _NewDesignOffFlags())],
        child: const MaterialApp(home: Scaffold(body: ExpTabHeader(ExpTab.positions))),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('exp_screen_header')), findsNothing);
    expect(find.text('Positions'), findsNothing);
  });
}

/// The real flags notifier, starting with the new design off.
class _NewDesignOffFlags extends FeatureFlagsNotifier {
  _NewDesignOffFlags() : super(FeatureFlagsRepository()) {
    state = state.copyWith(useExperimentalDesign: false);
  }
}
