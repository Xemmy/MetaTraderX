import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/copy_trade.dart';
import '../../../core/models/managed_terminal.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import '../../../widgets/confirm_destructive_action.dart';
import '../providers/dashboard_providers.dart';
import '../screens/add_account_screen.dart';
import '../state/managed_terminals_provider.dart';

/// "Add account" plus the terminals the bridge runs for accounts added from
/// this app that are not connected yet (starting, or failed with a reason).
/// Once an account connects, its terminal controls live on its AccountRow
/// instead, so the same login is never listed twice.
///
/// Renders nothing until the bridge has said it can provision at all
/// (LIST_MANAGED_TERMINALS `available`): a bridge on Linux, or one with no
/// template terminal set up, never shows a button that can only fail.
class ManagedTerminalsSection extends ConsumerWidget {
  const ManagedTerminalsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(managedTerminalsProvider);
    if (state.available != true) return const SizedBox.shrink();
    // A String so select() can compare by value and not rebuild on every snapshot.
    final connectedLogins = ref
        .watch(dashboardProvider.select((s) => s.accounts.keys.map(copyLoginOf).join(',')))
        .split(',');
    final terminals = [
      for (final t in state.sortedTerminals)
        if (!connectedLogins.contains(t.login)) t,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final terminal in terminals) ...[
          _ManagedTerminalRow(terminal: terminal),
          AppSpacing.gapSm,
        ],
        if (state.lastError != null) ...[
          Text(
            state.lastError!,
            key: const ValueKey('managed-terminals-error'),
            style: context.text.labelSmall?.copyWith(color: context.tokens.negative),
          ),
          AppSpacing.gapSm,
        ],
        OutlinedButton.icon(
          key: const ValueKey('add-account-button'),
          icon: const Icon(Icons.add),
          label: const Text('Add account'),
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<bool>(builder: (_) => const AddAccountScreen()),
          ),
        ),
      ],
    );
  }
}

class _ManagedTerminalRow extends ConsumerWidget {
  const _ManagedTerminalRow({required this.terminal});

  final ManagedTerminal terminal;

  /// "Copying terminal… 42% · Step 1 of 4" while starting on a known step,
  /// otherwise the plain state.
  String get _subtitle {
    final stage = terminal.stage;
    if (terminal.state != ManagedTerminalState.starting || stage == null) {
      return 'VPS terminal · ${terminal.state.label}';
    }
    final percent = stage == ManagedTerminalStage.cloning && terminal.progress != null ? ' ${terminal.progress}%' : '';
    return '${stage.label}$percent · Step ${stage.step} of ${ManagedTerminalStage.total}';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tokens;
    final color = switch (terminal.state) {
      ManagedTerminalState.running => tokens.positive,
      ManagedTerminalState.starting => tokens.brand,
      _ => tokens.negative,
    };

    return Container(
      key: ValueKey('managed-terminal-${terminal.login}'),
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: AppSpacing.sm),
      decoration: BoxDecoration(
        borderRadius: context.shape.cardRadius,
        border: Border.all(color: tokens.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${terminal.login} · ${terminal.server}', style: context.text.labelLarge),
                Text(
                  terminal.lastError ?? _subtitle,
                  style: context.text.labelSmall?.copyWith(color: terminal.lastError == null ? null : tokens.negative),
                ),
                if (terminal.startProgress != null) ...[
                  const SizedBox(height: AppSpacing.xs),
                  LinearProgressIndicator(
                    key: ValueKey('managed-terminal-progress-${terminal.login}'),
                    value: terminal.startProgress,
                    minHeight: 4,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ],
              ],
            ),
          ),
          if (terminal.state == ManagedTerminalState.starting)
            const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
          else
            Icon(Icons.circle, size: 10, color: color),
          ManagedTerminalMenu(terminal: terminal),
        ],
      ),
    );
  }
}

enum _RestartMode { plain, withPassword }

/// Restart actions for one managed terminal; renders nothing for a failed add
/// (already stopped and forgotten by the bridge -- adding it again is the fix).
class ManagedTerminalMenu extends ConsumerWidget {
  const ManagedTerminalMenu({super.key, required this.terminal});

  final ManagedTerminal terminal;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (terminal.state == ManagedTerminalState.failed) return const SizedBox.shrink();
    return PopupMenuButton<_RestartMode>(
      key: ValueKey('managed-terminal-menu-${terminal.login}'),
      tooltip: 'Terminal actions',
      onSelected: (mode) => _restart(context, ref, mode),
      itemBuilder: (_) => const [
        PopupMenuItem(value: _RestartMode.plain, child: Text('Restart terminal')),
        PopupMenuItem(value: _RestartMode.withPassword, child: Text('Restart with password…')),
      ],
    );
  }

  Future<void> _restart(BuildContext context, WidgetRef ref, _RestartMode mode) async {
    String? password;
    if (mode == _RestartMode.withPassword) {
      password = await _askPassword(context);
      if (password == null || !context.mounted) return;
    }
    final confirmed = await confirmDestructiveAction(
      context,
      title: 'Restart terminal',
      body: 'MetaTrader 5 for ${terminal.login} will be closed and started again on the VPS. Open positions '
          'stay with your broker, but the EA is offline until it reconnects (usually under a minute): its '
          'virtual SL/TP, basket targets and kill-switch are not watching those positions meanwhile.',
      confirmLabel: 'Restart',
    );
    if (!confirmed || !context.mounted) return;
    final sent = ref.read(managedTerminalsProvider.notifier).restart(terminal.login, password: password);
    if (!sent) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Not connected to the bridge -- try again once connected.')),
      );
    }
  }

  Future<String?> _askPassword(BuildContext context) {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Account password'),
        content: TextField(
          controller: controller,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(labelText: 'Password'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              final value = controller.text;
              final error = AddAccountRequest.validatePassword(value);
              if (error != null) return;
              Navigator.of(dialogContext).pop(value);
            },
            child: const Text('Continue'),
          ),
        ],
      ),
    ).whenComplete(controller.dispose);
  }
}
