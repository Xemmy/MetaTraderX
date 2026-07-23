/// Toggles the EA's GlobalBreakevenManager on/off (matches vps_bridge's
/// SET_GLOBAL_BREAKEVEN schema).
class SetGlobalBreakevenPayload {
  const SetGlobalBreakevenPayload({required this.enabled});

  final bool enabled;

  Map<String, Object?> toJson() => {'enabled': enabled};
}
