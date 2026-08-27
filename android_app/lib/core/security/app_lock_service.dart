import 'package:local_auth/local_auth.dart';

/// Thin wrapper over `local_auth` for the App Lock feature -- keeps the
/// plugin call sites in one place so AppLockNotifier/LockScreen can be
/// tested against a fake rather than the real platform channel, the same
/// reasoning SecureKeyValueStore exists for FlutterSecureStorage.
///
/// Every method swallows a platform exception and returns `false`/no rather
/// than propagating it: biometrics being unavailable or misconfigured on a
/// given device must fall back to the PIN, never crash the lock screen the
/// trader is depending on to get into the app at all.
class AppLockService {
  AppLockService({LocalAuthentication? auth}) : _auth = auth ?? LocalAuthentication();

  final LocalAuthentication _auth;

  /// Whether this device can offer biometric auth at all -- checked before
  /// showing the "Use biometrics" toggle in Settings, since offering a
  /// switch for a capability the device doesn't have is worse than not
  /// showing it.
  Future<bool> canUseBiometrics() async {
    try {
      final supported = await _auth.isDeviceSupported();
      final canCheck = await _auth.canCheckBiometrics;
      return supported && canCheck;
    } catch (_) {
      return false;
    }
  }

  /// Prompts the OS biometric UI. Returns `false` on cancel, failure, or any
  /// platform error -- the lock screen's PIN field is always the fallback,
  /// so there's nothing further to distinguish here.
  Future<bool> authenticate() async {
    try {
      return await _auth.authenticate(
        localizedReason: 'Unlock MetaTraderX',
        options: const AuthenticationOptions(biometricOnly: false, stickyAuth: true),
      );
    } catch (_) {
      return false;
    }
  }
}
