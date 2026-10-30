import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'canonical_json.dart';
import 'nonce_generator.dart';

/// Signs outgoing messages the same way `vps_bridge` verifies them:
/// hex(HMAC-SHA256(secret,
/// "type.timestamp.nonce.accountId.broadcast.canonicalPayload")), with
/// "msgId." spliced in before the payload when the envelope carries one.
///
/// Must stay byte-for-byte in step with
/// `vps_bridge/src/security/hmac.ts`'s computeSignature, including the
/// rendering of the routing segment below.
class HmacSigner {
  HmacSigner({required this.secret, NonceGenerator? nonceGenerator})
      : _nonceGenerator = nonceGenerator ?? NonceGenerator();

  final String secret;
  final NonceGenerator _nonceGenerator;

  /// Renders the routing fields for the signed message. Mirrors
  /// `routingSegment` in vps_bridge/src/security/hmac.ts: an absent
  /// `accountId` becomes an empty slot (so it can never collide with a real
  /// one), and `broadcast` normalizes to '1'/'0' so omitting it and sending
  /// `false` sign identically.
  static String _routingSegment(String? accountId, bool broadcast) {
    return '${accountId ?? ''}.${broadcast ? '1' : '0'}';
  }

  static String computeSignature({
    required String secret,
    required String type,
    required int timestamp,
    required String nonce,
    required Object? payload,
    String? accountId,
    bool broadcast = false,
    String? msgId,
  }) {
    final canonicalPayload = canonicalize(payload);
    final routing = _routingSegment(accountId, broadcast);
    // Mirrors computeSignature's idSegment in vps_bridge/src/security/hmac.ts:
    // only present when there is a msgId, so an envelope without one signs
    // exactly as before.
    final idSegment = msgId == null ? '' : '$msgId.';
    final message = '$type.$timestamp.$nonce.$routing.$idSegment$canonicalPayload';
    final digest = Hmac(sha256, utf8.encode(secret)).convert(utf8.encode(message));
    return digest.toString();
  }

  /// Builds a fully-signed envelope ready to send over the WSS connection.
  ///
  /// `accountId`/`broadcast` are multi-account routing fields read by
  /// vps_bridge's relay (src/relay.ts), and they are **inside** the signed
  /// message. They decide which real-money account an order lands on, and
  /// whether one order becomes an order on every connected terminal -- so
  /// leaving them unsigned would let anyone able to alter a frame in flight
  /// retarget or fan out an order without invalidating its signature.
  ///
  /// `msgId` is the offline queue's idempotency key: the same on every
  /// retransmission of one command, while the timestamp, nonce and signature
  /// are fresh on every call. It is signed too, since vps_bridge answers a
  /// seen msgId with the original ACK instead of executing.
  Map<String, Object?> signEnvelope({
    required String type,
    required Object? payload,
    int? timestamp,
    String? accountId,
    bool broadcast = false,
    String? msgId,
  }) {
    final ts = timestamp ?? DateTime.now().millisecondsSinceEpoch;
    final nonce = _nonceGenerator.generate();
    final signature = computeSignature(
      secret: secret,
      type: type,
      timestamp: ts,
      nonce: nonce,
      payload: payload,
      accountId: accountId,
      broadcast: broadcast,
      msgId: msgId,
    );
    return {
      'type': type,
      'timestamp': ts,
      'nonce': nonce,
      'signature': signature,
      'payload': payload,
      if (accountId != null) 'accountId': accountId,
      if (broadcast) 'broadcast': true,
      if (msgId != null) 'msgId': msgId,
    };
  }
}
