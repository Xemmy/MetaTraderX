import 'package:android_app/core/security/canonical_json.dart';
import 'package:android_app/core/security/hmac_signer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('canonicalize', () {
    test('sorts object keys regardless of input order', () {
      const a = {'b': 1, 'a': 2, 'c': 3};
      const b = {'c': 3, 'a': 2, 'b': 1};
      expect(canonicalize(a), canonicalize(b));
      expect(canonicalize(a), '{"a":2,"b":1,"c":3}');
    });

    test('sorts nested maps and lists recursively', () {
      const value = {
        'z': [
          {'y': 1, 'x': 2},
        ],
        'a': 'first',
      };
      expect(canonicalize(value), '{"a":"first","z":[{"x":2,"y":1}]}');
    });

    test('renders a whole-number double without a trailing ".0", matching JS JSON.stringify', () {
      // Dart's jsonEncode alone would produce '{"stopLoss":150.0}' here, but
      // vps_bridge's Node canonicalize renders the same value as "150" after
      // a JSON.parse round-trip (JS has no int/double distinction). Without
      // normalizing this, an exact-price order with a round stop loss (e.g.
      // typing "150") fails signature verification -- see canonical_json.dart.
      expect(canonicalize({'stopLoss': 150.0}), '{"stopLoss":150}');
      expect(canonicalize({'volume': 1.0}), '{"volume":1}');
      // A genuine fractional value is untouched.
      expect(canonicalize({'stopLoss': 150.5}), '{"stopLoss":150.5}');
    });
  });

  group('HmacSigner.computeSignature', () {
    // This exact input set was also signed with vps_bridge's Node
    // implementation (src/security/hmac.ts + canonicalJson.ts); the
    // expected hex below is that reference output. If this test ever
    // fails, the two implementations have diverged and messages signed by
    // one side will be rejected by the other.
    test('matches vps_bridge (Node/TS) reference signature byte-for-byte', () {
      final signature = HmacSigner.computeSignature(
        secret: 'test-secret',
        type: 'EXECUTE_ORDER',
        timestamp: 1700000000000,
        nonce: 'abc123',
        payload: const {
          'orderId': 'ord-1',
          'symbol': 'EURUSD',
          'side': 'BUY',
          'volume': 0.1,
          'stopLoss': 1.05,
        },
      );

      expect(
        signature,
        'f563f2f97bda634f609a593caa1a2817a1379603479e518453e77ca1f071ae21',
      );
    });

    test('is order-independent (payload key order does not affect the signature)', () {
      final sigA = HmacSigner.computeSignature(
        secret: 's',
        type: 'ACCOUNT_INFO',
        timestamp: 1,
        nonce: 'n',
        payload: const {'a': 1, 'b': 2},
      );
      final sigB = HmacSigner.computeSignature(
        secret: 's',
        type: 'ACCOUNT_INFO',
        timestamp: 1,
        nonce: 'n',
        payload: const {'b': 2, 'a': 1},
      );
      expect(sigA, sigB);
    });

    test('changes when the payload is tampered with', () {
      final original = HmacSigner.computeSignature(
        secret: 's',
        type: 'TRADE_UPDATE',
        timestamp: 1,
        nonce: 'n',
        payload: const {'ticket': 1},
      );
      final tampered = HmacSigner.computeSignature(
        secret: 's',
        type: 'TRADE_UPDATE',
        timestamp: 1,
        nonce: 'n',
        payload: const {'ticket': 2},
      );
      expect(original, isNot(equals(tampered)));
    });
  });

  group('HmacSigner.signEnvelope', () {
    test('produces a self-consistent, verifiable envelope', () {
      final signer = HmacSigner(secret: 'shared-secret');
      final envelope = signer.signEnvelope(
        type: 'EXECUTE_ORDER',
        payload: const {'orderId': 'ord-9', 'stopLoss': 1.1},
        timestamp: 1700000000000,
      );

      expect(envelope['type'], 'EXECUTE_ORDER');
      expect(envelope['timestamp'], 1700000000000);
      expect((envelope['nonce'] as String).length, 32); // 16 bytes, hex-encoded
      expect(
        envelope['signature'],
        HmacSigner.computeSignature(
          secret: 'shared-secret',
          type: 'EXECUTE_ORDER',
          timestamp: 1700000000000,
          nonce: envelope['nonce'] as String,
          payload: const {'orderId': 'ord-9', 'stopLoss': 1.1},
        ),
      );
    });
  });
}
