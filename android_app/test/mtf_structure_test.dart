import 'package:flutter_test/flutter_test.dart';
import 'package:android_app/core/models/mtf_structure.dart';

/// An MTF_STRUCTURE payload as mt5_ea/MtfStructureAnalyzer.mqh's
/// BroadcastStructure emits it.
Map<String, dynamic> broadcast({Map<String, dynamic> overrides = const {}}) {
  return {
    'symbol': 'XAUUSD',
    'preset': 'SWING',
    'macroTf': 'D1',
    'swingTf': 'H4',
    'entryTf': 'M15',
    'requestId': '',
    'onDemand': false,
    'macroBias': 'RANGE_COMPRESSION',
    'swingBias': 'CONSOLIDATION',
    'entryBias': 'SWEEP_REVERT',
    'macroHigh': 4200.15,
    'macroLow': 4001.20,
    'macroRangePips': 1989.5,
    'macroAtr': 42.10,
    'swingHigh': 4185.00,
    'swingLow': 4025.40,
    'swingRangePips': 1596.0,
    'swingAtr': 18.35,
    'asianValid': true,
    'asianComplete': true,
    'asianHigh': 4142.00,
    'asianLow': 4118.30,
    'asianRangePips': 237.0,
    'asianBars': 28,
    'asianStartHourGmt': 0,
    'asianEndHourGmt': 7,
    'serverGmtOffsetMinutes': 120,
    'midPrice': 4130.55,
    'poiCount': 3,
    'pois': [
      {
        'kind': 'HTF_RESISTANCE_SUPPLY',
        'timeframe': 'D1',
        'price': 4200.15,
        'side': 'ABOVE',
        'distancePips': 696.0,
        'near': false,
      },
      {
        'kind': 'SESSION_SWEEP_HIGH',
        'timeframe': 'M15',
        'price': 4145.00,
        'side': 'ABOVE',
        'distancePips': 144.5,
        'near': true,
      },
      {
        'kind': 'HTF_SUPPORT_DEMAND',
        'timeframe': 'D1',
        'price': 4001.20,
        'side': 'BELOW',
        'distancePips': 1293.5,
        'near': false,
      },
    ],
    'timestamp': DateTime.now().millisecondsSinceEpoch,
    ...overrides,
  };
}

void main() {
  group('MtfStructureMap.fromJson', () {
    test('parses a full broadcast', () {
      final map = MtfStructureMap.fromJson(broadcast());

      expect(map.symbol, 'XAUUSD');
      expect(map.preset, StructurePreset.swing);
      expect(map.macroTf, 'D1');
      expect(map.swingTf, 'H4');
      expect(map.entryTf, 'M15');
      expect(map.macroBias, StructureMacroBias.rangeCompression);
      expect(map.swingBias, StructureSwingBias.consolidation);
      expect(map.entryBias, StructureEntryBias.sweepRevert);
      expect(map.macroHigh, 4200.15);
      expect(map.swingLow, 4025.40);
      expect(map.asianValid, isTrue);
      expect(map.asianBars, 28);
      expect(map.serverGmtOffsetMinutes, 120);
      expect(map.pois, hasLength(3));
    });

    test('normalizes the EA\'s empty requestId to null', () {
      // The periodic broadcast sends "", which must not be mistakable for a
      // correlation id an in-flight re-run could match against.
      expect(MtfStructureMap.fromJson(broadcast()).requestId, isNull);
      expect(
        MtfStructureMap.fromJson(broadcast(overrides: {'requestId': 'sr-42', 'onDemand': true})).requestId,
        'sr-42',
      );
    });

    test('returns an empty POI list when the key is missing', () {
      final json = broadcast()..remove('pois');
      expect(MtfStructureMap.fromJson(json).pois, isEmpty);
    });

    test('returns an empty POI list when the value is not a list', () {
      expect(MtfStructureMap.fromJson(broadcast(overrides: {'pois': 'nope'})).pois, isEmpty);
    });

    test('skips non-map entries inside the POI list', () {
      final map = MtfStructureMap.fromJson(broadcast(overrides: {
        'pois': [
          'garbage',
          42,
          {'kind': 'HTF_SUPPORT_DEMAND', 'timeframe': 'D1', 'price': 4001.2, 'side': 'BELOW', 'distancePips': 1.0, 'near': false},
        ],
      }));

      expect(map.pois, hasLength(1));
      expect(map.pois.single.kind, PoiKind.htfSupportDemand);
    });

    // A level whose kind this build doesn't recognize must be dropped, not
    // coerced into one of the five known kinds -- mislabelling a price is
    // worse than omitting it.
    test('drops a POI with an unknown kind rather than mislabelling it', () {
      final map = MtfStructureMap.fromJson(broadcast(overrides: {
        'pois': [
          {'kind': 'SOME_FUTURE_LEVEL', 'timeframe': 'D1', 'price': 4100.0, 'side': 'ABOVE', 'distancePips': 1.0, 'near': true},
        ],
      }));

      expect(map.pois, isEmpty);
    });

    test('drops a POI with no price', () {
      final map = MtfStructureMap.fromJson(broadcast(overrides: {
        'pois': [
          {'kind': 'HTF_SUPPORT_DEMAND', 'timeframe': 'D1', 'side': 'BELOW', 'distancePips': 1.0, 'near': false},
        ],
      }));

      expect(map.pois, isEmpty);
    });

    // An EA on a newer build must render as "no reading", never as a
    // confident verdict this app happened to have a slot for.
    test('falls back to unknown for unrecognized bias values', () {
      final map = MtfStructureMap.fromJson(broadcast(overrides: {
        'macroBias': 'SOMETHING_NEW',
        'swingBias': 'SOMETHING_NEW',
        'entryBias': 'SOMETHING_NEW',
      }));

      expect(map.macroBias, StructureMacroBias.unknown);
      expect(map.swingBias, StructureSwingBias.unknown);
      expect(map.entryBias, StructureEntryBias.unknown);
    });

    test('leaves preset null for an unrecognized preset, keeping the timeframes authoritative', () {
      final map = MtfStructureMap.fromJson(broadcast(overrides: {'preset': 'POSITION', 'macroTf': 'W1'}));

      expect(map.preset, isNull);
      expect(map.macroTf, 'W1');
    });

    test('nulls absent numeric fields instead of defaulting them to zero', () {
      final json = broadcast()
        ..remove('macroAtr')
        ..remove('midPrice');
      final map = MtfStructureMap.fromJson(json);

      expect(map.macroAtr, isNull);
      expect(map.midPrice, isNull);
    });

    test('poiFor and nearPois select correctly', () {
      final map = MtfStructureMap.fromJson(broadcast());

      expect(map.poiFor(PoiKind.sessionSweepHigh)?.price, 4145.00);
      expect(map.poiFor(PoiKind.midRangeEquilibrium), isNull);
      expect(map.nearPois.map((p) => p.kind), [PoiKind.sessionSweepHigh]);
    });

    test('orders POIs high to low, the way the ladder reads', () {
      final map = MtfStructureMap.fromJson(broadcast());
      final prices = map.poisByPriceDescending.map((p) => p.price).toList();

      expect(prices, [4200.15, 4145.00, 4001.20]);
    });

    test('flags a reading past the staleness window', () {
      final old = DateTime.now().subtract(const Duration(minutes: 30)).millisecondsSinceEpoch;
      final fresh = MtfStructureMap.fromJson(broadcast());
      final stale = MtfStructureMap.fromJson(broadcast(overrides: {'timestamp': old}));

      expect(fresh.isStale, isFalse);
      expect(stale.isStale, isTrue);
      expect(stale.age!.inMinutes, greaterThanOrEqualTo(29));
    });

    test('reports no age when the EA sent no timestamp', () {
      final map = MtfStructureMap.fromJson(broadcast(overrides: {'timestamp': 0}));

      expect(map.age, isNull);
      expect(map.isStale, isFalse);
    });
  });

  group('MtfStructureSnapshot.fromJson', () {
    test('carries no map when the bridge reports it unavailable', () {
      final snapshot = MtfStructureSnapshot.fromJson({
        'symbol': 'EURUSD',
        'available': false,
        'message': 'The EA is reporting on XAUUSD.',
        'pois': <dynamic>[],
        'asOfMs': null,
        'ageMs': null,
        'stale': false,
      });

      expect(snapshot.available, isFalse);
      expect(snapshot.map, isNull);
      expect(snapshot.message, contains('XAUUSD'));
    });

    test('parses the map and maps asOfMs onto the map timestamp', () {
      final asOf = DateTime.now().subtract(const Duration(minutes: 30)).millisecondsSinceEpoch;
      final snapshot = MtfStructureSnapshot.fromJson({
        ...broadcast(),
        'available': true,
        'message': 'D1 is compressing.',
        'asOfMs': asOf,
        'ageMs': 30 * 60 * 1000,
        'stale': true,
      });

      expect(snapshot.available, isTrue);
      expect(snapshot.stale, isTrue);
      expect(snapshot.map, isNotNull);
      expect(snapshot.map!.macroBias, StructureMacroBias.rangeCompression);
      // Without the asOfMs -> timestamp mapping the parsed map would report
      // no age at all and never look stale.
      expect(snapshot.map!.isStale, isTrue);
    });
  });
}
