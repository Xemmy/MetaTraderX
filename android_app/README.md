# android_app

Flutter foundation for the MetaTraderX mobile dashboard: connects to `vps_bridge`
over WSS, signs every outgoing message with HMAC-SHA256, and previews risk-based
lot sizing before an order is sent.

## Structure (Clean Architecture)

```
lib/
  core/
    config/      # AppConfig (dart-define driven, no hardcoded secrets)
    security/    # canonical JSON + HMAC signer + nonce generator
    network/     # WebSocketService (connect/reconnect/heartbeat, signed sends)
    models/      # wire types mirroring vps_bridge's JSON schemas
    utils/       # RiskCalculator, TrancheSplitter
  features/
    dashboard/
      state/       # DashboardState + DashboardNotifier (Riverpod)
      providers/   # wires WebSocketService into the notifier
      screens/     # DashboardScreen
      widgets/     # mode toggle, profile/risk selectors, tranche preview
```

## Running

Secrets are never hardcoded — pass them at run/build time:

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
