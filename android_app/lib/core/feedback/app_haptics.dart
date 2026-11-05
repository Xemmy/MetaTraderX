import 'package:flutter/services.dart';

/// The app's haptic vocabulary: four meanings, so the same buzz always says
/// the same thing wherever it is felt.
///
/// Call sites use these, never [HapticFeedback] directly -- a trader learns
/// "a heavy pulse means something closed or was refused" only if every
/// screen agrees. Android's own Vibration & haptics setting still governs
/// all of them: with system haptics off, none of these does anything.
///
/// | Call          | Means                                                     |
/// |---------------|-----------------------------------------------------------|
/// | [selection]   | Moved between choices: a tab, a side, a swipe threshold.  |
/// | [tap]         | The bridge acknowledged a command.                        |
/// | [commit]      | Something was sent: an order, a routine confirmation.     |
/// | [alarm]       | Destructive confirmed, or something was refused.          |
abstract final class AppHaptics {
  /// Moving between choices -- a bottom-bar tab, Buy/Sell, a swipe passing
  /// the point where letting go would act.
  static Future<void> selection() => HapticFeedback.selectionClick();

  /// The bridge answered: a command was accepted.
  static Future<void> tap() => HapticFeedback.lightImpact();

  /// Something just left the phone: an order, or a non-destructive
  /// confirmation the trader accepted.
  static Future<void> commit() => HapticFeedback.mediumImpact();

  /// A destructive confirmation was accepted (close, nuke, cancel, PANIC),
  /// or a command came back refused.
  static Future<void> alarm() => HapticFeedback.heavyImpact();
}
