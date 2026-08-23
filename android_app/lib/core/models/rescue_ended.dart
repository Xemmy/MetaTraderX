import 'rescue_status.dart';

/// Why a rescue ended (mt5_ea/RescueHedge.mqh's RESCUE_END_* constants).
enum RescueEndReason {
  targetReached('TARGET_REACHED'),
  lossLimit('LOSS_LIMIT'),
  hostClosed('HOST_CLOSED'),
  hostChanged('HOST_CHANGED'),
  submitFailed('SUBMIT_FAILED'),
  closeTimeout('CLOSE_TIMEOUT'),
  killSwitch('KILL_SWITCH'),
  user('USER'),
  budgetSpent('BUDGET_SPENT'),
  none('NONE');

  const RescueEndReason(this.wireValue);

  final String wireValue;

  static RescueEndReason fromWireValue(String? value) {
    for (final reason in RescueEndReason.values) {
      if (reason.wireValue == value) return reason;
    }
    return RescueEndReason.none;
  }

  /// What the ended banner says. Whether it reads as success or not is
  /// [RescueEndedPayload.succeeded], not this text alone.
  String get label => switch (this) {
        RescueEndReason.targetReached => 'target reached',
        RescueEndReason.lossLimit => 'loss limit reached',
        RescueEndReason.hostClosed => 'the position closed',
        RescueEndReason.hostChanged => 'the position changed',
        RescueEndReason.submitFailed => 'the hedge submit failed',
        RescueEndReason.closeTimeout => 'the close timed out',
        RescueEndReason.killSwitch => 'the kill-switch halted trading',
        RescueEndReason.user => 'stopped by request',
        RescueEndReason.budgetSpent => 'the cycle budget was spent',
        RescueEndReason.none => 'ended',
      };
}

/// A one-shot terminal frame for a rescue that just ended (RESCUE_ENDED,
/// mt5_ea/RescueHedge.mqh's SendRescueEnded from RescueFinish).
///
/// RESCUE_STATUS cannot carry this itself: the rescue is already `!active`
/// by the time that broadcast fires, so the finished rescue simply vanishes
/// from the list rather than appearing once with its outcome. Without this,
/// TARGET_REACHED ("it worked") and LOSS_LIMIT ("it gave up") were
/// indistinguishable on the phone.
class RescueEndedPayload {
  const RescueEndedPayload({
    required this.rescueId,
    required this.hostTicket,
    required this.state,
    required this.endReason,
    required this.realizedPnl,
    required this.cycles,
    required this.hedgesOpened,
    required this.timestamp,
  });

  factory RescueEndedPayload.fromJson(Map<String, dynamic> json) => RescueEndedPayload(
        rescueId: json['rescueId'] as String? ?? '',
        hostTicket: (json['hostTicket'] as num?)?.toInt() ?? 0,
        state: RescueState.fromWire(json['state'] as String?),
        endReason: RescueEndReason.fromWireValue(json['endReason'] as String?),
        realizedPnl: (json['realizedPnl'] as num?)?.toDouble() ?? 0,
        cycles: (json['cycles'] as num?)?.toInt() ?? 0,
        hedgesOpened: (json['hedgesOpened'] as num?)?.toInt() ?? 0,
        timestamp: (json['timestamp'] as num?)?.toInt() ?? 0,
      );

  final String rescueId;
  final int hostTicket;
  final RescueState state;
  final RescueEndReason endReason;
  final double realizedPnl;
  final int cycles;
  final int hedgesOpened;
  final int timestamp;

  bool get succeeded => state == RescueState.done;
}
