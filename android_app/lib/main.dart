import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';

void main() {
  // Required by flutter_foreground_task before runApp, regardless of
  // whether the background keep-alive feature ends up being used this
  // session (see core/background/).
  FlutterForegroundTask.initCommunicationPort();
  runApp(const ProviderScope(child: MetaTraderXApp()));
}
