/// One resting leg's requested new size -- see [ModifyGridPayload.legVolumes].
///
/// [level] is the leg's 0-based index within its grid, the same index the EA
/// encodes in each leg's magic number and reports back on
/// `PendingOrder.level`. Addressing by level rather than by ticket is what
/// lets a resize survive the cancel-and-re-place the EA has to perform: the
/// replacement order gets a new ticket, but keeps its level.
class GridLegVolume {
  const GridLegVolume({required this.level, required this.volume});

  final int level;
  final double volume;

  Map<String, Object?> toJson() => {'level': level, 'volume': volume};
}

/// One resting leg's requested new entry price -- see
/// [ModifyGridPayload.legPrices]. Same [level] addressing as [GridLegVolume];
/// unlike a resize, a re-price keeps the leg's ticket (the EA modifies the
/// pending order in place).
class GridLegPrice {
  const GridLegPrice({required this.level, required this.price});

  final int level;
  final double price;

  Map<String, Object?> toJson() => {'level': level, 'price': price};
}

/// Edits a live Strategy X grid in place (matches vps_bridge's MODIFY_GRID
/// schema, src/schemas/modifyGrid.schema.ts): the shared outer stop loss,
/// the tp1/tp2/tp3 bucket prices, and/or the volume of individual resting
/// legs.
///
/// Scoped strictly to the one grid named by [orderId] (its deployId) --
/// never account-wide, never broadcast, same stance as
/// SET_RUNNER_ISOLATION/SET_GRID_RUN_MODE/RESET_ZONE.
///
/// Deploy-keyed rather than ticket-keyed for two reasons: [outerSL] belongs
/// to the whole ladder (every leg carries the same stop, which is what makes
/// the deploy's equal-dollar-risk sizing hold), and a Dormant/Pending grid
/// has no tickets at all until price reaches its range -- so only a
/// deploy-scoped command can reach the case most worth fixing.
///
/// Every field is optional but at least one must be set; the bridge rejects
/// a payload naming only a grid, since that would cost a full EA sweep for
/// no change. [tp1]/[tp2]/[tp3] accept 0 to clear that bucket's take-profit,
/// matching the "absent == 0 == no fixed TP" convention the deploy payload
/// uses. [outerSL] cannot be cleared -- the EA rejects a non-positive stop
/// rather than leaving a grid unprotected.
class ModifyGridPayload {
  const ModifyGridPayload({
    required this.orderId,
    this.outerSL,
    this.tp1,
    this.tp2,
    this.tp3,
    this.legVolumes,
    this.legPrices,
  }) : assert(
          outerSL != null || tp1 != null || tp2 != null || tp3 != null || legVolumes != null || legPrices != null,
          'MODIFY_GRID must change at least one of outerSL/tp1/tp2/tp3/legVolumes/legPrices',
        );

  final String orderId;

  /// The new shared stop, as an absolute price. Never a distance: a single
  /// ladder-wide stop has no per-leg entry to be a distance from, which is
  /// why there is no Price/Pips mode here as there is on MODIFY_SL_TP.
  final double? outerSL;

  final double? tp1;
  final double? tp2;
  final double? tp3;

  /// Per-leg resizes, resting legs only. Null (rather than empty) when the
  /// trader changed no volumes, so the key is omitted from the wire.
  final List<GridLegVolume>? legVolumes;

  /// Re-spacing: new entry prices for resting legs. Null when nothing moved.
  /// An older EA build ignores this key, so the app treats a move as landed
  /// only once BASKET_STATUS shows the order at its new price.
  final List<GridLegPrice>? legPrices;

  Map<String, Object?> toJson() => {
        'orderId': orderId,
        if (outerSL != null) 'outerSL': outerSL,
        if (tp1 != null) 'tp1': tp1,
        if (tp2 != null) 'tp2': tp2,
        if (tp3 != null) 'tp3': tp3,
        if (legVolumes != null && legVolumes!.isNotEmpty)
          'legVolumes': legVolumes!.map((v) => v.toJson()).toList(),
        if (legPrices != null && legPrices!.isNotEmpty)
          'legPrices': legPrices!.map((v) => v.toJson()).toList(),
      };
}
