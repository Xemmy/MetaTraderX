# Analytics tab — progressive disclosure

> **Status: IMPLEMENTED**, on the user's later explicit go-ahead ("Execute it"). The
> line references below still point at `a834373`, the commit this plan was written
> against, and are now historical rather than current. There is **no Flutter SDK in
> this container**, so the change has not been compiled, `flutter analyze`'d, or
> `flutter test`'d locally — the `android-apk.yml` CI run on
> `claude/trade-manager-ecosystem-ydk7np` is the real verification; see this plan's
> own Verification section for what to check there and on a device.
>
> Scope is **app-only**. No schema change, no payload field, no wire change, and
> therefore no `vps_bridge` or `mt5_ea` version bump — only `android_app/pubspec.yaml`,
> bumped to `1.6.0+8`.

## Context

The tab labelled **Analytics** in the bottom nav is
`android_app/lib/features/activity/screens/activity_tab.dart`. The code deliberately
keeps the `Activity` name — `selected_tab_provider.dart:36` documents the split, and
`docs/NEWS_FEED_PLAN.md:94-104` states the rule outright: user-facing strings say what
the trader sees, the folder stays `lib/features/activity/`. **Do not create
`lib/features/analytics/`** while implementing this.

`ActivityTab.build` (lines 40–84) is a flat `ListView` of ten stacked children, every
one of them rendered on every build:

| # | Line | Item | Gate |
|---|------|------|------|
| 1–2 | 53–55 | `Text('Market Watch')` + `MarketWatchPanel` | always |
| 3 | 56–59 | `AlertsPanel` | `showAlerts` |
| 4 | 60–65 | `Text('Structure Map')` + `StructureMapCard` | `showStructureMap` |
| 5 | 66–69 | `NewsPanel` | `showNews` |
| 6 | 71 | `_StatsGrid` — 2-col `MetricTile`s (Realized P/L, Win Rate, ± latency) | always |
| 7–8 | 73–75 | `Text('Performance')` + `_PerformanceSection` (four cards) | always |
| 9–10 | 77–79 | `Text('Execution Log')` + `RecentActivityPanel` | always |

With every visibility flag on, that is a very long scroll across surfaces with almost
nothing in common — a reorderable watchlist, an alert-rule editor, a news feed, four
charts, and an uncapped event log — and no way to put any of it away. Phase 13b
(`docs/USABILITY_ROADMAP.md:730`) added the four Performance cards to a screen that was
already full, and nothing has been folded up since.

**Intended outcome:** opening Analytics shows a short, clean list of collapsed section
headers and nothing else. Every existing surface stays reachable — one tap on its header
opens it in place. Nothing is removed, no data changes, no wire change.

### Decisions locked with the user

- **Default view: nothing expanded.** Not "keep the metrics pinned on top" — the ask was
  simple and clean, so *every* group starts collapsed, Market Watch included.
- **Expand style: collapsible sections in place.** Reuse the house widget
  `lib/widgets/collapsible_section_card.dart`, exactly as `settings_tab.dart:104-171`
  already uses it. Multiple sections may be open at once. Not a "Show more" button, not
  a bottom-sheet menu, not a push-per-section navigation.
- **Persistence: none.** Sections reset to collapsed on every fresh launch — session-only,
  matching how `settings_tab.dart` behaves today. No new persisted preference, no
  repository change, no migration.

## The section model

Six sections, in the tab's **current** top-to-bottom order. That order is deliberately
unchanged: this plan folds the screen up, it does not re-rank it. (Leading with
Performance is arguably more honest for a tab called Analytics, but it is a separate
argument and should not ride along inside a layout change.)

| Section | Body | Accent | Icon |
|---|---|---|---|
| Market Watch | `MarketWatchPanel` | `context.tokens.brand` | `candlestick_chart_outlined` |
| Alerts (`showAlerts`) | `AlertsPanel` | `AppColors.categoryPurple` | `notifications_active_outlined` |
| Structure Map (`showStructureMap`) | `StructureMapCard` | `AppColors.categoryBlueGrey` | `account_tree_outlined` |
| News (`showNews`) | `NewsPanel` | `AppColors.categoryIndigo` | `newspaper_outlined` |
| Performance | `_StatsGrid` **+** `_PerformanceSection`'s four cards | `AppColors.categoryBlue` | `insights_outlined` |
| Execution Log | `RecentActivityPanel` | `context.tokens.positive` | `receipt_long_outlined` |

Two notes on that table:

- **The stats grid folds into Performance** rather than becoming a seventh header.
  `activity_tab.dart:122-125`'s own comment already describes `_PerformanceSection` as
  "the visual counterpart to `_StatsGrid`'s numbers" — this puts them in one box, which
  is what that comment was always describing.
- Accents must be token constants (`context.tokens.*` or `AppColors.category*`);
  `test/no_raw_colors_test.dart` fails the build on a literal `Color(0x...)`.
  `context.tokens.positive` on Execution Log is a non-P&L use of a P&L colour —
  `settings_tab.dart:212` sets that precedent for the Positions section, but these
  assignments are the most negotiable part of this plan.

### Collapsed headers must still say something

An all-collapsed screen is only clean if it is not also blind. `CollapsibleSectionCard`
takes a `subtitle` (`collapsible_section_card.dart:40`, rendered at 87–89); use it to
carry one line of live state per section, so the screen is readable without opening
anything:

| Section | Subtitle | Source |
|---|---|---|
| Market Watch | `'6 pairs'` / `'No pairs yet'` | `watchlistProvider` |
| Alerts | `'3 rules armed'` / `'No alerts set'` | `alertRulesProvider` |
| Structure Map | the existing summary line (`'EURUSD H4 bullish · …'`) or `'Waiting for the first reading'` | the string `structure_map_card.dart:29-38` already builds |
| News | `'4 events today'` / `'No news yet'` | `newsFeedProvider` |
| Performance | `'+182.40 realized · 64% win rate'`, or `'No closed trades yet'` when `closedCount == 0` | the `SessionTradeStats` the tab already computes at line 47 |
| Execution Log | `'12 events'` / `'No trade activity yet'` | `recentTradeUpdates.length + recentGridCycles.length` |

This matters most for News. Today an unread event is visible on the tab as soon as you
land; collapsed, the count on the header is the *only* thing that says so.

## Implementation

### 1. Rewrite `ActivityTab.build` (`activity_tab.dart:40-84`)

Keep the `SafeArea > ListView` and every `ref.watch` already there; add
`watchlistProvider`, `alertRulesProvider` and `newsFeedProvider` watches to feed the
subtitles. Replace the ten flat children with six `CollapsibleSectionCard`s, each left
at the widget's default `initiallyExpanded: false` (pass nothing) with `forceExpanded`
unused — there is no search on this tab to force sections open.

`CollapsibleSectionCard` supplies its own `margin: EdgeInsets.only(bottom: 10)`
(line 70), so the `SizedBox(height: 24)` spacers go, and the four
`Text(..., titleMedium)` headings go with them — the section titles replace them.

`_StatsGrid`, `_PerformanceSection`, `_PerformanceCard`, `_EquityCurveCard`,
`_GridCycleStats`, `_GridCycleRingCard`, `_StatRow`, `_SymbolPerformanceCard` and
`_RegimeTimelineCard` (lines 87–395) are **unchanged**. They simply become `children:`
of the Performance card instead of top-level list entries.

### 2. Strip the panels' own chrome — the one genuinely fiddly part

Four of the six bodies wrap themselves in a `Card`, and two of those also render their
own title row. Dropped straight into a `CollapsibleSectionCard` they double-frame and
double-title ("Alerts" sitting under "Alerts").

Add an `embedded` named parameter (default `false`) to each, dropping the outer `Card`
and the now-redundant **title text** while **keeping every action control**:

- `market_watch_panel.dart:49` — drop the `Card`; keep the `ReorderableListView` and the
  add-pair row. It is already `shrinkWrap: true` with `NeverScrollableScrollPhysics`
  (lines 65–66, and the class comment at 14–15 says the outer list owns scrolling), so
  it nests without further work.
- `alerts_panel.dart:23-36` — drop the `Card` and the `Text('Alerts')`; the
  `FeatureInfoIcon` and the add button move into a right-aligned control row at the top
  of the body.
- `news_panel.dart` — drop the `Card` and the title; **the refresh button and the
  currency filter toggle in its header must survive** into that same control row. Losing
  the filter would silently change what the feed shows.
- `structure_map_card.dart:22` — drop the `Card`. Its summary text is promoted to the
  section subtitle, so the body reduces to the tap-through row (chevron trailing,
  `onTap: push(StructureMapScreen())`); label it `'Open full Structure Map'`.

`RecentActivityPanel` (`recent_activity_panel.dart:35-61`) is already chromeless — no
change needed. Every other call site of these widgets keeps passing nothing and must get
today's behaviour, byte for byte.

### 3. Fix the News fetch, which this change would otherwise break

`ExpansionTile` defaults to `maintainState: false` — a collapsed section's children are
**not built at all**. That is the quiet performance win here: four charts, an uncapped
log and a news list stop rebuilding on every `DashboardState` tick, which is exactly the
cost `docs/NEWS_FEED_PLAN.md:177` and `:214` flagged. But it breaks one thing.

`news_panel.dart:38-50` triggers its fetch from *inside `build`* — a
`ref.listen(selectedTabProvider)` plus a `_requestedOnce` post-frame callback, with a
comment explaining that the `PageView` keeps every tab alive so a plain `initState`
fetch would only ever fire once. If the News section is collapsed, `NewsPanel` never
builds and **news is never fetched at all**. `_requestedOnce` also lives in the `State`
object, which `maintainState: false` destroys on collapse and rebuilds on expand.

Fix: hoist the tab-focus fetch out of `NewsPanel` and up into `ActivityTab`, which is
always built, leaving `NewsPanel` a pure renderer of `newsFeedProvider`. Keep that
plan's standing rule intact — **never a widget-owned `Timer`; periodic refresh stays the
bridge's job** (`vps_bridge/src/news/newsPoller.ts`). The manual refresh button keeps
working from inside the expanded body.

Two smaller consequences of the same mechanism, both judged acceptable: half-typed text
in Market Watch's add-pair field is lost when that section is collapsed, and a section's
scroll position inside its body resets. `StructureMapScreen`'s own `ExpansionTile`s
(lines 500, 531, 584, 679) are a different screen and are untouched.

### 4. Version

`android_app/pubspec.yaml:19` — `1.5.0+7` → `1.6.0+8`. Minor for new UI behaviour, with
the build number bumped alongside it per `CLAUDE.md`. **No `vps_bridge` or `mt5_ea`
bump**: nothing in this plan touches a schema, a payload, or the wire.

## Files

| File | Change |
|---|---|
| `android_app/lib/features/activity/screens/activity_tab.dart` | rewrite `build` into six sections; helper classes untouched |
| `android_app/lib/features/activity/widgets/market_watch_panel.dart` | `embedded` param |
| `android_app/lib/features/activity/widgets/alerts_panel.dart` | `embedded` param |
| `android_app/lib/features/activity/widgets/news_panel.dart` | `embedded` param; fetch trigger hoisted out |
| `android_app/lib/features/activity/widgets/structure_map_card.dart` | `embedded` param; summary promoted to the section subtitle |
| `android_app/pubspec.yaml` | `1.6.0+8` |
| `android_app/test/activity_tab_test.dart` | **new** |
| `android_app/test/widget_test.dart` | the `'Market Watch'` assertion (lines 118–127) now matches the section header rather than the heading `Text` |
| `android_app/test/news_panel_test.dart` | follows the fetch-trigger move |

**Reused rather than rebuilt** — nothing below needs writing:
`lib/widgets/collapsible_section_card.dart` supplies the entire expand mechanism,
including the deliberate `ValueKey`-swap trick documented at lines 47–57 (chosen over
`ExpansionTileController` because that API churned across Flutter versions);
`lib/widgets/metric_tile.dart`; all four `lib/widgets/charts/*`;
`lib/core/utils/session_trade_stats.dart`; `AppColors.category*`; `context.tokens`.
`ColorAccentExpansionPanel` in `positions/widgets/position_group_card.dart:29-82` is the
same pattern's sibling and is **not** the one to use here — `CollapsibleSectionCard`
takes a `List<Widget> children`, which is what these sections need.

## Verification

There is **no Flutter SDK and no MetaEditor in this container**, the same constraint
recorded in `docs/PROFIT_CYCLE_ZONE_RESCUE_USABILITY_PLAN.md`'s status header. The real
check is the `android-apk.yml` GitHub Actions run on the pushed branch — a local
reasoning pass is not a compile.

1. `cd android_app && flutter pub get && flutter analyze && flutter test` — clean, with
   `no_raw_colors_test.dart`, `design_token_parity_test.dart`, `app_tokens_test.dart`
   and `settings_tab_test.dart` (the existing `CollapsibleSectionCard` coverage, and the
   precedent for how to test an expand) all still green.
2. New `activity_tab_test.dart` asserts:
   - all six section headers present on first mount;
   - **every body absent while collapsed** — `GradientLineChart`, `RingProgressChart`,
     `SegmentedBarChart`, `RegimeTimelineBar`, `RecentActivityPanel` and
     `ReorderableListView` all `findsNothing`;
   - tapping *Performance* reveals the metric tiles and the four cards; tapping again
     hides them;
   - a fresh mount is collapsed again — this is what proves the no-persistence decision;
   - flag-gated sections absent with `showAlerts` / `showNews` / `showStructureMap` off;
   - subtitles render the live counts, including their empty-state strings.
3. Confirm the `android-apk.yml` run on `claude/trade-manager-ecosystem-ydk7np` is green
   before treating this as verified.
4. On a device: open Analytics — six collapsed headers, no scroll needed. Expand News
   and confirm events actually arrive (this is the §3 regression guard, and a widget test
   will not catch a real bridge fetch). Switch to Dashboard and back — sections stay as
   left. Kill and relaunch — all collapsed again.

## Open risks

- **Accent palette.** Six sections consume all six available accent tokens, one of them
  (`tokens.positive`) semantically a P&L colour being used for a log. If the design
  system objects, the fallback is repeating an accent across two sections — never adding
  a raw colour, which `no_raw_colors_test.dart` would reject anyway.
- **Discoverability.** Everything is now one tap further away, and the Performance cards
  were only added in Phase 13b — some of this is barely-discovered already. The header
  subtitles are the mitigation. If they prove insufficient, the cheap reversal is
  `initiallyExpanded: true` on Performance alone: one argument, no restructuring.
- **`embedded` doubles each panel's layout paths.** Only `ActivityTab` will pass it, so
  the un-embedded path stays covered by the existing `alerts_panel_test.dart`,
  `news_panel_test.dart` and `watchlist_test.dart`; the embedded path is covered only by
  the new tab test.
- **The News fetch hoist (§3) is a behaviour change in its own right**, landing inside
  what is otherwise a pure layout commit. It is not optional — the layout change is what
  breaks the fetch — but it deserves its own scrutiny in review rather than being read
  as incidental.
