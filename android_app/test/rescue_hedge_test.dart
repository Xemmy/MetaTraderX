import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/models/rescue_hedge.dart';
import 'package:android_app/core/models/rescue_status.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('RescueHedgePayload.toJson', () {
    test('an ARM carries only what was set', () {
      final json = const RescueHedgePayload(mode: RescueMode.arm, ticket: 12345).toJson();
      expect(json, {'mode': 'ARM', 'ticket': 12345});
    });

    test('never emits a side or a volume, whatever is asked of it', () {
      // The safety property the schema enforces by construction: the hedge's
      // side is DERIVED from the host EA-side, and its volume is derived and
      // capped at the host's. If either could be named on the wire, a client
      // could ask the EA to average down or to over-hedge. Assert their
      // absence explicitly, so adding such a field trips this test.
      for (final mode in RescueMode.values) {
        final json = RescueHedgePayload(
          mode: mode,
          ticket: 1,
          hedgeRatio: 1.0,
          hedgeSlDistance: 15,
          netTargetMoney: 0,
          maxCycles: 10,
          abortLossMoney: 300,
        ).toJson();
        expect(json.containsKey('side'), isFalse, reason: 'no side may ever reach the wire');
        expect(json.containsKey('volume'), isFalse, reason: 'no volume may ever reach the wire');
        expect(json.containsKey('sl'), isFalse, reason: 'only a price distance, never an absolute stop price');
      }
    });

    test('carries every tuning field when set', () {
      final json = const RescueHedgePayload(
        mode: RescueMode.arm,
        ticket: 99,
        rescueId: 'r-99',
        hedgeRatio: 0.5,
        hedgeSlDistance: 40,
        harvestMoney: 25,
        harvestGiveBackPct: 35,
        deleverage: true,
        deleverageReinvestPct: 80,
        netTargetMoney: -50,
        maxCycles: 4,
        abortLossMoney: 300,
      ).toJson();
      expect(json['rescueId'], 'r-99');
      expect(json['hedgeRatio'], 0.5);
      expect(json['hedgeSlDistance'], 40);
      expect(json['harvestMoney'], 25);
      expect(json['harvestGiveBackPct'], 35);
      expect(json['deleverage'], isTrue);
      expect(json['deleverageReinvestPct'], 80);
      expect(json['netTargetMoney'], -50);
      expect(json['maxCycles'], 4);
      expect(json['abortLossMoney'], 300);
    });

    test('an unset deleverage is omitted entirely, never sent as false', () {
      // "Omitted" and "false" mean different things on the wire: omitted is
      // "use the EA's own configured default", false is an explicit
      // instruction. Same optionality every other field here already has,
      // called out for this one because a stray `deleverage: false` would
      // be silently wrong rather than loudly rejected.
      final json = const RescueHedgePayload(mode: RescueMode.arm, ticket: 1).toJson();
      expect(json.containsKey('deleverage'), isFalse);
    });

    test('each mode maps to its wire value', () {
      expect(const RescueHedgePayload(mode: RescueMode.release, ticket: 1).toJson()['mode'], 'RELEASE');
      expect(const RescueHedgePayload(mode: RescueMode.flattenHedge, ticket: 1).toJson()['mode'], 'FLATTEN_HEDGE');
      expect(const RescueHedgePayload(mode: RescueMode.flattenBoth, ticket: 1).toJson()['mode'], 'FLATTEN_BOTH');
    });
  });

  group('RescueStatusPayload.fromJson', () {
    Map<String, dynamic> entry({double net = -120, double baseline = -200, double target = 0}) => {
          'rescueId': 'r-1',
          'hostTicket': 111,
          'hedgeTicket': 222,
          'symbol': 'XAUUSD',
          'state': 'FROZEN',
          'hostIsBuy': true,
          'hostVolume': 0.5,
          'hedgeVolume': 0.5,
          'bankedProfit': 80,
          'hostFloating': -200,
          'hedgeFloating': 0,
          'net': net,
          'baselineNet': baseline,
          'netTarget': target,
          'cycles': 2,
          'maxCycles': 10,
          'hedgesOpened': 3,
        };

    test('parses a running rescue', () {
      final payload = RescueStatusPayload.fromJson({
        'rescues': [entry()],
        'hedgingSupported': true,
        'timestamp': 1735689600000,
      });
      expect(payload.rescues, hasLength(1));
      expect(payload.hedgingSupported, isTrue);
      final rescue = payload.rescues.single;
      expect(rescue.state, RescueState.frozen);
      expect(rescue.hostTicket, 111);
      expect(rescue.isFrozen, isTrue);
    });

    test('an empty list means no rescue is running', () {
      final payload = RescueStatusPayload.fromJson({
        'rescues': <dynamic>[],
        'hedgingSupported': false,
        'timestamp': 1,
      });
      expect(payload.rescues, isEmpty);
      expect(payload.hedgingSupported, isFalse);
    });

    test('progress runs from where the rescue started toward its target', () {
      // Armed at -200, target 0, now at -120: 40% of the way there.
      final rescue = RescueEntry.fromJson(entry(net: -120, baseline: -200, target: 0));
      expect(rescue.progress, closeTo(0.4, 1e-9));
      expect(rescue.remaining, closeTo(120, 1e-9));
    });

    test('progress clamps rather than exceeding 1 once past the target', () {
      final rescue = RescueEntry.fromJson(entry(net: 50, baseline: -200, target: 0));
      expect(rescue.progress, 1.0);
      expect(rescue.remaining, closeTo(-50, 1e-9));
    });

    test('progress is null when there was nothing to recover', () {
      // Armed already at or above target -- "progress" has no meaning, and a
      // divide would produce a nonsense bar rather than no bar.
      final rescue = RescueEntry.fromJson(entry(net: 10, baseline: 5, target: 0));
      expect(rescue.progress, isNull);
    });

    test('an unknown state falls back to idle rather than throwing', () {
      final rescue = RescueEntry.fromJson({...entry(), 'state': 'SOMETHING_NEW'});
      expect(rescue.state, RescueState.idle);
    });

    test('a hedgeTicket of 0 means unhedged', () {
      final rescue = RescueEntry.fromJson({...entry(), 'hedgeTicket': 0});
      expect(rescue.isFrozen, isFalse);
    });

    group('the ratchet and deleveraging fields', () {
      test('all default to their zero/false values when absent', () {
        // An EA build that predates this feature never sends any of these,
        // and the section must render without them rather than throwing.
        final rescue = RescueEntry.fromJson(entry());
        expect(rescue.bankedCost, 0);
        expect(rescue.realizedHostPnl, 0);
        expect(rescue.hedgePeak, 0);
        expect(rescue.harvestArmed, isFalse);
        expect(rescue.creditBuffer, 0);
        expect(rescue.shavedVolume, 0);
        expect(rescue.lossRealized, 0);
        expect(rescue.hasDeleveraged, isFalse);
      });

      test('parses every field once the EA reports them', () {
        final rescue = RescueEntry.fromJson({
          ...entry(),
          'bankedCost': -3.5,
          'realizedHostPnl': -8.0,
          'hedgePeak': 42.0,
          'harvestArmed': true,
          'creditBuffer': 1.6,
          'shavedVolume': 0.08,
          'lossRealized': 8.0,
        });
        expect(rescue.bankedCost, -3.5);
        expect(rescue.realizedHostPnl, -8.0);
        expect(rescue.hedgePeak, 42.0);
        expect(rescue.harvestArmed, isTrue);
        expect(rescue.creditBuffer, 1.6);
        expect(rescue.shavedVolume, 0.08);
        expect(rescue.lossRealized, 8.0);
      });

      test('hasDeleveraged reads shavedVolume, not harvestArmed or creditBuffer', () {
        // A rescue can be harvest-armed with cash still buffering and have
        // retired NOTHING yet -- hasDeleveraged must not go true early.
        final notYet = RescueEntry.fromJson({
          ...entry(),
          'harvestArmed': true,
          'creditBuffer': 5.0,
          'shavedVolume': 0,
        });
        expect(notYet.hasDeleveraged, isFalse);

        final actuallyShaved = RescueEntry.fromJson({...entry(), 'shavedVolume': 0.01});
        expect(actuallyShaved.hasDeleveraged, isTrue);
      });
    });
  });

  group('BasketPosition.isManaged', () {
    test('defaults to TRUE when the field is absent', () {
      // An EA build older than this field only ever reported positions it
      // owned, so everything in such a frame is managed by definition.
      // Defaulting to false would strip the controls off every position.
      final position = BasketPosition.fromJson({
        'ticket': 1,
        'orderId': 'o-1',
        'tranche': 'A-Scalp',
        'symbol': 'XAUUSD',
        'floatingPnl': 10.0,
        'swap': 0.0,
        'commission': 0.0,
      });
      expect(position.isManaged, isTrue);
      expect(position.isHandOpened, isFalse);
    });

    test('a hand-opened position is unmanaged with magic 0', () {
      final position = BasketPosition.fromJson({
        'ticket': 2,
        'orderId': '',
        'tranche': 'Manual',
        'symbol': 'XAUUSD',
        'floatingPnl': -200.0,
        'swap': -1.5,
        'commission': -3.0,
        'isManaged': false,
        'magic': 0,
      });
      expect(position.isManaged, isFalse);
      expect(position.isHandOpened, isTrue);
    });

    test("another EA's position is unmanaged but NOT hand-opened", () {
      // The distinction matters: only a genuinely hand-opened position is
      // safe to adopt. Adopting a foreign EA's would put two systems on one
      // position, which is how orders fight each other.
      final position = BasketPosition.fromJson({
        'ticket': 3,
        'orderId': '',
        'tranche': 'Manual',
        'symbol': 'EURUSD',
        'floatingPnl': 5.0,
        'swap': 0.0,
        'commission': 0.0,
        'isManaged': false,
        'magic': 555555,
      });
      expect(position.isManaged, isFalse);
      expect(position.isHandOpened, isFalse);
    });
  });

  group('BasketPosition.isHedgeable', () {
    // The EA is the single source of truth for eligibility across all three
    // adoptable cases (hand-opened, opted-in foreign, opted-in own tranche)
    // -- the app just reads rescueSlDistance's presence rather than
    // re-deriving magic-band membership or InpRescue* flag state itself.

    test('an app-opened tranche leg with InpRescueAdoptOwnTranche on is hedgeable', () {
      final position = BasketPosition.fromJson({
        'ticket': 10,
        'orderId': 'o-10',
        'tranche': 'A-Scalp',
        'symbol': 'XAUUSD',
        'floatingPnl': -50.0,
        'swap': 0.0,
        'commission': 0.0,
        'isManaged': true,
        'magic': 900012,
        'rescueSlDistance': 15.0,
      });
      expect(position.isHedgeable, isTrue);
    });

    test('a managed position without rescueSlDistance is NOT hedgeable', () {
      // The default case for every grid/Z-VWAP/Envelopes/Trend/Profit-Cycle
      // leg, and for a tranche leg when InpRescueAdoptOwnTranche is off.
      final position = BasketPosition.fromJson({
        'ticket': 11,
        'orderId': 'o-11',
        'tranche': 'Grid-L1',
        'symbol': 'XAUUSD',
        'floatingPnl': -30.0,
        'swap': 0.0,
        'commission': 0.0,
        'isManaged': true,
        'magic': 1400500,
      });
      expect(position.isHedgeable, isFalse);
    });

    test('a hand-opened position is hedgeable (regression guard)', () {
      final position = BasketPosition.fromJson({
        'ticket': 12,
        'orderId': '',
        'tranche': 'Manual',
        'symbol': 'XAUUSD',
        'floatingPnl': -200.0,
        'swap': -1.5,
        'commission': -3.0,
        'isManaged': false,
        'magic': 0,
        'rescueSlDistance': 12.5,
      });
      expect(position.isHedgeable, isTrue);
    });

    test("a foreign EA's position without InpRescueAdoptForeignMagic is NOT hedgeable", () {
      final position = BasketPosition.fromJson({
        'ticket': 13,
        'orderId': '',
        'tranche': 'Manual',
        'symbol': 'EURUSD',
        'floatingPnl': 5.0,
        'swap': 0.0,
        'commission': 0.0,
        'isManaged': false,
        'magic': 555555,
      });
      expect(position.isHedgeable, isFalse);
    });
  });

  group('BasketStatusPayload with unmanaged positions', () {
    BasketStatusPayload parse() => BasketStatusPayload.fromJson({
          'totalFloatingPnl': -40.0,
          'unmanagedFloatingPnl': -200.0,
          'unmanagedTruncated': false,
          'breakevenEnabled': false,
          'breakevenLocked': false,
          'positions': [
            {
              'ticket': 1,
              'orderId': 'o-1',
              'tranche': 'A-Scalp',
              'symbol': 'XAUUSD',
              'floatingPnl': -40.0,
              'swap': 0.0,
              'commission': 0.0,
              'isManaged': true,
            },
            {
              'ticket': 2,
              'orderId': '',
              'tranche': 'Manual',
              'symbol': 'XAUUSD',
              'floatingPnl': -200.0,
              'swap': 0.0,
              'commission': 0.0,
              'isManaged': false,
              'magic': 0,
            },
          ],
          'timestamp': 1735689600000,
        });

    test('splits managed from unmanaged', () {
      final payload = parse();
      expect(payload.managedPositions, hasLength(1));
      expect(payload.unmanagedPositions, hasLength(1));
      expect(payload.managedPositions.single.ticket, 1);
      expect(payload.unmanagedPositions.single.ticket, 2);
    });

    test('totalFloatingPnl EXCLUDES the hand-opened loss', () {
      // The whole reason the widened view lives in its own field: the
      // bridge's drawdown guard blocks new orders off totalFloatingPnl, so
      // folding a -200 manual position in would start refusing the trader's
      // own EA orders for a drawdown the EA cannot act on.
      final payload = parse();
      expect(payload.totalFloatingPnl, -40.0);
      expect(payload.unmanagedFloatingPnl, -200.0);
      expect(payload.accountFloatingPnl, -240.0);
    });

    test('unmanagedFloatingPnl is null against an older EA build', () {
      final payload = BasketStatusPayload.fromJson({
        'totalFloatingPnl': -40.0,
        'breakevenEnabled': false,
        'breakevenLocked': false,
        'positions': <dynamic>[],
        'timestamp': 1,
      });
      expect(payload.unmanagedFloatingPnl, isNull);
      expect(payload.accountFloatingPnl, -40.0);
      expect(payload.unmanagedTruncated, isFalse);
    });
  });
}
