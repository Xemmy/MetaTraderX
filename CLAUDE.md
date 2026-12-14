# MetaTraderX Claude Trade Manager Ecosystem

## 🛑 STRICT SYSTEM DIRECTIVES (CRITICAL)
1. **NO HALLUCINATIONS:** You must never invent APIs, libraries, or data structures. If you do not know the exact MQL5 standard library function, Flutter widget, or TypeScript schema, you must SEARCH the workspace or ask the user.
2. **MQL5 IS NOT C++:** When working in `mt5_ea/`, strictly use MQL5 syntax. Do not use standard C++ libraries (e.g., `<iostream>`, `<vector>`). Do not confuse MQL5 with MQL4 (e.g., use `OrderSend` properly for MT5).
3. **SOURCE OF TRUTH:** The JSON schemas in `vps_bridge/src/schemas/` are the absolute source of truth for all communication. Never invent a new WebSocket payload field without first defining it in the TypeScript schemas and updating the corresponding Dart models and MQL5 parsers.
4. **NO DESTRUCTIVE ASSUMPTIONS:** When touching trading logic (e.g., Risk Guards, Drawdown limits), prioritize code safety. A bug here costs real money.

## 🏗️ Architecture & Tech Stack
This repository contains a tripartite trading ecosystem. When modifying features, consider the impact across all three environments:

### 1. VPS Bridge (`vps_bridge/`)
*   **Role:** The central nervous system. Relays WebSockets between the Flutter App and MT5 EA.
*   **Tech:** Node.js, TypeScript.
*   **Key Files:** `src/relay.ts` (WebSocket logic), `src/schemas/*.schema.ts` (Payload validation).
*   **Commands:** 
    *   Install: `cd vps_bridge && npm install`
    *   Type Check: `npm run typecheck` (lint: `npm run lint`, tests: `npm test`)

### 2. MetaTrader 5 EA (`mt5_ea/`)
*   **Role:** The execution engine. Manages trades, monitors market regimes, and executes automated strategies.
*   **Tech:** Strict MQL5.
*   **Key Files:** `BridgeEA.mq5` (Main entry point), `BasketManager.mqh`, `StrategyXGrid.mqh`.
*   **Rules:** Always implement robust error handling (e.g., checking `GetLastError()`) after execution attempts. 

### 3. Flutter App (`android_app/`)
*   **Role:** The mobile client for monitoring and manual intervention.
*   **Tech:** Flutter, Dart.
*   **Key Files:** `lib/core/network/websocket_service.dart`, `lib/features/dashboard/`.
*   **Commands:**
    *   Install: `cd android_app && flutter pub get`
    *   Test: `flutter test` (on Windows here: Flutter 3.35.5 at `C:\tools\flutter\bin`; set `NO_PROXY=localhost,127.0.0.1` when `HTTP_PROXY` is set, or every test fails to load)
    *   UI rules: `python tool/ui_scan.py` (ratcheted; see the `flutter-ui` skill)

### UI rules (Flutter app)
The app has its own design system; it wins over generic UI advice. Colours only via `context.tokens`, text on an accent fill via `onBrand`/`onPositive`/`onNegative`, type via `context.text`, corners via `context.shape`, haptics via `AppHaptics`, confirmations via `confirmDestructiveAction`. Unknown is never shown as zero or "nothing open". Every swipe action also has a button. Details and checks: `.claude/skills/flutter-ui/SKILL.md`.

## 🔄 Development & Workflow Rules
*   **Adding a New Feature (e.g., a new order type):**
    1.  Define the schema in `vps_bridge/src/schemas/`.
    2.  Update the validator in `vps_bridge/src/schemas/validator.ts`.
    3.  Create the corresponding Dart model in `android_app/lib/core/models/`.
    4.  Implement the parsing and execution logic in `mt5_ea/BridgeEA.mq5`.
*   **Testing:** Always write or update corresponding tests in `android_app/test/` when modifying Dart logic.
*   **Wire audit:** after touching a schema, `relay.ts`, `websocket_service.dart` or EA dispatch, run `python scripts/check_wiring.py --all` (see the `wire-command` skill).
*   **Security:** Respect the HMAC signing (`hmac_signer.dart` / `canonicalJson.ts`). Do not bypass authentication protocols.
*   **Versioning:** Each component carries its own static version constant. **Bump the constant(s) for every component you change** in the same commit as the change — patch for a fix, minor for a new feature/schema field, major for a breaking wire-protocol change:
    *   `vps_bridge/package.json` (`"version"`) — keep `vps_bridge/src/config.ts`'s `BRIDGE_VERSION` in sync with it (logged at startup in `src/index.ts`).
    *   `mt5_ea/BridgeEA.mq5` (`#property version "x.xx"`, MQL5-native two-digit form).
    *   `android_app/pubspec.yaml` (`version: x.y.z+build`) — bump the build number (after the `+`) on every release too. Keep `lib/core/app_version.dart` in sync (`test/app_version_test.dart`), and add a `lib/core/help/whats_new.dart` entry for a new minor version (`test/whats_new_test.dart`).
