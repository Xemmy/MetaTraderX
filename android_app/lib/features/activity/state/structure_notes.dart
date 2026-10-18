import '../../../core/models/mtf_structure.dart';
import '../../../core/utils/price_format.dart';

/// Which section of the Structure Map screen a note belongs under.
enum StructureSection { macro, swing, entry, poi, freshness }

/// One suggestion point: a short observation about the current reading.
class StructureNote {
  const StructureNote(this.section, this.text);

  final StructureSection section;
  final String text;
}

/// Derives the Structure Map screen's suggestion points from a reading.
///
/// **Every note must cite a real number from [map], and a note is emitted
/// only when its inputs are actually present.** That rule is the whole point
/// of this function, and `structure_notes_test.dart` enforces it by asserting
/// that every derived note contains a digit. A sentence with no figure behind
/// it -- "watch for a reaction here", "the market is coiling" -- is noise
/// dressed as analysis, and would make the screen feel informative while
/// telling the trader nothing they could check.
///
/// Consequences worth stating, because they look like omissions otherwise:
///
///   - when [MtfStructureMap.asianValid] is false there are **no** entry-TF
///     notes at all, and the screen shows an explicit unavailable state
///     instead;
///   - when an ATR is missing or zero the ratio note is skipped rather than
///     printed as "0.0x";
///   - proximity notes appear only for levels the EA itself flagged `near`,
///     so the watch band is the EA's judgement, not a second one invented
///     here.
///
/// Everything is phrased from the map's own [MtfStructureMap.macroTf] /
/// [MtfStructureMap.swingTf] / [MtfStructureMap.entryTf], so a SCALP re-run
/// reads "M15/M5/M1" with no preset branching in this logic.
///
/// Observational only. No note tells the trader to buy or sell.
List<StructureNote> deriveStructureNotes(MtfStructureMap map) {
  final notes = <StructureNote>[];
  final digits = _priceDigits(map);

  _addMacroNotes(notes, map, digits);
  _addSwingNotes(notes, map, digits);
  _addEntryNotes(notes, map, digits);
  _addProximityNotes(notes, map, digits);
  _addFreshnessNote(notes, map);

  return notes;
}

void _addMacroNotes(List<StructureNote> notes, MtfStructureMap map, int digits) {
  final rangePips = map.macroRangePips;
  final high = map.macroHigh;
  final low = map.macroLow;
  final atr = map.macroAtr;

  if (rangePips != null && high != null && low != null) {
    notes.add(StructureNote(
      StructureSection.macro,
      'Corridor spans ${rangePips.toStringAsFixed(1)} pips, '
      '${low.toStringAsFixed(digits)} to ${high.toStringAsFixed(digits)}.',
    ));
  }

  // Ratio note only when there is an ATR to divide by -- see this file's
  // header on why a "0.0x" placeholder is not acceptable here.
  if (high != null && low != null && atr != null && atr > 0) {
    final ratio = (high - low) / atr;
    final reading = map.macroBias == StructureMacroBias.rangeCompression
        ? 'Compression: the range is tight against its own volatility, so energy is building rather than being spent.'
        : map.macroBias == StructureMacroBias.expansion
            ? 'Expansion: the range is wide relative to its own volatility, so the move is already underway.'
            : null;
    notes.add(StructureNote(
      StructureSection.macro,
      'That is ${ratio.toStringAsFixed(1)}x the ${map.macroTf} ATR of '
      '${atr.toStringAsFixed(digits)}.${reading == null ? '' : ' $reading'}',
    ));
  }
}

void _addSwingNotes(List<StructureNote> notes, MtfStructureMap map, int digits) {
  final rangePips = map.swingRangePips;
  final high = map.swingHigh;
  final low = map.swingLow;

  if (rangePips != null && high != null && low != null) {
    notes.add(StructureNote(
      StructureSection.swing,
      'Swing range ${rangePips.toStringAsFixed(1)} pips, '
      '${low.toStringAsFixed(digits)} to ${high.toStringAsFixed(digits)}. '
      'Liquidity pools sit just beyond both boundaries.',
    ));
  }

  final equilibrium = map.poiFor(PoiKind.midRangeEquilibrium);
  if (equilibrium != null) {
    final side = equilibrium.side == PoiSide.above ? 'below' : 'above';
    notes.add(StructureNote(
      StructureSection.swing,
      'Equilibrium at ${equilibrium.price.toStringAsFixed(digits)}; price is '
      '${equilibrium.distancePips.toStringAsFixed(1)} pips $side it. '
      'Stretched moves tend to snap back toward this line.',
    ));
  }
}

void _addEntryNotes(List<StructureNote> notes, MtfStructureMap map, int digits) {
  // No trustworthy session window means no session commentary at all. The
  // screen renders the absence; inventing a note here would be exactly the
  // filler this function exists to prevent.
  if (!map.asianValid) return;

  final rangePips = map.asianRangePips;
  final bars = map.asianBars;
  if (rangePips != null && bars != null) {
    notes.add(StructureNote(
      StructureSection.entry,
      'Asian range ${rangePips.toStringAsFixed(1)} pips across $bars ${map.entryTf} bars'
      '${map.asianComplete ? '' : ' (session still forming)'}.',
    ));
  }

  final sweepHigh = map.poiFor(PoiKind.sessionSweepHigh);
  final sweepLow = map.poiFor(PoiKind.sessionSweepLow);
  if (sweepHigh != null && sweepLow != null) {
    notes.add(StructureNote(
      StructureSection.entry,
      'Stop clusters sit above ${sweepHigh.price.toStringAsFixed(digits)} and below '
      '${sweepLow.price.toStringAsFixed(digits)}. A push through either that closes back '
      'inside the range reads as exhaustion, not a breakout.',
    ));
  }

  if (map.entryBias == StructureEntryBias.sweepRevert && sweepHigh != null && sweepLow != null) {
    notes.add(StructureNote(
      StructureSection.entry,
      'A sweep beyond ${sweepLow.price.toStringAsFixed(digits)}/'
      '${sweepHigh.price.toStringAsFixed(digits)} has already reverted back inside the '
      'session range within the last ${map.entryTf} bars.',
    ));
  }
}

void _addProximityNotes(List<StructureNote> notes, MtfStructureMap map, int digits) {
  for (final poi in map.nearPois) {
    final side = poi.side == PoiSide.above ? 'above' : poi.side == PoiSide.below ? 'below' : 'at';
    notes.add(StructureNote(
      StructureSection.poi,
      '${poi.kind.label} at ${poi.price.toStringAsFixed(digits)} is '
      '${poi.distancePips.toStringAsFixed(1)} pips $side price — inside the watch band.',
    ));
  }
}

void _addFreshnessNote(List<StructureNote> notes, MtfStructureMap map) {
  if (!map.isStale) return;
  final age = map.age;
  if (age == null) return;

  final minutes = age.inMinutes;
  final label = minutes < 60 ? '$minutes min' : '${age.inHours} h';
  notes.add(StructureNote(
    StructureSection.freshness,
    'This reading is $label old. Check that MT5 is still connected before relying on these levels.',
  ));
}

/// Digits for price formatting, inferred from the levels themselves.
///
/// The EA already rounds every price to the symbol's own digits before
/// sending, but it does not send the digit count, and the app's [SymbolInfo]
/// is keyed by symbol and may not be loaded for the one being analyzed. The
/// magnitude test is the same split PipSize uses in the EA: an instrument
/// quoting above ~20 is a metal/index (2 decimals), below it a currency pair
/// (5).
int _priceDigits(MtfStructureMap map) {
  final reference = map.midPrice ?? map.macroHigh ?? map.swingHigh;
  if (reference == null) return 5;
  return guessPriceDigits(reference);
}
