import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../dashboard/providers/dashboard_providers.dart';
import '../../main/state/selected_tab_provider.dart';

/// Re-subscribes [watchedSymbol]'s live price each time the Execution tab
/// comes back on screen. Call from `build` of a ticket or strategy form that
/// watches a symbol.
///
/// The Execution tab stays alive while another tab is shown (see
/// `ExecutionTab.wantKeepAlive`), but `DashboardNotifier`'s watch list is a
/// plain set: a second screen watching the same symbol -- a Scale-in or
/// Modify-grid sheet on Positions -- removes it for everyone when it closes.
/// Without this the ticket would come back to a price that had quietly
/// stopped. `watchSymbol` is idempotent, so this costs one SUBSCRIBE_SYMBOLS
/// per return and nothing while the tab stays put.
void rewatchOnExecutionReturn(WidgetRef ref, ValueGetter<String?> watchedSymbol) {
  ref.listen<int>(selectedTabProvider, (previous, next) {
    if (next != kExecutionTabIndex || previous == kExecutionTabIndex) return;
    final symbol = watchedSymbol();
    if (symbol != null && symbol.trim().isNotEmpty) ref.read(dashboardProvider.notifier).watchSymbol(symbol);
  });
}
