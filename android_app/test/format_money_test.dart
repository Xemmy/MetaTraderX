import 'package:android_app/core/utils/format_money.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('formatMoney', () {
    test('formats USD with the \$ symbol and two decimals', () {
      expect(formatMoney(412.5, 'USD'), r'$412.50');
    });

    test('formats EUR with the euro symbol -- never defaults to \$', () {
      expect(formatMoney(412.0, 'EUR'), '€412.00');
    });

    test('formats GBP with the pound symbol', () {
      expect(formatMoney(50, 'GBP'), '£50.00');
    });

    // Was `$1235`. Dropping the cents above 1000 lost them on essentially
    // every real account, which is not a rounding call this app gets to make.
    test('keeps the cents above 1000 and groups the thousands', () {
      expect(formatMoney(1234.56, 'USD'), r'$1,234.56');
    });

    test('groups larger amounts every three digits', () {
      expect(formatMoney(1234567.89, 'USD'), r'$1,234,567.89');
      expect(formatMoney(1000, 'USD'), r'$1,000.00');
      expect(formatMoney(999.99, 'USD'), r'$999.99');
    });

    // Yen has no minor unit in practice, so two decimals invented precision
    // that does not exist.
    // Non-tie values on purpose: .5 would make this assert Dart's
    // half-rounding rule rather than the thing under test, which is that
    // yen carries no decimal places at all.
    test('renders yen without decimals', () {
      expect(formatMoney(412.4, 'JPY'), '¥412');
      expect(formatMoney(1234567, 'JPY'), '¥1,234,567');
    });

    test('an explicit decimals argument overrides the per-currency default', () {
      expect(formatMoney(412.4, 'USD', decimals: 0), r'$412');
      expect(formatMoney(412.5, 'JPY', decimals: 2), '¥412.50');
    });

    test('is case-insensitive on the currency code', () {
      expect(formatMoney(10, 'usd'), r'$10.00');
      expect(formatMoney(10, 'jpy'), '¥10');
    });

    test('falls back to the bare code as a suffix for an unrecognized currency', () {
      expect(formatMoney(10, 'ZAR'), '10.00 ZAR');
    });

    test('preserves the code as written when falling back', () {
      expect(formatMoney(10, 'zar'), '10.00 zar');
    });

    test('falls back to a bare number for a null currency, never guessing \$', () {
      expect(formatMoney(10, null), '10.00');
    });

    test('falls back to a bare number for an empty currency', () {
      expect(formatMoney(10, ''), '10.00');
    });

    test('prefixes a negative amount with a minus sign, symbol stays before the number', () {
      expect(formatMoney(-25.5, 'USD'), r'-$25.50');
      expect(formatMoney(-1234.56, 'USD'), r'-$1,234.56');
    });

    test('does not sign zero', () {
      expect(formatMoney(0, 'USD'), r'$0.00');
    });
  });

  group('formatSignedMoney', () {
    test('prefixes a gain with +', () {
      expect(formatSignedMoney(12.5, 'USD'), r'+$12.50');
    });

    test('keeps formatMoney\'s own minus on a loss', () {
      expect(formatSignedMoney(-3, 'USD'), r'-$3.00');
    });

    test('leaves exactly zero unsigned', () {
      expect(formatSignedMoney(0, 'USD'), r'$0.00');
    });
  });
}
