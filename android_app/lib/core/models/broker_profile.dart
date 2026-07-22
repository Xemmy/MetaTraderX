/// Supported broker profiles, auto-detected server-side by the MT5 EA
/// (see CLAUDE.md "Account Profiling") and mirrored here for UI selection.
enum BrokerProfile {
  exness('Exness'),
  ftmo('FTMO'),
  justMarkets('JustMarkets');

  const BrokerProfile(this.displayName);

  final String displayName;
}
