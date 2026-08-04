import 'package:android_app/core/models/grid_cycle.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('GridCycle', () {
    Map<String, dynamic> payload() => {
          'deployId': 'grid-1',
          'gridId': 3,
          'cycle': 2,
          'cyclesTotal': 5,
          'reason': 'TRAIL',
          'realizedProfit': 18.42,
          'peakProfit': 30.75,
          'cyclesRemaining': 3,
          'timestamp': 1735689600000,
        };

    test('parses a full payload', () {
      final cycle = GridCycle.fromJson(payload());

      expect(cycle.deployId, 'grid-1');
      expect(cycle.gridId, 3);
      expect(cycle.cycle, 2);
      expect(cycle.cyclesTotal, 5);
      expect(cycle.reason, GridCycleReason.trail);
      expect(cycle.realizedProfit, closeTo(18.42, 1e-9));
      expect(cycle.peakProfit, closeTo(30.75, 1e-9));
      expect(cycle.cyclesRemaining, 3);
      expect(cycle.timestamp, 1735689600000);
      expect(cycle.isFinalCycle, isFalse);
    });

    test('parses a TARGET close', () {
      final cycle = GridCycle.fromJson({...payload(), 'reason': 'TARGET'});
      expect(cycle.reason, GridCycleReason.target);
    });

    // The EA zeroes cyclesRemaining before broadcasting when nothing follows,
    // so this is what the app sees for the last cycle of a deploy -- and it
    // must be able to tell that apart from "another one is coming".
    test('recognises the final cycle from cyclesRemaining 0', () {
      final cycle = GridCycle.fromJson({...payload(), 'cyclesRemaining': 0});
      expect(cycle.isFinalCycle, isTrue);
    });

    test('falls back to zeros rather than throwing on a missing field', () {
      final cycle = GridCycle.fromJson(const {});

      expect(cycle.deployId, '');
      expect(cycle.gridId, 0);
      expect(cycle.realizedProfit, 0);
      expect(cycle.isFinalCycle, isTrue);
    });

    test('accepts an integer profit (JSON numbers arrive either way)', () {
      final cycle = GridCycle.fromJson({...payload(), 'realizedProfit': 20});
      expect(cycle.realizedProfit, 20.0);
    });

    test('defaults an unrecognised reason rather than dropping the message', () {
      final cycle = GridCycle.fromJson({...payload(), 'reason': 'SOMETHING_NEW'});
      expect(cycle.reason, GridCycleReason.target);
    });
  });

  group('MessageType', () {
    test('maps the GRID_CYCLE wire value', () {
      expect(MessageType.fromWireValue('GRID_CYCLE'), MessageType.gridCycle);
      expect(MessageType.gridCycle.wireValue, 'GRID_CYCLE');
    });
  });
}
