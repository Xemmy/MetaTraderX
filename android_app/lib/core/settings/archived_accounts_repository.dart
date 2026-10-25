import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Accounts the trader has tucked away into the "Archived" folder.
///
/// Stored as MT5 *logins* (the part of an `accountId` before any `:label`),
/// not full account ids: an archived account has to stay findable after its
/// terminal is powered off, when it no longer has an `accountId` at all and
/// only the bridge's managed-terminal list knows the login.
///
/// Device-local UI preference in SharedPreferences, same reasoning as
/// [DefaultAccountRepository]: it hides a row, it authorises nothing and
/// stops nothing -- archiving never touches the terminal.
class ArchivedAccountsRepository {
  static const _key = 'archived_account_logins';

  Future<Set<String>> load() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getStringList(_key) ?? const <String>[]).toSet();
  }

  Future<void> save(Set<String> logins) async {
    final prefs = await SharedPreferences.getInstance();
    if (logins.isEmpty) {
      await prefs.remove(_key);
    } else {
      await prefs.setStringList(_key, logins.toList()..sort());
    }
  }
}

final archivedAccountsRepositoryProvider = Provider<ArchivedAccountsRepository>((ref) => ArchivedAccountsRepository());

/// Logins currently archived. Empty for a moment at launch while the load lands.
final archivedAccountsProvider = StateNotifierProvider<ArchivedAccountsNotifier, Set<String>>((ref) {
  return ArchivedAccountsNotifier(ref.watch(archivedAccountsRepositoryProvider));
});

class ArchivedAccountsNotifier extends StateNotifier<Set<String>> {
  ArchivedAccountsNotifier(this._repository) : super(const <String>{}) {
    _load();
  }

  final ArchivedAccountsRepository _repository;

  /// Set once the user changes anything, so a slow first load cannot overwrite that change.
  bool _touched = false;

  Future<void> _load() async {
    final loaded = await _repository.load();
    if (mounted && !_touched) state = loaded;
  }

  void archive(Iterable<String> logins) => _set({...state, ...logins});

  void unarchive(String login) => _set({...state}..remove(login));

  void _set(Set<String> next) {
    _touched = true;
    state = next;
    unawaited(_repository.save(next));
  }
}
