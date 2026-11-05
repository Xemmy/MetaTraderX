import 'package:android_app/core/utils/input_formatters.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Runs [text] (typed in one go, cursor at the end) through the app's
/// decimal formatters, the way a TextField would.
String _typed(String text) {
  var value = TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: text.length),
  );
  for (final f in decimalInputFormatters) {
    value = f.formatEditUpdate(TextEditingValue.empty, value);
  }
  return value.text;
}

void main() {
  test('a decimal comma is read as the point, not dropped', () {
    // Dropped, "1,0850" used to become "10850" -- a stop ten thousand times
    // further away than the one typed.
    expect(_typed('1,0850'), '1.0850');
    expect(_typed('0,25'), '0.25');
  });

  test('digits and a point pass untouched; anything else is still filtered', () {
    expect(_typed('1.08514'), '1.08514');
    expect(_typed('1.0a8-5 1'), '1.0851');
  });

  test('the comma swap keeps the cursor where it was', () {
    const before = TextEditingValue(text: '1,08', selection: TextSelection.collapsed(offset: 2));
    final after = const DecimalCommaFormatter().formatEditUpdate(TextEditingValue.empty, before);
    expect(after.text, '1.08');
    expect(after.selection, before.selection);
  });
}
