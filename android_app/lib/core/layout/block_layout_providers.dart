import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'block_layout.dart';

/// One customizable screen: a persistence key and its block registry.
///
/// Instances are `const` and compared by identity, which is what makes them
/// usable as a provider family key.
class BlockScreenConfig {
  const BlockScreenConfig({required this.key, required this.title, required this.specs});

  /// Persistence key fragment, e.g. `dashboard` -> `ui_layout_dashboard_v1`.
  final String key;

  /// Shown on the Customize sheet ("Customize Dashboard").
  final String title;

  /// Every block the screen can show, in default order.
  final List<BlockSpec> specs;

  BlockSpec? specFor(String id) {
    for (final s in specs) {
      if (s.id == id) return s;
    }
    return null;
  }
}

/// Persists one screen's [BlockLayout] in SharedPreferences -- a device-local
/// UI preference, same stance as the theme.
class BlockLayoutRepository {
  String _keyFor(BlockScreenConfig screen) => 'ui_layout_${screen.key}_v1';

  Future<BlockLayout?> load(BlockScreenConfig screen) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyFor(screen));
    if (raw == null) return null;
    try {
      return BlockLayout.fromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  Future<void> save(BlockScreenConfig screen, BlockLayout layout) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyFor(screen), jsonEncode(layout.toJson()));
  }

  Future<void> clear(BlockScreenConfig screen) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_keyFor(screen));
  }
}

final blockLayoutRepositoryProvider = Provider<BlockLayoutRepository>((ref) => BlockLayoutRepository());

/// A screen's live layout. Starts at the registry defaults (so the first
/// frame -- and every test that seeds no preferences -- renders the shipped
/// layout), loads the saved one, and applies every edit at once while
/// persisting in the background.
final blockLayoutProvider = StateNotifierProvider.family<BlockLayoutNotifier, BlockLayout, BlockScreenConfig>((
  ref,
  screen,
) {
  return BlockLayoutNotifier(screen, ref.watch(blockLayoutRepositoryProvider));
});

class BlockLayoutNotifier extends StateNotifier<BlockLayout> {
  BlockLayoutNotifier(this.screen, this._repository) : super(BlockLayout.defaults(screen.specs)) {
    _load();
  }

  final BlockScreenConfig screen;
  final BlockLayoutRepository _repository;
  bool _touched = false;

  Future<void> _load() async {
    final saved = await _repository.load(screen);
    if (!mounted || _touched || saved == null) return;
    state = BlockLayout.resolve(screen.specs, saved);
  }

  void _update(BlockLayout next) {
    _touched = true;
    state = next;
    unawaited(_repository.save(screen, next));
  }

  /// Moves a block within the VISIBLE blocks' order ([oldIndex]/[newIndex]
  /// follow ReorderableListView's convention: newIndex counts the slot
  /// before the dragged item was removed). Hidden blocks keep their places.
  void reorderVisible(int oldIndex, int newIndex) {
    final visible = state.visibleEntries;
    if (oldIndex < 0 || oldIndex >= visible.length) return;
    if (newIndex > oldIndex) newIndex -= 1;
    newIndex = newIndex.clamp(0, visible.length - 1);
    if (newIndex == oldIndex) return;
    final moved = visible.removeAt(oldIndex);
    visible.insert(newIndex, moved);
    // Re-thread the new visible order through the full list, leaving each
    // hidden entry in its slot.
    var v = 0;
    final entries = [for (final e in state.entries) e.visible ? visible[v++] : e];
    _update(BlockLayout(entries));
  }

  void setVisible(String id, bool visible) => _updateEntry(id, (e) => e.copyWith(visible: visible));

  void setSize(String id, BlockSize size) {
    final spec = screen.specFor(id);
    if (spec == null) return;
    _updateEntry(id, (e) => e.copyWith(size: spec.clampSize(size)));
  }

  void _updateEntry(String id, BlockLayoutEntry Function(BlockLayoutEntry) update) {
    _update(BlockLayout([for (final e in state.entries) e.id == id ? update(e) : e]));
  }

  void reset() {
    _touched = true;
    state = BlockLayout.defaults(screen.specs);
    unawaited(_repository.clear(screen));
  }
}
