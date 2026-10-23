import 'package:flutter/material.dart';

/// Whether the experimental design (Settings > "Experimental design (test)")
/// is on. Carried in the theme -- rather than read from the feature flags by
/// every widget -- so the whole app restyles from one place and a widget
/// pumped in a bare test harness simply falls back to the classic look.
///
/// Presentation only: nothing here touches the wire or a trading guard.
@immutable
class AppExperimental extends ThemeExtension<AppExperimental> {
  const AppExperimental({required this.enabled});

  final bool enabled;

  @override
  AppExperimental copyWith({bool? enabled}) => AppExperimental(enabled: enabled ?? this.enabled);

  @override
  AppExperimental lerp(ThemeExtension<AppExperimental>? other, double t) =>
      other is AppExperimental ? (t < 0.5 ? this : other) : this;
}

extension AppExperimentalContext on BuildContext {
  /// True while the experimental design is on. False without a theme.
  bool get isExperimental => Theme.of(this).extension<AppExperimental>()?.enabled ?? false;
}
