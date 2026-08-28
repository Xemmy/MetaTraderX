import 'execute_order.dart';
import 'modify_sl_tp.dart';

/// Up to how many rungs one ladder may carry -- mirrors vps_bridge's
/// setTpLadder.schema.ts `maxItems: 3`, and the TP1/TP2/TP3 vocabulary a
/// Strategy X grid deploy already uses, so a hand-opened position's ladder
/// reads the same way regardless of where the position came from.
const int maxTpLadderLevels = 3;

/// One rung of a [TpLadderPayload]. Exactly one of [price]/[pips] is
/// meaningful, chosen by the payload's own [TpLadderPayload.mode] -- the
/// same split [ModifySlTpPayload]'s sl/slPips pair uses.
class TpLadderLevel {
  const TpLadderLevel({this.price, this.pips, required this.percent})
      : assert(price != null || pips != null, 'a level needs a price or a pips distance'),
        assert(percent > 0 && percent <= 100, 'percent must be in (0, 100]');

  final double? price;
  final double? pips;

  /// Share of the volume remaining on this side when this level fires.
  /// Independent of every other level -- they need not sum to 100.
  final double percent;

  Map<String, Object?> toJson() => {
        if (price != null) 'price': price,
        if (pips != null) 'pips': pips,
        'percent': percent,
      };
}

/// Arms (or, with an empty [levels], clears) a Take-Profit Ladder for one
/// hand-opened side (matches vps_bridge's SET_TP_LADDER schema).
///
/// MT5 gives one position exactly one broker-enforced TP -- see
/// mt5_ea/setTpLadder.schema.ts's own doc comment for why this is EA-side
/// price-watching rather than a second broker order. [ticket] identifies
/// the symbol; every commandable leg on that symbol matching [direction] is
/// what the ladder covers -- the same "one ticket names the symbol/side
/// group" reading [ModifySlTpPayload]'s applyToAll+direction scope already
/// uses, which is why there is no separate applyToAll flag here.
///
/// [levels] is always the FULL desired ladder, never a delta -- sending it
/// replaces whatever was armed before for this scope.
class TpLadderPayload {
  const TpLadderPayload({required this.ticket, required this.direction, this.mode, required this.levels})
      : assert(levels.length <= maxTpLadderLevels, 'a ladder carries at most $maxTpLadderLevels levels');

  final int ticket;
  final OrderSide direction;

  /// How each level's price/pips is read. Defaults to [SlTpMode.price] when
  /// omitted and a level carries [TpLadderLevel.price].
  final SlTpMode? mode;
  final List<TpLadderLevel> levels;

  Map<String, Object?> toJson() => {
        'ticket': ticket,
        'direction': direction == OrderSide.buy ? 'BUY' : 'SELL',
        if (mode != null) 'mode': mode!.wireValue,
        'levels': levels.map((l) => l.toJson()).toList(),
      };
}

/// One armed rung of a Take-Profit Ladder, as currently tracked by the EA
/// -- see [TpLadderStatus]. [fired] marks a level that has already
/// triggered a partial close; it stays in the list (not removed) so the UI
/// can show it struck-through rather than have it silently vanish.
class TpLadderStatusLevel {
  const TpLadderStatusLevel({required this.price, required this.percent, required this.fired});

  factory TpLadderStatusLevel.fromJson(Map<String, dynamic> json) {
    return TpLadderStatusLevel(
      price: (json['price'] as num).toDouble(),
      percent: (json['percent'] as num).toDouble(),
      fired: json['fired'] as bool? ?? false,
    );
  }

  final double price;
  final double percent;
  final bool fired;
}

/// One (symbol, direction) side's currently-armed Take-Profit Ladder, as
/// reported live on BASKET_STATUS's `tpLadders` array -- the same "bind the
/// UI to what the EA actually has armed, never local optimistic state" rule
/// [SymbolBreakevenCloseStatus] already follows, and for the same reason:
/// an EA restart forgets every standing rule armed before it.
class TpLadderStatus {
  const TpLadderStatus({required this.symbol, required this.direction, required this.levels});

  factory TpLadderStatus.fromJson(Map<String, dynamic> json) {
    final levelsJson = json['levels'];
    return TpLadderStatus(
      symbol: json['symbol'] as String,
      direction: (json['direction'] as String?) == 'SELL' ? OrderSide.sell : OrderSide.buy,
      levels: levelsJson is List
          ? levelsJson.map((l) => TpLadderStatusLevel.fromJson((l as Map).cast<String, dynamic>())).toList()
          : const [],
    );
  }

  final String symbol;
  final OrderSide direction;
  final List<TpLadderStatusLevel> levels;
}
