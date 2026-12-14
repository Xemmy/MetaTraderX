import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/background/background_keepalive_providers.dart';
import '../../../core/demo/demo_mode.dart';
import '../../../core/feedback/app_haptics.dart';
import '../../../core/layout/block_layout_providers.dart';
import '../../../core/models/emergency_halt.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/settings/feature_flags_providers.dart';
import '../../../core/settings/settings_providers.dart';
import '../../../core/theme/app_experimental.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import '../../activity/providers/chart_trading_provider.dart';
import '../../activity/screens/activity_tab.dart';
import '../../assistant/screens/assistant_tab.dart';
import '../../activity/widgets/safety_lockout_banner.dart';
import '../../copy_trade/copy_trade_ui.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/dashboard_blocks.dart';
import '../../dashboard/screens/dashboard_tab.dart';
import '../../dashboard/widgets/accounts_block.dart';
import '../../execution/screens/execution_tab.dart';
import '../../market/screens/market_tab.dart';
import '../../positions/positions_blocks.dart';
import '../../positions/screens/positions_tab.dart';
import '../../../widgets/blocks/edit_layout_sheet.dart';
import '../../../widgets/confirm_destructive_action.dart';
import '../../../widgets/wide_screen_bounds.dart';
import '../../settings/screens/settings_tab.dart';
import '../state/selected_tab_provider.dart';
import '../widgets/connection_banner.dart';

/// Main app scaffold: a [BottomAppBar] of four destinations around a docked,
/// glowing FAB for Execution -- Dashboard, Positions, (Execution), Analytics,
/// Market (plus a floating Ask-AI chip if the Assistant is enabled in Settings) -- backed by a PageController,
/// plus the PANIC button, a Settings route and the global Multi-Account
/// Selector in the AppBar.
///
/// Tapping a destination fades the new tab in (Material's fade-through for
/// top-level destinations); swiping still slides. A tap used to slide through
/// every page in between, flashing their titles and building -- then
/// disposing -- each one on the way past.
///
/// The PageView only keeps the visible page, so what survives a tab switch is
/// deliberate: Execution keeps itself alive (the ticket and the strategy
/// forms), and the other tabs keep their scroll offset and open sections in
/// the route's PageStorage (Positions also its search, filter and sort).
///
/// [ConnectionBanner] sits above the pages and says, on every tab, when the
/// figures may not be live.
///
/// Visual order is not index order: Execution is index 1 but renders in the
/// centre, because it is the only destination that can open a position. See
/// `selected_tab_provider.dart`.
///
/// Also observes app lifecycle to run the background connection keep-alive
/// (core/background/): starts a foreground service when backgrounded (if
/// configured and currently connected), and once the user's configured grace
/// period is over stops it *and* closes the socket -- otherwise a process
/// Android never freezes keeps streaming telemetry for hours. With the grace
/// period Off the socket closes as soon as the app is backgrounded. On resume
/// it stops the service and reopens the connection.
class MainScreen extends ConsumerStatefulWidget {
  const MainScreen({super.key});

  @override
  ConsumerState<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends ConsumerState<MainScreen> with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  late final PageController _pageController = PageController();

  /// A tapped destination fades and settles in. Starts completed, so at rest
  /// the pages are fully opaque and unscaled.
  late final AnimationController _fadeThrough = AnimationController(
    vsync: this,
    duration: AppMotion.fadeThrough,
    value: 1,
  );
  late final Animation<double> _fadeIn = CurvedAnimation(parent: _fadeThrough, curve: Curves.easeOutCubic);
  late final Animation<double> _settleIn = Tween<double>(begin: 0.97, end: 1).animate(_fadeIn);
  int _index = 0;
  Timer? _keepAliveStopTimer;

  /// Index order, not visual order -- see [kExecutionTabIndex].
  static const _baseTabs = [DashboardTab(), ExecutionTab(), PositionsTab(), ActivityTab()];

  static const _baseTitles = ['Dashboard', 'Execution', 'Positions', 'Analytics'];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _keepAliveStopTimer?.cancel();
    _pageController.dispose();
    _fadeThrough.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _onBackgrounded();
    } else if (state == AppLifecycleState.resumed) {
      _keepAliveStopTimer?.cancel();
      _keepAliveStopTimer = null;
      ref.read(backgroundKeepAliveServiceProvider).stop();
      // Force a fresh WSS connection rather than trusting whatever status
      // the socket still reports -- see reconnectAfterResume's doc comment.
      // Passive detection (ping/pong, onDone/onError) can't be trusted here:
      // time spent backgrounded/suspended is exactly when a mobile socket is
      // most likely to have silently died, which is why re-entering the app
      // after a few minutes away could leave it stuck showing "Connected"
      // while actually waiting on a socket that will never respond.
      ref.read(dashboardProvider.notifier).reconnectAfterResume();
    }
  }

  Future<void> _onBackgrounded() async {
    final minutes = ref.read(settingsProvider).valueOrNull?.backgroundKeepAliveMinutes ?? 0;
    // Only worth keeping alive if there's an actual connection to protect.
    final status = ref.read(dashboardProvider).connectionStatus;
    if (minutes <= 0 || status == WebSocketConnectionStatus.disconnected) {
      _suspendConnection();
      return;
    }

    final keepAliveService = ref.read(backgroundKeepAliveServiceProvider);
    final granted = await keepAliveService.ensureNotificationPermission();
    if (!mounted) return;
    if (!granted) {
      _suspendConnection();
      return;
    }

    await keepAliveService.start(
      notificationText: 'Staying connected for up to $minutes minute${minutes == 1 ? '' : 's'}...',
    );
    if (!mounted) return;

    _keepAliveStopTimer?.cancel();
    _keepAliveStopTimer = Timer(Duration(minutes: minutes), () {
      _keepAliveStopTimer = null;
      keepAliveService.stop();
      _suspendConnection();
    });
  }

  /// Closes the socket for the rest of the time the app is backgrounded.
  /// Skipped if the app is already back in the foreground: a process thawed
  /// from a freeze can fire an overdue grace timer around the same time as
  /// the resume event, and the resume path has already reopened the socket.
  void _suspendConnection() {
    if (!mounted || WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) return;
    ref.read(dashboardProvider.notifier).suspendForBackground();
  }

  /// Confirms, then fires NUKE_ALL.
  ///
  /// The body names what is actually about to be closed rather than asking a
  /// generic "are you sure?" -- the counts and the money are already in hand
  /// from the last BASKET_STATUS, and a trader about to close everything
  /// deserves to read what "everything" currently means.
  ///
  /// Counts come from [BasketStatusPayload.canCommand], not `isManaged`:
  /// NUKE_ALL closes and cancels whatever the Basket Command Scope covers
  /// (the EA's `IsCommandableMagic`, BasketManager.mqh's CloseAllPositions /
  /// CancelAllPendingOrders). At the default scope that is the EA's own
  /// trades only; once the trader widens it, hand-opened (and possibly
  /// other EAs') positions close too, and saying "not touched" then would
  /// be false. The quoted P&L is the scope's own figure for the same reason.
  Future<void> _confirmPanicCloseAll(BuildContext context) async {
    final state = ref.read(dashboardProvider);
    final basket = state.basketStatus;
    final accountId = state.selectedAccountId;
    final accountLabel = accountId == null ? null : (state.accounts[accountId]?.displayLabel(accountId) ?? accountId);
    final accountLine = accountLabel == null ? '' : 'Account: $accountLabel.\n\n';

    final String body;
    if (basket == null) {
      body =
          '${accountLine}The EA has not reported its positions yet, so this cannot say what is open. '
          'Sending it closes every position and cancels every pending order the Basket Command '
          'Scope covers (by default only the trades the EA opened).';
    } else {
      final scope = basket.basketScope;
      final closing = basket.positions.where(basket.canCommand).toList();
      final kept = basket.positions.where((p) => !basket.canCommand(p)).toList();
      final positions = closing.length;
      final pendings = basket.pendingOrders.length;
      if (positions == 0 && pendings == 0) {
        // Deliberately still sendable. This reading can be stale, and refusing
        // to fire on a stale zero is precisely the failure a panic button
        // exists to avoid.
        body =
            '${accountLine}The EA last reported nothing open. Sending it anyway is harmless — it closes '
            'whatever is actually there, which is what matters if that reading is out of date.';
      } else {
        final pnl = basket.effectiveBasketFloatingPnl;
        final parts = <String>[
          if (pendings > 0) 'cancels $pendings pending order${pendings == 1 ? '' : 's'}',
          if (positions > 0)
            'force-closes $positions open position${positions == 1 ? '' : 's'} '
                '${scope.describeTargets} '
                '(currently ${pnl > 0 ? '+' : ''}${pnl.toStringAsFixed(2)})',
        ];
        final handOpenedClosing = closing.where((p) => p.isHandOpened).length;
        final keptHand = kept.where((p) => p.isHandOpened).length;
        final keptForeign = kept.length - keptHand;
        String plural(int n, String one, String many) => n == 1 ? one : many;
        final notes = <String>[
          if (handOpenedClosing > 0)
            'This includes $handOpenedClosing hand-opened ${plural(handOpenedClosing, 'position', 'positions')}: '
                'the Basket Command Scope is widened.',
          if (keptHand > 0)
            'Your $keptHand hand-opened ${plural(keptHand, 'position is', 'positions are')} not touched — '
                'the Basket Command Scope leaves ${plural(keptHand, 'it', 'them')} out.',
          if (keptForeign > 0)
            '$keptForeign ${plural(keptForeign, "position opened by another EA is", "positions opened by other EAs are")} '
                'not touched.',
        ];
        body = '${accountLine}This ${parts.join(' and ')}.${notes.isEmpty ? '' : '\n\n${notes.join('\n')}'}';
      }
    }

    final confirmed = await confirmDestructiveAction(
      context,
      title: 'Close everything',
      body: body,
      confirmLabel: 'Close everything',
    );
    if (!confirmed) return;
    ref.read(chartTradingControllerProvider).panicCloseAll();
  }

  /// The block layout the current tab is built from, if it is one.
  BlockScreenConfig? _customizableScreen() => switch (_index) {
    kDashboardTabIndex => kDashboardScreen,
    kPositionsTabIndex => kPositionsScreen,
    _ => null,
  };

  /// Blocks a Settings switch currently keeps off screen, with the reason,
  /// so Customize can explain why an added block isn't showing.
  Map<String, String> _unavailableBlocks(BlockScreenConfig screen) {
    final flags = ref.read(featureFlagsProvider);
    return {
      if (screen == kDashboardScreen && !flags.showMarketSessions)
        DashboardBlocks.sessions: 'Turned off in Settings (Market Sessions)',
      if (screen == kDashboardScreen && !flags.showAlerts) DashboardBlocks.nudge: 'Turned off in Settings (Alerts)',
      if (screen == kPositionsScreen && !flags.showEmergencyNukeButtons) ...{
        PositionsBlocks.emergency: 'Turned off in Settings (Emergency buttons)',
        PositionsBlocks.basket: 'Turned off in Settings (Emergency buttons)',
      },
    };
  }

  /// Shared by the tab shell and the pushed Settings route so both show the
  /// same bar. [current] is -1 when Settings is the selected destination.
  Widget _navBar({required int current, required ValueChanged<int> onTab, required VoidCallback onSettings}) {
    // BottomAppBar + centerDocked: the notch and FAB stay in agreement and
    // the Scaffold keeps displacing SnackBars above the bar.
    return BottomAppBar(
        shape: const CircularNotchedRectangle(),
        notchMargin: 8,
        padding: EdgeInsets.zero,
        child: Row(
          children: [
            _NavItem(
              index: kDashboardTabIndex,
              current: current,
              icon: Icons.dashboard_outlined,
              selectedIcon: Icons.dashboard,
              label: 'Dashboard',
              onTap: onTab,
            ),
            // Its own Consumer, so a changing count rebuilds this one item
            // and not the shell.
            Consumer(
              builder: (context, ref, _) => _NavItem(
                index: kPositionsTabIndex,
                current: current,
                icon: Icons.list_alt_outlined,
                selectedIcon: Icons.list_alt,
                label: 'Positions',
                onTap: onTab,
                badgeCount: ref.watch(dashboardProvider.select((s) => s.basketStatus?.positions.length ?? 0)),
                badgeSemantics: (n) => '$n open position${n == 1 ? '' : 's'}',
              ),
            ),
            // The notch the FAB sits in. Execution lives here visually while
            // keeping index 1.
            const SizedBox(width: 72),
            _NavItem(
              index: kActivityTabIndex,
              current: current,
              icon: Icons.insights_outlined,
              selectedIcon: Icons.insights,
              label: 'Analytics',
              onTap: onTab,
            ),
            // Not a tab: index -1 never reads as selected, and the tap pushes
            // the Settings route instead of paging.
            _NavItem(
              index: -1,
              current: current,
              icon: Icons.settings_outlined,
              selectedIcon: Icons.settings,
              label: 'Settings',
              onTap: (_) {
                if (current != -1) AppHaptics.selection();
                onSettings();
              },
            ),
          ],
        ),
      );
  }

  Widget _fab({required bool active, required ValueChanged<int> onTab}) =>
      _ExecutionFab(active: active, onPressed: () => onTab(kExecutionTabIndex));

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (routeContext) {
          // A tab (or the FAB) leaves Settings and lands on that tab.
          void goTab(int index) {
            Navigator.of(routeContext).pop();
            _onTabTapped(index);
          }

          return Scaffold(
            appBar: AppBar(title: const Text('Settings')),
            body: const SettingsTab(),
            floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
            floatingActionButton: _fab(active: false, onTab: goTab),
            bottomNavigationBar: _navBar(current: -1, onTab: goTab, onSettings: () {}),
          );
        },
      ),
    );
  }

  void _openAssistant() {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const AssistantPage()));
  }

  void _onTabTapped(int index) {
    if (index == _index) return;
    AppHaptics.selection();
    _showTab(index);
  }

  /// Switches straight to [index] and fades it in: no page between here and
  /// there is built, no title in between flashes past, and nothing on the
  /// way (the Execution ticket, say) subscribes to anything just to be torn
  /// down again. Reduce-motion lands on the final frame.
  void _showTab(int index) {
    // A field left focused on the tab being left would keep the keyboard up.
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _index = index);
    _syncSelectedTabProvider(index);
    if (_pageController.hasClients) _pageController.jumpToPage(index);
    if (!context.reduceMotion) _fadeThrough.forward(from: 0);
  }

  /// Writes the tab index back to [selectedTabProvider] without retriggering
  /// the listener below. Comparing first is what stops the two directions
  /// (provider -> PageController, PageController -> provider) from bouncing
  /// off each other.
  void _syncSelectedTabProvider(int index) {
    if (ref.read(selectedTabProvider) != index) {
      ref.read(selectedTabProvider.notifier).state = index;
    }
  }

  @override
  Widget build(BuildContext context) {
    // No whole-state watch here: this shell is always on screen, and
    // watching all of dashboardProvider rebuilt the app bar, the bottom bar
    // and the FAB on every telemetry frame. The lockout banner watches the
    // two figures it shows itself (_LockoutBannerBar).
    final notifier = ref.read(dashboardProvider.notifier);
    final haltStatus = ref.watch(emergencyHaltStatusProvider);
    final showAssistant = ref.watch(featureFlagsProvider.select((f) => f.showAssistant));
    // The Assistant is a floating chip that pushes its own route, so the
    // fifth slot is always Market.
    final tabs = [..._baseTabs, const MarketTab()];
    final titles = [..._baseTitles, 'Market'];

    // A descendant (the Settings tab's cross-link tiles) asking to be taken
    // to another tab. jumpToPage rather than animateToPage: the user has
    // already left Settings behind by tapping the link, and sliding through
    // the intervening tabs on the way there is noise.
    ref.listen(selectedTabProvider, (previous, next) {
      if (next == _index) return;
      _showTab(next);
    });

    ref.listen(dashboardProvider.select((s) => s.lastOrderFeedback), (previous, feedback) {
      if (feedback == null) return;
      // The phone answers when the bridge answers: a light pulse for an
      // accepted command, the heavy one for a refusal.
      if (feedback.success) {
        AppHaptics.tap();
      } else {
        AppHaptics.alarm();
      }
      // The theme's raised surface with a status icon and an accent edge.
      // The toast used to be a solid green or red fill under white text --
      // about 2.5:1 on the dark theme's green, below what WCAG asks for text.
      final tokens = context.tokens;
      final accent = feedback.success ? tokens.positive : tokens.negative;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Row(
              children: [
                Icon(feedback.success ? Icons.check_circle_outline : Icons.error_outline, size: 20, color: accent),
                const SizedBox(width: AppSpacing.md),
                Expanded(child: Text(feedback.message)),
              ],
            ),
            shape: RoundedRectangleBorder(
              borderRadius: context.shape.chipRadius,
              side: BorderSide(color: tokens.strokeOf(accent)),
            ),
            // A refusal is the one worth reading twice: it stays longer and
            // can be dismissed by hand.
            duration: Duration(seconds: feedback.success ? 4 : 6),
            showCloseIcon: !feedback.success,
            // A copied order reports all its accounts in this one toast;
            // the per-account breakdown is one tap away.
            action: feedback.copyBatchId == null
                ? null
                : SnackBarAction(
                    label: 'Details',
                    onPressed: () {
                      final batch = ref.read(dashboardProvider).copyBatch(feedback.copyBatchId!);
                      if (batch != null) showCopyBatchDetails(context, batch);
                    },
                  ),
          ),
        );
      notifier.dismissOrderFeedback();
    });

    return Scaffold(
      appBar: AppBar(
        // Scales down rather than being squeezed out by the actions: the title
        // used to vanish on every tab once the action icons took the width.
        titleSpacing: 16,
        title: AnimatedSwitcher(
          duration: context.reduceMotion ? Duration.zero : AppMotion.toggle,
          layoutBuilder: (current, previous) => Stack(
            alignment: AlignmentDirectional.centerStart,
            children: [...previous, ?current],
          ),
          child: _AppBarTitle(key: ValueKey(titles[_index]), title: titles[_index]),
        ),
        actions: [
          // Phase RISK: PANIC: CLOSE ALL POSITIONS -- always visible and
          // always ENABLED (deliberately not gated on `haltStatus`/
          // connectionStatus checks the way other trading actions are;
          // see ChartTradingController.panicCloseAll's doc comment).
          //
          // It is not, however, unconfirmed. This sits in the AppBar of all
          // five tabs beside the account dropdown, and NUKE_ALL cancels every
          // pending order and force-closes every position -- a mis-tap used to
          // do all of that with no way back. Note the button stays ENABLED
          // even when the last BASKET_STATUS says nothing is open: that
          // reading can be stale, and refusing to fire on a stale zero is the
          // exact failure the panic button exists to avoid. The dialog says so
          // instead.
          //
          // Hidden on Execution only: that screen is a ticket, and the
          // panic button and account chip crowded its top bar. Every other
          // tab (and the Positions tab's Emergency block) still carries it.
          if (_index != kExecutionTabIndex)
            IconButton(
              key: const ValueKey('panic-close-all'),
              // The loss colour -- app_tokens.dart names `negative` as the
              // PANIC affordance.
              icon: Icon(Icons.dangerous, color: context.tokens.negative),
              tooltip: 'PANIC: Close All Positions',
              onPressed: () => _confirmPanicCloseAll(context),
            ),
          // The screens built from blocks get a Customize button: reorder,
          // resize, hide and re-add blocks.
          if (_customizableScreen() case final screen?)
            IconButton(
              key: const ValueKey('customize-screen'),
              icon: const Icon(Icons.dashboard_customize_outlined),
              tooltip: 'Customize this screen',
              onPressed: () => showEditLayoutSheet(context, screen, unavailable: _unavailableBlocks(screen)),
            ),
          if (_index != kExecutionTabIndex) const AccountSwitcherButton(),
        ],
        bottom: haltStatus == null
            ? null
            : _LockoutBannerBar(status: haltStatus),
      ),
      body: Stack(
        children: [
          Column(
            children: [
              if (ref.watch(demoModeProvider)) const _DemoBanner(),
              ConnectionBanner(tabIndex: _index),
              Expanded(
                child: WideScreenBounds(
                  child: FadeTransition(
                    opacity: _fadeIn,
                    child: ScaleTransition(
                      scale: _settleIn,
                      child: PageView(
                        controller: _pageController,
                        // Fires for swipes (and once for a tap's own jump,
                        // which is already the current index by then).
                        onPageChanged: (index) {
                          if (index == _index) return;
                          FocusManager.instance.primaryFocus?.unfocus();
                          setState(() => _index = index);
                          _syncSelectedTabProvider(index);
                        },
                        children: tabs,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          // Hidden with the keyboard open and on Execution, where it would
          // sit on the sticky BUY/SELL button.
          if (showAssistant && _index != kExecutionTabIndex && MediaQuery.viewInsetsOf(context).bottom == 0)
            Positioned(
              right: AppSpacing.lg,
              bottom: AppSpacing.lg,
              child: _AskAiChip(onPressed: _openAssistant),
            ),
        ],
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
      // The docked FAB rides up with the keyboard and lands on the sticky
      // BUY/SELL button, so it steps aside while a keyboard is open.
      floatingActionButton: MediaQuery.viewInsetsOf(context).bottom > 0
          ? null
          : _fab(active: _index == kExecutionTabIndex, onTab: _onTabTapped),
      bottomNavigationBar: _navBar(current: _index, onTab: _onTabTapped, onSettings: _openSettings),
    );
  }
}

/// Always visible while demo data is showing, so it can never be mistaken for
/// a live account.
class _DemoBanner extends ConsumerWidget {
  const _DemoBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.tertiaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Row(
          children: [
            Expanded(
              child: Text(
                'DEMO: sample data. Nothing here is real and nothing is sent.',
                style: TextStyle(color: scheme.onTertiaryContainer),
              ),
            ),
            TextButton(
              key: const ValueKey('exit-demo'),
              onPressed: () => ref.read(demoModeProvider.notifier).state = false,
              child: const Text('Exit demo'),
            ),
          ],
        ),
      ),
    );
  }
}

/// The floating "Ask AI" pill that opens the Assistant from any tab.
class _AskAiChip extends StatelessWidget {
  const _AskAiChip({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppRadius.pill),
        boxShadow: tokens.glow(tokens.brand),
      ),
      child: Material(
        color: tokens.brand,
        shape: const StadiumBorder(),
        child: InkWell(
          key: const ValueKey('ask-ai-chip'),
          customBorder: const StadiumBorder(),
          onTap: onPressed,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: AppSpacing.md),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.auto_awesome, size: 18, color: tokens.onBrand),
                const SizedBox(width: AppSpacing.sm),
                Text('Ask AI', style: context.text.labelLarge?.copyWith(color: tokens.onBrand)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The docked, glowing centre action: Execution.
///
/// Elevated out of the bar because it is the only destination in the nav that
/// can open a position. The glow is [AppTokens.glow], so it warms and widens
/// in dark mode and stays restrained on a light ground.
class _ExecutionFab extends StatelessWidget {
  const _ExecutionFab({required this.active, required this.onPressed});

  final bool active;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final crown = context.ornament.crown;
    final icon = Icon(active ? Icons.bolt : Icons.bolt_outlined);
    return Container(
      decoration: BoxDecoration(shape: BoxShape.circle, boxShadow: tokens.glow(tokens.brand)),
      child: FloatingActionButton(
        onPressed: onPressed,
        tooltip: 'Execution',
        // Chronograph: the crown's own gilt face replaces the flat fill.
        backgroundColor: crown ? AppColors.transparent : null,
        // The label lives in the tooltip rather than under the FAB, so the
        // notch stays clean. Semantics keeps it announced either way.
        child: crown ? _CrownFace(icon: icon) : icon,
      ),
    );
  }
}

/// One bar destination.
///
/// Keeps a visible text label. An icon-only bar assumes you already recognise
/// the glyphs, and the widget tests tap these by label.
class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.index,
    required this.current,
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.onTap,
    this.badgeCount = 0,
    this.badgeSemantics,
  });

  final int index;
  final int current;
  final IconData icon;

  /// The filled variant, shown while this destination is the current one.
  final IconData selectedIcon;
  final String label;
  final ValueChanged<int> onTap;

  /// A count shown on the icon (open positions); hidden at zero.
  final int badgeCount;

  /// What a screen reader says for [badgeCount], e.g. "3 open positions".
  final String Function(int count)? badgeSemantics;

  /// The icon with its count badge, in the brand colour: an open position is
  /// not an error, so it does not borrow the error red [Badge] defaults to.
  /// The bare number is kept out of the semantics tree; the item's own
  /// Semantics value says it in words instead.
  Widget _withBadge(BuildContext context, Widget icon) {
    if (badgeCount <= 0) return icon;
    final tokens = context.tokens;
    return ExcludeSemantics(
      child: Badge.count(
        count: badgeCount,
        backgroundColor: tokens.brand,
        textColor: tokens.onBrand,
        child: icon,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final selected = index == current;
    final color = selected ? tokens.brand : tokens.textSecondary;
    final glyph = _withBadge(context, Icon(selected ? selectedIcon : icon, size: 22, color: color));

    return Expanded(
      child: Semantics(
        selected: selected,
        button: true,
        value: badgeCount > 0 ? badgeSemantics?.call(badgeCount) : null,
        child: InkWell(
          onTap: () => onTap(index),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Experimental design: the active destination sits in a
                // tinted pill instead of only changing colour.
                // Chronograph: a gilt index tick over the active item, the
                // way a dial marks twelve. Opacity and scale only.
                if (context.ornament.crown)
                  AnimatedOpacity(
                    opacity: selected ? 1 : 0,
                    duration: AppMotion.toggle,
                    child: AnimatedScale(
                      scale: selected ? 1 : 0.2,
                      duration: AppMotion.toggle,
                      curve: Curves.easeOutQuart,
                      child: Container(
                        width: 14,
                        height: 2,
                        margin: const EdgeInsets.only(bottom: 3),
                        decoration: BoxDecoration(color: tokens.brand, borderRadius: BorderRadius.circular(1)),
                      ),
                    ),
                  ),
                if (context.isExperimental)
                  AnimatedContainer(
                    duration: AppMotion.tabSlide,
                    padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: 2),
                    decoration: BoxDecoration(
                      color: selected ? tokens.fillOf(tokens.brand) : null,
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                    child: glyph,
                  )
                else
                  glyph,
                const SizedBox(height: 2),
                // One line, shrunk to fit: the bar's height is fixed, so a
                // label that wrapped at large text sizes (or on a narrow
                // phone) overflowed it.
                // Flexible: the height left after Chronograph's index tick
                // and the icon is what the label gets.
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      maxLines: 1,
                      softWrap: false,
                      style: context.text.labelSmall?.copyWith(
                        color: color,
                        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The safety-lockout banner under the app bar. Its own Consumer so only it
/// rebuilds when equity or exposure moves, not the whole app shell.
class _LockoutBannerBar extends ConsumerWidget implements PreferredSizeWidget {
  const _LockoutBannerBar({required this.status});

  final EmergencyHaltStatus status;

  // Taller than the text-only banner used to need: it carries the Reset
  // button that unlatches the EA's kill-switch.
  @override
  Size get preferredSize => const Size.fromHeight(56);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final equity = ref.watch(dashboardProvider.select((s) => s.equity));
    final exposure = ref.watch(dashboardProvider.select((s) => s.basketStatus?.netExposure));
    return SafetyLockoutBanner(
      status: status,
      liveEquity: equity,
      onReset: ref.read(dashboardProvider.notifier).resetSafetyLockout,
      netExposure: exposure ?? const [],
    );
  }
}

/// The app bar title. Chronograph engraves the brand above it, as a watch
/// prints its maker over the dial.
class _AppBarTitle extends StatelessWidget {
  const _AppBarTitle({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    // Scales down rather than being squeezed out by the actions: the title
    // used to vanish on every tab once the action icons took the width.
    final text = FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(title));
    final engraved = context.ornament.engraved;
    if (!context.ornament.crown || engraved == null) return text;
    // The two lines together scale down too: at larger text sizes they were
    // taller than the toolbar.
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('METATRADERX', style: engraved.copyWith(fontSize: 8, letterSpacing: 2.2, color: context.tokens.brand)),
          const SizedBox(height: 2),
          Text(title),
        ],
      ),
    );
  }
}

/// The Execution FAB's crown face: a gilt gradient with a knurled edge.
/// Static -- painted once, it never animates.
class _CrownFace extends StatelessWidget {
  const _CrownFace({required this.icon});

  final Widget icon;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return SizedBox.expand(
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [tokens.accent2, tokens.brand, context.ornament.brandDeep ?? tokens.brand],
            stops: const [0, 0.46, 1],
          ),
        ),
        child: CustomPaint(
          painter: _KnurlPainter(color: tokens.onBrand.withValues(alpha: 0.24)),
          child: IconTheme.merge(data: IconThemeData(color: tokens.onBrand), child: Center(child: icon)),
        ),
      ),
    );
  }
}

class _KnurlPainter extends CustomPainter {
  const _KnurlPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.2;
    for (var i = 0; i < 52; i++) {
      final a = i * math.pi * 2 / 52;
      final d = Offset(math.cos(a), math.sin(a));
      canvas.drawLine(c + d * (r * 0.80), c + d * (r * 0.94), paint);
    }
  }

  @override
  bool shouldRepaint(_KnurlPainter old) => old.color != color;
}
