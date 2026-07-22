/// The user-provided connection details for vps_bridge, entered once via
/// the setup screen and persisted in secure on-device storage.
class BridgeSettings {
  const BridgeSettings({
    required this.wssUrl,
    required this.hmacSecret,
    required this.allowInsecureCertificates,
  });

  final String wssUrl;
  final String hmacSecret;
  final bool allowInsecureCertificates;

  BridgeSettings copyWith({
    String? wssUrl,
    String? hmacSecret,
    bool? allowInsecureCertificates,
  }) {
    return BridgeSettings(
      wssUrl: wssUrl ?? this.wssUrl,
      hmacSecret: hmacSecret ?? this.hmacSecret,
      allowInsecureCertificates: allowInsecureCertificates ?? this.allowInsecureCertificates,
    );
  }
}
