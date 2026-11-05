import 'package:android_app/core/theme/app_tokens.dart';
import 'package:android_app/widgets/pnl_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(body: Center(child: child)),
);

void main() {
  testWidgets('uses tabular figures by default, so a ticking figure never re-flows', (tester) async {
    await tester.pumpWidget(_host(const PnlText(12.5)));
    final text = tester.widget<Text>(find.text('+12.50'));
    expect(text.style!.fontFeatures, contains(const FontFeature.tabularFigures()));
    expect(text.style!.color, AppTokens.dark.positive);
  });

  testWidgets("keeps a caller's own font features", (tester) async {
    const own = [FontFeature.slashedZero()];
    await tester.pumpWidget(_host(const PnlText(-3, style: TextStyle(fontFeatures: own))));
    final text = tester.widget<Text>(find.text('-3.00'));
    expect(text.style!.fontFeatures, own);
    expect(text.style!.color, AppTokens.dark.negative);
  });

  testWidgets('exactly zero is neither profit nor loss', (tester) async {
    await tester.pumpWidget(_host(const PnlText(0)));
    expect(tester.widget<Text>(find.text('0.00')).style!.color, AppTokens.dark.textSecondary);
  });
}
