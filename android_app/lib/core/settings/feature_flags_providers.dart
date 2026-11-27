import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'feature_flags.dart';
import 'feature_flags_repository.dart';

final featureFlagsRepositoryProvider = Provider<FeatureFlagsRepository>((ref) => FeatureFlagsRepository());

/// Reactive Dynamic Visibility Engine state (CLAUDE.md Phase 2). Starts
/// with defaults and loads the persisted values asynchronously; every
/// setter both updates state immediately (so the UI reacts instantly) and
/// persists in the background.
final featureFlagsProvider = StateNotifierProvider<FeatureFlagsNotifier, FeatureFlags>((ref) {
  return FeatureFlagsNotifier(ref.watch(featureFlagsRepositoryProvider));
});

class FeatureFlagsNotifier extends StateNotifier<FeatureFlags> {
  FeatureFlagsNotifier(this._repository) : super(const FeatureFlags()) {
    _load();
  }

  final FeatureFlagsRepository _repository;

  Future<void> _load() async {
    state = await _repository.load();
  }

  void setShowPricePointsCalc(bool value) => _update(state.copyWith(showPricePointsCalc: value));
  void setShowStrategyXMode(bool value) => _update(state.copyWith(showStrategyXMode: value));
  void setShowStrategyZVwapMode(bool value) => _update(state.copyWith(showStrategyZVwapMode: value));
  void setShowNightScalpMode(bool value) => _update(state.copyWith(showNightScalpMode: value));
  void setShowSwingMode(bool value) => _update(state.copyWith(showSwingMode: value));
  void setShowMaxLotMode(bool value) => _update(state.copyWith(showMaxLotMode: value));
  void setShowTradeZonesMode(bool value) => _update(state.copyWith(showTradeZonesMode: value));
  void setShowDetailedTranchePreview(bool value) => _update(state.copyWith(showDetailedTranchePreview: value));
  void setShowEmergencyNukeButtons(bool value) => _update(state.copyWith(showEmergencyNukeButtons: value));
  void setShowNetworkLatency(bool value) => _update(state.copyWith(showNetworkLatency: value));
  void setShowStructureMap(bool value) => _update(state.copyWith(showStructureMap: value));
  void setShowPipsFields(bool value) => _update(state.copyWith(showPipsFields: value));
  void setShowRescueHedge(bool value) => _update(state.copyWith(showRescueHedge: value));

  void setShowProfitCycle(bool value) => _update(state.copyWith(showProfitCycle: value));
  void setShowAlerts(bool value) => _update(state.copyWith(showAlerts: value));
  void setShowNews(bool value) => _update(state.copyWith(showNews: value));
  void setShowMarketSessions(bool value) => _update(state.copyWith(showMarketSessions: value));
  void setShowAssistant(bool value) => _update(state.copyWith(showAssistant: value));
  void setAssistantSettingsChanges(bool value) => _update(state.copyWith(assistantSettingsChanges: value));
  void setUseExperimentalDesign(bool value) => _update(state.copyWith(useExperimentalDesign: value));

  /// Restores every flag to its shipped default, including the two that
  /// deliberately ship OFF (showRescueHedge, showProfitCycle) --
  /// so "reset" genuinely means the out-of-the-box state rather than
  /// "everything on".
  void resetToDefaults() => _update(const FeatureFlags());

  void _update(FeatureFlags next) {
    state = next;
    unawaited(_repository.save(next));
  }
}
