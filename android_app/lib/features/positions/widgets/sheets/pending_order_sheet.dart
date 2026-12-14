import 'package:flutter/material.dart';

import '../../../../core/models/basket_status.dart';
import '../../../../core/models/execute_order.dart';
import '../../../../core/models/modify_pending_order.dart';
import '../../../../core/models/symbol_info.dart';
import '../../../../core/utils/format_money.dart';
import 'edit_sheet_row.dart';
import '../../../../core/utils/price_format.dart';
import '../../../../core/utils/input_formatters.dart';

/// What [PendingOrderSheet] resolved to: either a [modify] to send as
/// MODIFY_PENDING_ORDER, or [cancel] (CANCEL_PENDING_ORDER). Null from the
/// sheet itself means the trader dismissed it.
typedef PendingOrderSheetResult = ({bool cancel, ModifyPendingOrderPayload? modify});

/// Expiry choices offered on the sheet, as MODIFY_PENDING_ORDER's
/// `expiresInMinutes` (0 = GTC). Relative, never a clock time: the broker's
/// server timezone is unknown to the phone (see [ModifyPendingOrderPayload]).
const pendingExpiryChoices = <(String, int)>[('GTC', 0), ('1h', 60), ('4h', 240), ('24h', 1440)];

/// Per-order editor for one resting pending order: entry price, SL, TP and
/// expiry, plus Cancel order.
///
/// Every field starts blank-means-unchanged except the ones pre-filled with
/// the order's current values, so a sheet opened and confirmed without edits
/// sends nothing. The stop loss can be moved but never removed from here --
/// an order that fills with no stop is an unprotected position, which this
/// app never creates on a single tap. The take profit can be removed by
/// entering 0.
///
/// The risk/reward line answers why a per-row action is acceptable on this
/// screen at all (see [PendingOrderRow]): it prices the order at its SL and
/// TP from the values being typed, so the trader sees what a change commits
/// to before sending it. It is hidden when SYMBOL_INFO hasn't arrived yet --
/// the EA still validates the real levels against its own live quote.
///
/// Strategy X grid legs ([PendingOrder.isGridLeg]) only allow SL/TP here: the
/// grid owns the leg's level, so entry/expiry/cancel go through Edit grid.
class PendingOrderSheet extends StatefulWidget {
  const PendingOrderSheet({super.key, required this.order, this.symbolInfo, this.currency});

  final PendingOrder order;
  final SymbolInfo? symbolInfo;
  final String? currency;

  @override
  State<PendingOrderSheet> createState() => _PendingOrderSheetState();
}

class _PendingOrderSheetState extends State<PendingOrderSheet> {
  late final int _digits = widget.symbolInfo?.digits ?? guessPriceDigits(widget.order.price);
  late final TextEditingController _price = TextEditingController(text: widget.order.price.toStringAsFixed(_digits));
  late final TextEditingController _sl = TextEditingController(text: widget.order.sl?.toStringAsFixed(_digits) ?? '');
  late final TextEditingController _tp = TextEditingController(text: widget.order.tp?.toStringAsFixed(_digits) ?? '');

  /// Null = keep the order's current expiry.
  int? _expiresInMinutes;
  String? _error;

  PendingOrder get _order => widget.order;

  bool get _isBuy =>
      _order.direction == OrderSide.buy ||
      (_order.direction == null &&
          (_order.type == PendingOrderType.buyLimit ||
              _order.type == PendingOrderType.buyStop ||
              _order.type == PendingOrderType.buyStopLimit));

  bool get _isStopLimit =>
      _order.type == PendingOrderType.buyStopLimit || _order.type == PendingOrderType.sellStopLimit;

  @override
  void dispose() {
    _price.dispose();
    _sl.dispose();
    _tp.dispose();
    super.dispose();
  }

  double? _parse(TextEditingController c) {
    final text = c.text.trim();
    if (text.isEmpty) return null;
    return double.tryParse(text);
  }

  bool _differs(double? a, double? b) {
    if (a == null || b == null) return a != b;
    final step = widget.symbolInfo?.tickSize ?? 0;
    return (a - b).abs() > (step > 0 ? step / 2 : 1e-9);
  }

  /// Builds the payload from what changed, or sets [_error] and returns null.
  ModifyPendingOrderPayload? _buildModify() {
    final entryEditable = _order.canCancelOrMove && !_isStopLimit;
    final price = entryEditable ? _parse(_price) : _order.price;
    final sl = _parse(_sl);
    final tp = _parse(_tp);

    if (entryEditable && (price == null || price <= 0)) return _fail('Enter a valid entry price.');
    if (_sl.text.trim().isNotEmpty && (sl == null || sl <= 0)) {
      return _fail('Stop loss must be a price above 0 -- it can be moved but not removed here.');
    }
    if (_tp.text.trim().isNotEmpty && (tp == null || tp < 0)) return _fail('Take profit must be a price, or 0 to remove it.');

    final entry = price ?? _order.price;
    final effSl = sl ?? _order.sl;
    final effTp = (tp == null) ? _order.tp : (tp == 0 ? null : tp);
    if (effSl != null && (_isBuy ? effSl >= entry : effSl <= entry)) {
      return _fail('Stop loss must be ${_isBuy ? 'below' : 'above'} the entry for a ${_isBuy ? 'buy' : 'sell'} order.');
    }
    if (effTp != null && (_isBuy ? effTp <= entry : effTp >= entry)) {
      return _fail('Take profit must be ${_isBuy ? 'above' : 'below'} the entry for a ${_isBuy ? 'buy' : 'sell'} order.');
    }

    final priceChanged = entryEditable && _differs(price, _order.price);
    final slChanged = sl != null && _differs(sl, _order.sl);
    final tpChanged = tp != null && (tp == 0 ? _order.tp != null : _differs(tp, _order.tp));
    final expiryChanged = _expiresInMinutes != null;
    if (!priceChanged && !slChanged && !tpChanged && !expiryChanged) return _fail('Nothing changed.');

    return ModifyPendingOrderPayload(
      ticket: _order.ticket,
      price: priceChanged ? price : null,
      sl: slChanged ? sl : null,
      tp: tpChanged ? tp : null,
      expiresInMinutes: expiryChanged ? _expiresInMinutes : null,
    );
  }

  ModifyPendingOrderPayload? _fail(String message) {
    setState(() => _error = message);
    return null;
  }

  /// "Risk at SL $42.00 · Reward at TP $80.00" from the typed values, or null
  /// when SYMBOL_INFO is missing or nothing priceable is set.
  String? _riskLine() {
    final info = widget.symbolInfo;
    if (info == null || info.tickSize <= 0 || info.tickValue <= 0) return null;
    final entry = _parse(_price) ?? _order.price;
    final sl = _parse(_sl) ?? _order.sl;
    final tpTyped = _parse(_tp);
    final tp = tpTyped == null ? _order.tp : (tpTyped == 0 ? null : tpTyped);
    double usd(double level) => ((entry - level).abs() / info.tickSize) * info.tickValue * _order.volume;
    final parts = [
      if (sl != null && sl > 0) 'Risk at SL ${formatMoney(usd(sl), widget.currency)}' else 'No stop loss',
      if (tp != null && tp > 0) 'Reward at TP ${formatMoney(usd(tp), widget.currency)}',
    ];
    return parts.join(' · ');
  }

  String _currentExpiryLabel() {
    final typeTime = _order.typeTime;
    if (typeTime == null || typeTime == 'GTC' || (_order.expiry ?? 0) == 0) return 'GTC';
    if (typeTime == 'DAY') return 'end of day';
    final at = DateTime.fromMillisecondsSinceEpoch((_order.expiry ?? 0) * 1000, isUtc: true);
    // Broker server time, shown as such -- not converted to the phone's zone.
    return '${at.month}/${at.day} ${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')} server';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline);
    final movable = _order.canCancelOrMove;
    final entryEditable = movable && !_isStopLimit;
    final risk = _riskLine();
    final origin = _order.isManual
        ? ' · placed by hand'
        : _order.isForeign
            ? ' · another EA'
            : '';

    return SafeArea(
      child: SingleChildScrollView(
        padding: editSheetPadding(context),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${_order.type?.label ?? 'Pending order'} · ${_order.symbol}',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              '#${_order.ticket} · ${_order.volume.toStringAsFixed(2)} lots'
              '${_order.tranche.isEmpty ? '' : ' · ${_order.tranche}'}$origin · expires ${_currentExpiryLabel()}',
              style: muted,
            ),
            if (!movable) ...[
              const SizedBox(height: 8),
              Text(
                'Grid leg: its entry, expiry and cancel belong to the grid -- use Edit grid. '
                'Stop loss and take profit can be changed here.',
                style: muted,
              ),
            ] else if (_isStopLimit) ...[
              const SizedBox(height: 8),
              Text('Stop-limit order: the entry can only be changed in the terminal.', style: muted),
            ],
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('pending-entry'),
              controller: _price,
              enabled: entryEditable,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: decimalInputFormatters,
              onChanged: (_) => setState(() => _error = null),
              decoration: const InputDecoration(labelText: 'Entry price', isDense: true),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('pending-sl'),
              controller: _sl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: decimalInputFormatters,
              onChanged: (_) => setState(() => _error = null),
              decoration: const InputDecoration(labelText: 'Stop loss (price, blank = unchanged)', isDense: true),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('pending-tp'),
              controller: _tp,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: decimalInputFormatters,
              onChanged: (_) => setState(() => _error = null),
              decoration: const InputDecoration(labelText: 'Take profit (price, 0 = remove)', isDense: true),
            ),
            if (movable) ...[
              const SizedBox(height: 16),
              Text('Expiry', style: theme.textTheme.labelMedium),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  ChoiceChip(
                    label: const Text('Keep'),
                    selected: _expiresInMinutes == null,
                    onSelected: (_) => setState(() => _expiresInMinutes = null),
                  ),
                  for (final (label, minutes) in pendingExpiryChoices)
                    ChoiceChip(
                      label: Text(label),
                      selected: _expiresInMinutes == minutes,
                      onSelected: (_) => setState(() => _expiresInMinutes = minutes),
                    ),
                ],
              ),
            ],
            if (risk != null) ...[
              const SizedBox(height: 12),
              Text(risk, key: const ValueKey('pending-risk'), style: theme.textTheme.bodyMedium),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
            ],
            const SizedBox(height: 20),
            Row(
              children: [
                if (movable)
                  TextButton.icon(
                    key: const ValueKey('pending-cancel-order'),
                    style: TextButton.styleFrom(foregroundColor: theme.colorScheme.error),
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('Cancel order'),
                    onPressed: () => Navigator.of(context).pop<PendingOrderSheetResult>((cancel: true, modify: null)),
                  ),
                const Spacer(),
                FilledButton(
                  key: const ValueKey('pending-save'),
                  onPressed: () {
                    final modify = _buildModify();
                    if (modify != null) {
                      Navigator.of(context).pop<PendingOrderSheetResult>((cancel: false, modify: modify));
                    }
                  },
                  child: const Text('Save'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
