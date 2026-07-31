/// Manually clears the EA's per-grid Zone Exhaustion Guard state (matches
/// vps_bridge's RESET_ZONE schema, src/schemas/resetZone.schema.ts). Given
/// [level], resets just that one grid level; omitted, resets every
/// currently-exhausted level in the grid. The EA immediately resubmits a
/// fresh pending order at each level actually reset.
class ResetZonePayload {
  const ResetZonePayload({required this.orderId, this.level});

  final String orderId;
  final int? level;

  Map<String, Object?> toJson() => {
        'orderId': orderId,
        if (level != null) 'level': level,
      };
}
