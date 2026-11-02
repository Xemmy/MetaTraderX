import 'dart:io';

import 'package:android_app/core/theme/app_design.dart';
import 'package:android_app/core/theme/app_ornament.dart';
import 'package:android_app/core/theme/app_theme.dart';
import 'package:android_app/core/theme/app_typography.dart';
import 'package:android_app/widgets/charts/instrument_dial.dart';
import 'package:android_app/widgets/charts/ring_progress_chart.dart';
import 'package:android_app/widgets/entrance.dart';
import 'package:android_app/widgets/split_figure.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _host(ThemeData theme, Widget child, {bool reduceMotion = false}) => MaterialApp(
      theme: theme,
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduceMotion),
        child: Scaffold(body: Center(child: child)),
      ),
    );

RingProgressChart _ring() => const RingProgressChart(
      size: 120,
      rings: [RingSpec(value: 6.4, max: 20, color: Color(0xFF5BD6A0), label: 'Drawdown used')],
      center: Text('13.6%'),
    );

void main() {
  setUp(EntranceRegistry.reset);

  group('Chronograph theme', () {
    test('sets Geist everywhere and engraves section labels in Michroma', () {
      for (final theme in [AppTheme.dark(AppDesign.chronograph), AppTheme.light(AppDesign.chronograph)]) {
        expect(theme.textTheme.bodyMedium!.fontFamily, AppTypography.geist);
        expect(theme.appBarTheme.titleTextStyle!.fontFamily, AppTypography.geist);
        final ornament = theme.extension<AppOrnament>()!;
        expect(ornament.instrumentDials, isTrue);
        expect(ornament.engraved!.fontFamily, AppTypography.michroma);
      }
    });

    test('every other design keeps the platform font and no ornaments', () {
      for (final design in AppDesign.values.where((d) => d != AppDesign.chronograph)) {
        final theme = AppTheme.dark(design);
        expect(design.fontFamily, isNull);
        expect(theme.textTheme.bodyMedium!.fontFamily, isNot(AppTypography.geist));
        final ornament = theme.extension<AppOrnament>()!;
        expect(ornament.instrumentDials || ornament.crown || ornament.entrance || ornament.splitFigures, isFalse);
        expect(ornament.engraved, isNull);
      }
    });

    test('the bundled fonts and their licences are declared and present', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      for (final family in ['Geist', 'Michroma']) {
        expect(pubspec, contains('- family: $family'));
      }
      final assets = RegExp(r'asset: (assets/fonts/\S+\.ttf)').allMatches(pubspec).map((m) => m.group(1)!).toList();
      expect(assets, hasLength(6));
      for (final path in assets) {
        expect(File(path).existsSync(), isTrue, reason: path);
      }
      expect(File('assets/fonts/licenses/OFL-Geist.txt').existsSync(), isTrue);
      expect(File('assets/fonts/licenses/OFL-Michroma.txt').existsSync(), isTrue);
    });
  });

  group('InstrumentDial', () {
    testWidgets('a single ring becomes a dial under Chronograph, and stays a ring elsewhere', (tester) async {
      await tester.pumpWidget(_host(AppTheme.dark(AppDesign.chronograph), _ring()));
      await tester.pumpAndSettle();
      expect(find.byType(InstrumentDial), findsOneWidget);
      expect(find.text('13.6%'), findsOneWidget);

      await tester.pumpWidget(_host(AppTheme.dark(), _ring()));
      await tester.pumpAndSettle();
      expect(find.byType(InstrumentDial), findsNothing);
      expect(find.text('13.6%'), findsOneWidget);
    });

    testWidgets('sweeps once per launch, then settles without looping', (tester) async {
      await tester.pumpWidget(_host(AppTheme.dark(AppDesign.chronograph), _ring()));
      await tester.pump();
      expect(tester.binding.transientCallbackCount, greaterThan(0), reason: 'first show sweeps');
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0, reason: 'nothing keeps animating');

      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(_host(AppTheme.dark(AppDesign.chronograph), _ring()));
      await tester.pump();
      expect(tester.binding.transientCallbackCount, 0, reason: 'a second visit does not replay');
    });

    testWidgets('reduce motion lands on the final frame at once', (tester) async {
      await tester.pumpWidget(_host(AppTheme.dark(AppDesign.chronograph), _ring(), reduceMotion: true));
      await tester.pump();
      expect(tester.binding.transientCallbackCount, 0);
    });
  });

  group('SplitFigure', () {
    test('splits the decimals and any currency suffix off the whole part', () {
      expect(SplitFigure.split(r'$24,600.00'), (r'$24,600', '.00'));
      expect(SplitFigure.split('24,600.00 USD'), ('24,600', '.00 USD'));
      expect(SplitFigure.split(r'-$166.30'), (r'-$166', '.30'));
      expect(SplitFigure.split('¥4,120'), isNull);
      expect(SplitFigure.split('--'), isNull);
    });

    testWidgets('renders plain text outside Chronograph', (tester) async {
      await tester.pumpWidget(_host(AppTheme.dark(), const SplitFigure(r'$24,600.00')));
      expect(find.text(r'$24,600.00'), findsOneWidget);
      await tester.pumpWidget(_host(AppTheme.dark(AppDesign.chronograph), const SplitFigure(r'$24,600.00')));
      expect(find.text(r'$24,600.00'), findsOneWidget, reason: 'same text, split styling');
    });
  });

  group('EntranceReveal', () {
    testWidgets('plays once under Chronograph and never elsewhere', (tester) async {
      Widget reveal(ThemeData theme) =>
          _host(theme, const EntranceReveal(registryKey: 'block:test', index: 2, child: Text('block')));

      await tester.pumpWidget(reveal(AppTheme.dark()));
      expect(find.byType(EntranceReveal), findsOneWidget);
      expect(find.descendant(of: find.byType(EntranceReveal), matching: find.byType(FadeTransition)), findsNothing);

      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(reveal(AppTheme.dark(AppDesign.chronograph)));
      final own = find.descendant(of: find.byType(EntranceReveal), matching: find.byType(FadeTransition));
      expect(tester.widget<FadeTransition>(own).opacity.value, 0);
      await tester.pumpAndSettle();
      expect(tester.widget<FadeTransition>(own).opacity.value, 1);

      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(reveal(AppTheme.dark(AppDesign.chronograph)));
      expect(find.descendant(of: find.byType(EntranceReveal), matching: find.byType(FadeTransition)), findsNothing);
    });
  });
}
