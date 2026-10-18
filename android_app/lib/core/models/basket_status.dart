import 'execute_order.dart';
import 'tp_ladder.dart';
import 'set_global_breakeven_trail.dart';

/// One open position in the EA's basket, as reported by BASKET_STATUS.
class BasketPosition {
  const BasketPosition({
    required this.ticket,
    required this.orderId,
    required this.tranche,
    required this.symbol,
    required this.floatingPnl,
    required this.swap,
    required this.commission,
    this.sl,
    this.tp,
    this.direction,
    this.volume,
    this.openPrice,
    this.currentPrice,
    this.isManaged = true,
    this.magic,
    this.rescueSlDistance,
    this.slVirtual = false,
    this.tpVirtual = false,
  });

  factory BasketPosition.fromJson(Map<String, dynamic> json) {
    final sl = (json['sl'] as num?)?.toDouble();
    final tp = (json['tp'] as num?)?.toDouble();
    final direction = json['direction'];
    return BasketPosition(
      ticket: json['ticket'] as int,
      orderId: json['orderId'] as String,
      tranche: json['tranche'] as String,
      symbol: json['symbol'] as String,
      floatingPnl: (json['floatingPnl'] as num).toDouble(),
      swap: (json['swap'] as num).toDouble(),
      commission: (json['commission'] as num).toDouble(),
      sl: (sl == null || sl == 0) ? null : sl,
      tp: (tp == null || tp == 0) ? null : tp,
      direction: direction == 'BUY'
          ? OrderSide.buy
          : direction == 'SELL'
              ? OrderSide.sell
              : null,
      volume: (json['volume'] as num?)?.toDouble(),
      // Absent when talking to an EA older than these BASKET_STATUS fields --
      // the compact trade card simply omits the entry/current price chips.
      openPrice: (json['openPrice'] as num?)?.toDouble(),
      currentPrice: (json['currentPrice'] as num?)?.toDouble(),
      // Defaults to TRUE when absent: an EA build older than this field only
      // ever reported positions it owned, so every position in such a frame
      // is by definition managed. Defaulting to false would strip the
      // controls off every position against an older EA.
      isManaged: json['isManaged'] as bool? ?? true,
      magic: (json['magic'] as num?)?.toInt(),
      rescueSlDistance: (json['rescueSlDistance'] as num?)?.toDouble(),
      // Absent -> false: an EA build older than Virtual SL/TP only ever
      // reported the broker's own level, so "not virtual" is the true reading
      // there, not a guess.
      slVirtual: json['slVirtual'] == true,
      tpVirtual: json['tpVirtual'] == true,
    );
  }

  final int ticket;
  final String orderId;

  /// "A-Scalp" | "B-Structure" | "C-Runner" | "Grid-L`n`" (grid level `n`).
  final String tranche;
  final String symbol;
  final double floatingPnl;
  final double swap;
  final double commission;

  /// Current stop loss / take profit, as last reported by BASKET_STATUS.
  /// Null when unset (MT5 reports an unset stop as price 0).
  final double? sl;
  final double? tp;

  /// True when [sl] / [tp] is the EA's own virtual level (mt5_ea/VirtualSlTp.mqh)
  /// rather than one the broker holds: not drawn on the MT5 chart, and
  /// enforced only while the EA is running. [sl] / [tp] still carry the
  /// effective level either way, so every consumer of them is unchanged.
  final bool slVirtual;
  final bool tpVirtual;

  /// Position side and lot size. Null when talking to an EA older than
  /// these BASKET_STATUS fields -- the Scale In button (which needs the
  /// side to mirror it) simply doesn't render in that case.
  final OrderSide? direction;
  final double? volume;

  /// Entry price and last-known current price, as last reported by
  /// BASKET_STATUS. Null when talking to an EA older than these fields.
  final double? openPrice;
  final double? currentPrice;

  /// Whether the EA OPENED this position -- provenance, not permission.
  ///
  /// False for hand-opened trades (magic 0) and for positions belonging to a
  /// different EA on the same terminal.
  ///
  /// This used to double as "can a basket command touch it", because the
  /// answer was always the same. It no longer is: whether CLOSE_ALL, NUKE_ALL,
  /// SCALE_OUT, MODIFY_SL_TP, CLOSE_POSITION or the breakeven sweeps will act
  /// on a position is the EA's Basket Command Scope's answer, carried once per
  /// frame as [BasketStatus.basketScope]. Ask [BasketStatus.canCommand] rather
  /// than this field before deciding whether to offer a control.
  final bool isManaged;

  /// The MT5 magic number. 0 means hand-opened in the terminal; any other
  /// non-EA value means another EA owns it. Only the former is safe to
  /// adopt for a rescue. Null on EA builds older than this field.
  final int? magic;

  /// The stop distance a Rescue Hedge on this position would actually use,
  /// as a price distance in the symbol's own quote currency.
  ///
  /// Computed EA-side from the symbol's live ATR (RescueDefaultHedgeSlDistance)
  /// rather than mirrored here: the app cannot see that ATR, and a mirrored
  /// copy would drift from what the hedge is really submitted with.
  ///
  /// Null when this position cannot be rescued right now, which is why the
  /// EA omits the field rather than sending 0:
  ///  - it's EA-managed and not an app-opened tranche leg the EA has opted
  ///    into adopting (InpRescueAdoptOwnTranche) -- grid, Z VWAP and
  ///    Profit Cycle legs are never eligible, opt-in or not;
  ///  - it's a foreign EA's position and adoption of those isn't opted into
  ///    (InpRescueAdoptForeignMagic);
  ///  - the EA build predates this field, in which case the arm dialog says
  ///    "the EA's default" instead of inventing a figure.
  final double? rescueSlDistance;

  /// True only for a position opened by hand in the terminal, as opposed to
  /// one owned by a different EA. A foreign EA's position must not be
  /// adopted -- two systems managing one position is how orders fight.
  bool get isHandOpened => !isManaged && magic == 0;

  /// Whether a Rescue Hedge can be armed on THIS position right now.
  ///
  /// True for a hand-opened position, a foreign-EA position the EA has
  /// opted into adopting, or an app-opened tranche leg the EA has opted
  /// into adopting -- the EA is the single source of truth for all three
  /// cases via [rescueSlDistance]'s presence, since the app has no way to
  /// re-derive magic-band membership or InpRescue* input state on its own.
  bool get isHedgeable => rescueSlDistance != null;

  bool get isRunner => tranche == 'C-Runner';
}

/// The order types a resting grid leg can have. Strategy X only ever places
/// limits (StrategyXGrid.mqh's SubmitGridLevel), but the EA reports whatever
/// MT5 says, so the stops are parsed rather than rejected.
enum PendingOrderType {
  buyLimit('BUY_LIMIT'),
  sellLimit('SELL_LIMIT'),
  buyStop('BUY_STOP'),
  sellStop('SELL_STOP'),
  buyStopLimit('BUY_STOP_LIMIT'),
  sellStopLimit('SELL_STOP_LIMIT');

  const PendingOrderType(this.wireValue);

  final String wireValue;

  static PendingOrderType? fromWireValue(String? value) {
    for (final type in PendingOrderType.values) {
      if (type.wireValue == value) return type;
    }
    return null;
  }

  /// Human label for the compact chip on a resting-order row.
  String get label => wireValue.replaceAll('_', ' ');
}

/// One working (pending) order the EA owns, as reported by BASKET_STATUS's
/// `pendingOrders`. A grid leg that hasn't filled yet lives here rather than
/// in [BasketStatusPayload.positions]: it is an order resting at the broker,
/// with no floating P&L to report until it fills.
///
/// [gridId] and [level] are present only for Strategy X grid legs (the EA
/// decodes them from the leg's magic via ParseGridMagic). [level] is what
/// MODIFY_GRID's `legVolumes` addresses a leg by, so a row without one
/// cannot be resized.
class PendingOrder {
  const PendingOrder({
    required this.ticket,
    required this.orderId,
    required this.tranche,
    required this.symbol,
    required this.volume,
    required this.price,
    this.type,
    this.direction,
    this.sl,
    this.tp,
    this.gridId,
    this.level,
    this.typeTime,
    this.expiry,
  });

  factory PendingOrder.fromJson(Map<String, dynamic> json) {
    final sl = (json['sl'] as num?)?.toDouble();
    final tp = (json['tp'] as num?)?.toDouble();
    final direction = json['direction'];
    return PendingOrder(
      ticket: json['ticket'] as int,
      orderId: (json['orderId'] as String?) ?? '',
      tranche: (json['tranche'] as String?) ?? '',
      symbol: json['symbol'] as String,
      volume: (json['volume'] as num).toDouble(),
      price: (json['price'] as num).toDouble(),
      type: PendingOrderType.fromWireValue(json['type'] as String?),
      // Same "MT5 reports an unset stop as price 0" normalization
      // [BasketPosition.fromJson] does.
      sl: (sl == null || sl == 0) ? null : sl,
      tp: (tp == null || tp == 0) ? null : tp,
      direction: direction == 'BUY'
          ? OrderSide.buy
          : direction == 'SELL'
              ? OrderSide.sell
              : null,
      gridId: json['gridId'] as int?,
      level: json['level'] as int?,
      typeTime: json['typeTime'] as String?,
      expiry: json['expiry'] as int?,
    );
  }

  final int ticket;

  /// The owning deploy's id, or empty when the magic maps to no known deploy
  /// (e.g. after an EA restart, which loses its in-memory deploy registry).
  final String orderId;

  /// "Grid-L`n`" for a grid leg -- same vocabulary as [BasketPosition.tranche].
  final String tranche;
  final String symbol;
  final double volume;

  /// Where this order rests, i.e. where it would fill (ORDER_PRICE_OPEN).
  final double price;

  final PendingOrderType? type;
  final OrderSide? direction;

  /// Null when unset (MT5 reports an unset stop as price 0).
  final double? sl;
  final double? tp;

  final int? gridId;
  final int? level;

  /// Whether this order is a leg of a Strategy X grid, and so can be resized
  /// and re-stopped through MODIFY_GRID.
  bool get isGridLeg => level != null && tranche.startsWith('Grid-L');

  /// `GTC`, `DAY`, `SPECIFIED` or `SPECIFIED_DAY`; null on an older EA build.
  final String? typeTime;

  /// ORDER_TIME_EXPIRATION as the EA reports it (broker server time, epoch
  /// seconds), 0 for none. Only meaningful for display alongside [typeTime].
  final int? expiry;

  /// Placed by hand in the terminal (magic 0). Listed since EA 4.23 when the
  /// Basket Command Scope covers manual trades.
  bool get isManual => tranche == 'Manual' && orderId.isEmpty;

  /// Placed by another EA on the same account; same scope rule as [isManual].
  bool get isForeign => tranche == 'Foreign' && orderId.isEmpty;

  /// Whether the EA accepts a per-order cancel / entry or expiry change.
  /// A grid leg's level belongs to the grid -- see [isGridLeg].
  bool get canCancelOrMove => !isGridLeg;
}

/// One symbol currently armed for Symbol Breakeven Auto-Close -- see
/// mt5_ea/README.md's section of the same name.
///
/// Only symbols the EA currently reports as ARMED appear here: once the
/// trigger fires (one-shot) or the trader disarms it, the entry disappears
/// from the very next BASKET_STATUS rather than lingering as a stale
/// "still armed" flag -- unlike Basket Target/Basket Equity Trail, which are
/// optimistic-only on the app side and can show "armed" after they have
/// already fired (see basket_control.dart's own doc comments).
///
/// [net] and [buffer] are the EA's own LIVE numbers, recomputed fresh for
/// every broadcast. Deliberately not mirrored/recomputed app-side: that
/// would need spread/tickValue/tickSize for the symbol, which the app is not
/// guaranteed to have cached unless it is actively watching that symbol --
/// same reasoning as [BasketPosition.rescueSlDistance]'s own doc comment.
class SymbolBreakevenCloseStatus {
  const SymbolBreakevenCloseStatus({
    required this.symbol,
    required this.flatFloor,
    required this.spreadMult,
    required this.pctOfPrice,
    required this.net,
    required this.buffer,
    this.targetProfitMoney,
  });

  factory SymbolBreakevenCloseStatus.fromJson(Map<String, dynamic> json) {
    return SymbolBreakevenCloseStatus(
      symbol: json['symbol'] as String,
      flatFloor: (json['flatFloor'] as num).toDouble(),
      spreadMult: (json['spreadMult'] as num).toDouble(),
      pctOfPrice: (json['pctOfPrice'] as num).toDouble(),
      net: (json['net'] as num).toDouble(),
      buffer: (json['buffer'] as num).toDouble(),
      // Absent against an EA build older than this field, or when the
      // trader never set a target -- null reads the same as "buffer-only",
      // exactly what effectiveThreshold falls back to below.
      targetProfitMoney: (json['targetProfitMoney'] as num?)?.toDouble(),
    );
  }

  final String symbol;

  /// The three buffer parameters as SNAPSHOTTED at arm time -- what this
  /// symbol was actually armed with, not necessarily today's EA defaults.
  final double flatFloor;
  final double spreadMult;
  final double pctOfPrice;

  /// This EA's live floating profit on [symbol] (price + swap + commission).
  final double net;

  /// The live, slippage-buffered threshold -- a FLOOR, not necessarily what
  /// actually governs the close. See [effectiveThreshold].
  final double buffer;

  /// The trader's own $ profit target for this symbol, as armed. Null means
  /// none was set (buffer-only).
  final double? targetProfitMoney;

  /// The threshold [net] must actually reach to trigger a close:
  /// max([targetProfitMoney], [buffer]). Equal to [buffer] whenever no
  /// target was set, or the target sits below the safety floor.
  double get effectiveThreshold {
    final target = targetProfitMoney;
    return (target != null && target > buffer) ? target : buffer;
  }

  /// How much further [net] has to climb before this fires. Not clamped to
  /// zero: once net >= effectiveThreshold the EA has already closed and this
  /// symbol drops out of the next frame, so a caller should never actually
  /// observe a non-positive value here in practice.
  double get distanceToTrigger => effectiveThreshold - net;
}

/// Which symbols currently carry an armed Symbol Breakeven SL-Lock -- see
/// mt5_ea/README.md's section of the same name. A DIFFERENT mechanism from
/// [SymbolBreakevenCloseStatus]: this one only moves a stop loss, it never
/// closes a position, and its entry does NOT disappear once fired -- unlike
/// Auto-Close, the position stays open afterward, so [locked] tracks
/// whether THIS arming has already fired rather than the slot vanishing.
class SymbolBreakevenLockStatus {
  const SymbolBreakevenLockStatus({
    required this.symbol,
    required this.thresholdMoney,
    required this.net,
    required this.locked,
  });

  factory SymbolBreakevenLockStatus.fromJson(Map<String, dynamic> json) {
    return SymbolBreakevenLockStatus(
      symbol: json['symbol'] as String,
      thresholdMoney: (json['thresholdMoney'] as num).toDouble(),
      net: (json['net'] as num).toDouble(),
      locked: json['locked'] as bool,
    );
  }

  final String symbol;

  /// The $ threshold this symbol was armed with.
  final double thresholdMoney;

  /// This EA's live floating profit on [symbol] (price + swap + commission).
  final double net;

  /// True once this arming's SL-lock has already fired for this symbol.
  final bool locked;

  /// How much further [net] has to climb before the lock fires. Not
  /// meaningful once [locked] is true.
  double get distanceToTrigger => thresholdMoney - net;
}

/// Which side of a symbol dominates its net exposure -- see
/// [SymbolNetExposure.netSide].
enum NetExposureSide {
  buy('BUY'),
  sell('SELL'),
  flat('FLAT');

  const NetExposureSide(this.wireValue);

  final String wireValue;

  /// Unknown or absent falls back to [flat] -- the reading that offers the
  /// fewest wrong conclusions (no dominant side implied) rather than
  /// guessing a direction the EA didn't actually report.
  static NetExposureSide fromWire(String? wire) {
    for (final side in NetExposureSide.values) {
      if (side.wireValue == wire) return side;
    }
    return NetExposureSide.flat;
  }
}

/// One symbol's buy/sell lot split and net-zero breakeven price, as reported
/// by BASKET_STATUS's `netExposure` array (BridgeEA.mq5's
/// `BuildSymbolNetExposureJson`, BasketManager.mqh). Built from exactly the
/// positions in [BasketStatusPayload.positions] -- managed and unmanaged
/// alike, so a manually-opened hedge counts toward "what price makes this
/// symbol flat" the same as one the EA opened.
class SymbolNetExposure {
  const SymbolNetExposure({
    required this.symbol,
    required this.buyLots,
    required this.sellLots,
    required this.netLots,
    required this.netSide,
    required this.currentPrice,
    this.breakevenPrice,
    this.lockedPnl,
    this.killSwitchTriggerPrice,
    this.accountWipeoutPrice,
  });

  factory SymbolNetExposure.fromJson(Map<String, dynamic> json) {
    return SymbolNetExposure(
      symbol: json['symbol'] as String,
      buyLots: (json['buyLots'] as num).toDouble(),
      sellLots: (json['sellLots'] as num).toDouble(),
      netLots: (json['netLots'] as num).toDouble(),
      netSide: NetExposureSide.fromWire(json['netSide'] as String?),
      currentPrice: (json['currentPrice'] as num).toDouble(),
      breakevenPrice: (json['breakevenPrice'] as num?)?.toDouble(),
      lockedPnl: (json['lockedPnl'] as num?)?.toDouble(),
      killSwitchTriggerPrice: (json['killSwitchTriggerPrice'] as num?)?.toDouble(),
      accountWipeoutPrice: (json['accountWipeoutPrice'] as num?)?.toDouble(),
    );
  }

  final String symbol;
  final double buyLots;
  final double sellLots;

  /// `buyLots - sellLots`. Positive = net long, negative = net short, 0 =
  /// fully hedged.
  final double netLots;
  final NetExposureSide netSide;
  final double currentPrice;

  /// The price at which this symbol's combined P&L (every leg, including
  /// accrued swap/commission) would be exactly zero. Null when [netLots] is
  /// 0 -- fully hedged, so no price moves the total at all; see [lockedPnl].
  final double? breakevenPrice;

  /// The fixed money result a fully-hedged symbol ([netLots] == 0) is locked
  /// into regardless of where price goes. Null whenever [breakevenPrice] is
  /// not null.
  final double? lockedPnl;

  /// Approximate price at which this symbol alone moving would push equity
  /// down to the kill-switch floor, assuming every other open symbol and
  /// cost stays put. Null when [netLots] is 0 or the kill-switch is
  /// disabled.
  final double? killSwitchTriggerPrice;

  /// Approximate price at which this symbol alone moving would take equity
  /// to zero -- the widest stop the net position could have before it risks
  /// the whole account. Every other symbol and cost held still; the broker's
  /// stop-out closes positions before it. Null when [netLots] is 0, equity
  /// is not positive, the symbol has no tick value, or on EA builds before
  /// 3.70.
  final double? accountWipeoutPrice;

  /// True when this symbol's exposure is fully hedged -- [breakevenPrice] is
  /// meaningless here, [lockedPnl] is the number that matters instead.
  bool get isFullyHedged => breakevenPrice == null;
}

/// Live pre-trip drawdown snapshot, as reported by BASKET_STATUS's
/// `killSwitch` object (BridgeEA.mq5's `BuildKillSwitchStatusJson`). Before
/// this field existed, peak/floor/drawdown% only ever went out AFTER a trip,
/// inside [EmergencyHaltStatus]; there was no live view of the cushion
/// beforehand.
class KillSwitchLiveStatus {
  const KillSwitchLiveStatus({
    required this.enabled,
    required this.equity,
    required this.peakEquity,
    required this.equityFloor,
    required this.drawdownPercent,
    required this.maxDrawdownPercent,
  });

  factory KillSwitchLiveStatus.fromJson(Map<String, dynamic> json) {
    return KillSwitchLiveStatus(
      enabled: json['enabled'] as bool,
      equity: (json['equity'] as num).toDouble(),
      peakEquity: (json['peakEquity'] as num).toDouble(),
      equityFloor: (json['equityFloor'] as num).toDouble(),
      drawdownPercent: (json['drawdownPercent'] as num).toDouble(),
      maxDrawdownPercent: (json['maxDrawdownPercent'] as num).toDouble(),
    );
  }

  final bool enabled;
  final double equity;
  final double peakEquity;

  /// `peakEquity * (1 - maxDrawdownPercent / 100)`. 0 when [enabled] is false.
  final double equityFloor;

  /// `max(0, (1 - equity / peakEquity) * 100)`.
  final double drawdownPercent;
  final double maxDrawdownPercent;

  /// True when the guard is armed with a usable ceiling -- the only state in
  /// which [usedFraction] and [headroomPercent] mean anything.
  bool get isActive => enabled && maxDrawdownPercent > 0;

  /// Share of the ceiling already consumed, 0..1+ (above 1 only past the
  /// floor, i.e. while tripped). 0 when the guard is not [isActive].
  double get usedFraction => isActive ? drawdownPercent / maxDrawdownPercent : 0.0;

  /// Percentage points left before the guard trips; never negative. 0 when
  /// the guard is not [isActive].
  double get headroomPercent {
    if (!isActive) return 0.0;
    final left = maxDrawdownPercent - drawdownPercent;
    return left > 0 ? left : 0.0;
  }
}

/// Where one Manual Risk Guard group stands -- see [ManualRiskGroupStatus.state].
enum ManualRiskGroupState {
  /// Every position carries the group's stop (or a tighter one the trader set).
  ok('OK'),

  /// The group was already losing more than the budget, so the stop sits at
  /// the closest level the broker allows and the risk exceeds the budget.
  overBudget('OVER_BUDGET'),

  /// A stop change is on its way to the broker.
  pending('PENDING'),

  /// No stop could be computed or written; [ManualRiskGroupStatus.note] says why.
  error('ERROR');

  const ManualRiskGroupState(this.wireValue);

  final String wireValue;

  /// An unknown state from a newer EA reads as [error] -- the cautious
  /// reading, since the app cannot vouch for a stop it doesn't understand.
  static ManualRiskGroupState fromWire(String? wire) {
    for (final state in ManualRiskGroupState.values) {
      if (state.wireValue == wire) return state;
    }
    return ManualRiskGroupState.error;
  }
}

/// One symbol + side group of hand-opened positions under the Manual Risk
/// Guard (mt5_ea/ManualRiskGuard.mqh), from BASKET_STATUS's
/// `manualRiskGroups`. Every position in the group shares one stop [sl],
/// placed so the group's total loss at it is [budgetMoney].
class ManualRiskGroupStatus {
  const ManualRiskGroupStatus({
    required this.symbol,
    required this.side,
    required this.volume,
    required this.avgEntry,
    required this.sl,
    required this.riskMoney,
    required this.budgetMoney,
    required this.state,
    this.note,
  });

  /// Null when an entry is malformed -- the list skips it rather than failing
  /// the whole BASKET_STATUS frame over one display row.
  static ManualRiskGroupStatus? fromJson(Map<String, dynamic> json) {
    final symbol = json['symbol'];
    final side = json['side'] == 'BUY'
        ? OrderSide.buy
        : json['side'] == 'SELL'
            ? OrderSide.sell
            : null;
    final volume = (json['volume'] as num?)?.toDouble();
    final avgEntry = (json['avgEntry'] as num?)?.toDouble();
    final sl = (json['sl'] as num?)?.toDouble();
    final riskMoney = (json['riskMoney'] as num?)?.toDouble();
    final budgetMoney = (json['budgetMoney'] as num?)?.toDouble();
    if (symbol is! String || side == null || volume == null || avgEntry == null || sl == null) return null;
    return ManualRiskGroupStatus(
      symbol: symbol,
      side: side,
      volume: volume,
      avgEntry: avgEntry,
      sl: sl,
      riskMoney: riskMoney ?? 0,
      budgetMoney: budgetMoney ?? 0,
      state: ManualRiskGroupState.fromWire(json['state'] as String?),
      note: json['note'] as String?,
    );
  }

  final String symbol;
  final OrderSide side;

  /// Total lots across the group.
  final double volume;

  /// Volume-weighted average open price.
  final double avgEntry;

  /// The shared stop. 0 when none could be computed -- see [state].
  final double sl;

  /// Loss in account currency if every position stops out at its stop.
  final double riskMoney;

  /// The budget (percent of balance) [riskMoney] is held to.
  final double budgetMoney;
  final ManualRiskGroupState state;
  final String? note;
}

/// Where one Manual TP Guard group stands -- see [ManualTpGroupStatus.state].
enum ManualTpGroupState {
  /// Every position carries the group's TP, or a TP the trader set.
  ok('OK'),

  /// A TP change is on its way to the broker.
  pending('PENDING'),

  /// Price is already past the target (or inside the broker's stops level of
  /// it), so no TP is written -- one next to the price would close the trade.
  /// The EA retries on every sweep.
  beyondPrice('BEYOND_PRICE'),

  /// No TP could be computed or written; [ManualTpGroupStatus.note] says why.
  error('ERROR');

  const ManualTpGroupState(this.wireValue);

  final String wireValue;

  /// An unknown state from a newer EA reads as [error], same cautious stance
  /// as [ManualRiskGroupState.fromWire].
  static ManualTpGroupState fromWire(String? wire) {
    for (final state in ManualTpGroupState.values) {
      if (state.wireValue == wire) return state;
    }
    return ManualTpGroupState.error;
  }
}

/// Close on Reversal's state for one group -- see [ReversalGroupStatus.state].
enum ReversalGroupState {
  watching('WATCHING'),
  armed('ARMED'),
  closing('CLOSING'),
  belowFloor('BELOW_FLOOR');

  const ReversalGroupState(this.wireValue);

  final String wireValue;

  /// An unknown state from a newer EA reads as [watching]: the least
  /// committal one, which claims nothing about an imminent close.
  static ReversalGroupState fromWire(String? wire) {
    for (final state in ReversalGroupState.values) {
      if (state.wireValue == wire) return state;
    }
    return ReversalGroupState.watching;
  }
}

/// One symbol + side group under Close on Reversal (mt5_ea/ReversalGuard.mqh),
/// from BASKET_STATUS's `reversalGroups`.
class ReversalGroupStatus {
  const ReversalGroupStatus({
    required this.symbol,
    required this.side,
    required this.count,
    required this.volume,
    required this.netMoney,
    required this.armed,
    required this.peakMoney,
    required this.closeAtMoney,
    required this.state,
  });

  /// Null when an entry is malformed -- skipped, same as the TP groups.
  static ReversalGroupStatus? fromJson(Map<String, dynamic> json) {
    final symbol = json['symbol'];
    final side = json['side'] == 'BUY'
        ? OrderSide.buy
        : json['side'] == 'SELL'
            ? OrderSide.sell
            : null;
    final net = (json['netMoney'] as num?)?.toDouble();
    if (symbol is! String || side == null || net == null) return null;
    return ReversalGroupStatus(
      symbol: symbol,
      side: side,
      count: (json['count'] as num?)?.toInt() ?? 0,
      volume: (json['volume'] as num?)?.toDouble() ?? 0,
      netMoney: net,
      armed: json['armed'] == true,
      peakMoney: (json['peakMoney'] as num?)?.toDouble() ?? 0,
      closeAtMoney: (json['closeAtMoney'] as num?)?.toDouble() ?? 0,
      state: ReversalGroupState.fromWire(json['state'] as String?),
    );
  }

  final String symbol;
  final OrderSide side;
  final int count;
  final double volume;

  /// Group P&L net of swap and an estimated round-trip commission.
  final double netMoney;

  /// Whether the group has reached the arming profit.
  final bool armed;

  /// Highest [netMoney] since arming; 0 while not armed.
  final double peakMoney;

  /// The giveback close level; 0 while not armed.
  final double closeAtMoney;

  final ReversalGroupState state;
}

/// One symbol + side group of hand-opened positions under the Manual TP
/// Guard (mt5_ea/ManualTpGuard.mqh), from BASKET_STATUS's `manualTpGroups`.
/// Every position without a trader-set TP shares one take profit [tp].
class ManualTpGroupStatus {
  const ManualTpGroupStatus({
    required this.symbol,
    required this.side,
    required this.volume,
    required this.avgEntry,
    required this.tp,
    required this.targetMoney,
    required this.traderTpCount,
    required this.state,
    this.note,
  });

  /// Null when an entry is malformed -- skipped, same as the risk groups.
  static ManualTpGroupStatus? fromJson(Map<String, dynamic> json) {
    final symbol = json['symbol'];
    final side = json['side'] == 'BUY'
        ? OrderSide.buy
        : json['side'] == 'SELL'
            ? OrderSide.sell
            : null;
    final volume = (json['volume'] as num?)?.toDouble();
    final avgEntry = (json['avgEntry'] as num?)?.toDouble();
    final tp = (json['tp'] as num?)?.toDouble();
    if (symbol is! String || side == null || volume == null || avgEntry == null || tp == null) return null;
    return ManualTpGroupStatus(
      symbol: symbol,
      side: side,
      volume: volume,
      avgEntry: avgEntry,
      tp: tp,
      targetMoney: (json['targetMoney'] as num?)?.toDouble() ?? 0,
      traderTpCount: (json['traderTpCount'] as num?)?.toInt() ?? 0,
      state: ManualTpGroupState.fromWire(json['state'] as String?),
      note: json['note'] as String?,
    );
  }

  final String symbol;
  final OrderSide side;

  /// Total lots across the group.
  final double volume;

  /// Volume-weighted average open price.
  final double avgEntry;

  /// The shared take profit. 0 when none could be computed -- see [state].
  final double tp;

  /// Group profit in account currency if every position closes at [tp].
  final double targetMoney;

  /// Positions in the group keeping a TP the trader set by hand.
  final int traderTpCount;
  final ManualTpGroupState state;
  final String? note;
}

/// Which positions a basket COMMAND may write to, as reported by the EA's
/// `basketScope` field (BridgeEA.mq5's `IsCommandableMagic`).
///
/// This is the difference between "every position" as a promise the UI makes
/// and "every position the EA is allowed to touch" as the thing that actually
/// happens. Panic Break-Even, Global Basket Breakeven and "Modify SL/TP for
/// every position" all silently skipped hand-opened trades before the scope
/// existed, and a confirmation dialog saying "every position" was the reason
/// that read as a bug rather than as a setting.
enum BasketCommandScope {
  /// Only positions the EA opened itself. The default, and the only behaviour
  /// available on EA builds that predate the scope.
  eaOnly('EA'),

  /// Also positions opened by hand in the terminal (magic 0).
  eaAndManual('EA_MANUAL'),

  /// Also positions belonging to another EA on the same terminal.
  all('ALL');

  const BasketCommandScope(this.wireValue);

  final String wireValue;

  /// Unknown and absent both fall back to [eaOnly] -- the narrowest reading.
  /// A newer EA inventing a wider name must never be read as permission the
  /// app cannot describe.
  static BasketCommandScope fromWire(String? wire) {
    for (final scope in BasketCommandScope.values) {
      if (scope.wireValue == wire) return scope;
    }
    return BasketCommandScope.eaOnly;
  }

  bool get includesManual => this != BasketCommandScope.eaOnly;
  bool get includesForeign => this == BasketCommandScope.all;

  /// Short phrase naming the trades a command will touch, for confirmation
  /// dialogs and status lines. Reads as the tail of a sentence, e.g.
  /// "Closes every position **the EA opened**".
  String get describeTargets {
    switch (this) {
      case BasketCommandScope.eaOnly:
        return 'the EA opened';
      case BasketCommandScope.eaAndManual:
        return 'the EA opened, plus your hand-opened trades';
      case BasketCommandScope.all:
        return 'open on this account, including other EAs\' trades';
    }
  }
}

/// Mirrors the EA's periodic BASKET_STATUS broadcast (mt5_ea/README.md):
/// sent every second while the EA has at least one open position *or* one
/// working order, never when it holds neither.
class BasketStatusPayload {
  const BasketStatusPayload({
    required this.totalFloatingPnl,
    required this.breakevenEnabled,
    required this.breakevenLocked,
    required this.positions,
    required this.timestamp,
    this.pendingOrders = const [],
    this.pendingTruncated = false,
    this.unmanagedFloatingPnl,
    this.unmanagedTruncated = false,
    this.symbolBreakevenClose = const [],
    this.symbolBreakevenLock = const [],
    this.tpLadders = const [],
    this.basketScope = BasketCommandScope.eaOnly,
    this.basketScopeFloatingPnl,
    this.breakevenThresholdMoney,
    this.breakevenTrailEnabled = false,
    this.breakevenTrailStepPips,
    this.breakevenTrailCoverage = BreakevenTrailCoverage.all,
    this.netExposure = const [],
    this.killSwitch,
    this.manualRiskGroups,
    this.manualTpGroups,
    this.reversalGroups,
  });

  factory BasketStatusPayload.fromJson(Map<String, dynamic> json) {
    final positionsJson = json['positions'];
    final pendingJson = json['pendingOrders'];
    final symBECloseJson = json['symbolBreakevenClose'];
    final symBELockJson = json['symbolBreakevenLock'];
    final tpLaddersJson = json['tpLadders'];
    final netExposureJson = json['netExposure'];
    final killSwitchJson = json['killSwitch'];
    final manualRiskJson = json['manualRiskGroups'];
    final manualTpJson = json['manualTpGroups'];
    final reversalJson = json['reversalGroups'];
    return BasketStatusPayload(
      totalFloatingPnl: (json['totalFloatingPnl'] as num).toDouble(),
      breakevenEnabled: json['breakevenEnabled'] as bool,
      breakevenLocked: json['breakevenLocked'] as bool,
      positions: positionsJson is List
          ? positionsJson.map((p) => BasketPosition.fromJson((p as Map).cast<String, dynamic>())).toList()
          : const [],
      // Absent entirely when talking to an EA older than this field, which
      // reported open positions only -- an empty list, never an error.
      pendingOrders: pendingJson is List
          ? pendingJson.map((o) => PendingOrder.fromJson((o as Map).cast<String, dynamic>())).toList()
          : const [],
      pendingTruncated: json['pendingTruncated'] as bool? ?? false,
      unmanagedFloatingPnl: (json['unmanagedFloatingPnl'] as num?)?.toDouble(),
      unmanagedTruncated: json['unmanagedTruncated'] as bool? ?? false,
      // Absent on an EA build older than the Basket Command Scope. Such a
      // build has no scope to widen and only ever touched its own positions,
      // so the narrowest value is the accurate reading, not a guess.
      basketScope: BasketCommandScope.fromWire(json['basketScope'] as String?),
      basketScopeFloatingPnl: (json['basketScopeFloatingPnl'] as num?)?.toDouble(),
      breakevenThresholdMoney: (json['breakevenThresholdMoney'] as num?)?.toDouble(),
      // Absent against an EA build older than the trail feature -- false,
      // same as the feature simply not existing yet.
      breakevenTrailEnabled: json['breakevenTrailEnabled'] as bool? ?? false,
      breakevenTrailStepPips: (json['breakevenTrailStepPips'] as num?)?.toDouble(),
      breakevenTrailCoverage: BreakevenTrailCoverage.fromWire(json['breakevenTrailCoverage'] as String?),
      // Absent entirely against an EA build older than Symbol Breakeven
      // Auto-Close -- an empty list, exactly what "nothing armed" looks like.
      symbolBreakevenClose: symBECloseJson is List
          ? symBECloseJson
              .map((s) => SymbolBreakevenCloseStatus.fromJson((s as Map).cast<String, dynamic>()))
              .toList()
          : const [],
      // Absent entirely against an EA build older than Symbol Breakeven
      // SL-Lock -- an empty list, exactly what "nothing armed" looks like.
      symbolBreakevenLock: symBELockJson is List
          ? symBELockJson
              .map((s) => SymbolBreakevenLockStatus.fromJson((s as Map).cast<String, dynamic>()))
              .toList()
          : const [],
      // Absent entirely against an EA build older than SET_TP_LADDER -- an
      // empty list, exactly what "nothing armed" looks like.
      tpLadders: tpLaddersJson is List
          ? tpLaddersJson.map((t) => TpLadderStatus.fromJson((t as Map).cast<String, dynamic>())).toList()
          : const [],
      // Absent entirely against an EA build older than this field -- an
      // empty list, exactly what "no exposure breakdown reported" looks like.
      netExposure: netExposureJson is List
          ? netExposureJson.map((e) => SymbolNetExposure.fromJson((e as Map).cast<String, dynamic>())).toList()
          : const [],
      // Absent entirely against an EA build older than this field -- null,
      // never a guessed/zeroed snapshot.
      killSwitch: killSwitchJson is Map
          ? KillSwitchLiveStatus.fromJson((killSwitchJson).cast<String, dynamic>())
          : null,
      // Present only while the Manual Risk Guard is enabled. Null (not empty)
      // otherwise, so "off" stays distinguishable from "on, nothing open".
      manualRiskGroups: manualRiskJson is List
          ? manualRiskJson
              .whereType<Map>()
              .map((g) => ManualRiskGroupStatus.fromJson(g.cast<String, dynamic>()))
              .whereType<ManualRiskGroupStatus>()
              .toList()
          : null,
      // Same "null = off" rule for the Manual TP Guard.
      manualTpGroups: manualTpJson is List
          ? manualTpJson
              .whereType<Map>()
              .map((g) => ManualTpGroupStatus.fromJson(g.cast<String, dynamic>()))
              .whereType<ManualTpGroupStatus>()
              .toList()
          : null,
      // And for Close on Reversal.
      reversalGroups: reversalJson is List
          ? reversalJson
              .whereType<Map>()
              .map((g) => ReversalGroupStatus.fromJson(g.cast<String, dynamic>()))
              .whereType<ReversalGroupStatus>()
              .toList()
          : null,
      timestamp: json['timestamp'] as int,
    );
  }

  /// Floating P&L across the positions the EA OWNS. Deliberately excludes
  /// hand-opened positions -- the bridge's drawdown guard blocks new orders
  /// off this number and must keep meaning "the drawdown the EA is
  /// responsible for". See [unmanagedFloatingPnl] for the rest.
  final double totalFloatingPnl;
  final bool breakevenEnabled;
  final bool breakevenLocked;
  final List<BasketPosition> positions;

  /// Working orders resting at the broker -- see [PendingOrder]. Always
  /// empty against an EA build older than BASKET_STATUS's `pendingOrders`.
  final List<PendingOrder> pendingOrders;

  /// True when the EA capped [pendingOrders] and it doesn't list every
  /// working order it owns.
  final bool pendingTruncated;

  /// Floating P&L across positions the EA does NOT own. Null against an EA
  /// build older than this field, or when unmanaged reporting is off.
  final double? unmanagedFloatingPnl;

  /// True when the EA capped the unmanaged positions it reported.
  final bool unmanagedTruncated;

  /// Symbols currently armed for Symbol Breakeven Auto-Close. See
  /// [SymbolBreakevenCloseStatus] -- always empty against an EA build older
  /// than the feature, or when nothing is armed.
  final List<SymbolBreakevenCloseStatus> symbolBreakevenClose;

  /// Looks up [symbolBreakevenClose] by symbol, or null if that symbol is
  /// not currently armed.
  SymbolBreakevenCloseStatus? symbolBreakevenCloseFor(String symbol) {
    for (final status in symbolBreakevenClose) {
      if (status.symbol == symbol) return status;
    }
    return null;
  }

  /// Symbols currently armed for Symbol Breakeven SL-Lock. See
  /// [SymbolBreakevenLockStatus] -- always empty against an EA build older
  /// than the feature, or when nothing is armed.
  final List<SymbolBreakevenLockStatus> symbolBreakevenLock;

  /// Looks up [symbolBreakevenLock] by symbol, or null if that symbol is not
  /// currently armed.
  SymbolBreakevenLockStatus? symbolBreakevenLockFor(String symbol) {
    for (final status in symbolBreakevenLock) {
      if (status.symbol == symbol) return status;
    }
    return null;
  }

  /// Which (symbol, direction) sides currently carry an armed Take-Profit
  /// Ladder. See [TpLadderStatus] -- always empty against an EA build older
  /// than SET_TP_LADDER, or when nothing is armed.
  final List<TpLadderStatus> tpLadders;

  /// Looks up [tpLadders] by symbol and side, or null if that side has no
  /// ladder currently armed.
  TpLadderStatus? tpLadderFor(String symbol, OrderSide direction) {
    for (final status in tpLadders) {
      if (status.symbol == symbol && status.direction == direction) return status;
    }
    return null;
  }

  /// Which positions a basket command will act on right now. See
  /// [BasketCommandScope]; defaults to [BasketCommandScope.eaOnly] against an
  /// EA build that predates the field, which is what such a build does.
  final BasketCommandScope basketScope;

  /// Floating P&L across exactly the positions [basketScope] covers -- the
  /// number Global Basket Breakeven, Basket Target and Basket Equity Trail
  /// actually arm on.
  ///
  /// Equal to [totalFloatingPnl] at [BasketCommandScope.eaOnly] and diverging
  /// once the scope widens. Null against an older EA; use
  /// [effectiveBasketFloatingPnl] rather than reaching for this directly.
  final double? basketScopeFloatingPnl;

  /// The money threshold Global Basket Breakeven arms at. Null against an EA
  /// build that predates the field, where the threshold is only visible in the
  /// EA's own Inputs dialog.
  final double? breakevenThresholdMoney;

  /// Whether the fee-inclusive trailing stop layered on top of Global Basket
  /// Breakeven (SET_GLOBAL_BREAKEVEN_TRAIL) is armed. Independent of
  /// [breakevenEnabled] -- can be true while the trail itself is inert
  /// because [breakevenLocked] is still false. False against an EA build
  /// older than the trail feature.
  final bool breakevenTrailEnabled;

  /// The trail's current step size in pips -- the minimum SL improvement it
  /// requires before sending another modify. Null against an older EA build,
  /// or while [breakevenTrailEnabled] is false.
  final double? breakevenTrailStepPips;

  /// Which locked legs the trail moves. [BreakevenTrailCoverage.all] against
  /// an EA build older than the option -- which is what such a build does.
  final BreakevenTrailCoverage breakevenTrailCoverage;

  /// The basket profit figure the breakeven/target/trail features are really
  /// comparing against their thresholds, falling back to [totalFloatingPnl]
  /// when the EA doesn't report it (where the two are equal anyway, since such
  /// a build has no scope to widen).
  double get effectiveBasketFloatingPnl => basketScopeFloatingPnl ?? totalFloatingPnl;

  /// Per-symbol buy/sell lot split and net-zero breakeven price. See
  /// [SymbolNetExposure] -- always empty against an EA build older than the
  /// feature, or when nothing is open.
  final List<SymbolNetExposure> netExposure;

  /// Looks up [netExposure] by symbol, or null if that symbol has no
  /// exposure breakdown reported (nothing open on it, or an older EA build).
  SymbolNetExposure? netExposureFor(String symbol) {
    for (final exposure in netExposure) {
      if (exposure.symbol == symbol) return exposure;
    }
    return null;
  }

  /// Live pre-trip drawdown snapshot -- see [KillSwitchLiveStatus]. Null
  /// against an EA build older than this field.
  final KillSwitchLiveStatus? killSwitch;

  /// Manual Risk Guard groups (see [ManualRiskGroupStatus]). Null while the
  /// guard is off, or against an EA build older than the feature.
  final List<ManualRiskGroupStatus>? manualRiskGroups;

  /// The group a hand-opened position belongs to, or null if the guard is off
  /// or isn't covering it.
  ManualRiskGroupStatus? manualRiskGroupFor(String symbol, OrderSide? side) {
    final groups = manualRiskGroups;
    if (groups == null || side == null) return null;
    for (final group in groups) {
      if (group.symbol == symbol && group.side == side) return group;
    }
    return null;
  }

  /// Manual TP Guard groups (see [ManualTpGroupStatus]). Null while the
  /// guard is off, or against an EA build older than the feature.
  final List<ManualTpGroupStatus>? manualTpGroups;

  /// The TP guard group a hand-opened position belongs to, or null.
  ManualTpGroupStatus? manualTpGroupFor(String symbol, OrderSide? side) {
    final groups = manualTpGroups;
    if (groups == null || side == null) return null;
    for (final group in groups) {
      if (group.symbol == symbol && group.side == side) return group;
    }
    return null;
  }

  /// Close on Reversal groups (see [ReversalGroupStatus]). Null while the
  /// guard is off, or against an EA build older than 4.23.
  final List<ReversalGroupStatus>? reversalGroups;

  /// The reversal group for one symbol + side, or null.
  ReversalGroupStatus? reversalGroupFor(String symbol, OrderSide? side) {
    final groups = reversalGroups;
    if (groups == null || side == null) return null;
    for (final group in groups) {
      if (group.symbol == symbol && group.side == side) return group;
    }
    return null;
  }

  /// Every position the EA opened itself.
  List<BasketPosition> get managedPositions => positions.where((p) => p.isManaged).toList();

  /// Positions the EA did not open -- hand-opened, or another EA's. Whether a
  /// command can touch these depends on [basketScope], not on this split.
  List<BasketPosition> get unmanagedPositions => positions.where((p) => !p.isManaged).toList();

  /// Whether a basket command will act on [position] under the current scope.
  ///
  /// This is the question the UI must ask before offering Close, Scale Out or
  /// Modify SL/TP on a position -- not `isManaged`, which only says who opened
  /// it. Mirrors the EA's `IsCommandableMagic` exactly.
  bool canCommand(BasketPosition position) {
    if (position.isManaged) return true;
    if (position.isHandOpened) return basketScope.includesManual;
    return basketScope.includesForeign;
  }

  /// Floating P&L across every position on the account, managed or not.
  double get accountFloatingPnl => totalFloatingPnl + (unmanagedFloatingPnl ?? 0);

  final int timestamp;
}
