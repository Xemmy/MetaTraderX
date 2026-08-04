import 'package:flutter_test/flutter_test.dart';
import 'package:android_app/core/models/mtf_structure.dart';
import 'package:android_app/features/activity/state/structure_notes.dart';

import 'mtf_structure_test.dart' show broadcast;

void main() {
  group('deriveStructureNotes', () {
    /// The machine-checkable form of the screen's no-filler rule: a
    /// suggestion point with no figure in it is an opinion the trader
    /// cannot verify, and the whole feature is supposed to be the opposite
    /// of that.
    test('every derived note cites at least one number', () {
      final notes = deriveStructureNotes(MtfStructureMap.fromJson(broadcast()));

      expect(notes, isNotEmpty);
      for (final note in notes) {
        expect(
          note.text,
          matches(RegExp(r'\d')),
          reason: 'note without a figure behind it: "${note.text}"',
        );
      }
    });

    test('describes the macro corridor with its own timeframe label', () {
      final notes = deriveStructureNotes(MtfStructureMap.fromJson(broadcast()));
      final macro = notes.where((n) => n.section == StructureSection.macro).map((n) => n.text).join(' ');

      expect(macro, contains('1989.5 pips'));
      expect(macro, contains('D1 ATR'));
    });

    // A SCALP re-run must read as M15/M5/M1 with no preset branching in the
    // note logic -- the wording follows the map's own timeframes.
    test('follows the reading\'s timeframes rather than a fixed preset', () {
      final map = MtfStructureMap.fromJson(broadcast(overrides: {
        'preset': 'SCALP',
        'macroTf': 'M15',
        'swingTf': 'M5',
        'entryTf': 'M1',
      }));
      final text = deriveStructureNotes(map).map((n) => n.text).join(' ');

      expect(text, contains('M15 ATR'));
      expect(text, contains('M1 bars'));
      expect(text, isNot(contains('D1')));
    });

    test('emits no entry-timeframe notes when the Asian session was not valid', () {
      final map = MtfStructureMap.fromJson(broadcast(overrides: {
        'asianValid': false,
        'entryBias': 'UNKNOWN',
        'pois': <dynamic>[],
      }));
      final notes = deriveStructureNotes(map);

      expect(notes.where((n) => n.section == StructureSection.entry), isEmpty);
      // The rest of the map is still perfectly usable.
      expect(notes.where((n) => n.section == StructureSection.macro), isNotEmpty);
    });

    test('skips the ATR ratio note when there is no ATR to divide by', () {
      final withAtr = deriveStructureNotes(MtfStructureMap.fromJson(broadcast()));
      final withoutAtr = deriveStructureNotes(
        MtfStructureMap.fromJson(broadcast(overrides: {'macroAtr': 0})),
      );

      expect(withAtr.map((n) => n.text).join(' '), contains('x the D1 ATR'));
      expect(withoutAtr.map((n) => n.text).join(' '), isNot(contains('x the D1 ATR')));
    });

    test('mentions only the levels the EA flagged near', () {
      final notes = deriveStructureNotes(MtfStructureMap.fromJson(broadcast()));
      final proximity = notes.where((n) => n.section == StructureSection.poi).toList();

      expect(proximity, hasLength(1));
      expect(proximity.single.text, contains('Session Sweep High'));
      expect(proximity.single.text, contains('watch band'));
    });

    test('emits no proximity notes when nothing is near', () {
      final map = MtfStructureMap.fromJson(broadcast(overrides: {
        'pois': [
          {
            'kind': 'HTF_SUPPORT_DEMAND',
            'timeframe': 'D1',
            'price': 4001.2,
            'side': 'BELOW',
            'distancePips': 1293.5,
            'near': false,
          },
        ],
      }));

      expect(deriveStructureNotes(map).where((n) => n.section == StructureSection.poi), isEmpty);
    });

    test('adds an equilibrium note only when that level is present', () {
      final without = deriveStructureNotes(MtfStructureMap.fromJson(broadcast()));
      expect(without.map((n) => n.text).join(' '), isNot(contains('Equilibrium at')));

      final with_ = deriveStructureNotes(MtfStructureMap.fromJson(broadcast(overrides: {
        'pois': [
          {
            'kind': 'MID_RANGE_EQUILIBRIUM',
            'timeframe': 'H4',
            'price': 4100.67,
            'side': 'BELOW',
            'distancePips': 29.9,
            'near': false,
          },
        ],
      })));
      expect(with_.map((n) => n.text).join(' '), contains('Equilibrium at 4100.67'));
    });

    test('adds a freshness note only when the reading is stale, and states its age', () {
      final fresh = deriveStructureNotes(MtfStructureMap.fromJson(broadcast()));
      expect(fresh.where((n) => n.section == StructureSection.freshness), isEmpty);

      final old = DateTime.now().subtract(const Duration(minutes: 40)).millisecondsSinceEpoch;
      final stale = deriveStructureNotes(MtfStructureMap.fromJson(broadcast(overrides: {'timestamp': old})));
      final freshness = stale.where((n) => n.section == StructureSection.freshness).toList();

      expect(freshness, hasLength(1));
      expect(freshness.single.text, contains('40 min'));
    });

    test('produces nothing at all from an empty reading rather than inventing notes', () {
      final map = MtfStructureMap.fromJson({'symbol': 'XAUUSD', 'timestamp': DateTime.now().millisecondsSinceEpoch});

      expect(deriveStructureNotes(map), isEmpty);
    });
  });
}
