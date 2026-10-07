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
import '../../../widgets/status_pill.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/state/dashboard_state.dart';
import '../../dashboard/widgets/feature_info_icon.dart';

/// One row of the Manual Risk Guard card: a symbol + side group of
/// hand-opened positions and the stop it gets (or would get).
class ManualRiskGroupView {
  const ManualRiskGroupView({
    required this.symbol,
    required this.side,
    required this.volume,
    required this.avgEntry,
    this.stopLoss,
    this.riskMoney,
    this.state,
    this.note,
  });

  final String symbol;
  final OrderSide side;
  final double volume;
  final double avgEntry;

  /// Null when the app can't preview it (no tick value for the symbol yet) --
  /// the EA computes it anyway once the guard is on.
  final double? stopLoss;
  final double? riskMoney;

  /// Set only on rows the EA reported; a preview has no state yet.
  final ManualRiskGroupState? state;
  final String? note;
}

/// Groups the account's hand-opened positions by symbol + side and previews
/// the stop [riskPercent] would give each, with [ManualRiskSlCalculator] --
/// the same formula the EA runs. Used before the guard is on (or before a new
/// percent is applied), when the EA isn't reporting groups for that percent.
List<ManualRiskGroupView> previewManualRiskGroups({
  required List<BasketPosition> positions,
  required double riskPercent,
  required double? balance,
  required SymbolInfoLookup symbolInfoFor,
}) {
  final legsByGroup = <(String, OrderSide), List<ManualRiskLeg>>{};
  for (final position in positions) {
    final side = position.direction;
    final volume = position.volume;
    final open = position.openPrice;
    if (!position.isHandOpened || side == null || volume == null || open == null) continue;
    legsByGroup.putIfAbsent((position.symbol, side), () => []).add(ManualRiskLeg(volume: volume, openPrice: open));
  }

  final views = <ManualRiskGroupView>[];
  legsByGroup.forEach((key, legs) {
    final (symbol, side) = key;
    final volume = legs.fold<double>(0, (sum, leg) => sum + leg.volume);
    final avg = volume > 0 ? legs.fold<double>(0, (sum, leg) => sum + leg.volume * leg.openPrice) / volume : 0.0;
    final info = symbolInfoFor(symbol);
    final result = (info == null || balance == null)
        ? null
        : ManualRiskSlCalculator.compute(
            legs: legs,
            side: side,
            balance: balance,
            riskPercent: riskPercent,
            tickValue: info.tickValue,
            tickSize: info.tickSize,
          );
    views.add(ManualRiskGroupView(
      symbol: symbol,
      side: side,
      volume: volume,
      avgEntry: avg,
      stopLoss: result?.stopLoss,
      riskMoney: result?.budgetMoney,
    ));
  });
  views.sort((a, b) => a.symbol == b.symbol ? a.side.index.compareTo(b.side.index) : a.symbol.compareTo(b.symbol));
  return views;
}

/// Above this percent the card warns in red and Apply needs an explicit
/// "I understand" before it can be confirmed. The EA accepts up to 100.
const double kManualRiskHighPercent = 25;

/// Looks up a symbol's tick value/size, as [DashboardState.symbolInfoForSymbol] does.
typedef SymbolInfoLookup = ({double tickValue, double tickSize})? Function(String symbol);

/// Settings -> EA Tuning -> Manual Risk Guard: automatic SL on positions
/// opened by hand (mt5_ea/ManualRiskGuard.mqh), written through
/// SET_EA_CONFIG's `manualRiskGuard` group.
///
/// Same honesty rules as the other EA Tuning cards: values are only ever what
/// the EA last reported, edits sit in a local draft until Apply is confirmed,
/// and a write settles only on the EA_CONFIG that echoes its requestId.
///
/// Unlike the others, enabling this acts on open positions straight away --
/// it writes stops to every hand-opened trade, and a group already losing
/// more than the budget gets a stop right next to the price. The Apply
/// confirmation says exactly that and lists what it will do.
class ManualRiskGuardSection extends ConsumerStatefulWidget {
  const ManualRiskGuardSection({super.key});

  @override
  ConsumerState<ManualRiskGuardSection> createState() => _ManualRiskGuardSectionState();
}

class _ManualRiskGuardSectionState extends ConsumerState<ManualRiskGuardSection> {
  bool? _draftEnabled;
  double? _draftPercent;
  bool? _draftVirtual;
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
    final effective = config?.manualRiskGuardEffective;
    final seed = config?.manualRiskGuardSeed;
    final muted = Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.outline);

    if (_pendingRequestId != null && config?.requestId == _pendingRequestId) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _pendingTimeout?.cancel();
        setState(() {
          _pendingRequestId = null;
          _timedOut = false;
          _draftEnabled = null;
          _draftPercent = null;
          _draftVirtual = null;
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
                  ? 'Not connected — the EA reports the Manual Risk Guard once the bridge is up.'
                  : 'This EA build has no Manual Risk Guard. Update mt5_ea/ (3.60 or later), recompile '
                      'and re-attach it to use automatic stops on hand-opened trades.',
              style: muted,
            ),
          ),
        ],
      );
    }

    final readOnly = !connected || config.manualRiskGuardSettable.isEmpty;
    final fieldsEnabled = !readOnly && _pendingRequestId == null;
    final bound = config.manualRiskGuardBounds['riskPercent'];
    final minPercent = bound?.min ?? 0.01;
    final maxPercent = bound?.max ?? 100;
    final shownEnabled = _draftEnabled ?? effective.enabled;
    final shownPercent = _draftPercent ?? effective.riskPercent;
    final balance = state.balance;
    final currency = state.currency;
    final draftCount =
        (_draftEnabled != null ? 1 : 0) + (_draftPercent != null ? 1 : 0) + (_draftVirtual != null ? 1 : 0);
    final shownVirtual = _draftVirtual ?? effective.virtual;
    // The Virtual SL/TP master switch already holds every in-scope level in
    // the EA, this guard's stops included -- the per-guard switch adds nothing
    // while it is on, so it is shown on and locked.
    final masterVirtual = config.virtualSlTpEffective?.enabled ?? false;
    final groups = _groupsFor(state, effective, shownEnabled, shownPercent);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                'Manual Risk Guard',
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            const FeatureInfoIcon(
              title: 'Manual Risk Guard',
              explanation:
                  'Sets the stop loss on trades you open by hand in MetaTrader (desktop or phone) so '
                  'each pair and direction risks at most this percent of your balance.\n\n'
                  'All your hand-opened positions on one pair and direction share ONE stop. Open 0.01 '
                  'and the stop is placed for 0.01; add 0.50 and the EA adds them together and moves '
                  'the stop on both so the total risk is still the same percent. Close the 0.50 and '
                  'the stop widens back.\n\n'
                  'If you move a stop closer yourself, it is kept. If you move it further away, it is '
                  'pulled back to the limit.\n\n'
                  'If a trade is already losing more than the limit, the stop is set as close to the '
                  'price as your broker allows -- that trade will most likely close soon, at a loss a '
                  'little above the limit.\n\n'
                  'Commission and swap are not included. Trades opened from this app, by other EAs, or '
                  'held by a Rescue Hedge are never touched. It never opens or closes a trade itself.',
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          !connected
              ? 'Not connected — showing what the EA last reported.'
              : config.manualRiskGuardSettable.isEmpty
                  ? 'This EA build reports the guard but does not accept changes.'
                  : 'Automatic stop loss on trades you open by hand. Read from the EA; saved there '
                      'and kept across restarts.',
          style: muted,
        ),
        SwitchListTile(
          key: const ValueKey('manual-risk-enabled'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Set SL on hand-opened trades'),
          subtitle: Text(
            _draftEnabled != null
                ? 'Changed — not applied yet'
                : seed != null && seed.enabled != effective.enabled
                    ? 'Overridden (MT5 Inputs: ${seed.enabled ? 'on' : 'off'})'
                    : 'Per pair and direction',
          ),
          value: shownEnabled,
          onChanged: fieldsEnabled && config.isManualRiskGuardSettable('enabled')
              ? (value) => setState(() => _draftEnabled = value == effective.enabled ? null : value)
              : null,
        ),
        // Shown only when the EA lists `virtual` as settable: an older build
        // without the per-guard switch would ignore the write.
        if (config.isManualRiskGuardSettable('virtual'))
          SwitchListTile(
            key: const ValueKey('manual-risk-virtual'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Keep SL virtual (not at the broker)'),
            subtitle: Text(
              masterVirtual
                  ? 'Covered by Virtual SL/TP — every SL is already held in the EA'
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
        ListTile(
          key: const ValueKey('manual-risk-percent'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Risk per pair & direction'),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_percentLine(shownPercent, balance, currency)),
              if (shownPercent > kManualRiskHighPercent)
                Text(
                  _highRiskLine(shownPercent, balance, currency),
                  key: const ValueKey('manual-risk-high-warning'),
                  style: TextStyle(color: context.tokens.negative, fontWeight: FontWeight.w600),
                ),
            ],
          ),
          trailing: IconButton(
            tooltip: 'Edit risk percent',
            icon: const Icon(Icons.edit_outlined),
            onPressed: fieldsEnabled && config.isManualRiskGuardSettable('riskPercent')
                ? () => _editPercent(minPercent, maxPercent, effective.riskPercent)
                : null,
          ),
        ),
        if (groups.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            effective.enabled && _draftEnabled == null && _draftPercent == null
                ? 'Your hand-opened trades'
                : 'Preview for your hand-opened trades',
            style: Theme.of(context).textTheme.labelLarge,
          ),
          for (final group in groups) _GroupRow(group: group, currency: currency),
        ],
        for (final note in config.notes)
          if (note.startsWith('manualRiskGuard.'))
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
        if (draftCount > 0 && _pendingRequestId == null) ...[
          const Divider(height: 20),
          Row(
            children: [
              Expanded(
                child: Text(
                  '$draftCount change${draftCount == 1 ? '' : 's'} pending',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              TextButton(
                onPressed: () => setState(() {
                  _draftEnabled = null;
                  _draftPercent = null;
                  _draftVirtual = null;
                }),
                child: const Text('Discard'),
              ),
              const SizedBox(width: 4),
              FilledButton(
                key: const ValueKey('manual-risk-apply'),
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
  List<ManualRiskGroupView> _groupsFor(
    DashboardState state,
    EaManualRiskGuardConfigValues effective,
    bool shownEnabled,
    double shownPercent,
  ) {
    final basket = state.basketStatus;
    if (basket == null) return const [];
    final reported = basket.manualRiskGroups;
    final showingLive = effective.enabled && _draftEnabled == null && _draftPercent == null;
    if (showingLive && reported != null) {
      return [
        for (final group in reported)
          ManualRiskGroupView(
            symbol: group.symbol,
            side: group.side,
            volume: group.volume,
            avgEntry: group.avgEntry,
            stopLoss: group.sl > 0 ? group.sl : null,
            riskMoney: group.riskMoney,
            state: group.state,
            note: group.note,
          ),
      ];
    }
    if (!shownEnabled) return const [];
    return previewManualRiskGroups(
      positions: basket.positions,
      riskPercent: shownPercent,
      balance: state.balance,
      symbolInfoFor: (symbol) {
        final info = state.symbolInfoForSymbol(symbol);
        return info == null ? null : (tickValue: info.tickValue, tickSize: info.tickSize);
      },
    );
  }

  String _percentLine(double percent, double? balance, String? currency) {
    final pct = '${percent.toStringAsFixed(2)}%';
    if (balance == null || balance <= 0) return pct;
    return '$pct  ≈ ${formatMoney(balance * percent / 100, currency)} of ${formatMoney(balance, currency)} balance';
  }

  String _highRiskLine(double percent, double? balance, String? currency) {
    final money = balance == null || balance <= 0 ? '' : ' (≈ ${formatMoney(balance * percent / 100, currency)})';
    return 'High risk: one pair and direction can lose ${percent.toStringAsFixed(2)}% of your balance$money.';
  }

  Future<void> _editPercent(double minPercent, double maxPercent, double liveValue) async {
    final controller = TextEditingController(text: (_draftPercent ?? liveValue).toStringAsFixed(2));
    final result = await showDialog<double>(
      context: context,
      builder: (dialogContext) {
        String? error;
        return StatefulBuilder(
          builder: (builderContext, setDialogState) => AlertDialog(
            title: const Text('Risk per pair & direction'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Percent of your balance each pair and direction may lose if its stop is hit.',
                  style: Theme.of(builderContext).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const ValueKey('manual-risk-percent-field'),
                  controller: controller,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: 'Value',
                    suffixText: '%',
                    helperText: 'Allowed: ${minPercent.toStringAsFixed(2)} – ${maxPercent.toStringAsFixed(2)}',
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
                  if (parsed < minPercent || parsed > maxPercent) {
                    setDialogState(() => error =
                        'Must be between ${minPercent.toStringAsFixed(2)} and ${maxPercent.toStringAsFixed(2)}');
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
    setState(() => _draftPercent = result == liveValue ? null : result);
  }

  Future<void> _confirmApply(
    EaManualRiskGuardConfigValues effective,
    List<ManualRiskGroupView> groups,
    String? currency,
  ) async {
    final turningOff = _draftEnabled == false;
    final willBeOn = _draftEnabled ?? effective.enabled;
    final percent = _draftPercent ?? effective.riskPercent;
    final highRisk = willBeOn && percent > kManualRiskHighPercent;
    final balance = ref.read(dashboardProvider).balance;
    var acknowledged = false;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(builder: (dialogContext, setDialogState) {
        final textTheme = Theme.of(dialogContext).textTheme;
        return AlertDialog(
          title: Text(turningOff ? 'Turn off the Manual Risk Guard?' : 'Apply the Manual Risk Guard?'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  turningOff
                      ? 'Stops the EA already set stay where they are. New hand-opened trades will '
                          'not get a stop automatically.'
                      : 'The EA will set the stop loss on your hand-opened trades NOW, at '
                          '${percent.toStringAsFixed(2)}% of balance per pair and direction.\n\n'
                          'A trade already losing more than that gets its stop as close to the price '
                          'as your broker allows, and will most likely close soon.',
                  style: textTheme.bodySmall,
                ),
                if (highRisk) ...[
                  const SizedBox(height: 12),
                  Text(
                    _highRiskLine(percent, balance, currency),
                    style: textTheme.bodySmall?.copyWith(color: dialogContext.tokens.negative, fontWeight: FontWeight.w600),
                  ),
                  CheckboxListTile(
                    key: const ValueKey('manual-risk-high-ack'),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    dense: true,
                    value: acknowledged,
                    onChanged: (value) => setDialogState(() => acknowledged = value ?? false),
                    title: const Text('I understand this much of my balance is at risk'),
                  ),
                ],
                if (_draftVirtual == true) ...[
                  const SizedBox(height: 12),
                  Text(
                    'The stops this guard sets will be held inside the EA, not at the broker, and its '
                    'stops already at the broker move into the EA at the same price. The EA closes the '
                    'trade itself when the stop is reached.\n\n'
                    '• While the MetaTrader terminal or the VPS is down, those trades have no stop '
                    'at all.\n'
                    '• A virtual stop closes at the market price, so a gap can fill worse than a '
                    'broker stop would.',
                    style: textTheme.bodySmall,
                  ),
                ] else if (_draftVirtual == false) ...[
                  const SizedBox(height: 12),
                  Text(
                    'New stops from this guard go to the broker again. Stops the EA already holds stay '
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
              key: const ValueKey('manual-risk-confirm'),
              onPressed: highRisk && !acknowledged ? null : () => Navigator.of(dialogContext).pop(true),
              child: Text(turningOff ? 'Turn off' : 'Apply'),
            ),
          ],
        );
      }),
    );
    if (confirmed != true || !mounted) return;

    final requestId = 'mrg-${DateTime.now().microsecondsSinceEpoch}';
    final payload = SetEaConfigPayload.manualRiskGuard(
      requestId: requestId,
      enabled: _draftEnabled,
      riskPercent: _draftPercent,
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

String _groupSummary(ManualRiskGroupView group, String? currency) {
  final side = group.side == OrderSide.buy ? 'BUY' : 'SELL';
  final head = '${group.symbol} $side · ${group.volume.toStringAsFixed(2)} lots';
  final sl = group.stopLoss;
  if (sl == null) return '$head · SL set by the EA';
  final risk = group.riskMoney;
  return '$head · SL ${_trimPrice(sl)}${risk == null ? '' : ' · risk ${formatMoney(risk, currency)}'}';
}

/// Up to five decimals, trailing zeros dropped (2352.95, 1.08431).
String _trimPrice(double price) {
  var text = price.toStringAsFixed(5);
  text = text.replaceFirst(RegExp(r'0+$'), '');
  return text.endsWith('.') ? text.substring(0, text.length - 1) : text;
}

class _GroupRow extends StatelessWidget {
  const _GroupRow({required this.group, required this.currency});

  final ManualRiskGroupView group;
  final String? currency;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final state = group.state;
    final pill = switch (state) {
      ManualRiskGroupState.overBudget => StatusPill(label: 'Over budget', accent: tokens.negative),
      ManualRiskGroupState.error => StatusPill(label: 'Not set', accent: tokens.negative),
      ManualRiskGroupState.pending => StatusPill(label: 'Setting…', accent: tokens.brand),
      ManualRiskGroupState.ok => StatusPill(label: 'Protected', accent: tokens.positive),
      null => null,
    };
    return Padding(
      key: ValueKey('manual-risk-group-${group.symbol}-${group.side.wireValue}'),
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
