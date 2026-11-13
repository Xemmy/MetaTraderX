import 'dart:convert';

import 'package:android_app/core/settings/connection_string.dart';
import 'package:flutter_test/flutter_test.dart';

String _make(Map<String, Object?> body) =>
    'mtx1:${base64Url.encode(utf8.encode(jsonEncode(body))).replaceAll('=', '')}';

void main() {
  test('decodes url, secret and token', () {
    final parts = parseConnectionString(_make({'u': 'wss://vps.example:8443', 'k': 'abc', 't': 'a.b.c'}));
    expect(parts, isNotNull);
    expect(parts!.url, 'wss://vps.example:8443');
    expect(parts.hmacSecret, 'abc');
    expect(parts.token, 'a.b.c');
  });

  test('token is optional and whitespace around the string is ignored', () {
    final parts = parseConnectionString('  ${_make({'u': 'wss://x.io', 'k': 'k'})}\n');
    expect(parts!.token, isNull);
  });

  test('rejects wrong prefix, bad encoding and missing fields', () {
    expect(parseConnectionString('hello'), isNull);
    expect(parseConnectionString('mtx1:!!!not-base64!!!'), isNull);
    expect(parseConnectionString(_make({'u': 'wss://x.io'})), isNull);
    expect(parseConnectionString(_make({'k': 'k'})), isNull);
    expect(parseConnectionString(_make({'u': 'https://x.io', 'k': 'k'})), isNull);
    expect(parseConnectionString(''), isNull);
  });

  test('decodes what the bridge encoder produces (base64url, no padding)', () {
    // {"u":"wss://vps.example:8443","k":"abc","t":"a.b.c"}
    const bridgeOutput =
        'mtx1:eyJ1Ijoid3NzOi8vdnBzLmV4YW1wbGU6ODQ0MyIsImsiOiJhYmMiLCJ0IjoiYS5iLmMifQ';
    final parts = parseConnectionString(bridgeOutput);
    expect(parts?.url, 'wss://vps.example:8443');
    expect(parts?.token, 'a.b.c');
  });

  test('pairingFromBarcodes picks the first valid pairing code and ignores the rest', () {
    final good = _make({'u': 'wss://x.io', 'k': 'k'});
    expect(pairingFromBarcodes([null, 'https://example.com', good]), good);
    expect(pairingFromBarcodes(['https://example.com', null]), isNull);
    expect(pairingFromBarcodes(const []), isNull);
  });
}
