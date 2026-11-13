import '../models/trade_history.dart';

/// Totals over the closed trades of a [TradeHistory] window.
class TradeHistoryStats {
  const TradeHistoryStats({
    required this.closedCount,
    required this.wins,
    required this.losses,
    required this.netPnl,
    required this.grossWin,
    required this.grossLoss,
    required this.pnlBySymbol,
    required this.pnlByDay,
  });

  factory TradeHistoryStats.from(Iterable<TradeHistoryEntry> entries) {
    var wins = 0;
    var losses = 0;
    var net = 0.0;
    var grossWin = 0.0;
    var grossLoss = 0.0;
    final bySymbol = <String, double>{};
    final byDay = <String, double>{};
    var closed = 0;
    for (final e in entries) {
      if (!e.isClosed) continue;
      final pnl = e.netRealizedPnl!;
      closed++;
      net += pnl;
      if (pnl > 0) {
        wins++;
        grossWin += pnl;
      } else if (pnl < 0) {
        losses++;
        grossLoss += -pnl;
      }
      bySymbol[e.symbol] = (bySymbol[e.symbol] ?? 0) + pnl;
      final d = e.timestamp.toUtc();
      final day = '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      byDay[day] = (byDay[day] ?? 0) + pnl;
    }
    return TradeHistoryStats(
      closedCount: closed,
      wins: wins,
      losses: losses,
      netPnl: net,
      grossWin: grossWin,
      grossLoss: grossLoss,
      pnlBySymbol: bySymbol,
      pnlByDay: byDay,
    );
  }

  final int closedCount;
  final int wins;
  final int losses;
  final double netPnl;
  final double grossWin;
  final double grossLoss;
  final Map<String, double> pnlBySymbol;

  /// Net P&L per UTC day, keyed `YYYY-MM-DD`.
  final Map<String, double> pnlByDay;

  /// Share of closed trades that made money, 0-100. Null with no closed trades.
  double? get winRatePercent => closedCount == 0 ? null : wins * 100 / closedCount;

  double? get averageWin => wins == 0 ? null : grossWin / wins;
  double? get averageLoss => losses == 0 ? null : grossLoss / losses;
}

/// The entries at or after [since] (all of them when null).
List<TradeHistoryEntry> tradeHistoryWindow(Iterable<TradeHistoryEntry> entries, DateTime? since) =>
    entries.where((e) => since == null || !e.timestamp.isBefore(since)).toList();

/// CSV of the closed entries, one row per trade, header first.
String tradeHistoryCsv(Iterable<TradeHistoryEntry> entries) {
  final rows = <String>['time_utc,symbol,ticket,volume,price,profit,commission,swap,net'];
  for (final e in entries) {
    if (!e.isClosed) continue;
    String f(double? v) => v == null ? '' : v.toString();
    final symbol = e.symbol.contains(',') ? '"${e.symbol}"' : e.symbol;
    rows.add([
      e.timestamp.toUtc().toIso8601String(),
      symbol,
      e.ticket,
      f(e.volume),
      f(e.price),
      f(e.profit),
      f(e.commission),
      f(e.swap),
      f(e.netRealizedPnl),
    ].join(','));
  }
  return rows.join('\n');
}
