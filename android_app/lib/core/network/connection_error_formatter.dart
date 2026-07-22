const int _maxErrorLength = 200;

/// Turns a raw connection exception (SocketException, HandshakeException,
/// WebSocketException, TimeoutException, ...) into a short, user-facing
/// string. Kept as a pure function so it's unit-testable independent of
/// WebSocketService's actual socket I/O.
String formatConnectionError(Object error) {
  final text = error.toString();
  if (text.length <= _maxErrorLength) return text;
  return '${text.substring(0, _maxErrorLength)}…';
}

/// Describes a clean-but-unexpected close (no exception thrown, e.g. the
/// server closed the connection or a missed heartbeat pong triggered
/// dart:io to close it). Returns null when there's nothing meaningful to
/// report (no close code available).
String? describeCloseEvent(int? code, String? reason) {
  if (code == null) return null;
  final hasReason = reason != null && reason.isNotEmpty;
  return 'Connection closed (code $code${hasReason ? ': $reason' : ''})';
}
