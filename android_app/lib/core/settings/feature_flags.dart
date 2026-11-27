/// Dynamic Visibility Engine flags (CLAUDE.md Phase 2): reactive boolean
/// switches, configured on the Settings tab, that show/hide whole widget
/// blocks on the Dashboard and Execution tabs to reclaim screen real
/// estate and reduce cognitive load for traders who don't use a given
/// feature.
class FeatureFlags {
  const FeatureFlags({
    this.showPricePointsCalc = true,
    this.showStrategyXMode = true,
    this.showStrategyZVwapMode = true,
    this.showNightScalpMode = false,
    this.showSwingMode = false,
    this.showMaxLotMode = true,
    this.showTradeZonesMode = false,
    this.showDetailedTranchePreview = true,
    this.showEmergencyNukeButtons = true,
    this.showNetworkLatency = true,
    this.showStructureMap = true,
    this.showPipsFields = true,
    this.showRescueHedge = false,
    this.showProfitCycle = false,
    this.showAlerts = true,
    this.showNews = true,
    this.showMarketSessions = true,
    this.showAssistant = false,
    this.assistantSettingsChanges = false,
    this.useExperimentalDesign = true,
  });

  /// Execution tab: the Price <-> Points calculator card.
  final bool showPricePointsCalc;

  /// Execution tab: the Manual vs. Grid toggle and its grid-deploy form (the
  /// wire's DEPLOY_STRATEGY_X). Off collapses Execution to manual orders only.
  final bool showStrategyXMode;

  /// Execution tab: the VWAP Fade mode and its deploy form (the wire's
  /// DEPLOY_STRATEGY_Z_VWAP -- an XAUUSD-oriented fade back to VWAP).
  final bool showStrategyZVwapMode;

  /// Execution tab: the Night Scalp mode and its deploy form (the wire's
  /// DEPLOY_STRATEGY_N_NIGHT_SCALP).
  ///
  /// Defaults OFF, like showProfitCycle: a deployed Night Scalp opens
  /// positions on its own every night, and survives EA restarts, until it is
  /// explicitly stopped. That should be opted into deliberately. The
  /// Dashboard's "Strategy deploys" card (with its Stop button) shows
  /// regardless of this flag whenever anything is deployed -- hiding the
  /// way to stop a running strategy is never acceptable.
  final bool showNightScalpMode;

  /// Execution tab: the Swing mode and its deploy form (the wire's
  /// DEPLOY_STRATEGY_S_SWING). Defaults OFF for the same reason as
  /// showNightScalpMode.
  final bool showSwingMode;

  /// Execution tab: the Max Lot mode (the wire's DEPLOY_MAX_LOT_LADDER).
  /// Defaults ON: unlike Night Scalp and Swing it never trades on its own --
  /// every ladder is one explicit, confirmed trader action.
  final bool showMaxLotMode;

  /// Execution tab: the Zones mode (the wire's DEPLOY_TRADE_ZONE). Defaults
  /// OFF: with reentries a zone re-places its own orders after a take profit,
  /// so it is opt-in until the trader has chosen to use it.
  final bool showTradeZonesMode;

  /// Execution tab: the per-tranche (A/B/C) lot breakdown inside the Order
  /// Summary / Grid Summary cards.
  final bool showDetailedTranchePreview;

  /// Positions tab: the Emergency Actions (CLOSE_ALL / NUKE_ALL / SCALE_OUT)
  /// and Basket Control panels.
  final bool showEmergencyNukeButtons;

  /// Dashboard tab: the live latency (ms) figure next to the VPS
  /// connection status indicator.
  final bool showNetworkLatency;

  /// Activity tab: the Structure Map card and its screen (Multi-Timeframe
  /// Structure & POI Engine). Off hides the entry point entirely for
  /// traders who work purely from the chart -- the EA keeps broadcasting
  /// either way, since the reading costs nothing to receive.
  final bool showStructureMap;

  /// Dashboard: the Market Sessions card and its screen. Off hides the entry
  /// point for traders who do not work session-to-session -- any reminders
  /// already armed keep firing, because they are OS alarms owned by
  /// SessionReminderService, not by this card being on screen. Turn the
  /// individual reminders off on the screen itself to stop them.
  final bool showMarketSessions;

  /// Whether SL/TP inputs offer a pips box alongside the exact-price one.
  ///
  /// Off leaves exact price as the only unit anywhere it is entered -- the
  /// Execution ticket, the Positions Modify SL/TP sheet, the account-wide
  /// SL/TP in Basket Control, and the Structure Map -- with quick-fill chips
  /// covering the common distances instead. Nothing about what goes on the
  /// wire changes: EXECUTE_ORDER and MODIFY_SL_TP already carry absolute
  /// prices, so this is purely how much the ticket asks you to read.
  final bool showPipsFields;

  /// Positions tab: the Rescue Hedge control on a hand-opened position.
  ///
  /// Defaults OFF, unlike every other flag here. A hedge does not reduce a
  /// loss -- it freezes it, and costs spread, commission and swap to do so,
  /// only improving if the market oscillates enough for the harvest cycles
  /// to out-earn those costs. That is a sharp tool that should be opted
  /// into deliberately rather than found by accident on a losing trade.
  final bool showRescueHedge;

  /// Positions tab: the Profit Cycle control on a hand-opened losing
  /// position.
  ///
  /// Defaults OFF for the same reason showRescueHedge does, and one more:
  /// this is the only feature in the app that OPENS positions on its own
  /// with no further input once started. It should be opted into
  /// deliberately, never found by accident while staring at a losing trade.
  final bool showProfitCycle;

  /// Activity tab: price/trend alert rule management (Phase 4 Price and
  /// Trend Alerts). Defaults ON -- unlike showRescueHedge/showProfitCycle,
  /// nothing here trades; a rule only ever posts a local notification.
  final bool showAlerts;

  /// Activity tab: the News panel (economic calendar and headlines,
  /// docs/NEWS_FEED_PLAN.md). Defaults ON, same reasoning as showAlerts --
  /// purely informational, no risk guard reads it, and no order path
  /// changes because of it.
  final bool showNews;

  /// Bottom bar: the AI Assistant tab. Defaults OFF -- it needs an LLM key
  /// configured on the bridge (ASSISTANT_LLM_API_KEY), so without one the tab
  /// is dead weight. When off the slot shows the Market tab instead. The
  /// wire handling stays in place either way.
  final bool showAssistant;

  /// Assistant: lets the AI (and a strict local command parser) *propose* EA
  /// settings changes as a confirm card. Nothing changes until the trader taps
  /// Apply and confirms; the change then goes out as the normal signed command.
  /// Only takes effect while [showAssistant] is on. Defaults OFF.
  final bool assistantSettingsChanges;

  /// App-wide: restyles every screen with the new design (theme:
  /// app_experimental.dart; headers: exp_tab_headers.dart; Dashboard
  /// hero/risk/positions: experimental_dashboard.dart). Defaults ON -- it is
  /// the app's look now -- and turning it off restores the classic one.
  /// Changes presentation only -- no wire traffic, no trading logic.
  final bool useExperimentalDesign;

  FeatureFlags copyWith({
    bool? showPricePointsCalc,
    bool? showStrategyXMode,
    bool? showStrategyZVwapMode,
    bool? showNightScalpMode,
    bool? showSwingMode,
    bool? showMaxLotMode,
    bool? showTradeZonesMode,
    bool? showDetailedTranchePreview,
    bool? showEmergencyNukeButtons,
    bool? showNetworkLatency,
    bool? showStructureMap,
    bool? showPipsFields,
    bool? showRescueHedge,
    bool? showProfitCycle,
    bool? showAlerts,
    bool? showNews,
    bool? showMarketSessions,
    bool? showAssistant,
    bool? assistantSettingsChanges,
    bool? useExperimentalDesign,
  }) {
    return FeatureFlags(
      showPricePointsCalc: showPricePointsCalc ?? this.showPricePointsCalc,
      showStrategyXMode: showStrategyXMode ?? this.showStrategyXMode,
      showStrategyZVwapMode: showStrategyZVwapMode ?? this.showStrategyZVwapMode,
      showNightScalpMode: showNightScalpMode ?? this.showNightScalpMode,
      showSwingMode: showSwingMode ?? this.showSwingMode,
      showMaxLotMode: showMaxLotMode ?? this.showMaxLotMode,
      showTradeZonesMode: showTradeZonesMode ?? this.showTradeZonesMode,
      showDetailedTranchePreview: showDetailedTranchePreview ?? this.showDetailedTranchePreview,
      showEmergencyNukeButtons: showEmergencyNukeButtons ?? this.showEmergencyNukeButtons,
      showNetworkLatency: showNetworkLatency ?? this.showNetworkLatency,
      showStructureMap: showStructureMap ?? this.showStructureMap,
      showPipsFields: showPipsFields ?? this.showPipsFields,
      showRescueHedge: showRescueHedge ?? this.showRescueHedge,
      showProfitCycle: showProfitCycle ?? this.showProfitCycle,
      showAlerts: showAlerts ?? this.showAlerts,
      showNews: showNews ?? this.showNews,
      showMarketSessions: showMarketSessions ?? this.showMarketSessions,
      showAssistant: showAssistant ?? this.showAssistant,
      assistantSettingsChanges: assistantSettingsChanges ?? this.assistantSettingsChanges,
      useExperimentalDesign: useExperimentalDesign ?? this.useExperimentalDesign,
    );
  }
}
