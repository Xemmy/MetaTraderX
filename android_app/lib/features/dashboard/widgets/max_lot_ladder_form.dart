import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/deploy_max_lot_ladder.dart';
import '../../../core/models/execute_order.dart';
import '../../../core/models/max_lot_ladder_status.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/settings/max_lot_prefs.dart';
import '../../../core/settings/selected_symbol_provider.dart';
import '../../../core/utils/format_money.dart';
import '../../../core/utils/max_lot_ladder_calculator.dart';
import '../../../core/utils/sl_quick_fill.dart';
import '../../../widgets/confirm_destructive_action.dart';
import '../../../widgets/symbol_selector_widget.dart';
import '../providers/dashboard_providers.dart';
import '../state/dashboard_state.dart';
import 'market_preview.dart';
import '../../../core/utils/input_formatters.dart';

/// Execution tab "Max Lot" mode: pick the pair, BUY or SELL, Full or Half,
/// and type the stop price. Everything else is computed by
/// [computeMaxLotLadder] from the live account and quote: minimum-size
/// orders from the market down (or up) to just short of the stop, as many as
/// the chosen share of balance, the margin and the broker's stop-out allow --
/// and larger orders when the order limit is reached first.
///
/// Sends exactly one DEPLOY_MAX_LOT_LADDER to the selected account; it is
/// never copied to other accounts, because the ladder was sized from this
/// account's numbers.
class MaxLotLadderForm extends ConsumerStatefulWidget {
  const MaxLotLadderForm({super.key});

  @override
  ConsumerState<MaxLotLadderForm> createState() => _MaxLotLadderFormState();
}

class _MaxLotLadderFormState extends ConsumerState<MaxLotLadderForm> {
  final _slController = TextEditingController();
  final _maxOrdersController = TextEditingController();
  final _slDistanceController = TextEditingController();

  String _symbol = '';
  OrderSide _side = OrderSide.buy;
  MaxLotRisk _risk = MaxLotRisk.half;
  bool _submitting = false;

  /// Same Multi-Symbol Price Streaming lifecycle as strategy_x_grid_form.dart:
  /// the symbol this form asked the EA to stream, so it can be unwatched.
  String? _watchedSymbol;

  @override
  void initState() {
    super.initState();
    _symbol = ref.read(selectedSymbolProvider) ?? ref.read(dashboardProvider).symbolInfo?.name ?? '';
    _maxOrdersController.text = ref.read(maxLotMaxOrdersProvider).toString();
    _slDistanceController.text = _formatDistance(ref.read(maxLotSlDistanceProvider));
    _slController.addListener(() => setState(() {}));
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncSymbolSubscription());
  }

  @override
  void dispose() {
    final symbol = _watchedSymbol;
    if (symbol != null) ref.read(dashboardProvider.notifier).unwatchSymbol(symbol);
    _slController.dispose();
    _maxOrdersController.dispose();
    _slDistanceController.dispose();
    super.dispose();
  }

  static String _formatDistance(double d) => d == d.roundToDouble() ? d.toInt().toString() : d.toString();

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

  /// The order cap the sizer may use: the trader's setting, the broker's
  /// remaining allowance when the EA reports one, and 500. Brokers commonly
  /// count open positions and pending orders together against the limit
  /// (10040 once it binds), so both are subtracted, as the EA checks.
  int _maxOrders(DashboardState state, int setting) {
    var cap = setting;
    final brokerLimit = state.accountInfo?.limitOrders;
    if (brokerLimit != null && brokerLimit > 0) {
      final pendingNow = state.basketStatus?.pendingOrders.length ?? 0;
      final positionsNow = state.basketStatus?.positions.length ?? 0;
      final remaining = brokerLimit - pendingNow - positionsNow;
      if (remaining < cap) cap = remaining;
    }
    return cap.clamp(0, MaxLotPrefsRepository.maxAllowed);
  }

  MaxLotLadderResult? _compute(DashboardState state, int maxOrdersSetting, double slDistance) {
    final symbol = _symbol.trim();
    final sl = double.tryParse(_slController.text.trim());
    if (symbol.isEmpty || sl == null) return null;
    final info = state.symbolInfoForSymbol(symbol);
    final tick = state.tickForSymbol(symbol);
    final account = state.accountInfo;
    final balance = state.balance;
    final equity = state.equity;
    if (info == null || tick == null || account == null || balance == null || equity == null) {
      return const MaxLotLadderResult.error(MaxLotLadderError.missingData);
    }
    final stopOutIsMoney = account.marginSoMode == 'MONEY';
    return computeMaxLotLadder(
      MaxLotLadderInput(
        side: _side,
        slPrice: sl,
        risk: _risk,
        balance: balance,
        equity: equity,
        freeMargin: account.marginFree,
        leverage: account.leverage,
        bid: tick.bid,
        ask: tick.ask,
        symbol: info,
        maxOrders: _maxOrders(state, maxOrdersSetting),
        stopOutLevel: account.marginSoStopOut ?? MaxLotLadderInput.defaultStopOutPercent,
        stopOutIsMoney: stopOutIsMoney,
        lastOrderSlDistance: slDistance,
      ),
    );
  }

  Future<void> _onPlacePressed(MaxLotLadderPlan plan, DashboardState state) async {
    final digits = state.symbolInfoForSymbol(_symbol)?.digits ?? 5;
    final sl = double.parse(_slController.text.trim());
    final currency = state.currency;
    final sideWord = _side == OrderSide.buy ? 'buy' : 'sell';
    final limits = plan.orderCount - 1;
    final body = StringBuffer()
      ..write(
        'Places ${plan.orderCount} × ${plan.lotPerLevel.toStringAsFixed(2)} lot ${_side.wireValue} orders on $_symbol: '
        '1 at market (≈ ${plan.entry.toStringAsFixed(digits)})',
      )
      ..write(limits > 0 ? ' and $limits $sideWord limits down to ${plan.lastLevel.toStringAsFixed(digits)}' : '')
      ..write('. Every order has stop loss ${sl.toStringAsFixed(digits)} and no take-profit.\n\n')
      ..write(
        'If every order fills and the stop is hit you lose ≈ ${formatMoney(plan.lossAtSl, currency)} '
        '(${plan.effectiveRiskPercent.toStringAsFixed(0)}% of balance).\n\n',
      )
      ..write('The remaining limit orders are cancelled as soon as any position from this ladder closes.');
    if (_risk == MaxLotRisk.full) {
      body.write(
        '\n\nFull risk: the bridge drawdown guard is skipped for this ladder, and the EA kill-switch is '
        'paused until the ladder closes. Nothing else protects the account while it runs.',
      );
    }
    final confirmed = await confirmDestructiveAction(
      context,
      title: '${_risk == MaxLotRisk.full ? 'Full' : 'Half'} risk ${_side.wireValue} $_symbol',
      body: body.toString(),
      confirmLabel: 'Place ${plan.orderCount} orders',
    );
    if (!confirmed || !mounted) return;
    setState(() => _submitting = true);
    ref
        .read(dashboardProvider.notifier)
        .deployMaxLotLadder(symbol: _symbol, direction: _side, slPrice: sl, risk: _risk, plan: plan);
    if (mounted) setState(() => _submitting = false);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(dashboardProvider);
    final maxOrdersSetting = ref.watch(maxLotMaxOrdersProvider);
    ref.listen<int>(maxLotMaxOrdersProvider, (_, next) {
      if (int.tryParse(_maxOrdersController.text) != next) _maxOrdersController.text = next.toString();
    });
    final slDistance = ref.watch(maxLotSlDistanceProvider);
    ref.listen<double>(maxLotSlDistanceProvider, (_, next) {
      if (double.tryParse(_slDistanceController.text) != next) _slDistanceController.text = _formatDistance(next);
    });
    // The form can open before the EA's first ACCOUNT_INFO; adopt the chart
    // symbol once it arrives rather than leaving the pair blank.
    final chartSymbol = state.symbolInfo?.name;
    if (_symbol.isEmpty && chartSymbol != null && chartSymbol.isNotEmpty) {
      _symbol = chartSymbol;
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncSymbolSubscription());
    }
    final theme = Theme.of(context);
    final tick = _symbol.isEmpty ? null : state.tickForSymbol(_symbol);
    final result = _compute(state, maxOrdersSetting, slDistance);
    final plan = result?.plan;
    final connected = state.connectionStatus == WebSocketConnectionStatus.connected;
    final halted = state.emergencyHalt != null;
    final activeHere = state.maxLotLadders.values
        .where((l) => l.state == MaxLotLadderState.active && l.symbol.toUpperCase() == _symbol.toUpperCase())
        .toList();

    String? blockReason;
    if (!connected) {
      blockReason = 'Not connected to the bridge.';
    } else if (halted) {
      blockReason = 'The EA safety lockout is active. Reset it before opening new trades.';
    }

    const gap = SizedBox(height: 8);
    const dense = EdgeInsets.symmetric(horizontal: 10, vertical: 10);
    return SafeArea(
      child: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              children: [
                if (tick != null) MarketPreview(bid: tick.bid, ask: tick.ask),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      flex: 3,
                      child: SymbolSelectorWidget(
                        label: null,
                        // Collapses into a slim pill once a live price is in.
                        compact: tick != null,
                        selected: _symbol.isEmpty ? const [] : [_symbol],
                        onSelectionChanged: (symbols) {
                          setState(() => _symbol = symbols.isEmpty ? '' : symbols.first);
                          if (_symbol.isNotEmpty) ref.read(selectedSymbolProvider.notifier).state = _symbol;
                          WidgetsBinding.instance.addPostFrameCallback((_) => _syncSymbolSubscription());
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: SegmentedButton<OrderSide>(
                        key: const Key('maxLotSide'),
                        showSelectedIcon: false,
                        segments: const [
                          ButtonSegment(value: OrderSide.buy, label: Text('BUY')),
                          ButtonSegment(value: OrderSide.sell, label: Text('SELL')),
                        ],
                        selected: {_side},
                        onSelectionChanged: (s) => setState(() => _side = s.first),
                      ),
                    ),
                  ],
                ),
                gap,
                SegmentedButton<MaxLotRisk>(
                  key: const Key('maxLotRisk'),
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: MaxLotRisk.full, label: Text('FULL · lose 100%')),
                    ButtonSegment(value: MaxLotRisk.half, label: Text('HALF · lose 50%')),
                  ],
                  selected: {_risk},
                  onSelectionChanged: (s) => setState(() => _risk = s.first),
                ),
                gap,
                TextField(
                  key: const Key('maxLotSlPrice'),
                  controller: _slController,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: decimalInputFormatters,
                  decoration: InputDecoration(
                    labelText: 'Stop loss price',
                    hintText: _side == OrderSide.buy ? 'Below the current price' : 'Above the current price',
                    isDense: true,
                    contentPadding: dense,
                    border: const OutlineInputBorder(),
                  ),
                ),
                // One tap to a stop a fixed share of price away, on the
                // losing side of the chosen direction. Disabled until a live
                // quote is in hand -- there is nothing to measure from.
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        _side == OrderSide.buy ? 'SL below:' : 'SL above:',
                        style: theme.textTheme.bodySmall,
                      ),
                      for (final pct in kSlQuickFillPercents)
                        ActionChip(
                          key: Key('maxLotSlFill_${slQuickFillLabel(pct).replaceAll('%', '')}'),
                          visualDensity: VisualDensity.compact,
                          avatar: Icon(
                            _side == OrderSide.buy ? Icons.south : Icons.north,
                            size: 14,
                          ),
                          label: Text(slQuickFillLabel(pct)),
                          onPressed: tick == null
                              ? null
                              : () {
                                  final digits = state.symbolInfoForSymbol(_symbol)?.digits ?? 5;
                                  final sl = quickFillStopLoss(
                                    side: _side,
                                    bid: tick.bid,
                                    ask: tick.ask,
                                    percent: pct,
                                    digits: digits,
                                  );
                                  setState(() => _slController.text = sl.toStringAsFixed(digits));
                                },
                        ),
                    ],
                  ),
                ),
                gap,
                Row(
                  children: [
                    Expanded(
                      child: Tooltip(
                        message: 'Upper limit on the number of orders (1–500). Many brokers cap pending orders.',
                        child: TextField(
                          key: const Key('maxLotMaxOrders'),
                          controller: _maxOrdersController,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Max orders',
                            isDense: true,
                            contentPadding: dense,
                            border: OutlineInputBorder(),
                          ),
                          onChanged: (text) {
                            final value = int.tryParse(text.trim());
                            if (value != null && value > 0) ref.read(maxLotMaxOrdersProvider.notifier).set(value);
                          },
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Tooltip(
                        message:
                            'Last order to SL distance, in price units (5 = \$5 on gold). 0 = closest the broker allows. The last order never sits nearer the stop than this.',
                        child: TextField(
                          key: const Key('maxLotSlDistance'),
                          controller: _slDistanceController,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          inputFormatters: decimalInputFormatters,
                          decoration: const InputDecoration(
                            labelText: 'Last → SL dist.',
                            isDense: true,
                            contentPadding: dense,
                            border: OutlineInputBorder(),
                          ),
                          onChanged: (text) {
                            final value = double.tryParse(text.trim());
                            if (value != null && value >= 0) ref.read(maxLotSlDistanceProvider.notifier).set(value);
                          },
                        ),
                      ),
                    ),
                  ],
                ),
                gap,
                _PreviewCard(result: result, currency: state.currency, digits: state.symbolInfoForSymbol(_symbol)?.digits),
                if (activeHere.isNotEmpty) ...[
                  gap,
                  for (final ladder in activeHere) _ActiveLadderTile(ladder: ladder),
                ],
                if (blockReason != null) ...[
                  gap,
                  Text(blockReason, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
                ],
              ],
            ),
          ),
          // Pinned so the trader never scrolls to reach it.
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                key: const Key('maxLotPlace'),
                style: FilledButton.styleFrom(
                  backgroundColor: _side == OrderSide.buy ? context.tokens.positive : context.tokens.negative,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                onPressed: plan == null || blockReason != null || _submitting ? null : () => _onPlacePressed(plan, state),
                child: Text(plan == null ? 'Place orders' : 'Place ${plan.orderCount} ${_side.wireValue} orders'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PreviewCard extends StatelessWidget {
  const _PreviewCard({required this.result, required this.currency, required this.digits});

  final MaxLotLadderResult? result;
  final String? currency;
  final int? digits;

  static String _limitText(MaxLotLimit limit) => switch (limit) {
    MaxLotLimit.risk => 'Sized to the full risk you chose.',
    MaxLotLimit.margin => 'Cut to what your free margin can fill. Risk is below your choice.',
    MaxLotLimit.stopOut => 'Cut so the broker stop-out cannot close you before your stop. Risk is below your choice.',
    MaxLotLimit.orderCap => 'Cut to the max ladder orders limit.',
    MaxLotLimit.range => 'The stop is close: orders are already one price tick apart.',
    MaxLotLimit.lotCap => 'Each order is at the 1-lot per-order ceiling. Risk is below your choice.',
  };

  static String _errorText(MaxLotLadderError error) => switch (error) {
    MaxLotLadderError.missingData => 'Waiting for the price, symbol specs and account data from the EA.',
    MaxLotLadderError.slWrongSide => 'The stop must be below the price for a BUY and above it for a SELL.',
    MaxLotLadderError.slTooClose => 'The stop is too close to the price for the broker to accept any order.',
    MaxLotLadderError.tooSmall => 'Not even one minimum-size order fits your balance and margin with this stop.',
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final r = result;
    Widget child;
    if (r == null) {
      child = Text('Type a stop loss price to see the ladder.', style: theme.textTheme.bodyMedium);
    } else if (r.error != null) {
      child = Text(_errorText(r.error!), style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.error));
    } else {
      final p = r.plan!;
      final d = digits ?? 5;
      child = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${p.orderCount} orders × ${p.lotPerLevel.toStringAsFixed(2)} lot = ${p.totalLots.toStringAsFixed(2)} lot',
            key: const Key('maxLotSummary'),
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 4),
          _row(theme, 'From', '${p.entry.toStringAsFixed(d)} (now)'),
          _row(theme, 'To', p.lastLevel.toStringAsFixed(d)),
          _row(theme, 'Loss if all fill and SL hits', formatMoney(-p.lossAtSl, currency)),
          _row(theme, 'Share of balance', '${p.effectiveRiskPercent.toStringAsFixed(1)}%'),
          _row(theme, 'Margin if all fill', formatMoney(p.marginAllFilled, currency)),
          const SizedBox(height: 4),
          Text(
            '${p.lotRaised ? 'Order limit reached, so each order is larger than the minimum. ' : ''}'
            '${_limitText(p.limitedBy)}',
            key: const Key('maxLotLimitNote'),
            style: theme.textTheme.bodySmall,
          ),
        ],
      );
    }
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(padding: const EdgeInsets.all(10), child: child),
    );
  }

  Widget _row(ThemeData theme, String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 1),
    child: Row(
      children: [
        Expanded(child: Text(label, style: theme.textTheme.bodySmall)),
        Text(value, style: theme.textTheme.bodyMedium?.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
      ],
    ),
  );
}

class _ActiveLadderTile extends StatelessWidget {
  const _ActiveLadderTile({required this.ladder});

  final MaxLotLadderStatus ladder;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      color: ladder.killSwitchPaused ? theme.colorScheme.errorContainer : null,
      child: ListTile(
        dense: true,
        title: Text('Ladder running · ${ladder.riskPercent == 100 ? 'Full' : 'Half'} risk'),
        subtitle: Text(
          '${ladder.filled} open, ${ladder.pending} waiting'
          '${ladder.failed > 0 ? ', ${ladder.failed} refused by broker' : ''}'
          '${ladder.killSwitchPaused ? '\nEA kill-switch paused until this ladder closes' : ''}',
        ),
      ),
    );
  }
}
