/// Trader-readable names for the bridge's read-only assistant lookups
/// (vps_bridge/src/assistant/tools.ts), shown under an answer as "Looked at:
/// ..." so the trader can see what it was based on. Keyed by the wire name in
/// ASSISTANT_RESPONSE's `toolsUsed`.
const Map<String, String> _toolLabels = {
  'get_account': 'account',
  'get_positions': 'open positions',
  'get_pending_orders': 'pending orders',
  'get_price': 'price',
  'get_market_regime': 'market regime',
  'get_structure': 'market structure',
  'get_trade_history_summary': 'trade history',
  'get_trade_history': 'trade history',
  'get_news': 'news',
};

/// Distinct, ordered labels for [toolsUsed]. Two lookups can share a label
/// (the history summary and the raw rows are both "trade history"). A name
/// this app build doesn't know -- a newer bridge added a tool -- is shown
/// de-prefixed rather than dropped, so the line never claims less than was done.
List<String> assistantToolLabels(List<String> toolsUsed) {
  final labels = <String>[];
  for (final name in toolsUsed) {
    final label = _toolLabels[name] ?? name.replaceFirst('get_', '').replaceAll('_', ' ');
    if (label.isNotEmpty && !labels.contains(label)) labels.add(label);
  }
  return labels;
}
