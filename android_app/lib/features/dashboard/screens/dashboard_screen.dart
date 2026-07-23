import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/background/background_keepalive_providers.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/settings/settings_providers.dart';
import '../../onboarding/screens/setup_screen.dart';
import '../providers/dashboard_providers.dart';
import '../widgets/broker_profile_badge.dart';
import '../widgets/connection_status_badge.dart';
import '../widgets/emergency_actions_panel.dart';
import '../widgets/live_metrics_panel.dart';
import '../widgets/mode_toggle.dart';
import '../widgets/recent_activity_panel.dart';
import '../widgets/risk_preset_selector.dart';
import '../widgets/tranche_breakdown_preview.dart';
import 'place_order_screen.dart';

class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key});

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

/// Also observes app lifecycle to run the background connection keep-alive
/// (core/background/): starts a foreground service when backgrounded (if
/// configured and currently connected), auto-stops it after the user's
/// configured grace period, and stops it immediately on resume.
class _DashboardScreenState extends ConsumerState<DashboardScreen> with WidgetsBindingObserver {
  Timer? _keepAliveStopTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _keepAliveStopTimer?.cancel();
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
        title: const Text('MetaTraderX'),
        actions: [
          ConnectionStatusBadge(status: state.connectionStatus, lastError: state.lastConnectionError),
          IconButton(
            icon: const Icon(Icons.settings),
            tooltip: 'Bridge settings',
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const SetupScreen(isReconfigure: true)),
              );
            },
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: state.connectionStatus == WebSocketConnectionStatus.connected
            ? () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const PlaceOrderScreen()),
                )
            : null,
        icon: const Icon(Icons.add),
        label: const Text('New Order'),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            LiveMetricsPanel(
              balance: state.balance,
              equity: state.equity,
              spread: state.spread,
              currency: state.currency,
            ),
            const SizedBox(height: 24),
            _SectionCard(
              title: 'Mode',
              child: ModeToggle(mode: state.mode, onChanged: notifier.setMode),
            ),
            const SizedBox(height: 16),
            _SectionCard(
              title: 'Account Profile',
              child: BrokerProfileBadge(
                detected: state.detectedBrokerProfile,
                rawLabel: state.brokerCompanyRaw,
              ),
            ),
            const SizedBox(height: 16),
            _SectionCard(
              title: 'Risk Preset',
              child: RiskPresetSelector(
                selectedPercent: state.riskPresetPercent,
                onChanged: notifier.setRiskPreset,
              ),
            ),
            const SizedBox(height: 16),
            const TrancheBreakdownPreview(),
            const SizedBox(height: 16),
            _SectionCard(
              title: 'Global Basket Breakeven',
              child: _GlobalBreakevenSection(
                enabled: state.globalBreakevenEnabled,
                locked: state.basketStatus?.breakevenLocked ?? false,
                totalFloatingPnl: state.basketStatus?.totalFloatingPnl,
                onChanged: state.connectionStatus == WebSocketConnectionStatus.connected
                    ? notifier.setGlobalBreakeven
                    : null,
              ),
            ),
            const SizedBox(height: 16),
            _SectionCard(
              title: 'Emergency Actions & Basket Control',
              child: EmergencyActionsPanel(
                connected: state.connectionStatus == WebSocketConnectionStatus.connected,
                basketTargetEnabled: state.basketTargetEnabled,
                basketTargetMoney: state.basketTargetMoney,
                basketEquityTrailEnabled: state.basketEquityTrailEnabled,
                basketEquityTrailMoney: state.basketEquityTrailMoney,
                timeExitEnabled: state.timeExitEnabled,
                timeExitMaxMinutes: state.timeExitMaxMinutes,
                onCancelPendings: notifier.cancelPendings,
                onCloseAll: notifier.closeAllPositions,
                onNukeAll: notifier.nukeAll,
                onScaleOut: notifier.scaleOut,
                onSetBasketTarget: (enabled, targetMoney) =>
                    notifier.setBasketTarget(enabled: enabled, targetMoney: targetMoney),
                onSetBasketEquityTrail: (enabled, trailMoney) =>
                    notifier.setBasketEquityTrail(enabled: enabled, trailMoney: trailMoney),
                onSetTimeExitRule: (enabled, maxMinutesOpen) =>
                    notifier.setTimeExitRule(enabled: enabled, maxMinutesOpen: maxMinutesOpen),
              ),
            ),
            const SizedBox(height: 16),
            _SectionCard(
              title: 'Recent Activity',
              child: RecentActivityPanel(
                updates: state.recentTradeUpdates,
                basketStatus: state.basketStatus,
                onCloseRunner: state.connectionStatus == WebSocketConnectionStatus.connected
                    ? notifier.closeRunner
                    : null,
              ),
            ),
            const SizedBox(height: 80),
          ],
        ),
      ),
    );
  }
}

class _GlobalBreakevenSection extends StatelessWidget {
  const _GlobalBreakevenSection({
    required this.enabled,
    required this.locked,
    required this.totalFloatingPnl,
    required this.onChanged,
  });

  final bool enabled;
  final bool locked;
  final double? totalFloatingPnl;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Lock winning legs at basket breakeven'),
          subtitle: Text(
            enabled && locked ? 'Armed and locked' : (enabled ? 'Armed, watching threshold' : 'Off'),
          ),
          value: enabled,
          onChanged: onChanged,
        ),
        if (totalFloatingPnl != null)
          Text(
            'Total basket floating P/L: ${totalFloatingPnl!.toStringAsFixed(2)}',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
          ),
      ],
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            child,
          ],
        ),
      ),
    );
  }
}
