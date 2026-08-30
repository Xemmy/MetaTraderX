import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../market/market_session.dart';

/// How far ahead of a session open its reminder fires.
///
/// A closed set rather than a free number: these are the only values the
/// picker offers, and keeping them an enum means a corrupted or
/// hand-edited preference can never schedule something absurd.
enum SessionLeadTime {
  atOpen(0, 'At open'),
  fiveMinutes(5, '5 min before'),
  fifteenMinutes(15, '15 min before'),
  thirtyMinutes(30, '30 min before');

  const SessionLeadTime(this.minutes, this.label);

  final int minutes;
  final String label;

  static SessionLeadTime fromMinutes(int minutes) => SessionLeadTime.values
      .firstWhere((v) => v.minutes == minutes, orElse: () => SessionLeadTime.fiveMinutes);
}

/// One session's reminder settings.
class SessionReminderPref {
  const SessionReminderPref({required this.enabled, required this.lead});

  final bool enabled;
  final SessionLeadTime lead;

  SessionReminderPref copyWith({bool? enabled, SessionLeadTime? lead}) =>
      SessionReminderPref(enabled: enabled ?? this.enabled, lead: lead ?? this.lead);
}

/// Per-session reminder toggles and lead times, in SharedPreferences.
///
/// Device-local UI preference, not sensitive -- same storage reasoning as
/// [WatchlistRepository] and the feature flags. Deliberately its own
/// repository rather than an entry in `feature_flag_catalog.dart`: that
/// catalog's read/write pair is typed against `FeatureFlags`, so a
/// per-session record with two fields does not fit it.
class SessionPrefsRepository {
  static const _enabledPrefix = 'session_reminder_enabled_';
  static const _leadPrefix = 'session_reminder_lead_';

  /// Reminders start **off**. Turning one on is what triggers the
  /// notification-permission prompt, so defaulting them on would either
  /// prompt an unsuspecting user at launch or -- worse -- leave them
  /// believing reminders are armed when the permission was never granted.
  static const bool defaultEnabled = false;
  static const SessionLeadTime defaultLead = SessionLeadTime.fiveMinutes;

  Future<Map<String, SessionReminderPref>> load() async {
    final prefs = await SharedPreferences.getInstance();
    return {
      for (final session in kMarketSessions)
        session.id: SessionReminderPref(
          enabled: prefs.getBool('$_enabledPrefix${session.id}') ?? defaultEnabled,
          lead: SessionLeadTime.fromMinutes(
            prefs.getInt('$_leadPrefix${session.id}') ?? defaultLead.minutes,
          ),
        ),
    };
  }

  Future<void> save(String sessionId, SessionReminderPref pref) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('$_enabledPrefix$sessionId', pref.enabled);
    await prefs.setInt('$_leadPrefix$sessionId', pref.lead.minutes);
  }
}

final sessionPrefsRepositoryProvider =
    Provider<SessionPrefsRepository>((ref) => SessionPrefsRepository());

/// Reactive per-session reminder settings. Same shape as
/// [watchlistProvider]: seeded with defaults, loaded asynchronously, and
/// every mutation updates state immediately while persisting in the
/// background.
final sessionPrefsProvider =
    StateNotifierProvider<SessionPrefsNotifier, Map<String, SessionReminderPref>>((ref) {
  return SessionPrefsNotifier(ref.watch(sessionPrefsRepositoryProvider));
});

class SessionPrefsNotifier extends StateNotifier<Map<String, SessionReminderPref>> {
  SessionPrefsNotifier(this._repository) : super(_defaults()) {
    _load();
  }

  final SessionPrefsRepository _repository;

  static Map<String, SessionReminderPref> _defaults() => {
        for (final session in kMarketSessions)
          session.id: const SessionReminderPref(
            enabled: SessionPrefsRepository.defaultEnabled,
            lead: SessionPrefsRepository.defaultLead,
          ),
      };

  Future<void> _load() async {
    final loaded = await _repository.load();
    if (!mounted) return;
    state = loaded;
  }

  SessionReminderPref prefFor(String sessionId) =>
      state[sessionId] ??
      const SessionReminderPref(
        enabled: SessionPrefsRepository.defaultEnabled,
        lead: SessionPrefsRepository.defaultLead,
      );

  void setEnabled(String sessionId, bool enabled) =>
      _update(sessionId, prefFor(sessionId).copyWith(enabled: enabled));

  void setLead(String sessionId, SessionLeadTime lead) =>
      _update(sessionId, prefFor(sessionId).copyWith(lead: lead));

  void _update(String sessionId, SessionReminderPref next) {
    state = {...state, sessionId: next};
    unawaited(_repository.save(sessionId, next));
  }
}
