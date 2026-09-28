/// Where one copy-trade leg (or the source order itself) has got to.
enum CopyLegState {
  /// Signed and sent; no reply from the bridge yet.
  sending,

  /// The bridge ran its guards and delivered it to that account's EA.
  delivered,

  /// Refused -- by a bridge guard, or because the terminal was not
  /// connected. [CopyLegStatus.detail] says which.
  failed,

  /// The EA reported the entry filled.
  filled,

  /// The EA refused or the broker rejected the entry.
  rejected,

  /// Never sent: the copy planner left this account out.
  skipped,
}

/// One account's part in a copied order.
class CopyLegStatus {
  const CopyLegStatus({
    required this.accountId,
    required this.label,
    required this.orderId,
    required this.state,
    this.size,
    this.detail,
    this.isSource = false,
  });

  final String accountId;
  final String label;

  /// This leg's own orderId/deployId -- every leg gets a fresh one, so a
  /// reply or a TRADE_UPDATE names exactly one leg. Empty for a skipped leg.
  final String orderId;
  final CopyLegState state;

  /// "0.05 lots" / "1.50% risk" -- what this account was sent.
  final String? size;
  final String? detail;

  /// The order placed on the selected account, which the rest copy.
  final bool isSource;

  bool get settled => state != CopyLegState.sending;
  bool get succeeded => state == CopyLegState.delivered || state == CopyLegState.filled;

  CopyLegStatus copyWith({CopyLegState? state, String? detail}) => CopyLegStatus(
        accountId: accountId,
        label: label,
        orderId: orderId,
        state: state ?? this.state,
        size: size,
        detail: detail ?? this.detail,
        isSource: isSource,
      );
}

/// One order and all its copies, tracked together so the trader gets ONE
/// result ("Copied to 3 of 3 accounts") instead of a toast per account.
class CopyBatch {
  const CopyBatch({
    required this.id,
    required this.title,
    required this.legs,
    required this.startedAt,
    this.reported = false,
  });

  final String id;

  /// "BUY 0.10 XAUUSD", "Grid SELL EURUSD" ...
  final String title;
  final List<CopyLegStatus> legs;
  final DateTime startedAt;

  /// Whether the one summary toast has been emitted yet.
  final bool reported;

  Iterable<CopyLegStatus> get sentLegs => legs.where((l) => l.state != CopyLegState.skipped);
  bool get allSettled => sentLegs.every((l) => l.settled);
  int get succeededCount => sentLegs.where((l) => l.succeeded).length;

  CopyBatch copyWith({List<CopyLegStatus>? legs, bool? reported}) => CopyBatch(
        id: id,
        title: title,
        legs: legs ?? this.legs,
        startedAt: startedAt,
        reported: reported ?? this.reported,
      );

  CopyBatch updateLeg(String orderId, CopyLegStatus Function(CopyLegStatus) update) =>
      copyWith(legs: [for (final l in legs) l.orderId == orderId && orderId.isNotEmpty ? update(l) : l]);

  /// The one-line summary shown when the batch settles.
  String get summary {
    final sent = sentLegs.length;
    final ok = succeededCount;
    final skipped = legs.length - sent;
    final base = ok == sent ? 'Sent to all $sent account${sent == 1 ? '' : 's'}' : 'Sent to $ok of $sent accounts';
    return skipped > 0 ? '$base · $skipped skipped' : base;
  }
}
