import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The pip widths behind the Grid form's "Extend range from current price"
/// chips, editable by the trader and kept across restarts.
///
/// Device-local UI preference in SharedPreferences, same storage reasoning as
/// the other settings repositories: it only picks which widths the chips
/// offer, it authorises nothing.
class RangeExtendPresetsRepository {
  static const _key = 'grid_range_extend_presets';

  static const List<double> defaults = [50, 100, 200, 500];
  static const double minPips = 1;
  static const double maxPips = 100000;
  static const int maxCount = 8;

  /// Parses, bounds, de-duplicates and sorts [values]. Falls back to
  /// [defaults] when nothing usable is left, so the chip row never vanishes.
  static List<double> sanitize(Iterable<double> values) {
    final cleaned = <double>{
      for (final v in values)
        if (v.isFinite && v >= minPips) v.clamp(minPips, maxPips).toDouble(),
    }.toList()
      ..sort();
    if (cleaned.isEmpty) return defaults;
    return cleaned.length > maxCount ? cleaned.sublist(0, maxCount) : cleaned;
  }

  Future<List<double>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_key);
    if (raw == null) return defaults;
    return sanitize([for (final s in raw) double.tryParse(s) ?? double.nan]);
  }

  Future<void> save(List<double> values) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_key, [for (final v in sanitize(values)) v.toString()]);
  }
}

final rangeExtendPresetsRepositoryProvider = Provider<RangeExtendPresetsRepository>(
  (ref) => RangeExtendPresetsRepository(),
);

/// Current chip widths in pips; the defaults until the saved list loads.
final rangeExtendPresetsProvider = StateNotifierProvider<RangeExtendPresetsNotifier, List<double>>((ref) {
  return RangeExtendPresetsNotifier(ref.watch(rangeExtendPresetsRepositoryProvider));
});

class RangeExtendPresetsNotifier extends StateNotifier<List<double>> {
  RangeExtendPresetsNotifier(this._repository) : super(RangeExtendPresetsRepository.defaults) {
    _load();
  }

  final RangeExtendPresetsRepository _repository;

  /// Set once the user changes anything, so a slow first load cannot overwrite that change.
  bool _touched = false;

  Future<void> _load() async {
    final loaded = await _repository.load();
    if (mounted && !_touched) state = loaded;
  }

  void set(List<double> values) {
    _touched = true;
    state = RangeExtendPresetsRepository.sanitize(values);
    unawaited(_repository.save(state));
  }

  void reset() => set(RangeExtendPresetsRepository.defaults);
}
