import 'execute_order.dart';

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

  /// Position side and lot size. Null when talking to an EA older than
  /// these BASKET_STATUS fields -- the Scale In button (which needs the
  /// side to mirror it) simply doesn't render in that case.
  final OrderSide? direction;
  final double? volume;

  /// Entry price and last-known current price, as last reported by
  /// BASKET_STATUS. Null when talking to an EA older than these fields.
  final double? openPrice;
  final double? currentPrice;

  /// Whether the EA owns this position and can act on it.
  ///
  /// False for hand-opened trades (magic 0) and for positions belonging to a
  /// different EA on the same terminal. The EA reports these read-only so a
  /// Rescue Hedge can be offered on one, but every basket command
  /// (CLOSE_ALL, NUKE_ALL, SCALE_OUT, MODIFY_SL_TP, CLOSE_POSITION) will
  /// refuse them -- so the UI must not offer those controls here.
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
  ///    into adopting (InpRescueAdoptOwnTranche) -- grid, Z VWAP, Envelopes,
  ///    Trend and Profit Cycle legs are never eligible, opt-in or not;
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
  });

  factory SymbolBreakevenCloseStatus.fromJson(Map<String, dynamic> json) {
    return SymbolBreakevenCloseStatus(
      symbol: json['symbol'] as String,
      flatFloor: (json['flatFloor'] as num).toDouble(),
      spreadMult: (json['spreadMult'] as num).toDouble(),
      pctOfPrice: (json['pctOfPrice'] as num).toDouble(),
      net: (json['net'] as num).toDouble(),
      buffer: (json['buffer'] as num).toDouble(),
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

  /// The live, slippage-buffered threshold [net] must reach to trigger.
  final double buffer;

  /// How much further [net] has to climb before this fires. Not clamped to
  /// zero: once net >= buffer the EA has already closed and this symbol
  /// drops out of the next frame, so a caller should never actually observe
  /// a non-positive value here in practice.
  double get distanceToTrigger => buffer - net;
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
  });

  factory BasketStatusPayload.fromJson(Map<String, dynamic> json) {
    final positionsJson = json['positions'];
    final pendingJson = json['pendingOrders'];
    final symBECloseJson = json['symbolBreakevenClose'];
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
      // Absent entirely against an EA build older than Symbol Breakeven
      // Auto-Close -- an empty list, exactly what "nothing armed" looks like.
      symbolBreakevenClose: symBECloseJson is List
          ? symBECloseJson
              .map((s) => SymbolBreakevenCloseStatus.fromJson((s as Map).cast<String, dynamic>()))
              .toList()
          : const [],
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

  /// Every position the EA owns and can act on.
  List<BasketPosition> get managedPositions => positions.where((p) => p.isManaged).toList();

  /// Positions visible but not controllable -- hand-opened, or another EA's.
  List<BasketPosition> get unmanagedPositions => positions.where((p) => !p.isManaged).toList();

  /// Floating P&L across every position on the account, managed or not.
  double get accountFloatingPnl => totalFloatingPnl + (unmanagedFloatingPnl ?? 0);

  final int timestamp;
}
