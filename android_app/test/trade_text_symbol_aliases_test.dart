import 'package:android_app/core/models/broker_symbol.dart';
import 'package:android_app/core/utils/trade_text_symbol_aliases.dart';
import 'package:flutter_test/flutter_test.dart';

SymbolCatalog _catalogOf(List<(String broker, String canonical)> pairs) {
  return SymbolCatalog(
    symbols: [for (final (broker, canonical) in pairs) BrokerSymbol(broker: broker, canonical: canonical)],
    synced: true,
  );
}

void main() {
  group('resolveTradeTextSymbol', () {
    test('resolves a symbol already in the catalog\'s own spelling', () {
      final catalog = _catalogOf([('XAUUSDm', 'XAUUSD')]);
      expect(resolveTradeTextSymbol('XAUUSDm', catalog)?.broker, 'XAUUSDm');
    });

    test('resolves a canonical id to the broker spelling', () {
      final catalog = _catalogOf([('XAUUSDm', 'XAUUSD')]);
      // "gold" isn't in the catalog under any spelling and isn't in the slang
      // table either -- confirms this doesn't fuzzy-match past exact/aliased
      // hits.
      expect(resolveTradeTextSymbol('gold', catalog), isNull);
      expect(resolveTradeTextSymbol('XAUUSD', catalog)?.broker, 'XAUUSDm');
    });

    test('collapses a spaced pair form ("EUR USD") to a compact symbol', () {
      final catalog = _catalogOf([('EURUSD', 'EURUSD')]);
      expect(resolveTradeTextSymbol('EUR USD', catalog)?.broker, 'EURUSD');
    });

    test('collapses a slashed pair form ("EUR/USD")', () {
      final catalog = _catalogOf([('EURUSD', 'EURUSD')]);
      expect(resolveTradeTextSymbol('EUR/USD', catalog)?.broker, 'EURUSD');
    });

    test('resolves cable/aussie/kiwi/loonie/euro slang', () {
      final catalog = _catalogOf([
        ('GBPUSD', 'GBPUSD'),
        ('AUDUSD', 'AUDUSD'),
        ('NZDUSD', 'NZDUSD'),
        ('USDCAD', 'USDCAD'),
        ('EURUSD', 'EURUSD'),
      ]);
      expect(resolveTradeTextSymbol('cable', catalog)?.broker, 'GBPUSD');
      expect(resolveTradeTextSymbol('Aussie', catalog)?.broker, 'AUDUSD');
      expect(resolveTradeTextSymbol('KIWI', catalog)?.broker, 'NZDUSD');
      expect(resolveTradeTextSymbol('loonie', catalog)?.broker, 'USDCAD');
      expect(resolveTradeTextSymbol('euro', catalog)?.broker, 'EURUSD');
    });

    test('resolves BTC/ETH/SPX/S&P slang', () {
      final catalog = _catalogOf([
        ('BTCUSDm', 'BTCUSD'),
        ('ETHUSDm', 'ETHUSD'),
        ('US500', 'US500'),
      ]);
      expect(resolveTradeTextSymbol('btc', catalog)?.broker, 'BTCUSDm');
      expect(resolveTradeTextSymbol('ETH', catalog)?.broker, 'ETHUSDm');
      expect(resolveTradeTextSymbol('spx', catalog)?.broker, 'US500');
      expect(resolveTradeTextSymbol('S&P', catalog)?.broker, 'US500');
    });

    test('falls back to the model\'s canonical guess when the phrase itself does not resolve', () {
      final catalog = _catalogOf([('XAUUSDm', 'XAUUSD')]);
      expect(resolveTradeTextSymbol('the shiny metal', catalog, modelGuess: 'XAUUSD')?.broker, 'XAUUSDm');
    });

    test('never guesses a symbol that does not actually exist on this broker', () {
      final catalog = _catalogOf([('EURUSD', 'EURUSD')]);
      expect(resolveTradeTextSymbol('bitcoin', catalog, modelGuess: 'BTCUSD'), isNull);
    });

    test('returns null for a phrase with no match anywhere', () {
      final catalog = _catalogOf([('EURUSD', 'EURUSD')]);
      expect(resolveTradeTextSymbol('completely unknown instrument', catalog), isNull);
    });

    test('an empty catalog resolves nothing', () {
      final catalog = _catalogOf(const []);
      expect(resolveTradeTextSymbol('cable', catalog), isNull);
    });
  });
}
