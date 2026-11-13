import 'package:android_app/core/models/trade_history.dart';
import 'package:android_app/core/utils/trade_history_stats.dart';
import 'package:flutter_test/flutter_test.dart';

TradeHistoryEntry _closed(double net, {String symbol = 'EURUSD', int ms = 1767225600000, int ticket = 1}) =>
    TradeHistoryEntry.fromJson({
      'ticket': ticket,
      'orderId': 'o$ticket',
      'symbol': symbol,
      'status': 'CLOSED',
      'timestamp': ms,
      'netRealizedPnl': net,
      'volume': 0.1,
    });

void main() {
  test('totals, win rate and averages over closed trades only', () {
    final filled = TradeHistoryEntry.fromJson({'ticket': 9, 'symbol': 'EURUSD', 'status': 'FILLED', 'timestamp': 1});
    final stats = TradeHistoryStats.from([_closed(30), _closed(-10, ticket: 2), _closed(10, ticket: 3), filled]);
    expect(stats.closedCount, 3);
    expect(stats.wins, 2);
    expect(stats.losses, 1);
    expect(stats.netPnl, 30);
    expect(stats.winRatePercent, closeTo(66.67, 0.01));
    expect(stats.averageWin, 20);
    expect(stats.averageLoss, 10);
  });

  test('empty window has no win rate or averages', () {
    final stats = TradeHistoryStats.from(const []);
    expect(stats.winRatePercent, isNull);
    expect(stats.averageWin, isNull);
    expect(stats.averageLoss, isNull);
  });

  test('groups by symbol and UTC day', () {
    final stats = TradeHistoryStats.from([
      _closed(5, symbol: 'XAUUSD'),
      _closed(-2, symbol: 'XAUUSD', ticket: 2),
      _closed(4, ticket: 3),
    ]);
    expect(stats.pnlBySymbol['XAUUSD'], 3);
    expect(stats.pnlBySymbol['EURUSD'], 4);
    expect(stats.pnlByDay.keys.single, '2026-01-01');
  });

  test('window drops older entries', () {
    final old = _closed(1, ms: 1000);
    final recent = _closed(2, ms: 5000, ticket: 2);
    final kept = tradeHistoryWindow([old, recent], DateTime.fromMillisecondsSinceEpoch(2000, isUtc: true));
    expect(kept.single.ticket, 2);
    expect(tradeHistoryWindow([old, recent], null), hasLength(2));
  });

  test('csv has a header and one row per closed trade', () {
    final csv = tradeHistoryCsv([_closed(12.5)]);
    final lines = csv.split('\n');
    expect(lines.first, startsWith('time_utc,symbol'));
    expect(lines, hasLength(2));
    expect(lines[1], contains('EURUSD'));
    expect(lines[1], endsWith('12.5'));
  });
}
