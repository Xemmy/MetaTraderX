import 'package:android_app/features/settings/widgets/ea_write_status.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _host(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  group('EaApplyingRow', () {
    testWidgets('shows Applying… while waiting', (tester) async {
      await tester.pumpWidget(_host(const EaApplyingRow(timedOut: false)));
      expect(find.text('Applying…'), findsOneWidget);
    });

    testWidgets('shows the timed-out message once the wait expires', (tester) async {
      await tester.pumpWidget(_host(const EaApplyingRow(timedOut: true)));
      expect(find.text('The EA has not confirmed. The values above are the last it reported.'), findsOneWidget);
    });

    testWidgets('takes a custom timed-out message', (tester) async {
      await tester.pumpWidget(_host(const EaApplyingRow(timedOut: true, timedOutMessage: 'custom')));
      expect(find.text('custom'), findsOneWidget);
    });
  });

  group('PendingChangesBar', () {
    testWidgets('pluralizes the count', (tester) async {
      await tester.pumpWidget(_host(PendingChangesBar(count: 1, onDiscard: () {}, onApply: () {})));
      expect(find.text('1 change pending'), findsOneWidget);
      await tester.pumpWidget(_host(PendingChangesBar(count: 3, onDiscard: () {}, onApply: () {})));
      expect(find.text('3 changes pending'), findsOneWidget);
    });

    testWidgets('wires Discard, Apply and the Apply key', (tester) async {
      var discarded = 0;
      var applied = 0;
      await tester.pumpWidget(_host(PendingChangesBar(
        count: 2,
        onDiscard: () => discarded++,
        onApply: () => applied++,
        applyKey: const ValueKey('apply'),
      )));
      await tester.tap(find.text('Discard'));
      await tester.tap(find.byKey(const ValueKey('apply')));
      expect(discarded, 1);
      expect(applied, 1);
    });
  });
}
