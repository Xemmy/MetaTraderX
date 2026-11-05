import '../models/symbol_info.dart';
import '../models/tick.dart';

/// What a typed number means, for [describeDistance].
enum PreviewUnit {
  /// Trader pips (see [SymbolInfo.pipSize]).
  pips,

  /// Raw platform points (see [SymbolInfo.point]).
  points,

  /// Already a price distance, in the symbol's own quote units.
  price,
}

/// The symbol and price a distance preview is drawn against.
class PreviewSymbol {
  const PreviewSymbol({
    required this.name,
    required this.digits,
    required this.point,
    required this.pipSize,
    this.price,
  });

  final String name;
  final int digits;
  final double point;
  final double pipSize;

  /// A current price for [name], or null when no tick has arrived.
  final double? price;
}

/// Picks the symbol to preview against: the first open position's symbol that
/// has specs, otherwise the EA's chart symbol. Null when nothing is known --
/// callers then simply show no preview.
PreviewSymbol? pickPreviewSymbol({
  required Iterable<String> positionSymbols,
  required SymbolInfo? Function(String symbol) infoFor,
  required TickPayload? Function(String symbol) tickFor,
  SymbolInfo? chartInfo,
  TickPayload? chartTick,
}) {
  PreviewSymbol build(SymbolInfo info, TickPayload? tick) => PreviewSymbol(
        name: info.name,
        digits: info.digits,
        point: info.point,
        pipSize: info.pipSize,
        price: tick == null ? null : (tick.bid + tick.ask) / 2,
      );

  for (final symbol in positionSymbols) {
    final info = infoFor(symbol);
    if (info != null) return build(info, tickFor(symbol));
  }
  if (chartInfo != null) {
    final tick = chartTick != null && chartTick.symbol.toUpperCase() == chartInfo.name.toUpperCase()
        ? chartTick
        : tickFor(chartInfo.name);
    return build(chartInfo, tick);
  }
  return null;
}

/// Plain-English preview of what [value] in [unit] means as a price distance on
/// [symbol], e.g. `20 pips = 2.00 on XAUUSD. From 2650.00: 2652.00 above,
/// 2648.00 below.` Null when there is nothing meaningful to say.
String? describeDistance({
  required double? value,
  required PreviewUnit unit,
  required PreviewSymbol? symbol,
}) {
  if (value == null || !value.isFinite || value <= 0 || symbol == null) return null;
  final distance = switch (unit) {
    PreviewUnit.pips => value * symbol.pipSize,
    PreviewUnit.points => value * symbol.point,
    PreviewUnit.price => value,
  };
  if (!distance.isFinite || distance <= 0) return null;
  final unitName = switch (unit) {
    PreviewUnit.pips => '${_trim(value)} pips',
    PreviewUnit.points => '${_trim(value)} points',
    PreviewUnit.price => '${_trim(value)} price units',
  };
  final digits = symbol.digits < 0 ? 2 : symbol.digits;
  final head = '$unitName = ${distance.toStringAsFixed(digits)} of price on ${symbol.name}.';
  final price = symbol.price;
  if (price == null) return head;
  return '$head From ${price.toStringAsFixed(digits)}: '
      '${(price + distance).toStringAsFixed(digits)} above, '
      '${(price - distance).toStringAsFixed(digits)} below.';
}

String _trim(double v) {
  final s = v.toStringAsFixed(4);
  return s.replaceFirst(RegExp(r'\.?0+$'), '');
}
