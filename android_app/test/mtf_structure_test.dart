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

/// The fair value gap fields an EA 4.50+ build appends to [broadcast], for
/// the same XAUUSD reading (mid 4130.55, 0.1 pip). Spread into
/// `broadcast(overrides: ...)`. H4 was scanned and has nothing open.
Map<String, dynamic> fvgFields() {
  return {
    'fvgLookbackBars': 200,
    'fvgTimeframes': ['M15', 'H1', 'H4'],
    'fvgs': [
      {
        'timeframe': 'M15',
        'direction': 'BEARISH',
        'top': 4133.00,
        'bottom': 4131.20,
        'side': 'ABOVE',
        'distancePips': 6.5,
        'sizePips': 18.0,
        'filledPercent': 40.0,
        'ageBars': 4,
        'near': true,
      },
      {
        'timeframe': 'M15',
        'direction': 'BULLISH',
        'top': 4126.40,
        'bottom': 4121.90,
        'side': 'BELOW',
        'distancePips': 41.5,
        'sizePips': 45.0,
        'filledPercent': 0.0,
        'ageBars': 9,
        'near': false,
      },
      {
        'timeframe': 'H1',
        'direction': 'BULLISH',
        'top': 4104.25,
        'bottom': 4098.00,
        'side': 'BELOW',
        'distancePips': 263.0,
        'sizePips': 62.5,
        'filledPercent': 12.5,
        'ageBars': 14,
        'near': false,
      },
    ],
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
        MtfStructureMap.fromJson(
          broadcast(overrides: {'requestId': 'sr-42', 'onDemand': true}),
        ).requestId,
        'sr-42',
      );
    });

    test('returns an empty POI list when the key is missing', () {
      final json = broadcast()..remove('pois');
      expect(MtfStructureMap.fromJson(json).pois, isEmpty);
    });

    test('returns an empty POI list when the value is not a list', () {
      expect(
        MtfStructureMap.fromJson(broadcast(overrides: {'pois': 'nope'})).pois,
        isEmpty,
      );
    });

    test('skips non-map entries inside the POI list', () {
      final map = MtfStructureMap.fromJson(
        broadcast(
          overrides: {
            'pois': [
              'garbage',
              42,
              {
                'kind': 'HTF_SUPPORT_DEMAND',
                'timeframe': 'D1',
                'price': 4001.2,
                'side': 'BELOW',
                'distancePips': 1.0,
                'near': false,
              },
            ],
          },
        ),
      );

      expect(map.pois, hasLength(1));
      expect(map.pois.single.kind, PoiKind.htfSupportDemand);
    });

    // A level whose kind this build doesn't recognize must be dropped, not
    // coerced into one of the five known kinds -- mislabelling a price is
    // worse than omitting it.
    test('drops a POI with an unknown kind rather than mislabelling it', () {
      final map = MtfStructureMap.fromJson(
        broadcast(
          overrides: {
            'pois': [
              {
                'kind': 'SOME_FUTURE_LEVEL',
                'timeframe': 'D1',
                'price': 4100.0,
                'side': 'ABOVE',
                'distancePips': 1.0,
                'near': true,
              },
            ],
          },
        ),
      );

      expect(map.pois, isEmpty);
    });

    test('drops a POI with no price', () {
      final map = MtfStructureMap.fromJson(
        broadcast(
          overrides: {
            'pois': [
              {
                'kind': 'HTF_SUPPORT_DEMAND',
                'timeframe': 'D1',
                'side': 'BELOW',
                'distancePips': 1.0,
                'near': false,
              },
            ],
          },
        ),
      );

      expect(map.pois, isEmpty);
    });

    // An EA on a newer build must render as "no reading", never as a
    // confident verdict this app happened to have a slot for.
    test('falls back to unknown for unrecognized bias values', () {
      final map = MtfStructureMap.fromJson(
        broadcast(
          overrides: {
            'macroBias': 'SOMETHING_NEW',
            'swingBias': 'SOMETHING_NEW',
            'entryBias': 'SOMETHING_NEW',
          },
        ),
      );

      expect(map.macroBias, StructureMacroBias.unknown);
      expect(map.swingBias, StructureSwingBias.unknown);
      expect(map.entryBias, StructureEntryBias.unknown);
    });

    test(
      'leaves preset null for an unrecognized preset, keeping the timeframes authoritative',
      () {
        final map = MtfStructureMap.fromJson(
          broadcast(overrides: {'preset': 'POSITION', 'macroTf': 'W1'}),
        );

        expect(map.preset, isNull);
        expect(map.macroTf, 'W1');
      },
    );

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
      final old = DateTime.now()
          .subtract(const Duration(minutes: 30))
          .millisecondsSinceEpoch;
      final fresh = MtfStructureMap.fromJson(broadcast());
      final stale = MtfStructureMap.fromJson(
        broadcast(overrides: {'timestamp': old}),
      );

      expect(fresh.isStale, isFalse);
      expect(stale.isStale, isTrue);
      expect(stale.age!.inMinutes, greaterThanOrEqualTo(29));
    });

    test('reports no age when the EA sent no timestamp', () {
      final map = MtfStructureMap.fromJson(
        broadcast(overrides: {'timestamp': 0}),
      );

      expect(map.age, isNull);
      expect(map.isStale, isFalse);
    });
  });

  group('MtfStructureMap.fromJson -- Indicator Confluence Layer', () {
    test('defaults to unknown/null when the EA build predates this layer', () {
      final map = MtfStructureMap.fromJson(broadcast());

      expect(map.vwap, isNull);
      expect(map.entryAtr, isNull);
      expect(map.trendStatus, StructureTrendStatus.unknown);
      expect(map.stochZone, StructureStochZone.unknown);
      expect(map.directionalBias, StructureDirectionalBias.unknown);
      expect(map.confidence, isNull);
      expect(map.invalidationNote, isNull);
      expect(map.hasConfluenceSetup, isFalse);
    });

    test('parses a full confluence reading', () {
      final map = MtfStructureMap.fromJson(
        broadcast(
          overrides: {
            'vwap': 4128.00,
            'vwapUpperBand1': 4136.00,
            'vwapLowerBand1': 4120.00,
            'vwapUpperBand2': 4144.00,
            'vwapLowerBand2': 4112.00,
            'ema9': 4131.20,
            'ema21': 4125.60,
            'trendStatus': 'BULLISH_CROSSOVER',
            'entryAtr': 6.40,
            'stochK': 72.5,
            'stochD': 68.1,
            'stochZone': 'NEUTRAL',
            'directionalBias': 'BULLISH',
            'confidence': 'MEDIUM',
            'entryZoneLow': 4126.40,
            'entryZoneHigh': 4130.55,
            'stopLoss': 4120.40,
            'takeProfit1': 4149.20,
            'takeProfit2': 4168.40,
            'invalidationNote':
                'Invalidated on a close back below VWAP (4128.00).',
          },
        ),
      );

      expect(map.vwap, 4128.00);
      expect(map.vwapUpperBand1, 4136.00);
      expect(map.ema9, 4131.20);
      expect(map.trendStatus, StructureTrendStatus.bullishCrossover);
      expect(map.entryAtr, 6.40);
      expect(map.stochK, 72.5);
      expect(map.stochZone, StructureStochZone.neutral);
      expect(map.directionalBias, StructureDirectionalBias.bullish);
      expect(map.confidence, StructureConfidence.medium);
      expect(map.stopLoss, 4120.40);
      expect(map.takeProfit1, 4149.20);
      expect(map.takeProfit2, 4168.40);
      expect(map.invalidationNote, contains('VWAP'));
      expect(map.hasConfluenceSetup, isTrue);
    });

    test('a NEUTRAL directional bias has no confluence setup to render', () {
      final map = MtfStructureMap.fromJson(
        broadcast(
          overrides: {
            'directionalBias': 'NEUTRAL',
            'confidence': 'LOW',
            'stopLoss': 0.0,
            'takeProfit1': 0.0,
            'takeProfit2': 0.0,
            'invalidationNote': '',
          },
        ),
      );

      expect(map.directionalBias, StructureDirectionalBias.neutral);
      expect(map.hasConfluenceSetup, isFalse);
    });

    // An EA on a newer build emitting a bias/status/zone this app doesn't
    // know about must render as "no reading", never a confident verdict --
    // same rule the macro/swing/entry biases above already follow.
    test('falls back to unknown for unrecognized confluence enum values', () {
      final map = MtfStructureMap.fromJson(
        broadcast(
          overrides: {
            'trendStatus': 'SOMETHING_NEW',
            'stochZone': 'SOMETHING_NEW',
            'directionalBias': 'SOMETHING_NEW',
            'confidence': 'SOMETHING_NEW',
          },
        ),
      );

      expect(map.trendStatus, StructureTrendStatus.unknown);
      expect(map.stochZone, StructureStochZone.unknown);
      expect(map.directionalBias, StructureDirectionalBias.unknown);
      expect(map.confidence, isNull);
    });
  });

  group('MtfStructureMap.fromJson -- fair value gaps', () {
    Map<String, dynamic> gap(Map<String, dynamic> overrides) => {
      ...(fvgFields()['fvgs'] as List).first as Map<String, dynamic>,
      ...overrides,
    };

    test('parses the gaps and the scanned timeframes', () {
      final map = MtfStructureMap.fromJson(broadcast(overrides: fvgFields()));

      expect(map.reportsFvgs, isTrue);
      expect(map.fvgLookbackBars, 200);
      expect(map.fvgTimeframes, ['M15', 'H1', 'H4']);
      expect(map.fvgs, hasLength(3));

      final above = map.fvgs.first;
      expect(above.timeframe, 'M15');
      expect(above.direction, FvgDirection.bearish);
      expect(above.side, PoiSide.above);
      expect(above.top, 4133.00);
      expect(above.bottom, 4131.20);
      expect(above.distancePips, 6.5);
      expect(above.sizePips, 18.0);
      expect(above.filledPercent, 40.0);
      expect(above.ageBars, 4);
      expect(above.near, isTrue);
      expect(map.nearFvgs, [above]);
    });

    // An EA build before 4.50 (or InpMtfFvgEnabled off) sends none of the
    // fields, which must not read as "scanned, none open".
    test('reports nothing when the EA does not send fvgTimeframes', () {
      final map = MtfStructureMap.fromJson(broadcast());

      expect(map.reportsFvgs, isFalse);
      expect(map.fvgTimeframes, isNull);
      expect(map.fvgLookbackBars, isNull);
      expect(map.fvgs, isEmpty);
    });

    test('ignores a stray gap list without its scanned timeframes', () {
      final fields = fvgFields()..remove('fvgTimeframes');
      final map = MtfStructureMap.fromJson(broadcast(overrides: fields));

      expect(map.reportsFvgs, isFalse);
      expect(map.fvgs, isEmpty);
    });

    test('keeps an empty scan distinct from no gap data', () {
      final map = MtfStructureMap.fromJson(
        broadcast(overrides: {'fvgTimeframes': <String>[], 'fvgs': []}),
      );

      expect(map.reportsFvgs, isTrue);
      expect(map.fvgTimeframes, isEmpty);
      expect(map.fvgs, isEmpty);
    });

    test('orders timeframes shortest first and keeps unknown names last', () {
      final map = MtfStructureMap.fromJson(
        broadcast(
          overrides: {
            'fvgTimeframes': ['D1', 'H2', 'M5', 7, '', 'M5', 'H1'],
          },
        ),
      );

      expect(map.fvgTimeframes, ['M5', 'H1', 'D1', 'H2']);
    });

    test('drops gaps it cannot trust instead of mislabelling them', () {
      final map = MtfStructureMap.fromJson(
        broadcast(
          overrides: {
            'fvgTimeframes': ['M15'],
            'fvgs': [
              'not a map',
              gap({'direction': 'BUY'}),
              gap({'side': 'SELL'}),
              gap({'side': null}),
              gap({'top': null}),
              gap({'bottom': '4131.20'}),
              gap({'top': 4130.0, 'bottom': 4131.2}),
              gap({'distancePips': null}),
              gap({'timeframe': 'H4'}),
              gap({'timeframe': 15}),
              gap({}),
            ],
          },
        ),
      );

      expect(map.fvgs, hasLength(1));
      expect(map.fvgs.single.side, PoiSide.above);
    });

    // PoiSide.fromWireValue falls back to "at" for the POI ladder; a gap
    // must not, or an unknown side would tell the trader price is inside it.
    test('never coerces an unknown side to price-inside', () {
      final map = MtfStructureMap.fromJson(
        broadcast(
          overrides: {
            'fvgTimeframes': ['M15'],
            'fvgs': [
              gap({'side': 'INSIDE'}),
            ],
          },
        ),
      );

      expect(map.fvgs, isEmpty);
      expect(map.nearestFvg('M15', PoiSide.at), isNull);
    });

    test('defaults the descriptive fields and clamps the fill share', () {
      final raw = gap({'filledPercent': 140.0, 'near': 'yes'})
        ..remove('sizePips')
        ..remove('ageBars');
      final map = MtfStructureMap.fromJson(
        broadcast(
          overrides: {
            'fvgTimeframes': ['M15'],
            'fvgs': [raw],
          },
        ),
      );

      final parsed = map.fvgs.single;
      expect(parsed.filledPercent, 100.0);
      expect(parsed.sizePips, 0);
      expect(parsed.ageBars, 0);
      expect(parsed.near, isFalse);
    });

    test('nearestFvg picks the closest gap on the asked side', () {
      final map = MtfStructureMap.fromJson(
        broadcast(
          overrides: {
            'fvgTimeframes': ['M15'],
            'fvgs': [
              gap({'bottom': 4140.0, 'top': 4142.0, 'distancePips': 94.5}),
              gap({}),
              gap({
                'direction': 'BULLISH',
                'side': 'BELOW',
                'bottom': 4120.0,
                'top': 4125.0,
                'distancePips': 55.5,
              }),
            ],
          },
        ),
      );

      expect(map.nearestFvg('M15', PoiSide.above)?.distancePips, 6.5);
      expect(map.nearestFvg('M15', PoiSide.below)?.top, 4125.0);
      expect(map.nearestFvg('M15', PoiSide.at), isNull);
      expect(map.nearestFvg('H1', PoiSide.above), isNull);
    });
  });

  group('MtfStructureSnapshot.fromJson', () {
    test('carries the gap fields through the snapshot reparse', () {
      final snapshot = MtfStructureSnapshot.fromJson({
        ...broadcast(overrides: fvgFields()),
        'available': true,
        'message': '',
        'asOfMs': DateTime.now().millisecondsSinceEpoch,
        'ageMs': 0,
        'stale': false,
      });

      expect(snapshot.map!.fvgTimeframes, ['M15', 'H1', 'H4']);
      expect(snapshot.map!.fvgs, hasLength(3));
    });

    test('reads the bridge\'s null fvgTimeframes as not reported', () {
      final snapshot = MtfStructureSnapshot.fromJson({
        ...broadcast(),
        'fvgLookbackBars': null,
        'fvgTimeframes': null,
        'fvgs': [],
        'available': true,
        'message': '',
        'asOfMs': DateTime.now().millisecondsSinceEpoch,
        'ageMs': 0,
        'stale': false,
      });

      expect(snapshot.map!.reportsFvgs, isFalse);
      expect(snapshot.map!.fvgs, isEmpty);
    });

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
      final asOf = DateTime.now()
          .subtract(const Duration(minutes: 30))
          .millisecondsSinceEpoch;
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
