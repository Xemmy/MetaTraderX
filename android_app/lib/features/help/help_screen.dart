import 'package:flutter/material.dart';

import '../../core/help/help_catalog.dart';

/// Searchable glossary of the app's terms (core/help/help_catalog.dart).
class HelpScreen extends StatefulWidget {
  const HelpScreen({super.key, this.initialQuery = ''});

  /// Pre-fills the search box, e.g. when opened from an info icon.
  final String initialQuery;

  @override
  State<HelpScreen> createState() => _HelpScreenState();
}

class _HelpScreenState extends State<HelpScreen> {
  late String _query = widget.initialQuery;
  late final TextEditingController _searchController = TextEditingController(text: widget.initialQuery);

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final entries = searchHelp(_query);
    final textTheme = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Help & glossary')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _searchController,
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search), labelText: 'Search terms'),
            onChanged: (value) => setState(() => _query = value),
          ),
          const SizedBox(height: 12),
          if (entries.isEmpty) Text('Nothing matches "$_query".', style: textTheme.bodyMedium),
          for (final entry in entries)
            Card(
              child: ExpansionTile(
                title: Text(entry.term),
                childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(entry.summary, style: textTheme.bodyMedium),
                  if (entry.example != null) ...[
                    const SizedBox(height: 8),
                    Text('Example: ${entry.example}', style: textTheme.bodySmall),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}
