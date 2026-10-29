import 'package:android_app/core/theme/app_tokens.dart';
import 'package:android_app/core/utils/risk_calculator.dart';
import 'package:android_app/widgets/notice_banner.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('NoticeBanner', () {
    testWidgets('shows a long message in full on a narrow screen', (tester) async {
      final capped = capLotsToRemainingDrawdown(
        requestedLots: 3.38,
        riskUsdForRequestedLots: 12500,
        accountValue: 12544,
        remainingDrawdownPercent: 20,
      );
      final text = describeDrawdownCap(capped: capped, requestedLots: 3.38, currency: 'USD')!;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(extensions: [AppTokens.dark]),
          home: Scaffold(
            body: SizedBox(
              width: 200,
              child: NoticeBanner(headline: text.headline, detail: text.detail),
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.text(text.headline), findsOneWidget);
      expect(find.text(text.detail), findsOneWidget);
      for (final widget in tester.widgetList<Text>(find.byType(Text))) {
        expect(widget.overflow, isNot(TextOverflow.ellipsis));
        expect(widget.maxLines, isNull);
      }
    });
  });

  group('describeDrawdownCap', () {
    test('is null when nothing was trimmed', () {
      final capped = capLotsToRemainingDrawdown(
        requestedLots: 0.30,
        riskUsdForRequestedLots: 120,
        accountValue: 10000,
        remainingDrawdownPercent: 3,
      );
      expect(describeDrawdownCap(capped: capped, requestedLots: 0.30), isNull);
    });

    test('explains a trim with before/after lots and the budget', () {
      final capped = capLotsToRemainingDrawdown(
        requestedLots: 0.30,
        riskUsdForRequestedLots: 600,
        accountValue: 10000,
        remainingDrawdownPercent: 3,
      );
      final d = describeDrawdownCap(capped: capped, requestedLots: 0.30, currency: 'USD')!;
      expect(d.blocked, isFalse);
      expect(d.detail, contains('0.30 -> 0.15 lots'));
      expect(d.detail, contains('300'));
    });

    test('marks the trade blocked when no lot size fits', () {
      final capped = capLotsToRemainingDrawdown(
        requestedLots: 0.30,
        riskUsdForRequestedLots: 600,
        accountValue: 10000,
        remainingDrawdownPercent: 0.1,
      );
      final d = describeDrawdownCap(capped: capped, requestedLots: 0.30, currency: 'USD')!;
      expect(capped.lots, 0);
      expect(d.blocked, isTrue);
    });
  });
}
