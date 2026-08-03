import 'package:android_app/core/models/trade_update.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('TradeStatus.fromWireValue', () {
    test('parses DORMANT, the Distance-Aware Grid Deployment Guard status', () {
      expect(TradeStatus.fromWireValue('DORMANT'), TradeStatus.dormant);
    });

    test('parses every other status the EA sends', () {
      expect(TradeStatus.fromWireValue('FILLED'), TradeStatus.filled);
      expect(TradeStatus.fromWireValue('PARTIAL'), TradeStatus.partial);
      expect(TradeStatus.fromWireValue('REJECTED'), TradeStatus.rejected);
      expect(TradeStatus.fromWireValue('CLOSED'), TradeStatus.closed);
      expect(TradeStatus.fromWireValue('MODIFIED'), TradeStatus.modified);
    });

    test('returns null for an unknown status instead of throwing', () {
      // Regression guard. This used to throw an ArgumentError from inside
      // the WebSocket stream listener, which has no error handler -- so a
      // status a newer EA sends took the message down as an uncaught async
      // error rather than being skipped. DORMANT hit exactly that path.
      expect(TradeStatus.fromWireValue('SOMETHING_NEWER'), isNull);
      expect(TradeStatus.fromWireValue(null), isNull);
    });
  });

  group('TradeUpdatePayload.fromJson', () {
    Map<String, dynamic> json(String status) => {
          'orderId': 'deploy-1',
          'ticket': 0,
          'status': status,
          'timestamp': 1700000000000,
        };

    test('parses a DORMANT grid registration', () {
      final update = TradeUpdatePayload.fromJson(json('DORMANT'));
      expect(update.status, TradeStatus.dormant);
      expect(update.orderId, 'deploy-1');
    });

    test('throws FormatException on an unknown status, for the handler to catch', () {
      expect(() => TradeUpdatePayload.fromJson(json('SOMETHING_NEWER')), throwsFormatException);
    });
  });
}
