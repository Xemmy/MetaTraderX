import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'bridge_settings.dart';
import 'settings_repository.dart';

final settingsRepositoryProvider = Provider<SettingsRepository>((ref) => SettingsRepository());

/// Resolves to null when the user hasn't saved bridge settings yet --
/// distinct from "still loading" (see the `.when` branches wherever this is
/// consumed). `ref.invalidate(settingsProvider)` after a save reloads it.
final settingsProvider = FutureProvider<BridgeSettings?>((ref) async {
  final repository = ref.watch(settingsRepositoryProvider);
  final hasConfig = await repository.hasPersistedConfig();
  if (!hasConfig) return null;
  return repository.load();
});
