import 'package:android_app/features/dashboard/widgets/quick_offset_chips.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget pumpable(Widget child) => MaterialApp(home: Scaffold(body: child));

  testWidgets('renders a chip per offset, formatting whole numbers without a decimal', (tester) async {
    await tester.pumpWidget(pumpable(QuickOffsetChips(offsets: const [20, 50.5, 100], onSelected: (_) {})));

    expect(find.text('20 pips'), findsOneWidget);
    expect(find.text('50.5 pips'), findsOneWidget);
    expect(find.text('100 pips'), findsOneWidget);
  });

  testWidgets('tapping a chip invokes onSelected with that offset', (tester) async {
    double? selected;
    await tester.pumpWidget(pumpable(QuickOffsetChips(offsets: const [20, 50, 100], onSelected: (v) => selected = v)));

    await tester.tap(find.text('50 pips'));
    await tester.pump();

    expect(selected, 50.0);
  });

  testWidgets('shows the optional label when provided', (tester) async {
    await tester.pumpWidget(pumpable(
      QuickOffsetChips(offsets: const [20], onSelected: (_) {}, label: 'Quick set'),
    ));

    expect(find.text('Quick set'), findsOneWidget);
  });

  testWidgets('omits the label row when not provided', (tester) async {
    await tester.pumpWidget(pumpable(QuickOffsetChips(offsets: const [20], onSelected: (_) {})));

    expect(find.byType(Text), findsOneWidget); // just the chip's own label
  });
}
