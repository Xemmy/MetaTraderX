import 'package:android_app/core/models/account_snapshot.dart';
import 'package:android_app/core/models/broker_symbol.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/dashboard/state/dashboard_notifier.dart';
import 'package:android_app/features/dashboard/state/dashboard_state.dart';
import 'package:android_app/widgets/symbol_selector_widget.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Seeds [DashboardState] directly instead of driving it through a socket:
/// these tests are about the picker's behaviour given a catalog, not about
/// how the catalog got there (that path is covered by broker_symbol_test.dart
/// and the bridge's own symbolMapper tests). The base WebSocketService is
/// never connected, so the picker's on-open refresh is a harmless no-op.
class _SeededDashboardNotifier extends DashboardNotifier {
  _SeededDashboardNotifier(DashboardState seed) : super(WebSocketService()) {
    state = seed;
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
  });

  const brokerCatalog = SymbolCatalog(
    symbols: [
      BrokerSymbol(broker: 'EURUSDm', canonical: 'EURUSD'),
      BrokerSymbol(broker: 'EURGBPm', canonical: 'EURGBP'),
      BrokerSymbol(broker: 'XAUUSDm', canonical: 'XAUUSD'),
      BrokerSymbol(broker: 'US30.cash', canonical: 'US30'),
    ],
    synced: true,
  );

  Widget host({
    required List<String> selected,
    required ValueChanged<List<String>> onChanged,
    bool multiSelect = false,
    SymbolCatalog catalog = brokerCatalog,
    String? errorText,
    bool compact = false,
  }) {
    final seed = DashboardState(
      accounts: {'500123': AccountSnapshot(symbolCatalog: catalog)},
      selectedAccountId: '500123',
    );
    return ProviderScope(
      overrides: [dashboardProvider.overrideWith((ref) => _SeededDashboardNotifier(seed))],
      child: MaterialApp(
        home: Scaffold(
          body: SymbolSelectorWidget(
            selected: selected,
            onSelectionChanged: onChanged,
            multiSelect: multiSelect,
            errorText: errorText,
            compact: compact,
          ),
        ),
      ),
    );
  }

  testWidgets('compact collapses one chosen symbol into a slim pill that still opens the picker', (tester) async {
    await tester.pumpWidget(host(selected: const ['EURUSDm'], onChanged: (_) {}));
    await tester.pumpAndSettle();
    final full = tester.getSize(find.byKey(const ValueKey('symbol-selector-field'))).height;

    await tester.pumpWidget(host(selected: const ['EURUSDm'], onChanged: (_) {}, compact: true));
    await tester.pumpAndSettle();
    final pill = tester.getSize(find.byKey(const ValueKey('symbol-selector-field')));
    expect(pill.height, 32);
    expect(pill.height, lessThan(full));
    expect(find.text('EURUSDm'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('symbol-selector-field')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('symbol-picker-search')), findsOneWidget);
  });

  testWidgets('compact is ignored with nothing chosen, an error, or multi-select', (tester) async {
    Future<double> height(Widget w) async {
      await tester.pumpWidget(w);
      await tester.pumpAndSettle();
      return tester.getSize(find.byKey(const ValueKey('symbol-selector-field'))).height;
    }

    expect(await height(host(selected: const [], onChanged: (_) {}, compact: true)), greaterThan(32));
    expect(
      await height(host(selected: const ['EURUSDm'], onChanged: (_) {}, compact: true, errorText: 'Pick one')),
      greaterThan(32),
    );
    expect(
      await height(host(selected: const ['EURUSDm'], onChanged: (_) {}, compact: true, multiSelect: true)),
      greaterThan(32),
    );
  });

  testWidgets('keeps the category chips in the picker, not above the field', (tester) async {
    // The row used to be mirrored inline, costing every form carrying a
    // symbol a full extra row of height to filter a list that was not on
    // screen. It now exists only where the list does.
    await tester.pumpWidget(host(selected: const [], onChanged: (_) {}));
    await tester.pumpAndSettle();

    for (final label in ['All', 'FX Majors', 'FX Minors', 'Metals & Energy', 'Indices']) {
      expect(find.text(label), findsNothing, reason: '$label should not render inline');
    }

    await tester.tap(find.byKey(const ValueKey('symbol-selector-field')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('symbol-browse-all')));
    await tester.pumpAndSettle();

    for (final label in ['All', 'FX Majors', 'FX Minors', 'Metals & Energy', 'Indices']) {
      expect(find.text(label), findsOneWidget, reason: '$label should render in the picker');
    }
  });

  testWidgets('does not spend a line restating what the dropdown arrow says', (tester) async {
    await tester.pumpWidget(host(selected: const [], onChanged: (_) {}));
    await tester.pumpAndSettle();

    expect(find.text('Tap to choose a symbol'), findsNothing);
  });

  testWidgets('multi-select shows selected symbols as chips and removes one on dismiss', (tester) async {
    var latest = <String>['EURUSDm', 'XAUUSDm'];
    await tester.pumpWidget(host(selected: latest, onChanged: (s) => latest = s, multiSelect: true));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('selected-symbol-EURUSDm')), findsOneWidget);
    expect(find.byKey(const ValueKey('selected-symbol-XAUUSDm')), findsOneWidget);

    await tester.tap(find.descendant(
      of: find.byKey(const ValueKey('selected-symbol-EURUSDm')),
      matching: find.byIcon(Icons.close),
    ));
    await tester.pumpAndSettle();

    expect(latest, ['XAUUSDm']);
  });

  testWidgets('single-select picks one symbol and closes the sheet', (tester) async {
    List<String>? latest;
    await tester.pumpWidget(host(selected: const [], onChanged: (s) => latest = s));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('symbol-selector-field')));
    await tester.pumpAndSettle();

    // The default XAUUSD favorite resolves to this broker's spelling.
    await tester.tap(find.byKey(const ValueKey('favourite-XAUUSDm')));
    await tester.pumpAndSettle();

    // The broker's own spelling goes back, never the canonical id -- it is
    // what lands on the wire, and SymbolSelect is literal.
    expect(latest, ['XAUUSDm']);
    expect(find.byKey(const ValueKey('symbol-picker-search')), findsNothing);
  });

  testWidgets('multi-select accumulates picks and returns them on Done', (tester) async {
    List<String>? latest;
    await tester.pumpWidget(host(selected: const [], onChanged: (s) => latest = s, multiSelect: true));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('symbol-selector-field')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('symbol-browse-all')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('symbol-option-EURUSDm')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('symbol-option-XAUUSDm')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('symbol-picker-done')));
    await tester.pumpAndSettle();

    expect(latest, ['EURUSDm', 'XAUUSDm']);
  });

  testWidgets('cancelling the sheet leaves the selection untouched', (tester) async {
    List<String>? latest;
    await tester.pumpWidget(host(selected: const ['EURUSDm'], onChanged: (s) => latest = s, multiSelect: true));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('symbol-selector-field')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('favourite-XAUUSDm')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(latest, isNull);
  });

  testWidgets('search filters the list by broker and canonical spelling', (tester) async {
    await tester.pumpWidget(host(selected: const [], onChanged: (_) {}, multiSelect: true));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('symbol-selector-field')));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const ValueKey('symbol-picker-search')), 'xau');
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('symbol-option-XAUUSDm')), findsOneWidget);
    expect(find.byKey(const ValueKey('symbol-option-EURUSDm')), findsNothing);
  });

  testWidgets('a category chip filters the list down to that bucket', (tester) async {
    await tester.pumpWidget(host(selected: const [], onChanged: (_) {}, multiSelect: true));
    await tester.pumpAndSettle();

    // The chips live in the picker's Browse all view.
    await tester.tap(find.byKey(const ValueKey('symbol-selector-field')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('symbol-browse-all')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('symbol-category-metalsEnergy')).first);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('symbol-option-XAUUSDm')), findsOneWidget);
    expect(find.byKey(const ValueKey('symbol-option-EURUSDm')), findsNothing);
    expect(find.byKey(const ValueKey('symbol-option-US30.cash')), findsNothing);
  });

  testWidgets('shows favorites first and keeps the long list hidden', (tester) async {
    await tester.pumpWidget(host(selected: const [], onChanged: (_) {}));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('symbol-selector-field')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('favourite-EURUSDm')), findsOneWidget);
    // Favorites this broker does not carry (GBPUSD, BTCUSD...) are not offered.
    expect(find.byKey(const ValueKey('favourite-GBPUSD')), findsNothing);
    expect(find.byKey(const ValueKey('symbol-option-EURGBPm')), findsNothing);
    expect(find.byKey(const ValueKey('symbol-category-fxMajors')), findsNothing);
  });

  testWidgets('the star adds a searched symbol to the shared favorites', (tester) async {
    await tester.pumpWidget(host(selected: const [], onChanged: (_) {}));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('symbol-selector-field')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('favourite-US30.cash')), findsNothing);

    await tester.enterText(find.byKey(const ValueKey('symbol-picker-search')), 'us30');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('symbol-star-US30.cash')));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.star), findsOneWidget);

    // Clear the search: it is now one tap away, spelled the way this broker does.
    await tester.enterText(find.byKey(const ValueKey('symbol-picker-search')), '');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('favourite-US30.cash')), findsOneWidget);
  });

  testWidgets('an unsynced catalog explains itself instead of showing an empty list', (tester) async {
    await tester.pumpWidget(host(selected: const [], onChanged: (_) {}, catalog: const SymbolCatalog()));
    await tester.pumpAndSettle();

    expect(find.text('Waiting for MT5 to report its Market Watch'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('symbol-selector-field')));
    await tester.pumpAndSettle();

    expect(find.textContaining('MT5 has not reported its Market Watch yet'), findsOneWidget);
  });

  testWidgets('offers an unverified free-text fallback for a symbol the terminal has not reported', (tester) async {
    List<String>? latest;
    await tester.pumpWidget(host(selected: const [], onChanged: (s) => latest = s, catalog: const SymbolCatalog()));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('symbol-selector-field')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('symbol-picker-search')), 'USDCHF');
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('symbol-manual-entry')));
    await tester.pumpAndSettle();

    expect(latest, ['USDCHF']);
  });

  testWidgets('flags a selected symbol the connected broker does not carry', (tester) async {
    await tester.pumpWidget(host(selected: const ['USDJPY'], onChanged: (_) {}));
    await tester.pumpAndSettle();

    // Warning badge, not the green tick -- the catalog is synced and this
    // instrument simply isn't in it.
    expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
    expect(find.textContaining('not in this broker\'s Market Watch'), findsOneWidget);
  });

  testWidgets('confirms a selected symbol the broker does carry', (tester) async {
    await tester.pumpWidget(host(selected: const ['XAUUSDm'], onChanged: (_) {}));
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.check_circle), findsOneWidget);
    expect(find.byIcon(Icons.warning_amber_rounded), findsNothing);
  });

  testWidgets('single-select renders the pick as plain text, not a nested chip', (tester) async {
    // A chip's own pill border plus delete button, sitting inside the
    // field's own outline, read as two nested boxes for one value that can
    // only ever be replaced (tap the field to reopen the picker), never
    // cleared to empty. Pins that single-select drops the chip treatment.
    await tester.pumpWidget(host(selected: const ['XAUUSDm'], onChanged: (_) {}));
    await tester.pumpAndSettle();

    expect(find.text('XAUUSDm'), findsOneWidget);
    expect(find.byKey(const ValueKey('selected-symbol-XAUUSDm')), findsNothing);
    expect(find.byIcon(Icons.close), findsNothing);
  });

  testWidgets('surfaces an external validation error', (tester) async {
    await tester.pumpWidget(host(selected: const [], onChanged: (_) {}, errorText: 'Symbol is required'));
    await tester.pumpAndSettle();

    expect(find.text('Symbol is required'), findsOneWidget);
  });
}
