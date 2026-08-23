import 'package:android_app/core/utils/symbol_currency.dart';
import 'package:flutter_test/flutter_test.dart';

/// currenciesForSymbol backs the News panel's exposure filter
/// (docs/NEWS_FEED_PLAN.md's "Two open problems" #1). The documented
/// fallback -- a symbol that does not decompose into two recognised fiat
/// codes is treated as USD-exposed rather than dropped -- is the load-
/// bearing behaviour here: silently dropping a gold or index position
/// would hide an FOMC decision from exactly the trader who needs it.
void main() {
  group('currenciesForSymbol', () {
    test('a plain forex pair decomposes into both legs', () {
      expect(currenciesForSymbol('EURUSD'), {'EUR', 'USD'});
      expect(currenciesForSymbol('GBPJPY'), {'GBP', 'JPY'});
    });

    test('a broker-suffixed pair still decomposes -- the suffix is ignored', () {
      expect(currenciesForSymbol('EURUSDm'), {'EUR', 'USD'});
      expect(currenciesForSymbol('EURUSD.a'), {'EUR', 'USD'});
      expect(currenciesForSymbol('GBPUSD_i'), {'GBP', 'USD'});
      expect(currenciesForSymbol('EURUSDrfx'), {'EUR', 'USD'});
    });

    test('gold/silver keep only the quote currency -- no calendar publishes XAU/XAG events', () {
      expect(currenciesForSymbol('XAUUSD'), {'USD'});
      expect(currenciesForSymbol('XAGUSD'), {'USD'});
      expect(currenciesForSymbol('XAUUSDm'), {'USD'});
    });

    test('crypto keeps only the quote currency -- no macro calendar for the coin leg', () {
      expect(currenciesForSymbol('BTCUSD'), {'USD'});
      expect(currenciesForSymbol('ETHUSD'), {'USD'});
    });

    test('an index falls back to USD rather than being dropped', () {
      expect(currenciesForSymbol('GER40'), {'USD'});
      expect(currenciesForSymbol('US30'), {'USD'});
      expect(currenciesForSymbol('JP225'), {'USD'});
      expect(currenciesForSymbol('NAS100'), {'USD'});
    });

    test('an unrecognised or empty symbol falls back to USD, never an empty set', () {
      expect(currenciesForSymbol(''), {'USD'});
      expect(currenciesForSymbol('???'), {'USD'});
    });

    test('a gold pair quoted in a non-USD currency keeps that quote leg', () {
      expect(currenciesForSymbol('XAUEUR'), {'EUR'});
    });
  });
}
