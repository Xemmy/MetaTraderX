import 'package:android_app/core/help/help_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  helpLinkTests();
  test('entries have unique ids and non-empty text', () {
    final ids = kHelpCatalog.map((e) => e.id).toSet();
    expect(ids.length, kHelpCatalog.length);
    for (final e in kHelpCatalog) {
      expect(e.term.trim(), isNotEmpty);
      expect(e.summary.trim().length, greaterThan(20));
    }
  });

  test('covers the core terms', () {
    final terms = kHelpCatalog.map((e) => e.term.toLowerCase()).join('|');
    for (final needle in ['tranche', 'fibl', 'chandelier', 'kill switch', 'rescue hedge', 'regime']) {
      expect(terms, contains(needle));
    }
  });

  test('help text never describes how secrets are stored or protected', () {
    final banned = RegExp(r'stored securely|encrypted|plaintext|not stored on this phone', caseSensitive: false);
    for (final e in kHelpCatalog) {
      expect(banned.hasMatch('${e.term} ${e.summary} ${e.example ?? ''}'), isFalse, reason: e.id);
    }
  });

  test('help text never promises profit or recovery', () {
    final banned = RegExp(r'guarantee|risk[- ]free|passive income', caseSensitive: false);
    for (final e in kHelpCatalog) {
      expect(banned.hasMatch(e.summary), isFalse, reason: e.id);
    }
  });

  test('search matches term and summary, ignoring case; empty returns all', () {
    expect(searchHelp('').length, kHelpCatalog.length);
    expect(searchHelp('CHANDELIER').any((e) => e.id == 'chandelier'), isTrue);
    expect(searchHelp('volume-weighted').any((e) => e.id == 'vwap_fade'), isTrue);
    expect(searchHelp('zzzz-no-match'), isEmpty);
  });
}

void helpLinkTests() {
  test('helpEntryById finds an entry and returns null for an unknown id', () {
    expect(helpEntryById('rescue_hedge')?.term, isNotNull);
    expect(helpEntryById('nope'), isNull);
  });

  test('every helpId used by an info icon exists in the catalog', () {
    for (final id in ['rescue_hedge', 'reanchor', 'grid']) {
      expect(helpEntryById(id), isNotNull, reason: id);
    }
  });
}
