import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/copy_trade.dart';
import '../../../core/settings/archived_accounts_repository.dart';
import '../providers/dashboard_providers.dart';
import 'managed_terminals_provider.dart';

/// Moves the selected account off any of [logins] -- accounts that are about
/// to be hidden or powered off -- onto the first account that stays visible
/// and live, so no tab keeps addressing a row the trader just put away.
/// Leaves the selection alone when nothing else is left.
void moveSelectionAwayFrom(WidgetRef ref, Set<String> logins) {
  final dashboard = ref.read(dashboardProvider);
  final selected = dashboard.selectedAccountId;
  if (selected == null || !logins.contains(copyLoginOf(selected))) return;
  final archived = ref.read(archivedAccountsProvider);
  final terminals = ref.read(managedTerminalsProvider).terminals;
  for (final entry in dashboard.sortedAccountEntries) {
    final login = copyLoginOf(entry.key);
    if (logins.contains(login) || archived.contains(login)) continue;
    if (terminals[login]?.standby == true) continue;
    ref.read(dashboardProvider.notifier).selectAccount(entry.key);
    return;
  }
}

/// Archives [logins] (hides them from the account picker) and moves the
/// selection off them. Does not touch the terminals.
void archiveLogins(WidgetRef ref, Iterable<String> logins) {
  final set = logins.toSet();
  ref.read(archivedAccountsProvider.notifier).archive(set);
  moveSelectionAwayFrom(ref, set);
}
