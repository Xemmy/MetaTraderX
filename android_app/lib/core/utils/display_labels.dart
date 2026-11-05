/// Small text helpers for what a screen prints, so the same count or id
/// reads the same everywhere.
library;

/// `1 pair`, `2 pairs`, `0 pairs`. [plural] defaults to [singular] + `s`.
String countOf(int count, String singular, [String? plural]) =>
    '$count ${count == 1 ? singular : (plural ?? '${singular}s')}';

final _longHexId = RegExp(r'^[0-9a-fA-F]{16,}$');

/// A position group's id as a trader can read it. Grid deploys carry short,
/// meaningful ids (`grid-eur`) and keep them; a manual order's group id is the
/// 32-character hex nonce its EXECUTE_ORDER was signed with, which as a card
/// title is noise. Those show as `#` and their first six characters -- still
/// enough to tell two orders apart.
String shortGroupLabel(String groupKey) {
  if (groupKey.length <= 12 || !_longHexId.hasMatch(groupKey)) return groupKey;
  return '#${groupKey.substring(0, 6).toLowerCase()}';
}
