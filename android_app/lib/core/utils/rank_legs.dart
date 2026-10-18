/// Ranks one symbol's legs by ENTRY PRICE for the per-pair "Close Top /
/// Bottom N" control.
///
/// Pure helpers, no widgets -- same arrangement as
/// position_average_calculator.dart, and tested the same way.
///
/// Ranked by price, not by dollar P/L, on purpose: the trader thinks of a
/// grid as levels ("close the top two fills"), and a leg's $ P/L also scales
/// with its lot size, which would reorder levels the trader sees as fixed.
///
/// Only one side at a time. On a hedging account a symbol can hold buys and
/// sells together, and "the highest entry" across both describes nothing the
/// trader could act on -- the top buy is the worst-placed buy while the top
/// sell is the best-placed sell.
library;

import '../models/basket_status.dart';
import '../models/execute_order.dart';

/// Which end of the price ladder to take legs from.
enum RankEnd {
  /// Highest entry price first.
  top,

  /// Lowest entry price first.
  bottom,
}

/// Legs on [side] that can be ranked at all: the entry price and side must
/// both be known. An older EA build omits openPrice/direction -- such a leg
/// is left out rather than guessed at, and [unrankableCount] says so.
List<BasketPosition> rankableLegs(Iterable<BasketPosition> legs, OrderSide side) =>
    legs.where((p) => p.direction == side && p.openPrice != null).toList();

/// How many legs of [legs] cannot be placed on the ladder (no entry price or
/// no side reported). Non-zero means a ranking would silently skip a leg, so
/// callers refuse to offer the action instead of presenting a partial ladder
/// as the whole one (fail closed).
int unrankableCount(Iterable<BasketPosition> legs) =>
    legs.where((p) => p.direction == null || p.openPrice == null).length;

/// The [count] legs at [end] of [side]'s price ladder, in ladder order
/// (for [RankEnd.top], highest first). Equal prices tie-break on the lower
/// ticket (the older fill) first, so the same input always picks the same
/// legs -- the preview the trader confirms must be reproducible.
///
/// [count] is clamped to the number of rankable legs; 0 or less yields none.
List<BasketPosition> pickByRank(
  Iterable<BasketPosition> legs, {
  required OrderSide side,
  required RankEnd end,
  required int count,
}) {
  if (count <= 0) return const [];
  final ranked = rankableLegs(legs, side)
    ..sort((a, b) {
      final byPrice = end == RankEnd.top ? b.openPrice!.compareTo(a.openPrice!) : a.openPrice!.compareTo(b.openPrice!);
      return byPrice != 0 ? byPrice : a.ticket.compareTo(b.ticket);
    });
  return ranked.take(count).toList();
}

/// Net P/L the trader would realize by closing [legs] now: price P/L plus
/// swap and commission -- the same net figure the rest of the Positions tab
/// shows. An estimate, since the close fills at the next price, not this one.
double netPnlOf(Iterable<BasketPosition> legs) =>
    legs.fold<double>(0, (sum, p) => sum + p.floatingPnl + p.swap + p.commission);

/// Total lots across [legs]; a leg with no reported volume counts as 0.
double totalLotsOf(Iterable<BasketPosition> legs) => legs.fold<double>(0, (sum, p) => sum + (p.volume ?? 0));

/// CLOSE_POSITIONS' per-frame ceiling (closePositions.schema.ts `maxItems`,
/// re-checked by the EA's HandleClosePositions).
const int kClosePositionsMaxTickets = 50;

/// Splits [tickets] into consecutive batches of at most [size], order kept,
/// so a "close all" wider than one CLOSE_POSITIONS frame can still be sent
/// as exactly the previewed set. Empty input yields no batches.
List<List<int>> chunkTickets(List<int> tickets, {int size = kClosePositionsMaxTickets}) => [
  for (var i = 0; i < tickets.length; i += size)
    tickets.sublist(i, i + size > tickets.length ? tickets.length : i + size),
];
