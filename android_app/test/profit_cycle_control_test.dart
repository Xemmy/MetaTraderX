import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/positions/screens/positions_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Feeds the Positions tab a hand-opened loser and records what the Profit
/// Cycle controls actually send.
class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  final List<Map<String, Object?>> startCalls = [];
  final List<Map<String, Object?>> stopCalls = [];

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  @override
  bool sendStartProfitCycle(Map<String, Object?> payloadJson, {String? accountId}) {
    startCalls.add(payloadJson);
    return true;
  }

  @override
  bool sendStopProfitCycle(Map<String, Object?> payloadJson, {String? accountId}) {
    stopCalls.add(payloadJson);
    return true;
  }

  void connect_() => _status.add(WebSocketConnectionStatus.connected);

  void emitAccountInfo({String marginMode = 'HEDGING', bool hedgingSupported = true}) {
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.accountInfo,
        payload: {
          'broker': 'Test Broker',
          'accountId': 'acct-1',
          'balance': 10000.0,
          'equity': 9800.0,
          'currency': 'USD',
          'leverage': 500,
          'server': 'Test-Demo',
          'marginMode': marginMode,
          'hedgingSupported': hedgingSupported,
        },
        accountId: 'acct-1',
        timestamp: 1735689600000,
      ),
    );
  }

  /// One hand-opened BUY 1.00 XAUUSD at -100 -- the worked example.
  void emitHandOpenedLoser() {
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.basketStatus,
        payload: const {
          'totalFloatingPnl': 0.0,
          'unmanagedFloatingPnl': -100.0,
          'breakevenEnabled': false,
          'breakevenLocked': false,
          'timestamp': 1735689600000,
          'positions': [
            {
              'ticket': 7001,
              'orderId': '',
              'tranche': 'Manual',
              'symbol': 'XAUUSD',
              'floatingPnl': -100.0,
              'swap': 0.0,
              'commission': 0.0,
              'direction': 'BUY',
              'volume': 1.0,
              'isManaged': false,
              'magic': 0,
              'rescueSlDistance': 12.0,
            },
          ],
        },
        accountId: 'acct-1',
        timestamp: 1735689600000,
      ),
    );
  }

  void emitCycleRunning({
    double netCashEffect = 6.0,
    double shavedVolume = 0.24,
    double scalpPnl = 30.0,
    double maxScalpLossMoney = 50.0,
    int scalpsWon = 3,
    int scalpsLost = 1,
    String stallReason = '',
  }) {
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.profitCycleStatus,
        payload: {
          'hedgingSupported': true,
          'timestamp': 1735689600000,
          'cycles': [
            {
              'cycleId': 'pc-0-1735689600000',
              'targetTicket': 7001,
              'symbol': 'XAUUSD',
              'state': 'RUNNING',
              'targetIsBuy': true,
              'targetVolumeAtStart': 1.0,
              'targetVolumeNow': 1.0 - shavedVolume,
              'shavedVolume': shavedVolume,
              'lossRealized': scalpPnl - netCashEffect,
              'scalpPnl': scalpPnl,
              'netCashEffect': netCashEffect,
              'creditBuffer': 0.4,
              'equityBuffer': 6.0,
              'scalpsOpened': scalpsWon + scalpsLost,
              'scalpsWon': scalpsWon,
              'scalpsLost': scalpsLost,
              'openScalps': 2,
              'reinvestmentRatio': 0.8,
              'maxScalpLossMoney': maxScalpLossMoney,
              'stallReason': stallReason,
            },
          ],
        },
        accountId: 'acct-1',
        timestamp: 1735689600000,
      ),
    );
  }

  void emitProfitCycleRejected({required int ticket, required String reason}) {
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.profitCycleRejected,
        payload: {
          'cycleId': 'pc-rejected',
          'ticket': ticket,
          'reason': reason,
          'timestamp': 1735689600000,
        },
        accountId: 'acct-1',
        timestamp: 1735689600000,
      ),
    );
  }

  void emitProfitCycleEnded({
    required int targetTicket,
    String state = 'DONE',
    String endReason = 'TARGET_CLEARED',
  }) {
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.profitCycleEnded,
        payload: {
          'cycleId': 'pc-0-1735689600000',
          'targetTicket': targetTicket,
          'state': state,
          'endReason': endReason,
          'shavedVolume': 1.0,
          'netCashEffect': 12.0,
          'scalpsOpened': 4,
          'scalpsWon': 3,
          'scalpsLost': 1,
          'timestamp': 1735689600000,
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

/// `OutlinedButton.icon` builds a private subclass, and `find.byType` demands
/// an exact match -- so match on the supertype instead.
Finder outlinedButtonWith(String text) => find.ancestor(
      of: find.text(text),
      matching: find.byWidgetPredicate((w) => w is OutlinedButton),
    );

void main() {
  late _FakeWebSocketService fakeService;

  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
    fakeService = _FakeWebSocketService();
  });

  tearDown(() async {
    await fakeService.disposeFake();
  });

  Future<void> pump(
    WidgetTester tester, {
    String marginMode = 'HEDGING',
    bool hedgingSupported = true,
    bool showProfitCycle = true,
    bool withCycleRunning = false,
    double netCashEffect = 6.0,
    double maxScalpLossMoney = 50.0,
  }) async {
    await tester.binding.setSurfaceSize(const Size(1000, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    SharedPreferences.setMockInitialValues({'feature_show_profit_cycle': showProfitCycle});

    await tester.pumpWidget(
      ProviderScope(
        overrides: [webSocketServiceProvider.overrideWithValue(fakeService)],
        child: const MaterialApp(home: Scaffold(body: PositionsTab())),
      ),
    );
    await tester.pumpAndSettle();
    fakeService.connect_();
    fakeService.emitAccountInfo(marginMode: marginMode, hedgingSupported: hedgingSupported);
    fakeService.emitHandOpenedLoser();
    if (withCycleRunning) {
      fakeService.emitCycleRunning(netCashEffect: netCashEffect, maxScalpLossMoney: maxScalpLossMoney);
    }
    await tester.pumpAndSettle();
  }

  group('the Profit Cycle button', () {
    testWidgets('is offered on a hand-opened loser', (tester) async {
      await pump(tester);
      expect(outlinedButtonWith('Profit Cycle'), findsOneWidget);
    });

    testWidgets('hides entirely when the feature flag is off', (tester) async {
      // Ships OFF: this is the only feature that opens positions on its own
      // after being started.
      await pump(tester, showProfitCycle: false);
      expect(outlinedButtonWith('Profit Cycle'), findsNothing);
    });

    testWidgets('disables and relabels on a netting account', (tester) async {
      // An opposite-side scalp there NETS against the position being shaved
      // instead of trading beside it, so the mechanism becomes something
      // else entirely. Relabelled rather than hidden, so the reason is
      // visible where the action would have been.
      await pump(tester, marginMode: 'NETTING', hedgingSupported: false);
      expect(outlinedButtonWith('Profit Cycle N/A'), findsOneWidget);
      final button = tester.widget<OutlinedButton>(outlinedButtonWith('Profit Cycle N/A'));
      expect(button.onPressed, isNull);
    });
  });

  group('starting a cycle', () {
    testWidgets('confirms first, and says plainly that losing scalps subtract', (tester) async {
      // The honest half. Without it the card's shaved-volume figure reads as
      // free progress.
      await pump(tester);

      await tester.tap(outlinedButtonWith('Profit Cycle'));
      await tester.pumpAndSettle();

      expect(find.text('Start a profit cycle?'), findsOneWidget);
      expect(find.textContaining('Scalps that LOSE subtract'), findsOneWidget);
      expect(find.textContaining('REALIZES that slice'), findsOneWidget);
      expect(fakeService.startCalls, isEmpty);
    });

    testWidgets('says "the EA\'s default" rather than inventing a scalp-loss figure', (tester) async {
      // This app never learns the EA's real InpProfitCycleMaxScalpLoss until
      // a cycle has actually started and reported it -- printing a plausible
      // number here (the old behaviour) can promise a stop that does not
      // exist if the VPS operator changed it or set it to 0.
      await pump(tester);

      await tester.tap(outlinedButtonWith('Profit Cycle'));
      await tester.pumpAndSettle();

      expect(find.textContaining('the EA\'s default amount'), findsOneWidget);
      expect(find.textContaining('50.00'), findsNothing);
    });

    testWidgets('names the ranging requirement and the rescue conflict', (tester) async {
      await pump(tester);

      await tester.tap(outlinedButtonWith('Profit Cycle'));
      await tester.pumpAndSettle();

      expect(find.textContaining('ADX says it is trending'), findsOneWidget);
      expect(find.textContaining('cannot start while a rescue hedge is running'), findsOneWidget);
    });

    testWidgets('cancelling sends nothing', (tester) async {
      await pump(tester);

      await tester.tap(outlinedButtonWith('Profit Cycle'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();

      expect(fakeService.startCalls, isEmpty);
    });

    testWidgets('confirming sends the ticket as a STRING', (tester) async {
      // MT5 tickets are 64-bit; a numeric ticket would silently lose
      // precision and shave the wrong position.
      await pump(tester);

      await tester.tap(outlinedButtonWith('Profit Cycle'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Start cycle'));
      await tester.pumpAndSettle();

      expect(fakeService.startCalls, hasLength(1));
      final call = fakeService.startCalls.single;
      expect(call['targetTicket'], '7001');
      expect(call['symbol'], 'XAUUSD');
      // The ladder is direction-neutral by construction, so no side may ever
      // reach the wire.
      expect(call.containsKey('side'), isFalse);
      expect(call.containsKey('direction'), isFalse);
    });
  });

  group('a running cycle', () {
    testWidgets('replaces the arm buttons rather than sitting beside them', (tester) async {
      await pump(tester, withCycleRunning: true);

      expect(find.textContaining('Profit Cycle — RUNNING'), findsOneWidget);
      expect(outlinedButtonWith('Profit Cycle'), findsNothing);
      expect(outlinedButtonWith('Reduce'), findsNothing);
    });

    testWidgets('leads with the net cash effect, not the shaved volume', (tester) async {
      // Shaved volume alone reads as progress even while the account goes
      // backwards, because it keeps climbing off the winning scalps.
      await pump(tester, withCycleRunning: true);

      expect(find.text('Net so far'), findsOneWidget);
      expect(find.text('6.00'), findsOneWidget);
      expect(find.text('Shaved 0.24 of 1.00 lots'), findsOneWidget);
    });

    testWidgets('says so plainly when the cycle is underwater', (tester) async {
      await pump(tester, withCycleRunning: true, netCashEffect: -12.5);

      expect(find.text('-12.50'), findsOneWidget);
      expect(find.textContaining('cost more than they have bought back'), findsOneWidget);
    });

    testWidgets('shows the scalp win/loss split, so losses are never hidden', (tester) async {
      await pump(tester, withCycleRunning: true);
      expect(find.textContaining('Scalps 3W / 1L'), findsOneWidget);
    });

    testWidgets('shows how many scalps have opened, as a pace indicator', (tester) async {
      // scalpsOpened was on the wire and in the model but never rendered --
      // 3 won + 1 lost from emitCycleRunning's defaults.
      await pump(tester, withCycleRunning: true);
      expect(find.textContaining('4 scalps opened'), findsOneWidget);
    });

    testWidgets('names the automatic stop', (tester) async {
      await pump(tester, withCycleRunning: true);
      expect(find.textContaining('Stops itself if the scalps lose 50.00'), findsOneWidget);
    });

    testWidgets('says there is NO automatic stop when the limit is 0', (tester) async {
      // 0 is a real setting, not a missing one, and the difference is the
      // whole safety story.
      await pump(tester, withCycleRunning: true, maxScalpLossMoney: 0);
      expect(find.textContaining('you are the only stop'), findsOneWidget);
    });

    testWidgets('hides the stall line while nothing is blocking entry', (tester) async {
      await pump(tester, withCycleRunning: true);
      expect(find.textContaining('Waiting:'), findsNothing);
    });

    testWidgets('explains why nothing is happening when a scalp is stalled', (tester) async {
      // Previously this reason was computed and thrown away -- the panel
      // just read RUNNING / 0 scalps open indefinitely with no explanation,
      // the reason going only to the VPS log.
      await pump(tester);
      fakeService.emitCycleRunning(
        stallReason: 'ADX(M5,14) is 32.1, above the 25.0 ceiling - this is a trend, not a range',
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Waiting: ADX(M5,14) is 32.1'), findsOneWidget);
    });
  });

  group('stopping a cycle', () {
    testWidgets('confirms, and says the position is NOT closed', (tester) async {
      // Stopping an amortization is not a request to realize what is left of
      // the loss, and the wire has no field that could ask for it.
      await pump(tester, withCycleRunning: true);

      await tester.tap(outlinedButtonWith('Stop Cycle'));
      await tester.pumpAndSettle();

      expect(find.text('Stop the profit cycle?'), findsOneWidget);
      expect(find.textContaining('does not realize what is left'), findsOneWidget);
      expect(find.textContaining('stays open at 0.76 lots'), findsOneWidget);
      expect(fakeService.stopCalls, isEmpty);
    });

    testWidgets('confirming sends the ticket as a string', (tester) async {
      await pump(tester, withCycleRunning: true);

      await tester.tap(outlinedButtonWith('Stop Cycle'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Stop cycle'));
      await tester.pumpAndSettle();

      expect(fakeService.stopCalls, hasLength(1));
      expect(fakeService.stopCalls.single['targetTicket'], '7001');
      // Nothing that could close the remaining position.
      expect(fakeService.stopCalls.single.containsKey('closeTarget'), isFalse);
    });
  });

  group('profit cycle rejections', () {
    testWidgets('renders the EA\'s refusal verbatim on the ticket it refused', (tester) async {
      await pump(tester);
      fakeService.emitProfitCycleRejected(
        ticket: 7001,
        reason: 'that position is not losing, so there is nothing to amortize',
      );
      await tester.pumpAndSettle();

      expect(
        find.textContaining('that position is not losing, so there is nothing to amortize'),
        findsOneWidget,
      );
    });

    testWidgets('does not show once a cycle is actually running on that ticket', (tester) async {
      await pump(tester);
      fakeService.emitProfitCycleRejected(ticket: 7001, reason: 'stale refusal');
      fakeService.emitCycleRunning();
      await tester.pumpAndSettle();

      expect(find.textContaining('stale refusal'), findsNothing);
    });
  });

  group('profit cycle endings', () {
    // PROFIT_CYCLE_ENDED exists because the cycle already left the live
    // `cycles` list by absence: without it, DONE and ABORTED were
    // indistinguishable unreachable states on the wire (ProfitCycleFinish
    // sets active=false before the status frame that would have carried
    // them is built).
    testWidgets('says the cycle completed once the target is fully shaved', (tester) async {
      await pump(tester);
      fakeService.emitProfitCycleEnded(targetTicket: 7001, state: 'DONE', endReason: 'TARGET_CLEARED');
      await tester.pumpAndSettle();

      expect(find.textContaining('Profit cycle completed'), findsOneWidget);
      expect(find.textContaining('fully shaved off'), findsOneWidget);
    });

    testWidgets('says the cycle stopped, not completed, on an abort', (tester) async {
      await pump(tester);
      fakeService.emitProfitCycleEnded(targetTicket: 7001, state: 'ABORTED', endReason: 'SCALP_LOSS_LIMIT');
      await tester.pumpAndSettle();

      expect(find.textContaining('Profit cycle ended'), findsOneWidget);
      expect(find.textContaining('scalp loss limit was reached'), findsOneWidget);
    });

    testWidgets('does not show once a NEW cycle is running on that ticket', (tester) async {
      await pump(tester);
      fakeService.emitProfitCycleEnded(targetTicket: 7001, state: 'DONE', endReason: 'TARGET_CLEARED');
      fakeService.emitCycleRunning();
      await tester.pumpAndSettle();

      expect(find.textContaining('Profit cycle completed'), findsNothing);
    });
  });
}
