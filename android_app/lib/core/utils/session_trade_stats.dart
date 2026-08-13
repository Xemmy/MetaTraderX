import '../models/account_snapshot.dart';
import '../models/trade_update.dart';

/// Session totals folded out of the retained TRADE_UPDATE window: realized
/// P&L, win rate, and execution latency.
///
/// Promoted out of `activity_tab.dart`'s private `_ActivityStats` once the
/// Dashboard's equity hero needed the same realized figure -- the same
/// "two near-identical private copies, merged" move already recorded in
/// `AppCard` and `MetricTile`'s doc comments. The Activity tab renders the
/// full set; the Dashboard reads [realizedPnl] and [closedCount] only.
///
/// **This is a session window, not a ledger.** It folds
/// [AccountSnapshot.recentTradeUpdates], which the snapshot caps at
/// [AccountSnapshot.maxRecentTradeUpdates] (50) and which starts empty on
/// every launch. Anything older than that window is simply not in these
/// numbers, so callers must label them as session-scoped rather than as an
/// account's lifetime performance.
class SessionTradeStats {
  const SessionTradeStats({
    required this.realizedPnl,
    required this.winRatePercent,
    required this.closedCount,
    required this.avgLatencyMs,
    required this.maxLatencyMs,
  });

  factory SessionTradeStats.from(List<TradeUpdatePayload> updates) {
    double realized = 0;
    int wins = 0;
    int closed = 0;
    final latencies = <int>[];

    for (final update in updates) {
      if (update.profit != null) realized += update.profit!;
      if (update.status == TradeStatus.closed) {
        closed++;
        if ((update.profit ?? 0) > 0) wins++;
      }
      if (update.latencyMs != null) latencies.add(update.latencyMs!);
    }

    final winRate = closed == 0 ? null : (wins / closed) * 100;
    final avgLatency = latencies.isEmpty ? null : latencies.reduce((a, b) => a + b) / latencies.length;
    final maxLatency = latencies.isEmpty ? null : latencies.reduce((a, b) => a > b ? a : b);

    return SessionTradeStats(
      realizedPnl: realized,
      winRatePercent: winRate,
      closedCount: closed,
      avgLatencyMs: avgLatency,
      maxLatencyMs: maxLatency,
    );
  }

  final double realizedPnl;

  /// Null when nothing has closed yet -- distinct from a genuine 0%.
  final double? winRatePercent;

  final int closedCount;
  final double? avgLatencyMs;
  final int? maxLatencyMs;

  /// True when no update in the window has closed, so [realizedPnl] is not
  /// yet saying anything. Lets a caller show "--" instead of a hollow 0.00.
  bool get hasClosedTrades => closedCount > 0;
}
