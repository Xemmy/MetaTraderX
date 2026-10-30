/// Where a [QueuedCommand] is in the offline queue's lifecycle (see
/// core/network/command_queue_service.dart).
enum QueuedCommandState {
  /// Waiting for a live connection (or its turn at the head of the queue).
  pending,

  /// Sent on the current connection; waiting for the bridge's ACK/ERROR.
  inFlight,

  /// Outlived [AppConfig.commandQueueMaxAge] before it could be delivered.
  /// Never sent automatically -- the trader decides whether it still applies.
  expired,

  /// The bridge rejected it (ERROR), or it ran out of attempts. Never retried
  /// automatically: a guard rejection must not loop.
  failed;

  /// Stored as a stable string, not [index], so adding a state never
  /// re-points a persisted one.
  static QueuedCommandState fromWire(String? raw) => switch (raw) {
        'inFlight' => inFlight,
        'expired' => expired,
        'failed' => failed,
        _ => pending,
      };
}

/// One command held by the offline queue until the bridge ACKs it.
///
/// Deliberately carries no timestamp, nonce or signature: those are produced
/// fresh by [HmacSigner.signEnvelope] on every (re)send, so a retry always
/// clears vps_bridge's freshness window and nonce cache. [msgId] is what
/// stays the same across retries -- the bridge executes a given msgId at most
/// once and replays the original ACK for a duplicate.
class QueuedCommand {
  const QueuedCommand({
    required this.msgId,
    required this.type,
    required this.payload,
    this.accountId,
    required this.createdAtMs,
    this.attempts = 0,
    this.lastAttemptAtMs,
    this.lastError,
    this.state = QueuedCommandState.pending,
  });

  final String msgId;

  /// Wire message type, e.g. 'MODIFY_SL_TP'.
  final String type;
  final Map<String, Object?> payload;
  final String? accountId;

  /// When the trader issued the command (app clock, epoch ms). Drives expiry.
  final int createdAtMs;

  /// How many times it has been put on the wire.
  final int attempts;
  final int? lastAttemptAtMs;

  /// Bridge ERROR code (or a transport reason) from the last failed attempt.
  final String? lastError;
  final QueuedCommandState state;

  bool get isActive => state == QueuedCommandState.pending || state == QueuedCommandState.inFlight;

  QueuedCommand copyWith({
    int? createdAtMs,
    int? attempts,
    int? lastAttemptAtMs,
    String? lastError,
    bool clearLastError = false,
    QueuedCommandState? state,
  }) {
    return QueuedCommand(
      msgId: msgId,
      type: type,
      payload: payload,
      accountId: accountId,
      createdAtMs: createdAtMs ?? this.createdAtMs,
      attempts: attempts ?? this.attempts,
      lastAttemptAtMs: lastAttemptAtMs ?? this.lastAttemptAtMs,
      lastError: clearLastError ? null : (lastError ?? this.lastError),
      state: state ?? this.state,
    );
  }

  Map<String, Object?> toJson() => {
        'msgId': msgId,
        'type': type,
        'payload': payload,
        if (accountId != null) 'accountId': accountId,
        'createdAtMs': createdAtMs,
        'attempts': attempts,
        if (lastAttemptAtMs != null) 'lastAttemptAtMs': lastAttemptAtMs,
        if (lastError != null) 'lastError': lastError,
        'state': state.name,
      };

  /// Null for a record that is missing a required field, so one corrupt
  /// entry drops out instead of discarding the whole queue.
  static QueuedCommand? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final msgId = raw['msgId'];
    final type = raw['type'];
    final payload = raw['payload'];
    final createdAtMs = raw['createdAtMs'];
    if (msgId is! String || type is! String || payload is! Map || createdAtMs is! int) return null;
    final accountId = raw['accountId'];
    final attempts = raw['attempts'];
    final lastAttemptAtMs = raw['lastAttemptAtMs'];
    final lastError = raw['lastError'];
    return QueuedCommand(
      msgId: msgId,
      type: type,
      payload: payload.cast<String, Object?>(),
      accountId: accountId is String ? accountId : null,
      createdAtMs: createdAtMs,
      attempts: attempts is int ? attempts : 0,
      lastAttemptAtMs: lastAttemptAtMs is int ? lastAttemptAtMs : null,
      lastError: lastError is String ? lastError : null,
      state: QueuedCommandState.fromWire(raw['state'] as String?),
    );
  }
}
