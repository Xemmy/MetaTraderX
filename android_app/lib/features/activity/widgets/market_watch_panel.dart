import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/settings/feature_flags_providers.dart';
import '../../../core/settings/watchlist_repository.dart';
import '../screens/tradingview_chart_screen.dart';
import 'alerts_panel.dart';

/// Reorderable favorite-pairs watchlist for the Activity tab. Long-press
/// and drag a row to reorder (the order persists via [watchlistProvider]),
/// tap it to open the TradingView chart, and use the field below the list
/// to add a symbol / the row's delete icon to remove one.
///
/// Lives inside the tab's outer ListView, hence shrinkWrap + disabled
/// scroll physics -- the outer list owns scrolling.
///
/// [embedded] drops the panel's own [Card] chrome for use inside a
/// [CollapsibleSectionCard] (docs/ANALYTICS_PROGRESSIVE_DISCLOSURE_PLAN.md),
/// which already supplies the surrounding card. This panel has no title row
/// of its own to strip.
class MarketWatchPanel extends ConsumerStatefulWidget {
  const MarketWatchPanel({super.key, this.embedded = false});

  final bool embedded;

  @override
  ConsumerState<MarketWatchPanel> createState() => _MarketWatchPanelState();
}

class _MarketWatchPanelState extends ConsumerState<MarketWatchPanel> {
  final TextEditingController _addController = TextEditingController();

  @override
  void dispose() {
    _addController.dispose();
    super.dispose();
  }

  void _addSymbol() {
    ref.read(watchlistProvider.notifier).add(_addController.text);
    _addController.clear();
  }

  void _openChart(String symbol) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => TradingViewChartScreen(symbol: symbol)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final symbols = ref.watch(watchlistProvider);
    final showAlerts = ref.watch(featureFlagsProvider.select((f) => f.showAlerts));

    final content = Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (symbols.isEmpty)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'No pairs in the watchlist. Add one below.',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
              ),
            )
          else
            ReorderableListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: symbols.length,
              onReorder: (oldIndex, newIndex) => ref.read(watchlistProvider.notifier).reorder(oldIndex, newIndex),
              itemBuilder: (context, index) {
                final symbol = symbols[index];
                return ListTile(
                  key: ValueKey('watch-$symbol'),
                  dense: true,
                  leading: const Icon(Icons.candlestick_chart_outlined),
                  title: Text(symbol),
                  subtitle: const Text('Tap for TradingView chart'),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (showAlerts)
                        IconButton(
                          icon: const Icon(Icons.add_alert_outlined, size: 20),
                          tooltip: 'Add alert for $symbol',
                          onPressed: () => showAddAlertSheet(
                            context,
                            ref,
                            initialSymbol: symbol,
                            currentPrice: currentPriceFor(ref, symbol),
                          ),
                        ),
                      IconButton(
                        icon: const Icon(Icons.delete_outline, size: 20),
                        tooltip: 'Remove $symbol from the watchlist',
                        onPressed: () => ref.read(watchlistProvider.notifier).remove(symbol),
                      ),
                    ],
                  ),
                  onTap: () => _openChart(symbol),
                );
              },
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _addController,
                    textCapitalization: TextCapitalization.characters,
                    decoration: const InputDecoration(labelText: 'Add pair (e.g. EURUSD)', isDense: true),
                    onSubmitted: (_) => _addSymbol(),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.add),
                  tooltip: 'Add to watchlist',
                  onPressed: _addSymbol,
                ),
              ],
            ),
          ),
        ],
      ),
    );

    return widget.embedded ? content : Card(child: content);
  }
}
