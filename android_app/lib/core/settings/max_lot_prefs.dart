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
