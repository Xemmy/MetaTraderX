import '../config/app_config.dart';
import 'bridge_settings.dart';
import 'secure_key_value_store.dart';

/// Reads/writes the user's bridge connection settings from secure storage.
/// Falls back to [AppConfig]'s compile-time `--dart-define` defaults only
/// for pre-filling the setup form and for dev convenience -- those defaults
/// never count as "the user configured this" (see [hasPersistedConfig]).
class SettingsRepository {
  SettingsRepository({SecureKeyValueStore? store}) : _store = store ?? FlutterSecureKeyValueStore();

  final SecureKeyValueStore _store;

  static const _wssUrlKey = 'bridge_wss_url';
  static const _hmacSecretKey = 'bridge_hmac_secret';
  static const _allowInsecureKey = 'bridge_allow_insecure_certificates';
  static const _authTokenKey = 'bridge_auth_token';
  static const _backgroundKeepAliveMinutesKey = 'bridge_background_keepalive_minutes';

  /// True only once the user has actually saved settings at least once.
  Future<bool> hasPersistedConfig() async => (await _store.read(_wssUrlKey)) != null;

  Future<BridgeSettings> load() async {
    final url = await _store.read(_wssUrlKey);
    final secret = await _store.read(_hmacSecretKey);
    final allowInsecureRaw = await _store.read(_allowInsecureKey);
    final authToken = await _store.read(_authTokenKey);
    final keepAliveRaw = await _store.read(_backgroundKeepAliveMinutesKey);
    return BridgeSettings(
      wssUrl: url ?? AppConfig.wssUrl,
      hmacSecret: secret ?? AppConfig.hmacSecret,
      allowInsecureCertificates:
          url == null ? AppConfig.allowInsecureCertificates : allowInsecureRaw == 'true',
      authToken: url == null ? AppConfig.authToken : (authToken ?? ''),
      backgroundKeepAliveMinutes: url == null
          ? BridgeSettings.defaultBackgroundKeepAliveMinutes
          : int.tryParse(keepAliveRaw ?? '') ?? BridgeSettings.defaultBackgroundKeepAliveMinutes,
    );
  }

  Future<void> save(BridgeSettings settings) async {
    await _store.write(_wssUrlKey, settings.wssUrl);
    await _store.write(_hmacSecretKey, settings.hmacSecret);
    await _store.write(_allowInsecureKey, settings.allowInsecureCertificates.toString());
    await _store.write(_authTokenKey, settings.authToken);
    await _store.write(_backgroundKeepAliveMinutesKey, settings.backgroundKeepAliveMinutes.toString());
  }
}
