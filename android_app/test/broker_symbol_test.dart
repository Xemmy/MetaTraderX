import 'package:android_app/core/models/broker_symbol.dart';
import 'package:android_app/core/models/symbol_category.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SymbolCatalog.fromJson', () {
    test('parses the AVAILABLE_SYMBOLS shape (pairs under `symbols`)', () {
      final catalog = SymbolCatalog.fromJson({
        'accountId': '500123',
        'symbols': [
          {'broker': 'EURUSDm', 'canonical': 'EURUSD'},
          {'broker': 'GOLD', 'canonical': 'XAUUSD'},
        ],
        'synced': true,
        'truncated': false,
      });

      expect(catalog.symbols.map((s) => s.broker), ['EURUSDm', 'GOLD']);
      expect(catalog.symbols.map((s) => s.canonical), ['EURUSD', 'XAUUSD']);
      expect(catalog.synced, isTrue);
    });

    test('parses the MARKET_WATCH_SYMBOLS shape (pairs under `entries`)', () {
      final catalog = SymbolCatalog.fromJson({
        'symbols': ['EURUSDm', 'GOLD'],
        'entries': [
          {'broker': 'EURUSDm', 'canonical': 'EURUSD'},
          {'broker': 'GOLD', 'canonical': 'XAUUSD'},
        ],
        'count': 2,
        'truncated': false,
      });

      expect(catalog.symbols.map((s) => s.broker), ['EURUSDm', 'GOLD']);
      // A push exists only because a terminal reported in, so its arrival
      // is itself the sync -- unlike AVAILABLE_SYMBOLS it carries no flag.
      expect(catalog.synced, isTrue);
    });

    test('falls back to bare strings from an older, unenriched bridge', () {
      final catalog = SymbolCatalog.fromJson({
        'symbols': ['EURUSD', 'XAUUSDm'],
      });

      expect(catalog.symbols.map((s) => s.broker), ['EURUSD', 'XAUUSDm']);
      // No canonical ids available, so each name is only its own id --
      // exact matching still works, cross-broker aliasing is simply absent.
      expect(catalog.symbols.map((s) => s.canonical), ['EURUSD', 'XAUUSDm']);
      expect(catalog.resolve('XAUUSD'), isNull);
    });

    test('reports an unsynced catalog rather than an empty broker', () {
      final catalog = SymbolCatalog.fromJson({'symbols': <dynamic>[], 'synced': false});
      expect(catalog.isEmpty, isTrue);
      expect(catalog.synced, isFalse);
    });

    test('skips malformed entries instead of throwing', () {
      final catalog = SymbolCatalog.fromJson({
        'symbols': [
          {'broker': '', 'canonical': 'EURUSD'},
          {'broker': 'GBPUSD'},
          42,
        ],
      });
      expect(catalog.symbols.map((s) => s.broker), ['GBPUSD']);
      expect(catalog.symbols.single.canonical, 'GBPUSD');
    });
  });

  group('SymbolCatalog.resolve', () {
    const catalog = SymbolCatalog(
      symbols: [
        BrokerSymbol(broker: 'EURUSDm', canonical: 'EURUSD'),
        BrokerSymbol(broker: 'XAUUSDm', canonical: 'XAUUSD'),
      ],
      synced: true,
    );

    test('never rewrites a symbol the broker already carries verbatim', () {
      expect(catalog.resolve('XAUUSDm')?.broker, 'XAUUSDm');
    });

    test('maps a canonical id onto the broker spelling', () {
      expect(catalog.resolve('XAUUSD')?.broker, 'XAUUSDm');
    });

    test('corrects casing against the broker spelling', () {
      expect(catalog.resolve('xauusdm')?.broker, 'XAUUSDm');
    });

    test('returns null for an instrument this broker does not carry', () {
      expect(catalog.resolve('USDJPY'), isNull);
      expect(catalog.contains('USDJPY'), isFalse);
    });

    test('picks the plainest spelling when several variants exist', () {
      const multi = SymbolCatalog(
        symbols: [
          BrokerSymbol(broker: 'XAUUSD.raw', canonical: 'XAUUSD'),
          BrokerSymbol(broker: 'XAUUSD', canonical: 'XAUUSD'),
        ],
        synced: true,
      );
      // Typed names are canonicalized like the bridge does (GOLD -> XAUUSD),
      // and the plainest variant still wins.
      expect(multi.resolve('GOLD')?.broker, 'XAUUSD');
      expect(multi.resolve('XAUUSD')?.broker, 'XAUUSD');
    });

    test('an unsynced catalog confirms nothing', () {
      const unsynced = SymbolCatalog();
      expect(unsynced.contains('EURUSD'), isFalse);
    });
  });

  group('BrokerSymbol.matches', () {
    const gold = BrokerSymbol(broker: 'XAUUSDm', canonical: 'XAUUSD');

    test('matches on either spelling, case-insensitively', () {
      expect(gold.matches('xau'), isTrue);
      expect(gold.matches('XAUUSDM'), isTrue);
      expect(gold.matches('usd'), isTrue);
    });

    test('an empty query matches everything', () {
      expect(gold.matches('   '), isTrue);
    });

    test('does not match an unrelated query', () {
      expect(gold.matches('EUR'), isFalse);
    });
  });

  group('categorize', () {
    BrokerSymbol sym(String broker, String canonical) => BrokerSymbol(broker: broker, canonical: canonical);

    test('USD-crossed pairs are majors', () {
      expect(categorize(sym('EURUSDm', 'EURUSD')), SymbolCategory.fxMajors);
      expect(categorize(sym('USDJPY', 'USDJPY')), SymbolCategory.fxMajors);
    });

    test('crosses between major currencies are minors', () {
      expect(categorize(sym('EURGBP', 'EURGBP')), SymbolCategory.fxMinors);
      expect(categorize(sym('AUDNZD', 'AUDNZD')), SymbolCategory.fxMinors);
    });

    test('exotics with one recognizable leg fall under minors', () {
      expect(categorize(sym('USDTRY', 'USDTRY')), SymbolCategory.fxMinors);
    });

    test('metals and energy group together regardless of broker spelling', () {
      expect(categorize(sym('XAUUSDm', 'XAUUSD')), SymbolCategory.metalsEnergy);
      expect(categorize(sym('GOLD', 'XAUUSD')), SymbolCategory.metalsEnergy);
      expect(categorize(sym('USOIL.cash', 'USOIL')), SymbolCategory.metalsEnergy);
    });

    test('index CFDs are indices', () {
      expect(categorize(sym('US30.cash', 'US30')), SymbolCategory.indices);
      expect(categorize(sym('DAX', 'GER40')), SymbolCategory.indices);
    });

    test('crypto CFDs group together regardless of broker suffix', () {
      expect(categorize(sym('BTCUSD.m', 'BTCUSD')), SymbolCategory.crypto);
      expect(categorize(sym('ETHUSDm', 'ETHUSD')), SymbolCategory.crypto);
    });

    test('anything unbucketed is null, and so only shows under All', () {
      final tesla = sym('TSLA', 'TSLA');
      expect(categorize(tesla), isNull);
      expect(SymbolCategory.all.contains(tesla), isTrue);
      expect(SymbolCategory.fxMajors.contains(tesla), isFalse);
    });
  });
}
