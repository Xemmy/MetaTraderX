import 'package:shared_preferences/shared_preferences.dart';

import 'feature_flags.dart';

/// Persists [FeatureFlags] to SharedPreferences (CLAUDE.md Phase 2 "read
/// and write boolean flags to local SharedPreferences or SQLite") --
/// device-local UI preferences, not sensitive, so plain (non-secure)
/// storage is appropriate here unlike [SettingsRepository]'s bridge
/// credentials.
class FeatureFlagsRepository {
  static const _showPricePointsCalcKey = 'feature_show_price_points_calc';
  static const _showStrategyXModeKey = 'feature_show_strategy_x_mode';
  static const _showStrategyZVwapModeKey = 'feature_show_strategy_z_vwap_mode';
  static const _showNightScalpModeKey = 'feature_show_night_scalp_mode';
  static const _showSwingModeKey = 'feature_show_swing_mode';
  static const _showMaxLotModeKey = 'feature_show_max_lot_mode';
  static const _showTradeZonesModeKey = 'feature_show_trade_zones_mode';
  static const _showDetailedTranchePreviewKey = 'feature_show_detailed_tranche_preview';
  static const _showEmergencyNukeButtonsKey = 'feature_show_emergency_nuke_buttons';
  static const _showNetworkLatencyKey = 'feature_show_network_latency';
  static const _showStructureMapKey = 'feature_show_structure_map';
  static const _showPipsFieldsKey = 'feature_show_pips_fields';
  static const _showRescueHedgeKey = 'feature_show_rescue_hedge';
  static const _showProfitCycleKey = 'feature_show_profit_cycle';
  static const _showAlertsKey = 'feature_show_alerts';
  static const _showNewsKey = 'feature_show_news';
  static const _showMarketSessionsKey = 'feature_show_market_sessions';
  static const _showAssistantKey = 'feature_show_assistant';
  static const _assistantSettingsChangesKey = 'feature_assistant_settings_changes';
  // `_v2`: the design became the default, and every earlier save wrote an
  // explicit `false` for the old key (save() writes all flags), which would
  // have pinned existing installs to the classic look.
  static const _useExperimentalDesignKey = 'feature_new_design_v2';

  Future<FeatureFlags> load() async {
    final prefs = await SharedPreferences.getInstance();
    const defaults = FeatureFlags();
    return FeatureFlags(
      showPricePointsCalc: prefs.getBool(_showPricePointsCalcKey) ?? defaults.showPricePointsCalc,
      showStrategyXMode: prefs.getBool(_showStrategyXModeKey) ?? defaults.showStrategyXMode,
      showStrategyZVwapMode: prefs.getBool(_showStrategyZVwapModeKey) ?? defaults.showStrategyZVwapMode,
      showNightScalpMode: prefs.getBool(_showNightScalpModeKey) ?? defaults.showNightScalpMode,
      showSwingMode: prefs.getBool(_showSwingModeKey) ?? defaults.showSwingMode,
      showMaxLotMode: prefs.getBool(_showMaxLotModeKey) ?? defaults.showMaxLotMode,
      showTradeZonesMode: prefs.getBool(_showTradeZonesModeKey) ?? defaults.showTradeZonesMode,
      showDetailedTranchePreview: prefs.getBool(_showDetailedTranchePreviewKey) ?? defaults.showDetailedTranchePreview,
      showEmergencyNukeButtons: prefs.getBool(_showEmergencyNukeButtonsKey) ?? defaults.showEmergencyNukeButtons,
      showNetworkLatency: prefs.getBool(_showNetworkLatencyKey) ?? defaults.showNetworkLatency,
      showStructureMap: prefs.getBool(_showStructureMapKey) ?? defaults.showStructureMap,
      showPipsFields: prefs.getBool(_showPipsFieldsKey) ?? defaults.showPipsFields,
      showRescueHedge: prefs.getBool(_showRescueHedgeKey) ?? defaults.showRescueHedge,
      showProfitCycle: prefs.getBool(_showProfitCycleKey) ?? defaults.showProfitCycle,
      showAlerts: prefs.getBool(_showAlertsKey) ?? defaults.showAlerts,
      showNews: prefs.getBool(_showNewsKey) ?? defaults.showNews,
      showMarketSessions: prefs.getBool(_showMarketSessionsKey) ?? defaults.showMarketSessions,
      showAssistant: prefs.getBool(_showAssistantKey) ?? defaults.showAssistant,
      assistantSettingsChanges: prefs.getBool(_assistantSettingsChangesKey) ?? defaults.assistantSettingsChanges,
      useExperimentalDesign: prefs.getBool(_useExperimentalDesignKey) ?? defaults.useExperimentalDesign,
    );
  }

  Future<void> save(FeatureFlags flags) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_showPricePointsCalcKey, flags.showPricePointsCalc);
    await prefs.setBool(_showStrategyXModeKey, flags.showStrategyXMode);
    await prefs.setBool(_showStrategyZVwapModeKey, flags.showStrategyZVwapMode);
    await prefs.setBool(_showNightScalpModeKey, flags.showNightScalpMode);
    await prefs.setBool(_showSwingModeKey, flags.showSwingMode);
    await prefs.setBool(_showMaxLotModeKey, flags.showMaxLotMode);
    await prefs.setBool(_showTradeZonesModeKey, flags.showTradeZonesMode);
    await prefs.setBool(_showDetailedTranchePreviewKey, flags.showDetailedTranchePreview);
    await prefs.setBool(_showEmergencyNukeButtonsKey, flags.showEmergencyNukeButtons);
    await prefs.setBool(_showNetworkLatencyKey, flags.showNetworkLatency);
    await prefs.setBool(_showStructureMapKey, flags.showStructureMap);
    await prefs.setBool(_showPipsFieldsKey, flags.showPipsFields);
    await prefs.setBool(_showRescueHedgeKey, flags.showRescueHedge);
    await prefs.setBool(_showProfitCycleKey, flags.showProfitCycle);
    await prefs.setBool(_showAlertsKey, flags.showAlerts);
    await prefs.setBool(_showNewsKey, flags.showNews);
    await prefs.setBool(_showMarketSessionsKey, flags.showMarketSessions);
    await prefs.setBool(_showAssistantKey, flags.showAssistant);
    await prefs.setBool(_assistantSettingsChangesKey, flags.assistantSettingsChanges);
    await prefs.setBool(_useExperimentalDesignKey, flags.useExperimentalDesign);
  }
}
