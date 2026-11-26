import 'package:flutter_test/flutter_test.dart';

import 'package:android_app/core/models/trade_update.dart';

void main() {
  Map<String, dynamic> base() => {'orderId': 'd1', 'ticket': 0, 'status': 'REJECTED', 'timestamp': 1700000000000};

  group('TradeUpdatePayload reason/retcode', () {
    test('parses the reason and retcode on a rejection', () {
      final update = TradeUpdatePayload.fromJson({...base(), 'reason': 'Unknown symbol XAUUSDc on this broker', 'retcode': 10018});
      expect(update.status, TradeStatus.rejected);
      expect(update.reason, 'Unknown symbol XAUUSDc on this broker');
      expect(update.retcode, 10018);
    });

    test('a bare rejection from an older EA still parses, with no reason', () {
      final update = TradeUpdatePayload.fromJson(base());
      expect(update.reason, isNull);
      expect(update.retcode, isNull);
    });
  });
}
