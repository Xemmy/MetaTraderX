# MetaTraderX overrides (these win over the upstream skill files)

Read this before applying anything in SKILL.md or the reference docs. The upstream skill is generic;
this project has its own rules (see CLAUDE.md and `.claude/skills/metatraderx/references/android_app.md`).

- **Theming:** use the app's design tokens (`android_app/lib/core/theme/`, `AppTokens` and the other
  theme extensions), not `Theme.of(context).colorScheme.*` literals and never raw `Color(...)`.
  `test/no_raw_colors_test.dart` and `test/design_token_parity_test.dart` enforce this. Currency comes
  from the account (`test/no_hardcoded_currency_test.dart`).
- **Navigation:** the app uses Navigator 1.0 and has no `go_router`. Do not add GoRouter or migrate
  existing `Navigator` calls unless the user asks. The `PopScope` (not `WillPopScope`) rule still applies.
- **State:** `flutter_riverpod` with `StateNotifier` (`DashboardNotifier`). Do not introduce Provider,
  BLoC or a second state manager. Skip the "ask which state manager" step: it is Riverpod.
- **Destructive actions** go through `confirmDestructiveAction`.
- **Tests:** UI/logic changes need tests in `android_app/test/` (CLAUDE.md). Bump
  `android_app/pubspec.yaml` version and build number for app changes.
- **Audit script findings are advisory.** Many existing files predate it; do not mass-fix findings
  outside the code you are changing.
