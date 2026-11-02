import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'app.dart';
import 'core/config/app_config.dart';

Future<void> main() async {
  // Required by flutter_foreground_task before runApp, regardless of
  // whether the background keep-alive feature ends up being used this
  // session (see core/background/).
  FlutterForegroundTask.initCommunicationPort();

  // Loads the IANA database the Market Sessions screen and its reminder
  // scheduler resolve every session time through (core/market/). Must run
  // before any `tz.getLocation` call; it is pure in-memory table loading,
  // no I/O and no permissions, so it is safe to do unconditionally here.
  tzdata.initializeTimeZones();

  // The Chronograph design's bundled fonts are SIL Open Font License; the
  // licence has to travel with them. Loaded lazily, only if the licence
  // page is ever opened.
  LicenseRegistry.addLicense(_bundledFontLicenses);

  void runMetaTraderXApp() => runApp(const ProviderScope(child: MetaTraderXApp()));

  // Sentry is opt-in: no DSN (the common case for local dev/CI) means no
  // network calls and no crash reporting overhead at all.
  if (AppConfig.sentryDsn.isEmpty) {
    runMetaTraderXApp();
    return;
  }

  await SentryFlutter.init((options) {
    options.dsn = AppConfig.sentryDsn;
    options.environment = AppConfig.sentryEnvironment;
    // Trading UI state (balances, symbols, order comments) must never leave
    // the device via crash reports (CLAUDE.md "NEVER hardcode secrets" --
    // the same spirit applies to not leaking live account data).
    options.sendDefaultPii = false;
  }, appRunner: runMetaTraderXApp);
}

Stream<LicenseEntry> _bundledFontLicenses() async* {
  for (final (family, file) in const [('Geist', 'OFL-Geist.txt'), ('Michroma', 'OFL-Michroma.txt')]) {
    yield LicenseEntryWithLineBreaks([family], await rootBundle.loadString('assets/fonts/licenses/$file'));
  }
}
