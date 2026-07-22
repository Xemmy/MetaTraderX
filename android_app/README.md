# android_app

Flutter foundation for the MetaTraderX mobile dashboard: connects to `vps_bridge`
over WSS, signs every outgoing message with HMAC-SHA256, and previews risk-based
lot sizing before an order is sent.

## Structure (Clean Architecture)

```
lib/
  core/
    config/      # AppConfig (dart-define driven dev defaults, no hardcoded secrets)
    settings/    # BridgeSettings + SettingsRepository (secure on-device storage)
    security/    # canonical JSON + HMAC signer + nonce generator
    network/     # WebSocketService (connect/reconnect/heartbeat, signed sends)
    models/      # wire types mirroring vps_bridge's JSON schemas
    utils/       # RiskCalculator, TrancheSplitter
  features/
    onboarding/
      screens/     # SetupScreen (first-run + reconfigure)
    dashboard/
      state/       # DashboardState + DashboardNotifier (Riverpod)
      providers/   # wires WebSocketService into the notifier
      screens/     # DashboardScreen
      widgets/     # mode toggle, broker badge, risk selector, tranche preview
```

## Account setup

On first launch (no bridge settings saved yet), the app shows a setup screen
where the user enters their `vps_bridge` WSS URL and shared HMAC secret once
-- stored in Android Keystore-backed secure storage via
`flutter_secure_storage`, not `--dart-define` (see `core/settings/`). This is
what makes a built release APK actually configurable by an end user, since
`--dart-define` flags only exist at compile time. Reconfigure later via the
settings icon on the dashboard's app bar; saving reconnects the socket
automatically.

The broker profile (Exness/FTMO/JustMarkets) is *not* selected manually --
it's auto-detected from the MT5 EA's `ACCOUNT_INFO.broker` field once
connected (`BrokerProfile.fromAccountCompany`), shown as "Waiting for
account..." until then.

## Running (development)

`--dart-define` values are dev-convenience fallbacks/pre-fill values for the
setup screen, not secrets baked into a shipped build:

```bash
flutter run \
  --dart-define=WSS_URL=wss://your-vps:8443 \
  --dart-define=HMAC_SECRET=<shared secret, matches vps_bridge's .env> \
  --dart-define=ALLOW_INSECURE_CERTIFICATES=true   # dev only, self-signed certs
```

## Verifying

```bash
flutter analyze
flutter test
```

`test/hmac_signer_test.dart` includes a signature computed independently by
`vps_bridge`'s Node implementation as a reference vector, to catch any drift
between the two HMAC/canonicalization implementations.

## Notes

- `WebSocketService` uses `IOWebSocketChannel` with `pingInterval` set to the
  same 3s cadence as `vps_bridge`'s heartbeat, so a dead connection is
  detected automatically in both directions; on drop it reconnects with
  exponential backoff (1s up to 15s).
- `RiskCalculator` and `TrancheSplitter` are pure functions with no Flutter
  dependency — safe to unit test and reuse from the auto-strategy engine
  later.
- The Tranche Breakdown Preview card takes its stop-loss/tick-value inputs
  locally (order-specific, not part of the account snapshot) purely for
  previewing the split; it doesn't place an order.
