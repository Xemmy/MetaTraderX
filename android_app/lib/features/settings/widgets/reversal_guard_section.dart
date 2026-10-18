import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/basket_status.dart';
import '../../../core/models/ea_config.dart';
import '../../../core/models/execute_order.dart';
import '../../../core/models/set_ea_config.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/format_money.dart';
import '../../../widgets/status_pill.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/widgets/feature_info_icon.dart';

/// One line describing a live Close on Reversal group, e.g.
/// "XAUUSD BUY · 3 pos · net $42.10 · peak $60.00 · closes at ≤ $36.00".
/// Shared by this card and the position group card's status line.
String reversalGroupSummary(ReversalGroupStatus group, String? currency) {
  final side = group.side == OrderSide.buy ? 'BUY' : 'SELL';
  final head = '${group.symbol} $side · ${group.count} pos · net ${formatMoney(group.netMoney, currency)}';
  if (!group.armed) return '$head · not armed yet';
  return '$head · peak ${formatMoney(group.peakMoney, currency)} · closes at ≤ ${formatMoney(group.closeAtMoney, currency)}';
}

/// Settings -> EA Tuning -> Close on Reversal (mt5_ea/ReversalGuard.mqh),
/// written through SET_EA_CONFIG's `reversalGuard` group.
///
/// Same honesty rules as [ManualTpGuardSection]: values are only ever what
/// the EA last reported, edits sit in a local draft until Apply is
/// confirmed, and a write settles only on the EA_CONFIG that echoes its
/// requestId. Unlike the TP guard, enabling writes nothing -- it only starts
/// watching -- but it is a feature that CLOSES trades on its own, so Apply
/// still says exactly when it will.
class ReversalGuardSection extends ConsumerStatefulWidget {
  const ReversalGuardSection({super.key});

  @override
  ConsumerState<ReversalGuardSection> createState() => _ReversalGuardSectionState();
}

class _ReversalGuardSectionState extends ConsumerState<ReversalGuardSection> {
  bool? _draftEnabled;
  double? _draftArm;
  double? _draftGiveback;
  double? _draftLock;
  bool? _draftCandle;
  ReversalTimeframe? _draftTimeframe;
  double? _draftMinBody;
  String? _pendingRequestId;
  Timer? _pendingTimeout;
  bool _timedOut = false;

  static const _waitForWrite = Duration(seconds: 10);

  int get _draftCount => [
        _draftEnabled,
        _draftArm,
        _draftGiveback,
        _draftLock,
        _draftCandle,
        _draftTimeframe,
        _draftMinBody,
      ].where((v) => v != null).length;

  bool get _hasDraft => _draftCount > 0;

  void _clearDraft() {
    _draftEnabled = null;
    _draftArm = null;
    _draftGiveback = null;
    _draftLock = null;
    _draftCandle = null;
    _draftTimeframe = null;
    _draftMinBody = null;
  }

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
    final effective = config?.reversalGuardEffective;
    final seed = config?.reversalGuardSeed;
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline);
    final currency = state.currency;

    if (_pendingRequestId != null && config?.requestId == _pendingRequestId) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _pendingTimeout?.cancel();
        setState(() {
          _pendingRequestId = null;
          _timedOut = false;
          _clearDraft();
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
                  ? 'Not connected — the EA reports Close on Reversal once the bridge is up.'
                  : 'This EA build has no Close on Reversal. Update mt5_ea/ (4.23 or later), recompile '
                      'and re-attach it to use it.',
              style: muted,
            ),
          ),
        ],
      );
    }

    final readOnly = !connected || config.reversalGuardSettable.isEmpty;
    final fieldsEnabled = !readOnly && _pendingRequestId == null;
    bool settable(String key) => fieldsEnabled && config.isReversalGuardSettable(key);

    final shownEnabled = _draftEnabled ?? effective.enabled;
    final shownArm = _draftArm ?? effective.armMoney;
    final shownGiveback = _draftGiveback ?? effective.givebackPercent;
    final shownLock = _draftLock ?? effective.lockMoney;
    final shownCandle = _draftCandle ?? effective.candleSignal;
    final shownTimeframe = _draftTimeframe ?? effective.timeframe;
    final shownMinBody = _draftMinBody ?? effective.minBodyPoints;
    final groups = state.basketStatus?.reversalGroups ?? const <ReversalGroupStatus>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: Text('Close on Reversal', style: theme.textTheme.titleSmall)),
            const FeatureInfoIcon(
              title: 'Close on Reversal',
              explanation:
                  'Takes profit when a winning trade starts to turn, instead of letting it ride back '
                  'to breakeven or the stop.\n\n'
                  'All trades on one pair and direction are judged together. Once their combined '
                  'profit (after swap and commission) reaches the arming amount, the EA remembers the '
                  'highest profit reached and closes them all when either:\n'
                  '• the profit falls back by the give-back percentage from that peak (checked on '
                  'every price tick), or\n'
                  '• a closed candle on the chosen small timeframe breaks against the trade (for a buy: '
                  'it closes below the previous candle\'s low).\n\n'
                  'It never closes below the minimum profit you keep, and never at a loss. If price '
                  'jumps straight through that level, the trade is left to its own stop loss.\n\n'
                  'It covers the trades basket commands cover (see Basket command scope). Rescue Hedge '
                  'and kill-switch hedge trades are never closed by it. It never opens a trade and '
                  'never moves a stop.',
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          !connected
              ? 'Not connected — showing what the EA last reported.'
              : config.reversalGuardSettable.isEmpty
                  ? 'This EA build reports the guard but does not accept changes.'
                  : 'Closes a pair + direction in profit when price turns. Read from the EA; saved there '
                      'and kept across restarts.',
          style: muted,
        ),
        SwitchListTile(
          key: const ValueKey('reversal-enabled'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Close winners on reversal'),
          subtitle: Text(
            _draftEnabled != null
                ? 'Changed — not applied yet'
                : seed != null && seed.enabled != effective.enabled
                    ? 'Overridden (MT5 Inputs: ${seed.enabled ? 'on' : 'off'})'
                    : 'Per pair and direction · never at a loss',
          ),
          value: shownEnabled,
          onChanged: settable('enabled')
              ? (value) => setState(() => _draftEnabled = value == effective.enabled ? null : value)
              : null,
        ),
        _ValueTile(
          tileKey: const ValueKey('reversal-arm'),
          title: 'Arm at profit',
          subtitle: '${formatMoney(shownArm, currency)} net for the pair + direction',
          changed: _draftArm != null,
          onEdit: settable('armMoney')
              ? () => _editNumber(
                    title: 'Arm at profit',
                    help: 'Combined net profit, in account currency, at which the guard starts protecting '
                        'the trades.',
                    current: shownArm,
                    bound: config.reversalGuardBounds['armMoney'],
                    fallbackMin: 0.01,
                    fallbackMax: 1000000,
                    onSet: (v) => _draftArm = v == effective.armMoney ? null : v,
                  )
              : null,
        ),
        _ValueTile(
          tileKey: const ValueKey('reversal-giveback'),
          title: 'Give back',
          subtitle: '${_trim(shownGiveback)}% of the peak profit, then close',
          changed: _draftGiveback != null,
          onEdit: settable('givebackPercent')
              ? () => _editNumber(
                    title: 'Give back',
                    help: 'How much of the best profit reached may be given back before everything closes. '
                        'Smaller reacts sooner but exits more often on noise.',
                    current: shownGiveback,
                    suffix: '%',
                    bound: config.reversalGuardBounds['givebackPercent'],
                    fallbackMin: 5,
                    fallbackMax: 95,
                    onSet: (v) => _draftGiveback = v == effective.givebackPercent ? null : v,
                  )
              : null,
        ),
        _ValueTile(
          tileKey: const ValueKey('reversal-lock'),
          title: 'Minimum profit kept',
          subtitle: shownLock > 0
              ? 'Never closes below ${formatMoney(shownLock, currency)}'
              : 'Never closes at a loss',
          changed: _draftLock != null,
          onEdit: settable('lockMoney')
              ? () => _editNumber(
                    title: 'Minimum profit kept',
                    help: 'The guard never closes for less than this. Must be below the arming amount.',
                    current: shownLock,
                    bound: config.reversalGuardBounds['lockMoney'],
                    fallbackMin: 0,
                    fallbackMax: shownArm,
                    exclusiveMax: shownArm,
                    onSet: (v) => _draftLock = v == effective.lockMoney ? null : v,
                  )
              : null,
        ),
        SwitchListTile(
          key: const ValueKey('reversal-candle'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Also close on a reversal candle'),
          subtitle: Text(_draftCandle != null ? 'Changed — not applied yet' : 'A closed candle breaking the previous one'),
          value: shownCandle,
          onChanged: settable('candleSignal')
              ? (value) => setState(() => _draftCandle = value == effective.candleSignal ? null : value)
              : null,
        ),
        if (shownCandle) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: SegmentedButton<ReversalTimeframe>(
              key: const ValueKey('reversal-timeframe'),
              segments: [
                for (final tf in ReversalTimeframe.values) ButtonSegment(value: tf, label: Text(tf.wireValue)),
              ],
              selected: {shownTimeframe},
              onSelectionChanged: settable('timeframe')
                  ? (selection) => setState(() {
                        final tf = selection.first;
                        _draftTimeframe = tf == effective.timeframe ? null : tf;
                      })
                  : null,
            ),
          ),
          _ValueTile(
            tileKey: const ValueKey('reversal-min-body'),
            title: 'Minimum candle body',
            subtitle: shownMinBody > 0 ? '${_trim(shownMinBody)} points' : 'Any size',
            changed: _draftMinBody != null,
            onEdit: settable('minBodyPoints')
                ? () => _editNumber(
                      title: 'Minimum candle body',
                      help: 'Ignore reversal candles whose body is smaller than this, in points. 0 = any.',
                      current: shownMinBody,
                      suffix: 'pts',
                      bound: config.reversalGuardBounds['minBodyPoints'],
                      fallbackMin: 0,
                      fallbackMax: 100000,
                      onSet: (v) => _draftMinBody = v == effective.minBodyPoints ? null : v,
                    )
                : null,
          ),
        ],
        if (effective.enabled && groups.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text('Watching now', style: theme.textTheme.labelLarge),
          for (final group in groups) _GroupRow(group: group, currency: currency),
        ],
        for (final note in config.notes)
          if (note.startsWith('reversalGuard.'))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.info_outline, size: 14),
                  const SizedBox(width: 6),
                  Expanded(child: Text(note, style: theme.textTheme.bodySmall)),
                ],
              ),
            ),
        if (_pendingRequestId != null) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _timedOut ? 'The EA has not confirmed. The values above are the last it reported.' : 'Applying…',
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ],
        if (_hasDraft && _pendingRequestId == null) ...[
          const Divider(height: 20),
          Row(
            children: [
              Expanded(
                child: Text(
                  '$_draftCount change${_draftCount == 1 ? '' : 's'} pending',
                  style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              TextButton(onPressed: () => setState(_clearDraft), child: const Text('Discard')),
              const SizedBox(width: 4),
              FilledButton(
                key: const ValueKey('reversal-apply'),
                onPressed: () => _confirmApply(effective, currency),
                child: const Text('Apply'),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Future<void> _editNumber({
    required String title,
    required String help,
    required double current,
    required EaConfigBound? bound,
    required double fallbackMin,
    required double fallbackMax,
    required void Function(double value) onSet,
    double? exclusiveMax,
    String? suffix,
  }) async {
    final min = bound?.min ?? fallbackMin;
    final max = bound?.max ?? fallbackMax;
    final controller = TextEditingController(text: _trim(current));
    final result = await showDialog<double>(
      context: context,
      builder: (dialogContext) {
        String? error;
        return StatefulBuilder(
          builder: (builderContext, setDialogState) => AlertDialog(
            title: Text(title),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(help, style: Theme.of(builderContext).textTheme.bodySmall),
                const SizedBox(height: 12),
                TextField(
                  key: const ValueKey('reversal-value-field'),
                  controller: controller,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: 'Value',
                    suffixText: suffix,
                    helperText: exclusiveMax != null
                        ? 'Allowed: ${_trim(min)} up to (not including) ${_trim(exclusiveMax)}'
                        : 'Allowed: ${_trim(min)} – ${_trim(max)}',
                    errorText: error,
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: const Text('Cancel')),
              FilledButton(
                onPressed: () {
                  final parsed = double.tryParse(controller.text.trim().replaceAll(',', '.'));
                  if (parsed == null) {
                    setDialogState(() => error = 'Enter a number');
                    return;
                  }
                  if (parsed < min || parsed > max || (exclusiveMax != null && parsed >= exclusiveMax)) {
                    setDialogState(() => error = exclusiveMax != null
                        ? 'Must be at least ${_trim(min)} and below ${_trim(exclusiveMax)}'
                        : 'Must be between ${_trim(min)} and ${_trim(max)}');
                    return;
                  }
                  Navigator.of(dialogContext).pop(parsed);
                },
                child: const Text('Set'),
              ),
            ],
          ),
        );
      },
    );
    // Not disposed here: the dialog's exit animation still reads it after
    // the pop resolves (same as ManualTpGuardSection's editor).
    if (result == null || !mounted) return;
    setState(() => onSet(result));
  }

  Future<void> _confirmApply(EaReversalGuardConfigValues effective, String? currency) async {
    final turningOff = _draftEnabled == false;
    final willBeOn = _draftEnabled ?? effective.enabled;
    final arm = _draftArm ?? effective.armMoney;
    final give = _draftGiveback ?? effective.givebackPercent;
    final lock = _draftLock ?? effective.lockMoney;
    final candle = _draftCandle ?? effective.candleSignal;
    final tf = _draftTimeframe ?? effective.timeframe;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(turningOff ? 'Turn off Close on Reversal?' : 'Apply Close on Reversal?'),
        content: Text(
          turningOff
              ? 'Trades are no longer closed on a reversal. The peaks the EA remembered are forgotten.'
              : willBeOn
                  ? 'The EA will CLOSE all trades on a pair and direction, without asking, once they '
                      'have made ${formatMoney(arm, currency)} together and then give back ${_trim(give)}% '
                      'of their best profit'
                      '${candle ? ', or a ${tf.wireValue} candle breaks against them' : ''}.\n\n'
                      'It never closes them for less than ${formatMoney(lock, currency)} profit, and '
                      'never at a loss.'
                  : 'The new settings are saved on the EA and used when you turn it on.',
          style: Theme.of(dialogContext).textTheme.bodySmall,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(
            key: const ValueKey('reversal-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(turningOff ? 'Turn off' : 'Apply'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final requestId = 'rvg-${DateTime.now().microsecondsSinceEpoch}';
    final payload = SetEaConfigPayload.reversalGuard(
      requestId: requestId,
      enabled: _draftEnabled,
      armMoney: _draftArm,
      givebackPercent: _draftGiveback,
      lockMoney: _draftLock,
      candleSignal: _draftCandle,
      timeframe: _draftTimeframe,
      minBodyPoints: _draftMinBody,
    );
    if (payload.isEmpty) return;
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

String _trim(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);

class _ValueTile extends StatelessWidget {
  const _ValueTile({
    required this.tileKey,
    required this.title,
    required this.subtitle,
    required this.changed,
    required this.onEdit,
  });

  final Key tileKey;
  final String title;
  final String subtitle;
  final bool changed;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      key: tileKey,
      contentPadding: EdgeInsets.zero,
      title: Text(title),
      subtitle: Text(changed ? '$subtitle · not applied yet' : subtitle),
      trailing: IconButton(tooltip: 'Edit $title', icon: const Icon(Icons.edit_outlined), onPressed: onEdit),
    );
  }
}

class _GroupRow extends StatelessWidget {
  const _GroupRow({required this.group, required this.currency});

  final ReversalGroupStatus group;
  final String? currency;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final pill = switch (group.state) {
      ReversalGroupState.watching => StatusPill(label: 'Watching', accent: tokens.textSecondary),
      ReversalGroupState.armed => StatusPill(label: 'Armed', accent: tokens.positive),
      ReversalGroupState.closing => StatusPill(label: 'Closing', accent: tokens.brand),
      ReversalGroupState.belowFloor => StatusPill(label: 'Below floor', accent: tokens.negative),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(child: Text(reversalGroupSummary(group, currency), style: Theme.of(context).textTheme.bodySmall)),
          const SizedBox(width: 8),
          pill,
        ],
      ),
    );
  }
}
