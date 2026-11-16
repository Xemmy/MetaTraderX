import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/trading_plan.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import '../../../widgets/notice_banner.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../state/trading_plan_provider.dart';
import '../widgets/plan_status_strip.dart';

/// A starting point the trader can load and then edit. Nothing here is a
/// recommendation of what any one trader should risk.
class PlanPreset {
  const PlanPreset(this.label, this.rules);

  final String label;
  final TradingPlanRules rules;
}

const List<PlanPreset> kPlanPresets = [
  PlanPreset(
    'Conservative',
    TradingPlanRules(
      dailyLossLimitPercent: 1,
      weeklyLossLimitPercent: 3,
      maxEntriesPerDay: 5,
      cooldownAfterLosses: 2,
      cooldownMinutes: 30,
      maxRiskPerOrderPercent: 0.5,
    ),
  ),
  PlanPreset(
    'Standard',
    TradingPlanRules(
      dailyLossLimitPercent: 2,
      weeklyLossLimitPercent: 5,
      maxEntriesPerDay: 8,
      cooldownAfterLosses: 3,
      cooldownMinutes: 30,
      maxRiskPerOrderPercent: 1,
    ),
  ),
  PlanPreset('Prop-firm style', TradingPlanRules(dailyLossLimitPercent: 5, maxRiskPerOrderPercent: 1)),
];

/// "2,5" and "2.5" both read as 2.5; anything else is null.
double? parsePlanNumber(String text) => double.tryParse(text.trim().replaceAll(',', '.'));

String _trim(num value) {
  final s = value.toString();
  return s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
}

/// Sets the selected account's trading plan: the trader's own limits, kept
/// and enforced on the bridge. Each rule can only refuse a new entry.
class TradingPlanScreen extends ConsumerStatefulWidget {
  const TradingPlanScreen({super.key});

  @override
  ConsumerState<TradingPlanScreen> createState() => _TradingPlanScreenState();
}

class _TradingPlanScreenState extends ConsumerState<TradingPlanScreen> {
  final _dailyLoss = TextEditingController();
  final _weeklyLoss = TextEditingController();
  final _maxEntries = TextEditingController();
  final _cooldownLosses = TextEditingController();
  final _cooldownMinutes = TextEditingController();
  final _riskPerOrder = TextEditingController();
  final _profitTarget = TextEditingController();
  final _giveBack = TextEditingController();

  bool _hoursOn = false;
  Set<int> _hoursDays = {1, 2, 3, 4, 5};
  int _hoursStart = 8 * 60;
  int _hoursEnd = 17 * 60;
  bool _commitment = true;

  /// The account whose plan was last loaded into the fields, so a fresh
  /// state from the bridge does not overwrite what the trader is typing.
  String? _loadedFor;
  String? _error;

  @override
  void dispose() {
    for (final c in [_dailyLoss, _weeklyLoss, _maxEntries, _cooldownLosses, _cooldownMinutes, _riskPerOrder, _profitTarget, _giveBack]) {
      c.dispose();
    }
    super.dispose();
  }

  void _load(TradingPlanRules rules, {bool? commitment}) {
    _dailyLoss.text = rules.dailyLossLimitPercent == null ? '' : _trim(rules.dailyLossLimitPercent!);
    _weeklyLoss.text = rules.weeklyLossLimitPercent == null ? '' : _trim(rules.weeklyLossLimitPercent!);
    _maxEntries.text = rules.maxEntriesPerDay?.toString() ?? '';
    _cooldownLosses.text = rules.cooldownAfterLosses?.toString() ?? '';
    _cooldownMinutes.text = rules.cooldownMinutes?.toString() ?? '';
    _riskPerOrder.text = rules.maxRiskPerOrderPercent == null ? '' : _trim(rules.maxRiskPerOrderPercent!);
    _profitTarget.text = rules.profitTargetPercent == null ? '' : _trim(rules.profitTargetPercent!);
    _giveBack.text = rules.profitGiveBackPercent == null ? '' : _trim(rules.profitGiveBackPercent!);
    final windows = rules.tradingHours;
    _hoursOn = windows != null && windows.isNotEmpty;
    if (_hoursOn) {
      _hoursDays = windows!.first.days.toSet();
      _hoursStart = windows.first.start;
      _hoursEnd = windows.first.end;
    }
    if (commitment != null) _commitment = commitment;
  }

  /// Reads the fields into rules, or sets [_error] and returns null. The
  /// ranges match the bridge's schema, so a value it would reject is caught
  /// here with a sentence instead of coming back as a refused message.
  TradingPlanRules? _read() {
    String? problem;
    double? percent(TextEditingController c, String name, double max) {
      if (c.text.trim().isEmpty) return null;
      final v = parsePlanNumber(c.text);
      if (v == null || v <= 0 || v > max) problem ??= '$name must be above 0 and at most ${_trim(max)}.';
      return v;
    }

    int? whole(TextEditingController c, String name, int max) {
      if (c.text.trim().isEmpty) return null;
      final v = int.tryParse(c.text.trim());
      if (v == null || v < 1 || v > max) problem ??= '$name must be a whole number from 1 to $max.';
      return v;
    }

    final daily = percent(_dailyLoss, 'Daily loss limit', 50);
    final weekly = percent(_weeklyLoss, 'Weekly loss limit', 80);
    final entries = whole(_maxEntries, 'Entries per day', 500);
    final losses = whole(_cooldownLosses, 'Losing orders before a pause', 20);
    final minutes = whole(_cooldownMinutes, 'Pause minutes', 1440);
    final risk = percent(_riskPerOrder, 'Risk per order', 20);
    final target = percent(_profitTarget, 'Day profit target', 100);
    final giveBack = percent(_giveBack, 'Give-back', 100);

    if ((losses == null) != (minutes == null)) {
      problem ??= 'For a pause after losses, fill in both the number of losses and the minutes.';
    }
    if (giveBack != null && giveBack < 1) problem ??= 'Give-back must be at least 1.';
    if (giveBack != null && target == null) problem ??= 'A give-back needs a day profit target.';
    if (_hoursOn && _hoursDays.isEmpty) problem ??= 'Choose at least one day for trading hours.';
    if (_hoursOn && _hoursStart >= _hoursEnd) {
      problem ??= 'Trading hours must end after they start. A session across midnight is not supported here yet.';
    }
    if (problem != null) {
      setState(() => _error = problem);
      return null;
    }
    return TradingPlanRules(
      dailyLossLimitPercent: daily,
      weeklyLossLimitPercent: weekly,
      maxEntriesPerDay: entries,
      cooldownAfterLosses: losses,
      cooldownMinutes: minutes,
      tradingHours: _hoursOn ? [TradingWindow(days: _hoursDays.toList()..sort(), start: _hoursStart, end: _hoursEnd)] : null,
      maxRiskPerOrderPercent: risk,
      profitTargetPercent: target,
      profitGiveBackPercent: giveBack,
    );
  }

  void _save(String accountId, TradingPlanState? current) {
    final rules = _read();
    if (rules == null) return;
    final settings = TradingPlanSettings(
      rules: rules,
      // An existing plan keeps its day boundary: under commitment the
      // bridge would hold a moved one back anyway. A new plan starts its
      // day at the phone's own midnight.
      dayOffsetMinutes: current?.plan?.dayOffsetMinutes ?? DateTime.now().timeZoneOffset.inMinutes,
      commitment: _commitment,
    );
    final sent = ref.read(tradingPlanProvider.notifier).save(accountId, settings);
    setState(() => _error = sent ? null : 'The plan was not sent. Check the connection and try again.');
    if (sent) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Plan sent to the bridge')));
    }
  }

  Future<void> _pickTime({required bool start}) async {
    final minutes = start ? _hoursStart : _hoursEnd;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: (minutes ~/ 60) % 24, minute: minutes % 60),
    );
    if (picked == null) return;
    setState(() {
      final value = picked.hour * 60 + picked.minute;
      if (start) {
        _hoursStart = value;
      } else {
        // 00:00 as an end means the end of the day.
        _hoursEnd = value == 0 ? 1440 : value;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final accountId = ref.watch(dashboardProvider.select((s) => s.selectedAccountId));
    final plan = ref.watch(selectedTradingPlanProvider);
    final theme = Theme.of(context);

    if (accountId != null && _loadedFor != accountId && plan != null) {
      _loadedFor = accountId;
      _load(plan.plan?.rules ?? const TradingPlanRules(), commitment: plan.plan?.commitment);
    }

    final now = DateTime.now();
    final lock = plan?.lockAt(now);
    final pendingAt = plan?.pendingEffectiveAt;

    return Scaffold(
      appBar: AppBar(title: const Text('Trading plan')),
      body: accountId == null
          ? const Padding(padding: AppSpacing.pagePadding, child: Text('Connect an account first. A plan belongs to one account.'))
          // A fixed, short form: a scroll view over a column, not a lazy list.
          : SingleChildScrollView(
              padding: AppSpacing.pagePadding,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Your own limits for account $accountId. The bridge keeps them and refuses a new entry that '
                    'breaks one. A plan never closes anything, and closing is never refused.',
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: AppSpacing.md),
                  if (lock != null)
                    NoticeBanner(
                      headline: lock.until == null ? lock.title : '${lock.title} · until ${planTimeLabel(lock.until!, now: now)}',
                      detail: lock.reason,
                      severity: NoticeSeverity.danger,
                      margin: const EdgeInsets.only(bottom: AppSpacing.md),
                    ),
                  if (plan?.pending != null && pendingAt != null)
                    NoticeBanner(
                      key: const Key('plan-pending'),
                      headline: 'A looser change is waiting',
                      detail: 'It takes effect ${planTimeLabel(pendingAt, now: now)}. Until then the stricter plan applies.',
                      severity: NoticeSeverity.info,
                      margin: const EdgeInsets.only(bottom: AppSpacing.md),
                    ),
                  if (plan != null && (plan.refusals > 0 || plan.breaks > 0))
                    Padding(
                      padding: const EdgeInsets.only(bottom: AppSpacing.md),
                      child: Text(
                        'Today: ${plan.refusals} ${plan.refusals == 1 ? 'entry' : 'entries'} refused by the plan'
                        '${plan.breaks > 0 ? ', ${plan.breaks} opened by hand in MT5 during a lock' : ''}.',
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  Text('Start from', style: theme.textTheme.titleSmall),
                  const SizedBox(height: AppSpacing.xs),
                  Wrap(
                    spacing: AppSpacing.sm,
                    children: [
                      for (final preset in kPlanPresets)
                        ActionChip(
                          label: Text(preset.label),
                          onPressed: () => setState(() {
                            _load(preset.rules);
                            _error = null;
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  _RuleField(
                    fieldKey: const Key('plan-daily-loss'),
                    controller: _dailyLoss,
                    label: 'Daily loss limit',
                    suffix: '%',
                    help:
                        'Entries lock when equity is this far below the balance the day started with. '
                        'Open losses count. Stays locked until the day resets, even if equity comes back.',
                  ),
                  _RuleField(
                    fieldKey: const Key('plan-weekly-loss'),
                    controller: _weeklyLoss,
                    label: 'Weekly loss limit',
                    suffix: '%',
                    help: 'The same, measured from the balance on Monday. Locks until the next Monday.',
                  ),
                  _RuleField(
                    fieldKey: const Key('plan-max-entries'),
                    controller: _maxEntries,
                    label: 'Entries per day',
                    help: 'Orders and strategy deploys sent from the app. The next one after this many is refused.',
                    decimal: false,
                  ),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: _RuleField(
                          fieldKey: const Key('plan-cooldown-losses'),
                          controller: _cooldownLosses,
                          label: 'Pause after losses',
                          help: 'Losing orders in a row. An order split into parts counts once.',
                          decimal: false,
                        ),
                      ),
                      const SizedBox(width: AppSpacing.md),
                      Expanded(
                        child: _RuleField(
                          fieldKey: const Key('plan-cooldown-minutes'),
                          controller: _cooldownMinutes,
                          label: 'Pause length',
                          suffix: 'min',
                          help: 'No new entry for this long.',
                          decimal: false,
                        ),
                      ),
                    ],
                  ),
                  _RuleField(
                    fieldKey: const Key('plan-risk-per-order'),
                    controller: _riskPerOrder,
                    label: 'Risk per order',
                    suffix: '%',
                    help: 'An order whose lots and stop distance would lose more than this share of the balance is refused.',
                  ),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: _RuleField(
                          fieldKey: const Key('plan-profit-target'),
                          controller: _profitTarget,
                          label: 'Lock in a good day',
                          suffix: '%',
                          help: 'Stop taking entries once the day is up this much.',
                        ),
                      ),
                      const SizedBox(width: AppSpacing.md),
                      Expanded(
                        child: _RuleField(
                          fieldKey: const Key('plan-give-back'),
                          controller: _giveBack,
                          label: 'Give-back',
                          suffix: '%',
                          help: 'Optional. Keep trading past the target and stop once this share of the best gain is gone.',
                        ),
                      ),
                    ],
                  ),
                  SwitchListTile(
                    key: const Key('plan-hours-switch'),
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Trading hours'),
                    subtitle: const Text('New entries only inside these hours, in your phone\'s time when the plan was first saved.'),
                    value: _hoursOn,
                    onChanged: (v) => setState(() => _hoursOn = v),
                  ),
                  if (_hoursOn) ...[
                    Wrap(
                      spacing: AppSpacing.xs,
                      children: [
                        for (final (day, label) in const [(1, 'Mon'), (2, 'Tue'), (3, 'Wed'), (4, 'Thu'), (5, 'Fri'), (6, 'Sat'), (0, 'Sun')])
                          FilterChip(
                            label: Text(label),
                            selected: _hoursDays.contains(day),
                            onSelected: (on) => setState(() => on ? _hoursDays.add(day) : _hoursDays.remove(day)),
                          ),
                      ],
                    ),
                    Row(
                      children: [
                        TextButton(onPressed: () => _pickTime(start: true), child: Text('From ${_clock(_hoursStart)}')),
                        TextButton(onPressed: () => _pickTime(start: false), child: Text('To ${_clock(_hoursEnd)}')),
                      ],
                    ),
                  ],
                  const Divider(height: AppSpacing.xl),
                  SwitchListTile(
                    key: const Key('plan-commitment-switch'),
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Hold me to it'),
                    subtitle: const Text(
                      'Making the plan stricter applies at once. Making it looser, or switching this off, '
                      'only takes effect when the next day starts. This is what stops a limit being raised in the middle of a loss.',
                    ),
                    value: _commitment,
                    onChanged: (v) => setState(() => _commitment = v),
                  ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: AppSpacing.sm),
                      child: Text(
                        _error!,
                        key: const Key('plan-error'),
                        style: TextStyle(color: context.tokens.negative),
                      ),
                    ),
                  const SizedBox(height: AppSpacing.md),
                  FilledButton(key: const Key('plan-save'), onPressed: () => _save(accountId, plan), child: const Text('Save plan')),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    'A strategy that is already running keeps trading through a lock; stop it yourself. '
                    'A trade opened by hand inside MT5 cannot be refused; it is counted and reported. '
                    'Leave a field empty to switch that rule off.',
                    style: theme.textTheme.bodySmall?.copyWith(color: context.tokens.textSecondary),
                  ),
                ],
              ),
            ),
    );
  }
}

String _clock(int minutes) {
  String two(int n) => n.toString().padLeft(2, '0');
  return minutes >= 1440 ? '24:00' : '${two(minutes ~/ 60)}:${two(minutes % 60)}';
}

class _RuleField extends StatelessWidget {
  const _RuleField({required this.fieldKey, required this.controller, required this.label, required this.help, this.suffix, this.decimal = true});

  final Key fieldKey;
  final TextEditingController controller;
  final String label;
  final String help;
  final String? suffix;
  final bool decimal;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: TextField(
        key: fieldKey,
        controller: controller,
        keyboardType: TextInputType.numberWithOptions(decimal: decimal),
        decoration: InputDecoration(labelText: label, hintText: 'Off', suffixText: suffix, helperText: help, helperMaxLines: 4),
      ),
    );
  }
}
