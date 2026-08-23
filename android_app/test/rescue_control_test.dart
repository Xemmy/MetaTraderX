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

/// Feeds the Positions tab a hand-opened losing position plus an
/// ACCOUNT_INFO that says whether hedging is possible, and records what the
/// Reduce and Rescue controls actually send.
class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  final List<Map<String, Object?>> rescueCalls = [];
  final List<Map<String, Object?>> reduceCalls = [];

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  @override
  bool sendRescueHedge(Map<String, Object?> payloadJson, {String? accountId}) {
    rescueCalls.add(payloadJson);
    return true;
  }

  @override
  bool sendReducePosition(Map<String, Object?> payloadJson, {String? accountId}) {
    reduceCalls.add(payloadJson);
    return true;
  }

  void connect_() => _status.add(WebSocketConnectionStatus.connected);

  /// `marginMode` of null models an EA build older than the field, where the
  /// app cannot tell what an opposite-side order would do.
  void emitAccountInfo({String? marginMode, bool? hedgingSupported}) {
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
          if (marginMode != null) 'marginMode': marginMode,
          if (hedgingSupported != null) 'hedgingSupported': hedgingSupported,
        },
        accountId: 'acct-1',
        timestamp: 1735689600000,
      ),
    );
  }

  /// One hand-opened BUY 0.5 XAUUSD at -200 -- the exact case this feature
  /// was built for.
  ///
  /// [rescueSlDistance] null models an EA build older than that field, where
  /// the app cannot know the stop the hedge would carry.
  void emitHandOpenedLoser({double? rescueSlDistance = 12.0}) {
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.basketStatus,
        payload: {
          'totalFloatingPnl': 0.0,
          'unmanagedFloatingPnl': -200.0,
          'breakevenEnabled': false,
          'breakevenLocked': false,
          'timestamp': 1735689600000,
          'positions': [
            {
              'ticket': 7001,
              'orderId': '',
              'tranche': 'Manual',
              'symbol': 'XAUUSD',
              'floatingPnl': -200.0,
              'swap': 0.0,
              'commission': 0.0,
              'direction': 'BUY',
              'volume': 0.5,
              'isManaged': false,
              'magic': 0,
              if (rescueSlDistance != null) 'rescueSlDistance': rescueSlDistance,
            },
          ],
        },
        accountId: 'acct-1',
        timestamp: 1735689600000,
      ),
    );
  }

  /// Two hand-opened losers, for the "Hedge All" bulk action.
  void emitTwoHandOpenedLosers() {
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.basketStatus,
        payload: const {
          'totalFloatingPnl': 0.0,
          'unmanagedFloatingPnl': -300.0,
          'breakevenEnabled': false,
          'breakevenLocked': false,
          'timestamp': 1735689600000,
          'positions': [
            {
              'ticket': 7001,
              'orderId': '',
              'tranche': 'Manual',
              'symbol': 'XAUUSD',
              'floatingPnl': -200.0,
              'swap': 0.0,
              'commission': 0.0,
              'direction': 'BUY',
              'volume': 0.5,
              'isManaged': false,
              'magic': 0,
            },
            {
              'ticket': 7002,
              'orderId': '',
              'tranche': 'Manual',
              'symbol': 'EURUSD',
              'floatingPnl': -100.0,
              'swap': 0.0,
              'commission': 0.0,
              'direction': 'SELL',
              'volume': 0.3,
              'isManaged': false,
              'magic': 0,
            },
          ],
        },
        accountId: 'acct-1',
        timestamp: 1735689600000,
      ),
    );
  }

  void emitRescueRunning({
    double bankedCost = 0,
    double shavedVolume = 0,
    double lossRealized = 0,
    bool harvestArmed = false,
    double hedgePeak = 0,
    int hedgeTicket = 8001,
    double hostVolume = 0.5,
    double hedgeVolume = 0.5,
    double hostFloating = -200.0,
    double hedgeFloating = 0.0,
    double realizedHostPnl = 0,
    double creditBuffer = 0,
    int hedgesOpened = 3,
  }) {
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.rescueStatus,
        payload: {
          'hedgingSupported': true,
          'timestamp': 1735689600000,
          'rescues': [
            {
              'rescueId': 'rescue-7001',
              'hostTicket': 7001,
              'hedgeTicket': hedgeTicket,
              'symbol': 'XAUUSD',
              'state': 'FROZEN',
              'hostIsBuy': true,
              'hostVolume': hostVolume,
              'hedgeVolume': hedgeVolume,
              'bankedProfit': 80.0,
              'hostFloating': hostFloating,
              'hedgeFloating': hedgeFloating,
              'realizedHostPnl': realizedHostPnl,
              'creditBuffer': creditBuffer,
              'net': -120.0,
              'baselineNet': -200.0,
              'netTarget': 0.0,
              'cycles': 2,
              'maxCycles': 10,
              'hedgesOpened': hedgesOpened,
              'bankedCost': bankedCost,
              'shavedVolume': shavedVolume,
              'lossRealized': lossRealized,
              'harvestArmed': harvestArmed,
              'hedgePeak': hedgePeak,
            },
          ],
        },
        accountId: 'acct-1',
        timestamp: 1735689600000,
      ),
    );
  }

  void emitRescueRejected({required int ticket, required String reason}) {
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.rescueRejected,
        payload: {
          'rescueId': 'rescue-$ticket',
          'ticket': ticket,
          'reason': reason,
          'timestamp': 1735689600000,
        },
        accountId: 'acct-1',
        timestamp: 1735689600000,
      ),
    );
  }

  void emitRescueEnded({
    int hostTicket = 7001,
    String state = 'DONE',
    String endReason = 'TARGET_REACHED',
  }) {
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.rescueEnded,
        payload: {
          'rescueId': 'rescue-$hostTicket',
          'hostTicket': hostTicket,
          'state': state,
          'endReason': endReason,
          'realizedPnl': 42.0,
          'cycles': 2,
          'hedgesOpened': 3,
          'timestamp': 1735689600000,
        },
        accountId: 'acct-1',
        timestamp: 1735689600000,
      ),
    );
  }

  /// Only the fields the abort-limit / hedges-ceiling copy actually reads --
  /// every other EaRescueConfigValues field defaults to 0/false, which is
  /// fine since nothing here renders them.
  void emitEaConfig({required double maxLossMoney, int maxHedgesCeiling = 12}) {
    final values = {
      'maxLossMoney': maxLossMoney,
      'maxHedgesCeiling': maxHedgesCeiling,
    };
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.eaConfig,
        payload: {
          'timestamp': 1735689600000,
          'activeRescues': 0,
          'persisted': false,
          'rescue': {'effective': values, 'seed': values, 'settable': <String>[], 'bounds': <String, Object?>{}},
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

/// `OutlinedButton.icon` / `FilledButton.tonalIcon` build private subclasses
/// (`_OutlinedButtonWithIcon` and friends), and `find.byType` demands an
/// exact type match -- so widgetWithText(OutlinedButton, ...) silently finds
/// nothing for them. Match on the supertype instead.
Finder outlinedButtonWith(String text) => find.ancestor(
      of: find.text(text),
      matching: find.byWidgetPredicate((w) => w is OutlinedButton),
    );

Finder filledButtonWith(String text) => find.ancestor(
      of: find.text(text),
      matching: find.byWidgetPredicate((w) => w is FilledButton),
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
    String? marginMode,
    bool? hedgingSupported,
    bool showRescue = true,
    bool withRescueRunning = false,
    bool twoLosers = false,
    double? rescueSlDistance = 12.0,
  }) async {
    await tester.binding.setSurfaceSize(const Size(1000, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    // FeatureFlagsNotifier loads from SharedPreferences on construction, so
    // the flag is seeded there rather than injected.
    SharedPreferences.setMockInitialValues({'feature_show_rescue_hedge': showRescue});

    await tester.pumpWidget(
      ProviderScope(
        overrides: [webSocketServiceProvider.overrideWithValue(fakeService)],
        child: const MaterialApp(home: Scaffold(body: PositionsTab())),
      ),
    );
    await tester.pumpAndSettle();
    fakeService.connect_();
    fakeService.emitAccountInfo(marginMode: marginMode, hedgingSupported: hedgingSupported);
    if (twoLosers) {
      fakeService.emitTwoHandOpenedLosers();
    } else {
      fakeService.emitHandOpenedLoser(rescueSlDistance: rescueSlDistance);
    }
    if (withRescueRunning) fakeService.emitRescueRunning();
    await tester.pumpAndSettle();
  }

  group('the hand-opened position is visible but not controllable', () {
    testWidgets('shows in its own Not EA-managed section', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);

      expect(find.textContaining('Not EA-managed'), findsOneWidget);
      expect(find.textContaining('Opened by hand'), findsOneWidget);
    });

    testWidgets('offers no Close, Modify or Scale In -- the EA would refuse all three', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);

      // These controls exist for MANAGED positions. Rendering them here
      // would promise an action the EA silently refuses on a magic it does
      // not own, which is worse than offering nothing.
      expect(find.text('Close'), findsNothing);
      expect(find.text('Modify SL/TP'), findsNothing);
      expect(find.text('Scale In'), findsNothing);
    });
  });

  group('the hedging gate', () {
    testWidgets('offers Rescue on a hedging account', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);
      expect(outlinedButtonWith('Rescue'), findsOneWidget);
    });

    testWidgets('disables and relabels Rescue on a netting account', (tester) async {
      // A sell against the buy would CLOSE it here, not hedge it. The button
      // stays visible but dead, so the reason is where the action was.
      await pump(tester, marginMode: 'NETTING', hedgingSupported: false);

      expect(outlinedButtonWith('Rescue'), findsNothing);
      final disabled = outlinedButtonWith('Rescue N/A');
      expect(disabled, findsOneWidget);
      expect(tester.widget<OutlinedButton>(disabled).onPressed, isNull);
    });

    testWidgets('fails CLOSED when the margin mode is unknown', (tester) async {
      // An EA build older than the marginMode field. Every other unknown in
      // this app fails open; this one must not, because firing blind would
      // do something we cannot predict with the trader's money.
      await pump(tester);

      expect(outlinedButtonWith('Rescue'), findsNothing);
      expect(outlinedButtonWith('Rescue N/A'), findsOneWidget);
    });

    testWidgets('hides Rescue entirely when the feature flag is off', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true, showRescue: false);

      expect(outlinedButtonWith('Rescue'), findsNothing);
      expect(outlinedButtonWith('Rescue N/A'), findsNothing);
      // Reduce is unaffected -- it works on any account.
      expect(outlinedButtonWith('Reduce'), findsOneWidget);
    });
  });

  group('arming a rescue', () {
    testWidgets('confirms first, and says a hedge freezes rather than reduces', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);

      await tester.tap(outlinedButtonWith('Rescue'));
      await tester.pumpAndSettle();

      expect(find.text('Start a rescue hedge?'), findsOneWidget);
      expect(find.textContaining('FREEZES'), findsOneWidget);
      // No EA_CONFIG has arrived in this test, so the abort-limit line must
      // say so rather than inventing a figure.
      expect(find.textContaining('has not reported that limit yet'), findsOneWidget);
      // Nothing reaches the EA before the trader confirms.
      expect(fakeService.rescueCalls, isEmpty);
    });

    testWidgets('cancelling sends nothing', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);

      await tester.tap(outlinedButtonWith('Rescue'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();

      expect(fakeService.rescueCalls, isEmpty);
    });

    testWidgets('confirming arms it, naming no side and no volume', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);

      await tester.tap(outlinedButtonWith('Rescue'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Start rescue'));
      await tester.pumpAndSettle();

      expect(fakeService.rescueCalls, hasLength(1));
      final call = fakeService.rescueCalls.single;
      expect(call['mode'], 'ARM');
      expect(call['ticket'], 7001);
      // The EA derives both, so neither may ever reach the wire.
      expect(call.containsKey('side'), isFalse);
      expect(call.containsKey('volume'), isFalse);
    });

    testWidgets('the deleverage switch starts off and is omitted from the wire when left off', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);

      await tester.tap(outlinedButtonWith('Rescue'));
      await tester.pumpAndSettle();

      expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isFalse);

      await tester.tap(find.widgetWithText(FilledButton, 'Start rescue'));
      await tester.pumpAndSettle();

      // "Omitted" and "false" mean different things on the wire -- left off
      // must mean "use the EA's own configured default", not an explicit no.
      expect(fakeService.rescueCalls.single.containsKey('deleverage'), isFalse);
    });

    testWidgets('toggling the switch on sends deleverage: true', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);

      await tester.tap(outlinedButtonWith('Rescue'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Start rescue'));
      await tester.pumpAndSettle();

      expect(fakeService.rescueCalls.single['deleverage'], isTrue);
    });

    testWidgets('cancelling and reopening resets the switch to off, not the last answer', (tester) async {
      // Deliberately not remembered across arms: this is the one switch that
      // closes part of the trader's own position, so each rescue should
      // choose it fresh rather than inherit whatever the last one used.
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);

      await tester.tap(outlinedButtonWith('Rescue'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isTrue);

      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();

      await tester.tap(outlinedButtonWith('Rescue'));
      await tester.pumpAndSettle();

      expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isFalse);
    });
  });

  group('the hedge stop distance', () {
    testWidgets('shows the distance the EA reported for this symbol', (tester) async {
      // "with a stop" says nothing about where. The distance is ATR-scaled,
      // so it is a wildly different number on gold than on BTC -- showing it
      // is the difference between an informed confirm and a blind one.
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true, rescueSlDistance: 12.0);

      await tester.tap(outlinedButtonWith('Rescue'));
      await tester.pumpAndSettle();

      expect(find.textContaining('12.000 of XAUUSD price movement'), findsOneWidget);
    });

    testWidgets('says so rather than inventing one when the EA does not report it', (tester) async {
      // A plausible-looking figure the hedge then contradicts is worse than
      // no figure at all.
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true, rescueSlDistance: null);

      await tester.tap(outlinedButtonWith('Rescue'));
      await tester.pumpAndSettle();

      expect(find.text('The EA\'s default'), findsOneWidget);
      expect(find.textContaining('does not report it'), findsOneWidget);
    });

    testWidgets('sends no stop when the override is left blank', (tester) async {
      // Blank must mean exactly what arming meant before the field existed,
      // so adding the box cannot change any existing behaviour.
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);

      await tester.tap(outlinedButtonWith('Rescue'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Start rescue'));
      await tester.pumpAndSettle();

      expect(fakeService.rescueCalls.single.containsKey('hedgeSlDistance'), isFalse);
    });

    testWidgets('sends the override when one is typed', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);

      await tester.tap(outlinedButtonWith('Rescue'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '25.5');
      await tester.tap(find.widgetWithText(FilledButton, 'Start rescue'));
      await tester.pumpAndSettle();

      expect(fakeService.rescueCalls.single['hedgeSlDistance'], 25.5);
    });

    testWidgets('a zero or unparseable override falls back to the EA default', (tester) async {
      // Sending 0 would be a hedge with no stop, which the EA refuses
      // outright -- so it must never leave here as an instruction.
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);

      await tester.tap(outlinedButtonWith('Rescue'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '0');
      await tester.tap(find.widgetWithText(FilledButton, 'Start rescue'));
      await tester.pumpAndSettle();

      expect(fakeService.rescueCalls.single.containsKey('hedgeSlDistance'), isFalse);
    });
  });

  group('reducing a position', () {
    testWidgets('confirms before trimming anything', (tester) async {
      await pump(tester, marginMode: 'NETTING', hedgingSupported: false);

      await tester.tap(outlinedButtonWith('Reduce'));
      await tester.pumpAndSettle();

      expect(find.text('Reduce position?'), findsOneWidget);
      expect(fakeService.reduceCalls, isEmpty);
    });

    testWidgets('sends the ticket and percent once confirmed', (tester) async {
      await pump(tester, marginMode: 'NETTING', hedgingSupported: false);

      await tester.tap(outlinedButtonWith('Reduce'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Reduce'));
      await tester.pumpAndSettle();

      expect(fakeService.reduceCalls, hasLength(1));
      expect(fakeService.reduceCalls.single['ticket'], 7001);
      expect(fakeService.reduceCalls.single['percent'], 50.0);
    });
  });

  group('a running rescue', () {
    testWidgets('shows its progress and its only stop', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true, withRescueRunning: true);

      expect(find.textContaining('Rescue —'), findsOneWidget);
      expect(find.textContaining('banked 80.00'), findsOneWidget);
      expect(find.textContaining('2/10 cycles'), findsOneWidget);
      expect(find.textContaining('120.00 still to earn'), findsOneWidget);
      expect(filledButtonWith('Stop rescue'), findsOneWidget);
    });

    testWidgets('replaces the arm buttons rather than sitting beside them', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true, withRescueRunning: true);

      expect(outlinedButtonWith('Rescue'), findsNothing);
      expect(outlinedButtonWith('Reduce'), findsNothing);
    });

    testWidgets('stopping asks WHICH ending is meant rather than guessing', (tester) async {
      // Close the hedge, close both, or just stop watching are three
      // materially different outcomes for the trader's money.
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true, withRescueRunning: true);

      await tester.tap(filledButtonWith('Stop rescue'));
      await tester.pumpAndSettle();

      expect(find.text('Stop the rescue how?'), findsOneWidget);
      expect(find.text('Close the hedge only'), findsOneWidget);
      expect(find.text('Close both sides'), findsOneWidget);
      expect(find.text('Just stop managing'), findsOneWidget);
      expect(fakeService.rescueCalls, isEmpty);
    });

    testWidgets('each ending sends its own mode', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true, withRescueRunning: true);

      await tester.tap(filledButtonWith('Stop rescue'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Close both sides'));
      await tester.pumpAndSettle();

      expect(fakeService.rescueCalls, hasLength(1));
      expect(fakeService.rescueCalls.single['mode'], 'FLATTEN_BOTH');
      expect(fakeService.rescueCalls.single['ticket'], 7001);
    });
  });

  group('the ratchet and deleveraging display lines', () {
    testWidgets('bankedCost is hidden until it is non-zero', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);
      fakeService.emitRescueRunning();
      await tester.pumpAndSettle();

      expect(find.textContaining('went on commission and swap'), findsNothing);
    });

    testWidgets('bankedCost shows once it is non-zero', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);
      fakeService.emitRescueRunning(bankedCost: -3.5);
      await tester.pumpAndSettle();

      expect(find.textContaining('-3.50 went on commission and swap'), findsOneWidget);
    });

    testWidgets('the shaved-volume/loss-realized line is hidden until a shave has actually happened', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);
      fakeService.emitRescueRunning();
      await tester.pumpAndSettle();

      expect(find.textContaining('lots retired for good'), findsNothing);
    });

    testWidgets('the shaved-volume/loss-realized line shows once shavedVolume is non-zero', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);
      fakeService.emitRescueRunning(shavedVolume: 0.08, lossRealized: 8.0, hostVolume: 0.42, realizedHostPnl: -8.0);
      await tester.pumpAndSettle();

      expect(find.textContaining('0.08 lots retired for good'), findsOneWidget);
      expect(find.textContaining('8.00 of the loss taken'), findsOneWidget);
      // Previously invisible: hostVolume shrinks as deleveraging shaves the
      // host, and realizedHostPnl is what keeps the shave honest.
      expect(find.textContaining('now holding 0.42 lots'), findsOneWidget);
      expect(find.textContaining('-8.00 realized on the host'), findsOneWidget);
    });

    testWidgets('creditBuffer is hidden until it is non-zero', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);
      fakeService.emitRescueRunning();
      await tester.pumpAndSettle();

      expect(find.textContaining('not yet enough for a lot step'), findsNothing);
    });

    testWidgets('creditBuffer shows once it is non-zero', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);
      fakeService.emitRescueRunning(creditBuffer: 4.25);
      await tester.pumpAndSettle();

      expect(find.textContaining('4.25 banked, not yet enough for a lot step'), findsOneWidget);
    });

    testWidgets('the hedge-peak line stays hidden until the ratchet is armed', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);
      fakeService.emitRescueRunning(harvestArmed: false, hedgePeak: 42.0);
      await tester.pumpAndSettle();

      expect(find.textContaining('hedge peaked at'), findsNothing);
    });

    testWidgets('the hedge-peak line shows once the ratchet is armed on a frozen (hedged) rescue', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);
      fakeService.emitRescueRunning(harvestArmed: true, hedgePeak: 42.0);
      await tester.pumpAndSettle();

      expect(find.textContaining('hedge peaked at 42.00'), findsOneWidget);
    });
  });

  group('Hedge All', () {
    testWidgets('shows one button counting every eligible position', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true, twoLosers: true);

      expect(outlinedButtonWith('Hedge All (2)'), findsOneWidget);
    });

    testWidgets('still offers it for a single eligible position', (tester) async {
      // The per-card Rescue button already handles one position, but
      // showing Hedge All too costs nothing and keeps the rule simple:
      // any eligible position, bulk or not.
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);
      expect(outlinedButtonWith('Hedge All (1)'), findsOneWidget);
    });

    testWidgets('disables and relabels on a netting account, same as the per-card button', (tester) async {
      await pump(tester, marginMode: 'NETTING', hedgingSupported: false, twoLosers: true);

      expect(outlinedButtonWith('Hedge All (2)'), findsNothing);
      final disabled = outlinedButtonWith('Hedge All N/A (2)');
      expect(disabled, findsOneWidget);
      expect(tester.widget<OutlinedButton>(disabled).onPressed, isNull);
    });

    testWidgets('hides entirely when the feature flag is off', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true, twoLosers: true, showRescue: false);

      expect(outlinedButtonWith('Hedge All (2)'), findsNothing);
      expect(outlinedButtonWith('Hedge All N/A (2)'), findsNothing);
    });

    testWidgets('confirms first and shows the combined loss', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true, twoLosers: true);

      await tester.tap(outlinedButtonWith('Hedge All (2)'));
      await tester.pumpAndSettle();

      expect(find.text('Start 2 rescue hedges?'), findsOneWidget);
      expect(find.textContaining('-300.00'), findsOneWidget);
      expect(fakeService.rescueCalls, isEmpty);
    });

    testWidgets('cancelling sends nothing', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true, twoLosers: true);

      await tester.tap(outlinedButtonWith('Hedge All (2)'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();

      expect(fakeService.rescueCalls, isEmpty);
    });

    testWidgets('confirming arms an independent rescue on every eligible ticket', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true, twoLosers: true);

      await tester.tap(outlinedButtonWith('Hedge All (2)'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Hedge all 2'));
      await tester.pumpAndSettle();

      expect(fakeService.rescueCalls, hasLength(2));
      final tickets = fakeService.rescueCalls.map((c) => c['ticket']).toSet();
      expect(tickets, {7001, 7002});
      for (final call in fakeService.rescueCalls) {
        expect(call['mode'], 'ARM');
        // Same wire contract as a single arm: no side, no volume.
        expect(call.containsKey('side'), isFalse);
        expect(call.containsKey('volume'), isFalse);
      }
    });

    testWidgets('a position already under a running rescue is not offered again', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true, twoLosers: true);
      fakeService.emitRescueRunning(); // rescue-7001 is now live on ticket 7001
      await tester.pumpAndSettle();

      // Only ticket 7002 is still eligible.
      expect(outlinedButtonWith('Hedge All (1)'), findsOneWidget);
    });
  });

  group('the hedge leg detail line', () {
    testWidgets('shows which leg is where, and the hedge ticket, once frozen', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);
      fakeService.emitRescueRunning(hedgeTicket: 8001, hedgeVolume: 0.5, hostFloating: -180.0, hedgeFloating: 15.0);
      await tester.pumpAndSettle();

      expect(find.textContaining('hedge #8001 (0.50 lots)'), findsOneWidget);
      expect(find.textContaining('host -180.00'), findsOneWidget);
      expect(find.textContaining('hedge 15.00'), findsOneWidget);
    });
  });

  group('the hedges-opened ceiling', () {
    testWidgets('renders as a bare count before EA_CONFIG has arrived', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true, withRescueRunning: true);

      expect(find.textContaining('3 hedge(s) opened'), findsOneWidget);
    });

    testWidgets('renders as a fraction of maxHedgesCeiling once EA_CONFIG has arrived', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true, withRescueRunning: true);
      fakeService.emitEaConfig(maxLossMoney: 0, maxHedgesCeiling: 12);
      await tester.pumpAndSettle();

      expect(find.textContaining('3/12 hedge(s) opened'), findsOneWidget);
    });
  });

  group('the rescue abort limit shown before arming', () {
    testWidgets('says the EA has not reported it yet when EA_CONFIG has not arrived', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);

      await tester.tap(outlinedButtonWith('Rescue'));
      await tester.pumpAndSettle();

      expect(find.textContaining('has not reported that limit yet'), findsOneWidget);
    });

    testWidgets('reads the live figure from EA_CONFIG rather than a hardcoded one', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);
      fakeService.emitEaConfig(maxLossMoney: 200);
      await tester.pumpAndSettle();

      await tester.tap(outlinedButtonWith('Rescue'));
      await tester.pumpAndSettle();

      // The old dialog hardcoded -$50 regardless of what the EA was
      // actually running -- this proves it now reads the live value.
      // findsWidgets, not findsOneWidget: this fixture's floating loss and
      // the EA's abort limit are both -200 by construction (see the class
      // doc comment above), so the figure legitimately appears more than
      // once -- the position's own floating-P&L label, the dialog's abort
      // figure, and (since the Profit Cycle/Zone/Rescue usability pass) the
      // "the EA auto-aborts ... reaches -200.00" caption. The regression
      // this guards against is the old hardcoded -$50 never appearing at
      // all, not a specific occurrence count.
      expect(find.textContaining('-200.00'), findsWidgets);
      expect(find.textContaining('-50'), findsNothing);
    });

    testWidgets('says there is no automatic stop when the limit is 0', (tester) async {
      // 0 is a real, deliberate setting, not a missing one -- the entire
      // safety story turns on saying so before the trader commits.
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);
      fakeService.emitEaConfig(maxLossMoney: 0);
      await tester.pumpAndSettle();

      await tester.tap(outlinedButtonWith('Rescue'));
      await tester.pumpAndSettle();

      expect(find.textContaining('you are the only stop on this rescue'), findsOneWidget);
    });
  });

  group('rescue rejections', () {
    testWidgets('renders the EA\'s refusal verbatim on the ticket it refused', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);
      fakeService.emitRescueRejected(
        ticket: 7001,
        reason: 'account margin mode is NETTING, not HEDGING',
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('account margin mode is NETTING, not HEDGING'), findsOneWidget);
    });

    testWidgets('stays silent on a position the rejection was not about', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true, twoLosers: true);
      fakeService.emitRescueRejected(ticket: 9999, reason: 'some other refusal');
      await tester.pumpAndSettle();

      expect(find.textContaining('some other refusal'), findsNothing);
    });

    testWidgets('does not show once a rescue is actually running on that ticket', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);
      fakeService.emitRescueRejected(ticket: 7001, reason: 'stale refusal');
      fakeService.emitRescueRunning();
      await tester.pumpAndSettle();

      expect(find.textContaining('stale refusal'), findsNothing);
    });
  });

  group('rescue endings', () {
    // RESCUE_ENDED exists because RescueFinish sets active=false before the
    // RESCUE_STATUS frame that would have carried the finished rescue's
    // outcome -- it just vanishes from `rescues`. Without this,
    // TARGET_REACHED ("it worked") and LOSS_LIMIT ("it gave up") were
    // indistinguishable on the phone.
    testWidgets('says the rescue completed on TARGET_REACHED', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);
      fakeService.emitRescueEnded(state: 'DONE', endReason: 'TARGET_REACHED');
      await tester.pumpAndSettle();

      expect(find.textContaining('Rescue completed'), findsOneWidget);
      expect(find.textContaining('target reached'), findsOneWidget);
    });

    testWidgets('says the rescue ended, not completed, on a loss-limit abort', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);
      fakeService.emitRescueEnded(state: 'ABORTED', endReason: 'LOSS_LIMIT');
      await tester.pumpAndSettle();

      expect(find.textContaining('Rescue ended'), findsOneWidget);
      expect(find.textContaining('loss limit reached'), findsOneWidget);
    });

    testWidgets('does not show once a NEW rescue is running on that ticket', (tester) async {
      await pump(tester, marginMode: 'HEDGING', hedgingSupported: true);
      fakeService.emitRescueEnded(state: 'DONE', endReason: 'TARGET_REACHED');
      fakeService.emitRescueRunning();
      await tester.pumpAndSettle();

      expect(find.textContaining('Rescue completed'), findsNothing);
    });
  });
}
