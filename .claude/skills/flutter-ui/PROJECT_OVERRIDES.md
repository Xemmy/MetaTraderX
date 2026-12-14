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

## Tranche 1 rules and checks (UI review, December 2026)

Source: `docs/UI_REVIEW_2026-12.md`. These are enforced by `android_app/tool/ui_scan.py` and the widget tests where noted.

The app (`android_app/`) has its own design system. Follow it over any generic
UI/UX guidance. Source of truth, in order: the tests that pin it
(`test/app_design_test.dart`, `test/no_raw_colors_test.dart`,
`test/design_token_parity_test.dart`, `test/ui_rules_test.dart`), then the
token code in `lib/core/theme/`, then `docs/DESIGN_SYSTEM.md` (partly out of
date; see `docs/UI_REVIEW_2026-12.md`).

## Rules

- **Colour** only through `context.tokens` (`AppTokens`). No `Colors.x` or `Color(0x...)` outside `lib/core/theme/`.
- **Text on a filled accent**: `tokens.onBrand`, `tokens.onPositive`, `tokens.onNegative`, or `AppTokens.readableOn(fill)`. Never hard-code white.
- **Type** from `context.text.*`; no literal `fontSize:`. **Corners** from `context.shape`; no `BorderRadius.circular(<number>)`.
- **Haptics** through `AppHaptics` (`selection`, `tap`, `commit`, `alarm`), never `HapticFeedback`.
- **Confirmations** through `confirmDestructiveAction` (`lib/widgets/confirm_destructive_action.dart`), and name what is affected: the account, and which positions per the Basket Command Scope (`BasketCommandScope.describeTargets`).
- **Unknown is not zero.** Before the EA reports, say so ("has not reported yet"); never show 0, "Nothing open" or an empty list for a value that is unknown.
- **Decimal fields** take `decimalInputFormatters` (reads a decimal comma as the point). Signed fields need their own handling.
- **Gestures need a button.** Anything reachable by swipe or long-press also needs a tappable control with a tooltip.
- **Semantics**: if you wrap a control in `ExcludeSemantics`, put `onTap` (and `enabled`) on the outer `Semantics` node.
- **Forms in collapsible sections**: an `ExpansionTile` holding validated fields needs `maintainState: true`.
- **Trader copy** names strategies (Grid, VWAP Fade, Night Scalp, Swing), not letter codes.

## Checks (run from `android_app/`)

```
python tool/ui_scan.py                # ratcheted rule counts; exit 1 if any rose
python tool/ui_scan.py --list <rule>  # where a rule's hits are
python tool/test_ui_scan.py           # scanner self-test
```

With Flutter (`C:\tools\flutter\bin` on this machine; set `NO_PROXY=localhost,127.0.0.1` when `HTTP_PROXY` is set, or every test fails to load):

```
flutter analyze
flutter test test/all_looks_sweep_test.dart   # every tab in 5 designs x light/dark at 1.0x and 1.3x
flutter test
```

When a count goes down, lock it in: `python tool/ui_scan.py --update`. A new rule goes in `tool/ui_rules.json` (one manifest; the Dart test reads it too).

## New widget tests

Use `test/support/pump_app.dart`: `pumpThemed` (real `AppTheme`, design, brightness, text scale, phone size) or `pumpFullApp` + `disposeFullApp`. Loop over `kAllLooks` when the change touches colour or layout.

## Checklists

- **New Dashboard block / feature flag**: add it to the Customize catalogue and the flag's default in `FeatureFlags`; a flag must never hide the stop control of something already running.
- **New design**: add palettes for both brightnesses in `app_design.dart`; `app_design_test.dart` then checks every contrast pair, and the sweep test renders it.
- Bump `android_app/pubspec.yaml` and `lib/core/app_version.dart`, and add a What's-new entry for the new minor version (`lib/core/help/whats_new.dart`).
