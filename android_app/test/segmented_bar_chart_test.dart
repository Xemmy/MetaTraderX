import 'package:android_app/core/theme/app_theme.dart';
import 'package:android_app/widgets/charts/segmented_bar_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The legend used to leave the synthesised "Other" bucket with a label and
/// no figure beside it: callers resolved their trailing value by matching on
/// `label`, and "Other" matches no input segment. The one entry aggregating
/// the most symbols was the only one with no number.
void main() {
  Future<void> pump(WidgetTester tester, Widget child) {
    return tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: SizedBox(width: 400, child: child)),
      ),
    );
  }

  testWidgets('the folded Other bucket states a value, not a blank', (tester) async {
    // Chosen so the folded total (E + F) collides with no individual
    // segment's figure -- otherwise the assertion below could pass on the
    // wrong widget.
    final lots = {'A': 5.0, 'B': 4.0, 'C': 3.0, 'D': 2.0, 'E': 1.5, 'F': 1.25};

    await pump(
      tester,
      SegmentedBarChart(
        segments: [for (final e in lots.entries) (label: e.key, value: e.value)],
        trailingOf: (segment) {
          final total = lots.entries
              .where((e) => segment.sources.contains(e.key))
              .fold<double>(0, (sum, e) => sum + e.value);
          return '${total.toStringAsFixed(2)} lots';
        },
      ),
    );

    expect(find.text('Other'), findsOneWidget);
    // E + F, the two smallest, folded together.
    expect(find.text('2.75 lots'), findsOneWidget);
    // And the named segments still report their own figure.
    expect(find.text('5.00 lots'), findsOneWidget);
  });

  testWidgets('an unfolded legend reports each segment on its own', (tester) async {
    final lots = {'A': 5.0, 'B': 4.0};

    await pump(
      tester,
      SegmentedBarChart(
        segments: [for (final e in lots.entries) (label: e.key, value: e.value)],
        trailingOf: (segment) {
          final total = lots.entries
              .where((e) => segment.sources.contains(e.key))
              .fold<double>(0, (sum, e) => sum + e.value);
          return '${total.toStringAsFixed(2)} lots';
        },
      ),
    );

    expect(find.text('Other'), findsNothing);
    expect(find.text('5.00 lots'), findsOneWidget);
    expect(find.text('4.00 lots'), findsOneWidget);
  });
}
