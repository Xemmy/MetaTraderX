import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/connection_status.dart';
import '../providers/dashboard_providers.dart';
import '../state/dashboard_notifier.dart';

/// Strategy X Grid tab: deploys a price-range grid (Range Start, Range End,
/// Grid Levels, Outer SL, Total Risk %) via DEPLOY_STRATEGY_X. Unlike the
/// Market Order tab this doesn't need a live tick to submit -- the EA
/// resolves market-vs-pending per level against its own current price at
/// deploy time -- but it still requires a live balance to show the
/// risk-per-level preview and a connected bridge to submit.
class StrategyXGridForm extends ConsumerStatefulWidget {
  const StrategyXGridForm({super.key});

  @override
  ConsumerState<StrategyXGridForm> createState() => _StrategyXGridFormState();
}

class _StrategyXGridFormState extends ConsumerState<StrategyXGridForm> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _symbolController;
  final _rangeStartController = TextEditingController();
  final _rangeEndController = TextEditingController();
  final _gridLevelsController = TextEditingController(text: '5');
  final _outerSlController = TextEditingController();

  double _totalRiskPercent = 2.0;
  String? _submitError;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    final state = ref.read(dashboardProvider);
    _symbolController = TextEditingController(text: state.symbolInfo?.name ?? '');
    for (final controller in [_rangeStartController, _rangeEndController, _gridLevelsController, _outerSlController]) {
      controller.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    _symbolController.dispose();
    _rangeStartController.dispose();
    _rangeEndController.dispose();
    _gridLevelsController.dispose();
    _outerSlController.dispose();
    super.dispose();
  }

  int? get _gridLevels => int.tryParse(_gridLevelsController.text.trim());

  /// Total cash at risk across the whole grid, and the even risk-per-level
  /// split -- null whenever there's no live balance yet or gridLevels isn't
  /// a usable positive integer.
  ({double totalCashAtRisk, double cashPerLevel})? _computeRiskPreview(double? balance) {
    final levels = _gridLevels;
    if (balance == null || balance <= 0 || levels == null || levels < 2) return null;
    final totalCashAtRisk = balance * (_totalRiskPercent / 100);
    return (totalCashAtRisk: totalCashAtRisk, cashPerLevel: totalCashAtRisk / levels);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(dashboardProvider);
    final notifier = ref.read(dashboardProvider.notifier);
    final riskPreview = _computeRiskPreview(state.balance);

    return SafeArea(
      child: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextFormField(
              controller: _symbolController,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(labelText: 'Symbol', hintText: 'e.g. EURUSD'),
              validator: (value) => (value == null || value.trim().isEmpty) ? 'Symbol is required' : null,
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _rangeStartController,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Range Start'),
                    validator: (value) => _validateRequiredNumber(value, 'Range Start'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextFormField(
                    controller: _rangeEndController,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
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
              ],
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _gridLevelsController,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Grid Levels'),
              validator: (value) {
                if (value == null || value.trim().isEmpty) return 'Grid Levels is required';
                final parsed = int.tryParse(value.trim());
                if (parsed == null || parsed < 2 || parsed > 100) return 'Must be a whole number between 2 and 100';
                return null;
              },
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _outerSlController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Outer SL (price)'),
              validator: (value) => _validateRequiredNumber(value, 'Outer SL'),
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
            const SizedBox(height: 16),
            _GridSummaryCard(preview: riskPreview, gridLevels: _gridLevels),
            const SizedBox(height: 24),
            if (_submitError != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(_submitError!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            FilledButton(
              onPressed: state.connectionStatus == WebSocketConnectionStatus.connected && !_submitting
                  ? () => _onDeployPressed(context, notifier)
                  : null,
              child: Text(state.connectionStatus == WebSocketConnectionStatus.connected ? 'Deploy Grid' : 'Not connected'),
            ),
          ],
        ),
      ),
    );
  }

  String? _validateRequiredNumber(String? value, String label) {
    if (value == null || value.trim().isEmpty) return '$label is required';
    final parsed = double.tryParse(value.trim());
    if (parsed == null || parsed <= 0) return '$label must be a positive number';
    return null;
  }

  Future<void> _onDeployPressed(BuildContext context, DashboardNotifier notifier) async {
    setState(() => _submitError = null);
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final symbol = _symbolController.text.trim().toUpperCase();
    final rangeStart = double.parse(_rangeStartController.text.trim());
    final rangeEnd = double.parse(_rangeEndController.text.trim());
    final gridLevels = int.parse(_gridLevelsController.text.trim());
    final outerSL = double.parse(_outerSlController.text.trim());

    final confirmed = await _showConfirmationDialog(
      context,
      symbol: symbol,
      rangeStart: rangeStart,
      rangeEnd: rangeEnd,
      gridLevels: gridLevels,
      outerSL: outerSL,
      totalRiskPercent: _totalRiskPercent,
    );
    if (confirmed != true || !context.mounted) return;

    setState(() => _submitting = true);
    final deployId = notifier.deployStrategyXGrid(
      symbol: symbol,
      rangeStart: rangeStart,
      rangeEnd: rangeEnd,
      gridLevels: gridLevels,
      outerSL: outerSL,
      totalRiskPercent: _totalRiskPercent,
    );
    if (!context.mounted) return;
    setState(() => _submitting = false);

    if (deployId == null) {
      setState(() => _submitError = 'Grid was not sent -- check the connection.');
      return;
    }
    Navigator.of(context).pop();
  }

  Future<bool?> _showConfirmationDialog(
    BuildContext context, {
    required String symbol,
    required double rangeStart,
    required double rangeEnd,
    required int gridLevels,
    required double outerSL,
    required double totalRiskPercent,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Confirm grid deploy'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(symbol),
            Text('Range: $rangeStart -- $rangeEnd'),
            Text('Grid Levels: $gridLevels'),
            Text('Outer SL: $outerSL'),
            Text('Total Risk: ${totalRiskPercent.toStringAsFixed(1)}%'),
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
  const _GridSummaryCard({required this.preview, required this.gridLevels});

  final ({double totalCashAtRisk, double cashPerLevel})? preview;
  final int? gridLevels;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final data = preview;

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
                'Enter a valid grid level count to see the calculated risk split.',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
              )
            else ...[
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Total Cash at Risk'),
                  Text('\$${data.totalCashAtRisk.toStringAsFixed(2)}', style: theme.textTheme.titleSmall),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Risk per Level ($gridLevels levels)'),
                  Text('\$${data.cashPerLevel.toStringAsFixed(2)}', style: theme.textTheme.titleSmall),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
