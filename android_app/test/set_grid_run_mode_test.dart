import 'dart:async';

import 'package:android_app/core/models/account_snapshot.dart';
import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/models/set_grid_run_mode.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/state/dashboard_notifier.dart';
import 'package:flutter_test/flutter_test.dart';

/// Same stand-in shape dashboard_notifier_symbol_watch_test.dart uses: never
/// opens a socket, just records what the notifier sends.
class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  final List<Map<String, Object?>> runModeCalls = [];
  bool sendSucceeds = true;

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  void emitMessage(BridgeInboundMessage message) => _msgs.add(message);

  @override
  bool sendSetGridRunMode(Map<String, Object?> payloadJson, {String? accountId}) {
    runModeCalls.add({...payloadJson, '_accountId': accountId});
    return sendSucceeds;
  }

  Future<void> disposeFake() async {
    await _status.close();
    await _msgs.close();
    await _err.close();
    await _latency.close();
  }
}

void main() {
  group('SetGridRunModePayload', () {
    test('toJson carries all three fields, both ways round', () {
      expect(
        const SetGridRunModePayload(orderId: 'grid-1', giveBackEnabled: false, trailingStop: true).toJson(),
        {'orderId': 'grid-1', 'giveBackEnabled': false, 'trailingStop': true},
      );
      expect(
        const SetGridRunModePayload(orderId: 'grid-1', giveBackEnabled: true, trailingStop: false).toJson(),
        {'orderId': 'grid-1', 'giveBackEnabled': true, 'trailingStop': false},
      );
    });
  });

  group('AccountSnapshot.letItRunOrderIds', () {
    test('defaults to empty', () {
      expect(const AccountSnapshot().letItRunOrderIds, isEmpty);
    });

    test('an unrelated copyWith keeps the optimistic set', () {
      final armed = const AccountSnapshot().copyWith(letItRunOrderIds: {'grid-1'});
      expect(armed.copyWith(balance: 1000).letItRunOrderIds, {'grid-1'});
    });
  });

  group('DashboardNotifier.setGridRunMode', () {
    late _FakeWebSocketService fakeService;
    late DashboardNotifier notifier;

    /// Gives the notifier an account to route to -- selectedAccountId is null
    /// until a broadcast creates one.
    void seedAccount(String accountId) {
      fakeService.emitMessage(
        BridgeBroadcastMessage(
          type: MessageType.basketStatus,
          payload: const {
            'totalFloatingPnl': 0.0,
            'breakevenEnabled': false,
            'breakevenLocked': false,
            'timestamp': 1735689600000,
            'positions': <Map<String, Object?>>[],
          },
          accountId: accountId,
          timestamp: 1735689600000,
        ),
      );
    }

    setUp(() {
      fakeService = _FakeWebSocketService();
      notifier = DashboardNotifier(fakeService);
    });

    tearDown(() async {
      notifier.dispose();
      await fakeService.disposeFake();
    });

    test('"Let it run" sends giveBackEnabled FALSE -- the flag is inverted on the wire', () async {
      seedAccount('acct-1');
      await Future<void>.delayed(Duration.zero);

      notifier.setGridRunMode(orderId: 'grid-1', letItRun: true, trailingStop: true);

      expect(fakeService.runModeCalls.single, {
        'orderId': 'grid-1',
        'giveBackEnabled': false,
        'trailingStop': true,
        '_accountId': 'acct-1',
      });
      expect(notifier.state.letItRunOrderIds, {'grid-1'});
    });

    test('switching it back off re-enables the give-back lock and clears the local set', () async {
      seedAccount('acct-1');
      await Future<void>.delayed(Duration.zero);

      notifier.setGridRunMode(orderId: 'grid-1', letItRun: true, trailingStop: true);
      notifier.setGridRunMode(orderId: 'grid-1', letItRun: false, trailingStop: false);

      expect(fakeService.runModeCalls.last['giveBackEnabled'], true);
      expect(notifier.state.letItRunOrderIds, isEmpty);
    });

    test('scoped to one grid: a second grid does not inherit the first grid\'s mode', () async {
      seedAccount('acct-1');
      await Future<void>.delayed(Duration.zero);

      notifier.setGridRunMode(orderId: 'grid-1', letItRun: true, trailingStop: true);
      expect(notifier.state.letItRunOrderIds, {'grid-1'});

      notifier.setGridRunMode(orderId: 'grid-2', letItRun: true, trailingStop: true);
      expect(notifier.state.letItRunOrderIds, {'grid-1', 'grid-2'});

      notifier.setGridRunMode(orderId: 'grid-1', letItRun: false, trailingStop: false);
      expect(notifier.state.letItRunOrderIds, {'grid-2'});
    });

    test('a send that never left the phone must not show the grid as let-run', () async {
      seedAccount('acct-1');
      await Future<void>.delayed(Duration.zero);
      fakeService.sendSucceeds = false;

      expect(notifier.setGridRunMode(orderId: 'grid-1', letItRun: true, trailingStop: true), isFalse);
      expect(notifier.state.letItRunOrderIds, isEmpty);
      expect(notifier.state.lastOrderFeedback?.success, isFalse);
    });
  });
}
