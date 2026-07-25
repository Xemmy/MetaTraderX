/// Arms/disarms the EA's per-grid Runner Isolation standing rule (matches
/// vps_bridge's SET_RUNNER_ISOLATION schema,
/// src/schemas/setRunnerIsolation.schema.ts). While armed, the EA
/// continuously closes the grid's WORST legs (ranked ascending by floating
/// P&L per lot -- the same ranking the TP1 partial close uses) as each
/// one's price recovers past its own fee-inclusive breakeven plus a small
/// pip buffer, leaving the best legs open as runners. Scoped strictly to
/// the one grid named by [orderId] (its deployId) -- required even for
/// disarm, since the rule is per grid. The EA auto-disarms the rule once
/// the grid has no open legs left.
class SetRunnerIsolationPayload {
  const SetRunnerIsolationPayload({required this.enabled, required this.orderId});

  final bool enabled;
  final String orderId;

  Map<String, Object?> toJson() => {
        'enabled': enabled,
        'orderId': orderId,
      };
}
