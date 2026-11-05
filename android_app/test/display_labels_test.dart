import 'package:android_app/core/utils/display_labels.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('countOf', () {
    test('one is singular, everything else plural', () {
      expect(countOf(1, 'event'), '1 event');
      expect(countOf(0, 'event'), '0 events');
      expect(countOf(2, 'pair'), '2 pairs');
    });

    test('takes an irregular plural', () {
      expect(countOf(3, 'entry', 'entries'), '3 entries');
      expect(countOf(1, 'entry', 'entries'), '1 entry');
    });
  });

  group('shortGroupLabel', () {
    test("a manual order's 32-hex nonce becomes a short #id", () {
      expect(shortGroupLabel('9F8E7D6C5B4A39281706F5E4D3C2B1A0'), '#9f8e7d');
    });

    test('meaningful ids stay exactly as they are', () {
      expect(shortGroupLabel('grid-eur'), 'grid-eur');
      expect(shortGroupLabel('grid-1'), 'grid-1');
      expect(shortGroupLabel('GBPUSD'), 'GBPUSD');
      // Long but not hex: a readable id is never truncated.
      expect(shortGroupLabel('night-scalp-xauusd-2'), 'night-scalp-xauusd-2');
    });

    test('short hex stays as is', () {
      expect(shortGroupLabel('abc123'), 'abc123');
    });
  });
}
