import 'package:flutter/material.dart';

import '../../../core/models/strategy_recommendation.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/theme/theme_context.dart';

/// Smart Strategy Recommendation Engine, app side: the pre-trade card
/// pinned above the deployment tabs. Shows the bridge's read of the current
/// market (Ranging vs. Trending, with the raw ADX behind it), which
/// strategy it suggests, how much of the hard account drawdown limit is
/// still available, and -- when it is steering the trader away from a grid
/// -- an explicit override.
///
/// Advice only. Nothing here submits, sizes, or blocks an order: the tabs
/// below stay fully usable whatever the verdict says, and the override
/// exists precisely because a Trending market is not a reason to forbid a
/// grid outright (a range placed clear of current price still deploys, as a
/// Dormant/Pending grid the EA holds until price arrives and ADX has cooled
/// -- see vps_bridge/src/risk/gridRiskGuard.ts's checkMarketRegimeForGrid).
class RecommendationCard extends StatelessWidget {
  const RecommendationCard({
    super.key,
    required this.recommendation,
    required this.symbol,
    required this.overridden,
    required this.onOverride,
    required this.onRestore,
    required this.onRefresh,
    required this.onOpenGridTab,
    required this.onOpenMarketOrderTab,
    this.showStrategyTabs = true,
  });

  /// Null until the first REGIME_SNAPSHOT reply lands (or forever, if the
  /// bridge never answers) -- rendered as a neutral "analyzing" state
  /// rather than a recommendation.
  final StrategyRecommendation? recommendation;

  /// Symbol the screen is currently analyzing, used to ignore a reply that
  /// arrives after the trader switched markets.
  final String? symbol;

  /// True once the trader has explicitly chosen the grid despite a
  /// Trending verdict. Suppresses the warning styling everywhere.
  final bool overridden;

  final VoidCallback onOverride;
  final VoidCallback onRestore;
  final VoidCallback onRefresh;
  final VoidCallback onOpenGridTab;
  final VoidCallback onOpenMarketOrderTab;

  /// False when the Strategy X Grid tab is hidden entirely (Settings tab's
  /// showStrategyXMode flag) -- the card then drops its tab-switching
  /// actions, since there is only one tab to be on.
  final bool showStrategyTabs;

  /// The reply matches what's on screen. A snapshot for a different symbol
  /// is stale by definition -- the trader retyped the market while it was
  /// in flight -- and must not be presented as this market's verdict.
  StrategyRecommendation? get _current {
    final data = recommendation;
    final active = symbol?.trim();
    if (data == null) return null;
    if (active == null || active.isEmpty) return data;
    return data.symbol.trim().toUpperCase() == active.toUpperCase() ? data : null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final data = _current;
    final style = _CardStyle.forRecommendation(theme, context.tokens, data, overridden: overridden);

    return Card(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      color: style.background,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: style.border, width: 1.5),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(style.icon, color: style.accent, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    style.headline,
                    style: theme.textTheme.titleSmall?.copyWith(color: style.accent, fontWeight: FontWeight.bold),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.refresh, size: 20),
                  tooltip: 'Re-analyze market',
                  onPressed: onRefresh,
                ),
              ],
            ),
            if (data != null) ...[
              const SizedBox(height: 4),
              Text(data.message, style: theme.textTheme.bodySmall),
              const SizedBox(height: 8),
              _MetricsRow(data: data),
            ] else ...[
              const SizedBox(height: 4),
              Text(
                symbol == null || symbol!.trim().isEmpty
                    ? 'Waiting for the active symbol before analyzing the market.'
                    : 'Analyzing $symbol -- waiting for the bridge\'s market-regime reading.',
                style: theme.textTheme.bodySmall,
              ),
            ],
            if (data != null && data.hasVerdict) ...[
              const SizedBox(height: 4),
              _Actions(
                data: data,
                overridden: overridden,
                showStrategyTabs: showStrategyTabs,
                onOverride: onOverride,
                onRestore: onRestore,
                onOpenGridTab: onOpenGridTab,
                onOpenMarketOrderTab: onOpenMarketOrderTab,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// ADX / ATR / drawdown headroom, i.e. the raw numbers behind the verdict.
/// Shown so the trader can sanity-check the recommendation rather than
/// having to take it on faith.
class _MetricsRow extends StatelessWidget {
  const _MetricsRow({required this.data});

  final StrategyRecommendation data;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final remaining = data.risk.remainingDrawdownPercent;

    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        if (data.adxValue != null) _Chip(label: 'ADX ${data.adxValue!.toStringAsFixed(1)}'),
        if (data.atr != null && data.atr! > 0) _Chip(label: 'ATR ${data.atr!.toStringAsFixed(5)}'),
        if (data.risk.drawdownGuardDisabled)
          _Chip(
            label: 'Kill-switch OFF -- sizing uncapped',
            color: theme.colorScheme.errorContainer,
            foreground: theme.colorScheme.onErrorContainer,
          )
        else
          _Chip(
            label: remaining == null || !data.risk.ceilingKnown
                ? 'Max risk ${data.risk.suggestedMaxRiskPercent.toStringAsFixed(1)}%'
                : 'Drawdown left ${remaining.toStringAsFixed(1)}% of ${data.risk.maxAccountDrawdownPercent.toStringAsFixed(0)}%',
          ),
        if (data.stale)
          _Chip(
            label: 'Stale reading',
            color: theme.colorScheme.errorContainer,
            foreground: theme.colorScheme.onErrorContainer,
          ),
      ],
    );
  }
}

class _Actions extends StatelessWidget {
  const _Actions({
    required this.data,
    required this.overridden,
    required this.showStrategyTabs,
    required this.onOverride,
    required this.onRestore,
    required this.onOpenGridTab,
    required this.onOpenMarketOrderTab,
  });

  final StrategyRecommendation data;
  final bool overridden;
  final bool showStrategyTabs;
  final VoidCallback onOverride;
  final VoidCallback onRestore;
  final VoidCallback onOpenGridTab;
  final VoidCallback onOpenMarketOrderTab;

  @override
  Widget build(BuildContext context) {
    if (!showStrategyTabs) return const SizedBox.shrink();

    if (data.recommended == RecommendedStrategy.gridStrategyX) {
      return Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          icon: const Icon(Icons.grid_on, size: 18),
          label: const Text('Open Grid'),
          onPressed: onOpenGridTab,
        ),
      );
    }

    // Pullback recommended: the primary action points at the Market Order
    // tab, which is where a pullback entry is actually placed by hand --
    // this build ships no automated Strategy Y module, and the card says so
    // rather than implying a "Deploy Pullback" button exists somewhere.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Pullback entries are placed by hand on the Market Order tab -- there is no automated '
          'Strategy Y deployment in this build.',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(fontStyle: FontStyle.italic),
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 4,
          children: [
            TextButton.icon(
              icon: const Icon(Icons.trending_up, size: 18),
              label: const Text('Open Market Order'),
              onPressed: onOpenMarketOrderTab,
            ),
            if (overridden)
              TextButton.icon(
                icon: const Icon(Icons.undo, size: 18),
                label: const Text('Restore advice'),
                onPressed: onRestore,
              )
            else
              TextButton.icon(
                icon: const Icon(Icons.warning_amber_rounded, size: 18),
                label: const Text('Deploy grid anyway'),
                onPressed: onOverride,
              ),
          ],
        ),
        if (overridden)
          Text(
            'Override active -- the grid tab is unlocked. A range placed clear of current price '
            'deploys as a Dormant/Pending grid: the EA holds every leg until price reaches it and '
            'the trend has cooled.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
      ],
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, this.color, this.foreground});

  final String label;
  final Color? color;
  final Color? foreground;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color ?? theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(color: foreground ?? theme.colorScheme.onSurfaceVariant),
      ),
    );
  }
}

/// Colour/icon/headline for each verdict, kept in one place so the card and
/// the tab decorations below it can't drift apart. `tokens.brand` (not
/// `tokens.negative`) for the Trending case on purpose: a grid in a trend is
/// a caution, not a failure, and red is already spoken for by the hard
/// drawdown lockout.
class _CardStyle {
  const _CardStyle({
    required this.accent,
    required this.background,
    required this.border,
    required this.icon,
    required this.headline,
  });

  final Color accent;
  final Color background;
  final Color border;
  final IconData icon;
  final String headline;

  static _CardStyle forRecommendation(
    ThemeData theme,
    AppTokens tokens,
    StrategyRecommendation? data, {
    required bool overridden,
  }) {
    if (data == null || !data.hasVerdict) {
      return _CardStyle(
        accent: theme.colorScheme.onSurfaceVariant,
        background: theme.colorScheme.surfaceContainerHighest,
        border: theme.colorScheme.outlineVariant,
        icon: Icons.hourglass_empty,
        headline: 'Analyzing market conditions',
      );
    }

    if (data.recommended == RecommendedStrategy.gridStrategyX) {
      return _CardStyle(
        accent: tokens.positive,
        background: tokens.fillOf(tokens.positive),
        border: tokens.strokeOf(tokens.positive),
        icon: Icons.grid_on,
        headline: 'Ranging market -- Grid recommended',
      );
    }

    return _CardStyle(
      accent: tokens.brand,
      background: tokens.fillOf(tokens.brand),
      border: tokens.strokeOf(tokens.brand),
      icon: overridden ? Icons.lock_open : Icons.warning_amber_rounded,
      headline: overridden
          ? 'Trending market -- grid override active'
          : 'Trending market -- Pullback recommended',
    );
  }
}
