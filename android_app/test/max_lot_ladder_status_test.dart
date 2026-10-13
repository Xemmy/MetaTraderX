import 'package:android_app/core/models/account_info.dart';
import 'package:android_app/core/models/max_lot_ladder_status.dart';
import 'package:android_app/core/models/symbol_info.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('MaxLotLadderStatus.fromJson', () {
    test('parses a full EA frame', () {
      final s = MaxLotLadderStatus.fromJson({
        'ladderId': 'L1',
        'symbol': 'EURUSD',
        'state': 'ACTIVE',
        'placed': 40,
        'failed': 2,
        'filled': 3,
        'pending': 35,
        'riskPercent': 100,
        'killSwitchPaused': true,
      });
      expect(s.state, MaxLotLadderState.active);
      expect(s.placed, 40);
      expect(s.failed, 2);
      expect(s.killSwitchPaused, isTrue);
      expect(s.reason, isNull);
    });

    test('an unknown state never reads as a live ladder', () {
      final s = MaxLotLadderStatus.fromJson({'ladderId': 'L1', 'state': 'SOMETHING_NEW'});
      expect(s.state, MaxLotLadderState.rejected);
      expect(s.killSwitchPaused, isFalse);
    });
  });

  group('ACCOUNT_INFO fields added for the Max Lot ladder', () {
    final base = {
      'broker': 'B',
      'accountId': 'a',
      'balance': 200.0,
      'equity': 200.0,
      'currency': 'USD',
      'leverage': 500,
      'server': 'S',
    };

    test('parse when the EA sends them', () {
      final info = AccountInfoPayload.fromJson({
        ...base,
        'marginSoCall': 100.0,
        'marginSoStopOut': 50.0,
        'marginSoMode': 'PERCENT',
        'limitOrders': 200,
      });
      expect(info.marginSoStopOut, 50.0);
      expect(info.marginSoMode, 'PERCENT');
      expect(info.limitOrders, 200);
    });

    test('stay null against an older EA build that does not send them', () {
      final info = AccountInfoPayload.fromJson(base);
      expect(info.marginSoStopOut, isNull);
      expect(info.limitOrders, isNull);
      final symbol = SymbolInfo.fromJson({
        'name': 'EURUSD',
        'digits': 5,
        'point': 0.00001,
        'tickValue': 1.0,
        'tickSize': 0.00001,
        'volumeMin': 0.01,
        'volumeMax': 100.0,
        'volumeStep': 0.01,
        'spreadPoints': 10,
        'contractSize': 100000.0,
      });
      expect(symbol.stopsLevelPoints, isNull);
    });
  });
}
