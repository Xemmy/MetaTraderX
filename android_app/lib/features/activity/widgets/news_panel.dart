import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/news_feed.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/symbol_currency.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/widgets/feature_info_icon.dart';
import '../../main/state/selected_tab_provider.dart';
import '../screens/news_screen.dart';
import '../state/news_feed_provider.dart';
import 'news_rows.dart';

/// Cap on rows shown in the panel before "See all" takes over -- the full,
/// uncapped list lives on [NewsScreen]. Calendar rows are shown first, per
/// docs/NEWS_FEED_PLAN.md's "calendar pinned on top".
const int _panelRowCap = 6;

/// News section for the Activity tab (docs/NEWS_FEED_PLAN.md): the
/// economic calendar and headlines, filtered by default to currencies the
/// trader is actually exposed to. Modelled closely on [AlertsPanel], with
/// two deliberate deviations: the trailing icon button is refresh, not add
/// (this app has no swipe-to-refresh convention -- see
/// `symbol_selector_widget.dart`), and the header carries a filter toggle
/// alongside it.
class NewsPanel extends ConsumerStatefulWidget {
  const NewsPanel({super.key});

  @override
  ConsumerState<NewsPanel> createState() => _NewsPanelState();
}

class _NewsPanelState extends ConsumerState<NewsPanel> {
  bool _filtered = true;
  bool _requestedOnce = false;

  @override
  Widget build(BuildContext context) {
    // Fetch on tab focus: the PageView keeps every tab alive
    // (main_screen.dart), so this widget is built once for the app's
    // lifetime -- a plain initState fetch would only ever fire once, not
    // "every time the trader opens Activity". Never a widget-owned Timer;
    // periodic refresh is the bridge's job (news/newsPoller.ts).
    ref.listen<int>(selectedTabProvider, (previous, next) {
      if (next == kActivityTabIndex) _requestNews();
    });
    if (!_requestedOnce) {
      _requestedOnce = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _requestNews());
    }

    final theme = Theme.of(context);
    final feed = ref.watch(newsFeedProvider);
    final heldCurrencies = _heldCurrencies(ref);

    final events = _filteredEvents(feed.events, heldCurrencies);
    final totalShown = events.length + feed.headlines.length;
    final rows = _capRows(events, feed.headlines);
    final hasMore = totalShown > rows.length;

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.newspaper_outlined, size: 16, color: theme.colorScheme.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text('News', style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700)),
                ),
                const FeatureInfoIcon(
                  title: 'News',
                  explanation:
                      'The economic calendar and headlines come from a third-party data source, not '
                      'your broker or MT5 -- see this feature\'s Settings entry for which one. Times are '
                      'shown in your device\'s local time zone.\n\n'
                      'The bridge refreshes this on its own schedule. If a refresh fails or the app '
                      'cannot reach the bridge, the panel keeps showing the last good reading, labelled '
                      'with how old it is, rather than going blank.\n\n'
                      'This panel is purely informational. Nothing here trades, warns, or blocks an '
                      'order -- opening a position ninety seconds before a high-impact release will not '
                      'be stopped by anything on this screen.\n\n'
                      'The filter icon narrows the CALENDAR to currencies you currently hold a position '
                      'in. Headlines are not tagged by currency on the wire, so they always show the '
                      'same broad feed regardless of the filter.',
                ),
                IconButton(
                  icon: Icon(_filtered ? Icons.filter_alt : Icons.filter_alt_off, size: 18),
                  tooltip: _filtered
                      ? 'Calendar filtered to your exposure — tap to show all currencies'
                      : 'Calendar showing all currencies — tap to filter to your exposure',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => setState(() => _filtered = !_filtered),
                ),
                IconButton(
                  icon: const Icon(Icons.refresh, size: 18),
                  tooltip: 'Refresh from the bridge',
                  visualDensity: VisualDensity.compact,
                  onPressed: _requestNews,
                ),
              ],
            ),
            if (feed.stale) ...[
              const SizedBox(height: 2),
              Text(
                'Last updated ${relativeTimeLabel(feed.fetchedAt)} — showing the most recent reading.',
                style: theme.textTheme.bodySmall?.copyWith(color: context.tokens.textSecondary),
              ),
            ],
            if (!feed.available)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  'News is not available from this bridge. Ask whoever runs it to configure a news '
                  'provider, or turn this off in Settings.',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                ),
              )
            else if (rows.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  _filtered
                      ? 'Nothing on the calendar for what you currently hold, and no headlines right '
                          'now. Tap the filter icon to show every currency\'s calendar.'
                      : 'Nothing on the calendar or in the headlines right now.',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                ),
              )
            else
              for (final row in rows)
                row.event != null ? CalendarEventRow(event: row.event!) : HeadlineRow(headline: row.headline!),
            if (hasMore)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('See all'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const NewsScreen())),
                ),
              ),
          ],
        ),
      ),
    );
  }

  void _requestNews() {
    final accountId = ref.read(dashboardProvider).selectedAccountId;
    ref.read(newsFeedProvider.notifier).requestNews(accountId: accountId);
  }

  /// Union of currencies every currently open position is exposed to
  /// (managed and unmanaged alike) -- the "filtered" mode's basis. Empty
  /// with nothing open, in which case filtering has nothing to narrow and
  /// the toggle behaves the same as show-all.
  Set<String> _heldCurrencies(WidgetRef ref) {
    final positions = ref.watch(dashboardProvider.select((s) => s.basketStatus?.positions ?? const []));
    final currencies = <String>{};
    for (final position in positions) {
      currencies.addAll(currenciesForSymbol(position.symbol));
    }
    return currencies;
  }

  List<CalendarEvent> _filteredEvents(List<CalendarEvent> events, Set<String> heldCurrencies) {
    if (!_filtered || heldCurrencies.isEmpty) return events;
    return events.where((e) => heldCurrencies.contains(e.currency)).toList();
  }

  List<_NewsRow> _capRows(List<CalendarEvent> events, List<Headline> headlines) {
    final rows = <_NewsRow>[for (final e in events) _NewsRow.event(e)];
    if (rows.length < _panelRowCap) {
      rows.addAll(headlines.take(_panelRowCap - rows.length).map(_NewsRow.headline));
    }
    return rows.take(_panelRowCap).toList();
  }
}

class _NewsRow {
  const _NewsRow.event(this.event) : headline = null;
  const _NewsRow.headline(this.headline) : event = null;

  final CalendarEvent? event;
  final Headline? headline;
}
