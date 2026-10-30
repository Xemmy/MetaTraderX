import 'package:android_app/core/models/queued_command.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/dashboard/widgets/command_queue_indicator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

QueuedCommand _cmd(String id, QueuedCommandState state) => QueuedCommand(
      msgId: id,
      type: 'MODIFY_SL_TP',
      payload: const {'ticket': 1},
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
      state: state,
    );

void main() {
  group('commandQueueSummary', () {
    test('is null for an empty queue', () {
      expect(commandQueueSummary(const []), isNull);
    });

    test('counts queued items', () {
      expect(commandQueueSummary([_cmd('a', QueuedCommandState.pending), _cmd('b', QueuedCommandState.pending)]), '2 queued');
    });

    test('says syncing while one is in flight', () {
      expect(commandQueueSummary([_cmd('a', QueuedCommandState.inFlight)]), 'Syncing 1');
    });

    test('items needing attention outrank syncing', () {
      expect(
        commandQueueSummary([_cmd('a', QueuedCommandState.inFlight), _cmd('b', QueuedCommandState.failed)]),
        '1 needs attention',
      );
    });
  });

  Widget pumpable(List<QueuedCommand> items) => ProviderScope(
        overrides: [
          commandQueueItemsProvider.overrideWith((ref) => Stream.value(items)),
          commandQueueProvider.overrideWithValue(null),
        ],
        child: const MaterialApp(home: Scaffold(body: CommandQueueIndicator())),
      );

  testWidgets('renders nothing while the queue is empty', (tester) async {
    await tester.pumpWidget(pumpable(const []));
    await tester.pump();
    expect(find.byType(InkWell), findsNothing);
  });

  testWidgets('shows the pending count and opens the queue sheet on tap', (tester) async {
    await tester.pumpWidget(pumpable([_cmd('a', QueuedCommandState.pending)]));
    await tester.pump();
    expect(find.text('1 queued'), findsOneWidget);

    await tester.tap(find.text('1 queued'));
    await tester.pumpAndSettle();
    expect(find.text('Queued commands'), findsOneWidget);
    expect(find.text('Modify sl tp'), findsOneWidget);
    expect(find.text('Pending'), findsOneWidget);
  });
}
