import 'package:flutter/material.dart';

import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';

/// Opens a bottom sheet holding [child], so an Automation row's settings can
/// be edited without leaving the Dashboard.
///
/// [child] is one of the existing Settings > Risk & automation sections, unchanged:
/// the same draft, confirm and echo-wait rules apply here as there, so nothing
/// about how a write is validated or acknowledged is duplicated.
Future<void> showAutomationEditSheet(
  BuildContext context, {
  required String title,
  required Widget child,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (sheetContext) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      builder: (_, controller) => ListView(
        key: const Key('automationEditSheet'),
        controller: controller,
        padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 0, AppSpacing.lg, AppSpacing.xl),
        children: [
          Text(title, style: sheetContext.text.titleMedium),
          AppSpacing.gapMd,
          child,
        ],
      ),
    ),
  );
}
