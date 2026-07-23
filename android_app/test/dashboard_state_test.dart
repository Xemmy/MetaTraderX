import 'package:android_app/core/models/basket_status.dart';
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

    test('globalBreakevenEnabled defaults to false and is preserved when omitted', () {
      const initial = DashboardState();
      expect(initial.globalBreakevenEnabled, isFalse);

      final enabled = initial.copyWith(globalBreakevenEnabled: true);
      expect(enabled.globalBreakevenEnabled, isTrue);

      final unchanged = enabled.copyWith(balance: 1);
      expect(unchanged.globalBreakevenEnabled, isTrue);
    });

    test('basketStatus defaults to null and is preserved when omitted', () {
      const initial = DashboardState();
      expect(initial.basketStatus, isNull);

      const status = BasketStatusPayload(
        totalFloatingPnl: 10,
        breakevenEnabled: true,
        breakevenLocked: false,
        positions: [],
        timestamp: 1700000000000,
      );
      final withStatus = initial.copyWith(basketStatus: status);
      expect(withStatus.basketStatus, same(status));

      final unchanged = withStatus.copyWith(balance: 5);
      expect(unchanged.basketStatus, same(status));
    });
  });
}
