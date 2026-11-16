# android_app (Flutter / Dart, Riverpod)

## Contents
- Layout
- Navigation and screens
- Networking and signing
- State
- Feature notes
- Tests, CI, release
- Rules when changing Dart

Long-form doc: `android_app/README.md`. Design system: `docs/DESIGN_SYSTEM.md` and `docs/design/`.

## Layout (`android_app/lib/`)

| Path | Contents |
|---|---|
| `main.dart`, `app.dart` | Bootstrap (Sentry, Riverpod `ProviderScope`), app lock gate, theme |
| `core/network/` | `websocket_service.dart` (connect, backoff reconnect 1→15 s, 3 s ping, `send*` methods that sign envelopes), `connection_status.dart`, `connection_error_formatter.dart` |
| `core/security/` | `hmac_signer.dart`, `canonical_json.dart`, `nonce_generator.dart` (wire auth); `pin_hasher.dart`, `app_lock_service.dart` (App Lock) |
| `core/models/` | One Dart model per wire payload (`execute_order.dart`, `deploy_strategy_x.dart`, `basket_status.dart`, `ea_config.dart`, `managed_terminal.dart`, `bridge_inbound_message.dart`, `message_type.dart`, …). Mirrors `vps_bridge/src/schemas/`. |
| `core/settings/` | `BridgeSettings` (URL, HMAC secret, JWT) in `flutter_secure_storage`; repositories for presets, watchlist, alert rules, copy trade, feature flags; `settings_backup_service.dart` (encrypted `.mtxbak`) |
| `core/utils/` | Pure calculators: `risk_calculator.dart`, `grid_calculator.dart`, `grid_modify_calculator.dart`, `max_lot_ladder_calculator.dart`, `manual_risk_sl_calculator.dart`, `manual_tp_calculator.dart`, `profit_cycle_calculator.dart`, `rescue_calculator.dart`, `symbol_normalizer.dart`, `price_format.dart`, `format_money.dart`, `wire_labels.dart` (ACK/ERROR → plain language), `assistant_context.dart` (redacted LLM context) |
| `core/theme/` | Design tokens: four designs (Classic, Midnight, Carbon, Aurora) × light/dark, `app_tokens.dart`, `app_colors.dart` |
| `core/background/` | Android foreground-service keep-alive |
| `core/notifications/` | Local alert notifications (`AlertSyncController`: syncs rules to the bridge, which evaluates them, and applies `ALERT_FIRED`/`ALERT_RULES_STATE`) and session reminders |
| `core/market/` | Market session clock |
| `core/layout/` | Customizable dashboard/positions block layouts |
| `features/` | `onboarding` (SetupScreen), `main` (shell), `dashboard` (+ `add_account_screen.dart`, `state/dashboard_notifier.dart`), `positions`, `execution` (`execution_tab.dart`, `command_bar_screen.dart`, strategy forms), `activity` (Analytics: news, structure map, TradingView chart), `market` (sessions), `assistant`, `settings` (EA Tuning etc.), `copy_trade`, `lock` |
| `widgets/` | Shared widgets (`symbol_selector_widget.dart`, `confirm_destructive_action.dart`, `risk_preview_widget.dart`, `pnl_text.dart`, …) |

## Navigation and screens

The bottom bar (`features/main/screens/main_screen.dart`) has **Dashboard**, **Positions**, a centre FAB for **Execution**, **Analytics** and **Settings** (a pushed route, not a page). **Market** is the fifth page, reached by swiping. With the assistant flag on, a floating **Ask AI** chip opens the Assistant as its own screen. A tap fades the destination in; a swipe slides. `ConnectionBanner` (`features/main/widgets/`) sits above the pages. Execution keeps itself alive in Manual mode; other tab view state (scroll, open sections, Positions' filters) is kept in the route's PageStorage via `lib/widgets/view_memory.dart` -- use explicit identifiers there, never a `PageStorageKey` (it collides with nested scroll views). First launch shows `SetupScreen`, which takes the WSS URL, HMAC secret and optional JWT access token.

## Networking and signing

- `WebSocketService` opens `wss://…` with `Authorization: Bearer <JWT>` on the upgrade. Every command is signed with `HmacSigner`: `type.timestamp.nonce.accountId.broadcast.canonicalPayload`, HMAC-SHA256 hex.
- `test/hmac_signer_test.dart` pins reference vectors computed by the Node implementation. **Any change to signing must keep both sides identical.**
- Inbound frames are parsed into `BridgeInboundMessage` variants and handled in `DashboardNotifier`.
- Clock skew greater than the bridge's `HMAC_MAX_SKEW_MS` makes every command fail. The phone and the VPS need NTP.
- "Allow insecure certificates" exists for self-signed dev certs.

## State

- `DashboardNotifier` (Riverpod `StateNotifier`, ~2100 lines) holds the per-account snapshots (`AccountSnapshot`), positions, regime and structure, order feedback, copy-trade batches, assistant conversation and EA config.
- The selected account picks which `accountId` commands are routed to.
- Bridge-wide providers: `managed_terminals_provider.dart` (ADD_ACCOUNT/TERMINAL_STATUS) and the news feed provider.

## Feature notes

- **Copy trading** sends one signed order per target account with per-account sizing (equity-scaled / lot × multiplier / fixed). `reanchorStops` handles cross-broker legs. There is a per-leg results view.
- **Symbol selection:** the bridge supplies the broker catalog (`AVAILABLE_SYMBOLS`). The app keeps canonical ids, and the bridge maps them to broker spellings.
- **EA Tuning** (Settings) sends `SET_EA_CONFIG` groups and shows the `EA_CONFIG` effective and seed values. A "waiting for EA write" state settles on `requestId`.
- **Trade Anyway:** only for codes in `kOverridableGuardCodes` (`core/models/blocked_action.dart`), which today is just the market-regime guard.
- **Plain language:** `wire_labels.dart` maps ack types and guard codes to sentences. Unknown codes are humanized, never dropped.
- **Backup & restore:** `.mtxbak` uses AES-256-GCM + PBKDF2 and holds the URL, JWT, HMAC secret and preferences. PINs are excluded.
- **Assistant:** `Q_ASSISTANT` with an allow-listed context, the last six answered turns as `history`, and no trading path; with the `assistantSettingsChanges` flag, a local parser or the bridge can propose EA settings changes shown as a confirm card. Answers show which read-only lookups they used (`toolsUsed`).
- **Destructive actions** (close, nuke, restart terminal, …) go through `confirmDestructiveAction`.

## Tests, CI, release

- `cd android_app && flutter pub get && flutter analyze && flutter test`. There are about 150 test files in `android_app/test/`. Guard tests to know about: `no_raw_colors_test.dart` (use theme tokens), `no_hardcoded_currency_test.dart`, `design_token_parity_test.dart`, `hmac_signer_test.dart`.
- CI: `.github/workflows/flutter-ci.yml` runs on PRs with Flutter 3.35.5. `android-apk.yml` builds and publishes a **prerelease** APK (tag `android-apk-N`) on pushes to `claude/trade-manager-ecosystem-ydk7np` that touch `android_app/**`.
- Release signing uses the committed sideload key `android/app/ci-release.keystore` unless `ANDROID_KEYSTORE_*` env vars are set. It is not a Play Store key.
- Version: `pubspec.yaml` `version: x.y.z+build`. Bump the build number on every release.
- `dart format` isn't enforced repo-wide (deliberately), so format the files you touch.

## Rules when changing Dart

- New wire field: update the Dart model in `core/models/` together with the TS schema and the EA parser (wire-command skill).
- Add or update tests in `android_app/test/` for every logic change.
- Use theme tokens, not raw `Color(...)`. Use currency from the account, never a hardcoded one.
- Never store the MT5 password. The add-account form clears it after sending.
- Keep notes about how passwords or secrets are stored or secured ("stored securely", "encrypted connection", "not stored on this phone", "plaintext") out of the app's screens. They belong to the VPS operator: the bridge log and the operator docs. `setup_screen_test.dart` and `managed_terminal_test.dart` guard this.

## Companion skill: flutter-ui

`.claude/skills/flutter-ui/` is a vendored third-party Flutter UI skill (anti-patterns, animations, performance, a static audit script `scripts/flutter_ui_audit.py`). Read its `PROJECT_OVERRIDES.md` first: this app's design tokens, Navigator 1.0 (no GoRouter) and flutter_riverpod `StateNotifier` take precedence over the generic advice in it.

## Trading plan (app 2.71+, bridge 1.39+)

`features/plan/`: `screens/trading_plan_screen.dart` (Settings → Trading plan; edits and sends the whole plan with `sendSetTradingPlan`), `state/trading_plan_provider.dart` (latest `TRADING_PLAN_STATE` per account, its own socket listener, not part of `DashboardNotifier`), `widgets/plan_status_strip.dart` (room left or lock; on the ticket footer and under the Dashboard accounts list). Model and `PlanRoom` in `core/models/trading_plan.dart`. The ticket's `_SubmitButton` is disabled while `lockAt(now)` is non-null. Tests: `trading_plan_model_test.dart`, `trading_plan_screen_test.dart` (which also pumps `CommandBarScreen`).
