# Discipline and insight plan

Approved 2026-11-16 at bridge 1.37.0, EA 4.44, app 2.70.0+147 (commit `83f35ec`).

## Purpose

No feature makes a trader profitable, and nothing here claims to. Software can do two things:
stop the behaviour that empties accounts (trading on after the daily limit, revenge trades,
overtrading, raising a limit in the middle of a loss), and show the trader, from their own
results, where money is made and lost. This plan builds both, in seven steps, one commit each.
None of the seven touches the EA, so none needs a MetaEditor compile.

## Status

| Step | What | Version | State |
|---|---|---|---|
| 1 | Bridge records equity; `GET_EQUITY_HISTORY` | bridge 1.38.0 | **Done** (2026-11-16). The app does not call it yet; that is step 5. |
| 2 | Trading plan rules enforced on the bridge | bridge 1.39.0 | **Done** (2026-11-16). No app screen sets a plan yet; that is step 3. |
| 3 | Plan screen, room-left strip, lock banner | app 2.71.0 | **Done** (2026-11-16). One trading-hours window in the editor; see notes. |
| 4 | Pre-trade checklist | app 2.72.0 | Not started |
| 5 | Performance screen | app 2.73.0 | Not started |
| 6 | Review screen, "where the money goes" | app 2.74.0 | Not started |
| 7 | Daily report to Telegram or Discord | bridge 1.40.0 | Not started |

When a step lands, change its row here and add a line to the progress log in
`docs/IMPROVEMENT_PLAN.md`.

### Notes from building step 1

- The journal is attached in `index.ts` (`attachEquityJournal`), not built inside
  `WsRelayServer`, so a server constructed in a test records nothing and writes no files.
- Each stored sample carries a flag for whether its equity high came before its low. Without it
  a drawdown inside one interval is ambiguous, and the summary would be wrong by up to the
  interval's range.
- The first sample ever recorded for an account has no earlier sample to start from, so its
  day's `open` is that sample's own closing equity. Every later day opens at the previous close.
- Account ids are sanitized for file names (`12345:Grid` becomes `12345_Grid`): a colon in a
  Windows file name addresses an NTFS alternate data stream. `persistence/tradeJournal.ts` does
  not do this. By how NTFS treats a colon, the journal of a labelled EA instance should then be
  going into an alternate data stream of the file `<login>`: readable through the same path, but
  not shown in Explorer and dropped by copy tools that do not carry streams. This was reasoned
  from the code, not checked on a Windows machine. Changing the journal's file name needs a
  migration decision, so it is left as it is.

### Notes from building step 2

- Loss is measured from the **balance** at the start of the plan day or week against live
  **equity**. An open loss carried over from yesterday therefore counts today.
- On the day a plan is first set, the day counts from the moment it is set.
- The day's starting balance, entries, latched locks, the losing streak and any pending change
  are in `TRADING_PLAN_PATH`. Step 1's equity journal is not needed for this after all.
- A tightening change never clears a latched lock. Only a change made while no commitment was in
  force judges the locks afresh.
- The weekly latch outlives the day, so when a raised or removed weekly limit comes due the week
  is judged again.
- `MODIFY_GRID` is left out of the plan check on purpose, and so are `RESCUE_HEDGE` and
  `START_PROFIT_CYCLE`.
- "Entries per day" counts `EXECUTE_ORDER`, the deploy types and `REVERSE_ALL`, after delivery.
  `ACTIVATE_DORMANT_GRID` and `ENABLE_AUTO_STRATEGY` are refused during a lock but not counted.
- A withdrawal lowers balance and equity and can trip a loss lock; the bridge cannot tell it from
  a loss until the EA reports transfers.
- Not built: a Telegram or Discord message when a limit locks the account. Only a hand-opened
  trade during a lock is sent. Step 7's daily report carries the plan line.

### Notes from building step 3

- The plan has its own provider and socket listener (`features/plan/state/`); the 2,400-line
  `DashboardNotifier` was not touched.
- The editor handles one trading-hours window, within one day. The bridge accepts up to 14.
- A new plan starts its day at the phone's own midnight (`dayOffsetMinutes` from the phone's zone
  at the first save). Daylight-saving changes are not followed: the offset is a fixed number.
- The room left is computed on the phone from the state and live equity.
- `pubspec.lock` now includes `mobile_scanner` and its dependencies (it was missing since 2.68).

## Background

**What the project has today** (checked at `83f35ec`: bridge 1.37.0, EA 4.44, app 2.70.0+147, CI green):

- One daily loss limit: a single money amount in the VPS `.env` (`MAX_DAILY_LOSS_MONEY`, default 500) for every account whatever its size. It counts only EA-managed trades, not hand-opened ones, and the app shows neither the limit nor the room left (`vps_bridge/src/risk/gridRiskGuard.ts:341`).
- Drawdown guards, the equity kill switch, Manual Risk Guard, and per-strategy limits (Z-VWAP losing streak, Night Scalp trade cap).
- Nothing account-wide for: trades per day, a pause after losses, trading hours, a weekly limit, locking in a good day, maximum risk per trade, or a pre-trade checklist. No limit is protected against being loosened mid-loss.
- Performance: a session-only equity sparkline and a Trade history list. No equity curve over days, no drawdown history, no breakdown by hour or weekday.

**Why it is feasible without touching the EA:** the EA already sends balance and equity to the bridge every second (`InpAccountInfoIntervalSec = 1`), and every order from the app passes through the bridge's guard pipeline (`evaluatePreTradeGuards`, `vps_bridge/src/ws/wsServer.ts:1673`). So all seven steps are bridge and app only. **No MetaEditor compile is needed**, and I can test everything here (bridge suite; Flutter 3.35.5 at `/root/flutter-sdk`, the version CI uses).

## Limits

- Every rule only **refuses new entries**. Closing, reducing, moving a stop, breakeven and cancelling always work, lock or no lock. Rescue Hedge and Profit Cycle stay available because they manage positions you already hold.
- A lock stops new orders and new deploys from the app. A strategy that is already running keeps trading until you stop it. The lock does not switch strategies off automatically: an open EA bug means that could also disable time exits on open positions.
- A trade opened by hand inside MT5 cannot be refused by the bridge. It is detected, recorded as a plan break and can raise a Telegram or Discord alert. Force-closing it is deliberately not built.
- The existing `.env` limits stay as they are, as a backstop.

## Part A: discipline

### Step 1. Bridge 1.38.0: record equity

New `vps_bridge/src/persistence/equityJournal.ts`, fed from the existing `ACCOUNT_INFO` branch of `broadcast()` in `wsServer.ts`.

- One row per account per 5 minutes: time, balance, equity, equity high, equity low. One file per account per month under `data/equity/`. Writes are asynchronous; a failed write is logged and never reaches the order path.
- New bridge-answered request `GET_EQUITY_HISTORY` (not forwarded to the EA; wired per `.claude/skills/wire-command/SKILL.md`, modelled on `GET_TRADE_HISTORY`, `wsServer.ts:1552` and `:2288`). The reply has merged points for charts, one row per day, and a summary with maximum and current drawdown computed at full resolution.
- `.env.example`: `EQUITY_HISTORY_ENABLED`, `EQUITY_HISTORY_DIR`, `EQUITY_HISTORY_INTERVAL_SEC`.

This is the foundation for both parts: step 2 needs the balance at the start of the day to survive a restart, and Part B draws it.

### Step 2. Bridge 1.39.0: the trading plan, enforced

A plan per account, stored on the bridge so it applies to every device and survives reinstalling the app.

New `vps_bridge/src/plan/tradingPlanStore.ts` (saved like `alerts/alertRuleStore.ts`: temp file, then rename) and `src/plan/tradingPlanGuard.ts` (pure functions). Every rule is optional and off until you set it:

| Rule | What it does when reached |
|---|---|
| Daily loss limit, % of the day's starting balance | Measured on equity, so floating losses and hand trades count. Locks new entries until the day resets, and stays locked even if equity recovers. |
| Weekly loss limit, % | Same, until the week resets. |
| Maximum entries per day | Counts orders and deploys sent through the app. |
| Pause after losses | After N losing orders in a row, no new entry for M minutes. An order split into tranches A/B/C, or a whole grid, counts as one. |
| Trading hours | New entries only inside the windows you choose, per weekday. |
| Maximum risk per order, % | Refuses an `EXECUTE_ORDER` whose lots × stop distance would lose more than the limit. Uses the symbol data the bridge already caches. |
| Lock in a good day | After the day is up X%, either stop for the day, or stop once you give back Y% of that gain. |

**Commitment lock** (on by default, your choice): tightening a rule applies at once. Loosening a rule or switching it off only takes effect at the next day reset. This is the piece that stops a limit being raised in the middle of a loss.

Wiring:

- `SET_TRADING_PLAN` (app to bridge, answered by the bridge, bounded schema, `additionalProperties: false`) and a `TRADING_PLAN_STATE` reply that is also cached and replayed on connect: the rules, pending changes with the time they apply, entries used today, the day's starting balance, any lock with its reason and end time. Only an unrestricted device may change a plan, the same rule `SYNC_ALERT_RULES` uses (`mayManageTerminals`, `wsServer.ts:266`).
- Enforcement in `evaluatePreTradeGuards`, with new refusal codes (`PLAN_DAILY_LOSS`, `PLAN_WEEKLY_LOSS`, `PLAN_MAX_ENTRIES`, `PLAN_COOLDOWN`, `PLAN_OUTSIDE_HOURS`, `PLAN_RISK_PER_ORDER`, `PLAN_DAY_LOCKED_IN`). None is overridable (`risk/overridableGuards.ts` stays as is).
- Applies to `EXECUTE_ORDER` and the five deploy types, plus `REVERSE_ALL`, `ACTIVATE_DORMANT_GRID` and `ENABLE_AUTO_STRATEGY`, which also open new exposure. Not `MODIFY_GRID` (you must be able to tighten a grid during a lock), `RESCUE_HEDGE` or `START_PROFIT_CYCLE`.
- With Trade Copier broadcast each account is checked against its own plan; the existing per-account loop (`wsServer.ts:1592`) already does this for guards.
- Missing data (no balance yet, unknown symbol data): the rule lets the order through and logs it, the same stance as the existing guards.
- Locks, entry counts and the losing-streak state are saved, so a bridge restart does not unlock anything.
- A hand trade that appears during a lock or outside trading hours (seen in `BASKET_STATUS`) is recorded as a plan break and sent through the existing `CriticalEventNotifier`.

Tests: each rule exactly at, just under and just over its limit; latch survives recovery and restart; day and week roll-over at the chosen reset hour; loosening waits, tightening does not; exits never refused during a lock; copier legs judged per account; schema bounds; scoped device refused.

### Step 3. App 2.71.0: plan screen, room left, lock banner

- `lib/core/models/trading_plan.dart`, `message_type.dart`, `websocket_service.dart` (`sendSetTradingPlan`), a provider keyed by account.
- **Plan screen** under Settings: one row per rule with plain wording, presets ("Conservative 1% / 3%", "Prop-firm style 5% daily"), and for a pending change: "Takes effect tomorrow 00:00".
- **Room-left strip** on the order ticket (`features/execution/screens/command_bar_screen.dart`) and the Dashboard: "Room today 142 of 200 · 3 of 5 entries · hours end in 2 h". It turns amber near a limit.
- **When locked:** the Send button is replaced by the reason and the time it ends, so the refusal is seen before the tap, not after.
- Friendly text for each new refusal code in `core/utils/wire_labels.dart`; a Help entry; a What's new line.
- Demo mode shows a sample plan.

Tests: model, room-left maths, plan screen, ticket in locked and near-limit states, at 1.3× and 1.6× text size.

### Step 4. App 2.72.0: pre-trade checklist

Your own three to five rules ("H1 trend agrees", "No high-impact news in 15 minutes", "This is my setup, not boredom"). When switched on, the ticket's Send unlocks only after each is ticked. Stored on the phone, off by default. App only. Tests for the gate and for editing the list.

## Part B: insight

### Step 5. App 2.73.0: Performance screen

Reads step 1's history. Equity and balance curve with ranges (1D to All), a drawdown chart, stat tiles (maximum and current drawdown, best and worst day, share of green days, longest winning and losing runs), and a calendar with each day tinted by its result. New `history_line_chart.dart` and `pnl_calendar.dart` in `lib/widgets/charts/`, built on the existing `chart_geometry.dart`. Entry from the Analytics tab above Trade history (`activity_tab.dart:109`). The screen says plainly that recording starts when the bridge is updated, and that deposits and withdrawals show as gains and losses.

### Step 6. App 2.74.0: Review, "where the money goes"

Computed from the trade journal the app already downloads (pure Dart in `lib/core/utils/`, unit-tested):

- result by hour of day and by weekday, as a heat-map;
- result by symbol;
- **after a loss:** how trades opened within 30 minutes of a losing close did, against all others;
- how long winners are held against losers;
- average win, average loss, expectancy per trade, and the win rate you need to break even at that ratio;
- plan record: days inside the plan, how many orders the plan refused, plan breaks.

It states that it covers trades placed through the app and EA, because that is what the journal holds.

### Step 7. Bridge 1.40.0: daily report to Telegram or Discord

Once a day at a time you set (`DAILY_REPORT_UTC_TIME`, blank is off), through the existing notifier: equity and the day's change, low of the day, closed trades and win rate, open positions, and the plan line ("Plan kept" or "2 orders refused: pause after losses"). Nothing is sent when no channel is configured.

## Later, not in this batch

- Prop-firm objectives in the plan: total loss limit and profit target from a start balance, with a progress card.
- News rule in the plan: no new entry for some minutes around high-impact news (the bridge already has the calendar).
- Compare all accounts side by side.
- Notes and tags on trades, and results per tag.
- EA reports deposits and withdrawals, and backfills history from MT5 (needs your compile).
- The hardening items in `docs/IMPROVEMENT_PLAN.md` remain open.

## Rules for every step (`CLAUDE.md`)

- Schema first, then validator, Dart model; versions bumped in the same commit.
- Nothing here opens or closes a position; every rule only refuses.
- Guard changes get boundary tests; Dart changes get tests; theme tokens and theme text styles only; no new dependencies.
- One step per commit, pushed to `claude/trade-manager-ecosystem-ydk7np`. Docs updated with each step (`vps_bridge/README.md`, `android_app/README.md`, `docs/IMPROVEMENT_PLAN.md` progress log, the project skill's references).

## Verification

```bash
cd vps_bridge && npm run typecheck && npm run lint && npm test
python3 .claude/skills/wire-command/scripts/check_wiring.py --all
cd android_app && /root/flutter-sdk/flutter/bin/flutter analyze && /root/flutter-sdk/flutter/bin/flutter test
python3 .claude/skills/flutter-ui/scripts/flutter_ui_audit.py android_app/lib   # no new critical finding
```

- End-to-end tests through the mock EA (`vps_bridge/test/mock_mt5_server.ts`): equity frames in and history out; a plan set, the limit crossed, the next order refused with the right code while a close still goes through.
- Needs the owner, on a live or demo account: set a small daily limit, cross it, and confirm the ticket locks, a close still works, and the lock clears at the reset hour.
