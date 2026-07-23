import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'canonical_json.dart';
import 'nonce_generator.dart';

/// Signs outgoing messages the same way `vps_bridge` verifies them:
/// hex(HMAC-SHA256(secret, "type.timestamp.nonce.canonicalPayload")).
class HmacSigner {
  HmacSigner({required this.secret, NonceGenerator? nonceGenerator})
      : _nonceGenerator = nonceGenerator ?? NonceGenerator();

  final String secret;
  final NonceGenerator _nonceGenerator;

  static String computeSignature({
    required String secret,
    required String type,
    required int timestamp,
    required String nonce,
    required Object? payload,
  }) {
    final canonicalPayload = canonicalize(payload);
    final message = '$type.$timestamp.$nonce.$canonicalPayload';
    final digest = Hmac(sha256, utf8.encode(secret)).convert(utf8.encode(message));
    return digest.toString();
  }

  /// Builds a fully-signed envelope ready to send over the WSS connection.
  /// `accountId`/`broadcast` are multi-account routing metadata read by
  /// vps_bridge's relay (src/relay.ts) -- they sit outside the signed
  /// message (`type.timestamp.nonce.canonicalPayload`) the same way nonce
  /// itself does, since they're routing instructions, not trade data.
  Map<String, Object?> signEnvelope({
    required String type,
    required Object? payload,
    int? timestamp,
    String? accountId,
    bool broadcast = false,
  }) {
    final ts = timestamp ?? DateTime.now().millisecondsSinceEpoch;
    final nonce = _nonceGenerator.generate();
    final signature = computeSignature(
      secret: secret,
      type: type,
      timestamp: ts,
      nonce: nonce,
      payload: payload,
    );
    return {
      'type': type,
      'timestamp': ts,
      'nonce': nonce,
      'signature': signature,
      'payload': payload,
      if (accountId != null) 'accountId': accountId,
      if (broadcast) 'broadcast': true,
    };
  }
}
