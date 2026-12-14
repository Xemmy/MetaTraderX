import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/input_formatters.dart';
import '../../../core/models/broker_symbol.dart';
import '../../../core/models/deploy_strategy_x.dart';
import '../../../core/models/execute_order.dart';
import '../../../core/models/grid_lot_split.dart';
import '../../../core/models/symbol_category.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/settings/feature_flags_providers.dart';
import '../../../core/settings/grid_preset_repository.dart';
import '../../../core/settings/range_extend_presets_repository.dart';
import '../../../core/settings/selected_symbol_provider.dart';
import '../../../core/utils/fixed_lot_grid_calculator.dart';
import '../../../core/utils/format_money.dart';
import '../../../core/utils/grid_calculator.dart';
import '../../../core/utils/max_lot_ladder_calculator.dart';
import '../../../core/utils/price_points_converter.dart';
import '../../../widgets/confirm_destructive_action.dart';
import '../../../widgets/symbol_selector_widget.dart';
import '../../copy_trade/copy_trade_ui.dart';
import '../providers/dashboard_providers.dart';
import '../state/dashboard_notifier.dart';
import '../state/dashboard_state.dart';
import 'feature_info_icon.dart';
import 'fixed_lot_grid_section.dart';
import 'grid_lot_split_section.dart';
import 'grid_preset_editor_sheet.dart';
import 'range_extend_presets_editor.dart';
import 'market_preview.dart';
import 'quick_offset_chips.dart';

/// Pip-width presets for "extend the range from the current price" (in
/// the direction the grid actually trades -- below price for a BUY grid,
/// above it for a SELL grid), pip offsets for "extend the outer SL past
/// the range", and risk:reward ratios for "auto-fill the TP ladder off
/// the outer SL's risk distance" -- all three are quick-set chip rows below.
/// The range-width presets are user-editable and saved (rangeExtendPresetsProvider).
const _outerSlOffsetPresets = [20.0, 50.0, 100.0];
const _riskRewardRatios = [1.0, 2.0, 3.0];

/// Strategy X Grid tab: deploys a price-range grid (Direction, Range Start,
/// Range End, Grid Levels, Outer SL, Total Risk %) via DEPLOY_STRATEGY_X.
/// Every level shares the same direction and the one outer SL -- a BUY
/// leg's stop must sit below its entry and a SELL leg's must sit above it,
/// so the direction is never inferred and the outer SL must clear the
/// *entire* range on the correct side (see grid_calculator.dart's
/// validateGridOuterStopLoss). Unlike the Market Order tab this doesn't
/// need a live tick to submit -- the EA resolves market-vs-pending per
/// level against its own current price at deploy time -- but the
/// per-level lot size preview needs the live symbol specs (tick
/// value/size, volume step/min/max). Multi-Symbol Price Streaming:
/// [_syncSymbolSubscription] asks the EA to stream those for whichever
/// symbol is picked here, same as the Execution tab, so the preview isn't
/// limited to the EA's own attached chart symbol.
class StrategyXGridForm extends ConsumerStatefulWidget {
  const StrategyXGridForm({super.key});

  @override
  ConsumerState<StrategyXGridForm> createState() => _StrategyXGridFormState();
}

class _StrategyXGridFormState extends ConsumerState<StrategyXGridForm> {
  final _formKey = GlobalKey<FormState>();
  final _rangeStartController = TextEditingController();
  final _rangeEndController = TextEditingController();
  final _gridLevelsController = TextEditingController(text: '5');
  final _outerSlController = TextEditingController();
  final _tp1Controller = TextEditingController();
  final _tp2Controller = TextEditingController();
  final _tp3Controller = TextEditingController();

  /// Grid Cycle fields. Blank means "off" for each of them independently,
  /// which is why they're free-text controllers rather than sliders with a
  /// floor -- there has to be a way to express "don't arm this at all".
  final _gridTpPercentController = TextEditingController();
  final _gridTrailArmPercentController = TextEditingController();
  final _gridTrailGiveBackPercentController = TextEditingController();

  OrderSide _direction = OrderSide.buy;
  double _totalRiskPercent = 2.0;

  /// Total cycles including the first. 1 is the historical one-shot deploy.
  int _gridCycles = 1;
  bool _autoRecenter = false;
  String? _rangeNotice;
  bool _trailingStop = false;

  /// "Fixed lot" sizing (DEPLOY_STRATEGY_X.lotPerLevel): every order gets
  /// the typed lot and the app picks the level count -- the most orders that
  /// fit the max loss at the Outer SL and survive to it
  /// (fixed_lot_grid_calculator.dart). Off = the historical risk-sized legs.
  bool _fixedLot = false;
  final _lotPerLevelController = TextEditingController(text: '0.05');
  final _fixedRiskController = TextEditingController(text: '10');

  /// "TP4 open": split the ladder into quarters, the last one a runner with
  /// no take profit (DEPLOY_STRATEGY_X.tpParts = 4).
  bool _runnerPart = false;

  /// The fixed-lot sizing from the latest build, read by the TP validators
  /// and the deploy. Null outside fixed-lot mode or while a field is blank.
  FixedLotGridResult? _fixedResult;

  /// How lots are shared across the levels (DEPLOY_STRATEGY_X.lotWeights).
  /// Equal risk is the historical default and sends nothing.
  GridLotSplit _lotSplit = const GridLotSplit();
  int _lotSplitGeneration = 0;

  /// Off by default: the Scalp Grid preset otherwise armed Grid Cycle
  /// silently as a side effect of a button whose label only promises the
  /// ladder shape, which read to a trader who never asked for auto-close/
  /// re-arm as "my grid closed itself for no reason". With this off, the
  /// preset fills the ladder/SL exactly as before but explicitly clears the
  /// Grid Cycle fields (never leaves a stale armed value behind from a
  /// previous tap); switching it on is what makes the preset seed Target %/
  /// Give-back arm %/Give-back %/Cycles from the category's saved shape.
  bool _armGridCycleOnPreset = false;

  /// Broker spelling chosen in the symbol picker (Dynamic Symbol
  /// Synchronization). Seeded from the EA's own attached chart symbol, which
  /// is by definition a name this broker uses.
  String _symbol = '';
  String? _symbolError;
  String? _submitError;
  bool _submitting = false;

  /// Multi-Symbol Price Streaming: the symbol this form has actually asked
  /// the EA to stream ticks for via [DashboardNotifier.watchSymbol], so
  /// [_syncSymbolSubscription] knows what to unwatch when [_symbol] changes
  /// again or this form is disposed. Mirrors command_bar_screen.dart's
  /// `_watchedSymbol`.
  String? _watchedSymbol;

  /// Held from initState so dispose can unwatch the symbol: `ref` may not be
  /// used once the widget is unmounting (Riverpod throws "Cannot use ref
  /// after the widget was disposed").
  late final DashboardNotifier _dashboardNotifier;

  @override
  void initState() {
    super.initState();
    _dashboardNotifier = ref.read(dashboardProvider.notifier);
    final state = ref.read(dashboardProvider);
    _symbol = ref.read(selectedSymbolProvider) ?? state.symbolInfo?.name ?? '';
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncSymbolSubscription());
    for (final controller in [
      _rangeStartController,
      _rangeEndController,
      _gridLevelsController,
      _outerSlController,
      _tp1Controller,
      _tp2Controller,
      _tp3Controller,
      _gridTpPercentController,
      _gridTrailArmPercentController,
      _gridTrailGiveBackPercentController,
      _lotPerLevelController,
      _fixedRiskController,
    ]) {
      controller.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    final symbol = _watchedSymbol;
    if (symbol != null) _dashboardNotifier.unwatchSymbol(symbol);
    _rangeStartController.dispose();
    _rangeEndController.dispose();
    _gridLevelsController.dispose();
    _outerSlController.dispose();
    _tp1Controller.dispose();
    _tp2Controller.dispose();
    _tp3Controller.dispose();
    _gridTpPercentController.dispose();
    _gridTrailArmPercentController.dispose();
    _gridTrailGiveBackPercentController.dispose();
    _lotPerLevelController.dispose();
    _fixedRiskController.dispose();
    super.dispose();
  }

  /// Multi-Symbol Price Streaming: asks the EA to stream ticks/specs for
  /// whatever symbol is currently typed, same lifecycle
  /// command_bar_screen.dart's `_syncSymbolSubscription` uses -- without
  /// this, a symbol other than the EA's own attached chart symbol (e.g. the
  /// trader picks BTCUSDm while the chart is on EURUSD) never gets a
  /// SUBSCRIBE_SYMBOLS request and [_liveMarket]/[_liveSymbolSpecs] never
  /// see a price for it.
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

  int? get _gridLevels => int.tryParse(_gridLevelsController.text.trim());
  int get _tpParts => _runnerPart ? 4 : 3;
  double? get _fixedRisk => double.tryParse(_fixedRiskController.text.trim());

  /// The level count the deploy will carry: typed, or the fixed-lot sizer's.
  int? get _effectiveLevels => _fixedLot ? _fixedResult?.plan?.gridLevels : _gridLevels;
  double? get _rangeStart => double.tryParse(_rangeStartController.text.trim());
  double? get _rangeEnd => double.tryParse(_rangeEndController.text.trim());
  double? get _outerSl => double.tryParse(_outerSlController.text.trim());
  double? get _tp1 => double.tryParse(_tp1Controller.text.trim());
  double? get _tp2 => double.tryParse(_tp2Controller.text.trim());
  double? get _tp3 => double.tryParse(_tp3Controller.text.trim());
  // 0 reads as "off" here, same as blank -- typing 0 to disarm a field one
  // never meant to set is the natural move, and treating it as a validation
  // error instead just blocked the whole deploy over what was already the
  // trader's intent.
  double? get _gridTpPercent => _offAsNull(double.tryParse(_gridTpPercentController.text.trim()));
  double? get _gridTrailArmPercent => _offAsNull(double.tryParse(_gridTrailArmPercentController.text.trim()));
  double? get _gridTrailGiveBackPercent => _offAsNull(double.tryParse(_gridTrailGiveBackPercentController.text.trim()));
  double? _offAsNull(double? value) => (value == null || value == 0) ? null : value;

  /// Whether Grid Cycle will actually be armed if deployed right now, from
  /// whatever is currently in the fields -- typed by hand or seeded by the
  /// preset. Drives both the "Grid Cycle (optional)" section's ARMED badge
  /// and [_onDeployPressed]'s decision to send `cycles` at all.
  bool get _hasCycleExit => _gridTpPercent != null || (_gridTrailArmPercent != null && _gridTrailGiveBackPercent != null);

  /// Live tick-value/tick-size/volume specs for the typed symbol.
  /// Multi-Symbol Price Streaming: reads [AccountSnapshot.symbolInfoForSymbol]
  /// rather than the chart-only [AccountSnapshot.symbolInfo], so this works
  /// for any symbol [_syncSymbolSubscription] has asked the EA to stream,
  /// not just the EA's own attached chart symbol.
  ({double tickValue, double tickSize, double lotStep, double minLot, double maxLot})? _liveSymbolSpecs() {
    final typed = _symbol.trim();
    if (typed.isEmpty) return null;
    final symbolInfo = ref.read(dashboardProvider).symbolInfoForSymbol(typed);
    if (symbolInfo == null) return null;
    return (
      tickValue: symbolInfo.tickValue,
      tickSize: symbolInfo.tickSize,
      lotStep: symbolInfo.volumeStep,
      minLot: symbolInfo.volumeMin,
      maxLot: symbolInfo.volumeMax,
    );
  }

  /// Live bid/ask/point/digits for the typed symbol. Multi-Symbol Price
  /// Streaming: reads [AccountSnapshot.tickForSymbol]/[symbolInfoForSymbol]
  /// (same lookup command_bar_screen.dart uses) rather than the chart-only
  /// [AccountSnapshot.latestTick]/[symbolInfo], so this works for any symbol
  /// [_syncSymbolSubscription] has asked the EA to stream. Powers the
  /// quick-set chips below, which need an actual current price to offset
  /// from.
  ({double bid, double ask, double pipSize, int digits})? _liveMarket() {
    final typed = _symbol.trim();
    if (typed.isEmpty) return null;
    final state = ref.read(dashboardProvider);
    final symbolInfo = state.symbolInfoForSymbol(typed);
    final tick = state.tickForSymbol(typed);
    if (symbolInfo == null || tick == null) return null;
    return (bid: tick.bid, ask: tick.ask, pipSize: symbolInfo.pipSize, digits: symbolInfo.digits);
  }

  /// The EA's latest broadcast ATR for the typed symbol, or null when no
  /// reading applies yet.
  ///
  /// Multi-Symbol Price Streaming: the EA broadcasts a MARKET_REGIME (with
  /// its own ATR) for its attached chart symbol AND every SUBSCRIBE_SYMBOLS
  /// watchlist entry -- [_syncSymbolSubscription] is what puts the typed
  /// symbol on that watchlist -- so this reads the per-symbol
  /// [AccountSnapshot.regimeForSymbol] rather than the single chart-only
  /// [AccountSnapshot.marketRegime] slot, which a different watched symbol's
  /// broadcast can overwrite at any moment. A cached reading for a symbol
  /// that was never subscribed says nothing about this one and must not
  /// silently size a ladder for it -- the same stance strategyRecommender.ts
  /// takes when it answers UNKNOWN rather than reusing another symbol's ADX.
  double? _liveAtr() {
    final typed = _symbol.trim();
    if (typed.isEmpty) return null;
    final regime = ref.read(dashboardProvider).regimeForSymbol(typed);
    if (regime == null || regime.atr <= 0) return null;
    return regime.atr;
  }

  /// Which [SymbolCategory] the typed symbol falls into, resolving its
  /// broker spelling against the synced [SymbolCatalog] first so a suffixed
  /// name like `BTCUSD.m` categorizes off its canonical id (`BTCUSD`) rather
  /// than its literal broker spelling. Falls back to treating the typed text
  /// as its own canonical id when the catalog hasn't resolved it yet (e.g.
  /// the picker's free-text "use it anyway" escape hatch) -- categorize()
  /// still returns null for an unrecognized shape either way.
  SymbolCategory? _presetCategory() {
    final typed = _symbol.trim();
    if (typed.isEmpty) return null;
    final catalog = ref.read(dashboardProvider).symbolCatalog;
    final resolved = catalog.resolve(typed) ?? BrokerSymbol(broker: typed, canonical: typed);
    return categorize(resolved);
  }

  /// Scalp Grid one-tap preset: fills Range Start/End, Grid Levels, Outer SL
  /// and the whole Grid Cycle section from the live ATR reading, replacing
  /// the nine fields this form otherwise asks for by hand.
  ///
  /// The shape itself (step/SL ATR multipliers, grid levels, Grid Cycle
  /// percentages) comes from [gridPresetSettingsProvider], keyed by the typed
  /// symbol's [SymbolCategory] -- see [ScalpGridPresetConfig]'s header
  /// comment for why one fixed shape doesn't fit every instrument (BTC's
  /// per-lot dollar volatility vs. gold's, for instance).
  ///
  /// Everything it writes stays an ordinary editable field -- the preset is a
  /// starting point, same stance as [_applyRiskRewardTps]. It deliberately
  /// does NOT touch Total Risk %, which stays whatever the trader chose.
  void _applyScalpPreset(
    double atr,
    ({double bid, double ask, double pipSize, int digits}) market,
  ) {
    final config = ref.read(gridPresetSettingsProvider).book.forCategory(_presetCategory());
    final preset = buildScalpGridPreset(
      atr: atr,
      bid: market.bid,
      ask: market.ask,
      direction: _direction,
      gridLevels: config.gridLevels,
      stepAtrMultiplier: config.stepAtrMultiplier,
      slAtrMultiplier: config.slAtrMultiplier,
    );
    _rangeStartController.text = preset.rangeStart.toStringAsFixed(market.digits);
    _rangeEndController.text = preset.rangeEnd.toStringAsFixed(market.digits);
    _gridLevelsController.text = preset.gridLevels.toString();
    _outerSlController.text = preset.outerStopLoss.toStringAsFixed(market.digits);
    // A scalp cycle exits on the grid's aggregate profit, not on per-bucket
    // prices -- leaving a stale TP ladder behind would close individual legs
    // out from under the cycle it's meant to bank as a whole.
    _tp1Controller.clear();
    _tp2Controller.clear();
    _tp3Controller.clear();
    if (_armGridCycleOnPreset) {
      _gridTpPercentController.text = config.tpPercent.toString();
      _gridTrailArmPercentController.text = config.trailArmPercent.toString();
      _gridTrailGiveBackPercentController.text = config.trailGiveBackPercent.toStringAsFixed(0);
      setState(() => _gridCycles = 3);
      final targetMoney = _targetMoneyEstimate(ref.read(dashboardProvider).balance);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              'Grid Cycle armed: target ${config.tpPercent}% of balance'
              '${targetMoney != null ? ' (~${formatMoney(targetMoney, ref.read(dashboardProvider).currency)})' : ''}, '
              'give-back ${config.trailArmPercent}% / ${config.trailGiveBackPercent.toStringAsFixed(0)}%, '
              '3 cycles. Clear the Grid Cycle fields below to turn it off.',
            ),
            duration: const Duration(seconds: 6),
          ),
        );
    } else {
      // Off by default: leave Grid Cycle exactly as it was (or, if a
      // previous preset tap with the switch on left it armed, clear it back
      // to off) rather than silently carrying a stale armed value forward.
      _gridTpPercentController.clear();
      _gridTrailArmPercentController.clear();
      _gridTrailGiveBackPercentController.clear();
      setState(() => _gridCycles = 1);
    }
    // The controllers' listeners rebuild for their own fields; this one is
    // plain state, so it needs the explicit setState.
    setState(() => _autoRecenter = true);
  }

  /// Sets Range Start/Range End from the current mid-price, extending
  /// [widthPips] in the direction the grid actually trades: below price
  /// for a BUY grid (buying the dip as price falls into the range), above
  /// price for a SELL grid -- never straddling the current price, since a
  /// grid level on the wrong side of price would just fill immediately as
  /// a market order instead of sitting as a pending level. Range Start is
  /// always the near edge (current price), Range End the far edge.
  void _applyRangeAroundMid(double widthPips, ({double bid, double ask, double pipSize, int digits}) market) {
    final mid = (market.bid + market.ask) / 2;
    final isBuy = _direction == OrderSide.buy;
    final far = priceFromPoints(referencePrice: mid, points: widthPips, point: market.pipSize, above: !isBuy);
    // Both controllers already carry a listener (see initState) that
    // triggers a rebuild on change, so no explicit setState needed here.
    _rangeStartController.text = mid.toStringAsFixed(market.digits);
    _rangeEndController.text = far.toStringAsFixed(market.digits);
  }

  /// Extends the Outer SL [offsetPips] beyond whichever end of the
  /// currently entered range sits on the stop side for [_direction] --
  /// below the range for BUY, above it for SELL (see
  /// grid_calculator.dart's validateGridOuterStopLoss for why only that
  /// side is ever valid for a shared outer SL).
  void _applyOuterSlOffset(double offsetPips, ({double bid, double ask, double pipSize, int digits}) market) {
    final start = _rangeStart;
    final end = _rangeEnd;
    if (start == null || end == null) return;
    final isBuy = _direction == OrderSide.buy;
    final edge = isBuy ? (start < end ? start : end) : (start > end ? start : end);
    final outerSl = priceFromPoints(referencePrice: edge, points: offsetPips, point: market.pipSize, above: !isBuy);
    _outerSlController.text = outerSl.toStringAsFixed(market.digits);
  }

  /// Auto-fills TP1/TP2/TP3 as a 1R/2R/3R ladder off the range's near edge
  /// (closest to current price), scaled by [ratio] -- e.g. ratio 2 gives
  /// TP1=2R, TP2=4R, TP3=6R. R is the price distance from that near edge
  /// to the Outer SL, i.e. the same risk distance the outer stop already
  /// represents for the grid. Every field it fills stays a plain,
  /// independently editable TextFormField, so the ladder is just a
  /// starting point the trader can hand-tune afterward.
  void _applyRiskRewardTps(double ratio, ({double bid, double ask, double pipSize, int digits}) market) {
    final start = _rangeStart;
    final end = _rangeEnd;
    final outerSl = _outerSl;
    if (start == null || end == null || outerSl == null) return;
    final isBuy = _direction == OrderSide.buy;
    final nearEdge = isBuy ? math.max(start, end) : math.min(start, end);
    final risk = (nearEdge - outerSl).abs();
    if (risk <= 0) return;
    final reward = risk * ratio;
    final sign = isBuy ? 1 : -1;
    final tp1 = nearEdge + sign * reward;
    final tp2 = nearEdge + sign * reward * 2;
    final tp3 = nearEdge + sign * reward * 3;
    _tp1Controller.text = tp1.toStringAsFixed(market.digits);
    _tp2Controller.text = tp2.toStringAsFixed(market.digits);
    _tp3Controller.text = tp3.toStringAsFixed(market.digits);
  }

  GridPlan? _computeGridPlan(double? balance) {
    final specs = _liveSymbolSpecs();
    final levels = _gridLevels;
    final start = _rangeStart;
    final end = _rangeEnd;
    final outerSl = _outerSl;
    if (specs == null || balance == null || balance <= 0) return null;
    if (levels == null || levels < 2 || start == null || end == null || start == end || outerSl == null || outerSl <= 0) {
      return null;
    }
    if (validateGridOuterStopLoss(direction: _direction, outerStopLoss: outerSl, rangeStart: start, rangeEnd: end) != null) {
      return null;
    }

    try {
      return calculateGridPlan(
        balance: balance,
        totalRiskPercent: _totalRiskPercent,
        rangeStart: start,
        rangeEnd: end,
        gridLevels: levels,
        outerStopLoss: outerSl,
        tickValue: specs.tickValue,
        tickSize: specs.tickSize,
        lotStep: specs.lotStep,
        minLot: specs.minLot,
        maxLot: specs.maxLot,
        lotWeights: _lotSplit.weightsFor(levels),
        direction: _direction,
      );
    } catch (_) {
      return null;
    }
  }

  /// A preset fixes the level count as well as the shares, so "33/33/33"
  /// turns the form into a three-level grid in one tap.
  void _applyLotSplitPreset(GridLotSplitPreset preset) {
    setState(() {
      _lotSplitGeneration++;
      _lotSplit = GridLotSplit.fromPreset(preset);
      _gridLevelsController.text = preset.levels.toString();
    });
  }

  void _setLotSplitMode(GridLotSplitMode mode) {
    setState(() {
      _lotSplitGeneration++;
      final levels = _gridLevels ?? 0;
      // Switching to Custom seeds an even split for the current ladder, so
      // there is always something sensible to edit.
      if (mode == GridLotSplitMode.custom &&
          (_lotSplit.mode != GridLotSplitMode.custom || _lotSplit.customPercents.length != levels) &&
          levels >= 2) {
        _lotSplit = GridLotSplit(
          mode: mode,
          customPercents: List<double>.filled(levels, double.parse((100 / levels).toStringAsFixed(2))),
        );
      } else {
        _lotSplit = _lotSplit.copyWith(mode: mode);
      }
    });
  }

  /// Validates one TP1/TP2/TP3 field ([bucket] 0/1/2) -- blank is valid
  /// (that bucket just runs with no fixed take-profit). Skips the
  /// bucket-range check until Range Start/End/Grid Levels are all filled in,
  /// same as how Outer SL's validator defers to _rangeStart/_rangeEnd.
  String? _validateTp(String? value, int bucket) {
    if (value == null || value.trim().isEmpty) return null;
    final tp = double.tryParse(value.trim());
    if (tp == null || tp <= 0) return 'Must be a positive price';
    final levels = _effectiveLevels;
    final start = _rangeStart;
    final end = _rangeEnd;
    if (levels == null || levels < 2 || start == null || end == null || start == end) return null;
    return validateGridTpLevel(
      direction: _direction,
      tp: tp,
      bucket: bucket,
      gridLevels: levels,
      rangeStart: start,
      rangeEnd: end,
      parts: _tpParts,
    );
  }

  List<GridTpProjection> _computeTpProjections(GridPlan? plan) {
    final specs = _liveSymbolSpecs();
    final levels = _gridLevels;
    if (plan == null || specs == null || levels == null) return const [];
    return estimateGridTpProjections(
      plan: plan,
      gridLevels: levels,
      direction: _direction,
      tickValue: specs.tickValue,
      tickSize: specs.tickSize,
      tp1: _tp1,
      tp2: _tp2,
      tp3: _tp3,
    );
  }

  /// Sizes the fixed-lot grid from the live account and quote, the same
  /// inputs the Max Lot ladder sizes from. Null while a field is blank.
  FixedLotGridResult? _computeFixedResult(DashboardState state) {
    final symbol = _symbol.trim();
    final start = _rangeStart;
    final end = _rangeEnd;
    final sl = _outerSl;
    final lot = double.tryParse(_lotPerLevelController.text.trim());
    final risk = _fixedRisk;
    if (symbol.isEmpty || start == null || end == null || sl == null || lot == null || risk == null) return null;
    if (validateFixedLotRiskPercent(risk) != null) return null;
    final info = state.symbolInfoForSymbol(symbol);
    final tick = state.tickForSymbol(symbol);
    final account = state.accountInfo;
    final balance = state.balance;
    final equity = state.equity;
    if (info == null || tick == null || account == null || balance == null || equity == null) {
      return const FixedLotGridResult.error(FixedLotGridError.missingData);
    }
    // Brokers commonly count open positions and pending orders together
    // against their order limit, as the EA checks before placing.
    var maxOrders = maxFixedLotGridOrders;
    final brokerLimit = account.limitOrders;
    if (brokerLimit != null && brokerLimit > 0) {
      final live = (state.basketStatus?.pendingOrders.length ?? 0) + (state.basketStatus?.positions.length ?? 0);
      maxOrders = math.min(maxOrders, brokerLimit - live);
    }
    return computeFixedLotGrid(
      FixedLotGridInput(
        side: _direction,
        rangeStart: start,
        rangeEnd: end,
        slPrice: sl,
        lotPerLevel: lot,
        riskPercent: risk,
        balance: balance,
        equity: equity,
        freeMargin: account.marginFree,
        leverage: account.leverage,
        bid: tick.bid,
        ask: tick.ask,
        symbol: info,
        tpParts: _tpParts,
        maxOrders: maxOrders,
        stopOutLevel: account.marginSoStopOut ?? MaxLotLadderInput.defaultStopOutPercent,
        stopOutIsMoney: account.marginSoMode == 'MONEY',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(dashboardProvider);
    final notifier = ref.read(dashboardProvider.notifier);
    _fixedResult = _fixedLot ? _computeFixedResult(state) : null;
    final plan = _fixedLot ? null : _computeGridPlan(state.balance);
    // Fixed lot: blocked only once the sizer has an answer and it is "none
    // fits"; while a field is blank or invalid the button stays live so a tap
    // shows the field errors, as in risk-based mode.
    final blockedByEmptyPlan = _fixedLot
        ? (_fixedResult != null && _fixedResult!.plan == null)
        : (plan != null && plan.levels.isEmpty);
    final market = _liveMarket();
    final atr = _liveAtr();

    return SafeArea(
      child: Form(
        key: _formKey,
        child: Column(
          children: [
            Expanded(
              child: ListView(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          children: [
            if (market != null) MarketPreview(bid: market.bid, ask: market.ask),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  flex: 3,
                  child: SymbolSelectorWidget(
              label: null,
              // Collapses into a slim pill once a live price is in.
              compact: market != null,
              selected: _symbol.isEmpty ? const [] : [_symbol],
              errorText: _symbolError,
              onSelectionChanged: (symbols) {
                setState(() {
                  _symbol = symbols.isEmpty ? '' : symbols.first;
                  _symbolError = null;
                });
                if (_symbol.isNotEmpty) ref.read(selectedSymbolProvider.notifier).state = _symbol;
                WidgetsBinding.instance.addPostFrameCallback((_) => _syncSymbolSubscription());
              },
            ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: Tooltip(
                    message:
                        'Every level in the grid is a $_directionLabel order -- a shared outer SL can only be valid on one side.',
                    child: SegmentedButton<OrderSide>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(value: OrderSide.buy, label: Text('BUY')),
                        ButtonSegment(value: OrderSide.sell, label: Text('SELL')),
                      ],
                      selected: {_direction},
                      onSelectionChanged: (selection) => setState(() => _direction = selection.first),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            _ScalpPresetButton(
              atr: atr,
              hasMarket: market != null,
              onPressed: (atr != null && market != null) ? () => _applyScalpPreset(atr, market) : null,
              onEditPreset: () =>
                  showGridPresetEditor(context, initialCategory: _presetCategory() ?? SymbolCategory.all),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Row(
                children: [
                  const Flexible(child: Text('Arm Grid Cycle from preset')),
                  const FeatureInfoIcon(
                    title: 'Arm Grid Cycle from preset',
                    explanation:
                        'Off by default, so tapping the Scalp Grid preset only fills the ladder shape '
                        '(range, levels, outer SL) and leaves Grid Cycle exactly as it was -- it never '
                        'arms auto-close/re-arm on its own. Turn this on before tapping the preset to '
                        'also seed Target %, Give-back arm %/%, and Cycles from the saved per-symbol '
                        'shape (tap the gear to see or edit those numbers). You will still see a banner '
                        'confirming exactly what got armed.',
                    example: 'Switch off: preset fills the ladder only, Grid Cycle stays blank/off. '
                        'Switch on: preset additionally sets Target 0.25%, Give-back 0.15%/40%, 3 cycles '
                        'for a gold-category symbol.',
                  ),
                ],
              ),
              value: _armGridCycleOnPreset,
              onChanged: (value) => setState(() => _armGridCycleOnPreset = value),
            ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _rangeStartController,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: decimalInputFormatters,
                    onChanged: (_) => _onRangeTyped(),
                    decoration: const InputDecoration(labelText: 'Range Start'),
                    validator: (value) => _validateRequiredNumber(value, 'Range Start'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextFormField(
                    controller: _rangeEndController,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: decimalInputFormatters,
                    onChanged: (_) => _onRangeTyped(),
                    decoration: const InputDecoration(labelText: 'Range End'),
                    validator: (value) {
                      final requiredError = _validateRequiredNumber(value, 'Range End');
                      if (requiredError != null) return requiredError;
                      if (double.parse(value!.trim()) == double.parse(_rangeStartController.text.trim())) {
                        return 'Must differ from Range Start';
                      }
                      return null;
                    },
                  ),
                ),
                const SizedBox(width: 8),
                if (_fixedLot)
                  SizedBox(
                    width: 84,
                    child: InputDecorator(
                      decoration: const InputDecoration(labelText: 'Levels', helperText: 'auto'),
                      child: Text(
                        '${_fixedResult?.plan?.gridLevels ?? '--'}',
                        key: const ValueKey('fixed-lot-auto-levels'),
                      ),
                    ),
                  )
                else
                SizedBox(
                  width: 84,
                  child: TextFormField(
                    controller: _gridLevelsController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Levels'),
                    validator: (value) {
                      if (value == null || value.trim().isEmpty) return 'Grid Levels is required';
                      final parsed = int.tryParse(value.trim());
                      if (parsed == null || parsed < 2 || parsed > 500) return 'Must be a whole number between 2 and 500';
                      return null;
                    },
                  ),
                ),
              ],
            ),
            if (_autoRecenter)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'Re-anchor is on: the EA will move this range to the current price.',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (_rangeNotice != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(_rangeNotice!, style: Theme.of(context).textTheme.bodySmall),
              ),
            if (market != null) ...[
              const SizedBox(height: 8),
              QuickOffsetChips(
                label: 'Extend range from current price (${_direction == OrderSide.buy ? 'below' : 'above'})',
                offsets: ref.watch(rangeExtendPresetsProvider),
                onSelected: (width) => _applyRangeAroundMid(width, market),
                onEdit: () => showRangeExtendPresetsEditor(context),
              ),
            ],
            if (!_fixedLot) ...[
            const SizedBox(height: 8),
            _ExpandableSection(
              title: 'Lot split',
              subtitle: _lotSplit.mode.label,
              children: [
                GridLotSplitSection(
                  split: _lotSplit,
                  generation: _lotSplitGeneration,
                  levels: _gridLevels,
                  showHeader: false,
                  onModeChanged: _setLotSplitMode,
                  onPreset: _applyLotSplitPreset,
                  onCustomChanged: (percents) =>
                      setState(() => _lotSplit = _lotSplit.copyWith(customPercents: percents)),
                ),
              ],
            ),
            ],
            const SizedBox(height: 8),
            TextFormField(
              controller: _outerSlController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: decimalInputFormatters,
              decoration: const InputDecoration(labelText: 'Outer SL (price)'),
              validator: (value) {
                final requiredError = _validateRequiredNumber(value, 'Outer SL');
                if (requiredError != null) return requiredError;
                final start = _rangeStart;
                final end = _rangeEnd;
                if (start == null || end == null) return null;
                return validateGridOuterStopLoss(
                  direction: _direction,
                  outerStopLoss: double.parse(value!.trim()),
                  rangeStart: start,
                  rangeEnd: end,
                );
              },
            ),
            if (market != null && _rangeStart != null && _rangeEnd != null) ...[
              const SizedBox(height: 8),
              QuickOffsetChips(
                label: 'Extend beyond the range (${_direction == OrderSide.buy ? 'below' : 'above'})',
                offsets: _outerSlOffsetPresets,
                onSelected: (offset) => _applyOuterSlOffset(offset, market),
              ),
            ],
            const SizedBox(height: 8),
            _ExpandableSection(
              title: 'Take-Profit Ladder',
              subtitle: [_tp1, _tp2, _tp3].where((tp) => tp != null).isEmpty
                  ? 'Optional -- off (legs run with no fixed take-profit)'
                  : 'Set: ${[
                      if (_tp1 != null) 'TP1',
                      if (_tp2 != null) 'TP2',
                      if (_tp3 != null) 'TP3',
                    ].join(', ')}',
              info: const FeatureInfoIcon(
                title: 'Take-Profit Ladder (TP1/TP2/TP3)',
                explanation:
                    'Splits the grid\'s levels into thirds by price -- the closest third to Range '
                    'Start gets TP1, the middle third TP2, the furthest third TP3 -- and gives '
                    'every leg in a bucket that bucket\'s price as its own take-profit. Leave a '
                    'field blank to leave that third of the grid running with no fixed take-profit '
                    '(a runner), same as before this feature existed. The first time a TP1 leg '
                    'actually fills at its take-profit (not a stop-out, not a manual close), the EA '
                    'automatically moves every other still-open, currently-winning leg of this same '
                    'grid to its own breakeven, and closes the worst-performing legs of this grid '
                    '(ranked by floating P&L per lot) -- the percentage is set on the EA '
                    '(InpGridTP1ClosePct, default 50%). This never touches any other grid or account.',
                example: 'A 9-level BUY grid: levels 0-2 target TP1, 3-5 target TP2, 6-8 target TP3. '
                    'Price rises and fills a TP1 leg. The EA immediately moves every other winning '
                    'leg\'s stop to its own breakeven, and force-closes the worst 50% of the '
                    'remaining legs (by floating P&L per lot) -- leaving the rest to run toward '
                    'TP2/TP3 with reduced risk.',
              ),
              children: [
                if (market != null && _rangeStart != null && _rangeEnd != null && _outerSl != null) ...[
                  QuickOffsetChips(
                    label: 'Auto-fill TP1/TP2/TP3 from risk:reward (off Outer SL risk)',
                    offsets: _riskRewardRatios,
                    chipLabelBuilder: (ratio) => '1:${ratio.toStringAsFixed(0)}',
                    onSelected: (ratio) => _applyRiskRewardTps(ratio, market),
                  ),
                  const SizedBox(height: 8),
                ],
                Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: _tp1Controller,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: decimalInputFormatters,
                        decoration: const InputDecoration(labelText: 'TP1 (price)'),
                        validator: (value) => _validateTp(value, 0),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextFormField(
                        controller: _tp2Controller,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: decimalInputFormatters,
                        decoration: const InputDecoration(labelText: 'TP2 (price)'),
                        validator: (value) => _validateTp(value, 1),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextFormField(
                        controller: _tp3Controller,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: decimalInputFormatters,
                        decoration: const InputDecoration(labelText: 'TP3 (price)'),
                        validator: (value) => _validateTp(value, 2),
                      ),
                    ),
                  ],
                ),
                CheckboxListTile(
                  key: const ValueKey('grid-runner-part'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Row(
                    children: [
                      const Flexible(child: Text('4th part open (no TP)')),
                      const FeatureInfoIcon(
                        title: '4th part open',
                        explanation:
                            'Splits the levels into quarters instead of thirds: TP1, TP2 and TP3 each get a '
                            'quarter, and the last quarter (the highest-priced orders) has no take profit and '
                            'runs. It keeps the Outer SL, and is moved to breakeven with the other winners '
                            'when TP1 fills.',
                        example: '9 orders: 2 at TP1, 2 at TP2, 2 at TP3, 3 running with no TP.',
                      ),
                    ],
                  ),
                  value: _runnerPart,
                  onChanged: (value) => setState(() => _runnerPart = value ?? false),
                ),
              ],
            ),
            const SizedBox(height: 8),
            _ExpandableSection(
              key: ValueKey('grid-cycle-section-$_hasCycleExit'),
              title: 'Grid Cycle & Advanced',
              subtitle: _hasCycleExit
                  ? 'Armed -- banks the grid\'s combined profit and re-arms'
                  : 'Optional -- off (deploys as a one-shot grid)',
              badge: _hasCycleExit
                  ? Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.errorContainer,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        'ARMED',
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: Theme.of(context).colorScheme.onErrorContainer,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                    )
                  : null,
              info: const FeatureInfoIcon(
                title: 'Grid Cycle',
                helpId: 'grid',
                explanation:
                    'Exits on what the grid is worth as a whole, rather than on each leg\'s own '
                    'take-profit price. Target % closes every leg of THIS grid once its combined '
                    'floating profit reaches that percent of your balance -- so a cycle can bank a '
                    'net win even while some legs are still red. Give-back arms once the grid has '
                    'been up by the arm %, then closes it if it hands back that percent of its best '
                    'moment. Both are scoped to this one grid: no other grid and no other account is '
                    'ever touched. Cycles is how many times the grid re-arms itself after banking, '
                    'and it only ever re-arms after one of these two exits -- legs stopping out, a '
                    'manual close, or the equity kill-switch all end the grid for good. Leave the '
                    'fields blank to deploy exactly as before.',
                example: 'Balance 10,000, Target 0.25%, Give-back arm 0.15% / 40%, Cycles 3. The grid '
                    'closes as soon as it is up \$25. If it only ever reaches \$18 and then slips '
                    'back to \$10.80 (40% off that peak), the give-back lock banks the \$10.80 '
                    'instead of waiting. Either way the grid re-arms at the new price, up to 3 '
                    'cycles total.',
              ),
              initiallyExpanded: _hasCycleExit,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: _gridTpPercentController,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: decimalInputFormatters,
                        decoration: const InputDecoration(labelText: 'Target %', helperText: 'of balance'),
                        validator: (value) => _validateOptionalPercent(value, 'Target %', max: 5),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextFormField(
                        controller: _gridTrailArmPercentController,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: decimalInputFormatters,
                        decoration: const InputDecoration(labelText: 'Give-back arm %', helperText: 'of balance'),
                        validator: (value) => _validateOptionalPercent(value, 'Give-back arm %', max: 5),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextFormField(
                        controller: _gridTrailGiveBackPercentController,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: decimalInputFormatters,
                        decoration: const InputDecoration(labelText: 'Give-back %', helperText: 'of peak'),
                        validator: _validateGiveBackPercent,
                      ),
                    ),
                  ],
                ),
                if (_targetMoneyEstimate(state.balance) != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Target is about ${formatMoney(_targetMoneyEstimate(state.balance)!, state.currency)} at the current '
                    'balance -- an estimate; the EA re-reads your balance at the start of every cycle.',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.outline),
                  ),
                ],
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: Text('Cycles: $_gridCycles${_gridCycles == 1 ? ' (one-shot)' : ''}'),
                    ),
                    IconButton(
                      onPressed: _gridCycles > 1 ? () => setState(() => _gridCycles--) : null,
                      icon: const Icon(Icons.remove_circle_outline),
                      tooltip: 'Fewer cycles',
                    ),
                    IconButton(
                      onPressed: _gridCycles < 10 ? () => setState(() => _gridCycles++) : null,
                      icon: const Icon(Icons.add_circle_outline),
                      tooltip: 'More cycles',
                    ),
                  ],
                ),
                // Both of these carried a three-line paragraph as a permanent
                // subtitle, which is most of a screen for two switches. The full
                // explanation moved into the info icon this form already uses
                // everywhere else -- there when it is wanted, not underfoot.
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Row(
                    children: [
                      const Flexible(child: Text('Trailing stop on filled legs')),
                      const FeatureInfoIcon(
                        title: 'Trailing stop on filled legs',
                        explanation:
                            'Each leg that fills gets a Chandelier ATR trailing stop that only ever tightens. '
                            'Armed for the whole grid, so one or two filled legs start trailing immediately '
                            'without waiting for the rest of the ladder.',
                        example: 'Three of eight legs have filled. All three are already trailing; the five '
                            'unfilled legs are unaffected until they fill.',
                      ),
                    ],
                  ),
                  value: _trailingStop,
                  onChanged: (value) => setState(() => _trailingStop = value),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Row(
                    children: [
                      const Flexible(child: Text('Re-anchor ladder at deploy')),
                      const FeatureInfoIcon(
                        title: 'Re-anchor ladder at deploy',
                        helpId: 'reanchor',
                        explanation:
                            'The EA slides the whole ladder onto the live price when it deploys, and again at '
                            'each cycle. Width and stop distance stay exactly as set here.',
                        example: 'You set the ladder while EURUSD was 1.0850 but deploy at 1.0900 -- the rungs '
                            'move up with the market instead of sitting 50 pips away.',
                      ),
                    ],
                  ),
                  value: _autoRecenter,
                  onChanged: (value) => setState(() => _autoRecenter = value),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SegmentedButton<bool>(
              key: const ValueKey('grid-sizing-mode'),
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: false, label: Text('Risk-based')),
                ButtonSegment(value: true, label: Text('Fixed lot')),
              ],
              selected: {_fixedLot},
              onSelectionChanged: (selection) => setState(() => _fixedLot = selection.first),
            ),
            const SizedBox(height: 8),
            if (!_fixedLot) ...[
            Text('Total Risk: ${_totalRiskPercent.toStringAsFixed(1)}%', style: Theme.of(context).textTheme.titleSmall),
            Slider(
              value: _totalRiskPercent,
              min: 0.1,
              max: 20,
              divisions: 199,
              label: '${_totalRiskPercent.toStringAsFixed(1)}%',
              onChanged: (value) => setState(() => _totalRiskPercent = value),
            ),
            CopyToRow(sourceRiskPercent: _totalRiskPercent),
            const SizedBox(height: 8),
            _GridSummaryCard(
              plan: plan,
              requestedLevels: _gridLevels,
              currency: ref.watch(dashboardProvider.select((s) => s.currency)),
              showLevelDetail: ref.watch(featureFlagsProvider.select((f) => f.showDetailedTranchePreview)),
              tpProjections: _computeTpProjections(plan),
            ),
            ] else ...[
              FixedLotGridInputs(
                lotController: _lotPerLevelController,
                riskController: _fixedRiskController,
                onRiskChip: (percent) => _fixedRiskController.text = percent.toStringAsFixed(0),
              ),
              const SizedBox(height: 8),
              FixedLotGridPreview(
                result: _fixedResult,
                currency: state.currency,
                digits: state.symbolInfoForSymbol(_symbol.trim())?.digits ?? 5,
                riskPercent: _fixedRisk,
                isBuy: _direction == OrderSide.buy,
                killSwitchPercent: state.eaConfig?.killSwitchEffective?.maxDrawdownPercent,
                tp1: _tp1,
                tp2: _tp2,
                tp3: _tp3,
              ),
            ],
          ],
              ),
            ),
            // Pinned so the deploy button never scrolls out of reach.
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_submitError != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(_submitError!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
                  FilledButton(
              onPressed: blockedByEmptyPlan
                  ? null
                  : switch (state.connectionStatus) {
                      WebSocketConnectionStatus.connected => _submitting ? null : () => _onDeployPressed(context, notifier),
                      WebSocketConnectionStatus.disconnected ||
                      WebSocketConnectionStatus.reconnecting =>
                        notifier.reconnectNow,
                      WebSocketConnectionStatus.connecting => null,
                    },
              child: Text(
                blockedByEmptyPlan
                    ? (_fixedLot ? 'Fewer than 2 orders fit' : 'Risk/SL ratio yields no valid levels')
                    : switch (state.connectionStatus) {
                        WebSocketConnectionStatus.connected => 'Deploy Grid',
                        WebSocketConnectionStatus.disconnected ||
                        WebSocketConnectionStatus.reconnecting =>
                          'Not connected — tap to retry',
                        WebSocketConnectionStatus.connecting => 'Connecting…',
                      },
              ),
            ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String get _directionLabel => _direction == OrderSide.buy ? 'BUY' : 'SELL';

  String? _validateRequiredNumber(String? value, String label) {
    if (value == null || value.trim().isEmpty) return '$label is required';
    final parsed = double.tryParse(value.trim());
    if (parsed == null || parsed <= 0) return '$label must be a positive number';
    return null;
  }

  /// Blank OR 0 is valid for every Grid Cycle field -- either is how each of
  /// them is individually switched off (typing 0 to turn a field off is at
  /// least as natural as clearing it, so it must not read as an error).
  /// Bounds mirror deployStrategyX.schema.ts so a value that would be
  /// rejected at the bridge is caught here first.
  String? _validateOptionalPercent(String? value, String label, {required double max}) {
    if (value == null || value.trim().isEmpty) return null;
    final parsed = double.tryParse(value.trim());
    if (parsed == null || parsed < 0) return '$label must be a positive number';
    if (parsed > max) return 'Must be at most $max%';
    return null;
  }

  /// Give-back % is a fraction of the grid's own peak profit, so 100% or more
  /// would mean "close when it has given back everything", which the lock can
  /// never usefully detect. Also flags the combination that silently does
  /// nothing: a give-back with no arm never fires, because the lock has to arm
  /// before it can trail.
  String? _validateGiveBackPercent(String? value) {
    final hasArm = _gridTrailArmPercent != null;
    if (value == null || value.trim().isEmpty) {
      return hasArm ? 'Required when Give-back arm % is set' : null;
    }
    final parsed = double.tryParse(value.trim());
    if (parsed == null || parsed < 0) return 'Give-back % must be a positive number';
    if (parsed == 0) return hasArm ? 'Required when Give-back arm % is set' : null;
    if (parsed >= 100) return 'Must be under 100%';
    if (!hasArm) return 'Set Give-back arm % too, or this never fires';
    return null;
  }

  /// The `$` the Target % works out to at the currently cached balance.
  /// Advisory: the EA re-resolves the same percent against its own live
  /// balance at the start of each cycle (grid_calculator.dart's
  /// estimateGridCycleTargetMoney).
  double? _targetMoneyEstimate(double? balance) {
    final percent = _gridTpPercent;
    if (percent == null || percent <= 0 || balance == null || balance <= 0) return null;
    return estimateGridCycleTargetMoney(balance: balance, gridTpPercent: percent);
  }

  /// A hand-typed range means "use these prices", so a re-anchor left on by
  /// the preset is switched off rather than silently moving the ladder.
  void _onRangeTyped() {
    if (!_autoRecenter) return;
    setState(() {
      _autoRecenter = false;
      _rangeNotice = 'Re-anchor turned off so the EA uses the range you typed.';
    });
  }

  /// Why the typed range cannot rest as limit orders, or null when fine.
  /// BUY needs the whole range at or below the ask, SELL at or above the bid.
  /// Skipped while re-anchor is on (the EA moves the range) or no quote.
  String? _rangeSideError(double start, double end) {
    if (_autoRecenter) return null;
    final market = _liveMarket();
    if (market == null) return null;
    final reason = validateGridRangeSide(
      direction: _direction,
      rangeStart: start,
      rangeEnd: end,
      bid: market.bid,
      ask: market.ask,
    );
    if (reason != null) return '$reason Move the range, or turn on "Re-anchor ladder at deploy".';
    return null;
  }

  /// The range the EA will use when re-anchor is on: the near edge moves onto
  /// the live ask (BUY) or bid (SELL), width unchanged.
  ({double start, double end})? _reanchoredRange(double start, double end) {
    final market = _liveMarket();
    if (market == null) return null;
    final lo = start < end ? start : end;
    final hi = start < end ? end : start;
    final delta = _direction == OrderSide.buy ? market.ask - hi : market.bid - lo;
    return (start: start + delta, end: end + delta);
  }

  Future<void> _onDeployPressed(BuildContext context, DashboardNotifier notifier) async {
    setState(() => _submitError = null);
    if (!(_formKey.currentState?.validate() ?? false)) return;

    // Sent exactly as the terminal spells it (never uppercased): SymbolSelect
    // on the EA side is case-sensitive, so a broker's "XAUUSDm" must stay
    // "XAUUSDm". The picker hands back the Market Watch entry verbatim,
    // which is precisely why it replaced the old free-text field.
    final symbol = _symbol.trim();
    // The symbol picker isn't a FormField, so its "required" check lives
    // here rather than in the Form's validate() sweep above.
    if (symbol.isEmpty) {
      setState(() => _symbolError = 'Symbol is required');
      return;
    }
    final rangeStart = double.parse(_rangeStartController.text.trim());
    final rangeEnd = double.parse(_rangeEndController.text.trim());
    final sideError = _rangeSideError(rangeStart, rangeEnd);
    if (sideError != null) {
      setState(() => _submitError = sideError);
      return;
    }
    if (_fixedLot) {
      await _deployFixedLot(context, notifier, symbol: symbol, rangeStart: rangeStart, rangeEnd: rangeEnd);
      return;
    }
    final gridLevels = int.parse(_gridLevelsController.text.trim());
    final outerSL = double.parse(_outerSlController.text.trim());
    final tp1 = _tp1;
    final tp2 = _tp2;
    final tp3 = _tp3;

    // A custom split that no longer fits the ladder (levels edited after it
    // was set) is refused here rather than silently sent as something else.
    final splitError = _lotSplit.validate(gridLevels);
    if (splitError != null) {
      setState(() => _submitError = splitError);
      return;
    }
    final lotWeights = _lotSplit.weightsFor(gridLevels);

    final gridTpPercent = _gridTpPercent;
    final gridTrailArmPercent = _gridTrailArmPercent;
    final gridTrailGiveBackPercent = _gridTrailGiveBackPercent;
    // Only send the cycle count when it means something. A grid armed for
    // more than one cycle with neither exit set could never bank one, so it
    // would just sit there -- treat that as "one-shot" rather than sending a
    // count the EA can't act on.
    final gridCycles = _hasCycleExit && _gridCycles > 1 ? _gridCycles : null;

    final confirmed = await _showConfirmationDialog(
      context,
      symbol: symbol,
      direction: _direction,
      rangeStart: rangeStart,
      rangeEnd: rangeEnd,
      gridLevels: gridLevels,
      outerSL: outerSL,
      totalRiskPercent: _totalRiskPercent,
      tp1: tp1,
      tp2: tp2,
      tp3: tp3,
      gridTpPercent: gridTpPercent,
      gridTrailArmPercent: gridTrailArmPercent,
      gridTrailGiveBackPercent: gridTrailGiveBackPercent,
      gridCycles: gridCycles,
      autoRecenter: _autoRecenter,
      lotSplitPercents: lotWeights,
      movedRange: _autoRecenter ? _reanchoredRange(rangeStart, rangeEnd) : null,
      runnerPart: _runnerPart,
    );
    if (confirmed != true || !context.mounted) return;
    final copy = planCopyFor(ref, sourceRiskPercent: _totalRiskPercent);
    if (!await confirmCopyPlan(context, copy, title: 'this grid')) return;
    if (!context.mounted) return;

    setState(() => _submitting = true);
    final deployId = notifier.deployStrategyXGrid(
      symbol: symbol,
      direction: _direction,
      rangeStart: rangeStart,
      rangeEnd: rangeEnd,
      gridLevels: gridLevels,
      outerSL: outerSL,
      totalRiskPercent: _totalRiskPercent,
      tp1: tp1,
      tp2: tp2,
      tp3: tp3,
      gridTpPercent: gridTpPercent,
      gridTrailArmPercent: gridTrailArmPercent,
      gridTrailGiveBackPercent: gridTrailGiveBackPercent,
      gridCycles: gridCycles,
      autoRecenter: _autoRecenter ? true : null,
      trailingStop: _trailingStop,
      lotWeights: lotWeights,
      tpParts: _runnerPart ? 4 : null,
      copy: copy,
    );
    if (!context.mounted) return;
    setState(() => _submitting = false);

    if (deployId == null) {
      setState(() => _submitError = 'Grid was not sent -- check the connection.');
      return;
    }
    _clearAfterDeploy();
  }

  /// Fixed-lot deploy: the sizer's own level count and lot, the typed max
  /// loss as the ceiling the EA re-checks, and the Half/Full tier when the
  /// max loss is 50 or 100. Never copied to other accounts: the count was
  /// sized from this account's balance, margin and stop-out.
  Future<void> _deployFixedLot(
    BuildContext context,
    DashboardNotifier notifier, {
    required String symbol,
    required double rangeStart,
    required double rangeEnd,
  }) async {
    final plan = _fixedResult?.plan;
    final risk = _fixedRisk;
    if (plan == null || risk == null) {
      setState(() => _submitError = 'No grid fits yet -- see the preview above the button.');
      return;
    }
    final tier = riskTierForPercent(risk);
    final gridCycles = _hasCycleExit && _gridCycles > 1 ? _gridCycles : null;
    if (tier != null && gridCycles != null) {
      setState(() => _submitError = 'A Half or Full grid can\'t recycle. Set Cycles to 1 under Grid Cycle.');
      return;
    }
    final state = ref.read(dashboardProvider);
    final digits = state.symbolInfoForSymbol(symbol)?.digits ?? 5;
    final outerSL = double.parse(_outerSlController.text.trim());
    final isBuy = _direction == OrderSide.buy;
    final near = (isBuy ? plan.levels.last : plan.levels.first).toStringAsFixed(digits);
    final far = (isBuy ? plan.levels.first : plan.levels.last).toStringAsFixed(digits);
    final tps = [_tp1, _tp2, _tp3];
    final parts = [
      for (var i = 0; i < plan.partCounts.length; i++)
        if (plan.partCounts[i] > 0)
          i < 3 && tps[i] != null
              ? '${plan.partCounts[i]} at TP${i + 1} ${tps[i]!.toStringAsFixed(digits)}'
              : '${plan.partCounts[i]} with no TP',
    ].join(' · ');
    final body = StringBuffer()
      ..write(
        'Places ${plan.gridLevels} × ${plan.lotPerLevel.toStringAsFixed(2)} lot ${_direction.wireValue} orders on $symbol '
        'from $near ${isBuy ? 'down' : 'up'} to $far. An order at the current price fills at market, the rest are limits. '
        'Every order has stop loss ${outerSL.toStringAsFixed(digits)}.\n\n',
      )
      ..write('Take profit: $parts.\n\n')
      ..write(
        'If every order fills and the SL is hit you lose ≈ ${formatMoney(plan.lossAtSl, state.currency)} '
        '(${plan.effectiveRiskPercent.toStringAsFixed(1)}% of balance).',
      );
    if (gridCycles != null) {
      body.write('\n\nAuto-recycles up to $gridCycles times without asking again.');
    }
    if (tier == GridRiskTier.full) {
      body.write(
        '\n\nFull risk: the EA kill switch is paused until every order of this grid is closed. '
        'Nothing else protects the account while it runs.',
      );
    }
    final confirmed = await confirmDestructiveAction(
      context,
      title: tier == null
          ? 'Fixed-lot grid ${_direction.wireValue} $symbol'
          : '${tier == GridRiskTier.full ? 'Full' : 'Half'} risk grid ${_direction.wireValue} $symbol',
      body: body.toString(),
      confirmLabel: 'Place ${plan.gridLevels} orders',
      danger: tier != null,
    );
    if (!confirmed || !context.mounted) return;

    setState(() => _submitting = true);
    final deployId = notifier.deployStrategyXGrid(
      symbol: symbol,
      direction: _direction,
      rangeStart: rangeStart,
      rangeEnd: rangeEnd,
      gridLevels: plan.gridLevels,
      outerSL: outerSL,
      totalRiskPercent: tier?.percent ?? risk,
      tp1: _tp1,
      tp2: _tp2,
      tp3: _tp3,
      gridTpPercent: _gridTpPercent,
      gridTrailArmPercent: _gridTrailArmPercent,
      gridTrailGiveBackPercent: _gridTrailGiveBackPercent,
      gridCycles: gridCycles,
      autoRecenter: _autoRecenter ? true : null,
      trailingStop: _trailingStop,
      lotPerLevel: plan.lotPerLevel,
      tpParts: _runnerPart ? 4 : null,
      riskTier: tier,
    );
    if (!context.mounted) return;
    setState(() => _submitting = false);
    if (deployId == null) {
      setState(() => _submitError = 'Grid was not sent -- check the connection.');
      return;
    }
    _clearAfterDeploy();
  }

  /// Clears the per-trade fields after a deploy. The sizing choices (mode,
  /// lot, max loss, risk %, the 4th part) stay: they are how the trader
  /// trades, not part of one setup.
  void _clearAfterDeploy() {
    _rangeStartController.clear();
    _rangeEndController.clear();
    _outerSlController.clear();
    _tp1Controller.clear();
    _tp2Controller.clear();
    _tp3Controller.clear();
    _gridTpPercentController.clear();
    _gridTrailArmPercentController.clear();
    _gridTrailGiveBackPercentController.clear();
    setState(() {
      _gridCycles = 1;
      _autoRecenter = false;
      _rangeNotice = null;
      _trailingStop = false;
    });
  }

  Future<bool?> _showConfirmationDialog(
    BuildContext context, {
    required String symbol,
    required OrderSide direction,
    required double rangeStart,
    required double rangeEnd,
    required int gridLevels,
    required double outerSL,
    required double totalRiskPercent,
    double? tp1,
    double? tp2,
    double? tp3,
    double? gridTpPercent,
    double? gridTrailArmPercent,
    double? gridTrailGiveBackPercent,
    int? gridCycles,
    required bool autoRecenter,
    List<double>? lotSplitPercents,
    ({double start, double end})? movedRange,
    bool runnerPart = false,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Confirm grid deploy'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${direction.wireValue} $symbol'),
            Text('Range: $rangeStart -- $rangeEnd'),
            if (movedRange != null)
              Text('Will be moved to: ${movedRange.start.toStringAsFixed(5)} -- ${movedRange.end.toStringAsFixed(5)}'),
            Text('Grid Levels: $gridLevels'),
            Text('Outer SL: $outerSL'),
            Text('Total Risk: ${totalRiskPercent.toStringAsFixed(1)}%'),
            Text(
              lotSplitPercents == null
                  ? 'Lot split: equal risk per level'
                  : 'Lot split (nearest price first): ${formatLotSplit(lotSplitPercents)}',
            ),
            if (tp1 != null) Text('TP1: $tp1'),
            if (tp2 != null) Text('TP2: $tp2'),
            if (tp3 != null) Text('TP3: $tp3'),
            if (runnerPart) const Text('Split into quarters: the last quarter runs with no TP'),
            if (gridTpPercent != null) Text('Cycle target: ${gridTpPercent.toStringAsFixed(2)}% of balance'),
            if (gridTrailArmPercent != null && gridTrailGiveBackPercent != null)
              Text(
                'Give-back lock: arms at ${gridTrailArmPercent.toStringAsFixed(2)}%, '
                'closes on ${gridTrailGiveBackPercent.toStringAsFixed(0)}% off peak',
              ),
            if (autoRecenter) const Text('Re-anchor is on: the EA slides the ladder onto the live price'),
            // Spelled out rather than shown as a bare number: this is the one
            // setting that lets the grid re-enter the market on its own after
            // the trader has walked away.
            if (gridCycles != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Auto-recycles up to $gridCycles times -- after banking a cycle the grid re-arms '
                  'itself at the new price without asking again.',
                  style: TextStyle(color: Theme.of(dialogContext).colorScheme.error, fontWeight: FontWeight.bold),
                ),
              ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Deploy Grid')),
        ],
      ),
    );
  }
}

class _GridSummaryCard extends StatelessWidget {
  const _GridSummaryCard({
    required this.plan,
    required this.requestedLevels,
    this.currency,
    this.showLevelDetail = true,
    this.tpProjections = const [],
  });

  final GridPlan? plan;
  final int? requestedLevels;

  /// Account currency, threaded from the form's own dashboard read -- this
  /// card is a plain StatelessWidget with no provider access of its own.
  final String? currency;

  final bool showLevelDetail;
  final List<GridTpProjection> tpProjections;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final data = plan;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Grid Summary', style: theme.textTheme.titleMedium),
            const SizedBox(height: 12),
            if (data == null)
              Text(
                'Enter the range, grid levels, and a valid outer SL for the EA\'s attached symbol to see the calculated position size.',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
              )
            else ...[
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Total Cash at Risk'),
                  Text(formatMoney(data.totalRiskMoney, currency), style: theme.textTheme.titleSmall),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Total Volume'),
                  Text('${data.totalLots.toStringAsFixed(2)} Lots', style: theme.textTheme.titleSmall),
                ],
              ),
              if (tpProjections.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text('Approx. profit if hit', style: theme.textTheme.labelMedium),
                for (final projection in tpProjections)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('TP${projection.bucket + 1} (${projection.lots.toStringAsFixed(2)} lots)'),
                        Text('~${formatMoney(projection.estimatedProfit, currency)}', style: theme.textTheme.titleSmall),
                      ],
                    ),
                  ),
              ],
              if (showLevelDetail) ...[
                const SizedBox(height: 8),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.only(bottom: 8),
                  title: Text('Level Breakdown (${data.levels.length} of $requestedLevels)'),
                  children: [
                    for (final level in data.levels)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(level.price.toStringAsFixed(5)),
                            Text(
                              level.riskMoney == null
                                  ? '${level.lots.toStringAsFixed(2)} Lots'
                                  : '${level.lots.toStringAsFixed(2)} Lots · ${formatMoney(level.riskMoney!, currency)} risk',
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ],
              if (data.levels.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'Risk/SL ratio yields lot size below broker minimum for every level.',
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                )
              else if (data.skippedLevels > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '${data.skippedLevels} level(s) skipped -- computed lot size was below the broker minimum.',
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

/// One-tap Scalp Grid setup, plus an honest explanation whenever it can't run.
///
/// The preset needs two live inputs the app can't synthesize: a tick (for the
/// price to anchor at) and an ATR reading from the EA's MARKET_REGIME
/// broadcast (for the spacing and stop distance). Both need the picked
/// symbol to actually be streaming -- [_syncSymbolSubscription] requests
/// that as soon as it's picked, but the EA can take a moment to answer with
/// the first tick/ATR reading -- so rather than silently disabling itself
/// the button says which one is missing -- a greyed-out control with no
/// reason is the thing that makes a feature look broken.
class _ScalpPresetButton extends StatelessWidget {
  const _ScalpPresetButton({
    required this.atr,
    required this.hasMarket,
    required this.onPressed,
    required this.onEditPreset,
  });

  final double? atr;
  final bool hasMarket;
  final VoidCallback? onPressed;

  /// Opens the per-[SymbolCategory] preset editor (see
  /// grid_preset_editor_sheet.dart) -- always enabled, independent of
  /// [onPressed]'s ATR/price gating, since editing the saved shape doesn't
  /// need a live reading.
  final VoidCallback onEditPreset;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final String? blockedReason;
    if (!hasMarket) {
      blockedReason = 'Waiting for the EA\'s first live price for this symbol.';
    } else if (atr == null) {
      blockedReason = 'Waiting for the EA\'s first ATR reading for this symbol.';
    } else {
      blockedReason = null;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: onPressed,
                icon: const Icon(Icons.bolt),
                label: const Text('Scalp Grid preset'),
              ),
            ),
            const FeatureInfoIcon(
              title: 'Scalp Grid preset',
              explanation:
                  'Fills the whole form in one tap from the EA\'s live ATR reading: a tight ladder '
                  'anchored at the current price and running only in the direction you\'re trading, '
                  'an outer SL clear of every level, and a Grid Cycle that banks the grid\'s '
                  'combined profit and re-arms itself. Every field it writes stays editable -- it is '
                  'a starting point, not a lock. It clears the TP ladder, because a scalp cycle exits '
                  'on what the grid is worth as a whole rather than on each leg\'s own price, and it '
                  'leaves Total Risk % alone. The shape itself (step/SL width, grid levels, cycle '
                  'percentages) is configurable per symbol category -- tap the gear to edit it.',
              example: 'ATR 0.00120 on a BUY grid with the ask at 1.10000: 5 levels spaced 0.00060 '
                  'apart running from 1.10000 down to 1.09760, outer SL at 1.09520, target 0.25% of '
                  'balance, 3 cycles.',
            ),
            IconButton(
              onPressed: onEditPreset,
              icon: const Icon(Icons.tune),
              tooltip: 'Edit preset for this symbol\'s category',
            ),
          ],
        ),
        if (blockedReason != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              blockedReason,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
            ),
          ),
      ],
    );
  }
}

/// A collapsed-by-default card for an optional/advanced part of the form --
/// the ladder shape (Lot split), the Take-Profit Ladder, and Grid Cycle plus
/// its two switches. Collapsed, it still shows a one-line summary (and an
/// ARMED [badge] where relevant) so nothing important is hidden, only the
/// controls for it -- the same fields, same validators, same everything, just
/// not all on screen by default the way the pre-collapse form had them.
class _ExpandableSection extends StatelessWidget {
  const _ExpandableSection({
    super.key,
    required this.title,
    required this.subtitle,
    required this.children,
    this.badge,
    this.info,
    this.initiallyExpanded = false,
  });

  final String title;
  final String subtitle;
  final Widget? badge;
  final Widget? info;
  final bool initiallyExpanded;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        // No raw color literal here (see no_raw_colors_test.dart): a
        // borderless shape hides the default divider line ExpansionTile
        // draws around its children during the expand animation, same
        // visual effect as overriding dividerColor without touching Colors.
        shape: const RoundedRectangleBorder(side: BorderSide.none),
        collapsedShape: const RoundedRectangleBorder(side: BorderSide.none),
        initiallyExpanded: initiallyExpanded,
        // Keep collapsed children mounted: FormState.validate() only visits
        // mounted fields, so a collapsed Lot split / TP ladder / Advanced
        // section skipped its validators while Deploy still sent its values.
        maintainState: true,
        title: Row(
          children: [
            Flexible(child: Text(title, style: theme.textTheme.titleSmall)),
            if (badge != null) ...[const SizedBox(width: 8), badge!],
            if (info != null) info!,
          ],
        ),
        subtitle: Text(subtitle, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline)),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }
}
