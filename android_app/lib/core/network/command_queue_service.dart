import 'dart:async';

import '../config/app_config.dart';
import '../models/bridge_inbound_message.dart';
import '../models/queued_command.dart';
import '../security/nonce_generator.dart';
import 'command_queue_repository.dart';
import 'connection_status.dart';

/// What [CommandQueueService] needs from the connection. Implemented by
/// [WebSocketService]; a fake in tests.
abstract interface class CommandTransport {
  WebSocketConnectionStatus get status;
  Stream<WebSocketConnectionStatus> get statusStream;
  Stream<BridgeInboundMessage> get messages;

  /// Signs [command] afresh (new timestamp, nonce and HMAC, same msgId) and
  /// puts it on the wire. False if there is no live connection.
  bool sendQueued(QueuedCommand command);

  /// Skip the reconnect backoff and try now.
  void reconnectNow();
}

/// Local idempotent message queue for commands that may safely be delivered
/// late (see queueable_commands.dart).
///
/// Lifecycle of one item:
/// - [enqueue] persists it and tries to dispatch right away.
/// - Dispatch runs only while connected, strictly in order, one item in
///   flight at a time.
/// - An ACK with its msgId removes it. A duplicate ACK (the bridge already
///   executed it, the first ACK was lost) also removes it.
/// - An ERROR with its msgId moves it to failed; it is never retried
///   automatically, since a guard rejection must not loop.
/// - A dropped connection or a missing ACK puts it back to pending and it is
///   re-sent on the next connection. That is safe because vps_bridge
///   executes a given msgId at most once.
/// - Too old ([AppConfig.commandQueueMaxAge]) means expired, and too many
///   attempts means failed. Either way it stays listed for the trader to
///   retry or discard, and it is never sent behind their back.
class CommandQueueService {
  CommandQueueService({
    required CommandTransport transport,
    CommandQueueRepository? repository,
    NonceGenerator? idGenerator,
    int Function()? clock,
  })  : _transport = transport,
        _repository = repository ?? CommandQueueRepository(),
        _ids = idGenerator ?? NonceGenerator(),
        _now = clock ?? (() => DateTime.now().millisecondsSinceEpoch);

  final CommandTransport _transport;
  final CommandQueueRepository _repository;
  final NonceGenerator _ids;
  final int Function() _now;

  List<QueuedCommand> _items = [];
  bool _loaded = false;
  bool _disposed = false;
  Timer? _ackTimer;
  StreamSubscription<WebSocketConnectionStatus>? _statusSub;
  StreamSubscription<BridgeInboundMessage>? _messageSub;
  Future<void> _saveChain = Future.value();
  final _changes = StreamController<List<QueuedCommand>>.broadcast();

  /// Every queued item, oldest first, including expired/failed ones.
  List<QueuedCommand> get items => List.unmodifiable(_items);

  /// Emits [items] after every change.
  Stream<List<QueuedCommand>> get changes => _changes.stream;

  /// Items still waiting to be delivered (pending or in flight).
  int get activeCount => _items.where((c) => c.isActive).length;

  /// Loads the persisted queue and starts listening to the connection. Items
  /// enqueued before the load finishes are kept, after the restored ones.
  Future<void> start() async {
    _statusSub = _transport.statusStream.listen(_onStatus);
    _messageSub = _transport.messages.listen(_onMessage);
    final restored = await _repository.load();
    if (_disposed) return;
    // Whatever was in flight belonged to a connection that no longer exists.
    _items = [
      for (final c in restored)
        c.state == QueuedCommandState.inFlight ? c.copyWith(state: QueuedCommandState.pending) : c,
      ..._items,
    ];
    _loaded = true;
    _changed();
    _pump();
  }

  /// Queues one command. False (nothing queued) when the queue is full.
  bool enqueue(String type, Map<String, Object?> payload, {String? accountId}) {
    if (_disposed) return false;
    if (activeCount >= AppConfig.commandQueueMaxLength) return false;
    _items = [
      ..._items,
      QueuedCommand(
        msgId: _ids.generateMsgId(),
        type: type,
        payload: payload,
        accountId: accountId,
        createdAtMs: _now(),
      ),
    ];
    _changed();
    _pump();
    return true;
  }

  /// Puts a failed or expired item back in line, with a fresh age and attempt
  /// count. The UI only calls this after the trader confirms the command
  /// still applies.
  void retry(String msgId) {
    _update(msgId, (c) {
      if (c.isActive) return c;
      return c.copyWith(
        state: QueuedCommandState.pending,
        attempts: 0,
        createdAtMs: _now(),
        clearLastError: true,
      );
    });
    _pump();
  }

  /// Drops one item. If it was in flight, a late ACK for it is ignored.
  void discard(String msgId) {
    final wasInFlight = _items.any((c) => c.msgId == msgId && c.state == QueuedCommandState.inFlight);
    _items = _items.where((c) => c.msgId != msgId).toList();
    if (wasInFlight) _ackTimer?.cancel();
    _changed();
    _pump();
  }

  /// Drops every item.
  void clearAll() {
    _ackTimer?.cancel();
    _items = [];
    _changed();
  }

  /// Manual "Sync now": reconnect immediately if offline, then dispatch.
  void syncNow() {
    if (_transport.status != WebSocketConnectionStatus.connected) {
      _transport.reconnectNow();
    }
    _pump();
  }

  void dispose() {
    _disposed = true;
    _ackTimer?.cancel();
    _statusSub?.cancel();
    _messageSub?.cancel();
    _changes.close();
  }

  void _onStatus(WebSocketConnectionStatus status) {
    if (status == WebSocketConnectionStatus.connected) {
      _pump();
      return;
    }
    // Whatever was in flight may or may not have reached the bridge. It goes
    // back to pending and is re-sent with the same msgId, and the bridge
    // deduplicates it if the first copy got through.
    _ackTimer?.cancel();
    _requeueInFlight('CONNECTION_LOST');
  }

  void _onMessage(BridgeInboundMessage message) {
    switch (message) {
      case AckMessage(:final msgId?):
        final before = _items.length;
        _items = _items.where((c) => c.msgId != msgId).toList();
        if (_items.length != before) {
          _ackTimer?.cancel();
          _changed();
          _pump();
        }
      case BridgeErrorMessage(:final msgId?, :final code):
        if (!_items.any((c) => c.msgId == msgId)) return;
        _ackTimer?.cancel();
        _update(msgId, (c) => c.copyWith(state: QueuedCommandState.failed, lastError: code));
        _pump();
      // A bridge older than 1.29 rejects the msgId field itself, before it
      // can echo anything. With one item in flight at a time, that untagged
      // rejection is this item's: fail it now rather than time out and
      // re-send it into the same wall until the attempts run out.
      case BridgeErrorMessage(msgId: null, code: 'INVALID_ENVELOPE'):
        final inFlight = _items.where((c) => c.state == QueuedCommandState.inFlight).firstOrNull;
        if (inFlight == null) return;
        _ackTimer?.cancel();
        _update(inFlight.msgId, (c) => c.copyWith(state: QueuedCommandState.failed, lastError: 'INVALID_ENVELOPE'));
        _pump();
      default:
        break;
    }
  }

  void _pump() {
    if (!_loaded || _disposed) return;
    final now = _now();
    var mutated = false;

    final maxAgeMs = AppConfig.commandQueueMaxAge.inMilliseconds;
    for (var i = 0; i < _items.length; i++) {
      final c = _items[i];
      if (c.state != QueuedCommandState.pending) continue;
      if (now - c.createdAtMs > maxAgeMs) {
        _items = [..._items]..[i] = c.copyWith(state: QueuedCommandState.expired);
        mutated = true;
      } else if (c.attempts >= AppConfig.commandQueueMaxAttempts) {
        _items = [..._items]..[i] = c.copyWith(state: QueuedCommandState.failed, lastError: 'MAX_ATTEMPTS');
        mutated = true;
      }
    }

    if (_transport.status == WebSocketConnectionStatus.connected &&
        !_items.any((c) => c.state == QueuedCommandState.inFlight)) {
      final index = _items.indexWhere((c) => c.state == QueuedCommandState.pending);
      if (index != -1) {
        final head = _items[index];
        if (_transport.sendQueued(head)) {
          _items = [..._items]
            ..[index] = head.copyWith(
              state: QueuedCommandState.inFlight,
              attempts: head.attempts + 1,
              lastAttemptAtMs: now,
            );
          mutated = true;
          _armAckTimer(head.msgId);
        }
      }
    }

    if (mutated) _changed();
  }

  void _armAckTimer(String msgId) {
    _ackTimer?.cancel();
    _ackTimer = Timer(AppConfig.commandQueueAckTimeout, () {
      if (_disposed) return;
      if (!_items.any((c) => c.msgId == msgId && c.state == QueuedCommandState.inFlight)) return;
      _requeueInFlight('ACK_TIMEOUT');
      _pump();
    });
  }

  void _requeueInFlight(String reason) {
    if (!_items.any((c) => c.state == QueuedCommandState.inFlight)) return;
    _items = [
      for (final c in _items)
        c.state == QueuedCommandState.inFlight ? c.copyWith(state: QueuedCommandState.pending, lastError: reason) : c,
    ];
    _changed();
  }

  void _update(String msgId, QueuedCommand Function(QueuedCommand) change) {
    final index = _items.indexWhere((c) => c.msgId == msgId);
    if (index == -1) return;
    _items = [..._items]..[index] = change(_items[index]);
    _changed();
  }

  void _changed() {
    if (_disposed) return;
    _changes.add(items);
    if (!_loaded) return;
    // Writes are chained so an older snapshot can never land after a newer one.
    final snapshot = items;
    _saveChain = _saveChain.then((_) => _repository.save(snapshot)).catchError((_) {});
  }
}
