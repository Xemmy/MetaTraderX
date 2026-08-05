import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/analytics/execution_latency.dart';
import '../../../core/models/broker_symbol.dart';
import '../../../core/models/execute_order.dart';
import '../../../core/models/execution_preset.dart';
import '../../../core/models/symbol_info.dart';
import '../../../core/models/trade_update.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/settings/execution_preset_repository.dart';
import '../../../core/settings/feature_flags_providers.dart';
import '../../../core/utils/order_validation.dart';
import '../../../core/utils/risk_calculator.dart';
import '../../../widgets/risk_preview_widget.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/widgets/feature_info_icon.dart';
import '../../dashboard/widgets/quick_offset_chips.dart';

/// Command Bar Execution screen: a compact, single-screen order ticket
/// (symbol, strategy, named SL/TP presets, a Risk %/Lots sizer, live risk
/// preview, and two-tap BUY/SELL) that sends its resolved lot size as
/// EXECUTE_ORDER.volume -- BridgeEA.mq5's InpVolumeIsRiskPercent input
/// decides whether that field means lots or risk % on the EA side, so this
/// screen assumes the connected EA is configured for literal lots and does
/// its own risk-%-to-lots conversion client-side when the trader picks that
/// mode. This is the entire Execution tab (execution_tab.dart no longer
/// wraps it in a TabBar) -- Strategy X Grid and Scalping (Strategy Z VWAP)
/// deploys open as sheets from the Advanced Parameters panel below instead
/// of living on their own tab.
///
/// Rewritten to fix a hard bug: BUY/SELL used to go permanently dead with no
/// explanation whenever the live spread crossed a fixed 3-pip threshold (or
/// the SL was tighter than the spread) -- routine on gold/indices. Risk is
/// now always advisory (a banner, never a disabled button); only "not
/// connected", "connection stale", "no price yet for this symbol", and an
/// actually-inverted SL/TP still block sending.
///
/// Battery/perf note: nothing here calls setState() in response to a live
/// tick. The Bid/Ask row, the Spread/Floating-PnL row, the calculated
/// SL/TP price labels, the sizer's computed lots, and the order status strip
/// are each their own small [Consumer] (Riverpod's equivalent of a
/// ValueListenableBuilder -- only the widget that actually calls
/// `ref.watch` rebuilds), so a WebSocket tick only repaints those few Text
/// widgets, never the whole screen.
/// Blocks anything but digits and a decimal point from landing in the
/// Size/SL/TP fields -- doesn't guarantee a single dot or a parseable
/// number by itself, but `double.tryParse` already rejects whatever slips
/// through (e.g. "1.2.3") the same way an empty field does, so this is
/// purely about keeping stray letters/symbols from ever appearing as the
/// trader types.
final List<TextInputFormatter> _decimalInputFormatters = [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))];

/// `Iterable.firstOrNull` lives in `package:collection`, which is only a
/// transitive dependency here (not declared in pubspec.yaml) -- this avoids
/// relying on that not being declared directly.
T? _firstOrNull<T>(List<T> list) => list.isEmpty ? null : list.first;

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
  final _sizeController = TextEditingController(text: '1.0');
  final _slPipsController = TextEditingController();
  final _tpPipsController = TextEditingController();
  final _commentController = TextEditingController();

  String _symbol = '';
  ExecutionStrategy _strategy = ExecutionStrategy.scalper;
  String? _selectedPresetId;
  SizeMode _sizeMode = SizeMode.riskPercent;
  bool _advancedExpanded = false;
  bool _broadcast = false;
  bool _submitting = false;
  String? _submitError;
  String? _watchedSymbol;

  /// The order this screen is currently waiting on a result for, so the
  /// status strip below the buttons knows which [DashboardState.
  /// recentTradeUpdates] entry (or bridge-level rejection) is "mine".
  String? _pendingOrderId;
  String? _pendingRejectReason;

  @override
  void initState() {
    super.initState();
    final state = ref.read(dashboardProvider);
    _symbol = state.symbolInfo?.name ?? '';
    // A settings read that's already resolved (e.g. this widget remounted
    // after the very first load already completed) seeds immediately;
    // otherwise build()'s ref.listen below catches the load transition.
    final settings = ref.read(executionSettingsProvider);
    if (settings.loaded) _applySettings(settings);
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncSymbolSubscription());
  }

  @override
  void dispose() {
    final symbol = _watchedSymbol;
    if (symbol != null) ref.read(dashboardProvider.notifier).unwatchSymbol(symbol);
    _sizeController.dispose();
    _slPipsController.dispose();
    _tpPipsController.dispose();
    _commentController.dispose();
    super.dispose();
  }

  void _syncSymbolSubscription() {
    if (!mounted) return;
    final typed = _symbol.trim();
    if (typed.isEmpty || typed == _watchedSymbol) return;
    final previous = _watchedSymbol;
    final notifier = ref.read(dashboardProvider.notifier);
    if (notifier.watchSymbol(typed)) {
      if (previous != null) notifier.unwatchSymbol(previous);
      setState(() => _watchedSymbol = typed);
    }
  }

  /// Applies the trader's saved strategy/preset/size-mode once
  /// [ExecutionSettingsState.loaded] actually goes true -- see
  /// ExecutionPresetRepository's doc comment for why this waits for a real
  /// load signal instead of assuming a single post-frame read wins the
  /// race against the async SharedPreferences read.
  void _applySettings(ExecutionSettingsState settings) {
    final prefs = settings.prefs;
    final preset = settings.book.findById(prefs.strategy, prefs.presetId) ??
        _firstOrNull(settings.book.forStrategy(prefs.strategy));
    setState(() {
      _strategy = prefs.strategy;
      _selectedPresetId = preset?.id;
      _sizeMode = prefs.sizeMode;
      _sizeController.text = _formatSizeValue(prefs.sizeValue);
      if (preset != null) {
        _slPipsController.text = _formatPips(preset.stopLossPips);
        _tpPipsController.text = _formatPips(preset.takeProfitPips);
      }
    });
  }

  void _persistPrefs() {
    ref.read(executionSettingsProvider.notifier).updatePrefs(
          ExecutionPrefs(
            strategy: _strategy,
            presetId: _selectedPresetId,
            sizeMode: _sizeMode,
            sizeValue: double.tryParse(_sizeController.text.trim()) ?? 1.0,
          ),
        );
  }

  void _onStrategyChanged(ExecutionStrategy value) {
    if (value == _strategy) return;
    final first = _firstOrNull(ref.read(executionSettingsProvider).book.forStrategy(value));
    setState(() {
      _strategy = value;
      _selectedPresetId = first?.id;
      if (first != null) {
        _slPipsController.text = _formatPips(first.stopLossPips);
        _tpPipsController.text = _formatPips(first.takeProfitPips);
      }
    });
    _persistPrefs();
  }

  void _applyPreset(NamedPreset preset) {
    setState(() {
      _selectedPresetId = preset.id;
      _slPipsController.text = _formatPips(preset.stopLossPips);
      _tpPipsController.text = _formatPips(preset.takeProfitPips);
    });
    _persistPrefs();
  }

  /// Hand-editing SL/TP no longer matches whatever preset was selected --
  /// deselect the chip so the row stops claiming a stale one is active.
  /// Deliberately local-only (no [_persistPrefs] call): the previous
  /// per-symbol design auto-saved on every keystroke, which is exactly what
  /// let a half-typed value or a parse failure overwrite a real saved
  /// preset. A preset's own stored SL/TP is only ever changed by an
  /// explicit rename/save action.
  void _onSlTpEditedByHand() {
    if (_selectedPresetId == null) return;
    setState(() => _selectedPresetId = null);
  }

  void _onSizeModeChanged(SizeMode mode) {
    if (mode == _sizeMode) return;
    setState(() {
      _sizeMode = mode;
      // Switching modes resets to a sane default rather than attempting a
      // lossy risk%<->lots conversion without knowing which SL the trader
      // actually intends to keep -- the live "= X lots" label below
      // recomputes from whatever they type next.
      _sizeController.text = mode == SizeMode.riskPercent ? '1.0' : '0.10';
    });
    _persistPrefs();
  }

  Future<void> _saveCurrentAsPreset() async {
    final sl = double.tryParse(_slPipsController.text.trim());
    if (sl == null || sl <= 0) {
      setState(() => _submitError = 'Enter a valid SL (pips) before saving a preset');
      return;
    }
    final tp = double.tryParse(_tpPipsController.text.trim()) ?? 0;
    final name = await _promptForPresetName(context, title: 'New preset');
    if (name == null || name.trim().isEmpty) return;
    final preset = NamedPreset(
      id: '${_strategy.name}_${DateTime.now().microsecondsSinceEpoch}',
      name: name.trim(),
      stopLossPips: sl,
      takeProfitPips: tp,
    );
    ref.read(executionSettingsProvider.notifier).savePreset(_strategy, preset);
    setState(() => _selectedPresetId = preset.id);
    _persistPrefs();
  }

  Future<void> _editPreset(NamedPreset preset) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Rename'),
              onTap: () => Navigator.of(sheetContext).pop('rename'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Delete'),
              onTap: () => Navigator.of(sheetContext).pop('delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'rename') {
      final name = await _promptForPresetName(context, title: 'Rename preset', initial: preset.name);
      if (name != null && name.trim().isNotEmpty) {
        ref.read(executionSettingsProvider.notifier).savePreset(_strategy, preset.copyWith(name: name.trim()));
      }
    } else if (action == 'delete') {
      ref.read(executionSettingsProvider.notifier).deletePreset(_strategy, preset.id);
      if (_selectedPresetId == preset.id) setState(() => _selectedPresetId = null);
    }
  }

  Future<String?> _promptForPresetName(BuildContext context, {required String title, String initial = ''}) {
    final controller = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: TextField(controller: controller, autofocus: true, textCapitalization: TextCapitalization.words),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(controller.text), child: const Text('Save')),
        ],
      ),
    );
  }

  void _onSymbolChanged(String newSymbol) {
    if (newSymbol == _symbol) return;
    setState(() {
      _symbol = newSymbol;
      _pendingOrderId = null;
      _pendingRejectReason = null;
    });
    _syncSymbolSubscription();
  }

  String _formatSizeValue(double value) => value % 1 == 0 ? value.toStringAsFixed(0) : value.toStringAsFixed(2);
  String _formatPips(double value) => value % 1 == 0 ? value.toStringAsFixed(0) : value.toStringAsFixed(1);

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncSymbolSubscription());
    final flags = ref.watch(featureFlagsProvider);

    // See ExecutionPresetRepository's doc comment: this is the one-time
    // "load finished" transition, not a live rebuild trigger. A plain
    // ref.watch here would seed fields correctly on the frame the load
    // resolves, but a plain post-frame read in initState (the old bug) can
    // fire before that frame -- ref.listen guarantees the transition itself
    // is never missed, no matter how build() happens to be scheduled.
    ref.listen(executionSettingsProvider, (previous, next) {
      if (!next.loaded || (previous?.loaded ?? false)) return;
      _applySettings(next);
    });

    // A bridge-level rejection (e.g. schema validation failing before the
    // EA ever sees the order) never produces a TRADE_UPDATE, since the EA
    // never received it -- it only ever shows up as lastOrderFeedback. It's
    // consumed-and-cleared by MainScreen's own listener as soon as it
    // fires, so ref.watch here could easily observe null on the very next
    // build; ref.listen guarantees this screen still sees the transition
    // that matters.
    ref.listen(dashboardProvider.select((s) => s.lastOrderFeedback), (previous, feedback) {
      if (feedback == null || feedback.success || _pendingOrderId == null) return;
      setState(() {
        _pendingRejectReason = feedback.message;
        _pendingOrderId = null;
      });
    });

    return SafeArea(
      child: Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _SymbolAndStatusRow(symbol: _symbol, onSymbolChanged: _onSymbolChanged),
                  const SizedBox(height: 8),
                  _PriceRow(symbol: _symbol, onRetry: () => ref.read(dashboardProvider.notifier).watchSymbol(_symbol)),
                  const Divider(height: 24),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<ExecutionStrategy>(
                          initialValue: _strategy,
                          decoration: const InputDecoration(labelText: 'Strategy', isDense: true),
                          items: [
                            for (final s in ExecutionStrategy.values) DropdownMenuItem(value: s, child: Text(s.label)),
                          ],
                          onChanged: (value) {
                            if (value != null) _onStrategyChanged(value);
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text('PRESETS', style: Theme.of(context).textTheme.labelMedium),
                  const SizedBox(height: 4),
                  _PresetChipRow(
                    strategy: _strategy,
                    selectedPresetId: _selectedPresetId,
                    onSelect: _applyPreset,
                    onLongPress: _editPreset,
                    onAdd: _saveCurrentAsPreset,
                  ),
                  const SizedBox(height: 12),
                  _SizeRow(
                    symbol: _symbol,
                    mode: _sizeMode,
                    sizeController: _sizeController,
                    slPipsController: _slPipsController,
                    onModeChanged: _onSizeModeChanged,
                    onSizeChanged: () {
                      setState(() {});
                      _persistPrefs();
                    },
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Text('Stop Loss / Take Profit', style: Theme.of(context).textTheme.labelLarge),
                      const SizedBox(width: 4),
                      const FeatureInfoIcon(
                        title: 'SL/TP in pips or exact price',
                        explanation:
                            'Each of Stop Loss and Take Profit has two boxes: a pips distance and an exact price. '
                            'They stay in sync -- type in either one and the other updates instantly, so you can '
                            'think in whichever unit suits the moment.\n\n'
                            'Because this ticket has no direction chosen until you tap BUY or SELL, a price you type '
                            'tells the app which side you mean: a stop below the current market can only belong to a '
                            'BUY, one above it only to a SELL (take profits are the other way round). The pips box '
                            'then fills in with that distance.\n\n'
                            'The pips distance is what actually gets sent. So if you type a stop price that implies '
                            'BUY and then press SELL, the stop is placed the same distance on the other side of the '
                            'market -- not at the price you typed. Check the price box after switching sides.\n\n'
                            'As the market moves, whichever box you did not just edit is the one that updates: a '
                            'price you typed stays put while its pip distance shifts, and a pip distance you typed '
                            'stays put while its price shifts.',
                        example:
                            'EURUSD trading 1.08500 / 1.08520.\n\n'
                            'Type 20 into SL (Pips) -> SL (Price) shows 1.08320 (20 pips under the ask, a BUY stop).\n\n'
                            'Or type 1.08700 into SL (Price) -> that is above the market, so it reads as a SELL stop '
                            'and SL (Pips) fills in with 18.\n\n'
                            'Type 1.08800 into TP (Price) -> above the ask, so a BUY target, and TP (Pips) shows 28.',
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: _PipsAndPriceField(
                          pipsController: _slPipsController,
                          label: 'SL',
                          symbol: _symbol,
                          isStopLoss: true,
                          onChanged: () {
                            setState(() {});
                            _onSlTpEditedByHand();
                          },
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _PipsAndPriceField(
                          pipsController: _tpPipsController,
                          label: 'TP',
                          symbol: _symbol,
                          isStopLoss: false,
                          onChanged: () {
                            setState(() {});
                            _onSlTpEditedByHand();
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _RiskPreviewSection(
                    symbol: _symbol,
                    sizeMode: _sizeMode,
                    sizeController: _sizeController,
                    slPipsController: _slPipsController,
                  ),
                  const SizedBox(height: 8),
                  _RiskWarningBanner(symbol: _symbol, slPipsController: _slPipsController),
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
                  const SizedBox(height: 12),
                ],
              ),
            ),
          ),
          // Sticky footer: BUY/SELL stay thumb-reachable regardless of how
          // far the ticket above has scrolled, and the status strip always
          // renders right above them so a fresh "Sending..." is never
          // scrolled out of view the moment it appears.
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            decoration: BoxDecoration(
              color: Theme.of(context).scaffoldBackgroundColor,
              border: Border(top: BorderSide(color: Theme.of(context).colorScheme.outlineVariant)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_submitError != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(_submitError!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  ),
                _OrderStatusStrip(pendingOrderId: _pendingOrderId, pendingRejectReason: _pendingRejectReason),
                if (_pendingOrderId != null || _pendingRejectReason != null) const SizedBox(height: 8),
                _BuySellButtons(
                  symbol: _symbol,
                  submitting: _submitting,
                  onBuy: () => _submit(OrderSide.buy),
                  onSell: () => _submit(OrderSide.sell),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _submit(OrderSide side) async {
    setState(() {
      _submitError = null;
      _pendingOrderId = null;
      _pendingRejectReason = null;
    });
    final symbol = _symbol.trim();
    if (symbol.isEmpty) {
      setState(() => _submitError = 'Choose a symbol first');
      return;
    }

    final state = ref.read(dashboardProvider);
    final symbolInfo = state.symbolInfoForSymbol(symbol);
    final tick = state.tickForSymbol(symbol);
    if (symbolInfo == null || tick == null) {
      setState(() => _submitError = 'No price for $symbol yet -- try again in a moment');
      return;
    }

    final slPips = double.tryParse(_slPipsController.text.trim());
    if (slPips == null || slPips <= 0) {
      setState(() => _submitError = 'SL (pips) must be a positive number');
      return;
    }
    final tpPips = double.tryParse(_tpPipsController.text.trim());

    final sizeValue = double.tryParse(_sizeController.text.trim());
    final sizing = _computeSizing(
      mode: _sizeMode,
      sizeValue: sizeValue,
      slPips: slPips,
      symbolInfo: symbolInfo,
      accountValue: state.equity ?? state.balance,
      remainingDrawdownPercent: state.remainingDrawdownPercentFor(symbol),
    );
    final lots = sizing.lots;
    if (lots == null || lots <= 0) {
      setState(() {
        _submitError = _sizeMode == SizeMode.riskPercent
            ? 'Enter a risk % once account equity and a live price are available'
            : 'Lots must be a positive number';
      });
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
    setState(() {
      _submitting = false;
      if (orderId == null) {
        _submitError = 'Order was not sent -- check the connection.';
      } else {
        _pendingOrderId = orderId;
      }
    });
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

/// Live / Reconnecting... / Offline dot -- the connection half of "freeze
/// the Buy/Sell buttons and show a clean Offline or Reconnecting... badge
/// instead of the live price" (see _PriceRow/_BuySellButtons, which each
/// read the same [WebSocketConnectionStatus] independently).
class _ConnectionDot extends ConsumerWidget {
  const _ConnectionDot();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(dashboardProvider.select((s) => s.connectionStatus));
    // A stale-but-still-"connected" socket reads as Reconnecting... too --
    // see DashboardState.telemetryStale's doc comment.
    final stale = ref.watch(dashboardProvider.select((s) => s.telemetryStale));
    final label = stale && status == WebSocketConnectionStatus.connected
        ? _connectionLabel(WebSocketConnectionStatus.reconnecting)
        : _connectionLabel(status);
    final color = switch (status) {
      WebSocketConnectionStatus.connected => stale ? Colors.orange : Colors.green,
      WebSocketConnectionStatus.connecting || WebSocketConnectionStatus.reconnecting => Colors.orange,
      WebSocketConnectionStatus.disconnected => Colors.grey,
    };
    return Tooltip(
      message: label,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.circle, size: 10, color: color),
          const SizedBox(width: 4),
          Text(label, style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }
}

String _connectionLabel(WebSocketConnectionStatus status) => switch (status) {
      WebSocketConnectionStatus.connected => 'Live',
      WebSocketConnectionStatus.connecting => 'Connecting...',
      WebSocketConnectionStatus.reconnecting => 'Reconnecting...',
      WebSocketConnectionStatus.disconnected => 'Offline',
    };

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

/// `BID: 1.08502  |  ASK: 1.08514` when a fresh price is in hand, but no
/// longer a dead end when it isn't: shows a `Fetching price...` + Retry
/// state while nothing has arrived yet, and marks a known-but-aging price
/// `Indicative` rather than hiding it -- see this file's doc comment on the
/// silent-kill-switch bug this replaces. [onRetry] re-sends the watch
/// request (DashboardNotifier.watchSymbol), for a symbol that was only
/// just added to the EA's Market Watch and hasn't produced a quote yet.
class _PriceRow extends ConsumerWidget {
  const _PriceRow({required this.symbol, required this.onRetry});

  final String symbol;
  final VoidCallback onRetry;

  /// A tick older than this is shown as `Indicative` rather than a plain
  /// live price -- computed at build time from the tick's own timestamp,
  /// not a ticking clock, so this never triggers a rebuild on its own (see
  /// this file's battery/perf note).
  static const _indicativeAfter = Duration(seconds: 8);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(dashboardProvider.select((s) => s.connectionStatus));
    final tick = ref.watch(dashboardProvider.select((s) => s.tickForSymbol(symbol)));
    final symbolInfo = ref.watch(dashboardProvider.select((s) => s.symbolInfoForSymbol(symbol)));
    final digits = symbolInfo?.digits ?? 5;
    final theme = Theme.of(context);

    if (status != WebSocketConnectionStatus.connected) {
      return Text(_connectionLabel(status), style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.error));
    }

    if (symbol.isEmpty) {
      return Text('Choose a symbol to see live pricing.', style: theme.textTheme.bodySmall?.copyWith(fontStyle: FontStyle.italic, color: theme.colorScheme.outline));
    }

    if (tick == null) {
      return Row(
        children: [
          SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: theme.colorScheme.outline)),
          const SizedBox(width: 8),
          Expanded(
            child: Text('Fetching price for $symbol...', style: theme.textTheme.bodySmall?.copyWith(fontStyle: FontStyle.italic, color: theme.colorScheme.outline)),
          ),
          TextButton(onPressed: onRetry, child: const Text('Retry')),
        ],
      );
    }

    final age = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(tick.timestamp));
    final indicative = age > _indicativeAfter;

    return Row(
      children: [
        Text('BID: ${tick.bid.toStringAsFixed(digits)}', style: theme.textTheme.titleSmall),
        const SizedBox(width: 8),
        Text('|', style: TextStyle(color: theme.colorScheme.outlineVariant)),
        const SizedBox(width: 8),
        Text('ASK: ${tick.ask.toStringAsFixed(digits)}', style: theme.textTheme.titleSmall),
        if (indicative) ...[
          const SizedBox(width: 8),
          Text('Indicative', style: theme.textTheme.labelSmall?.copyWith(color: Colors.orange.shade700, fontWeight: FontWeight.w600)),
        ],
      ],
    );
  }
}

/// Which of the two boxes the trader touched last, so a live tick only ever
/// rewrites the *other* one (see [_PipsAndPriceFieldState._onTick]).
enum _LastEdited { pips, price }

/// A pips box and an exact-price box for one of SL/TP, kept in sync -- type
/// in either and the other follows (Dynamic Price Translation, now
/// bidirectional: the resolved price used to be read-only text under the
/// pips field).
///
/// [pipsController] stays owned by the screen and remains the canonical
/// value: the sizer, risk preview, risk banner, preset save and preset chips
/// all read it as pips, and `_submit` converts it to a price with the side
/// the trader actually pressed. The price box is an input surface over that
/// same number, not a second source of truth.
///
/// The ticket has no side selected until BUY or SELL is tapped, so a typed
/// price infers one: an SL below the market can only be a BUY stop, above it
/// only a SELL stop (TP mirrored). That inferred side is what the pips box
/// is then rendered back through. Consequence worth knowing: because pips is
/// what gets submitted, typing an SL price that implies BUY and then
/// pressing SELL places the stop that same *distance* on the other side of
/// the market, not at the price that was typed.
class _PipsAndPriceField extends ConsumerStatefulWidget {
  const _PipsAndPriceField({
    required this.pipsController,
    required this.label,
    required this.symbol,
    required this.isStopLoss,
    required this.onChanged,
  });

  /// Canonical pips value, owned by the parent screen.
  final TextEditingController pipsController;

  /// `'SL'` or `'TP'` -- each box appends its own unit.
  final String label;
  final String symbol;
  final bool isStopLoss;
  final VoidCallback onChanged;

  @override
  ConsumerState<_PipsAndPriceField> createState() => _PipsAndPriceFieldState();
}

class _PipsAndPriceFieldState extends ConsumerState<_PipsAndPriceField> {
  final _priceController = TextEditingController();

  /// Inferred from the last price the trader typed. BUY is the default, the
  /// same assumption the old read-only price label made.
  OrderSide _side = OrderSide.buy;
  _LastEdited _lastEdited = _LastEdited.pips;

  /// Guards the two controllers against feeding each other in a loop: every
  /// programmatic write sets this, and both listeners bail out while it's up.
  bool _syncing = false;

  @override
  void initState() {
    super.initState();
    // Preset chips, a strategy change and restored settings all write pips
    // straight into the parent's controller -- keep the price box honest
    // when they do.
    widget.pipsController.addListener(_onPipsControllerChanged);
    // The tick listener in build() only fires on a *change*, so seed the
    // price box once from whatever pips the screen restored, rather than
    // leaving it blank until the next tick happens to arrive.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncPriceFromPips();
    });
  }

  @override
  void didUpdateWidget(covariant _PipsAndPriceField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.symbol == widget.symbol) return;
    // A different symbol means a different market and pip size, so the price
    // box is stale even though the pips distance still reads fine. Recompute
    // it from pips, and drop back to the default side -- the old inference
    // was made against the previous symbol's prices.
    _side = OrderSide.buy;
    _lastEdited = _LastEdited.pips;
    _syncPriceFromPips();
  }

  @override
  void dispose() {
    widget.pipsController.removeListener(_onPipsControllerChanged);
    _priceController.dispose();
    super.dispose();
  }

  void _write(TextEditingController controller, String text) {
    if (controller.text == text) return;
    _syncing = true;
    controller.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
    _syncing = false;
  }

  void _onPipsControllerChanged() {
    if (_syncing) return;
    _lastEdited = _LastEdited.pips;
    _syncPriceFromPips();
  }

  void _onPriceChanged(String _) {
    _lastEdited = _LastEdited.price;
    _syncPipsFromPrice();
    widget.onChanged();
  }

  /// pips -> price, rendered through the currently inferred side.
  void _syncPriceFromPips() {
    final state = ref.read(dashboardProvider);
    final tick = state.tickForSymbol(widget.symbol);
    final info = state.symbolInfoForSymbol(widget.symbol);
    if (tick == null || info == null || info.pipSize <= 0) return;

    final pips = double.tryParse(widget.pipsController.text.trim());
    if (pips == null || pips <= 0) {
      _write(_priceController, '');
      return;
    }
    final price = widget.isStopLoss
        ? stopLossPriceFromPoints(side: _side, points: pips, point: info.pipSize, bid: tick.bid, ask: tick.ask)
        : takeProfitPriceFromPoints(side: _side, points: pips, point: info.pipSize, bid: tick.bid, ask: tick.ask);
    _write(_priceController, price.toStringAsFixed(info.digits));
  }

  /// price -> pips, also re-inferring which side the trader must mean.
  void _syncPipsFromPrice() {
    final state = ref.read(dashboardProvider);
    final tick = state.tickForSymbol(widget.symbol);
    final info = state.symbolInfoForSymbol(widget.symbol);
    if (tick == null || info == null) return;

    final price = double.tryParse(_priceController.text.trim());
    if (price == null) return;
    final resolved = widget.isStopLoss
        ? pipsFromStopLossPrice(price: price, pipSize: info.pipSize, bid: tick.bid, ask: tick.ask)
        : pipsFromTakeProfitPrice(price: price, pipSize: info.pipSize, bid: tick.bid, ask: tick.ask);
    // An unusable price (non-positive, or a TP sitting inside the spread)
    // leaves the pips box untouched rather than writing a nonsense distance
    // -- the trader is most likely still mid-keystroke.
    if (resolved == null) return;
    _side = resolved.side;
    _write(widget.pipsController, resolved.pips.toStringAsFixed(1));
  }

  /// A new tick moves the market under both boxes. Recompute only the one
  /// the trader did *not* just edit, so a typed target price stays exactly
  /// where they put it (its pip distance shifts instead), while a typed pip
  /// distance stays fixed (its price shifts instead).
  void _onTick() {
    if (_lastEdited == _LastEdited.price) {
      _syncPipsFromPrice();
    } else {
      _syncPriceFromPips();
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(dashboardProvider.select((s) => s.tickForSymbol(widget.symbol)), (_, __) => _onTick());
    // Pips stays the canonical value that gets submitted even when hidden --
    // this only decides whether the trader is asked to read it. The
    // quick-fill chips below write pips, which flows straight through to the
    // price box, so the price-only ticket keeps a fast path for the common
    // distances instead of forcing arithmetic off the chart.
    final showPips = ref.watch(featureFlagsProvider.select((f) => f.showPipsFields));
    final hasPrice = ref.watch(dashboardProvider.select((s) => s.tickForSymbol(widget.symbol) != null && s.symbolInfoForSymbol(widget.symbol) != null));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showPips) ...[
          TextField(
            controller: widget.pipsController,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: _decimalInputFormatters,
            decoration: InputDecoration(labelText: '${widget.label} (Pips)', isDense: true),
            onChanged: (_) => widget.onChanged(),
          ),
          const SizedBox(height: 8),
        ],
        TextField(
          controller: _priceController,
          enabled: hasPrice,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: _decimalInputFormatters,
          decoration: InputDecoration(
            labelText: '${widget.label} (Price)',
            isDense: true,
            hintText: hasPrice ? null : '--',
          ),
          onChanged: _onPriceChanged,
        ),
        if (!showPips && hasPrice) ...[
          const SizedBox(height: 6),
          QuickOffsetChips(
            offsets: const [10, 20, 50, 100],
            onSelected: (pips) {
              _lastEdited = _LastEdited.pips;
              _write(widget.pipsController, pips.toStringAsFixed(1));
              _syncPriceFromPips();
              widget.onChanged();
            },
          ),
        ],
      ],
    );
  }
}

/// One row of tap-to-apply SL/TP chips for the currently selected strategy.
/// Long-press opens rename/delete; the trailing `+` chip saves whatever
/// SL/TP is currently typed as a new named preset.
class _PresetChipRow extends ConsumerWidget {
  const _PresetChipRow({
    required this.strategy,
    required this.selectedPresetId,
    required this.onSelect,
    required this.onLongPress,
    required this.onAdd,
  });

  final ExecutionStrategy strategy;
  final String? selectedPresetId;
  final ValueChanged<NamedPreset> onSelect;
  final ValueChanged<NamedPreset> onLongPress;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final presets = ref.watch(executionSettingsProvider.select((s) => s.book.forStrategy(strategy)));
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        for (final preset in presets)
          GestureDetector(
            onLongPress: () => onLongPress(preset),
            child: ChoiceChip(
              label: Text('${preset.name} (${_fmt(preset.stopLossPips)}/${_fmt(preset.takeProfitPips)})'),
              selected: preset.id == selectedPresetId,
              onSelected: (_) => onSelect(preset),
            ),
          ),
        ActionChip(avatar: const Icon(Icons.add, size: 18), label: const Text('Save current'), onPressed: onAdd),
      ],
    );
  }

  String _fmt(double value) => value % 1 == 0 ? value.toStringAsFixed(0) : value.toStringAsFixed(1);
}

/// Result of resolving the trader's Size row input into an actual lot size,
/// shared between the live "= X lots ($Y)" label and [_submit]'s wire
/// payload so the number shown is always the number sent.
class _SizingResult {
  const _SizingResult({this.lots, this.riskUsd, this.warning});

  final double? lots;
  final double? riskUsd;
  final String? warning;
}

_SizingResult _computeSizing({
  required SizeMode mode,
  required double? sizeValue,
  required double slPips,
  required SymbolInfo? symbolInfo,
  required double? accountValue,
  double? remainingDrawdownPercent,
}) {
  if (sizeValue == null || sizeValue <= 0) return const _SizingResult();

  double? lots;
  double? riskUsd;
  String? warning;

  if (mode == SizeMode.lots) {
    lots = sizeValue;
    riskUsd = (symbolInfo == null || slPips <= 0)
        ? null
        : pipsToPoints(pips: slPips, pipSize: symbolInfo.pipSize, point: symbolInfo.point) * symbolInfo.tickValue * sizeValue;
  } else {
    if (symbolInfo == null || slPips <= 0 || accountValue == null || accountValue <= 0) return const _SizingResult();
    final stopLossPoints = pipsToPoints(pips: slPips, pipSize: symbolInfo.pipSize, point: symbolInfo.point);
    if (stopLossPoints <= 0 || symbolInfo.tickValue <= 0) return const _SizingResult();

    try {
      final result = RiskCalculator.calculateLotSize(
        accountValue: accountValue,
        riskPercent: sizeValue,
        stopLossPoints: stopLossPoints,
        tickValue: symbolInfo.tickValue,
        lotStep: symbolInfo.volumeStep > 0 ? symbolInfo.volumeStep : 0.01,
        minLot: symbolInfo.volumeMin > 0 ? symbolInfo.volumeMin : 0.01,
        maxLot: symbolInfo.volumeMax > 0 ? symbolInfo.volumeMax : 100.0,
      );
      if (result.isBelowBrokerMinimum) {
        warning = 'Below broker minimum -- using ${result.lotSize.toStringAsFixed(2)} lots';
      } else if (result.isAboveBrokerMaximum) {
        warning = 'Above broker maximum -- capped at ${result.lotSize.toStringAsFixed(2)} lots';
      }
      lots = result.lotSize;
      riskUsd = result.riskAmount;
    } on ArgumentError {
      return const _SizingResult();
    }
  }

  // Account Capital Protection, preventive half: shrink the position so its
  // worst case fits what's left of the drawdown allowance, rather than
  // sending a trade that was always going to trip the kill-switch. Applies
  // to both sizing modes -- a hand-typed lot size can breach the budget just
  // as easily as a risk-% one. Fails open when the budget isn't known.
  if (riskUsd != null && accountValue != null) {
    final requested = lots;
    final capped = capLotsToRemainingDrawdown(
      requestedLots: requested,
      riskUsdForRequestedLots: riskUsd,
      accountValue: accountValue,
      remainingDrawdownPercent: remainingDrawdownPercent,
      lotStep: symbolInfo != null && symbolInfo.volumeStep > 0 ? symbolInfo.volumeStep : 0.01,
      minLot: symbolInfo != null && symbolInfo.volumeMin > 0 ? symbolInfo.volumeMin : 0.01,
    );
    if (capped.wasTrimmed) {
      warning = capped.lots <= 0
          ? 'No size fits the \$${capped.budgetUsd.toStringAsFixed(2)} drawdown budget left'
          : 'Trimmed ${requested.toStringAsFixed(2)} -> ${capped.lots.toStringAsFixed(2)} lots to fit the '
              '\$${capped.budgetUsd.toStringAsFixed(2)} drawdown budget left';
      lots = capped.lots;
      riskUsd = capped.riskUsd;
    }
  }

  return _SizingResult(lots: lots, riskUsd: riskUsd, warning: warning);
}

/// `[Risk % | Lots]  [ 1.0 ]  = 0.24 lots ($100.00)` -- the position-size
/// input. In Risk % mode the lots actually sent are derived live from
/// account equity and the current SL distance via [RiskCalculator], the
/// same math the rest of the app already uses for lot sizing.
class _SizeRow extends StatelessWidget {
  const _SizeRow({
    required this.symbol,
    required this.mode,
    required this.sizeController,
    required this.slPipsController,
    required this.onModeChanged,
    required this.onSizeChanged,
  });

  final String symbol;
  final SizeMode mode;
  final TextEditingController sizeController;
  final TextEditingController slPipsController;
  final ValueChanged<SizeMode> onModeChanged;
  final VoidCallback onSizeChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            SegmentedButton<SizeMode>(
              segments: const [
                ButtonSegment(value: SizeMode.riskPercent, label: Text('Risk %')),
                ButtonSegment(value: SizeMode.lots, label: Text('Lots')),
              ],
              selected: {mode},
              onSelectionChanged: (selection) => onModeChanged(selection.first),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: sizeController,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: _decimalInputFormatters,
                decoration: InputDecoration(labelText: mode == SizeMode.riskPercent ? 'Risk %' : 'Lots', isDense: true),
                onChanged: (_) => onSizeChanged(),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        ListenableBuilder(
          listenable: Listenable.merge([sizeController, slPipsController]),
          builder: (context, _) => Consumer(
            builder: (context, ref, __) {
              final symbolInfo = ref.watch(dashboardProvider.select((s) => s.symbolInfoForSymbol(symbol)));
              final accountValue = ref.watch(dashboardProvider.select((s) => s.equity ?? s.balance));
              final theme = Theme.of(context);
              final remainingDrawdown =
                  ref.watch(dashboardProvider.select((s) => s.remainingDrawdownPercentFor(symbol)));
              final sizing = _computeSizing(
                mode: mode,
                sizeValue: double.tryParse(sizeController.text.trim()),
                slPips: double.tryParse(slPipsController.text.trim()) ?? 0,
                symbolInfo: symbolInfo,
                accountValue: accountValue,
                remainingDrawdownPercent: remainingDrawdown,
              );
              if (sizing.lots == null) {
                final reason = mode == SizeMode.riskPercent ? 'set a SL and wait for a live price' : 'enter lots';
                return Text('= -- ($reason)', style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline));
              }
              final riskText = sizing.riskUsd == null ? '' : ' (\$${sizing.riskUsd!.toStringAsFixed(2)} risk)';
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('= ${sizing.lots!.toStringAsFixed(2)} lots$riskText', style: theme.textTheme.bodySmall),
                  if (sizing.warning != null)
                    Text(sizing.warning!, style: theme.textTheme.bodySmall?.copyWith(color: Colors.orange.shade700)),
                ],
              );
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
    required this.sizeMode,
    required this.sizeController,
    required this.slPipsController,
  });

  final String symbol;
  final SizeMode sizeMode;
  final TextEditingController sizeController;
  final TextEditingController slPipsController;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final exposure = ref.watch(dashboardProvider.select((s) => s.exposureForSymbol(symbol)));
    final symbolInfo = ref.watch(dashboardProvider.select((s) => s.symbolInfoForSymbol(symbol)));
    final tick = ref.watch(dashboardProvider.select((s) => s.tickForSymbol(symbol)));
    final accountValue = ref.watch(dashboardProvider.select((s) => s.equity ?? s.balance));

    final slPips = double.tryParse(slPipsController.text.trim()) ?? 0;
    final sizing = _computeSizing(
      mode: sizeMode,
      sizeValue: double.tryParse(sizeController.text.trim()),
      slPips: slPips,
      symbolInfo: symbolInfo,
      accountValue: accountValue,
    );

    final warning = symbolInfo == null || tick == null
        ? null
        : describeExecutionRisk(slPips: slPips, spreadPoints: tick.spreadPoints, point: symbolInfo.point, pipSize: symbolInfo.pipSize);

    return CumulativeRiskPreview(
      openLots: exposure?.openLots ?? 0,
      pendingLots: exposure?.pendingLots ?? 0,
      newLots: sizing.lots ?? 0,
      activeRiskUsd: exposure?.activeRiskUsd ?? 0,
      newRiskUsd: sizing.riskUsd ?? 0,
      isDanger: warning != null,
    );
  }
}

/// The advisory banner that replaces the old hard block: names the exact
/// reason (spread too wide, SL tighter than spread) instead of just going
/// dark. Never disables BUY/SELL -- see this file's top doc comment.
class _RiskWarningBanner extends ConsumerWidget {
  const _RiskWarningBanner({required this.symbol, required this.slPipsController});

  final String symbol;
  final TextEditingController slPipsController;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListenableBuilder(
      listenable: slPipsController,
      builder: (context, _) {
        final tick = ref.watch(dashboardProvider.select((s) => s.tickForSymbol(symbol)));
        final symbolInfo = ref.watch(dashboardProvider.select((s) => s.symbolInfoForSymbol(symbol)));
        if (tick == null || symbolInfo == null) return const SizedBox.shrink();
        final slPips = double.tryParse(slPipsController.text.trim()) ?? 0;
        final reason = describeExecutionRisk(
          slPips: slPips,
          spreadPoints: tick.spreadPoints,
          point: symbolInfo.point,
          pipSize: symbolInfo.pipSize,
        );
        if (reason == null) return const SizedBox.shrink();
        final theme = Theme.of(context);
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          margin: const EdgeInsets.only(top: 4),
          decoration: BoxDecoration(
            color: Colors.orange.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Colors.orange.shade700, width: 1),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.warning_amber_rounded, size: 16, color: Colors.orange.shade700),
              const SizedBox(width: 8),
              Expanded(child: Text(reason, style: theme.textTheme.bodySmall)),
            ],
          ),
        );
      },
    );
  }
}

/// `Sending...` -> `Filled @1.08514 - Executed in 42ms` / `Rejected: ...`.
/// Resolved from [DashboardState.recentTradeUpdates] (which does carry a
/// real orderId, unlike the bridge's plain ACK/ERROR envelope -- see
/// OrderFeedback's doc comment) for a fill/reject the EA actually saw, or
/// from [pendingRejectReason] for a bridge-level rejection that happened
/// before the EA ever received the order.
class _OrderStatusStrip extends ConsumerWidget {
  const _OrderStatusStrip({required this.pendingOrderId, required this.pendingRejectReason});

  final String? pendingOrderId;
  final String? pendingRejectReason;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);

    if (pendingRejectReason != null) {
      return _strip(theme, icon: Icons.error_outline, color: theme.colorScheme.error, text: 'Rejected: $pendingRejectReason');
    }
    if (pendingOrderId == null) return const SizedBox.shrink();

    final update = ref.watch(dashboardProvider.select((s) {
      for (final u in s.recentTradeUpdates) {
        if (u.orderId == pendingOrderId) return u;
      }
      return null;
    }));

    if (update == null) {
      return _strip(theme, icon: null, color: theme.colorScheme.onSurfaceVariant, text: 'Sending...', spinner: true);
    }
    if (update.status == TradeStatus.rejected) {
      return _strip(theme, icon: Icons.error_outline, color: theme.colorScheme.error, text: 'Rejected by broker');
    }
    final price = update.price;
    final latency = formatExecutionLatencyBadge(update);
    final text = [
      if (price != null) 'Filled @${price.toStringAsFixed(5)}' else 'Filled',
      if (latency != null) latency,
    ].join(' -- ');
    return _strip(theme, icon: Icons.check_circle_outline, color: Colors.green.shade700, text: text);
  }

  Widget _strip(ThemeData theme, {required IconData? icon, required Color color, required String text, bool spinner = false}) {
    return Row(
      children: [
        if (spinner)
          SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: color))
        else if (icon != null)
          Icon(icon, size: 16, color: color),
        const SizedBox(width: 6),
        Expanded(child: Text(text, style: theme.textTheme.bodySmall?.copyWith(color: color, fontWeight: FontWeight.w600))),
      ],
    );
  }
}

class _BuySellButtons extends ConsumerWidget {
  const _BuySellButtons({
    required this.symbol,
    required this.submitting,
    required this.onBuy,
    required this.onSell,
  });

  final String symbol;
  final bool submitting;
  final VoidCallback onBuy;
  final VoidCallback onSell;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final connected = ref.watch(dashboardProvider.select((s) => s.connectionStatus == WebSocketConnectionStatus.connected));
    // Half-open connection: still "connected" at the transport level but no
    // telemetry has landed in 5+ seconds -- treat it like Reconnecting...
    // rather than let the trader fire an order into a dead link. This and
    // "no price at all yet" are the only remaining hard blocks: a wide
    // spread or a tight SL is advisory only now (see _RiskWarningBanner).
    final stale = ref.watch(dashboardProvider.select((s) => s.telemetryStale));
    final tick = ref.watch(dashboardProvider.select((s) => s.tickForSymbol(symbol)));
    final symbolInfo = ref.watch(dashboardProvider.select((s) => s.symbolInfoForSymbol(symbol)));
    final digits = symbolInfo?.digits ?? 5;
    final enabled = connected && !stale && !submitting && tick != null;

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
          // Honest label: this panel only ever held Comment / Trade Copier /
          // deploy shortcuts for the Grid and VWAP strategy sheets. The
          // previous "TWAP / Grid / Indicators" subtitle promised a TWAP
          // slicer and technical indicators that don't exist anywhere in
          // this app -- TWAP is EA-side only, indicators aren't implemented
          // at all.
          subtitle: const Text('Comment / Trade Copier / Strategies'),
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
