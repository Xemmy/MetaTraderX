import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/grid_cycle.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/state/dashboard_notifier.dart';
import 'package:android_app/features/dashboard/state/dashboard_state.dart';
import 'package:flutter_test/flutter_test.dart';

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

  void emitMessage(BridgeInboundMessage message) => _msgs.add(message);

  Future<void> disposeFake() async {
    await _status.close();
    await _msgs.close();
    await _err.close();
    await _latency.close();
  }
}

void main() {
  group('GridCycle', () {
    Map<String, dynamic> payload() => {
          'deployId': 'grid-1',
          'gridId': 3,
          'cycle': 2,
          'cyclesTotal': 5,
          'reason': 'TRAIL',
          'realizedProfit': 18.42,
          'peakProfit': 30.75,
          'cyclesRemaining': 3,
          'timestamp': 1735689600000,
        };

    test('parses a full payload', () {
      final cycle = GridCycle.fromJson(payload());

      expect(cycle.deployId, 'grid-1');
      expect(cycle.gridId, 3);
      expect(cycle.cycle, 2);
      expect(cycle.cyclesTotal, 5);
      expect(cycle.reason, GridCycleReason.trail);
      expect(cycle.realizedProfit, closeTo(18.42, 1e-9));
      expect(cycle.peakProfit, closeTo(30.75, 1e-9));
      expect(cycle.cyclesRemaining, 3);
      expect(cycle.timestamp, 1735689600000);
      expect(cycle.isFinalCycle, isFalse);
    });

    test('parses a TARGET close', () {
      final cycle = GridCycle.fromJson({...payload(), 'reason': 'TARGET'});
      expect(cycle.reason, GridCycleReason.target);
    });

    // The EA zeroes cyclesRemaining before broadcasting when nothing follows,
    // so this is what the app sees for the last cycle of a deploy -- and it
    // must be able to tell that apart from "another one is coming".
    test('recognises the final cycle from cyclesRemaining 0', () {
      final cycle = GridCycle.fromJson({...payload(), 'cyclesRemaining': 0});
      expect(cycle.isFinalCycle, isTrue);
    });

    test('falls back to zeros rather than throwing on a missing field', () {
      final cycle = GridCycle.fromJson(const {});

      expect(cycle.deployId, '');
      expect(cycle.gridId, 0);
      expect(cycle.realizedProfit, 0);
      expect(cycle.isFinalCycle, isTrue);
    });

    test('accepts an integer profit (JSON numbers arrive either way)', () {
      final cycle = GridCycle.fromJson({...payload(), 'realizedProfit': 20});
      expect(cycle.realizedProfit, 20.0);
    });

    test('defaults an unrecognised reason rather than dropping the message', () {
      final cycle = GridCycle.fromJson({...payload(), 'reason': 'SOMETHING_NEW'});
      expect(cycle.reason, GridCycleReason.target);
    });
  });

  group('MessageType', () {
    test('maps the GRID_CYCLE wire value', () {
      expect(MessageType.fromWireValue('GRID_CYCLE'), MessageType.gridCycle);
      expect(MessageType.gridCycle.wireValue, 'GRID_CYCLE');
    });
  });

  // Regression guard: GridCycle and MessageType.gridCycle both existed and
  // were tested, but DashboardNotifier had no case for the broadcast, so
  // every banked cycle was silently dropped -- which is why a grid closing
  // its cycle and re-arming looked, from the app, like the EA had deleted it.
  group('DashboardNotifier GRID_CYCLE handling', () {
    late _FakeWebSocketService fakeService;
    late DashboardNotifier notifier;

    BridgeBroadcastMessage cycleMessage({required int cycle, int cyclesRemaining = 1}) {
      return BridgeBroadcastMessage(
        type: MessageType.gridCycle,
        payload: {
          'deployId': 'grid-1',
          'gridId': 2,
          'cycle': cycle,
          'cyclesTotal': 3,
          'reason': 'TRAIL',
          'realizedProfit': 7.5,
          'peakProfit': 17.04,
          'cyclesRemaining': cyclesRemaining,
          'timestamp': 1735689600000,
        },
        accountId: 'acct-1',
        timestamp: 1735689600000,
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

    test('a banked cycle reaches state instead of being dropped', () async {
      fakeService.emitMessage(cycleMessage(cycle: 1));
      await Future<void>.delayed(Duration.zero);

      final cycles = notifier.state.recentGridCycles;
      expect(cycles, hasLength(1));
      expect(cycles.single.deployId, 'grid-1');
      expect(cycles.single.realizedProfit, closeTo(7.5, 1e-9));
      expect(cycles.single.peakProfit, closeTo(17.04, 1e-9));
      expect(cycles.single.reason, GridCycleReason.trail);
      expect(cycles.single.isFinalCycle, isFalse);
    });

    test('newest first', () async {
      fakeService.emitMessage(cycleMessage(cycle: 1));
      fakeService.emitMessage(cycleMessage(cycle: 2, cyclesRemaining: 0));
      await Future<void>.delayed(Duration.zero);

      expect(notifier.state.recentGridCycles.map((c) => c.cycle), [2, 1]);
      expect(notifier.state.recentGridCycles.first.isFinalCycle, isTrue);
    });

    test('bounded, so a long-running recycler cannot grow the list forever', () async {
      for (var i = 0; i < DashboardState.maxRecentGridCycles + 5; i++) {
        fakeService.emitMessage(cycleMessage(cycle: i));
      }
      await Future<void>.delayed(Duration.zero);

      expect(notifier.state.recentGridCycles, hasLength(DashboardState.maxRecentGridCycles));
      expect(notifier.state.recentGridCycles.first.cycle, DashboardState.maxRecentGridCycles + 4);
    });
  });
}
