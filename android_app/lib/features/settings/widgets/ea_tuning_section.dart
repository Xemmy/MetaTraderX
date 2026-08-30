import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/format_money.dart';
import '../../../core/models/basket_status.dart';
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
    // The EA reports this bound as the CONTINUOUS [1, 99] range only -- 0
    // (disabled) is a separate explicit state, not part of a slider a
    // naive control would offer 0-99 across. See ea_tuning_section's
    // _KillSwitchDisableSwitchRow for that affordance.
    final minPercent = bound?.min ?? 1;
    final maxPercent = bound?.max ?? 99;
    final shownPercent = _draftMaxDrawdownPercent ?? effective.maxDrawdownPercent;
    final disabled = shownPercent <= 0;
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
        _KillSwitchDisableSwitchRow(
          disabled: disabled,
          enabled: fieldsEnabled && percentSettable,
          // The switch's own value IS "disabled" -- true means the trader
          // wants the kill-switch OFF, false means back ON.
          onChanged: (wantsDisabled) => wantsDisabled
              ? _disableKillSwitch(effective.maxDrawdownPercent)
              : _reEnableKillSwitch(minPercent, maxPercent, effective.maxDrawdownPercent),
        ),
        _KillSwitchPercentRow(
          effective: effective.maxDrawdownPercent,
          seed: seed?.maxDrawdownPercent,
          overridden: overriddenPercent,
          draftValue: _draftMaxDrawdownPercent,
          enabled: fieldsEnabled && percentSettable && !disabled,
          disabled: disabled,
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

  /// Widening onto "no autonomous drawdown protection at all" gets a typed
  /// confirmation, same weight as the Basket Command Scope's foreign-trades
  /// switch: at 80% (this build's default) the kill-switch already only
  /// fires after equity reaches a fifth of peak, so turning it off entirely
  /// removes the last EA-side backstop on this account.
  Future<void> _disableKillSwitch(double liveValue) async {
    final confirmed = await _confirmDisableKillSwitch();
    if (!confirmed || !mounted) return;
    setState(() {
      _draftMaxDrawdownPercent = liveValue <= 0 ? null : 0;
    });
  }

  /// Re-enabling needs a real percent, not just "not disabled" -- there is
  /// no remembered pre-disable value to snap back to once the EA has
  /// reported 0, so this opens the same numeric dialog the percent row
  /// uses, seeded off [minPercent] rather than the live 0.
  Future<void> _reEnableKillSwitch(double minPercent, double maxPercent, double liveValue) {
    return _editPercent(minPercent, maxPercent, liveValue);
  }

  Future<bool> _confirmDisableKillSwitch() async {
    final controller = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        var typed = '';
        return StatefulBuilder(
          builder: (builderContext, setDialogState) => AlertDialog(
            title: const Text('Disable the equity kill-switch?'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'This removes the EA\'s only autonomous drawdown protection. No pending orders '
                  'get cancelled, no position gets hedged or closed, and trading is never locked '
                  'out no matter how far equity falls -- until you re-enable this from here or in '
                  'MT5\'s Inputs dialog.\n\n'
                  'Position sizing also stops being capped by remaining drawdown headroom; only '
                  'the grid risk cap and the Max Lot Cap still apply.\n\n'
                  'Only turn this off if you are managing risk some other way.',
                  style: Theme.of(builderContext).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  autofocus: true,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(
                    labelText: 'Type DISABLE to confirm',
                  ),
                  onChanged: (value) => setDialogState(() => typed = value.trim().toUpperCase()),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: builderContext.tokens.negative),
                onPressed: typed == 'DISABLE' ? () => Navigator.of(dialogContext).pop(true) : null,
                child: const Text('Disable'),
              ),
            ],
          ),
        );
      },
    );
    return confirmed == true;
  }

  Future<void> _editPercent(double minPercent, double maxPercent, double liveValue) async {
    // liveValue can legitimately be 0 here (re-enabling from a disabled
    // state) -- start the field from minPercent instead of prefilling a
    // value the [minPercent, maxPercent] bound itself would reject.
    final current = _draftMaxDrawdownPercent ?? (liveValue > 0 ? liveValue : minPercent);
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
    required this.disabled,
    required this.minPercent,
    required this.maxPercent,
    required this.onEdit,
  });

  final double effective;
  final double? seed;
  final bool overridden;
  final double? draftValue;
  final bool enabled;

  /// True when the kill-switch itself is off (a 0 effective-or-draft
  /// ceiling). The row still shows for context, but greyed out and reading
  /// "Disabled" rather than "0.0%" -- editing the percent is unavailable
  /// until _KillSwitchDisableSwitchRow re-enables it.
  final bool disabled;
  final double minPercent;
  final double maxPercent;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pending = draftValue != null;

    if (disabled) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                'Max Account Drawdown %',
                style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.outline),
              ),
            ),
            Text(
              'Disabled',
              style: theme.textTheme.bodyMedium
                  ?.copyWith(fontWeight: FontWeight.w600, color: theme.colorScheme.error),
            ),
          ],
        ),
      );
    }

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

/// A separate explicit affordance for "0 = disabled", deliberately not just
/// the low end of the percent slider above -- the EA_CONFIG bounds it reads
/// only ever describe the continuous [1, 99] range, so a slider alone could
/// never reach 0 (see docs/DRAWDOWN_AND_LOTCAP_PLAN.md's note on keeping the
/// numeric range honest). [onChanged] receives the NEW desired disabled
/// state: true to turn the kill-switch off, false to re-enable it.
class _KillSwitchDisableSwitchRow extends StatelessWidget {
  const _KillSwitchDisableSwitchRow({
    required this.disabled,
    required this.enabled,
    required this.onChanged,
  });

  final bool disabled;
  final bool enabled;
  final void Function(bool wantsDisabled) onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'Disable kill-switch entirely',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: disabled ? theme.colorScheme.error : null,
                fontWeight: disabled ? FontWeight.w600 : null,
              ),
            ),
          ),
          Switch(
            value: disabled,
            onChanged: enabled ? onChanged : null,
          ),
        ],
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

/// The Settings tab's Basket Command Scope section: which positions a basket
/// command is allowed to write to, read from and written to the live EA.
///
/// This is the switch that decides whether Panic Break-Even, Global Basket
/// Breakeven, "Modify SL/TP for every position", Close All, Nuke All, Scale
/// Out, Reverse All and the standing basket rules act on trades opened by hand
/// in MT5. With it off -- the default -- every one of those quietly skips a
/// hand-opened trade, which is why they read as doing nothing on an account
/// traded by hand.
///
/// Same remote-section discipline as [EaTuningSection]: nothing is applied
/// optimistically, and a write settles only on the EA_CONFIG carrying its
/// requestId.
class BasketScopeTuningSection extends ConsumerStatefulWidget {
  const BasketScopeTuningSection({super.key});

  @override
  ConsumerState<BasketScopeTuningSection> createState() => _BasketScopeTuningSectionState();
}

class _BasketScopeTuningSectionState extends ConsumerState<BasketScopeTuningSection> {
  bool? _draftIncludeManual;
  bool? _draftIncludeForeign;
  double? _draftThreshold;
  String? _pendingRequestId;
  Timer? _pendingTimeout;
  bool _timedOut = false;

  static const _waitForWrite = Duration(seconds: 10);

  @override
  void dispose() {
    _pendingTimeout?.cancel();
    super.dispose();
  }

  void _clearDrafts() {
    _draftIncludeManual = null;
    _draftIncludeForeign = null;
    _draftThreshold = null;
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(dashboardProvider);
    final connected = state.connectionStatus == WebSocketConnectionStatus.connected;
    final config = state.eaConfig;
    final effective = config?.basketScopeEffective;
    final seed = config?.basketScopeSeed;
    final breakeven = config?.globalBreakevenEffective;
    final breakevenSeed = config?.globalBreakevenSeed;

    if (_pendingRequestId != null && config?.requestId == _pendingRequestId) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          _pendingRequestId = null;
          _timedOut = false;
          _clearDrafts();
        });
      });
    }

    if (config == null || effective == null) {
      return _StatusNote(
        icon: connected ? Icons.hourglass_empty : Icons.cloud_off,
        message: !connected
            ? 'Not connected — the EA reports the Basket Command Scope once the bridge is up.'
            : 'This EA build does not report the Basket Command Scope, so its basket commands only '
                'ever act on positions it opened itself. Update mt5_ea/, recompile and re-attach it '
                'to include hand-opened trades.',
      );
    }

    final readOnly = !connected || config.basketScopeSettable.isEmpty;
    final fieldsEnabled = !readOnly && _pendingRequestId == null;
    final manualSettable = config.isBasketScopeSettable('includeManual');
    final foreignSettable = config.isBasketScopeSettable('includeForeign');
    final thresholdSettable = config.isGlobalBreakevenSettable('thresholdMoney');
    final thresholdBound = config.globalBreakevenBounds['thresholdMoney'];

    // What the EA would be running if the staged edits landed, so the summary
    // line and the foreign switch's gating both react to the draft rather than
    // only after a write.
    final shownManual = _draftIncludeManual ?? effective.includeManual;
    final shownForeign = _draftIncludeForeign ?? effective.includeForeign;
    // Routed through the BASKET_STATUS enum rather than phrased again here, so
    // this line and the command confirmation dialogs can never describe the
    // same scope two different ways.
    final shownScope = BasketCommandScope.fromWire(
      EaBasketScopeConfigValues(includeManual: shownManual, includeForeign: shownForeign).wireName,
    );

    final draftCount = (_draftIncludeManual != null ? 1 : 0) +
        (_draftIncludeForeign != null ? 1 : 0) +
        (_draftThreshold != null ? 1 : 0);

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
                    : config.basketScopeSettable.isEmpty
                        ? 'This EA build reports the Basket Command Scope but does not accept changes. '
                            'Update and recompile mt5_ea/ to edit from here.'
                        : 'Read from the EA. Decides which trades every basket command is allowed to '
                            'touch.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.outline,
                    ),
              ),
            ),
            const SizedBox(width: 6),
            const FeatureInfoIcon(
              title: 'Basket Command Scope',
              explanation:
                  'Every basket command — Close All, Nuke All, Scale Out, Reverse All, Panic '
                  'Break-Even, Global Basket Breakeven, and "Modify SL/TP for every position" — only '
                  'acts on positions this EA opened, unless you widen it here.\n\n'
                  'That is why those commands appear to do nothing to trades you placed by hand in '
                  'MT5: they are being skipped, not failing. Turning on hand-opened trades brings '
                  'them into the basket, so those commands manage them alongside the EA\'s own '
                  'positions — and their floating profit starts counting toward the total that arms '
                  'Global Basket Breakeven, Basket Target and Basket Equity Trail.\n\n'
                  'It does NOT change what the drawdown guard measures, so a loss on a hand-opened '
                  'trade still cannot block your new EA orders.\n\n'
                  'Three things stay out of scope whatever you set here: the equity kill-switch '
                  '(it fires on its own, so flattening your hand-placed trades needs its own '
                  'decision), the Chandelier trail and Grid Breakeven Lock (they rewrite stops '
                  'continuously, which would fight you), and Modify SL/TP addressed to one grid '
                  'deploy (a hand-opened trade is not part of one).\n\n'
                  'Lasts until the EA restarts or is recompiled — then MT5\'s Inputs dialog takes '
                  'over again.',
            ),
          ],
        ),
        const SizedBox(height: 4),
        _BasketScopeSwitchRow(
          title: 'Include hand-opened trades',
          subtitle: 'Trades you placed yourself in MT5',
          effective: effective.includeManual,
          seed: seed?.includeManual,
          overridden: seed != null && seed.includeManual != effective.includeManual,
          draftValue: _draftIncludeManual,
          enabled: fieldsEnabled && manualSettable,
          onChanged: (value, live) => setState(() {
            _draftIncludeManual = value == live ? null : value;
            // Turning the narrower switch off must take the wider one with it:
            // the EA refuses foreign-only and would drop it silently, leaving
            // the UI showing a state the EA never accepted.
            if (!value && (_draftIncludeForeign ?? effective.includeForeign)) {
              _draftIncludeForeign = effective.includeForeign ? false : null;
            }
          }),
        ),
        _BasketScopeSwitchRow(
          title: 'Include other EAs\' trades',
          subtitle: shownManual
              ? 'Positions another EA is actively managing'
              : 'Requires hand-opened trades to be on first',
          effective: effective.includeForeign,
          seed: seed?.includeForeign,
          overridden: seed != null && seed.includeForeign != effective.includeForeign,
          draftValue: _draftIncludeForeign,
          // Gated on the narrower switch, matching what the EA enforces, so an
          // impossible combination cannot even be staged.
          enabled: fieldsEnabled && foreignSettable && shownManual,
          danger: true,
          onChanged: (value, live) async {
            if (!value) {
              setState(() => _draftIncludeForeign = value == live ? null : value);
              return;
            }
            // Widening onto another EA's positions gets a typed confirmation,
            // not a switch: the other EA keeps managing those tickets, so both
            // systems write stops to one position and the last writer wins.
            final confirmed = await _confirmForeign();
            if (!confirmed || !mounted) return;
            setState(() => _draftIncludeForeign = value == live ? null : value);
          },
        ),
        const Divider(height: 20),
        _BasketScopeThresholdRow(
          effective: breakeven?.thresholdMoney,
          seed: breakevenSeed?.thresholdMoney,
          draftValue: _draftThreshold,
          currency: state.currency,
          enabled: fieldsEnabled && thresholdSettable && breakeven != null,
          onEdit: breakeven == null
              ? null
              : () => _editThreshold(
                    min: thresholdBound?.min ?? 0.01,
                    max: thresholdBound?.max ?? 1000000,
                    liveValue: breakeven.thresholdMoney,
                  ),
        ),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.info_outline, size: 16, color: Theme.of(context).colorScheme.outline),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                'Basket commands will act on positions ${shownScope.describeTargets}.',
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: Theme.of(context).colorScheme.outline),
              ),
            ),
          ],
        ),
        if (config.notes.isNotEmpty) ...[
          const SizedBox(height: 8),
          for (final note in config.notes)
            if (note.startsWith('basketScope') || note.startsWith('globalBreakeven'))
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
                onPressed: () => setState(_clearDrafts),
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

  /// Typed confirmation for widening onto another EA's positions. Deliberately
  /// heavier than the Apply dialog: this is the one setting on the screen whose
  /// hazard is two systems fighting over the same tickets, which no amount of
  /// care on our side can prevent.
  Future<bool> _confirmForeign() async {
    final controller = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        var typed = '';
        return StatefulBuilder(
          builder: (builderContext, setDialogState) => AlertDialog(
            title: const Text('Include other EAs\' trades?'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'This lets basket commands close, scale, reverse and re-stop positions that a '
                  'DIFFERENT EA is actively managing on this terminal.\n\n'
                  'That other EA does not stop managing them. Both systems will write stops to the '
                  'same tickets and whichever wrote last wins — including after a Panic Break-Even '
                  'or a Modify SL/TP.\n\n'
                  'Only turn this on if you know what else is running on this account.',
                  style: Theme.of(builderContext).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  autofocus: true,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(
                    labelText: 'Type INCLUDE to confirm',
                  ),
                  onChanged: (value) => setDialogState(() => typed = value.trim().toUpperCase()),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: builderContext.tokens.negative,
                ),
                onPressed: typed == 'INCLUDE'
                    ? () => Navigator.of(dialogContext).pop(true)
                    : null,
                child: const Text('Include'),
              ),
            ],
          ),
        );
      },
    );
    return confirmed == true;
  }

  Future<void> _editThreshold({
    required double min,
    required double max,
    required double liveValue,
  }) async {
    final current = _draftThreshold ?? liveValue;
    final controller = TextEditingController(text: current.toStringAsFixed(2));

    final result = await showDialog<double>(
      context: context,
      builder: (dialogContext) {
        String? error;
        return StatefulBuilder(
          builder: (builderContext, setDialogState) => AlertDialog(
            title: const Text('Global Breakeven threshold'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Total basket floating profit — counting P&L, swap and commission across every '
                  'position in scope — at which Global Basket Breakeven locks each winning position '
                  'to its own fee-inclusive breakeven.\n\n'
                  'Must be above 0: a threshold of 0 would arm permanently, including while the '
                  'basket is down.',
                  style: Theme.of(builderContext).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: 'Value',
                    helperText: 'Allowed: ${min.toStringAsFixed(2)} – ${max.toStringAsFixed(0)}',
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
                        'Must be between ${min.toStringAsFixed(2)} and ${max.toStringAsFixed(0)}');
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
    setState(() => _draftThreshold = result == liveValue ? null : result);
  }

  Future<void> _confirmApply() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Apply basket scope?'),
        content: Text(
          'Changes which positions the NEXT basket command acts on. It does not close, open or '
          're-stop anything by itself, and narrowing the scope leaves any stop the EA already wrote '
          'exactly where it is. Lasts until the EA restarts or is recompiled, then MT5\'s Inputs '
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

    final requestId = 'bscope-${DateTime.now().microsecondsSinceEpoch}';
    // One envelope carries both groups: they are edited together in this
    // section, and two writes would settle on two different requestIds.
    final payload = SetEaConfigPayload(
      requestId: requestId,
      basketScopeIncludeManual:
          _draftIncludeForeign == true ? true : _draftIncludeManual,
      basketScopeIncludeForeign: _draftIncludeForeign,
      globalBreakevenThresholdMoney: _draftThreshold,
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

class _BasketScopeSwitchRow extends StatelessWidget {
  const _BasketScopeSwitchRow({
    required this.title,
    required this.subtitle,
    required this.effective,
    required this.seed,
    required this.overridden,
    required this.draftValue,
    required this.enabled,
    required this.onChanged,
    this.danger = false,
  });

  final String title;
  final String subtitle;
  final bool effective;
  final bool? seed;
  final bool overridden;
  final bool? draftValue;
  final bool enabled;
  final bool danger;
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
                Row(
                  children: [
                    Expanded(child: Text(title, style: theme.textTheme.bodyLarge)),
                    if (danger && shown) ...[
                      const SizedBox(width: 6),
                      StatusPill(label: 'shared control', accent: context.tokens.negative),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        subtitle,
                        style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.outline),
                      ),
                    ),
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

class _BasketScopeThresholdRow extends StatelessWidget {
  const _BasketScopeThresholdRow({
    required this.effective,
    required this.seed,
    required this.draftValue,
    required this.enabled,
    required this.onEdit,
    this.currency,
  });

  final double? effective;
  final double? seed;
  final double? draftValue;

  /// Account currency, threaded from the section's own dashboard read.
  final String? currency;
  final bool enabled;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pending = draftValue != null;
    final overridden = seed != null && effective != null && seed != effective;

    return InkWell(
      onTap: enabled ? onEdit : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Global Breakeven arms at', style: theme.textTheme.bodyLarge),
                  const SizedBox(height: 2),
                  Text(
                    effective == null
                        ? 'This EA build does not report the threshold'
                        : 'Total in-scope basket profit that locks every winner',
                    style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.outline),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            if (effective != null)
              Text.rich(
                TextSpan(children: [
                  TextSpan(
                    text: formatMoney(effective!, currency),
                    style: pending
                        ? theme.textTheme.bodyMedium?.copyWith(
                            decoration: TextDecoration.lineThrough,
                            color: theme.colorScheme.outline,
                          )
                        : theme.textTheme.bodyMedium,
                  ),
                  if (pending) ...[
                    const TextSpan(text: '  '),
                    TextSpan(
                      text: formatMoney(draftValue!, currency),
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(fontWeight: FontWeight.w700, color: theme.colorScheme.primary),
                    ),
                  ],
                  if (overridden && !pending) ...[
                    const TextSpan(text: '  '),
                    TextSpan(
                      text: 'default ${formatMoney(seed!, currency)}',
                      style:
                          theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.outline),
                    ),
                  ],
                ]),
              ),
            if (enabled) const Icon(Icons.chevron_right, size: 18),
          ],
        ),
      ),
    );
  }
}
