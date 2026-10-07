import 'package:android_app/core/models/deploy_strategy_n_night_scalp.dart';
import 'package:android_app/core/models/deploy_strategy_s_swing.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/models/stop_strategy_deploy.dart';
import 'package:android_app/core/models/strategy_deploys_status.dart';
import 'package:flutter_test/flutter_test.dart';

/// Wire shapes for the standing Strategy N (Night Scalp) / Strategy S
/// (Swing) deploys -- they must match vps_bridge's schemas key for key,
/// since the bridge rejects any extra field (additionalProperties: false).
void main() {
  group('DeployStrategyNNightScalpPayload', () {
    test('omits every unset optional field so the EA uses its own defaults', () {
      const payload = DeployStrategyNNightScalpPayload(deployId: 'n1', symbol: 'EURUSD', totalRiskPercent: 0.5);
      expect(payload.toJson(), {'deployId': 'n1', 'symbol': 'EURUSD', 'totalRiskPercent': 0.5});
    });

    test('sends every set field under the schema key', () {
      const payload = DeployStrategyNNightScalpPayload(
        deployId: 'n1',
        symbol: 'EURUSD',
        totalRiskPercent: 0.5,
        timeframe: 'M5',
        sessionStartHourGmt: 21,
        sessionEndHourGmt: 2,
        maxSpreadPips: 1.5,
        takeProfitPips: 6,
        stopLossAtrMult: 2,
        maxTradesPerSession: 4,
        adxMax: 22,
        trailingStop: true,
      );
      expect(payload.toJson(), {
        'deployId': 'n1',
        'symbol': 'EURUSD',
        'totalRiskPercent': 0.5,
        'timeframe': 'M5',
        'sessionStartHourGmt': 21,
        'sessionEndHourGmt': 2,
        'maxSpreadPips': 1.5,
        'takeProfitPips': 6.0,
        'stopLossAtrMult': 2.0,
        'maxTradesPerSession': 4,
        'adxMax': 22.0,
        'trailingStop': true,
      });
    });

    test('offers exactly the schema timeframes', () {
      expect(DeployStrategyNNightScalpPayload.timeframes, ['M1', 'M5', 'M15']);
    });
  });

  group('DeployStrategySSwingPayload', () {
    test('omits unset optional fields', () {
      const payload = DeployStrategySSwingPayload(deployId: 's1', symbol: 'GBPUSD', totalRiskPercent: 1);
      expect(payload.toJson(), {'deployId': 's1', 'symbol': 'GBPUSD', 'totalRiskPercent': 1.0});
    });

    test('sends every set field', () {
      const payload = DeployStrategySSwingPayload(
        deployId: 's1',
        symbol: 'GBPUSD',
        totalRiskPercent: 1,
        rewardRiskRatio: 2,
        atrSlMultiplier: 1.5,
        adxMin: 20,
        maxHoldDays: 10,
      );
      expect(payload.toJson(), {
        'deployId': 's1',
        'symbol': 'GBPUSD',
        'totalRiskPercent': 1.0,
        'rewardRiskRatio': 2.0,
        'atrSlMultiplier': 1.5,
        'adxMin': 20.0,
        'maxHoldDays': 10,
      });
    });
  });

  group('StopStrategyDeployPayload', () {
    test('never sends closePositions unless the trader asked for it', () {
      expect(const StopStrategyDeployPayload(deployId: 'n1').toJson(), {'deployId': 'n1'});
      expect(
        const StopStrategyDeployPayload(deployId: 'n1', closePositions: true).toJson(),
        {'deployId': 'n1', 'closePositions': true},
      );
    });
  });

  group('StrategyDeploysStatus', () {
    test('is registered as a broadcast type', () {
      expect(MessageType.strategyDeploysStatus.wireValue, 'STRATEGY_DEPLOYS_STATUS');
    });

    test('parses the EA payload', () {
      final status = StrategyDeploysStatus.fromJson({
        'deploys': [
          {'deployId': 'n1', 'strategy': 'NIGHT_SCALP', 'symbol': 'EURUSD', 'state': 'BLOCKED', 'tradesToday': 2, 'lastReason': 'spread 3.1 > 2.0 pips'},
          {'deployId': 's1', 'strategy': 'SWING', 'symbol': 'GBPUSD', 'state': 'IN_POSITION', 'tradesToday': 1},
        ],
        'timestamp': 1700000000000,
      });
      expect(status.timestamp, 1700000000000);
      expect(status.deploys, hasLength(2));
      expect(status.deploys[0].strategy, StandingStrategyKind.nightScalp);
      expect(status.deploys[0].stateLabel, 'Blocked');
      expect(status.deploys[0].lastReason, 'spread 3.1 > 2.0 pips');
      expect(status.deploys[1].strategy, StandingStrategyKind.swing);
      expect(status.deploys[1].stateLabel, 'In a trade');
      expect(status.deploys[1].lastReason, isNull);
    });

    test('an empty list means nothing is deployed', () {
      expect(StrategyDeploysStatus.fromJson({'deploys': [], 'timestamp': 1}).deploys, isEmpty);
    });

    test('tolerates a newer EA: unknown strategy/state kept, entries without a deployId dropped', () {
      final status = StrategyDeploysStatus.fromJson({
        'deploys': [
          {'deployId': 'x1', 'strategy': 'FUTURE', 'symbol': 'XAUUSD', 'state': 'PAUSED'},
          {'strategy': 'SWING', 'symbol': 'EURUSD'},
          'garbage',
        ],
      });
      expect(status.deploys, hasLength(1));
      expect(status.deploys.single.strategy, StandingStrategyKind.unknown);
      expect(status.deploys.single.stateLabel, 'PAUSED');
      expect(status.deploys.single.tradesToday, 0);
      expect(status.timestamp, 0);
    });
  });
}
