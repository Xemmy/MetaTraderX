import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/deploy_trade_zone.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/settings/selected_symbol_provider.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/format_money.dart';
import '../../../core/utils/price_format.dart';
import '../../../core/utils/trade_zone_calculator.dart';
import '../../../widgets/symbol_selector_widget.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/state/dashboard_notifier.dart';
import '../state/trade_zones_provider.dart';

/// Opens the New zone form as a full-height sheet.
Future<void> showTradeZoneSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => const TradeZoneSheet(),
  );
}

/// The New zone form, in the order the trader works through it: the range
/// (with quick fill from the live price), the stop loss, the take profit,
/// the risk, the reentries and the optional alert. Everything else is folded
/// under Advanced with defaults.
///
/// The take profit is ONE editable price. The Scalp Small / Mid / Big chips
/// only fill it in (1R / 2R / 3R from the near edge to the stop); typing over
/// it takes the number the trader wants, and the chips un-highlight.
///
/// The preview is the same maths the EA runs ([planZoneLadder]) but the EA
/// re-sizes against its own quote and refuses a ladder it cannot place whole.
class TradeZoneSheet extends ConsumerStatefulWidget {
  const TradeZoneSheet({super.key});

  @override
  ConsumerState<TradeZoneSheet> createState() => _TradeZoneSheetState();
}

class _TradeZoneSheetState extends ConsumerState<TradeZoneSheet> {
  final _lower = TextEditingController();
  final _upper = TextEditingController();
  final _sl = TextEditingController();
  final _tp = TextEditingController();
  final _risk = TextEditingController(text: '1');
  final _approach = TextEditingController(text: '20');

  DashboardNotifier? _notifier;
  String _symbol = '';
  bool _isBuy = true;
  double? _quickFill;
  double? _tpMultiple = 2;
  int _tranches = 3;
  int _reentries = 0;
  bool _alert = false;
  bool _startPaused = false;
  int _expiryHours = 0;
  bool _submitting = false;

  static const _expiryChoices = <({int hours, String label})>[
    (hours: 0, label: 'Until cancelled'),
    (hours: 24, label: '1 day'),
    (hours: 72, label: '3 days'),
    (hours: 168, label: '1 week'),
  ];

  @override
  void initState() {
    super.initState();
    _symbol = ref.read(selectedSymbolProvider) ?? '';
    _notifier = ref.read(dashboardProvider.notifier);
    if (_symbol.isNotEmpty) _notifier?.watchSymbol(_symbol);
  }

  @override
  void dispose() {
    if (_symbol.isNotEmpty) _notifier?.unwatchSymbol(_symbol);
    for (final c in [_lower, _upper, _sl, _tp, _risk, _approach]) {
      c.dispose();
    }
    super.dispose();
  }

  static double? _num(TextEditingController c) => double.tryParse(c.text.trim().replaceAll(',', '.'));

  static String _fmt(double v, int digits) => trimDecimals(v, digits);

  void _setSymbol(String symbol) {
    if (symbol == _symbol) return;
    if (_symbol.isNotEmpty) _notifier?.unwatchSymbol(_symbol);
    _symbol = symbol;
    if (symbol.isNotEmpty) {
      _notifier?.watchSymbol(symbol);
      ref.read(selectedSymbolProvider.notifier).state = symbol;
    }
    _quickFill = null;
    _lower.clear();
    _upper.clear();
    _sl.clear();
    _tp.clear();
  }

  /// Recomputes the TP from the selected chip, when one is selected.
  void _refreshTp(int digits) {
    final multiple = _tpMultiple;
    if (multiple == null) return;
    final tp = takeProfitForMultiple(
      isBuy: _isBuy,
      lower: _num(_lower) ?? 0,
      upper: _num(_upper) ?? 0,
      stopLoss: _num(_sl) ?? 0,
      multiple: multiple,
      digits: digits,
    );
    _tp.text = tp == null ? '' : _fmt(tp, digits);
  }

  void _applyQuickFill(double percent, double bid, double ask, int digits) {
    final range = quickFillRange(isBuy: _isBuy, bid: bid, ask: ask, percent: percent, digits: digits);
    setState(() {
      _quickFill = percent;
      _lower.text = _fmt(range.lower, digits);
      _upper.text = _fmt(range.upper, digits);
      _sl.text = _fmt(defaultStopLoss(isBuy: _isBuy, lower: range.lower, upper: range.upper, digits: digits), digits);
      _tpMultiple ??= 2;
      _refreshTp(digits);
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final text = context.text;
    final status = ref.watch(dashboardProvider.select((s) => s.connectionStatus));
    final balance = ref.watch(dashboardProvider.select((s) => s.balance));
    final currency = ref.watch(dashboardProvider.select((s) => s.currency));
    final tick = _symbol.isEmpty ? null : ref.watch(dashboardProvider.select((s) => s.tickForSymbol(_symbol)));
    final info = _symbol.isEmpty ? null : ref.watch(dashboardProvider.select((s) => s.symbolInfoForSymbol(_symbol)));

    final reference = tick?.ask ?? tick?.bid ?? 0;
    final digits = info?.digits ?? (reference > 0 ? guessPriceDigits(reference) : 5);
    final bid = tick?.bid;
    final ask = tick?.ask;

    final lower = _num(_lower);
    final upper = _num(_upper);
    final sl = _num(_sl);
    final tp = _num(_tp);
    final riskPercent = _num(_risk);
    final problem = validateZone(isBuy: _isBuy, lower: lower, upper: upper, stopLoss: sl, takeProfit: tp, bid: bid, ask: ask);

    final moneyPerUnit = (info != null && info.tickSize > 0) ? info.tickValue / info.tickSize : 0.0;
    ZoneLadderPlan? plan;
    if (problem == null && riskPercent != null && riskPercent > 0 && riskPercent <= 20 && balance != null && info != null) {
      plan = planZoneLadder(
        isBuy: _isBuy,
        lower: lower!,
        upper: upper!,
        stopLoss: sl!,
        tranches: _tranches,
        balance: balance,
        riskPercent: riskPercent,
        moneyPerPriceUnit: moneyPerUnit,
        volumeStep: info.volumeStep,
        volumeMin: info.volumeMin,
        volumeMax: info.volumeMax,
        digits: digits,
      );
    }
    final riskProblem = riskPercent == null || riskPercent <= 0 ? 'Enter the risk.' : (riskPercent > 20 ? 'Risk can be at most 20%.' : null);
    final blocker = _symbol.isEmpty
        ? 'Choose a symbol.'
        : (problem ?? riskProblem ?? (plan == null ? 'Waiting for the account balance and symbol details.' : plan.issue));
    final connected = status == WebSocketConnectionStatus.connected;
    final canPlace = blocker == null && connected && !_submitting;
    final sideColor = _isBuy ? tokens.positive : tokens.negative;
    final budgetMoney = (balance ?? 0) * (riskPercent ?? 0) / 100;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: ListView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        children: [
          Row(
            children: [
              Expanded(child: Text('New zone', style: text.titleLarge)),
              IconButton(onPressed: () => Navigator.of(context).pop(), icon: const Icon(Icons.close)),
            ],
          ),
          SymbolSelectorWidget(
            selected: _symbol.isEmpty ? const [] : [_symbol],
            onSelectionChanged: (symbols) => setState(() => _setSymbol(symbols.isEmpty ? '' : symbols.first)),
          ),
          const SizedBox(height: AppSpacing.md),
          SegmentedButton<bool>(
            key: const ValueKey('zone-side'),
            segments: const [
              ButtonSegment(value: true, label: Text('Buy zone')),
              ButtonSegment(value: false, label: Text('Sell zone')),
            ],
            selected: {_isBuy},
            showSelectedIcon: false,
            onSelectionChanged: (s) {
              _isBuy = s.first;
              if (_quickFill != null && bid != null && ask != null) {
                // Re-place the range on the other side of the market.
                _applyQuickFill(_quickFill!, bid, ask, digits);
              } else {
                setState(() {});
              }
            },
          ),
          const SizedBox(height: AppSpacing.lg),

          // 1. Zone range + quick fill
          Text('Zone range', style: text.titleSmall),
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: [
              Expanded(child: _priceField(_lower, 'From', const ValueKey('zone-lower'), digits)),
              const SizedBox(width: AppSpacing.md),
              Expanded(child: _priceField(_upper, 'To', const ValueKey('zone-upper'), digits)),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('Quick fill', style: text.bodySmall?.copyWith(color: tokens.textSecondary)),
              for (final p in kZoneQuickFillPercents)
                ChoiceChip(
                  key: ValueKey('zone-qf-$p'),
                  label: Text('${p == p.roundToDouble() ? p.toStringAsFixed(0) : p}%'),
                  selected: _quickFill == p,
                  onSelected: (bid == null || ask == null) ? null : (_) => _applyQuickFill(p, bid, ask, digits),
                ),
            ],
          ),
          if (_symbol.isNotEmpty && (bid == null || ask == null))
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: Text('Waiting for a live price for $_symbol. Quick fill needs one.', style: text.bodySmall?.copyWith(color: tokens.textSecondary)),
            ),
          if (bid != null && ask != null)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: Text('$_symbol  ${_fmt(bid, digits)} / ${_fmt(ask, digits)}', style: text.bodySmall?.copyWith(color: tokens.textSecondary)),
            ),
          const SizedBox(height: AppSpacing.lg),

          // 2. SL
          Text('SL', style: text.titleSmall),
          const SizedBox(height: AppSpacing.sm),
          _priceField(_sl, 'Stop loss price', const ValueKey('zone-sl'), digits, onChanged: (_) => setState(() => _refreshTp(digits))),
          const SizedBox(height: AppSpacing.lg),

          // 3. TP: Scalp Small / Mid / Big fill the one editable field
          Text('TP', style: text.titleSmall),
          const SizedBox(height: AppSpacing.sm),
          _priceField(
            _tp,
            'Take profit price',
            const ValueKey('zone-tp'),
            digits,
            onChanged: (_) => setState(() => _tpMultiple = null),
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            children: [
              for (final preset in kZoneTpPresets)
                ChoiceChip(
                  key: ValueKey('zone-tp-${preset.multiple.toStringAsFixed(0)}'),
                  label: Text('${preset.label} ${preset.multiple.toStringAsFixed(0)}R'),
                  selected: _tpMultiple == preset.multiple,
                  onSelected: (_) => setState(() {
                    _tpMultiple = preset.multiple;
                    _refreshTp(digits);
                  }),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),

          // 4. Risk
          Text('Risk', style: text.titleSmall),
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: [
              SizedBox(
                width: 96,
                child: TextField(
                  key: const ValueKey('zone-risk'),
                  controller: _risk,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(suffixText: '%', isDense: true),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              for (final r in const [0.5, 1.0, 2.0]) ...[
                ChoiceChip(
                  key: ValueKey('zone-risk-$r'),
                  label: Text('$r%'.replaceAll('.0%', '%')),
                  selected: riskPercent == r,
                  onSelected: (_) => setState(() => _risk.text = r == r.roundToDouble() ? r.toStringAsFixed(0) : '$r'),
                ),
                const SizedBox(width: AppSpacing.xs),
              ],
              Expanded(
                child: Text(
                  riskPercent == null ? '' : '= ${formatMoney(budgetMoney, currency)}',
                  textAlign: TextAlign.end,
                  style: text.bodySmall?.copyWith(color: tokens.textSecondary),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),

          // Reentries (scalping)
          _stepperRow(
            title: 'Reentries',
            subtitle: 'Re-place the same limits after each take profit. A stop loss ends the zone.',
            value: _reentries,
            min: 0,
            max: 5,
            keyPrefix: 'zone-reentries',
            onChanged: (v) => setState(() => _reentries = v),
          ),
          const SizedBox(height: AppSpacing.md),

          // 5. Alert (optional)
          SwitchListTile(
            key: const ValueKey('zone-alert'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Alert me'),
            subtitle: const Text('Notify when price gets close and when a limit fills. Never changes what is sent.'),
            value: _alert,
            onChanged: (v) => setState(() => _alert = v),
          ),

          ExpansionTile(
            key: const ValueKey('zone-advanced'),
            tilePadding: EdgeInsets.zero,
            title: const Text('Advanced'),
            children: [
              _stepperRow(
                title: 'Limit orders (legs)',
                subtitle: 'Spread evenly from the near edge down the zone.',
                value: _tranches,
                min: 1,
                max: 5,
                keyPrefix: 'zone-legs',
                onChanged: (v) => setState(() => _tranches = v),
              ),
              Row(
                children: [
                  const Expanded(child: Text('Alert when within')),
                  SizedBox(
                    width: 96,
                    child: TextField(
                      key: const ValueKey('zone-approach'),
                      controller: _approach,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(suffixText: 'pips', isDense: true),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              DropdownButtonFormField<int>(
                key: const ValueKey('zone-expiry'),
                initialValue: _expiryHours,
                decoration: const InputDecoration(labelText: 'Expires'),
                items: [for (final c in _expiryChoices) DropdownMenuItem(value: c.hours, child: Text(c.label))],
                onChanged: (v) => setState(() => _expiryHours = v ?? 0),
              ),
              SwitchListTile(
                key: const ValueKey('zone-start-paused'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Start paused'),
                subtitle: const Text('Create the zone without placing orders until you resume it.'),
                value: _startPaused,
                onChanged: (v) => setState(() => _startPaused = v),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),

          // Ladder preview
          if (plan != null && plan.legs.isNotEmpty) ...[
            Text('Limit orders', style: text.titleSmall),
            const SizedBox(height: AppSpacing.xs),
            for (var i = 0; i < plan.legs.length; i++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  children: [
                    Expanded(child: Text('${_isBuy ? 'Buy' : 'Sell'} limit ${_fmt(plan.legs[i].price, digits)}', style: text.bodySmall)),
                    Text('${plan.legs[i].lots.toStringAsFixed(2)} lots', style: text.bodySmall),
                    SizedBox(width: 84, child: Text(formatMoney(plan.legs[i].riskMoney, currency), textAlign: TextAlign.end, style: text.bodySmall)),
                  ],
                ),
              ),
            const Divider(),
            Row(
              children: [
                Expanded(child: Text('Total if the stop is hit', style: text.bodySmall?.copyWith(fontWeight: FontWeight.w600))),
                Text('${formatMoney(plan.totalRisk, currency)} of ${formatMoney(plan.budget, currency)}', key: const ValueKey('zone-total'), style: text.bodySmall),
              ],
            ),
            if (_reentries > 0)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xs),
                child: Text(
                  'Up to $_reentries reentr${_reentries == 1 ? 'y' : 'ies'} after take profit. Only one ladder is live at a time, so risk never exceeds ${formatMoney(plan.budget, currency)}.',
                  style: text.bodySmall?.copyWith(color: tokens.textSecondary),
                ),
              ),
          ],
          if (blocker != null && _symbol.isNotEmpty && (lower != null || upper != null))
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.sm),
              child: Text(blocker, key: const ValueKey('zone-problem'), style: text.bodySmall?.copyWith(color: tokens.negative)),
            ),
          const SizedBox(height: AppSpacing.lg),
          FilledButton(
            key: const ValueKey('zone-place'),
            style: FilledButton.styleFrom(backgroundColor: sideColor, foregroundColor: tokens.onBrand),
            onPressed: canPlace ? () => _place(context, plan!, currency) : null,
            child: Text(
              !connected
                  ? 'Not connected'
                  : blocker != null
                      ? 'Fill in the zone'
                      : 'Place ${_isBuy ? 'BUY' : 'SELL'} zone · risk ${formatMoney(plan!.totalRisk, currency)}',
            ),
          ),
        ],
      ),
    );
  }

  Widget _priceField(TextEditingController controller, String label, Key key, int digits, {ValueChanged<String>? onChanged}) {
    return TextField(
      key: key,
      controller: controller,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(labelText: label, isDense: true),
      onChanged: (value) {
        if (onChanged != null) {
          onChanged(value);
        } else {
          setState(() {
            // Typing a range by hand ends the quick fill's claim on it, and a
            // selected TP chip follows the new range.
            if (identical(controller, _lower) || identical(controller, _upper)) {
              _quickFill = null;
              _refreshTp(digits);
            }
          });
        }
      },
    );
  }

  Widget _stepperRow({
    required String title,
    required String subtitle,
    required int value,
    required int min,
    required int max,
    required String keyPrefix,
    required ValueChanged<int> onChanged,
  }) {
    final text = context.text;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title),
              Text(subtitle, style: text.bodySmall?.copyWith(color: context.tokens.textSecondary)),
            ],
          ),
        ),
        IconButton(key: ValueKey('$keyPrefix-down'), onPressed: value > min ? () => onChanged(value - 1) : null, icon: const Icon(Icons.remove_circle_outline)),
        SizedBox(width: 24, child: Text('$value', key: ValueKey('$keyPrefix-value'), textAlign: TextAlign.center)),
        IconButton(key: ValueKey('$keyPrefix-up'), onPressed: value < max ? () => onChanged(value + 1) : null, icon: const Icon(Icons.add_circle_outline)),
      ],
    );
  }

  Future<void> _place(BuildContext context, ZoneLadderPlan plan, String? currency) async {
    final lower = _num(_lower)!;
    final upper = _num(_upper)!;
    final sl = _num(_sl)!;
    final tp = _num(_tp)!;
    final risk = _num(_risk)!;
    final side = _isBuy ? 'Buy' : 'Sell';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Place $side zone $_symbol?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${plan.legs.length} limit order${plan.legs.length == 1 ? '' : 's'} between ${trimDecimals(lower, 6)} and ${trimDecimals(upper, 6)}'),
            Text('Stop loss ${trimDecimals(sl, 6)} · take profit ${trimDecimals(tp, 6)}'),
            Text('Risk if every order hits the stop: ${formatMoney(plan.totalRisk, currency)} (${trimDecimals(risk, 2)}%)'),
            if (_reentries > 0) Text('Up to $_reentries reentries after a take profit.'),
            const SizedBox(height: AppSpacing.sm),
            const Text('The orders rest at your broker and keep working if MT5 is closed.'),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: Text('Place $side zone')),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;

    setState(() => _submitting = true);
    final accountId = ref.read(dashboardProvider).selectedAccountId;
    final approach = _num(_approach);
    final payload = DeployTradeZonePayload(
      zoneId: newTradeZoneId(),
      symbol: _symbol,
      isBuy: _isBuy,
      lowerPrice: lower,
      upperPrice: upper,
      stopLoss: sl,
      takeProfit: tp,
      totalRiskPercent: double.parse(risk.toStringAsFixed(2)),
      tranches: _tranches,
      reentries: _reentries,
      alert: _alert,
      approachPips: _alert && approach != null && approach > 0 ? approach : null,
      expiresAt: _expiryHours > 0 ? DateTime.now().toUtc().millisecondsSinceEpoch + _expiryHours * 3600 * 1000 : null,
      startPaused: _startPaused,
    );
    final sent = ref.read(tradeZonesProvider.notifier).deploy(accountId, payload);
    if (!context.mounted) return;
    setState(() => _submitting = false);
    if (sent) {
      Navigator.of(context).pop();
    } else {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Not connected to the bridge')));
    }
  }
}

/// A zone id the bridge's schema accepts (`tz-` + 1..61 of `[A-Za-z0-9_-]`):
/// the time in base 36 plus a random suffix, so two taps never collide.
String newTradeZoneId() {
  final stamp = DateTime.now().millisecondsSinceEpoch.toRadixString(36);
  final suffix = math.Random.secure().nextInt(1 << 24).toRadixString(36);
  return 'tz-$stamp-$suffix';
}
