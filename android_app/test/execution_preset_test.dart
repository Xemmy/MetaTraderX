import 'package:android_app/core/models/execution_preset.dart';
import 'package:flutter_test/flutter_test.dart';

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

  group('ExecutionPreset', () {
    test('defaults to a 10-pip stop loss (Dynamic SL/TP default)', () {
      const preset = ExecutionPreset();
      expect(preset.stopLossPips, 10.0);
      expect(preset.strategy, ExecutionStrategy.scalper);
    });

    test('round-trips through JSON', () {
      const original = ExecutionPreset(strategy: ExecutionStrategy.position, lots: 0.25, stopLossPips: 15, takeProfitPips: 30);
      final restored = ExecutionPreset.fromJson(original.toJson());
      expect(restored.strategy, original.strategy);
      expect(restored.lots, original.lots);
      expect(restored.stopLossPips, original.stopLossPips);
      expect(restored.takeProfitPips, original.takeProfitPips);
    });

    test('fromJson falls back to defaults for missing fields', () {
      final preset = ExecutionPreset.fromJson(const {});
      expect(preset.strategy, ExecutionStrategy.scalper);
      expect(preset.lots, 0.10);
      expect(preset.stopLossPips, ExecutionPreset.defaultStopLossPips);
      expect(preset.takeProfitPips, 20.0);
    });

    test('copyWith overrides only the given fields', () {
      const original = ExecutionPreset();
      final updated = original.copyWith(lots: 0.5);
      expect(updated.lots, 0.5);
      expect(updated.stopLossPips, original.stopLossPips);
      expect(updated.strategy, original.strategy);
    });
  });
}
