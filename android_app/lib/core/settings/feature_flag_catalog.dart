import 'feature_flags.dart';
import 'feature_flags_providers.dart';

/// Which screen a setting actually changes.
///
/// This is the Settings tab's grouping axis: finding a setting should be
/// "where do I see the thing I want to change?", not "what did whoever added
/// it happen to call the section". The old single "Dashboard & Execution"
/// heading covered nine toggles, of which only four were about either of
/// those screens.
enum SettingsSection { appearance, execution, activity, everywhere }

extension SettingsSectionLabel on SettingsSection {
  String get label => switch (this) {
        SettingsSection.appearance => 'Appearance',
        SettingsSection.execution => 'Execution',
        SettingsSection.activity => 'Activity',
        SettingsSection.everywhere => 'Everywhere',
      };

  String get description => switch (this) {
        SettingsSection.appearance => 'Design, and light, dark or follow the system',
        SettingsSection.execution => 'What the order ticket and strategy forms offer',
        SettingsSection.activity => 'What the Activity tab shows',
        SettingsSection.everywhere => 'Settings that apply across several screens',
      };
}

/// One row on the Settings tab, described as data rather than hardcoded as a
/// widget.
///
/// The UI iterates this catalogue, which is what lets search filter across
/// every setting generically instead of the screen listing ten fixed tiles.
/// It is deliberately a *descriptor layer only*: [FeatureFlags], its
/// repository and its notifier are untouched, so none of the ~13 existing
/// flag consumers across the app need to change.
class FeatureFlagDescriptor {
  const FeatureFlagDescriptor({
    required this.id,
    required this.title,
    required this.subtitle,
    this.section,
    required this.read,
    required this.write,
    this.infoExplanation,
    this.infoExample,
  });

  /// Stable identifier, matching the SharedPreferences key suffix in
  /// [FeatureFlagsRepository]. Used for widget keys and tests -- never
  /// derive it from [title], which is display copy and may be reworded.
  final String id;

  final String title;
  final String subtitle;
  /// Which Settings card lists this flag. Null means the flag has no tile on
  /// the Settings screen: it keeps its persisted value and shipped default,
  /// but is not user-editable there (or, for Rescue Hedge, is rendered inside
  /// the Risk & automation card instead).
  final SettingsSection? section;

  final bool Function(FeatureFlags flags) read;
  final void Function(FeatureFlagsNotifier notifier, bool value) write;

  /// When set, the tile carries a FeatureInfoIcon opening this explanation.
  /// Reserved for the settings whose consequences aren't obvious from a
  /// one-line subtitle.
  final String? infoExplanation;
  final String? infoExample;

  /// Whether the setting currently differs from the shipped default.
  bool isChanged(FeatureFlags flags) => read(flags) != read(const FeatureFlags());

  /// Whether this setting matches a search query, over both title and
  /// subtitle so "hedge" finds Rescue Hedge and "gold" finds nothing rather
  /// than everything.
  bool matches(String query) {
    if (query.isEmpty) return true;
    final q = query.toLowerCase();
    return title.toLowerCase().contains(q) || subtitle.toLowerCase().contains(q);
  }
}

/// Every feature flag, in display order within its section.
const kFeatureFlagCatalog = <FeatureFlagDescriptor>[
  // ---- Execution ----
  FeatureFlagDescriptor(
    id: 'show_price_points_calc',
    title: 'Price ↔ Points Calculator',
    subtitle: 'Show the bidirectional price/points calculator on the Execution tab.',
    section: SettingsSection.execution,
    read: _readPricePointsCalc,
    write: _writePricePointsCalc,
  ),
  FeatureFlagDescriptor(
    // `id` is a persisted SharedPreferences key -- it keeps the EA's internal
    // "Strategy X" name even though no trader-facing string does any more.
    // Renaming it would silently reset everyone's saved preference.
    id: 'show_strategy_x_mode',
    title: 'Grid Mode',
    subtitle: 'Show the Manual / Grid toggle and the grid deploy form on the Execution tab. Grid settings are in that form.',
    section: SettingsSection.execution,
    read: _readStrategyXMode,
    write: _writeStrategyXMode,
  ),
  FeatureFlagDescriptor(
    // Persisted key, same reasoning as `show_strategy_x_mode` above.
    id: 'show_strategy_z_vwap_mode',
    title: 'VWAP Fade Mode',
    subtitle: 'Show the VWAP Fade toggle and its XAUUSD deploy form on the Execution tab. Its settings are in that form.',
    section: SettingsSection.execution,
    read: _readStrategyZVwapMode,
    write: _writeStrategyZVwapMode,
  ),
  FeatureFlagDescriptor(
    id: 'show_night_scalp_mode',
    title: 'Night Scalp Mode',
    subtitle: 'Show the Night Scalp deploy form on the Execution tab. Hiding it does not stop a deployed Night Scalp: it keeps trading every night until you press Stop on the Dashboard.',
    section: SettingsSection.execution,
    read: _readNightScalpMode,
    write: _writeNightScalpMode,
  ),
  FeatureFlagDescriptor(
    id: 'show_swing_mode',
    title: 'Swing Mode',
    subtitle: 'Show the Swing deploy form on the Execution tab. Hiding it does not stop a deployed Swing strategy: it keeps trading until you press Stop on the Dashboard.',
    section: SettingsSection.execution,
    read: _readSwingMode,
    write: _writeSwingMode,
  ),
  FeatureFlagDescriptor(
    id: 'show_max_lot_mode',
    title: 'Max Lot Mode',
    subtitle: 'Show the Max Lot form on the Execution tab: 0.01-lot orders from the price down to your stop, sized to risk all or half of your balance.',
    section: SettingsSection.execution,
    read: _readMaxLotMode,
    write: _writeMaxLotMode,
  ),
  FeatureFlagDescriptor(
    id: 'show_trade_zones_mode',
    title: 'Zones',
    subtitle: 'Show Zones on the Execution tab: mark a Buy or Sell price band and place a ladder of limit orders inside it, with a stop loss, a take profit and optional scalping reentries.',
    section: SettingsSection.execution,
    read: _readTradeZonesMode,
    write: _writeTradeZonesMode,
  ),
  FeatureFlagDescriptor(
    id: 'show_detailed_tranche_preview',
    title: 'Detailed Tranche Preview',
    subtitle: 'Show the per-tranche (A/B/C) lot breakdown in order summaries.',
    section: SettingsSection.execution,
    read: _readDetailedTranchePreview,
    write: _writeDetailedTranchePreview,
  ),

  // ---- Not shown in Settings (hidden; defaults apply) ----
  FeatureFlagDescriptor(
    id: 'show_emergency_nuke_buttons',
    title: 'Emergency / Nuke Buttons',
    subtitle: 'Show Close All / Nuke All / Reverse All and the Basket Control panel on the Positions tab.',
    // No Settings tile: keeps its shipped default.
    read: _readEmergencyNukeButtons,
    write: _writeEmergencyNukeButtons,
  ),
  FeatureFlagDescriptor(
    id: 'show_rescue_hedge',
    title: 'Rescue Hedge',
    subtitle: 'Offer a hedge on hand-opened losing positions. Off by default.',
    // No Settings tile: keeps its shipped default.
    read: _readRescueHedge,
    write: _writeRescueHedge,
    infoExplanation:
        'A hedge does not reduce a loss. It FREEZES it -- and costs spread, a second commission '
        'and swap on both legs to do so, so the number gets slightly worse the moment it opens.\n\n'
        'It only improves if price swings enough for the EA to repeatedly bank profit from the '
        'hedge and close both sides once the combined total reaches breakeven. In a market that '
        'only trends one way, those swings never come and the costs are all you get.\n\n'
        'That is why this is the one setting that ships OFF: it is a sharp tool that should be '
        'opted into deliberately, not discovered by accident while staring at a losing trade.',
    infoExample: 'Hand-opened BUY 0.01 gold, floating -5.00:\n'
        'EA sells 0.01 -> pair frozen at -5.00\n'
        'Price falls 3 -> host -8.00, hedge +3.00 (still -5.00)\n'
        'Hedge stopped out +15, host recovers to -15\n'
        '-> banked +15, host -15, net 0.00 -> both close.',
  ),
  FeatureFlagDescriptor(
    id: 'show_profit_cycle',
    title: 'Profit Cycle',
    subtitle: 'Pay a losing position down with scalp profits. Off by default.',
    // No Settings tile: keeps its shipped default.
    read: _readProfitCycle,
    write: _writeProfitCycle,
    infoExplanation:
        'Runs a small mean-reversion scalp ladder alongside a losing position, and spends most '
        'of each scalp it banks partially closing that position.\n\n'
        'Closing a slice REALIZES that slice of the loss -- but the scalp paid for it, not your '
        'equity. The position shrinks, its floating loss shrinks with it, and the share held '
        'back accumulates as a real gain. Unlike a Rescue Hedge, which freezes a loss, this one '
        'genuinely makes it smaller.\n\n'
        'It is not free. Shaving is a TRANSFER from floating loss to booked loss, funded by the '
        'scalps. If the scalps do not earn, you have paid spread to convert paper loss into real '
        'loss -- which is why the card shows the net cash effect beside the volume shaved, and '
        'why the cycle stops itself once the scalps have lost too much.\n\n'
        'It also only works in a range: the EA refuses new scalps when ADX says the market is '
        'trending. And it is the one feature here that opens positions on its own after you '
        'start it, which is why it ships OFF.',
    infoExample: 'Hand-opened BUY 1.00 lot, floating -100:\n'
        'A scalp banks +10 -> 8 is spent, 2 kept\n'
        '8 buys back 0.08 lots, realizing -8\n'
        '-> 0.92 lots left floating -92, account +2\n'
        'Repeat. A losing scalp subtracts from that.',
  ),

  // ---- Activity ----
  FeatureFlagDescriptor(
    id: 'show_structure_map',
    title: 'Structure Map',
    subtitle: 'Show the multi-timeframe structure and points-of-interest map on the Activity tab.',
    section: SettingsSection.activity,
    read: _readStructureMap,
    write: _writeStructureMap,
  ),
  FeatureFlagDescriptor(
    id: 'show_alerts',
    title: 'Price and Trend Alerts',
    subtitle: 'Show alert-rule management on the Activity tab, beside Market Watch.',
    section: SettingsSection.activity,
    read: _readAlerts,
    write: _writeAlerts,
    infoExplanation:
        'Alerts are evaluated on this device, not the bridge or the EA. A rule only fires while '
        'the app is running or inside the background keep-alive window -- an overnight level can '
        'be missed. Nothing here trades; a firing rule only posts a local notification.',
  ),
  FeatureFlagDescriptor(
    id: 'show_news',
    title: 'News',
    subtitle: 'Show the economic calendar and headlines on the Activity tab.',
    section: SettingsSection.activity,
    read: _readNews,
    write: _writeNews,
    infoExplanation:
        'Purely informational -- nothing here trades, warns, or blocks an order. The bridge '
        'fetches from a third-party source on its own schedule; if a refresh fails, the panel '
        'keeps showing the last good reading, labelled with how old it is, rather than going '
        'blank. Turn this off if you would rather the Activity tab stayed account-only.',
  ),

  FeatureFlagDescriptor(
    id: 'show_network_latency',
    title: 'Network Latency',
    subtitle: 'Show live latency (ms) next to the VPS connection status, and in the Activity tab stats.',
    section: SettingsSection.everywhere,
    read: _readNetworkLatency,
    write: _writeNetworkLatency,
  ),
  FeatureFlagDescriptor(
    id: 'show_market_sessions',
    title: 'Market Sessions',
    subtitle: 'Show the Market Sessions card on the Dashboard, with session open/close times in '
        'your own timezone and the London-New York overlap.',
    // No Settings tile: keeps its shipped default.
    read: _readMarketSessions,
    write: _writeMarketSessions,
    infoExplanation:
        'Session hours are fixed in each market\'s own local time, and Sydney, London and New York '
        'change daylight saving on different dates -- so the times shift against your clock several '
        'times a year even though your own timezone has not moved.',
    infoExample:
        'The London-New York overlap is four hours for most of the year, but five for about three '
        'weeks each March, when the US has moved to daylight saving and Europe has not.',
  ),

  // ---- Everywhere ----
  FeatureFlagDescriptor(
    id: 'show_pips_fields',
    title: 'Pips Fields',
    subtitle: 'Show pips inputs alongside exact price for SL/TP, on the Execution ticket, the '
        'Positions Modify SL/TP sheet, Basket Control and the Structure Map.',
    section: SettingsSection.everywhere,
    read: _readPipsFields,
    write: _writePipsFields,
    infoExplanation:
        'On, anywhere you enter a stop or target you get both a pips box and an exact-price box.\n\n'
        'Off leaves exact price as the only unit, with quick-fill chips covering the common '
        'distances instead.\n\n'
        'Nothing about what reaches the broker changes either way -- the wire always carries '
        'absolute prices. This is purely how much the ticket asks you to read.',
  ),
  FeatureFlagDescriptor(
    id: 'show_assistant',
    title: 'AI Assistant',
    subtitle: 'Show a floating Ask AI button that opens the Assistant. Off by default.',
    section: SettingsSection.everywhere,
    read: _readAssistant,
    write: _writeAssistant,
    infoExplanation:
        'The Assistant answers questions about your account using an LLM configured on the bridge '
        '(ASSISTANT_LLM_API_KEY and related variables). Without that key it replies that it is '
        'unavailable, so leave this off until the bridge is set up.',
  ),
  FeatureFlagDescriptor(
    id: 'assistant_settings_changes',
    title: 'Let the assistant propose settings changes',
    subtitle: 'Typing "auto sl 1%" or asking the AI shows a card you approve. Off by default.',
    section: SettingsSection.everywhere,
    read: _readAssistantSettingsChanges,
    write: _writeAssistantSettingsChanges,
    infoExplanation:
        'Needs the AI Assistant switched on. The assistant can only suggest a change to an EA setting '
        '(Auto SL, Auto TP, kill switch, ...). Nothing changes until you tap Apply and confirm, and the '
        'change goes out as the same signed command the Settings screen sends. It never places or '
        'closes trades.',
  ),
  FeatureFlagDescriptor(
    id: 'experimental_design',
    title: 'New look',
    subtitle: 'Softer cards, pill buttons and a live header on every tab. Look only -- trading is unchanged. '
        'Turn off for the classic look.',
    section: SettingsSection.appearance,
    read: _readExperimentalDesign,
    write: _writeExperimentalDesign,
    infoExplanation:
        'Restyles the whole app: softer cards, pill buttons and a tinted navigation bar, a header '
        'with live figures on every tab, and on the Dashboard a new equity hero, risk meter and '
        'open-positions card. Every Dashboard block stays, including Breakeven, Trail Past Breakeven, '
        'Manual TP Guard and Auto-Strategy. It only changes how existing numbers are drawn; it '
        'sends nothing and changes no guard. Turn it off to get the classic look back. The colour '
        'design below still applies either way.',
  ),
];

/// The descriptors in [descriptors] whose value differs from the default.
List<FeatureFlagDescriptor> changedFlags(FeatureFlags flags, Iterable<FeatureFlagDescriptor> descriptors) =>
    [for (final d in descriptors) if (d.isChanged(flags)) d];

/// Puts every descriptor in [descriptors] back to its shipped default.
void resetFlagsToDefault(FeatureFlagsNotifier notifier, Iterable<FeatureFlagDescriptor> descriptors) {
  const defaults = FeatureFlags();
  for (final d in descriptors) {
    d.write(notifier, d.read(defaults));
  }
}

/// The catalogue grouped by section, in section-declaration order, skipping
/// sections that hold nothing after [query] filtering.
Map<SettingsSection, List<FeatureFlagDescriptor>> groupedFlags({String query = ''}) {
  final grouped = <SettingsSection, List<FeatureFlagDescriptor>>{};
  for (final section in SettingsSection.values) {
    final matches = kFeatureFlagCatalog.where((f) => f.section == section && f.matches(query)).toList();
    if (matches.isNotEmpty) grouped[section] = matches;
  }
  return grouped;
}

// Top-level function references rather than closures: a `const` list cannot
// hold closures, and keeping the catalogue const means it is built once and
// is trivially safe to share.
bool _readPricePointsCalc(FeatureFlags f) => f.showPricePointsCalc;
void _writePricePointsCalc(FeatureFlagsNotifier n, bool v) => n.setShowPricePointsCalc(v);

bool _readStrategyXMode(FeatureFlags f) => f.showStrategyXMode;
void _writeStrategyXMode(FeatureFlagsNotifier n, bool v) => n.setShowStrategyXMode(v);

bool _readStrategyZVwapMode(FeatureFlags f) => f.showStrategyZVwapMode;
void _writeStrategyZVwapMode(FeatureFlagsNotifier n, bool v) => n.setShowStrategyZVwapMode(v);

bool _readNightScalpMode(FeatureFlags f) => f.showNightScalpMode;
void _writeNightScalpMode(FeatureFlagsNotifier n, bool v) => n.setShowNightScalpMode(v);

bool _readSwingMode(FeatureFlags f) => f.showSwingMode;
void _writeSwingMode(FeatureFlagsNotifier n, bool v) => n.setShowSwingMode(v);
bool _readMaxLotMode(FeatureFlags f) => f.showMaxLotMode;
void _writeMaxLotMode(FeatureFlagsNotifier n, bool v) => n.setShowMaxLotMode(v);

bool _readTradeZonesMode(FeatureFlags f) => f.showTradeZonesMode;
void _writeTradeZonesMode(FeatureFlagsNotifier n, bool v) => n.setShowTradeZonesMode(v);

bool _readDetailedTranchePreview(FeatureFlags f) => f.showDetailedTranchePreview;
void _writeDetailedTranchePreview(FeatureFlagsNotifier n, bool v) => n.setShowDetailedTranchePreview(v);


bool _readEmergencyNukeButtons(FeatureFlags f) => f.showEmergencyNukeButtons;
void _writeEmergencyNukeButtons(FeatureFlagsNotifier n, bool v) => n.setShowEmergencyNukeButtons(v);

bool _readRescueHedge(FeatureFlags f) => f.showRescueHedge;
void _writeRescueHedge(FeatureFlagsNotifier n, bool v) => n.setShowRescueHedge(v);
bool _readProfitCycle(FeatureFlags f) => f.showProfitCycle;
void _writeProfitCycle(FeatureFlagsNotifier n, bool v) => n.setShowProfitCycle(v);

bool _readStructureMap(FeatureFlags f) => f.showStructureMap;
void _writeStructureMap(FeatureFlagsNotifier n, bool v) => n.setShowStructureMap(v);

bool _readAlerts(FeatureFlags f) => f.showAlerts;

bool _readNews(FeatureFlags f) => f.showNews;
void _writeNews(FeatureFlagsNotifier n, bool v) => n.setShowNews(v);
void _writeAlerts(FeatureFlagsNotifier n, bool v) => n.setShowAlerts(v);

bool _readMarketSessions(FeatureFlags f) => f.showMarketSessions;
void _writeMarketSessions(FeatureFlagsNotifier n, bool v) => n.setShowMarketSessions(v);

bool _readNetworkLatency(FeatureFlags f) => f.showNetworkLatency;
void _writeNetworkLatency(FeatureFlagsNotifier n, bool v) => n.setShowNetworkLatency(v);

bool _readPipsFields(FeatureFlags f) => f.showPipsFields;
void _writePipsFields(FeatureFlagsNotifier n, bool v) => n.setShowPipsFields(v);

bool _readAssistant(FeatureFlags f) => f.showAssistant;
void _writeAssistant(FeatureFlagsNotifier n, bool v) => n.setShowAssistant(v);

bool _readAssistantSettingsChanges(FeatureFlags f) => f.assistantSettingsChanges;
void _writeAssistantSettingsChanges(FeatureFlagsNotifier n, bool v) => n.setAssistantSettingsChanges(v);

bool _readExperimentalDesign(FeatureFlags f) => f.useExperimentalDesign;
void _writeExperimentalDesign(FeatureFlagsNotifier n, bool v) => n.setUseExperimentalDesign(v);
