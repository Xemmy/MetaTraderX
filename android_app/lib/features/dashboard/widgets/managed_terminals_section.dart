import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/copy_trade.dart';
import '../../../core/models/managed_terminal.dart';
import '../../../core/settings/archived_accounts_repository.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import '../../../widgets/confirm_destructive_action.dart';
import '../providers/dashboard_providers.dart';
import '../screens/add_account_screen.dart';
import '../state/account_actions.dart';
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
    // Archived accounts live in the Archived folder instead.
    final archived = ref.watch(archivedAccountsProvider);
    final terminals = [
      for (final t in state.sortedTerminals)
        if (!connectedLogins.contains(t.login) && !archived.contains(t.login)) t,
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
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                key: const ValueKey('add-account-button'),
                icon: const Icon(Icons.add),
                label: const Text('Add account'),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<bool>(builder: (_) => const AddAccountScreen()),
                ),
              ),
            ),
            AppSpacing.gapSm,
            IconButton(
              key: const ValueKey('restart-bridge-button'),
              tooltip: 'Restart bridge',
              icon: const Icon(Icons.restart_alt),
              onPressed: () => _restartBridge(context, ref),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _restartBridge(BuildContext context, WidgetRef ref) async {
    final confirmed = await confirmDestructiveAction(
      context,
      title: 'Restart bridge',
      body: 'The vps_bridge process will restart. Every account routed through it -- not just one -- '
          'disconnects momentarily and reconnects on its own once the new process is up (usually a '
          'few seconds). Nothing watches positions while it is down: virtual SL/TP, basket targets, '
          "grids and the kill-switch all pause until it's back.",
      confirmLabel: 'Restart',
    );
    if (!confirmed || !context.mounted) return;
    final sent = ref.read(dashboardProvider.notifier).restartBridge();
    if (!sent && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Not connected to the bridge -- try again once connected.')),
      );
    }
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
      return 'VPS terminal · ${terminal.standby ? 'Standby (powered off)' : terminal.state.label}';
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
      _ when terminal.standby => tokens.textSecondary,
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

enum _TerminalAction { restart, restartWithPassword, standby, wake, archive, unarchive, delete, retry, dismiss }

/// Actions for one managed terminal.
///
/// A failed add has already been stopped and forgotten by the bridge, so it
/// only offers Try again (the Add account form, filled in with its login,
/// server and preset -- the password is never kept) and Dismiss.
///
/// Power off / Power on are the standby pair: the terminal is closed on the
/// VPS and stays closed (also across bridge restarts) until powered on again,
/// which relaunches it and lets its EA re-send its full state. Delete forgets
/// the account at the bridge. Archive only hides the row in this app.
class ManagedTerminalMenu extends ConsumerWidget {
  const ManagedTerminalMenu({super.key, required this.terminal});

  final ManagedTerminal terminal;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (terminal.state == ManagedTerminalState.failed) {
      return PopupMenuButton<_TerminalAction>(
        key: ValueKey('managed-terminal-menu-${terminal.login}'),
        tooltip: 'Failed add actions',
        onSelected: (action) => _run(context, ref, action),
        itemBuilder: (_) => const [
          PopupMenuItem(value: _TerminalAction.retry, child: Text('Try again…')),
          PopupMenuItem(value: _TerminalAction.dismiss, child: Text('Dismiss')),
        ],
      );
    }
    final archived = ref.watch(archivedAccountsProvider).contains(terminal.login);
    return PopupMenuButton<_TerminalAction>(
      key: ValueKey('managed-terminal-menu-${terminal.login}'),
      tooltip: 'Terminal actions',
      onSelected: (action) => _run(context, ref, action),
      itemBuilder: (_) => [
        if (terminal.standby)
          const PopupMenuItem(value: _TerminalAction.wake, child: Text('Power on'))
        else ...const [
          PopupMenuItem(value: _TerminalAction.restart, child: Text('Restart terminal')),
          PopupMenuItem(value: _TerminalAction.restartWithPassword, child: Text('Restart with password…')),
          PopupMenuItem(value: _TerminalAction.standby, child: Text('Power off (standby)')),
        ],
        if (archived)
          const PopupMenuItem(value: _TerminalAction.unarchive, child: Text('Unarchive'))
        else
          const PopupMenuItem(value: _TerminalAction.archive, child: Text('Archive')),
        const PopupMenuItem(value: _TerminalAction.delete, child: Text('Delete account…')),
      ],
    );
  }

  Future<void> _run(BuildContext context, WidgetRef ref, _TerminalAction action) async {
    switch (action) {
      case _TerminalAction.restart:
        return _restart(context, ref, withPassword: false);
      case _TerminalAction.restartWithPassword:
        return _restart(context, ref, withPassword: true);
      case _TerminalAction.standby:
        return _standby(context, ref);
      case _TerminalAction.wake:
        return _report(context, ref.read(managedTerminalsProvider.notifier).start(terminal.login));
      case _TerminalAction.archive:
        return archiveLogins(ref, [terminal.login]);
      case _TerminalAction.unarchive:
        ref.read(archivedAccountsProvider.notifier).unarchive(terminal.login);
        return;
      case _TerminalAction.delete:
        return _delete(context, ref);
      case _TerminalAction.retry:
        await Navigator.of(context).push(
          MaterialPageRoute<bool>(
            builder: (_) => AddAccountScreen(
              initialLogin: terminal.login,
              initialServer: terminal.server,
              initialPreset: AccountPreset.fromWire(terminal.preset),
            ),
          ),
        );
        return;
      case _TerminalAction.dismiss:
        ref.read(managedTerminalsProvider.notifier).dismissFailed(terminal.login);
        return;
    }
  }

  void _report(BuildContext context, bool sent) {
    if (sent) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Not connected to the bridge -- try again once connected.')),
    );
  }

  Future<void> _restart(BuildContext context, WidgetRef ref, {required bool withPassword}) async {
    String? password;
    if (withPassword) {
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
    _report(context, ref.read(managedTerminalsProvider.notifier).restart(terminal.login, password: password));
  }

  Future<void> _standby(BuildContext context, WidgetRef ref) async {
    final confirmed = await confirmDestructiveAction(
      context,
      title: 'Power off terminal',
      body: 'MetaTrader 5 for ${terminal.login} will be closed on the VPS and stay closed until you power it '
          'on again. Open positions and pending orders stay with your broker, but nothing watches them while '
          'it is off: virtual SL/TP, basket targets, grids and the kill-switch all stop.',
      confirmLabel: 'Power off',
    );
    if (!confirmed || !context.mounted) return;
    final sent = ref.read(managedTerminalsProvider.notifier).stop(terminal.login);
    if (sent) moveSelectionAwayFrom(ref, {terminal.login});
    _report(context, sent);
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final confirmed = await confirmDestructiveAction(
      context,
      title: 'Delete account',
      body: 'MetaTrader 5 for ${terminal.login} will be closed and this account removed from the bridge. Open '
          'positions and pending orders stay with your broker, unwatched. To use the account again you have '
          'to add it again with its password.',
      confirmLabel: 'Delete',
    );
    if (!confirmed || !context.mounted) return;
    final sent = ref.read(managedTerminalsProvider.notifier).delete(terminal.login);
    if (sent) ref.read(dashboardProvider.notifier).forgetLogin(terminal.login);
    _report(context, sent);
  }

  Future<String?> _askPassword(BuildContext context) {
    final controller = TextEditingController();
    String? error;
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          // Says what is wrong instead of a Continue button that silently does nothing.
          void submit() {
            final value = controller.text;
            final problem = AddAccountRequest.validatePassword(value);
            if (problem != null) {
              setDialogState(() => error = problem);
              return;
            }
            Navigator.of(dialogContext).pop(value);
          }

          return AlertDialog(
            title: const Text('Account password'),
            content: TextField(
              key: const ValueKey('terminal-password-field'),
              controller: controller,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              autofocus: true,
              decoration: InputDecoration(labelText: 'Password', errorText: error),
              onSubmitted: (_) => submit(),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: const Text('Cancel')),
              FilledButton(onPressed: submit, child: const Text('Continue')),
            ],
          );
        },
      ),
    ).whenComplete(controller.dispose);
  }
}
