# Profit Cycle, Zone Exhaustion Guard and Rescue Hedge — a usability pass

> **Status: Commit 1 IMPLEMENTED (Parts 1, 2, 4a, 4b) — app-only.** Rename, the new panel lines,
> rejection surfacing, and the confirm-dialog fixes are in `android_app/lib` and
> `android_app/test`, with `pubspec.yaml` bumped to `1.3.0+5`.
>
> **Commit 2 IMPLEMENTED (Parts 3, 4c, 4d, 4e) — EA, wire and app.**
>
> - **Part 3:** `StrategyXGrid.mqh` gained `SendGridZoneStatus()` (new `GRID_ZONE_STATUS` broadcast,
>   sent on the same cadence as `RESCUE_STATUS`/`PROFIT_CYCLE_STATUS`), carrying each grid level's
>   `rearmCount`/`maxRearms`/`isExhausted`. The grid card now shows "N of M levels exhausted" and
>   disables-and-relabels "Reset Zone" (to "Reset N/A", with a tooltip) when nothing is exhausted,
>   following the same pattern the Rescue button already used on a netting account. Per-level detail
>   renders as chips inside the existing "Grid Controls" expand.
> - **Part 4c:** `HandleResetZone` now also sends a one-shot `RESET_ZONE_RESULT` (`deployId`, `level`,
>   `resetCount`), and the app shows the real outcome ("Reset 2 exhausted levels" / "No levels were
>   exhausted -- nothing to reset") instead of the unconditional "Zone guard reset" ack text.
> - **Part 4d:** `RescueFinish`/`ProfitCycleFinish` now additionally send a one-shot terminal frame
>   (`RESCUE_ENDED` / `PROFIT_CYCLE_ENDED`) carrying `state` + `endReason`, sent *after*
>   `SendRescueStatus()`/`SendProfitCycleStatus()` in the same call so the existing "ended by
>   absence" behavior for un-updated EAs is untouched. The card shows a brief "Rescue completed:
>   target reached" / "Profit cycle ended: the scalp loss limit was reached" banner where the panel
>   used to just revert to buttons. `PC_STOPPING` stays intentionally unassigned -- see Open risks.
> - **Part 4e:** `ProfitCycleEvaluate`/`PcSubmitScalp` now set a `stallReason` field (cleared and
>   possibly re-set every tick) whenever ADX blocks entry, the kill-switch halts trading, M5
>   history/ATR isn't loaded, or the broker minimum blocks the scalp volume. Carried on
>   `PROFIT_CYCLE_STATUS` and rendered as a "Waiting: ..." line on the panel, hidden while empty.
>
> Versions bumped: `BridgeEA.mq5` `2.00` -> `2.01`; `vps_bridge` `0.4.1` -> `0.5.0` (`package.json`
> and `config.ts`'s `BRIDGE_VERSION` kept in sync); `android_app` `1.3.0+5` -> `1.4.0+6`.
>
> **App half since verified green by real CI -- EA half still is not.** This container has no
> MetaEditor and no Flutter SDK, so at the time these two commits landed neither had run against a
> real compiler. `vps_bridge`'s `npm run typecheck` and `npm test` (564 passing) were the only real
> compiler pass available then, since that half is pure TypeScript with no compiler gap.
>
> Both commits' own `android-apk.yml` runs in fact **failed** -- not from anything in this plan, but
> from a pre-existing `format_money_test.dart` syntax error (a bare `$` in a non-raw Dart string,
> read as a broken interpolation) that had crept in beforehand and broke `flutter analyze` for every
> commit until it was fixed (`docs/NEWS_FEED_PLAN.md`'s status header has the full account). Once
> that fix landed, `android-apk.yml` ran clean on this branch's `HEAD` -- **1125/1125 Flutter tests
> passing**, `flutter analyze` clean, release APK + AAB built -- which is a real compile/test pass
> over this plan's app-side code (`grid_zone_status`, `reset_zone`, `rescue_control`,
> `profit_cycle_control` test files included), not container guesswork. One genuine regression this
> uncovered and fixed along the way: `rescue_control_test.dart` asserted a fixed occurrence count for
> `-200.00` that this plan's own new "auto-aborts ... reaches -200.00" caption pushed from 2 to 3
> matches (`ac2c1f1`).
>
> **The EA half remains unverified by a real compiler.** No MetaEditor is available in CI or this
> container -- `mt5_ea/scripts/deskcheck.py` (added later by Phase 25, `docs/MQL5_DESKCHECK_PLAN.md`)
> now runs clean against this plan's `StrategyXGrid.mqh`/`BasketManager.mqh`/`BridgeEA.mq5` changes on
> every push, but a desk-check is a lint over source text, not a compile, and cannot substitute for
> one. A MetaEditor compile, then a demo-account run that forces a rejection, exhausts a zone level,
> and drives a rescue to both `TARGET_REACHED` and `LOSS_LIMIT` (Verification section below) are still
> outstanding before relying on this in a live/demo account.

## Context

The brief was "make Profit Cycling and Zone Recovery more usable." Tracing all three components
turned up something more specific than "the UI could be nicer."

**These features already compute, name and log almost everything a trader needs — and then throw
it away.** The explanatory writing in this app is genuinely good: the confirm dialogs, the flag
catalogue's worked examples, the `RescueHedge.mqh` "READ THIS FIRST" banner, the refusal to ever
use the word "reduce" toward a hedge. Comprehension is not the problem. The problem is that the
app goes **silent at exactly the moments that matter** — when the EA refuses, when nothing is
happening, and when something ends.

Three findings drive this plan. All three were verified directly, not inferred.

### 1. Refusals are completely invisible

The EA carries **nine** rescue rejection reasons and **nine** profit-cycle rejection reasons, all
written in plain English after a documented pass to stop leaking `Inp*` names at traders
(`mt5_ea/README.md:1099-1105`). Both reach the app. Both are parsed. Both are stored:

```dart
// dashboard_notifier.dart:1344-1349
// Surfaced rather than swallowed: the app's own hedging gate can
// only be as current as the last ACCOUNT_INFO it saw, so the EA's
// refusal is the authoritative one and the trader needs its reason.
_updateAccount(_resolveAccountId(accountId), (s) => s.copyWith(lastRescueRejection: rejection));
```

Then nothing reads them. `grep -rn "lastRescueRejection\|lastProfitCycleRejection" android_app/lib`
returns **twelve hits — notifier, state getter, and `AccountSnapshot` field/copyWith plumbing.
Zero widgets.** The comment says the trader needs the reason, and the reason is dropped on the
floor two lines later.

What that means in practice: **you tap "Start rescue", the dialog closes, and if the EA refuses,
nothing happens on screen at all.** No toast, no banner, no card. The position sits there
un-hedged and the app never says why. Same for Profit Cycle. `ProfitCycleRejectedPayload`'s
fallback string `'The EA refused the profit cycle.'` (`profit_cycle.dart:186`) is unreachable code.

### 2. Two confirm dialogs state numbers the app never checked

`rescue_arm_dialog.dart:102`:

```dart
'loss reaches -\$50 (InpRescueMaxLossMoney) -- adjustable in the '
```

A hardcoded string — while `EaRescueConfig.maxLossMoney`, the EA's real and live-tunable value, is
already parsed and sitting in app state. A trader who raises it to 200 in EA Tuning is then told
`-$50` by this dialog. It also leaks a compiled input name at the trader, which is precisely what
`mt5_ea/README.md:1099-1105` records a deliberate pass to stop doing.

`unmanaged_position_card.dart:558`:

```dart
final config = clampProfitCycleConfig();
```

Called with **no arguments**, so the dialog prints the Dart file's own defaults — including
`50.00` as the abort limit. The app never sends `maxScalpLossMoney`, so the EA actually uses
`InpProfitCycleMaxScalpLoss`. If the VPS operator set that to `0`, the dialog promises an
automatic stop **that does not exist**. And `0` meaning "you are the only stop" is flagged as the
entire safety story in four separate places — `ProfitCycle.mqh:84`, `startProfitCycle.schema.ts:64-68`
("the app has to say so rather than leaving it implied"), `profit_cycle_panel.dart:98-100`, and
`profit_cycle_calculator.dart:200-202`.

The panel gets this right at runtime. The dialog, which is where the decision is actually made,
does not.

### 3. Zone state is tracked, persisted, and never sent

The EA maintains `rearm_count`, `max_rearms` and `is_exhausted` for every grid level and
serializes all three — into `BuildGridLevelJson` (`StrategyXGrid.mqh:1415`), which feeds
`BuildGridDeployJson`, which is the **disk snapshot**. Nothing reaches the phone.

So **"Reset Zone" is a blind button.** You cannot see which levels are exhausted, how many, or how
close any level is to its cap. And when nothing is exhausted, the EA writes

```
RESET_ZONE - grid %d (%s) level %d was not exhausted, nothing to reset
```

to the MT5 Experts log on the VPS, while the phone shows the same cheerful `'Zone guard reset'`
toast (`wire_labels.dart:45`) it shows on success.

### Decisions locked

| Question | Decision |
|---|---|
| Which "Profit Cycle" | **Both** — and fix the name collision |
| Which "Zone" | **Both** — Zone Exhaustion Guard *and* Rescue Hedge |
| Focus | **Show state that already exists · Naming and discoverability · Honest feedback after acting** |

**Out of scope: previewing arithmetic before committing.** Worth recording anyway, because it is
a standing invitation to be misled: `computeShave` (60 lines, 22 tests) and `clampRescueConfig`
(50 tests behind it) have **no production caller at all** — `grep` finds only their definitions.
`clampRescueConfig`'s own docstring says it exists "so the confirm sheet shows the values that will
really be used rather than the ones that were asked for." That confirm sheet was never built.

---

## Part 1 — The name collision

"Profit Cycle" names two unrelated mechanisms:

| | What it is | Where the trader meets it |
|---|---|---|
| **A** | Runs scalps beside a losing position and spends the profit buying it back | Settings flag `show_profit_cycle`; the `Profit Cycle` button on a hand-opened position card |
| **B** | The Scalp Grid's target / give-back that banks a grid and recycles it | `'Profit Cycle (optional)'` on the Strategy X form (`strategy_x_grid_form.dart:605`); `'Profit Cycle percentages'` in Settings (`settings_tab.dart:286`); the per-category grid presets |

A trader who enables "Profit Cycle" in Settings (A) and then meets "Profit Cycle (optional)" on the
grid form (B) has no way to learn these are unrelated.

**Rename B. Keep A.** B is already called *Grid Cycle* everywhere below the UI — the wire type is
`GRID_CYCLE`, the model is `grid_cycle.dart`, the EA function is `GridCycleExitCheck`. The UI label
is the only thing out of step. Someone already sensed the problem and reached for a parenthetical:
the info sheet title reads `'Profit Cycle (Scalp Grid)'`, a disambiguation that only helps if you
already know there are two things to disambiguate.

Rename to **"Grid Cycle"** in `strategy_x_grid_form.dart`, `settings_tab.dart:286`,
`grid_preset_config.dart`'s doc comment, and `grid_preset_editor_sheet.dart`.

> **Widget tests match on these title strings.** `app_section_card.dart:109-111` documents that as
> load-bearing. Expect to update `grid_preset_test.dart`, `settings_tab_test.dart` and
> `dashboard_tab_test.dart`. Finish by grepping `'Profit Cycle'` across `lib/` and `test/` and
> confirming every surviving hit means A.

---

## Part 2 — Show what the EA already sends (app-only, no wire change)

### Rescue panel

`RESCUE_STATUS` carries 24 fields per rescue. `rescue_panel.dart` reads 17 accessors, several of
them derived (`isFrozen`, `progress`, `remaining`, `hasDeleveraged`). These wire fields are parsed
into `rescue_status.dart` and **never rendered**:

| Field | Why it matters |
|---|---|
| `hostFloating` / `hedgeFloating` | The panel shows only the combined `net`. Watching a frozen pair, you cannot see **which leg is where** — the most-wanted number in a hedge |
| `hostVolume` / `hedgeVolume` | With deleveraging on, `hostVolume` shrinks. The panel says "X lots retired for good" but never "you now hold Y" |
| `realizedHostPnl` | `rescue_status.dart:127-133` documents it at length as the number that keeps a shave honest |
| `creditBuffer` | Banked cash not yet large enough to buy a whole lot step — money in limbo, invisible |
| `hedgeTicket` | Without it you cannot find the hedge in MT5 |

Also: `hedgesOpened` renders as a bare count while `cycles` renders as `n/max`. `maxHedgesCeiling`
(default 12) is already in `EaRescueConfig`, and in a whipsaw it is the ceiling that **aborts
first**. Render it as a fraction too.

### Profit cycle panel

`scalpsOpened` is on the wire and in the model, never rendered. With `scalpsWon`/`scalpsLost` it is
the natural pace indicator — how much work has been done for the result on screen.

### Inherit the panels' existing discipline

Two rules already in force, and new lines must follow them:

- **Hide until non-zero.** `rescue_panel.dart` shows each conditional line only once it has
  something to say, rather than parking a zero (`android_app/README.md:855-861`).
- **Net cash effect leads shaved volume.** `profit_cycle_panel.dart:7-13` explains why: a cycle
  whose scalps lose money still accumulates shaved volume from its wins, so volume alone reads as
  progress while the account goes backwards. Do not add a line above it that reads as progress.

---

## Part 3 — Zone state on the wire (EA + schema + app)

The only part of this plan that needs an EA change in order to show state that already exists.

- Add `rearmCount` / `maxRearms` / `isExhausted` per level to the grid's **outbound status**.
  `BuildGridLevelJson` (`StrategyXGrid.mqh:1415`) is the exact shape to reuse — it is currently
  persistence-only, so this is lifting an existing serializer onto the wire, not writing a new one.
- On the grid card, show a summary: `"3 of 8 levels exhausted"`.
- **Disable "Reset Zone" with a reason when the count is zero**, following the app's established
  disabled-and-relabelled-with-a-tooltip pattern rather than hiding it —
  `unmanaged_position_card.dart:408-410`: *"Disabled and RELABELLED rather than hidden, so the
  reason is visible where the action would have been rather than being silently absent."*
- Per-level detail (which levels, at what win count) belongs in the existing expand, not the card
  face.

---

## Part 4 — Honest feedback after acting

### 4a. Render the rejections

**The highest-value fix in this plan, and it is pure app-side** — the data has been sitting in
state the whole time. Surface `lastRescueRejection` and `lastProfitCycleRejection` where the action
was taken.

Render the EA's `reason` **verbatim**. These are free-text strings already written for traders, and
re-summarising them in Dart would fork the wording and re-introduce the `Inp*` leakage that
`mt5_ea/README.md:1099-1105` cleaned up. Examples of what is currently invisible:

- `"position #%I64u has a profit cycle running - stop it first"`
- `"account margin mode is %s, not HEDGING - an opposite-side order here would CLOSE the position, not hedge it"`
- `"that position is not losing, so there is nothing to amortize"`
- `"the hedge needs %.2f margin but only %.2f of the %.2f free is allowed for it - if free margin runs out mid-rescue the broker stops out the LOSING leg first, which is your position, leaving the hedge naked"`

Note the last one especially. That sentence is the difference between understanding a refusal and
thinking the app is broken, and today nobody has ever seen it.

One design note: these payloads carry a free-text `reason` and **no machine-readable code**, so the
UI cannot branch on them — it can only display them. That is fine for this pass, but it means the
rendering must be a general "the EA refused, here is what it said" surface, not a switch.

### 4b. Stop stating numbers the app hasn't checked

- **Rescue:** read the abort limit from `EaRescueConfig.maxLossMoney` (already live in state)
  instead of the hardcoded `-$50`, and drop `InpRescueMaxLossMoney` from trader-facing copy.
- **Profit Cycle:** the EA's real value only arrives *after* a cycle exists, so the dialog must say
  **"the EA's default"** rather than inventing a figure. That fallback already exists in this
  codebase — `rescue_arm_dialog.dart:124-127` uses exactly it for the hedge stop distance when the
  EA hasn't reported one. Copy the stance.
- **When the limit is `0`, say so before the trader commits**, matching what
  `profit_cycle_panel.dart:98-100` already does at runtime: *"No automatic stop — you are the only
  stop on this cycle."*

### 4c. Say what Reset Zone actually did

Return the reset count and report it. The EA already knows — it prints
`"reset and re-armed %d exhausted level(s)"` or `"was not exhausted, nothing to reset"` — but only
to the Experts log. Part 3 makes the button informed; this makes its outcome honest.

### 4d. End reasons

Both features compute a rich end reason, name it, log it, and **never serialize it**. Rescue has
nine (`TARGET_REACHED`, `LOSS_LIMIT`, `HOST_CLOSED`, `HOST_CHANGED`, `SUBMIT_FAILED`,
`CLOSE_TIMEOUT`, `KILL_SWITCH`, `USER`, `BUDGET_SPENT`); Profit Cycle has five.

Today a finished rescue simply **vanishes from the `rescues` array** and the card reverts to
buttons. `TARGET_REACHED` and `LOSS_LIMIT` — "it worked" and "it gave up at your loss limit" — are
indistinguishable from the phone.

Profit Cycle is worse: `ProfitCycleFinish` sets `active = false` *before* calling
`SendProfitCycleStatus()`, and the builder skips inactive slots — so `DONE` and `ABORTED` are
**unreachable states** in the Dart model. `ProfitCycleState.done`/`.aborted` exist and can never
be observed. (`PC_STOPPING` is likewise declared, named, and never assigned, which makes the
panel's `STOPPING` header dead code.)

Emit a terminal frame carrying `endReason`. This is the one item here that genuinely needs the EA.

### 4e. Explain the silence

When ADX blocks new scalps, or the kill-switch has halted trading, or M5 history isn't loaded yet,
or `scalpVolume` is under the broker minimum — the panel reads `RUNNING · 0 scalps open ·
Net so far 0.00` **indefinitely**, and the reason goes only to the VPS log.

The grid feature already solved exactly this. `GRID_WARNING` exists because *"Price reached a
parked grid's range but the trend re-check still blocked activation — attach the reason to the
pending entry so the card can explain why nothing has happened yet"*
(`dashboard_notifier.dart:1364-1368`). Reuse that pattern rather than inventing a second one.

---

## Files

| Area | Files |
|---|---|
| Panels | `features/positions/widgets/rescue_panel.dart`, `profit_cycle_panel.dart` |
| Dialogs / cards | `unmanaged_position_card.dart`, `rescue_arm_dialog.dart`, `position_group_card.dart` |
| Rejection surfacing | `features/dashboard/state/dashboard_state.dart` (`:140`, `:146` — getters already exist) |
| Rename | `strategy_x_grid_form.dart`, `settings_tab.dart`, `grid_preset_config.dart`, `grid_preset_editor_sheet.dart` + their tests |
| EA | `mt5_ea/StrategyXGrid.mqh`, `RescueHedge.mqh` (`SendRescueStatus`), `ProfitCycle.mqh` (`SendProfitCycleStatus`) |
| Wire | `vps_bridge/src/schemas/types.ts` + the mirrored `core/models/message_type.dart` |

## Sequencing

**Commit 1 — app only (Parts 1, 2, 4a, 4b).** No schema, no EA. Carries most of the value:
rejections become visible, the panels stop hiding what they already hold, the dialogs stop stating
unverified numbers, and the name collision goes away. Fully covered by `flutter test` in CI.

**Commit 2 — EA and wire (Parts 3, 4c, 4d, 4e).** `mt5_ea/` has no compiler and no CI, so keep
this half small, land it last, and verify it on a demo account.

Do not merge the two. The first is verifiable here; the second is not, and mixing them means a
regression in the safe half is discovered on a live terminal.

---

## Discoverability — a tension to resolve, not a task to schedule

Discoverability was named as a focus area, and it collides head-on with a decision this codebase
states four separate times. Both features ship OFF deliberately:

> "That is why this is the one setting that ships OFF: it is a sharp tool that should be opted
> into deliberately, **not discovered by accident while staring at a losing trade**."
> — `feature_flag_catalog.dart:163-164`

and, for Profit Cycle, `feature_flags.dart:75-82`: *"this is the only feature in the app that
**OPENS positions on its own** with no further input once started."*

**Recommendation: make the tools' *existence* discoverable without moving the *action* one tap
closer.** On a losing hand-opened position with the flags off, one quiet line — "Two tools can work
on a losing position. Both are off by default." — opening the existing Settings info sheet with its
worked examples. Not a shortcut that arms anything, not a nudge, not a suggestion that either tool
is the right answer.

Anything more aggressive reverses a documented safety decision. **That is the account owner's call
to make explicitly, not a designer's to infer**, and it should be recorded here as a decision if it
is ever taken.

---

## Verification

- `cd vps_bridge && npm test` — 564 passing today. Commit 1 must leave it untouched; that run is
  proof the app-only half really was app-only.
- `flutter test` / `flutter analyze` via CI. There is **no Flutter SDK in this container**, so CI is
  the first real compile. New tests to add:
  - each rejection reason renders, for both features;
  - each new panel line stays hidden while its value is zero;
  - the rescue abort limit reads from `EaRescueConfig` and falls back to "the EA's default";
  - a `0` limit renders the you-are-the-only-stop warning **in the dialog**, not just the panel;
  - Reset Zone is disabled, with a reason, at zero exhausted levels.
  `rescue_control_test.dart` (37 tests) and `profit_cycle_control_test.dart` are the suites to
  extend rather than starting new files.
- **Rename check:** grep `'Profit Cycle'` across `lib/` and `test/`; every surviving hit must mean
  feature A.
- **EA half:** MetaEditor compile, then a demo-account run that forces a rejection, exhausts a zone
  level, and drives a rescue to both `TARGET_REACHED` and `LOSS_LIMIT` — confirming those two now
  read differently on the phone, which is the entire point of 4d.

**Versioning** (CLAUDE.md): Commit 1 bumps `android_app/pubspec.yaml` (minor, plus the build
number). Commit 2 additionally bumps `mt5_ea/BridgeEA.mq5`'s `#property version` and, if the schema
gains fields, `vps_bridge/package.json` with `BRIDGE_VERSION` kept in sync.

## Open risks

- **Rejection payloads carry no machine-readable code**, only free text. The UI can display but not
  branch, and a future need to react programmatically to a specific refusal would require a schema
  change. Fine for this pass; worth knowing before someone designs against it.
- **4d changes a broadcast's lifecycle**, not just its fields — a terminal frame for an object that
  currently signals its end by absence. The app's "ended is reported by ABSENCE" handling
  (`dashboard_notifier.dart:1352-1354`) must keep working for EAs that haven't been updated yet.
- **The rename touches strings that tests assert on.** A green suite after the rename is necessary
  but not sufficient — confirm by eye that the grid form and the Settings row now read "Grid Cycle"
  and that nothing else moved.
