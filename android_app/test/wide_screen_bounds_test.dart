import 'package:android_app/widgets/wide_screen_bounds.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<double> _contentWidth(WidgetTester tester, double screenWidth) async {
  tester.view.physicalSize = Size(screenWidth, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    const MaterialApp(home: Scaffold(body: WideScreenBounds(child: SizedBox.expand(key: ValueKey('c'))))),
  );
  return tester.getSize(find.byKey(const ValueKey('c'))).width;
}

void main() {
  testWidgets('a phone-width screen is left untouched', (tester) async {
    expect(await _contentWidth(tester, 400), 400);
  });

  testWidgets('a tablet-width screen gets a capped, centred column', (tester) async {
    expect(await _contentWidth(tester, 1400), kMaxContentWidth);
    final left = tester.getTopLeft(find.byKey(const ValueKey('c'))).dx;
    expect(left, (1400 - kMaxContentWidth) / 2);
  });
}
