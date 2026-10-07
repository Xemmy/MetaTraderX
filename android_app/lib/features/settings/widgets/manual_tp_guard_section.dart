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
import '../../../core/utils/manual_risk_sl_calculator.dart';
import '../../../core/utils/manual_tp_calculator.dart';
import '../../../widgets/status_pill.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/state/dashboard_state.dart';
import '../../dashboard/widgets/feature_info_icon.dart';

/// One row of the Manual TP Guard card: a symbol + side group of
/// hand-opened positions and the TP it gets (or would get).
class ManualTpGroupView {
  const ManualTpGroupView({
    required this.symbol,
    required this.side,
    required this.volume,
    required this.avgEntry,
    this.takeProfit,
    this.targetMoney,
    this.traderTpCount = 0,
    this.state,
    this.note,
  });

  final String symbol;
  final OrderSide side;
  final double volume;
  final double avgEntry;

  /// Null when the app can't preview it (no symbol info yet) -- the EA
  /// computes it anyway once the guard is on.
  final double? takeProfit;
  final double? targetMoney;

  /// Positions keeping a TP the trader set (never touched by the guard).
  final int traderTpCount;

  /// Set only on rows the EA reported; a preview has no state yet.
  final ManualTpGroupState? state;
  final String? note;
}

/// The symbol figures a preview needs, as [DashboardState.symbolInfoForSymbol] has them.
typedef ManualTpSymbolLookup = ({double tickValue, double tickSize, double pipSize})? Function(String symbol);

/// Groups the account's hand-opened positions by symbol + side and previews
/// the TP the given mode/value would give each, with [ManualTpCalculator] --
/// the same formula the EA runs. Used before the guard is on (or before a new
/// setting is applied), when the EA isn't reporting groups for it.
List<ManualTpGroupView> previewManualTpGroups({
  required List<BasketPosition> positions,
  required ManualTpMode mode,
  required double value,
  required ManualTpSymbolLookup symbolInfoFor,
}) {
  final legsByGroup = <(String, OrderSide), List<ManualRiskLeg>>{};
  final traderTps = <(String, OrderSide), int>{};
  for (final position in positions) {
    final side = position.direction;
    final volume = position.volume;
    final open = position.openPrice;
    if (!position.isHandOpened || side == null || volume == null || open == null) continue;
    final key = (position.symbol, side);
    legsByGroup.putIfAbsent(key, () => []).add(ManualRiskLeg(volume: volume, openPrice: open));
    // Before the guard has run, any TP already on a position is the trader's.
    if ((position.tp ?? 0) > 0) traderTps[key] = (traderTps[key] ?? 0) + 1;
  }

  final views = <ManualTpGroupView>[];
  legsByGroup.forEach((key, legs) {
    final (symbol, side) = key;
    final volume = legs.fold<double>(0, (sum, leg) => sum + leg.volume);
    final avg = volume > 0 ? legs.fold<double>(0, (sum, leg) => sum + leg.volume * leg.openPrice) / volume : 0.0;
    final info = symbolInfoFor(symbol);
    final result = info == null
        ? null
        : ManualTpCalculator.compute(
            legs: legs,
            side: side,
            mode: mode,
            value: value,
            tickValue: info.tickValue,
            tickSize: info.tickSize,
            pipSize: info.pipSize,
          );
    views.add(ManualTpGroupView(
      symbol: symbol,
      side: side,
      volume: volume,
      avgEntry: avg,
      takeProfit: result?.takeProfit,
      targetMoney: result?.targetMoney,
      traderTpCount: traderTps[key] ?? 0,
    ));
  });
  views.sort((a, b) => a.symbol == b.symbol ? a.side.index.compareTo(b.side.index) : a.symbol.compareTo(b.symbol));
  return views;
}

/// Settings -> EA Tuning -> Manual TP Guard: automatic take profit on
/// positions opened by hand (mt5_ea/ManualTpGuard.mqh), written through
/// SET_EA_CONFIG's `manualTpGuard` group.
///
/// Same honesty rules as [ManualRiskGuardSection]: values are only ever what
/// the EA last reported, edits sit in a local draft until Apply is confirmed,
/// and a write settles only on the EA_CONFIG that echoes its requestId.
/// Enabling it writes TPs to open hand-opened trades straight away, so the
/// Apply confirmation says so and lists what it will do.
class ManualTpGuardSection extends ConsumerStatefulWidget {
  const ManualTpGuardSection({super.key});

  @override
  ConsumerState<ManualTpGuardSection> createState() => _ManualTpGuardSectionState();
}

class _ManualTpGuardSectionState extends ConsumerState<ManualTpGuardSection> {
  bool? _draftEnabled;
  ManualTpMode? _draftMode;
  double? _draftPips;
  double? _draftMoney;
  bool? _draftVirtual;
  String? _pendingRequestId;
  Timer? _pendingTimeout;
  bool _timedOut = false;

  static const _waitForWrite = Duration(seconds: 10);

  bool get _hasDraft =>
      _draftEnabled != null || _draftMode != null || _draftPips != null || _draftMoney != null || _draftVirtual != null;

  int get _draftCount =>
      (_draftEnabled != null ? 1 : 0) +
      (_draftMode != null ? 1 : 0) +
      (_draftPips != null ? 1 : 0) +
      (_draftMoney != null ? 1 : 0) +
      (_draftVirtual != null ? 1 : 0);

  void _clearDraft() {
    _draftEnabled = null;
    _draftMode = null;
    _draftPips = null;
    _draftMoney = null;
    _draftVirtual = null;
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
    final effective = config?.manualTpGuardEffective;
    final seed = config?.manualTpGuardSeed;
    final muted = Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.outline);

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
                  ? 'Not connected — the EA reports the Manual TP Guard once the bridge is up.'
                  : 'This EA build has no Manual TP Guard. Update mt5_ea/ (3.80 or later), recompile '
                      'and re-attach it to use automatic take profits on hand-opened trades.',
              style: muted,
            ),
          ),
        ],
      );
    }

    final readOnly = !connected || config.manualTpGuardSettable.isEmpty;
    final fieldsEnabled = !readOnly && _pendingRequestId == null;
    final shownEnabled = _draftEnabled ?? effective.enabled;
    final shownMode = _draftMode ?? effective.mode;
    final shownPips = _draftPips ?? effective.pips;
    final shownMoney = _draftMoney ?? effective.money;
    final shownValue = shownMode == ManualTpMode.money ? shownMoney : shownPips;
    final shownVirtual = _draftVirtual ?? effective.virtual;
    // The Virtual SL/TP master switch already holds every in-scope level in
    // the EA, this guard's TPs included -- the per-guard switch adds nothing
    // while it is on, so it is shown on and locked.
    final masterVirtual = config.virtualSlTpEffective?.enabled ?? false;
    final currency = state.currency;
    final groups = _groupsFor(state, effective, shownEnabled, shownMode, shownValue);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: Text('Manual TP Guard', style: Theme.of(context).textTheme.titleSmall)),
            const FeatureInfoIcon(
              title: 'Manual TP Guard',
              explanation:
                  'Sets the take profit on trades you open by hand in MetaTrader (desktop or phone).\n\n'
                  'Pips: the TP is placed this many pips from your entry.\n'
                  'Money: the TP is placed where the trade makes this much profit.\n\n'
                  'All your hand-opened positions on one pair and direction share ONE TP, measured from '
                  'their average entry. Add to the position and the TP moves on all of them; in Money '
                  'mode the whole group still makes the same amount at the TP.\n\n'
                  'A TP you set yourself is always kept. If the price is already past the target, no '
                  'TP is set until it comes back.\n\n'
                  'Commission and swap are not included. Trades opened from this app, by other EAs, or '
                  'held by a Rescue Hedge are never touched. It never opens or closes a trade itself '
                  'and never changes a stop loss.',
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          !connected
              ? 'Not connected — showing what the EA last reported.'
              : config.manualTpGuardSettable.isEmpty
                  ? 'This EA build reports the guard but does not accept changes.'
                  : 'Automatic take profit on trades you open by hand. Read from the EA; saved there '
                      'and kept across restarts.',
          style: muted,
        ),
        SwitchListTile(
          key: const ValueKey('manual-tp-enabled'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Set TP on hand-opened trades'),
          subtitle: Text(
            _draftEnabled != null
                ? 'Changed — not applied yet'
                : seed != null && seed.enabled != effective.enabled
                    ? 'Overridden (MT5 Inputs: ${seed.enabled ? 'on' : 'off'})'
                    : 'Per pair and direction · your own TPs are kept',
          ),
          value: shownEnabled,
          onChanged: fieldsEnabled && config.isManualTpGuardSettable('enabled')
              ? (value) => setState(() => _draftEnabled = value == effective.enabled ? null : value)
              : null,
        ),
        // Shown only when the EA lists `virtual` as settable: an older build
        // without the per-guard switch would ignore the write.
        if (config.isManualTpGuardSettable('virtual'))
          SwitchListTile(
            key: const ValueKey('manual-tp-virtual'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Keep TP virtual (not at the broker)'),
            subtitle: Text(
              masterVirtual
                  ? 'Covered by Virtual SL/TP — every TP is already held in the EA'
                  : _draftVirtual != null
                      ? 'Changed — not applied yet'
                      : seed != null && seed.virtual != effective.virtual
                          ? 'Overridden (MT5 Inputs: ${seed.virtual ? 'on' : 'off'})'
                          : 'Held in the EA · not shown on the MT5 chart or app',
            ),
            value: masterVirtual || shownVirtual,
            onChanged: fieldsEnabled && !masterVirtual
                ? (value) => setState(() => _draftVirtual = value == effective.virtual ? null : value)
                : null,
          ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: SegmentedButton<ManualTpMode>(
            key: const ValueKey('manual-tp-mode'),
            segments: const [
              ButtonSegment(value: ManualTpMode.pips, label: Text('Pips'), icon: Icon(Icons.straighten)),
              ButtonSegment(value: ManualTpMode.money, label: Text('Money'), icon: Icon(Icons.attach_money)),
            ],
            selected: {shownMode},
            onSelectionChanged: fieldsEnabled && config.isManualTpGuardSettable('mode')
                ? (selection) => setState(() {
                      final mode = selection.first;
                      _draftMode = mode == effective.mode ? null : mode;
                    })
                : null,
          ),
        ),
        ListTile(
          key: const ValueKey('manual-tp-value'),
          contentPadding: EdgeInsets.zero,
          title: Text(shownMode == ManualTpMode.money ? 'Profit per pair & direction' : 'Distance from entry'),
          subtitle: Text(_valueLine(shownMode, shownValue, currency)),
          trailing: IconButton(
            tooltip: 'Edit take profit',
            icon: const Icon(Icons.edit_outlined),
            onPressed: fieldsEnabled && config.isManualTpGuardSettable(shownMode == ManualTpMode.money ? 'money' : 'pips')
                ? () => _editValue(config, effective, shownMode)
                : null,
          ),
        ),
        if (groups.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            effective.enabled && !_hasDraft ? 'Your hand-opened trades' : 'Preview for your hand-opened trades',
            style: Theme.of(context).textTheme.labelLarge,
          ),
          for (final group in groups) _GroupRow(group: group, currency: currency),
        ],
        for (final note in config.notes)
          if (note.startsWith('manualTpGuard.'))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.info_outline, size: 14),
                  const SizedBox(width: 6),
                  Expanded(child: Text(note, style: Theme.of(context).textTheme.bodySmall)),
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
                  style: Theme.of(context).textTheme.bodySmall,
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
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              TextButton(onPressed: () => setState(_clearDraft), child: const Text('Discard')),
              const SizedBox(width: 4),
              FilledButton(
                key: const ValueKey('manual-tp-apply'),
                onPressed: () => _confirmApply(effective, groups, currency),
                child: const Text('Apply'),
              ),
            ],
          ),
        ],
      ],
    );
  }

  /// What the EA reports while the guard runs at the shown settings;
  /// otherwise the app's own preview of what those settings would do.
  List<ManualTpGroupView> _groupsFor(
    DashboardState state,
    EaManualTpGuardConfigValues effective,
    bool shownEnabled,
    ManualTpMode shownMode,
    double shownValue,
  ) {
    final basket = state.basketStatus;
    if (basket == null) return const [];
    final reported = basket.manualTpGroups;
    if (effective.enabled && !_hasDraft && reported != null) {
      return [
        for (final group in reported)
          ManualTpGroupView(
            symbol: group.symbol,
            side: group.side,
            volume: group.volume,
            avgEntry: group.avgEntry,
            takeProfit: group.tp > 0 ? group.tp : null,
            targetMoney: group.tp > 0 ? group.targetMoney : null,
            traderTpCount: group.traderTpCount,
            state: group.state,
            note: group.note,
          ),
      ];
    }
    if (!shownEnabled) return const [];
    return previewManualTpGroups(
      positions: basket.positions,
      mode: shownMode,
      value: shownValue,
      symbolInfoFor: (symbol) {
        final info = state.symbolInfoForSymbol(symbol);
        return info == null ? null : (tickValue: info.tickValue, tickSize: info.tickSize, pipSize: info.pipSize);
      },
    );
  }

  String _valueLine(ManualTpMode mode, double value, String? currency) => mode == ManualTpMode.money
      ? '${formatMoney(value, currency)} profit when the TP is hit'
      : '${_trimNumber(value)} pips from the average entry';

  Future<void> _editValue(EaConfigPayload config, EaManualTpGuardConfigValues effective, ManualTpMode mode) async {
    final isMoney = mode == ManualTpMode.money;
    final bound = config.manualTpGuardBounds[isMoney ? 'money' : 'pips'];
    final min = bound?.min ?? (isMoney ? 0.01 : 0.1);
    final max = bound?.max ?? (isMoney ? 1000000 : 10000);
    final liveValue = isMoney ? effective.money : effective.pips;
    final current = (isMoney ? _draftMoney : _draftPips) ?? liveValue;
    final controller = TextEditingController(text: _trimNumber(current));
    final result = await showDialog<double>(
      context: context,
      builder: (dialogContext) {
        String? error;
        return StatefulBuilder(
          builder: (builderContext, setDialogState) => AlertDialog(
            title: Text(isMoney ? 'Profit per pair & direction' : 'Distance from entry'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isMoney
                      ? 'Profit, in account currency, all your hand-opened trades on one pair and '
                          'direction make together when the TP is hit.'
                      : 'Pips from the average entry of your hand-opened trades on one pair and direction.',
                  style: Theme.of(builderContext).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const ValueKey('manual-tp-value-field'),
                  controller: controller,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: 'Value',
                    suffixText: isMoney ? null : 'pips',
                    helperText: 'Allowed: ${_trimNumber(min)} – ${_trimNumber(max)}',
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
                    setDialogState(() => error = 'Must be between ${_trimNumber(min)} and ${_trimNumber(max)}');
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
    setState(() {
      final draft = result == liveValue ? null : result;
      if (isMoney) {
        _draftMoney = draft;
      } else {
        _draftPips = draft;
      }
    });
  }

  Future<void> _confirmApply(
    EaManualTpGuardConfigValues effective,
    List<ManualTpGroupView> groups,
    String? currency,
  ) async {
    final turningOff = _draftEnabled == false;
    final willBeOn = _draftEnabled ?? effective.enabled;
    final mode = _draftMode ?? effective.mode;
    final value = mode == ManualTpMode.money ? (_draftMoney ?? effective.money) : (_draftPips ?? effective.pips);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final textTheme = Theme.of(dialogContext).textTheme;
        return AlertDialog(
          title: Text(turningOff ? 'Turn off the Manual TP Guard?' : 'Apply the Manual TP Guard?'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  turningOff
                      ? 'TPs the EA already set stay where they are. New hand-opened trades will not get '
                          'a TP automatically.'
                      : willBeOn
                          ? 'The EA will set the take profit on your hand-opened trades NOW, at '
                              '${_valueLine(mode, value, currency)}, per pair and direction.\n\n'
                              'TPs you set yourself are kept.'
                          : 'The new setting is saved on the EA and used when you turn the guard on.',
                  style: textTheme.bodySmall,
                ),
                if (_draftVirtual == true) ...[
                  const SizedBox(height: 12),
                  Text(
                    'The TPs this guard sets will be held inside the EA, not at the broker, and its '
                    'TPs already at the broker move into the EA at the same price. The EA closes the '
                    'trade itself when the TP is reached.\n\n'
                    '• While the MetaTrader terminal or the VPS is down, those trades have no take '
                    'profit at all.\n'
                    '• A virtual TP closes at the market price.',
                    style: textTheme.bodySmall,
                  ),
                ] else if (_draftVirtual == false) ...[
                  const SizedBox(height: 12),
                  Text(
                    'New TPs from this guard go to the broker again. TPs the EA already holds stay '
                    'in the EA until those trades close.',
                    style: textTheme.bodySmall,
                  ),
                ],
                if (willBeOn && groups.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  for (final group in groups)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(_groupSummary(group, currency), style: textTheme.bodySmall),
                    ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
            FilledButton(
              key: const ValueKey('manual-tp-confirm'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(turningOff ? 'Turn off' : 'Apply'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;

    final requestId = 'mtg-${DateTime.now().microsecondsSinceEpoch}';
    final payload = SetEaConfigPayload.manualTpGuard(
      requestId: requestId,
      enabled: _draftEnabled,
      mode: _draftMode,
      pips: _draftPips,
      money: _draftMoney,
      virtual: _draftVirtual,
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

String _groupSummary(ManualTpGroupView group, String? currency) {
  final side = group.side == OrderSide.buy ? 'BUY' : 'SELL';
  final head = '${group.symbol} $side · ${group.volume.toStringAsFixed(2)} lots';
  final kept = group.traderTpCount > 0 ? ' · ${group.traderTpCount} with your own TP' : '';
  final tp = group.takeProfit;
  if (tp == null) return '$head · TP set by the EA$kept';
  final money = group.targetMoney;
  return '$head · TP ${_trimNumber(tp)}${money == null ? '' : ' · +${formatMoney(money, currency)}'}$kept';
}

/// Up to five decimals, trailing zeros dropped (2352.95, 1.08431, 20).
String _trimNumber(double value) {
  var text = value.toStringAsFixed(5);
  text = text.replaceFirst(RegExp(r'0+$'), '');
  return text.endsWith('.') ? text.substring(0, text.length - 1) : text;
}

class _GroupRow extends StatelessWidget {
  const _GroupRow({required this.group, required this.currency});

  final ManualTpGroupView group;
  final String? currency;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final pill = switch (group.state) {
      ManualTpGroupState.beyondPrice => StatusPill(label: 'Past target', accent: tokens.brand),
      ManualTpGroupState.error => StatusPill(label: 'Not set', accent: tokens.negative),
      ManualTpGroupState.pending => StatusPill(label: 'Setting…', accent: tokens.brand),
      ManualTpGroupState.ok => StatusPill(label: 'TP set', accent: tokens.positive),
      null => null,
    };
    return Padding(
      key: ValueKey('manual-tp-group-${group.symbol}-${group.side.wireValue}'),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(_groupSummary(group, currency), style: Theme.of(context).textTheme.bodySmall)),
              if (pill != null) ...[const SizedBox(width: 6), pill],
            ],
          ),
          if (group.note != null)
            Text(
              group.note!,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: tokens.textSecondary),
            ),
        ],
      ),
    );
  }
}
