import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/emergency_halt.dart';
import '../../../core/models/market_regime.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/theme_context.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../providers/chart_trading_provider.dart';
import '../state/chart_order_draft.dart';
import '../state/chart_order_draft_notifier.dart';

/// Phase 13 Smart Market Regime Detection & 10% Hard Risk Guard: overlays
/// on top of TradingViewChartScreen's WebView, alongside ChartOrderOverlay
/// (see tradingview_chart_screen.dart). Purely a read/suggest surface -- it
/// never sends a trading command on its own; the Auto-Grid Suggestion chip
/// only pre-fills the Strategy X Grid draft the trader still has to review
/// and submit via ChartOrderOverlay/FloatingTradeBar, same as every other
/// on-chart draft field.
///
/// Three pieces, top to bottom: the Market Regime Badge (green Ranging /
/// red Trending, mt5_ea/MarketRegimeAnalyzer.mqh's classification), the
/// Auto-Grid Suggestion chip (only shown while the Grid strategy is active
/// and a live ATR reading exists), and a persistent "SAFETY: n% MAX
/// DRAWDOWN" badge, showing whatever ceiling the EA actually reports (80%
/// by default, or an explicit "KILL-SWITCH DISABLED" state at 0) rather
/// than a hardcoded figure -- which becomes a full-screen "TRADING HALTED"
/// lockout
/// overlay the instant the EA's hard equity kill-switch fires (see
/// safetyLockoutActiveProvider).
class SmartAnalysisPanel extends ConsumerWidget {
  const SmartAnalysisPanel({super.key, required this.symbol});

  final String symbol;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final regime = ref.watch(marketRegimeStatusProvider);
    final haltActive = ref.watch(safetyLockoutActiveProvider);
    final haltStatus = ref.watch(emergencyHaltStatusProvider);

    return Stack(
      children: [
        Positioned(
          top: 8,
          left: 8,
          right: 120, // stay clear of ChartOrderOverlay's top-right zoom/close controls
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _RegimeBadge(regime: regime, symbol: symbol),
              const SizedBox(height: 6),
              const _DrawdownGuardBadge(),
              _AutoGridSuggestionChip(regime: regime, symbol: symbol),
            ],
          ),
        ),
        if (haltActive && haltStatus != null) Positioned.fill(child: _TradingHaltedOverlay(status: haltStatus)),
      ],
    );
  }
}

class _RegimeBadge extends StatelessWidget {
  const _RegimeBadge({required this.regime, required this.symbol});

  final MarketRegimeStatus? regime;
  final String symbol;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final current = regime != null && regime!.symbol.toUpperCase() == symbol.toUpperCase() ? regime : null;

    if (current == null) {
      return _Badge(
        color: theme.colorScheme.surfaceContainerHighest,
        foreground: theme.colorScheme.onSurfaceVariant,
        icon: Icons.hourglass_empty,
        label: 'Regime: waiting for data',
      );
    }

    final safe = current.isSafeForGrid;
    return _Badge(
      color: safe ? context.tokens.positive : theme.colorScheme.error,
      foreground: AppColors.white,
      icon: safe ? Icons.grid_on : Icons.trending_up,
      label: safe
          ? 'Ranging Market -- Safe for Grid (ADX ${current.adx.toStringAsFixed(1)})'
          : 'Trending Market -- Pause Grid (ADX ${current.adx.toStringAsFixed(1)})',
    );
  }
}

class _DrawdownGuardBadge extends ConsumerWidget {
  const _DrawdownGuardBadge();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    // Reads the EA's own reported killSwitch group so the badge tracks a
    // trader's SET_EA_CONFIG change instead of a value baked in at build
    // time. Shows an unknown limit until the EA's first EA_CONFIG lands (never
    // a made-up 80, which on a 4% prop account claims 20x the real limit) -- a REPORTED 0 is a real "disabled" value, never
    // treated as unset (the "0 = ignore" landmine this plan fixes).
    final killSwitch = ref.watch(dashboardProvider.select((s) => s.eaConfig?.killSwitchEffective));
    if (killSwitch != null && killSwitch.disabled) {
      return _Badge(
        color: theme.colorScheme.errorContainer,
        foreground: theme.colorScheme.onErrorContainer,
        icon: Icons.shield_outlined,
        label: 'SAFETY: KILL-SWITCH DISABLED',
      );
    }
    return _Badge(
      color: theme.colorScheme.error,
      foreground: theme.colorScheme.onError,
      icon: Icons.shield,
      label: killSwitch == null
          ? 'SAFETY: LIMIT UNKNOWN'
          : 'SAFETY: ${killSwitch.maxDrawdownPercent.toStringAsFixed(0)}% MAX DRAWDOWN',
    );
  }
}

/// Only actionable while the Grid strategy is active on the chart draft
/// (see chart_order_draft.dart's ChartTradeStrategy) and a live ATR reading
/// exists for this symbol -- otherwise there is nothing to auto-fill.
class _AutoGridSuggestionChip extends ConsumerWidget {
  const _AutoGridSuggestionChip({required this.regime, required this.symbol});

  final MarketRegimeStatus? regime;
  final String symbol;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final draft = ref.watch(chartOrderDraftProvider);
    final current = regime != null && regime!.symbol.toUpperCase() == symbol.toUpperCase() ? regime : null;

    if (draft.strategy != ChartTradeStrategy.grid || current == null || current.atr <= 0) {
      return const SizedBox.shrink();
    }

    const atrMultiplier = 1.5;
    final gridStep = current.atr * atrMultiplier;

    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: ActionChip(
        avatar: const Icon(Icons.auto_awesome, size: 16),
        label: Text('Auto Grid Step: ${gridStep.toStringAsFixed(5)} (ATR x$atrMultiplier)'),
        backgroundColor: theme.colorScheme.primaryContainer,
        labelStyle: TextStyle(color: theme.colorScheme.onPrimaryContainer, fontSize: 12),
        onPressed: () {
          final mid = draft.rangeStart != null && draft.rangeEnd != null ? (draft.rangeStart! + draft.rangeEnd!) / 2 : null;
          if (mid == null) return;
          ref
              .read(chartOrderDraftProvider.notifier)
              .applyAtrGridSuggestion(atr: current.atr, referencePrice: mid, atrMultiplier: atrMultiplier);
        },
      ),
    );
  }
}

/// Phase RISK/13: the EA's hard equity kill-switch already force-closed
/// every position by the time this shows -- purely a "trading is locked
/// out, here's why" notice, same posture as SafetyLockoutBanner, but as a
/// full-screen overlay over the chart specifically (the trader can't keep
/// interacting with the order builder while locked out).
class _TradingHaltedOverlay extends StatelessWidget {
  const _TradingHaltedOverlay({required this.status});

  final EmergencyHaltStatus status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ColoredBox(
      color: AppColors.black87,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.dangerous, color: theme.colorScheme.error, size: 48),
              const SizedBox(height: 12),
              Text(
                'TRADING HALTED: ${status.maxDrawdownPercent.toStringAsFixed(0)}% DRAWDOWN REACHED',
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.white, fontWeight: FontWeight.bold, fontSize: 20),
              ),
              const SizedBox(height: 8),
              Text(
                'Equity ${status.equity.toStringAsFixed(2)} fell ${status.drawdownPercent.toStringAsFixed(1)}% below peak '
                '${status.peakEquity.toStringAsFixed(2)}. ${_positionsSummary(status)} '
                'New orders are blocked until the EA is restarted or the lockout is reset.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.white70, fontSize: 14),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Older EA builds never sent positionsHedged/positionsClosed, so both are
  /// null on this status -- describe the outcome only when the EA actually
  /// reported it, rather than asserting "force-closed" for a build that may
  /// have hedged instead.
  String _positionsSummary(EmergencyHaltStatus status) {
    final hedged = status.positionsHedged;
    final closed = status.positionsClosed;
    if (hedged == null && closed == null) {
      return 'Every owned position was hedged or force-closed by the EA kill-switch.';
    }
    final parts = <String>[];
    if ((hedged ?? 0) > 0) parts.add('$hedged hedged');
    if ((closed ?? 0) > 0) parts.add('$closed closed');
    if (parts.isEmpty) return 'No owned positions were open at the time.';
    return '${parts.join(', ')} by the EA kill-switch.';
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.color, required this.foreground, required this.icon, required this.label});

  final Color color;
  final Color foreground;
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: color,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: foreground, size: 14),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                style: TextStyle(color: foreground, fontSize: 11, fontWeight: FontWeight.bold),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
