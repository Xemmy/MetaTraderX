import 'package:flutter/material.dart';

/// A label/value row inside an editor bottom sheet (e.g. "Average entry",
/// "Floating P/L", "Risk after").
class EditSheetRow extends StatelessWidget {
  const EditSheetRow({super.key, required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.outline)),
          Text(value, style: theme.textTheme.bodyMedium),
        ],
      ),
    );
  }
}

/// The editor sheets' outer padding: 20 on every side, with the bottom
/// raised by the on-screen keyboard so the focused field stays visible.
EdgeInsets editSheetPadding(BuildContext context) =>
    EdgeInsets.only(left: 20, right: 20, top: 20, bottom: 20 + MediaQuery.of(context).viewInsets.bottom);
