import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/connection_status.dart';
import '../../../core/settings/selected_symbol_provider.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import '../../../widgets/symbol_selector_widget.dart';
import '../../copy_trade/copy_trade_ui.dart';
import '../providers/dashboard_providers.dart';
import '../state/dashboard_notifier.dart';
import 'feature_info_icon.dart';
import 'market_preview.dart';
import '../../../core/utils/input_formatters.dart';

/// Strategy Z VWAP tab: deploys a standing XAUUSD-oriented (but
/// symbol-agnostic) scalp that fades extreme moves away from the day's VWAP
/// back toward it, via DEPLOY_STRATEGY_Z_VWAP. Unlike Strategy X Grid this
/// doesn't place a fixed set of legs -- it arms a per-symbol watcher on the
/// EA (mt5_ea/StrategyZ_VWAP.mqh) that keeps evaluating the entry signal on
/// every closed candle until the EA is restarted, so there is no lot-size
/// preview here (position size is only known once a signal actually fires
/// and the EA computes it against the risk % and the hard SL distance).
class StrategyZVwapForm extends ConsumerStatefulWidget {
  const StrategyZVwapForm({super.key});

  @override
  ConsumerState<StrategyZVwapForm> createState() => _StrategyZVwapFormState();
}

class _StrategyZVwapFormState extends ConsumerState<StrategyZVwapForm> {
  static const _defaultAtrMultiplier = 2.5;
  static const _defaultTimeExitCandles = 5;

  final _formKey = GlobalKey<FormState>();
  final _atrMultiplierController = TextEditingController(text: _defaultAtrMultiplier.toString());
  final _timeExitCandlesController = TextEditingController(text: _defaultTimeExitCandles.toString());

  /// Broker spelling chosen in the symbol picker (Dynamic Symbol
  /// Synchronization). Empty until the trader picks one -- the old default
  /// of pre-filling "XAUUSD" is gone deliberately: on a broker that calls it
  /// "XAUUSDm" or "GOLD" that default was simply wrong, and a wrong default
  /// is worse than an empty required field.
  String _symbol = '';
  double _totalRiskPercent = 1.0;
  bool _warningAcknowledged = false;
  String? _symbolError;
  String? _submitError;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _symbol = ref.read(selectedSymbolProvider) ?? '';
  }

  @override
  void dispose() {
    _atrMultiplierController.dispose();
    _timeExitCandlesController.dispose();
    super.dispose();
  }

  /// True while the typed symbol looks like the volatile, high-spread
  /// instrument this strategy was built for -- gates the warning overlay's
  /// acknowledgement gate (a EURUSD deploy still works, it just isn't
  /// nagged about XAUUSD-specific volatility).
  bool get _isXauSymbol => _symbol.trim().toUpperCase().startsWith('XAU');

  /// Live bid/ask for the typed symbol -- only ever available when it
  /// matches the EA's own attached chart symbol, same limitation every
  /// other deployment form in this app has.
  ({double bid, double ask})? _liveMarket() {
    final state = ref.read(dashboardProvider);
    final symbolInfo = state.symbolInfo;
    final tick = state.latestTick;
    final typed = _symbol.trim();
    if (symbolInfo == null || tick == null || typed.isEmpty) return null;
    if (symbolInfo.name.toUpperCase() != typed.toUpperCase()) return null;
    if (tick.symbol.toUpperCase() != typed.toUpperCase()) return null;
    return (bid: tick.bid, ask: tick.ask);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(dashboardProvider);
    final notifier = ref.read(dashboardProvider.notifier);
    final market = _liveMarket();
    final needsAcknowledgement = _isXauSymbol && !_warningAcknowledged;

    return SafeArea(
      child: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (market != null) MarketPreview(bid: market.bid, ask: market.ask),
            const _HowScalpingWorksCard(),
            const SizedBox(height: 16),
            SymbolSelectorWidget(
              selected: _symbol.isEmpty ? const [] : [_symbol],
              errorText: _symbolError,
              onSelectionChanged: (symbols) => setState(() {
                _symbol = symbols.isEmpty ? '' : symbols.first;
                if (_symbol.isNotEmpty) ref.read(selectedSymbolProvider.notifier).state = _symbol;
                _symbolError = null;
                // A different instrument is a different risk picture, so the
                // XAUUSD volatility acknowledgement has to be re-given.
                _warningAcknowledged = false;
              }),
            ),
            if (_isXauSymbol) ...[
              const SizedBox(height: 16),
              _XauVolatilityWarning(acknowledged: _warningAcknowledged, onAcknowledge: () => setState(() => _warningAcknowledged = true)),
            ],
            const SizedBox(height: 16),
            Row(
              children: [
                Text('Fade band & time exit', style: Theme.of(context).textTheme.titleMedium),
                const FeatureInfoIcon(
                  title: 'ATR Multiplier & Time-Based Exit',
                  explanation:
                      'The fade band sits at the day\'s VWAP +/- ATR(14) * this multiplier. A candle that '
                      'closes beyond the band and reverses (closes back toward VWAP) triggers an entry '
                      'targeting the VWAP line, with a hard stop loss a fixed distance beyond entry. If the '
                      'trade is still open after this many closed candles without hitting the target, the EA '
                      'force-closes it at market rather than let a scalp sit open indefinitely.',
                  example: 'ATR multiplier 2.5, time exit 5 candles: price closes above VWAP + 2.5x ATR on a '
                      'bearish candle -- the EA sells, targeting VWAP, with a fixed stop loss. If neither the '
                      'target nor the stop is hit within 5 candles, the position is closed at market.',
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _atrMultiplierController,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: decimalInputFormatters,
                    decoration: const InputDecoration(labelText: 'ATR Multiplier'),
                    validator: (value) => _validatePositiveNumber(value, 'ATR Multiplier'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextFormField(
                    controller: _timeExitCandlesController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Time Exit (candles)'),
                    validator: (value) {
                      if (value == null || value.trim().isEmpty) return 'Required';
                      final parsed = int.tryParse(value.trim());
                      if (parsed == null || parsed <= 0) return 'Must be a positive whole number';
                      return null;
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text('Total Risk: ${_totalRiskPercent.toStringAsFixed(1)}%', style: Theme.of(context).textTheme.titleMedium),
            Slider(
              value: _totalRiskPercent,
              min: 0.1,
              max: 20,
              divisions: 199,
              label: '${_totalRiskPercent.toStringAsFixed(1)}%',
              onChanged: (value) => setState(() => _totalRiskPercent = value),
            ),
            const SizedBox(height: 8),
            CopyToRow(sourceRiskPercent: _totalRiskPercent),
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Deploy Summary', style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 8),
                    Text(
                      'Arms a standing watcher on ${_symbol.trim().isEmpty ? '(symbol)' : _symbol.trim()} '
                      '-- the EA fades every qualifying VWAP band breakout automatically, and keeps watching after every trade. '
                      'Closing a position does not stop it. It cannot be stopped on its own from the app: switching '
                      'Auto-Strategy off pauses every standing watcher, and restarting the EA removes it. Deploying '
                      'again on the same symbol adds a second watcher. '
                      'There is no fixed lot size shown here: it\'s computed by the EA at signal time from the risk % above.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.outline),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'A daily loss limit applies to NEW deploys only: after a run of losing trades on this strategy '
                      '(3 by default, set on the bridge) the bridge refuses further deploys until midnight (server time). '
                      'A watcher that is already armed keeps trading.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24),
            if (_submitError != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(_submitError!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            FilledButton(
              onPressed: needsAcknowledgement
                  ? null
                  : switch (state.connectionStatus) {
                      WebSocketConnectionStatus.connected => _submitting ? null : () => _onDeployPressed(context, notifier),
                      WebSocketConnectionStatus.disconnected ||
                      WebSocketConnectionStatus.reconnecting =>
                        notifier.reconnectNow,
                      WebSocketConnectionStatus.connecting => null,
                    },
              child: Text(
                needsAcknowledgement
                    ? 'Acknowledge the warning above'
                    : switch (state.connectionStatus) {
                        WebSocketConnectionStatus.connected => 'Deploy Scalp',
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
    );
  }

  String? _validatePositiveNumber(String? value, String label) {
    if (value == null || value.trim().isEmpty) return '$label is required';
    final parsed = double.tryParse(value.trim());
    if (parsed == null || parsed <= 0) return '$label must be a positive number';
    return null;
  }

  Future<void> _onDeployPressed(BuildContext context, DashboardNotifier notifier) async {
    setState(() => _submitError = null);
    if (!(_formKey.currentState?.validate() ?? false)) return;

    // The symbol picker isn't a FormField, so its "required" check lives
    // here rather than in the Form's validate() sweep above.
    final symbol = _symbol.trim();
    if (symbol.isEmpty) {
      setState(() => _symbolError = 'Symbol is required');
      return;
    }
    final atrMultiplier = double.parse(_atrMultiplierController.text.trim());
    final timeExitCandles = int.parse(_timeExitCandlesController.text.trim());

    final confirmed = await _showConfirmationDialog(
      context,
      symbol: symbol,
      totalRiskPercent: _totalRiskPercent,
      atrMultiplier: atrMultiplier,
      timeExitCandles: timeExitCandles,
    );
    if (confirmed != true || !context.mounted) return;
    final copy = planCopyFor(ref, sourceRiskPercent: _totalRiskPercent);
    if (!await confirmCopyPlan(context, copy, title: 'this VWAP Fade')) return;
    if (!context.mounted) return;

    setState(() => _submitting = true);
    final deployId = notifier.deployStrategyZVwap(
      symbol: symbol,
      totalRiskPercent: _totalRiskPercent,
      atrMultiplier: atrMultiplier,
      timeExitCandles: timeExitCandles,
      copy: copy,
    );
    if (!context.mounted) return;
    setState(() => _submitting = false);

    if (deployId == null) {
      setState(() => _submitError = 'Deploy was not sent -- check the connection.');
    }
  }

  Future<bool?> _showConfirmationDialog(
    BuildContext context, {
    required String symbol,
    required double totalRiskPercent,
    required double atrMultiplier,
    required int timeExitCandles,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Confirm VWAP Fade deploy'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Symbol: $symbol'),
            Text('Total Risk: ${totalRiskPercent.toStringAsFixed(1)}%'),
            Text('ATR Multiplier: ${atrMultiplier.toStringAsFixed(2)}'),
            Text('Time Exit: $timeExitCandles candle(s)'),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Deploy Scalp')),
        ],
      ),
    );
  }
}

/// Warning overlay for a XAUUSD (gold) deploy: high volatility and the
/// strategy's own strict daily loss limit both warrant an explicit
/// acknowledgement before the Deploy button unlocks -- see [_isXauSymbol].
/// Plain-language answer to "how does this work, and where is Buy/Sell?".
///
/// This form has no direction control and no lot size, which reads as
/// missing rather than deliberate unless it is said outright. Both absences
/// are the same fact: this screen does not open a trade at all. It arms a
/// standing rule on the EA, and the EA decides side and size later, when a
/// signal actually fires.
///
/// Deliberately at the very top, above the symbol picker: it explains what
/// the trader is about to configure, so it has to arrive before the fields
/// rather than as a footnote under them.
class _HowScalpingWorksCard extends StatelessWidget {
  const _HowScalpingWorksCard();

  static const _points = [
    (
      icon: Icons.schedule,
      text: 'This does not open a trade now. It arms a rule that watches the '
          'symbol and waits.',
    ),
    (
      icon: Icons.swap_vert,
      text: 'There is no Buy or Sell to pick because the rule chooses: it sells '
          'when price stretches above the band and buys when it drops below, '
          'each time aiming back at the VWAP line.',
    ),
    (
      icon: Icons.straighten,
      text: 'There is no lot size to set because size is worked out when a '
          'signal fires, from your risk % and the stop distance at that moment.',
    ),
    (
      icon: Icons.repeat,
      text: 'It keeps watching after each trade. There is no stop for one watcher: '
          'Auto-Strategy off pauses all of them, and an EA restart removes it.',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;

    return Container(
      padding: AppSpacing.cardPadding,
      decoration: BoxDecoration(
        color: tokens.fillOf(tokens.brand),
        border: Border.all(color: tokens.strokeOf(tokens.brand)),
        borderRadius: context.shape.cardRadius,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.auto_graph, size: 18, color: tokens.brand),
              const SizedBox(width: AppSpacing.sm),
              Text('How this works', style: theme.textTheme.titleSmall),
            ],
          ),
          AppSpacing.gapMd,
          for (final point in _points) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(point.icon, size: 16, color: tokens.textSecondary),
                const SizedBox(width: AppSpacing.md),
                Expanded(child: Text(point.text, style: theme.textTheme.bodySmall)),
              ],
            ),
            if (point != _points.last) AppSpacing.gapSm,
          ],
        ],
      ),
    );
  }
}

class _XauVolatilityWarning extends StatelessWidget {
  const _XauVolatilityWarning({required this.acknowledged, required this.onAcknowledge});

  final bool acknowledged;
  final VoidCallback onAcknowledge;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: theme.colorScheme.error, width: 1.5),
        color: theme.colorScheme.error.withValues(alpha: 0.08),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: theme.colorScheme.error, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'XAUUSD is a high-volatility, wide-spread instrument',
                  style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.error),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Gold can move dozens of pips in seconds around news and session opens. This strategy carries a '
            'daily loss limit -- after a run of losing trades (3 by default) the bridge refuses NEW deploys until '
            'midnight (server time), while an armed watcher keeps trading -- and individual losses can still be sharp. Only deploy risk you can afford to '
            'lose to a fast-moving market.',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
          ),
          if (!acknowledged) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(onPressed: onAcknowledge, child: const Text('I understand the risk')),
            ),
          ],
        ],
      ),
    );
  }
}
