import 'message_type.dart';

/// Everything vps_bridge can send down the WSS connection: an ACK/ERROR
/// reply to a message we sent, or an unsolicited broadcast
/// (ACCOUNT_INFO / TRADE_UPDATE) relayed from the EA.
sealed class BridgeInboundMessage {
  const BridgeInboundMessage();

  factory BridgeInboundMessage.fromJson(Map<String, dynamic> json) {
    switch (json['type']) {
      case 'ACK':
        return AckMessage(
          ackType: json['ackType'] as String?,
          orderId: json['orderId'] as String?,
          accountId: json['accountId'] as String?,
          msgId: json['msgId'] as String?,
          duplicate: json['duplicate'] == true,
          timestamp: json['timestamp'] as int,
        );
      case 'ERROR':
        return BridgeErrorMessage(
          code: json['code'] as String? ?? 'UNKNOWN',
          detail: json['detail'] as String?,
          orderId: json['orderId'] as String?,
          accountId: json['accountId'] as String?,
          msgId: json['msgId'] as String?,
          timestamp: json['timestamp'] as int,
        );
      default:
        final type = MessageType.fromWireValue(json['type'] as String?);
        if (type != null && json['payload'] is Map) {
          return BridgeBroadcastMessage(
            type: type,
            payload: (json['payload'] as Map).cast<String, dynamic>(),
            timestamp: json['timestamp'] as int? ?? 0,
            accountId: json['accountId'] as String?,
          );
        }
        return UnknownBridgeMessage(raw: json);
    }
  }
}

class AckMessage extends BridgeInboundMessage {
  const AckMessage({
    required this.ackType,
    this.orderId,
    this.accountId,
    this.msgId,
    this.duplicate = false,
    required this.timestamp,
  });

  final String? ackType;

  /// The acknowledged command's own deployId/orderId and routing target, as
  /// echoed by vps_bridge 1.2+. They are what tie one copy-trade leg's ACK
  /// to its account. Null from an older bridge, or for a command that has no
  /// id of its own.
  final String? orderId;
  final String? accountId;

  /// The acknowledged envelope's `msgId` (vps_bridge 1.29+), which is how
  /// the offline command queue matches an ACK to its queued item. Null
  /// from an older bridge, or for an asynchronous reply.
  final String? msgId;

  /// True when the bridge had already executed this msgId and is replaying
  /// the original ACK instead of executing again (a retransmission after a
  /// lost ACK). Still means "accepted" -- just not a second time.
  final bool duplicate;
  final int timestamp;
}

class BridgeErrorMessage extends BridgeInboundMessage {
  const BridgeErrorMessage({
    required this.code,
    this.detail,
    this.orderId,
    this.accountId,
    this.msgId,
    required this.timestamp,
  });

  final String code;
  final String? detail;

  /// The deployId/orderId of the command this rejection refers to, when the
  /// bridge tagged it. Without it a client can only guess "the last thing I
  /// sent", which races with multiple commands in flight -- so the Trade
  /// Anyway retry needs this to resubmit the right payload. Null against an
  /// older bridge that doesn't tag errors yet.
  final String? orderId;

  /// The account the rejected command was routed to (vps_bridge 1.2+), so a
  /// rejection of one copy-trade leg is filed under that account rather than
  /// whichever one happens to be selected.
  final String? accountId;

  /// The rejected envelope's `msgId` (vps_bridge 1.29+), see [AckMessage.msgId].
  final String? msgId;
  final int timestamp;
}

class BridgeBroadcastMessage extends BridgeInboundMessage {
  const BridgeBroadcastMessage({required this.type, required this.payload, required this.timestamp, this.accountId});

  final MessageType type;
  final Map<String, dynamic> payload;
  final int timestamp;

  /// Which MT5 terminal this broadcast originated from (vps_bridge tags
  /// every relayed broadcast with the sending terminal's account_id). Null
  /// only for messages relayed by an older bridge build.
  final String? accountId;
}

class UnknownBridgeMessage extends BridgeInboundMessage {
  const UnknownBridgeMessage({required this.raw});

  final Map<String, dynamic> raw;
}
