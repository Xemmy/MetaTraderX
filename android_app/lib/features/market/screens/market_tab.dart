import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/settings/feature_flags_providers.dart';
import '../../../core/settings/watchlist_repository.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/display_labels.dart';
import '../../../widgets/collapsible_section_card.dart';
import '../../../widgets/view_memory.dart';
import '../../../widgets/exp/exp_tab_headers.dart';
import '../../activity/screens/news_screen.dart';
import '../../activity/screens/structure_map_screen.dart';
import '../../activity/screens/tradingview_chart_screen.dart';
import 'market_sessions_screen.dart';

/// Market tab: one place to reach the read-only market context screens --
/// session clock, news, structure map, and a chart per watchlist pair.
///
/// Every row pushes an existing screen; nothing here is duplicated and
/// nothing trades. The Sessions, News and Structure Map rows follow the same
/// Settings flags as their other entry points.
class MarketTab extends ConsumerWidget {
  const MarketTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final flags = ref.watch(featureFlagsProvider);
    final symbols = ref.watch(watchlistProvider);

    void open(Widget screen) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));

    return SafeArea(
      // Resumes at the same scroll offset (and, through CollapsibleSectionCard,
      // with the same sections open) after a tab hop.
      child: RememberedScroll(
        id: 'market',
        builder: (context, controller) => ListView(
          controller: controller,
          padding: const EdgeInsets.all(16),
          children: [
            const ExpTabHeader(ExpTab.market),
            if (flags.showMarketSessions)
              _LinkTile(
                icon: Icons.schedule_outlined,
                title: 'Market Sessions',
                subtitle: 'Sydney, Tokyo, London, New York and overlaps',
                onTap: () => open(const MarketSessionsScreen()),
              ),
            if (flags.showNews)
              _LinkTile(
                icon: Icons.newspaper_outlined,
                title: 'News',
                subtitle: 'Economic calendar and headlines',
                onTap: () => open(const NewsScreen()),
              ),
            if (flags.showStructureMap)
              _LinkTile(
                icon: Icons.account_tree_outlined,
                title: 'Structure Map',
                subtitle: 'Multi-timeframe structure and points of interest',
                onTap: () => open(const StructureMapScreen()),
              ),
            CollapsibleSectionCard(
              accent: context.tokens.brand,
              icon: Icons.candlestick_chart_outlined,
              title: 'Charts',
              subtitle: symbols.isEmpty ? 'Add pairs in Analytics > Market Watch' : countOf(symbols.length, 'pair'),
              initiallyExpanded: true,
              children: [
                if (symbols.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: Text('Your Market Watch is empty. Add a pair in the Analytics tab to chart it here.'),
                  )
                else
                  for (final symbol in symbols)
                    ListTile(
                      key: ValueKey('market-chart-$symbol'),
                      dense: true,
                      leading: const Icon(Icons.show_chart, color: AppColors.categoryBlue),
                      title: Text(symbol),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => open(TradingViewChartScreen(symbol: symbol)),
                    ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _LinkTile extends StatelessWidget {
  const _LinkTile({required this.icon, required this.title, required this.subtitle, required this.onTap});

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        leading: Icon(icon, color: context.tokens.brand),
        title: Text(title),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.chevron_right),
        onTap: onTap,
      ),
    );
  }
}
