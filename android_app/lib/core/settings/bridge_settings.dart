/// The user-provided connection details for vps_bridge, entered once via
/// the setup screen and persisted in secure on-device storage.
class BridgeSettings {
  const BridgeSettings({
    required this.wssUrl,
    required this.hmacSecret,
    required this.allowInsecureCertificates,
    this.authToken = '',
    this.backgroundKeepAliveMinutes = defaultBackgroundKeepAliveMinutes,
  });

  static const int defaultBackgroundKeepAliveMinutes = 10;

  /// Presets offered on the setup screen. 0 means "off" -- the connection
  /// may drop as soon as Android backgrounds the app, same as before this
  /// feature existed.
  static const List<int> backgroundKeepAlivePresets = [0, 5, 10, 15, 30, 60];

  final String wssUrl;
  final String hmacSecret;
  final bool allowInsecureCertificates;

  /// JWT bearer token sent as `Authorization: Bearer <token>` on the WSS
  /// handshake (Phase 8). Empty means "no token configured" -- the header
  /// is simply omitted, which a bridge with JWT_SECRET set will reject at
  /// the handshake (see vps_bridge/README.md).
  final String authToken;

  /// How long (in minutes) to keep the bridge connection alive via an
  /// Android foreground service after the app is backgrounded. 0 disables
  /// the feature entirely.
  final int backgroundKeepAliveMinutes;

  BridgeSettings copyWith({
    String? wssUrl,
    String? hmacSecret,
    bool? allowInsecureCertificates,
    String? authToken,
    int? backgroundKeepAliveMinutes,
  }) {
    return BridgeSettings(
      wssUrl: wssUrl ?? this.wssUrl,
      hmacSecret: hmacSecret ?? this.hmacSecret,
      allowInsecureCertificates: allowInsecureCertificates ?? this.allowInsecureCertificates,
      authToken: authToken ?? this.authToken,
      backgroundKeepAliveMinutes: backgroundKeepAliveMinutes ?? this.backgroundKeepAliveMinutes,
    );
  }
}
