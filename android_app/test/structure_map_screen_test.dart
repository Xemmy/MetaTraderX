import 'package:android_app/core/models/mtf_structure.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/activity/providers/chart_trading_provider.dart';
import 'package:android_app/features/activity/screens/structure_map_screen.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'mtf_structure_test.dart' show broadcast, fvgFields;

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
  });

  // The screen is a long scrolling breakdown; the default 800x600 test
  // viewport leaves most of it unbuilt, which would make these assertions
  // fail for reasons that have nothing to do with the screen's behaviour.
  // A tall surface renders the whole thing in one pass.
  setUpAll(() {
    final view = TestWidgetsFlutterBinding.ensureInitialized()
        .platformDispatcher
        .views
        .first;
    view.physicalSize = const Size(1200, 4000);
    view.devicePixelRatio = 1.0;
  });

  tearDownAll(() {
    final view = TestWidgetsFlutterBinding.ensureInitialized()
        .platformDispatcher
        .views
        .first;
    view.resetPhysicalSize();
    view.resetDevicePixelRatio();
  });

  // No live socket, so the screen's own requests never go out and no reply
  // ever arrives -- everything it renders comes from the overridden
  // providers below, the same stance execution_tab_test.dart takes.
  Widget screenWith({MtfStructureMap? map, MtfStructureSnapshot? snapshot}) {
    return ProviderScope(
      overrides: [
        webSocketServiceProvider.overrideWithValue(WebSocketService()),
        mtfStructureProvider.overrideWithValue(map),
        structureSnapshotProvider.overrideWithValue(snapshot),
      ],
      child: const MaterialApp(home: StructureMapScreen()),
    );
  }

  testWidgets('shows an explicit waiting state, not a skeleton of zeros', (
    tester,
  ) async {
    await tester.pumpWidget(screenWith());
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Waiting for the first reading'),
      findsOneWidget,
    );
    // The real-data rule: nothing that looks like a measured level.
    expect(find.textContaining('0.00'), findsNothing);
  });

  testWidgets('renders every section from the reading', (tester) async {
    await tester.pumpWidget(
      screenWith(map: MtfStructureMap.fromJson(broadcast())),
    );
    await tester.pumpAndSettle();

    expect(find.text('XAUUSD'), findsOneWidget);
    expect(find.text('D1 — Macro Baseline'), findsOneWidget);
    expect(find.text('H4 — Swing Structure & Liquidity'), findsOneWidget);
    expect(find.text('M15 — Intraday Session Setup'), findsOneWidget);
    expect(find.text('POI Map'), findsOneWidget);
    expect(find.text('Range Compression'), findsOneWidget);
  });

  testWidgets('labels sections from the reading, not the selected preset', (
    tester,
  ) async {
    // A SCALP reading must read M15/M5/M1 even though the selector still
    // sits on its Swing default -- mislabelling a reading is the one thing
    // the screen must never do while a re-run is in flight.
    await tester.pumpWidget(
      screenWith(
        map: MtfStructureMap.fromJson(
          broadcast(
            overrides: {
              'preset': 'SCALP',
              'macroTf': 'M15',
              'swingTf': 'M5',
              'entryTf': 'M1',
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('M15 — Macro Baseline'), findsOneWidget);
    expect(find.text('M5 — Swing Structure & Liquidity'), findsOneWidget);
    expect(find.text('M1 — Intraday Session Setup'), findsOneWidget);
  });

  testWidgets('surfaces the resolved broker clock offset', (tester) async {
    await tester.pumpWidget(
      screenWith(map: MtfStructureMap.fromJson(broadcast())),
    );
    await tester.pumpAndSettle();

    // The only place a misdetected offset is catchable by the trader.
    expect(find.textContaining('Broker clock: GMT+2'), findsOneWidget);
  });

  testWidgets(
    'shows the confluence layer as unavailable when the EA build predates it',
    (tester) async {
      await tester.pumpWidget(
        screenWith(map: MtfStructureMap.fromJson(broadcast())),
      );
      await tester.pumpAndSettle();

      expect(find.text('M15 — Indicator Confluence'), findsOneWidget);
      expect(
        find.textContaining('predates this indicator layer'),
        findsOneWidget,
      );
      expect(find.text('VWAP'), findsNothing);
    },
  );

  testWidgets(
    'renders the confluence layer and its execution plan when the EA reports one',
    (tester) async {
      await tester.pumpWidget(
        screenWith(
          map: MtfStructureMap.fromJson(
            broadcast(
              overrides: {
                'vwap': 4128.00,
                'vwapUpperBand1': 4136.00,
                'vwapLowerBand1': 4120.00,
                'vwapUpperBand2': 4144.00,
                'vwapLowerBand2': 4112.00,
                'ema9': 4131.20,
                'ema21': 4125.60,
                'trendStatus': 'BULLISH_CROSSOVER',
                'entryAtr': 6.40,
                'stochK': 72.5,
                'stochD': 68.1,
                'stochZone': 'NEUTRAL',
                'directionalBias': 'BULLISH',
                'confidence': 'MEDIUM',
                'entryZoneLow': 4126.40,
                'entryZoneHigh': 4130.55,
                'stopLoss': 4120.40,
                'takeProfit1': 4149.20,
                'takeProfit2': 4168.40,
                'invalidationNote':
                    'Invalidated on a close back below VWAP (4128.00).',
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('VWAP'), findsOneWidget);
      expect(find.text('Bullish Crossover'), findsOneWidget);
      // Appears twice by design: the card's collapsed subtitle and the
      // StatusPill inside its expanded body, same pattern the other
      // section cards use for their badge.
      expect(find.text('Bullish'), findsNWidgets(2));
      expect(find.text('Medium confidence'), findsOneWidget);
      expect(find.text('Stop loss'), findsOneWidget);
      expect(
        find.textContaining('Invalidated on a close back below VWAP'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'omits the execution plan when the confluence layer reads NEUTRAL',
    (tester) async {
      await tester.pumpWidget(
        screenWith(
          map: MtfStructureMap.fromJson(
            broadcast(
              overrides: {
                'vwap': 4128.00,
                'ema9': 4126.00,
                'ema21': 4127.00,
                'trendStatus': 'COMPRESSION',
                'stochK': 50.0,
                'stochD': 50.0,
                'stochZone': 'NEUTRAL',
                'directionalBias': 'NEUTRAL',
                'stopLoss': 0.0,
                'takeProfit1': 0.0,
                'takeProfit2': 0.0,
                'invalidationNote': '',
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('VWAP'), findsOneWidget);
      expect(find.text('Stop loss'), findsNothing);
      expect(find.textContaining("don't agree"), findsOneWidget);
    },
  );

  testWidgets('reports the session as unavailable instead of showing zeroes', (
    tester,
  ) async {
    await tester.pumpWidget(
      screenWith(
        map: MtfStructureMap.fromJson(
          broadcast(
            overrides: {
              'asianValid': false,
              'entryBias': 'UNKNOWN',
              'asianHigh': 0.0,
              'asianLow': 0.0,
              'pois': <dynamic>[],
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Asian session not available'), findsOneWidget);
    expect(find.text('Session high'), findsNothing);
  });

  testWidgets('orders the POI ladder high to low with a price marker', (
    tester,
  ) async {
    await tester.pumpWidget(
      screenWith(map: MtfStructureMap.fromJson(broadcast())),
    );
    await tester.pumpAndSettle();

    final resistance = tester
        .getTopLeft(find.text('HTF Resistance / Supply'))
        .dy;
    final sweep = tester.getTopLeft(find.text('Session Sweep High')).dy;
    final support = tester.getTopLeft(find.text('HTF Support / Demand')).dy;

    expect(resistance, lessThan(sweep));
    expect(sweep, lessThan(support));
    expect(find.textContaining('price 4130.55'), findsOneWidget);
  });

  testWidgets('lists the nearest open gaps above and below per timeframe', (
    tester,
  ) async {
    await tester.pumpWidget(
      screenWith(
        map: MtfStructureMap.fromJson(broadcast(overrides: fvgFields())),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Fair Value Gaps'), findsOneWidget);
    expect(
      find.text('3 open gaps on 3 timeframes · 1 in watch band'),
      findsOneWidget,
    );

    // One block per scanned timeframe, shortest first.
    final m15 = tester.getTopLeft(find.text('M15')).dy;
    final h1 = tester.getTopLeft(find.text('H1')).dy;
    final h4 = tester.getTopLeft(find.text('H4')).dy;
    expect(m15, lessThan(h1));
    expect(h1, lessThan(h4));

    expect(find.text('4131.20–4133.00'), findsOneWidget);
    expect(
      find.text(
        'Bearish · ↑ 6.5 pips · 40% filled · 4 bars back · in watch band',
      ),
      findsOneWidget,
    );
    expect(find.text('4121.90–4126.40'), findsOneWidget);
    expect(find.text('Bullish · ↓ 41.5 pips · 9 bars back'), findsOneWidget);
    expect(find.text('4098.00–4104.25'), findsOneWidget);

    // H1 has nothing above; H4 was scanned and has nothing open at all.
    // A scanned side with no gap is an answer, so it says so in words.
    expect(find.text('none open'), findsNWidgets(3));
    expect(find.text('Price inside'), findsNothing);
  });

  testWidgets('shows a gap price is inside on its own line', (tester) async {
    final fields = fvgFields()
      ..['fvgTimeframes'] = ['M15']
      ..['fvgs'] = [
        {
          'timeframe': 'M15',
          'direction': 'BEARISH',
          'top': 4131.00,
          'bottom': 4130.50,
          'side': 'AT',
          'distancePips': 0.0,
          'sizePips': 5.0,
          'filledPercent': 72.0,
          'ageBars': 3,
          'near': true,
        },
      ];
    await tester.pumpWidget(
      screenWith(map: MtfStructureMap.fromJson(broadcast(overrides: fields))),
    );
    await tester.pumpAndSettle();

    expect(find.text('Price inside'), findsOneWidget);
    expect(find.text('4130.50–4131.00'), findsOneWidget);
    expect(
      find.text('Bearish · 72% filled · 3 bars back · in watch band'),
      findsOneWidget,
    );
    expect(find.text('none open'), findsNWidgets(2));
  });

  // An EA before 4.50 sends no gap fields; "none open" would be a claim the
  // EA never made.
  testWidgets('says gaps are not reported rather than none open', (
    tester,
  ) async {
    await tester.pumpWidget(
      screenWith(map: MtfStructureMap.fromJson(broadcast())),
    );
    await tester.pumpAndSettle();

    expect(find.text('Fair Value Gaps'), findsOneWidget);
    expect(find.text('Not reported'), findsOneWidget);
    expect(
      find.textContaining('does not report fair value gaps'),
      findsOneWidget,
    );
    expect(find.text('none open'), findsNothing);
  });

  testWidgets('says when no timeframe could be scanned yet', (tester) async {
    await tester.pumpWidget(
      screenWith(
        map: MtfStructureMap.fromJson(
          broadcast(overrides: {'fvgTimeframes': <String>[], 'fvgs': []}),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('No timeframe scanned yet'), findsOneWidget);
    expect(find.textContaining('enough history to scan'), findsOneWidget);
    expect(find.text('none open'), findsNothing);
  });

  testWidgets(
    'offers all three timeframe presets with their triplets spelled out',
    (tester) async {
      await tester.pumpWidget(
        screenWith(map: MtfStructureMap.fromJson(broadcast())),
      );
      await tester.pumpAndSettle();

      expect(find.text('Swing · D1/H4/M15'), findsOneWidget);
      expect(find.text('Intraday · H4/M15/M5'), findsOneWidget);
      expect(find.text('Scalp · M15/M5/M1'), findsOneWidget);
      expect(find.text('Re-run analysis'), findsOneWidget);
    },
  );

  testWidgets('carries the advisory caption', (tester) async {
    await tester.pumpWidget(
      screenWith(map: MtfStructureMap.fromJson(broadcast())),
    );
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Reference levels and a suggested read — for your own judgment, not an order. '
        'Nothing here submits, blocks, or pre-fills a trade.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('falls back to the bridge-cached snapshot when no live reading', (
    tester,
  ) async {
    final snapshot = MtfStructureSnapshot.fromJson({
      ...broadcast(),
      'available': true,
      'message': '',
      'asOfMs': DateTime.now().millisecondsSinceEpoch,
      'ageMs': 1000,
      'stale': false,
    });

    await tester.pumpWidget(screenWith(snapshot: snapshot));
    await tester.pumpAndSettle();

    // No live reading and no account symbol, so nothing is selected yet and
    // the symbol guard (correctly) hides the cached snapshot. Picking the
    // snapshot's own symbol is what makes it about the selected pair.
    expect(find.text('D1 — Macro Baseline'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('symbol-selector-field')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('symbol-picker-search')),
      'XAUUSD',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('symbol-manual-entry')));
    await tester.pumpAndSettle();

    expect(find.text('D1 — Macro Baseline'), findsOneWidget);
  });

  testWidgets('switching to a different symbol hides the previous reading', (
    tester,
  ) async {
    await tester.pumpWidget(
      screenWith(map: MtfStructureMap.fromJson(broadcast())),
    );
    await tester.pumpAndSettle();

    expect(find.text('XAUUSD'), findsOneWidget);
    expect(find.text('D1 — Macro Baseline'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('symbol-selector-field')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('symbol-picker-search')),
      'EURUSD',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('symbol-manual-entry')));
    await tester.pumpAndSettle();

    // The stale XAUUSD reading must not be shown under the newly selected
    // symbol -- rendering another instrument's levels as this one's would be
    // exactly the fabrication the "real data only" rule forbids.
    expect(find.text('D1 — Macro Baseline'), findsNothing);
    expect(find.text('XAUUSD'), findsNothing);
    expect(find.text('EURUSD'), findsOneWidget);
    expect(find.textContaining('No cached reading for EURUSD'), findsOneWidget);
  });

  /// The read-only contract, machine-checked.
  ///
  /// This screen deliberately departs from SmartAnalysisPanel, whose
  /// Auto-Grid Suggestion chip pre-fills a Strategy X draft. A structural
  /// level is a place to watch, not a place to enter, and the moment one
  /// becomes a tap away from a ticket it starts being read as a signal. If
  /// this test fails because a button was added, that is the conversation it
  /// exists to force -- not a line to delete.
  testWidgets('exposes no control that could submit or pre-fill a trade', (
    tester,
  ) async {
    // With the gap card populated too, so its rows are held to the same
    // contract as every other card.
    await tester.pumpWidget(
      screenWith(
        map: MtfStructureMap.fromJson(broadcast(overrides: fvgFields())),
      ),
    );
    await tester.pumpAndSettle();

    // Order submission in this app is always a FilledButton or ElevatedButton
    // (see the Command Bar's BUY/SELL and every deploy form).
    expect(find.byType(FilledButton), findsNothing);
    expect(find.byType(ElevatedButton), findsNothing);

    // The only interactive controls are the three preset chips and the
    // single Re-run button. bySubtype, because OutlinedButton.icon builds a
    // private subclass that byType would miss.
    expect(find.byType(ChoiceChip), findsNWidgets(3));
    expect(find.bySubtype<OutlinedButton>(), findsOneWidget);
    expect(find.bySubtype<TextButton>(), findsNothing);
  });
}
