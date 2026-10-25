import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/copy_trade.dart';
import '../../../core/models/managed_terminal.dart';
import '../../../core/settings/archived_accounts_repository.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import '../providers/dashboard_providers.dart';
import '../state/managed_terminals_provider.dart';
import 'managed_terminals_section.dart';

/// The "Archived" folder in the account picker: accounts the trader hid from
/// the list. Only logins the app still knows about are listed -- a connected
/// account, or a terminal the bridge manages (powered off ones included) --
/// so a deleted account disappears from here by itself.
///
/// Archiving is app-side only; each row keeps the terminal controls (power
/// on/off, delete) when the bridge manages it, plus Unarchive.
class ArchivedAccountsSection extends ConsumerWidget {
  const ArchivedAccountsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final archived = ref.watch(archivedAccountsProvider);
    if (archived.isEmpty) return const SizedBox.shrink();
    final accounts = ref.watch(dashboardProvider.select((s) => s.sortedAccountEntries));
    final managed = ref.watch(managedTerminalsProvider);

    final rows = <Widget>[];
    for (final login in archived.toList()..sort()) {
      final account = accounts.where((e) => copyLoginOf(e.key) == login).firstOrNull;
      final terminal = managed.available == true ? managed.terminals[login] : null;
      if (account == null && terminal == null) continue;
      final title = account != null
          ? account.value.displayLabel(account.key)
          : '${terminal!.login} · ${terminal.server}';
      final status = terminal == null
          ? 'Hidden from the account list'
          : (terminal.standby ? 'Standby (powered off)' : terminal.state.label);
      rows.add(
        ListTile(
          key: ValueKey('archived-account-$login'),
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text(title, style: context.text.labelLarge),
          subtitle: Text(status, style: context.text.labelSmall),
          trailing: terminal != null && terminal.state != ManagedTerminalState.failed
              ? ManagedTerminalMenu(terminal: terminal)
              : IconButton(
                  key: ValueKey('account-unarchive-$login'),
                  tooltip: 'Unarchive',
                  icon: const Icon(Icons.unarchive_outlined),
                  onPressed: () => ref.read(archivedAccountsProvider.notifier).unarchive(login),
                ),
        ),
      );
    }
    if (rows.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: ExpansionTile(
        key: const ValueKey('archived-accounts-section'),
        tilePadding: EdgeInsets.zero,
        childrenPadding: EdgeInsets.zero,
        leading: const Icon(Icons.archive_outlined),
        title: Text('Archived (${rows.length})', style: context.text.titleSmall),
        children: rows,
      ),
    );
  }
}
