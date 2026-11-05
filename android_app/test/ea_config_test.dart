import 'package:android_app/core/models/ea_config.dart';
import 'package:android_app/core/models/set_ea_config.dart';
import 'package:android_app/core/models/set_global_breakeven_trail.dart';
import 'package:android_app/core/utils/ea_config_clamps.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> values({double maxLossMoney = 50, int maxCyclesCeiling = 10}) => {
      'maxConcurrent': 1000,
      'defaultHedgeRatio': 1.0,
      'defaultHedgeSlDistance': 15.0,
      'defaultHarvest': 25.0,
      'rehedgeUsd': 7.5,
      'maxCyclesCeiling': maxCyclesCeiling,
      'maxHedgesCeiling': 12,
      'maxLossMoney': maxLossMoney,
      'maxMarginFraction': 0.5,
      'minSlSpreadMult': 5.0,
      'submitTimeoutMs': 10000,
      'closeTimeoutSec': 60,
      'maxFailedSubmits': 3,
      'magicOffset': 1700000,
      'adoptForeignMagic': false,
    };

Map<String, dynamic> gridBreakevenValues({
  bool enabled = true,
  double triggerPoints = 200,
  double triggerMoney = 15,
}) =>
    {
      'enabled': enabled,
      'triggerPoints': triggerPoints,
      'triggerMoney': triggerMoney,
    };

Map<String, dynamic> frame({
  Map<String, dynamic>? effective,
  Map<String, dynamic>? seed,
  bool withBounds = true,
  bool withSettable = true,
  List<String>? notes,
  String? requestId,
  Map<String, dynamic>? gridBreakevenEffective,
  Map<String, dynamic>? gridBreakevenSeed,
  bool withGridBreakeven = true,
}) =>
    {
      'rescue': {
        'effective': effective ?? values(),
        'seed': seed ?? values(),
        if (withSettable)
          'settable': ['maxConcurrent', 'maxLossMoney', 'maxCyclesCeiling'],
        if (withBounds)
          'bounds': {
            'maxLossMoney': {'min': 0, 'max': 1000000},
            'maxCyclesCeiling': {'min': 1, 'max': 20},
          },
      },
      if (withGridBreakeven)
        'gridBreakeven': {
          'effective': gridBreakevenEffective ?? gridBreakevenValues(),
          'seed': gridBreakevenSeed ?? gridBreakevenValues(),
          'settable': ['enabled', 'triggerPoints', 'triggerMoney'],
          'bounds': {
            'triggerPoints': {'min': 0, 'max': 1000000},
            'triggerMoney': {'min': 0, 'max': 1000000},
          },
        },
      'activeRescues': 2,
      'persisted': false,
      if (requestId != null) 'requestId': requestId,
      if (notes != null) 'notes': notes,
      'timestamp': 1735689600000,
    };

void main() {
  basketScopeConfigTests();
  globalBreakevenTrailConfigTests();

  group('EaConfigPayload.fromJson', () {
    test('parses a full frame', () {
      final config = EaConfigPayload.fromJson(frame())!;
      expect(config.effective.maxLossMoney, 50);
      expect(config.effective.magicOffset, 1700000);
      expect(config.activeRescues, 2);
      expect(config.persisted, isFalse);
      expect(config.settable, contains('maxLossMoney'));
      expect(config.bounds['maxCyclesCeiling']!.max, 20);
    });

    test('reports a field as overridden only when effective differs from seed', () {
      final same = EaConfigPayload.fromJson(frame())!;
      expect(same.isOverridden('maxLossMoney'), isFalse);

      final overridden = EaConfigPayload.fromJson(
        frame(effective: values(maxLossMoney: 25), seed: values()),
      )!;
      expect(overridden.isOverridden('maxLossMoney'), isTrue);
      expect(overridden.isOverridden('maxCyclesCeiling'), isFalse);
    });

    test('persisted false means an override dies with the EA process', () {
      // The EA reports this as its own fact rather than the app assuming it.
      expect(EaConfigPayload.fromJson(frame())!.persisted, isFalse);
    });

    test('degrades to read-only rather than throwing on an older EA build', () {
      // A build that predates `settable`/`bounds` must still render -- the
      // section shows the values it did report and offers no edits, which
      // is honest. Defaulting settable to "everything" would offer writes
      // that build would reject.
      final config = EaConfigPayload.fromJson(
        frame(withBounds: false, withSettable: false),
      )!;
      expect(config.settable, isEmpty);
      expect(config.bounds, isEmpty);
      expect(config.isSettable('maxLossMoney'), isFalse);
    });

    test('reads the pre-rename defaultHedgeSlUsd from an older EA build', () {
      // The field was renamed because "Usd" read like money at risk and is
      // actually a price distance. An EA older than the rename still sends
      // the old key, and reporting a confident 0 for it would be worse than
      // the bad name ever was.
      final old = Map<String, dynamic>.from(values())..remove('defaultHedgeSlDistance');
      old['defaultHedgeSlUsd'] = 15.0;

      final config = EaConfigPayload.fromJson(frame(effective: old, seed: old))!;
      expect(config.effective.defaultHedgeSlDistance, 15.0);
    });

    test('prefers the new key when an EA somehow sends both', () {
      final both = Map<String, dynamic>.from(values())..['defaultHedgeSlUsd'] = 99.0;
      final config = EaConfigPayload.fromJson(frame(effective: both, seed: both))!;
      expect(config.effective.defaultHedgeSlDistance, 15.0);
    });

    test('parses the give-back ratchet and deleveraging fields', () {
      final withRatchet = Map<String, dynamic>.from(values())
        ..['defaultHarvestGiveBackPct'] = 35.0
        ..['defaultDeleverage'] = true
        ..['defaultDeleverageReinvestPct'] = 80.0;
      final config = EaConfigPayload.fromJson(frame(effective: withRatchet, seed: withRatchet))!;
      expect(config.effective.defaultHarvestGiveBackPct, 35.0);
      expect(config.effective.defaultDeleverage, isTrue);
      expect(config.effective.defaultDeleverageReinvestPct, 80.0);
    });

    test('an EA build that predates the ratchet reports it as off, not throws', () {
      // values() omits all three -- the exact shape an older EA_CONFIG has.
      final config = EaConfigPayload.fromJson(frame())!;
      expect(config.effective.defaultHarvestGiveBackPct, 0);
      expect(config.effective.defaultDeleverage, isFalse);
      expect(config.effective.defaultDeleverageReinvestPct, 0);
    });

    test('returns null when the rescue block is missing entirely', () {
      expect(EaConfigPayload.fromJson({'timestamp': 1}), isNull);
      expect(EaConfigPayload.fromJson({'rescue': {}}), isNull);
    });

    test('carries requestId and notes when answering a write', () {
      final config = EaConfigPayload.fromJson(
        frame(requestId: 'req-7', notes: ['maxCyclesCeiling 40 clamped to 20']),
      )!;
      expect(config.requestId, 'req-7');
      expect(config.notes.single, contains('clamped to 20'));
    });

    test('an unsolicited frame carries no requestId', () {
      // The connect-handshake broadcast. A pending write must not settle on
      // it, which is why the UI matches on requestId rather than on arrival.
      expect(EaConfigPayload.fromJson(frame())!.requestId, isNull);
    });
  });

  group('EaKillSwitchConfigValues', () {
    test('parses a real ceiling as not disabled', () {
      final values = EaKillSwitchConfigValues.fromJson({'maxDrawdownPercent': 80.0, 'preferHedgeOnTrip': true})!;
      expect(values.maxDrawdownPercent, 80.0);
      expect(values.disabled, isFalse);
    });

    test('treats a live 0 as a real disabled state, not a missing/unset value', () {
      // The exact "0 = ignore" landmine docs/DRAWDOWN_AND_LOTCAP_PLAN.md
      // fixes: 0 is a value the EA reports on purpose once the trader turns
      // the kill-switch off, and must read as disabled everywhere the app
      // shows it -- not as "0% max drawdown".
      final values = EaKillSwitchConfigValues.fromJson({'maxDrawdownPercent': 0, 'preferHedgeOnTrip': false})!;
      expect(values.maxDrawdownPercent, 0);
      expect(values.disabled, isTrue);
    });

    test('fromJson returns null (not a disabled 0) when the field is missing entirely', () {
      // Distinct from a reported 0 -- this is "EA build predates the
      // killSwitch group", which EaConfigPayload treats as "not reported"
      // and degrades the whole section to unavailable, same stance every
      // other group in this file takes.
      expect(EaKillSwitchConfigValues.fromJson({'preferHedgeOnTrip': true}), isNull);
      expect(EaKillSwitchConfigValues.fromJson('not a map'), isNull);
    });
  });

  group('EaConfigPayload gridBreakeven', () {
    test('parses effective, seed, settable and bounds', () {
      final config = EaConfigPayload.fromJson(frame())!;
      expect(config.gridBreakevenEffective!.enabled, isTrue);
      expect(config.gridBreakevenEffective!.triggerPoints, 200);
      expect(config.gridBreakevenEffective!.triggerMoney, 15);
      expect(config.isGridBreakevenSettable('enabled'), isTrue);
      expect(config.isGridBreakevenSettable('triggerPoints'), isTrue);
      expect(config.gridBreakevenBounds['triggerPoints']!.max, 1000000);
    });

    test('an EA build older than the feature degrades to not reported, not to a confident off', () {
      // Showing "off" for an EA that never mentioned the feature would tell
      // the trader their grids are unprotected by a rule that does not exist
      // in that build at all.
      final config = EaConfigPayload.fromJson(frame(withGridBreakeven: false))!;
      expect(config.gridBreakevenEffective, isNull);
      expect(config.gridBreakevenSeed, isNull);
      expect(config.gridBreakevenSettable, isEmpty);
    });

    test('a missing trigger reads as 0 (off), and a missing enabled as false', () {
      final config = EaConfigPayload.fromJson(
        frame(gridBreakevenEffective: {'enabled': true}),
      )!;
      expect(config.gridBreakevenEffective!.triggerPoints, 0);
      expect(config.gridBreakevenEffective!.triggerMoney, 0);
      expect(
        EaGridBreakevenConfigValues.fromJson({'triggerPoints': 100})!.enabled,
        isFalse,
      );
    });

    test('armsNothing is true only when enabled with both triggers at 0', () {
      // The state the UI warns about: a switch that reads as on and moves
      // nothing, because neither threshold can ever be met.
      expect(
        EaGridBreakevenConfigValues.fromJson(
          gridBreakevenValues(enabled: true, triggerPoints: 0, triggerMoney: 0),
        )!
            .armsNothing,
        isTrue,
      );
      expect(
        EaGridBreakevenConfigValues.fromJson(
          gridBreakevenValues(enabled: true, triggerPoints: 200, triggerMoney: 0),
        )!
            .armsNothing,
        isFalse,
      );
      // Off with both at 0 is simply off -- nothing to warn about.
      expect(
        EaGridBreakevenConfigValues.fromJson(
          gridBreakevenValues(enabled: false, triggerPoints: 0, triggerMoney: 0),
        )!
            .armsNothing,
        isFalse,
      );
    });

    test('an override is visible as effective differing from seed', () {
      final config = EaConfigPayload.fromJson(frame(
        gridBreakevenEffective: gridBreakevenValues(enabled: true, triggerPoints: 500),
        gridBreakevenSeed: gridBreakevenValues(enabled: false, triggerPoints: 0),
      ))!;
      expect(config.gridBreakevenEffective!.enabled, isTrue);
      expect(config.gridBreakevenSeed!.enabled, isFalse);
      expect(config.gridBreakevenEffective!.triggerPoints, 500);
      expect(config.gridBreakevenSeed!.triggerPoints, 0);
    });
  });

  group('SetEaConfigPayload.gridBreakeven', () {
    test('nests under gridBreakeven and omits everything unset', () {
      final json = SetEaConfigPayload.gridBreakeven(enabled: true).toJson();
      expect(json, {
        'gridBreakeven': {'enabled': true},
      });
    });

    test('sends a 0 trigger rather than dropping it -- 0 means "turn this trigger off"', () {
      // The one place a falsy value must survive: omitting it would leave the
      // EA running the previous threshold while the UI showed "off".
      final json = SetEaConfigPayload.gridBreakeven(triggerPoints: 0).toJson();
      expect((json['gridBreakeven']! as Map<String, Object?>)['triggerPoints'], 0);
    });

    test('carries all three together', () {
      final json = SetEaConfigPayload.gridBreakeven(
        requestId: 'gbe-1',
        enabled: true,
        triggerPoints: 200,
        triggerMoney: 15,
      ).toJson();
      expect(json['requestId'], 'gbe-1');
      expect(json['gridBreakeven'], {
        'enabled': true,
        'triggerPoints': 200,
        'triggerMoney': 15,
      });
      // Never leaks into another group's object.
      expect(json.containsKey('rescue'), isFalse);
      expect(json.containsKey('killSwitch'), isFalse);
    });

    test('an empty gridBreakeven update is isEmpty, so the schema never sees {}', () {
      expect(SetEaConfigPayload.gridBreakeven(requestId: 'gbe-2').isEmpty, isTrue);
      expect(SetEaConfigPayload.gridBreakeven(requestId: 'gbe-2').toJson().containsKey('gridBreakeven'),
          isFalse);
    });
  });

  group('SetEaConfigPayload.toJson', () {
    test('nests under rescue and omits everything unset', () {
      final json = const SetEaConfigPayload(maxLossMoney: 25).toJson();
      expect(json, {
        'rescue': {'maxLossMoney': 25},
      });
    });

    test('never emits the fields that are unrepresentable by design', () {
      // magicOffset above all: live hedges carry magics derived from it, so
      // a runtime change orphans open legs that still carry stops. The
      // schema refuses these, but they must not exist here either.
      final json = const SetEaConfigPayload(
        maxConcurrent: 5,
        defaultHedgeRatio: 1.0,
        defaultHedgeSlDistance: 20,
        defaultHarvest: 30,
        rehedgeUsd: 10,
        maxCyclesCeiling: 8,
        maxHedgesCeiling: 12,
        maxLossMoney: 25,
      ).toJson();
      final rescue = json['rescue']! as Map<String, Object?>;
      for (final forbidden in [
        'magicOffset',
        'adoptForeignMagic',
        'minSlSpreadMult',
        'maxMarginFraction',
        'submitTimeoutMs',
        'closeTimeoutSec',
        'maxFailedSubmits',
      ]) {
        expect(rescue.containsKey(forbidden), isFalse, reason: '$forbidden must never reach the wire');
      }
    });

    test('includes requestId only when set', () {
      expect(const SetEaConfigPayload(maxLossMoney: 1).toJson().containsKey('requestId'), isFalse);
      expect(const SetEaConfigPayload(maxLossMoney: 1, requestId: 'r').toJson()['requestId'], 'r');
    });

    test('isEmpty catches an update that would change nothing', () {
      // The schema sets minProperties: 1, so an empty rescue object is
      // refused rather than treated as a no-op.
      expect(const SetEaConfigPayload().isEmpty, isTrue);
      expect(const SetEaConfigPayload(maxLossMoney: 0).isEmpty, isFalse);
    });

    test('fromDraft drops anything the EA did not list as settable', () {
      // A stale UI must not send a field this EA build would reject outright.
      final payload = SetEaConfigPayload.fromDraft(
        {'maxLossMoney': 25, 'rehedgeUsd': 12},
        settable: ['maxLossMoney'],
      );
      final rescue = payload.toJson()['rescue']! as Map<String, Object?>;
      expect(rescue, {'maxLossMoney': 25.0});
    });

    test('fromDraft rounds the integer-valued fields', () {
      final payload = SetEaConfigPayload.fromDraft(
        {'maxConcurrent': 7.6, 'maxCyclesCeiling': 8.2},
        settable: ['maxConcurrent', 'maxCyclesCeiling'],
      );
      final rescue = payload.toJson()['rescue']! as Map<String, Object?>;
      expect(rescue['maxConcurrent'], 8);
      expect(rescue['maxCyclesCeiling'], 8);
    });

    test('fromDraft picks up the give-back and reinvest rows -- regression for the silent drop', () {
      // These two rows already rendered as editable EA Tuning fields before
      // SetEaConfigPayload carried them at all: an edit here was accepted by
      // the UI and then discarded before it ever reached fromDraft's picks.
      final payload = SetEaConfigPayload.fromDraft(
        {'defaultHarvestGiveBackPct': 40.0, 'defaultDeleverageReinvestPct': 75.0},
        settable: ['defaultHarvestGiveBackPct', 'defaultDeleverageReinvestPct'],
      );
      final rescue = payload.toJson()['rescue']! as Map<String, Object?>;
      expect(rescue, {'defaultHarvestGiveBackPct': 40.0, 'defaultDeleverageReinvestPct': 75.0});
    });

    test('fromDraft carries defaultDeleverage only via deleverageDraft, never via the numeric draft', () {
      final onWhenSettable = SetEaConfigPayload.fromDraft(
        {},
        settable: ['defaultDeleverage'],
        deleverageDraft: true,
      );
      expect((onWhenSettable.toJson()['rescue']! as Map<String, Object?>)['defaultDeleverage'], isTrue);

      final droppedWhenNotSettable = SetEaConfigPayload.fromDraft(
        {},
        settable: [],
        deleverageDraft: true,
      );
      // Nothing settable means an empty rescue update -- and toJson omits
      // `rescue` entirely rather than sending `{}`, which the schema's
      // minProperties: 1 would reject outright.
      expect(droppedWhenNotSettable.toJson().containsKey('rescue'), isFalse);

      final unstagedIsOmitted = SetEaConfigPayload.fromDraft({}, settable: ['defaultDeleverage']);
      expect(unstagedIsOmitted.toJson().containsKey('rescue'), isFalse);
    });

    test('round-trips the three new fields end to end', () {
      const payload = SetEaConfigPayload(
        defaultHarvestGiveBackPct: 35,
        defaultDeleverage: true,
        defaultDeleverageReinvestPct: 80,
        requestId: 'r-1',
      );
      final rescue = payload.toJson()['rescue']! as Map<String, Object?>;
      expect(rescue['defaultHarvestGiveBackPct'], 35);
      expect(rescue['defaultDeleverage'], isTrue);
      expect(rescue['defaultDeleverageReinvestPct'], 80);
    });
  });

  group('ea_config_clamps mirrors mt5_ea/RescueHedge.mqh', () {
    test('every settable wire key has a field descriptor', () {
      // The EA's `settable` array and this list must agree, or the UI would
      // silently omit a row the EA is willing to accept.
      const fromEa = [
        'maxConcurrent',
        'defaultHedgeRatio',
        'defaultHedgeSlDistance',
        'defaultHarvest',
        'defaultHarvestGiveBackPct',
        'defaultDeleverage',
        'defaultDeleverageReinvestPct',
        'rehedgeUsd',
        'maxCyclesCeiling',
        'maxHedgesCeiling',
        'maxLossMoney',
      ];
      // ...with exactly one documented exception. `defaultDeleverage` is a
      // BOOL: it is settable, but it has no numeric range, so it carries no
      // EaTuningField and the UI renders it as a switch rather than a
      // slider row. Spelled out here rather than left as an off-by-one so a
      // future field that goes missing by accident still fails this test.
      const boolOnly = {'defaultDeleverage'};
      for (final key in fromEa) {
        if (boolOnly.contains(key)) {
          expect(eaTuningFieldFor(key), isNull, reason: '$key is a switch, not a numeric row');
          continue;
        }
        expect(eaTuningFieldFor(key), isNotNull, reason: '$key has no descriptor');
      }
      expect(kEaTuningFields, hasLength(fromEa.length - boolOnly.length));
    });

    test('clamps match the kRescue* consts', () {
      expect(eaTuningFieldFor('maxCyclesCeiling')!.clamp(40), 20);
      expect(eaTuningFieldFor('maxCyclesCeiling')!.clamp(0), 1);
      expect(eaTuningFieldFor('defaultHedgeRatio')!.clamp(2.0), 1.0);
      expect(eaTuningFieldFor('defaultHedgeRatio')!.clamp(0), 0.0001);
      expect(eaTuningFieldFor('maxLossMoney')!.clamp(-5), 0);
      expect(eaTuningFieldFor('maxConcurrent')!.clamp(0), 1);
      expect(eaTuningFieldFor('maxConcurrent')!.clamp(5000), 5000, reason: 'no upper limit');
      expect(eaTuningFieldFor('defaultHedgeSlDistance')!.clamp(0), 0.0001);
      expect(eaTuningFieldFor('defaultHedgeSlDistance')!.clamp(999999), 999999, reason: 'no upper limit');
      expect(eaTuningFieldFor('maxHedgesCeiling')!.clamp(99), 99, reason: 'no upper limit');
    });

    test('integer fields clamp to whole numbers', () {
      expect(eaTuningFieldFor('maxConcurrent')!.clamp(7.6), 8);
      expect(eaTuningFieldFor('defaultHedgeRatio')!.clamp(0.55), 0.55);
    });

    test('maxLossMoney applies to new arms only -- tightening an abort closes both legs', () {
      // The single most important scope in the table: if this were live, an
      // edit could flatten a running rescue's positions.
      expect(eaTuningFieldFor('maxLossMoney')!.scope, EaTuningScope.nextArmOnly);
    });

    test('maxCyclesCeiling is the one downward-only live field', () {
      expect(eaTuningFieldFor('maxCyclesCeiling')!.scope, EaTuningScope.liveDownwardOnly);
    });

    test('the pure-refusal ceilings are live', () {
      expect(eaTuningFieldFor('maxConcurrent')!.scope, EaTuningScope.live);
      expect(eaTuningFieldFor('maxHedgesCeiling')!.scope, EaTuningScope.live);
    });

    test('rehedgeUsd is snapshotted, so narrowing it cannot open a hedge mid-rescue', () {
      expect(eaTuningFieldFor('rehedgeUsd')!.scope, EaTuningScope.nextArmOnly);
    });

    test('the hedge stop field is labelled as the last resort it actually is', () {
      // Calling it "the stop distance" would be wrong twice over. The EA
      // derives that from live ATR; when ATR is not ready it falls back to a
      // percentage of price (RescueFallbackHedgeSlDistance), and only reaches
      // this flat figure if price and spread are BOTH unreadable. A trader
      // who edits it expecting to move their stops would see nothing happen,
      // so the label has to say so.
      final field = eaTuningFieldFor('defaultHedgeSlDistance')!;
      expect(field.label.toLowerCase(), contains('last resort'));
      expect(field.helper, contains('ATR'));
      expect(field.helper, contains('percentage of'));
    });
  });
}

/// The `basketScope` and `globalBreakeven` groups of an EA_CONFIG frame, in
/// the shape RescueHedge.mqh's SendEaConfig emits them.
Map<String, dynamic> scopeFrame({
  bool includeManual = false,
  bool includeForeign = false,
  bool seedIncludeManual = false,
  bool seedIncludeForeign = false,
  double thresholdMoney = 50,
  double seedThresholdMoney = 50,
  bool withBasketScope = true,
  bool withGlobalBreakeven = true,
}) =>
    {
      ...frame(),
      if (withBasketScope)
        'basketScope': {
          'effective': {'includeManual': includeManual, 'includeForeign': includeForeign},
          'seed': {'includeManual': seedIncludeManual, 'includeForeign': seedIncludeForeign},
          'settable': ['includeManual', 'includeForeign'],
          // Deliberately empty: both fields are bools, and a {min:0,max:1}
          // would have the UI render a slider for a switch.
          'bounds': <String, dynamic>{},
        },
      if (withGlobalBreakeven)
        'globalBreakeven': {
          'effective': {'thresholdMoney': thresholdMoney},
          'seed': {'thresholdMoney': seedThresholdMoney},
          'settable': ['thresholdMoney'],
          'bounds': {
            'thresholdMoney': {'min': 0.01, 'max': 1000000},
          },
        },
    };

void basketScopeConfigTests() {
  group('EaConfigPayload basketScope', () {
    test('parses effective, seed and settable', () {
      final config = EaConfigPayload.fromJson(
        scopeFrame(includeManual: true, includeForeign: true),
      )!;
      expect(config.basketScopeEffective!.includeManual, isTrue);
      expect(config.basketScopeEffective!.includeForeign, isTrue);
      expect(config.basketScopeSeed!.includeManual, isFalse);
      expect(config.isBasketScopeSettable('includeManual'), isTrue);
      expect(config.isBasketScopeSettable('includeForeign'), isTrue);
    });

    test('an EA build that omits the group reads as not reported, not as off', () {
      // The UI shows the section as unavailable rather than offering switches
      // such a build would silently ignore.
      final config = EaConfigPayload.fromJson(scopeFrame(withBasketScope: false))!;
      expect(config.basketScopeEffective, isNull);
      expect(config.basketScopeSettable, isEmpty);
    });

    test('maps to the same three wire names BASKET_STATUS reports', () {
      // One vocabulary for the scope across both messages, so the Settings
      // summary and the command dialogs cannot describe it differently.
      expect(
        const EaBasketScopeConfigValues(includeManual: false, includeForeign: false).wireName,
        'EA',
      );
      expect(
        const EaBasketScopeConfigValues(includeManual: true, includeForeign: false).wireName,
        'EA_MANUAL',
      );
      expect(
        const EaBasketScopeConfigValues(includeManual: true, includeForeign: true).wireName,
        'ALL',
      );
    });
  });

  group('EaConfigPayload globalBreakeven', () {
    test('parses the threshold and its bounds', () {
      final config = EaConfigPayload.fromJson(scopeFrame(thresholdMoney: 125.5))!;
      expect(config.globalBreakevenEffective!.thresholdMoney, 125.5);
      expect(config.isGlobalBreakevenSettable('thresholdMoney'), isTrue);
      expect(config.globalBreakevenBounds['thresholdMoney']!.min, 0.01);
    });

    test('a non-positive threshold reads as not reported', () {
      // 0 is not a meaningful "off" for this field -- it would arm the sweep
      // permanently -- so the EA never sends one and a 0 means something is
      // wrong, not that the feature is disabled.
      final config = EaConfigPayload.fromJson(scopeFrame(thresholdMoney: 0))!;
      expect(config.globalBreakevenEffective, isNull);
    });

    test('an older EA omitting the group leaves the threshold unreported', () {
      final config = EaConfigPayload.fromJson(scopeFrame(withGlobalBreakeven: false))!;
      expect(config.globalBreakevenEffective, isNull);
    });
  });

  group('SetEaConfigPayload basketScope / globalBreakeven', () {
    test('each group can be sent alone', () {
      expect(
        SetEaConfigPayload.basketScope(includeManual: true).toJson(),
        {
          'basketScope': {'includeManual': true},
        },
      );
      expect(
        SetEaConfigPayload.globalBreakeven(thresholdMoney: 25).toJson(),
        {
          'globalBreakeven': {'thresholdMoney': 25.0},
        },
      );
    });

    test('turning includeForeign ON sends includeManual true alongside it', () {
      // The EA refuses foreign-without-manual and would drop the field,
      // leaving the UI showing a state the EA never accepted.
      final json = SetEaConfigPayload.basketScope(includeForeign: true).toJson();
      expect(json['basketScope'], {'includeManual': true, 'includeForeign': true});
    });

    test('turning includeForeign OFF is sent exactly as asked -- narrowing needs no help', () {
      final json = SetEaConfigPayload.basketScope(includeForeign: false).toJson();
      expect(json['basketScope'], {'includeForeign': false});
    });

    test('a payload with neither group populated is empty', () {
      // The schema puts minProperties: 1 on every group, so an all-null
      // payload would be refused rather than treated as a no-op read.
      expect(const SetEaConfigPayload().isEmpty, isTrue);
      expect(SetEaConfigPayload.basketScope(includeManual: false).isEmpty, isFalse);
      expect(SetEaConfigPayload.globalBreakeven(thresholdMoney: 1).isEmpty, isFalse);
    });

    test('both groups ride in one envelope under a single requestId', () {
      final json = SetEaConfigPayload(
        requestId: 'bscope-1',
        basketScopeIncludeManual: true,
        globalBreakevenThresholdMoney: 30,
      ).toJson();
      expect(json['requestId'], 'bscope-1');
      expect(json['basketScope'], {'includeManual': true});
      expect(json['globalBreakeven'], {'thresholdMoney': 30.0});
      // And nothing else -- a scope edit must not smuggle rescue tuning along.
      expect(json.containsKey('rescue'), isFalse);
      expect(json.containsKey('killSwitch'), isFalse);
      expect(json.containsKey('gridBreakeven'), isFalse);
    });
  });
}

/// The `globalBreakevenTrail` group of an EA_CONFIG frame, in the shape
/// RescueHedge.mqh's SendEaConfig emits it.
Map<String, dynamic> trailFrame({
  Map<String, dynamic>? effective,
  Map<String, dynamic>? seed,
  bool withTrail = true,
}) =>
    {
      ...frame(),
      if (withTrail)
        'globalBreakevenTrail': {
          'effective':
              effective ?? {'enabled': true, 'stepPips': 5.0, 'distancePips': 12.5, 'coverage': 'HALF'},
          'seed': seed ?? {'enabled': false, 'stepPips': 5.0, 'distancePips': 0.0, 'coverage': 'ALL'},
          'settable': ['enabled', 'stepPips', 'distancePips', 'coverage'],
          'bounds': {
            'stepPips': {'min': 0.1, 'max': 1000},
            'distancePips': {'min': 0, 'max': 10000},
          },
        },
    };

void globalBreakevenTrailConfigTests() {
  group('EaConfigPayload globalBreakevenTrail', () {
    test('parses effective, seed, settable and bounds', () {
      final config = EaConfigPayload.fromJson(trailFrame())!;
      final effective = config.globalBreakevenTrailEffective!;
      expect(effective.enabled, isTrue);
      expect(effective.stepPips, 5.0);
      expect(effective.distancePips, 12.5);
      expect(effective.coverage, BreakevenTrailCoverage.half);
      expect(config.globalBreakevenTrailSeed!.enabled, isFalse);
      expect(config.globalBreakevenTrailSeed!.coverage, BreakevenTrailCoverage.all);
      expect(config.isGlobalBreakevenTrailSettable('distancePips'), isTrue);
      expect(config.globalBreakevenTrailBounds['stepPips']!.min, 0.1);
      expect(config.globalBreakevenTrailBounds['distancePips']!.max, 10000);
    });

    test('a distance of 0 is a real value -- the original tight trail', () {
      final config = EaConfigPayload.fromJson(
        trailFrame(effective: {'enabled': false, 'stepPips': 5, 'distancePips': 0, 'coverage': 'ALL'}),
      )!;
      expect(config.globalBreakevenTrailEffective!.distancePips, 0);
    });

    test('an older EA omitting the group leaves the trail unreported', () {
      final config = EaConfigPayload.fromJson(trailFrame(withTrail: false))!;
      expect(config.globalBreakevenTrailEffective, isNull);
      expect(config.globalBreakevenTrailSettable, isEmpty);
    });

    test('a malformed group reads as not reported rather than as a guess', () {
      // An unknown coverage is NOT read as "all" here, unlike BASKET_STATUS's
      // absent field: this group always names its coverage, so an unknown
      // one means something is wrong.
      for (final bad in [
        {'enabled': true, 'stepPips': 5, 'distancePips': 0, 'coverage': 'QUARTER'},
        {'enabled': true, 'stepPips': 0, 'distancePips': 0, 'coverage': 'ALL'},
        {'enabled': true, 'stepPips': 5, 'distancePips': -1, 'coverage': 'ALL'},
        {'stepPips': 5, 'distancePips': 0, 'coverage': 'ALL'},
      ]) {
        expect(EaConfigPayload.fromJson(trailFrame(effective: bad))!.globalBreakevenTrailEffective, isNull,
            reason: '$bad');
      }
    });
  });

  group('SetEaConfigPayload.globalBreakevenTrail', () {
    test('sends only the fields given, under its own group', () {
      expect(
        SetEaConfigPayload.globalBreakevenTrail(requestId: 'bet-1', distancePips: 20).toJson(),
        {
          'requestId': 'bet-1',
          'globalBreakevenTrail': {'distancePips': 20.0},
        },
      );
      expect(
        SetEaConfigPayload.globalBreakevenTrail(
          enabled: true,
          stepPips: 2.5,
          coverage: BreakevenTrailCoverage.half,
        ).toJson(),
        {
          'globalBreakevenTrail': {'enabled': true, 'stepPips': 2.5, 'coverage': 'HALF'},
        },
      );
    });

    test('a distance of 0 is sent, not dropped -- it turns the extra room off', () {
      final json = SetEaConfigPayload.globalBreakevenTrail(distancePips: 0).toJson();
      expect(json['globalBreakevenTrail'], {'distancePips': 0.0});
    });

    test('an all-null trail payload is empty; any one field is not', () {
      expect(SetEaConfigPayload.globalBreakevenTrail(requestId: 'bet-1').isEmpty, isTrue);
      expect(SetEaConfigPayload.globalBreakevenTrail(enabled: false).isEmpty, isFalse);
      expect(SetEaConfigPayload.globalBreakevenTrail(coverage: BreakevenTrailCoverage.all).isEmpty, isFalse);
    });
  });
}
