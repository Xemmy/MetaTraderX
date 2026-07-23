/// Points distance between two prices (always positive), in the symbol's
/// minimum price increments -- works for any symbol regardless of digit
/// count (3-decimal JPY-style pairs, 5-decimal majors, etc.) since callers
/// always supply the symbol's own `point` size.
double pointsBetween({required double priceA, required double priceB, required double point}) {
  if (point <= 0) throw ArgumentError.value(point, 'point', 'must be positive');
  return (priceB - priceA).abs() / point;
}

/// Resolves an absolute price from a reference price plus a points
/// distance, added above or subtracted below it.
double priceFromPoints({
  required double referencePrice,
  required double points,
  required double point,
  required bool above,
}) {
  if (point <= 0) throw ArgumentError.value(point, 'point', 'must be positive');
  final distance = points * point;
  return above ? referencePrice + distance : referencePrice - distance;
}
