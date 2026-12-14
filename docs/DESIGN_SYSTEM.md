# MetaTraderX design system

A data-dense trading client that has to stay readable at a glance, in a car
park in daylight and in bed at midnight. Hence: two themes, both first-class,
built from one set of semantic tokens -- and five **designs** layered on top,
picked in Settings › Appearance.

- **Implementation:** `android_app/lib/core/theme/`
- **Visual reference:** [`design/metatraderx_dashboard_reference.jsx`](design/metatraderx_dashboard_reference.jsx) — React + Tailwind, with a working theme toggle
- **Interactive version of this page:** <https://claude.ai/code/artifact/5e47a080-2cfb-4ca2-b781-3aba2d1141f5> — flip the theme and watch the token table follow
- **Rollout plan:** Phases 8–15 in [`USABILITY_ROADMAP.md`](USABILITY_ROADMAP.md)

---

## 1. Token architecture

### Colour

Every colour is named for **what it means**, never for what it looks like.
There is no `grey800` or `amber`; there is `surfaceRaised` and `brand`. That is
what lets one call site serve both themes.

| Token | Dark | Light | Used for |
|---|---|---|---|
| `background` | `#0A0B10` | `#F6F8FA` | Scaffold ground. Deep obsidian / soft neutral — never pure white, because white cards need something to sit on |
| `surface` | `#141620` | `#FFFFFF` | Cards, panels |
| `surfaceRaised` | `#1C1F2E` | `#FFFFFF` | Nested surfaces, pressed states, chart tracks |
| `border` | `#2A2E42` | `#E2E8F0` | The 1px hairline on every container |
| `textPrimary` | `#FFFFFF` | `#0F172A` | Figures, titles. Deep slate rather than black in light mode |
| `textSecondary` | `#8E95A5` | `#64748B` | Labels, units, captions |
| `brand` | `#F59E0B` | `#D97706` | FAB, active nav item, primary CTA, AI accent |
| `positive` | `#10B981` | `#0D9488` | Profit, connected, armed, completed |
| `negative` | `#F43F5E` | `#E11D48` | Loss, drawdown limits, warnings, PANIC |

**Text on an accent fill.** `onBrand` is set per design. `onPositive` and
`onNegative` are derived: black or white, whichever contrasts more with that
palette's `positive` / `negative` (`AppTokens.readableOn` does the same for any
other fill, such as a chart line's tag). `app_design_test` asserts at least
4.5:1 for both in every design and brightness. Never hard-code white on an
accent: it measured 1.7-3.8:1 on the dark palettes. The theme maps
`onError`, `onSecondary`, `onSurfaceVariant`, `tertiary*` and `inverse*` to
tokens, so Material widgets that read those slots follow the design too.

**Why the accents differ per theme.** `#F59E0B` on white fails contrast; the
light variants are each a step darker so the *same meaning* stays equally
legible on the opposite ground. The three accents keep their hue across themes
— amber stays amber — so the vocabulary is learned once.

### Elevation: the one thing that genuinely inverts

| | Dark | Light |
|---|---|---|
| Card separation | 1px `border`, **no shadow** | soft shadow `0 1px 3px rgba(15,23,42,.08)` + 1px `border` |
| `surfaceRaised` vs `surface` | a lighter fill | **identical** — the shadow does the work |

A shadow on an obsidian ground is invisible, and a lighter-fill "raised" card
on white just looks dirty. `AppTokens.cardShadow` returns an empty list in dark
mode, so this is one branch in one place rather than a decision at every card.

### Derived colour

| Helper | Dark | Light | Purpose |
|---|---|---|---|
| `fillOf(accent)` | accent @ 12% | accent @ 8% | The design's "low-opacity container fills" |
| `strokeOf(accent)` | accent @ 38% | accent @ 28% | The border matching a `fillOf` fill |
| `glow(accent)` | accent @ 45%, blur 24 | accent @ 28%, blur 16 | The FAB's halo |

Light tints more weakly on purpose: the same alpha reads far louder over white
than over obsidian.

### `pnl(value)` — the one that matters

```dart
Color pnl(num value) {
  if (value > 0) return positive;
  if (value < 0) return negative;
  return textSecondary;
}
```

This replaced 39 hand-written `Colors.green.shade600` / `Colors.red.shade600`
decisions across 14 files. **Exactly zero resolves to `textSecondary`, not
green** — a basket sitting flat is not a winning one, and painting it as profit
overstates it.

### Scales

Brightness-invariant, so they are plain `const` rather than theme lookups —
which also keeps `const SizedBox(...)` intact at ~200 call sites.

| Scale | Values |
|---|---|
| Spacing | 4 · 8 · 12 · 16 · 20 · 24 · 32 (16 is the page/card default) |
| Radius | `sm` 12 (chips, inputs) · `md` 16 (cards) · `lg` 20 (hero, sheets) · `pill` 999 |
| Stroke | `hairline` 1 · `emphasis` 1.5 (focus, selection) |
| Type | display 28/600 · title 20/600 · subtitle 16/600 · body 14/400 · label 12/500 |
| Motion | theme switch 220ms · tab slide 250ms |

**All numeric text uses `FontFeature.tabularFigures()`.** Proportional digits
change width as they change value, so a live P&L re-flows on every tick and the
decimal point wanders. In a screen full of ticking money that is not cosmetic.

### How a widget reads a token

```dart
Text(signed(pnl), style: TextStyle(color: context.tokens.pnl(pnl)))
```

Colours are a `ThemeExtension<AppTokens>` rather than statics behind an
`isDark` flag, because six widgets already recomputed brightness and branched
by hand — the extension resolves it once — and because `lerp` makes the theme
switch animate rather than snap.

`context.tokens` falls back to the dark palette when no extension is
registered, so a widget pumped bare in a test still renders.

### Designs (`app_design.dart`)

A design is a named pair of `AppTokens` (dark and light) plus an `AppShape`.
Light/Dark/System still picks the brightness; the design picks the look.

| Design | Look |
|---|---|
| **Classic** (default) | Obsidian and amber -- the original palette, byte-identical and pinned by `design_token_parity_test` |
| **Midnight** | Deep navy, electric blue, glassy surfaces |
| **Carbon** | True black, lime accent, tight corners -- the densest |
| **Aurora** | Violet → teal gradient, soft rounded cards |
| **Chronograph** | Obsidian dial, gilt indices, engraved labels -- a precision instrument. Bundled Geist + Michroma fonts (SIL OFL), watch-dial gauges, gilt crown FAB |

**Ornaments** (`app_ornament.dart`, read via `context.ornament`) are the
component flourishes that are neither colour nor radius: single-ring gauges
drawn as watch sub-dials, the crown FAB and nav index tick, engraved section
labels (`context.sectionLabel`), split hero figures and a once-per-launch
entrance, plus three control changes -- Execution picks Buy/Sell by tapping
the live Sell (bid) / Buy (ask) cell (`quoteCells`), position cards draw an
SL-entry-now-TP track (`priceTrack`, `core/utils/price_track.dart`), and the
lock screen uses the app's own number pad (`pinPad`). All three set the same
state and take the same paths as the controls they replace (OrderSide, the
position's own levels, `verifyPin`). Every design but Chronograph carries `AppOrnament.none`, so their
rendering is unchanged. Motion rules: every animation ends (nothing loops,
an idle screen schedules no frames), only transform/opacity animate, the
entrance plays once per launch, and the system's reduce-motion setting lands
everything on its final frame.

- Stored under the `ui_design` SharedPreferences key (`design_providers.dart`).
- Every hex value lives in `lib/core/theme/` (`no_raw_colors_test` enforces it).
- `AppTokens` gained `onBrand` (text on a brand fill -- no more
  `isDark ? black : white`), `brandAlt` and a nullable `heroGradient`, then
  the derived `onPositive` / `onNegative` (December 2026).
- Every design is rendered in light and dark at 1.0x and 1.3x text by
  `test/all_looks_sweep_test.dart`; design rules are counted by
  `android_app/tool/ui_scan.py` (ratcheted, see `tool/ui_rules.json`).
- `AppShape` is a second `ThemeExtension`, read via `context.shape`: card,
  chip and hero radii. Cards, panels and block chrome use it rather than
  hard-coded `BorderRadius`, so Carbon is square and Aurora is soft without
  a single widget branching on the design.
- Adding a design: add the enum value with its tokens and shape; the Settings
  picker and `app_design_test`'s contrast loop pick it up automatically.

---

## 1b. Vocabulary — wire names vs trader-facing names

The EA and the wire protocol identify strategies by letter code. The app never
shows a trader a letter code. These are the only two vocabularies, and this
table is the mapping between them:

| Wire / MQL5 (never displayed) | Trader-facing name |
|---|---|
| `DEPLOY_STRATEGY_X`, `StrategyXGrid.mqh`, `STRATEGY_X_GRID` | **Grid** |
| `DEPLOY_STRATEGY_Z_VWAP`, `StrategyZ_VWAP.mqh` | **VWAP Fade** |
| `DEPLOY_TRADE_ZONE`, `TradeZones.mqh`, `TRADE_ZONES_STATUS` | **Zones** (a Buy or Sell price band holding a ladder of limit orders). Not the Grid's **Zone guard** (`RESET_ZONE`, `GRID_ZONE_STATUS`), which is a different feature that shares the word |

`VWAP Fade` was labelled "Scalping" until it collided with the **Scalp Grid
preset** button inside the Grid form — two unrelated features sharing one word,
one of them not even the same strategy. The preset kept its name (it is the EA's
own term for that profit-cycle shape); the mode was renamed for what it does.

Two words that look interchangeable but are not, and must not be merged:

- **Basket** — every position and order this EA instance owns, account-wide,
  across all symbols and all strategies. Scoped by `IsOurMagic()`.
- **Grid** — one `DEPLOY_STRATEGY_X` ladder of legs on one symbol. Scoped by
  `IsGridMagic()`, a strict subset of `IsOurMagic()`.

Every exit rule exists as a matched pair across those two scopes
(`SET_BASKET_TARGET` flattens everything via `NukeAll()`; `gridTpPercent` closes
one `gridId`). Collapsing the vocabulary would erase a distinction the risk
model depends on.

Renaming rule: display text is free to change, wire tokens are not.
`core/utils/wire_labels.dart` is the layer that separates them, and
feature-flag `id:` values are persisted storage keys — changing one silently
resets that preference for every existing user.

---

## 1c. Feel — haptics and live figures

Colour and shape say what something *is*; feel says what just *happened*.
Both follow the motion rules above: every animation ends, only opacity and
transform animate, and reduce-motion lands on the final frame.

### Haptics (`lib/core/feedback/app_haptics.dart`)

Four meanings, used everywhere and never mixed. Call sites use `AppHaptics`,
never `HapticFeedback` directly, so a pulse always means the same thing.
Android's own Vibration & haptics setting still governs all of them.

| Call | Platform pulse | Means | Used by |
|---|---|---|---|
| `selection()` | selection click | Moved between choices | Bottom-bar tabs, Buy/Sell and the quote cells, a swipe-to-close passing its threshold |
| `tap()` | light | The bridge accepted a command | The ACK toast |
| `commit()` | medium | Something just left the phone | BUY/SELL and Trade anyway, a routine (`danger: false`) confirmation |
| `alarm()` | heavy | Something is closing, or was refused | Every destructive confirmation (`confirmDestructiveAction` — PANIC included), the ERROR toast |

The destructive pulse lives in `confirmDestructiveAction` itself, so a new
close/cancel control gets it by going through the helper it already has to
use. Cancelling a dialog is silent.

### Live figures (`lib/widgets/live_flash.dart`)

`LiveFlash` gives a figure that moved a one-shot tint behind it, in the
positive colour when it rose and the negative one when it fell, fading out
over `AppMotion.flash` (600 ms). The quote-board idiom: the direction of the
last move is felt before the digits are read.

- **Only a change flashes.** The first reading, an unchanged value, an unknown
  one (`--`) and a different `identity` (a reused row now showing another
  position, or the account switcher swapping whose figures these are) do not.
- **P&L only** — the hero's floating line, the Positions summary, position
  pills, group badges, hand-opened buckets and account rows. Equity, prices
  and counts stay still; a screen where everything blinks says nothing.
- **Zero layout cost.** The tint bleeds outside the figure without taking
  space, and sits behind a `RepaintBoundary`.

Every `PnlText` also uses tabular figures by default now, unless the caller's
style names its own features.

### Live or not: the connection banner

`ConnectionBanner` (`lib/features/main/widgets/connection_banner.dart`) is a
slim strip under the app bar that says, on every tab, when the figures may not
be live, with the one action that helps:

| State | Says | Action |
|---|---|---|
| Connecting / reconnecting | Reconnecting to the bridge… | — |
| Disconnected | No connection to the bridge — figures may be out of date. | Retry (`reconnectNow`) |
| Connected, nothing arriving (`telemetryStale`) | The bridge isn't answering — … | Reconnect (`reconnectAfterResume`) |
| Selected account in `staleAccountIds` | This account's MT5 terminal isn't reporting — … | — |

**One signal per state, per screen.** On the Dashboard the connection pill
already states connecting/offline, so the banner only adds what the pill
cannot show — a quiet bridge, a quiet terminal. It opens and shuts once per
change, carries no spinner (nothing loops), and is a screen-reader live region.

### What survives a tab switch

The shell's `PageView` keeps only the visible page, so every other tab is
rebuilt on the way back. What is kept is deliberate, session-only, and lives in
the route's `PageStorage` under **explicit identifiers**
(`lib/widgets/view_memory.dart`) — never via a `PageStorageKey`, which would
hand its slot to every unkeyed scroll view nested inside (a chip row inside a
keyed section reads the section's `bool` as its scroll offset, and crashes).

- **Execution** keeps its mode. In Manual the whole ticket is kept alive —
  side, SL/TP, size, the order strip — and its symbol keeps streaming. The
  strategy forms start fresh: each watches the whole dashboard state and would
  rebuild on every tick off screen.
- **Every tab** resumes at its scroll offset (`RememberedScroll`).
- **Sections and groups** stay open or shut (`CollapsibleSectionCard`,
  `PositionGroupCard`).
- **Positions** keeps its search, filter, sort and layout; a restored search
  does not take focus, so the keyboard stays down.

The Dashboard also pulls to refresh: with no connection it retries now, with a
quiet bridge it forces a fresh socket, and on a healthy link it re-asks for the
risk reading — everything else is pushed by the bridge as it changes.

---

## 2. Screens

### Blocks (`lib/core/layout/`, `lib/widgets/blocks/`)

Dashboard and Positions are built from **blocks** the trader can add,
remove, reorder and resize from the **Customize** button in the AppBar.

- `BlockSpec` declares a block: id, title, icon, allowed sizes, default size,
  default visibility. `BlockLayout` is the saved order/visibility/size, stored
  per screen under `ui_layout_<screen>_v1`. Decoding is tolerant: unknown ids
  are dropped, and a block added in a later release slots in after its
  registry predecessor without disturbing the rest of a saved layout.
- Sizes: **S** is a half-width tile -- two adjacent S blocks share a row;
  **M** is full-width and compact; **L** is full-width and detailed.
- `buildBlockSlivers` renders the layout into one `CustomScrollView`, so a
  long list block (hand-opened positions) stays lazy. A tile that expands
  (Emergency, Basket) renders its full-width detail below its row.
- Defaults are **essentials only**; everything else is one tap away in the
  sheet's *Add blocks* list. A block turned off by a Settings flag stays
  listed but marked "Disabled in Settings".


Five destinations. The centre one is a docked, glowing FAB rather than a bar
item: **Execution is the only place in the nav that can open a position**, and
elevating it says so.

```
  Dashboard(0)   Positions(2)   ( FAB → Execution(1) )   Analytics(3)   Settings
                                                            (Market(4): swipe past Analytics)
```

Visual order deliberately differs from index order — the constants in
`selected_tab_provider.dart` are unchanged, so nothing that jumps between tabs
had to be renumbered. Settings is the fifth bar item but not a page: it opens
as a pushed route. Market is the fifth page, reached by swiping past
Analytics, and the Assistant is a floating "Ask AI" chip when its flag is on.

The four non-centre items keep visible text labels. Icon-only bars assume you
recognise the glyphs, and the widget tests tap these by label. The current
item shows its filled icon, and Positions carries a count of open positions
(brand-coloured — an open position is not an error; hidden at zero).

**A tap fades, a swipe slides.** Tapping a destination jumps straight to it
and fades it in (0.97 → 1 scale, `AppMotion.fadeThrough`) — Material's
fade-through for top-level destinations. It used to slide through every page
in between, flashing their titles and building (then disposing) each one on
the way past. Swiping still slides, because there the pages in between are
the point.

### Dashboard — "am I okay?"

Answerable in one glance, without scrolling.

Default blocks, top to bottom (Exposure, Smart tip and Market sessions are
opt-in):

1. Connection pill + latency (carries the reconnect button)
2. **Accounts** -- every connected terminal as a full-width row, stacked
   vertically: all of them visible, nothing scrolled sideways or cut off.
   Status dot (live / stale), name, equity, floating P&L, and a badge on
   accounts that orders are copied to. Tap a row to switch the whole app to
   it. The AppBar's compact account chip opens the same list in a sheet.
3. **Hero:** equity, floating P&L in `pnl()` colour, then balance and session
   realized P&L as supporting figures, then the gradient equity sparkline
4. **Ring:** drawdown used against its ceiling, headroom % in the middle
5. Inline AI nudge card
6. **Working set:** EA-owned positions, hand-opened positions and resting
   pendings, counted separately
7. **Segmented bar:** exposure by symbol, from `SymbolExposureEntry`
8. One **Automation** card holding the Global Basket Breakeven and
   Auto-Strategy switches. Both are written optimistically and reconciled by
   the EA's own `BASKET_STATUS` / `AUTO_STRATEGY_STATUS` broadcast — and rolled
   back on `TERMINAL_NOT_CONNECTED`, since with no EA attached the
   reconciliation that would correct them can never arrive. A master switch
   reading "Armed" for a command nothing received is the same class of lie as
   the two risk readings above.

Every figure appears exactly once. Balance and equity each used to render three
times over (an account card, a ring legend, and a metrics panel) and the broker
name three times including a titled card of its own — it is now carried by the
Accounts block alone.

Two honesty rules this screen exists to demonstrate:

- **Unknown is not zero.** `strategyRecommendation` only arrives in reply to a
  `GET_REGIME_SNAPSHOT`, so a fresh launch has no drawdown reading at all. The
  ring renders `--` in `textSecondary` rather than a 0% ring in `positive` — the
  latter told a trader their risk budget was intact when the app had simply
  never been told. `DashboardNotifier.refreshRiskReading` now asks on the
  Dashboard's behalf instead of leaving the ring blank until someone visits
  Execution.
- **Name the figure you actually have.** There is no margin-used field on the
  wire, so MT5 margin level cannot be computed. What the app has is
  `AccountSnapshot.equityToBalancePercent`, and that is what it now says. It was
  previously labelled "Margin level" and scaled against an arbitrary 1000%,
  which left the ring ~10% filled permanently.

The equity series is session-local and the UI says so, rather than implying
history the app does not keep. Session realized P&L is folded from the retained
`TRADE_UPDATE` window (capped at 50) by `SessionTradeStats`, shared with the
Analytics tab, and is labelled as session-scoped for the same reason.

### Positions — the list

The most safety-critical screen, and the one that has to scale to dozens of
legs. Search / filter / sort header; grouping by `orderId` preserved;
swipe-to-close preserved; per-pair weighted-average panel; all ten confirmation
dialogs preserved. Managed and hand-opened legs stay visually distinct — the EA
does not own the latter, and no bulk action touches them.

Blocks: **P&L summary**, **Exposure**, **Parked & blocked**, **Positions**
and **Hand-opened** by default; **Emergency**, **Basket** and **Averages per
pair** are opt-in. PANIC stays in the main shell's AppBar whatever the layout
(it is not on pushed routes such as Settings). Its confirmation names the
account and which positions it closes, per the Basket Command Scope. The search /
filter bar sits above whichever list block comes first. Size L on the
Positions list opens every group card; on Hand-opened it opens every bucket.

### Execution — the ticket

Reads as one linear decision, top to bottom:

```
symbol · price
⟨ Manual │ Grid │ VWAP Fade ⟩    ← strategy, first
⟨   Buy   │   Sell   ⟩           ← direction, before any field
quick fill: [0.5%] [1%] [2%] […] ← direction-aware
size · stop loss · risk preview  ← essentials only
▸ Advanced  TP · comment · copier
[        BUY 2338.12        ]    ← one action, stating itself
```

Three things this fixes. The tab used to hold **two ways to open a position**,
the second buried in a collapsed "Advanced Parameters" panel. It had **two
unrelated controls both called "Strategy"**. And direction was chosen **last**,
which forced a typed SL/TP price to *infer* which side you meant — and silently
mirror itself if you then pressed the other button.

**Stop Loss is not optional and does not go under Advanced.** The bridge and
the EA each independently reject an order without one.

**The ticket says exactly what it will send — once.**

- *One order per tap.* After BUY/SELL the button reads "Sending…" and stays
  disabled until that order's TRADE_UPDATE or a rejection arrives (or 10 s
  pass, when the strip says to check Positions before sending again). It used
  to re-enable the moment the frame was signed, so a second tap was a second
  order.
- *The SL/TP box sends only what it shows.* A typed price that cannot be used
  for the chosen side — past the market, inside the spread, not a number —
  clears the distance behind it and says why ("A Buy stop goes below
  1.08514"), and the ticket refuses to send. The reason appears after a pause
  in typing, or at once when the market moves through a typed price. Before,
  the box kept the last valid distance: typing 1.0860 for a Buy passes through
  "1.08", so a 1.0800 stop went out under a box showing 1.0860.
- *Prices that stop are labelled.* "Indicative" follows a one-shot timer armed
  by each tick, so a price that stops updating is marked within ~8 s — the
  label used to appear only when a new tick rebuilt the row, i.e. never when
  it mattered. Nothing runs while prices flow.
- *The preview sizes like the send*, drawdown cap included.
- *A decimal comma is a point* in every numeric field, so a European keypad no
  longer turns "1,0850" into "10850".

### Analytics — "what has been happening?"

Full-width gradient equity curve; grid-cycle win rate as rings; per-symbol
performance as segmented bars; regime timeline. Structure Map entry stays
behind its visibility flag.

### AI Assistant — "explain it to me"

Conversational column with pre-set query pills: *Where's my drawdown? · What's
XAUUSD costing me? · Is this a trending market? · What's my biggest exposure?*

**Answered by a language model on the bridge.** Every question goes to the
bridge as `Q_ASSISTANT` with an allow-listed account context; the bridge
relays it to whichever LLM provider its operator configured
(`vps_bridge/src/assistant/`). The privacy sheet (the (i) button) says that
data leaves the device. It is **read-only**: it never places, modifies or
closes a trade, and the model reaches more data only through read-only
lookups that the answer names. When proposals are allowed, it can suggest a
settings change, shown as a card built from the proposal payload; Apply opens
the same confirm gates as the Settings screen. (Earlier versions answered five
fixed questions on-device; that path is gone.)

---

## 3. Rules

1. **Hex literals live in `app_colors.dart` and nowhere else** in `lib/`.
   Enforced by `test/no_raw_colors_test.dart`. One documented exemption:
   `tradingview_chart_screen.dart`'s `#131722` matches TradingView's own canvas
   and prevents a flash on load.
2. **P&L colour comes from `tokens.pnl()`**, never a hand-picked swatch.
3. **Every new UI block honours its `FeatureFlags` visibility flag.** A block
   with no flag is a Dynamic Visibility Engine regression that no test catches.
4. **Money, prices and percentages use tabular figures.**
5. **Destructive actions confirm and name their blast radius** — counts and
   live P&L, not a generic "are you sure?". PANIC is the exception that proves
   it: it confirms, but stays enabled even when the last reading says nothing
   is open, because refusing to fire on a stale zero is the exact failure a
   panic button exists to avoid.
6. **Copy states limits honestly.** "A hedge does not reduce a loss — it
   freezes it" is the register. Never promise a guarantee the system cannot
   keep.
7. **Check both themes.** Dark is primary, light is not an afterthought — it
   was one for the app's whole history before this system, and it showed.
