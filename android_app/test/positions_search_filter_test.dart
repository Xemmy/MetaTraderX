import 'dart:async';
import 'dart:convert';

import 'package:android_app/core/layout/block_layout.dart';
import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/positions/positions_blocks.dart';
import 'package:android_app/features/positions/screens/positions_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Phase 7b: search box, Open/Pending/Unmanaged filter chips, and
/// "Collapse all" on the Positions tab. Feeds a mix of an open managed grid,
/// a pending-only (dormant) grid, and a hand-opened unmanaged position, then
/// drives the new controls against them.
class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  void emitBasket({
    required List<Object> positions,
    required List<Object> pendingOrders,
  }) {
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.basketStatus,
        payload: {
          'totalFloatingPnl': 0.0,
          'unmanagedFloatingPnl': -50.0,
          'breakevenEnabled': false,
          'breakevenLocked': false,
          'timestamp': 1735689600000,
          'positions': positions,
          'pendingOrders': pendingOrders,
        },
        accountId: 'acct-1',
        timestamp: 1735689600000,
      ),
    );
  }

  Future<void> disposeFake() async {
    await _status.close();
    await _msgs.close();
    await _err.close();
    await _latency.close();
  }
}

Map<String, Object?> _openPosition({
  required int ticket,
  required String orderId,
  required String symbol,
  bool isManaged = true,
  int? magic,
}) => {
  'ticket': ticket,
  'orderId': orderId,
  'tranche': orderId.isEmpty ? 'A-Scalp' : 'Grid-L0',
  'symbol': symbol,
  'floatingPnl': 0.0,
  'swap': 0.0,
  'commission': 0.0,
  'direction': 'BUY',
  'volume': 0.10,
  'openPrice': 1.2000,
  'sl': 1.1900,
  'isManaged': isManaged,
  if (magic != null) 'magic': magic,
};

Map<String, Object?> _pendingLeg({
  required int ticket,
  required String orderId,
  required String symbol,
}) => {
  'ticket': ticket,
  'orderId': orderId,
  'tranche': 'Grid-L0',
  'symbol': symbol,
  'type': 'BUY_LIMIT',
  'direction': 'BUY',
  'volume': 0.10,
  'price': 1.1960,
  'sl': 1.1900,
  'tp': 0,
  'gridId': 4,
  'level': 0,
  'typeTime': 'GTC',
  'expiry': 0,
};

void main() {
  late _FakeWebSocketService fakeService;

  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
    fakeService = _FakeWebSocketService();
  });

  tearDown(() async {
    await fakeService.disposeFake();
  });

  Future<void> pump(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 3000));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [webSocketServiceProvider.overrideWithValue(fakeService)],
        child: const MaterialApp(home: Scaffold(body: PositionsTab())),
      ),
    );
    await tester.pumpAndSettle();
    fakeService.emitBasket(
      positions: [
        _openPosition(ticket: 1001, orderId: 'grid-eur', symbol: 'EURUSD'),
        _openPosition(ticket: 3003, orderId: '', symbol: 'GBPUSD'),
        _openPosition(
          ticket: 5005,
          orderId: '',
          symbol: 'AUDUSD',
          isManaged: false,
          magic: 0,
        ),
      ],
      pendingOrders: [
        _pendingLeg(ticket: 4004, orderId: 'grid-jpy', symbol: 'USDJPY'),
      ],
    );
    await tester.pumpAndSettle();
  }

  // Search collapses to a bare icon until tapped -- every test that types
  // into the search field must open it first.
  Future<void> openSearch(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Search symbol, ticket, or tranche'));
    await tester.pumpAndSettle();
  }

  // The group card headers render as the exact string "SYMBOL · key" -- a
  // full-string match is needed because the per-pair averages panel above
  // the cards also prints bare symbols (e.g. "GBPUSD  ·  0.10 lots"), which
  // a textContaining('GBPUSD') finder would double-count.
  final eurCard = find.text('EURUSD · grid-eur');
  final gbpCard = find.text(
    'GBPUSD · GBPUSD',
  ); // ungrouped: key falls back to the symbol
  final jpyCard = find.text('USDJPY · grid-jpy');
  // The unmanaged card's own title, via PositionCard: "SYMBOL · N.NN Lots"
  // (single space, capital L) -- distinct from the hand-opened pair-averages
  // panel's "SYMBOL  ·  n.nn lots" (double space, lowercase), so this still
  // can't double-count against it.
  final audUnmanagedCard = find.text('AUDUSD · 0.10 Lots');

  testWidgets('all four cards render with nothing searched or filtered', (
    tester,
  ) async {
    await pump(tester);

    expect(eurCard, findsOneWidget);
    expect(gbpCard, findsOneWidget);
    expect(jpyCard, findsOneWidget);
    expect(audUnmanagedCard, findsOneWidget);
  });

  testWidgets('search narrows by symbol', (tester) async {
    await pump(tester);
    await openSearch(tester);

    await tester.enterText(
      find.widgetWithText(TextField, 'Search symbol, ticket, or tranche'),
      'EURUSD',
    );
    await tester.pumpAndSettle();

    expect(eurCard, findsOneWidget);
    expect(gbpCard, findsNothing);
    expect(jpyCard, findsNothing);
    expect(audUnmanagedCard, findsNothing);
  });

  testWidgets('search narrows by ticket number', (tester) async {
    await pump(tester);
    await openSearch(tester);

    await tester.enterText(
      find.widgetWithText(TextField, 'Search symbol, ticket, or tranche'),
      '3003',
    );
    await tester.pumpAndSettle();

    expect(gbpCard, findsOneWidget);
    expect(eurCard, findsNothing);
  });

  testWidgets('the Open filter hides pending-only and unmanaged cards', (
    tester,
  ) async {
    await pump(tester);

    await tester.tap(find.widgetWithText(FilterChip, 'Open'));
    await tester.pumpAndSettle();

    expect(eurCard, findsOneWidget);
    expect(gbpCard, findsOneWidget);
    expect(jpyCard, findsNothing); // no fills yet
    expect(audUnmanagedCard, findsNothing);
  });

  testWidgets('the Pending filter shows only the dormant grid', (tester) async {
    await pump(tester);

    // The chip carries the resting-order count (one leg in this fixture).
    await tester.tap(find.widgetWithText(FilterChip, 'Pending · 1'));
    await tester.pumpAndSettle();

    expect(jpyCard, findsOneWidget);
    expect(eurCard, findsNothing);
    expect(gbpCard, findsNothing);
    expect(audUnmanagedCard, findsNothing);
  });

  testWidgets('the Unmanaged filter shows only the hand-opened position', (
    tester,
  ) async {
    await pump(tester);

    await tester.tap(find.widgetWithText(FilterChip, 'Unmanaged'));
    await tester.pumpAndSettle();

    expect(audUnmanagedCard, findsOneWidget);
    expect(eurCard, findsNothing);
    expect(gbpCard, findsNothing);
    expect(jpyCard, findsNothing);
  });

  testWidgets('the active filter can be dismissed back to All via its chip', (
    tester,
  ) async {
    await pump(tester);

    await tester.tap(find.widgetWithText(FilterChip, 'Unmanaged'));
    await tester.pumpAndSettle();
    expect(eurCard, findsNothing);

    await tester.tap(find.descendant(
      of: find.widgetWithText(FilterChip, 'Unmanaged'),
      matching: find.byIcon(Icons.close),
    ));
    await tester.pumpAndSettle();

    expect(eurCard, findsOneWidget);
    expect(audUnmanagedCard, findsOneWidget);
  });

  testWidgets('a search with no matches offers to clear it', (tester) async {
    await pump(tester);
    await openSearch(tester);

    await tester.enterText(
      find.widgetWithText(TextField, 'Search symbol, ticket, or tranche'),
      'NOSUCHSYMBOL',
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Nothing matches'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, 'Clear search & filter'));
    await tester.pumpAndSettle();

    expect(eurCard, findsOneWidget);
    expect(find.textContaining('Nothing matches'), findsNothing);
  });

  testWidgets('Collapse all closes an expanded group card', (tester) async {
    await pump(tester);

    await tester.tap(eurCard);
    await tester.pumpAndSettle();
    // Expanded: the tranche row's ticket becomes visible.
    expect(find.textContaining('#1001'), findsOneWidget);

    await tester.tap(find.byTooltip('Collapse all groups'));
    await tester.pumpAndSettle();

    expect(find.textContaining('#1001'), findsNothing);
  });

  // Emergency Actions and Basket Control's headers sit side-by-side and
  // collapse independently -- see positions_tab.dart's `PanelToggleHeader`
  // row. Both start collapsed, and opening one must not disturb the other.
  group('Emergency / Basket Control headers', () {
    // Both are opt-in blocks (not among the Positions essentials), added the
    // way a trader would -- through a saved layout.
    setUp(() {
      final layout = BlockLayout.defaults(kPositionsScreen.specs);
      SharedPreferences.setMockInitialValues({
        'ui_layout_positions_v1': jsonEncode(
          BlockLayout([
            for (final e in layout.entries)
              e.id == PositionsBlocks.emergency || e.id == PositionsBlocks.basket ? e.copyWith(visible: true) : e,
          ]).toJson(),
        ),
      });
    });

    testWidgets('are not on the Positions screen out of the box', (tester) async {
      SharedPreferences.setMockInitialValues(const {});
      await pump(tester);
      expect(find.text('Emergency'), findsNothing);
      expect(find.text('Basket'), findsNothing);
    });

    testWidgets('added, they share one row as half-width tiles', (tester) async {
      await pump(tester);
      expect(tester.getTopLeft(find.text('Emergency')).dy, tester.getTopLeft(find.text('Basket')).dy);
    });

    testWidgets('both start collapsed, with their bodies hidden', (
      tester,
    ) async {
      await pump(tester);

      expect(find.text('Emergency'), findsOneWidget);
      expect(find.text('Basket'), findsOneWidget);
      expect(find.text('Close All'), findsNothing);
      expect(find.text('Cancel Pendings'), findsNothing);
    });

    testWidgets('tapping Emergency opens only its own body', (tester) async {
      await pump(tester);

      await tester.tap(find.text('Emergency'));
      await tester.pumpAndSettle();

      expect(find.text('Close All'), findsOneWidget);
      expect(find.text('Cancel Pendings'), findsNothing);
    });

    testWidgets('tapping Basket opens only its own body', (tester) async {
      await pump(tester);

      await tester.tap(find.text('Basket'));
      await tester.pumpAndSettle();

      expect(find.text('Cancel Pendings'), findsOneWidget);
      expect(find.text('Close All'), findsNothing);
    });

    testWidgets('both can be open at once, independently', (tester) async {
      await pump(tester);

      await tester.tap(find.text('Emergency'));
      await tester.tap(find.text('Basket'));
      await tester.pumpAndSettle();

      expect(find.text('Close All'), findsOneWidget);
      expect(find.text('Cancel Pendings'), findsOneWidget);

      // Collapsing one leaves the other open.
      await tester.tap(find.text('Emergency'));
      await tester.pumpAndSettle();

      expect(find.text('Close All'), findsNothing);
      expect(find.text('Cancel Pendings'), findsOneWidget);
    });
  });

  group('hand-opened positions on one symbol and side', () {
    Future<void> pumpThreeHandOpened(WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(1000, 3000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [webSocketServiceProvider.overrideWithValue(fakeService)],
          child: const MaterialApp(home: Scaffold(body: PositionsTab())),
        ),
      );
      await tester.pumpAndSettle();
      fakeService.emitBasket(
        positions: [
          for (final ticket in [7001, 7002, 7003])
            _openPosition(
              ticket: ticket,
              orderId: '',
              symbol: 'AUDUSD',
              isManaged: false,
              magic: 0,
            ),
        ],
        pendingOrders: const [],
      );
      await tester.pumpAndSettle();
    }

    final bucketHeader = find.text('AUDUSD BUY · 0.30 lots');
    final anyCard = find.text('AUDUSD · 0.10 Lots');

    testWidgets('collapse to one line with count, lots and average', (
      tester,
    ) async {
      await pumpThreeHandOpened(tester);

      expect(bucketHeader, findsOneWidget);
      expect(find.text('3 positions · avg 1.20000'), findsOneWidget);
      expect(anyCard, findsNothing);
    });

    testWidgets('tapping the line shows every card, tapping again hides them', (
      tester,
    ) async {
      await pumpThreeHandOpened(tester);

      await tester.tap(bucketHeader);
      await tester.pumpAndSettle();
      expect(anyCard, findsNWidgets(3));

      await tester.tap(bucketHeader);
      await tester.pumpAndSettle();
      expect(anyCard, findsNothing);
    });

    testWidgets('a search opens the group so matches are not hidden', (
      tester,
    ) async {
      await pumpThreeHandOpened(tester);
      await openSearch(tester);

      await tester.enterText(
        find.widgetWithText(TextField, 'Search symbol, ticket, or tranche'),
        '7002',
      );
      await tester.pumpAndSettle();

      expect(anyCard, findsOneWidget);
    });

    testWidgets('the exposure strip totals the lots per side', (tester) async {
      await pumpThreeHandOpened(tester);

      expect(find.text('BUY (3)'), findsOneWidget);
      expect(find.text('SELL (0)'), findsOneWidget);
      expect(find.text('0.30 BUY'), findsOneWidget);
    });
  });
}
