import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/dashboard/widgets/strategy_z_vwap_form.dart';
import 'package:android_app/core/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The VWAP Fade form has no Buy/Sell control and no lot size field. Both are
/// deliberate -- it arms a standing rule rather than opening a trade -- but
/// an absence reads as an omission unless the screen says otherwise, and it
/// did not.
void main() {
  setUp(() => SharedPreferences.setMockInitialValues(const {}));

  Widget host() {
    return ProviderScope(
      overrides: [webSocketServiceProvider.overrideWithValue(WebSocketService())],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: StrategyZVwapForm()),
      ),
    );
  }

  testWidgets('explains itself before asking for any input', (tester) async {
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    expect(find.text('How this works'), findsOneWidget);
  });

  testWidgets('answers why there is no Buy or Sell, and no lot size', (tester) async {
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    expect(find.textContaining('does not open a trade now'), findsOneWidget);
    expect(find.textContaining('no Buy or Sell to pick'), findsOneWidget);
    expect(find.textContaining('no lot size to set'), findsOneWidget);
  });

  testWidgets('the explainer precedes the symbol field', (tester) async {
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    final explainer = tester.getTopLeft(find.text('How this works')).dy;
    final symbolField = tester.getTopLeft(find.byKey(const ValueKey('symbol-selector-field'))).dy;

    expect(
      explainer,
      lessThan(symbolField),
      reason: 'it describes what is about to be configured, so it has to arrive first',
    );
  });
}
