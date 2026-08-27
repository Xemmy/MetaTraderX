/// Persisted App Lock configuration. The PIN itself is never stored --
/// [pinHash]/[pinSalt] are the salted SHA-256 of it (see pin_hasher.dart).
class AppLockSettings {
  const AppLockSettings({
    this.enabled = false,
    this.pinHash,
    this.pinSalt,
    this.useBiometrics = false,
  });

  final bool enabled;
  final String? pinHash;
  final String? pinSalt;
  final bool useBiometrics;

  /// True once a PIN has actually been set. `enabled` can only ever become
  /// true alongside this -- there is no "locked with no PIN" state -- but
  /// they're tracked separately since [enabled] is what a fresh install
  /// starts at (`false`) before a PIN has ever been created.
  bool get hasPin => pinHash != null && pinSalt != null;

  AppLockSettings copyWith({
    bool? enabled,
    String? pinHash,
    String? pinSalt,
    bool? useBiometrics,
  }) {
    return AppLockSettings(
      enabled: enabled ?? this.enabled,
      pinHash: pinHash ?? this.pinHash,
      pinSalt: pinSalt ?? this.pinSalt,
      useBiometrics: useBiometrics ?? this.useBiometrics,
    );
  }
}
