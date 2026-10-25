import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The pair the trader last picked in any symbol picker (manual order bar,
/// Quick trade, or any strategy deploy form), as a broker spelling.
///
/// Every form used to keep its own private `_symbol` and re-seed it from the
/// EA's attached chart symbol on open, so a pair chosen in Manual was lost the
/// moment Grid (or any other form) opened. Forms now seed from this instead
/// and write back to it on a pick, so the choice sticks until the trader
/// changes it. `null` means nothing has been picked yet: forms fall back to
/// their previous default (the EA chart symbol, or empty).
///
/// In-memory only -- an app restart falls back to the EA chart symbol.
final selectedSymbolProvider = StateProvider<String?>((ref) => null);
