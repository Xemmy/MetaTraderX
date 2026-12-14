---
name: metatraderx
description: Project knowledge for the MetaTraderX trade-manager ecosystem (Flutter Android app <-> Node/TypeScript vps_bridge <-> MQL5 BridgeEA on MetaTrader 5). Use this whenever a question or change touches any part of the project - how something works, where code lives, what a command/strategy/guard does, deployment and VPS operations, adding accounts/terminals, headless MT5, JWT/HMAC security, risk limits, versioning, tests/CI, or "can it do X?" capability questions - even if the user names only one file or one tier. For adding/changing a WebSocket message type, also load the wire-command skill.
---

# MetaTraderX: project map

A trader's phone controls MetaTrader 5 accounts running on a Windows VPS:

```
Android app  <--WSS/TLS + JWT handshake + per-message HMAC-SHA256-->  vps_bridge  <--TCP 127.0.0.1:5555, newline JSON-->  BridgeEA.mq5 (one per MT5 terminal)
(android_app/, Flutter)                                              (vps_bridge/, Node >=20, TS)                          (mt5_ea/, MQL5)
```

- **android_app/**: monitoring and manual control. It signs every command, sizes lots, previews risk, does copy trading, and has an assistant tab.
- **vps_bridge/**: the hub. It handles auth, schema validation, pre-trade risk guards, routing to one terminal or many, telemetry caching and replay, symbol mapping, and terminal provisioning. It also answers some reads itself: regime, structure, symbols, news, assistant and trade history.
- **mt5_ea/**: the execution engine. It runs orders (A/B/C tranches), strategies (Grid X, VWAP Z, Night Scalp N, Swing S, Max Lot Ladder), basket tools, Rescue Hedge, Profit Cycle, manual-trade guards and the equity kill-switch.

Current versions: read `vps_bridge/package.json` `"version"` (kept equal to `BRIDGE_VERSION` in `vps_bridge/src/config.ts`), `#property version` in `mt5_ea/BridgeEA.mq5`, and `version:` in `android_app/pubspec.yaml`.

## Rules that always apply (from CLAUDE.md)

1. **No invented APIs.** Look up the real MQL5 function, Dart widget or TS type in the workspace before using it.
2. **MQL5 is not C++ and not MQL4.** Don't use the STL or `<iostream>`. Trading goes through `OrderSendAsync`/`OrderSend` with a `ZeroMemory`'d `MqlTradeRequest`. Check every return value and `GetLastError()`. The codebase uses no `CTrade` and no DLL imports.
3. **Schemas are the source of truth.** `vps_bridge/src/schemas/*.schema.ts` + `validator.ts` + `types.ts` define the wire. A field goes into the schema first, then the Dart model in `android_app/lib/core/models/`, then the EA parser. Use the **wire-command** skill for this.
4. **Safety first in trading code.** No order goes out without a stop loss (bridge and EA enforce this independently). Respect `InpMaxLotCap`, the kill-switch and the guards. A live tuning change may only *refuse* future actions, never open or close positions.
5. **Bump versions in the same commit** for every component you change: patch for a fix, minor for a feature or new field, major for a breaking wire change. The pubspec build number (`+N`) always goes up.
6. **Don't bypass HMAC/JWT.** Signing must stay byte-identical between `hmac_signer.dart` and `canonicalJson.ts`/`hmac.ts`. Reference vectors are pinned on both sides.

## Where to look

| You need… | Read | Key source |
|---|---|---|
| End-to-end data flow, routing, ACK semantics, caching/replay | [references/architecture.md](references/architecture.md) | `vps_bridge/src/relay.ts`, `src/ws/wsServer.ts`, `src/tcp/tcpBridge.ts` |
| Bridge modules, env config, guards, npm scripts, tests | [references/vps_bridge.md](references/vps_bridge.md) | `vps_bridge/src/`, `.env.example`, `src/config.ts` |
| EA structure, lifecycle, magic numbers, persistence, inputs, desk-check | [references/mt5_ea.md](references/mt5_ea.md) | `mt5_ea/BridgeEA.mq5`, `*.mqh`, `MagicBands.mqh` |
| What each strategy/tool does and its risk limits | [references/strategies.md](references/strategies.md) | `StrategyXGrid.mqh`, `StrategyZ_VWAP.mqh`, `docs/STRATEGY_PLAYBOOK.md` |
| Flutter app layout, state, tests, release | [references/android_app.md](references/android_app.md) | `android_app/lib/`, `android_app/test/` |
| JWT vs HMAC, tokens, TLS, IP allowlist, secrets | [references/security.md](references/security.md) | `src/security/*.ts`, `scripts/issue-token.ts` |
| VPS setup, deploy/restart scripts, headless MT5, adding accounts | [references/operations.md](references/operations.md) | `vps_bridge/scripts/`, `mt5_ea/scripts/`, `scripts/deploy-all.ps1` |
| Capability Q&A, known gaps, open roadmap items | [references/faq.md](references/faq.md) | `next.md`, `docs/*_PLAN.md` |

The full long-form docs are `README.md` (setup), `vps_bridge/README.md` (protocol plus every bridge feature), `mt5_ea/README.md` (every EA command and trading-model detail, about 2100 lines, so grep it) and `android_app/README.md`. When a reference file and the code disagree, trust the code and say so.

## Commands

```bash
# Bridge
cd vps_bridge && npm install && npm run typecheck && npm run lint && npm test
npm run build && npm start            # or: npm run supervise (restart-on-crash + EA control panel)
npm run issue-token -- --sub my-phone [--days 365] [--accounts 123,456]

# EA (no MQL5 compiler in CI or in cloud sessions; compile in MetaEditor on Windows)
python3 mt5_ea/scripts/test_deskcheck.py
python3 mt5_ea/scripts/deskcheck.py mt5_ea/*.mqh mt5_ea/*.mq5

# App
cd android_app && flutter pub get && flutter analyze && flutter test

# Protocol wiring check
python3 .claude/skills/wire-command/scripts/check_wiring.py --carries <field>
```

CI (`.github/workflows/`): `vps-bridge-ci.yml` and `mt5-ea-ci.yml` run on PRs and on pushes to `main` and the dev branch. `flutter-ci.yml` runs on PRs. `android-apk.yml` publishes a prerelease APK on pushes to `claude/trade-manager-ecosystem-ydk7np` that touch `android_app/**`.

## How to work in this repo

- **Before claiming a capability exists, grep for it.** Many plausible features are deliberately absent, such as changing the chart symbol at runtime, true headless MT5, and per-token revocation. See `references/faq.md`.
- **Changing a message type?** Use the wire-command skill. A change that lands in one tier only fails silently: the old bridge `dist/` gives `INVALID_ENVELOPE`, and an unknown type in the EA is dropped.
- **Changing EA code?** Run the desk-check and tell the user it still needs a MetaEditor compile and a demo or Strategy Tester run. You can't verify compilation here.
- **Changing Dart?** Add or update tests in `android_app/test/`. Flutter may not be installed in the session, so say so if you couldn't run them.
- **Risk-guard changes** need boundary tests (see `vps_bridge/test/*Guard*.test.ts`) and must keep "fail open on missing data" vs "fail closed" exactly as documented for that guard.

## Verify commands (Windows; PowerShell)

```
# bridge
cd vps_bridge; npm ci; npm run typecheck; npm run lint; npm run build; npm test
# wire audit (repo root)
python scripts/test_check_wiring.py; python scripts/check_wiring.py --all
# EA desk-check (no MetaEditor needed; it is not a compile)
python -I mt5_ea/scripts/test_deskcheck.py; python -I mt5_ea/scripts/deskcheck.py
# app (Flutter 3.35.5 at C:\tools\flutter\bin)
cd android_app; $env:Path = "C:\tools\flutter\bin;" + $env:Path; $env:NO_PROXY = "localhost,127.0.0.1"
flutter analyze; flutter test
python tool/ui_scan.py
```

`HTTP_PROXY` is set on this machine; without `NO_PROXY` every Flutter test fails with "Connection closed before test suite loaded".

Not verifiable without the right setup: anything on a device (no Android SDK here), EA compilation and live behaviour (needs MetaEditor and a demo terminal), GitHub Actions runs. Report these as untested.

Versioning: bump each component you change (CLAUDE.md "Versioning").

UI review findings and open backlog: `docs/UI_REVIEW_2026-12.md`.
