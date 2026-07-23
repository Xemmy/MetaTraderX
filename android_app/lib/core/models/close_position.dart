/// Manual force-close command (matches vps_bridge's CLOSE_POSITION schema).
/// Not tranche-restricted on the wire -- the EA closes whatever ticket it's
/// asked to, as long as it owns it -- but this app only ever sends it for
/// Runner (tranche C) positions via the "Close Runner" button.
class ClosePositionPayload {
  const ClosePositionPayload({required this.ticket, this.reason});

  final int ticket;
  final String? reason;

  Map<String, Object?> toJson() => {
        'ticket': ticket,
        if (reason != null) 'reason': reason,
      };
}
