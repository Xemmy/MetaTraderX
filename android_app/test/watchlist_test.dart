import 'package:android_app/core/settings/watchlist_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('sanitizeWatchlistSymbol', () {
    test('uppercases and keeps only A-Z, 0-9 and dot', () {
      expect(sanitizeWatchlistSymbol('eurusd'), 'EURUSD');
      expect(sanitizeWatchlistSymbol('EURUSD.a'), 'EURUSD.A');
      expect(sanitizeWatchlistSymbol(' xau/usd '), 'XAUUSD');
    });

    test('strips markup entirely -- this is the webview injection guard', () {
      expect(sanitizeWatchlistSymbol('"<script>alert(1)</script>'), 'SCRIPTALERT1SCRIPT');
      expect(sanitizeWatchlistSymbol('");evil()//'), 'EVIL');
    });
  });

  group('WatchlistRepository', () {
    test('load falls back to the default symbols on a fresh install', () async {
      SharedPreferences.setMockInitialValues(const {});
      expect(await WatchlistRepository().load(), WatchlistRepository.defaultSymbols);
    });

    test('save/load round-trips an edited list in order', () async {
      SharedPreferences.setMockInitialValues(const {});
      final repository = WatchlistRepository();
      await repository.save(const ['XAUUSD', 'EURUSD']);
      expect(await repository.load(), const ['XAUUSD', 'EURUSD']);
    });
  });

  group('WatchlistNotifier', () {
    WatchlistNotifier makeNotifier() {
      SharedPreferences.setMockInitialValues(const {});
      return WatchlistNotifier(WatchlistRepository());
    }

    test('add sanitizes and ignores duplicates/empty input', () {
      final notifier = makeNotifier();
      notifier.add(' nzdusd ');
      expect(notifier.state.last, 'NZDUSD');

      final before = [...notifier.state];
      notifier.add('EURUSD'); // already in defaults
      notifier.add('!!!'); // sanitizes to nothing
      expect(notifier.state, before);
    });

    test('remove drops exactly the named symbol', () {
      final notifier = makeNotifier();
      notifier.remove('GBPUSD');
      expect(notifier.state.contains('GBPUSD'), isFalse);
      expect(notifier.state.length, WatchlistRepository.defaultSymbols.length - 1);
    });

    test('reorder follows ReorderableListView index conventions', () {
      final notifier = makeNotifier();
      // Defaults: EURUSD, GBPUSD, USDJPY, XAUUSD, BTCUSD.
      notifier.reorder(0, 3); // drag EURUSD below USDJPY
      expect(notifier.state.sublist(0, 3), ['GBPUSD', 'USDJPY', 'EURUSD']);

      notifier.reorder(4, 0); // drag BTCUSD (still last) to the top
      expect(notifier.state.first, 'BTCUSD');
    });
  });
}
