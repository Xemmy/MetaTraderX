import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/background/background_keepalive_providers.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/settings/settings_providers.dart';
import '../../activity/screens/activity_tab.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/screens/dashboard_tab.dart';
import '../../execution/screens/execution_tab.dart';
import '../../positions/screens/positions_tab.dart';
import '../../settings/screens/settings_tab.dart';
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
    _pageController.animateToPage(index, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(dashboardProvider);
    final notifier = ref.read(dashboardProvider.notifier);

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
          AccountSelector(
            accounts: state.sortedAccountEntries,
            selectedAccountId: state.selectedAccountId,
            onSelected: notifier.selectAccount,
          ),
        ],
      ),
      body: PageView(
        controller: _pageController,
        onPageChanged: (index) => setState(() => _index = index),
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
