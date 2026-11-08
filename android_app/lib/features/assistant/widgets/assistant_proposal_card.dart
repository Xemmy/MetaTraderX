import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/assistant_proposal.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../settings/widgets/manual_risk_guard_section.dart' show kManualRiskHighPercent;
import '../state/assistant_proposal_staleness.dart';
import '../state/assistant_turn.dart';

/// A suggested settings change, shown under the assistant's answer.
///
/// Rendered from the proposal's PAYLOAD and the EA's current values -- never
/// from model prose -- so the text can't misdescribe what Apply sends. Apply
/// opens a confirm dialog carrying the same gates as the Settings screen
/// (> [kManualRiskHighPercent] % Auto SL tick box, typed DISABLE to turn the
/// kill switch off). Only that confirm calls
/// [DashboardNotifier.applyAssistantProposal].
class AssistantProposalCard extends ConsumerWidget {
  const AssistantProposalCard({super.key, required this.proposal});

  final AssistantProposal proposal;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tokens;
    final state = ref.watch(dashboardProvider);
    final notifier = ref.read(dashboardProvider.notifier);
    final outcome = state.proposalOutcomes[proposal.id];
    if (outcome?.status == ProposalStatus.dismissed) return const SizedBox.shrink();

    final stale = assistantProposalIsStale(
      proposal,
      selectedAccountId: state.selectedAccountId,
      connected: state.connectionStatus == WebSocketConnectionStatus.connected,
      conversation: state.assistantConversation,
      now: DateTime.now(),
    );
    final status = outcome?.status;
    final done = status == ProposalStatus.applied;
    final busy = status == ProposalStatus.applying;
    final canApply = !stale && !busy && !done;
    final elevated = proposal.risk == ProposalRisk.elevated;
    final lines = proposal.describe(state.eaConfig);

    return Container(
      key: ValueKey('assistant-proposal-${proposal.id}'),
      margin: const EdgeInsets.only(top: AppSpacing.sm),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: context.shape.cardRadius,
        border: Border.all(color: elevated ? tokens.negative : tokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Suggested change', style: context.text.labelMedium?.copyWith(color: tokens.textSecondary)),
          const SizedBox(height: AppSpacing.xs),
          for (final line in lines) Text(line, style: context.text.bodyMedium),
          if (elevated)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: Text(
                _elevatedWarning(proposal),
                style: context.text.bodySmall?.copyWith(color: tokens.negative),
              ),
            ),
          if (proposal.command == ProposalCommand.setEaConfig && proposal.payload.containsKey('manualTpGuard'))
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: Text(
                'Writes take profits immediately on your hand-opened positions.',
                style: context.text.bodySmall?.copyWith(color: tokens.textSecondary),
              ),
            ),
          const SizedBox(height: AppSpacing.sm),
          if (outcome != null && status != ProposalStatus.stale)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: Text(
                _statusText(outcome),
                key: const ValueKey('assistant-proposal-status'),
                style: context.text.bodySmall?.copyWith(
                  color: status == ProposalStatus.applied ? tokens.brand : tokens.textSecondary,
                ),
              ),
            ),
          if (stale && !done)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: Text(
                'Out of date — ask again to get a fresh suggestion.',
                key: const ValueKey('assistant-proposal-stale'),
                style: context.text.bodySmall?.copyWith(color: tokens.textSecondary),
              ),
            ),
          Row(
            children: [
              FilledButton(
                key: const ValueKey('assistant-proposal-apply'),
                onPressed: canApply
                    ? () async {
                        final ok = await showProposalConfirmDialog(context, proposal, lines);
                        if (ok == true) notifier.applyAssistantProposal(proposal);
                      }
                    : null,
                child: Text(done ? 'Applied' : 'Apply'),
              ),
              const SizedBox(width: AppSpacing.sm),
              TextButton(
                key: const ValueKey('assistant-proposal-dismiss'),
                onPressed: busy ? null : () => notifier.dismissAssistantProposal(proposal),
                child: const Text('Dismiss'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  static String _elevatedWarning(AssistantProposal p) {
    if (p.command == ProposalCommand.enableAutoStrategy) return 'This lets the EA open trades on its own.';
    return 'Turning Auto SL on writes stop-losses immediately and can stop out a group that is over budget.';
  }

  static String _statusText(ProposalOutcome o) => switch (o.status) {
        ProposalStatus.applying => 'Waiting for the EA to confirm…',
        ProposalStatus.applied => o.message == null || o.message == 'Sent' ? 'Applied.' : 'Applied. ${o.message}',
        ProposalStatus.failed => 'Not applied. ${o.message ?? ''}'.trim(),
        ProposalStatus.timedOut => o.message ?? 'No confirmation received.',
        ProposalStatus.stale => o.message ?? 'Out of date.',
        ProposalStatus.dismissed => '',
      };
}

/// The confirm step. Returns true only when the trader passes every gate.
Future<bool?> showProposalConfirmDialog(BuildContext context, AssistantProposal proposal, List<String> lines) {
  final percent = proposal.riskPercentToConfirm;
  final needsTick = percent != null && percent > kManualRiskHighPercent;
  final needsTyped = proposal.disablesKillSwitch;
  return showDialog<bool>(
    context: context,
    builder: (ctx) {
      var ticked = false;
      final typed = TextEditingController();
      return StatefulBuilder(
        builder: (ctx, setState) {
          final ready = (!needsTick || ticked) && (!needsTyped || typed.text.trim() == 'DISABLE');
          return AlertDialog(
            title: const Text('Apply this change?'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final l in lines) Text(l),
                if (needsTick)
                  CheckboxListTile(
                    key: const ValueKey('assistant-proposal-tick'),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: ticked,
                    onChanged: (v) => setState(() => ticked = v ?? false),
                    title: Text('I understand ${_fmt(percent)} % of balance per symbol and side is a large risk budget.'),
                  ),
                if (needsTyped) ...[
                  const SizedBox(height: AppSpacing.sm),
                  const Text('Turning the kill switch off removes the equity floor. Type DISABLE to confirm.'),
                  TextField(
                    key: const ValueKey('assistant-proposal-typed'),
                    controller: typed,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(hintText: 'DISABLE'),
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
              FilledButton(
                key: const ValueKey('assistant-proposal-confirm'),
                onPressed: ready ? () => Navigator.of(ctx).pop(true) : null,
                child: const Text('Apply'),
              ),
            ],
          );
        },
      );
    },
  );
}

String _fmt(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();
