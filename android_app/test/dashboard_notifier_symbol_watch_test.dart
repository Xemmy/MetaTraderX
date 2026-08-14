import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/state/dashboard_notifier.dart';
import 'package:flutter_test/flutter_test.dart';

/// Stand-in for the real WebSocketService: never opens a socket (connect()
/// is never called), just records/emits what DashboardNotifier does with
/// it. Overrides the streams DashboardNotifier subscribes to in its
/// constructor and the one outbound call these tests care about.
class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  final List<List<String>> subscribeCalls = [];
  int reconnectNowCalls = 0;

  @override
  void reconnectNow() => reconnectNowCalls++;

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  void emitStatus(WebSocketConnectionStatus status) => _status.add(status);
  void emitMessage(BridgeInboundMessage message) => _msgs.add(message);

  @override
  bool sendSubscribeSymbols(List<String> symbols, {String? accountId}) {
    subscribeCalls.add(List<String>.of(symbols));
    return true;
  }

  Future<void> disposeFake() async {
    await _status.close();
    await _msgs.close();
    await _err.close();
    await _latency.close();
  }
}

void main() {
  group('DashboardNotifier symbol watch set (Multi-Symbol Price Streaming regression guard)', () {
    late _FakeWebSocketService fakeService;
    late DashboardNotifier notifier;

    setUp(() {
      fakeService = _FakeWebSocketService();
      notifier = DashboardNotifier(fakeService);
    });

    tearDown(() async {
      notifier.dispose();
      await fakeService.disposeFake();
    });

    test(
      'watchSymbol resends the FULL set, not just the new symbol -- '
      'SUBSCRIBE_SYMBOLS replaces the EA watch list wholesale, so sending '
      'just one symbol from two different screens used to silently clobber '
      'whichever screen watched first',
      () {
        notifier.watchSymbol('EURUSD');
        notifier.watchSymbol('XAUUSD');

        expect(fakeService.subscribeCalls.length, 2);
        expect(fakeService.subscribeCalls.last.toSet(), {'EURUSD', 'XAUUSD'});
      },
    );

    test('watching the same symbol twice keeps the set unchanged (still resends, but harmlessly)', () {
      notifier.watchSymbol('EURUSD');
      final callsBefore = fakeService.subscribeCalls.length;
      notifier.watchSymbol('EURUSD');
      expect(fakeService.subscribeCalls.length, callsBefore + 1);
      expect(fakeService.subscribeCalls.last.toSet(), {'EURUSD'});
    });

    test('unwatchSymbol removes only that symbol and resends the remainder', () {
      notifier.watchSymbol('EURUSD');
      notifier.watchSymbol('XAUUSD');
      notifier.unwatchSymbol('EURUSD');

      expect(fakeService.subscribeCalls.last.toSet(), {'XAUUSD'});
    });

    test('unwatchSymbol on a symbol nobody is watching sends nothing and reports false', () {
      notifier.watchSymbol('EURUSD');
      final callsBefore = fakeService.subscribeCalls.length;
      final sent = notifier.unwatchSymbol('GBPUSD');
      expect(sent, isFalse);
      expect(fakeService.subscribeCalls.length, callsBefore);
    });

    test('watchSymbol with a blank symbol does nothing', () {
      final sent = notifier.watchSymbol('   ');
      expect(sent, isFalse);
      expect(fakeService.subscribeCalls, isEmpty);
    });

    test(
      'a reconnect (transition into connected) resends the full watch set -- '
      'otherwise every previously-watched symbol stays frozen on its last '
      'price forever after a drop, since the EA starts each connection with '
      'an empty watch list',
      () async {
        notifier.watchSymbol('EURUSD');
        notifier.watchSymbol('XAUUSD');
        final callsBeforeReconnect = fakeService.subscribeCalls.length;

        fakeService.emitStatus(WebSocketConnectionStatus.connected);
        // The fake's status stream is a plain broadcast StreamController, so
        // .add() delivers to listeners asynchronously (a scheduled
        // microtask), not inline -- the resend triggered from
        // DashboardNotifier's statusStream listener hasn't necessarily run
        // yet on the very next line.
        await Future<void>.delayed(Duration.zero);

        expect(fakeService.subscribeCalls.length, callsBeforeReconnect + 1);
        expect(fakeService.subscribeCalls.last.toSet(), {'EURUSD', 'XAUUSD'});
      },
    );

    test('a reconnect with nothing watched yet sends nothing', () async {
      fakeService.emitStatus(WebSocketConnectionStatus.connected);
      await Future<void>.delayed(Duration.zero);
      expect(fakeService.subscribeCalls, isEmpty);
    });
  });

  /// Open positions' symbols are folded into the watch list automatically.
  /// Before this, a position on any pair other than the one the Execution tab
  /// happened to be showing had NO live price -- nothing ever subscribed it.
  group('DashboardNotifier position-symbol auto-subscribe', () {
    late _FakeWebSocketService fakeService;
    late DashboardNotifier notifier;

    setUp(() {
      fakeService = _FakeWebSocketService();
      notifier = DashboardNotifier(fakeService);
    });

    tearDown(() async {
      notifier.dispose();
      await fakeService.disposeFake();
    });

    Map<String, dynamic> position(int ticket, String symbol) => {
          'ticket': ticket,
          'orderId': 'o-$ticket',
          'tranche': 'A-Scalp',
          'symbol': symbol,
          'floatingPnl': -10.0,
          'swap': 0.0,
          'commission': 0.0,
        };

    Map<String, dynamic> basket(List<Map<String, dynamic>> positions) => {
          'totalFloatingPnl': -10.0,
          'breakevenEnabled': false,
          'breakevenLocked': false,
          'positions': positions,
          'timestamp': 1700000000000,
        };

    Future<void> emitBasket(List<Map<String, dynamic>> positions, {String? accountId}) async {
      fakeService.emitMessage(
        BridgeBroadcastMessage(
          type: MessageType.basketStatus,
          payload: basket(positions),
          timestamp: DateTime.now().millisecondsSinceEpoch,
          accountId: accountId,
        ),
      );
      await Future<void>.delayed(Duration.zero);
    }

    test('open positions get subscribed without any screen asking', () async {
      await emitBasket([position(1, 'EURUSD'), position(2, 'GBPUSD')]);

      expect(fakeService.subscribeCalls, isNotEmpty);
      expect(fakeService.subscribeCalls.last.toSet(), {'EURUSD', 'GBPUSD'});
    });

    test(
      'a repeat BASKET_STATUS with the SAME symbols resends nothing -- '
      'BASKET_STATUS broadcasts on a timer, so without this guard the app '
      'would spam SUBSCRIBE_SYMBOLS several times a second',
      () async {
        await emitBasket([position(1, 'EURUSD')]);
        final callsAfterFirst = fakeService.subscribeCalls.length;

        await emitBasket([position(1, 'EURUSD')]);
        await emitBasket([position(1, 'EURUSD')]);

        expect(fakeService.subscribeCalls.length, callsAfterFirst);
      },
    );

    test('closing a position drops its symbol from the list', () async {
      await emitBasket([position(1, 'EURUSD'), position(2, 'GBPUSD')]);
      await emitBasket([position(1, 'EURUSD')]);

      expect(fakeService.subscribeCalls.last.toSet(), {'EURUSD'});
    });

    test('a position symbol survives unwatchSymbol on the Execution tab symbol', () async {
      notifier.watchSymbol('XAUUSD');
      await emitBasket([position(1, 'EURUSD')]);

      // The Execution tab going away must not take the position's price with
      // it -- the two sets have independent lifecycles.
      notifier.unwatchSymbol('XAUUSD');

      expect(fakeService.subscribeCalls.last.toSet(), {'EURUSD'});
    });

    test('a screen-watched symbol that is also an open position is not sent twice', () async {
      notifier.watchSymbol('EURUSD');
      await emitBasket([position(1, 'EURUSD')]);

      expect(fakeService.subscribeCalls.last, ['EURUSD']);
    });

    test(
      'the combined list truncates to maxWatchedSymbols with the screen-requested '
      'symbol FIRST -- the bridge rejects an over-long list wholesale, and the '
      'symbol the trader is actively looking at must never be the one dropped',
      () async {
        notifier.watchSymbol('XAUUSD');
        await emitBasket([
          for (var i = 0; i < DashboardNotifier.maxWatchedSymbols + 5; i++) position(i, 'SYM$i'),
        ]);

        final sent = fakeService.subscribeCalls.last;
        expect(sent.length, DashboardNotifier.maxWatchedSymbols);
        expect(sent.first, 'XAUUSD');
      },
    );

    test('BASKET_STATUS for an account that is not selected is ignored', () async {
      // Establish a selected account first: the FIRST account seen becomes
      // the selection (see _updateAccount), so without this the "other"
      // terminal would legitimately become the selected one.
      await emitBasket([position(1, 'EURUSD')], accountId: 'terminal-a');
      final callsBefore = fakeService.subscribeCalls.length;

      await emitBasket([position(2, 'USDJPY')], accountId: 'terminal-b');

      // Folding another terminal's positions in would send that broker's own
      // symbol spellings to a terminal that has never heard of them.
      expect(fakeService.subscribeCalls.length, callsBefore);
      expect(fakeService.subscribeCalls.last.toSet(), {'EURUSD'});
    });
  });

  group('DashboardNotifier ack handling (toast-spam regression guard)', () {
    late _FakeWebSocketService fakeService;
    late DashboardNotifier notifier;

    setUp(() {
      fakeService = _FakeWebSocketService();
      notifier = DashboardNotifier(fakeService);
    });

    tearDown(() async {
      notifier.dispose();
      await fakeService.disposeFake();
    });

    test('SUBSCRIBE_SYMBOLS ack produces no order feedback', () async {
      fakeService.emitMessage(const AckMessage(ackType: 'SUBSCRIBE_SYMBOLS', timestamp: 0));
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state.lastOrderFeedback, isNull);
    });

    test('GET_AVAILABLE_SYMBOLS ack produces no order feedback', () async {
      fakeService.emitMessage(const AckMessage(ackType: 'GET_AVAILABLE_SYMBOLS', timestamp: 0));
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state.lastOrderFeedback, isNull);
    });

    test('PING ack produces no order feedback', () async {
      fakeService.emitMessage(const AckMessage(ackType: 'PING', timestamp: 0));
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state.lastOrderFeedback, isNull);
    });

    test('EXECUTE_ORDER ack still produces order feedback', () async {
      fakeService.emitMessage(const AckMessage(ackType: 'EXECUTE_ORDER', timestamp: 0));
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state.lastOrderFeedback?.success, isTrue);
      expect(notifier.state.lastOrderFeedback?.message, 'Order placed');
    });

    test('DEPLOY_STRATEGY_X ack still produces order feedback', () async {
      fakeService.emitMessage(const AckMessage(ackType: 'DEPLOY_STRATEGY_X', timestamp: 0));
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state.lastOrderFeedback?.success, isTrue);
    });

    test('a bridge ERROR still produces order feedback regardless of what it answers', () async {
      fakeService.emitMessage(const BridgeErrorMessage(code: 'INVALID_ENVELOPE', detail: 'bad payload', timestamp: 0));
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state.lastOrderFeedback?.success, isFalse);
      expect(notifier.state.lastOrderFeedback?.message, 'Message was rejected: bad payload');
    });
  });

  group('reconnectNow (Phase 6: manual reconnect affordance)', () {
    test('is a plain passthrough to WebSocketService.reconnectNow', () async {
      final fakeService = _FakeWebSocketService();
      final notifier = DashboardNotifier(fakeService);

      notifier.reconnectNow();

      expect(fakeService.reconnectNowCalls, 1);

      notifier.dispose();
      await fakeService.disposeFake();
    });
  });
}
