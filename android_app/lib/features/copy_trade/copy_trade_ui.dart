import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/copy_trade.dart';
import '../../core/settings/copy_trade_settings_repository.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/theme_context.dart';
import '../../core/utils/format_money.dart';
import '../dashboard/providers/dashboard_providers.dart';
import '../dashboard/state/copy_batch.dart';
import '../dashboard/state/dashboard_state.dart';

/// Every connected account, in the shape the copy planner needs.
List<CopyAccount> copyAccountsFrom(DashboardState state) => [
  for (final entry in state.sortedAccountEntries)
    CopyAccount(
      accountId: entry.key,
      label: entry.value.displayLabel(entry.key),
      equity: entry.value.equity,
      currency: entry.value.currency,
      broker: entry.value.brokerCompanyRaw,
      stale: state.staleAccountIds.contains(entry.key),
    ),
];

/// Plans the copies of an order about to be placed on the selected account,
/// from the saved copy settings. Empty when copying is off or there is no
/// other account. Give [sourceVolume] for a manual order, [sourceRiskPercent]
/// for a grid/VWAP deploy.
CopyPlan planCopyFor(
  WidgetRef ref, {
  double? sourceVolume,
  double? sourceRiskPercent,
  double maxRiskPercent = 20,
  bool hasReferencePrice = false,
}) {
  final state = ref.read(dashboardProvider);
  final source = state.selectedAccountId;
  if (source == null) return const CopyPlan([]);
  return buildCopyLegs(
    settings: ref.read(copyTradeSettingsProvider),
    sourceAccountId: source,
    accounts: copyAccountsFrom(state),
    sourceVolume: sourceVolume,
    sourceRiskPercent: sourceRiskPercent,
    maxRiskPercent: maxRiskPercent,
    hasReferencePrice: hasReferencePrice,
  );
}

/// The "Copy to" row every order ticket shows. One glance says whether this
/// order will also go to other accounts and at what size; a tap opens the
/// account list to change that.
///
/// Renders nothing when only one account is connected -- there is nowhere
/// to copy to.
class CopyToRow extends ConsumerWidget {
  const CopyToRow({super.key, this.sourceVolume, this.sourceRiskPercent, this.maxRiskPercent = 20});

  final double? sourceVolume;
  final double? sourceRiskPercent;
  final double maxRiskPercent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accountCount = ref.watch(dashboardProvider.select((s) => s.accounts.length));
    if (accountCount < 2) return const SizedBox.shrink();
    final settings = ref.watch(copyTradeSettingsProvider);
    // Watched so the preview follows equity and staleness as they move.
    ref.watch(dashboardProvider.select((s) => (s.selectedAccountId, s.staleAccountIds, s.accounts)));
    final hasSize =
        (sourceVolume != null && sourceVolume! > 0) || (sourceRiskPercent != null && sourceRiskPercent! > 0);
    final plan = !settings.enabled || !hasSize
        ? const CopyPlan([])
        : planCopyFor(
            ref,
            sourceVolume: sourceVolume,
            sourceRiskPercent: sourceRiskPercent,
            maxRiskPercent: maxRiskPercent,
          );
    final tokens = context.tokens;
    final sendable = plan.sendable;

    final selected = ref.read(dashboardProvider).selectedAccountId;
    final includedCount = settings.targets.values.where((t) => t.included && t.accountId != selected).length;
    final String summary;
    if (!settings.enabled) {
      summary = 'Off -- this order goes to the selected account only';
    } else if (!hasSize) {
      summary = includedCount == 0
          ? 'On, but no other account is ticked'
          : 'Copies to $includedCount account${includedCount == 1 ? '' : 's'} -- sizes appear once this order is sized';
    } else if (plan.isEmpty) {
      summary = 'On, but no other account is ticked';
    } else {
      final parts = [for (final l in sendable) '${_shortLabel(l.label)} ${_legSize(l)}'];
      summary = sendable.isEmpty
          ? 'No account can take this copy'
          : '${sendable.length} account${sendable.length == 1 ? '' : 's'}: ${parts.join(' · ')}';
    }

    return Material(
      color: settings.enabled ? tokens.fillOf(tokens.brand) : tokens.surfaceRaised,
      shape: RoundedRectangleBorder(
        borderRadius: context.shape.chipRadius,
        side: BorderSide(color: settings.enabled ? tokens.strokeOf(tokens.brand) : tokens.border),
      ),
      child: InkWell(
        key: const ValueKey('copy-to-row'),
        borderRadius: context.shape.chipRadius,
        onTap: () => showCopyTargetsSheet(
          context,
          sourceVolume: sourceVolume,
          sourceRiskPercent: sourceRiskPercent,
          maxRiskPercent: maxRiskPercent,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: AppSpacing.sm),
          child: Row(
            children: [
              Icon(Icons.copy_all_outlined, size: 20, color: settings.enabled ? tokens.brand : tokens.textSecondary),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Copy to other accounts', style: context.text.labelLarge),
                    Text(summary, style: context.text.bodySmall, maxLines: 2, overflow: TextOverflow.ellipsis),
                    if (plan.skipped.isNotEmpty)
                      Text(
                        '${plan.skipped.length} skipped -- tap for why',
                        style: context.text.labelSmall?.copyWith(color: tokens.negative),
                      ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, color: tokens.textSecondary),
            ],
          ),
        ),
      ),
    );
  }
}

String _shortLabel(String label) => label.length <= 18 ? label : '${label.substring(0, 17)}…';

String _legSize(CopyLeg leg) => leg.volume != null
    ? '${leg.volume!.toStringAsFixed(2)} lots'
    : leg.riskPercent != null
    ? '${leg.riskPercent!.toStringAsFixed(2)}%'
    : '';

/// Opens the copy-targets editor as a bottom sheet. With a source size it
/// also previews each account's copy for the order being placed.
Future<void> showCopyTargetsSheet(
  BuildContext context, {
  double? sourceVolume,
  double? sourceRiskPercent,
  double maxRiskPercent = 20,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      maxChildSize: 0.95,
      builder: (_, controller) => SingleChildScrollView(
        controller: controller,
        padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 0, AppSpacing.lg, AppSpacing.xl),
        child: CopyTargetsEditor(
          sourceVolume: sourceVolume,
          sourceRiskPercent: sourceRiskPercent,
          maxRiskPercent: maxRiskPercent,
        ),
      ),
    ),
  );
}

/// The copy-trading setup: a master switch, then EVERY connected account in
/// a vertical list -- none hidden, none scrolled sideways -- each with
/// whether it receives copies and at what size. Used by the order-ticket
/// sheet and the Settings screen alike, and saved as it is edited.
class CopyTargetsEditor extends ConsumerWidget {
  const CopyTargetsEditor({super.key, this.sourceVolume, this.sourceRiskPercent, this.maxRiskPercent = 20});

  final double? sourceVolume;
  final double? sourceRiskPercent;
  final double maxRiskPercent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(copyTradeSettingsProvider);
    final notifier = ref.read(copyTradeSettingsProvider.notifier);
    final state = ref.watch(dashboardProvider);
    final accounts = copyAccountsFrom(state);
    final selected = state.selectedAccountId;
    final tokens = context.tokens;

    final hasSize =
        (sourceVolume != null && sourceVolume! > 0) || (sourceRiskPercent != null && sourceRiskPercent! > 0);
    final plan = settings.enabled && hasSize && selected != null
        ? buildCopyLegs(
            settings: settings,
            sourceAccountId: selected,
            accounts: accounts,
            sourceVolume: sourceVolume,
            sourceRiskPercent: sourceRiskPercent,
            maxRiskPercent: maxRiskPercent,
            hasReferencePrice: true,
          )
        : null;
    CopyLeg? legFor(String id) {
      for (final l in plan?.legs ?? const <CopyLeg>[]) {
        if (l.accountId == id) return l;
      }
      return null;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          key: const ValueKey('copy-master-switch'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Copy trades to other accounts'),
          subtitle: Text(
            settings.enabled
                ? 'Every order you place is also sent to the accounts ticked below, each at its own size.'
                : 'Off: orders go to the selected account only.',
          ),
          value: settings.enabled,
          onChanged: notifier.setEnabled,
        ),
        if (accounts.length < 2)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
            child: Text(
              'Only one account is connected. Attach the EA to another MT5 terminal and it will appear here.',
              style: context.text.bodySmall,
            ),
          ),
        for (final account in accounts)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: _CopyAccountTile(
              account: account,
              isSource: account.accountId == selected,
              target: settings.targetFor(account.accountId),
              enabled: settings.enabled,
              preview: legFor(account.accountId),
              onChanged: notifier.setTarget,
            ),
          ),
        const SizedBox(height: AppSpacing.md),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Keep stop distance across brokers'),
          subtitle: const Text(
            'When an account is on a different broker, its EA moves the copied stop-loss and take-profit '
            'onto its own price so the stop DISTANCE (and risk) matches, instead of copying the exact price.',
          ),
          value: settings.matchStopsAcrossBrokers,
          onChanged: settings.enabled ? notifier.setMatchStopsAcrossBrokers : null,
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          'Grids and VWAP Fade are already sized from each account\'s own balance, so for those the '
          'multiplier scales the Risk %. Grid prices are copied as-is.',
          style: context.text.bodySmall?.copyWith(color: tokens.textSecondary),
        ),
      ],
    );
  }
}

class _CopyAccountTile extends StatelessWidget {
  const _CopyAccountTile({
    required this.account,
    required this.isSource,
    required this.target,
    required this.enabled,
    required this.preview,
    required this.onChanged,
  });

  final CopyAccount account;
  final bool isSource;
  final CopyTarget target;
  final bool enabled;
  final CopyLeg? preview;
  final ValueChanged<CopyTarget> onChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final active = enabled && target.included && !isSource;
    return Container(
      key: ValueKey('copy-account-${account.accountId}'),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: active ? tokens.fillOf(tokens.brand) : tokens.surfaceRaised,
        borderRadius: context.shape.chipRadius,
        border: Border.all(color: active ? tokens.strokeOf(tokens.brand) : tokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: account.stale ? tokens.negative : tokens.positive,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(account.label, style: context.text.labelLarge),
                    Text(
                      [
                        if (account.equity != null) 'Equity ${formatMoney(account.equity!, account.currency)}',
                        if (account.stale) 'offline?',
                      ].join(' · '),
                      style: context.text.bodySmall?.copyWith(fontFeatures: AppTypography.numericFeatures),
                    ),
                  ],
                ),
              ),
              if (isSource)
                Text('Trading here', style: context.text.labelSmall?.copyWith(color: tokens.brand))
              else
                Checkbox(
                  key: ValueKey('copy-include-${account.accountId}'),
                  value: target.included,
                  onChanged: enabled ? (v) => onChanged(target.copyWith(included: v ?? false)) : null,
                ),
            ],
          ),
          if (active) ...[
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.xs,
              children: [
                for (final sizing in CopySizing.values)
                  ChoiceChip(
                    label: Text(sizing.label),
                    selected: target.sizing == sizing,
                    onSelected: (_) => onChanged(target.copyWith(sizing: sizing)),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            if (target.sizing == CopySizing.fixedLot)
              _Stepper(
                label: 'Lot',
                value: target.fixedLot,
                step: 0.01,
                min: 0.01,
                max: 100,
                digits: 2,
                onChanged: (v) => onChanged(target.copyWith(fixedLot: v)),
              )
            else
              _Stepper(
                label: 'Risk multiplier',
                value: target.multiplier,
                step: 0.1,
                min: CopyTarget.minMultiplier,
                max: CopyTarget.maxMultiplier,
                digits: 1,
                suffix: '×',
                onChanged: (v) => onChanged(target.copyWith(multiplier: v)),
              ),
          ],
          if (active && preview != null) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              preview!.sendable
                  ? 'This order: ${_legSize(preview!)}${preview!.reanchorStops ? ' · stops re-anchored' : ''}'
                        '${preview!.note != null ? ' · ${preview!.note}' : ''}'
                  : 'Skipped: ${preview!.skipReason}',
              style: context.text.labelMedium?.copyWith(
                color: preview!.sendable ? tokens.textPrimary : tokens.negative,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Stepper extends StatelessWidget {
  const _Stepper({
    required this.label,
    required this.value,
    required this.step,
    required this.min,
    required this.max,
    required this.digits,
    required this.onChanged,
    this.suffix = '',
  });

  final String label;
  final double value;
  final double step;
  final double min;
  final double max;
  final int digits;
  final String suffix;
  final ValueChanged<double> onChanged;

  double _clamp(double v) => double.parse(v.clamp(min, max).toStringAsFixed(digits));

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(child: Text(label, style: context.text.bodyMedium)),
        IconButton(
          tooltip: 'Less',
          icon: const Icon(Icons.remove_circle_outline),
          onPressed: value <= min ? null : () => onChanged(_clamp(value - step)),
        ),
        SizedBox(
          width: 56,
          child: Text(
            '${value.toStringAsFixed(digits)}$suffix',
            textAlign: TextAlign.center,
            style: context.text.titleSmall?.copyWith(fontFeatures: AppTypography.numericFeatures),
          ),
        ),
        IconButton(
          tooltip: 'More',
          icon: const Icon(Icons.add_circle_outline),
          onPressed: value >= max ? null : () => onChanged(_clamp(value + step)),
        ),
      ],
    );
  }
}

/// Asks before fanning an order out, listing exactly what each account will
/// get. Returns true straight away when there is nothing to copy.
Future<bool> confirmCopyPlan(BuildContext context, CopyPlan plan, {required String title}) async {
  if (plan.sendable.isEmpty) return true;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text('Also copy $title?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final leg in plan.sendable)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text('• ${leg.label}: ${_legSize(leg)}${leg.note != null ? ' (${leg.note})' : ''}'),
            ),
          for (final leg in plan.skipped)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text(
                '• ${leg.label}: skipped -- ${leg.skipReason}',
                style: TextStyle(color: dialogContext.tokens.negative),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel all')),
        FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Place and copy')),
      ],
    ),
  );
  return confirmed == true;
}

/// Per-account breakdown of one copied order.
Future<void> showCopyBatchDetails(BuildContext context, CopyBatch batch) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) {
      final tokens = dialogContext.tokens;
      Color colorOf(CopyLegState s) => switch (s) {
        CopyLegState.delivered || CopyLegState.filled => tokens.positive,
        CopyLegState.failed || CopyLegState.rejected => tokens.negative,
        CopyLegState.sending || CopyLegState.skipped => tokens.textSecondary,
      };
      String nameOf(CopyLegState s) => switch (s) {
        CopyLegState.sending => 'Waiting',
        CopyLegState.delivered => 'Sent',
        CopyLegState.failed => 'Refused',
        CopyLegState.filled => 'Filled',
        CopyLegState.rejected => 'Rejected',
        CopyLegState.skipped => 'Skipped',
      };
      return AlertDialog(
        title: Text(batch.title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final leg in batch.legs)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${leg.label}${leg.isSource ? ' (placed here)' : ''}',
                            style: dialogContext.text.labelLarge,
                          ),
                          if (leg.size != null) Text(leg.size!, style: dialogContext.text.bodySmall),
                          if (leg.detail != null) Text(leg.detail!, style: dialogContext.text.bodySmall),
                        ],
                      ),
                    ),
                    Text(nameOf(leg.state), style: dialogContext.text.labelLarge?.copyWith(color: colorOf(leg.state))),
                  ],
                ),
              ),
          ],
        ),
        actions: [TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: const Text('Close'))],
      );
    },
  );
}
