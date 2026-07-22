import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../onboarding/screens/setup_screen.dart';
import '../providers/dashboard_providers.dart';
import '../widgets/broker_profile_badge.dart';
import '../widgets/connection_status_badge.dart';
import '../widgets/live_metrics_panel.dart';
import '../widgets/mode_toggle.dart';
import '../widgets/risk_preset_selector.dart';
import '../widgets/tranche_breakdown_preview.dart';

class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(dashboardProvider);
    final notifier = ref.read(dashboardProvider.notifier);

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
          ],
        ),
      ),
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
