import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/models/cancel_pending_order.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/models/modify_pending_order.dart';
import 'package:android_app/core/models/symbol_info.dart';
import 'package:android_app/features/positions/widgets/sheets/pending_order_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Per-order pending management: the CANCEL_PENDING_ORDER /
/// MODIFY_PENDING_ORDER payloads and the sheet that builds them.
void main() {
  PendingOrder order({
    String tranche = 'A-Scalp',
    int? level,
    double? sl = 2370.0,
    double? tp = 2400.0,
    PendingOrderType type = PendingOrderType.buyLimit,
  }) =>
      PendingOrder(
        ticket: 2001,
        orderId: 'o-1',
        tranche: tranche,
        symbol: 'XAUUSD',
        volume: 0.10,
        price: 2380.0,
        type: type,
        direction: OrderSide.buy,
        sl: sl,
        tp: tp,
        level: level,
        typeTime: 'GTC',
        expiry: 0,
      );

  const info = SymbolInfo(
    name: 'XAUUSD',
    digits: 2,
    point: 0.01,
    tickValue: 1.0,
    tickSize: 0.01,
    volumeMin: 0.01,
    volumeMax: 100,
    volumeStep: 0.01,
    spreadPoints: 20,
    contractSize: 100,
  );

  group('payloads', () {
    test('cancel carries only the ticket', () {
      expect(const CancelPendingOrderPayload(ticket: 7).toJson(), {'ticket': 7});
    });

    test('modify omits unchanged fields and keeps 0 as remove/GTC', () {
      expect(const ModifyPendingOrderPayload(ticket: 7, sl: 2360).toJson(), {'ticket': 7, 'sl': 2360.0});
      expect(
        const ModifyPendingOrderPayload(ticket: 7, tp: 0, expiresInMinutes: 0).toJson(),
        {'ticket': 7, 'tp': 0.0, 'expiresInMinutes': 0},
      );
    });
  });

  group('PendingOrderSheet', () {
    PendingOrderSheetResult? result;

    Future<void> open(WidgetTester tester, PendingOrder o) async {
      result = null;
      await tester.binding.setSurfaceSize(const Size(420, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await showModalBottomSheet<PendingOrderSheetResult>(
                    context: context,
                    isScrollControlled: true,
                    builder: (_) => PendingOrderSheet(order: o, symbolInfo: info, currency: 'USD'),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('prices the order at its SL and TP', (tester) async {
      await open(tester, order());
      // 10.00 price distance / 0.01 tick * $1 * 0.10 lots = $100; TP 20.00 -> $200.
      final risk = tester.widget<Text>(find.byKey(const ValueKey('pending-risk'))).data!;
      expect(risk, contains('Risk at SL'));
      expect(risk, contains('100.00'));
      expect(risk, contains('200.00'));
    });

    testWidgets('sends only what changed', (tester) async {
      await open(tester, order());
      await tester.enterText(find.byKey(const ValueKey('pending-sl')), '2365');
      await tester.tap(find.byKey(const ValueKey('pending-save')));
      await tester.pumpAndSettle();
      expect(result?.cancel, isFalse);
      expect(result?.modify?.toJson(), {'ticket': 2001, 'sl': 2365.0});
    });

    testWidgets('an unchanged save sends nothing and says so', (tester) async {
      await open(tester, order());
      await tester.tap(find.byKey(const ValueKey('pending-save')));
      await tester.pumpAndSettle();
      expect(find.text('Nothing changed.'), findsOneWidget);
      expect(result, isNull);
    });

    testWidgets('refuses a stop loss on the wrong side of the entry', (tester) async {
      await open(tester, order());
      await tester.enterText(find.byKey(const ValueKey('pending-sl')), '2390');
      await tester.tap(find.byKey(const ValueKey('pending-save')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Stop loss must be below'), findsOneWidget);
      expect(result, isNull);
    });

    testWidgets('refuses removing the stop loss', (tester) async {
      await open(tester, order());
      await tester.enterText(find.byKey(const ValueKey('pending-sl')), '0');
      await tester.tap(find.byKey(const ValueKey('pending-save')));
      await tester.pumpAndSettle();
      expect(find.textContaining('can be moved but not removed'), findsOneWidget);
    });

    testWidgets('moving the entry and picking an expiry sends both', (tester) async {
      await open(tester, order());
      await tester.enterText(find.byKey(const ValueKey('pending-entry')), '2378.5');
      await tester.tap(find.text('4h'));
      await tester.tap(find.byKey(const ValueKey('pending-save')));
      await tester.pumpAndSettle();
      expect(result?.modify?.toJson(), {'ticket': 2001, 'price': 2378.5, 'expiresInMinutes': 240});
    });

    testWidgets('Cancel order resolves to a cancel', (tester) async {
      await open(tester, order());
      await tester.tap(find.byKey(const ValueKey('pending-cancel-order')));
      await tester.pumpAndSettle();
      expect(result?.cancel, isTrue);
    });

    testWidgets('a grid leg offers SL/TP only: no cancel, entry locked', (tester) async {
      await open(tester, order(tranche: 'Grid-L3', level: 3));
      expect(find.byKey(const ValueKey('pending-cancel-order')), findsNothing);
      expect(find.text('4h'), findsNothing);
      final entry = tester.widget<TextField>(find.byKey(const ValueKey('pending-entry')));
      expect(entry.enabled, isFalse);
    });
  });
}
