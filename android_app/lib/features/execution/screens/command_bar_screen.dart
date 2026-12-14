import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/analytics/execution_latency.dart';
import '../../../core/feedback/app_haptics.dart';
import '../../../core/models/blocked_action.dart';
import '../../../core/models/execute_order.dart';
import '../../../core/models/execution_preset.dart';
import '../../../core/models/symbol_info.dart';
import '../../../core/models/tick.dart';
import '../../../core/models/trade_update.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/settings/execution_preset_repository.dart';
import '../../../core/settings/selected_symbol_provider.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/format_money.dart';
import '../../../core/utils/input_formatters.dart';
import '../../../core/utils/order_validation.dart';
import '../../../core/utils/risk_calculator.dart';
import '../../../widgets/notice_banner.dart';
import '../../../widgets/risk_preview_widget.dart';
import '../../../widgets/symbol_pill.dart';
import '../../../widgets/symbol_selector_widget.dart';
import '../../copy_trade/copy_trade_ui.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/widgets/feature_info_icon.dart';
import '../../plan/state/trading_plan_provider.dart';
import '../../plan/widgets/plan_status_strip.dart';
import '../state/execution_return.dart';
import 'trade_styles_screen.dart';

/// Command Bar Execution screen: a compact, single-screen order ticket
/// (symbol, trade style, named SL/TP presets, an explicit Buy/Sell selector,
/// a Risk %/Lots sizer, live risk preview, and one direction-stating action
/// button) that sends its resolved lot size as EXECUTE_ORDER.volume --
/// that field is ALWAYS a literal lot size on the EA side (BridgeEA.mq5's
/// header comment), so this screen does its own risk-%-to-lots conversion
/// client-side when the trader picks that mode, unconditionally, rather
/// than depending on an EA-side setting the app can neither see nor
/// control. (An earlier EA build had an InpVolumeIsRiskPercent input this
/// screen's own docs used to say it was merely "assuming" was configured
/// correctly -- that assumption was the bug: a "1 lot" order got silently
/// read as "1% of account balance" and multi-tranche-split into grossly
/// oversized positions. The input is gone; this is now a guarantee, not an
/// assumption.)
///
/// This is the **Manual** body of the Execution tab, not the whole tab.
/// Phase 11 put a Manual/Grid/VWAP Fade selector above it
/// (execution_tab.dart's [DeployMode]) and swapped the two strategy forms in
/// beside this one. They are no longer sheets opened from the Advanced
/// panel below -- that path is deleted, and with it the screen's second,
/// hidden way to open a position.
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
class CommandBarScreen extends ConsumerStatefulWidget {
  const CommandBarScreen({super.key});

  @override
  ConsumerState<CommandBarScreen> createState() => _CommandBarScreenState();
}

class _CommandBarScreenState extends ConsumerState<CommandBarScreen> {
  final _sizeController = TextEditingController(text: '1.0');
  final _slPipsController = TextEditingController();
  final _tpPipsController = TextEditingController();
  final _commentController = TextEditingController();

  String _symbol = '';

  /// Which way this order goes, chosen **before** any field is filled.
  ///
  /// It used to be chosen last, at the footer's two buttons, which meant a
  /// typed SL/TP price had to *infer* which side the trader meant from where
  /// it sat relative to the market -- and silently mirrored itself if they
  /// then pressed the other button. Choosing up front removes that whole
  /// class of surprise; [_PipsAndPriceField] is handed this value instead of
  /// guessing it.
  ///
  /// Defaults to buy, which is what the old inference already defaulted to,
  /// so a trader who ignores this control sees exactly the previous
  /// behaviour.
  OrderSide _side = OrderSide.buy;

  ExecutionStrategy _strategy = ExecutionStrategy.intraday;

  /// True while Take Profit follows the stop at the style's reward:risk
  /// ratio; flips false (Custom) the moment the trader types a TP.
  bool _tpAuto = true;
  SizeMode _sizeMode = SizeMode.riskPercent;
  bool _advancedExpanded = false;

  /// Persisted in [ExecutionPrefs.presetId] to mean "Custom"; anything else
  /// (including null and ids saved by the old pips presets) means a style.
  static const _customStyleId = 'custom';
  bool _submitting = false;
  String? _submitError;
  String? _watchedSymbol;

  /// The order this screen is currently waiting on a result for, so the
  /// status strip below the buttons knows which [DashboardState.
  /// recentTradeUpdates] entry (or bridge-level rejection) is "mine".
  String? _pendingOrderId;
  String? _pendingRejectReason;

  /// The order the last rejection was for, so the status strip can offer
  /// Trade anyway for it.
  String? _rejectedOrderId;

  /// The order just sent, while nothing has come back for it yet. The submit
  /// button stays disabled and reads "Sending…" until its TRADE_UPDATE or a
  /// rejection arrives, so a second tap cannot send a second order -- it used
  /// to re-enable the moment the frame was signed, while the strip still said
  /// "Sending...". [_awaitTimeout] lets go if no answer ever comes.
  String? _awaitingOrderId;
  Timer? _awaitTimer;
  static const _awaitTimeout = Duration(seconds: 10);

  /// Set when [_awaitTimeout] ran out with no answer: the button is usable
  /// again, and the strip says to check Positions before sending again.
  bool _awaitTimedOut = false;

  /// Why the SL / TP price box can't be used as typed (wrong side of the
  /// market, not a price), as the field itself reports it. While set the
  /// ticket refuses to send. Plain fields, not state: only [_submit] reads
  /// them, and the field draws its own error text.
  String? _slFieldError;
  String? _tpFieldError;

  /// Bumped whenever Buy/Sell is tapped; the SL/TP boxes re-seed from the
  /// live price when it changes.
  int _refreshTick = 0;

  @override
  void initState() {
    super.initState();
    final state = ref.read(dashboardProvider);
    _symbol = ref.read(selectedSymbolProvider) ?? state.symbolInfo?.name ?? '';
    // A settings read that's already resolved (e.g. this widget remounted
    // after the very first load already completed) seeds immediately;
    // otherwise build()'s ref.listen below catches the load transition.
    final settings = ref.read(executionSettingsProvider);
    if (settings.loaded) _applySettings(settings);
    _slPipsController.addListener(_deriveTp);
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncSymbolSubscription());
  }

  @override
  void dispose() {
    _awaitTimer?.cancel();
    _slPipsController.removeListener(_deriveTp);
    final symbol = _watchedSymbol;
    if (symbol != null) ref.read(dashboardProvider.notifier).unwatchSymbol(symbol);
    _sizeController.dispose();
    _slPipsController.dispose();
    _tpPipsController.dispose();
    _commentController.dispose();
    super.dispose();
  }

  /// See [_awaitingOrderId].
  void _startAwaiting(String orderId) {
    _awaitTimer?.cancel();
    _awaitTimer = Timer(_awaitTimeout, () {
      if (!mounted) return;
      setState(() {
        _awaitingOrderId = null;
        _awaitTimedOut = true;
      });
    });
    setState(() {
      _awaitingOrderId = orderId;
      _awaitTimedOut = false;
    });
  }

  void _stopAwaiting() {
    _awaitTimer?.cancel();
    _awaitTimer = null;
    if (_awaitingOrderId == null && !_awaitTimedOut) return;
    setState(() {
      _awaitingOrderId = null;
      _awaitTimedOut = false;
    });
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

  /// Applies the trader's saved style/size-mode once
  /// [ExecutionSettingsState.loaded] actually goes true -- see
  /// ExecutionPresetRepository's doc comment for why this waits for a real
  /// load signal instead of assuming a single post-frame read wins the
  /// race against the async SharedPreferences read.
  void _applySettings(ExecutionSettingsState settings) {
    final prefs = settings.prefs;
    setState(() {
      _strategy = prefs.strategy;
      _tpAuto = prefs.presetId != _customStyleId;
      _sizeMode = prefs.sizeMode;
      _sizeController.text = _formatSizeValue(prefs.sizeValue);
    });
    _deriveTp();
  }

  void _persistPrefs() {
    ref.read(executionSettingsProvider.notifier).updatePrefs(
          ExecutionPrefs(
            strategy: _strategy,
            presetId: _tpAuto ? null : _customStyleId,
            sizeMode: _sizeMode,
            sizeValue: double.tryParse(_sizeController.text.trim()) ?? 1.0,
            styles: _styles,
          ),
        );
  }

  /// The trader's edited risk / ratio numbers (defaults until they edit).
  StyleSettings get _styles => ref.read(executionSettingsProvider).prefs.styles;

  /// The sub-screen where Scalp / Day / Swing numbers are edited.
  void _openStyleEditor() {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const TradeStylesScreen()));
  }

  /// A style's numbers were edited on the sub-screen: apply them to the
  /// ticket right away if that style is the one in use.
  void _onStylesEdited() {
    if (!_tpAuto) return;
    setState(() {
      if (_sizeMode == SizeMode.riskPercent) _sizeController.text = _formatSizeValue(_styles.riskFor(_strategy));
    });
    _deriveTp();
    _persistPrefs();
  }

  /// A style chip: sets risk % and lets TP follow the stop. `null` is
  /// Custom -- nothing is changed except that TP stops following.
  void _onStyleSelected(ExecutionStrategy? style) {
    setState(() {
      if (style == null) {
        _tpAuto = false;
      } else {
        _strategy = style;
        _tpAuto = true;
        _sizeMode = SizeMode.riskPercent;
        _sizeController.text = _formatSizeValue(_styles.riskFor(style));
      }
    });
    _deriveTp();
    _persistPrefs();
  }

  /// While a style is active, TP = stop distance x its reward ratio. Written
  /// into the canonical pips controller, which the TP price box mirrors.
  void _deriveTp() {
    if (!_tpAuto) return;
    final sl = double.tryParse(_slPipsController.text.trim());
    final text = sl == null || sl <= 0 ? '' : _formatPips(sl * _styles.ratioFor(_strategy));
    if (_tpPipsController.text != text) _tpPipsController.text = text;
  }

  /// Typing a TP by hand detaches it from the style.
  void _onTpEditedByHand() {
    if (!_tpAuto) return;
    setState(() => _tpAuto = false);
    _persistPrefs();
  }

  void _onSizeModeChanged(SizeMode mode) {
    if (mode == _sizeMode) return;
    setState(() {
      _sizeMode = mode;
      // Switching modes resets to a sane default rather than attempting a
      // lossy risk%<->lots conversion without knowing which SL the trader
      // actually intends to keep -- the live preview recomputes from
      // whatever they type next.
      _sizeController.text = mode == SizeMode.riskPercent ? '1.0' : '0.10';
    });
    _persistPrefs();
  }

  void _onSymbolChanged(String newSymbol) {
    if (newSymbol == _symbol) return;
    if (newSymbol.isNotEmpty) ref.read(selectedSymbolProvider.notifier).state = newSymbol;
    _stopAwaiting();
    setState(() {
      _symbol = newSymbol;
      _pendingOrderId = null;
      _pendingRejectReason = null;
      _rejectedOrderId = null;
    });
    _syncSymbolSubscription();
  }

  String _formatSizeValue(double value) => value % 1 == 0 ? value.toStringAsFixed(0) : value.toStringAsFixed(2);
  String _formatPips(double value) => value % 1 == 0 ? value.toStringAsFixed(0) : value.toStringAsFixed(1);

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncSymbolSubscription());
    rewatchOnExecutionReturn(ref, () => _watchedSymbol);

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

    // The Trade styles sub-screen edited a style's numbers.
    ref.listen(executionSettingsProvider.select((s) => s.prefs.styles.toJson().toString()), (previous, next) {
      if (previous == null || previous == next) return;
      _onStylesEdited();
    });
    final styles = ref.watch(executionSettingsProvider.select((s) => s.prefs.styles));

    // A bridge-level rejection (e.g. schema validation failing before the
    // EA ever sees the order) never produces a TRADE_UPDATE, since the EA
    // never received it -- it only ever shows up as lastOrderFeedback. It's
    // consumed-and-cleared by MainScreen's own listener as soon as it
    // fires, so ref.watch here could easily observe null on the very next
    // build; ref.listen guarantees this screen still sees the transition
    // that matters.
    ref.listen(dashboardProvider.select((s) => s.lastOrderFeedback), (previous, feedback) {
      if (feedback == null || feedback.success || _pendingOrderId == null) return;
      _stopAwaiting();
      setState(() {
        _pendingRejectReason = feedback.message;
        _rejectedOrderId = _pendingOrderId;
        _pendingOrderId = null;
      });
    });

    // The awaited order's first TRADE_UPDATE settles it, filled or not; the
    // strip then says which. (Re-registered every build, so the selector
    // always reads the current _awaitingOrderId.)
    ref.listen<TradeStatus?>(
      dashboardProvider.select((s) {
        final id = _awaitingOrderId;
        if (id == null) return null;
        for (final u in s.recentTradeUpdates) {
          if (u.orderId == id) return u.status;
        }
        return null;
      }),
      (previous, status) {
        if (status == null) return;
        if (status == TradeStatus.rejected) AppHaptics.alarm();
        _stopAwaiting();
      },
    );

    return SafeArea(
      child: Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _SymbolAndStatusRow(symbol: _symbol, onSymbolChanged: _onSymbolChanged),
                  const SizedBox(height: 4),
                  _PriceRow(symbol: _symbol, onRetry: () => ref.read(dashboardProvider.notifier).watchSymbol(_symbol)),
                  const SizedBox(height: 6),
                  _DirectionSelector(
                    symbol: _symbol,
                    side: _side,
                    onChanged: (side) {
                      if (side != _side) AppHaptics.selection();
                      setState(() {
                        _side = side;
                        _refreshTick++;
                      });
                    },
                  ),
                  const SizedBox(height: 6),
                  _LabeledRow(
                    label: 'Style:',
                    child: _StyleChipRow(selected: _tpAuto ? _strategy : null, onSelected: _onStyleSelected),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(left: 48),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            _tpAuto
                                ? '${_strategy.label}: risk ${_formatSizeValue(styles.riskFor(_strategy))}% - TP = ${_formatPips(styles.ratioFor(_strategy))}x your SL'
                                : 'Custom: you set the risk and the TP yourself',
                            key: const ValueKey('style-caption'),
                            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.outline),
                          ),
                        ),
                        TextButton.icon(
                          key: const ValueKey('style-edit'),
                          onPressed: _openStyleEditor,
                          icon: const Icon(Icons.tune, size: 16),
                          label: const Text('Edit'),
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            minimumSize: const Size(0, 28),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                  _LabeledRow(
                    label: 'SL:',
                    trailing: const FeatureInfoIcon(
                      title: 'Stop loss',
                      explanation:
                          'Type the exact stop price for the direction picked above. A stop loss is required -- the '
                          'bridge and the EA both reject an order without one, and your risk is sized from it.',
                      example: 'Buy, EURUSD 1.08500 / 1.08520: SL 1.08320 sits 20 pips under the ask.',
                    ),
                    child: _PipsAndPriceField(
                      pipsController: _slPipsController,
                      symbol: _symbol,
                      isStopLoss: true,
                      side: _side,
                      refreshToken: _refreshTick,
                      onChanged: () => setState(() {}),
                      onError: (error) => _slFieldError = error,
                    ),
                  ),
                  const SizedBox(height: 6),
                  _LabeledRow(
                    label: 'TP:',
                    trailing: Text(
                      _tpAuto ? '1:${_formatPips(styles.ratioFor(_strategy))}' : '',
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                    child: _PipsAndPriceField(
                      emptyHint: _tpAuto ? 'auto: SL x ${_formatPips(styles.ratioFor(_strategy))}' : null,
                      pipsController: _tpPipsController,
                      symbol: _symbol,
                      isStopLoss: false,
                      side: _side,
                      refreshToken: _refreshTick,
                      onChanged: _onTpEditedByHand,
                      onError: (error) => _tpFieldError = error,
                    ),
                  ),
                  const SizedBox(height: 6),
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
                  _RiskWarningBanner(symbol: _symbol, slPipsController: _slPipsController),
                  const SizedBox(height: 6),
                  _AdvancedParametersPanel(
                    expanded: _advancedExpanded,
                    onExpansionChanged: (expanded) => setState(() => _advancedExpanded = expanded),
                    commentController: _commentController,
                    extras: [
                      _RiskPreviewSection(
                        symbol: _symbol,
                        sizeMode: _sizeMode,
                        sizeController: _sizeController,
                        slPipsController: _slPipsController,
                      ),
                      const SizedBox(height: 8),
                      CopyToRow(sourceVolume: _previewLots()),
                    ],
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
                // The trader's own plan, right above the button it governs:
                // the room left today, or why entries are refused and until
                // when. Nothing when the account has no plan.
                const PlanStatusStrip(margin: EdgeInsets.only(bottom: 8)),
                if (_submitError != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(_submitError!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  ),
                _OrderStatusStrip(
                  symbol: _symbol,
                  pendingOrderId: _pendingOrderId,
                  pendingRejectReason: _pendingRejectReason,
                  rejectedOrderId: _rejectedOrderId,
                  onTradeAnyway: _tradeAnyway,
                  awaiting: _awaitingOrderId != null,
                  timedOut: _awaitTimedOut,
                ),
                if (_awaitingOrderId == null && (_pendingOrderId != null || _pendingRejectReason != null))
                  const SizedBox(height: 8),
                _SubmitButton(
                  symbol: _symbol,
                  side: _side,
                  submitting: _submitting,
                  awaiting: _awaitingOrderId != null,
                  onSubmit: () => _submit(_side),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// The lot size the ticket would send right now, for the Copy-to row's
  /// per-account preview. Same sizing path as [_submit]; null until there
  /// is a price and a valid stop.
  double? _previewLots() {
    final symbol = _symbol.trim();
    if (symbol.isEmpty) return null;
    final state = ref.read(dashboardProvider);
    final symbolInfo = state.symbolInfoForSymbol(symbol);
    final slPips = double.tryParse(_slPipsController.text.trim());
    if (symbolInfo == null || slPips == null || slPips <= 0) return null;
    final lots = _computeSizing(
      mode: _sizeMode,
      sizeValue: double.tryParse(_sizeController.text.trim()),
      slPips: slPips,
      symbolInfo: symbolInfo,
      accountValue: state.equity ?? state.balance,
      currency: state.currency,
      remainingDrawdownPercent: state.remainingDrawdownPercentFor(symbol),
    ).lots;
    return lots != null && lots > 0 ? lots : null;
  }

  /// Resends the rejected order with its blocking guard waived, from the
  /// same spot the rejection is shown.
  void _tradeAnyway(BlockedAction blocked) {
    final orderId = ref.read(dashboardProvider.notifier).retryOrderWithOverride(blocked);
    if (orderId == null) return;
    AppHaptics.commit();
    setState(() {
      _pendingRejectReason = null;
      _rejectedOrderId = null;
      _pendingOrderId = orderId;
    });
    _startAwaiting(orderId);
  }

  Future<void> _submit(OrderSide side) async {
    setState(() {
      _submitError = null;
      _pendingOrderId = null;
      _pendingRejectReason = null;
      _rejectedOrderId = null;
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

    // The boxes send only what they show: a price that can't be used for
    // this direction is refused here, never quietly replaced by the last
    // distance that could (see _PipsAndPriceField._syncPipsFromPrice).
    final slFieldError = _slFieldError;
    if (slFieldError != null) {
      setState(() => _submitError = 'Stop loss: $slFieldError');
      return;
    }
    final tpFieldError = _tpFieldError;
    if (tpFieldError != null) {
      setState(() => _submitError = 'Take profit: $tpFieldError');
      return;
    }
    final slPips = double.tryParse(_slPipsController.text.trim());
    if (slPips == null || slPips <= 0) {
      setState(() => _submitError = 'Enter a stop loss price first');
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
      currency: state.currency,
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

    // Copies are planned from the same lots, and confirmed account by
    // account before anything is sent -- including the order here.
    final copy = planCopyFor(ref, sourceVolume: lots, hasReferencePrice: true);
    if (!await confirmCopyPlan(context, copy, title: '${side.wireValue} ${lots.toStringAsFixed(2)} $symbol')) return;
    if (!mounted) return;

    setState(() => _submitting = true);
    final notifier = ref.read(dashboardProvider.notifier);
    final orderId = notifier.submitOrder(
      symbol: symbol,
      side: side,
      volume: lots,
      stopLoss: stopLossPrice,
      takeProfit: takeProfitPrice,
      comment: _commentController.text.trim().isEmpty ? null : _commentController.text.trim(),
      price: side == OrderSide.buy ? tick.ask : tick.bid,
      copy: copy,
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
    if (orderId != null) {
      AppHaptics.commit();
      _startAwaiting(orderId);
    }
  }
}

/// The ticket's symbol picker, alone on its row. The old `Live · Spread ·
/// Floating PnL` readouts beside it are gone: [_PriceRow] already states
/// Offline / Reconnecting... / Fetching, and floating P&L lives on Positions.
///
/// Full-width while the trader still has to act on it (no symbol, or no
/// price yet). Once a symbol is chosen and its first tick is in, it fades up
/// into a slim highlighted pill, giving its height back to the ticket below.
/// Tapping either form opens the same picker.
class _SymbolAndStatusRow extends ConsumerWidget {
  const _SymbolAndStatusRow({required this.symbol, required this.onSymbolChanged});

  final String symbol;
  final ValueChanged<String> onSymbolChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasTick = ref.watch(dashboardProvider.select((s) => symbol.isNotEmpty && s.tickForSymbol(symbol) != null));
    final compact = symbol.isNotEmpty && hasTick;
    return SymbolFieldSwitcher(
      compact: compact,
      child: _SymbolDropdown(symbol: symbol, compact: compact, onChanged: onSymbolChanged),
    );
  }
}

class _SymbolDropdown extends ConsumerWidget {
  const _SymbolDropdown({required this.symbol, required this.compact, required this.onChanged});

  final String symbol;
  final bool compact;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (compact) {
      return Align(
        alignment: Alignment.centerLeft,
        child: SymbolPill(inkKey: const ValueKey('symbol-field'), symbol: symbol, onTap: () => _pick(context, ref)),
      );
    }
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final selected = symbol.isNotEmpty;
    // A chosen symbol reads brighter than the fields around it: primary
    // border, a light primary wash, bold text.
    final borderColor = selected ? scheme.primary : scheme.outlineVariant;
    final fill = selected ? scheme.primary.withValues(alpha: 0.12) : null;
    final textStyle = theme.textTheme.titleMedium?.copyWith(
      fontWeight: selected ? FontWeight.bold : null,
      color: selected ? scheme.primary : null,
    );
    final radius = BorderRadius.circular(10);

    final content = Row(
      children: [
        Icon(Icons.search, size: 20, color: selected ? scheme.primary : null),
        const SizedBox(width: 6),
        Expanded(child: Text(selected ? symbol : 'Choose a symbol', style: textStyle)),
        Icon(Icons.arrow_drop_down, color: selected ? scheme.primary : null),
      ],
    );

    return Material(
      color: AppColors.transparent,
      child: InkWell(
        key: const ValueKey('symbol-field'),
        borderRadius: radius,
        onTap: () => _pick(context, ref),
        child: Container(
          height: 48,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: fill,
            border: Border.all(color: borderColor, width: selected ? 1.5 : 1),
            borderRadius: radius,
          ),
          child: content,
        ),
      ),
    );
  }

  Future<void> _pick(BuildContext context, WidgetRef ref) async {
    final result = await showSymbolPickerSheet(context, ref, current: symbol);
    if (result != null && result.isNotEmpty) onChanged(result);
  }
}

String _connectionLabel(WebSocketConnectionStatus status) => switch (status) {
      WebSocketConnectionStatus.connected => 'Live',
      WebSocketConnectionStatus.connecting => 'Connecting...',
      WebSocketConnectionStatus.reconnecting => 'Reconnecting...',
      WebSocketConnectionStatus.disconnected => 'Offline',
    };

/// `BID: 1.08502  |  ASK: 1.08514` when a fresh price is in hand, but no
/// longer a dead end when it isn't: shows a `Fetching price...` + Retry
/// state while nothing has arrived yet, and marks a known-but-aging price
/// `Indicative` rather than hiding it -- see this file's doc comment on the
/// silent-kill-switch bug this replaces. [onRetry] re-sends the watch
/// request (DashboardNotifier.watchSymbol), for a symbol that was only
/// just added to the EA's Market Watch and hasn't produced a quote yet.
class _PriceRow extends ConsumerStatefulWidget {
  const _PriceRow({required this.symbol, required this.onRetry});

  final String symbol;
  final VoidCallback onRetry;

  /// A tick older than this is shown as `Indicative` rather than a plain
  /// live price.
  static const _indicativeAfter = Duration(seconds: 8);

  @override
  ConsumerState<_PriceRow> createState() => _PriceRowState();
}

/// The label used to be worked out only when something else rebuilt this
/// row -- and a row is rebuilt by a new tick. So the one case it exists for,
/// ticks that have stopped, never showed it. Now each tick arms a single
/// one-shot timer for the moment it would turn indicative: nothing runs
/// while prices flow (each new tick re-arms it), and a price that stops is
/// labelled on time. No periodic clock (this file's battery note still
/// holds).
class _PriceRowState extends ConsumerState<_PriceRow> {
  Timer? _indicativeTimer;

  /// The tick the timer was armed for, and the one it has since expired --
  /// kept so the label follows the timer even if the wall clock disagrees.
  int? _armedFor;
  int? _expiredFor;

  void _armIndicative(int tickTimestamp, Duration age) {
    if (_armedFor == tickTimestamp) return;
    _indicativeTimer?.cancel();
    _armedFor = tickTimestamp;
    final remaining = _PriceRow._indicativeAfter - age;
    if (remaining <= Duration.zero) return;
    _indicativeTimer = Timer(remaining + const Duration(milliseconds: 50), () {
      if (mounted) setState(() => _expiredFor = tickTimestamp);
    });
  }

  @override
  void dispose() {
    _indicativeTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final symbol = widget.symbol;
    final onRetry = widget.onRetry;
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
    final indicative = age > _PriceRow._indicativeAfter || _expiredFor == tick.timestamp;
    if (!indicative) _armIndicative(tick.timestamp, age);

    // With the quote cells (Chronograph) the prices live in the cells above;
    // only the stale-price marker remains here.
    if (context.ornament.quoteCells) {
      if (!indicative) return const SizedBox.shrink();
      return Text('Indicative price', style: theme.textTheme.labelSmall?.copyWith(color: context.tokens.brand, fontWeight: FontWeight.w600));
    }

    // Wraps rather than overflowing: with "Indicative" beside it, the quote
    // no longer fits one line on a narrow phone or at a large text size.
    return Wrap(
      spacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text('BID: ${tick.bid.toStringAsFixed(digits)}', style: theme.textTheme.titleSmall),
        Text('|', style: TextStyle(color: theme.colorScheme.outlineVariant)),
        Text('ASK: ${tick.ask.toStringAsFixed(digits)}', style: theme.textTheme.titleSmall),
        if (indicative)
          Text('Indicative', style: theme.textTheme.labelSmall?.copyWith(color: context.tokens.brand, fontWeight: FontWeight.w600)),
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
/// The direction is chosen before these boxes are touched ([side]), and the
/// box **sends only what it shows**: a typed price that can't be used for
/// that direction -- wrong side of the market, inside the spread for a
/// target, not a number -- clears the canonical pips and reports why
/// ([onError]), so the screen refuses to send instead of sending the last
/// distance that did work. Flipping Buy/Sell re-renders the price from the
/// distance, so the box keeps showing what would go out.
class _PipsAndPriceField extends ConsumerStatefulWidget {
  const _PipsAndPriceField({
    required this.pipsController,
    required this.symbol,
    required this.isStopLoss,
    required this.side,
    required this.onChanged,
    this.refreshToken = 0,
    this.emptyHint,
    this.onError,
  });

  /// Hint shown while the box is empty but a price is available, e.g. why a
  /// TP is blank ("auto: SL x 2").
  final String? emptyHint;

  /// Told whenever the typed price becomes unusable for this direction (with
  /// the reason) or usable again (null). The screen refuses to send while it
  /// holds a reason.
  final ValueChanged<String?>? onError;

  /// Changes whenever the trader taps Buy/Sell: re-seeds the price from the
  /// live quote even when the side itself did not change.
  final int refreshToken;

  /// Canonical pips value, owned by the parent screen.
  final TextEditingController pipsController;

  final String symbol;
  final bool isStopLoss;

  /// The direction the ticket is set to, handed down from the screen.
  ///
  /// This used to be inferred here from where a typed price sat relative to
  /// the market, because the ticket had no direction until the trader hit BUY
  /// or SELL. That inference is gone: the side is now an explicit choice made
  /// before any of these boxes are touched.
  final OrderSide side;

  final VoidCallback onChanged;

  @override
  ConsumerState<_PipsAndPriceField> createState() => _PipsAndPriceFieldState();
}

class _PipsAndPriceFieldState extends ConsumerState<_PipsAndPriceField> {
  final _priceController = TextEditingController();

  _LastEdited _lastEdited = _LastEdited.pips;

  /// Guards the two controllers against feeding each other in a loop: every
  /// programmatic write sets this, and both listeners bail out while it's up.
  bool _syncing = false;

  /// Why the typed price can't be used, if it can't -- and whether that is on
  /// screen yet. Shown at once when the market moved through a typed price,
  /// but only after a pause while typing: a stop typed digit by digit passes
  /// through unusable values on its way to a good one.
  String? _error;
  bool _showError = false;
  Timer? _errorTimer;
  static const _errorAfterTyping = Duration(milliseconds: 700);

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
    // A different symbol means a different market and pip size; a different
    // side means the same distance now lands on the other side of the
    // market. Either way the price box is stale even though the pips
    // distance still reads fine, so recompute it from pips -- which is also
    // what makes flipping Buy/Sell visibly move the price rather than
    // silently changing what it means.
    if (oldWidget.symbol == widget.symbol && oldWidget.side == widget.side && oldWidget.refreshToken == widget.refreshToken) return;
    _lastEdited = _LastEdited.pips;
    // build() follows didUpdateWidget, so no setState from in here.
    _syncPriceFromPips(rebuild: false);
  }

  @override
  void dispose() {
    _errorTimer?.cancel();
    widget.pipsController.removeListener(_onPipsControllerChanged);
    _priceController.dispose();
    super.dispose();
  }

  /// Records whether the box is usable, tells the screen, and decides when
  /// the reason is shown (see [_error]).
  void _report(String? error, {required bool typing, bool rebuild = true}) {
    if (error != _error) widget.onError?.call(error);
    _error = error;
    _errorTimer?.cancel();
    _errorTimer = null;
    // Already on screen and still wrong: keep it there while typing on.
    final show = error != null && (!typing || _showError);
    if (error != null && !show) {
      _errorTimer = Timer(_errorAfterTyping, () {
        if (mounted && _error != null) setState(() => _showError = true);
      });
    }
    if (show == _showError) return;
    if (rebuild) {
      setState(() => _showError = show);
    } else {
      _showError = show;
    }
  }

  /// Where a price for this box has to sit, for the reason line.
  String _sideRule(TickPayload tick, SymbolInfo info) {
    final ask = tick.ask.toStringAsFixed(info.digits);
    final bid = tick.bid.toStringAsFixed(info.digits);
    final buying = widget.side == OrderSide.buy;
    if (widget.isStopLoss) return buying ? 'A Buy stop goes below $ask' : 'A Sell stop goes above $ask';
    return buying ? 'A Buy target goes above $ask' : 'A Sell target goes below $bid';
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
    _syncPipsFromPrice(typing: true);
    widget.onChanged();
  }

  /// pips -> price, rendered through the currently inferred side. The price
  /// box then shows exactly what the distance means, so nothing is wrong.
  void _syncPriceFromPips({bool rebuild = true}) {
    final state = ref.read(dashboardProvider);
    final tick = state.tickForSymbol(widget.symbol);
    final info = state.symbolInfoForSymbol(widget.symbol);
    if (tick == null || info == null || info.pipSize <= 0) return;

    _report(null, typing: false, rebuild: rebuild);
    final pips = double.tryParse(widget.pipsController.text.trim());
    if (pips == null || pips <= 0) {
      _write(_priceController, '');
      return;
    }
    final price = widget.isStopLoss
        ? stopLossPriceFromPoints(side: widget.side, points: pips, point: info.pipSize, bid: tick.bid, ask: tick.ask)
        : takeProfitPriceFromPoints(side: widget.side, points: pips, point: info.pipSize, bid: tick.bid, ask: tick.ask);
    _write(_priceController, price.toStringAsFixed(info.digits));
  }

  /// price -> pips, against the side the ticket is already set to.
  ///
  /// **The box sends only what it shows.** When the typed price is empty, not
  /// a number, or unusable for this direction -- a stop above the market on a
  /// Buy, a target inside the spread -- the canonical pips value is CLEARED,
  /// so the screen refuses to send rather than sending something else.
  ///
  /// It used to be left untouched "while the trader is mid-keystroke". But a
  /// price typed digit by digit passes through valid ones on the way: typing
  /// 1.0860 for a Buy at 1.0851 writes a 50-pip stop at "1.08", then ignores
  /// "1.086" and "1.0860" as wrong-side -- and the ticket would send a stop at
  /// 1.0800 under a box showing 1.0860. (The old-old screen instead mirrored
  /// such a price onto the other side of the market; both are gone.)
  void _syncPipsFromPrice({required bool typing}) {
    final state = ref.read(dashboardProvider);
    final tick = state.tickForSymbol(widget.symbol);
    final info = state.symbolInfoForSymbol(widget.symbol);
    if (tick == null || info == null) return;

    final text = _priceController.text.trim();
    if (text.isEmpty) {
      // Empty means none: no TP is sent, and a missing SL is refused at
      // submit with its own message.
      _write(widget.pipsController, '');
      _report(null, typing: typing);
      return;
    }
    final price = double.tryParse(text);
    final resolved = price == null
        ? null
        : widget.isStopLoss
            ? pipsFromStopLossPrice(price: price, pipSize: info.pipSize, bid: tick.bid, ask: tick.ask)
            : pipsFromTakeProfitPrice(price: price, pipSize: info.pipSize, bid: tick.bid, ask: tick.ask);
    if (resolved == null || resolved.side != widget.side) {
      _write(widget.pipsController, '');
      _report(price == null || price <= 0 ? 'Not a price' : _sideRule(tick, info), typing: typing);
      return;
    }
    _write(widget.pipsController, resolved.pips.toStringAsFixed(1));
    _report(null, typing: typing);
  }

  /// A new tick moves the market under both boxes. Recompute only the one
  /// the trader did *not* just edit, so a typed target price stays exactly
  /// where they put it (its pip distance shifts instead), while a typed pip
  /// distance stays fixed (its price shifts instead).
  void _onTick() {
    if (_lastEdited == _LastEdited.price) {
      // A market moving through a typed price flags it at once.
      _syncPipsFromPrice(typing: false);
    } else {
      _syncPriceFromPips();
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(dashboardProvider.select((s) => s.tickForSymbol(widget.symbol)), (_, __) => _onTick());
    // Price-only: one exact-price box per stop. Pips stay the canonical
    // submitted value behind it but are never shown or typed here.
    //
    // Without a price for this symbol there is no conversion to offer, so
    // the box waits (disabled) -- submit is blocked without a tick anyway.
    final hasPrice = ref.watch(dashboardProvider.select((s) => s.tickForSymbol(widget.symbol) != null && s.symbolInfoForSymbol(widget.symbol) != null));

    return TextField(
      controller: _priceController,
      enabled: hasPrice,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: decimalInputFormatters,
      decoration: InputDecoration(
        isDense: true,
        hintText: hasPrice ? (widget.emptyHint ?? 'price') : 'waiting for price',
        errorText: _showError ? _error : null,
        errorMaxLines: 2,
      ),
      onChanged: (_) => _onPriceChanged(''),
    );
  }
}

/// `Label: [ input ]` -- the ticket's one-line row shape. [trailing] is a
/// small hint/info affordance after the input.
class _LabeledRow extends StatelessWidget {
  const _LabeledRow({required this.label, required this.child, this.trailing});

  final String label;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(width: 48, child: Text(label, style: Theme.of(context).textTheme.titleSmall)),
        Expanded(child: child),
        if (trailing != null) ...[const SizedBox(width: 6), trailing!],
      ],
    );
  }
}

/// Trade style: Scalp / Day / Swing set the risk % and a reward:risk ratio
/// for Take Profit; Custom (nothing selected here) leaves TP to the trader.
class _StyleChipRow extends StatelessWidget {
  const _StyleChipRow({required this.selected, required this.onSelected});

  /// The active style, or null for Custom.
  final ExecutionStrategy? selected;
  final ValueChanged<ExecutionStrategy?> onSelected;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final style in ExecutionStrategy.values) ...[
            ChoiceChip(
              key: ValueKey('style-${style.name}'),
              label: Text(style.label),
              selected: selected == style,
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              onSelected: (_) => onSelected(style),
            ),
            const SizedBox(width: 6),
          ],
          ChoiceChip(
            key: const ValueKey('style-custom'),
            label: const Text('Custom'),
            selected: selected == null,
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            onSelected: (_) => onSelected(null),
          ),
        ],
      ),
    );
  }
}


/// Result of resolving the trader's Size row input into an actual lot size,
/// shared between the live "= X lots ($Y)" label and [_submit]'s wire
/// payload so the number shown is always the number sent.
class _SizingResult {
  const _SizingResult({this.lots, this.riskUsd, this.notice});

  final double? lots;
  final double? riskUsd;
  final _SizingNotice? notice;
}

/// A sizing message shown in full under the Risk row, never squeezed into
/// the narrow readout beside the input.
class _SizingNotice {
  const _SizingNotice(this.headline, {this.detail, this.severity = NoticeSeverity.caution});

  final String headline;
  final String? detail;
  final NoticeSeverity severity;
}

_SizingResult _computeSizing({
  required SizeMode mode,
  required double? sizeValue,
  required double slPips,
  required SymbolInfo? symbolInfo,
  required double? accountValue,
  String? currency,
  double? remainingDrawdownPercent,
}) {
  if (sizeValue == null || sizeValue <= 0) return const _SizingResult();

  double? lots;
  double? riskUsd;
  _SizingNotice? notice;

  if (mode == SizeMode.lots) {
    lots = sizeValue;
    riskUsd = (symbolInfo == null || slPips <= 0)
        ? null
        : RiskCalculator.moneyAtStop(
            lots: sizeValue,
            distance: slPips * symbolInfo.pipSize,
            tickSize: symbolInfo.tickSize,
            tickValue: symbolInfo.tickValue,
            point: symbolInfo.point,
          );
  } else {
    if (symbolInfo == null || slPips <= 0 || accountValue == null || accountValue <= 0) return const _SizingResult();
    // Ticks of tickSize (not points): tickValue is money per tickSize move,
    // and tickSize differs from point on some CFDs and metals.
    final stopLossPoints = RiskCalculator.ticksForPriceDistance(
      distance: slPips * symbolInfo.pipSize,
      tickSize: symbolInfo.tickSize,
      point: symbolInfo.point,
    );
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
        notice = _SizingNotice(
          'Below the broker minimum',
          detail: 'Using ${result.lotSize.toStringAsFixed(2)} lots, the smallest size your broker allows.',
        );
      } else if (result.isAboveBrokerMaximum) {
        notice = _SizingNotice(
          'Above the broker maximum',
          detail: 'Capped at ${result.lotSize.toStringAsFixed(2)} lots, the largest size your broker allows.',
        );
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
    final description = describeDrawdownCap(capped: capped, requestedLots: requested, currency: currency);
    if (description != null) {
      notice = _SizingNotice(
        description.headline,
        detail: description.detail,
        severity: description.blocked ? NoticeSeverity.danger : NoticeSeverity.caution,
      );
      lots = capped.lots;
      riskUsd = capped.riskUsd;
    }
  }

  return _SizingResult(lots: lots, riskUsd: riskUsd, notice: notice);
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
    // Risk: [% | Lots] [##] = 0.50 lots ($100 risk)
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            SizedBox(width: 48, child: Text('Risk:', style: Theme.of(context).textTheme.titleSmall)),
            SegmentedButton<SizeMode>(
              segments: const [
                ButtonSegment(value: SizeMode.riskPercent, label: Text('%')),
                ButtonSegment(value: SizeMode.lots, label: Text('Lots')),
              ],
              selected: {mode},
              showSelectedIcon: false,
              style: const ButtonStyle(visualDensity: VisualDensity.compact),
              onSelectionChanged: (selection) => onModeChanged(selection.first),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 72,
              child: TextField(
                controller: sizeController,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: decimalInputFormatters,
                decoration: const InputDecoration(isDense: true),
                onChanged: (_) => onSizeChanged(),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(child: _SizingReadout(symbol: symbol, mode: mode, sizeController: sizeController, slPipsController: slPipsController)),
          ],
        ),
        _SizingNoticeBanner(symbol: symbol, mode: mode, sizeController: sizeController, slPipsController: slPipsController),
      ],
    );
  }
}

/// Rebuilds [builder] with the live [_SizingResult] whenever the Risk input,
/// the SL field, or the account / symbol / drawdown state changes. Shared by
/// the short readout beside the input and the full-width notice below it so
/// both always describe the same number.
class _SizingBuilder extends StatelessWidget {
  const _SizingBuilder({
    required this.symbol,
    required this.mode,
    required this.sizeController,
    required this.slPipsController,
    required this.builder,
  });

  final String symbol;
  final SizeMode mode;
  final TextEditingController sizeController;
  final TextEditingController slPipsController;
  final Widget Function(BuildContext context, _SizingResult sizing, String? currency) builder;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([sizeController, slPipsController]),
      builder: (context, _) => Consumer(
        builder: (context, ref, __) {
          final symbolInfo = ref.watch(dashboardProvider.select((s) => s.symbolInfoForSymbol(symbol)));
          final accountValue = ref.watch(dashboardProvider.select((s) => s.equity ?? s.balance));
          final currency = ref.watch(dashboardProvider.select((s) => s.currency));
          final remainingDrawdown = ref.watch(dashboardProvider.select((s) => s.remainingDrawdownPercentFor(symbol)));
          final sizing = _computeSizing(
            mode: mode,
            sizeValue: double.tryParse(sizeController.text.trim()),
            slPips: double.tryParse(slPipsController.text.trim()) ?? 0,
            symbolInfo: symbolInfo,
            accountValue: accountValue,
            currency: currency,
            remainingDrawdownPercent: remainingDrawdown,
          );
          return builder(context, sizing, currency);
        },
      ),
    );
  }
}

/// The live "= 0.50 lots ($100 risk)" preview beside the Risk input. Short
/// by design -- anything longer goes in [_SizingNoticeBanner] below the row.
class _SizingReadout extends StatelessWidget {
  const _SizingReadout({
    required this.symbol,
    required this.mode,
    required this.sizeController,
    required this.slPipsController,
  });

  final String symbol;
  final SizeMode mode;
  final TextEditingController sizeController;
  final TextEditingController slPipsController;

  @override
  Widget build(BuildContext context) {
    return _SizingBuilder(
      symbol: symbol,
      mode: mode,
      sizeController: sizeController,
      slPipsController: slPipsController,
      builder: (context, sizing, currency) {
        final theme = Theme.of(context);
        if (sizing.lots == null) {
          final reason = mode == SizeMode.riskPercent ? 'set a SL' : 'enter lots';
          return Text('= -- ($reason)', style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline));
        }
        final riskText = sizing.riskUsd == null ? '' : ' (${formatMoney(sizing.riskUsd!, currency)})';
        return Text('= ${sizing.lots!.toStringAsFixed(2)} lots$riskText', style: theme.textTheme.bodySmall);
      },
    );
  }
}

/// Full-width explanation of why the size shown beside the Risk input
/// differs from what the trader asked for (drawdown trim, broker limits).
class _SizingNoticeBanner extends StatelessWidget {
  const _SizingNoticeBanner({
    required this.symbol,
    required this.mode,
    required this.sizeController,
    required this.slPipsController,
  });

  final String symbol;
  final SizeMode mode;
  final TextEditingController sizeController;
  final TextEditingController slPipsController;

  @override
  Widget build(BuildContext context) {
    return _SizingBuilder(
      symbol: symbol,
      mode: mode,
      sizeController: sizeController,
      slPipsController: slPipsController,
      builder: (context, sizing, _) {
        final notice = sizing.notice;
        if (notice == null) return const SizedBox.shrink();
        return NoticeBanner(headline: notice.headline, detail: notice.detail, severity: notice.severity);
      },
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
    final currency = ref.watch(dashboardProvider.select((s) => s.currency));
    final remainingDrawdown = ref.watch(dashboardProvider.select((s) => s.remainingDrawdownPercentFor(symbol)));

    final slPips = double.tryParse(slPipsController.text.trim()) ?? 0;
    // The same drawdown cap the send applies (_submit, _SizingBuilder): the
    // preview used to size without it, so under the cap it quoted a bigger
    // position than the one that would actually go out.
    final sizing = _computeSizing(
      mode: sizeMode,
      sizeValue: double.tryParse(sizeController.text.trim()),
      slPips: slPips,
      symbolInfo: symbolInfo,
      accountValue: accountValue,
      currency: currency,
      remainingDrawdownPercent: remainingDrawdown,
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
      currency: currency,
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
        final tokens = context.tokens;
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          margin: const EdgeInsets.only(top: 4),
          decoration: BoxDecoration(
            color: tokens.fillOf(tokens.brand),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: tokens.strokeOf(tokens.brand), width: 1),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.warning_amber_rounded, size: 16, color: tokens.brand),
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
  const _OrderStatusStrip({
    required this.symbol,
    required this.pendingOrderId,
    required this.pendingRejectReason,
    this.rejectedOrderId,
    this.onTradeAnyway,
    this.awaiting = false,
    this.timedOut = false,
  });

  final String symbol;
  final String? pendingOrderId;
  final String? pendingRejectReason;
  final String? rejectedOrderId;
  final ValueChanged<BlockedAction>? onTradeAnyway;

  /// The submit button is carrying "Sending…" itself, so the strip stays
  /// quiet rather than saying it twice.
  final bool awaiting;

  /// The wait for an answer ran out ([_CommandBarScreenState._awaitTimeout]).
  final bool timedOut;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);

    if (pendingRejectReason != null) {
      final blocked = rejectedOrderId == null
          ? null
          : ref.watch(dashboardProvider.select((s) {
              for (final b in s.blockedActions) {
                if (b.deployId == rejectedOrderId && b.orderPayload != null && b.overridable) return b;
              }
              return null;
            }));
      if (blocked != null && onTradeAnyway != null) {
        return Row(
          children: [
            Icon(Icons.error_outline, size: 16, color: theme.colorScheme.error),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                'Price moved from your quote -- not sent.',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error, fontWeight: FontWeight.w600),
              ),
            ),
            TextButton(
              key: const ValueKey('trade-anyway'),
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              onPressed: () => onTradeAnyway!(blocked),
              child: const Text('Trade anyway'),
            ),
          ],
        );
      }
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
      if (awaiting) return const SizedBox.shrink();
      if (timedOut) {
        return _strip(
          theme,
          icon: Icons.hourglass_empty,
          color: context.tokens.brand,
          text: 'No answer from the EA yet -- check Positions before sending again.',
        );
      }
      return _strip(theme, icon: null, color: theme.colorScheme.onSurfaceVariant, text: 'Sending...', spinner: true);
    }
    if (update.status == TradeStatus.rejected) {
      return _strip(theme, icon: Icons.error_outline, color: theme.colorScheme.error, text: 'Rejected by broker');
    }
    final price = update.price;
    final latency = formatExecutionLatencyBadge(update);
    final digits = ref.watch(dashboardProvider.select((s) => s.symbolInfoForSymbol(symbol)?.digits)) ?? 5;
    final text = [
      if (price != null) 'Filled @${price.toStringAsFixed(digits)}' else 'Filled',
      if (latency != null) latency,
    ].join(' -- ');
    return _strip(theme, icon: Icons.check_circle_outline, color: context.tokens.positive, text: text);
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

/// Buy or Sell, chosen before the ticket is filled in.
///
/// Colour-coded to match the submit button at the bottom of the screen, so
/// the direction is stated twice: once where it is chosen, once where it is
/// fired.
class _DirectionSelector extends ConsumerWidget {
  const _DirectionSelector({required this.symbol, required this.side, required this.onChanged});

  final String symbol;
  final OrderSide side;
  final ValueChanged<OrderSide> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tokens;
    final active = side == OrderSide.buy ? tokens.positive : tokens.negative;

    // Chronograph: the two live prices ARE the direction control -- tap the
    // Sell (bid) or Buy (ask) cell. Same OrderSide, same submit path.
    if (context.ornament.quoteCells) {
      final tick = ref.watch(dashboardProvider.select((s) => s.tickForSymbol(symbol)));
      final digits = ref.watch(dashboardProvider.select((s) => s.symbolInfoForSymbol(symbol)?.digits)) ?? 5;
      return Row(
        children: [
          Expanded(
            child: _QuoteCell(
              key: const ValueKey('quote-sell'),
              label: 'Sell',
              caption: 'Bid',
              price: tick?.bid.toStringAsFixed(digits),
              color: tokens.negative,
              selected: side == OrderSide.sell,
              onTap: () => onChanged(OrderSide.sell),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _QuoteCell(
              key: const ValueKey('quote-buy'),
              label: 'Buy',
              caption: 'Ask',
              price: tick?.ask.toStringAsFixed(digits),
              color: tokens.positive,
              selected: side == OrderSide.buy,
              onTap: () => onChanged(OrderSide.buy),
            ),
          ),
        ],
      );
    }

    return SizedBox(
      width: double.infinity,
      child: SegmentedButton<OrderSide>(
        segments: const [
          ButtonSegment(value: OrderSide.buy, label: Text('Buy'), icon: Icon(Icons.trending_up)),
          ButtonSegment(value: OrderSide.sell, label: Text('Sell'), icon: Icon(Icons.trending_down)),
        ],
        selected: {side},
        showSelectedIcon: false,
        onSelectionChanged: (selection) => onChanged(selection.first),
        style: SegmentedButton.styleFrom(
          visualDensity: VisualDensity.compact,
          selectedBackgroundColor: tokens.fillOf(active),
          selectedForegroundColor: active,
        ),
      ),
    );
  }
}

/// One side of the quote: the direction label, the live price on that side,
/// and a fill when it is the chosen direction. The price is the whole digits
/// dimmed and the last two bright, the way a quote board prints it.
class _QuoteCell extends StatelessWidget {
  const _QuoteCell({
    super.key,
    required this.label,
    required this.caption,
    required this.price,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final String caption;

  /// Null before the first tick: shown as `--`, never as a zero.
  final String? price;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final text = price;
    final split = text == null || text.length < 3 ? null : (text.substring(0, text.length - 2), text.substring(text.length - 2));
    final figure = context.text.headlineSmall?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);

    return Semantics(
      button: true,
      selected: selected,
      label: '$label at ${text ?? 'no price yet'}',
      // The InkWell's own action is excluded below; carry it here.
      onTap: onTap,
      child: ExcludeSemantics(
        child: Material(
          color: selected ? tokens.fillOf(color) : tokens.surface,
          shape: RoundedRectangleBorder(
            borderRadius: context.shape.cardRadius,
            side: BorderSide(color: selected ? tokens.strokeOf(color) : tokens.border, width: selected ? 1.5 : 1),
          ),
          child: InkWell(
            customBorder: RoundedRectangleBorder(borderRadius: context.shape.cardRadius),
            onTap: onTap,
            child: Container(
              constraints: const BoxConstraints(minHeight: 96),
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(label, style: context.text.labelLarge?.copyWith(color: selected ? color : tokens.textSecondary, fontWeight: FontWeight.w700, letterSpacing: 1)),
                      Text(caption, style: context.text.labelSmall),
                    ],
                  ),
                  const SizedBox(height: 14),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: split == null
                        ? Text(text ?? '--', style: figure)
                        : Text.rich(
                            TextSpan(
                              text: split.$1,
                              style: figure?.copyWith(color: tokens.textSecondary),
                              children: [TextSpan(text: split.$2, style: figure?.copyWith(fontSize: (figure.fontSize ?? 22) * 1.35, fontWeight: FontWeight.w500))],
                            ),
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The single action, stating exactly what it will do.
///
/// This replaces a side-by-side BUY/SELL pair. Direction is now picked at the
/// top of the ticket, so offering it again here would be a second, competing
/// place to choose it -- and two adjacent buttons with opposite effects is a
/// worse mis-tap target than one button that names its own direction.
class _SubmitButton extends ConsumerWidget {
  const _SubmitButton({
    required this.symbol,
    required this.side,
    required this.submitting,
    required this.onSubmit,
    this.awaiting = false,
  });

  final String symbol;
  final OrderSide side;
  final bool submitting;
  final VoidCallback onSubmit;

  /// An order from this ticket is out and unanswered: disabled, and says so
  /// (see [_CommandBarScreenState._awaitingOrderId]).
  final bool awaiting;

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
    // The bridge would refuse this order anyway while the trader's plan is
    // refusing entries; disabling the button says so before the tap rather
    // than in an error after it. The strip above the button gives the reason.
    final planLocked = ref.watch(selectedTradingPlanProvider)?.lockAt(DateTime.now()) != null;
    final enabled = connected && !stale && !submitting && !awaiting && tick != null && !planLocked;

    final tokens = context.tokens;
    final buying = side == OrderSide.buy;
    // Buy fills at the ask, sell at the bid -- naming the side's own price is
    // what makes this button a statement rather than a label.
    final price = tick == null ? null : (buying ? tick.ask : tick.bid);
    final verb = buying ? 'BUY' : 'SELL';

    return SizedBox(
      width: double.infinity,
      child: FilledButton(
        style: FilledButton.styleFrom(
          backgroundColor: buying ? tokens.positive : tokens.negative,
          foregroundColor: buying ? tokens.onPositive : tokens.onNegative,
          padding: const EdgeInsets.symmetric(vertical: 14),
        ),
        onPressed: enabled ? onSubmit : null,
        child: Text(
          planLocked
              ? 'Locked by your plan'
              : awaiting
              ? 'Sending…'
              : price == null
                  ? verb
                  : '$verb ${price.toStringAsFixed(digits)}',
        ),
      ),
    );
  }
}

/// Everything genuinely optional, folded away.
///
/// Take Profit lives here; **Stop Loss deliberately does not**. A stop is
/// required -- the bridge and the EA each independently reject an order
/// without one -- so demoting it would be a safety regression dressed as
/// simplification. A target is a choice, and most tickets do not set one.
///
/// The Strategy X Grid / Scalping deploy buttons that used to sit here are
/// gone: they were a second way to open a position, hidden two taps deep
/// under a panel whose heading gave no hint of it. They are now the
/// [DeployMode] selector at the top of the tab.
class _AdvancedParametersPanel extends StatelessWidget {
  const _AdvancedParametersPanel({
    required this.expanded,
    required this.onExpansionChanged,
    required this.commentController,
    this.extras = const [],
  });

  final bool expanded;
  final ValueChanged<bool> onExpansionChanged;
  final TextEditingController commentController;

  /// Risk preview and copy-to controls, folded away to keep the ticket short.
  final List<Widget> extras;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(dividerColor: AppColors.transparent),
      child: Container(
        decoration: BoxDecoration(border: Border.all(color: theme.colorScheme.outlineVariant), borderRadius: BorderRadius.circular(12)),
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          leading: const Icon(Icons.tune),
          title: const Text('Advanced'),
          // Honest label, listing what is actually inside. The previous
          // "TWAP / Grid / Indicators" promised a TWAP slicer and technical
          // indicators that don't exist anywhere in this app; the one after
          // it advertised "Strategies", which have since moved to the top of
          // the tab where they belong.
          subtitle: const Text('Comment / Risk / Copy'),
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
                  if (extras.isNotEmpty) ...[const SizedBox(height: 8), ...extras],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
