import 'package:flutter/material.dart';

import '../../../core/models/mtf_structure.dart';
import '../screens/structure_map_screen.dart';

/// Activity-tab entry point for the Structure Map screen: a one-line live
/// summary of the current reading that opens the full breakdown on tap.
///
/// Shows only what the EA has actually reported. With no reading yet it says
/// so plainly rather than rendering a skeleton of dashes -- the same
/// real-data rule the screen itself follows.
class StructureMapCard extends StatelessWidget {
  const StructureMapCard({super.key, required this.structure});

  final MtfStructureMap? structure;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final map = structure;

    return Card(
      child: ListTile(
        title: Text(
          map == null || map.symbol.isEmpty ? 'Structure Map' : '${map.symbol} · Structure Map',
          style: theme.textTheme.bodyLarge,
        ),
        subtitle: Text(
          map == null
              ? 'Waiting for the first reading from the EA'
              : '${map.macroTf} ${map.macroBias.label} · '
                  '${map.swingTf} ${map.swingBias.label} · '
                  '${map.entryTf} ${map.entryBias.label}'
                  '${map.isStale ? ' · stale' : ''}',
          style: theme.textTheme.bodySmall,
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const StructureMapScreen()),
        ),
      ),
    );
  }
}
