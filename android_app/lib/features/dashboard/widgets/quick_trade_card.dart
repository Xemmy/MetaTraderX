import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/execute_order.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/order_validation.dart';
import '../../../widgets/app_section_card.dart';
import '../../copy_trade/copy_trade_ui.dart';
import '../providers/dashboard_providers.dart';

/// Dashboard "Quick trade": a market order in one place. The stop loss is
/// required (the bridge rejects an order without one) and every order is
/// confirmed first. It sends through the same [DashboardNotifier.submitOrder]
/// as the Execution tab, so sizing copies, the bridge's pre-trade guards and
/// the order feedback snackbar all behave identically. Take profit, risk-%
/// sizing and presets stay on the Execution tab.
class QuickTradeCard extends ConsumerStatefulWidget {
  const QuickTradeCard({super.key});

  @override
  ConsumerState<QuickTradeCard> createState() => _QuickTradeCardState();
}

class _QuickTradeCardState extends ConsumerState<QuickTradeCard> {
  final _lots = TextEditingController(text: '0.10');
  final _slPips = TextEditingController();
  String? _symbol;
  String? _error;

  @override
  void dispose() {
    _lots.dispose();
    _slPips.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final connected = ref.watch(
      dashboardProvider.select((s) => s.connectionStatus == WebSocketConnectionStatus.connected),
    );
    final catalog = ref.watch(dashboardProvider.select((s) => s.symbolCatalog));
    final current = ref.watch(dashboardProvider.select((s) => s.symbolInfo?.name));
    final options = <String>{
      if (_symbol != null) _symbol!,
      if (current != null && current.isNotEmpty) current,
      for (final s in catalog.symbols) s.broker,
    }.toList();
    final symbol = _symbol ?? (options.isEmpty ? null : options.first);

    return AppSectionCard(
      title: 'Quick trade',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 5,
                child: DropdownButtonFormField<String>(
                  // Re-keyed on the shown symbol: initialValue is only read on creation,
                  // and the catalog can arrive after the first frame.
                  key: ValueKey('quickTradeSymbol-$symbol'),
                  initialValue: symbol,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Symbol', isDense: true),
                  items: [for (final o in options) DropdownMenuItem(value: o, child: Text(o))],
                  onChanged: (v) => setState(() => _symbol = v),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(flex: 3, child: _field(const Key('quickTradeLots'), _lots, 'Lots')),
              const SizedBox(width: AppSpacing.sm),
              Expanded(flex: 3, child: _field(const Key('quickTradeSl'), _slPips, 'SL (pips)')),
            ],
          ),
          if (_error != null) ...[
            AppSpacing.gapXs,
            Text(_error!, key: const Key('quickTradeError'), style: TextStyle(color: context.tokens.negative)),
          ],
          AppSpacing.gapMd,
          Row(
            children: [
              Expanded(
                child: FilledButton(
                  key: const Key('quickTradeBuy'),
                  style: FilledButton.styleFrom(backgroundColor: context.tokens.positive),
                  onPressed: connected ? () => _submit(OrderSide.buy) : null,
                  child: const Text('BUY'),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: FilledButton(
                  key: const Key('quickTradeSell'),
                  style: FilledButton.styleFrom(backgroundColor: context.tokens.negative),
                  onPressed: connected ? () => _submit(OrderSide.sell) : null,
                  child: const Text('SELL'),
                ),
              ),
            ],
          ),
          AppSpacing.gapXs,
          Text(
            'Stop loss is required and every order asks you to confirm. Take profit and risk-% sizing are on the Execution tab.',
            style: context.text.bodySmall,
          ),
        ],
      ),
    );
  }

  Widget _field(Key key, TextEditingController controller, String label) => TextField(
        key: key,
        controller: controller,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
        decoration: InputDecoration(labelText: label, isDense: true),
      );

  Future<void> _submit(OrderSide side) async {
    setState(() => _error = null);
    final state = ref.read(dashboardProvider);
    final symbol = _symbol ?? state.symbolInfo?.name ?? state.symbolCatalog.symbols.firstOrNull?.broker;
    if (symbol == null || symbol.isEmpty) {
      setState(() => _error = 'Choose a symbol first');
      return;
    }
    final symbolInfo = state.symbolInfoForSymbol(symbol);
    final tick = state.tickForSymbol(symbol);
    if (symbolInfo == null || tick == null) {
      setState(() => _error = 'No price for $symbol yet -- try again in a moment');
      return;
    }
    final lots = double.tryParse(_lots.text.trim());
    if (lots == null || lots <= 0) {
      setState(() => _error = 'Lots must be a positive number');
      return;
    }
    final slPips = double.tryParse(_slPips.text.trim());
    if (slPips == null || slPips <= 0) {
      setState(() => _error = 'SL (pips) must be a positive number');
      return;
    }
    final stopLoss = stopLossPriceFromPoints(
      side: side,
      points: slPips,
      point: symbolInfo.pipSize,
      bid: tick.bid,
      ask: tick.ask,
    );
    final slError = validateStopLossPrice(side: side, stopLossPrice: stopLoss, bid: tick.bid, ask: tick.ask);
    if (slError != null) {
      setState(() => _error = slError);
      return;
    }

    final label = '${side.wireValue} ${lots.toStringAsFixed(2)} $symbol';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('$label?'),
        content: Text('Market order, stop loss ${stopLoss.toStringAsFixed(5).replaceFirst(RegExp(r'0+$'), '')} '
            '($slPips pips away).'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(
            key: const Key('quickTradeConfirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(side.wireValue),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    // Copies are planned from the same lots and confirmed account by account,
    // exactly as the Execution tab does.
    final copy = planCopyFor(ref, sourceVolume: lots, hasReferencePrice: true);
    if (!await confirmCopyPlan(context, copy, title: label)) return;
    if (!mounted) return;

    final orderId = ref.read(dashboardProvider.notifier).submitOrder(
          symbol: symbol,
          side: side,
          volume: lots,
          stopLoss: stopLoss,
          price: side == OrderSide.buy ? tick.ask : tick.bid,
          copy: copy,
        );
    if (orderId == null) setState(() => _error = 'Order was not sent -- check the connection.');
  }
}
