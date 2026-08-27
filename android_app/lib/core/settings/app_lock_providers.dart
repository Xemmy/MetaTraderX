import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../security/app_lock_service.dart';
import '../security/pin_hasher.dart';
import 'app_lock_repository.dart';
import 'app_lock_settings.dart';

final appLockRepositoryProvider = Provider<AppLockRepository>((ref) => AppLockRepository());
final appLockServiceProvider = Provider<AppLockService>((ref) => AppLockService());

/// The app-wide lock gate -- see [AppLockNotifier].
final appLockProvider = StateNotifierProvider<AppLockNotifier, AppLockState>((ref) {
  return AppLockNotifier(ref.watch(appLockRepositoryProvider));
});

/// Runtime state layered on top of the persisted [AppLockSettings]: [locked]
/// is session state, never persisted, and [loaded] gates the very first
/// frame so the app never flashes its unlocked content before the persisted
/// `enabled` value has actually been read.
class AppLockState {
  const AppLockState({
    required this.enabled,
    required this.hasPin,
    required this.useBiometrics,
    required this.locked,
    required this.loaded,
  });

  factory AppLockState.initial() =>
      const AppLockState(enabled: false, hasPin: false, useBiometrics: false, locked: true, loaded: false);

  final bool enabled;
  final bool hasPin;
  final bool useBiometrics;
  final bool locked;
  final bool loaded;

  AppLockState copyWith({bool? enabled, bool? hasPin, bool? useBiometrics, bool? locked, bool? loaded}) {
    return AppLockState(
      enabled: enabled ?? this.enabled,
      hasPin: hasPin ?? this.hasPin,
      useBiometrics: useBiometrics ?? this.useBiometrics,
      locked: locked ?? this.locked,
      loaded: loaded ?? this.loaded,
    );
  }
}

/// Owns both the persisted App Lock configuration and the current
/// locked/unlocked session state.
///
/// Starts `locked: true` (see [AppLockState.initial]) so a resume-from-cold
/// launch never has a frame where [loaded] is still false but the gate
/// would otherwise read as open; `app.dart`'s lock gate keeps showing a
/// loading screen until [AppLockState.loaded] flips, at which point
/// `locked` becomes the real answer (`enabled` if a lock is configured,
/// `false` if not).
class AppLockNotifier extends StateNotifier<AppLockState> {
  AppLockNotifier(this._repository) : super(AppLockState.initial()) {
    _load();
  }

  final AppLockRepository _repository;

  Future<void> _load() async {
    // Fail open on a secure-storage read failure or hang -- getting
    // permanently stuck on the loading screen (state.loaded never becoming
    // true) would be a far worse outcome than starting unlocked, the same
    // "missing data must never block the trader" stance this codebase's
    // risk guards take on their own inputs. The timeout matters as much as
    // the catch: an unavailable platform channel does not always reject
    // promptly, it can simply never complete.
    try {
      final settings = await _repository.load().timeout(const Duration(seconds: 5));
      state = AppLockState(
        enabled: settings.enabled,
        hasPin: settings.hasPin,
        useBiometrics: settings.useBiometrics,
        locked: settings.enabled,
        loaded: true,
      );
    } catch (_) {
      state = state.copyWith(enabled: false, hasPin: false, locked: false, loaded: true);
    }
  }

  /// Sets (or replaces) the PIN and enables the lock. The lock starts
  /// unlocked immediately after -- the trader just proved they know the PIN
  /// by setting it, and re-locking right away would be a pointless extra
  /// prompt in the same session.
  Future<void> setPin(String pin) async {
    final salt = generatePinSalt();
    final hash = hashPin(pin, salt);
    await _repository.save(
      AppLockSettings(enabled: true, pinHash: hash, pinSalt: salt, useBiometrics: state.useBiometrics),
    );
    state = state.copyWith(enabled: true, hasPin: true, locked: false);
  }

  /// Checks a PIN attempt against the persisted hash. Reads storage fresh
  /// rather than caching the hash in [AppLockState] -- keeps the hash out of
  /// Riverpod state (and therefore out of any state-inspection tooling) for
  /// no real cost, since a PIN check is not a hot path.
  Future<bool> verifyPin(String pin) async {
    final settings = await _repository.load();
    if (!settings.hasPin) return false;
    return hashPin(pin, settings.pinSalt!) == settings.pinHash;
  }

  /// Turns the lock off and forgets the PIN entirely. Callers must gate this
  /// behind [verifyPin] themselves (see AppLockSection/showVerifyPinDialog)
  /// -- this method performs the disable, it does not re-check the PIN,
  /// mirroring how confirmDestructiveAction gates a caller rather than the
  /// bridge command itself re-confirming.
  Future<void> disable() async {
    await _repository.save(const AppLockSettings(enabled: false));
    state = state.copyWith(enabled: false, hasPin: false, useBiometrics: false, locked: false);
  }

  Future<void> setUseBiometrics(bool value) async {
    final settings = await _repository.load();
    await _repository.save(
      AppLockSettings(enabled: settings.enabled, pinHash: settings.pinHash, pinSalt: settings.pinSalt, useBiometrics: value),
    );
    state = state.copyWith(useBiometrics: value);
  }

  /// Called after a successful PIN check or biometric prompt.
  void unlock() {
    if (!state.locked) return;
    state = state.copyWith(locked: false);
  }

  /// Called when the app is backgrounded while the lock is enabled.
  void lock() {
    if (!state.enabled || state.locked) return;
    state = state.copyWith(locked: true);
  }
}
