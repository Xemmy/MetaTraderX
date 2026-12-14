import 'package:android_app/core/theme/app_design.dart';
import 'package:android_app/features/main/state/selected_tab_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/pump_app.dart';

/// Renders every tab of the app shell in every shipped look (5 designs x
/// light/dark) at 1.0x and 1.3x text, on a phone-sized surface. Fails on any
/// framework error during build or layout -- a RenderFlex overflow included --
/// which the default classic-dark, un-themed tests never exercise.
void main() {
  setUp(() => SharedPreferences.setMockInitialValues(const {}));

  const tabs = {
    kDashboardTabIndex: 'Dashboard',
    kExecutionTabIndex: 'Execution',
    kPositionsTabIndex: 'Positions',
    kActivityTabIndex: 'Analytics',
    kMarketTabIndex: 'Market',
  };

  for (final look in kAllLooks) {
    for (final scale in const [1.0, 1.3]) {
      testWidgets('${look.design.label} ${look.brightness.name} at ${scale}x: every tab renders cleanly', (tester) async {
        final container = await pumpFullApp(tester, design: look.design, brightness: look.brightness, textScale: scale);
        expect(Theme.of(tester.element(find.byType(Scaffold).first)).brightness, look.brightness);
        for (final entry in tabs.entries) {
          container.read(selectedTabProvider.notifier).state = entry.key;
          await tester.pumpAndSettle();
          final error = tester.takeException();
          expect(error, isNull, reason: '${entry.value} tab: ${error is FlutterError ? error.toStringDeep() : error}');
        }
        await disposeFullApp(tester, container);
      });
    }
  }

  test('the sweep covers every design', () {
    expect({for (final l in kAllLooks) l.design}, AppDesign.values.toSet());
    expect(kAllLooks.length, AppDesign.values.length * 2);
  });
}
