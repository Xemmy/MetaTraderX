import 'package:flutter/material.dart';

import 'app_card.dart';

/// A titled [AppCard]: section heading (`titleMedium`, optionally with a
/// trailing `titleInfo` such as a feature-explainer icon) above arbitrary
/// [child] content.
///
/// Extracted from the identical private `_SectionCard` that `dashboard_tab.dart`
/// used to define -- `widget_test.dart` finds sections by these title
/// strings, so the title's text and `titleMedium` role must not change.
class AppSectionCard extends StatelessWidget {
  const AppSectionCard({super.key, required this.title, required this.child, this.titleInfo});

  final String title;
  final Widget child;
  final Widget? titleInfo;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(title, style: Theme.of(context).textTheme.titleMedium),
              if (titleInfo != null) titleInfo!,
            ],
          ),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }
}
