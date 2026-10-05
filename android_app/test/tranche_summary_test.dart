import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/utils/scale_out_percent.dart';
import 'package:android_app/core/utils/tranche_summary.dart';
import 'package:flutter_test/flutter_test.dart';

BasketPosition _p(String tranche, double pnl, {int ticket = 1}) => BasketPosition.fromJson({
      'ticket': ticket,
      'orderId': 'o',
      'tranche': tranche,
      'symbol': 'XAUUSD',
      'floatingPnl': pnl,
      'swap': 0.0,
      'commission': 0.0,
      'isManaged': true,
    });

void main() {
  group('summarizeTranches', () {
    test('sums legs and P&L per tranche, in A, B, C, Grid order', () {
      final rows = summarizeTranches([
        _p('C-Runner', 20),
        _p('A-Scalp', 10, ticket: 2),
        _p('A-Scalp', 5, ticket: 3),
        _p('Grid-L0', -4, ticket: 4),
        _p('Grid-L1', 1, ticket: 5),
      ]);
      expect(rows.map((r) => r.label), ['A', 'C', 'Grid']);
      expect(rows[0].legs, 2);
      expect(rows[0].floatingPnl, 15);
      expect(rows[2].legs, 2);
      expect(rows[2].floatingPnl, -3);
    });

    test('leaves out tranches it cannot name instead of guessing', () {
      expect(summarizeTranches([_p('', 5), _p('mystery', 1, ticket: 2)]), isEmpty);
    });

    test('nothing open is an empty list', () {
      expect(summarizeTranches(const []), isEmpty);
    });
  });

  group('parseScaleOutPercent', () {
    test('accepts above 0 and up to 100', () {
      expect(parseScaleOutPercent('50'), 50);
      expect(parseScaleOutPercent(' 100 '), 100);
      expect(parseScaleOutPercent('0.5'), 0.5);
    });

    test('rejects zero, negatives, above 100 and non-numbers', () {
      for (final bad in ['0', '-5', '100.1', '', 'abc']) {
        expect(parseScaleOutPercent(bad), isNull, reason: bad);
      }
    });
  });
}
