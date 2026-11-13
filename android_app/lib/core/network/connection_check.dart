import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../security/hmac_signer.dart';

/// "Check connection" for the Setup screen: runs the same handshake the app
/// does, but reports each step in plain words instead of one raw error.
///
/// Steps, in order. A failing step marks every later one as skipped, since
/// they cannot be tested without it.
enum ConnectionCheckStepId { address, server, certificate, token, signature, clock }

enum ConnectionCheckStatus { pending, ok, failed, skipped }

class ConnectionCheckStep {
  const ConnectionCheckStep(this.id, this.status, this.detail);

  final ConnectionCheckStepId id;
  final ConnectionCheckStatus status;
  final String detail;

  String get title => switch (id) {
        ConnectionCheckStepId.address => 'Address looks right',
        ConnectionCheckStepId.server => 'Server reached',
        ConnectionCheckStepId.certificate => 'Certificate accepted',
        ConnectionCheckStepId.token => 'Access token accepted',
        ConnectionCheckStepId.signature => 'Signature accepted',
        ConnectionCheckStepId.clock => 'Phone clock in sync',
      };
}

/// The bridge rejects a message whose timestamp is further than this from its
/// own clock (HMAC_MAX_SKEW_MS, default 3000 -- vps_bridge/src/config.ts).
const int kClockSkewLimitMs = 3000;

/// One open probe connection. Abstracted so tests need no real socket.
abstract class ProbeSession {
  Stream<String> get frames;
  void send(String data);
  Future<void> close();
}

typedef ProbeConnector = Future<ProbeSession> Function(
  Uri uri,
  Map<String, String> headers,
  bool allowInsecureCertificates,
);

/// Which step a connect-time failure belongs to, and what to tell the user.
({ConnectionCheckStepId step, String detail}) classifyConnectError(Object error) {
  final text = error.toString();
  final lower = text.toLowerCase();
  if (error is HandshakeException || lower.contains('certificate') || lower.contains('handshake')) {
    return (
      step: ConnectionCheckStepId.certificate,
      detail: 'The server answered but its certificate was not accepted. Check the certificate '
          'on the VPS is valid and has not expired.',
    );
  }
  if (lower.contains('401') || lower.contains('403')) {
    return (
      step: ConnectionCheckStepId.token,
      detail: 'The server refused the access token. Create a new one with npm run issue-token '
          'and paste it again.',
    );
  }
  if (error is TimeoutException || lower.contains('timed out') || lower.contains('timeout')) {
    return (
      step: ConnectionCheckStepId.server,
      detail: 'No answer in time. Check the address and port, and that the VPS firewall allows it.',
    );
  }
  if (error is SocketException || lower.contains('socket') || lower.contains('failed host lookup')) {
    return (
      step: ConnectionCheckStepId.server,
      detail: 'Could not reach the server. Check the address, your internet, and that the '
          'bridge is running.',
    );
  }
  return (
    step: ConnectionCheckStepId.server,
    detail: 'Could not open the connection: ${text.length > 120 ? '${text.substring(0, 120)}…' : text}',
  );
}

/// Phone clock versus the bridge's, from the timestamp on its reply.
ConnectionCheckStep clockStep(int bridgeTimestampMs, int phoneNowMs) {
  final skew = bridgeTimestampMs - phoneNowMs;
  final seconds = (skew.abs() / 1000).toStringAsFixed(1);
  if (skew.abs() <= kClockSkewLimitMs) {
    return ConnectionCheckStep(ConnectionCheckStepId.clock, ConnectionCheckStatus.ok, 'Within $seconds s of the server.');
  }
  return ConnectionCheckStep(
    ConnectionCheckStepId.clock,
    ConnectionCheckStatus.failed,
    'Your phone is $seconds s ${skew > 0 ? 'behind' : 'ahead of'} the server. Turn on automatic '
    'date and time in the phone settings, or every command will be refused.',
  );
}

List<ConnectionCheckStep> _skipFrom(List<ConnectionCheckStep> done) {
  final out = [...done];
  for (final id in ConnectionCheckStepId.values.skip(out.length)) {
    out.add(ConnectionCheckStep(id, ConnectionCheckStatus.skipped, 'Not checked.'));
  }
  return out;
}

ConnectionCheckStep _failed(ConnectionCheckStepId id, String detail) =>
    ConnectionCheckStep(id, ConnectionCheckStatus.failed, detail);

ConnectionCheckStep _ok(ConnectionCheckStepId id, String detail) =>
    ConnectionCheckStep(id, ConnectionCheckStatus.ok, detail);

/// Runs the check. Always returns all six steps, in order.
Future<List<ConnectionCheckStep>> runConnectionCheck({
  required String url,
  required String hmacSecret,
  required String authToken,
  required bool allowInsecureCertificates,
  ProbeConnector? connector,
  Duration replyTimeout = const Duration(seconds: 6),
  int Function()? nowMs,
}) async {
  final now = nowMs ?? () => DateTime.now().millisecondsSinceEpoch;
  final uri = Uri.tryParse(url.trim());
  if (uri == null || uri.scheme != 'wss' || uri.host.isEmpty) {
    return _skipFrom([_failed(ConnectionCheckStepId.address, 'Must look like wss://your-vps:8443')]);
  }
  if (hmacSecret.trim().isEmpty) {
    return _skipFrom([_failed(ConnectionCheckStepId.address, 'The shared secret is empty.')]);
  }
  final steps = [_ok(ConnectionCheckStepId.address, uri.host)];

  final ProbeSession session;
  try {
    session = await (connector ?? _defaultConnector)(
      uri,
      authToken.trim().isEmpty ? const {} : {'Authorization': 'Bearer ${authToken.trim()}'},
      allowInsecureCertificates,
    ).timeout(const Duration(seconds: 10));
  } catch (error) {
    final c = classifyConnectError(error);
    final out = <ConnectionCheckStep>[steps.first];
    // Steps before the failing one are only known-good if the failure is
    // later in the chain (reaching the host precedes the certificate, and so on).
    for (final id in ConnectionCheckStepId.values.skip(1)) {
      if (id.index < c.step.index) {
        out.add(_ok(id, 'OK'));
      } else if (id == c.step) {
        out.add(_failed(id, c.detail));
        break;
      }
    }
    return _skipFrom(out);
  }

  steps
    ..add(_ok(ConnectionCheckStepId.server, 'Connected.'))
    ..add(_ok(ConnectionCheckStepId.certificate, 'OK'))
    ..add(_ok(ConnectionCheckStepId.token, authToken.trim().isEmpty ? 'No token needed.' : 'OK'));

  try {
    final reply = Completer<Map<String, dynamic>>();
    final sub = session.frames.listen((data) {
      try {
        final decoded = jsonDecode(data);
        if (decoded is Map<String, dynamic> && !reply.isCompleted) {
          final type = decoded['type'];
          if (type == 'ACK' || type == 'ERROR') reply.complete(decoded);
        }
      } catch (_) {}
    }, onError: (_) {}, onDone: () {
      if (!reply.isCompleted) reply.completeError(StateError('closed'));
    });
    session.send(
      jsonEncode(HmacSigner(secret: hmacSecret.trim()).signEnvelope(type: 'PING', payload: const <String, Object?>{})),
    );
    final Map<String, dynamic> frame;
    try {
      frame = await reply.future.timeout(replyTimeout);
    } catch (_) {
      steps.add(_failed(
        ConnectionCheckStepId.signature,
        'The server connected but did not answer a test message. It may have closed the '
        'connection because of the secret or token.',
      ));
      await sub.cancel();
      return _skipFrom(steps);
    }
    await sub.cancel();

    if (frame['type'] == 'ERROR') {
      final code = '${frame['code']}';
      final detail = '${frame['detail'] ?? ''}';
      if (code == 'SIGNATURE_INVALID' && detail.toLowerCase().contains('timestamp')) {
        steps
          ..add(_ok(ConnectionCheckStepId.signature, 'Not reached.'))
          ..add(_failed(
            ConnectionCheckStepId.clock,
            'The server says the phone clock is too far off. Turn on automatic date and time.',
          ));
        return steps;
      }
      steps.add(_failed(
        ConnectionCheckStepId.signature,
        code == 'SIGNATURE_INVALID'
            ? 'The shared secret does not match the one on the bridge. Paste it again.'
            : 'The server refused the test message ($code).',
      ));
      return _skipFrom(steps);
    }

    steps.add(_ok(ConnectionCheckStepId.signature, 'The shared secret matches.'));
    final ts = frame['timestamp'];
    steps.add(ts is int
        ? clockStep(ts, now())
        : ConnectionCheckStep(ConnectionCheckStepId.clock, ConnectionCheckStatus.skipped, 'The server sent no time.'));
    return steps;
  } finally {
    await session.close();
  }
}

class _IoProbeSession implements ProbeSession {
  _IoProbeSession(this._socket) : frames = _socket.where((e) => e is String).cast<String>().asBroadcastStream();

  final WebSocket _socket;
  @override
  final Stream<String> frames;

  @override
  void send(String data) => _socket.add(data);

  @override
  Future<void> close() => _socket.close();
}

Future<ProbeSession> _defaultConnector(Uri uri, Map<String, String> headers, bool allowInsecure) async {
  final client = HttpClient();
  if (allowInsecure) client.badCertificateCallback = (cert, host, port) => true;
  final socket = await WebSocket.connect(uri.toString(), headers: headers, customClient: client);
  return _IoProbeSession(socket);
}
