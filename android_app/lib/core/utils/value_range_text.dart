/// Shared wording for numeric edit dialogs.
///
/// Most EA settings no longer have an upper limit (any positive number is
/// accepted), so a dialog should only mention a range when one really exists --
/// "Allowed: 0.01 – Infinity" would be noise. Percentages (<= 100) and the
/// kill-switch drawdown (< 100) keep a finite maximum and still say so.
library;

/// Helper line under the input, or null when there is nothing worth saying.
String? rangeHelperText(double min, double max, String Function(double) fmt) {
  if (max.isFinite) return 'Allowed: ${fmt(min)} – ${fmt(max)}';
  if (min > 0) return 'Any number of ${fmt(min)} or more';
  return null;
}

/// Error shown when a typed value is outside [min, max].
String rangeErrorText(double min, double max, String Function(double) fmt) {
  if (max.isFinite) return 'Enter a value from ${fmt(min)} to ${fmt(max)}';
  return 'Enter ${fmt(min)} or more';
}
