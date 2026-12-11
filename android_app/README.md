# MetaTraderX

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
    background/  # BackgroundKeepAliveService (Android foreground service)
    models/      # wire types mirroring vps_bridge's JSON schemas
    utils/       # RiskCalculator, TrancheSplitter
  widgets/       # cross-feature widgets (SymbolSelectorWidget)
  features/
    onboarding/
      screens/     # SetupScreen (first-run + reconfigure)
    dashboard/
      state/       # DashboardState + DashboardNotifier (Riverpod)
      providers/   # wires WebSocketService into the notifier
      screens/     # DashboardScreen
      widgets/     # mode toggle, broker badge, risk selector, tranche preview,
                   # emergency actions & basket control
```

## Account setup

On first launch (no bridge settings saved yet), the app shows a setup screen
where the user enters their `vps_bridge` WSS URL, shared HMAC secret, and
(if the bridge has `JWT_SECRET` configured -- Phase 8, see
`vps_bridge/README.md`'s Security section) an access token minted via
`npm run issue-token` -- all stored once in Android Keystore-backed secure
storage via `flutter_secure_storage`, not `--dart-define` (see
`core/settings/`). This is what makes a built release APK actually
configurable by an end user, since `--dart-define` flags only exist at
compile time. Reconfigure later via the settings icon on the dashboard's
app bar; saving reconnects the socket automatically. The access token is
sent as an `Authorization: Bearer <token>` header on the WSS handshake
itself (`core/network/websocket_service.dart`) -- separate from, and in
addition to, the HMAC secret that keeps signing every individual message.

The broker profile (Exness/FTMO/JustMarkets) is *not* selected manually --
it's auto-detected from the MT5 EA's `ACCOUNT_INFO.broker` field once
connected (`BrokerProfile.fromAccountCompany`), shown as "Waiting for
account..." until then.

### Adding MT5 accounts from the app

When the bridge has terminal provisioning set up (`vps_bridge/README.md`, "Adding accounts from the
app"), an **Add account** button shows under the account list. It appears on the Dashboard's
Accounts block, in the account-switcher sheet, and on the empty "Waiting for a connected account"
screen. The form (`features/dashboard/screens/add_account_screen.dart`) sends `ADD_ACCOUNT` with
login, server, password, EA preset and optional chart symbol/timeframe. The bridge starts a new
MetaTrader 5 terminal on the VPS for it, and the account then joins the list the usual way once its
EA connects. The server is the name exactly as MT5 spells it, or (bridge 1.45+) the server's address
as `host:port`; `AddAccountRequest.validateServer` mirrors the bridge schema for both. With a name,
the broker need not be in the VPS template: the bridge finds a server list that knows it. The form waits for the bridge's first answer (`ManagedTerminalsNotifier.submitAddAccount`):
it closes once the bridge has taken the account on (or says it was already there), while a refusal --
another server for a managed login, the account limit, no connection -- is shown in the form with
everything typed kept, so it can be corrected and sent again. The password is held only in the form's
text field while the form is open, and never stored on the phone. The screens carry no notes about how
passwords or secrets are stored or secured: that belongs to the VPS operator, in the bridge's log and
`.env` (the bridge warns at startup when `TERMINAL_STORE_PASSWORDS_INSECURE` is on).

Accounts added this way are listed with their state (`TERMINAL_STATUS`), each with a menu for
**Restart terminal** (optionally re-sending the password). A failed add keeps its reason on its row,
with **Try again** (the form, filled in with its login, server and preset) and **Dismiss**. Restart goes through
`confirmDestructiveAction`, because the EA is offline while MT5 relaunches. State lives in
`features/dashboard/state/managed_terminals_provider.dart`, a bridge-wide provider like
`newsFeedProvider`. The button stays hidden until the bridge reports `available: true`, and it needs
an unrestricted access token.

## Symbol selection

Symbols are picked, not typed (`widgets/symbol_selector_widget.dart`). MQL5's
`SymbolSelect` is literal and case-sensitive, so a typed `XAUUSD` on a broker
that calls it `XAUUSDm` was simply rejected by the EA -- and the trader only
found out after submitting. The picker instead lists the connected broker's
full instrument catalogue, pushed by the EA as `MARKET_WATCH_SYMBOLS` on
connect and refreshed on demand via `GET_AVAILABLE_SYMBOLS` (see
`vps_bridge/README.md`'s Dynamic Symbol Synchronization), and sends the
broker's own spelling verbatim.

It offers a search field, the `All / FX Majors / FX Minors / Metals & Energy /
Indices / Crypto` preset chips (a filter over
`core/models/symbol_category.dart`'s canonical-id buckets -- these carry no
trading meaning), single- or
multi-select, and dismissible chips for what's chosen. A chosen symbol carries
a green tick once the terminal has confirmed it carries that instrument, and a
warning badge when it hasn't -- including symbols reached through the sheet's
free-text fallback, which exists so a terminal that hasn't reported its Market
Watch yet can't lock the trader out of placing an order entirely.

## Structure Map

The Activity tab carries an entry to the **Structure Map** screen
(`features/activity/screens/structure_map_screen.dart`), the app's view of the
Multi-Timeframe Structure & POI Engine: a macro corridor, a swing range, an
intraday session window, the points of interest between them, and an intraday
**Indicator Confluence** card -- each section foldable and each carrying
derived suggestion points.

The confluence card is the one part of this screen that states a direction
rather than a level: session VWAP and its ±1σ/±2σ bands, the 9/21 EMA trend,
Stochastic RSI(14,3,3), and -- when those three agree -- a bias with a
confidence, an entry zone, a stop loss, two targets and the condition that
would invalidate it. All of it is computed EA-side on the entry timeframe and
arrives on the existing `MTF_STRUCTURE` payload; the app renders it and does
nothing else with it. When the connected EA build predates the layer, or when
the indicators disagree, the card says exactly that instead of showing a plan.

A **Fair Value Gaps** card (EA 4.50+) lists, for each timeframe the EA
scanned (default M5, M15, H1, H4, D1), the nearest unfilled three-candle gap
above price and the nearest below: the still-unfilled zone, its distance, how
much of it has been traded into, and how many bars back it formed. A scanned
side with no gap says "none open"; an EA that does not report gaps at all says
so instead, so the two are never confused. Like the POI ladder it uses neutral
colours -- a gap's bullish/bearish direction describes a past candle, not a
signal.

Two rules govern the screen, and both are enforced by tests rather than
convention. Note that the first is about *controls*, not about tone: the
confluence card genuinely does suggest a trade, and the screen's caption says
so plainly rather than pretending otherwise. What the rule guarantees is that
acting on it stays a decision the trader makes elsewhere, by hand.

- **Read-only.** The only messages it can send are the two analysis reads
  (`GET_STRUCTURE_SNAPSHOT` on open, `REQUEST_STRUCTURE_ANALYSIS` on Re-run).
  There is no path from it to an order and it never pre-fills a draft -- a
  deliberate departure from `SmartAnalysisPanel`'s Auto-Grid Suggestion chip,
  which does. `test/structure_map_screen_test.dart` asserts the absence of any
  submitting control.
- **Real data only.** Nothing is defaulted, sampled, or filled in. A missing
  reading renders as an explicit waiting state, a session the EA could not
  measure renders as unavailable, and a stale reading is labelled with its age.
  Every suggestion point cites a figure from the payload;
  `test/structure_notes_test.dart` asserts that each derived note contains a
  digit. This rule is also why the confluence card carries no volume-delta/CVD
  reading despite it being an obvious companion to the other three: MT5 exposes
  no bid/ask aggressor volume, and a tick-volume proxy captioned "order flow"
  would be a fabricated figure the trader would reasonably act on.

The **Re-run** button re-runs the analysis on a different timeframe scale
(`Swing · D1/H4/M15`, `Intraday · H4/M15/M5`, `Scalp · M15/M5/M1`). Picking a
preset sends nothing; only Re-run does, and that request reaches MT5 because no
cache can answer a preset whose bars were never read. The EA answers with a
broadcast rather than a reply, so the button settles only on a matching
`requestId` and otherwise times out with a stated reason.

The EA analyses only its attached chart symbol, so the map is always for that
symbol; asking about another returns "unavailable" naming the one it is
reporting on. The screen's header also shows the broker/GMT offset the EA
resolved -- if that reads wrong, every session level is shifted by hours.

Hidden by the `showStructureMap` visibility flag on the Settings tab.

## Designs and customizable screens

- **Designs** -- Settings › Appearance: Classic, Midnight, Carbon, Aurora or
  Chronograph, each in light and dark. See [`docs/DESIGN_SYSTEM.md`](../docs/DESIGN_SYSTEM.md).
- **Feel** -- P&L figures flash once in the profit or loss colour when they
  move, and the phone answers with a haptic pulse: a click for moving between
  choices, a light tap when the bridge accepts a command, a firmer one when an
  order is sent, and a heavy one when something is closing or was refused.
  Android's own Vibration & haptics setting turns the pulses off.
- **Switching tabs** -- tapping a tab fades it in; swiping slides. Execution
  comes back in the same mode, and in Manual with the ticket as it was left
  (side, SL/TP, size); every tab comes back at the same scroll position with
  the same sections open, and Positions with its search, filter and sort.
  Nothing of this is saved between launches.
- **Live or not** -- a strip under the app bar says when the figures may be out
  of date (no connection, a bridge that has stopped answering, a terminal that
  has stopped reporting), with Retry / Reconnect where that helps. Pull down on
  the Dashboard to do the same by hand.
- **The order ticket** -- after BUY/SELL the button reads "Sending…" until the
  order is answered (or 10 s pass), so a second tap can't send a second order.
  A stop or target typed on the wrong side of the market is refused with the
  reason under the box, never swapped for an earlier distance. A price that
  stops updating is marked "Indicative" within ~8 s. A decimal comma is read
  as a point in every numeric field.
- **Blocks** -- the **Customize** button in the AppBar (Dashboard and
  Positions) adds, removes, reorders and resizes blocks (S = half-width tile,
  M = compact, L = detailed). Layouts are saved per screen; *Reset* restores
  the essentials.
- **Accounts** -- every connected terminal is a row in a vertical list (the
  Dashboard's Accounts block, or the account chip in the AppBar). Nothing is
  scrolled sideways or hidden; tap a row to switch the app to that account.

## Copy trading

Settings › **Copy trading** turns it on and picks the accounts orders are
copied to. The **Copy to** row on the manual ticket, the grid and VWAP forms
and the chart overlay (*Copy to other accounts*) adjusts it per order.

- The app sends **one signed order per target account** (never a broadcast),
  so every bridge risk guard runs per account and each leg gets its own
  orderId and its own ACK/ERROR.
- Per-account sizing for manual orders: **Scale by equity** (default --
  source lots × target equity / source equity × multiplier; only between
  accounts in the same deposit currency, otherwise it falls back to same lot
  and says so), **Same lot × multiplier**, or **Fixed lot**. Grid and VWAP
  deploys copy the **Risk %** × multiplier -- each EA already sizes from its
  own balance.
- Left out, with the reason shown: terminals with no recent data, a second
  EA instance on an already-copied login, the source's own login, and legs
  that work out below 0.01 lot.
- Cross-broker manual orders keep SL/TP **distance** (`reanchorStops`) when
  *Keep stop distance across brokers* is on. Grid ranges are copied at their
  absolute prices, so a cross-broker grid shows a warning.
- The confirm dialog lists every leg; afterwards one
  result ("Copied to 3 of 3 accounts") offers a **Details** view with each leg's status.

## Grid lot split

The grid form's **Lot split** decides how the grid's lots are shared across
its levels (`DEPLOY_STRATEGY_X.lotWeights`, nearest price first). It never
changes the total risk: the whole grid stopping out still costs exactly the
Total Risk %.

- **Quick load** presets set the level count and shares together: 50/50,
  33/33/33, 25×4, 20×5, 50/30/20, 20/30/50, 40/30/20/10, 10/20/30/40.
- **Modes** for any level count: Equal risk (default, the legacy behaviour),
  Equal lots, More near price, More far from price, and Custom (a % per level,
  up to 12 levels).
- The preview shows lots and risk per level before you deploy.

## Backup & restore

Settings › **Backup & restore** exports the bridge connection (WSS URL, JWT
access token, HMAC secret) and all app preferences to a `.mtxbak` file,
encrypted with a passphrase you choose (AES-256-GCM, PBKDF2-HMAC-SHA256), and
shares it via the Android share sheet. **Import settings** restores it on a
new phone or after a reinstall. App Lock PINs are device-specific and are not
included. Keep the file and passphrase private: together they unlock your
bridge credentials.

## Settings tab

Grouped by **which screen each option changes** -- sections named after the
bottom-nav tabs (Execution, Positions, Activity, Dashboard), plus
**Everywhere** for the settings that genuinely span several screens
(`showPipsFields` reaches the Execution ticket, the Positions Modify SL/TP
sheet, Basket Control and the Structure Map, so filing it under any one tab
would be a lie the trader discovers when another screen changes too).

This replaced a flat list whose nine toggles sat under a single "Dashboard &
Execution" heading that was wrong for most of them. Finding a setting is now
"where do I see the thing I want to change?".

Sections are collapsible cards (`lib/widgets/collapsible_section_card.dart`),
with Execution open by default -- one open section teaches that they are
accordions, where a fully collapsed screen reads as a broken menu.

- **Search** filters titles and subtitles across flags *and* cross-links, and
  force-expands every section holding a match, since a match hidden inside a
  collapsed card is the opposite of finding it. `CollapsibleSectionCard`
  implements that by swapping the `ExpansionTile`'s key: the tile reads
  `initiallyExpanded` only when its state is first built, so a key change is
  what retires the old state and honours the new value. That is deliberately
  chosen over `ExpansionTileController`, whose API has churned across Flutter
  versions.
- **Rows are built from a catalogue**, not hardcoded
  (`lib/core/settings/feature_flag_catalog.dart`). `FeatureFlagDescriptor`
  carries id/title/subtitle/section plus a getter and setter, which is what
  lets search filter generically. It is a descriptor layer *only* --
  `FeatureFlags`, its repository and its notifier are untouched, so the ~13
  existing flag consumers keep their compile-time-checked named getters.
- **Tapping anywhere on a row toggles it**, not just the switch.
- **Cross-links** point at the settings that live next to the thing they
  affect and stay there: standing rules on Positions, the master switches on
  Dashboard, the preset book on Execution, the watchlist on Activity, and the
  bridge setup screen. Moving them into Settings would separate each control
  from the live numbers shown beside it. Tab-switching links write to
  `selectedTabProvider` (`lib/features/main/state/`), which `MainScreen`
  listens to and mirrors back from `onPageChanged`; both directions compare
  before writing so the round trip settles instead of looping.
- **Reset all to defaults** restores `const FeatureFlags()`, which means
  Rescue Hedge and Profit Cycle go back *off* -- reset is the
  shipped state, not everything-on. It deliberately does not touch connection
  settings, presets or the watchlist. It also does not touch **EA Tuning**: a
  settings reset that silently retuned a live EA is exactly what CLAUDE.md's
  "no destructive assumptions" rule is about.

### EA Tuning (`SET_EA_CONFIG` / `EA_CONFIG`)

The Rescue Hedge parameters inside the EA itself, editable from the app --
previously they existed only in MT5's Inputs dialog, so changing one meant
MetaEditor, a recompile and a re-attach.

This is the **only remote section** on a screen of otherwise local settings,
and `ea_tuning_section.dart` is built around that difference:

- **Values are only ever what the EA last reported.** Nothing is applied
  optimistically. Edits collect in a local draft, go nowhere until Apply is
  confirmed, and settle only when an `EA_CONFIG` comes back carrying that
  write's `requestId` -- matching on the id matters, because the EA also
  broadcasts unprompted on its connect handshake and settling on that would
  clear a write that never landed. If nothing confirms within 10s it says so
  and *keeps* the draft rather than implying the change took.
- **Four honest states**: not connected (last-known values, nothing editable),
  waiting for the EA, "this EA build does not report its configuration"
  after a 15s grace period, and loaded. It never invents defaults to fill the
  gap -- that would look like the EA is running numbers nobody confirmed.
- **Every row says whether it reaches running rescues.** `applies now` for the
  ceilings that can only ever refuse a future hedge, `now, if lowered` for the
  cycle budget, `next rescue only` for everything else -- most importantly the
  abort limit, since tightening one closes both legs of a rescue. That is the
  visible half of the EA's invariant that *a live tuning change may refuse a
  future action but never close or open a position*, and it is on each row
  rather than buried in a help sheet because guessing it wrong costs money.
- **Validation uses the EA's own bounds** from the `EA_CONFIG` frame, falling
  back to the mirrored copy in `core/utils/ea_config_clamps.dart` only when a
  frame omits them -- so a newer EA with different limits is respected without
  an app update. Anything the EA clamps anyway comes back in `notes` and is
  shown, not swallowed.
- The confirm dialog names each change old → new, how many rescues are running
  and what they will keep, and that the override reverts when the EA restarts.
- **`defaultDeleverage` is a switch, not a numeric row** -- there is nothing to
  type or bound-check, so it flips in place rather than opening the edit
  dialog every other field uses. It shares the same draft/Apply/Discard cycle
  as the numeric rows (staged separately as `_deleverageDraft` since the draft
  map itself is strictly numeric), the same `next rescue only` scope chip, and
  the same confirm-dialog treatment, old value struck through beside the new.

  This is also the app's regression test for a bug that shipped once already:
  `defaultHarvestGiveBackPct` and `defaultDeleverageReinvestPct` rendered as
  editable rows before `SetEaConfigPayload` carried either field, so an edit
  was accepted by the UI and silently discarded before reaching the wire.
  Every settable field the EA reports now has both a descriptor *and* a
  payload path, and `ea_config_test.dart` asserts that pairing directly.

The card carries three sibling sections, each with its own draft and its own
`requestId`: **Rescue Hedge** (catalogue-driven from `kEaTuningFields`), **Kill
Switch**, and **Grid Breakeven Lock**. A write targets one group at a time.

#### Grid Breakeven Lock

Moves a **Strategy X grid leg's** stop to that leg's own fee-inclusive
breakeven (entry adjusted for spread, commission and swap) once the leg itself
is far enough into profit -- a switch plus two triggers, "move after X points"
and "or after $X", whichever is met first. `0` turns a trigger off.

- **Grid legs only, and per leg.** The separate account-wide Global Basket
  Breakeven arms off the *whole account's* floating profit and then sweeps every
  position, so a grid leg could be moved by profit earned somewhere else
  entirely. This one judges each leg on its own profit, and while it is on the
  account-wide sweep leaves grid legs alone.
- **`0` renders as "off", never as `0.00`.** A bare zero reads as "moves
  immediately" -- the opposite of what it means.
- **Enabled with both triggers at 0 is called out**, since that is a switch that
  reads as armed and moves nothing. The EA returns the same warning in
  `EA_CONFIG`'s `notes`; the app shows it against the staged draft too, so it
  appears before the write rather than after it.
- Never loosens a stop: a leg already carrying a tighter stop (from the trailing
  stop, say) keeps it.

## Zones (app 2.74+, bridge 1.42+, EA 4.46+)

Settings turns it on (**Zones**, off by default); it then appears as a mode on the Execution tab. A zone is a Buy or Sell
price band: the EA places a ladder of **limit orders** inside it at once, every leg sharing one stop loss and one take
profit. Files: `features/zones/` (`state/trade_zones_provider.dart`, `screens/trade_zones_panel.dart`,
`widgets/trade_zone_card.dart`, `widgets/trade_zone_sheet.dart`, `widgets/trade_zone_strip.dart`), models in
`core/models/deploy_trade_zone.dart` and `trade_zones_status.dart`, the form maths in `core/utils/trade_zone_calculator.dart`.

The form follows one order: **zone range** with quick-fill chips (0.5/1/2% from the live price, below it for a Buy and
above it for a Sell), **SL**, **TP** (one editable price; *Scalp Small / Mid / Big* fill it with 1R / 2R / 3R from the
near edge to the stop), **Risk**, **Reentries** (re-place the limits after each take profit; a stop loss ends the zone),
and an optional **Alert**. Legs, the approach distance, expiry and start-paused sit under Advanced. The ladder preview
uses the same maths as the EA, which re-sizes against its own quote and refuses a ladder it cannot place whole.

- The Zones panel says so, and offers nothing to place, until the EA has sent a `TRADE_ZONES_STATUS` (an EA older than
  4.46 never does, and the bridge refuses new zones for it).
- Zone commands have no `broadcast` parameter: a zone belongs to one terminal. Only **pause** may wait in the offline
  queue; deploy, resume and remove never do.
- The Dashboard gets one quiet line while a zone is close to price or filled, and nothing otherwise.

## Trading plan

Settings → **Trading plan** (`features/plan/`). The trader's own limits for the selected account:
daily and weekly loss limit, entries per day, a pause after losing orders, risk per order, locking
in a good day, and trading hours. They are sent whole with `SET_TRADING_PLAN` and kept and enforced
by the bridge (1.39 or later, see `vps_bridge/README.md`); the app only edits and displays them.

- An empty field switches that rule off. Values are checked against the bridge's own ranges before
  sending, so a rejected value is explained on the screen.
- **Hold me to it** (on by default): a stricter plan applies at once, a looser one when the next day
  starts. A waiting change is shown with the time it takes effect.
- Three presets fill the fields as a starting point; nothing is sent until **Save plan**.
- The screen edits one trading-hours window. A plan with more (set another way) keeps only the
  first when saved from here.
- `PlanStatusStrip` sits above the Send button on the order ticket and under the accounts list on
  the Dashboard: the room left today ("Room today 142.00 of 200.00 · 3 of 5 entries left"), amber
  when a quarter or less is left, or the lock with the time it ends. While the plan is refusing
  entries the ticket's Send button is disabled and reads "Locked by your plan". Closing is never
  blocked by a plan.
- The room left is worked out on the phone (`PlanRoom`) from the bridge's `TRADING_PLAN_STATE` and
  the live equity; the bridge does not push a state on every tick.

## Market Sessions

A Dashboard card opens the **Market Sessions** screen
(`features/market/screens/market_sessions_screen.dart`): when Sydney, Tokyo,
London and New York open and close in your own timezone, a 24h track per
session with a "now" marker, the London–New York overlap, and an optional
reminder before each open.

Purely local clock arithmetic — it sends nothing, needs no bridge
connection, and works with the EA offline.

**Daylight saving is the whole problem here.** A session's hours are fixed
in its *own* market's local time, and three of the four markets change DST
on different dates (Japan observes none, and Sydney is on the southern
hemisphere's opposite schedule). So the windows genuinely move relative to
each other several times a year, even though UAE — GMT+4, no DST — never
moves. Nothing is stored as a UTC offset; every time is resolved through the
IANA database (`core/market/session_clock.dart`) for the instant being asked
about. Two consequences worth knowing:

- **The London–New York overlap is not always four hours.** It stretches to
  five for the ~3 weeks in March when the US has moved to DST and the EU has
  not, and again for the week in late October when the EU falls back first.
  The screen computes it rather than printing a constant.
- **The forex week boundary moves too.** Sunday 17:00 → Friday 17:00 New York
  is Mon 02:00 → Sat 02:00 in UAE during winter, but Mon 01:00 → Sat 01:00 in
  summer.

`test/session_clock_test.dart` pins both, plus the full session table in
summer and winter, against values cross-checked independently of the
implementation.

### Reminders

Each session has a toggle and a lead time (at open / 5 / 15 / 30 min before).
Unlike the price and trend alerts below, these are **real scheduled alarms**
and arrive with the app fully closed — they are wall-clock-deterministic, so
they can be handed to the OS in advance rather than needing the app awake to
evaluate them (`core/notifications/session_reminder_scheduler.dart`).

Details that matter in practice:

- Opens are scheduled individually across a rolling 14-day horizon, re-armed
  whenever the screen is used. A daily repeat would be simpler and wrong: it
  would fire on weekends, and drift by an hour at every DST change.
- Weekend opens are skipped, and a session whose nominal open falls before
  the interbank week reopens is clamped forward to the real reopen. This is
  not hypothetical — in northern winter Sydney's nominal Monday 07:00 lands
  two hours *before* the market opens.
- Exact alarms are a separate, revocable Android grant. If it is refused the
  reminder degrades to inexact delivery rather than silently arming nothing,
  and the screen says so instead of implying precision it does not have.
- Turning the first reminder on is what prompts for notification permission —
  the app's only other request sits behind the background keep-alive path
  below, so on a fresh install this may be the only prompt you see.

Session hours follow the common retail convention and are indicative;
brokers differ by an hour here and there. They are stated once, in
`core/market/market_session.dart`, so a different convention is a one-line
change.

## Offline command queue

Protective commands issued while the bridge is unreachable are not dropped. They are held in a
local, persisted queue (`core/network/command_queue_service.dart`, stored in SharedPreferences)
and delivered in order once the connection is back:

- **Only a safe allowlist is queued** (`core/network/queueable_commands.dart`): SL/TP edits, TP
  ladders, breakeven and basket-target settings, `SET_EA_CONFIG`, time-exit rules, stop/disable
  commands and pending-order cancels. Anything that opens or adds exposure (`EXECUTE_ORDER`,
  `DEPLOY_*`, `RESCUE_HEDGE`, `REVERSE_ALL`, `START_PROFIT_CYCLE`, grid run-mode changes), the
  emergency closes (`NUKE_ALL`, `CLOSE_ALL`) and Trade Copier broadcasts still fail fast while
  offline, because a late delivery would act on a price the trader never saw.
- **Exactly-once delivery.** Each queued command carries a `msgId` that stays the same across
  retries, while every send is re-signed with a fresh timestamp, nonce and HMAC. vps_bridge
  1.29+ executes a msgId at most once and answers a retransmission with the original ACK, so a
  command whose ACK was lost to a dropped connection is safe to re-send. While connected and with
  nothing queued, a command goes straight out as before, with no msgId. While the queue still holds
  undelivered items, new queueable commands join the back of it, so they can't overtake an older
  queued one. **Deploy bridge 1.29+ before relying on the queue**: an older bridge rejects the
  `msgId` field (`INVALID_ENVELOPE`). Live sends are unaffected, and queued items fail visibly
  instead of looping.
- **Lifecycle.** An ACK removes the item. An ERROR marks it *failed*, and it is never retried on
  its own, since a guard rejection must not loop. A dropped connection or a missing ACK
  (`AppConfig.commandQueueAckTimeout`) puts it back to pending. An item older than
  `AppConfig.commandQueueMaxAge`, or one past `commandQueueMaxAttempts`, is never sent
  automatically.
- **UI.** A pill beside the connection badge on the Dashboard shows the queued or syncing count.
  It turns red when an item needs attention. Tapping it opens the queue: **Sync now**, **Retry**
  (expired or failed items, after a confirmation), **Discard** and **Clear all**.

## Background connection keep-alive

Android tears down the socket almost immediately when the app is
backgrounded (surfaces as a `SocketException: ... errno = 103` in the
connection-error dialog) -- this is normal OS battery-saving behavior, not a
bug. The setup screen's "Keep connected in background for" dropdown
(defaults to 10 minutes, `0`/"Off" disables it --
see `BridgeSettings.defaultBackgroundKeepAliveMinutes`) starts a real
Android foreground service (`core/background/BackgroundKeepAliveService`,
via `flutter_foreground_task`) when the app is paused and a connection is
live, which keeps the whole app process -- including `WebSocketService`'s
own reconnect/heartbeat loop in the main isolate -- from being frozen for
that long. It stops itself immediately on resume, or automatically once the
configured duration elapses -- and at that point the app also closes the
WebSocket (`WebSocketService.suspendForBackground`) and pauses
`DashboardNotifier`'s 1s staleness watchdog. Without that, a process Android
doesn't freeze (e.g. Samsung with "deep sleep" off) kept receiving every
TICK/BASKET_STATUS and pinging every 2-3s for hours after the notification
disappeared. With the setting Off the socket closes as soon as the app is
backgrounded. Unlike `disconnect()`, the suspend isn't a manual close, so the
resume hook's `reconnectAfterResume()` reopens it. Android requires a visible (silent, low
priority) notification for the entire time the service is running -- this
cannot be hidden, it's a platform policy, not a setting.

**Not verified on a real device.** This repo's environment has no Android
SDK/emulator, so this has only been checked via `flutter analyze`/`flutter
test` and a successful release build -- the actual on-device behavior
(notification appears correctly, service really prevents freezing, permission
prompts work as expected on Android 13+) needs hands-on testing.

## Price and trend alerts

The Activity tab's Alerts card (`features/activity/widgets/alerts_panel.dart`,
gated behind the `showAlerts` visibility flag, on by default) lets a trader
define rules that watch a symbol and post a local notification when the
condition trips. Four kinds: a price level crossed, a percent move from the
price at rule-creation time, a MARKET_REGIME trend flip (see
`mt5_ea/MarketRegimeAnalyzer.mqh`'s `direction` field), and a symbol's net
P&L (Phase 2's per-pair panel) crossing a threshold. Quick-add entry points
sit on each Market Watch row and on a position's per-pair average card.

Evaluated on the bridge, not on this device (`vps_bridge/src/alerts/`). The app
sends its full rule list as `SYNC_ALERT_RULES` on every connect and every rule
change (`AlertSyncController` in `core/notifications/alert_notifier.dart`,
driven from `dashboard_providers.dart`), and the bridge checks it against every
TICK/MARKET_REGIME/BASKET_STATUS the EA sends -- so rules keep working after the
app disconnects to save battery. Edge-triggered, not level-triggered: a rule
fires on the false-to-true transition of its condition (edge state kept and
persisted by the bridge), and a cooldown backstops a level being crossed
repeatedly right at the threshold. A one-shot rule disarms itself after firing
once; a repeating rule re-arms once the condition clears. Enabled rules' symbols
are folded into the SUBSCRIBE_SYMBOLS watch list so the EA streams them.

A fire reaches the trader two ways: `ALERT_FIRED` to the connected app, which
posts a local notification via `flutter_local_notifications` (separate from
`flutter_foreground_task`'s one persistent keep-alive notification; both share
the same Android 13+ POST_NOTIFICATIONS request), and a Telegram/Discord message
from the bridge's critical-event notifier when one is configured
(`TELEGRAM_BOT_TOKEN`/`TELEGRAM_CHAT_ID`, see vps_bridge/README.md). **With the
app closed, only the second one exists** -- no channel configured means a fire
is recorded but reaches nobody. After a sync the bridge answers with
`ALERT_RULES_STATE`, which updates rules that fired while the app was closed
(last fire time, a one-shot now disabled) without a notification per missed
fire. Only an unrestricted device can sync rules; switching the Alerts card off
syncs an empty list, clearing the bridge's copy.

## Live prices (which symbols actually stream)

The EA streams its attached chart symbol unconditionally; everything else has
to be asked for by `SUBSCRIBE_SYMBOLS`, which replaces the EA's watch list
*wholesale* on every send. `DashboardNotifier` therefore keeps the full list
and always resends all of it — including after every reconnect, since the EA
starts each connection with an empty list.

Two sources feed that list, kept as separate sets because their lifecycles are
opposite:

- **`_watchedSymbols`** — what a screen explicitly asked for via
  `watchSymbol`/`unwatchSymbol`: the Execution tab's picked symbol, and a
  position's symbol while its Modify-Grid or Scale-In sheet is open. Paired
  add/remove, owned by the screen.
- **`_positionSymbols`** — every open position's symbol on the *selected*
  account, derived from each `BASKET_STATUS` and never touched by a screen.
  Before this existed, a position on any pair other than the one the Execution
  tab happened to be showing had **no live price at all**, because nothing
  subscribed it. Recomputed wholesale; a `setEquals` check means a repeat
  `BASKET_STATUS` (which arrives on a timer) resends nothing, so the symbol set
  only goes on the wire when a position actually opens or closes.

`_effectiveWatchList()` concatenates them — screen-requested symbols **first**
— de-duplicates case-insensitively, and truncates to
`DashboardNotifier.maxWatchedSymbols` (32). That ordering is load-bearing:
truncation drops from the tail, so the symbol the trader is actively looking at
can never be the one lost. 32 must match `SYMBOL_WATCHLIST_MAX` in the EA and
`maxItems` in `subscribeSymbols.schema.ts` — the bridge cap rejects an
over-long list *wholesale* rather than trimming it, which would take every
symbol dark at once, so truncating here keeps that rejection a backstop that
never fires.

Non-chart symbols update up to ~10×/second rather than truly per-tick: MQL5
fires `OnTick` only for the symbol the EA is attached to, so the rest are
polled from `OnTimer`. That is a platform limit, not a throttle.

## Plain language (wire feedback)

`core/utils/wire_labels.dart` turns the two raw wire vocabularies a trader could
otherwise see verbatim into plain sentences, mirroring
`core/network/connection_error_formatter.dart`'s pure-function shape:

- `humanAckLabel(ackType)` -- an accepted command used to render as
  `"$ackType accepted"` (e.g. `"NUKE_ALL accepted"`). Now a short past-tense
  phrase per command (`"Closed everything"`, `"Order placed"`, ...). A
  command whose ack covers more than one outcome (an `enabled: true/false`
  toggle, or `RESCUE_HEDGE`'s ARM/RELEASE/FLATTEN_HEDGE/FLATTEN_BOTH modes)
  gets one mode-neutral label rather than a guess the ACK's own shape can't
  back up -- the actual outcome is what the following
  BASKET_STATUS/RESCUE_STATUS broadcast already shows.
- `humanGuardMessage(code, detail)` -- a rejection used to render as
  `"$code: $detail"` or a bare `code` when the bridge sent no `detail` (e.g.
  `"DRAWDOWN_LIMIT_EXCEEDED"` alone). Now a short plain-language label in
  front of the bridge's own detail sentence, e.g. *"Blocked by the drawdown
  limit: Floating drawdown 22.00% exceeds the maximum allowed 20% of account
  balance."* Every guard on the bridge now sends a `detail` (see
  `vps_bridge/README.md`'s Protocol section), so the bare-code case is only
  the deny-list fallback for a code this build doesn't recognise yet.

Both feed `DashboardNotifier`'s `lastOrderFeedback` snackbar and
`BlockedAction.reason` (`positions_tab.dart`'s "Trade Anyway" card). Neither
touches `code` itself -- `kOverridableGuardCodes` (`blocked_action.dart`)
keeps matching on the machine-stable value straight off
`BridgeErrorMessage.code`. An unmapped `ackType`/`code` is never dropped
silently: it still comes back as a humanized sentence
(`"SOME_NEW_COMMAND"` -> `"Some new command accepted"`), the same
deny-list reasoning `DashboardNotifier._silentAckTypes`'s own doc comment
already uses.

## AI Assistant

`features/assistant/` (`AssistantTab`, opened from the floating Ask AI chip via `AssistantPage`) is a free-text question box, backed by a real LLM the bridge
calls server-side — not the on-device pattern-matching it started as. Every question, typed or one
of the five quick-fill starter chips (`AssistantQuery` in `state/assistant_quick_questions.dart`),
goes over the existing signed WSS connection as `Q_ASSISTANT`; the bridge answers with one buffered
`ASSISTANT_RESPONSE` (see `vps_bridge/README.md`'s AI Assistant section for the server side).

- **No new transport, no new dependency.** `WebSocketService.sendAssistantQuestion` is a plain
  `send*` method like every other command — the round trip rides the same HMAC-signed envelope, so
  there was nothing to add to `pubspec.yaml`.
- **The context is built and redacted here, not on the bridge.** `core/utils/assistant_context.dart`
  is a pure function, `DashboardState -> Map`, reusing the exact field reads the pre-set-question
  screen's now-retired pure functions made — same numbers, now handed to the LLM instead of
  formatted into a sentence. Allow-listed by design: every field is named explicitly, so a future
  `DashboardState` field never leaks into a prompt just by existing. The raw MT5 account id is left
  out on purpose (`brokerCompanyRaw` travels instead); `hmacSecret`/`authToken` were never on
  `DashboardState` to begin with, and `assistant_context_test.dart` pins both negatives.
- **Buffered (v1), not streamed.** `DashboardState.isAssistantResponding` is a single bool — at most
  one question is ever in flight, and the UI disables the send button and shows "Thinking…" rather
  than a per-token progress state. `DashboardState.assistantConversation` is a
  `List<AssistantTurn>`, in-memory only like the screen it replaces (never persisted, never synced).
- **Memory and lookups.** `askAssistant` sends the last six *answered* turns as `history`
  (`buildAssistantHistory` in `assistant_context.dart`, trimmed to the bridge schema's caps; failed
  and pending turns are skipped). The bridge's reply may carry `toolsUsed` — the read-only data
  lookups behind the answer — shown under the bubble as "Looked at: trade history · market
  structure" (`assistant_tool_labels.dart` maps wire names to labels; an unknown tool from a newer
  bridge is shown, not dropped). The privacy note says these lookups' results also go to the provider.
- **Errors resolve inline, not as a snackbar.** `ASSISTANT_UNAVAILABLE`/`ASSISTANT_PROVIDER_ERROR`
  are intercepted ahead of `DashboardNotifier`'s general `BridgeErrorMessage` arm and written onto
  the pending turn instead — a failed question reads as a failed answer bubble in the conversation,
  not a generic toast unrelated to what the trader was looking at. Every other error code is
  untouched and still becomes ordinary order feedback, same as before this feature existed.
- **The preamble says what leaves the device.** Unlike the on-device version this replaced, a
  question and an account summary now go to a third-party API the bridge operator configured — the
  screen states that plainly rather than implying nothing left the phone.
- **Never places or closes trades.** There is no path from an answer to an order/close command.
- **Optional settings proposals (flag `assistantSettingsChanges`, default off, needs `showAssistant`).**
  A strict local parser (`assistant_command_parser.dart`: `auto sl 1%`, `auto tp 30 pips`,
  `auto tp $25`, `kill switch 8%` / `off`, `breakeven on|off`, `trail on|off|5 pips`,
  `auto strategy on|off`) answers instantly with no LLM call; anything else goes to the bridge with
  `allowProposals: true` and may come back with `proposals`. Both become a confirm card
  (`assistant_proposal_card.dart`) rendered from the payload, never from model prose. Apply opens a
  confirm dialog with the Settings gates (> 25 % Auto SL tick box, typed `DISABLE` for the kill
  switch) and sends the normal signed command (`ai-` requestId for `SET_EA_CONFIG`). Cards go stale
  on account switch, after 5 minutes, on disconnect, or when a newer proposal supersedes them.
  Unsupported or malformed proposals are dropped. The app applies only Auto SL/TP, kill switch,
  global breakeven, trail and auto strategy; other bridge-allowed commands are a follow-up.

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

`test/price_axis_mapper_test.dart` covers the chart overlay's coordinate<->price
mapping (drag-to-price, inverse mapping, viewport clamping). `test/floating_trade_bar_test.dart`
covers the on-chart order builder's live Lot Size/Risk $/R:R (and grid total-lots/risk) readout,
verifying it recomputes correctly as the draggable SL/TP/range bounds and risk % change -- driven
straight through `RiskCalculator`/`calculateGridPlan`, the same engines the submit path uses, with
no mocked provider layer since that widget takes its `ChartOrderDraft` and market data as plain
constructor params.

## Release signing

Release builds are signed with the committed sideload key
`android/app/ci-release.keystore` (not a Play Store key), so every APK installs
over the previous one and keeps saved settings with no setup. A keystore
supplied through the environment (`ANDROID_KEYSTORE_PATH`,
`ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`; on CI
restored from the `ANDROID_KEYSTORE_BASE64` secret and friends) overrides it.
Changing the key means uninstalling the app once. The debug key is never used.

## Notes

- `WebSocketService` uses `IOWebSocketChannel` with `pingInterval` set to the
  same 3s cadence as `vps_bridge`'s heartbeat, so a dead connection is
  detected automatically in both directions; on drop it reconnects with
  exponential backoff (1s up to 15s).
- **Manual reconnect (Phase 6).** `WebSocketService.reconnectNow()` skips
  the backoff and retries immediately -- for a trader who doesn't want to
  wait out a multi-second delay after fixing whatever dropped the
  connection (Wi-Fi flip, VPS restart, wrong URL just corrected in Setup).
  No-op while a connection attempt is already in flight, so tapping it
  mid-retry does nothing rather than restarting the attempt. Exposed as
  `DashboardNotifier.reconnectNow()`, a plain passthrough. Surfaced two
  places:
  - `ConnectionStatusBadge` (Dashboard tab): a refresh icon next to the
    badge whenever disconnected or already retrying, and a "Retry now"
    action in the connection-error dialog.
  - The Grid and VWAP Fade deploy forms' submit button, which used
    to go dead with a static "Not connected" label while offline. It's now
    live: tapping it while disconnected calls `reconnectNow()` instead of
    doing nothing, labelled "Not connected — tap to retry".
- `RiskCalculator` and `TrancheSplitter` are pure functions with no Flutter
  dependency — safe to unit test and reuse from the auto-strategy engine
  later.
- **Trailing stop on filled legs** (Grid form, and the same
  `trailingStop` field on the VWAP Fade deploy) arms the EA's
  Chandelier ATR trail for that deploy's positions — see `mt5_ea/README.md`.
  Armed for the deploy as a whole, so one or two filled legs start trailing
  straight away instead of waiting for the full ladder. Carried through
  `withOverrideGuard`, so a Trade Anyway retry keeps the trail armed rather
  than silently disarming it.
- **Pips Fields** (Settings) hides the pips inputs and leaves exact price as
  the only unit for SL/TP, with `QuickOffsetChips` (10/20/50/100) under the
  price box for the common distances. Applies to the Execution ticket and the
  Positions Modify SL/TP sheet — both target one symbol, so a price is an
  unambiguous level there. Two places deliberately keep pips: the account-wide
  SL/TP in Basket Control, where one price across positions on different
  symbols has no meaning (pips there is "distance from each position's own
  entry"), and the Structure Map, whose pips figures are *distances* (range
  sizes, POI gaps) with no price equivalent to fall back on. Nothing on the
  wire changes either way — pips remains the canonical value the ticket
  submits, this only decides how much you are asked to read.
- **Drawdown-aware sizing.** Before an order is sent, `capLotsToRemainingDrawdown`
  (`core/utils/risk_calculator.dart`) shrinks the position so its worst case fits
  what is left of the account's drawdown allowance, and the sizer line says what it
  trimmed (`Trimmed 0.30 -> 0.15 lots to fit the $300.00 drawdown budget left`).
  This is the *preventive* half of Account Capital Protection — the EA's kill switch
  only reacts after the breach. Applies to both Risk % and Lots modes, since a
  hand-typed lot size breaches a budget just as easily. Trimmed lots are **floored**
  to the broker step, never rounded up, and a position that floors below the broker
  minimum comes back as zero rather than being sent at the minimum anyway. Fails open
  when the budget is unknown (no regime snapshot, or a stale one for another symbol)
  — an unknown budget is not evidence of an exhausted one.
- **Pending & Blocked** (top of the Positions tab, `BlockedActionCard`) shows
  anything the system is holding back, with a **Trade Anyway** override:
  Grids the EA parked as Dormant/Pending (Distance-Aware Grid
  Deployment Guard — these have no positions *and* no pending orders, so
  they appear nowhere else in the app), and commands a bridge guard refused.
  The button is offered only for guards on `kOverridableGuardCodes`
  (`core/models/blocked_action.dart`), which mirrors the bridge's own
  `OVERRIDABLE_GUARDS`; the confirmation names the guard being bypassed and
  states that every other guard still applies. Drawdown, daily-loss,
  grid-risk, margin and slippage are deliberately absent from that list and
  stay hard blocks with no button. Adding a future overridable guard is a
  bridge-side change (see `vps_bridge/README.md`) — this UI needs no edit.
- `TradeStatus.fromWireValue` returns **null** rather than throwing on an
  unrecognised status, and `DashboardNotifier` wraps its message handler in
  a try/catch. Both matter: `DORMANT` used to throw straight through the
  WebSocket listener, which has no error handler, so a parked grid was
  dropped as an uncaught async error and never appeared at all.
- The **Safety Lockout** banner (`SafetyLockoutBanner`, shown app-wide from
  `main_screen.dart` once the EA's equity kill-switch fires) now carries a
  Reset button that sends `RESET_SAFETY_LOCKOUT`, with the same action
  repeated in the Positions tab's red `EmergencyPanel`. Two things worth
  knowing: the confirmation dialog spells out that the guard **re-arms from
  your current equity, not the pre-drawdown peak**, so the next drawdown
  limit is measured from the lower balance (this is unavoidable — keeping
  the old peak would re-trip the guard instantly); and the banner is cleared
  *only* by the EA's `SAFETY_LOCKOUT_CLEARED` broadcast, never optimistically
  on send, so a reset that never reached a disconnected EA leaves the banner
  up rather than hiding a lockout that is still rejecting orders. This is
  why `AccountSnapshot.emergencyHalt` reads through the `_unset` sentinel in
  `copyWith` — an explicit null has to be able to clear it.
- The Execution tab's Stop Loss and Take Profit each have **two synced
  boxes** (`_PipsAndPriceField` in
  `features/execution/screens/command_bar_screen.dart`): a pips distance and
  an exact price. Typing in either updates the other. Since the ticket has no
  direction until BUY or SELL is tapped, a typed price infers one — a stop
  below the market can only be a BUY stop, above it only a SELL stop (take
  profits mirrored), via `pipsFromStopLossPrice`/`pipsFromTakeProfitPrice` in
  `core/utils/order_validation.dart` (exact inverses of the
  `*PriceFromPoints` pair already there). **Pips stays the canonical value**:
  it's what the sizer, risk preview, risk banner and saved presets all read,
  and what `_submit` converts to a price using the side actually pressed — so
  typing a stop price that implies BUY and then pressing SELL places the stop
  that same *distance* on the other side of the market, not at the typed
  price. When a tick moves the market, only the box the trader did *not* just
  edit is recomputed (same approach as `PricePointsCalculator`), so a typed
  target price stays put while its pip distance shifts, and vice versa.
- `StrategyXGridForm`'s optional TP1/TP2/TP3 fields (see `mt5_ea/README.md`'s
  Strategy X Grid section for the bucketing/breakeven/partial-close
  behaviour they arm) are validated by `grid_calculator.dart`'s
  `validateGridTpLevel` -- mirrors the EA's own per-bucket price-range
  check exactly, so a deploy the app accepts never gets rejected by the EA
  for the same reason. The Grid Summary card's "Approx. profit if hit"
  section (`estimateGridTpProjections`) is a pre-deploy preview computed
  from the *planned* lot sizes, not a live position readout -- it assumes
  every planned level actually fills and ignores commission/swap, same
  caveat as the rest of this card.
- The Tranche Breakdown Preview card takes its stop-loss/tick-value inputs
  locally (order-specific, not part of the account snapshot) purely for
  previewing the split; it doesn't place an order.
- **Every destructive control confirms first, and the table below is the
  audit.** The rule: a control that closes, cancels or reverses goes through
  `confirmDestructiveAction` (`lib/widgets/confirm_destructive_action.dart`),
  which is the single implementation all of them share. Add a row when you add
  a command.

  | Control | Command | Where | Confirms |
  |---|---|---|---|
  | PANIC (AppBar, all 5 tabs) | `NUKE_ALL` | `main_screen.dart` | yes — names live counts + P&L |
  | Nuke All | `NUKE_ALL` | `emergency_panel.dart` | yes |
  | Close All | `CLOSE_ALL` | `emergency_panel.dart` | yes |
  | Reverse All Positions | `REVERSE_ALL` | `emergency_panel.dart` | yes |
  | Panic Break-Even | `PANIC_BREAKEVEN` | `emergency_panel.dart` | yes |
  | Reset Safety Lockout | `RESET_SAFETY_LOCKOUT` | `emergency_panel.dart` | yes |
  | Cancel Pendings | `CANCEL_PENDINGS` | `emergency_actions_panel.dart` | yes |
  | Scale Out | `SCALE_OUT` | `emergency_actions_panel.dart` | yes |
  | Close top / bottom (per pair) | `CLOSE_POSITIONS` | `widgets/sheets/close_by_rank_sheet.dart` | yes — lists every ticket + est. net |
  | Close combined (all / per pair) | `CLOSE_POSITIONS` | `widgets/sheets/close_combined_sheet.dart` | yes — per symbol/side lots, EA vs hand-opened counts + est. net |
  | Modify SL/TP (account-wide) | `MODIFY_SL_TP` | `emergency_actions_panel.dart` | yes |
  | Close (per position) | `CLOSE_POSITION` | `widgets/position_group_card.dart` | yes |
  | Close Runner | `CLOSE_POSITION` | `recent_activity_panel.dart` | yes |
  | Reduce | `REDUCE_POSITION` | `widgets/unmanaged_position_card.dart` | yes |
  | Stop rescue | `RESCUE_HEDGE` | `widgets/rescue_panel.dart` | yes — asks *which* ending |
  | Stop Cycle | `STOP_PROFIT_CYCLE` | `widgets/unmanaged_position_card.dart` | yes |
  | Cancel order (per pending order) | `CANCEL_PENDING_ORDER` | `widgets/position_group_card.dart` (via `sheets/pending_order_sheet.dart`) | yes — names ticket, type, lots, symbol, entry |
  | Close on Reversal (enable) | `SET_EA_CONFIG` `reversalGuard` | `settings/widgets/reversal_guard_section.dart` | yes — states the arm/give-back/floor it will close at; the EA closes on its own afterwards |
  | Restart terminal | `RESTART_TERMINAL` | `dashboard/widgets/managed_terminals_section.dart` | yes — says the EA (virtual SL/TP, basket targets, kill-switch) is offline until it reconnects |
  | Power off terminal (standby) | `STOP_TERMINAL` | `dashboard/widgets/managed_terminals_section.dart`, `accounts_block.dart` (bulk) | yes — says the terminal stays closed until powered on and nothing watches open positions meanwhile |
  | Delete account | `DELETE_TERMINAL` | `dashboard/widgets/managed_terminals_section.dart` | yes — says positions stay unwatched at the broker and the account must be re-added |

  Two of those were unguarded until this audit. **PANIC** fired `NUKE_ALL` on a
  single tap from the AppBar of every tab, beside the account dropdown —
  cancelling every pending order and force-closing every position with no way
  back, while the strictly-less-destructive Panic Break-Even beside it had both
  a confirmation *and* a test asserting one. It now names what it is about to
  close ("cancels 4 pending orders and force-closes 3 open positions (currently
  −212.40)") rather than asking a generic "are you sure?", counting only
  EA-owned positions since `NUKE_ALL` cannot reach hand-opened ones. It stays
  **enabled** on a stale zero-position reading and says so in the dialog:
  refusing to fire because the last update looked empty is the exact failure a
  panic button exists to prevent. **Cancel Pendings** also fired immediately;
  it realizes no loss, which is why it went unguarded, but a cancelled grid
  ladder has to be redeployed and its resting legs sat at prices that may not
  come back.
- **Average entry per pair** (`features/positions/widgets/pair_averages_section.dart`, arithmetic in
  `core/utils/position_average_calculator.dart`) sits above the position cards on the Positions tab
  and answers "what did I actually pay for my XAUUSD?" when a position was built over several fills.
  Every fill is weighted by its lot size: 1.00 lot at 20 plus 2.00 lots at 10 averages **13.333**,
  not 15 — the larger fill pulls it toward its own price.

  Three things it deliberately does not do. It never blends **BUY with SELL**: they profit in
  opposite directions, so one number across both would describe no position anyone holds, and both
  sides render at once. It groups by **pair, not by deploy** — the cards below are keyed by grid, so
  two grids on XAUUSD would otherwise never show one XAUUSD average. And it keeps **managed and
  hand-opened separate**, matching the split the rest of the app maintains.

  It shows the distance still to travel and which way price has to move for that side, plus a cost
  line: `floatingPnl` is MT5's `POSITION_PROFIT` and **excludes** swap and commission, so a side
  sitting exactly on its average entry is still down by those. Reaching the average clears the price
  difference only, and the panel says so rather than letting the figure read as "break even here".
  When the EA is too old to report an entry price for some legs, it says the average covers only
  part of the position instead of presenting a partial figure as the whole.

  The tune icon on each side opens the shared SL/TP sheet scoped to that side, sending
  `MODIFY_SL_TP` with `applyToAll` plus the new `direction` field. Hand-opened positions get no such
  control — every EA write path refuses them, so offering it would promise a refusal.
- **"Close at breakeven"** (`SET_SYMBOL_BREAKEVEN_CLOSE`, see `mt5_ea/README.md` for the
  buffer's shape) sits below both sides of a symbol in the same "Average entry per pair" card, since
  that is where the average and its distance already are. A switch arms the EA's
  `SymbolBreakevenCloseManager` for that symbol only; when armed, it closes every position on that
  symbol the moment their combined profit clears a buffer above zero, not the instant it
  crosses zero. The info icon spells out why the buffer exists (price moves between checks, closing
  fills one leg at a time, closing-side commission is not always fully accrued) and says plainly that
  this makes a loss on the close **unlikely and bounded, not guaranteed**. v1 arms with the EA's own
  configured buffer settings only — there is no per-arm override field here yet.

  It was called "Breakeven auto-close" until a trader read that as "move my stop to entry", watched a
  basket sit in profit, and reported the feature broken. It never moved a stop and never will:
  `SymbolBreakevenCloseManager::Update` calls `CloseAllPositionsForSymbol` and nothing else. Three
  things changed as a result, all of them about saying what it does rather than changing what it does:

  - **The label leads with the verb** — "Close at breakeven" — and the info text opens with "This
    CLOSES every {symbol} position — it does not move your stop loss", then points at the two features
    that *do* move stops: Global Basket Breakeven (Positions → Basket Control) and, for grid legs,
    Settings → EA Tuning → Grid Breakeven Lock.
  - **The trigger figure is shown before arming**, not only after. The line under the switch reads
    `Not armed — would close at ≈ 106.50 · net 21.45`, computed by `symbolCloseBufferPreview` in
    `core/utils/symbol_breakeven_calculator.dart` from the legs' own entry/volume, the symbol's
    tick meta, the live `ask - bid`, and the EA's three buffer terms — reported read-only on
    `EA_CONFIG` as `symbolBreakevenDefaults`. At the EA's default the buffer is 0.1% of notional,
    which on a real position is two orders of magnitude above the `$2.00` flat floor the old copy
    implied. If the EA build doesn't report those terms, or the symbol's tick meta hasn't streamed,
    **no figure is shown** — a qualitative note takes its place. The preview deliberately does not
    fall back to `symbolCloseBuffer`'s own flatFloor default, because printing the smallest of the
    three terms as "the threshold" is the exact misreading it exists to correct.
  - **An arm the EA isn't running is named.** The EA keeps its arm table in RAM with no persistence,
    so a restart disarms every symbol and a full table refuses new arms — both leaving nothing behind
    but an absence. `AccountSnapshot.symbolBreakevenIntent` records what the app *asked for* (this
    does **not** make the switch optimistic; it still reads the EA's broadcast) so the disagreement
    can be reported: intent armed, EA not armed, and positions still open ⇒ an amber notice with a
    one-tap Re-arm. That third clause is the discriminator — a normal one-shot fire closes the
    symbol's positions, so nothing is left to warn about, and the intent entry is pruned on the next
    `BASKET_STATUS`. It deliberately does **not** auto-re-arm: this rule closes positions, and
    silently resuming it after a restart while nobody is watching is the destructive assumption
    `CLAUDE.md` warns against.

  Unlike the Basket Target/Trail/Time Exit switches below, this one is **not optimistic**: it does not
  mirror "armed" into local state on send. Because this is a one-shot rule that can fire on its own,
  those three switches' own doc comments already flag that pattern as a known weakness — the switch
  can keep showing "armed" after the EA has already disarmed it. Instead, the switch's armed state and
  its live net/distance-to-trigger come straight from `BASKET_STATUS`'s new `symbolBreakevenClose`
  array (`BasketStatusPayload.symbolBreakevenCloseFor`), so the display can never go stale that way —
  at the cost of a brief lag, well under one `BASKET_STATUS` interval, before a fresh arm/disarm shows
  up. Hand-opened positions get no such control, same reasoning as the SL/TP tune icon above.
- The Positions tab's "Emergency Actions & Basket Control" card
  (`widgets/emergency_actions_panel.dart`) sends the Basket & Execution
  Control Tools (see `mt5_ea/README.md`'s Protocol section): one-shot Cancel
  Pendings / Close All / Nuke All / Scale Out buttons (all behind a
  confirmation dialog), plus
  arm/disarm switches for the Basket Target, Basket Equity Trail, and Time
  Exit Rule standing rules -- each with a tap-to-explain info icon
  (`widgets/feature_info_icon.dart`). Those three switches are
  optimistic-only -- there's no broadcast reconciling them back from the
  EA, so a one-shot rule (Target/Trail) that fires on its own can leave the
  switch showing "armed" after it has already disarmed itself; re-arm to
  confirm current state. Lives on Positions rather than Dashboard since it
  acts on the positions shown right below it. Also has a "Modify SL/TP for
  every position" section (`slPips`/`tpPips`, measured from each position's
  own entry price) behind the same confirmation-dialog pattern.
- Granular TP/SL modification (`MODIFY_SL_TP`, see `vps_bridge/README.md`)
  has two more entry points beyond the account-wide one above, both scoped
  to an absolute price via the shared `ModifySlTpSheet` bottom sheet in
  `features/positions/widgets/sheets/modify_sl_tp_sheet.dart`: swiping a
  tranche row right opens it pre-filled with that position's current
  `sl`/`tp` (from `BasketPosition`, added to `BASKET_STATUS`); tapping the
  tune icon on a `PositionGroupCard` (only shown when the group has a real
  `orderId`, i.e.
  it isn't a lone position falling back to a symbol-keyed card) opens it
  scoped to every leg in that grid/tranche group at once. Leaving a field
  blank means "leave that stop unchanged" -- there's no way to clear an
  existing Stop Loss from this sheet, matching the EA's own refusal to do so.
- Every `PositionGroupCard` shows a total SL / total TP exposure line under
  its title, always visible without expanding the card (`_exposureSummary`,
  `core/utils/group_exposure_calculator.dart`): the money lost if every open
  position's stop fires and the money gained if every open position's target
  fires, each split into what's already open and what the group's still-
  resting pending orders would add if they filled at their current SL/TP. A
  grid whose legs are all still resting shows a pending-only figure; a group
  with no SL or TP set anywhere shows "not set" instead of a misleading
  "$0.00"; the line is omitted entirely until the group's symbol has
  streamed via `SYMBOL_INFO` (see "Live prices" above) since the money
  conversion needs that symbol's `tickValue`/`tickSize`. The formula mirrors
  `grid_modify_calculator.dart`'s `riskUsd` and the bridge's
  `symbolExposure.ts` exactly -- `(|entry - stop| / tickSize) * tickValue *
  volume` per leg -- but is scoped to one group's legs rather than a whole
  symbol, and reports the TP side too, which neither of those does.
- A group card's header also has a "Scale In" (+) icon whenever the EA
  reports the group's `direction` in `BASKET_STATUS`: it opens a bottom
  sheet fixed to the group's symbol/direction with lots and Stop Loss
  prefilled from the group's smallest leg and current stop, then submits an
  ordinary `EXECUTE_ORDER` (SL required, confirmation dialog first) through
  the same path as the Execution tab. The new position arrives as its own
  group -- fresh orderId, not merged into the tapped one -- which the
  confirmation dialog says explicitly.
- A grid's Grid Controls panel has a **Trailing stop** switch beside "Let it run"
  (`SET_GRID_RUN_MODE`'s `trailingStop`). On arms the EA's Chandelier ATR trail so every open leg
  gets a stop that only ever tightens; off stops further tightening and leaves each leg on exactly
  the stop it already has -- nothing is widened and nothing is closed.
  The two switches are now **independent**. "Let it run" used to send its own value as
  `trailingStop` as well, so switching it on armed the trail as an invisible side effect: the grid's
  stops would then be re-priced every few seconds, moving legs well off the outer SL they were
  deployed with, with nothing in the UI saying so and no way to stop it. Each switch now sends the
  other's current value through unchanged, and the trail has a real off position.
  Armed state is optimistic like "Let it run" and Runner Isolation -- nothing reports it back from
  the EA -- but it is seeded from BOTH ways a trail can be armed: this switch, and the grid deploy
  form's own "Trailing stop on filled legs" checkbox (`AccountSnapshot.trailingOrderIds`). An app
  restart still loses it.
- Expanding a grid's group card on the Positions tab reveals a
  "Runner Isolation" switch (`SET_RUNNER_ISOLATION`, see `mt5_ea/README.md`
  for the rule's behaviour) -- only on grid groups (`Grid-L` tranches with a
  real `orderId`), since the EA's rule is per grid deploy. The switch is
  optimistic like the Basket Target/Trail/Time Exit ones, with one extra
  wrinkle its info icon spells out: the EA auto-disarms the rule itself once
  the grid empties -- by which point the card is gone anyway.
- The same panel's first control is **"Let it run"** (`SET_GRID_RUN_MODE`,
  see `mt5_ea/README.md`), with a confirmation dialog in *both* directions:
  switching on suspends that grid's give-back lock so the cycle runs to its
  profit target or outer SL and arms the Chandelier ATR trail on its open
  legs; switching off re-arms the lock, which on a grid already past its arm
  level and off its peak can close the cycle within seconds -- so it is
  every bit as consequential as suspending it. Optimistic like the Runner
  Isolation switch, and the trail is deliberately not disarmed on the way
  back off (the EA never widens a stop that is protecting an open position).
- Positions the EA does **not** own -- hand-opened trades and other EAs' --
  render in their own **"Not EA-managed"** section, separated out *before*
  grouping (they report an empty `orderId`, which the empty-orderId fallback
  would otherwise key by symbol and merge into whichever managed card shared
  it). They deliberately carry no Close, Modify SL/TP or Scale In: the EA
  refuses all three on a magic it does not own, and a button that silently
  fails is worse than no button. They get two controls that *do* work on an
  unowned ticket:
  - **Reduce** (`REDUCE_POSITION`) -- a per-ticket partial close with a
    percentage slider and a confirm dialog naming the resulting lot size.
    Works on any account, and is the only honest way to reduce a position on
    a netting one.
  - **Rescue** (`RESCUE_HEDGE`, behind the `showRescueHedge` flag which
    defaults **off**, unlike every other flag) -- freezes the position with
    an opposite-side hedge and works that hedge toward flat.

    **Not confined to this section.** When the EA has opted into
    `InpRescueAdoptOwnTranche` (see `mt5_ea/README.md`'s Rescue Hedge
    section), an app-opened tranche leg (EXECUTE_ORDER A/B/C) can be
    rescued too -- its row inside the tranche group card (not this
    "Not EA-managed" section, since it's still EA-managed) grows the same
    Rescue button, the same arm dialog (`showRescueArmDialog`, shared
    between both card types), and the same live panel once armed. Grid,
    Z VWAP and Profit Cycle legs never get one, opt-in or
    not -- see the eligibility note on `BasketPosition.isHedgeable`. The app
    never re-derives this itself: `rescueSlDistance`'s presence on a
    position (this section's or a tranche leg's) is the sole signal that
    Rescue is offered on it, since only the EA knows its own magic-band
    membership and `InpRescueAdopt*` input state.

    The gate **fails closed**: the control is disabled and relabelled
    "Rescue N/A" not only on a netting or exchange account but also when the
    margin mode is *unknown* (an EA build older than `ACCOUNT_INFO`'s
    `marginMode`). Every other unknown in this app fails open; this one must
    not, because an opposite-side order on a netting account closes the
    position rather than hedging it, and firing blind would do something
    other than what the button says. The EA re-checks the same gate and
    answers `RESCUE_REJECTED`, since the app's view is only as current as
    the last `ACCOUNT_INFO` it saw.

    The confirm dialog shows the **hedge stop distance** the EA will
    actually use, read from `BASKET_STATUS`'s per-position
    `rescueSlDistance` rather than computed here: it is scaled off the
    symbol's own ATR, which the app cannot see, and a mirrored copy would
    drift from what the hedge is really submitted with. Against an EA build
    that does not report it, the dialog says "The EA's default" rather than
    inventing a plausible figure the hedge would then contradict. An
    optional override box sits beside it; blank, zero or unparseable means
    "let the EA pick", which is what arming did unconditionally before the
    box existed, so it can only ever add an instruction and never lose one.
  - **Profit Cycle** (`START_PROFIT_CYCLE` / `STOP_PROFIT_CYCLE`, behind the
    `showProfitCycle` flag which also defaults **off**) — runs a small
    mean-reversion scalp ladder alongside the losing position and spends 80%
    of each scalp it banks buying that position back down.

    Unlike a Rescue Hedge, which freezes a loss, this genuinely makes it
    smaller: closing a slice realizes that slice of the loss, but the scalp
    paid for it rather than the trader's equity, and the 20% held back
    accumulates as a real gain.

    **The panel leads with net cash effect, not shaved volume, and that
    ordering is load-bearing.** A cycle whose scalps lose money still
    accumulates shaved volume from its wins, so volume alone reads as
    progress while the account goes backwards. The EA reports
    `netCashEffect` as its own field precisely so the app cannot show one
    without the other; the number is coloured, and the panel says outright
    when the cycle is underwater. The scalp win/loss split is shown for the
    same reason.

    Same hedging gate as Rescue and for the same reason — on a netting
    account an opposite-side scalp nets against the position being shaved
    instead of trading beside it. It also cannot start on a ticket that
    already has a rescue running: both features drive one losing position
    and would fight over it. The EA re-checks both and answers
    `PROFIT_CYCLE_REJECTED`.

    Stopping closes the scalp legs only. The position stays open at whatever
    size the shaves brought it to, and the confirm dialog says so — stopping
    an amortization is not a request to realize what is left of the loss,
    and the wire has no field that could ask for it.

    It ships OFF for the reason Rescue Hedge does, plus one more: it is the
    only feature in the app that opens positions on its own after being
    started.

    The confirm sheet leads with the current loss beside the target and says
    plainly that a hedge *freezes* a loss rather than reducing it, that it
    costs spread, commission and swap to do so, that it only improves if
    price swings enough for the harvest to out-earn those costs, and that
    **by default the EA auto-aborts and flattens once the combined loss
    reaches -$50** (`InpRescueMaxLossMoney`, adjustable in the EA's inputs;
    it shipped as `0` -- no automatic abort at all -- originally, but a
    choppy market can spend an entire cycle budget as realized hedge losses
    before a cycle-count cap alone would ever step in). A running rescue
    replaces both buttons with a live panel -- progress bar, banked profit,
    cycles used, how much is still to earn -- and a prominent Stop, which
    asks *which* of the three endings is meant (close the hedge, close both,
    or just stop watching) rather than guessing between outcomes that differ
    materially.

    The arm dialog also carries a **"Shrink the position as it banks"**
    switch, worded around what it *costs* rather than what it gains: turning
    it on spends banked hedge profit permanently closing part of the host
    while it's unhedged, which *realizes* that share of the loss -- it stops
    being on paper -- and leaves a smaller position using less margin and
    paying less swap each night. Off means the loss stays frozen at full
    size and banked profit just accumulates against it, exactly as before
    this switch existed. It starts **OFF every time** and is never
    remembered between arms -- this is the one control in the whole feature
    that closes part of the trader's own position, so each rescue chooses it
    deliberately rather than inheriting whatever the last one used.

    The running panel grows three more lines once there is something to
    show, each hidden until then rather than sitting there as a zero:
    what banked profit has spent on commission and swap so far (shown
    beside the banked figure, not netted into it -- it's what every harvest
    cycle is racing against); once a shave has actually happened, how much
    was permanently retired and how much of the loss that took; and while
    a hedge leg is running and has cleared its harvest floor, that it has
    peaked and a retrace now banks it -- the visible half of the give-back
    ratchet described in `mt5_ea/README.md`'s Rescue Hedge section.
  - **Hedge All** -- a button on the "Not EA-managed" section header,
    visible whenever at least one hand-opened position has no rescue running
    yet and behind the same `showRescueHedge` flag and hedging-account gate
    as the per-card Rescue button (disabled and relabelled "Hedge All N/A"
    on a netting/exchange/unknown-mode account, exactly like Rescue). One
    tap arms an **independent** rescue on every eligible position: there is
    no bulk wire command, it sends one ordinary `ARM` per ticket
    (`DashboardNotifier.armAllRescues`), so each rescue gets its own slot,
    its own progress, and its own Stop. The confirm dialog shows the
    combined floating loss across every position about to be hedged and
    carries the same freezes-not-reduces and default-abort wording as the
    single-position sheet, multiplied by however many positions are
    included. `InpRescueMaxConcurrent` ships as `1000` (was `2`) precisely
    so this button is never refused for hitting the concurrency ceiling on
    an account with many manual positions open.
- The same panel has an **"Edit grid"** row (`MODIFY_GRID`, see
  `mt5_ea/README.md`) opening a sheet for the grid's shared outer stop, its
  TP1/TP2/TP3 bucket prices, and the size of each resting leg. Before this,
  a grid's stop was fixed at deploy -- the only way out was cancelling every
  pending order and redeploying.

  The sheet's risk rows are the point of it. A grid's outer stop is carried
  by *every* leg, so moving it re-prices the legs that have already filled
  as well as the ones still resting -- "I'm only moving the stop on the
  orders that haven't triggered" is the natural and wrong reading. The sheet
  therefore shows current vs. projected risk split by open/resting
  (`core/utils/grid_modify_calculator.dart`, which mirrors the bridge's
  `checkGridModifyRisk` exactly so the previewed figure is the one the
  bridge decides on), and the confirmation dialog names how many legs in
  total the change reaches. A stop on the wrong side of the ladder is caught
  locally by the existing `validateGridOuterStopLoss` and never sent; one
  that pushes combined risk over the bridge's ceiling comes back as a
  `GRID_RISK_EXCEEDED` blocked-action card with **no** "Trade Anyway".

  Resizing a resting leg cancels it and places a replacement at the same
  price, so it gets a new ticket -- the sheet says so. Not optimistic: every
  field this changes is reported on the next `BASKET_STATUS`, so showing a
  new stop before the EA confirmed it would mean showing one the bridge or
  the broker may have refused. A Dormant/Pending grid is editable too (via
  the same sheet on its pending card); it has no orders yet, so the change
  applies when it activates.
- Resting orders render inside the same group card as a grid's filled legs,
  under a "Resting orders" divider -- dimmed, with no P&L badge (they have
  cost nothing yet) and no swipe actions, since the only edits offered on
  them go through Edit grid where the change can be priced against the whole
  ladder. A grid that has filled *nothing* still gets a card, built entirely
  from its resting legs; before `BASKET_STATUS` reported working orders such
  a grid was invisible, and the EA suppressed the broadcast outright. The
  empty state is correspondingly "No open positions or pending orders."
- The same grid group card also has a "Reset Zone" row (`RESET_ZONE`, see
  `mt5_ea/README.md`'s Zone Exhaustion Guard section) with a confirmation
  dialog before sending -- it clears every currently-exhausted level in
  that grid and has the EA immediately resubmit a fresh order at each one.
  Grid-wide only for now (no per-level picker): an exhausted level has
  neither a position nor a resting order, so it appears in neither half of
  `BASKET_STATUS` and the app cannot tell which levels they are.
- The Activity tab's Recent Activity panel opens with a **"Grid Cycles"**
  section when a Scalp Grid has banked one (`GRID_CYCLE`, held in
  `AccountSnapshot.recentGridCycles`, capped at 20): what the cycle banked
  against the peak it was trailing, whether the profit target or the
  give-back lock ended it, and whether another cycle follows. It exists
  because a banked cycle closes every leg and cancels every pending at once
  and leaves no other trace -- the legs simply leave `BASKET_STATUS`, and
  the individual closes carry nothing that ties them back to the grid, so
  without this a normal recycle is indistinguishable from the grid having
  been deleted.
- The Activity tab opens with a "Market Watch" section
  (`features/activity/widgets/market_watch_panel.dart`): a reorderable
  (long-press + drag, order persisted via SharedPreferences --
  `core/settings/watchlist_repository.dart`) favorite-pairs list; tapping a
  pair opens a full-screen TradingView Advanced Chart in a webview
  (`tradingview_chart_screen.dart`, `webview_flutter`). The chart is
  **visual context only**: it loads tv.js from TradingView's CDN (needs
  internet) and shows TradingView's own market feed, which is a different
  price source than the broker feed the EA actually trades -- and
  broker-suffixed symbols (`EURUSDm`) may not resolve there at all.
  Symbols are whitelist-sanitized (`A-Z0-9.`) before being interpolated
  into the webview HTML, so a typed watchlist entry can't inject markup.
  Like the keep-alive service, the webview itself is not exercised by
  `flutter test` (no platform implementation in the harness) and hasn't
  been device-verified in this repo's environment.
- The Dashboard tab's "Accounts" section (`_AccountHub`/`_AccountCard` in
  `screens/dashboard_tab.dart`) is a horizontally scrollable card per
  connected MT5 terminal (Balance/Equity/estimated Margin Level) -- tapping
  one calls `DashboardNotifier.selectAccount`, the same call the AppBar's
  `AccountSelector` dropdown makes, so either one changes which account
  every other tab (Execution/Positions/Activity) reads.
