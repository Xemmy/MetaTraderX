import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/queued_command.dart';

/// Persists the offline command queue to SharedPreferences as one ordered
/// JSON list, so queued commands survive the app being killed.
///
/// Plain (non-secure) storage, mirroring [ThemeModeRepository]: a queued
/// item holds a command payload but no secret -- the HMAC signature is
/// computed at send time, never stored.
class CommandQueueRepository {
  static const _key = 'offline_command_queue';

  Future<List<QueuedCommand>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded.map(QueuedCommand.tryFromJson).whereType<QueuedCommand>().toList();
    } catch (error) {
      // A corrupt store must not wedge the app at startup; start empty.
      debugPrint('CommandQueueRepository: discarding unreadable queue: $error');
      return const [];
    }
  }

  Future<void> save(List<QueuedCommand> items) async {
    final prefs = await SharedPreferences.getInstance();
    if (items.isEmpty) {
      await prefs.remove(_key);
      return;
    }
    await prefs.setString(_key, jsonEncode(items.map((c) => c.toJson()).toList()));
  }
}
