import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/execution_preset.dart';
import '../../../core/settings/execution_preset_repository.dart';
import '../../../core/utils/input_formatters.dart';

/// Sub-screen of the Manual ticket where the trader edits what each trade
/// style means: the risk % it applies and the reward:risk ratio Take Profit
/// follows. Opened from the Style row's edit button rather than expanding the
/// ticket in place.
class TradeStylesScreen extends ConsumerStatefulWidget {
  const TradeStylesScreen({super.key});

  @override
  ConsumerState<TradeStylesScreen> createState() => _TradeStylesScreenState();
}

class _TradeStylesScreenState extends ConsumerState<TradeStylesScreen> {
  final _risk = <ExecutionStrategy, TextEditingController>{};
  final _ratio = <ExecutionStrategy, TextEditingController>{};

  @override
  void initState() {
    super.initState();
    final styles = ref.read(executionSettingsProvider).prefs.styles;
    for (final style in ExecutionStrategy.values) {
      _risk[style] = TextEditingController(text: _fmt(styles.riskFor(style)))..addListener(_refresh);
      _ratio[style] = TextEditingController(text: _fmt(styles.ratioFor(style)))..addListener(_refresh);
    }
  }

  @override
  void dispose() {
    for (final c in [..._risk.values, ..._ratio.values]) {
      c.dispose();
    }
    super.dispose();
  }

  void _refresh() => setState(() {});

  String _fmt(double v) => v % 1 == 0 ? v.toStringAsFixed(0) : v.toString();

  StyleParams? _paramsFor(ExecutionStrategy style) {
    final risk = double.tryParse(_risk[style]!.text.trim());
    final ratio = double.tryParse(_ratio[style]!.text.trim());
    if (risk == null || ratio == null) return null;
    final params = StyleParams(riskPercent: risk, rewardRatio: ratio);
    return params.valid ? params : null;
  }

  bool get _allValid => ExecutionStrategy.values.every((s) => _paramsFor(s) != null);

  void _resetDefaults() {
    for (final style in ExecutionStrategy.values) {
      _risk[style]!.text = _fmt(style.riskPercent);
      _ratio[style]!.text = _fmt(style.rewardRatio);
    }
  }

  void _save() {
    var styles = const StyleSettings();
    for (final style in ExecutionStrategy.values) {
      final params = _paramsFor(style)!;
      // Only keep what differs from the built-in numbers.
      if (params.riskPercent != style.riskPercent || params.rewardRatio != style.rewardRatio) {
        styles = styles.withStyle(style, params);
      }
    }
    final notifier = ref.read(executionSettingsProvider.notifier);
    notifier.updatePrefs(ref.read(executionSettingsProvider).prefs.copyWith(styles: styles));
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Trade styles')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'A style fills in your risk % and sets Take Profit to a multiple of your stop distance. '
            'Change the numbers here; the ticket follows.',
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 16),
          for (final style in ExecutionStrategy.values) _styleCard(theme, style),
          Card(
            child: ListTile(
              title: const Text('Custom'),
              subtitle: const Text('You set the risk and the TP yourself.'),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              TextButton(
                key: const ValueKey('styles-reset'),
                onPressed: _resetDefaults,
                child: const Text('Reset to defaults'),
              ),
              const Spacer(),
              FilledButton(
                key: const ValueKey('styles-save'),
                onPressed: _allValid ? _save : null,
                child: const Text('Save'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _styleCard(ThemeData theme, ExecutionStrategy style) {
    final riskOk = _validNumber(_risk[style]!.text, StyleParams.minRisk, StyleParams.maxRisk);
    final ratioOk = _validNumber(_ratio[style]!.text, StyleParams.minRatio, StyleParams.maxRatio);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(style.label, style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: ValueKey('style-risk-${style.name}'),
                    controller: _risk[style],
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: decimalInputFormatters,
                    decoration: InputDecoration(
                      labelText: 'Risk %',
                      isDense: true,
                      errorText: riskOk ? null : '${_fmt(StyleParams.minRisk)}-${_fmt(StyleParams.maxRisk)}',
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    key: ValueKey('style-ratio-${style.name}'),
                    controller: _ratio[style],
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: decimalInputFormatters,
                    decoration: InputDecoration(
                      labelText: 'TP = SL x',
                      isDense: true,
                      errorText: ratioOk ? null : '${_fmt(StyleParams.minRatio)}-${_fmt(StyleParams.maxRatio)}',
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  bool _validNumber(String text, double min, double max) {
    final v = double.tryParse(text.trim());
    return v != null && v >= min && v <= max;
  }
}
