import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/features/dashboard/widgets/emergency_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  basketScopeCopyTests();

  Widget pumpable(Widget child) => MaterialApp(
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );

  EmergencyPanel buildPanel({
    bool expanded = true,
    bool connected = true,
    VoidCallback? onCloseAll,
    VoidCallback? onNukeAll,
    VoidCallback? onReverseAll,
    VoidCallback? onPanicBreakeven,
  }) {
    return EmergencyPanel(
      expanded: expanded,
      connected: connected,
      onCloseAll: onCloseAll,
      onNukeAll: onNukeAll,
      onReverseAll: onReverseAll,
      onPanicBreakeven: onPanicBreakeven,
    );
  }

  // The header ("Emergency Actions" title, tap-to-expand) moved out of this
  // widget to `PanelToggleHeader` -- the Positions tab now drives `expanded`
  // externally so this panel's body can sit side-by-side with Basket
  // Control's header. See positions_tab.dart.
  testWidgets('renders nothing while collapsed', (tester) async {
    await tester.pumpWidget(pumpable(buildPanel(expanded: false)));

    expect(find.text('Close All'), findsNothing);
    expect(find.text('Reverse All Positions'), findsNothing);
  });

  testWidgets('renders its buttons once expanded', (tester) async {
    await tester.pumpWidget(pumpable(buildPanel()));

    expect(find.text('Close All'), findsOneWidget);
    expect(find.text('Nuke All'), findsOneWidget);
    expect(find.text('Reverse All Positions'), findsOneWidget);
    expect(find.text('Panic Break-Even'), findsOneWidget);
  });

  testWidgets('Close All requires confirmation before firing', (tester) async {
    var tapped = false;
    await tester.pumpWidget(
      pumpable(buildPanel(onCloseAll: () => tapped = true)),
    );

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
    await tester.pumpWidget(
      pumpable(buildPanel(onNukeAll: () => tapped = true)),
    );

    await tester.tap(find.text('Nuke All'));
    await tester.pumpAndSettle();

    expect(tapped, isFalse);
    expect(find.text('Nuke All?'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Nuke All').last);
    await tester.pumpAndSettle();

    expect(tapped, isTrue);
  });

  testWidgets('Reverse All Positions requires confirmation before firing', (
    tester,
  ) async {
    var tapped = false;
    await tester.pumpWidget(
      pumpable(buildPanel(onReverseAll: () => tapped = true)),
    );

    await tester.tap(find.text('Reverse All Positions'));
    await tester.pumpAndSettle();

    expect(tapped, isFalse);
    expect(find.text('Reverse All Positions?'), findsOneWidget);

    await tester.tap(
      find.widgetWithText(FilledButton, 'Reverse All Positions').last,
    );
    await tester.pumpAndSettle();

    expect(tapped, isTrue);
  });

  testWidgets('Panic Break-Even requires confirmation before firing', (
    tester,
  ) async {
    var tapped = false;
    await tester.pumpWidget(
      pumpable(buildPanel(onPanicBreakeven: () => tapped = true)),
    );

    await tester.tap(find.text('Panic Break-Even'));
    await tester.pumpAndSettle();

    expect(tapped, isFalse);
    expect(find.text('Panic Break-Even?'), findsOneWidget);

    await tester.tap(
      find.widgetWithText(FilledButton, 'Panic Break-Even').last,
    );
    await tester.pumpAndSettle();

    expect(tapped, isTrue);
  });

  testWidgets('cancelling the confirmation dialog does not fire the action', (
    tester,
  ) async {
    var tapped = false;
    await tester.pumpWidget(
      pumpable(buildPanel(onCloseAll: () => tapped = true)),
    );

    await tester.tap(find.text('Close All'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(tapped, isFalse);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('disconnected disables every action', (tester) async {
    await tester.pumpWidget(pumpable(buildPanel(connected: false)));

    // OutlinedButton.icon/FilledButton.icon return private subclasses, so
    // byType's exact-type match won't find them -- bySubtype does an `is`
    // test instead, which works for either the plain or `.icon` variant.
    for (final button in tester.widgetList<OutlinedButton>(
      find.bySubtype<OutlinedButton>(),
    )) {
      expect(button.onPressed, isNull);
    }
    for (final button in tester.widgetList<FilledButton>(
      find.bySubtype<FilledButton>(),
    )) {
      expect(button.onPressed, isNull);
    }
  });
}

/// The confirmation copy must name the trades a command will actually hit.
///
/// These dialogs said "every position this EA owns" unconditionally, which was
/// accurate at the default scope and became a lie the moment the trader widened
/// it -- and, read the other way, was the reason Panic Break-Even doing nothing
/// to a hand-opened trade looked like a bug rather than a setting.
void basketScopeCopyTests() {
  Widget pumpable(Widget child) => MaterialApp(
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );

  Future<void> openDialog(
    WidgetTester tester,
    BasketCommandScope scope,
    String button,
  ) async {
    await tester.pumpWidget(
      pumpable(
        EmergencyPanel(
          expanded: true,
          connected: true,
          basketScope: scope,
          onCloseAll: () {},
          onNukeAll: () {},
          onReverseAll: () {},
          onPanicBreakeven: () {},
        ),
      ),
    );
    await tester.tap(find.text(button));
    await tester.pumpAndSettle();
  }

  String dialogBody(WidgetTester tester) {
    // The body is the only Text in the dialog that is not a title or button.
    return tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data ?? '')
        .firstWhere((s) => s.contains('position'), orElse: () => '');
  }

  testWidgets(
    'at the default scope Panic Break-Even says it only touches EA-opened trades',
    (tester) async {
      await openDialog(tester, BasketCommandScope.eaOnly, 'Panic Break-Even');
      final body = dialogBody(tester);
      expect(body, contains('the EA opened'));
      expect(body, isNot(contains('hand-opened')));
    },
  );

  testWidgets('with hand-opened trades in scope Panic Break-Even says so', (
    tester,
  ) async {
    await openDialog(
      tester,
      BasketCommandScope.eaAndManual,
      'Panic Break-Even',
    );
    final body = dialogBody(tester);
    expect(body, contains('hand-opened'));
    // And warns about the case that only arises once manual trades are in
    // scope: a trade that has never carried a stop loss gets one.
    expect(body, contains('no stop loss'));
  });

  testWidgets(
    'at the widest scope Close All admits it reaches other EAs\' trades',
    (tester) async {
      await openDialog(tester, BasketCommandScope.all, 'Close All');
      expect(dialogBody(tester), contains('other EAs'));
    },
  );

  testWidgets('Nuke All names the scope too', (tester) async {
    await openDialog(tester, BasketCommandScope.eaAndManual, 'Nuke All');
    expect(dialogBody(tester), contains('hand-opened'));
  });
}
