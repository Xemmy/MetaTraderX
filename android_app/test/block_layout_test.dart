import 'package:android_app/core/layout/block_layout.dart';
import 'package:android_app/core/layout/block_layout_providers.dart';
import 'package:android_app/features/dashboard/dashboard_blocks.dart';
import 'package:android_app/widgets/blocks/block_renderer.dart';
import 'package:android_app/widgets/blocks/edit_layout_sheet.dart';
import 'package:android_app/features/positions/positions_blocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _specs = [
  BlockSpec(id: 'a', title: 'A', description: 'a', icon: Icons.abc, sizes: [BlockSize.small, BlockSize.medium]),
  BlockSpec(id: 'b', title: 'B', description: 'b', icon: Icons.abc, sizes: [BlockSize.small, BlockSize.medium]),
  BlockSpec(id: 'c', title: 'C', description: 'c', icon: Icons.abc, sizes: [BlockSize.medium, BlockSize.large]),
  BlockSpec(id: 'd', title: 'D', description: 'd', icon: Icons.abc, defaultVisible: false),
];

const _screen = BlockScreenConfig(key: 'test', title: 'Test', specs: _specs);

List<String> _ids(BlockLayout l) => [for (final e in l.entries) e.id];

void main() {
  group('BlockLayout.resolve', () {
    test('no saved layout means the registry defaults', () {
      final l = BlockLayout.resolve(_specs, null);
      expect(_ids(l), ['a', 'b', 'c', 'd']);
      expect(l.entryFor('d')!.visible, isFalse);
    });

    test('keeps the saved order and choices', () {
      const saved = BlockLayout([
        BlockLayoutEntry(id: 'c', visible: true, size: BlockSize.large),
        BlockLayoutEntry(id: 'a', visible: false, size: BlockSize.small),
        BlockLayoutEntry(id: 'b', visible: true, size: BlockSize.medium),
        BlockLayoutEntry(id: 'd', visible: true, size: BlockSize.medium),
      ]);
      expect(BlockLayout.resolve(_specs, saved), saved);
    });

    test('drops a retired block and inserts a new one after its registry predecessor', () {
      const saved = BlockLayout([
        BlockLayoutEntry(id: 'c', visible: true, size: BlockSize.medium),
        BlockLayoutEntry(id: 'gone', visible: true, size: BlockSize.medium),
        BlockLayoutEntry(id: 'a', visible: true, size: BlockSize.medium),
      ]);
      final l = BlockLayout.resolve(_specs, saved);
      // 'b' follows its registry predecessor 'a'; 'd' follows 'c', wherever
      // the trader moved 'c' to.
      expect(_ids(l), ['c', 'd', 'a', 'b']);
    });

    test('snaps an unsupported saved size to the nearest supported one', () {
      const saved = BlockLayout([BlockLayoutEntry(id: 'c', visible: true, size: BlockSize.small)]);
      expect(BlockLayout.resolve(_specs, saved).entryFor('c')!.size, BlockSize.medium);
    });

    test('JSON round-trips, and garbage reads as no saved layout', () {
      final l = BlockLayout.defaults(_specs);
      expect(BlockLayout.fromJson(l.toJson()), l);
      expect(BlockLayout.fromJson('nope'), isNull);
      expect(BlockLayout.fromJson({'blocks': 'nope'}), isNull);
    });
  });

  group('BlockLayoutNotifier', () {
    late ProviderContainer container;
    setUp(() {
      SharedPreferences.setMockInitialValues(const {});
      container = ProviderContainer();
    });
    tearDown(() => container.dispose());

    BlockLayout read() => container.read(blockLayoutProvider(_screen));
    BlockLayoutNotifier notifier() => container.read(blockLayoutProvider(_screen).notifier);

    test('reorders among visible blocks and leaves hidden ones in place', () {
      notifier().reorderVisible(0, 3); // move 'a' after 'c' (ReorderableList index)
      expect(_ids(read()), ['b', 'c', 'a', 'd']);
    });

    test('hides, shows and resizes', () {
      notifier().setVisible('a', false);
      notifier().setVisible('d', true);
      notifier().setSize('c', BlockSize.large);
      expect(read().entryFor('a')!.visible, isFalse);
      expect(read().entryFor('d')!.visible, isTrue);
      expect(read().entryFor('c')!.size, BlockSize.large);
    });

    test('persists, and a fresh container loads it back', () async {
      notifier().setVisible('d', true);
      notifier().reorderVisible(3, 0);
      await Future<void>.delayed(Duration.zero);
      final expected = read();

      final fresh = ProviderContainer();
      addTearDown(fresh.dispose);
      fresh.read(blockLayoutProvider(_screen));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(fresh.read(blockLayoutProvider(_screen)), expected);
    });

    test('reset restores the defaults', () {
      notifier().setVisible('a', false);
      notifier().reset();
      expect(read(), BlockLayout.defaults(_specs));
    });
  });

  group('buildBlockSlivers', () {
    Future<void> pumpBoard(WidgetTester tester, BlockLayout layout, {Set<String> unavailable = const {}}) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => CustomScrollView(
                slivers: buildBlockSlivers(
                  context: context,
                  layout: layout,
                  builders: {
                    for (final id in ['a', 'b', 'c', 'd'])
                      id: (_, size) => unavailable.contains(id)
                          ? null
                          : BlockContent.box(SizedBox(height: 40, child: Text('$id-${size.shortLabel}'))),
                  },
                ),
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('two adjacent small blocks share a row', (tester) async {
      await pumpBoard(
        tester,
        const BlockLayout([
          BlockLayoutEntry(id: 'a', visible: true, size: BlockSize.small),
          BlockLayoutEntry(id: 'b', visible: true, size: BlockSize.small),
          BlockLayoutEntry(id: 'c', visible: true, size: BlockSize.medium),
        ]),
      );
      final a = tester.getTopLeft(find.text('a-S'));
      final b = tester.getTopLeft(find.text('b-S'));
      expect(a.dy, b.dy);
      expect(b.dx, greaterThan(a.dx));
      expect(tester.getTopLeft(find.text('c-M')).dy, greaterThan(a.dy));
    });

    testWidgets('a small block with no small neighbour takes the full width', (tester) async {
      await pumpBoard(
        tester,
        const BlockLayout([
          BlockLayoutEntry(id: 'a', visible: true, size: BlockSize.small),
          BlockLayoutEntry(id: 'c', visible: true, size: BlockSize.medium),
        ]),
      );
      expect(find.byKey(const ValueKey('block-row-a-c')), findsNothing);
      expect(
        tester.getSize(find.byKey(const ValueKey('block-a'))).width,
        tester.getSize(find.byKey(const ValueKey('block-c'))).width,
      );
    });

    testWidgets('hidden and unavailable blocks take no space', (tester) async {
      await pumpBoard(
        tester,
        const BlockLayout([
          BlockLayoutEntry(id: 'a', visible: true, size: BlockSize.small),
          BlockLayoutEntry(id: 'b', visible: true, size: BlockSize.small),
          BlockLayoutEntry(id: 'd', visible: false, size: BlockSize.medium),
        ]),
        unavailable: {'b'},
      );
      expect(find.text('b-S'), findsNothing);
      expect(find.textContaining('d-'), findsNothing);
      expect(find.text('a-S'), findsOneWidget);
    });
  });

  group('Customize sheet', () {
    testWidgets('removes a block, adds one back, and resizes', (tester) async {
      SharedPreferences.setMockInitialValues(const {});
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await tester.binding.setSurfaceSize(const Size(800, 1600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(onPressed: () => showEditLayoutSheet(context, _screen), child: const Text('open')),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('layout-hide-a')));
      await tester.pumpAndSettle();
      expect(container.read(blockLayoutProvider(_screen)).entryFor('a')!.visible, isFalse);

      await tester.tap(find.byKey(const ValueKey('layout-add-d')));
      await tester.pumpAndSettle();
      expect(container.read(blockLayoutProvider(_screen)).entryFor('d')!.visible, isTrue);

      await tester.tap(find.descendant(of: find.byKey(const ValueKey('layout-size-c')), matching: find.text('L')));
      await tester.pumpAndSettle();
      expect(container.read(blockLayoutProvider(_screen)).entryFor('c')!.size, BlockSize.large);

      await tester.tap(find.byKey(const ValueKey('layout-reset')));
      await tester.pumpAndSettle();
      expect(container.read(blockLayoutProvider(_screen)), BlockLayout.defaults(_specs));
    });
  });

  testWidgets('the Dashboard Customize sheet fits a 360px phone', (tester) async {
    SharedPreferences.setMockInitialValues(const {});
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showEditLayoutSheet(context, kDashboardScreen),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Customize Dashboard'), findsOneWidget);
  });

  testWidgets('the Positions Customize sheet fits a 360px phone', (tester) async {
    SharedPreferences.setMockInitialValues(const {});
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showEditLayoutSheet(context, kPositionsScreen),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Customize Positions'), findsOneWidget);
  });
}
