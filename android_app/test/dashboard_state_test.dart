import 'package:android_app/features/dashboard/state/dashboard_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('DashboardState.copyWith', () {
    test('lastOrderFeedback defaults to null and can be set then explicitly cleared', () {
      const initial = DashboardState();
      expect(initial.lastOrderFeedback, isNull);

      final withFeedback = initial.copyWith(
        lastOrderFeedback: const OrderFeedback(success: true, message: 'Order accepted'),
      );
      expect(withFeedback.lastOrderFeedback?.success, isTrue);
      expect(withFeedback.lastOrderFeedback?.message, 'Order accepted');

      final cleared = withFeedback.copyWith(lastOrderFeedback: null);
      expect(cleared.lastOrderFeedback, isNull);
    });

    test('fields not passed to copyWith are preserved, not reset', () {
      const initial = DashboardState(balance: 1000, equity: 1000);
      final updated = initial.copyWith(equity: 950);

      expect(updated.balance, 1000);
      expect(updated.equity, 950);
    });

    test('lastConnectionError is preserved when omitted, clearable to null when passed', () {
      const initial = DashboardState(lastConnectionError: 'boom');
      final unchanged = initial.copyWith(balance: 5);
      expect(unchanged.lastConnectionError, 'boom');

      final cleared = initial.copyWith(lastConnectionError: null);
      expect(cleared.lastConnectionError, isNull);
    });
  });
}
