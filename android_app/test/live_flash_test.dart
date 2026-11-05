import 'package:android_app/core/theme/app_tokens.dart';
import 'package:android_app/widgets/live_flash.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _host(double? value, {Object? identity, bool reduceMotion = false}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: reduceMotion),
    child: Scaffold(
      body: Center(
        child: LiveFlash(value: value, identity: identity, child: const Text('figure')),
      ),
    ),
  ),
);

final _tint = find.descendant(of: find.byType(LiveFlash), matching: find.byType(FadeTransition));

double _opacity(WidgetTester tester) => tester.widget<FadeTransition>(_tint).opacity.value;

Color? _color(WidgetTester tester) {
  final box = tester.widget<DecoratedBox>(
    find.descendant(of: find.byType(LiveFlash), matching: find.byType(DecoratedBox)),
  );
  return (box.decoration as BoxDecoration).color;
}

void main() {
  // No theme is registered, so context.tokens falls back to the dark palette.
  const tokens = AppTokens.dark;

  testWidgets('the first build does not flash', (tester) async {
    await tester.pumpWidget(_host(10));
    expect(_opacity(tester), 0);
  });

  testWidgets('a rise flashes the positive tint, then fades out and stops', (tester) async {
    await tester.pumpWidget(_host(10));
    await tester.pumpWidget(_host(12.5));
    await tester.pump(const Duration(milliseconds: 16));

    expect(_opacity(tester), greaterThan(0.5));
    expect(_color(tester), tokens.fillOf(tokens.positive));

    await tester.pumpAndSettle();
    expect(_opacity(tester), 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('a fall flashes the negative tint', (tester) async {
    await tester.pumpWidget(_host(10));
    await tester.pumpWidget(_host(-3));
    await tester.pump(const Duration(milliseconds: 16));

    expect(_opacity(tester), greaterThan(0.5));
    expect(_color(tester), tokens.fillOf(tokens.negative));
    await tester.pumpAndSettle();
  });

  testWidgets('an unchanged or unknown value never flashes', (tester) async {
    await tester.pumpWidget(_host(10));
    await tester.pumpAndSettle();
    await tester.pumpWidget(_host(10));
    // A figure standing still schedules nothing at all.
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(_opacity(tester), 0);

    // Unknown -> known is a first reading, not a move.
    await tester.pumpWidget(_host(null));
    await tester.pumpWidget(_host(4));
    await tester.pump(const Duration(milliseconds: 16));
    expect(_opacity(tester), 0);

    // Known -> unknown is not a move either.
    await tester.pumpWidget(_host(null));
    await tester.pump(const Duration(milliseconds: 16));
    expect(_opacity(tester), 0);
  });

  testWidgets('a different identity is a different figure, not a moved one', (tester) async {
    await tester.pumpWidget(_host(10, identity: 'ticket-1'));
    await tester.pumpWidget(_host(25, identity: 'ticket-2'));
    await tester.pump(const Duration(milliseconds: 16));
    expect(_opacity(tester), 0);
  });

  testWidgets('reduce motion lands on the final frame: no tint at all', (tester) async {
    await tester.pumpWidget(_host(10, reduceMotion: true));
    await tester.pumpAndSettle();
    await tester.pumpWidget(_host(12, reduceMotion: true));
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(_opacity(tester), 0);
  });

  testWidgets('takes no layout space of its own', (tester) async {
    await tester.pumpWidget(_host(10));
    expect(tester.getSize(find.byType(LiveFlash)), tester.getSize(find.text('figure')));
  });
}
