import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/broker_symbol.dart';
import '../../../core/models/execute_order.dart';
import '../../../core/models/execution_preset.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/settings/execution_preset_repository.dart';
import '../../../core/settings/feature_flags_providers.dart';
import '../../../core/utils/order_validation.dart';
import '../../../widgets/risk_preview_widget.dart';
import '../../dashboard/providers/dashboard_providers.dart';

/// Command Bar Execution screen: a compact, single-screen order ticket
/// (symbol, strategy, lots, SL/TP in pips with live price translation, a
/// Cumulative Risk Preview, and two-tap BUY/SELL) that trades directly off
/// a manually entered lot size, unlike the Market Order tab's risk-percent
/// -> calculated-lot-size flow. Sent through the same EXECUTE_ORDER.volume
/// wire field either way -- BridgeEA.mq5's InpVolumeIsRiskPercent input
/// decides whether that field means lots or risk %, so this screen assumes
/// the connected EA is configured for literal lots.
///
/// Battery/perf note: nothing here calls setState() in response to a live
/// tick. The Bid/Ask row, the Spread/Floating-PnL row, and the calculated
/// SL/TP price labels are each their own small [Consumer] (Riverpod's
/// equivalent of a ValueListenableBuilder -- only the widget that actually
/// calls `ref.watch` rebuilds), so a WebSocket tick only repaints those few
/// Text widgets, never the whole screen.
class CommandBarScreen extends ConsumerStatefulWidget {
  const CommandBarScreen({super.key, this.onOpenGridTab, this.onOpenScalpingTab});

  /// Jumps to the Strategy X Grid / Scalping tabs when either is available
  /// (Dynamic Visibility Engine flag on) -- surfaced from the Advanced
  /// Parameters panel rather than duplicated here.
  final VoidCallback? onOpenGridTab;
  final VoidCallback? onOpenScalpingTab;

  @override
  ConsumerState<CommandBarScreen> createState() => _CommandBarScreenState();
}

class _CommandBarScreenState extends ConsumerState<CommandBarScreen> {
  final _lotsController = TextEditingController();
  final _slPipsController = TextEditingController();
  final _tpPipsController = TextEditingController();
  final _commentController = TextEditingController();

  String _symbol = '';
  ExecutionStrategy _strategy = ExecutionStrategy.scalper;
  bool _advancedExpanded = false;
  bool _broadcast = false;
  bool _submitting = false;
  String? _submitError;
  String? _subscribedSymbol;

  @override
  void initState() {
    super.initState();
    final state = ref.read(dashboardProvider);
    _symbol = state.symbolInfo?.name ?? '';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadPresetForSymbol(_symbol, persistPrevious: false);
      _syncSymbolSubscription();
    });
  }

  @override
  void dispose() {
    _lotsController.dispose();
    _slPipsController.dispose();
    _tpPipsController.dispose();
    _commentController.dispose();
    super.dispose();
  }

  void _syncSymbolSubscription() {
    if (!mounted) return;
    final typed = _symbol.trim();
    if (typed.isEmpty || typed == _subscribedSymbol) return;
    final sent = ref.read(dashboardProvider.notifier).subscribeToSymbols([typed]);
    if (!sent) return;
    setState(() => _subscribedSymbol = typed);
  }

  /// Loads [symbol]'s saved preset (or the 10-pip-SL default when it has
  /// never been saved) into the fields -- Local Persistence's "switching
  /// symbols instantly loads their last saved preset". Persists the
  /// outgoing symbol's current field values first, unless this is the very
  /// first load (nothing to persist yet).
  void _loadPresetForSymbol(String symbol, {String? previousSymbol, bool persistPrevious = true}) {
    if (persistPrevious && previousSymbol != null && previousSymbol.isNotEmpty) {
      _savePreset(previousSymbol);
    }
    final preset = ref.read(executionPresetsProvider.notifier).forSymbol(symbol);
    setState(() {
      _strategy = preset.strategy;
      _lotsController.text = _formatLots(preset.lots);
      _slPipsController.text = _formatPips(preset.stopLossPips);
      _tpPipsController.text = _formatPips(preset.takeProfitPips);
    });
  }

  void _savePreset(String symbol) {
    if (symbol.trim().isEmpty) return;
    final lots = double.tryParse(_lotsController.text.trim());
    final sl = double.tryParse(_slPipsController.text.trim());
    final tp = double.tryParse(_tpPipsController.text.trim());
    ref.read(executionPresetsProvider.notifier).save(
          symbol,
          ExecutionPreset(
            strategy: _strategy,
            lots: lots ?? 0.10,
            stopLossPips: sl ?? ExecutionPreset.defaultStopLossPips,
            takeProfitPips: tp ?? 20.0,
          ),
        );
  }

  void _onSymbolChanged(String newSymbol) {
    if (newSymbol == _symbol) return;
    final previous = _symbol;
    setState(() => _symbol = newSymbol);
    _loadPresetForSymbol(newSymbol, previousSymbol: previous);
    _syncSymbolSubscription();
  }

  String _formatLots(double value) => value.toStringAsFixed(2);
  String _formatPips(double value) => value % 1 == 0 ? value.toStringAsFixed(0) : value.toStringAsFixed(1);

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncSymbolSubscription());
    final flags = ref.watch(featureFlagsProvider);

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _SymbolAndStatusRow(symbol: _symbol, onSymbolChanged: _onSymbolChanged),
            const SizedBox(height: 8),
            _BidAskRow(symbol: _symbol),
            const Divider(height: 24),
            Text('EXECUTION PRESETS', style: Theme.of(context).textTheme.labelMedium),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: DropdownButtonFormField<ExecutionStrategy>(
                    initialValue: _strategy,
                    decoration: const InputDecoration(labelText: 'Strategy', isDense: true),
                    items: [
                      for (final s in ExecutionStrategy.values) DropdownMenuItem(value: s, child: Text(s.label)),
                    ],
                    onChanged: (value) {
                      if (value == null) return;
                      setState(() => _strategy = value);
                      _savePreset(_symbol);
                    },
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _lotsController,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Lots', isDense: true),
                    onChanged: (_) {
                      setState(() {});
                      _savePreset(_symbol);
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _PipsWithPriceField(
                    controller: _slPipsController,
                    label: 'SL (Pips)',
                    symbol: _symbol,
                    isStopLoss: true,
                    onChanged: () {
                      setState(() {});
                      _savePreset(_symbol);
                    },
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _PipsWithPriceField(
                    controller: _tpPipsController,
                    label: 'TP (Pips)',
                    symbol: _symbol,
                    isStopLoss: false,
                    onChanged: () {
                      setState(() {});
                      _savePreset(_symbol);
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _RiskPreviewSection(symbol: _symbol, strategy: _strategy, lotsController: _lotsController, slPipsController: _slPipsController),
            const SizedBox(height: 12),
            if (_submitError != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(_submitError!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            _BuySellButtons(
              symbol: _symbol,
              submitting: _submitting,
              onBuy: () => _submit(OrderSide.buy),
              onSell: () => _submit(OrderSide.sell),
            ),
            const SizedBox(height: 12),
            _AdvancedParametersPanel(
              expanded: _advancedExpanded,
              onExpansionChanged: (expanded) => setState(() => _advancedExpanded = expanded),
              commentController: _commentController,
              broadcast: _broadcast,
              onBroadcastChanged: flags.enableTradeCopierBroadcast ? (v) => setState(() => _broadcast = v) : null,
              onOpenGridTab: widget.onOpenGridTab,
              onOpenScalpingTab: widget.onOpenScalpingTab,
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _submit(OrderSide side) async {
    setState(() => _submitError = null);
    final symbol = _symbol.trim();
    if (symbol.isEmpty) {
      setState(() => _submitError = 'Choose a symbol first');
      return;
    }
    final lots = double.tryParse(_lotsController.text.trim());
    if (lots == null || lots <= 0) {
      setState(() => _submitError = 'Lots must be a positive number');
      return;
    }
    final slPips = double.tryParse(_slPipsController.text.trim());
    if (slPips == null || slPips <= 0) {
      setState(() => _submitError = 'SL (pips) must be a positive number');
      return;
    }
    final tpPips = double.tryParse(_tpPipsController.text.trim());

    final state = ref.read(dashboardProvider);
    final symbolInfo = state.symbolInfoForSymbol(symbol);
    final tick = state.tickForSymbol(symbol);
    if (symbolInfo == null || tick == null) {
      setState(() => _submitError = 'No live price for $symbol yet');
      return;
    }

    final stopLossPrice = stopLossPriceFromPoints(side: side, points: slPips, point: symbolInfo.pipSize, bid: tick.bid, ask: tick.ask);
    final takeProfitPrice = tpPips == null || tpPips <= 0
        ? null
        : takeProfitPriceFromPoints(side: side, points: tpPips, point: symbolInfo.pipSize, bid: tick.bid, ask: tick.ask);

    final slError = validateStopLossPrice(side: side, stopLossPrice: stopLossPrice, bid: tick.bid, ask: tick.ask);
    if (slError != null) {
      setState(() => _submitError = slError);
      return;
    }
    final tpError = validateTakeProfitPrice(side: side, takeProfitPrice: takeProfitPrice, bid: tick.bid, ask: tick.ask);
    if (tpError != null) {
      setState(() => _submitError = tpError);
      return;
    }

    _savePreset(symbol);

    setState(() => _submitting = true);
    final notifier = ref.read(dashboardProvider.notifier);
    final orderId = notifier.submitOrder(
      symbol: symbol,
      side: side,
      volume: lots,
      stopLoss: stopLossPrice,
      takeProfit: takeProfitPrice,
      comment: _commentController.text.trim().isEmpty ? null : _commentController.text.trim(),
      broadcast: _broadcast,
      price: side == OrderSide.buy ? tick.ask : tick.bid,
    );
    if (!mounted) return;
    setState(() => _submitting = false);
    if (orderId == null) {
      setState(() => _submitError = 'Order was not sent -- check the connection.');
    }
  }
}

/// `[ EURUSD v ]  Live  Spread: 1.2   Floating PnL: +$142` -- symbol picker
/// plus three small live readouts, each sourced from [dashboardProvider]
/// via `select` so this whole row (not the rest of the screen) is the unit
/// that repaints on a broadcast.
class _SymbolAndStatusRow extends ConsumerWidget {
  const _SymbolAndStatusRow({required this.symbol, required this.onSymbolChanged});

  final String symbol;
  final ValueChanged<String> onSymbolChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final catalog = ref.watch(dashboardProvider.select((s) => s.symbolCatalog));
    return Row(
      children: [
        _SymbolDropdown(symbol: symbol, catalog: catalog, onChanged: onSymbolChanged),
        const SizedBox(width: 12),
        const _ConnectionDot(),
        const SizedBox(width: 12),
        Expanded(child: _SpreadAndPnlLabel(symbol: symbol)),
      ],
    );
  }
}

class _SymbolDropdown extends StatelessWidget {
  const _SymbolDropdown({required this.symbol, required this.catalog, required this.onChanged});

  final String symbol;
  final SymbolCatalog catalog;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => _pick(context),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(symbol.isEmpty ? 'Symbol' : symbol, style: Theme.of(context).textTheme.titleMedium),
            const Icon(Icons.arrow_drop_down),
          ],
        ),
      ),
    );
  }

  Future<void> _pick(BuildContext context) async {
    final result = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final option in {if (symbol.isNotEmpty) symbol, for (final s in catalog.symbols) s.broker})
              ListTile(title: Text(option), onTap: () => Navigator.of(sheetContext).pop(option)),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Type a symbol...'),
              onTap: () async {
                final typed = await showDialog<String>(
                  context: sheetContext,
                  builder: (dialogContext) {
                    final controller = TextEditingController(text: symbol);
                    return AlertDialog(
                      title: const Text('Symbol'),
                      content: TextField(controller: controller, textCapitalization: TextCapitalization.characters, autofocus: true),
                      actions: [
                        TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: const Text('Cancel')),
                        FilledButton(
                          onPressed: () => Navigator.of(dialogContext).pop(controller.text.trim().toUpperCase()),
                          child: const Text('Use'),
                        ),
                      ],
                    );
                  },
                );
                if (sheetContext.mounted && typed != null && typed.isNotEmpty) Navigator.of(sheetContext).pop(typed);
              },
            ),
          ],
        ),
      ),
    );
    if (result != null && result.isNotEmpty) onChanged(result);
  }
}

class _ConnectionDot extends ConsumerWidget {
  const _ConnectionDot();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final connected = ref.watch(dashboardProvider.select((s) => s.connectionStatus == WebSocketConnectionStatus.connected));
    return Tooltip(
      message: connected ? 'Live' : 'Not connected',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.circle, size: 10, color: connected ? Colors.green : Colors.grey),
          const SizedBox(width: 4),
          Text(connected ? 'Live' : 'Offline', style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }
}

/// Spread (from the symbol's live tick) and floating P&L (the account's
/// BASKET_STATUS total) -- there is no realized "Daily PnL" figure
/// broadcast to the app today, so this shows the real number the app
/// actually has rather than fabricating one.
class _SpreadAndPnlLabel extends ConsumerWidget {
  const _SpreadAndPnlLabel({required this.symbol});

  final String symbol;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tick = ref.watch(dashboardProvider.select((s) => s.tickForSymbol(symbol)));
    final floatingPnl = ref.watch(dashboardProvider.select((s) => s.basketStatus?.totalFloatingPnl));
    final theme = Theme.of(context);
    final pnlColor = floatingPnl == null ? null : (floatingPnl >= 0 ? Colors.green.shade700 : theme.colorScheme.error);

    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        Text(
          tick == null ? 'Spread: --' : 'Spread: ${tick.spreadPoints.toStringAsFixed(1)}',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(width: 12),
        Text(
          floatingPnl == null ? 'Floating PnL: --' : 'Floating PnL: ${floatingPnl >= 0 ? '+' : ''}\$${floatingPnl.toStringAsFixed(2)}',
          style: theme.textTheme.bodySmall?.copyWith(color: pnlColor, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}

/// `BID: 1.08502  |  ASK: 1.08514` -- its own narrow [Consumer] so a tick
/// only repaints this one row.
class _BidAskRow extends ConsumerWidget {
  const _BidAskRow({required this.symbol});

  final String symbol;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tick = ref.watch(dashboardProvider.select((s) => s.tickForSymbol(symbol)));
    final symbolInfo = ref.watch(dashboardProvider.select((s) => s.symbolInfoForSymbol(symbol)));
    final digits = symbolInfo?.digits ?? 5;
    final theme = Theme.of(context);

    if (tick == null) {
      return Text(
        symbol.isEmpty ? 'Choose a symbol to see live pricing.' : 'No live price for $symbol yet.',
        style: theme.textTheme.bodySmall?.copyWith(fontStyle: FontStyle.italic, color: theme.colorScheme.outline),
      );
    }
    return Row(
      children: [
        Text('BID: ${tick.bid.toStringAsFixed(digits)}', style: theme.textTheme.titleSmall),
        const SizedBox(width: 8),
        Text('|', style: TextStyle(color: theme.colorScheme.outlineVariant)),
        const SizedBox(width: 8),
        Text('ASK: ${tick.ask.toStringAsFixed(digits)}', style: theme.textTheme.titleSmall),
      ],
    );
  }
}

/// A pips text field with the exact target price it currently resolves to
/// shown alongside it -- Dynamic Price Translation. The price label is a
/// [Consumer] nested under a [ListenableBuilder] on [controller], so it
/// recomputes on both a keystroke and a live tick without the parent screen
/// rebuilding.
class _PipsWithPriceField extends StatelessWidget {
  const _PipsWithPriceField({
    required this.controller,
    required this.label,
    required this.symbol,
    required this.isStopLoss,
    required this.onChanged,
  });

  final TextEditingController controller;
  final String label;
  final String symbol;
  final bool isStopLoss;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: controller,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: label, isDense: true),
          onChanged: (_) => onChanged(),
        ),
        const SizedBox(height: 4),
        ListenableBuilder(
          listenable: controller,
          builder: (context, _) => Consumer(
            builder: (context, ref, __) {
              final tick = ref.watch(dashboardProvider.select((s) => s.tickForSymbol(symbol)));
              final symbolInfo = ref.watch(dashboardProvider.select((s) => s.symbolInfoForSymbol(symbol)));
              final theme = Theme.of(context);
              if (tick == null || symbolInfo == null) {
                return Text('-> --', style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline));
              }
              final pips = double.tryParse(controller.text.trim());
              if (pips == null || pips <= 0) {
                return Text('-> --', style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline));
              }
              // BUY is the assumed side for this preview -- SELL mirrors the
              // same distance on the other side of the market, so this is
              // still the right magnitude even before the trader taps a
              // BUY/SELL button.
              final price = isStopLoss
                  ? stopLossPriceFromPoints(side: OrderSide.buy, points: pips, point: symbolInfo.pipSize, bid: tick.bid, ask: tick.ask)
                  : takeProfitPriceFromPoints(side: OrderSide.buy, points: pips, point: symbolInfo.pipSize, bid: tick.bid, ask: tick.ask);
              return Text('-> ${price.toStringAsFixed(symbolInfo.digits)}', style: theme.textTheme.bodySmall);
            },
          ),
        ),
      ],
    );
  }
}

/// Wires the live SYMBOL_EXPOSURE snapshot and the trader's in-progress
/// inputs into [CumulativeRiskPreview]. Its own [Consumer] so live exposure
/// updates repaint just this card.
class _RiskPreviewSection extends ConsumerWidget {
  const _RiskPreviewSection({
    required this.symbol,
    required this.strategy,
    required this.lotsController,
    required this.slPipsController,
  });

  final String symbol;
  final ExecutionStrategy strategy;
  final TextEditingController lotsController;
  final TextEditingController slPipsController;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final exposure = ref.watch(dashboardProvider.select((s) => s.exposureForSymbol(symbol)));
    final symbolInfo = ref.watch(dashboardProvider.select((s) => s.symbolInfoForSymbol(symbol)));

    final lots = double.tryParse(lotsController.text.trim()) ?? 0;
    final slPips = double.tryParse(slPipsController.text.trim()) ?? 0;
    // Same stopLossPoints*tickValue convention the rest of the app uses
    // (RiskCalculator.calculateLotSize / FloatingTradeBar) -- pips fed
    // straight in as "points" against tickValue, so this stays consistent
    // with every other risk figure shown elsewhere for the same symbol.
    final newRiskUsd = (symbolInfo == null || slPips <= 0) ? 0.0 : slPips * symbolInfo.tickValue * lots;

    return CumulativeRiskPreview(
      openLots: exposure?.openLots ?? 0,
      pendingLots: exposure?.pendingLots ?? 0,
      newLots: lots * strategy.multiplier,
      activeRiskUsd: exposure?.activeRiskUsd ?? 0,
      newRiskUsd: newRiskUsd,
    );
  }
}

class _BuySellButtons extends ConsumerWidget {
  const _BuySellButtons({required this.symbol, required this.submitting, required this.onBuy, required this.onSell});

  final String symbol;
  final bool submitting;
  final VoidCallback onBuy;
  final VoidCallback onSell;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final connected = ref.watch(dashboardProvider.select((s) => s.connectionStatus == WebSocketConnectionStatus.connected));
    final tick = ref.watch(dashboardProvider.select((s) => s.tickForSymbol(symbol)));
    final symbolInfo = ref.watch(dashboardProvider.select((s) => s.symbolInfoForSymbol(symbol)));
    final digits = symbolInfo?.digits ?? 5;
    final enabled = connected && !submitting && tick != null;

    return Row(
      children: [
        Expanded(
          child: FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.green.shade600),
            onPressed: enabled ? onBuy : null,
            child: Text(tick == null ? 'BUY' : 'BUY ${tick.ask.toStringAsFixed(digits)}'),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
            onPressed: enabled ? onSell : null,
            child: Text(tick == null ? 'SELL' : 'SELL ${tick.bid.toStringAsFixed(digits)}'),
          ),
        ),
      ],
    );
  }
}

class _AdvancedParametersPanel extends StatelessWidget {
  const _AdvancedParametersPanel({
    required this.expanded,
    required this.onExpansionChanged,
    required this.commentController,
    required this.broadcast,
    required this.onBroadcastChanged,
    this.onOpenGridTab,
    this.onOpenScalpingTab,
  });

  final bool expanded;
  final ValueChanged<bool> onExpansionChanged;
  final TextEditingController commentController;
  final bool broadcast;
  final ValueChanged<bool>? onBroadcastChanged;
  final VoidCallback? onOpenGridTab;
  final VoidCallback? onOpenScalpingTab;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(dividerColor: Colors.transparent),
      child: Container(
        decoration: BoxDecoration(border: Border.all(color: theme.colorScheme.outlineVariant), borderRadius: BorderRadius.circular(12)),
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          leading: const Icon(Icons.settings_outlined),
          title: const Text('Advanced Parameters'),
          subtitle: const Text('TWAP / Grid / Indicators'),
          initiallyExpanded: expanded,
          onExpansionChanged: onExpansionChanged,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: commentController,
                    decoration: const InputDecoration(labelText: 'Comment (optional)', isDense: true),
                  ),
                  if (onBroadcastChanged != null) ...[
                    const SizedBox(height: 8),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: broadcast,
                      onChanged: onBroadcastChanged,
                      title: const Text('Broadcast to all accounts (Trade Copier)'),
                    ),
                  ],
                  if (onOpenGridTab != null || onOpenScalpingTab != null) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      children: [
                        if (onOpenGridTab != null)
                          OutlinedButton.icon(onPressed: onOpenGridTab, icon: const Icon(Icons.grid_view), label: const Text('Strategy X Grid')),
                        if (onOpenScalpingTab != null)
                          OutlinedButton.icon(onPressed: onOpenScalpingTab, icon: const Icon(Icons.bolt), label: const Text('Scalping (VWAP)')),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
