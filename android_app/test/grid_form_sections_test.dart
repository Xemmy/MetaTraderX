import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// FormState.validate() only visits mounted fields. The Grid form's
/// collapsible sections (lot split, TP ladder, advanced) must keep their
/// children mounted while collapsed, or Deploy sends values whose validators
/// never ran.
void main() {
  test('every ExpansionTile in the Grid form keeps collapsed children mounted', () {
    final src = File('lib/features/dashboard/widgets/strategy_x_grid_form.dart').readAsStringSync();
    final section = src.substring(src.indexOf('class _ExpandableSection'));
    final tile = section.substring(section.indexOf('ExpansionTile('), section.indexOf('title:'));
    expect(tile.contains('maintainState: true'), isTrue);
  });
}
