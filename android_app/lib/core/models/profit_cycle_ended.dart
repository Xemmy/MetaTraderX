import 'profit_cycle.dart';

/// Why a Profit Cycle ended (mt5_ea/ProfitCycle.mqh's PC_END_* constants).
enum ProfitCycleEndReason {
  targetCleared('TARGET_CLEARED'),
  targetVanished('TARGET_VANISHED'),
  scalpLossLimit('SCALP_LOSS_LIMIT'),
  user('USER'),
  killSwitch('KILL_SWITCH'),
  none('NONE');

  const ProfitCycleEndReason(this.wireValue);

  final String wireValue;

  static ProfitCycleEndReason fromWireValue(String? value) {
    for (final reason in ProfitCycleEndReason.values) {
      if (reason.wireValue == value) return reason;
    }
    return ProfitCycleEndReason.none;
  }

  /// What the ended banner says. Whether it reads as success or not is
  /// [ProfitCycleEndedPayload.succeeded], not this text alone.
  String get label => switch (this) {
        ProfitCycleEndReason.targetCleared => 'the position is fully shaved off',
        ProfitCycleEndReason.targetVanished => 'the position closed',
        ProfitCycleEndReason.scalpLossLimit => 'the scalp loss limit was reached',
        ProfitCycleEndReason.user => 'stopped by request',
        ProfitCycleEndReason.killSwitch => 'the kill-switch halted trading',
        ProfitCycleEndReason.none => 'ended',
      };
}

/// A one-shot terminal frame for a Profit Cycle that just ended
/// (PROFIT_CYCLE_ENDED, mt5_ea/ProfitCycle.mqh's SendProfitCycleEnded from
/// ProfitCycleFinish).
///
/// Same reasoning as RescueEndedPayload (rescue_ended.dart):
/// ProfitCycleFinish sets `active = false` before calling
/// SendProfitCycleStatus(), whose builder skips inactive slots, so
/// DONE/ABORTED were otherwise unreachable on the wire -- a finished cycle
/// just vanished from the list.
class ProfitCycleEndedPayload {
  const ProfitCycleEndedPayload({
    required this.cycleId,
    required this.targetTicket,
    required this.state,
    required this.endReason,
    required this.shavedVolume,
    required this.netCashEffect,
    required this.scalpsOpened,
    required this.scalpsWon,
    required this.scalpsLost,
    required this.timestamp,
  });

  factory ProfitCycleEndedPayload.fromJson(Map<String, dynamic> json) => ProfitCycleEndedPayload(
        cycleId: json['cycleId'] as String? ?? '',
        targetTicket: (json['targetTicket'] as num?)?.toInt() ?? 0,
        state: ProfitCycleState.fromWire(json['state'] as String?),
        endReason: ProfitCycleEndReason.fromWireValue(json['endReason'] as String?),
        shavedVolume: (json['shavedVolume'] as num?)?.toDouble() ?? 0,
        netCashEffect: (json['netCashEffect'] as num?)?.toDouble() ?? 0,
        scalpsOpened: (json['scalpsOpened'] as num?)?.toInt() ?? 0,
        scalpsWon: (json['scalpsWon'] as num?)?.toInt() ?? 0,
        scalpsLost: (json['scalpsLost'] as num?)?.toInt() ?? 0,
        timestamp: (json['timestamp'] as num?)?.toInt() ?? 0,
      );

  final String cycleId;
  final int targetTicket;
  final ProfitCycleState state;
  final ProfitCycleEndReason endReason;
  final double shavedVolume;
  final double netCashEffect;
  final int scalpsOpened;
  final int scalpsWon;
  final int scalpsLost;
  final int timestamp;

  bool get succeeded => state == ProfitCycleState.done;
}
