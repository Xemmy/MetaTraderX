import 'app_lock_settings.dart';
import 'secure_key_value_store.dart';

/// Reads/writes the App Lock PIN hash/salt and enablement from secure
/// storage -- same store, same shape, as [SettingsRepository]'s bridge
/// credentials, since a PIN hash deserves the same protection as an HMAC
/// secret.
class AppLockRepository {
  AppLockRepository({SecureKeyValueStore? store}) : _store = store ?? FlutterSecureKeyValueStore();

  final SecureKeyValueStore _store;

  static const _enabledKey = 'app_lock_enabled';
  static const _pinHashKey = 'app_lock_pin_hash';
  static const _pinSaltKey = 'app_lock_pin_salt';
  static const _useBiometricsKey = 'app_lock_use_biometrics';

  Future<AppLockSettings> load() async {
    final enabledRaw = await _store.read(_enabledKey);
    final pinHash = await _store.read(_pinHashKey);
    final pinSalt = await _store.read(_pinSaltKey);
    final useBiometricsRaw = await _store.read(_useBiometricsKey);
    return AppLockSettings(
      enabled: enabledRaw == 'true',
      pinHash: pinHash,
      pinSalt: pinSalt,
      useBiometrics: useBiometricsRaw == 'true',
    );
  }

  Future<void> save(AppLockSettings settings) async {
    await _store.write(_enabledKey, settings.enabled.toString());
    await _store.write(_useBiometricsKey, settings.useBiometrics.toString());
    // pinHash/pinSalt are deleted rather than written when absent (e.g.
    // disabling the lock) -- write() with a stale value would leave an old
    // hash sitting in storage that verifyPin could still match against.
    if (settings.pinHash != null) {
      await _store.write(_pinHashKey, settings.pinHash!);
    } else {
      await _store.delete(_pinHashKey);
    }
    if (settings.pinSalt != null) {
      await _store.write(_pinSaltKey, settings.pinSalt!);
    } else {
      await _store.delete(_pinSaltKey);
    }
  }
}
