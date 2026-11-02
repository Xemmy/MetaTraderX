import 'package:flutter/material.dart';

/// A design's ornaments: the component flourishes that are neither colour
/// ([AppTokens]) nor corner radius ([AppShape]) -- watch-dial gauges, the
/// gilt crown on the Execution button, engraved section labels and the
/// one-time entrance. Read with `context.ornament`.
///
/// Every switch is off by default and [none] is what a design without
/// ornaments carries, so Classic, Midnight, Carbon and Aurora render exactly
/// as they always did. Only Chronograph turns them on.
///
/// Presentation only: nothing here touches the wire or a trading guard.
@immutable
class AppOrnament extends ThemeExtension<AppOrnament> {
  const AppOrnament({
    this.instrumentDials = false,
    this.crown = false,
    this.entrance = false,
    this.splitFigures = false,
    this.quoteCells = false,
    this.priceTrack = false,
    this.pinPad = false,
    this.engraved,
    this.tick,
    this.brandDeep,
  });

  /// Single-ring gauges (drawdown, grid-cycle win rate) draw as a watch
  /// sub-dial: a 270-degree minute track, gilt indices and a pointer.
  final bool instrumentDials;

  /// The Execution button as a gilt crown with a knurled edge, a gilt index
  /// tick over the active bottom-bar item, and the engraved brand line in
  /// the app bar.
  final bool crown;

  /// Blocks rise into place and charts draw in -- once per launch, never on
  /// every visit, and never while the system's reduce-motion setting is on.
  final bool entrance;

  /// Hero figures set their decimals smaller and dimmer than the whole part.
  final bool splitFigures;

  /// Execution: direction is picked by tapping the live Sell (bid) or Buy
  /// (ask) price cell, instead of a separate Buy / Sell switch. Same
  /// `OrderSide`, same submit path -- only the control that sets it changes.
  final bool quoteCells;

  /// Position cards show a track from the stop loss to the take profit with
  /// the entry and the current price marked on it.
  final bool priceTrack;

  /// The lock screen uses the app's own number pad (no system keyboard).
  final bool pinPad;

  /// Wide, tracked caps for section labels. Null means plain `labelSmall`.
  final TextStyle? engraved;

  /// Minute-track tick colour. Decoration only -- too dim for text.
  final Color? tick;

  /// The shadowed end of the crown's gilt gradient.
  final Color? brandDeep;

  static const none = AppOrnament();

  @override
  AppOrnament copyWith({
    bool? instrumentDials,
    bool? crown,
    bool? entrance,
    bool? splitFigures,
    bool? quoteCells,
    bool? priceTrack,
    bool? pinPad,
    TextStyle? engraved,
    Color? tick,
    Color? brandDeep,
  }) {
    return AppOrnament(
      instrumentDials: instrumentDials ?? this.instrumentDials,
      crown: crown ?? this.crown,
      entrance: entrance ?? this.entrance,
      splitFigures: splitFigures ?? this.splitFigures,
      quoteCells: quoteCells ?? this.quoteCells,
      priceTrack: priceTrack ?? this.priceTrack,
      pinPad: pinPad ?? this.pinPad,
      engraved: engraved ?? this.engraved,
      tick: tick ?? this.tick,
      brandDeep: brandDeep ?? this.brandDeep,
    );
  }

  @override
  AppOrnament lerp(ThemeExtension<AppOrnament>? other, double t) {
    if (other is! AppOrnament) return this;
    // The switches are discrete: flip at the midpoint, as AppTokens does
    // with brightness, so a design change never shows half a dial.
    final pick = t < 0.5 ? this : other;
    return AppOrnament(
      instrumentDials: pick.instrumentDials,
      crown: pick.crown,
      entrance: pick.entrance,
      splitFigures: pick.splitFigures,
      quoteCells: pick.quoteCells,
      priceTrack: pick.priceTrack,
      pinPad: pick.pinPad,
      engraved: TextStyle.lerp(engraved, other.engraved, t),
      tick: Color.lerp(tick, other.tick, t),
      brandDeep: Color.lerp(brandDeep, other.brandDeep, t),
    );
  }
}
