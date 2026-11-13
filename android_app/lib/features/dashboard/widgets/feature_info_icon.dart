import 'package:flutter/material.dart';

import '../../../core/help/help_catalog.dart';
import '../../../core/theme/theme_context.dart';
import '../../help/help_screen.dart';

/// Small info-icon affordance placed next to a complex feature's label.
/// Tapping it opens a bottom sheet with a plain-language explanation and,
/// where the feature involves a formula, a worked numeric [example] --
/// e.g. what "Basket Target" or "Basket Equity Trail" actually does and
/// when it fires, without cluttering the main UI with that explanation.
class FeatureInfoIcon extends StatelessWidget {
  const FeatureInfoIcon({super.key, required this.title, required this.explanation, this.example, this.helpId});

  final String title;
  final String explanation;
  final String? example;

  /// Id of a matching entry in the Help glossary (core/help/help_catalog.dart).
  /// When set, the sheet offers a "More in Help" link to it.
  final String? helpId;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: const Icon(Icons.info_outline, size: 18),
      tooltip: 'About $title',
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(),
      onPressed: () => _showExplanation(context),
    );
  }

  void _showExplanation(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final helpEntry = helpId == null ? null : helpEntryById(helpId!);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: isDark ? context.tokens.surfaceRaised : null,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Container(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(sheetContext).size.height * 0.8),
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: theme.textTheme.titleLarge),
              const SizedBox(height: 12),
              Expanded(
                child: SingleChildScrollView(
                  physics: const BouncingScrollPhysics(),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(explanation, style: theme.textTheme.bodyMedium),
                      if (example != null) ...[
                        const SizedBox(height: 16),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Example', style: theme.textTheme.labelLarge),
                              const SizedBox(height: 6),
                              Text(example!, style: theme.textTheme.bodyMedium?.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (helpEntry != null)
                    TextButton(
                      onPressed: () {
                        Navigator.of(sheetContext).pop();
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(builder: (_) => HelpScreen(initialQuery: helpEntry.term)),
                        );
                      },
                      child: const Text('More in Help'),
                    ),
                  TextButton(
                    onPressed: () => Navigator.of(sheetContext).pop(),
                    child: const Text('Got it'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
