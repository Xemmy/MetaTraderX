import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:android_app/core/models/broker_symbol.dart';
import 'package:android_app/core/utils/symbol_normalizer.dart';

void main() {
  test('matches the bridge on the shared vectors', () {
    final file = File('../vps_bridge/test/fixtures/symbol_normalize_vectors.json');
    final vectors = jsonDecode(file.readAsStringSync()) as List;
    for (final v in vectors) {
      final m = v as Map<String, dynamic>;
      expect(normalizeSymbolId(m['input'] as String), m['canonical'], reason: m['input'] as String);
    }
  });

  SymbolCatalog catalogOf(List<String> names) => SymbolCatalog(
        symbols: [for (final n in names) BrokerSymbol(broker: n, canonical: normalizeSymbolId(n))],
        synced: true,
      );

  test('US100.cash verifies against NAS100 and USTEC brokers', () {
    expect(catalogOf(['EURUSD', 'NAS100']).contains('US100.cash'), isTrue);
    expect(catalogOf(['EURUSD', 'USTEC']).resolve('US100.cash')?.broker, 'USTEC');
  });

  test('US100.cash stays unverified when the broker has no Nasdaq symbol', () {
    expect(catalogOf(['EURUSD', 'US30']).contains('US100.cash'), isFalse);
  });
}
