import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/deploy_strategy_n_night_scalp.dart';
import '../../../core/settings/selected_symbol_provider.dart';
import '../../../widgets/symbol_selector_widget.dart';
import '../providers/dashboard_providers.dart';
import '../state/dashboard_notifier.dart';
import 'standing_strategy_form_parts.dart';

/// Night Scalp deploy form (DEPLOY_STRATEGY_N_NIGHT_SCALP). Arms a standing,
/// persisted mean-reversion scalp on the EA (mt5_ea/StrategyN_NightScalp.mqh)
/// that trades only inside a GMT session window. Like the VWAP Fade form there
/// is no direction or lot size: the EA picks both when a signal fires.
///
/// The defaults below mirror the EA's InpNs* inputs, but every field is
/// always sent so what the trader sees here is exactly what the EA runs.
class StrategyNNightScalpForm extends ConsumerStatefulWidget {
  const StrategyNNightScalpForm({super.key});

  @override
  ConsumerState<StrategyNNightScalpForm> createState() => _StrategyNNightScalpFormState();
}

class _StrategyNNightScalpFormState extends ConsumerState<StrategyNNightScalpForm> {
  static const _points = [
    (icon: Icons.schedule, text: 'This does not open a trade now. It arms a rule that only trades inside the GMT session window below -- by default the quiet late-US / Asian hours.'),
    (icon: Icons.swap_vert, text: 'It buys when price closes below the lower Bollinger band with RSI oversold, and sells the mirror case -- only while ADX says the market is ranging and the spread is tight.'),
    (icon: Icons.shield_outlined, text: 'Every trade has a hard stop loss at the broker. Anything still open when the session ends is closed at market.'),
    (
      icon: Icons.repeat,
      text: 'It is kept every night, even after an EA restart, until you stop it from the Dashboard -- '
          'but it only trades while Auto-Strategy is on.',
    ),
  ];

  final _formKey = GlobalKey<FormState>();
  final _startController = TextEditingController(text: '21');
  final _endController = TextEditingController(text: '2');
  final _spreadController = TextEditingController(text: '2');
  final _tpController = TextEditingController(text: '8');
  final _slAtrController = TextEditingController(text: '2');
  final _maxTradesController = TextEditingController(text: '4');
  final _adxController = TextEditingController(text: '25');

  String _symbol = '';
  String _timeframe = 'M5';
  double _riskPercent = 0.5;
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
    for (final c in [_startController, _endController, _spreadController, _tpController, _slAtrController, _maxTradesController, _adxController]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(dashboardProvider.select((s) => s.connectionStatus));
    final notifier = ref.read(dashboardProvider.notifier);
    final theme = Theme.of(context);

    return SafeArea(
      child: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const StandingStrategyExplainer(points: _points),
            const SizedBox(height: 16),
            SymbolSelectorWidget(
              selected: _symbol.isEmpty ? const [] : [_symbol],
              errorText: _symbolError,
              onSelectionChanged: (symbols) => setState(() {
                _symbol = symbols.isEmpty ? '' : symbols.first;
                if (_symbol.isNotEmpty) ref.read(selectedSymbolProvider.notifier).state = _symbol;
                _symbolError = null;
              }),
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<String>(
              initialValue: _timeframe,
              decoration: const InputDecoration(labelText: 'Signal timeframe'),
              items: [
                for (final tf in DeployStrategyNNightScalpPayload.timeframes) DropdownMenuItem(value: tf, child: Text(tf)),
              ],
              onChanged: (v) => setState(() => _timeframe = v ?? _timeframe),
            ),
            const SizedBox(height: 16),
            Text('Session (GMT hours)', style: theme.textTheme.titleMedium),
            Row(
              children: [
                Expanded(child: StandingNumberField(controller: _startController, label: 'Start hour', integer: true, validator: (v) => validateHour(v, 'Start hour'))),
                const SizedBox(width: 12),
                Expanded(child: StandingNumberField(controller: _endController, label: 'End hour', integer: true, validator: (v) => validateHour(v, 'End hour'))),
              ],
            ),
            const SizedBox(height: 16),
            Text('Entry filters & exits', style: theme.textTheme.titleMedium),
            Row(
              children: [
                Expanded(child: StandingNumberField(controller: _spreadController, label: 'Max spread (pips)', validator: (v) => validatePositiveNumber(v, 'Max spread', max: 10))),
                const SizedBox(width: 12),
                Expanded(child: StandingNumberField(controller: _adxController, label: 'ADX below', validator: (v) => validatePositiveNumber(v, 'ADX', max: 60))),
              ],
            ),
            Row(
              children: [
                Expanded(child: StandingNumberField(controller: _tpController, label: 'Take profit (pips)', validator: (v) => validatePositiveNumber(v, 'Take profit', max: 100))),
                const SizedBox(width: 12),
                Expanded(child: StandingNumberField(controller: _slAtrController, label: 'Stop loss (x ATR)', validator: (v) => validatePositiveNumber(v, 'Stop loss multiplier', max: 10))),
              ],
            ),
            StandingNumberField(
              controller: _maxTradesController,
              label: 'Max trades per session',
              integer: true,
              validator: (v) => validatePositiveNumber(v, 'Max trades', max: 20, integer: true),
            ),
            const SizedBox(height: 16),
            Text('Risk per trade: ${_riskPercent.toStringAsFixed(1)}%', style: theme.textTheme.titleMedium),
            Slider(
              value: _riskPercent,
              min: 0.1,
              max: 5,
              divisions: 49,
              label: '${_riskPercent.toStringAsFixed(1)}%',
              onChanged: (v) => setState(() => _riskPercent = v),
            ),
            const SizedBox(height: 16),
            if (_submitError != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(_submitError!, style: TextStyle(color: theme.colorScheme.error)),
              ),
            StandingDeployButton(
              status: status,
              submitting: _submitting,
              label: 'Deploy Night Scalp',
              onDeploy: () => _onDeployPressed(context, notifier),
              onReconnect: notifier.reconnectNow,
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _onDeployPressed(BuildContext context, DashboardNotifier notifier) async {
    setState(() => _submitError = null);
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final symbol = _symbol.trim();
    if (symbol.isEmpty) {
      setState(() => _symbolError = 'Symbol is required');
      return;
    }
    final start = int.parse(_startController.text.trim());
    final end = int.parse(_endController.text.trim());
    if (start == end) {
      setState(() => _submitError = 'Start and end hour must differ.');
      return;
    }
    final spread = double.parse(_spreadController.text.trim());
    final tp = double.parse(_tpController.text.trim());
    final slAtr = double.parse(_slAtrController.text.trim());
    final maxTrades = int.parse(_maxTradesController.text.trim());
    final adx = double.parse(_adxController.text.trim());

    final confirmed = await confirmStandingDeploy(
      context,
      title: 'Confirm Night Scalp deploy',
      confirmLabel: 'Deploy Night Scalp',
      lines: [
        'Symbol: $symbol ($_timeframe)',
        'Session: ${start.toString().padLeft(2, '0')}:00-${end.toString().padLeft(2, '0')}:00 GMT',
        'Risk per trade: ${_riskPercent.toStringAsFixed(1)}%',
        'Max spread: $spread pips, ADX below $adx',
        'TP: $tp pips, SL: ${slAtr}x ATR',
        'Max $maxTrades trade(s) per session',
      ],
    );
    if (confirmed != true || !context.mounted) return;

    setState(() => _submitting = true);
    final deployId = notifier.deployStrategyNNightScalp(
      symbol: symbol,
      totalRiskPercent: double.parse(_riskPercent.toStringAsFixed(1)),
      timeframe: _timeframe,
      sessionStartHourGmt: start,
      sessionEndHourGmt: end,
      maxSpreadPips: spread,
      takeProfitPips: tp,
      stopLossAtrMult: slAtr,
      maxTradesPerSession: maxTrades,
      adxMax: adx,
    );
    if (!context.mounted) return;
    setState(() {
      _submitting = false;
      if (deployId == null) _submitError = 'Deploy was not sent -- check the connection.';
    });
  }
}
