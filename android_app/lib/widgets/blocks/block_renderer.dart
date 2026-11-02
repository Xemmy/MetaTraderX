import 'package:flutter/material.dart';

import '../../core/layout/block_layout.dart';
import '../../core/theme/app_spacing.dart';
import '../entrance.dart';

/// What one block renders for a given size.
///
/// A [box] block is an ordinary widget. A [slivers] block is for content
/// that can run to hundreds of rows (hand-opened positions) and must build
/// lazily -- it is placed straight into the screen's CustomScrollView.
/// A small [box] may carry a [detail]: a full-width body shown under the row
/// the tile shares, for tiles that expand (Emergency, Basket).
class BlockContent {
  const BlockContent.box(Widget this.box, {this.detail}) : slivers = null;

  const BlockContent.slivers(List<Widget> this.slivers) : box = null, detail = null;

  final Widget? box;
  final List<Widget>? slivers;
  final Widget? detail;
}

/// Builds a block at [size], or returns null when the block has nothing to
/// show right now (no data, disabled by a Settings flag) -- it then takes no
/// space and never leaves a half-width hole next to a small tile.
typedef BlockBuilder = BlockContent? Function(BuildContext context, BlockSize size);

/// Lays a screen's visible blocks out as slivers, in layout order.
///
/// - Consecutive box blocks share one SliverList, spaced by [gap].
/// - Two ADJACENT small blocks pair into one row; a small block with no
///   small neighbour takes the full width (a lone half-width tile reads as a
///   layout bug).
/// - A sliver block ends the current box run and is inserted as-is.
List<Widget> buildBlockSlivers({
  required BuildContext context,
  required BlockLayout layout,
  required Map<String, BlockBuilder> builders,
  EdgeInsets padding = AppSpacing.pagePadding,
  double gap = AppSpacing.md,
}) {
  final items = <(BlockLayoutEntry, BlockContent)>[];
  for (final entry in layout.visibleEntries) {
    final content = builders[entry.id]?.call(context, entry.size);
    if (content != null) items.add((entry, content));
  }

  final slivers = <Widget>[];
  var run = <Widget>[];
  var revealed = 0;
  // Which screen this is, for the once-per-launch entrance: the set of block
  // ids differs between screens and survives reordering.
  final screen = Object.hashAllUnordered(layout.entries.map((e) => e.id));

  void flush({required bool last}) {
    if (run.isEmpty) return;
    final children = <Widget>[];
    for (var i = 0; i < run.length; i++) {
      if (i > 0) children.add(SizedBox(height: gap));
      // A no-op unless the design has an entrance (Chronograph): then each
      // block rises into place once per launch, staggered top to bottom.
      final position = revealed++;
      children.add(EntranceReveal(registryKey: 'block:$screen:${run[i].key ?? position}', index: position, child: run[i]));
    }
    slivers.add(
      SliverPadding(
        padding: EdgeInsets.fromLTRB(
          padding.left,
          slivers.isEmpty ? padding.top : gap,
          padding.right,
          last ? padding.bottom : 0,
        ),
        sliver: SliverList(delegate: SliverChildListDelegate(children)),
      ),
    );
    run = <Widget>[];
  }

  for (var i = 0; i < items.length; i++) {
    final (entry, content) = items[i];
    final sliverContent = content.slivers;
    if (sliverContent != null) {
      flush(last: false);
      slivers.addAll(sliverContent);
      continue;
    }
    final isSmall = entry.size == BlockSize.small;
    final next = i + 1 < items.length ? items[i + 1] : null;
    final pairable = isSmall && next != null && next.$1.size == BlockSize.small && next.$2.box != null;
    if (pairable) {
      run.add(
        KeyedSubtree(
          key: ValueKey('block-row-${entry.id}-${next.$1.id}'),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: KeyedSubtree(key: ValueKey('block-${entry.id}'), child: content.box!),
              ),
              SizedBox(width: gap),
              Expanded(
                child: KeyedSubtree(key: ValueKey('block-${next.$1.id}'), child: next.$2.box!),
              ),
            ],
          ),
        ),
      );
      if (content.detail != null) run.add(content.detail!);
      if (next.$2.detail != null) run.add(next.$2.detail!);
      i++;
      continue;
    }
    run.add(KeyedSubtree(key: ValueKey('block-${entry.id}'), child: content.box!));
    if (content.detail != null) run.add(content.detail!);
  }
  flush(last: true);
  if (slivers.isNotEmpty && slivers.last is! SliverPadding) {
    slivers.add(SliverPadding(padding: EdgeInsets.only(bottom: padding.bottom)));
  }
  return slivers;
}
