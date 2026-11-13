import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:android_app/core/network/connection_check.dart';

class _FakeSession implements ProbeSession {
  _FakeSession(this.onSend);
  final void Function(String data, StreamController<String> out) onSend;
  final _out = StreamController<String>.broadcast();
  @override
  Stream<String> get frames => _out.stream;
  @override
  void send(String data) => onSend(data, _out);
  @override
  Future<void> close() async => _out.close();
}

Future<List<ConnectionCheckStep>> _run(ProbeConnector connector, {String url = 'wss://h:8443', String secret = 's', int? now}) =>
    runConnectionCheck(
      url: url,
      hmacSecret: secret,
      authToken: '',
      allowInsecureCertificates: false,
      connector: connector,
      replyTimeout: const Duration(milliseconds: 200),
      nowMs: () => now ?? 1000000,
    );

Map<ConnectionCheckStepId, ConnectionCheckStatus> _m(List<ConnectionCheckStep> s) => {for (final x in s) x.id: x.status};

void main() {
  test('bad address fails step 1 and skips the rest', () async {
    final steps = await _run((_, __, ___) async => throw StateError('no'), url: 'http://x');
    expect(steps.length, 6);
    expect(steps.first.status, ConnectionCheckStatus.failed);
    expect(steps.skip(1).every((s) => s.status == ConnectionCheckStatus.skipped), isTrue);
  });

  test('unreachable host fails at server', () async {
    final steps = await _run((_, __, ___) async => throw const SocketException('Failed host lookup'));
    final m = _m(steps);
    expect(m[ConnectionCheckStepId.server], ConnectionCheckStatus.failed);
    expect(m[ConnectionCheckStepId.certificate], ConnectionCheckStatus.skipped);
  });

  test('certificate problem fails at certificate with server marked ok', () async {
    final steps = await _run((_, __, ___) async => throw const HandshakeException('CERTIFICATE_VERIFY_FAILED'));
    final m = _m(steps);
    expect(m[ConnectionCheckStepId.server], ConnectionCheckStatus.ok);
    expect(m[ConnectionCheckStepId.certificate], ConnectionCheckStatus.failed);
  });

  test('401 fails at token', () async {
    final steps = await _run((_, __, ___) async => throw const WebSocketException('was not upgraded to websocket, HTTP status code: 401'));
    expect(_m(steps)[ConnectionCheckStepId.token], ConnectionCheckStatus.failed);
    expect(_m(steps)[ConnectionCheckStepId.certificate], ConnectionCheckStatus.ok);
  });

  test('ACK with matching clock passes everything', () async {
    final steps = await _run((_, __, ___) async => _FakeSession((data, out) {
          expect(jsonDecode(data)['type'], 'PING');
          out.add(jsonEncode({'type': 'ACK', 'timestamp': 1001000}));
        }));
    expect(steps.every((s) => s.status == ConnectionCheckStatus.ok), isTrue);
  });

  test('ACK with a far clock fails the clock step only', () async {
    final steps = await _run(
      (_, __, ___) async => _FakeSession((d, out) => out.add(jsonEncode({'type': 'ACK', 'timestamp': 1000000 + 60000}))),
    );
    final m = _m(steps);
    expect(m[ConnectionCheckStepId.signature], ConnectionCheckStatus.ok);
    expect(m[ConnectionCheckStepId.clock], ConnectionCheckStatus.failed);
  });

  test('SIGNATURE_INVALID fails the signature step', () async {
    final steps = await _run((_, __, ___) async => _FakeSession((d, out) =>
        out.add(jsonEncode({'type': 'ERROR', 'code': 'SIGNATURE_INVALID', 'detail': 'The message\'s signature did not verify'}))));
    expect(_m(steps)[ConnectionCheckStepId.signature], ConnectionCheckStatus.failed);
    expect(_m(steps)[ConnectionCheckStepId.clock], ConnectionCheckStatus.skipped);
  });

  test('SIGNATURE_INVALID about the timestamp fails the clock step', () async {
    final steps = await _run((_, __, ___) async => _FakeSession((d, out) => out.add(jsonEncode(
        {'type': 'ERROR', 'code': 'SIGNATURE_INVALID', 'detail': "The message's timestamp is too far from the server's clock"}))));
    expect(_m(steps)[ConnectionCheckStepId.clock], ConnectionCheckStatus.failed);
  });

  test('no reply fails the signature step', () async {
    final steps = await _run((_, __, ___) async => _FakeSession((d, out) {}));
    expect(_m(steps)[ConnectionCheckStepId.signature], ConnectionCheckStatus.failed);
  });
}
