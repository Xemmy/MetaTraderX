import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/features/dashboard/widgets/connection_status_badge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget pumpable(Widget child) => MaterialApp(home: Scaffold(body: child));

  testWidgets('shows no info affordance when connected, even with a stale error', (tester) async {
    await tester.pumpWidget(
      pumpable(
        const ConnectionStatusBadge(status: WebSocketConnectionStatus.connected, lastError: 'stale error'),
      ),
    );

    expect(find.text('Connected'), findsOneWidget);
    expect(find.byIcon(Icons.info_outline), findsNothing);
  });

  testWidgets('shows no info affordance when reconnecting with no error yet', (tester) async {
    await tester.pumpWidget(
      pumpable(
        const ConnectionStatusBadge(status: WebSocketConnectionStatus.reconnecting),
      ),
    );

    expect(find.text('Reconnecting'), findsOneWidget);
    expect(find.byIcon(Icons.info_outline), findsNothing);
  });

  testWidgets('tapping the badge shows the connection error when present', (tester) async {
    await tester.pumpWidget(
      pumpable(
        const ConnectionStatusBadge(
          status: WebSocketConnectionStatus.reconnecting,
          lastError: 'HandshakeException: Connection terminated during handshake',
        ),
      ),
    );

    expect(find.byIcon(Icons.info_outline), findsOneWidget);

    await tester.tap(find.text('Reconnecting'));
    await tester.pumpAndSettle();

    expect(find.text('Connection error'), findsOneWidget);
    expect(find.text('HandshakeException: Connection terminated during handshake'), findsOneWidget);

    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    expect(find.text('Connection error'), findsNothing);
  });
}
