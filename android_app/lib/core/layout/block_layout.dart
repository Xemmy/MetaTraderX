import 'package:flutter/widgets.dart';

/// How much room a block takes on screen.
///
/// Phone-first: [small] is a half-width tile (two adjacent small blocks share
/// a row), [medium] is full width with the essentials, [large] is full width
/// with everything the block can show.
enum BlockSize {
  small('S', 'Half-width tile'),
  medium('M', 'Full width, compact'),
  large('L', 'Full width, detailed');

  const BlockSize(this.shortLabel, this.description);

  final String shortLabel;
  final String description;

  static BlockSize? fromId(Object? id) {
    for (final s in BlockSize.values) {
      if (s.name == id) return s;
    }
    return null;
  }
}

/// A block a screen can show: what it is called, which sizes it supports,
/// and where it sits (and whether it shows) out of the box.
@immutable
class BlockSpec {
  const BlockSpec({
    required this.id,
    required this.title,
    required this.description,
    required this.icon,
    this.sizes = const [BlockSize.medium],
    BlockSize? defaultSize,
    this.defaultVisible = true,
  }) : _defaultSize = defaultSize;

  /// Stable id -- persisted, so never renamed once shipped.
  final String id;
  final String title;
  final String description;
  final IconData icon;

  /// Supported sizes, smallest first. Never empty.
  final List<BlockSize> sizes;
  final BlockSize? _defaultSize;
  final bool defaultVisible;

  BlockSize get defaultSize => _defaultSize ?? sizes.first;

  /// [size] if this block supports it, else the nearest size it does.
  BlockSize clampSize(BlockSize size) {
    if (sizes.contains(size)) return size;
    for (final s in sizes) {
      if (s.index >= size.index) return s;
    }
    return sizes.last;
  }
}

/// One block's place in a screen's layout.
@immutable
class BlockLayoutEntry {
  const BlockLayoutEntry({required this.id, required this.visible, required this.size});

  final String id;
  final bool visible;
  final BlockSize size;

  BlockLayoutEntry copyWith({bool? visible, BlockSize? size}) =>
      BlockLayoutEntry(id: id, visible: visible ?? this.visible, size: size ?? this.size);

  @override
  bool operator ==(Object other) =>
      other is BlockLayoutEntry && other.id == id && other.visible == visible && other.size == size;

  @override
  int get hashCode => Object.hash(id, visible, size);
}

/// A screen's blocks, in display order, each shown or hidden and sized.
@immutable
class BlockLayout {
  const BlockLayout(this.entries);

  /// Persisted-format version. Bump only for a change old data can't be read
  /// through; [resolve] already tolerates added and removed blocks.
  static const version = 1;

  final List<BlockLayoutEntry> entries;

  /// The out-of-the-box layout: registry order, registry defaults.
  factory BlockLayout.defaults(List<BlockSpec> specs) =>
      BlockLayout([for (final s in specs) BlockLayoutEntry(id: s.id, visible: s.defaultVisible, size: s.defaultSize)]);

  List<BlockLayoutEntry> get visibleEntries => entries.where((e) => e.visible).toList();

  BlockLayoutEntry? entryFor(String id) {
    for (final e in entries) {
      if (e.id == id) return e;
    }
    return null;
  }

  /// Reconciles a saved layout with the current registry, so an app update
  /// can add or retire blocks without losing the trader's arrangement:
  ///
  /// - an id no longer in the registry is dropped;
  /// - a registry block missing from the saved layout is inserted right
  ///   after its registry predecessor (not dumped at the end), with its
  ///   registry defaults;
  /// - a saved size the block no longer supports snaps to the nearest one.
  static BlockLayout resolve(List<BlockSpec> specs, BlockLayout? saved) {
    if (saved == null) return BlockLayout.defaults(specs);
    final specById = {for (final s in specs) s.id: s};
    final result = <BlockLayoutEntry>[
      for (final e in saved.entries)
        if (specById.containsKey(e.id)) e.copyWith(size: specById[e.id]!.clampSize(e.size)),
    ];
    final present = {for (final e in result) e.id};
    for (var i = 0; i < specs.length; i++) {
      final spec = specs[i];
      if (present.contains(spec.id)) continue;
      final entry = BlockLayoutEntry(id: spec.id, visible: spec.defaultVisible, size: spec.defaultSize);
      var insertAt = 0;
      for (var p = i - 1; p >= 0; p--) {
        final idx = result.indexWhere((e) => e.id == specs[p].id);
        if (idx >= 0) {
          insertAt = idx + 1;
          break;
        }
      }
      result.insert(insertAt, entry);
      present.add(spec.id);
    }
    return BlockLayout(result);
  }

  Map<String, Object?> toJson() => {
    'v': version,
    'blocks': [
      for (final e in entries) {'id': e.id, 'visible': e.visible, 'size': e.size.name},
    ],
  };

  /// Null for anything unreadable -- callers fall back to the defaults.
  static BlockLayout? fromJson(Object? json) {
    if (json is! Map) return null;
    final raw = json['blocks'];
    if (raw is! List) return null;
    final entries = <BlockLayoutEntry>[];
    final seen = <String>{};
    for (final item in raw) {
      if (item is! Map) continue;
      final id = item['id'];
      if (id is! String || id.isEmpty || !seen.add(id)) continue;
      entries.add(
        BlockLayoutEntry(
          id: id,
          visible: item['visible'] != false,
          size: BlockSize.fromId(item['size']) ?? BlockSize.medium,
        ),
      );
    }
    return BlockLayout(entries);
  }

  @override
  bool operator ==(Object other) {
    if (other is! BlockLayout || other.entries.length != entries.length) return false;
    for (var i = 0; i < entries.length; i++) {
      if (other.entries[i] != entries[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(entries);
}
