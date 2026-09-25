/// Arms/disarms the fee-inclusive trailing stop layered on top of Global
/// Basket Breakeven (matches vps_bridge's SET_GLOBAL_BREAKEVEN_TRAIL schema).
/// Independent of [SetGlobalBreakevenPayload]'s own `enabled` -- has no
/// effect while the base lock is off or unarmed.
class SetGlobalBreakevenTrailPayload {
  const SetGlobalBreakevenTrailPayload({required this.enabled, this.stepPips});

  final bool enabled;
  final double? stepPips;

  Map<String, Object?> toJson() => {
        'enabled': enabled,
        if (stepPips != null) 'stepPips': stepPips,
      };
}
