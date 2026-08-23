import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/alert_rule.dart';
import '../../../core/settings/alert_rules_repository.dart';
import '../../../core/settings/watchlist_repository.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/widgets/feature_info_icon.dart';

/// Alert-rule management for the Activity tab (Phase 4 Price and Trend
/// Alerts), sitting beside Market Watch -- the market-monitoring surface,
/// where a trader is already looking at symbols and levels. Gated behind
/// the `showAlerts` visibility flag by the caller.
///
/// [embedded] drops the panel's own [Card] and title text for use inside a
/// [CollapsibleSectionCard] (docs/ANALYTICS_PROGRESSIVE_DISCLOSURE_PLAN.md),
/// which already supplies the surrounding card and header; the info icon and
/// add button move into a right-aligned control row instead.
class AlertsPanel extends ConsumerWidget {
  const AlertsPanel({super.key, this.embedded = false});

  final bool embedded;

  static const _infoIcon = FeatureInfoIcon(
    title: 'Price and trend alerts',
    explanation:
        'These rules are evaluated on THIS DEVICE, off the same price and trend readings '
        'the rest of the app already receives -- nothing is sent to the bridge or the EA, '
        'and nothing here ever trades.\n\n'
        'A rule only fires while the app is running, or within the background keep-alive '
        'window after you leave it (10 minutes by default, in Settings). Overnight, or '
        'past that window, a level can be crossed without you being told -- there is no '
        'way around that without evaluating rules on the bridge instead, which this '
        'version does not do.\n\n'
        'A one-shot rule disarms itself after firing once. A repeating rule re-arms once '
        'the condition clears, and then waits out its cooldown before it can fire again, '
        'so a price sitting right on a level cannot fire a storm of notifications.',
  );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final rules = ref.watch(alertRulesProvider);

    final header = embedded
        ? Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              _infoIcon,
              IconButton(
                icon: const Icon(Icons.add),
                tooltip: 'Add alert',
                visualDensity: VisualDensity.compact,
                onPressed: () => showAddAlertSheet(context, ref),
              ),
            ],
          )
        : Row(
            children: [
              Icon(Icons.notifications_active_outlined, size: 16, color: theme.colorScheme.primary),
              const SizedBox(width: 6),
              Expanded(
                child: Text('Alerts', style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700)),
              ),
              _infoIcon,
              IconButton(
                icon: const Icon(Icons.add),
                tooltip: 'Add alert',
                visualDensity: VisualDensity.compact,
                onPressed: () => showAddAlertSheet(context, ref),
              ),
            ],
          );

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        header,
        if (rules.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(
              'No alerts yet. Add one to be notified on a price level, a trend flip, a percent '
              'move, or a pair\'s P&L.',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
            ),
          )
        else
          for (final rule in rules) _AlertRuleRow(rule: rule),
      ],
    );

    if (embedded) return body;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
        child: body,
      ),
    );
  }
}

class _AlertRuleRow extends ConsumerWidget {
  const _AlertRuleRow({required this.rule});

  final AlertRule rule;

  String get _description {
    switch (rule.kind) {
      case AlertRuleKind.priceCross:
        return 'Price crosses ${rule.direction == AlertDirection.up ? 'above' : 'below'} ${rule.threshold}';
      case AlertRuleKind.percentMove:
        return 'Moves ${rule.threshold}% ${rule.direction.label.toLowerCase()} from ${rule.anchorPrice ?? '—'}';
      case AlertRuleKind.trendFlip:
        return 'Trend flips ${rule.direction.label.toLowerCase()}';
      case AlertRuleKind.pnlThreshold:
        return 'Net P&L ${rule.direction == AlertDirection.up ? 'reaches' : 'falls to'} ${rule.threshold.toStringAsFixed(2)}';
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      leading: Icon(
        rule.kind == AlertRuleKind.trendFlip ? Icons.trending_up : Icons.notifications_outlined,
        color: rule.enabled ? theme.colorScheme.primary : theme.colorScheme.outline,
      ),
      title: Text('${rule.symbol} · ${rule.kind.label}'),
      subtitle: Text(_description, style: theme.textTheme.bodySmall),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Switch(
            value: rule.enabled,
            onChanged: (value) => ref.read(alertRulesProvider.notifier).setEnabled(rule.id, value),
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline, size: 20),
            tooltip: 'Remove alert',
            visualDensity: VisualDensity.compact,
            onPressed: () => ref.read(alertRulesProvider.notifier).removeRule(rule.id),
          ),
        ],
      ),
    );
  }
}

/// Opens the alert-creation sheet, optionally pre-filled -- the quick-add
/// entry point from a Market Watch row or a position's per-pair panel.
Future<void> showAddAlertSheet(
  BuildContext context,
  WidgetRef ref, {
  String? initialSymbol,
  AlertRuleKind initialKind = AlertRuleKind.priceCross,
  double? currentPrice,
}) async {
  final rule = await showModalBottomSheet<AlertRule>(
    context: context,
    isScrollControlled: true,
    builder: (sheetContext) => _AddAlertSheet(
      initialSymbol: initialSymbol ?? '',
      initialKind: initialKind,
      currentPrice: currentPrice,
    ),
  );
  if (rule != null) {
    ref.read(alertRulesProvider.notifier).addRule(rule);
  }
}

class _AddAlertSheet extends StatefulWidget {
  const _AddAlertSheet({required this.initialSymbol, required this.initialKind, this.currentPrice});

  final String initialSymbol;
  final AlertRuleKind initialKind;
  final double? currentPrice;

  @override
  State<_AddAlertSheet> createState() => _AddAlertSheetState();
}

class _AddAlertSheetState extends State<_AddAlertSheet> {
  late final TextEditingController _symbolController;
  late final TextEditingController _thresholdController;
  late final TextEditingController _cooldownController;
  late AlertRuleKind _kind;
  AlertDirection _direction = AlertDirection.up;
  bool _oneShot = false;

  @override
  void initState() {
    super.initState();
    _symbolController = TextEditingController(text: widget.initialSymbol);
    _thresholdController = TextEditingController();
    _cooldownController = TextEditingController(text: '5');
    _kind = widget.initialKind;
  }

  @override
  void dispose() {
    _symbolController.dispose();
    _thresholdController.dispose();
    _cooldownController.dispose();
    super.dispose();
  }

  void _submit() {
    final symbol = sanitizeWatchlistSymbol(_symbolController.text);
    final threshold = double.tryParse(_thresholdController.text);
    final cooldownMinutes = int.tryParse(_cooldownController.text) ?? 5;
    if (symbol.isEmpty) return;
    if (_kind != AlertRuleKind.trendFlip && threshold == null) return;
    if (_kind == AlertRuleKind.percentMove && widget.currentPrice == null) return;

    final rule = AlertRule(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      symbol: symbol,
      kind: _kind,
      direction: _direction,
      threshold: threshold ?? 0,
      anchorPrice: _kind == AlertRuleKind.percentMove ? widget.currentPrice : null,
      oneShot: _oneShot,
      cooldown: Duration(minutes: cooldownMinutes.clamp(1, 1440)),
      createdAt: DateTime.now(),
    );
    Navigator.of(context).pop(rule);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final needsAnchor = _kind == AlertRuleKind.percentMove && widget.currentPrice == null;

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 16,
          bottom: MediaQuery.of(context).viewInsets.bottom + 16,
        ),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('New alert', style: theme.textTheme.titleMedium),
              const SizedBox(height: 12),
              TextField(
                controller: _symbolController,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(labelText: 'Symbol', isDense: true),
              ),
              const SizedBox(height: 12),
              SegmentedButton<AlertRuleKind>(
                segments: AlertRuleKind.values
                    .map((k) => ButtonSegment(value: k, label: Text(k.label, style: theme.textTheme.labelSmall)))
                    .toList(),
                selected: {_kind},
                onSelectionChanged: (selection) => setState(() => _kind = selection.first),
              ),
              const SizedBox(height: 12),
              if (_kind != AlertRuleKind.trendFlip)
                TextField(
                  controller: _thresholdController,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                  decoration: InputDecoration(
                    labelText: switch (_kind) {
                      AlertRuleKind.priceCross => 'Price level',
                      AlertRuleKind.percentMove => 'Percent move',
                      AlertRuleKind.pnlThreshold => 'P&L threshold',
                      AlertRuleKind.trendFlip => '',
                    },
                    isDense: true,
                  ),
                ),
              if (needsAnchor)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    'No live price for this symbol yet -- open its chart or wait for a tick before a '
                    'percent-move alert can anchor.',
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                  ),
                ),
              const SizedBox(height: 12),
              SegmentedButton<AlertDirection>(
                segments: AlertDirection.values.map((d) => ButtonSegment(value: d, label: Text(d.label))).toList(),
                selected: {_direction},
                onSelectionChanged: (selection) => setState(() => _direction = selection.first),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _cooldownController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Cooldown (minutes)', isDense: true),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: const Text('One-shot'),
                      value: _oneShot,
                      onChanged: (value) => setState(() => _oneShot = value),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              // The honest limitation (Phase 4d): stated here, at the point
              // of creation, not just in a README. A trader who trusts a
              // level that silently never fires is worse off than one who
              // never set it.
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.info_outline, size: 16, color: theme.colorScheme.outline),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'This alert only fires while the app is running, or within the background '
                        'keep-alive window after you leave it. An overnight level can be missed.',
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: needsAnchor ? null : _submit,
                  child: const Text('Add alert'),
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }
}

/// Best-effort current price for [symbol] from the shared dashboard state's
/// TICK cache -- used to pre-fill a percentMove alert's anchor when quick-add
/// is opened from a symbol the app is already streaming.
double? currentPriceFor(WidgetRef ref, String symbol) {
  final state = ref.read(dashboardProvider);
  for (final account in state.accounts.values) {
    final tick = account.ticksBySymbol[symbol.toUpperCase()];
    if (tick != null) return (tick.bid + tick.ask) / 2;
  }
  return null;
}
