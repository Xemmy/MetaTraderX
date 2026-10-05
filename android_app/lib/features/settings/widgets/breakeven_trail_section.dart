import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/ea_config.dart';
import '../../../core/models/set_ea_config.dart';
import '../../../core/models/set_global_breakeven_trail.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/theme/theme_context.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/widgets/breakeven_trail_copy.dart';
import '../../dashboard/widgets/feature_info_icon.dart';

/// Settings -> EA Tuning -> Trail Past Breakeven: the trailing stop layered on
/// top of Global Basket Breakeven (BridgeEA.mq5's GlobalBreakevenManager),
/// written through SET_EA_CONFIG's `globalBreakevenTrail` group.
///
/// Every setting of the trail lives here: on/off, step, distance and All/Half.
/// The Dashboard's Automation card keeps a quick on/off and All/Half
/// (SET_GLOBAL_BREAKEVEN_TRAIL); both write the same EA state, and the EA
/// persists after either, so a restart brings back whichever came last.
///
/// Same honesty rules as [ManualTpGuardSection]: values are only ever what the
/// EA last reported, edits sit in a local draft until Apply is confirmed, and
/// a write settles only on the EA_CONFIG that echoes its requestId.
class BreakevenTrailSection extends ConsumerStatefulWidget {
  const BreakevenTrailSection({super.key});

  @override
  ConsumerState<BreakevenTrailSection> createState() => _BreakevenTrailSectionState();
}

/// The staged edits that still differ from what the EA runs.
typedef _TrailDraft = ({bool? enabled, double? step, double? distance, BreakevenTrailCoverage? coverage});

class _BreakevenTrailSectionState extends ConsumerState<BreakevenTrailSection> {
  bool? _draftEnabled;
  double? _draftStep;
  double? _draftDistance;
  BreakevenTrailCoverage? _draftCoverage;
  String? _pendingRequestId;
  Timer? _pendingTimeout;
  bool _timedOut = false;

  static const _waitForWrite = Duration(seconds: 10);

  /// The draft, minus anything that already matches [effective]. A staged
  /// edit can turn into a no-op without anyone touching this card: the
  /// Dashboard's quick toggle writes the same EA state, and the EA_CONFIG it
  /// answers with lands here. Counting or sending such an edit would report a
  /// change that is not one.
  _TrailDraft _liveDraft(EaGlobalBreakevenTrailConfigValues effective) => (
    enabled: _draftEnabled == effective.enabled ? null : _draftEnabled,
    step: _draftStep == effective.stepPips ? null : _draftStep,
    distance: _draftDistance == effective.distancePips ? null : _draftDistance,
    coverage: _draftCoverage == effective.coverage ? null : _draftCoverage,
  );

  static int _countOf(_TrailDraft draft) =>
      (draft.enabled != null ? 1 : 0) +
      (draft.step != null ? 1 : 0) +
      (draft.distance != null ? 1 : 0) +
      (draft.coverage != null ? 1 : 0);

  void _clearDraft() {
    _draftEnabled = null;
    _draftStep = null;
    _draftDistance = null;
    _draftCoverage = null;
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
    final effective = config?.globalBreakevenTrailEffective;
    final seed = config?.globalBreakevenTrailSeed;
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline);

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

    // Always shown, so the card is findable (and searchable) even before the
    // EA has reported anything.
    final header = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: Text('Trail Past Breakeven', style: theme.textTheme.titleSmall)),
        const FeatureInfoIcon(
          title: 'Trail Past Breakeven',
          explanation: kBreakevenTrailExplanation,
          example: kBreakevenTrailExample,
        ),
      ],
    );

    if (config == null || effective == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          header,
          const SizedBox(height: 4),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(connected ? Icons.hourglass_empty : Icons.cloud_off, size: 16),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  !connected
                      ? 'Not connected — the EA reports Trail Past Breakeven once the bridge is up.'
                      : 'This EA build cannot keep trail settings. Update mt5_ea/ (3.90 or later), recompile '
                            'and re-attach it to set the step and distance here. The Dashboard switch still works.',
                  style: muted,
                ),
              ),
            ],
          ),
        ],
      );
    }

    final readOnly = !connected || config.globalBreakevenTrailSettable.isEmpty;
    final fieldsEnabled = !readOnly && _pendingRequestId == null;
    final draft = _liveDraft(effective);
    final draftCount = _countOf(draft);
    final shownEnabled = draft.enabled ?? effective.enabled;
    final shownStep = draft.step ?? effective.stepPips;
    final shownDistance = draft.distance ?? effective.distancePips;
    final shownCoverage = draft.coverage ?? effective.coverage;
    final stepBound = config.globalBreakevenTrailBounds['stepPips'];
    final distanceBound = config.globalBreakevenTrailBounds['distancePips'];
    // The base lock's state only arrives on BASKET_STATUS, which the EA stops
    // sending while nothing is open and the bridge does not replay on
    // connect. Without one, say what the dependency is rather than claim a
    // state -- the snapshot's default would read "off" either way.
    final baseLockOn = state.basketStatus == null ? null : state.globalBreakevenEnabled;
    final stepStatus = _statusSuffix(
      drafted: draft.step != null,
      seedText: seed != null && seed.stepPips != effective.stepPips ? '${trimPips(seed.stepPips)} pips' : null,
    );
    final distanceStatus = _statusSuffix(
      drafted: draft.distance != null,
      seedText: seed != null && seed.distancePips != effective.distancePips
          ? '${trimPips(seed.distancePips)} pips'
          : null,
    );
    final coverageStatus = _statusSuffix(
      drafted: draft.coverage != null,
      seedText: seed != null && seed.coverage != effective.coverage
          ? (seed.coverage == BreakevenTrailCoverage.half ? 'Half' : 'All legs')
          : null,
    );
    final coverageLine = shownCoverage == BreakevenTrailCoverage.half
        ? 'Only the oldest half of each pair\'s locked buys and sells trail; the newer ones stay at breakeven.'
        : 'Every locked leg trails.';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        header,
        const SizedBox(height: 4),
        Text(
          !connected
              ? 'Not connected — showing what the EA last reported.'
              : config.globalBreakevenTrailSettable.isEmpty
              ? 'This EA build reports the trail but does not accept changes.'
              : 'Keeps tightening each locked leg\'s stop as price runs further. Read from the EA; saved '
                    'there and kept across restarts.',
          style: muted,
        ),
        const SizedBox(height: 8),
        _BaseLockLine(enabled: baseLockOn, locked: state.basketStatus?.breakevenLocked ?? false),
        SwitchListTile(
          key: const ValueKey('be-trail-enabled'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Trail past breakeven'),
          subtitle: Text(
            draft.enabled != null
                ? 'Changed — not applied yet'
                : seed != null && seed.enabled != effective.enabled
                ? 'Overridden (MT5 Inputs: ${seed.enabled ? 'on' : 'off'})'
                : 'Also on the Dashboard\'s Automation card',
          ),
          value: shownEnabled,
          onChanged: fieldsEnabled && config.isGlobalBreakevenTrailSettable('enabled')
              ? (value) => setState(() => _draftEnabled = value == effective.enabled ? null : value)
              : null,
        ),
        ListTile(
          key: const ValueKey('be-trail-step'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Step'),
          subtitle: Text('Moves a stop again once it can gain ${trimPips(shownStep)} pips$stepStatus'),
          trailing: IconButton(
            tooltip: 'Edit step',
            icon: const Icon(Icons.edit_outlined),
            onPressed: fieldsEnabled && config.isGlobalBreakevenTrailSettable('stepPips')
                ? () => _editPips(
                    title: 'Step',
                    helper:
                        'How far price has to run before the trail moves a stop again. Bigger steps mean '
                        'fewer, larger stop moves, which a broker or liquidity provider reads as calmer.',
                    fieldKey: 'be-trail-step-field',
                    min: stepBound?.min ?? 0.1,
                    max: stepBound?.max ?? 1000,
                    liveValue: effective.stepPips,
                    current: shownStep,
                    onResult: (value) => _draftStep = value,
                  )
                : null,
          ),
        ),
        ListTile(
          key: const ValueKey('be-trail-distance'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Distance behind price'),
          subtitle: Text('${describeTrailDistance(shownDistance)}$distanceStatus'),
          trailing: IconButton(
            tooltip: 'Edit distance',
            icon: const Icon(Icons.edit_outlined),
            onPressed: fieldsEnabled && config.isGlobalBreakevenTrailSettable('distancePips')
                ? () => _editPips(
                    title: 'Distance behind price',
                    helper:
                        'Extra room between the price and the trailed stop, on top of spread, commission '
                        'and swap. 0 keeps the stop right behind price. A bigger distance rides out pullbacks '
                        'but gives back more when the trade reverses. It never loosens a stop that already moved.\n\n'
                        'Pips as the EA counts them: 10 points on 3- and 5-digit prices (0.0001 on EURUSD), '
                        '1 point otherwise (0.01 on a 2-digit gold price).',
                    fieldKey: 'be-trail-distance-field',
                    min: distanceBound?.min ?? 0,
                    max: distanceBound?.max ?? 10000,
                    liveValue: effective.distancePips,
                    current: shownDistance,
                    onResult: (value) => _draftDistance = value,
                  )
                : null,
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: SegmentedButton<BreakevenTrailCoverage>(
            key: const ValueKey('be-trail-coverage'),
            segments: const [
              ButtonSegment(value: BreakevenTrailCoverage.all, label: Text('All legs')),
              ButtonSegment(value: BreakevenTrailCoverage.half, label: Text('Half')),
            ],
            selected: {shownCoverage},
            onSelectionChanged: fieldsEnabled && config.isGlobalBreakevenTrailSettable('coverage')
                ? (selection) => setState(() {
                    final coverage = selection.first;
                    _draftCoverage = coverage == effective.coverage ? null : coverage;
                  })
                : null,
          ),
        ),
        Text('$coverageLine$coverageStatus', style: muted),
        for (final note in config.notes)
          if (note.startsWith('globalBreakevenTrail.'))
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
        if (draftCount > 0 && _pendingRequestId == null) ...[
          const Divider(height: 20),
          Row(
            children: [
              Expanded(
                child: Text(
                  '$draftCount change${draftCount == 1 ? '' : 's'} pending',
                  style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              TextButton(onPressed: () => setState(_clearDraft), child: const Text('Discard')),
              const SizedBox(width: 4),
              FilledButton(
                key: const ValueKey('be-trail-apply'),
                onPressed: () => _confirmApply(effective, baseLockOn: baseLockOn),
                child: const Text('Apply'),
              ),
            ],
          ),
        ],
      ],
    );
  }

  /// " · not applied yet" while a field is drafted, otherwise " · MT5 Inputs:
  /// X" when the EA runs an override -- the same two facts the switch's
  /// subtitle states, for the rows that have a value line of their own.
  static String _statusSuffix({required bool drafted, required String? seedText}) {
    if (drafted) return ' · not applied yet';
    if (seedText != null) return ' · MT5 Inputs: $seedText';
    return '';
  }

  Future<void> _editPips({
    required String title,
    required String helper,
    required String fieldKey,
    required double min,
    required double max,
    required double liveValue,
    required double current,
    required void Function(double? value) onResult,
  }) async {
    final controller = TextEditingController(text: trimPips(current));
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
                Text(helper, style: Theme.of(builderContext).textTheme.bodySmall),
                const SizedBox(height: 12),
                TextField(
                  key: ValueKey(fieldKey),
                  controller: controller,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: 'Value',
                    suffixText: 'pips',
                    helperText: 'Allowed: ${trimPips(min)} – ${trimPips(max)}',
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
                  if (parsed < min || parsed > max) {
                    setDialogState(() => error = 'Must be between ${trimPips(min)} and ${trimPips(max)}');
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
    if (result == null || !mounted) return;
    // Setting a value back to what the EA already runs is not a change.
    setState(() => onResult(result == liveValue ? null : result));
  }

  /// [baseLockOn] is null when there is no BASKET_STATUS to say -- see build.
  Future<void> _confirmApply(EaGlobalBreakevenTrailConfigValues effective, {required bool? baseLockOn}) async {
    final draft = _liveDraft(effective);
    if (_countOf(draft) == 0) return;
    final turningOff = draft.enabled == false;
    final willBeOn = draft.enabled ?? effective.enabled;
    final step = draft.step ?? effective.stepPips;
    final distance = draft.distance ?? effective.distancePips;
    final coverage = draft.coverage ?? effective.coverage;

    final legs = coverage == BreakevenTrailCoverage.half
        ? 'the oldest half of each pair\'s locked legs trail'
        : 'every locked leg trails';
    final baseLockNote = switch (baseLockOn) {
      true => '',
      false => '\n\nGlobal Basket Breakeven is off, so nothing trails until you turn it on on the Dashboard.',
      null => '\n\nIt only acts while Global Basket Breakeven is on (the Dashboard\'s Automation card).',
    };
    final String message;
    if (turningOff) {
      message =
          'Stops the trail already moved stay where they are -- nothing is loosened. Locked legs just stop '
          'being tightened.';
    } else if (willBeOn) {
      message =
          'From the EA\'s next check, $legs ${describeTrailDistance(distance).toLowerCase()}, moving in '
          '${trimPips(step)}-pip steps.\n\n'
          'It never loosens a stop: a bigger distance or step only waits longer before the next move.'
          '$baseLockNote';
    } else {
      message = 'The trail stays off. These settings are used when you turn it on, here or on the Dashboard.';
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(turningOff ? 'Turn off Trail Past Breakeven?' : 'Apply trail settings?'),
        content: Text(
          '$message\n\nSaved on the EA and kept after a restart.',
          style: Theme.of(dialogContext).textTheme.bodySmall,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(
            key: const ValueKey('be-trail-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(turningOff ? 'Turn off' : 'Apply'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final requestId = 'bet-${DateTime.now().microsecondsSinceEpoch}';
    final payload = SetEaConfigPayload.globalBreakevenTrail(
      requestId: requestId,
      enabled: draft.enabled,
      stepPips: draft.step,
      distancePips: draft.distance,
      coverage: draft.coverage,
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

/// The base lock this trail extends. Its switch is on the Dashboard
/// (SET_GLOBAL_BREAKEVEN) and is NOT saved across EA restarts, so a trail that
/// is on here can still be doing nothing -- this line says so instead of
/// leaving an armed-looking card unexplained.
///
/// [enabled] is null when the app has no reading of it (no BASKET_STATUS yet):
/// the line then states the dependency instead of claiming a state.
class _BaseLockLine extends StatelessWidget {
  const _BaseLockLine({required this.enabled, required this.locked});

  final bool? enabled;
  final bool locked;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final off = enabled == false;
    // Advisory, not dangerous: the brand amber, same as Grid Breakeven's
    // "arms nothing" note, rather than the coral reserved for loss.
    final color = off ? context.tokens.brand : theme.colorScheme.outline;
    const resets =
        'That switch is on the Dashboard\'s Automation card and starts from MT5\'s Inputs again '
        'whenever the EA restarts.';
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(off ? Icons.warning_amber_rounded : Icons.link, size: 16, color: color),
        const SizedBox(width: 6),
        Expanded(
          child: Text(switch (enabled) {
            true =>
              'Global Basket Breakeven is on (${locked ? 'locked' : 'armed'}), so the trail acts on legs '
                  'it has locked. $resets',
            false => 'Global Basket Breakeven is off, so the trail does nothing yet. $resets',
            null => 'Works only while Global Basket Breakeven is on. $resets',
          }, style: theme.textTheme.bodySmall?.copyWith(color: color)),
        ),
      ],
    );
  }
}

/// A pip count without trailing zeros: 5, 2.5, 0.1.
String trimPips(double value) {
  var text = value.toStringAsFixed(2);
  text = text.replaceFirst(RegExp(r'0+$'), '');
  return text.endsWith('.') ? text.substring(0, text.length - 1) : text;
}

/// How far behind price the trailed stop sits, in words. 0 is named rather
/// than shown as "0 pips", which would read as "the stop sits ON the price".
String describeTrailDistance(double distancePips) => distancePips <= 0
    ? 'Right behind price (spread and fees only)'
    : '${trimPips(distancePips)} pips behind price, plus spread and fees';
