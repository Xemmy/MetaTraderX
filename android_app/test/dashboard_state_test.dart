import 'package:android_app/core/models/account_snapshot.dart';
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

    test('selected account fields delegate to the accounts map', () {
      const initial = DashboardState(
        accounts: {'100456': AccountSnapshot(balance: 1000, equity: 1000)},
        selectedAccountId: '100456',
      );
      final updated = initial.copyWith(
        accounts: {'100456': const AccountSnapshot(balance: 1000, equity: 950)},
      );

      expect(updated.balance, 1000);
      expect(updated.equity, 950);
    });

    test('fields for an unselected account do not leak into the selected view', () {
      const initial = DashboardState(
        accounts: {
          'a': AccountSnapshot(balance: 1000),
          'b': AccountSnapshot(balance: 5000),
        },
        selectedAccountId: 'a',
      );
      expect(initial.balance, 1000);

      final switched = initial.copyWith(selectedAccountId: 'b');
      expect(switched.balance, 5000);
    });

    test('lastConnectionError is preserved when omitted, clearable to null when passed', () {
      const initial = DashboardState(lastConnectionError: 'boom');
      final unchanged = initial.copyWith(latencyMs: 5);
      expect(unchanged.lastConnectionError, 'boom');

      final cleared = initial.copyWith(lastConnectionError: null);
      expect(cleared.lastConnectionError, isNull);
    });

    test('globalBreakevenEnabled defaults to false and is preserved when omitted', () {
      const initial = DashboardState(
        accounts: {'a': AccountSnapshot()},
        selectedAccountId: 'a',
      );
      expect(initial.globalBreakevenEnabled, isFalse);

      final enabled = initial.copyWith(accounts: {'a': const AccountSnapshot(globalBreakevenEnabled: true)});
      expect(enabled.globalBreakevenEnabled, isTrue);

      final unchanged = enabled.copyWith(latencyMs: 1);
      expect(unchanged.globalBreakevenEnabled, isTrue);
    });

    test('autoStrategyActive defaults to false and is preserved when omitted', () {
      const initial = DashboardState(
        accounts: {'a': AccountSnapshot()},
        selectedAccountId: 'a',
      );
      expect(initial.autoStrategyActive, isFalse);

      final enabled = initial.copyWith(accounts: {'a': const AccountSnapshot(autoStrategyActive: true)});
      expect(enabled.autoStrategyActive, isTrue);

      final unchanged = enabled.copyWith(latencyMs: 1);
      expect(unchanged.autoStrategyActive, isTrue);
    });

    test('basketStatus defaults to null and is preserved when omitted', () {
      const initial = DashboardState(
        accounts: {'a': AccountSnapshot()},
        selectedAccountId: 'a',
      );
      expect(initial.basketStatus, isNull);

      const status = BasketStatusPayload(
        totalFloatingPnl: 10,
        breakevenEnabled: true,
        breakevenLocked: false,
        positions: [],
        timestamp: 1700000000000,
      );
      final withStatus = initial.copyWith(accounts: {'a': const AccountSnapshot(basketStatus: status)});
      expect(withStatus.basketStatus, same(status));

      final unchanged = withStatus.copyWith(latencyMs: 5);
      expect(unchanged.basketStatus, same(status));
    });
  });
}
