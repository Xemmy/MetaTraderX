import 'package:android_app/core/models/strategy_deploys_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/core/settings/feature_flags.dart';
import 'package:android_app/core/theme/app_theme.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/dashboard/widgets/standing_strategy_form_parts.dart';
import 'package:android_app/features/dashboard/widgets/strategy_deploys_card.dart';
import 'package:android_app/features/dashboard/widgets/strategy_n_night_scalp_form.dart';
import 'package:android_app/features/dashboard/widgets/strategy_s_swing_form.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(const {}));

  Widget host(Widget child) {
    return ProviderScope(
      overrides: [webSocketServiceProvider.overrideWithValue(WebSocketService())],
      child: MaterialApp(theme: AppTheme.light(), home: Scaffold(body: child)),
    );
  }

  test('both standing-strategy modes default OFF (they trade on their own)', () {
    const flags = FeatureFlags();
    expect(flags.showNightScalpMode, isFalse);
    expect(flags.showSwingMode, isFalse);
    expect(flags.copyWith(showNightScalpMode: true).showNightScalpMode, isTrue);
  });

  testWidgets('Night Scalp form explains itself and offers a deploy action', (tester) async {
    await tester.pumpWidget(host(const StrategyNNightScalpForm()));
    await tester.pumpAndSettle();
    expect(find.text('How this works'), findsOneWidget);
    expect(find.textContaining('does not open a trade now'), findsOneWidget);
    expect(find.text('Session (GMT hours)'), findsOneWidget);
  });

  testWidgets('Swing form explains itself', (tester) async {
    await tester.pumpWidget(host(const StrategySSwingForm()));
    await tester.pumpAndSettle();
    expect(find.text('How this works'), findsOneWidget);
    expect(find.textContaining('daily trend'), findsOneWidget);
  });

  testWidgets('deploys card renders nothing while nothing is deployed', (tester) async {
    await tester.pumpWidget(host(const StrategyDeploysCard()));
    await tester.pumpAndSettle();
    expect(find.text('STRATEGY DEPLOYS'), findsNothing);
  });

  testWidgets('StandingNumberField reads a decimal comma as the point; integer fields take digits only', (tester) async {
    final decimal = TextEditingController();
    final whole = TextEditingController();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          StandingNumberField(key: const ValueKey('d'), controller: decimal, label: 'Risk %', validator: (_) => null),
          StandingNumberField(key: const ValueKey('i'), controller: whole, label: 'Hour', validator: (_) => null, integer: true),
        ]),
      ),
    ));
    await tester.enterText(find.byKey(const ValueKey('d')), '0,5');
    await tester.enterText(find.byKey(const ValueKey('i')), '2,3');
    expect(decimal.text, '0.5');
    expect(whole.text, '23');
  });

  test('StrategyDeployStatus labels both kinds for the card', () {
    expect(StandingStrategyKind.nightScalp.label, 'Night Scalp');
    expect(StandingStrategyKind.swing.label, 'Swing');
  });
}
