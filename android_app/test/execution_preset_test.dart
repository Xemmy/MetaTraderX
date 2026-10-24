import 'package:android_app/core/models/execution_preset.dart';
import 'package:android_app/core/settings/execution_preset_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('ExecutionStrategy', () {
    test('fromName resolves a known strategy', () {
      expect(ExecutionStrategy.fromName('intraday'), ExecutionStrategy.intraday);
      expect(ExecutionStrategy.fromName('position'), ExecutionStrategy.position);
    });

    test('fromName falls back to scalper for null/unknown input', () {
      expect(ExecutionStrategy.fromName(null), ExecutionStrategy.scalper);
      expect(ExecutionStrategy.fromName('not-a-real-strategy'), ExecutionStrategy.scalper);
    });
  });

  group('SizeMode', () {
    test('fromName resolves a known mode', () {
      expect(SizeMode.fromName('lots'), SizeMode.lots);
      expect(SizeMode.fromName('riskPercent'), SizeMode.riskPercent);
    });

    test('fromName falls back to riskPercent for null/unknown input', () {
      expect(SizeMode.fromName(null), SizeMode.riskPercent);
      expect(SizeMode.fromName('not-a-real-mode'), SizeMode.riskPercent);
    });
  });

  group('NamedPreset', () {
    test('round-trips through JSON, including a stable id across a rename', () {
      const original = NamedPreset(id: 'scalper_tight', name: 'Tight', stopLossPips: 5, takeProfitPips: 10);
      final restored = NamedPreset.fromJson(original.toJson());
      expect(restored.id, original.id);
      expect(restored.name, original.name);
      expect(restored.stopLossPips, original.stopLossPips);
      expect(restored.takeProfitPips, original.takeProfitPips);
    });

    test('copyWith keeps the id stable while changing other fields (rename)', () {
      const original = NamedPreset(id: 'scalper_tight', name: 'Tight', stopLossPips: 5, takeProfitPips: 10);
      final renamed = original.copyWith(name: 'Scalp');
      expect(renamed.id, original.id);
      expect(renamed.name, 'Scalp');
      expect(renamed.stopLossPips, original.stopLossPips);
    });
  });

  group('PresetBook', () {
    test('seeded() is never empty for any strategy, so the chip row always has content', () {
      final book = PresetBook.seeded();
      for (final strategy in ExecutionStrategy.values) {
        expect(book.forStrategy(strategy), isNotEmpty, reason: '$strategy should have seeded presets');
      }
    });

    test('findById scopes lookups to the given strategy', () {
      final book = PresetBook.seeded();
      final scalperFirst = book.forStrategy(ExecutionStrategy.scalper).first;
      expect(book.findById(ExecutionStrategy.scalper, scalperFirst.id), scalperFirst);
      expect(book.findById(ExecutionStrategy.position, scalperFirst.id), isNull);
      expect(book.findById(ExecutionStrategy.scalper, null), isNull);
    });

    test('withPresets replaces only the given strategy, leaving others untouched', () {
      final book = PresetBook.seeded();
      const replacement = [NamedPreset(id: 'x', name: 'Custom', stopLossPips: 7, takeProfitPips: 14)];
      final updated = book.withPresets(ExecutionStrategy.scalper, replacement);
      expect(updated.forStrategy(ExecutionStrategy.scalper), replacement);
      expect(updated.forStrategy(ExecutionStrategy.position), book.forStrategy(ExecutionStrategy.position));
    });

    test('round-trips through JSON', () {
      final book = PresetBook.seeded();
      final restored = PresetBook.fromJson(book.toJson());
      for (final strategy in ExecutionStrategy.values) {
        expect(restored.forStrategy(strategy).map((p) => p.id), book.forStrategy(strategy).map((p) => p.id));
      }
    });
  });

  group('ExecutionStrategy styles', () {
    test('each style carries a risk % and a reward:risk ratio', () {
      expect(ExecutionStrategy.scalper.label, 'Scalp');
      expect((ExecutionStrategy.scalper.riskPercent, ExecutionStrategy.scalper.rewardRatio), (0.5, 1.5));
      expect((ExecutionStrategy.intraday.riskPercent, ExecutionStrategy.intraday.rewardRatio), (1.0, 2.0));
      expect((ExecutionStrategy.position.riskPercent, ExecutionStrategy.position.rewardRatio), (1.0, 3.0));
    });
  });

  group('ExecutionPrefs', () {
    test('round-trips through JSON', () {
      const original = ExecutionPrefs(strategy: ExecutionStrategy.position, presetId: 'position_swing', sizeMode: SizeMode.lots, sizeValue: 0.5);
      final restored = ExecutionPrefs.fromJson(original.toJson());
      expect(restored.strategy, original.strategy);
      expect(restored.presetId, original.presetId);
      expect(restored.sizeMode, original.sizeMode);
      expect(restored.sizeValue, original.sizeValue);
    });

    test('copyWith(clearPresetId: true) actually clears it, not just leaves it unset', () {
      const original = ExecutionPrefs(presetId: 'scalper_tight');
      final cleared = original.copyWith(clearPresetId: true);
      expect(cleared.presetId, isNull);
    });
  });

  group('ExecutionPresetRepository / ExecutionPresetsNotifier', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('loadBook falls back to seeded defaults when nothing is saved', () async {
      final book = await ExecutionPresetRepository().loadBook();
      expect(book.forStrategy(ExecutionStrategy.scalper), isNotEmpty);
    });

    test('saveBook then loadBook round-trips a custom preset', () async {
      final repo = ExecutionPresetRepository();
      const preset = NamedPreset(id: 'custom', name: 'Custom', stopLossPips: 8, takeProfitPips: 16);
      final book = PresetBook.seeded().withPresets(ExecutionStrategy.scalper, [preset]);
      await repo.saveBook(book);
      final restored = await repo.loadBook();
      expect(restored.forStrategy(ExecutionStrategy.scalper).single.id, 'custom');
    });

    test('loadPrefs falls back to defaults when nothing is saved', () async {
      final prefs = await ExecutionPresetRepository().loadPrefs();
      expect(prefs.strategy, ExecutionStrategy.scalper);
      expect(prefs.sizeMode, SizeMode.riskPercent);
    });

    test(
      'notifier reports loaded:false until the async SharedPreferences read resolves, '
      'then true with the real saved data -- the load-race regression guard',
      () async {
        final repo = ExecutionPresetRepository();
        const preset = NamedPreset(id: 'custom', name: 'Custom', stopLossPips: 8, takeProfitPips: 16);
        await repo.saveBook(PresetBook.seeded().withPresets(ExecutionStrategy.scalper, [preset]));
        await repo.savePrefs(const ExecutionPrefs(presetId: 'custom'));

        final notifier = ExecutionPresetsNotifier(repo);
        // Synchronously right after construction, the async load can't have
        // resolved yet -- a consumer must not seed its form from `state`
        // until `loaded` flips. This is the exact race that used to let a
        // hardcoded default silently overwrite a real saved preset.
        expect(notifier.state.loaded, isFalse);

        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);

        expect(notifier.state.loaded, isTrue);
        expect(notifier.state.prefs.presetId, 'custom');
        expect(notifier.state.book.forStrategy(ExecutionStrategy.scalper).single.id, 'custom');
      },
    );

    test('savePreset adds a new preset and persists it', () async {
      final notifier = ExecutionPresetsNotifier(ExecutionPresetRepository());
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      const preset = NamedPreset(id: 'new_one', name: 'New', stopLossPips: 12, takeProfitPips: 24);
      notifier.savePreset(ExecutionStrategy.scalper, preset);
      expect(notifier.state.book.findById(ExecutionStrategy.scalper, 'new_one'), preset);

      // A round-trip through JSON produces a structurally-equal but
      // reference-different NamedPreset (no == override on that class), so
      // this compares fields rather than object identity.
      final persisted = await ExecutionPresetRepository().loadBook();
      final restored = persisted.findById(ExecutionStrategy.scalper, 'new_one');
      expect(restored, isNotNull);
      expect(restored!.name, preset.name);
      expect(restored.stopLossPips, preset.stopLossPips);
      expect(restored.takeProfitPips, preset.takeProfitPips);
    });

    test('savePreset with an existing id overwrites in place rather than duplicating', () async {
      final notifier = ExecutionPresetsNotifier(ExecutionPresetRepository());
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      final before = notifier.state.book.forStrategy(ExecutionStrategy.scalper).first;
      final renamed = before.copyWith(name: 'Renamed');
      notifier.savePreset(ExecutionStrategy.scalper, renamed);

      final matches = notifier.state.book.forStrategy(ExecutionStrategy.scalper).where((p) => p.id == before.id);
      expect(matches.length, 1);
      expect(matches.single.name, 'Renamed');
    });

    test('deletePreset removes it and clears a matching selected presetId', () async {
      final notifier = ExecutionPresetsNotifier(ExecutionPresetRepository());
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      final toDelete = notifier.state.book.forStrategy(ExecutionStrategy.scalper).first;
      notifier.updatePrefs(ExecutionPrefs(presetId: toDelete.id));
      notifier.deletePreset(ExecutionStrategy.scalper, toDelete.id);

      expect(notifier.state.book.findById(ExecutionStrategy.scalper, toDelete.id), isNull);
      expect(notifier.state.prefs.presetId, isNull);
    });

    test('updatePrefs persists strategy/preset/size selection', () async {
      final notifier = ExecutionPresetsNotifier(ExecutionPresetRepository());
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      notifier.updatePrefs(const ExecutionPrefs(strategy: ExecutionStrategy.intraday, sizeMode: SizeMode.lots, sizeValue: 0.3));
      final persisted = await ExecutionPresetRepository().loadPrefs();
      expect(persisted.strategy, ExecutionStrategy.intraday);
      expect(persisted.sizeMode, SizeMode.lots);
      expect(persisted.sizeValue, 0.3);
    });
  });
}
