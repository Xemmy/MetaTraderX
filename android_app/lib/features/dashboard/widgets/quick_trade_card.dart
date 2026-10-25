import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/execute_order.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/settings/selected_symbol_provider.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/format_money.dart';
import '../../../core/utils/order_validation.dart';
import '../../../core/utils/price_format.dart';
import '../../../widgets/app_section_card.dart';
import '../../copy_trade/copy_trade_ui.dart';
import '../providers/dashboard_providers.dart';

/// Dashboard "Quick trade": a market order in one place. The stop loss is
/// required (the bridge rejects an order without one) and every order is
/// confirmed first. It sends through the same [DashboardNotifier.submitOrder]
/// as the Execution tab, so sizing copies, the bridge's pre-trade guards and
/// the order feedback snackbar all behave identically. SL and the optional TP
/// can be typed as a pips distance or as a $ amount (loss / profit at the
/// order's own lots); risk-% sizing and presets stay on the Execution tab.
class QuickTradeCard extends ConsumerStatefulWidget {
  const QuickTradeCard({super.key});

  @override
  ConsumerState<QuickTradeCard> createState() => _QuickTradeCardState();
}

class _QuickTradeCardState extends ConsumerState<QuickTradeCard> {
  final _lots = TextEditingController(text: '0.10');
  final _slPips = TextEditingController();
  final _tp = TextEditingController();
  bool _money = false;
  String? _error;

  @override
  void dispose() {
    _lots.dispose();
    _slPips.dispose();
    _tp.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final connected = ref.watch(
      dashboardProvider.select((s) => s.connectionStatus == WebSocketConnectionStatus.connected),
    );
    final catalog = ref.watch(dashboardProvider.select((s) => s.symbolCatalog));
    final current = ref.watch(dashboardProvider.select((s) => s.symbolInfo?.name));
    final picked = ref.watch(selectedSymbolProvider);
    final options = <String>{
      if (picked != null) picked,
      if (current != null && current.isNotEmpty) current,
      for (final s in catalog.symbols) s.broker,
    }.toList();
    final symbol = picked ?? (options.isEmpty ? null : options.first);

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
                  onChanged: (v) => ref.read(selectedSymbolProvider.notifier).state = v,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(flex: 3, child: _field(const Key('quickTradeLots'), _lots, 'Lots')),
              const SizedBox(width: AppSpacing.sm),
              Expanded(flex: 3, child: _field(const Key('quickTradeSl'), _slPips, _money ? r'SL ($)' : 'SL (pips)')),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                flex: 3,
                child: _field(const Key('quickTradeTp'), _tp, _money ? r'TP ($, opt.)' : 'TP (pips, opt.)'),
              ),
            ],
          ),
          AppSpacing.gapXs,
          SegmentedButton<bool>(
            key: const Key('quickTradeUnit'),
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: false, label: Text('Pips')),
              ButtonSegment(value: true, label: Text(r'$ amount')),
            ],
            selected: {_money},
            onSelectionChanged: (s) => setState(() {
              _money = s.first;
              _error = null;
            }),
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
            r'Stop loss is required and every order asks you to confirm. With $ amount, SL/TP are the loss/profit at your lots. Risk-% sizing is on the Execution tab.',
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

  static String _fmt(double v) => trimDecimals(v, 5);

  Future<void> _submit(OrderSide side) async {
    setState(() => _error = null);
    final state = ref.read(dashboardProvider);
    final symbol = ref.read(selectedSymbolProvider) ?? state.symbolInfo?.name ?? state.symbolCatalog.symbols.firstOrNull?.broker;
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
    final unitLabel = _money ? r'$' : 'pips';
    final slInput = double.tryParse(_slPips.text.trim());
    if (slInput == null || slInput <= 0) {
      setState(() => _error = 'SL ($unitLabel) must be a positive number');
      return;
    }
    final tpText = _tp.text.trim();
    double? tpInput;
    if (tpText.isNotEmpty) {
      tpInput = double.tryParse(tpText);
      if (tpInput == null || tpInput <= 0) {
        setState(() => _error = 'TP ($unitLabel) must be a positive number');
        return;
      }
    }

    final double? stopLossOrNull;
    double? takeProfit;
    if (_money) {
      stopLossOrNull = stopLossPriceFromMoney(
        side: side,
        money: slInput,
        lots: lots,
        tickValue: symbolInfo.tickValue,
        tickSize: symbolInfo.tickSize,
        bid: tick.bid,
        ask: tick.ask,
      );
      if (tpInput != null) {
        takeProfit = takeProfitPriceFromMoney(
          side: side,
          money: tpInput,
          lots: lots,
          tickValue: symbolInfo.tickValue,
          tickSize: symbolInfo.tickSize,
          bid: tick.bid,
          ask: tick.ask,
        );
        if (takeProfit == null) {
          setState(() => _error = 'Cannot convert the TP amount to a price for $symbol (no tick value yet)');
          return;
        }
      }
    } else {
      stopLossOrNull = stopLossPriceFromPoints(
        side: side,
        points: slInput,
        point: symbolInfo.pipSize,
        bid: tick.bid,
        ask: tick.ask,
      );
      if (tpInput != null) {
        takeProfit = takeProfitPriceFromPoints(
          side: side,
          points: tpInput,
          point: symbolInfo.pipSize,
          bid: tick.bid,
          ask: tick.ask,
        );
      }
    }
    if (stopLossOrNull == null) {
      setState(() => _error = 'Cannot convert the SL amount to a price for $symbol (no tick value yet)');
      return;
    }
    final stopLoss = stopLossOrNull;
    final slError = validateStopLossPrice(side: side, stopLossPrice: stopLoss, bid: tick.bid, ask: tick.ask);
    if (slError != null) {
      setState(() => _error = slError);
      return;
    }
    final tpError = validateTakeProfitPrice(side: side, takeProfitPrice: takeProfit, bid: tick.bid, ask: tick.ask);
    if (tpError != null) {
      setState(() => _error = tpError);
      return;
    }

    final label = '${side.wireValue} ${lots.toStringAsFixed(2)} $symbol';
    final currency = state.currency;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('$label?'),
        content: Text(
          'Market order, stop loss ${_fmt(stopLoss)} '
          '(${_money ? '${formatMoney(slInput, currency)} loss' : '${_fmt(slInput)} pips away'})'
          '${takeProfit == null ? '' : ', take profit ${_fmt(takeProfit)} (${_money ? '${formatMoney(tpInput!, currency)} profit' : '${_fmt(tpInput!)} pips away'})'}.',
        ),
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
          takeProfit: takeProfit,
          price: side == OrderSide.buy ? tick.ask : tick.bid,
          copy: copy,
        );
    if (orderId == null) setState(() => _error = 'Order was not sent -- check the connection.');
  }
}
