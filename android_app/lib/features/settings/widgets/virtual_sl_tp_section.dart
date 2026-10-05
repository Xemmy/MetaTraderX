import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/set_ea_config.dart';
import '../../../core/network/connection_status.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/widgets/feature_info_icon.dart';

/// Settings -> EA Tuning -> Virtual SL/TP: keeps the stop loss and take profit
/// of hand-opened and app-placed positions inside the EA instead of at the
/// broker (mt5_ea/VirtualSlTp.mqh), written through SET_EA_CONFIG's
/// `virtualSlTp` group.
///
/// Same honesty rules as [ManualTpGuardSection]: the value shown is only ever
/// what the EA last reported, an edit sits in a local draft until Apply is
/// confirmed, and a write settles only on the EA_CONFIG that echoes its
/// requestId. Enabling is the risky direction (no broker-side stop), so its
/// confirmation says exactly what is given up; disabling says that levels
/// already held stay enforced.
class VirtualSlTpSection extends ConsumerStatefulWidget {
  const VirtualSlTpSection({super.key});

  @override
  ConsumerState<VirtualSlTpSection> createState() => _VirtualSlTpSectionState();
}

class _VirtualSlTpSectionState extends ConsumerState<VirtualSlTpSection> {
  bool? _draftEnabled;
  String? _pendingRequestId;
  Timer? _pendingTimeout;
  bool _timedOut = false;

  static const _waitForWrite = Duration(seconds: 10);

  @override
  void dispose() {
    _pendingTimeout?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(dashboardProvider);
    final connected = state.connectionStatus == WebSocketConnectionStatus.connected;
    final config = state.eaConfig;
    final effective = config?.virtualSlTpEffective;
    final seed = config?.virtualSlTpSeed;
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline);

    if (_pendingRequestId != null && config?.requestId == _pendingRequestId) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _pendingTimeout?.cancel();
        setState(() {
          _pendingRequestId = null;
          _timedOut = false;
          _draftEnabled = null;
        });
      });
    }

    if (config == null || effective == null) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(connected ? Icons.hourglass_empty : Icons.cloud_off, size: 16),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              !connected
                  ? 'Not connected — the EA reports Virtual SL/TP once the bridge is up.'
                  : 'This EA build has no Virtual SL/TP. Update mt5_ea/ (3.92 or later), recompile '
                      'and re-attach it to keep stops off the chart.',
              style: muted,
            ),
          ),
        ],
      );
    }

    final readOnly = !connected || config.virtualSlTpSettable.isEmpty;
    final fieldsEnabled = !readOnly && _pendingRequestId == null;
    final shownEnabled = _draftEnabled ?? effective.enabled;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: Text('Virtual SL/TP', style: theme.textTheme.titleSmall)),
            const FeatureInfoIcon(
              title: 'Virtual SL/TP',
              explanation:
                  'Keeps the stop loss and take profit of your hand-opened trades and of orders placed '
                  'from this app inside the EA instead of sending them to the broker.\n\n'
                  'Nothing is drawn on the MetaTrader chart, and trailing, breakeven and the manual '
                  'guards stop sending a modify request to the broker every time a level moves. The '
                  'EA watches the price itself and closes the trade when a level is reached. You see '
                  'and edit the levels here.\n\n'
                  'The catch: with no stop at the broker, a trade has NO stop while the MetaTrader '
                  'terminal or the VPS is down, and a virtual stop closes at the market price, so a '
                  'gap can fill worse than a resting stop would.\n\n'
                  'Grid, Rescue Hedge and kill-switch positions keep their normal broker-side stops. '
                  'Turning this off never removes a level that is already held.',
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          !connected
              ? 'Not connected — showing what the EA last reported.'
              : config.virtualSlTpSettable.isEmpty
                  ? 'This EA build reports the setting but does not accept changes.'
                  : 'Keep SL/TP off the chart and out of the broker. Read from the EA; saved there '
                      'and kept across restarts.',
          style: muted,
        ),
        SwitchListTile(
          key: const ValueKey('virtual-sltp-enabled'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Hold SL/TP inside the EA'),
          subtitle: Text(
            _draftEnabled != null
                ? 'Changed — not applied yet'
                : seed != null && seed.enabled != effective.enabled
                    ? 'Overridden (MT5 Inputs: ${seed.enabled ? 'on' : 'off'})'
                    : 'Applies to new trades · levels already held stay enforced',
          ),
          value: shownEnabled,
          onChanged: fieldsEnabled && config.isVirtualSlTpSettable('enabled')
              ? (value) => setState(() => _draftEnabled = value == effective.enabled ? null : value)
              : null,
        ),
        if (_pendingRequestId != null) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _timedOut ? 'The EA has not confirmed. The value above is the last it reported.' : 'Applying…',
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ],
        if (_draftEnabled != null && _pendingRequestId == null) ...[
          const Divider(height: 20),
          Row(
            children: [
              Expanded(
                child: Text(
                  '1 change pending',
                  style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              TextButton(onPressed: () => setState(() => _draftEnabled = null), child: const Text('Discard')),
              const SizedBox(width: 4),
              FilledButton(
                key: const ValueKey('virtual-sltp-apply'),
                onPressed: _confirmApply,
                child: const Text('Apply'),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Future<void> _confirmApply() async {
    final turningOn = _draftEnabled == true;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final textTheme = Theme.of(dialogContext).textTheme;
        return AlertDialog(
          title: Text(turningOn ? 'Hold SL/TP inside the EA?' : 'Stop holding new SL/TP inside the EA?'),
          content: SingleChildScrollView(
            child: Text(
              turningOn
                  ? 'From now on, new hand-opened and app-placed trades get NO stop or take profit at '
                      'the broker. The EA holds them and closes the trade when price reaches a level.\n\n'
                      '• While the MetaTrader terminal or the VPS is down, those trades have no stop '
                      'at all.\n'
                      '• A virtual stop closes at the market price, so a gap can fill worse than a '
                      'broker stop would.\n'
                      '• Trades that already carry a broker SL/TP keep it until you edit a level on them.'
                  : 'New trades will get their SL/TP at the broker again.\n\n'
                      'Levels the EA already holds are NOT moved to the broker and stay enforced by the '
                      'EA until those trades close.',
              style: textTheme.bodySmall,
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
            FilledButton(
              key: const ValueKey('virtual-sltp-confirm'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(turningOn ? 'Turn on' : 'Turn off'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;

    final draft = _draftEnabled;
    if (draft == null) return;
    final requestId = 'vsl-${DateTime.now().microsecondsSinceEpoch}';
    final payload = SetEaConfigPayload.virtualSlTp(requestId: requestId, enabled: draft);
    final sent = ref.read(dashboardProvider.notifier).setEaConfig(payload);
    if (!sent) return;

    setState(() {
      _pendingRequestId = requestId;
      _timedOut = false;
    });
    _pendingTimeout?.cancel();
    _pendingTimeout = Timer(_waitForWrite, () {
      if (mounted) setState(() => _timedOut = true);
    });
  }
}
