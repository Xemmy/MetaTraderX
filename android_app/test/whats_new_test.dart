import 'package:android_app/core/app_version.dart';
import 'package:android_app/core/help/whats_new.dart';
import 'package:android_app/features/help/whats_new_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the newest entry matches the running major.minor version', () {
    final parts = kAppVersion.split('.');
    expect(kWhatsNew.first.version, '${parts[0]}.${parts[1]}');
  });

  test('versions are unique and every entry has text', () {
    expect({for (final e in kWhatsNew) e.version}.length, kWhatsNew.length);
    for (final e in kWhatsNew) {
      expect(e.items, isNotEmpty, reason: e.version);
      for (final item in e.items) {
        expect(item.trim(), isNotEmpty);
      }
    }
  });

  test('no entry mentions secret storage or promises profit', () {
    final all = [for (final e in kWhatsNew) ...e.items].join(' ').toLowerCase();
    for (final banned in ['stored', 'encrypted', 'keystore', 'guaranteed', 'profit guarantee']) {
      expect(all.contains(banned), isFalse, reason: banned);
    }
  });

  testWidgets('screen lists the newest version first', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: WhatsNewScreen()));
    expect(find.text('Version ${kWhatsNew.first.version}'), findsOneWidget);
    expect(find.text("What's new"), findsOneWidget);
  });
}
