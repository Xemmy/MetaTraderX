import 'package:flutter/material.dart';

import '../../../core/models/account_snapshot.dart';

/// Global Account Dropdown Selector, lives in [MainScreen]'s AppBar
/// (CLAUDE.md "Multi-Account Selector & Context Syncing"). Switching the
/// selection immediately re-filters the Dashboard/Positions/Activity tabs
/// to the chosen account_id's data via [dashboardProvider].
class AccountSelector extends StatelessWidget {
  const AccountSelector({super.key, required this.accounts, required this.selectedAccountId, required this.onSelected});

  final List<MapEntry<String, AccountSnapshot>> accounts;
  final String? selectedAccountId;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    if (accounts.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 12),
        child: Center(child: Text('No accounts', style: TextStyle(fontSize: 12))),
      );
    }

    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: accounts.any((e) => e.key == selectedAccountId) ? selectedAccountId : accounts.first.key,
          dropdownColor: theme.colorScheme.surfaceContainerHigh,
          iconEnabledColor: theme.colorScheme.onSurface,
          style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.onSurface),
          items: [
            for (final entry in accounts)
              DropdownMenuItem(
                value: entry.key,
                child: Text(entry.value.displayLabel(entry.key), overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (value) {
            if (value != null) onSelected(value);
          },
        ),
      ),
    );
  }
}
