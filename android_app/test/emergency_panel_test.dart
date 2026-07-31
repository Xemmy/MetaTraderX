import 'package:android_app/features/dashboard/widgets/emergency_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget pumpable(Widget child) => MaterialApp(home: Scaffold(body: SingleChildScrollView(child: child)));

  EmergencyPanel buildPanel({
    bool connected = true,
    VoidCallback? onCloseAll,
    VoidCallback? onNukeAll,
    VoidCallback? onReverseAll,
    VoidCallback? onPanicBreakeven,
  }) {
    return EmergencyPanel(
      connected: connected,
      onCloseAll: onCloseAll,
      onNukeAll: onNukeAll,
      onReverseAll: onReverseAll,
      onPanicBreakeven: onPanicBreakeven,
    );
  }

  Future<void> expandPanel(WidgetTester tester) async {
    await tester.tap(find.text('Emergency Actions'));
    await tester.pumpAndSettle();
  }

  testWidgets('is collapsed by default -- action buttons are not visible', (tester) async {
    await tester.pumpWidget(pumpable(buildPanel()));

    expect(find.text('Emergency Actions'), findsOneWidget);
    expect(find.text('Close All'), findsNothing);
    expect(find.text('Reverse All Positions'), findsNothing);
  });

  testWidgets('Close All requires confirmation before firing', (tester) async {
    var tapped = false;
    await tester.pumpWidget(pumpable(buildPanel(onCloseAll: () => tapped = true)));
    await expandPanel(tester);

    await tester.tap(find.text('Close All'));
    await tester.pumpAndSettle();

    expect(tapped, isFalse);
    expect(find.text('Close All?'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Close All'));
    await tester.pumpAndSettle();

    expect(tapped, isTrue);
  });

  testWidgets('Nuke All requires confirmation before firing', (tester) async {
    var tapped = false;
    await tester.pumpWidget(pumpable(buildPanel(onNukeAll: () => tapped = true)));
    await expandPanel(tester);

    await tester.tap(find.text('Nuke All'));
    await tester.pumpAndSettle();

    expect(tapped, isFalse);
    expect(find.text('Nuke All?'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Nuke All').last);
    await tester.pumpAndSettle();

    expect(tapped, isTrue);
  });

  testWidgets('Reverse All Positions requires confirmation before firing', (tester) async {
    var tapped = false;
    await tester.pumpWidget(pumpable(buildPanel(onReverseAll: () => tapped = true)));
    await expandPanel(tester);

    await tester.tap(find.text('Reverse All Positions'));
    await tester.pumpAndSettle();

    expect(tapped, isFalse);
    expect(find.text('Reverse All Positions?'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Reverse All Positions').last);
    await tester.pumpAndSettle();

    expect(tapped, isTrue);
  });

  testWidgets('Panic Break-Even requires confirmation before firing', (tester) async {
    var tapped = false;
    await tester.pumpWidget(pumpable(buildPanel(onPanicBreakeven: () => tapped = true)));
    await expandPanel(tester);

    await tester.tap(find.text('Panic Break-Even'));
    await tester.pumpAndSettle();

    expect(tapped, isFalse);
    expect(find.text('Panic Break-Even?'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Panic Break-Even').last);
    await tester.pumpAndSettle();

    expect(tapped, isTrue);
  });

  testWidgets('cancelling the confirmation dialog does not fire the action', (tester) async {
    var tapped = false;
    await tester.pumpWidget(pumpable(buildPanel(onCloseAll: () => tapped = true)));
    await expandPanel(tester);

    await tester.tap(find.text('Close All'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(tapped, isFalse);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('disconnected disables every action', (tester) async {
    await tester.pumpWidget(pumpable(buildPanel(connected: false)));
    await expandPanel(tester);

    // OutlinedButton.icon/FilledButton.icon return private subclasses, so
    // byType's exact-type match won't find them -- bySubtype does an `is`
    // test instead, which works for either the plain or `.icon` variant.
    for (final button in tester.widgetList<OutlinedButton>(find.bySubtype<OutlinedButton>())) {
      expect(button.onPressed, isNull);
    }
    for (final button in tester.widgetList<FilledButton>(find.bySubtype<FilledButton>())) {
      expect(button.onPressed, isNull);
    }
  });
}
