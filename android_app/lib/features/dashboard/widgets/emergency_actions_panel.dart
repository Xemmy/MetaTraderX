import 'package:flutter/material.dart';

import '../../../core/models/basket_status.dart';
import '../../../core/models/modify_sl_tp.dart';
import '../../../core/utils/scale_out_percent.dart';
import '../../../widgets/confirm_destructive_action.dart';
import '../../../widgets/notice_banner.dart';
import 'feature_info_icon.dart';
import '../../../core/utils/input_formatters.dart';

/// Basket Control Tools: one-shot commands (Cancel Pendings, Scale Out) plus
/// standing rules armed/disarmed here (Basket Target, Basket Equity Trail,
/// Time Exit Rule). The most destructive, no-second-chance actions (Close
/// All, Nuke All, Reverse All, Panic Break-Even) live in their own red
/// [EmergencyPanel] instead, so they don't blend in with routine controls.
///
/// Every action this panel sends is scoped on the EA side by the Basket
/// Command Scope, which by default means it only ever touches positions and
/// orders this EA opened. [basketScope] carries what the EA is really running
/// so the copy names the trades each action will hit.
class EmergencyActionsPanel extends StatefulWidget {
  const EmergencyActionsPanel({
    super.key,
    required this.connected,
    this.basketScope = BasketCommandScope.eaOnly,
    required this.basketTargetEnabled,
    required this.basketTargetMoney,
    required this.basketEquityTrailEnabled,
    required this.basketEquityTrailMoney,
    required this.timeExitEnabled,
    required this.timeExitMaxMinutes,
    this.onCancelPendings,
    this.onScaleOut,
    this.onSetBasketTarget,
    this.onSetBasketEquityTrail,
    this.onSetTimeExitRule,
    this.onModifyAccountSlTp,
  });

  final bool connected;

  /// Which positions the EA will let these actions touch. Defaults to the
  /// narrowest scope, which is also what an EA build predating it does.
  final BasketCommandScope basketScope;

  final bool basketTargetEnabled;
  final double? basketTargetMoney;
  final bool basketEquityTrailEnabled;
  final double? basketEquityTrailMoney;
  final bool timeExitEnabled;
  final int? timeExitMaxMinutes;

  final VoidCallback? onCancelPendings;
  final ValueChanged<double>? onScaleOut;
  final void Function(bool enabled, double? targetMoney)? onSetBasketTarget;
  final void Function(bool enabled, double? trailMoney)? onSetBasketEquityTrail;
  final void Function(bool enabled, int? maxMinutesOpen)? onSetTimeExitRule;

  /// Applies a SL/TP to every in-scope position on the active account (see
  /// [basketScope]), either as an absolute price ([SlTpMode.price] -- only
  /// sensible for a single-symbol account) or a pips distance from each
  /// position's own entry price ([SlTpMode.pips], the multi-symbol-safe
  /// default). Never fans out to other connected accounts (there is no such
  /// scope on the wire).
  final void Function(SlTpMode mode, double? sl, double? tp)? onModifyAccountSlTp;

  @override
  State<EmergencyActionsPanel> createState() => _EmergencyActionsPanelState();
}

class _EmergencyActionsPanelState extends State<EmergencyActionsPanel> {
  late final TextEditingController _targetController =
      TextEditingController(text: widget.basketTargetMoney?.toStringAsFixed(2) ?? '');
  late final TextEditingController _trailController =
      TextEditingController(text: widget.basketEquityTrailMoney?.toStringAsFixed(2) ?? '');
  late final TextEditingController _timeExitController =
      TextEditingController(text: widget.timeExitMaxMinutes?.toString() ?? '');
  final TextEditingController _scaleOutController = TextEditingController(text: '50');
  final TextEditingController _accountSlController = TextEditingController();
  final TextEditingController _accountTpController = TextEditingController();
  SlTpMode _accountMode = SlTpMode.pips;

  String? _targetError;
  String? _trailError;
  String? _timeExitError;
  String? _scaleOutError;
  String? _accountSlTpError;

  @override
  void dispose() {
    _targetController.dispose();
    _trailController.dispose();
    _timeExitController.dispose();
    _scaleOutController.dispose();
    _accountSlController.dispose();
    _accountTpController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('One-shot actions', style: theme.textTheme.labelLarge),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton(
              // Confirmed like every other command on this screen. It opens no
              // position and realizes no loss, which is why it went unguarded
              // for so long -- but it is not reversible either: a cancelled
              // grid ladder has to be redeployed from scratch, and the resting
              // legs it just wiped were placed at prices that may not come
              // back.
              onPressed: widget.connected
                  ? () => _confirmAndRun(
                        context,
                        'Cancel Pendings',
                        'Cancels every pending order ${widget.basketScope.describeTargets}, including the '
                            'resting legs of any grid. Open positions are left alone. A grid cannot be '
                            'un-cancelled — it has to be redeployed.',
                        widget.onCancelPendings,
                      )
                  : null,
              child: const Text('Cancel Pendings'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                controller: _scaleOutController,
                enabled: widget.connected,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: decimalInputFormatters,
                decoration: InputDecoration(labelText: 'Scale out %', errorText: _scaleOutError, isDense: true),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: widget.connected ? () => _submitScaleOut(context) : null,
              child: const Text('Scale Out'),
            ),
          ],
        ),
        const Divider(height: 32),
        Row(
          children: [
            Text('Modify SL/TP for every position', style: theme.textTheme.labelLarge),
            FeatureInfoIcon(
              title: 'Modify SL/TP for every position',
              explanation:
                  'Moves the stop loss and/or take profit for every open position '
                  '${widget.basketScope.describeTargets} on the active account, all at once. Pips '
                  'mode measures a distance from each position\'s OWN entry price, applied on the '
                  'correct side for its direction -- the safe choice when positions span different '
                  'symbols/directions. Price mode applies one raw price to every matched position '
                  'instead, which only makes sense when they all share a symbol. Leave a field '
                  'blank to leave that stop unchanged. This never touches other connected accounts, '
                  'only the one currently selected.\n\n'
                  '"Every position" means whatever the EA\'s Basket Command Scope currently allows '
                  '-- Settings > Risk & automation > Basket Command Scope. With it at its default, trades '
                  'you opened by hand in MT5 are skipped.',
              example: 'Pips mode, SL 20 / TP 40: a EURUSD BUY entered at 1.1000 gets '
                  'SL 1.0980 / TP 1.1040. A GBPUSD SELL entered at 1.2650 gets SL 1.2670 / '
                  'TP 1.2610 -- same 20/40 pip distances, mirrored for the SELL direction.',
            ),
          ],
        ),
        const SizedBox(height: 8),
        SegmentedButton<SlTpMode>(
          segments: const [
            ButtonSegment(value: SlTpMode.pips, label: Text('Pips')),
            ButtonSegment(value: SlTpMode.price, label: Text('Price')),
          ],
          selected: {_accountMode},
          onSelectionChanged: widget.connected
              ? (selection) => setState(() {
                    _accountMode = selection.first;
                    _accountSlTpError = null;
                  })
              : null,
        ),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                controller: _accountSlController,
                enabled: widget.connected,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: decimalInputFormatters,
                decoration: InputDecoration(
                  labelText: _accountMode == SlTpMode.pips ? 'SL (pips)' : 'SL (price)',
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _accountTpController,
                enabled: widget.connected,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: decimalInputFormatters,
                decoration: InputDecoration(
                  labelText: _accountMode == SlTpMode.pips ? 'TP (pips)' : 'TP (price)',
                  isDense: true,
                ),
              ),
            ),
          ],
        ),
        if (_accountSlTpError != null) ...[
          const SizedBox(height: 4),
          Text(_accountSlTpError!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
        ],
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
            onPressed: widget.connected ? () => _submitAccountSlTp(context) : null,
            child: const Text('Apply to all positions'),
          ),
        ),
        const Divider(height: 32),
        Text('Standing rules', style: theme.textTheme.labelLarge),
        const SizedBox(height: 8),
        // These rules follow the Basket Command Scope in the EA
        // (BasketManager.mqh: ComputeBasketFloatingProfit, the Time Exit loop
        // and NukeAll all ask IsCommandableMagic). Say so when it is widened.
        if (widget.basketScope != BasketCommandScope.eaOnly) ...[
          NoticeBanner(
            severity: NoticeSeverity.caution,
            headline: 'These rules also act on positions ${widget.basketScope.describeTargets}',
            detail: 'The Basket Command Scope is widened, so a rule that fires closes those trades too.',
          ),
          const SizedBox(height: 8),
        ],
        _ArmableRule(
          title: 'Basket Target',
          subtitle: widget.basketTargetEnabled
              ? 'Armed at ${widget.basketTargetMoney?.toStringAsFixed(2) ?? '?'} -- closes every position '
                  '${widget.basketScope.describeTargets} once hit, then disarms'
              : 'Off',
          enabled: widget.basketTargetEnabled,
          controller: _targetController,
          fieldLabel: 'Target (\$)',
          error: _targetError,
          canToggle: widget.connected,
          onToggle: (value) => _toggleMoneyRule(
            enable: value,
            controller: _targetController,
            setError: (e) => setState(() => _targetError = e),
            apply: (money) => widget.onSetBasketTarget?.call(value, money),
          ),
          info: FeatureInfoIcon(
            title: 'Basket Target',
            explanation:
                'Arms an auto-flatten rule: once the total floating profit of every position '
                '${widget.basketScope.describeTargets} reaches the target, the EA cancels those '
                'pending orders and closes those positions -- then disarms itself. Re-arm it for '
                'the next basket.',
            example: 'Target set to \$100. Basket profit climbs from \$40 -> \$85 -> \$102: at '
                '\$102 the whole basket is flattened, locking in that profit, and the rule turns '
                'itself off.',
          ),
        ),
        const SizedBox(height: 12),
        _ArmableRule(
          title: 'Basket Equity Trail',
          subtitle: widget.basketEquityTrailEnabled
              ? 'Armed, trailing by ${widget.basketEquityTrailMoney?.toStringAsFixed(2) ?? '?'} -- closes every position '
                  '${widget.basketScope.describeTargets} on pullback, then disarms'
              : 'Off',
          enabled: widget.basketEquityTrailEnabled,
          controller: _trailController,
          fieldLabel: 'Trail (\$)',
          error: _trailError,
          canToggle: widget.connected,
          onToggle: (value) => _toggleMoneyRule(
            enable: value,
            controller: _trailController,
            setError: (e) => setState(() => _trailError = e),
            apply: (money) => widget.onSetBasketEquityTrail?.call(value, money),
          ),
          info: FeatureInfoIcon(
            title: 'Basket Equity Trail',
            explanation:
                'Tracks the floating-profit high-water mark of every position '
                '${widget.basketScope.describeTargets} while armed. Once profit has been positive '
                'and then gives back the trail amount from that peak, the EA closes those '
                'positions and disarms -- the same "only ever tighten" idea as a '
                'Chandelier trailing stop, applied to total basket money instead of one '
                'position\'s price.',
            example: 'Trail set to \$30. Profit rises to a peak of \$120, then pulls back to '
                '\$90 (120 - 30 = 90): the basket flattens right there, even though it never '
                'reached your original target.',
          ),
        ),
        const SizedBox(height: 12),
        _ArmableRule(
          title: 'Time Exit Rule',
          subtitle: widget.timeExitEnabled
              ? 'Armed -- closes any position ${widget.basketScope.describeTargets} older than '
                  '${widget.timeExitMaxMinutes ?? '?'} min'
              : 'Off',
          enabled: widget.timeExitEnabled,
          controller: _timeExitController,
          fieldLabel: 'Max age (min)',
          error: _timeExitError,
          canToggle: widget.connected,
          onToggle: (value) => _toggleIntRule(
            enable: value,
            controller: _timeExitController,
            setError: (e) => setState(() => _timeExitError = e),
            apply: (minutes) => widget.onSetTimeExitRule?.call(value, minutes),
          ),
          info: FeatureInfoIcon(
            title: 'Time Exit Rule',
            explanation:
                'A standing rule, not a one-shot event: every position '
                '${widget.basketScope.describeTargets} that\'s older than the configured age gets force-closed on its own, independently of '
                'every other position\'s age or the basket\'s total profit. Stays armed until '
                'you turn it off.',
            example: 'Max age set to 240 minutes. A position opened 4 hours and 5 minutes ago '
                'gets closed at market on the next check, regardless of whether it\'s currently '
                'winning or losing.',
          ),
        ),
      ],
    );
  }

  /// Delegates to the shared [confirmDestructiveAction]. `danger: false`
  /// keeps this panel's existing neutral confirm button: these are routine
  /// basket controls, and painting them the same red as Nuke All would blunt
  /// the signal on the panel that genuinely needs it.
  Future<void> _confirmAndRun(BuildContext context, String title, String body, VoidCallback? action) async {
    if (await confirmDestructiveAction(context, title: title, body: body, danger: false)) {
      action?.call();
    }
  }

  void _submitScaleOut(BuildContext context) {
    final percent = parseScaleOutPercent(_scaleOutController.text);
    if (percent == null) {
      setState(() => _scaleOutError = 'Enter 1-100');
      return;
    }
    setState(() => _scaleOutError = null);
    _confirmAndRun(
      context,
      'Scale Out',
      'Partially closes ${percent.toStringAsFixed(1)}% of the volume of every open position '
          '${widget.basketScope.describeTargets}, at market.',
      () => widget.onScaleOut?.call(percent),
    );
  }

  void _submitAccountSlTp(BuildContext context) {
    final pipsMode = _accountMode == SlTpMode.pips;
    final unit = pipsMode ? 'pips' : 'price';
    final slText = _accountSlController.text.trim();
    final tpText = _accountTpController.text.trim();
    if (slText.isEmpty && tpText.isEmpty) {
      setState(() => _accountSlTpError = 'Enter SL and/or TP $unit');
      return;
    }
    double? sl;
    if (slText.isNotEmpty) {
      sl = double.tryParse(slText);
      if (sl == null || sl <= 0) {
        setState(() => _accountSlTpError = 'SL $unit must be a positive number');
        return;
      }
    }
    double? tp;
    if (tpText.isNotEmpty) {
      tp = double.tryParse(tpText);
      if (tp == null || (pipsMode && tp <= 0) || (!pipsMode && tp < 0)) {
        setState(() => _accountSlTpError = 'TP $unit must be ${pipsMode ? 'a positive number' : 'zero or more'}');
        return;
      }
    }
    setState(() => _accountSlTpError = null);
    final slValue = sl;
    final tpValue = tp;
    final mode = _accountMode;
    _confirmAndRun(
      context,
      'Modify SL/TP for all positions',
      pipsMode
          ? 'Moves the stop loss and/or take profit for every open position '
              '${widget.basketScope.describeTargets} on the active account, measured from each '
              'position\'s own entry price. This does not affect other connected accounts.'
          : 'Applies this exact stop loss and/or take profit price to every open position '
              '${widget.basketScope.describeTargets} on the active account -- only sensible when '
              'they all share a symbol. This does not affect other connected accounts.',
      () => widget.onModifyAccountSlTp?.call(mode, slValue, tpValue),
    );
  }

  void _toggleMoneyRule({
    required bool enable,
    required TextEditingController controller,
    required ValueChanged<String?> setError,
    required void Function(double? money) apply,
  }) {
    if (!enable) {
      setError(null);
      apply(null);
      return;
    }
    final money = double.tryParse(controller.text);
    if (money == null || money <= 0) {
      setError('Enter a positive amount first');
      return;
    }
    setError(null);
    apply(money);
  }

  void _toggleIntRule({
    required bool enable,
    required TextEditingController controller,
    required ValueChanged<String?> setError,
    required void Function(int? minutes) apply,
  }) {
    if (!enable) {
      setError(null);
      apply(null);
      return;
    }
    final minutes = int.tryParse(controller.text);
    if (minutes == null || minutes <= 0) {
      setError('Enter a positive number first');
      return;
    }
    setError(null);
    apply(minutes);
  }
}

class _ArmableRule extends StatelessWidget {
  const _ArmableRule({
    required this.title,
    required this.subtitle,
    required this.enabled,
    required this.controller,
    required this.fieldLabel,
    required this.error,
    required this.canToggle,
    required this.onToggle,
    this.info,
  });

  final String title;
  final String subtitle;
  final bool enabled;
  final TextEditingController controller;
  final String fieldLabel;
  final String? error;
  final bool canToggle;
  final ValueChanged<bool> onToggle;
  final Widget? info;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: controller,
                enabled: canToggle && !enabled,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: decimalInputFormatters,
                decoration: InputDecoration(labelText: fieldLabel, errorText: error, isDense: true),
              ),
            ),
            Switch(value: enabled, onChanged: canToggle ? onToggle : null),
          ],
        ),
        Row(
          children: [
            Text(title, style: theme.textTheme.bodyMedium),
            if (info != null) info!,
          ],
        ),
        Text(subtitle, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline)),
      ],
    );
  }
}
