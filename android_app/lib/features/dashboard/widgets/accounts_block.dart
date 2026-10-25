import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/layout/block_layout.dart';
import '../../../core/models/account_snapshot.dart';
import '../../../core/models/copy_trade.dart';
import '../../../core/models/managed_terminal.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/settings/copy_trade_settings_repository.dart';
import '../../../core/settings/default_account_repository.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/format_money.dart';
import '../../../widgets/account_mode_badge.dart';
import '../../../widgets/pnl_text.dart';
import '../providers/dashboard_providers.dart';
import '../state/managed_terminals_provider.dart';
import 'managed_terminals_section.dart';

/// Every connected account as one full-width row each, stacked vertically --
/// all of them visible at once, nothing scrolled sideways or cut off. Tap a
/// row to make it the account every tab shows.
///
/// [size] medium: name, equity and floating P&L. Large adds balance,
/// equity/balance and the broker. Shared by the Dashboard's Accounts block
/// and the AppBar's account switcher sheet.
class AccountList extends ConsumerWidget {
  const AccountList({super.key, this.size = BlockSize.medium, this.onSelected});

  final BlockSize size;

  /// Called after a row is tapped and the selection changed (the switcher
  /// sheet uses it to close itself).
  final VoidCallback? onSelected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accounts = ref.watch(dashboardProvider.select((s) => s.sortedAccountEntries));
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
            onTap: () {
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
  });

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
                  _StatusDot(stale: stale),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      snapshot.displayLabel(accountId),
                      style: context.text.labelLarge?.copyWith(color: selected ? tokens.brand : null),
                    ),
                  ),
                  AccountModeBadge(isDemo: snapshot.accountInfo?.isDemo),
                  if (onToggleDefault != null)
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
                  if (terminal != null) ManagedTerminalMenu(terminal: terminal!),
                ],
              ),
              const SizedBox(height: AppSpacing.xs),
              Row(
                children: [
                  const SizedBox(width: 16),
                  Expanded(
                    child: Text(
                      stale
                          ? 'No data recently -- terminal may be offline'
                          : (terminal?.lastError ?? (selected ? 'Showing on every tab' : 'Tap to view')),
                      style: context.text.labelSmall?.copyWith(
                        color: stale || terminal?.lastError != null ? tokens.negative : null,
                      ),
                    ),
                  ),
                  if (floating != null)
                    PnlText(
                      floating,
                      currency: snapshot.currency,
                      style: context.text.labelLarge?.copyWith(fontFeatures: AppTypography.numericFeatures),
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
  const _StatusDot({required this.stale});

  final bool stale;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(shape: BoxShape.circle, color: stale ? tokens.negative : tokens.positive),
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
    final (selected, count, status, isDemo) = ref.watch(
      dashboardProvider.select(
        (s) => (s.selectedAccountId, s.accounts.length, s.connectionStatus, s.accountInfo?.isDemo),
      ),
    );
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
                    if (count > 1) ...[
                      const SizedBox(width: 6),
                      Text('+${count - 1}', style: context.text.labelSmall?.copyWith(color: tokens.textSecondary)),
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
                builder: (sheetContext) => SafeArea(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 0, AppSpacing.lg, AppSpacing.xl),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text('Accounts', style: sheetContext.text.titleLarge),
                        const SizedBox(height: AppSpacing.md),
                        AccountList(size: BlockSize.large, onSelected: () => Navigator.of(sheetContext).pop()),
                        AppSpacing.gapLg,
                        const ManagedTerminalsSection(),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
