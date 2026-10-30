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
    const referencePayload = {
      'orderId': 'ord-1',
      'symbol': 'EURUSD',
      'side': 'BUY',
      'volume': 0.1,
      'stopLoss': 1.05,
    };

    test('matches vps_bridge (Node/TS) reference signature byte-for-byte', () {
      final signature = HmacSigner.computeSignature(
        secret: 'test-secret',
        type: 'EXECUTE_ORDER',
        timestamp: 1700000000000,
        nonce: 'abc123',
        payload: referencePayload,
      );

      expect(
        signature,
        'd6bc30538e3e91d8e611ed5dd68fcda21ce8ae622e01a1d59dee91f67090ea39',
      );
    });

    test('omitting broadcast signs the same as passing it false', () {
      // Both mean "not a Trade Copier broadcast". If these diverged, an app
      // build that spells the default explicitly would be rejected by the
      // bridge for no reason a trader could act on.
      expect(
        HmacSigner.computeSignature(
          secret: 'test-secret',
          type: 'EXECUTE_ORDER',
          timestamp: 1700000000000,
          nonce: 'abc123',
          payload: referencePayload,
        ),
        HmacSigner.computeSignature(
          secret: 'test-secret',
          type: 'EXECUTE_ORDER',
          timestamp: 1700000000000,
          nonce: 'abc123',
          payload: referencePayload,
          broadcast: false,
        ),
      );
    });

    test('matches the vps_bridge reference with accountId in the signature', () {
      // Routing is signed: retargeting an order at a different account must
      // invalidate it. Reference output from src/security/hmac.ts.
      expect(
        HmacSigner.computeSignature(
          secret: 'test-secret',
          type: 'EXECUTE_ORDER',
          timestamp: 1700000000000,
          nonce: 'abc123',
          payload: referencePayload,
          accountId: 'acct-7',
        ),
        'a0a108281b0f95e9571d1c3f851242d4b82f803074bb5f9fd21cd23aceb15a28',
      );
    });

    test('matches the vps_bridge reference with broadcast in the signature', () {
      // Flipping broadcast on turns one order into an order on every
      // connected terminal, so it must not be forgeable either.
      expect(
        HmacSigner.computeSignature(
          secret: 'test-secret',
          type: 'EXECUTE_ORDER',
          timestamp: 1700000000000,
          nonce: 'abc123',
          payload: referencePayload,
          broadcast: true,
        ),
        '59d96f018e5c443fa8c3a7a2e062077ca106cddee1c4a11be4979cba0ed02683',
      );
    });

    test('matches the vps_bridge reference with a msgId in the signature', () {
      // Offline command queue idempotency key. Pinned against
      // vps_bridge/test/hmac.test.ts's "with a msgId" vector.
      expect(
        HmacSigner.computeSignature(
          secret: 'test-secret',
          type: 'EXECUTE_ORDER',
          timestamp: 1700000000000,
          nonce: 'abc123',
          payload: referencePayload,
          accountId: 'acct-7',
          msgId: 'queue-msg-0001',
        ),
        'dee9011c3eaf4dbdc284cd9b7a7c92e0c71dc98601c65b20d419d3175e1ec9b4',
      );
    });

    test('an absent msgId signs exactly as the pre-msgId format', () {
      expect(
        HmacSigner.computeSignature(
          secret: 'test-secret',
          type: 'EXECUTE_ORDER',
          timestamp: 1700000000000,
          nonce: 'abc123',
          payload: referencePayload,
          accountId: 'acct-7',
        ),
        'a0a108281b0f95e9571d1c3f851242d4b82f803074bb5f9fd21cd23aceb15a28',
      );
    });

    test('changes when the routing target is tampered with', () {
      final toOneAccount = HmacSigner.computeSignature(
        secret: 's',
        type: 'EXECUTE_ORDER',
        timestamp: 1,
        nonce: 'n',
        payload: const {'ticket': 1},
        accountId: 'acct-a',
      );
      final retargeted = HmacSigner.computeSignature(
        secret: 's',
        type: 'EXECUTE_ORDER',
        timestamp: 1,
        nonce: 'n',
        payload: const {'ticket': 1},
        accountId: 'acct-b',
      );
      final fannedOut = HmacSigner.computeSignature(
        secret: 's',
        type: 'EXECUTE_ORDER',
        timestamp: 1,
        nonce: 'n',
        payload: const {'ticket': 1},
        accountId: 'acct-a',
        broadcast: true,
      );

      expect(toOneAccount, isNot(equals(retargeted)));
      expect(toOneAccount, isNot(equals(fannedOut)));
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
      expect(envelope.containsKey('msgId'), isFalse);
    });

    test('a retransmission keeps the msgId but re-signs with a fresh nonce', () {
      final signer = HmacSigner(secret: 'shared-secret');
      Map<String, Object?> sign(int ts) => signer.signEnvelope(
            type: 'MODIFY_SL_TP',
            payload: const {'ticket': 1},
            timestamp: ts,
            msgId: 'queue-msg-0001',
          );
      final first = sign(1700000000000);
      final retry = sign(1700000005000);

      expect(first['msgId'], 'queue-msg-0001');
      expect(retry['msgId'], 'queue-msg-0001');
      expect(retry['nonce'], isNot(first['nonce']));
      expect(retry['signature'], isNot(first['signature']));
      expect(
        retry['signature'],
        HmacSigner.computeSignature(
          secret: 'shared-secret',
          type: 'MODIFY_SL_TP',
          timestamp: 1700000005000,
          nonce: retry['nonce'] as String,
          payload: const {'ticket': 1},
          msgId: 'queue-msg-0001',
        ),
      );
    });
  });
}
