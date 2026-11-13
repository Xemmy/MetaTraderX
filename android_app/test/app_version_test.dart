import 'dart:io';

import 'package:android_app/core/app_version.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('kAppVersion and kAppBuild match pubspec.yaml', () {
    final line = File('pubspec.yaml').readAsLinesSync().firstWhere((l) => l.startsWith('version:'));
    expect(line.replaceFirst('version:', '').trim(), '$kAppVersion+$kAppBuild');
  });
}
