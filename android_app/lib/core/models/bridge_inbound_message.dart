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
          timestamp: json['timestamp'] as int,
        );
      case 'ERROR':
        return BridgeErrorMessage(
          code: json['code'] as String? ?? 'UNKNOWN',
          detail: json['detail'] as String?,
          orderId: json['orderId'] as String?,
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
  const AckMessage({required this.ackType, required this.timestamp});

  final String? ackType;
  final int timestamp;
}

class BridgeErrorMessage extends BridgeInboundMessage {
  const BridgeErrorMessage({required this.code, this.detail, this.orderId, required this.timestamp});

  final String code;
  final String? detail;

  /// The deployId/orderId of the command this rejection refers to, when the
  /// bridge tagged it. Without it a client can only guess "the last thing I
  /// sent", which races with multiple commands in flight -- so the Trade
  /// Anyway retry needs this to resubmit the right payload. Null against an
  /// older bridge that doesn't tag errors yet.
  final String? orderId;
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
