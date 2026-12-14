---
name: wire-command
description: Wire a message type end-to-end across the MetaTraderX tripartite stack (vps_bridge TypeScript schemas -> Flutter app -> MQL5 EA). Use this whenever work touches the WebSocket protocol - adding a new command or EA broadcast, adding/removing a field on an existing payload, renaming a wire type, or debugging a command that ACKs green but never reaches MT5. Trigger it even when the user names only one tier ("add a CLOSE_SYMBOL command", "make the EA report spread history", "add a maxSlippage field to EXECUTE_ORDER", "the app sends it but nothing happens"), because a change that lands in one tier and not the others is the failure mode this skill exists to prevent.
---

# Wiring a message type across the stack

A wire type is not one file. It is a registration spread across three
codebases that must agree exactly, and the compiler only guards part of it.
`CLAUDE.md` describes this as four steps; in practice a single app->EA
command touches around a dozen places, and two of the most important ones
fail **silently** when you forget them.

Your job is to land every touch point for the direction the message actually
travels, then prove it with the repo's own checks.

## Step 0: check whether the wire already carries it

Do this before anything else. The most expensive outcome of a checklist is
following it correctly for a change that never needed making — you end up with
a second channel carrying data the first one already delivers, and now two
places can disagree.

```bash
python3 .claude/skills/wire-command/scripts/check_wiring.py --carries spreadPoints
```

It reports which existing payloads already carry the field (and whether they
are EA->app broadcasts), which files in the app already read it, and every
envelope type the EA currently emits. Exit 0 means nothing carries it yet and
you should continue; exit 1 means something already does, and you should stop.

A real case this skill got wrong before the check existed: *"make the EA
broadcast the live spread for each subscribed symbol."* It reads like a new
broadcast, and the checklist below will happily build one. But
`TickPayload.spreadPoints` (`types.ts`) already exists, `SendTickUpdate(symbol,
bid, ask, spreadPoints)` already fires on the chart tick, on subscribe, and on
every quote change, and `command_bar_screen.dart` already renders
`Spread: ${tick.spreadPoints}`. The correct change was app-side only — nothing
to add to the protocol at all.

So: if the data already flows, stop here and work in the app. Only when nothing
on the wire carries it do you continue to Step 1. Say in your summary which of
the two it was, so the reader knows the question was asked.

## Step 1: classify the direction first

Everything downstream depends on this, and getting it wrong produces code
that looks right and is structurally wrong. Read the payload's purpose and
pick one:

| Kind | Direction | Who acts on it | Telltale |
|---|---|---|---|
| **command** | app -> bridge -> EA | The EA executes something | Trader presses a button; MT5 does work |
| **broadcast** | EA -> bridge -> app | The app displays something | EA reports state on a cadence or on an event |
| **request** | app -> bridge -> *(stops)* | The bridge answers from cache | `GET_*` / read-only analysis, MT5 has nothing to add |

The distinction is load-bearing, not cosmetic. A **broadcast is not part of
`MessageType`, `payloadValidators`, or the envelope enum at all** — nothing
sends it upstream, so validating it as an inbound command is meaningless.
`types.ts` marks every one of these with a comment saying so ("EA->bridge->app
only ... not part of MessageType/payloadValidators"); follow that convention
so the next reader knows why the type is absent from the validator.

A **request** is registered like a command but deliberately omitted from
`forwardedToEa` — `wsServer.ts` answers it and returns before the relay ever
sees it. `relay.ts` documents which types this covers and why; if you add
another, extend that comment rather than leaving a silent gap.

`REQUEST_STRUCTURE_ANALYSIS` is the instructive exception: read-only, yet
forwarded, because a re-run on a different preset reads timeframes the bridge
never cached. Cache-answerable is the test, not read-only-ness.

## Step 2: work the touch points for that kind

`scripts/check_wiring.py` is the source of truth for what is registered and
what is missing — run it rather than grepping by hand:

```bash
python3 .claude/skills/wire-command/scripts/check_wiring.py MY_NEW_TYPE --kind command
python3 .claude/skills/wire-command/scripts/check_wiring.py --all   # audit every existing type for drift
```

Run it early (to see the empty checklist), and again at the end (to prove
it's full). It reports each registration point as OK/MISSING/n-a and exits
non-zero while anything required is unmet.

### command (app -> EA)

| # | File | What to add | If you skip it |
|---|---|---|---|
| 1 | `vps_bridge/src/schemas/<name>.schema.ts` | New file, `$id: "MY_TYPE"`, `additionalProperties: false` | Payload is unvalidated |
| 2 | `vps_bridge/src/schemas/types.ts` | `\| "MY_TYPE"` in the union + a `MyTypePayload` interface | — |
| 3 | `vps_bridge/src/schemas/validator.ts` | import + `MY_TYPE: ajv.compile(...)` | **tsc catches this** — `Record<MessageType, ...>` forces it |
| 4 | `vps_bridge/src/schemas/envelope.schema.ts` | Add to the `type` enum | **Silent:** envelope validation rejects every send as an invalid type |
| 5 | `vps_bridge/src/relay.ts` | Add to `forwardedToEa` | **Silent and worst:** validates fine, ACKs `delivered: true`, never reaches MT5 |
| 6 | `vps_bridge/test/<name>Schema.test.ts` | Field rules + `expect(forwardedToEa).toContain("MY_TYPE")` | The two silent failures above stay invisible |
| 7 | `android_app/lib/core/network/websocket_service.dart` | `sendMyType(...)` calling `_sendSigned('MY_TYPE', ...)` | App can't send it |
| 8 | `android_app/lib/core/utils/wire_labels.dart` | `'MY_TYPE': 'Past-tense phrase'` in `_ackLabels` | Trader sees a raw `MY_TYPE` token in the ACK toast |
| 9 | `mt5_ea/BridgeEA.mq5` | `else if(type == "MY_TYPE")` branch extracting `payload`, calling a handler | EA ignores the command |
| 10 | `mt5_ea/<Module>.mqh` | `HandleMyType(const string &payloadJson)` | — |
| 11 | `mt5_ea/README.md` | Document the command under its owning module | — |

Steps 4 and 5 are why this skill exists. Both compile cleanly, both pass
type-checking, and both produce a green confirmation on the trader's phone
for a command that did absolutely nothing. That is the most expensive bug
this pipeline can produce, which is why every schema test in `vps_bridge/test/`
asserts `forwardedToEa` membership — copy that test, always.

### broadcast (EA -> app)

Skip 1, 3, 4, 5, 6, 7, 8 — there is no inbound validation for a type nobody
sends upstream.

| # | File | What to add |
|---|---|---|
| 1 | `vps_bridge/src/schemas/types.ts` | `MyThingPayload` interface **only**, with the "EA->bridge->app only" comment |
| 2 | `mt5_ea/<Module>.mqh` | `SendMyThing()` building JSON via `StringFormat` + `SendLine(BuildEnvelope("MY_THING", payload))` |
| 3 | `android_app/lib/core/models/message_type.dart` | `myThing('MY_THING')` enum member with a doc comment |
| 4 | `android_app/lib/core/models/my_thing.dart` | Model with `fromJson`, tolerant of absent optional fields |
| 5 | `android_app/test/my_thing_test.dart` | Parse test, including the older-EA-build case |

Decide explicitly whether `wsServer.ts` should **cache and replay** it to
newly connecting clients. Point-in-time events (a cycle finished, a rescue
ended) must not be replayed — a client connecting an hour later would render
a stale event as news. Current state (`ACCOUNT_INFO`, `MARKET_REGIME`,
`EMERGENCY_HALT`) is cached precisely so a fresh client is correct
immediately. Say which one it is in the payload's doc comment.

### request (bridge-answered)

Same as **command**, except: omit it from `forwardedToEa` (and extend that
constant's explanatory comment to cover the new type), and implement the
answer in `vps_bridge/src/ws/wsServer.ts`, replying point-to-point to the
requesting socket rather than broadcasting. The reply itself is a
**broadcast**-shaped type — wire it accordingly.

## Step 3: honour the house conventions

These are visible in every existing file; matching them is most of what makes
a change look native here.

**Naming.** Wire types are `SCREAMING_SNAKE`. Payload fields are `camelCase`.
Schema files are `camelCase.schema.ts` named after the type
(`SET_BASKET_TARGET` -> `setBasketTarget.schema.ts`), exporting
`setBasketTargetSchema`. Dart models are `snake_case.dart`.

**Comment the why, not the what.** This codebase's defining habit is that
every non-obvious field carries the reasoning behind it — read
`types.ts`'s `marginMode` or `BasketStatusPayload.totalFloatingPnl` before
writing your own. A field whose comment only restates its name has not been
documented. Specifically, record:

- Why a field is **optional**. Almost always: an older EA build predates it
  and must keep parsing. Say that.
- The **failure stance** when a value is unknown. The repo splits these
  deliberately: risk guards *fail open* (an unknown reading shouldn't refuse
  the trader's orders), while controls that would fire an unpredictable trade
  command *fail closed* (`marginMode` hides the hedge control when unknown).
  Pick one on purpose and write down which and why.
- What the field must **never** be used for, when that matters — `types.ts`
  explicitly warns against turning the advisory structure map into a trade
  gate, and against reusing BUY/SELL vocabulary for non-execution payloads.

**Constrain the schema properly.** `additionalProperties: false` on every
payload; bound every number that has a sane range. Ranges are a safety
control, not decoration: `percent` is `exclusiveMinimum: 0, maximum: 100`
because 0% is a no-op and >100% is meaningless. Where a bound is a usability
ceiling rather than a safety limit, say so in the test name — the repo
already does this ("a usability ceiling, not a safety one").

**Never broadcast a ticket.** A payload naming a `ticket` must be routed to a
single account; a ticket number means nothing on another terminal, and
broadcasting it would act on an unrelated trade. `websocket_service.dart`
omits the `broadcast` parameter entirely on those methods rather than
defaulting it to false — copy that, so the mistake is unrepresentable.

**MQL5 is not C++.** Only MQL5 built-ins and the EA's own helpers. The JSON
helpers that exist are exactly these — do not invent others:

```
bool JsonExtractString(const string json, const string key, string &out)
bool JsonExtractNumber(const string json, const string key, double &out)
bool JsonExtractBool(const string json, const string key, bool &out)
bool JsonExtractObject(const string json, const string key, string &out)
bool JsonExtractStringArray(const string json, const string key, string &out[])
bool JsonExtractObjectArray(const string json, const string key, string &out[])
string JsonEscape(string s)
```

Note `JsonExtractNumber` yields a `double` — integers and tickets come back
as doubles and are cast (`ulong ticket = (ulong)ticketField;`). Handlers
validate defensively and refuse by logging and returning, never by throwing:
`Print("BridgeEA: MY_TYPE rejected - <reason>: ", payloadJson); return;`.
Re-validating EA-side is not redundant with the bridge schema — the EA also
serves reconnects and must not trust that every frame passed a current
bridge. After any execution attempt, check the result and `GetLastError()`.

See `references/templates.md` for copy-ready skeletons of each file in each
direction, drawn from the existing code.

## Step 4: verify, then version

Run what the change touched:

```bash
cd vps_bridge && npm run typecheck && npm test
cd android_app && flutter test
python3 .claude/skills/wire-command/scripts/check_wiring.py MY_TYPE --kind command
```

MQL5 has no compiler here, so the EA side is desk-checked: confirm the
handler name in the dispatch branch actually exists, that every
`JsonExtract*` key matches the schema's field name character-for-character,
and that the `#property version` moved.

Then bump the version of **every component you touched**, in the same commit
(`CLAUDE.md`): `vps_bridge/package.json` kept in sync with `BRIDGE_VERSION`
in `src/config.ts`; `mt5_ea/BridgeEA.mq5`'s `#property version` in MQL5's
two-digit form; `android_app/pubspec.yaml`'s `version: x.y.z+build`
including the build number. A new type is a minor bump; a renamed or removed
field is a major one, because an EA build in the field will still be sending
the old shape.

## When something ACKs but nothing happens

This is the signature of a missing registration, and it has a short
differential. Check in this order:

1. `forwardedToEa` — missing entry means the bridge reports success and drops
   the command. By far the most common cause.
2. The `BridgeEA.mq5` dispatch branch — present in the relay but with no
   `else if` arm, so the EA reads the frame and ignores it.
3. A field-name mismatch between the schema and the handler's `JsonExtract*`
   key — the command arrives, the extract fails, the handler logs a rejection
   and returns. The MT5 Experts log has the answer.

`check_wiring.py --all` catches the first two across every existing type.

## Two audit scripts

- `python scripts/check_wiring.py --all` (repo root) is the CI audit. CI, `CLAUDE.md` and the post-edit hook in `.claude/hooks/post_edit_check.py` run it.
- `.claude/skills/wire-command/scripts/check_wiring.py` is the deeper per-type and `--carries FIELD` tool described above.
