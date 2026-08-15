import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/ea_config.dart';
import '../../../core/models/set_ea_config.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/ea_config_clamps.dart';
import '../../../widgets/status_pill.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/widgets/feature_info_icon.dart';

/// The Settings tab's EA Tuning section: the EA's Rescue Hedge parameters,
/// read from and written to the live EA.
///
/// This is the only REMOTE section on a screen of otherwise local settings,
/// and it has to be honest about that. Everything else here is a local
/// preference that takes effect the instant it is tapped; these values live
/// in another process on another machine, may be clamped on arrival, and may
/// not arrive at all. So:
///
///  - values are only ever what the EA last reported, never what we asked for
///  - edits collect in a local draft and go nowhere until Apply is confirmed
///  - a write settles only when an EA_CONFIG comes back carrying its
///    requestId. Nothing is applied optimistically -- showing a value the EA
///    clamped, refused, or never received is worse than showing the old one.
class EaTuningSection extends ConsumerStatefulWidget {
  const EaTuningSection({super.key});

  @override
  ConsumerState<EaTuningSection> createState() => _EaTuningSectionState();
}

class _EaTuningSectionState extends ConsumerState<EaTuningSection> {
  /// Edited-but-unsent values, keyed by wire name.
  final Map<String, double> _draft = {};

  /// The staged edit for `defaultDeleverage`, separate from [_draft] because
  /// it is a bool and [_draft] is strictly numeric. Null means no change is
  /// staged -- the same meaning an absent key in [_draft] carries.
  bool? _deleverageDraft;

  /// The requestId of the write we are waiting on, or null when idle.
  String? _pendingRequestId;
  Timer? _pendingTimeout;
  bool _timedOut = false;

  /// Set once we have been connected long enough that an EA which was going
  /// to report its config would have done so.
  bool _configTimedOut = false;
  Timer? _configTimer;

  static const _waitForConfig = Duration(seconds: 15);
  static const _waitForWrite = Duration(seconds: 10);

  @override
  void dispose() {
    _pendingTimeout?.cancel();
    _configTimer?.cancel();
    super.dispose();
  }

  void _startConfigTimerIfNeeded(bool connected, bool haveConfig) {
    if (!connected || haveConfig) {
      _configTimer?.cancel();
      _configTimer = null;
      if (_configTimedOut) {
        // Reset so a later disconnect/reconnect gets a fresh grace period
        // rather than staying stuck on "older build".
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() => _configTimedOut = false);
        });
      }
      return;
    }
    _configTimer ??= Timer(_waitForConfig, () {
      if (mounted) setState(() => _configTimedOut = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(dashboardProvider);
    final connected = state.connectionStatus == WebSocketConnectionStatus.connected;
    final config = state.eaConfig;

    _startConfigTimerIfNeeded(connected, config != null);

    // A confirmation for the write we are waiting on settles it. Matching on
    // requestId matters: the EA also broadcasts EA_CONFIG unprompted on its
    // connect handshake, and settling on that would clear a pending write
    // that never actually landed.
    if (_pendingRequestId != null && config?.requestId == _pendingRequestId) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          _pendingRequestId = null;
          _timedOut = false;
          _draft.clear();
          _deleverageDraft = null;
        });
      });
    }

    if (config == null) {
      return _StatusNote(
        icon: connected ? Icons.hourglass_empty : Icons.cloud_off,
        message: !connected
            ? 'Not connected — the EA reports its tuning once the bridge is up.'
            : _configTimedOut
                ? 'This EA build does not report its configuration. Update mt5_ea/, recompile and '
                    're-attach it to tune from here. Until then these values live in MT5\'s Inputs '
                    'dialog only.'
                : 'Waiting for the EA to report its configuration…',
      );
    }

    final readOnly = !connected || config.settable.isEmpty;
    final fieldsEnabled = !readOnly && _pendingRequestId == null;
    final rows = <Widget>[];
    for (final field in kEaTuningFields) {
      if (!config.isSettable(field.key) && config.settable.isNotEmpty) continue;
      rows.add(_TuningRow(
        field: field,
        config: config,
        draftValue: _draft[field.key],
        enabled: fieldsEnabled,
        onEdit: () => _editField(field, config),
      ));
    }
    // defaultDeleverage is a switch, not a numeric row -- see
    // set_ea_config.dart's fromDraft -- so it isn't in kEaTuningFields and is
    // built separately, gated on settable the same way every row above is.
    final showDeleverageRow = config.isSettable('defaultDeleverage') || config.settable.isEmpty;
    if (showDeleverageRow) {
      rows.add(_TuningSwitchRow(
        config: config,
        draftValue: _deleverageDraft,
        enabled: fieldsEnabled,
        onChanged: (value) => _toggleDeleverage(value, config),
      ));
    }
    final draftCount = _draft.length + (_deleverageDraft != null ? 1 : 0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Preamble(config: config, connected: connected),
        const SizedBox(height: 4),
        ...rows,
        if (config.notes.isNotEmpty) ...[
          const SizedBox(height: 8),
          for (final note in config.notes)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.info_outline, size: 14),
                const SizedBox(width: 6),
                Expanded(child: Text(note, style: Theme.of(context).textTheme.bodySmall)),
              ],
            ),
        ],
        if (_pendingRequestId != null) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _timedOut
                      ? 'The EA has not confirmed. The values above are the last it reported.'
                      : 'Applying…',
                  style: Theme.of(context).textTheme.bodySmall,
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
                  style: Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              TextButton(
                onPressed: () => setState(() {
                  _draft.clear();
                  _deleverageDraft = null;
                }),
                child: const Text('Discard'),
              ),
              const SizedBox(width: 4),
              FilledButton(
                onPressed: () => _confirmApply(config),
                child: const Text('Apply'),
              ),
            ],
          ),
        ],
        if (_anyOverridden(config) && _draft.isEmpty && _pendingRequestId == null) ...[
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              icon: const Icon(Icons.restore, size: 16),
              label: const Text('Revert to the EA\'s own defaults'),
              onPressed: readOnly ? null : () => _revert(config),
            ),
          ),
        ],
      ],
    );
  }

  bool _anyOverridden(EaConfigPayload config) =>
      kEaTuningFields.any((f) => config.isSettable(f.key) && config.isOverridden(f.key));

  /// The bound to validate against: the EA's own if it sent one, otherwise
  /// the mirrored fallback. Preferring the EA's means a newer EA with
  /// different limits is respected without an app update.
  ({double min, double max}) _boundsFor(EaTuningField field, EaConfigPayload config) {
    final fromEa = config.bounds[field.key];
    if (fromEa != null) return (min: fromEa.min, max: fromEa.max);
    return (min: field.min, max: field.max);
  }

  Future<void> _editField(EaTuningField field, EaConfigPayload config) async {
    final bounds = _boundsFor(field, config);
    final current = _draft[field.key] ?? config.effective.valueFor(field.key) ?? 0;
    final controller = TextEditingController(text: formatEaTuningValue(field.key, current));

    final result = await showDialog<double>(
      context: context,
      builder: (dialogContext) {
        String? error;
        return StatefulBuilder(
          builder: (builderContext, setDialogState) => AlertDialog(
            title: Text(field.label),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (field.helper != null) ...[
                  Text(field.helper!, style: Theme.of(builderContext).textTheme.bodySmall),
                  const SizedBox(height: 12),
                ],
                TextField(
                  controller: controller,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: 'Value',
                    helperText: 'Allowed: ${formatEaTuningValue(field.key, bounds.min)}'
                        ' – ${formatEaTuningValue(field.key, bounds.max)}',
                    errorText: error,
                  ),
                ),
                const SizedBox(height: 10),
                _ScopeChip(scope: field.scope, activeRescues: config.activeRescues),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () {
                  final parsed = double.tryParse(controller.text.trim());
                  if (parsed == null) {
                    setDialogState(() => error = 'Enter a number');
                    return;
                  }
                  if (parsed < bounds.min || parsed > bounds.max) {
                    setDialogState(() => error =
                        'Must be between ${formatEaTuningValue(field.key, bounds.min)} and '
                        '${formatEaTuningValue(field.key, bounds.max)}');
                    return;
                  }
                  Navigator.of(dialogContext).pop(field.isInteger ? parsed.roundToDouble() : parsed);
                },
                child: const Text('Set'),
              ),
            ],
          ),
        );
      },
    );

    if (result == null) return;
    final live = config.effective.valueFor(field.key);
    setState(() {
      // Setting a value back to what the EA already runs is not a change.
      if (live != null && result == live) {
        _draft.remove(field.key);
      } else {
        _draft[field.key] = result;
      }
    });
  }

  /// A switch flips in place, unlike a numeric row's dialog -- there is
  /// nothing to validate or type. Mirrors [_editField]'s own rule at the end:
  /// setting a value back to what the EA already runs is not a change.
  void _toggleDeleverage(bool value, EaConfigPayload config) {
    setState(() {
      if (value == config.effective.defaultDeleverage) {
        _deleverageDraft = null;
      } else {
        _deleverageDraft = value;
      }
    });
  }

  Future<void> _confirmApply(EaConfigPayload config) async {
    final changes = _draft.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final touchesRunning = changes.any((e) {
      final field = eaTuningFieldFor(e.key);
      if (field == null) return false;
      if (field.scope == EaTuningScope.live) return true;
      // Downward-only: it reaches running rescues only when lowered.
      final live = config.effective.valueFor(e.key);
      return field.scope == EaTuningScope.liveDownwardOnly && live != null && e.value < live;
    });

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        return AlertDialog(
          title: const Text('Apply EA tuning?'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final entry in changes)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text.rich(
                      TextSpan(children: [
                        TextSpan(
                          text: '${eaTuningFieldFor(entry.key)?.label ?? entry.key}\n',
                          style: theme.textTheme.bodySmall,
                        ),
                        TextSpan(
                          text: formatEaTuningValue(
                            entry.key,
                            config.effective.valueFor(entry.key) ?? 0,
                          ),
                        ),
                        const TextSpan(text: '  →  '),
                        TextSpan(
                          text: formatEaTuningValue(entry.key, entry.value),
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ]),
                    ),
                  ),
                if (_deleverageDraft != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text.rich(
                      TextSpan(children: [
                        TextSpan(
                          text: 'Deleverage new rescues by default\n',
                          style: theme.textTheme.bodySmall,
                        ),
                        TextSpan(text: config.effective.defaultDeleverage ? 'ON' : 'OFF'),
                        const TextSpan(text: '  →  '),
                        TextSpan(
                          text: _deleverageDraft! ? 'ON' : 'OFF',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ]),
                    ),
                  ),
                const Divider(height: 20),
                Text(
                  config.activeRescues == 0
                      ? 'No rescues are running, so this applies to every rescue from now on.'
                      : touchesRunning
                          ? 'Applies to rescues armed from now on. Some of these also tighten the '
                              '${config.activeRescues} rescue(s) running now — a live change can only '
                              'ever refuse a further hedge, never close a position.'
                          : 'Applies to rescues armed from now on. The ${config.activeRescues} '
                              'rescue(s) running now keep the settings they were armed with.',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
                Text(
                  'Lasts until the EA restarts or is recompiled — then MT5\'s Inputs dialog takes '
                  'over again. To make a change permanent, edit the input there.',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Apply')),
          ],
        );
      },
    );
    if (confirmed != true) return;

    final requestId = 'cfg-${DateTime.now().microsecondsSinceEpoch}';
    final payload = SetEaConfigPayload.fromDraft(
      Map<String, double>.from(_draft),
      requestId: requestId,
      settable: config.settable,
      deleverageDraft: _deleverageDraft,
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
      // Deliberately keeps the draft: the trader's intent is still valid and
      // the EA may simply be unreachable. Clearing it would lose their edit
      // and imply the change landed.
      if (mounted) setState(() => _timedOut = true);
    });
  }

  Future<void> _revert(EaConfigPayload config) async {
    final draft = <String, double>{};
    for (final field in kEaTuningFields) {
      if (!config.isSettable(field.key) || !config.isOverridden(field.key)) continue;
      final seed = config.seed.valueFor(field.key);
      if (seed != null) draft[field.key] = seed;
    }
    if (draft.isEmpty) return;
    setState(() => _draft.addAll(draft));
    await _confirmApply(config);
  }
}

class _Preamble extends StatelessWidget {
  const _Preamble({required this.config, required this.connected});

  final EaConfigPayload config;
  final bool connected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Text(
            !connected
                ? 'Not connected — showing the values the EA last reported.'
                : config.settable.isEmpty
                    ? 'This EA build reports its tuning but does not accept changes. Update and '
                        'recompile mt5_ea/ to edit from here.'
                    : 'Read from the EA. Changes last until it restarts, then MT5\'s Inputs dialog '
                        'takes over again.',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
          ),
        ),
        const SizedBox(width: 6),
        const FeatureInfoIcon(
          title: 'EA Tuning',
          explanation:
              'These are the Rescue Hedge settings inside the EA itself, not app preferences. '
              'Before this existed, changing one meant opening MetaEditor, editing an input, '
              'recompiling and re-attaching the EA.\n\n'
              'MQL5 will not let a running program change its own inputs, so the EA seeds a '
              'working copy from each input when it starts and uses that. A change here rewrites '
              'the working copy — MT5\'s Inputs dialog still shows the original, and restarting '
              'or recompiling the EA goes back to it. That is deliberate: an override that '
              'survived a restart while being invisible in the terminal would eventually have '
              'someone reading one number and running another.\n\n'
              'A change applies to rescues armed AFTER it. Rescues already running keep what they '
              'were armed with, with one exception: limits that can only ever REFUSE something — '
              'the concurrency and hedge ceilings, and lowering the cycle budget — take effect at '
              'once, because refusing a future hedge cannot hurt a position that is already open. '
              'Nothing here can close a position.',
          example: 'Abort at -50 -> -25, with 2 rescues running:\n'
              '  those 2 keep aborting at -50\n'
              '  the next rescue you arm aborts at -25\n'
              'Restart the EA -> both go back to the Inputs value.',
        ),
      ],
    );
  }
}

class _TuningRow extends StatelessWidget {
  const _TuningRow({
    required this.field,
    required this.config,
    required this.draftValue,
    required this.enabled,
    required this.onEdit,
  });

  final EaTuningField field;
  final EaConfigPayload config;
  final double? draftValue;
  final bool enabled;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final live = config.effective.valueFor(field.key) ?? 0;
    final overridden = config.isOverridden(field.key);
    final pending = draftValue != null;

    return InkWell(
      onTap: enabled ? onEdit : null,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(field.label, style: theme.textTheme.bodyLarge),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      _ScopeChip(scope: field.scope, activeRescues: config.activeRescues, dense: true),
                      if (overridden) ...[
                        const SizedBox(width: 6),
                        Text(
                          'default ${formatEaTuningValue(field.key, config.seed.valueFor(field.key) ?? 0)}',
                          style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.outline),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            if (pending)
              Text.rich(
                TextSpan(children: [
                  TextSpan(
                    text: formatEaTuningValue(field.key, live),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      decoration: TextDecoration.lineThrough,
                      color: theme.colorScheme.outline,
                    ),
                  ),
                  const TextSpan(text: '  '),
                  TextSpan(
                    text: formatEaTuningValue(field.key, draftValue!),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ]),
              )
            else
              Text(
                formatEaTuningValue(field.key, live),
                style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
            if (enabled) const Icon(Icons.chevron_right, size: 18),
          ],
        ),
      ),
    );
  }
}

/// The boolean sibling of [_TuningRow], for `defaultDeleverage`. A switch
/// flips in place rather than opening a dialog -- there is nothing to type
/// or bound-check, unlike every other row here.
class _TuningSwitchRow extends StatelessWidget {
  const _TuningSwitchRow({
    required this.config,
    required this.draftValue,
    required this.enabled,
    required this.onChanged,
  });

  final EaConfigPayload config;
  final bool? draftValue;
  final bool enabled;
  final void Function(bool value) onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final live = config.effective.defaultDeleverage;
    final overridden = live != config.seed.defaultDeleverage;
    final pending = draftValue != null;
    final shown = draftValue ?? live;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Deleverage new rescues by default', style: theme.textTheme.bodyLarge),
                const SizedBox(height: 2),
                Row(
                  children: [
                    _ScopeChip(
                      scope: EaTuningScope.nextArmOnly,
                      activeRescues: config.activeRescues,
                      dense: true,
                    ),
                    if (overridden) ...[
                      const SizedBox(width: 6),
                      Text(
                        'default ${config.seed.defaultDeleverage ? 'ON' : 'OFF'}',
                        style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.outline),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          if (pending)
            Text.rich(
              TextSpan(children: [
                TextSpan(
                  text: live ? 'ON' : 'OFF',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    decoration: TextDecoration.lineThrough,
                    color: theme.colorScheme.outline,
                  ),
                ),
                const TextSpan(text: '  '),
                TextSpan(
                  text: draftValue! ? 'ON' : 'OFF',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: theme.colorScheme.primary,
                  ),
                ),
              ]),
            ),
          Switch(value: shown, onChanged: enabled ? onChanged : null),
        ],
      ),
    );
  }
}

/// Says whether a change reaches rescues that are already running. The
/// distinction is the visible half of the EA's "refuse, never close" rule,
/// and guessing it wrong costs money -- so it is on every row, not buried in
/// a help sheet.
class _ScopeChip extends StatelessWidget {
  const _ScopeChip({required this.scope, required this.activeRescues, this.dense = false});

  final EaTuningScope scope;
  final int activeRescues;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final (label, color) = switch (scope) {
      EaTuningScope.live => ('applies now', tokens.positive),
      EaTuningScope.liveDownwardOnly => ('now, if lowered', tokens.positive),
      EaTuningScope.nextArmOnly => ('next rescue only', theme.colorScheme.outline),
    };
    final text = dense || activeRescues == 0 ? label : '$label · $activeRescues running';
    return Container(
      padding: EdgeInsets.symmetric(horizontal: dense ? 6 : 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: theme.textTheme.labelSmall?.copyWith(color: color, fontWeight: FontWeight.w600),
      ),
    );
  }
}

class _StatusNote extends StatelessWidget {
  const _StatusNote({required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: theme.colorScheme.outline),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
            ),
          ),
        ],
      ),
    );
  }
}

/// The Settings tab's Kill Switch subsection: the account-level equity
/// kill-switch (BridgeEA.mq5's CheckEquityKillSwitch), read from and written
/// to the live EA exactly like [EaTuningSection] above -- same "nothing is
/// applied optimistically" stance, same requestId-settled write.
///
/// Simpler than the rescue tuning above in one respect: both fields here
/// apply LIVE to the next trip. Neither is itself an action (opening or
/// closing anything), so there is no arm-time snapshot distinction to show
/// the trader -- unlike every rescue field, which is either "applies now" or
/// "next rescue only".
class KillSwitchTuningSection extends ConsumerStatefulWidget {
  const KillSwitchTuningSection({super.key});

  @override
  ConsumerState<KillSwitchTuningSection> createState() => _KillSwitchTuningSectionState();
}

class _KillSwitchTuningSectionState extends ConsumerState<KillSwitchTuningSection> {
  double? _draftMaxDrawdownPercent;
  bool? _draftPreferHedgeOnTrip;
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
    final effective = config?.killSwitchEffective;
    final seed = config?.killSwitchSeed;

    // Settles a pending write the same way EaTuningSection does: only on the
    // matching requestId, never on the EA's unprompted connect broadcast.
    if (_pendingRequestId != null && config?.requestId == _pendingRequestId) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          _pendingRequestId = null;
          _timedOut = false;
          _draftMaxDrawdownPercent = null;
          _draftPreferHedgeOnTrip = null;
        });
      });
    }

    if (config == null || effective == null) {
      return _StatusNote(
        icon: connected ? Icons.hourglass_empty : Icons.cloud_off,
        message: !connected
            ? 'Not connected — the EA reports the kill-switch state once the bridge is up.'
            : 'This EA build does not report the kill-switch state. Update mt5_ea/, recompile and '
                're-attach it to tune from here. Until then this lives in MT5\'s Inputs dialog only.',
      );
    }

    final readOnly = !connected || config.killSwitchSettable.isEmpty;
    final fieldsEnabled = !readOnly && _pendingRequestId == null;
    final percentSettable = config.isKillSwitchSettable('maxDrawdownPercent');
    final hedgeSettable = config.isKillSwitchSettable('preferHedgeOnTrip');
    final bound = config.killSwitchBounds['maxDrawdownPercent'];
    final minPercent = bound?.min ?? 1;
    final maxPercent = bound?.max ?? 25;
    final overriddenPercent = seed != null && seed.maxDrawdownPercent != effective.maxDrawdownPercent;
    final overriddenHedge = seed != null && seed.preferHedgeOnTrip != effective.preferHedgeOnTrip;
    final draftCount =
        (_draftMaxDrawdownPercent != null ? 1 : 0) + (_draftPreferHedgeOnTrip != null ? 1 : 0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                !connected
                    ? 'Not connected — showing the values the EA last reported.'
                    : config.killSwitchSettable.isEmpty
                        ? 'This EA build reports the kill-switch state but does not accept changes. '
                            'Update and recompile mt5_ea/ to edit from here.'
                        : 'Read from the EA. Both changes apply the instant the EA confirms them, to '
                            'the NEXT time the kill-switch trips.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.outline,
                    ),
              ),
            ),
            const SizedBox(width: 6),
            const FeatureInfoIcon(
              title: 'Kill Switch',
              explanation:
                  'The account-level equity kill-switch: the instant equity falls this many percent '
                  'below its session peak, every pending order is cancelled and every owned position '
                  'is either hedged or closed, trading is locked out, and the app\'s Safety Lockout '
                  'banner fires. This is the hard floor everything else in the app is sized against.\n\n'
                  '"Hedge instead of closing" only changes HOW a trip protects an open position, never '
                  'whether it fires: with it on, a HEDGING-mode account opens an opposite-side position '
                  'instead of closing, freezing the combined P&L roughly where it already was rather '
                  'than crystallizing the loss at the worst possible instant. A hedge does not reduce '
                  'the loss — see the Rescue Hedge explainer for why — and it still requires manual '
                  'follow-up afterward. On a NETTING/EXCHANGE account, or if the hedge attempt itself '
                  'fails (no margin, a rejected stop), the EA falls back to closing exactly as before.\n\n'
                  'Lasts until the EA restarts or is recompiled — then MT5\'s Inputs dialog takes over '
                  'again.',
            ),
          ],
        ),
        const SizedBox(height: 4),
        _KillSwitchPercentRow(
          effective: effective.maxDrawdownPercent,
          seed: seed?.maxDrawdownPercent,
          overridden: overriddenPercent,
          draftValue: _draftMaxDrawdownPercent,
          enabled: fieldsEnabled && percentSettable,
          minPercent: minPercent,
          maxPercent: maxPercent,
          onEdit: () => _editPercent(minPercent, maxPercent, effective.maxDrawdownPercent),
        ),
        _KillSwitchHedgeSwitchRow(
          effective: effective.preferHedgeOnTrip,
          seed: seed?.preferHedgeOnTrip,
          overridden: overriddenHedge,
          draftValue: _draftPreferHedgeOnTrip,
          enabled: fieldsEnabled && hedgeSettable,
          onChanged: _toggleHedge,
        ),
        if (config.notes.isNotEmpty) ...[
          const SizedBox(height: 8),
          for (final note in config.notes)
            if (note.startsWith('killSwitch.'))
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.info_outline, size: 14),
                  const SizedBox(width: 6),
                  Expanded(child: Text(note, style: Theme.of(context).textTheme.bodySmall)),
                ],
              ),
        ],
        if (_pendingRequestId != null) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _timedOut
                      ? 'The EA has not confirmed. The values above are the last it reported.'
                      : 'Applying…',
                  style: Theme.of(context).textTheme.bodySmall,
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
                  style: Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              TextButton(
                onPressed: () => setState(() {
                  _draftMaxDrawdownPercent = null;
                  _draftPreferHedgeOnTrip = null;
                }),
                child: const Text('Discard'),
              ),
              const SizedBox(width: 4),
              FilledButton(
                onPressed: _confirmApply,
                child: const Text('Apply'),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Future<void> _editPercent(double minPercent, double maxPercent, double liveValue) async {
    final current = _draftMaxDrawdownPercent ?? liveValue;
    final controller = TextEditingController(text: current.toStringAsFixed(1));

    final result = await showDialog<double>(
      context: context,
      builder: (dialogContext) {
        String? error;
        return StatefulBuilder(
          builder: (builderContext, setDialogState) => AlertDialog(
            title: const Text('Max Account Drawdown %'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'How far equity may fall below its session peak before the kill-switch trips.',
                  style: Theme.of(builderContext).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: 'Value',
                    suffixText: '%',
                    helperText: 'Allowed: ${minPercent.toStringAsFixed(0)}'
                        ' – ${maxPercent.toStringAsFixed(0)}',
                    errorText: error,
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () {
                  final parsed = double.tryParse(controller.text.trim());
                  if (parsed == null) {
                    setDialogState(() => error = 'Enter a number');
                    return;
                  }
                  if (parsed < minPercent || parsed > maxPercent) {
                    setDialogState(() => error =
                        'Must be between ${minPercent.toStringAsFixed(0)} and ${maxPercent.toStringAsFixed(0)}');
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

    if (result == null) return;
    setState(() {
      _draftMaxDrawdownPercent = result == liveValue ? null : result;
    });
  }

  void _toggleHedge(bool value, bool liveValue) {
    setState(() {
      _draftPreferHedgeOnTrip = value == liveValue ? null : value;
    });
  }

  Future<void> _confirmApply() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Apply kill-switch settings?'),
        content: Text(
          'Applies to the NEXT time the kill-switch trips. Lasts until the EA restarts or is '
          'recompiled, then MT5\'s Inputs dialog takes over again.',
          style: Theme.of(dialogContext).textTheme.bodySmall,
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Apply')),
        ],
      ),
    );
    if (confirmed != true) return;

    final requestId = 'ks-${DateTime.now().microsecondsSinceEpoch}';
    final payload = SetEaConfigPayload.killSwitch(
      requestId: requestId,
      maxDrawdownPercent: _draftMaxDrawdownPercent,
      preferHedgeOnTrip: _draftPreferHedgeOnTrip,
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

class _KillSwitchPercentRow extends StatelessWidget {
  const _KillSwitchPercentRow({
    required this.effective,
    required this.seed,
    required this.overridden,
    required this.draftValue,
    required this.enabled,
    required this.minPercent,
    required this.maxPercent,
    required this.onEdit,
  });

  final double effective;
  final double? seed;
  final bool overridden;
  final double? draftValue;
  final bool enabled;
  final double minPercent;
  final double maxPercent;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pending = draftValue != null;

    return InkWell(
      onTap: enabled ? onEdit : null,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Max Account Drawdown %', style: theme.textTheme.bodyLarge),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      _KillSwitchScopeChip(),
                      if (overridden && seed != null) ...[
                        const SizedBox(width: 6),
                        Text(
                          'default ${seed!.toStringAsFixed(0)}%',
                          style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.outline),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            if (pending)
              Text.rich(
                TextSpan(children: [
                  TextSpan(
                    text: '${effective.toStringAsFixed(1)}%',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      decoration: TextDecoration.lineThrough,
                      color: theme.colorScheme.outline,
                    ),
                  ),
                  const TextSpan(text: '  '),
                  TextSpan(
                    text: '${draftValue!.toStringAsFixed(1)}%',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ]),
              )
            else
              Text(
                '${effective.toStringAsFixed(1)}%',
                style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
            if (enabled) const Icon(Icons.chevron_right, size: 18),
          ],
        ),
      ),
    );
  }
}

class _KillSwitchHedgeSwitchRow extends StatelessWidget {
  const _KillSwitchHedgeSwitchRow({
    required this.effective,
    required this.seed,
    required this.overridden,
    required this.draftValue,
    required this.enabled,
    required this.onChanged,
  });

  final bool effective;
  final bool? seed;
  final bool overridden;
  final bool? draftValue;
  final bool enabled;
  final void Function(bool value, bool liveValue) onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pending = draftValue != null;
    final shown = draftValue ?? effective;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Hedge instead of closing on trip', style: theme.textTheme.bodyLarge),
                const SizedBox(height: 2),
                Row(
                  children: [
                    _KillSwitchScopeChip(),
                    if (overridden && seed != null) ...[
                      const SizedBox(width: 6),
                      Text(
                        'default ${seed! ? 'ON' : 'OFF'}',
                        style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.outline),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          if (pending)
            Text.rich(
              TextSpan(children: [
                TextSpan(
                  text: effective ? 'ON' : 'OFF',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    decoration: TextDecoration.lineThrough,
                    color: theme.colorScheme.outline,
                  ),
                ),
                const TextSpan(text: '  '),
                TextSpan(
                  text: draftValue! ? 'ON' : 'OFF',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: theme.colorScheme.primary,
                  ),
                ),
              ]),
            ),
          Switch(value: shown, onChanged: enabled ? (v) => onChanged(v, effective) : null),
        ],
      ),
    );
  }
}

/// Both kill-switch fields apply live to the next trip -- neither is itself
/// an action -- so unlike [_ScopeChip] there is only ever one label to show.
class _KillSwitchScopeChip extends StatelessWidget {
  const _KillSwitchScopeChip();

  @override
  Widget build(BuildContext context) {
    return StatusPill(label: 'applies to next trip', accent: context.tokens.positive);
  }
}

/// The Grid Breakeven Lock's tuning: an enable switch plus two per-leg
/// triggers, whichever is met first.
///
/// Self-contained in the same way [KillSwitchTuningSection] is, rather than
/// catalogue-driven like [EaTuningSection]: `kEaTuningFields` describes the
/// rescue group only, and bending it to carry a second group's fields would
/// couple two unrelated sections through one list.
class GridBreakevenTuningSection extends ConsumerStatefulWidget {
  const GridBreakevenTuningSection({super.key});

  @override
  ConsumerState<GridBreakevenTuningSection> createState() => _GridBreakevenTuningSectionState();
}

class _GridBreakevenTuningSectionState extends ConsumerState<GridBreakevenTuningSection> {
  bool? _draftEnabled;
  double? _draftTriggerPoints;
  double? _draftTriggerMoney;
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
    final effective = config?.gridBreakevenEffective;
    final seed = config?.gridBreakevenSeed;

    if (_pendingRequestId != null && config?.requestId == _pendingRequestId) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          _pendingRequestId = null;
          _timedOut = false;
          _draftEnabled = null;
          _draftTriggerPoints = null;
          _draftTriggerMoney = null;
        });
      });
    }

    if (config == null || effective == null) {
      return _StatusNote(
        icon: connected ? Icons.hourglass_empty : Icons.cloud_off,
        message: !connected
            ? 'Not connected — the EA reports the Grid Breakeven Lock once the bridge is up.'
            : 'This EA build does not report the Grid Breakeven Lock. Update mt5_ea/, recompile and '
                're-attach it to tune from here.',
      );
    }

    final readOnly = !connected || config.gridBreakevenSettable.isEmpty;
    final fieldsEnabled = !readOnly && _pendingRequestId == null;
    final enabledSettable = config.isGridBreakevenSettable('enabled');
    final pointsSettable = config.isGridBreakevenSettable('triggerPoints');
    final moneySettable = config.isGridBreakevenSettable('triggerMoney');
    final pointsBound = config.gridBreakevenBounds['triggerPoints'];
    final moneyBound = config.gridBreakevenBounds['triggerMoney'];

    final draftCount = (_draftEnabled != null ? 1 : 0) +
        (_draftTriggerPoints != null ? 1 : 0) +
        (_draftTriggerMoney != null ? 1 : 0);

    // What the EA would be running if the staged edits landed -- so the
    // "arms nothing" warning reacts to the draft rather than only appearing
    // after a write the trader could have been warned about first.
    final shownEnabled = _draftEnabled ?? effective.enabled;
    final shownPoints = _draftTriggerPoints ?? effective.triggerPoints;
    final shownMoney = _draftTriggerMoney ?? effective.triggerMoney;
    final armsNothing = shownEnabled && shownPoints <= 0 && shownMoney <= 0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                !connected
                    ? 'Not connected — showing the values the EA last reported.'
                    : config.gridBreakevenSettable.isEmpty
                        ? 'This EA build reports the Grid Breakeven Lock but does not accept changes. '
                            'Update and recompile mt5_ea/ to edit from here.'
                        : 'Read from the EA. Applies to Strategy X grid legs only — each leg moves '
                            'when that leg itself qualifies.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.outline,
                    ),
              ),
            ),
            const SizedBox(width: 6),
            const FeatureInfoIcon(
              title: 'Grid Breakeven Lock',
              explanation:
                  'Moves a grid leg\'s stop loss up to that leg\'s own breakeven once the leg is far '
                  'enough into profit, so it can no longer lose money. Breakeven here is '
                  'fee-inclusive: entry price adjusted for spread, commission and swap, so being '
                  'stopped there nets zero rather than a small loss.\n\n'
                  'Each leg is judged on its OWN profit, not the grid\'s combined profit, and moves '
                  'independently — grid legs fill at different prices, so they qualify at different '
                  'moments. Set a points trigger, a money trigger, or both; whichever is met first '
                  'moves that leg. 0 turns a trigger off.\n\n'
                  'Scoped to grid legs on purpose. The separate account-wide Global Basket Breakeven '
                  'arms off your WHOLE account\'s floating profit and then sweeps every position, so '
                  'a grid leg could be moved by profit earned somewhere else entirely. While this is '
                  'on, that sweep leaves grid legs alone.\n\n'
                  'Never loosens a stop: a leg already carrying a tighter stop (from a trailing stop, '
                  'say) keeps it.\n\n'
                  'Lasts until the EA restarts or is recompiled — then MT5\'s Inputs dialog takes over '
                  'again.',
            ),
          ],
        ),
        const SizedBox(height: 4),
        _GridBreakevenSwitchRow(
          effective: effective.enabled,
          seed: seed?.enabled,
          overridden: seed != null && seed.enabled != effective.enabled,
          draftValue: _draftEnabled,
          enabled: fieldsEnabled && enabledSettable,
          onChanged: (value, live) => setState(() => _draftEnabled = value == live ? null : value),
        ),
        _GridBreakevenTriggerRow(
          label: 'Move after profit of',
          unitSuffix: ' pts',
          effective: effective.triggerPoints,
          seed: seed?.triggerPoints,
          overridden: seed != null && seed.triggerPoints != effective.triggerPoints,
          draftValue: _draftTriggerPoints,
          enabled: fieldsEnabled && pointsSettable,
          onEdit: () => _editTrigger(
            title: 'Profit in points',
            helper: 'How far into profit a single grid leg must be, in points, before its stop moves '
                'to that leg\'s breakeven. 0 turns this trigger off.',
            suffix: 'points',
            min: pointsBound?.min ?? 0,
            max: pointsBound?.max ?? 1000000,
            liveValue: effective.triggerPoints,
            draft: _draftTriggerPoints,
            onResult: (v) => setState(() => _draftTriggerPoints = v),
          ),
        ),
        _GridBreakevenTriggerRow(
          label: 'or profit of',
          unitPrefix: '\$',
          effective: effective.triggerMoney,
          seed: seed?.triggerMoney,
          overridden: seed != null && seed.triggerMoney != effective.triggerMoney,
          draftValue: _draftTriggerMoney,
          enabled: fieldsEnabled && moneySettable,
          onEdit: () => _editTrigger(
            title: 'Profit in account currency',
            helper: 'How much a single grid leg must be up, counting P&L plus swap and commission, '
                'before its stop moves to that leg\'s breakeven. 0 turns this trigger off.',
            suffix: null,
            min: moneyBound?.min ?? 0,
            max: moneyBound?.max ?? 1000000,
            liveValue: effective.triggerMoney,
            draft: _draftTriggerMoney,
            onResult: (v) => setState(() => _draftTriggerMoney = v),
          ),
        ),
        if (armsNothing) ...[
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Advisory, not dangerous -- the brand amber, same as the
              // Execution tab's own warning_amber advisories, rather than the
              // coral reserved for loss/limit/PANIC.
              Icon(Icons.warning_amber_rounded, size: 16, color: context.tokens.brand),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Both triggers are 0, so no leg will ever be moved. Set a points or money trigger '
                  'for this switch to do anything.',
                  style:
                      Theme.of(context).textTheme.bodySmall?.copyWith(color: context.tokens.brand),
                ),
              ),
            ],
          ),
        ],
        if (config.notes.isNotEmpty) ...[
          const SizedBox(height: 8),
          for (final note in config.notes)
            if (note.startsWith('gridBreakeven'))
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.info_outline, size: 14),
                  const SizedBox(width: 6),
                  Expanded(child: Text(note, style: Theme.of(context).textTheme.bodySmall)),
                ],
              ),
        ],
        if (_pendingRequestId != null) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _timedOut
                      ? 'The EA has not confirmed. The values above are the last it reported.'
                      : 'Applying…',
                  style: Theme.of(context).textTheme.bodySmall,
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
                  style:
                      Theme.of(context).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              TextButton(
                onPressed: () => setState(() {
                  _draftEnabled = null;
                  _draftTriggerPoints = null;
                  _draftTriggerMoney = null;
                }),
                child: const Text('Discard'),
              ),
              const SizedBox(width: 4),
              FilledButton(onPressed: _confirmApply, child: const Text('Apply')),
            ],
          ),
        ],
      ],
    );
  }

  Future<void> _editTrigger({
    required String title,
    required String helper,
    required String? suffix,
    required double min,
    required double max,
    required double liveValue,
    required double? draft,
    required ValueChanged<double?> onResult,
  }) async {
    final current = draft ?? liveValue;
    final controller = TextEditingController(text: current.toStringAsFixed(2));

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
                  controller: controller,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: 'Value',
                    suffixText: suffix,
                    helperText: 'Allowed: ${min.toStringAsFixed(0)} – ${max.toStringAsFixed(0)}',
                    errorText: error,
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () {
                  final parsed = double.tryParse(controller.text.trim());
                  if (parsed == null) {
                    setDialogState(() => error = 'Enter a number');
                    return;
                  }
                  if (parsed < min || parsed > max) {
                    setDialogState(() => error =
                        'Must be between ${min.toStringAsFixed(0)} and ${max.toStringAsFixed(0)}');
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

    if (result == null) return;
    // Setting a value back to what the EA already runs is not a change --
    // same rule every other row in this file follows.
    onResult(result == liveValue ? null : result);
  }

  Future<void> _confirmApply() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Apply grid breakeven settings?'),
        content: Text(
          'Applies to Strategy X grid legs from the next check onward. It never loosens a stop that '
          'is already tighter. Lasts until the EA restarts or is recompiled, then MT5\'s Inputs '
          'dialog takes over again.',
          style: Theme.of(dialogContext).textTheme.bodySmall,
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Apply')),
        ],
      ),
    );
    if (confirmed != true) return;

    final requestId = 'gbe-${DateTime.now().microsecondsSinceEpoch}';
    final payload = SetEaConfigPayload.gridBreakeven(
      requestId: requestId,
      enabled: _draftEnabled,
      triggerPoints: _draftTriggerPoints,
      triggerMoney: _draftTriggerMoney,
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

class _GridBreakevenSwitchRow extends StatelessWidget {
  const _GridBreakevenSwitchRow({
    required this.effective,
    required this.seed,
    required this.overridden,
    required this.draftValue,
    required this.enabled,
    required this.onChanged,
  });

  final bool effective;
  final bool? seed;
  final bool overridden;
  final bool? draftValue;
  final bool enabled;
  final void Function(bool value, bool liveValue) onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pending = draftValue != null;
    final shown = draftValue ?? effective;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Move grid stops to breakeven', style: theme.textTheme.bodyLarge),
                const SizedBox(height: 2),
                Row(
                  children: [
                    const _GridBreakevenScopeChip(),
                    if (overridden && seed != null) ...[
                      const SizedBox(width: 6),
                      Text(
                        'default ${seed! ? 'ON' : 'OFF'}',
                        style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.outline),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          if (pending)
            Text.rich(
              TextSpan(children: [
                TextSpan(
                  text: effective ? 'ON' : 'OFF',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    decoration: TextDecoration.lineThrough,
                    color: theme.colorScheme.outline,
                  ),
                ),
                const TextSpan(text: '  '),
                TextSpan(
                  text: draftValue! ? 'ON' : 'OFF',
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(fontWeight: FontWeight.w700, color: theme.colorScheme.primary),
                ),
              ]),
            ),
          Switch(value: shown, onChanged: enabled ? (v) => onChanged(v, effective) : null),
        ],
      ),
    );
  }
}

class _GridBreakevenTriggerRow extends StatelessWidget {
  const _GridBreakevenTriggerRow({
    required this.label,
    required this.effective,
    required this.seed,
    required this.overridden,
    required this.draftValue,
    required this.enabled,
    required this.onEdit,
    this.unitPrefix = '',
    this.unitSuffix = '',
  });

  final String label;
  final String unitPrefix;
  final String unitSuffix;
  final double effective;
  final double? seed;
  final bool overridden;
  final double? draftValue;
  final bool enabled;
  final VoidCallback onEdit;

  /// "off" rather than "0", because 0 here means the trigger is disabled --
  /// showing a bare 0 reads as "moves immediately", the opposite of the truth.
  String _format(double value) =>
      value <= 0 ? 'off' : '$unitPrefix${value.toStringAsFixed(2)}$unitSuffix';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pending = draftValue != null;

    return InkWell(
      onTap: enabled ? onEdit : null,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: theme.textTheme.bodyLarge),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      const _GridBreakevenScopeChip(),
                      if (overridden && seed != null) ...[
                        const SizedBox(width: 6),
                        Text(
                          'default ${_format(seed!)}',
                          style:
                              theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.outline),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            if (pending)
              Text.rich(
                TextSpan(children: [
                  TextSpan(
                    text: _format(effective),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      decoration: TextDecoration.lineThrough,
                      color: theme.colorScheme.outline,
                    ),
                  ),
                  const TextSpan(text: '  '),
                  TextSpan(
                    text: _format(draftValue!),
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(fontWeight: FontWeight.w700, color: theme.colorScheme.primary),
                  ),
                ]),
              )
            else
              Text(
                _format(effective),
                style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
            if (enabled) const Icon(Icons.chevron_right, size: 18),
          ],
        ),
      ),
    );
  }
}

/// All three grid-breakeven fields apply live to the next sweep -- none is
/// itself an action -- so like [_KillSwitchScopeChip] there is one label.
class _GridBreakevenScopeChip extends StatelessWidget {
  const _GridBreakevenScopeChip();

  @override
  Widget build(BuildContext context) {
    return StatusPill(label: 'applies to next check', accent: context.tokens.positive);
  }
}
