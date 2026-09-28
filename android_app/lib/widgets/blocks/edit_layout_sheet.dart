import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/layout/block_layout.dart';
import '../../core/layout/block_layout_providers.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/theme_context.dart';

/// Opens the Customize sheet for one screen: drag blocks into order, hide
/// them, resize them, or add hidden ones back.
///
/// [unavailable] names blocks a Settings switch currently turns off, with
/// the reason -- they can still be arranged, but the sheet says why they
/// won't show.
Future<void> showEditLayoutSheet(
  BuildContext context,
  BlockScreenConfig screen, {
  Map<String, String> unavailable = const {},
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.8,
      maxChildSize: 0.95,
      builder: (_, controller) => _EditLayoutBody(screen: screen, unavailable: unavailable, controller: controller),
    ),
  );
}

class _EditLayoutBody extends ConsumerWidget {
  const _EditLayoutBody({required this.screen, required this.unavailable, required this.controller});

  final BlockScreenConfig screen;
  final Map<String, String> unavailable;
  final ScrollController controller;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final layout = ref.watch(blockLayoutProvider(screen));
    final notifier = ref.read(blockLayoutProvider(screen).notifier);
    final visible = layout.visibleEntries;
    final hidden = layout.entries.where((e) => !e.visible).toList();
    final tokens = context.tokens;

    return CustomScrollView(
      controller: controller,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 0, AppSpacing.lg, AppSpacing.sm),
          sliver: SliverToBoxAdapter(
            child: Row(
              children: [
                Expanded(child: Text('Customize ${screen.title}', style: context.text.titleLarge)),
                TextButton.icon(
                  key: const ValueKey('layout-reset'),
                  onPressed: notifier.reset,
                  icon: const Icon(Icons.restart_alt),
                  label: const Text('Reset'),
                ),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          sliver: SliverToBoxAdapter(
            child: Text(
              'Drag to reorder. S is a half-width tile -- two S blocks next to each other share a row.',
              style: context.text.bodySmall,
            ),
          ),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.md)),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          sliver: SliverReorderableList(
            itemCount: visible.length,
            onReorder: notifier.reorderVisible,
            itemBuilder: (context, index) {
              final entry = visible[index];
              final spec = screen.specFor(entry.id)!;
              return Padding(
                key: ValueKey('layout-row-${entry.id}'),
                padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                child: _BlockRow(
                  spec: spec,
                  entry: entry,
                  unavailableReason: unavailable[entry.id],
                  leading: ReorderableDragStartListener(
                    index: index,
                    child: Icon(Icons.drag_indicator, color: tokens.textSecondary),
                  ),
                  trailing: IconButton(
                    key: ValueKey('layout-hide-${entry.id}'),
                    tooltip: 'Remove from screen',
                    icon: Icon(Icons.remove_circle_outline, color: tokens.negative),
                    onPressed: () => notifier.setVisible(entry.id, false),
                  ),
                  onSize: (size) => notifier.setSize(entry.id, size),
                ),
              );
            },
          ),
        ),
        if (hidden.isNotEmpty) ...[
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.lg, AppSpacing.lg, AppSpacing.sm),
            sliver: SliverToBoxAdapter(child: Text('Add blocks', style: context.text.titleSmall)),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 0, AppSpacing.lg, AppSpacing.xl),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                for (final entry in hidden)
                  Padding(
                    padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                    child: _BlockRow(
                      spec: screen.specFor(entry.id)!,
                      entry: entry,
                      unavailableReason: unavailable[entry.id],
                      leading: Icon(screen.specFor(entry.id)!.icon, color: tokens.textSecondary),
                      trailing: IconButton(
                        key: ValueKey('layout-add-${entry.id}'),
                        tooltip: 'Add to screen',
                        icon: Icon(Icons.add_circle, color: tokens.brand),
                        onPressed: () => notifier.setVisible(entry.id, true),
                      ),
                    ),
                  ),
              ]),
            ),
          ),
        ] else
          const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.xl)),
      ],
    );
  }
}

class _BlockRow extends StatelessWidget {
  const _BlockRow({
    required this.spec,
    required this.entry,
    required this.leading,
    required this.trailing,
    this.onSize,
    this.unavailableReason,
  });

  final BlockSpec spec;
  final BlockLayoutEntry entry;
  final Widget leading;
  final Widget trailing;
  final ValueChanged<BlockSize>? onSize;
  final String? unavailableReason;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      padding: const EdgeInsets.fromLTRB(AppSpacing.sm, AppSpacing.sm, 0, AppSpacing.sm),
      decoration: BoxDecoration(
        color: tokens.surfaceRaised,
        borderRadius: context.shape.chipRadius,
        border: Border.all(color: tokens.border),
      ),
      child: Row(
        children: [
          leading,
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(spec.icon, size: 16, color: tokens.brand),
                    const SizedBox(width: AppSpacing.xs),
                    Flexible(child: Text(spec.title, style: context.text.labelLarge)),
                  ],
                ),
                Text(
                  unavailableReason ?? spec.description,
                  style: context.text.bodySmall?.copyWith(color: unavailableReason != null ? tokens.negative : null),
                ),
                if (onSize != null && spec.sizes.length > 1) ...[
                  const SizedBox(height: AppSpacing.xs),
                  SegmentedButton<BlockSize>(
                    key: ValueKey('layout-size-${spec.id}'),
                    style: const ButtonStyle(visualDensity: VisualDensity.compact),
                    showSelectedIcon: false,
                    segments: [
                      for (final s in spec.sizes)
                        ButtonSegment(value: s, label: Text(s.shortLabel), tooltip: s.description),
                    ],
                    selected: {entry.size},
                    onSelectionChanged: (sel) => onSize!(sel.first),
                  ),
                ],
              ],
            ),
          ),
          trailing,
        ],
      ),
    );
  }
}
