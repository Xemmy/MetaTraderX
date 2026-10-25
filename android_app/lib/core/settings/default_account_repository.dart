import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The account the app selects on launch and on every reconnect.
///
/// Stored as the same `accountId` key the bridge tags every broadcast with
/// (see `DashboardState.accounts`). Device-local UI preference in
/// SharedPreferences, same storage reasoning as the feature flags: it names
/// an account, it does not authorise anything.
class DefaultAccountRepository {
  static const _key = 'default_account_id';

  Future<String?> load() async {
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getString(_key);
    return (value == null || value.isEmpty) ? null : value;
  }

  Future<void> save(String? accountId) async {
    final prefs = await SharedPreferences.getInstance();
    if (accountId == null || accountId.isEmpty) {
      await prefs.remove(_key);
    } else {
      await prefs.setString(_key, accountId);
    }
  }
}

final defaultAccountRepositoryProvider = Provider<DefaultAccountRepository>((ref) => DefaultAccountRepository());

/// Reactive default account id; null means "no default" (the first account
/// seen is selected, as before). Loaded asynchronously, so it is null for a
/// moment at launch -- the dashboard re-applies it when the load lands.
final defaultAccountProvider = StateNotifierProvider<DefaultAccountNotifier, String?>((ref) {
  return DefaultAccountNotifier(ref.watch(defaultAccountRepositoryProvider));
});

class DefaultAccountNotifier extends StateNotifier<String?> {
  DefaultAccountNotifier(this._repository) : super(null) {
    _load();
  }

  final DefaultAccountRepository _repository;

  Future<void> _load() async {
    final loaded = await _repository.load();
    if (mounted) state = loaded;
  }

  /// Makes [accountId] the default, or clears it when it already is.
  void toggle(String accountId) => set(state == accountId ? null : accountId);

  void set(String? accountId) {
    state = accountId;
    unawaited(_repository.save(accountId));
  }
}
