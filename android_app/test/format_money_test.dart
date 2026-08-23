import 'package:android_app/core/utils/format_money.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('formatMoney', () {
    test('formats USD with the \$ symbol and two decimals under 1000', () {
      expect(formatMoney(412.5, 'USD'), r'$412.50');
    });

    test('formats EUR with the euro symbol -- never defaults to \$', () {
      expect(formatMoney(412.0, 'EUR'), '€412.00');
    });

    test('formats GBP with the pound symbol', () {
      expect(formatMoney(50, 'GBP'), '£50.00');
    });

    test('rounds to whole numbers at 1000 and above', () {
      expect(formatMoney(1234.56, 'USD'), r'$1235');
    });

    test('is case-insensitive on the currency code', () {
      expect(formatMoney(10, 'usd'), r'$10.00');
    });

    test('falls back to the bare code as a suffix for an unrecognized currency', () {
      expect(formatMoney(10, 'ZAR'), '10.00 ZAR');
    });

    test('falls back to a bare number for a null currency, never guessing \$', () {
      expect(formatMoney(10, null), '10.00');
    });

    test('falls back to a bare number for an empty currency', () {
      expect(formatMoney(10, ''), '10.00');
    });

    test('prefixes a negative amount with a minus sign, symbol stays before the number', () {
      expect(formatMoney(-25.5, 'USD'), r'-$25.50');
    });
  });
}
