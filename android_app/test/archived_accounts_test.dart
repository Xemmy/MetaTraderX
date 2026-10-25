import 'package:android_app/core/settings/archived_accounts_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('repository round-trips a set of logins and clears when empty', () async {
    final repo = ArchivedAccountsRepository();
    expect(await repo.load(), isEmpty);
    await repo.save({'222', '111'});
    expect(await repo.load(), {'111', '222'});
    await repo.save({});
    expect(await repo.load(), isEmpty);
  });

  test('notifier loads the saved set, archives and unarchives, and persists', () async {
    SharedPreferences.setMockInitialValues({
      'archived_account_logins': ['111'],
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(archivedAccountsProvider);
    await Future<void>.delayed(Duration.zero);
    expect(container.read(archivedAccountsProvider), {'111'});

    container.read(archivedAccountsProvider.notifier).archive(['222']);
    expect(container.read(archivedAccountsProvider), {'111', '222'});
    await Future<void>.delayed(Duration.zero);
    expect(await ArchivedAccountsRepository().load(), {'111', '222'});

    container.read(archivedAccountsProvider.notifier).unarchive('111');
    expect(container.read(archivedAccountsProvider), {'222'});
  });

  test('a slow initial load does not overwrite a change made meanwhile', () async {
    SharedPreferences.setMockInitialValues({
      'archived_account_logins': ['111'],
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(archivedAccountsProvider.notifier).archive(['333']);
    await Future<void>.delayed(Duration.zero);
    expect(container.read(archivedAccountsProvider), {'333'});
  });
}
