import 'package:flutter/material.dart';

import '../../../../core/models/modify_sl_tp.dart';
import '../../../../core/models/symbol_info.dart';
import 'edit_sheet_row.dart';
import '../../../../core/utils/input_formatters.dart';

/// Result of [ModifySlTpSheet]: [sl]/[tp] mean a price under
/// [SlTpMode.price], a pips distance under [SlTpMode.pips] or an amount of
/// money under [SlTpMode.money]; [applyToAll] is only ever true when the sheet
/// was built with `showApplyToAll: true`.
///
/// [slLocksProfit] is only ever true under [SlTpMode.money], when the Max loss
/// box was given a positive amount: the stop then locks that profit in
/// instead of capping a loss.
typedef ModifySlTpResult = ({double? sl, double? tp, SlTpMode mode, bool applyToAll, bool slLocksProfit});

/// Maps a [ModifySlTpResult] onto the wire fields: money amounts travel in
/// `slMoney`/`tpMoney`, never in `sl`/`tp`.
extension ModifySlTpResultWire on ModifySlTpResult {
  bool get _isMoney => mode == SlTpMode.money;
  double? get wireSl => _isMoney ? null : sl;
  double? get wireTp => _isMoney ? null : tp;
  double? get slMoney => _isMoney ? sl : null;
  double? get tpMoney => _isMoney ? tp : null;

  /// Null when there is no money stop, or it is a plain loss (the wire default).
  SlMoneySide? get slMoneySide => _isMoney && sl != null && slLocksProfit ? SlMoneySide.profit : null;
}

/// One side of one symbol, for a sheet whose $ amount is the side's TOTAL
/// ([MoneyBasis.combined]) rather than per position: the EA places one shared
/// price from [avgEntry] so all [legCount] positions together lose / make the
/// amount. [symbolInfo] is only used for the on-sheet preview; null (no
/// SYMBOL_INFO received yet) just hides the preview, the EA still computes
/// the real level from its own live tick data.
class CombinedMoneyContext {
  const CombinedMoneyContext({
    required this.avgEntry,
    required this.totalVolume,
    required this.isBuy,
    required this.legCount,
    this.symbolInfo,
  });

  final double avgEntry;
  final double totalVolume;
  final bool isBuy;
  final int legCount;
  final SymbolInfo? symbolInfo;

  /// The shared SL ([isStop]) or TP price at which the whole side loses /
  /// makes [money] -- the same formula as the EA's
  /// ModifyMoneyToPriceDistance with the side's total lots: distance =
  /// money / (lots * tickValue / tickSize), at least one tick, rounded to a
  /// tick. Approximate: the EA uses the loss/profit-side tick value, which
  /// differs slightly on cross pairs. Null when it can't be computed.
  /// [lockProfit] puts a stop on the profit side of the entry instead (the
  /// level where the side still makes [money]).
  double? previewPrice(double money, {required bool isStop, bool lockProfit = false}) {
    final info = symbolInfo;
    if (info == null || info.tickSize <= 0 || info.tickValue <= 0 || totalVolume <= 0 || money <= 0) return null;
    var dist = money / (totalVolume * (info.tickValue / info.tickSize));
    if (dist < info.tickSize) dist = info.tickSize;
    dist = (dist / info.tickSize).round() * info.tickSize;
    // A long's stop and a short's target sit below the average entry; a
    // profit-locking stop sits on the target side.
    final lossSide = isStop && !lockProfit;
    return isBuy == lossSide ? avgEntry - dist : avgEntry + dist;
  }

  String format(double price) => price.toStringAsFixed(symbolInfo?.digits ?? 2);
}

/// Tappable `−` / `+` chip at the start of the $ Max loss box.
class _SignChip extends StatelessWidget {
  const _SignChip({required this.negative, required this.onTap});

  final bool negative;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = negative ? scheme.error : scheme.outline;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 4, 6),
      child: Material(
        color: color.withValues(alpha: 0.16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: color.withValues(alpha: 0.55)),
        ),
        child: InkWell(
          key: const ValueKey('sl-sign-chip'),
          customBorder: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          onTap: onTap,
          child: SizedBox(
            width: 36,
            height: 36,
            child: Center(
              child: Text(
                negative ? '−' : '+',
                style: TextStyle(color: color, fontSize: 22, fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Shared SL/TP editor bottom sheet for the single-ticket
/// ([ModifySlTpPayload.ticket]) and whole-group ([ModifySlTpPayload.orderId])
/// scopes. A [SegmentedButton] switches between [SlTpMode.price] (an
/// absolute price) and [SlTpMode.pips] (a distance from each targeted
/// position's own entry price) -- the input fields relabel and revalidate
/// for whichever is selected. When [showApplyToAll] is set, a
/// [SwitchListTile] lets the ticket scope batch the edit across every
/// position sharing this one's symbol. Note: leaving a field blank means
/// "leave that stop unchanged", not "clear it" -- MODIFY_SL_TP can't clear
/// an existing Stop Loss (CLAUDE.md: the EA never leaves a position
/// unprotected).
class ModifySlTpSheet extends StatefulWidget {
  const ModifySlTpSheet({
    super.key,
    required this.title,
    this.subtitle,
    this.initialSl,
    this.initialTp,
    this.infoRows,
    this.showApplyToAll = false,
    this.applyToAllLabel,
    this.showPipsFields = true,
    this.combinedMoney,
  });

  final String title;
  final String? subtitle;
  final double? initialSl;
  final double? initialTp;
  final List<Widget>? infoRows;
  final bool showApplyToAll;
  final String? applyToAllLabel;

  /// When false the Price/Pips selector is hidden and the sheet works in
  /// absolute price only (Settings -> Pips Fields). `_mode` already defaults
  /// to [SlTpMode.price], so hiding the selector is enough -- nothing can
  /// move it off price. Unambiguous here because both scopes target
  /// positions on a single symbol, unlike the account-wide editor in Basket
  /// Control where one price across several symbols would be meaningless.
  final bool showPipsFields;

  /// When set, the $ mode means the side's combined amount (one shared
  /// price) and the sheet says so and previews the resulting levels. The
  /// caller must then send [MoneyBasis.combined] -- the sheet's result shape
  /// is unchanged.
  final CombinedMoneyContext? combinedMoney;

  @override
  State<ModifySlTpSheet> createState() => _ModifySlTpSheetState();
}

class _ModifySlTpSheetState extends State<ModifySlTpSheet> {
  late final TextEditingController _slController = TextEditingController(text: widget.initialSl?.toString() ?? '');
  late final TextEditingController _tpController = TextEditingController(text: widget.initialTp?.toString() ?? '');
  SlTpMode _mode = SlTpMode.price;
  bool _applyToAll = false;
  String? _error;

  /// Sign chip of the $ Max loss box. A max loss is a loss, so it defaults to
  /// negative; a leading `-` typed in the box counts as negative too. A
  /// positive amount locks that profit in instead.
  bool _slNegative = true;

  bool get _slIsNegative => _slNegative || _slController.text.trim().startsWith('-');

  void _toggleSlSign() => setState(() {
    final text = _slController.text.trim();
    if (text.startsWith('-')) {
      _slController.text = text.substring(1);
      _slNegative = false;
    } else {
      _slNegative = !_slNegative;
    }
    _error = null;
  });

  @override
  void dispose() {
    _slController.dispose();
    _tpController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pipsMode = _mode == SlTpMode.pips;
    final moneyMode = _mode == SlTpMode.money;
    final combined = moneyMode ? widget.combinedMoney : null;
    return SafeArea(
      child: Padding(
        padding: editSheetPadding(context),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.title, style: theme.textTheme.titleMedium),
            if (widget.subtitle != null) ...[
              const SizedBox(height: 4),
              Text(widget.subtitle!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline)),
            ],
            if (widget.infoRows != null) ...[const SizedBox(height: 16), ...widget.infoRows!],
            const SizedBox(height: 16),
            SegmentedButton<SlTpMode>(
              segments: [
                const ButtonSegment(value: SlTpMode.price, label: Text('Price')),
                if (widget.showPipsFields) const ButtonSegment(value: SlTpMode.pips, label: Text('Pips')),
                const ButtonSegment(value: SlTpMode.money, label: Text(r'$')),
              ],
              selected: {_mode},
              onSelectionChanged: (selection) => setState(() {
                _mode = selection.first;
                _error = null;
              }),
            ),
            const SizedBox(height: 12),
            if (moneyMode) ...[
              Text(
                combined != null
                    ? 'One price for the whole ${combined.isBuy ? 'BUY' : 'SELL'} side, set so all '
                          '${combined.legCount} position${combined.legCount == 1 ? '' : 's'} together '
                          r'lose / make this $ (from the average entry).'
                    : widget.showApplyToAll && _applyToAll
                    ? r'Each position gets its own price so it loses / makes this $ at its own lots.'
                    : r'Price is set so the position loses / makes this $ at its own lots.',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
              ),
              const SizedBox(height: 8),
            ],
            TextField(
              controller: _slController,
              keyboardType: TextInputType.numberWithOptions(decimal: true, signed: moneyMode),
              onChanged: moneyMode || combined != null ? (_) => setState(() {}) : null,
              decoration: InputDecoration(
                prefixIcon: moneyMode ? _SignChip(negative: _slIsNegative, onTap: _toggleSlSign) : null,
                helperText: combined != null
                    ? _preview(combined, _slController.text, isStop: true, lockProfit: !_slIsNegative)
                    : null,
                labelText: moneyMode
                    ? r'Stop ($: -100 = max loss, 100 = lock profit)'
                    : pipsMode
                    ? 'Stop loss (pips, blank = unchanged)'
                    : 'Stop loss (price, blank = unchanged)',
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _tpController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: decimalInputFormatters,
              onChanged: combined != null ? (_) => setState(() {}) : null,
              decoration: InputDecoration(
                helperText: combined != null ? _preview(combined, _tpController.text, isStop: false) : null,
                labelText: moneyMode
                    ? r'Target profit ($, blank = unchanged)'
                    : pipsMode
                    ? 'Take profit (pips, blank = unchanged)'
                    : 'Take profit (price, blank = unchanged)',
                isDense: true,
              ),
            ),
            if (widget.showApplyToAll) ...[
              const SizedBox(height: 8),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: _applyToAll,
                onChanged: (value) => setState(() => _applyToAll = value),
                title: Text(widget.applyToAllLabel ?? 'Apply to all active positions'),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
            ],
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
                const SizedBox(width: 8),
                FilledButton(onPressed: _submit, child: const Text('Apply')),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String? _preview(CombinedMoneyContext combined, String text, {required bool isStop, bool lockProfit = false}) {
    final money = double.tryParse(text.trim())?.abs();
    if (money == null || money <= 0) return null;
    final price = combined.previewPrice(money, isStop: isStop, lockProfit: lockProfit);
    if (price == null) return null;
    return '≈ ${isStop ? 'SL' : 'TP'} ${combined.format(price)} for all ${combined.legCount}';
  }

  void _submit() {
    final pipsMode = _mode == SlTpMode.pips;
    final moneyMode = _mode == SlTpMode.money;
    // Money, like pips, is a distance: it must be strictly positive.
    final distanceMode = pipsMode || moneyMode;
    final unit = moneyMode ? 'amount (\$)' : (pipsMode ? 'pips' : 'price');
    final slText = _slController.text.trim();
    final tpText = _tpController.text.trim();
    if (slText.isEmpty && tpText.isEmpty) {
      setState(() => _error = 'Enter a stop loss and/or take profit');
      return;
    }
    double? sl;
    var slLocksProfit = false;
    if (slText.isNotEmpty) {
      sl = double.tryParse(slText);
      if (moneyMode) {
        // Negative = a loss, positive = profit locked in. Either way it is sent
        // as its positive magnitude (the wire schema requires slMoney > 0);
        // slLocksProfit carries the sign as slMoneySide.
        if (sl == null || sl == 0) {
          setState(() => _error = 'Enter an amount like -100 (max loss) or 100 (lock profit)');
          return;
        }
        slLocksProfit = !_slIsNegative;
        sl = sl.abs();
      } else if (sl == null || sl <= 0) {
        setState(() => _error = 'Stop loss $unit must be a positive number');
        return;
      }
    }
    double? tp;
    if (tpText.isNotEmpty) {
      tp = double.tryParse(tpText);
      if (tp == null || (distanceMode && tp <= 0) || (!distanceMode && tp < 0)) {
        setState(() => _error = 'Take profit $unit must be ${distanceMode ? 'a positive number' : 'zero or more'}');
        return;
      }
    }
    Navigator.of(context).pop((sl: sl, tp: tp, mode: _mode, applyToAll: _applyToAll, slLocksProfit: slLocksProfit));
  }
}
