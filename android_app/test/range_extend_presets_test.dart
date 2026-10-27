import 'package:android_app/core/settings/range_extend_presets_repository.dart';
import 'package:android_app/features/dashboard/widgets/range_extend_presets_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('RangeExtendPresetsRepository', () {
    test('defaults when nothing is saved', () async {
      expect(await RangeExtendPresetsRepository().load(), [50, 100, 200, 500]);
    });

    test('round-trips, sorted and de-duplicated', () async {
      final repo = RangeExtendPresetsRepository();
      await repo.save([300, 75, 75, 25.5]);
      expect(await repo.load(), [25.5, 75, 300]);
    });

    test('sanitize drops junk, bounds values, caps the count and falls back to defaults', () {
      expect(RangeExtendPresetsRepository.sanitize([double.nan, -5, 0, double.infinity]), [50, 100, 200, 500]);
      expect(RangeExtendPresetsRepository.sanitize([1e9]), [RangeExtendPresetsRepository.maxPips]);
      expect(RangeExtendPresetsRepository.sanitize([for (var i = 1; i <= 20; i++) i.toDouble()]).length,
          RangeExtendPresetsRepository.maxCount);
    });

    test('a corrupt saved list reads as defaults', () async {
      SharedPreferences.setMockInitialValues({
        'grid_range_extend_presets': ['abc', ''],
      });
      expect(await RangeExtendPresetsRepository().load(), [50, 100, 200, 500]);
    });
  });

  group('rangeExtendPresetsProvider', () {
    test('loads the saved widths, then set() persists and reset() restores defaults', () async {
      SharedPreferences.setMockInitialValues({
        'grid_range_extend_presets': ['75', '150'],
      });
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(rangeExtendPresetsProvider);
      await Future<void>.delayed(Duration.zero);
      expect(container.read(rangeExtendPresetsProvider), [75, 150]);

      container.read(rangeExtendPresetsProvider.notifier).set([20, 40]);
      await Future<void>.delayed(Duration.zero);
      expect(await RangeExtendPresetsRepository().load(), [20, 40]);

      container.read(rangeExtendPresetsProvider.notifier).reset();
      expect(container.read(rangeExtendPresetsProvider), [50, 100, 200, 500]);
    });

    test('a slow initial load does not overwrite an edit made meanwhile', () async {
      SharedPreferences.setMockInitialValues({
        'grid_range_extend_presets': ['75'],
      });
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(rangeExtendPresetsProvider.notifier).set([10]);
      await Future<void>.delayed(Duration.zero);
      expect(container.read(rangeExtendPresetsProvider), [10]);
    });
  });

  testWidgets('the editor saves edited widths and rejects out-of-range ones', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: RangeExtendPresetsEditor())),
      ),
    );

    await tester.enterText(find.byKey(const ValueKey('range-preset-field-0')), '0');
    await tester.tap(find.byKey(const ValueKey('range-preset-save')));
    await tester.pump();
    expect(find.textContaining('between 1 and 100000'), findsOneWidget);
    expect(container.read(rangeExtendPresetsProvider), [50, 100, 200, 500]);

    await tester.enterText(find.byKey(const ValueKey('range-preset-field-0')), '75');
    await tester.tap(find.byKey(const ValueKey('range-preset-save')));
    await tester.pump();
    expect(container.read(rangeExtendPresetsProvider), [75, 100, 200, 500]);
  });
}
