/// One glossary entry shown on the Help screen.
class HelpEntry {
  const HelpEntry({required this.id, required this.term, required this.summary, this.example});

  final String id;
  final String term;
  final String summary;
  final String? example;
}

/// Plain-language explanations of the app's terms. Wording follows the
/// repo's own docs (docs/STRATEGY_PLAYBOOK.md and the EA/bridge READMEs):
/// no entry promises profit, and hedges and shaves are described as what
/// they are, never as ways to "recover" a loss.
const List<HelpEntry> kHelpCatalog = [
  HelpEntry(
    id: 'tranches',
    term: 'Tranches A / B / C',
    summary: 'A normal market order is split into three parts that exit differently. A takes profit first '
        '(TP1), B exits at a multiple of your stop distance (an R-multiple), and C is a runner with no fixed '
        'target that is only ever trailed. By default the split is 40 / 30 / 30 percent of the lot.',
    example: 'You risk 1% with a stop 20 pips away. Part A closes at its target, B at its R-multiple, C follows price.',
  ),
  HelpEntry(
    id: 'fibl',
    term: 'FIBL (fee-inclusive breakeven lock)',
    summary: 'When tranche A hits its take profit, the stops of B and C move to the entry price plus the spread, '
        'commission and swap you have paid, plus a small buffer. From then on they cannot lose money.',
  ),
  HelpEntry(
    id: 'chandelier',
    term: 'Chandelier trailing stop',
    summary: 'A stop that sits a multiple of ATR (average true range, the typical recent move) behind the best '
        'price a trade has reached. It follows price and only ever tightens, never loosens.',
  ),
  HelpEntry(
    id: 'atr',
    term: 'ATR',
    summary: 'Average true range: how far price typically moves per candle recently. The EA uses it to size '
        'stops, trails and fade bands from the market\'s own volatility instead of a fixed number.',
  ),
  HelpEntry(
    id: 'stop_loss_required',
    term: 'Why a stop loss is required',
    summary: 'The app, the bridge and the EA all refuse an order without a stop loss. The stop also sets your '
        'position size: the lot is worked out so that being stopped out costs the percent of balance you chose.',
  ),
  HelpEntry(
    id: 'grid',
    term: 'Grid (Strategy X)',
    summary: 'A ladder of orders spread across a price range in one direction. Every leg risks the same amount '
        'down to one shared outer stop loss that must sit beyond the whole range. Grids are mean-reversion: '
        'they do badly in a strong trend.',
    example: 'A BUY grid from 1.0850 down to 1.0800 with 5 levels, outer stop 1.0780.',
  ),
  HelpEntry(
    id: 'reanchor',
    term: 'Re-anchor ladder at deploy',
    summary: 'When on, the EA slides the whole ladder (range, stop and targets) so its near edge sits on the '
        'live price at the moment of deploy. When off, the grid uses exactly the prices you typed. A BUY range '
        'must be at or below the current ask and a SELL range at or above the bid, because legs are limit orders.',
  ),
  HelpEntry(
    id: 'regime',
    term: 'Market regime',
    summary: 'A reading of whether the market is ranging or trending (from ADX). When it is trending, grid '
        'deploys are held back because a grid fights a trend. It is the one guard you can override with '
        '"Trade anyway"; capital-protection guards cannot be overridden.',
  ),
  HelpEntry(
    id: 'kill_switch',
    term: 'Kill switch (equity)',
    summary: 'An account-level protection. If equity falls a set percent below its peak for the session, the EA '
        'cancels pending orders and closes the positions it owns and blocks new entries until cleared.',
  ),
  HelpEntry(
    id: 'daily_loss',
    term: 'Daily loss and drawdown limits',
    summary: 'The bridge refuses new deploys once realized losses over the last 24 hours, or drawdown, pass the '
        'limits configured on the VPS. They only refuse future orders; they never close positions on their own.',
  ),
  HelpEntry(
    id: 'trading_plan',
    term: 'Trading plan',
    summary: 'Your own limits for one account, set under Settings and kept on the bridge: a daily and weekly loss '
        'limit, entries per day, a pause after losing orders, trading hours, risk per order, and locking in a good '
        'day. When a limit is reached the bridge refuses new entries until it resets. A plan never closes a '
        'position, and closing is never refused. With "Hold me to it" on, making the plan looser only takes effect '
        'the next day.',
    example: 'Daily loss limit 2% on a 10,000 balance: once equity is 200 below where the day started, new orders '
        'are refused until the day resets, even if equity comes back.',
  ),
  HelpEntry(
    id: 'rescue_hedge',
    term: 'Rescue Hedge',
    summary: 'Opens a position on the opposite side of a losing trade so the two together stop moving: the loss '
        'is frozen, not recovered. It needs a hedging account.',
  ),
  HelpEntry(
    id: 'profit_cycle',
    term: 'Profit Cycle',
    summary: 'Uses profits banked elsewhere to close part of a losing position. That turns floating loss into '
        'realized loss; it does not make the loss disappear.',
  ),
  HelpEntry(
    id: 'vwap_fade',
    term: 'VWAP Fade (Strategy Z)',
    summary: 'A mean-reversion scalp: when a candle closes beyond a band around the day\'s VWAP (volume-weighted '
        'average price) and then reverses, it enters back toward VWAP. Three losses in a row on the same day '
        'pause further deploys until the server date changes.',
  ),
  HelpEntry(
    id: 'swing',
    term: 'Swing (Strategy S)',
    summary: 'The one trend-following strategy: it trades in the direction of the larger move rather than '
        'against it.',
  ),
  HelpEntry(
    id: 'hedging_account',
    term: 'Hedging vs netting account',
    summary: 'On a hedging account you can hold buys and sells on the same symbol at once. Tranches, Rescue '
        'Hedge and Profit Cycle need that. On a netting account they are limited and the app says so.',
  ),
  HelpEntry(
    id: 'risk_warning',
    term: 'A note on risk',
    summary: 'No setting makes trading safe or passive. Most retail CFD accounts lose money. The features here '
        'manage risk and execution; they do not remove the risk.',
  ),
];

/// Entries matching [query] in the term or summary, case-insensitively. An
/// empty query returns everything.
List<HelpEntry> searchHelp(String query, {List<HelpEntry> entries = kHelpCatalog}) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return entries;
  return entries.where((e) => e.term.toLowerCase().contains(q) || e.summary.toLowerCase().contains(q)).toList();
}

/// The entry with [id], or null. Used by FeatureInfoIcon's "More in Help" link.
HelpEntry? helpEntryById(String id) {
  for (final entry in kHelpCatalog) {
    if (entry.id == id) return entry;
  }
  return null;
}
