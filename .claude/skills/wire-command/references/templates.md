# Copy-ready templates

Skeletons for each file, matching the conventions already in the repo. Read
the nearest real neighbour too — `scaleOut.schema.ts` and `reducePosition`
are the smallest complete examples of a command; `GRID_CYCLE` is the
smallest complete broadcast.

Placeholders: `MY_TYPE` (wire name), `myType` (camelCase), `MyType`
(PascalCase), `my_type` (snake_case).

## Contents

- [Command: app -> EA](#command-app---ea)
- [Broadcast: EA -> app](#broadcast-ea---app)
- [Request: bridge-answered](#request-bridge-answered)

---

## Command: app -> EA

### 1. `vps_bridge/src/schemas/myType.schema.ts`

```ts
/**
 * What this command does, in a sentence or two -- and crucially what it
 * does NOT do, where that could be misread. Note anything the EA derives
 * itself rather than accepting from the wire, and why that matters.
 */
export const myTypeSchema = {
  $id: "MY_TYPE",
  type: "object",
  additionalProperties: false,
  required: ["ticket"],
  properties: {
    ticket: { type: "integer", exclusiveMinimum: 0 },
    /** A bound is a safety control: 0 is a no-op and >100 is meaningless. */
    percent: { type: "number", exclusiveMinimum: 0, maximum: 100 },
  },
} as const;
```

Deriving a value EA-side instead of accepting it is a real safety technique
here, not a style choice — `rescueHedge.schema.ts` deliberately has no `side`
or `volume` so that no wire message can ask the EA to add to the losing side.
Reach for it whenever a field could be weaponised by a malformed frame.

### 2. `vps_bridge/src/schemas/types.ts`

Add to the union (keep it grouped with related commands, not appended
blindly), then add the payload interface:

```ts
export interface MyTypePayload {
  ticket: number;
  /**
   * Optional because an EA build older than this field must keep parsing.
   * Absent means <the explicit fallback behaviour>, never "unknown, guess".
   */
  percent?: number;
}
```

### 3. `vps_bridge/src/schemas/validator.ts`

```ts
import { myTypeSchema } from "./myType.schema";
// ...in payloadValidators:
  MY_TYPE: ajv.compile(myTypeSchema),
```

### 4. `vps_bridge/src/schemas/envelope.schema.ts`

Add `"MY_TYPE",` to the `type` enum. Omitting it rejects every send as an
invalid type — the schema is never even consulted.

### 5. `vps_bridge/src/relay.ts`

Add `"MY_TYPE",` to `forwardedToEa`. Omitting it makes the bridge report
success for a command that never left the building.

### 6. `vps_bridge/test/myTypeSchema.test.ts`

```ts
import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";
import { forwardedToEa } from "../src/relay";

const ok = (payload: Record<string, unknown>) => validatePayloadForType("MY_TYPE", payload).valid;

describe("MY_TYPE", () => {
  it("accepts the signed envelope", () => {
    expect(
      validateEnvelopeShape({
        type: "MY_TYPE",
        timestamp: 1_700_000_000_000,
        nonce: "abcdefgh1234",
        signature: "a".repeat(64),
        payload: { ticket: 12345 },
      }).valid,
    ).toBe(true);
  });

  it("is actually forwarded to the EA", () => {
    // A MessageType can be added, validated, and still silently dropped if
    // it never reaches forwardedToEa -- tsc cannot catch that.
    expect(forwardedToEa).toContain("MY_TYPE");
  });

  it("requires a positive ticket", () => {
    expect(ok({ ticket: 12345 })).toBe(true);
    expect(ok({ ticket: 0 })).toBe(false);
    expect(ok({})).toBe(false);
  });

  it("rejects unknown properties", () => {
    expect(ok({ ticket: 12345, nonsense: true })).toBe(false);
  });
});
```

Name each `it` after the rule and its reason, the way the existing tests do
("bounds spreadMult to [0, 20] -- a usability ceiling, not a safety one").
The test names are where a future reader learns which bounds are safety
limits and which are ergonomics.

### 7. `android_app/lib/core/network/websocket_service.dart`

```dart
/// Signs and sends a MY_TYPE envelope. Always routed to a single account --
/// a ticket number means nothing on another terminal, so this must never be
/// broadcast.
bool sendMyType(Map<String, Object?> payloadJson, {String? accountId}) {
  return _sendSigned('MY_TYPE', payloadJson, accountId: accountId);
}
```

Only add `bool broadcast = false` for a command that is genuinely safe to
fan out across every terminal (a symbol-scoped or account-wide action). Any
payload naming a ticket omits the parameter entirely, so broadcasting it is
not expressible.

### 8. `android_app/lib/core/utils/wire_labels.dart`

```dart
'MY_TYPE': 'Position trimmed',
```

Short past-tense phrase describing the outcome, not a restatement of the
command name. If one type covers several outcomes (an `enabled: true/false`
toggle, a multi-mode command) use one mode-neutral label — the ACK carries no
payload to tell them apart, and a specific guess would be wrong half the
time. Add the type to the list in `android_app/test/wire_labels_test.dart`.

### 9. `mt5_ea/BridgeEA.mq5` — dispatch

Add to the `else if` chain, matching the surrounding arms exactly:

```mql5
else if(type == "MY_TYPE")
{
   string payload;
   if(!JsonExtractObject(line, "payload", payload))
   {
      Print("BridgeEA: MY_TYPE missing payload object: ", line);
      return;
   }
   HandleMyType(payload);
}
```

### 10. `mt5_ea/<Module>.mqh` — handler

Put it in the module that owns the concept (`BasketManager.mqh` for
basket/position commands, `StrategyXGrid.mqh` for grid commands,
`RescueHedge.mqh`, `ProfitCycle.mqh`).

```mql5
//+------------------------------------------------------------------+
//| MY_TYPE: one line on what it does.                                 |
//|                                                                    |
//| Explain any non-obvious safety stance here -- which tickets it may  |
//| touch, what it refuses and why.                                     |
//+------------------------------------------------------------------+
void HandleMyType(const string &payloadJson)
{
   double ticketField, percent;
   if(!JsonExtractNumber(payloadJson, "ticket", ticketField) || ticketField <= 0)
   {
      Print("BridgeEA: MY_TYPE rejected - missing/invalid ticket: ", payloadJson);
      return;
   }
   if(!JsonExtractNumber(payloadJson, "percent", percent) || percent <= 0 || percent > 100)
   {
      Print("BridgeEA: MY_TYPE rejected - percent must be in (0, 100]: ", payloadJson);
      return;
   }

   ulong ticket = (ulong)ticketField;
   if(!PositionSelectByTicket(ticket))
   {
      PrintFormat("BridgeEA: MY_TYPE #%I64u refused - no such open position", ticket);
      return;
   }

   // Scope check: the EA must not act on positions outside the trader's
   // configured Basket Command Scope unless a rescue has adopted them.
   long magic = (long)PositionGetInteger(POSITION_MAGIC);
   if(!IsCommandableMagic(magic) && !IsRescueAdoptedTicket(ticket))
   {
      PrintFormat("BridgeEA: MY_TYPE #%I64u refused - outside the %s basket command scope (magic %d)",
                  ticket, BasketScopeName(), magic);
      return;
   }

   // ...do the work, checking the result and GetLastError() on any
   // execution attempt.
}
```

Every guard logs the reason and returns. A handler that fails quietly leaves
the Experts log as the only diagnostic, and it needs to actually say why.

---

## Broadcast: EA -> app

No schema, no validator entry, no envelope enum member, no `forwardedToEa` —
nothing sends this upstream.

### 1. `vps_bridge/src/schemas/types.ts`

```ts
/**
 * EA->bridge->app only (mt5_ea/<Module>.mqh's SendMyThing), not
 * app-originated -- not part of MessageType/payloadValidators. Say when it
 * fires, and whether the bridge caches and replays it to newly connecting
 * clients (current state) or not (a point-in-time event).
 */
export interface MyThingPayload {
  deployId: string;
  count: number;
  timestamp: number;
}
```

### 2. `mt5_ea/<Module>.mqh` — sender

```mql5
void SendMyThing(int idx)
{
   string payload = StringFormat(
      "{\"deployId\":\"%s\",\"count\":%d,\"timestamp\":%d}",
      JsonEscape(g_things[idx].deployId), g_things[idx].count, EpochMillis());
   SendLine(BuildEnvelope("MY_THING", payload));
   EALog(StringFormat("BridgeEA: my thing %s - count %d", g_things[idx].deployId, g_things[idx].count));
}
```

`JsonEscape` every string interpolated into the JSON. Use
`DoubleToString(value, 2)` for money and `%d` with `EpochMillis()` for
timestamps, matching the existing senders.

### 3. `android_app/lib/core/models/message_type.dart`

```dart
/// What this reports and when the EA sends it (Module.mqh's SendMyThing).
/// Note whether the bridge caches and replays it on connect.
myThing('MY_THING'),
```

### 4. `android_app/lib/core/models/my_thing.dart`

```dart
/// Mirrors vps_bridge's MyThingPayload (src/schemas/types.ts).
class MyThing {
  const MyThing({required this.deployId, required this.count, required this.timestamp});

  final String deployId;
  final int count;
  final DateTime timestamp;

  /// Tolerant of fields an older EA build omits -- absent must mean the
  /// documented fallback, never a crash and never a guess.
  static MyThing? fromJson(Map<String, Object?> json) {
    final deployId = json['deployId'];
    if (deployId is! String || deployId.isEmpty) return null;
    ...
  }
}
```

### 5. `android_app/test/my_thing_test.dart`

Cover the happy path, a payload from an older EA build with the optional
fields absent, and a malformed payload. The older-build case is the one that
actually breaks in the field.

---

## Request: bridge-answered

Wire it exactly like a **command** for steps 1–4 and 7 (schema, union,
validator, envelope enum, app send method), then:

- **Do not** add it to `forwardedToEa`. Extend that constant's doc comment to
  explain why the new type is answered locally — the comment is the only
  place that distinction is recorded.
- Answer it in `vps_bridge/src/ws/wsServer.ts`, from the relevant per-account
  cache, replying point-to-point to the requesting socket. Do not broadcast:
  the answer is for the client that asked.
- Wire the **reply** type as a broadcast (a `types.ts` interface plus a Dart
  `MessageType` member and model).
- Echo the requested `symbol` (or a `requestId`) on the reply, so a reply
  arriving after the trader switched context can be discarded app-side rather
  than rendered against the wrong instrument.
- Report freshness honestly: the existing snapshot replies carry `asOfMs`,
  `ageMs` and a `stale` flag, and an `available: false` case for "no data
  cached yet" so the app renders an absence instead of another symbol's
  numbers or a zero.
