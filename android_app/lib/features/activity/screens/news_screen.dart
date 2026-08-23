import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/theme_context.dart';
import '../../../core/utils/symbol_currency.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../state/news_feed_provider.dart';
import '../widgets/news_rows.dart';

/// The full, uncapped news list -- opened from [NewsPanel]'s "See all".
/// Same filter (calendar narrowed to currencies the trader holds,
/// headlines always shown broad) as the panel, just with room for
/// everything the bridge's cache is currently holding.
class NewsScreen extends ConsumerStatefulWidget {
  const NewsScreen({super.key});

  @override
  ConsumerState<NewsScreen> createState() => _NewsScreenState();
}

class _NewsScreenState extends ConsumerState<NewsScreen> {
  bool _filtered = true;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final feed = ref.watch(newsFeedProvider);
    final positions = ref.watch(dashboardProvider.select((s) => s.basketStatus?.positions ?? const []));
    final heldCurrencies = <String>{for (final p in positions) ...currenciesForSymbol(p.symbol)};

    final events = _filtered && heldCurrencies.isNotEmpty
        ? feed.events.where((e) => heldCurrencies.contains(e.currency)).toList()
        : feed.events;

    return Scaffold(
      appBar: AppBar(
        title: const Text('News'),
        actions: [
          IconButton(
            icon: Icon(_filtered ? Icons.filter_alt : Icons.filter_alt_off),
            tooltip: _filtered
                ? 'Calendar filtered to your exposure — tap to show all currencies'
                : 'Calendar showing all currencies — tap to filter to your exposure',
            onPressed: () => setState(() => _filtered = !_filtered),
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh from the bridge',
            onPressed: () => ref.read(newsFeedProvider.notifier).requestNews(accountId: ref.read(dashboardProvider).selectedAccountId),
          ),
        ],
      ),
      body: SafeArea(
        child: !feed.available
            ? Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  'News is not available from this bridge. Ask whoever runs it to configure a news '
                  'provider.',
                  style: theme.textTheme.bodyMedium,
                ),
              )
            : ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (feed.stale)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(
                        'Last updated ${relativeTimeLabel(feed.fetchedAt)} — showing the most recent reading.',
                        style: theme.textTheme.bodySmall?.copyWith(color: context.tokens.textSecondary),
                      ),
                    ),
                  Text('Calendar', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 8),
                  if (events.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        _filtered
                            ? 'Nothing for what you currently hold. Tap the filter icon above to show '
                                'every currency.'
                            : 'Nothing on the calendar right now.',
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                      ),
                    )
                  else
                    for (final event in events) CalendarEventRow(event: event),
                  const SizedBox(height: 24),
                  Text('Headlines', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 8),
                  if (feed.headlines.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text('No headlines right now.', style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline)),
                    )
                  else
                    for (final headline in feed.headlines) HeadlineRow(headline: headline),
                  const SizedBox(height: 16),
                  Text(
                    'Purely informational — nothing here trades, warns, or blocks an order.',
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 24),
                ],
              ),
      ),
    );
  }
}
