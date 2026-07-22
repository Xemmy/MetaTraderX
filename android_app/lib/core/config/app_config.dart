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

  /// Only for local development against a self-signed bridge certificate.
  /// Must never be true in a release build.
  static const bool allowInsecureCertificates = bool.fromEnvironment(
    'ALLOW_INSECURE_CERTIFICATES',
  );

  /// Matches vps_bridge's HEARTBEAT_INTERVAL_MS default; the client pings
  /// on the same cadence so a dead connection is detected in both directions.
  static const Duration heartbeatInterval = Duration(seconds: 3);

  static const Duration initialReconnectDelay = Duration(seconds: 1);
  static const Duration maxReconnectDelay = Duration(seconds: 15);
}
