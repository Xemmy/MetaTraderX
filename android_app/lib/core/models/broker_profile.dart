/// Supported broker profiles. The real broker is auto-detected from the
/// MT5 EA's `AccountInfoString(ACCOUNT_COMPANY)` value on every
/// ACCOUNT_INFO broadcast (see CLAUDE.md "Account Profiling") -- there is
/// no manual selection.
enum BrokerProfile {
  exness('Exness'),
  ftmo('FTMO'),
  justMarkets('JustMarkets'),
  unknown('Unknown');

  const BrokerProfile(this.displayName);

  final String displayName;

  /// Fuzzily/case-insensitively maps the EA's free-text company string
  /// (e.g. "Exness Technologies Ltd") to a known profile. Falls back to
  /// [unknown] for unrecognized strings -- callers should keep the raw
  /// company string around for display in that case.
  static BrokerProfile fromAccountCompany(String company) {
    final normalized = company.toLowerCase();
    if (normalized.contains('exness')) return BrokerProfile.exness;
    if (normalized.contains('ftmo')) return BrokerProfile.ftmo;
    if (normalized.contains('justmarkets') || normalized.contains('just markets')) {
      return BrokerProfile.justMarkets;
    }
    return BrokerProfile.unknown;
  }
}
