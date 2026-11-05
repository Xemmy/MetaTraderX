import 'package:flutter/services.dart';

/// Blocks anything but digits and a decimal point from landing in numeric
/// price/size fields -- doesn't guarantee a single dot or a parseable number
/// by itself, but `double.tryParse` already rejects whatever slips through
/// (e.g. "1.2.3") the same way an empty field does.
///
/// A decimal **comma** is read as the point first. Many European keyboards
/// put a comma on the decimal key of a number pad, and a plain digits-and-dot
/// filter dropped it silently: "1,0850" became "10850", a stop ten thousand
/// times further away than the one typed.
final List<TextInputFormatter> decimalInputFormatters = [
  const DecimalCommaFormatter(),
  FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
];

/// Replaces every `,` with `.`, leaving the cursor where it was (the text
/// keeps its length).
class DecimalCommaFormatter extends TextInputFormatter {
  const DecimalCommaFormatter();

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    if (!newValue.text.contains(',')) return newValue;
    return newValue.copyWith(text: newValue.text.replaceAll(',', '.'));
  }
}
