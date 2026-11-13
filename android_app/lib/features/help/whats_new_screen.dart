import 'package:flutter/material.dart';

import '../../core/app_version.dart';
import '../../core/help/whats_new.dart';

/// Recent changes, newest first. Reached from Settings.
class WhatsNewScreen extends StatelessWidget {
  const WhatsNewScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text("What's new")),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('You have version $kAppVersion.', style: textTheme.bodyMedium),
          const SizedBox(height: 12),
          for (final entry in kWhatsNew)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Version ${entry.version}', style: textTheme.titleSmall),
                    const SizedBox(height: 6),
                    for (final item in entry.items)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(item, style: textTheme.bodyMedium),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
