import 'dart:math';

/// Generates cryptographically random hex nonces for signed envelopes.
/// Must stay within the envelope schema bounds enforced by vps_bridge
/// (8-128 chars) — 16 bytes -> 32 hex chars comfortably satisfies that.
class NonceGenerator {
  NonceGenerator({Random? random}) : _random = random ?? Random.secure();

  final Random _random;

  String generate({int byteLength = 16}) {
    final bytes = List<int>.generate(byteLength, (_) => _random.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  /// Idempotency key for the offline command queue: one per logical command,
  /// reused across every retransmission (unlike [generate], which is fresh
  /// per signed message). Hex only, so it satisfies vps_bridge's envelope
  /// `msgId` pattern (`[A-Za-z0-9_-]{8,64}`).
  String generateMsgId() => generate();
}
