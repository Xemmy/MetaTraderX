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

const int kDashboardTabIndex = 0;
const int kExecutionTabIndex = 1;
const int kPositionsTabIndex = 2;
const int kActivityTabIndex = 3;
const int kSettingsTabIndex = 4;
