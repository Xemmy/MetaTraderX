import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/layout/block_layout.dart';
import '../../../core/models/account_snapshot.dart';
import '../../../core/models/copy_trade.dart';
import '../../../core/models/managed_terminal.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/settings/archived_accounts_repository.dart';
import '../../../core/settings/copy_trade_settings_repository.dart';
import '../../../core/settings/default_account_repository.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/format_money.dart';
import '../../../widgets/account_mode_badge.dart';
import '../../../widgets/live_flash.dart';
import '../../../widgets/pnl_text.dart';
import '../providers/dashboard_providers.dart';
import '../state/account_actions.dart';
import '../state/managed_terminals_provider.dart';
import '../../../widgets/confirm_destructive_action.dart';
import 'archived_accounts_section.dart';
import 'managed_terminals_section.dart';

/// Every connected account as one full-width row each, stacked vertically --
/// all of them visible at once, nothing scrolled sideways or cut off. Tap a
/// row to make it the account every tab shows.
///
/// [size] medium: name, equity and floating P&L. Large adds balance,
/// equity/balance and the broker. Shared by the Dashboard's Accounts block
/// and the AppBar's account switcher sheet.
class AccountList extends ConsumerWidget {
  const AccountList({super.key, this.size = BlockSize.medium, this.onSelected, this.bulkSelection, this.onToggleBulk});

  final BlockSize size;

  /// Non-null puts the list in multi-select mode: rows show a checkbox, a tap
  /// toggles the row through [onToggleBulk] instead of switching account.
  /// Holds account ids.
  final Set<String>? bulkSelection;
  final void Function(String accountId)? onToggleBulk;

  /// Called after a row is tapped and the selection changed (the switcher
  /// sheet uses it to close itself).
  final VoidCallback? onSelected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final archived = ref.watch(archivedAccountsProvider);
    final accounts = [
      for (final entry in ref.watch(dashboardProvider.select((s) => s.sortedAccountEntries)))
        if (!archived.contains(copyLoginOf(entry.key))) entry,
    ];
    final selectedId = ref.watch(dashboardProvider.select((s) => s.selectedAccountId));
    final stale = ref.watch(dashboardProvider.select((s) => s.staleAccountIds));
    final copy = ref.watch(copyTradeSettingsProvider);
    final defaultId = ref.watch(defaultAccountProvider);
    // Only accounts the bridge started get terminal controls; a manually
    // attached account has no managed terminal to restart.
    final managed = ref.watch(managedTerminalsProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < accounts.length; i++) ...[
          if (i > 0) const SizedBox(height: AppSpacing.sm),
          AccountRow(
            key: ValueKey('account-row-${accounts[i].key}'),
            accountId: accounts[i].key,
            snapshot: accounts[i].value,
            selected: accounts[i].key == selectedId,
            stale: stale.contains(accounts[i].key),
            terminal: managed.available == true ? managed.terminals[copyLoginOf(accounts[i].key)] : null,
            copyTarget: copy.enabled && accounts[i].key != selectedId && copy.targetFor(accounts[i].key).included,
            detailed: size == BlockSize.large,
            isDefault: accounts[i].key == defaultId,
            onToggleDefault: () => ref.read(defaultAccountProvider.notifier).toggle(accounts[i].key),
            checked: bulkSelection?.contains(accounts[i].key),
            onArchive: () => archiveLogins(ref, [copyLoginOf(accounts[i].key)]),
            onTap: () {
              if (bulkSelection != null) {
                onToggleBulk?.call(accounts[i].key);
                return;
              }
              ref.read(dashboardProvider.notifier).selectAccount(accounts[i].key);
              onSelected?.call();
            },
          ),
        ],
      ],
    );
  }
}

class AccountRow extends StatelessWidget {
  const AccountRow({
    super.key,
    required this.accountId,
    required this.snapshot,
    required this.selected,
    required this.stale,
    this.terminal,
    required this.copyTarget,
    required this.detailed,
    required this.onTap,
    this.isDefault = false,
    this.onToggleDefault,
    this.checked,
    this.onArchive,
  });

  /// Archives an account that has no managed terminal (so no menu to hold the action).
  final VoidCallback? onArchive;

  /// Non-null while the picker is in multi-select mode: the row shows this
  /// checkbox instead of its star and menu.
  final bool? checked;

  /// This is the account the app selects on launch.
  final bool isDefault;

  /// Null hides the star (callers that only display a row).
  final VoidCallback? onToggleDefault;

  final String accountId;
  final AccountSnapshot snapshot;
  final bool selected;
  final bool stale;

  /// The bridge-managed terminal behind this account, if it was added from the app.
  final ManagedTerminal? terminal;

  /// Orders placed on the selected account are copied here.
  final bool copyTarget;
  final bool detailed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final floating = snapshot.basketStatus?.accountFloatingPnl;
    final ratio = snapshot.equityToBalancePercent;
    final radius = context.shape.cardRadius;
    final standby = terminal?.standby == true;

    return Material(
      color: selected ? tokens.fillOf(tokens.brand) : tokens.surface,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: selected ? tokens.brand : tokens.border, width: selected ? 1.5 : 1),
      ),
      child: InkWell(
        borderRadius: radius,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (checked != null)
                    Checkbox(
                      key: ValueKey('account-check-$accountId'),
                      value: checked,
                      visualDensity: VisualDensity.compact,
                      onChanged: (_) => onTap(),
                    )
                  else
                    _StatusDot(stale: stale && !standby, standby: standby),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      snapshot.displayLabel(accountId),
                      style: context.text.labelLarge?.copyWith(color: selected ? tokens.brand : null),
                    ),
                  ),
                  AccountModeBadge(isDemo: snapshot.accountInfo?.isDemo),
                  if (checked != null)
                    const SizedBox(width: AppSpacing.sm)
                  else if (onToggleDefault != null)
                    IconButton(
                      key: ValueKey('account-default-$accountId'),
                      visualDensity: VisualDensity.compact,
                      iconSize: 20,
                      tooltip: isDefault ? 'Default account (tap to clear)' : 'Make default account',
                      icon: Icon(isDefault ? Icons.star : Icons.star_border, color: isDefault ? tokens.brand : null),
                      onPressed: onToggleDefault,
                    )
                  else
                    const SizedBox(width: AppSpacing.sm),
                  if (copyTarget) ...[
                    Tooltip(
                      message: 'Orders you place are copied here',
                      child: Icon(Icons.copy_all_outlined, size: 16, color: tokens.brand),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                  ],
                  Text(
                    snapshot.equity == null ? '--' : formatMoney(snapshot.equity!, snapshot.currency),
                    style: context.text.titleSmall?.copyWith(fontFeatures: AppTypography.numericFeatures),
                  ),
                  if (checked == null)
                    if (terminal != null)
                      ManagedTerminalMenu(terminal: terminal!)
                    else if (onArchive != null)
                      IconButton(
                        key: ValueKey('account-archive-$accountId'),
                        visualDensity: VisualDensity.compact,
                        iconSize: 20,
                        tooltip: 'Archive account',
                        icon: const Icon(Icons.archive_outlined),
                        onPressed: onArchive,
                      ),
                ],
              ),
              const SizedBox(height: AppSpacing.xs),
              Row(
                children: [
                  const SizedBox(width: 16),
                  Expanded(
                    child: Text(
                      standby
                          ? 'Standby -- terminal powered off'
                          : stale
                              ? 'No data recently -- terminal may be offline'
                              : (terminal?.lastError ?? (selected ? 'Showing on every tab' : 'Tap to view')),
                      style: context.text.labelSmall?.copyWith(
                        color: !standby && (stale || terminal?.lastError != null) ? tokens.negative : null,
                      ),
                    ),
                  ),
                  if (floating != null)
                    LiveFlash(
                      value: floating,
                      identity: accountId,
                      child: PnlText(
                        floating,
                        currency: snapshot.currency,
                        style: context.text.labelLarge?.copyWith(fontFeatures: AppTypography.numericFeatures),
                      ),
                    ),
                ],
              ),
              if (detailed) ...[
                const SizedBox(height: AppSpacing.sm),
                Row(
                  children: [
                    const SizedBox(width: 16),
                    Expanded(
                      child: _Figure(
                        label: 'Balance',
                        value: snapshot.balance == null ? '--' : formatMoney(snapshot.balance!, snapshot.currency),
                      ),
                    ),
                    Expanded(
                      child: _Figure(
                        label: 'Equity / balance',
                        value: ratio == null ? '--' : '${ratio.toStringAsFixed(1)}%',
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _Figure extends StatelessWidget {
  const _Figure({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: context.text.labelSmall),
        Text(value, style: context.text.bodyMedium?.copyWith(fontFeatures: AppTypography.numericFeatures)),
      ],
    );
  }
}

class _StatusDot extends StatelessWidget {
  const _StatusDot({required this.stale, this.standby = false});

  final bool stale;

  /// Powered off on purpose: a neutral dot, not the red "offline" one.
  final bool standby;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: standby ? tokens.textSecondary : (stale ? tokens.negative : tokens.positive),
      ),
    );
  }
}

/// The AppBar's account control: a compact chip naming the selected account
/// with a connection dot, opening the full vertical [AccountList] in a sheet.
/// Replaces a dropdown that fought the title and the PANIC button for width
/// and cut long broker names off.
class AccountSwitcherButton extends ConsumerWidget {
  const AccountSwitcherButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tokens;
    final (selected, ids, status, isDemo) = ref.watch(
      dashboardProvider.select(
        // A joined String, not a list, so select() compares by value.
        (s) => (s.selectedAccountId, s.accounts.keys.join('|'), s.connectionStatus, s.accountInfo?.isDemo),
      ),
    );
    final archived = ref.watch(archivedAccountsProvider);
    final count = ids.isEmpty ? 0 : ids.split('|').length;
    // Other accounts still in the picker besides the one shown on the chip.
    final others = ids.isEmpty
        ? 0
        : ids.split('|').where((id) => id != selected && !archived.contains(copyLoginOf(id))).length;
    if (count == 0 || selected == null) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 12),
        child: Center(child: Text('No accounts', style: TextStyle(fontSize: 12))),
      );
    }
    final dotColor = switch (status) {
      WebSocketConnectionStatus.connected => tokens.positive,
      WebSocketConnectionStatus.connecting || WebSocketConnectionStatus.reconnecting => tokens.brand,
      WebSocketConnectionStatus.disconnected => tokens.negative,
    };
    final login = selected.split(':').first;
    // Last 8 digits is enough to tell accounts apart and keeps the pill short.
    final label = login.length > 8 ? '…${login.substring(login.length - 8)}' : login;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 150),
        child: Material(
          key: const ValueKey('account-switcher'),
          color: tokens.surfaceRaised,
          shape: StadiumBorder(side: BorderSide(color: tokens.border)),
          child: Tooltip(
            message: 'Switch account',
            child: InkWell(
              customBorder: const StadiumBorder(),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(shape: BoxShape.circle, color: dotColor),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      // A pill has no room to wrap: keep one line, but
                      // long-press shows the whole label.
                      child: Tooltip(
                        message: label,
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.text.labelLarge?.copyWith(
                            fontFeatures: const [FontFeature.tabularFigures()],
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                    if (others > 0) ...[
                      const SizedBox(width: 6),
                      Text('+$others', style: context.text.labelSmall?.copyWith(color: tokens.textSecondary)),
                    ],
                    const SizedBox(width: 6),
                    // Always beside the account it describes, on every tab: which
                    // kind of account a command is about to hit is not something the
                    // trader should have to open a sheet to find out.
                    AccountModeBadge(isDemo: isDemo),
                  ],
                ),
              ),
              onTap: () => showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                showDragHandle: true,
                builder: (sheetContext) => const SafeArea(child: AccountPickerSheet()),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The body of the AppBar switcher's sheet: the account list plus the tools to
/// put accounts away. "Select" turns the rows into checkboxes so several can
/// be archived or powered off at once; archived accounts collect in a folder
/// below the list.
class AccountPickerSheet extends ConsumerStatefulWidget {
  const AccountPickerSheet({super.key});

  @override
  ConsumerState<AccountPickerSheet> createState() => _AccountPickerSheetState();
}

class _AccountPickerSheetState extends ConsumerState<AccountPickerSheet> {
  /// Null outside multi-select mode; otherwise the checked account ids.
  Set<String>? _selection;

  void _toggle(String accountId) {
    final current = _selection;
    if (current == null) return;
    setState(() {
      _selection = current.contains(accountId) ? ({...current}..remove(accountId)) : {...current, accountId};
    });
  }

  void _archiveSelected() {
    final logins = {for (final id in _selection ?? const <String>{}) copyLoginOf(id)};
    archiveLogins(ref, logins);
    setState(() => _selection = null);
  }

  Future<void> _powerOffSelected(Set<String> logins) async {
    final confirmed = await confirmDestructiveAction(
      context,
      title: 'Power off ${logins.length} terminal${logins.length == 1 ? '' : 's'}',
      body: 'MetaTrader 5 will be closed on the VPS for ${logins.join(', ')} and stay closed until you power '
          'it on again. Open positions and pending orders stay with your broker, but nothing watches them '
          'while it is off: virtual SL/TP, basket targets, grids and the kill-switch all stop.',
      confirmLabel: 'Power off',
    );
    if (!confirmed || !mounted) return;
    final notifier = ref.read(managedTerminalsProvider.notifier);
    var allSent = true;
    for (final login in logins) {
      allSent = notifier.stop(login) && allSent;
    }
    if (allSent) moveSelectionAwayFrom(ref, logins);
    setState(() => _selection = null);
    if (!allSent && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Not connected to the bridge -- try again once connected.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final selection = _selection;
    final managed = ref.watch(managedTerminalsProvider);
    final powerable = {
      for (final id in selection ?? const <String>{})
        if (managed.available == true && managed.terminals[copyLoginOf(id)]?.standby == false) copyLoginOf(id),
    };

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 0, AppSpacing.lg, AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text('Accounts', style: context.text.titleLarge)),
              TextButton(
                key: const ValueKey('account-select-toggle'),
                onPressed: () => setState(() => _selection = selection == null ? <String>{} : null),
                child: Text(selection == null ? 'Select' : 'Done'),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          AccountList(
            size: BlockSize.large,
            onSelected: () => Navigator.of(context).pop(),
            bulkSelection: selection,
            onToggleBulk: _toggle,
          ),
          if (selection != null && selection.isNotEmpty) ...[
            AppSpacing.gapMd,
            Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    key: const ValueKey('account-bulk-archive'),
                    icon: const Icon(Icons.archive_outlined),
                    label: Text('Archive (${selection.length})'),
                    onPressed: _archiveSelected,
                  ),
                ),
                if (powerable.isNotEmpty) ...[
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: FilledButton.tonalIcon(
                      key: const ValueKey('account-bulk-power-off'),
                      icon: const Icon(Icons.power_settings_new),
                      label: Text('Power off (${powerable.length})'),
                      onPressed: () => _powerOffSelected(powerable),
                    ),
                  ),
                ],
              ],
            ),
          ],
          AppSpacing.gapLg,
          const ArchivedAccountsSection(),
          const ManagedTerminalsSection(),
        ],
      ),
    );
  }
}
