import 'package:android_app/core/models/grid_preset_config.dart';
import 'package:android_app/core/models/symbol_category.dart';
import 'package:android_app/core/settings/grid_preset_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('ScalpGridPresetConfig', () {
    test('round-trips through JSON', () {
      const original = ScalpGridPresetConfig(
        stepAtrMultiplier: 0.75,
        slAtrMultiplier: 3.0,
        gridLevels: 7,
        tpPercent: 1.5,
        trailArmPercent: 1.0,
        trailGiveBackPercent: 30.0,
      );
      final restored = ScalpGridPresetConfig.fromJson(original.toJson());
      expect(restored.stepAtrMultiplier, original.stepAtrMultiplier);
      expect(restored.slAtrMultiplier, original.slAtrMultiplier);
      expect(restored.gridLevels, original.gridLevels);
      expect(restored.tpPercent, original.tpPercent);
      expect(restored.trailArmPercent, original.trailArmPercent);
      expect(restored.trailGiveBackPercent, original.trailGiveBackPercent);
    });
  });

  group('GridPresetBook', () {
    test('seeded() has an entry for every real category but not All', () {
      final book = GridPresetBook.seeded();
      for (final category in SymbolCategory.values) {
        if (category == SymbolCategory.all) continue;
        expect(book.presetsByCategory.containsKey(category), isTrue, reason: '$category should be seeded');
      }
      expect(book.presetsByCategory.containsKey(SymbolCategory.all), isFalse);
    });

    test('crypto seeds wider Profit Cycle percentages than the other categories', () {
      final book = GridPresetBook.seeded();
      final crypto = book.forCategory(SymbolCategory.crypto);
      final metals = book.forCategory(SymbolCategory.metalsEnergy);
      expect(crypto.tpPercent, greaterThan(metals.tpPercent));
      expect(crypto.trailArmPercent, greaterThan(metals.trailArmPercent));
    });

    test('forCategory falls back to the default shape for an unbucketed (null) symbol', () {
      final book = GridPresetBook.seeded();
      expect(book.forCategory(null), ScalpGridPresetConfig.defaultConfig);
    });

    test('withPreset replaces just the one category', () {
      final book = GridPresetBook.seeded();
      const wider = ScalpGridPresetConfig(
        stepAtrMultiplier: 1.0,
        slAtrMultiplier: 4.0,
        gridLevels: 10,
        tpPercent: 2.0,
        trailArmPercent: 1.5,
        trailGiveBackPercent: 50.0,
      );
      final updated = book.withPreset(SymbolCategory.crypto, wider);
      expect(updated.forCategory(SymbolCategory.crypto), wider);
      expect(updated.forCategory(SymbolCategory.metalsEnergy), book.forCategory(SymbolCategory.metalsEnergy));
    });

    test('round-trips through JSON, keeping edited categories and re-seeding missing ones', () {
      final edited = GridPresetBook.seeded().withPreset(
        SymbolCategory.crypto,
        const ScalpGridPresetConfig(
          stepAtrMultiplier: 1.0,
          slAtrMultiplier: 4.0,
          gridLevels: 10,
          tpPercent: 2.0,
          trailArmPercent: 1.5,
          trailGiveBackPercent: 50.0,
        ),
      );
      final restored = GridPresetBook.fromJson(edited.toJson());
      expect(restored.forCategory(SymbolCategory.crypto).gridLevels, 10);
      expect(restored.forCategory(SymbolCategory.fxMajors), edited.forCategory(SymbolCategory.fxMajors));
    });
  });

  group('GridPresetRepository', () {
    test('loadBook returns seeded defaults when nothing is saved yet', () async {
      final repo = GridPresetRepository();
      final book = await repo.loadBook();
      expect(book.forCategory(SymbolCategory.crypto), ScalpGridPresetConfig.cryptoDefault);
    });

    test('saveBook persists and loadBook reads it back', () async {
      final repo = GridPresetRepository();
      const wider = ScalpGridPresetConfig(
        stepAtrMultiplier: 1.0,
        slAtrMultiplier: 4.0,
        gridLevels: 10,
        tpPercent: 2.0,
        trailArmPercent: 1.5,
        trailGiveBackPercent: 50.0,
      );
      final book = GridPresetBook.seeded().withPreset(SymbolCategory.crypto, wider);
      await repo.saveBook(book);

      final reloaded = await repo.loadBook();
      expect(reloaded.forCategory(SymbolCategory.crypto), wider);
    });

    test('a corrupt saved value falls back to seeded defaults rather than crashing', () async {
      SharedPreferences.setMockInitialValues({'grid_preset_book_v1': 'not json'});
      final repo = GridPresetRepository();
      final book = await repo.loadBook();
      expect(book.forCategory(SymbolCategory.crypto), ScalpGridPresetConfig.cryptoDefault);
    });
  });
}
