import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/features/dashboard/widgets/first_run_checklist.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('reach-the-bridge is done only while connected', () {
    for (final status in WebSocketConnectionStatus.values) {
      final steps = firstRunSteps(status);
      expect(steps.first.done, status == WebSocketConnectionStatus.connected, reason: status.name);
    }
  });

  test('the account step is never marked done here', () {
    expect(firstRunSteps(WebSocketConnectionStatus.connected).last.done, isFalse);
  });

  testWidgets('shows the original waiting line and both steps', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: FirstRunChecklist(
            status: WebSocketConnectionStatus.connected,
            waiting: Text('Waiting for a connected account...'),
          ),
        ),
      ),
    );
    expect(find.text('Waiting for a connected account...'), findsOneWidget);
    expect(find.text('Reach your bridge'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle), findsOneWidget);
    expect(find.byIcon(Icons.radio_button_unchecked), findsOneWidget);
  });
}
