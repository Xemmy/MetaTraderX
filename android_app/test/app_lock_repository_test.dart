import 'package:android_app/core/settings/app_lock_repository.dart';
import 'package:android_app/core/settings/app_lock_settings.dart';
import 'package:android_app/core/settings/secure_key_value_store.dart';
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
  late AppLockRepository repository;

  setUp(() {
    store = InMemorySecureKeyValueStore();
    repository = AppLockRepository(store: store);
  });

  test('defaults to disabled with no PIN before anything is saved', () async {
    final settings = await repository.load();
    expect(settings.enabled, isFalse);
    expect(settings.hasPin, isFalse);
    expect(settings.useBiometrics, isFalse);
  });

  test('save then load round-trips exactly what was written', () async {
    const saved = AppLockSettings(enabled: true, pinHash: 'hash123', pinSalt: 'salt456', useBiometrics: true);
    await repository.save(saved);

    final loaded = await repository.load();
    expect(loaded.enabled, isTrue);
    expect(loaded.pinHash, 'hash123');
    expect(loaded.pinSalt, 'salt456');
    expect(loaded.useBiometrics, isTrue);
    expect(loaded.hasPin, isTrue);
  });

  test('saving with a null pinHash/pinSalt deletes any previously stored ones, not leaves them stale', () async {
    await repository.save(const AppLockSettings(enabled: true, pinHash: 'hash', pinSalt: 'salt'));
    await repository.save(const AppLockSettings(enabled: false));

    final loaded = await repository.load();
    expect(loaded.enabled, isFalse);
    expect(loaded.pinHash, isNull);
    expect(loaded.pinSalt, isNull);
    expect(loaded.hasPin, isFalse);
  });
}
