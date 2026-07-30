import 'package:android_app/core/config/app_config.dart';
import 'package:android_app/core/settings/bridge_settings.dart';
import 'package:android_app/core/settings/secure_key_value_store.dart';
import 'package:android_app/core/settings/settings_repository.dart';
import 'package:flutter_test/flutter_test.dart';

class InMemorySecureKeyValueStore implements SecureKeyValueStore {
  final Map<String, String> _data = {};

  @override
  Future<String?> read(String key) async => _data[key];

  @override
  Future<void> write(String key, String value) async => _data[key] = value;

  @override
  Future<void> delete(String key) async => _data.remove(key);
}

void main() {
  late InMemorySecureKeyValueStore store;
  late SettingsRepository repository;

  setUp(() {
    store = InMemorySecureKeyValueStore();
    repository = SettingsRepository(store: store);
  });

  test('hasPersistedConfig is false before anything is saved', () async {
    expect(await repository.hasPersistedConfig(), isFalse);
  });

  test('load falls back to AppConfig defaults when nothing is persisted', () async {
    final settings = await repository.load();
    expect(settings.wssUrl, AppConfig.wssUrl);
    expect(settings.hmacSecret, AppConfig.hmacSecret);
    expect(settings.allowInsecureCertificates, AppConfig.allowInsecureCertificates);
    expect(settings.authToken, AppConfig.authToken);
    expect(settings.backgroundKeepAliveMinutes, BridgeSettings.defaultBackgroundKeepAliveMinutes);
  });

  test('save then load round-trips exactly what was written', () async {
    const saved = BridgeSettings(
      wssUrl: 'wss://my-vps.example.com:8443',
      hmacSecret: 'a-real-shared-secret',
      allowInsecureCertificates: true,
      authToken: 'a-jwt-bearer-token',
      backgroundKeepAliveMinutes: 30,
    );

    await repository.save(saved);

    expect(await repository.hasPersistedConfig(), isTrue);

    final loaded = await repository.load();
    expect(loaded.wssUrl, saved.wssUrl);
    expect(loaded.hmacSecret, saved.hmacSecret);
    expect(loaded.allowInsecureCertificates, saved.allowInsecureCertificates);
    expect(loaded.authToken, saved.authToken);
    expect(loaded.backgroundKeepAliveMinutes, 30);
  });

  test('an empty (never-set) auth token round-trips as empty, not the AppConfig default', () async {
    const saved = BridgeSettings(
      wssUrl: 'wss://my-vps.example.com:8443',
      hmacSecret: 'a-real-shared-secret',
      allowInsecureCertificates: false,
    );

    await repository.save(saved);

    final loaded = await repository.load();
    expect(loaded.authToken, '');
  });

  test('round-trips a background keep-alive of 0 (off) correctly', () async {
    const saved = BridgeSettings(
      wssUrl: 'wss://my-vps.example.com:8443',
      hmacSecret: 'a-real-shared-secret',
      allowInsecureCertificates: false,
      backgroundKeepAliveMinutes: 0,
    );

    await repository.save(saved);

    final loaded = await repository.load();
    expect(loaded.backgroundKeepAliveMinutes, 0);
  });
}
