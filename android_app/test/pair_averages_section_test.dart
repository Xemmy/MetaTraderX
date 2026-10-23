import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/models/ea_config.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/models/symbol_info.dart';
import 'package:android_app/core/models/tp_ladder.dart';
import 'package:android_app/features/positions/widgets/pair_averages_section.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

BasketPosition leg({
  required String symbol,
  required String direction,
  double? volume,
  double? openPrice,
  double floatingPnl = 0,
  double swap = 0,
  double commission = 0,
  double? currentPrice,
  double? sl,
  double? tp,
  int ticket = 1,
}) {
  return BasketPosition.fromJson({
    'ticket': ticket,
    'orderId': 'o-$ticket',
    'tranche': 'Manual',
    'symbol': symbol,
    'direction': direction,
    'floatingPnl': floatingPnl,
    'swap': swap,
    'commission': commission,
    if (volume != null) 'volume': volume,
    if (openPrice != null) 'openPrice': openPrice,
    if (currentPrice != null) 'currentPrice': currentPrice,
    if (sl != null) 'sl': sl,
    if (tp != null) 'tp': tp,
  });
}

void main() {
  Future<void> pump(
    WidgetTester tester,
    List<BasketPosition> positions, {
    void Function(String, OrderSide)? onModifySide,
    void Function(
      String,
      bool, {
      double? targetProfitMoney,
      double? flatFloor,
      double? spreadMult,
      double? pctOfPrice,
    })?
    onSetSymbolBreakevenClose,
    SymbolBreakevenCloseStatus? Function(String)? symbolBreakevenCloseStatus,
    Set<String> symbolBreakevenIntent = const {},
    EaSymbolBreakevenDefaults? symbolBreakevenDefaults,
    void Function(String, bool, {double? thresholdMoney})? onSetSymbolBreakevenLock,
    SymbolBreakevenLockStatus? Function(String)? symbolBreakevenLockStatus,
    Set<String> symbolBreakevenLockIntent = const {},
    SymbolInfo? Function(String)? symbolInfoForSymbol,
    List<PendingOrder> pendingOrders = const [],
    double? Function(String)? spreadForSymbol,
    bool Function(String)? symbolCommandable,
    void Function(String, OrderSide)? onModifyTpLadder,
    TpLadderStatus? Function(String, OrderSide)? tpLadderStatusFor,
  }) async {
    await tester.binding.setSurfaceSize(const Size(900, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: PairAveragesSection(
            positions: positions,
            pendingOrders: pendingOrders,
            title: 'Average entry per pair',
            // Every assertion below reads the full per-symbol detail; the
            // collapsed one-line summary has its own tests at the end.
            initiallyExpanded: true,
            // The Positions tab always threads the account currency in, so
            // the harness does too -- otherwise these assertions would pin
            // the no-currency fallback rather than what a trader sees.
            currency: 'USD',
            onModifySide: onModifySide,
            onSetSymbolBreakevenClose: onSetSymbolBreakevenClose,
            symbolBreakevenCloseStatus: symbolBreakevenCloseStatus,
            symbolBreakevenIntent: symbolBreakevenIntent,
            symbolBreakevenDefaults: symbolBreakevenDefaults,
            onSetSymbolBreakevenLock: onSetSymbolBreakevenLock,
            symbolBreakevenLockStatus: symbolBreakevenLockStatus,
            symbolBreakevenLockIntent: symbolBreakevenLockIntent,
            symbolInfoForSymbol: symbolInfoForSymbol,
            spreadForSymbol: spreadForSymbol,
            symbolCommandable: symbolCommandable,
            onModifyTpLadder: onModifyTpLadder,
            tpLadderStatusFor: tpLadderStatusFor,
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  /// tickValue/tickSize = 1 money per price unit, matching the BTCUSDm case
  /// the arm-time preview was built for.
  SymbolInfo unitTickSymbol(String name) => SymbolInfo(
        name: name,
        digits: 2,
        point: 0.01,
        tickValue: 0.01,
        tickSize: 0.01,
        volumeMin: 0.01,
        volumeMax: 100,
        volumeStep: 0.01,
        spreadPoints: 1200,
        contractSize: 1,
      );

  testWidgets('shows the lot-weighted average, not the plain mean', (tester) async {
    await pump(tester, [
      leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, ticket: 1),
      leg(symbol: 'XAUUSD', direction: 'BUY', volume: 2.0, openPrice: 10.0, ticket: 2),
    ]);

    expect(find.textContaining('13.333'), findsOneWidget);
    expect(find.textContaining('15.000'), findsNothing, reason: 'the plain mean would be wrong');
    expect(find.textContaining('3.00 lots'), findsOneWidget);
    expect(find.textContaining('over 2 fills'), findsOneWidget);
  });

  testWidgets('renders BUY and SELL as separate blocks, both at once', (tester) async {
    // The "2 buys and 1 sell" case: one blended number across both sides
    // would describe no position anyone holds.
    await pump(tester, [
      leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, ticket: 1),
      leg(symbol: 'XAUUSD', direction: 'BUY', volume: 2.0, openPrice: 10.0, ticket: 2),
      leg(symbol: 'XAUUSD', direction: 'SELL', volume: 1.0, openPrice: 30.0, ticket: 3),
    ]);

    expect(find.text('BUY'), findsOneWidget);
    expect(find.text('SELL'), findsOneWidget);
    expect(find.textContaining('13.333'), findsOneWidget);
    expect(find.textContaining('30.000'), findsOneWidget);
  });

  testWidgets('says which way price has to move, per side', (tester) async {
    await pump(tester, [
      leg(
        symbol: 'XAUUSD',
        direction: 'BUY',
        volume: 1.0,
        openPrice: 2000.0,
        currentPrice: 1990.0,
        ticket: 1,
      ),
      leg(
        symbol: 'EURUSD',
        direction: 'SELL',
        volume: 1.0,
        openPrice: 1.1000,
        currentPrice: 1.1050,
        ticket: 2,
      ),
    ]);

    expect(find.textContaining('price must rise'), findsOneWidget);
    expect(find.textContaining('price must fall'), findsOneWidget);
  });

  testWidgets('reports being past the average rather than showing a negative distance', (tester) async {
    await pump(tester, [
      leg(
        symbol: 'XAUUSD',
        direction: 'BUY',
        volume: 1.0,
        openPrice: 2000.0,
        currentPrice: 2015.0,
      ),
    ]);
    expect(find.textContaining('Past it by'), findsOneWidget);
  });

  testWidgets('splits price P/L from costs so a gross win that is a net loss shows as one', (tester) async {
    // floatingPnl is POSITION_PROFIT and excludes swap/commission, so a side
    // sitting on its average is still down by those. Hiding that would make
    // the average read as "break even here" when it is not.
    await pump(tester, [
      leg(
        symbol: 'XAUUSD',
        direction: 'BUY',
        volume: 1.0,
        openPrice: 2000.0,
        floatingPnl: 4.0,
        swap: -6.0,
        commission: -1.0,
      ),
    ]);

    expect(find.textContaining('4.00 on price'), findsOneWidget);
    expect(find.textContaining('-7.00 in swap and commission'), findsOneWidget);
    expect(find.textContaining('-3.00 net'), findsOneWidget);
  });

  testWidgets('offers a per-side SL/TP control that reports which side was tapped', (tester) async {
    final tapped = <(String, OrderSide)>[];
    await pump(
      tester,
      [
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, ticket: 1),
        leg(symbol: 'XAUUSD', direction: 'SELL', volume: 1.0, openPrice: 30.0, ticket: 2),
      ],
      onModifySide: (symbol, side) => tapped.add((symbol, side)),
    );

    await tester.tap(find.byTooltip('Set SL/TP for these sells'));
    await tester.pumpAndSettle();

    expect(tapped, [('XAUUSD', OrderSide.sell)]);
  });

  testWidgets('hides the SL/TP control when no handler is given', (tester) async {
    // Hand-opened positions are reported read-only; every EA write path
    // refuses them, so offering the control would promise a refusal.
    await pump(tester, [
      leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0),
    ]);
    expect(find.byIcon(Icons.tune), findsNothing);
  });

  testWidgets('says when the average covers only part of the position', (tester) async {
    await pump(tester, [
      leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, ticket: 1),
      leg(symbol: 'XAUUSD', direction: 'BUY', ticket: 2),
    ]);
    expect(find.textContaining('Average covers 1 of 2 fills'), findsOneWidget);
  });

  testWidgets('renders nothing at all when there is no usable data', (tester) async {
    await pump(tester, []);
    expect(find.byType(Card), findsNothing);
  });

  group('SL/TP summary', () {
    testWidgets('says not set when no leg carries a stop', (tester) async {
      await pump(tester, [
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0),
      ]);
      expect(find.textContaining('SL not set'), findsOneWidget);
      expect(find.textContaining('TP not set'), findsOneWidget);
    });

    testWidgets('shows the shared price when every leg agrees', (tester) async {
      await pump(tester, [
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, sl: 18.0, tp: 25.0, ticket: 1),
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 22.0, sl: 18.0, tp: 25.0, ticket: 2),
      ]);
      expect(find.textContaining('SL 18.000'), findsOneWidget);
      expect(find.textContaining('TP 25.000'), findsOneWidget);
    });

    testWidgets('says it varies rather than picking one price when legs disagree', (tester) async {
      await pump(tester, [
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, sl: 18.0, ticket: 1),
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 22.0, sl: 19.0, ticket: 2),
      ]);
      expect(find.textContaining('SL varies across 2/2 fills'), findsOneWidget);
    });
  });

  group('risk/profit in dollars', () {
    testWidgets('shows nothing extra when no symbolInfoForSymbol is given', (tester) async {
      await pump(tester, [
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, sl: 18.0, tp: 25.0),
      ]);
      expect(find.textContaining('Risk \$'), findsNothing);
      expect(find.textContaining('Profit \$'), findsNothing);
    });

    testWidgets('shows risk and profit in dollars once tick info is known', (tester) async {
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, sl: 18.0, tp: 25.0)],
        symbolInfoForSymbol: unitTickSymbol,
      );
      // unitTickSymbol has tickValue == tickSize, so $ == price distance * volume:
      // |20-18| * 1.0 = 2.00 risk, |20-25| * 1.0 = 5.00 profit.
      expect(find.textContaining('Risk \$2.00 to SL'), findsOneWidget);
      expect(find.textContaining('Profit \$5.00 to TP'), findsOneWidget);
    });

    testWidgets('adds what resting orders would risk, and the whole-grid total', (tester) async {
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, sl: 18.0)],
        symbolInfoForSymbol: unitTickSymbol,
        pendingOrders: const [
          PendingOrder(
            ticket: 9,
            orderId: 'g',
            tranche: 'Grid-L2',
            symbol: 'XAUUSD',
            volume: 1.0,
            price: 19.0,
            direction: OrderSide.buy,
            sl: 18.0,
          ),
        ],
      );
      // open |20-18| = 2.00; pending |19-18| = 1.00; total 3.00.
      expect(find.textContaining('Risk \$2.00 to SL'), findsOneWidget);
      expect(find.textContaining('+\$1.00 if 1 pending fill'), findsOneWidget);
      expect(find.textContaining('\$3.00 grid'), findsOneWidget);
    });

    testWidgets('shows no pending line when nothing is resting', (tester) async {
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, sl: 18.0)],
        symbolInfoForSymbol: unitTickSymbol,
      );
      expect(find.textContaining('pending fill'), findsNothing);
    });

    testWidgets('shows only the side that actually has a stop set', (tester) async {
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, tp: 25.0)],
        symbolInfoForSymbol: unitTickSymbol,
      );
      expect(find.textContaining('Risk \$'), findsNothing);
      expect(find.textContaining('Profit \$5.00 to TP'), findsOneWidget);
    });

    testWidgets('says price data is pending when a stop is set but tick info has not streamed yet', (tester) async {
      // A source WAS given (the caller wants the $ figures) but it doesn't
      // know this symbol yet -- the state right after a hand-opened position
      // first appears, before SUBSCRIBE_SYMBOLS's resend round-trip
      // completes. Must not read as "no such feature".
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, sl: 18.0, tp: 25.0)],
        symbolInfoForSymbol: (_) => null,
      );
      expect(find.textContaining('Risk \$'), findsNothing);
      expect(find.textContaining('Profit \$'), findsNothing);
      expect(find.textContaining('waiting for price data'), findsOneWidget);
    });

    testWidgets('says nothing at all when a source is given but no stop is set', (tester) async {
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        symbolInfoForSymbol: (_) => null,
      );
      expect(find.textContaining('waiting for price data'), findsNothing);
    });

    testWidgets('sums per leg even when legs disagree on SL, not off the averaged price', (tester) async {
      await pump(
        tester,
        [
          leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, sl: 18.0, ticket: 1),
          leg(symbol: 'XAUUSD', direction: 'BUY', volume: 2.0, openPrice: 22.0, sl: 19.0, ticket: 2),
        ],
        symbolInfoForSymbol: unitTickSymbol,
      );
      // Leg 1: |20-18| * 1.0 = 2.00. Leg 2: |22-19| * 2.0 = 6.00. Sum 8.00 --
      // not derivable from the (null, "varies") uniform SL shown beside it.
      expect(find.textContaining('Risk \$8.00 to SL'), findsOneWidget);
    });
  });

  group('symbolCommandable gating for hand-opened positions', () {
    testWidgets('modify button is disabled with a scope reason when the symbol is out of scope', (tester) async {
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onModifySide: (_, __) {},
        symbolCommandable: (_) => false,
      );

      final button = tester.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.tune));
      expect(button.onPressed, isNull);
      expect(find.byTooltip('Out of Basket Command Scope — turn this on in Settings > Risk & automation > '
          'Basket Command Scope to modify hand-opened trades.'), findsOneWidget);
    });

    testWidgets('modify button stays enabled when the symbol is commandable', (tester) async {
      final tapped = <(String, OrderSide)>[];
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onModifySide: (symbol, side) => tapped.add((symbol, side)),
        symbolCommandable: (_) => true,
      );

      final button = tester.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.tune));
      expect(button.onPressed, isNotNull);
      await tester.tap(find.byIcon(Icons.tune));
      await tester.pumpAndSettle();
      expect(tapped, [('XAUUSD', OrderSide.buy)]);
    });

    testWidgets('breakeven switch is disabled and states the scope reason when out of scope', (tester) async {
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onSetSymbolBreakevenClose: (_, __, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) {},
        symbolCommandable: (_) => false,
      );

      final switchWidget = tester.widget<Switch>(find.byType(Switch));
      expect(switchWidget.onChanged, isNull);
      expect(find.textContaining('Out of Basket Command Scope'), findsOneWidget);
    });
  });

  group('close-at-breakeven control', () {
    testWidgets('hidden when no handler is given', (tester) async {
      await pump(tester, [
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0),
      ]);
      expect(find.text('Close at profit'), findsNothing);
    });

    testWidgets('shown once per symbol, not once per side', (tester) async {
      await pump(
        tester,
        [
          leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, ticket: 1),
          leg(symbol: 'XAUUSD', direction: 'SELL', volume: 1.0, openPrice: 30.0, ticket: 2),
        ],
        onSetSymbolBreakevenClose: (_, __, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) {},
      );
      expect(find.text('Close at profit'), findsOneWidget);
    });

    testWidgets('reports not armed and toggling it on names the symbol', (tester) async {
      final armed = <(String, bool)>[];
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onSetSymbolBreakevenClose:
            (symbol, enabled, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) =>
                armed.add((symbol, enabled)),
      );

      expect(find.textContaining('Not armed'), findsOneWidget);

      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();

      expect(armed, [('XAUUSD', true)]);
    });

    testWidgets('shows the trigger figure BEFORE arming, from the EA-reported defaults', (tester) async {
      // The trader's real basket: 1.69 lots at 63,016.82 on a unit-tick
      // symbol. pctCost = 63016.82*1.69*0.001 = 106.4984 -- two orders of
      // magnitude above the $2.00 flatFloor the old copy implied.
      await pump(
        tester,
        [leg(symbol: 'BTCUSDm', direction: 'BUY', volume: 1.69, openPrice: 63016.82, floatingPnl: 21.45)],
        onSetSymbolBreakevenClose: (_, __, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) {},
        symbolBreakevenDefaults: const EaSymbolBreakevenDefaults(
          flatFloor: 2.0,
          spreadMult: 3.0,
          pctOfPrice: 0.001,
        ),
        symbolInfoForSymbol: unitTickSymbol,
        spreadForSymbol: (_) => 12.0,
      );

      expect(find.textContaining('buffer floor ≈ 106.50'), findsOneWidget);
      expect(find.textContaining('net 21.45'), findsOneWidget);
    });

    testWidgets('shows NO figure when the EA build does not report its buffer settings', (tester) async {
      await pump(
        tester,
        [leg(symbol: 'BTCUSDm', direction: 'BUY', volume: 1.69, openPrice: 63016.82, floatingPnl: 21.45)],
        onSetSymbolBreakevenClose: (_, __, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) {},
        symbolInfoForSymbol: unitTickSymbol,
        spreadForSymbol: (_) => 12.0,
      );

      expect(find.textContaining('buffer floor ≈'), findsNothing);
      expect(find.textContaining('scales with position size'), findsOneWidget);
    });

    testWidgets('shows NO figure when the symbol tick meta has not streamed', (tester) async {
      await pump(
        tester,
        [leg(symbol: 'BTCUSDm', direction: 'BUY', volume: 1.69, openPrice: 63016.82)],
        onSetSymbolBreakevenClose: (_, __, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) {},
        symbolBreakevenDefaults: const EaSymbolBreakevenDefaults(
          flatFloor: 2.0,
          spreadMult: 3.0,
          pctOfPrice: 0.001,
        ),
        spreadForSymbol: (_) => 12.0,
      );

      expect(find.textContaining('buffer floor ≈'), findsNothing);
      expect(find.textContaining('scales with position size'), findsOneWidget);
    });

    testWidgets('warns when the app armed it but the EA is not running it', (tester) async {
      final armed = <(String, bool)>[];
      await pump(
        tester,
        [leg(symbol: 'BTCUSDm', direction: 'BUY', volume: 1.69, openPrice: 63016.82)],
        onSetSymbolBreakevenClose:
            (symbol, enabled, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) =>
                armed.add((symbol, enabled)),
        symbolBreakevenIntent: const {'BTCUSDm'},
      );

      expect(find.textContaining('the EA is not running it'), findsOneWidget);

      // One tap re-arms -- deliberately manual, since this rule CLOSES
      // positions and a silent auto-re-arm after a restart would act while
      // nobody is watching.
      await tester.tap(find.text('Re-arm'));
      await tester.pumpAndSettle();
      expect(armed, [('BTCUSDm', true)]);
    });

    testWidgets('does not warn while the EA is running the arm', (tester) async {
      await pump(
        tester,
        [leg(symbol: 'BTCUSDm', direction: 'BUY', volume: 1.69, openPrice: 63016.82)],
        onSetSymbolBreakevenClose: (_, __, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) {},
        symbolBreakevenIntent: const {'BTCUSDm'},
        symbolBreakevenCloseStatus: (symbol) => const SymbolBreakevenCloseStatus(
          symbol: 'BTCUSDm',
          flatFloor: 2.0,
          spreadMult: 3.0,
          pctOfPrice: 0.001,
          net: 21.45,
          buffer: 106.50,
        ),
      );

      expect(find.textContaining('the EA is not running it'), findsNothing);
    });

    testWidgets('does not warn for a symbol nothing was asked for', (tester) async {
      await pump(
        tester,
        [leg(symbol: 'BTCUSDm', direction: 'BUY', volume: 1.69, openPrice: 63016.82)],
        onSetSymbolBreakevenClose: (_, __, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) {},
      );

      expect(find.textContaining('the EA is not running it'), findsNothing);
    });

    testWidgets('reads armed status, net and distance live rather than from the toggle', (tester) async {
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onSetSymbolBreakevenClose: (_, __, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) {},
        symbolBreakevenCloseStatus: (symbol) => symbol == 'XAUUSD'
            ? const SymbolBreakevenCloseStatus(
                symbol: 'XAUUSD',
                flatFloor: 2.0,
                spreadMult: 3.0,
                pctOfPrice: 0.001,
                net: 3.5,
                buffer: 5.0,
              )
            : null,
      );

      final switchWidget = tester.widget<Switch>(find.byType(Switch));
      expect(switchWidget.value, isTrue);
      expect(find.textContaining('Closes at 5.00'), findsOneWidget);
      expect(find.textContaining('net 3.50'), findsOneWidget);
      expect(find.textContaining('1.50 to go'), findsOneWidget);
    });
  });

  group('close-at-profit target field', () {
    testWidgets('leaving the target blank arms buffer-only, same as before the field existed', (tester) async {
      final armed = <(String, bool, double?)>[];
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onSetSymbolBreakevenClose:
            (symbol, enabled, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) =>
                armed.add((symbol, enabled, targetProfitMoney)),
      );

      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();

      expect(armed, [('XAUUSD', true, null)]);
    });

    testWidgets('typing a target arms with it', (tester) async {
      final armed = <(String, bool, double?)>[];
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onSetSymbolBreakevenClose:
            (symbol, enabled, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) =>
                armed.add((symbol, enabled, targetProfitMoney)),
      );

      await tester.enterText(find.widgetWithText(TextField, 'Target (\$, optional)'), '75');
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();

      expect(armed, [('XAUUSD', true, 75.0)]);
    });

    testWidgets('rejects a negative target and does not arm', (tester) async {
      final armed = <(String, bool, double?)>[];
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onSetSymbolBreakevenClose:
            (symbol, enabled, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) =>
                armed.add((symbol, enabled, targetProfitMoney)),
      );

      await tester.enterText(find.widgetWithText(TextField, 'Target (\$, optional)'), '-5');
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();

      expect(armed, isEmpty);
      expect(find.textContaining('Enter a positive amount'), findsOneWidget);
    });

    testWidgets('shows which figure is governing: the target once it exceeds the buffer', (tester) async {
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onSetSymbolBreakevenClose: (_, __, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) {},
        symbolBreakevenCloseStatus: (symbol) => symbol == 'XAUUSD'
            ? const SymbolBreakevenCloseStatus(
                symbol: 'XAUUSD',
                flatFloor: 2.0,
                spreadMult: 3.0,
                pctOfPrice: 0.001,
                targetProfitMoney: 50.0,
                net: 10.0,
                buffer: 5.0,
              )
            : null,
      );

      expect(find.textContaining('Closes at 50.00 (your target)'), findsOneWidget);
    });

    testWidgets('shows the buffer governing when the target sits below it', (tester) async {
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onSetSymbolBreakevenClose: (_, __, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) {},
        symbolBreakevenCloseStatus: (symbol) => symbol == 'XAUUSD'
            ? const SymbolBreakevenCloseStatus(
                symbol: 'XAUUSD',
                flatFloor: 2.0,
                spreadMult: 3.0,
                pctOfPrice: 0.001,
                targetProfitMoney: 1.0,
                net: 3.0,
                buffer: 5.0,
              )
            : null,
      );

      expect(find.textContaining('Closes at 5.00 (buffer)'), findsOneWidget);
    });
  });

  group('close-at-profit buffer overrides', () {
    Future<void> expandAdvanced(WidgetTester tester) async {
      await tester.tap(find.text('Advanced: override safety buffer'));
      await tester.pumpAndSettle();
    }

    testWidgets('leaving every override blank arms with only the target set', (tester) async {
      final armed = <(String, bool, double?, double?, double?, double?)>[];
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onSetSymbolBreakevenClose:
            (symbol, enabled, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) => armed.add(
              (symbol, enabled, targetProfitMoney, flatFloor, spreadMult, pctOfPrice),
            ),
      );

      await tester.enterText(find.widgetWithText(TextField, 'Target (\$, optional)'), '75');
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();

      expect(armed, [('XAUUSD', true, 75.0, null, null, null)]);
    });

    testWidgets('typing overrides arms with the parsed values', (tester) async {
      final armed = <(String, bool, double?, double?, double?, double?)>[];
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onSetSymbolBreakevenClose:
            (symbol, enabled, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) => armed.add(
              (symbol, enabled, targetProfitMoney, flatFloor, spreadMult, pctOfPrice),
            ),
      );

      await expandAdvanced(tester);
      await tester.enterText(find.widgetWithText(TextField, 'Flat floor (\$)'), '1.5');
      await tester.enterText(find.widgetWithText(TextField, 'Spread mult. (0–20)'), '2');
      await tester.enterText(find.widgetWithText(TextField, '% of price (0–0.05)'), '0.0005');
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();

      expect(armed, [('XAUUSD', true, null, 1.5, 2.0, 0.0005)]);
    });

    testWidgets('rejects a zero flat floor and does not arm', (tester) async {
      final armed = <(String, bool)>[];
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onSetSymbolBreakevenClose:
            (symbol, enabled, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) =>
                armed.add((symbol, enabled)),
      );

      await expandAdvanced(tester);
      await tester.enterText(find.widgetWithText(TextField, 'Flat floor (\$)'), '0');
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();

      expect(armed, isEmpty);
      expect(find.textContaining('Must be greater than 0'), findsOneWidget);
    });

    testWidgets('rejects a spread multiplier above 20 and does not arm', (tester) async {
      final armed = <(String, bool)>[];
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onSetSymbolBreakevenClose:
            (symbol, enabled, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) =>
                armed.add((symbol, enabled)),
      );

      await expandAdvanced(tester);
      await tester.enterText(find.widgetWithText(TextField, 'Spread mult. (0–20)'), '21');
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();

      expect(armed, isEmpty);
      expect(find.textContaining('Enter 0–20'), findsOneWidget);
    });

    testWidgets('rejects a pctOfPrice above 0.05 and does not arm', (tester) async {
      final armed = <(String, bool)>[];
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onSetSymbolBreakevenClose:
            (symbol, enabled, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) =>
                armed.add((symbol, enabled)),
      );

      await expandAdvanced(tester);
      await tester.enterText(find.widgetWithText(TextField, '% of price (0–0.05)'), '0.06');
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();

      expect(armed, isEmpty);
      expect(find.textContaining('Enter 0–0.05'), findsOneWidget);
    });

    testWidgets('hint text shows the EA-reported defaults', (tester) async {
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onSetSymbolBreakevenClose: (_, __, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) {},
        symbolBreakevenDefaults: const EaSymbolBreakevenDefaults(
          flatFloor: 2.0,
          spreadMult: 3.0,
          pctOfPrice: 0.001,
        ),
      );

      await expandAdvanced(tester);
      expect(
        find.widgetWithText(TextField, 'Flat floor (\$)').evaluate().single.widget,
        isA<TextField>().having((f) => f.decoration?.hintText, 'hintText', '2.00'),
      );
      expect(
        find.widgetWithText(TextField, 'Spread mult. (0–20)').evaluate().single.widget,
        isA<TextField>().having((f) => f.decoration?.hintText, 'hintText', '3.00'),
      );
      expect(
        find.widgetWithText(TextField, '% of price (0–0.05)').evaluate().single.widget,
        isA<TextField>().having((f) => f.decoration?.hintText, 'hintText', '0.0010'),
      );
    });

    testWidgets('hint text shows a dash when the EA does not report defaults', (tester) async {
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onSetSymbolBreakevenClose: (_, __, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) {},
      );

      await expandAdvanced(tester);
      expect(
        find.widgetWithText(TextField, 'Flat floor (\$)').evaluate().single.widget,
        isA<TextField>().having((f) => f.decoration?.hintText, 'hintText', '—'),
      );
    });
  });

  group('SL-lock control', () {
    testWidgets('hidden when no handler is given', (tester) async {
      await pump(tester, [
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0),
      ]);
      expect(find.text('Move SL to breakeven'), findsNothing);
    });

    testWidgets('shown once per symbol, not once per side', (tester) async {
      await pump(
        tester,
        [
          leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, ticket: 1),
          leg(symbol: 'XAUUSD', direction: 'SELL', volume: 1.0, openPrice: 30.0, ticket: 2),
        ],
        onSetSymbolBreakevenLock: (_, __, {thresholdMoney}) {},
      );
      expect(find.text('Move SL to breakeven'), findsOneWidget);
    });

    testWidgets('requires a positive threshold to arm -- there is no buffer to fall back on', (tester) async {
      final armed = <(String, bool, double?)>[];
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onSetSymbolBreakevenLock: (symbol, enabled, {thresholdMoney}) =>
            armed.add((symbol, enabled, thresholdMoney)),
      );

      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();

      expect(armed, isEmpty);
      expect(find.textContaining('Enter a positive amount first'), findsOneWidget);
    });

    testWidgets('typing a threshold and toggling on arms with it', (tester) async {
      final armed = <(String, bool, double?)>[];
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onSetSymbolBreakevenLock: (symbol, enabled, {thresholdMoney}) =>
            armed.add((symbol, enabled, thresholdMoney)),
      );

      await tester.enterText(find.widgetWithText(TextField, 'Lock SL at (\$)'), '20');
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();

      expect(armed, [('XAUUSD', true, 20.0)]);
    });

    testWidgets('reads armed status, net and distance live rather than from the toggle', (tester) async {
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onSetSymbolBreakevenLock: (_, __, {thresholdMoney}) {},
        symbolBreakevenLockStatus: (symbol) => symbol == 'XAUUSD'
            ? const SymbolBreakevenLockStatus(
                symbol: 'XAUUSD',
                thresholdMoney: 20.0,
                net: 12.0,
                locked: false,
              )
            : null,
      );

      final switchWidget = tester.widget<Switch>(find.byType(Switch));
      expect(switchWidget.value, isTrue);
      expect(find.textContaining('Locks SL at 20.00'), findsOneWidget);
      expect(find.textContaining('net 12.00'), findsOneWidget);
      expect(find.textContaining('8.00 to go'), findsOneWidget);
    });

    testWidgets('shows the locked state once the lock has fired, staying armed rather than vanishing', (tester) async {
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onSetSymbolBreakevenLock: (_, __, {thresholdMoney}) {},
        symbolBreakevenLockStatus: (symbol) => symbol == 'XAUUSD'
            ? const SymbolBreakevenLockStatus(
                symbol: 'XAUUSD',
                thresholdMoney: 20.0,
                net: 22.0,
                locked: true,
              )
            : null,
      );

      final switchWidget = tester.widget<Switch>(find.byType(Switch));
      expect(switchWidget.value, isTrue);
      expect(find.textContaining('still watching'), findsOneWidget);
    });

    testWidgets('scope-gated switch is disabled and states the scope reason when out of scope', (tester) async {
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onSetSymbolBreakevenLock: (_, __, {thresholdMoney}) {},
        symbolCommandable: (_) => false,
      );

      final switchWidget = tester.widget<Switch>(find.byType(Switch));
      expect(switchWidget.onChanged, isNull);
      expect(find.textContaining('Out of Basket Command Scope'), findsOneWidget);
    });
  });

  group('close-at-profit and SL-lock controls are independent', () {
    testWidgets('both render together, and arming one does not call the other\'s handler', (tester) async {
      final closeArmed = <String>[];
      final lockArmed = <String>[];
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onSetSymbolBreakevenClose:
            (symbol, enabled, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) =>
                closeArmed.add(symbol),
        onSetSymbolBreakevenLock: (symbol, enabled, {thresholdMoney}) => lockArmed.add(symbol),
      );

      expect(find.text('Close at profit'), findsOneWidget);
      expect(find.text('Move SL to breakeven'), findsOneWidget);

      // Close at profit renders first in the block, so its Switch is index 0;
      // the SL-lock control's is index 1.
      final switches = find.byType(Switch);
      expect(switches, findsNWidgets(2));

      await tester.tap(switches.at(0));
      await tester.pumpAndSettle();
      expect(closeArmed, ['XAUUSD']);
      expect(lockArmed, isEmpty);

      await tester.enterText(find.widgetWithText(TextField, 'Lock SL at (\$)'), '20');
      await tester.tap(switches.at(1));
      await tester.pumpAndSettle();
      expect(lockArmed, ['XAUUSD']);
      // Still just the one close arm from before -- arming the lock did not
      // also arm or re-notify the close handler.
      expect(closeArmed, ['XAUUSD']);
    });
  });

  group('Take-Profit Ladder control', () {
    testWidgets('hidden when no handler is given', (tester) async {
      await pump(tester, [
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0),
      ]);
      expect(find.byIcon(Icons.stacked_line_chart), findsNothing);
    });

    testWidgets('offers a per-side control that reports which side was tapped', (tester) async {
      final tapped = <(String, OrderSide)>[];
      await pump(
        tester,
        [
          leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, ticket: 1),
          leg(symbol: 'XAUUSD', direction: 'SELL', volume: 1.0, openPrice: 30.0, ticket: 2),
        ],
        onModifyTpLadder: (symbol, side) => tapped.add((symbol, side)),
      );

      await tester.tap(find.byTooltip('Set a Take-Profit Ladder for these sells'));
      await tester.pumpAndSettle();

      expect(tapped, [('XAUUSD', OrderSide.sell)]);
    });

    testWidgets('renders nothing extra when no ladder is armed', (tester) async {
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onModifyTpLadder: (_, __) {},
        tpLadderStatusFor: (_, __) => null,
      );
      expect(find.textContaining('TP1'), findsNothing);
    });

    testWidgets('renders each armed level with its percent, and marks a fired one as hit', (tester) async {
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onModifyTpLadder: (_, __) {},
        tpLadderStatusFor: (symbol, side) => symbol == 'XAUUSD' && side == OrderSide.buy
            ? const TpLadderStatus(
                symbol: 'XAUUSD',
                direction: OrderSide.buy,
                levels: [
                  TpLadderStatusLevel(price: 21.0, percent: 50, fired: true),
                  TpLadderStatusLevel(price: 22.0, percent: 50, fired: false),
                ],
              )
            : null,
      );

      expect(find.textContaining('TP1 21.000 (50% · hit)'), findsOneWidget);
      expect(find.textContaining('TP2 22.000 (50%)'), findsOneWidget);
    });

    testWidgets('a SELL ladder never renders on the BUY side of the same symbol', (tester) async {
      await pump(
        tester,
        [
          leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, ticket: 1),
          leg(symbol: 'XAUUSD', direction: 'SELL', volume: 1.0, openPrice: 30.0, ticket: 2),
        ],
        onModifyTpLadder: (_, __) {},
        tpLadderStatusFor: (symbol, side) => side == OrderSide.sell
            ? const TpLadderStatus(
                symbol: 'XAUUSD',
                direction: OrderSide.sell,
                levels: [TpLadderStatusLevel(price: 29.0, percent: 100, fired: false)],
              )
            : null,
      );

      // Exactly one ladder line rendered (the SELL row's) -- the BUY row on
      // the same symbol must not also pick it up.
      expect(find.textContaining('TP1 29.000'), findsOneWidget);
      expect(find.textContaining('TP1'), findsOneWidget);
    });
  });

  group('collapsed (the Positions tab default)', () {
    Future<void> pumpCollapsed(WidgetTester tester, List<BasketPosition> positions) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PairAveragesSection(positions: positions, title: 'Average entry per pair', currency: 'USD'),
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    final positions = [
      leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, floatingPnl: 4, ticket: 1),
      leg(symbol: 'XAUUSD', direction: 'BUY', volume: 2.0, openPrice: 10.0, ticket: 2),
      leg(symbol: 'XAUUSD', direction: 'SELL', volume: 0.5, openPrice: 30.0, floatingPnl: -1, ticket: 3),
    ];

    testWidgets('shows one slim line per side and hides the detail', (tester) async {
      await pumpCollapsed(tester, positions);

      expect(find.textContaining('3.00 lots · avg 13.333'), findsOneWidget);
      expect(find.textContaining('0.50 lots · avg 30.000'), findsOneWidget);
      expect(find.text('+\$4.00'), findsOneWidget);
      expect(find.text('-\$1.00'), findsOneWidget);
      expect(find.text('AVERAGE ENTRY'), findsNothing);
      expect(find.textContaining('SL not set'), findsNothing);
    });

    testWidgets('tapping a line opens the full detail, and Show less closes it', (tester) async {
      await pumpCollapsed(tester, positions);

      await tester.tap(find.textContaining('3.00 lots · avg 13.333'));
      await tester.pumpAndSettle();
      expect(find.text('AVERAGE ENTRY'), findsNWidgets(2));
      expect(find.textContaining('lots · avg'), findsNothing, reason: 'the summary is not repeated');

      await tester.tap(find.byTooltip('Show less'));
      await tester.pumpAndSettle();
      expect(find.text('AVERAGE ENTRY'), findsNothing);
    });
  });
}
