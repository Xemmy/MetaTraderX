import 'package:flutter/widgets.dart';

/// Layout scales. Deliberately **not** part of [AppTokens]: none of these vary
/// with brightness, and keeping them as plain `const` preserves
/// `const SizedBox(...)` / `const EdgeInsets.all(...)` at the ~200 call sites
/// that already use them. Routing them through a `BuildContext` lookup would
/// drop `const` everywhere and fight `flutter_lints`' prefer_const_constructors.
abstract final class AppSpacing {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;

  /// The de-facto page padding this app already uses everywhere.
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;

  static const pagePadding = EdgeInsets.all(lg);
  static const cardPadding = EdgeInsets.all(lg);

  static const gapXs = SizedBox(height: xs);
  static const gapSm = SizedBox(height: sm);
  static const gapMd = SizedBox(height: md);
  static const gapLg = SizedBox(height: lg);
  static const gapXl = SizedBox(height: xl);
}

/// Corner radii. The design language is 16-20px on containers; smaller
/// controls step down so a chip inside a card doesn't fight its parent.
abstract final class AppRadius {
  /// Chips, inputs, small controls.
  static const double sm = 12;

  /// Cards and panels -- the default.
  static const double md = 16;

  /// Hero cards, bottom sheets.
  static const double lg = 20;

  static const double pill = 999;

  static const chipShape = BorderRadius.all(Radius.circular(sm));
  static const cardShape = BorderRadius.all(Radius.circular(md));
  static const heroShape = BorderRadius.all(Radius.circular(lg));
  static const pillShape = BorderRadius.all(Radius.circular(pill));
}

abstract final class AppStroke {
  /// The design's "crisp 1px border stroke". One value, on purpose.
  static const double hairline = 1;

  /// Emphasised borders: focused inputs, the selected nav item.
  static const double emphasis = 1.5;
}

abstract final class AppMotion {
  /// Light <-> dark crossfade, driven by [AppTokens.lerp].
  static const themeSwitch = Duration(milliseconds: 220);

  /// Matches the PageController animation already in main_screen.dart.
  static const tabSlide = Duration(milliseconds: 250);

  // Chronograph's motion. One rule over all of these: every animation ends.
  // Nothing loops, so a screen nobody touches schedules no frames at all.

  /// Switches, chevrons, the bottom bar's index tick.
  static const toggle = Duration(milliseconds: 160);

  /// A block rising into place the first time a screen is shown.
  static const reveal = Duration(milliseconds: 420);

  /// Delay between consecutive blocks' reveals, for at most
  /// [revealStaggerSteps] steps -- a long screen must not keep its last
  /// block waiting.
  static const revealStagger = Duration(milliseconds: 40);
  static const revealStaggerSteps = 6;

  /// A dial's pointer and arc settling on a new reading.
  static const settle = Duration(milliseconds: 700);

  /// A chart line drawing in, left to right.
  static const drawIn = Duration(milliseconds: 900);

  /// A live figure's one-shot tint fading out after it moved (LiveFlash).
  static const flash = Duration(milliseconds: 600);

  /// A tapped bottom-bar destination fading (and settling) in, instead of
  /// sliding through every page between here and there.
  static const fadeThrough = Duration(milliseconds: 250);
}
