/// Runtime configuration. Values are injected at build/run time via
/// `--dart-define` (e.g. `flutter run --dart-define=WSS_URL=wss://vps:8443
/// --dart-define=HMAC_SECRET=...`) so no secrets are ever hardcoded or
/// committed to source control.
class AppConfig {
  const AppConfig._();

  static const String wssUrl = String.fromEnvironment(
    'WSS_URL',
    defaultValue: 'wss://127.0.0.1:8443',
  );

  /// Shared HMAC secret used to sign outgoing envelopes. Must be supplied
  /// via --dart-define (or, before shipping, provisioned into secure
  /// storage via a pairing flow). Never hardcode a real secret here.
  static const String hmacSecret = String.fromEnvironment('HMAC_SECRET');

  /// JWT bearer token presented on the WSS connection handshake (Phase 8),
  /// on top of -- not instead of -- HMAC signing every payload above.
  /// Minted on the bridge via `npm run issue-token`; same provisioning
  /// story as [hmacSecret]: --dart-define for dev, secure storage
  /// thereafter. Never hardcode a real token here.
  static const String authToken = String.fromEnvironment('AUTH_TOKEN');

  /// Only for local development against a self-signed bridge certificate.
  /// Must never be true in a release build.
  static const bool allowInsecureCertificates = bool.fromEnvironment(
    'ALLOW_INSECURE_CERTIFICATES',
  );

  /// Matches vps_bridge's HEARTBEAT_INTERVAL_MS default; the client pings
  /// on the same cadence so a dead connection is detected in both directions.
  static const Duration heartbeatInterval = Duration(seconds: 3);

  /// Real-Time Telemetry Fix: cadence for [WebSocketService]'s app-level
  /// PING envelope. Distinct from [heartbeatInterval] above, which is a
  /// transport-level ws ping/pong invisible to application code -- this one
  /// is a signed PING the bridge ACKs, so the existing ACK-timestamp
  /// latency tracking (see WebSocketService._trackLatency) keeps producing
  /// a fresh "ms" reading even while the trader isn't actively submitting
  /// orders, instead of freezing at "--".
  static const Duration appPingInterval = Duration(seconds: 2);

  static const Duration initialReconnectDelay = Duration(seconds: 1);
  static const Duration maxReconnectDelay = Duration(seconds: 15);

  /// Sentry DSN for crash/error reporting (Phase 7). Not a private secret in
  /// the same sense as [hmacSecret] -- a DSN only lets a client *submit*
  /// events, not read a project's data -- but it's still project-specific
  /// and build-environment-specific, so it's supplied the same way: via
  /// --dart-define, never hardcoded. Empty disables Sentry entirely
  /// (main.dart skips SentryFlutter.init).
  static const String sentryDsn = String.fromEnvironment('SENTRY_DSN');

  static const String sentryEnvironment = String.fromEnvironment(
    'SENTRY_ENVIRONMENT',
    defaultValue: 'development',
  );
}
