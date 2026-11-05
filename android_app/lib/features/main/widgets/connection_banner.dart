import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/layout/block_layout_providers.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import '../../dashboard/dashboard_blocks.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../state/selected_tab_provider.dart';

/// Why the figures on screen might not be live, most serious first.
enum ConnectionNotice {
  /// The socket is (re)connecting.
  reconnecting,

  /// No connection to the bridge at all.
  offline,

  /// The socket says connected, but nothing has arrived for a while -- a
  /// half-open link ([DashboardState.telemetryStale]).
  bridgeSilent,

  /// The bridge is fine, but the selected account's MT5 terminal has stopped
  /// reporting ([DashboardState.staleAccountIds]).
  terminalSilent,
}

/// Which notice (if any) the banner shows. Pure, so the table is testable.
///
/// [connectionShownElsewhere] is true where the screen already states the
/// plain connection status itself -- the Dashboard's connection pill. There
/// the banner leaves connecting/offline to the pill, and only says what the
/// pill cannot: a silent bridge or a silent terminal. One signal per state,
/// per screen.
ConnectionNotice? connectionNoticeFor({
  required WebSocketConnectionStatus status,
  required bool telemetryStale,
  required bool selectedAccountStale,
  bool connectionShownElsewhere = false,
}) {
  switch (status) {
    case WebSocketConnectionStatus.connecting:
    case WebSocketConnectionStatus.reconnecting:
      return connectionShownElsewhere ? null : ConnectionNotice.reconnecting;
    case WebSocketConnectionStatus.disconnected:
      return connectionShownElsewhere ? null : ConnectionNotice.offline;
    case WebSocketConnectionStatus.connected:
      if (telemetryStale) return ConnectionNotice.bridgeSilent;
      if (selectedAccountStale) return ConnectionNotice.terminalSilent;
      return null;
  }
}

/// A slim strip under the app bar that says, on every tab, when the figures
/// on screen may not be live -- and offers the one action that helps.
///
/// Before this, only the Dashboard's connection pill and an 8 px dot on the
/// account chip said anything, a quiet bridge (connected but sending
/// nothing) showed nowhere but a disabled BUY button, and with one account a
/// terminal that had stopped reporting looked exactly like a live one.
///
/// Its own leaf Consumer with narrow selects, so the always-on shell still
/// never watches the whole dashboard state. It slides open and shut once per
/// change (nothing loops, and it carries no spinner), and is a live region
/// so a screen reader announces it.
class ConnectionBanner extends ConsumerWidget {
  const ConnectionBanner({super.key, required this.tabIndex});

  /// The tab on screen, so the Dashboard can leave the plain connection
  /// status to its own pill.
  final int tabIndex;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (status, stale, accountStale, accountCount) = ref.watch(
      dashboardProvider.select(
        (s) => (
          s.connectionStatus,
          s.telemetryStale,
          s.selectedAccountId != null && s.staleAccountIds.contains(s.selectedAccountId),
          s.accounts.length,
        ),
      ),
    );
    final pillOnScreen =
        tabIndex == kDashboardTabIndex &&
        // With no account yet the Dashboard always shows its pill; otherwise
        // only while the trader keeps the Connection block.
        (accountCount == 0 ||
            ref.watch(
              blockLayoutProvider(
                kDashboardScreen,
              ).select((layout) => layout.visibleEntries.any((e) => e.id == DashboardBlocks.connection)),
            ));
    final notice = connectionNoticeFor(
      status: status,
      telemetryStale: stale,
      selectedAccountStale: accountStale,
      connectionShownElsewhere: pillOnScreen,
    );

    return AnimatedSize(
      duration: context.reduceMotion ? Duration.zero : AppMotion.toggle,
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: notice == null ? const SizedBox(width: double.infinity) : _BannerStrip(notice: notice),
    );
  }
}

class _BannerStrip extends ConsumerWidget {
  const _BannerStrip({required this.notice});

  final ConnectionNotice notice;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tokens;
    final notifier = ref.read(dashboardProvider.notifier);
    final (IconData icon, Color accent, String message, String? actionLabel, VoidCallback? action) = switch (notice) {
      ConnectionNotice.reconnecting => (Icons.sync, tokens.brand, 'Reconnecting to the bridge…', null, null),
      ConnectionNotice.offline => (
        Icons.cloud_off_outlined,
        tokens.negative,
        'No connection to the bridge — figures may be out of date.',
        'Retry',
        notifier.reconnectNow,
      ),
      ConnectionNotice.bridgeSilent => (
        Icons.hourglass_bottom,
        tokens.brand,
        "The bridge isn't answering — figures may be out of date.",
        'Reconnect',
        notifier.reconnectAfterResume,
      ),
      ConnectionNotice.terminalSilent => (
        Icons.link_off,
        tokens.brand,
        "This account's MT5 terminal isn't reporting — its figures may be out of date.",
        null,
        null,
      ),
    };

    return Semantics(
      liveRegion: true,
      container: true,
      child: Material(
        key: ValueKey('connection-banner-${notice.name}'),
        color: tokens.fillOf(accent),
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: tokens.strokeOf(accent))),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.xs, AppSpacing.sm, AppSpacing.xs),
            child: Row(
              children: [
                Icon(icon, size: 16, color: accent),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
                    child: Text(message, style: context.text.bodySmall?.copyWith(color: tokens.textPrimary)),
                  ),
                ),
                if (actionLabel != null && action != null)
                  TextButton(
                    key: const ValueKey('connection-banner-action'),
                    style: TextButton.styleFrom(foregroundColor: accent, visualDensity: VisualDensity.compact),
                    onPressed: action,
                    child: Text(actionLabel),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
