import 'package:android_app/core/models/deploy_trade_zone.dart';
import 'package:android_app/core/models/trade_zones_status.dart';
import 'package:android_app/core/network/queueable_commands.dart';
import 'package:android_app/core/utils/wire_labels.dart';
import 'package:android_app/features/zones/widgets/trade_zone_sheet.dart';
import 'package:android_app/features/zones/widgets/trade_zone_strip.dart';
import 'package:flutter_test/flutter_test.dart';

TradeZoneStatus zone({String id = 'tz-1', String state = 'PENDING', double distance = 18.1, int filled = 0, int planned = 3}) {
  return TradeZoneStatus.tryParse({
    'zoneId': id,
    'symbol': 'XAUUSD',
    'direction': 'BUY_ZONE',
    'lowerPrice': 2310,
    'upperPrice': 2320,
    'state': state,
    'distancePips': distance,
    'tranchesPlanned': planned,
    'tranchesFilled': filled,
    'openVolume': 0,
    'stopLoss': 2307.5,
    'takeProfit': 2345,
    'totalRiskPercent': 1,
    'floatingPnl': 0,
    'alert': true,
    'reentries': 2,
    'reentriesUsed': 0,
  })!;
}

void main() {
  group('DeployTradeZonePayload', () {
    const minimal = DeployTradeZonePayload(
      zoneId: 'tz-1',
      symbol: 'XAUUSD',
      isBuy: true,
      lowerPrice: 2310,
      upperPrice: 2320,
      stopLoss: 2307.5,
      takeProfit: 2345,
      totalRiskPercent: 1,
    );

    test('sends the required fields and leaves every optional one off the wire', () {
      expect(minimal.toJson(), {
        'zoneId': 'tz-1',
        'symbol': 'XAUUSD',
        'direction': 'BUY_ZONE',
        'lowerPrice': 2310.0,
        'upperPrice': 2320.0,
        'stopLoss': 2307.5,
        'takeProfit': 2345.0,
        'totalRiskPercent': 1.0,
      });
    });

    test('a stop loss and take profit are always present (no order without a stop)', () {
      final json = minimal.toJson();
      expect(json['stopLoss'], isNotNull);
      expect(json['takeProfit'], isNotNull);
    });

    test('sends optional fields only when set, and never a null', () {
      const full = DeployTradeZonePayload(
        zoneId: 'tz-2',
        symbol: 'EURUSD',
        isBuy: false,
        lowerPrice: 1.095,
        upperPrice: 1.096,
        stopLoss: 1.097,
        takeProfit: 1.09,
        totalRiskPercent: 0.5,
        tranches: 5,
        reentries: 3,
        alert: true,
        approachPips: 20,
        expiresAt: 1800000000000,
        startPaused: true,
      );
      final json = full.toJson();
      expect(json['direction'], 'SELL_ZONE');
      expect(json['tranches'], 5);
      expect(json['reentries'], 3);
      expect(json['alert'], true);
      expect(json['approachPips'], 20.0);
      expect(json['expiresAt'], 1800000000000);
      expect(json['startPaused'], true);
      expect(json.values.any((v) => v == null), isFalse);
    });

    test('zero reentries and a false alert are omitted', () {
      const p = DeployTradeZonePayload(
        zoneId: 'tz-3',
        symbol: 'XAUUSD',
        isBuy: true,
        lowerPrice: 1,
        upperPrice: 2,
        stopLoss: 0.5,
        takeProfit: 3,
        totalRiskPercent: 1,
        reentries: 0,
      );
      expect(p.toJson().containsKey('reentries'), isFalse);
      expect(p.toJson().containsKey('alert'), isFalse);
    });

    test('the generated zone id satisfies the bridge schema', () {
      final pattern = RegExp(r'^tz-[A-Za-z0-9_-]{1,61}$');
      for (var i = 0; i < 50; i++) {
        expect(pattern.hasMatch(newTradeZoneId()), isTrue);
      }
      expect(newTradeZoneId(), isNot(newTradeZoneId()));
    });
  });

  group('TradeZoneCommandPayload', () {
    test('sends only the id, and closePositions only when true', () {
      expect(const TradeZoneCommandPayload(zoneId: 'tz-1').toJson(), {'zoneId': 'tz-1'});
      expect(const TradeZoneCommandPayload(zoneId: 'tz-1', closePositions: true).toJson(), {'zoneId': 'tz-1', 'closePositions': true});
    });
  });

  group('TradeZonesStatus', () {
    test('parses a full entry', () {
      final z = zone(state: 'ACTIVE', filled: 2);
      expect(z.isBuy, isTrue);
      expect(z.alert, isTrue);
      expect(z.reentries, 2);
      expect(z.stateLabel, 'Filled');
      expect(z.isNearOrLive, isTrue);
      expect(z.avgEntry, isNull);
    });

    test('drops an entry without a zoneId, keeps an unknown state verbatim, tolerates an older EA', () {
      final status = TradeZonesStatus.fromJson({
        'zones': [
          {'symbol': 'X'},
          {'zoneId': 'tz-9', 'state': 'SOMETHING_NEW'},
          'junk',
        ],
        'timestamp': 5,
      });
      expect(status.zones, hasLength(1));
      expect(status.zones.single.state, 'SOMETHING_NEW');
      expect(status.zones.single.stateLabel, 'SOMETHING_NEW');
      expect(status.zones.single.reentries, 0);
      expect(status.zones.single.lastReason, isNull);
    });

    test('an empty list is a valid status (the EA supports Zones and has none)', () {
      expect(TradeZonesStatus.fromJson({'zones': [], 'timestamp': 1}).zones, isEmpty);
      expect(TradeZonesStatus.fromJson({}).zones, isEmpty);
    });

    test('finished and paused states', () {
      expect(zone(state: 'DONE').isFinished, isTrue);
      expect(zone(state: 'EXPIRED').isFinished, isTrue);
      expect(zone(state: 'PAUSED').isPaused, isTrue);
      expect(zone(state: 'PENDING').isFinished, isFalse);
    });
  });

  group('TradeZoneStrip', () {
    test('mentions nothing unless a zone is close or filled', () {
      expect(TradeZoneStrip.pick([zone(), zone(id: 'tz-2', state: 'PAUSED')]), isNull);
    });

    test('prefers a filled zone, then the closest', () {
      final picked = TradeZoneStrip.pick([zone(id: 'a', state: 'APPROACHING', distance: 5), zone(id: 'b', state: 'ACTIVE', distance: 50), zone(id: 'c', state: 'APPROACHING', distance: 2)]);
      expect(picked!.zoneId, 'b');
      final closest = TradeZoneStrip.pick([zone(id: 'a', state: 'APPROACHING', distance: 5), zone(id: 'c', state: 'APPROACHING', distance: 2)]);
      expect(closest!.zoneId, 'c');
    });

    test('describes the zone in one line, and counts the rest', () {
      expect(TradeZoneStrip.describe(zone(state: 'APPROACHING'), 1), 'Buy zone XAUUSD is close (18.1 pips away)');
      expect(TradeZoneStrip.describe(zone(state: 'ACTIVE', filled: 2), 2), 'Buy zone XAUUSD has filled 2 of 3 · +1 more');
    });
  });

  group('wiring', () {
    test('only pausing a zone may wait in the offline queue', () {
      expect(isQueueableCommand('PAUSE_TRADE_ZONE'), isTrue);
      for (final type in ['DEPLOY_TRADE_ZONE', 'RESUME_TRADE_ZONE', 'REMOVE_TRADE_ZONE']) {
        expect(isQueueableCommand(type), isFalse, reason: type);
      }
    });

    test('every zone command reads as a sentence, and the guard codes are explained', () {
      expect(humanAckLabel('DEPLOY_TRADE_ZONE'), 'Zone placed');
      expect(humanAckLabel('PAUSE_TRADE_ZONE'), 'Zone paused');
      expect(humanAckLabel('REMOVE_TRADE_ZONE'), 'Zone removed');
      expect(humanGuardMessage('EA_CAPABILITY_MISSING', 'x'), contains('does not support Zones'));
      expect(humanGuardMessage('TRADE_ZONE_INVALID', 'x'), contains('cannot be placed'));
    });
  });
}
