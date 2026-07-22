import 'package:android_app/core/models/broker_profile.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('BrokerProfile.fromAccountCompany', () {
    final cases = <String, BrokerProfile>{
      'Exness Technologies Ltd': BrokerProfile.exness,
      'exness (cy) ltd': BrokerProfile.exness,
      'EXNESS': BrokerProfile.exness,
      'FTMO S.R.O.': BrokerProfile.ftmo,
      'ftmo': BrokerProfile.ftmo,
      'JustMarkets Ltd': BrokerProfile.justMarkets,
      'Just Markets International': BrokerProfile.justMarkets,
      'justmarkets': BrokerProfile.justMarkets,
      'Some Other Broker Inc': BrokerProfile.unknown,
      '': BrokerProfile.unknown,
    };

    cases.forEach((company, expected) {
      test('"$company" -> $expected', () {
        expect(BrokerProfile.fromAccountCompany(company), expected);
      });
    });
  });
}
