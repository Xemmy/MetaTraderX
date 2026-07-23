/// The user-provided connection details for vps_bridge, entered once via
/// the setup screen and persisted in secure on-device storage.
class BridgeSettings {
  const BridgeSettings({
    required this.wssUrl,
    required this.hmacSecret,
    required this.allowInsecureCertificates,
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

  /// How long (in minutes) to keep the bridge connection alive via an
  /// Android foreground service after the app is backgrounded. 0 disables
  /// the feature entirely.
  final int backgroundKeepAliveMinutes;

  BridgeSettings copyWith({
    String? wssUrl,
    String? hmacSecret,
    bool? allowInsecureCertificates,
    int? backgroundKeepAliveMinutes,
  }) {
    return BridgeSettings(
      wssUrl: wssUrl ?? this.wssUrl,
      hmacSecret: hmacSecret ?? this.hmacSecret,
      allowInsecureCertificates: allowInsecureCertificates ?? this.allowInsecureCertificates,
      backgroundKeepAliveMinutes: backgroundKeepAliveMinutes ?? this.backgroundKeepAliveMinutes,
    );
  }
}
