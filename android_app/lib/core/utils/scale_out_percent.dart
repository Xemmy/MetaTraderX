/// Parses a Scale Out percentage the trader typed or tapped.
///
/// Returns the percent when it is a number above 0 and at most 100, otherwise
/// null. Shared by every place that offers Scale Out (Positions > Basket and
/// the Dashboard's Bank Partial block) so they accept exactly the same input.
double? parseScaleOutPercent(String text) {
  final percent = double.tryParse(text.trim());
  if (percent == null || percent <= 0 || percent > 100) return null;
  return percent;
}
