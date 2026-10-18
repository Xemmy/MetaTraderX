import 'package:android_app/core/models/account_info.dart';
import 'package:android_app/widgets/account_mode_badge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// ACCOUNT_INFO's `tradeMode` and the DEMO/LIVE badge it drives. The app is
/// updated independently of the EA, so an older EA build that omits the
/// field has to read as "unknown", never as either answer.
void main() {
  Map<String, dynamic> info({String? tradeMode}) => {
        'broker': 'Broker',
        'accountId': '1001',
        'balance': 1000.0,
        'equity': 1000.0,
        'currency': 'USD',
        'leverage': 100,
        'server': 's',
        if (tradeMode != null) 'tradeMode': tradeMode,
      };

  test('DEMO and CONTEST read as demo, REAL as live', () {
    expect(AccountInfoPayload.fromJson(info(tradeMode: 'DEMO')).isDemo, isTrue);
    expect(AccountInfoPayload.fromJson(info(tradeMode: 'CONTEST')).isDemo, isTrue);
    expect(AccountInfoPayload.fromJson(info(tradeMode: 'REAL')).isDemo, isFalse);
  });

  test('an older EA build without the field is unknown, not live or demo', () {
    final payload = AccountInfoPayload.fromJson(info());
    expect(payload.tradeMode, isNull);
    expect(payload.isDemo, isNull);
    expect(payload.toJson().containsKey('tradeMode'), isFalse);
  });

  test('round-trips through toJson', () {
    expect(AccountInfoPayload.fromJson(info(tradeMode: 'REAL')).toJson()['tradeMode'], 'REAL');
  });

  for (final (isDemo, label) in [(true, 'DEMO'), (false, 'LIVE'), (null, '?')]) {
    testWidgets('badge shows $label for isDemo=$isDemo', (tester) async {
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: AccountModeBadge(isDemo: isDemo))));
      expect(find.text(label), findsOneWidget);
    });
  }
}
