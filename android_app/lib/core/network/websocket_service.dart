import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../config/app_config.dart';
import '../models/bridge_inbound_message.dart';
import '../security/hmac_signer.dart';
import 'connection_error_formatter.dart';
import 'connection_status.dart';

/// Owns the WSS connection to vps_bridge: connects, signs every outgoing
/// message with HMAC-SHA256, keeps a bidirectional ping/pong heartbeat, and
/// auto-reconnects with exponential backoff on drop.
class WebSocketService {
  WebSocketService({
    String? url,
    String? hmacSecret,
    bool? allowInsecureCertificates,
    HmacSigner? signer,
  })  : _url = url ?? AppConfig.wssUrl,
        _allowInsecureCertificates = allowInsecureCertificates ?? AppConfig.allowInsecureCertificates,
        _signer = signer ?? HmacSigner(secret: hmacSecret ?? AppConfig.hmacSecret);

  final String _url;
  final bool _allowInsecureCertificates;
  final HmacSigner _signer;

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _subscription;
  Timer? _reconnectTimer;
  Duration _reconnectDelay = AppConfig.initialReconnectDelay;
  bool _manuallyClosed = true;

  final _statusController = StreamController<WebSocketConnectionStatus>.broadcast();
  final _errorController = StreamController<String?>.broadcast();
  final _messageController = StreamController<BridgeInboundMessage>.broadcast();

  WebSocketConnectionStatus _status = WebSocketConnectionStatus.disconnected;
  String? _lastError;

  WebSocketConnectionStatus get status => _status;
  String? get lastError => _lastError;
  Stream<WebSocketConnectionStatus> get statusStream => _statusController.stream;

  /// The most recent connection failure, formatted for display. Sticky
  /// across reconnect attempts (not cleared just because a new attempt
  /// started) so the UI keeps showing "why it failed last time" while it
  /// retries; cleared only once a connection actually succeeds.
  Stream<String?> get errorStream => _errorController.stream;
  Stream<BridgeInboundMessage> get messages => _messageController.stream;

  void connect() {
    _manuallyClosed = false;
    _reconnectDelay = AppConfig.initialReconnectDelay;
    _openConnection();
  }

  void disconnect() {
    _manuallyClosed = true;
    _reconnectTimer?.cancel();
    _subscription?.cancel();
    _channel?.sink.close();
    _channel = null;
    _setStatus(WebSocketConnectionStatus.disconnected);
  }

  void dispose() {
    disconnect();
    _statusController.close();
    _errorController.close();
    _messageController.close();
  }

  /// Signs and sends an EXECUTE_ORDER envelope. Returns false without
  /// sending if there is no live connection.
  bool sendExecuteOrder(Map<String, Object?> payloadJson) {
    return _sendSigned('EXECUTE_ORDER', payloadJson);
  }

  /// Signs and sends a CLOSE_POSITION envelope (manual force-close).
  bool sendClosePosition(Map<String, Object?> payloadJson) {
    return _sendSigned('CLOSE_POSITION', payloadJson);
  }

  /// Signs and sends a SET_GLOBAL_BREAKEVEN envelope.
  bool sendSetGlobalBreakeven(Map<String, Object?> payloadJson) {
    return _sendSigned('SET_GLOBAL_BREAKEVEN', payloadJson);
  }

  /// Signs and sends a DEPLOY_STRATEGY_X envelope (Strategy X grid deploy).
  bool sendDeployStrategyX(Map<String, Object?> payloadJson) {
    return _sendSigned('DEPLOY_STRATEGY_X', payloadJson);
  }

  /// Signs and sends a CANCEL_PENDINGS envelope (no fields).
  bool sendCancelPendings() => _sendSigned('CANCEL_PENDINGS', const <String, Object?>{});

  /// Signs and sends a CLOSE_ALL envelope (no fields).
  bool sendCloseAll() => _sendSigned('CLOSE_ALL', const <String, Object?>{});

  /// Signs and sends a NUKE_ALL envelope (no fields).
  bool sendNukeAll() => _sendSigned('NUKE_ALL', const <String, Object?>{});

  /// Signs and sends a SET_BASKET_TARGET envelope.
  bool sendSetBasketTarget(Map<String, Object?> payloadJson) {
    return _sendSigned('SET_BASKET_TARGET', payloadJson);
  }

  /// Signs and sends a SET_BASKET_EQUITY_TRAIL envelope.
  bool sendSetBasketEquityTrail(Map<String, Object?> payloadJson) {
    return _sendSigned('SET_BASKET_EQUITY_TRAIL', payloadJson);
  }

  /// Signs and sends a SCALE_OUT envelope.
  bool sendScaleOut(Map<String, Object?> payloadJson) {
    return _sendSigned('SCALE_OUT', payloadJson);
  }

  /// Signs and sends a SET_TIME_EXIT_RULE envelope.
  bool sendSetTimeExitRule(Map<String, Object?> payloadJson) {
    return _sendSigned('SET_TIME_EXIT_RULE', payloadJson);
  }

  bool _sendSigned(String type, Object? payload) {
    final channel = _channel;
    if (channel == null || _status != WebSocketConnectionStatus.connected) {
      return false;
    }
    final envelope = _signer.signEnvelope(type: type, payload: payload);
    channel.sink.add(jsonEncode(envelope));
    return true;
  }

  void _openConnection() {
    _setStatus(
      _status == WebSocketConnectionStatus.disconnected || _status == WebSocketConnectionStatus.connecting
          ? WebSocketConnectionStatus.connecting
          : WebSocketConnectionStatus.reconnecting,
    );

    final client = HttpClient();
    if (_allowInsecureCertificates) {
      client.badCertificateCallback = (cert, host, port) => true;
    }

    final channel = IOWebSocketChannel.connect(
      Uri.parse(_url),
      pingInterval: AppConfig.heartbeatInterval,
      connectTimeout: const Duration(seconds: 10),
      customClient: client,
    );
    _channel = channel;
    _subscription = channel.stream.listen(
      _handleData,
      onDone: () => _handleDisconnect(describeCloseEvent(channel.closeCode, channel.closeReason)),
      onError: (Object error) => _handleDisconnect(formatConnectionError(error)),
      cancelOnError: true,
    );

    channel.ready.then((_) {
      if (_manuallyClosed) return;
      _reconnectDelay = AppConfig.initialReconnectDelay;
      _setStatus(WebSocketConnectionStatus.connected);
    }).catchError((Object error) {
      _handleDisconnect(formatConnectionError(error));
    });
  }

  void _handleData(dynamic data) {
    if (data is! String) return;
    try {
      final decoded = jsonDecode(data);
      if (decoded is Map<String, dynamic>) {
        _messageController.add(BridgeInboundMessage.fromJson(decoded));
      }
    } catch (_) {
      // Malformed frame from the bridge; ignore rather than crash the app.
    }
  }

  void _handleDisconnect([String? error]) {
    _subscription?.cancel();
    _channel = null;
    if (_manuallyClosed) {
      _setStatus(WebSocketConnectionStatus.disconnected);
      return;
    }
    _setStatus(WebSocketConnectionStatus.reconnecting, error: error);
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(_reconnectDelay, () {
      if (_manuallyClosed) return;
      _openConnection();
    });
    final nextDelayMs = _reconnectDelay.inMilliseconds * 2;
    _reconnectDelay = Duration(
      milliseconds: nextDelayMs.clamp(0, AppConfig.maxReconnectDelay.inMilliseconds),
    );
  }

  void _setStatus(WebSocketConnectionStatus status, {String? error}) {
    _status = status;
    _statusController.add(status);
    if (status == WebSocketConnectionStatus.connected) {
      _lastError = null;
      _errorController.add(null);
    } else if (error != null) {
      _lastError = error;
      _errorController.add(error);
    }
  }
}
