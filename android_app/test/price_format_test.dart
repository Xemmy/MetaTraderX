import 'package:android_app/core/utils/price_format.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('trimDecimals', () {
    test('drops trailing zeros', () {
      expect(trimDecimals(1.19350, 5), '1.1935');
    });

    test('drops the dot from a whole number', () {
      expect(trimDecimals(20, 2), '20');
      expect(trimDecimals(0, 5), '0');
    });

    test('rounds to at most maxDecimals', () {
      expect(trimDecimals(20.256, 2), '20.26');
      expect(trimDecimals(1.1234567, 6), '1.123457');
    });

    test('keeps zeros before the decimal point', () {
      expect(trimDecimals(100, 5), '100');
      expect(trimDecimals(-2.50, 2), '-2.5');
    });
  });

  group('guessPriceDigits', () {
    test('uses 2 decimals from 50 up and 5 below', () {
      expect(guessPriceDigits(1.0850), 5);
      expect(guessPriceDigits(49.99), 5);
      expect(guessPriceDigits(50), 2);
      expect(guessPriceDigits(2350.5), 2);
    });
  });

  group('trimDecimals for pip distances', () {
    test('keeps two-decimal pips, so 20.25 is not rounded to 20.3', () {
      expect(trimDecimals(20.25, 2), '20.25');
      expect(trimDecimals(20, 2), '20');
    });
  });
}
