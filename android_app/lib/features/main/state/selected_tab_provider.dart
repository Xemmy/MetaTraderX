import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Index of the bottom-nav tab currently shown by [MainScreen].
///
/// [MainScreen] owns the real navigation state (its `_index` and
/// `PageController`), both private to its State. This provider exists so a
/// *descendant* can request a tab change -- specifically the Settings tab's
/// "Also configured elsewhere" tiles, which need to send the user to the
/// Dashboard, Positions, Execution or Activity tab where those controls
/// actually live.
///
/// MainScreen keeps the two in sync in both directions: it listens here and
/// drives the PageController, and its `onPageChanged` writes back so a swipe
/// or a bottom-nav tap leaves this value correct too. Both directions
/// compare before writing, so the round trip settles instead of looping.
///
/// Tab order matches `_tabs` / `_titles` in main_screen.dart. The named
/// constants exist so a caller never writes a bare `2` that silently means
/// the wrong screen if a tab is ever inserted.
final selectedTabProvider = StateProvider<int>((ref) => kDashboardTabIndex);

/// Tab *indices*, which are deliberately not the same as the bar's visual
/// order. Execution is index 1 but renders in the centre slot, elevated as
/// the docked FAB -- it is the only destination in the nav that can open a
/// position, and lifting it out of the bar says so.
///
/// The values are unchanged from when Execution was simply the second bar
/// item. Keeping them fixed is what let the shell be rebuilt without
/// renumbering a single consumer.
const int kDashboardTabIndex = 0;
const int kExecutionTabIndex = 1;
const int kPositionsTabIndex = 2;

/// Labelled "Analytics" in the bar. The constant keeps the `Activity` name
/// because that is still what the tab and its feature directory are called.
const int kActivityTabIndex = 3;

/// The fifth slot: Market by default, or the Assistant when the
/// `showAssistant` flag is on. Both share this index, so a flag flip never
/// renumbers anything.
const int kMarketTabIndex = 4;

/// Alias of [kMarketTabIndex] -- the Assistant occupies the same slot.
const int kAssistantTabIndex = kMarketTabIndex;
