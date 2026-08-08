import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/background/background_keepalive_providers.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/settings/settings_providers.dart';
import '../../activity/providers/chart_trading_provider.dart';
import '../../activity/screens/activity_tab.dart';
import '../../activity/widgets/safety_lockout_banner.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/screens/dashboard_tab.dart';
import '../../execution/screens/execution_tab.dart';
import '../../positions/screens/positions_tab.dart';
import '../../settings/screens/settings_tab.dart';
import '../state/selected_tab_provider.dart';
import '../widgets/account_selector.dart';

/// Main app scaffold (CLAUDE.md Phase 1): a BottomNavigationBar with 5
/// tabs -- Dashboard, Execution, Positions, Activity, Settings -- backed by
/// a PageController for state-preserved navigation between them, plus the
/// global Multi-Account Selector in the AppBar.
///
/// Also observes app lifecycle to run the background connection keep-alive
/// (core/background/): starts a foreground service when backgrounded (if
/// configured and currently connected), auto-stops it after the user's
/// configured grace period, and stops it immediately on resume.
class MainScreen extends ConsumerStatefulWidget {
  const MainScreen({super.key});

  @override
  ConsumerState<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends ConsumerState<MainScreen> with WidgetsBindingObserver {
  late final PageController _pageController = PageController();
  int _index = 0;
  Timer? _keepAliveStopTimer;

  static const _tabs = [
    DashboardTab(),
    ExecutionTab(),
    PositionsTab(),
    ActivityTab(),
    SettingsTab(),
  ];

  static const _titles = ['Dashboard', 'Execution', 'Positions', 'Activity', 'Settings'];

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
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _startKeepAliveIfConfigured();
    } else if (state == AppLifecycleState.resumed) {
      _keepAliveStopTimer?.cancel();
      _keepAliveStopTimer = null;
      ref.read(backgroundKeepAliveServiceProvider).stop();
    }
  }

  Future<void> _startKeepAliveIfConfigured() async {
    final minutes = ref.read(settingsProvider).valueOrNull?.backgroundKeepAliveMinutes ?? 0;
    if (minutes <= 0) return;

    // Only worth keeping alive if there's an actual connection to protect.
    final status = ref.read(dashboardProvider).connectionStatus;
    if (status == WebSocketConnectionStatus.disconnected) return;

    final keepAliveService = ref.read(backgroundKeepAliveServiceProvider);
    final granted = await keepAliveService.ensureNotificationPermission();
    if (!granted || !mounted) return;

    await keepAliveService.start(
      notificationText: 'Staying connected for up to $minutes minute${minutes == 1 ? '' : 's'}...',
    );
    if (!mounted) return;

    _keepAliveStopTimer?.cancel();
    _keepAliveStopTimer = Timer(Duration(minutes: minutes), keepAliveService.stop);
  }

  void _onTabTapped(int index) {
    setState(() => _index = index);
    _syncSelectedTabProvider(index);
    _pageController.animateToPage(index, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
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
    final state = ref.watch(dashboardProvider);
    final notifier = ref.read(dashboardProvider.notifier);
    final haltStatus = ref.watch(emergencyHaltStatusProvider);

    // A descendant (the Settings tab's cross-link tiles) asking to be taken
    // to another tab. jumpToPage rather than animateToPage: the user has
    // already left Settings behind by tapping the link, and sliding through
    // the intervening tabs on the way there is noise.
    ref.listen(selectedTabProvider, (previous, next) {
      if (next == _index) return;
      setState(() => _index = next);
      if (_pageController.hasClients) _pageController.jumpToPage(next);
    });

    ref.listen(dashboardProvider.select((s) => s.lastOrderFeedback), (previous, feedback) {
      if (feedback == null) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(feedback.message),
            backgroundColor: feedback.success ? Colors.green : Theme.of(context).colorScheme.error,
          ),
        );
      notifier.dismissOrderFeedback();
    });

    return Scaffold(
      appBar: AppBar(
        title: Text(_titles[_index]),
        actions: [
          // Phase RISK: PANIC: CLOSE ALL POSITIONS -- always visible and
          // always tappable (deliberately not gated on `haltStatus`/
          // connectionStatus checks the way other trading actions are;
          // see ChartTradingController.panicCloseAll's doc comment).
          IconButton(
            icon: const Icon(Icons.dangerous),
            tooltip: 'PANIC: Close All Positions',
            onPressed: () => ref.read(chartTradingControllerProvider).panicCloseAll(),
          ),
          AccountSelector(
            accounts: state.sortedAccountEntries,
            selectedAccountId: state.selectedAccountId,
            onSelected: notifier.selectAccount,
          ),
        ],
        bottom: haltStatus == null
            ? null
            : PreferredSize(
                // Taller than the text-only banner used to need: it now
                // carries the Reset button that unlatches the EA's
                // kill-switch.
                preferredSize: const Size.fromHeight(56),
                child: SafetyLockoutBanner(
                  status: haltStatus,
                  liveEquity: state.equity,
                  onReset: notifier.resetSafetyLockout,
                ),
              ),
      ),
      body: PageView(
        controller: _pageController,
        onPageChanged: (index) {
          setState(() => _index = index);
          _syncSelectedTabProvider(index);
        },
        children: _tabs,
      ),
      bottomNavigationBar: BottomNavigationBar(
        type: BottomNavigationBarType.fixed,
        currentIndex: _index,
        onTap: _onTabTapped,
        items: const [
          BottomNavigationBarItem(icon: Icon(Icons.dashboard_outlined), label: 'Dashboard'),
          BottomNavigationBarItem(icon: Icon(Icons.bolt_outlined), label: 'Execution'),
          BottomNavigationBarItem(icon: Icon(Icons.list_alt_outlined), label: 'Positions'),
          BottomNavigationBarItem(icon: Icon(Icons.history_outlined), label: 'Activity'),
          BottomNavigationBarItem(icon: Icon(Icons.settings_outlined), label: 'Settings'),
        ],
      ),
    );
  }
}
