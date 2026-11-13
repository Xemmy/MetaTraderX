import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/trade_history.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/format_money.dart';
import '../../../core/utils/trade_history_stats.dart';
import '../../../widgets/pnl_text.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../state/trade_history_provider.dart';

/// Closed trades from the bridge's trade journal for the selected account,
/// with totals, win rate, P&L by symbol and day, and a CSV copy.
class TradeHistoryScreen extends ConsumerStatefulWidget {
  const TradeHistoryScreen({super.key});

  @override
  ConsumerState<TradeHistoryScreen> createState() => _TradeHistoryScreenState();
}

enum _Range {
  day('24h', Duration(hours: 24)),
  week('7d', Duration(days: 7)),
  month('30d', Duration(days: 30)),
  all('All', null);

  const _Range(this.label, this.span);
  final String label;
  final Duration? span;
}

class _TradeHistoryScreenState extends ConsumerState<TradeHistoryScreen> {
  _Range _range = _Range.week;
  String? _symbol;
  bool _sendFailed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  void _refresh() {
    final accountId = ref.read(dashboardProvider).selectedAccountId;
    final sent = ref.read(tradeHistoryProvider.notifier).request(accountId: accountId);
    if (mounted) setState(() => _sendFailed = !sent);
  }

  @override
  Widget build(BuildContext context) {
    final history = ref.watch(tradeHistoryProvider);
    final selected = ref.watch(dashboardProvider.select((s) => s.selectedAccountId));
    final currency = ref.watch(dashboardProvider.select((s) => s.currency));
    final tokens = context.tokens;

    final forThisAccount = selected == null || history.accountId == selected || history.accountId.isEmpty;
    final all = forThisAccount ? history.entries : const <TradeHistoryEntry>[];
    final span = _range.span;
    final windowed = tradeHistoryWindow(all, span == null ? null : DateTime.now().toUtc().subtract(span));
    final symbols = {for (final e in windowed) if (e.isClosed) e.symbol}.toList()..sort();
    final shown = _symbol == null ? windowed : windowed.where((e) => e.symbol == _symbol).toList();
    final stats = TradeHistoryStats.from(shown);
    final closed = shown.where((e) => e.isClosed).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Trade history'),
        actions: [
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: _refresh),
          IconButton(
            tooltip: 'Copy as CSV',
            icon: const Icon(Icons.copy_all_outlined),
            onPressed: closed.isEmpty
                ? null
                : () async {
                    final messenger = ScaffoldMessenger.of(context);
                    await Clipboard.setData(ClipboardData(text: tradeHistoryCsv(closed)));
                    messenger.showSnackBar(SnackBar(content: Text('Copied ${closed.length} trades as CSV')));
                  },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Wrap(
            spacing: 8,
            children: [
              for (final r in _Range.values)
                ChoiceChip(label: Text(r.label), selected: _range == r, onSelected: (_) => setState(() => _range = r)),
            ],
          ),
          if (symbols.length > 1) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                ChoiceChip(label: const Text('All symbols'), selected: _symbol == null, onSelected: (_) => setState(() => _symbol = null)),
                for (final s in symbols)
                  ChoiceChip(label: Text(s), selected: _symbol == s, onSelected: (_) => setState(() => _symbol = s)),
              ],
            ),
          ],
          const SizedBox(height: 16),
          if (_sendFailed)
            Text('Could not ask the bridge for history. Check the connection and refresh.',
                style: TextStyle(color: tokens.negative))
          else if (closed.isEmpty)
            Text(
              all.isEmpty
                  ? 'No journaled trades yet for this account. Closed trades appear here after the bridge records them.'
                  : 'No closed trades in this range.',
              style: Theme.of(context).textTheme.bodyMedium,
            )
          else ...[
            _SummaryRow(label: 'Net P&L', child: PnlText(stats.netPnl, currency: currency)),
            _SummaryRow(label: 'Closed trades', child: Text('${stats.closedCount}')),
            _SummaryRow(
              label: 'Win rate',
              child: Text('${stats.winRatePercent!.toStringAsFixed(1)}%  (${stats.wins} W / ${stats.losses} L)'),
            ),
            if (stats.averageWin != null)
              _SummaryRow(label: 'Average win', child: Text(formatMoney(stats.averageWin!, currency))),
            if (stats.averageLoss != null)
              _SummaryRow(label: 'Average loss', child: Text(formatMoney(-stats.averageLoss!, currency))),
            const SizedBox(height: 16),
            Text('By symbol', style: Theme.of(context).textTheme.titleSmall),
            for (final entry in (stats.pnlBySymbol.entries.toList()..sort((a, b) => b.value.compareTo(a.value))))
              _SummaryRow(label: entry.key, child: PnlText(entry.value, currency: currency)),
            const SizedBox(height: 16),
            Text('By day (UTC)', style: Theme.of(context).textTheme.titleSmall),
            for (final entry in (stats.pnlByDay.entries.toList()..sort((a, b) => b.key.compareTo(a.key))))
              _SummaryRow(label: entry.key, child: PnlText(entry.value, currency: currency)),
            const SizedBox(height: 16),
            Text('Trades', style: Theme.of(context).textTheme.titleSmall),
            for (final e in closed)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text('${e.symbol}  #${e.ticket}'),
                subtitle: Text(e.timestamp.toLocal().toString().split('.').first),
                trailing: PnlText(e.netRealizedPnl!, currency: currency),
              ),
          ],
        ],
      ),
    );
  }
}

class _SummaryRow extends StatelessWidget {
  const _SummaryRow({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [Text(label), child],
      ),
    );
  }
}
