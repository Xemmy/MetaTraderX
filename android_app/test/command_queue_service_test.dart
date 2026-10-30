import 'dart:async';
import 'dart:convert';

import 'package:android_app/core/config/app_config.dart';
import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/queued_command.dart';
import 'package:android_app/core/network/command_queue_repository.dart';
import 'package:android_app/core/network/command_queue_service.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/queueable_commands.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeTransport implements CommandTransport {
  final statusController = StreamController<WebSocketConnectionStatus>.broadcast(sync: true);
  final messageController = StreamController<BridgeInboundMessage>.broadcast(sync: true);
  final sent = <QueuedCommand>[];
  int reconnects = 0;

  @override
  WebSocketConnectionStatus status = WebSocketConnectionStatus.disconnected;

  @override
  Stream<WebSocketConnectionStatus> get statusStream => statusController.stream;

  @override
  Stream<BridgeInboundMessage> get messages => messageController.stream;

  @override
  bool sendQueued(QueuedCommand command) {
    if (status != WebSocketConnectionStatus.connected) return false;
    sent.add(command);
    return true;
  }

  @override
  void reconnectNow() => reconnects++;

  void setStatus(WebSocketConnectionStatus next) {
    status = next;
    statusController.add(next);
  }

  void ack(String msgId, {bool duplicate = false}) =>
      messageController.add(AckMessage(ackType: 'MODIFY_SL_TP', msgId: msgId, duplicate: duplicate, timestamp: 0));

  void error(String msgId, String code) =>
      messageController.add(BridgeErrorMessage(code: code, msgId: msgId, timestamp: 0));
}

void main() {
  late _FakeTransport transport;
  late int now;
  late CommandQueueService queue;

  Future<CommandQueueService> startQueue() async {
    final q = CommandQueueService(transport: transport, clock: () => now);
    await q.start();
    return q;
  }

  Future<List<QueuedCommand>> persisted() => CommandQueueRepository().load();

  // Lets the chained SharedPreferences writes settle.
  Future<void> flush() => Future<void>.delayed(Duration.zero);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    transport = _FakeTransport();
    now = 1700000000000;
    queue = await startQueue();
  });

  tearDown(() => queue.dispose());

  test('offline enqueue is persisted and nothing is sent', () async {
    expect(queue.enqueue('MODIFY_SL_TP', {'ticket': 1}, accountId: 'acct-1'), isTrue);
    await flush();
    expect(transport.sent, isEmpty);
    final stored = await persisted();
    expect(stored.single.type, 'MODIFY_SL_TP');
    expect(stored.single.accountId, 'acct-1');
    expect(stored.single.state, QueuedCommandState.pending);
  });

  test('reconnect sends the head with its msgId, and an ACK purges it', () async {
    queue.enqueue('MODIFY_SL_TP', {'ticket': 1});
    final msgId = queue.items.single.msgId;

    transport.setStatus(WebSocketConnectionStatus.connected);
    expect(transport.sent.single.msgId, msgId);
    expect(queue.items.single.state, QueuedCommandState.inFlight);
    expect(queue.items.single.attempts, 1);

    transport.ack(msgId);
    await flush();
    expect(queue.items, isEmpty);
    expect(await persisted(), isEmpty);
  });

  test('dispatches strictly in order, one in flight at a time', () async {
    queue.enqueue('MODIFY_SL_TP', {'ticket': 1});
    queue.enqueue('SET_BASKET_TARGET', {'target': 2});
    final first = queue.items[0].msgId;
    final second = queue.items[1].msgId;

    transport.setStatus(WebSocketConnectionStatus.connected);
    expect(transport.sent.map((c) => c.msgId), [first]);

    transport.ack(first);
    expect(transport.sent.map((c) => c.msgId), [first, second]);
  });

  test('a drop while in flight re-sends the same msgId on the next connection', () async {
    transport.setStatus(WebSocketConnectionStatus.connected);
    queue.enqueue('MODIFY_SL_TP', {'ticket': 1});
    final msgId = queue.items.single.msgId;
    expect(transport.sent, hasLength(1));

    transport.setStatus(WebSocketConnectionStatus.reconnecting);
    expect(queue.items.single.state, QueuedCommandState.pending);
    expect(queue.items.single.lastError, 'CONNECTION_LOST');

    transport.setStatus(WebSocketConnectionStatus.connected);
    expect(transport.sent.map((c) => c.msgId), [msgId, msgId]);
    expect(queue.items.single.attempts, 2);

    // The bridge already executed the first copy and replays its ACK.
    transport.ack(msgId, duplicate: true);
    expect(queue.items, isEmpty);
  });

  test('an ERROR moves the item to failed and it is not retried automatically', () async {
    transport.setStatus(WebSocketConnectionStatus.connected);
    queue.enqueue('MODIFY_SL_TP', {'ticket': 1});
    final msgId = queue.items.single.msgId;

    transport.error(msgId, 'TERMINAL_NOT_CONNECTED');
    expect(queue.items.single.state, QueuedCommandState.failed);
    expect(queue.items.single.lastError, 'TERMINAL_NOT_CONNECTED');

    transport.setStatus(WebSocketConnectionStatus.reconnecting);
    transport.setStatus(WebSocketConnectionStatus.connected);
    expect(transport.sent, hasLength(1));
    expect(queue.activeCount, 0);
  });

  test('an untagged INVALID_ENVELOPE (bridge too old for msgId) fails the in-flight item', () {
    transport.setStatus(WebSocketConnectionStatus.connected);
    queue.enqueue('MODIFY_SL_TP', {'ticket': 1});
    transport.messageController.add(const BridgeErrorMessage(code: 'INVALID_ENVELOPE', timestamp: 0));
    expect(queue.items.single.state, QueuedCommandState.failed);
    expect(queue.items.single.lastError, 'INVALID_ENVELOPE');
    expect(transport.sent, hasLength(1));
  });

  test('a failed item does not block later ones', () async {
    transport.setStatus(WebSocketConnectionStatus.connected);
    queue.enqueue('MODIFY_SL_TP', {'ticket': 1});
    queue.enqueue('SET_BASKET_TARGET', {'target': 2});
    transport.error(queue.items[0].msgId, 'INVALID_PAYLOAD');
    expect(transport.sent.map((c) => c.type), ['MODIFY_SL_TP', 'SET_BASKET_TARGET']);
  });

  test('an item past the max age expires and is never sent automatically', () async {
    queue.enqueue('MODIFY_SL_TP', {'ticket': 1});
    now += AppConfig.commandQueueMaxAge.inMilliseconds + 1;

    transport.setStatus(WebSocketConnectionStatus.connected);
    expect(transport.sent, isEmpty);
    expect(queue.items.single.state, QueuedCommandState.expired);
  });

  test('retry puts an expired item back in line with a fresh age', () async {
    queue.enqueue('MODIFY_SL_TP', {'ticket': 1});
    now += AppConfig.commandQueueMaxAge.inMilliseconds + 1;
    transport.setStatus(WebSocketConnectionStatus.connected);
    final msgId = queue.items.single.msgId;

    queue.retry(msgId);
    expect(transport.sent.single.msgId, msgId);
    expect(queue.items.single.createdAtMs, now);
  });

  test('gives up as failed after the max attempts', () async {
    queue.enqueue('MODIFY_SL_TP', {'ticket': 1});
    for (var i = 0; i < AppConfig.commandQueueMaxAttempts; i++) {
      transport.setStatus(WebSocketConnectionStatus.connected);
      transport.setStatus(WebSocketConnectionStatus.reconnecting);
    }
    transport.setStatus(WebSocketConnectionStatus.connected);
    expect(transport.sent, hasLength(AppConfig.commandQueueMaxAttempts));
    expect(queue.items.single.state, QueuedCommandState.failed);
  });

  // testWidgets for its fake clock: the ACK timer is created inside the body.
  testWidgets('a missing ACK is treated as lost and re-sent with the same msgId', (tester) async {
    transport.setStatus(WebSocketConnectionStatus.connected);
    queue.enqueue('MODIFY_SL_TP', {'ticket': 1});
    final msgId = queue.items.single.msgId;
    expect(transport.sent, hasLength(1));

    await tester.pump(AppConfig.commandQueueAckTimeout + const Duration(milliseconds: 1));
    expect(transport.sent.map((c) => c.msgId), [msgId, msgId]);
    expect(queue.items.single.lastError, 'ACK_TIMEOUT');

    transport.ack(msgId, duplicate: true);
    expect(queue.items, isEmpty);
  });

  test('refuses to enqueue beyond the max length', () {
    for (var i = 0; i < AppConfig.commandQueueMaxLength; i++) {
      expect(queue.enqueue('MODIFY_SL_TP', {'ticket': i}), isTrue);
    }
    expect(queue.enqueue('MODIFY_SL_TP', {'ticket': -1}), isFalse);
  });

  test('discard and clearAll remove items', () {
    queue.enqueue('MODIFY_SL_TP', {'ticket': 1});
    queue.enqueue('SET_BASKET_TARGET', {'target': 2});
    queue.discard(queue.items.first.msgId);
    expect(queue.items.single.type, 'SET_BASKET_TARGET');
    queue.clearAll();
    expect(queue.items, isEmpty);
  });

  test('syncNow asks the transport to reconnect while offline', () {
    queue.syncNow();
    expect(transport.reconnects, 1);
  });

  test('a restart restores the queue, with an in-flight item back to pending', () async {
    transport.setStatus(WebSocketConnectionStatus.connected);
    queue.enqueue('MODIFY_SL_TP', {'ticket': 1});
    final msgId = queue.items.single.msgId;
    await flush();
    queue.dispose();

    transport = _FakeTransport();
    queue = await startQueue();
    expect(queue.items.single.msgId, msgId);
    expect(queue.items.single.state, QueuedCommandState.pending);
  });

  test('a corrupt store starts empty instead of throwing', () async {
    queue.dispose();
    SharedPreferences.setMockInitialValues({'offline_command_queue': 'not json'});
    queue = await startQueue();
    expect(queue.items, isEmpty);
  });

  test('ignores ACKs for msgIds it does not hold', () {
    queue.enqueue('MODIFY_SL_TP', {'ticket': 1});
    transport.ack('someone-else');
    expect(queue.items, hasLength(1));
  });

  group('allowlist', () {
    test('protective commands are queueable', () {
      expect(isQueueableCommand('MODIFY_SL_TP'), isTrue);
      expect(isQueueableCommand('CANCEL_PENDINGS'), isTrue);
    });

    test('risk-opening and emergency commands are not', () {
      for (final type in [
        'EXECUTE_ORDER',
        'DEPLOY_STRATEGY_X',
        'DEPLOY_MAX_LOT_LADDER',
        'RESCUE_HEDGE',
        'REVERSE_ALL',
        'NUKE_ALL',
        'CLOSE_ALL',
        'START_PROFIT_CYCLE',
        'SET_GRID_RUN_MODE',
        'PING',
      ]) {
        expect(isQueueableCommand(type), isFalse, reason: type);
      }
    });

    test('a broadcast is never queueable', () {
      expect(isQueueableCommand('MODIFY_SL_TP', broadcast: true), isFalse);
    });
  });

  group('WebSocketService routing', () {
    test('a queueable command goes to the attached queue while offline', () async {
      final service = WebSocketService(hmacSecret: 's');
      final q = CommandQueueService(transport: service);
      service.attachCommandQueue(q);
      await q.start();
      expect(service.sendModifySlTp({'ticket': 1}, accountId: 'a'), isTrue);
      expect(q.items.single.type, 'MODIFY_SL_TP');
      q.dispose();
      service.dispose();
    });

    test('a non-queueable command still fails fast while offline', () async {
      final service = WebSocketService(hmacSecret: 's');
      final q = CommandQueueService(transport: service);
      service.attachCommandQueue(q);
      await q.start();
      expect(service.sendExecuteOrder({'orderId': 'o'}), isFalse);
      expect(q.items, isEmpty);
      q.dispose();
      service.dispose();
    });
  });

  group('QueuedCommand JSON', () {
    test('round-trips', () {
      const original = QueuedCommand(
        msgId: 'm1234567',
        type: 'MODIFY_SL_TP',
        payload: {'ticket': 1},
        accountId: 'acct',
        createdAtMs: 5,
        attempts: 2,
        lastAttemptAtMs: 6,
        lastError: 'ACK_TIMEOUT',
        state: QueuedCommandState.failed,
      );
      final restored = QueuedCommand.tryFromJson(jsonDecode(jsonEncode(original.toJson())))!;
      expect(restored.toJson(), original.toJson());
    });

    test('drops a record missing a required field', () {
      expect(QueuedCommand.tryFromJson({'type': 'MODIFY_SL_TP'}), isNull);
      expect(QueuedCommand.tryFromJson('nope'), isNull);
    });

    test('an unknown state reads back as pending', () {
      expect(QueuedCommandState.fromWire('somethingNew'), QueuedCommandState.pending);
    });
  });
}
