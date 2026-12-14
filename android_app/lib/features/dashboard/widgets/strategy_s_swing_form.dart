import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/settings/selected_symbol_provider.dart';
import '../../../widgets/symbol_selector_widget.dart';
import '../providers/dashboard_providers.dart';
import '../state/dashboard_notifier.dart';
import 'standing_strategy_form_parts.dart';

/// Swing deploy form (DEPLOY_STRATEGY_S_SWING). Arms a standing, persisted
/// trend-following rule on the EA (mt5_ea/StrategyS_Swing.mqh): D1 trend
/// filter, H4 pullback entry, one position at a time held for days.
class StrategySSwingForm extends ConsumerStatefulWidget {
  const StrategySSwingForm({super.key});

  @override
  ConsumerState<StrategySSwingForm> createState() => _StrategySSwingFormState();
}

class _StrategySSwingFormState extends ConsumerState<StrategySSwingForm> {
  static const _points = [
    (icon: Icons.schedule, text: 'This does not open a trade now. It arms a rule that checks the market every 4 hours.'),
    (icon: Icons.trending_up, text: 'It only trades with the daily trend (EMA 50 vs EMA 200, both sloping the same way, ADX strong enough), entering when an H4 bar pulls back to the EMA 20 and closes back in the trend direction.'),
    (icon: Icons.shield_outlined, text: 'Every trade has a broker-side stop beyond the pullback and a take profit at your reward:risk multiple. One position at a time, closed after the max hold days.'),
    (
      icon: Icons.repeat,
      text: 'It is kept even after an EA restart, until you stop it from the Dashboard -- but it only '
          'trades while Auto-Strategy is on.',
    ),
  ];

  final _formKey = GlobalKey<FormState>();
  final _rrController = TextEditingController(text: '2');
  final _atrController = TextEditingController(text: '1.5');
  final _adxController = TextEditingController(text: '20');
  final _holdController = TextEditingController(text: '10');

  String _symbol = '';
  double _riskPercent = 1.0;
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
    for (final c in [_rrController, _atrController, _adxController, _holdController]) {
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
            Text('Trend filter & exits', style: theme.textTheme.titleMedium),
            Row(
              children: [
                Expanded(child: StandingNumberField(controller: _rrController, label: 'Reward : risk', validator: (v) => validatePositiveNumber(v, 'Reward : risk', max: 10))),
                const SizedBox(width: 12),
                Expanded(child: StandingNumberField(controller: _atrController, label: 'Stop loss (x ATR)', validator: (v) => validatePositiveNumber(v, 'Stop loss multiplier', max: 10))),
              ],
            ),
            Row(
              children: [
                Expanded(child: StandingNumberField(controller: _adxController, label: 'Daily ADX at least', validator: (v) => validatePositiveNumber(v, 'ADX', max: 60))),
                const SizedBox(width: 12),
                Expanded(child: StandingNumberField(controller: _holdController, label: 'Max hold (days)', integer: true, validator: (v) => validatePositiveNumber(v, 'Max hold', max: 60, integer: true))),
              ],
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
              label: 'Deploy Swing',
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
    final rr = double.parse(_rrController.text.trim());
    final atr = double.parse(_atrController.text.trim());
    final adx = double.parse(_adxController.text.trim());
    final hold = int.parse(_holdController.text.trim());

    final confirmed = await confirmStandingDeploy(
      context,
      title: 'Confirm Swing deploy',
      confirmLabel: 'Deploy Swing',
      lines: [
        'Symbol: $symbol',
        'Risk per trade: ${_riskPercent.toStringAsFixed(1)}%',
        'Reward : risk $rr, SL ${atr}x H4 ATR',
        'Daily ADX at least $adx',
        'Max hold: $hold day(s)',
      ],
    );
    if (confirmed != true || !context.mounted) return;

    setState(() => _submitting = true);
    final deployId = notifier.deployStrategySSwing(
      symbol: symbol,
      totalRiskPercent: double.parse(_riskPercent.toStringAsFixed(1)),
      rewardRiskRatio: rr,
      atrSlMultiplier: atr,
      adxMin: adx,
      maxHoldDays: hold,
    );
    if (!context.mounted) return;
    setState(() {
      _submitting = false;
      if (deployId == null) _submitError = 'Deploy was not sent -- check the connection.';
    });
  }
}
