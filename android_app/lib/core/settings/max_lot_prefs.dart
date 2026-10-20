import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// "Max ladder orders": the most orders one Max Lot ladder may place.
///
/// Many brokers cap pending orders per account (often 100-200), and an order
/// refused mid-ladder leaves the risk below what the preview promised, so the
/// sizer never builds more than this. The broker's own cap
/// (ACCOUNT_LIMIT_ORDERS) still applies on top when the EA reports it.
///
/// Device-local UI preference in SharedPreferences, same storage reasoning
/// as the feature flags. Its own repository because the flag catalog only
/// holds booleans.
class MaxLotPrefsRepository {
  static const _maxOrdersKey = 'max_lot_max_orders';

  static const int defaultMaxOrders = 100;

  /// 500 mirrors the EA's magic-number width and the wire schema's bound.
  static const int maxAllowed = 500;

  static int clamp(int value) => value.clamp(1, maxAllowed);

  Future<int> loadMaxOrders() async {
    final prefs = await SharedPreferences.getInstance();
    return clamp(prefs.getInt(_maxOrdersKey) ?? defaultMaxOrders);
  }

  Future<void> saveMaxOrders(int value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_maxOrdersKey, clamp(value));
  }

  /// Price units, not pips. A new key: the old 'max_lot_sl_distance_pips'
  /// held pips, which would read as a far larger price distance.
  static const _slDistanceKey = 'max_lot_sl_distance';

  /// 0 keeps the sizer's own minimum (broker stop distance, never under a pip).
  static const double defaultSlDistance = 0;

  static const double maxSlDistance = 100000;

  static double clampSlDistance(double value) =>
      value.isNaN ? defaultSlDistance : value.clamp(0, maxSlDistance).toDouble();

  Future<double> loadSlDistance() async {
    final prefs = await SharedPreferences.getInstance();
    return clampSlDistance(prefs.getDouble(_slDistanceKey) ?? defaultSlDistance);
  }

  Future<void> saveSlDistance(double value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_slDistanceKey, clampSlDistance(value));
  }
}

final maxLotPrefsRepositoryProvider = Provider<MaxLotPrefsRepository>((ref) => MaxLotPrefsRepository());

final maxLotMaxOrdersProvider = StateNotifierProvider<MaxLotMaxOrdersNotifier, int>((ref) {
  return MaxLotMaxOrdersNotifier(ref.watch(maxLotPrefsRepositoryProvider));
});

class MaxLotMaxOrdersNotifier extends StateNotifier<int> {
  MaxLotMaxOrdersNotifier(this._repository) : super(MaxLotPrefsRepository.defaultMaxOrders) {
    _load();
  }

  final MaxLotPrefsRepository _repository;

  Future<void> _load() async {
    final loaded = await _repository.loadMaxOrders();
    if (mounted) state = loaded;
  }

  void set(int value) {
    state = MaxLotPrefsRepository.clamp(value);
    unawaited(_repository.saveMaxOrders(state));
  }
}

/// "Last order to SL distance" in price units: how far the deepest ladder order
/// stays from the stop loss. A floor on the sizer's own minimum gap.
final maxLotSlDistanceProvider = StateNotifierProvider<MaxLotSlDistanceNotifier, double>((ref) {
  return MaxLotSlDistanceNotifier(ref.watch(maxLotPrefsRepositoryProvider));
});

class MaxLotSlDistanceNotifier extends StateNotifier<double> {
  MaxLotSlDistanceNotifier(this._repository) : super(MaxLotPrefsRepository.defaultSlDistance) {
    _load();
  }

  final MaxLotPrefsRepository _repository;

  Future<void> _load() async {
    final loaded = await _repository.loadSlDistance();
    if (mounted) state = loaded;
  }

  void set(double value) {
    state = MaxLotPrefsRepository.clampSlDistance(value);
    unawaited(_repository.saveSlDistance(state));
  }
}
