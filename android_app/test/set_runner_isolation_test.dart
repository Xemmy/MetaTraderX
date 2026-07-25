import 'package:android_app/core/models/account_snapshot.dart';
import 'package:android_app/core/models/set_runner_isolation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SetRunnerIsolationPayload', () {
    test('toJson always carries both enabled and orderId (required even for disarm)', () {
      expect(
        const SetRunnerIsolationPayload(enabled: true, orderId: 'grid-1').toJson(),
        {'enabled': true, 'orderId': 'grid-1'},
      );
      expect(
        const SetRunnerIsolationPayload(enabled: false, orderId: 'grid-1').toJson(),
        {'enabled': false, 'orderId': 'grid-1'},
      );
    });
  });

  group('AccountSnapshot.runnerIsolationOrderIds', () {
    test('defaults to empty', () {
      expect(const AccountSnapshot().runnerIsolationOrderIds, isEmpty);
    });

    test('copyWith replaces the set when passed, keeps it otherwise', () {
      final armed = const AccountSnapshot().copyWith(runnerIsolationOrderIds: {'grid-1'});
      expect(armed.runnerIsolationOrderIds, {'grid-1'});

      // An unrelated copyWith (e.g. a BASKET_STATUS refresh) must not lose
      // the optimistic armed set.
      final refreshed = armed.copyWith(balance: 1000);
      expect(refreshed.runnerIsolationOrderIds, {'grid-1'});

      final disarmed = refreshed.copyWith(runnerIsolationOrderIds: const {});
      expect(disarmed.runnerIsolationOrderIds, isEmpty);
    });
  });
}
