import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';

/// Real-socket tests: the other WebSocketService users in test/ use fakes, so
/// the reconnect callbacks were never exercised.
void main() {
  late HttpServer server;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      socket.listen((_) {});
    });
  });

  tearDown(() async {
    await server.close(force: true);
  });

  WebSocketService makeService() => WebSocketService(
        url: 'ws://127.0.0.1:${server.port}',
        hmacSecret: 'test-secret',
        authToken: '',
      );

  Future<void> waitFor(bool Function() condition) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) fail('condition not met in 5s');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  test('overlapping reconnectAfterResume calls settle on one connected socket', () async {
    final service = makeService()..connect();
    await waitFor(() => service.status == WebSocketConnectionStatus.connected);

    // Resume twice back to back: the first attempt's callbacks are now stale.
    service.reconnectAfterResume();
    service.reconnectAfterResume();

    await waitFor(() => service.status == WebSocketConnectionStatus.connected);
    // Let any stale onDone/ready callbacks from the abandoned sockets fire.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(service.status, WebSocketConnectionStatus.connected);
    service.dispose();
  });

  test('a failed connect reports the failure once', () async {
    final port = server.port;
    await server.close(force: true);
    final statuses = <WebSocketConnectionStatus>[];
    final service = WebSocketService(
      url: 'ws://127.0.0.1:$port',
      hmacSecret: 'test-secret',
      authToken: '',
    );
    final sub = service.statusStream.listen(statuses.add);
    service.connect();
    await waitFor(() => statuses.contains(WebSocketConnectionStatus.reconnecting));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(statuses.where((s) => s == WebSocketConnectionStatus.reconnecting).length, 1);
    await sub.cancel();
    service.dispose();
    // tearDown closes the already-closed server; rebind so it stays valid.
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  });

  test('a callback landing after dispose does not throw', () async {
    final port = server.port;
    await server.close(force: true);
    final service = WebSocketService(
      url: 'ws://127.0.0.1:$port',
      hmacSecret: 'test-secret',
      authToken: '',
    )..connect();
    service.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  });

  test('suspendForBackground closes the socket and does not reconnect on its own', () async {
    final service = makeService()..connect();
    await waitFor(() => service.status == WebSocketConnectionStatus.connected);

    service.suspendForBackground();
    expect(service.status, WebSocketConnectionStatus.disconnected);
    // Longer than AppConfig.initialReconnectDelay: no backoff retry may fire.
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(service.status, WebSocketConnectionStatus.disconnected);
    service.dispose();
  });

  test('reconnectAfterResume reopens a background-suspended socket', () async {
    final service = makeService()..connect();
    await waitFor(() => service.status == WebSocketConnectionStatus.connected);

    service.suspendForBackground();
    service.reconnectAfterResume();
    await waitFor(() => service.status == WebSocketConnectionStatus.connected);
    service.dispose();
  });

  test('a manual disconnect survives a background suspend and resume', () async {
    final service = makeService()..connect();
    await waitFor(() => service.status == WebSocketConnectionStatus.connected);

    service.disconnect();
    service.suspendForBackground();
    service.reconnectAfterResume();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(service.status, WebSocketConnectionStatus.disconnected);
    service.dispose();
  });
}
