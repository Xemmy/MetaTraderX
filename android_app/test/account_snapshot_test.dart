import 'package:android_app/core/models/account_snapshot.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('marginLevelEstimate', () {
    test('equity == balance -> 100%', () {
      const snapshot = AccountSnapshot(balance: 1000, equity: 1000);
      expect(snapshot.marginLevelEstimate, closeTo(100, 1e-9));
    });

    test('equity above balance -> above 100%', () {
      const snapshot = AccountSnapshot(balance: 1000, equity: 1250);
      expect(snapshot.marginLevelEstimate, closeTo(125, 1e-9));
    });

    test('null when balance or equity is missing', () {
      expect(const AccountSnapshot(equity: 1000).marginLevelEstimate, isNull);
      expect(const AccountSnapshot(balance: 1000).marginLevelEstimate, isNull);
    });

    test('null when balance is zero or negative', () {
      expect(const AccountSnapshot(balance: 0, equity: 100).marginLevelEstimate, isNull);
      expect(const AccountSnapshot(balance: -50, equity: 100).marginLevelEstimate, isNull);
    });
  });
}
