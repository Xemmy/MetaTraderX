# News feed — economic calendar and headlines in the Analytics tab

> **Update (`vps_bridge` 0.14.0 -> 0.15.0): "whole month" coverage landed, closing most of the
> deviation below.**
> - **Calendar vendor wired up.** `src/news/finnhubCalendarProvider.ts` (new) hits Finnhub's
>   `/calendar/economic` endpoint for a rolling window (5 days back for `actual` values on events
>   that already fired, 30 days ahead) and is wired in by `providerFactory.ts`'s
>   `CompositeNewsProvider` — alongside `GdeltProvider`'s headlines, not replacing it — whenever
>   `NEWS_API_KEY` is set (the key that comment always said was "reserved for a future keyed
>   provider"). Unset, the calendar stays empty exactly as before: still tier-two, still optional.
>   Same unverified-against-a-live-response caveat as `GdeltProvider` applies — see that file's
>   IMPORTANT note — plus the `country` field's exact representation (code vs. full name) could
>   not be confirmed at all, so `COUNTRY_TO_CURRENCY` best-effort-maps both and drops anything it
>   doesn't recognise rather than passing through a wrong currency.
> - **Headlines now accumulate instead of being replaced every poll.** `newsCache.ts` merges each
>   fetch into what's already cached (deduped by `url`, newest copy wins), prunes anything past a
>   30-day retention window, and caps total storage at 500 entries — so the cache actually builds
>   toward a month of headlines over time instead of holding only whatever GDELT's `sort=datedesc`
>   query returned in the last 15-minute tick. `gdeltProvider.ts`'s `MAX_RECORDS` was also raised
>   from GDELT's 75-result default to its documented 250-result ceiling, to accumulate faster.
>   Calendar events deliberately do **not** get this accumulate/prune treatment — Finnhub's
>   explicit `from`/`to` range already returns the whole window on every call, so replacing outright
>   (as before) is correct there and avoids a cancelled/superseded event lingering forever.
>
> **Status: IMPLEMENTED, with one deliberate deviation from the locked decisions below.**
> Bridge (`vps_bridge` 0.5.0 -> 0.6.0) and app (`android_app` 1.4.0+6 -> 1.5.0+7) both landed:
> `GET_NEWS`/`NEWS_FEED` schemas + `src/news/` module on the bridge (provider interface, cache,
> poller, rate limit, config); the `NewsPanel`/`NewsScreen`, `newsFeedProvider`,
> `currenciesForSymbol` exposure filter, and the `showNews` flag (through all four sites) on the
> app. `mt5_ea/` is untouched, exactly as planned — the EA never sees `GET_NEWS`
> (`relay.ts`'s `forwardedToEa` omits it, pinned by a test).
>
> **The deviation:** the "Content: Both" decision below is only half delivered. The one
> concrete provider wired up (`GdeltProvider`, keyless GDELT DOC 2.0 API) is
> **headlines-only** — `fetchCalendar()` always returns empty. No economic-calendar vendor is
> wired up in this pass: every candidate this doc's own "Data source" section pointed at
> (Finnhub, Trading Economics, FMP) needs an API key, and this session had no outbound network
> access to verify any one of their response shapes against live documentation before writing a
> parser for it — CLAUDE.md's "must never invent APIs... schemas" directive. The wire protocol,
> cache, poller and app UI all fully support calendar events (`CalendarEventPayload`, the
> `NewsPanel`'s "calendar pinned on top" layout, the currency filter) — wiring a real calendar
> adapter is a follow-up that touches only `src/news/`, nothing else.
>
> **`GdeltProvider`'s own field-name assumptions are unverified.** Its doc comment says so
> plainly: the GDELT query parameters and JSON field names are reconstructed from public
> documentation, not confirmed against a live response in this session. `narrowHeadline` drops
> anything that doesn't match, so a wrong field name degrades to zero headlines rather than a
> crash — but confirm this adapter against a live response before relying on it in production.
>
> **Verified green in CI**, not just by hand-review — this container has no Flutter SDK, so
> `android-apk.yml` on GitHub Actions was the first real compile/analyze/test pass, and it caught
> two real bugs neither container review nor `vps_bridge`'s own suite could: an invalid XML
> comment in `AndroidManifest.xml` (a `--` inside the `<queries>` comment, which the XML 1.0 spec
> forbids outside the `<!--`/`-->` delimiters themselves — Gradle's manifest merger failed
> `processReleaseMainManifest` on it) and a brittle pre-existing widget-test assertion in
> `rescue_control_test.dart` that a newly-visible caption line (from an earlier, unrelated commit)
> pushed from 1 to 3 text matches. Both fixed; final run: `flutter analyze` clean, **1125/1125
> Flutter tests passing**, release APK + AAB built successfully. `vps_bridge`'s half:
> `npm run lint && npm run build && npm test` — 619 passing (was 564; 55 new).
>
> **Two pre-existing CI failures, unrelated to this feature, were also fixed** because they were
> silently blocking `android-apk.yml` before this session (both commits immediately prior failed
> at the `flutter analyze` step): three broken string interpolations in `format_money_test.dart`
> and a redundant null-assertion lint in `trade_text_notifier.dart`. Worth knowing: this branch's
> Android CI had not gone green since before the Profit Cycle/Zone/Rescue usability pass landed.
>
> Line references below were accurate when written; re-confirm before relying on any one of
> them.

## Context

The app tells the trader what *their account* is doing — equity, exposure, regime, structure —
and nothing about what *the market* is about to do. A trader holding gold through an unexpected
CPI print finds out from the P&L. Every other surface in this app exists to remove that kind of
surprise, and this is the obvious gap.

The goal is a **News section in the Analytics tab**: the scheduled events that move price
(calendar) plus the unscheduled ones (headlines), filtered to what the trader is actually exposed
to.

This is **entirely greenfield**. A grep across `android_app/lib`, `vps_bridge/src` and `mt5_ea`
for `news|calendar|event|economic|headline|sentiment` returns no feature — only incidental
matches (`headlineSmall` from Material, a `headline` field on `recommendation_card.dart:302`, and
the word "news" inside a risk-warning string at `strategy_z_vwap_form.dart:433`). There is
nothing to extend. Every line of this is new.

### Decisions locked

| Question | Decision |
|---|---|
| Content | **Both** — economic calendar *and* headlines, one section, calendar pinned on top |
| Trading link | **Purely informational.** No risk guard, no order-path change, nothing rejected |
| Filtering | **Filtered to currencies the trader is exposed to, with a show-all toggle** |
| Notifications | **None in this version.** In-app display only |
| Delivery | **Request/reply** (`GET_NEWS` → `NEWS_FEED`), not broadcast |
| Cache | **One global cache on the bridge**, not per-account |
| Filtering location | **On the app**, not the bridge |
| EA | **Untouched.** News never reaches MT5 |

### What "purely informational" buys, and what it costs

No risk guard means no new rejection path on real money — nothing in `src/risk/` changes, nothing
is added to `overridableGuards.ts`, and no order that succeeds today starts failing. That is the
whole reason to start here.

The cost is stated plainly so nobody later assumes otherwise: **the app will happily let you open
a gold grid ninety seconds before an FOMC decision, and the News panel will be sitting right
there showing you the countdown.** Wiring the calendar into a pre-trade warning is a natural
follow-up (`describeExecutionRisk` already flags tight stops and wide spreads, so the surface
exists), but it is deliberately out of scope here.

---

## Where it goes

"Analytics" is the **Activity** tab. The names differ on purpose —
`lib/features/main/state/selected_tab_provider.dart:34-36`:

```dart
/// Labelled "Analytics" in the bar. The constant keeps the `Activity` name
/// because that is still what the tab and its feature directory are called.
const int kActivityTabIndex = 3;
```

**Follow that split.** User-facing strings say "News" under a tab titled "Analytics"; the code
lives in `lib/features/activity/`. Do not create `lib/features/analytics/`.

### Insertion point

`lib/features/activity/screens/activity_tab.dart`, after the `if (showStructureMap) ...[ … ]`
block and before `_StatsGrid` — currently around `:63`. The tab has a clear seam there:

| Above the seam | Below the seam |
|---|---|
| Market Watch, Alerts, Structure Map | Stats grid, Performance cards, Execution Log |
| *"what the market is doing right now"* | *"how my account has performed"* |

News belongs to the first group. Follow the tab's spacing rhythm exactly: `SizedBox(height: 24)`
between sections, a `titleMedium` heading, `SizedBox(height: 8)`, then the panel.

---

## App design

### The panel — model it on `AlertsPanel`

`lib/features/activity/widgets/alerts_panel.dart:14` is the closest structural template and
should be followed closely: a `Card` → `Padding(EdgeInsets.fromLTRB(14, 12, 14, 10))` → `Column`
with a header `Row` (16px icon in `colorScheme.primary` + 6px gap + `Expanded` bold `labelLarge`
title + `FeatureInfoIcon` + a compact `IconButton`), then either an empty-state paragraph in
`bodySmall`/`colorScheme.outline` or `for (final x in xs) _Row(x)`.

Two deviations from that template, both deliberate:

- The trailing `IconButton` is **refresh**, not add. `RefreshIndicator` appears **zero** times in
  `android_app/lib`; the app's refresh convention is an explicit icon button — see
  `lib/widgets/symbol_selector_widget.dart:352-354` (`Icon(Icons.refresh)`, tooltip "Refresh from
  MT5"). Do not introduce swipe-to-refresh for this one section.
- A **show-all / filtered** toggle in the header row. A `SegmentedButton` is heavier than this
  row can carry; prefer a small `TextButton` or a filter `IconButton` whose tooltip states the
  current mode.

### The `FeatureInfoIcon` is not optional here

`AlertsPanel` uses `FeatureInfoIcon` to state a trust boundary in plain language — that alerts
evaluate on-device, that nothing is sent to the bridge, that a rule can miss a level overnight.
News needs the same honesty, and has more to disclose:

- where the data comes from (a named third party, not the broker and not MT5);
- that times are shown in a stated timezone;
- that **a missed or late refresh means the list is stale, and the panel says so** rather than
  looking current;
- that nothing here trades, warns, or blocks — it is display only.

### Rows

Two row types in one list, calendar first:

- **Calendar row** — time (or a relative countdown for the next one), currency, event name,
  impact badge, and actual/forecast/previous when the event has fired. The impact badge is
  `StatusPill` (`lib/widgets/status_pill.dart:10-11`), which already takes `label` + `accent`.
- **Headline row** — source, relative timestamp, headline text. Tapping opens the article
  externally.

Both must resolve colours from `context.tokens`. `test/no_raw_colors_test.dart` and
`test/design_token_parity_test.dart` fail the build on a raw `Color(0x…)`, and
`no_raw_colors_test` was patched once already for a hole around `Color.fromARGB` — do not
reintroduce one.

### The long list goes on its own screen

Cap the panel at the next N entries (5–7) and give it a "See all" affordance pushing a full
`NewsScreen`, exactly as `StructureMapCard` → `StructureMapScreen`
(`structure_map_card.dart:37-39`: a `ListTile` with `trailing: Icon(Icons.chevron_right)` whose
`onTap` pushes the screen).

This is not cosmetic. `activity_tab.dart:48` is a **non-builder `ListView`** — every child is
constructed on every build. A full calendar day is dozens of entries; putting them inline makes
every Analytics rebuild proportional to the news volume. If a nested list is used anyway, it must
carry `shrinkWrap: true` + `physics: NeverScrollableScrollPhysics()`, the reason documented at
`market_watch_panel.dart:14-15`: *"Lives inside the tab's outer ListView … the outer list owns
scrolling."* The cheapest option, and the one `AlertsPanel` and `RecentActivityPanel` both use,
is a plain `for` loop in the children array.

### State: a standalone provider, deliberately not `AccountSnapshot`

Every existing pull-reply feature (`STRUCTURE_SNAPSHOT`, `REGIME_SNAPSHOT`) stores into
`AccountSnapshot` → `copyWith` → a `DashboardState` getter → a selector in
`chart_trading_provider.dart`. **News must not follow that pattern.**

News is identical for every account. Storing it per-account means N copies of the same headlines
and a bug the first time the trader switches accounts — the feed appearing to reset because the
new account's snapshot has never been populated. Use a standalone
`newsFeedProvider` (`StateNotifierProvider`), which is where the app already puts
account-independent state: `alertRulesProvider` and `watchlistProvider` both sit outside
`AccountSnapshot` in `lib/core/settings/`.

This is a deliberate divergence from an otherwise-uniform pattern. Say so in the code comment, or
someone will "fix" it later.

### The ACK trap

`lib/features/dashboard/state/dashboard_notifier.dart:164-175` holds `_silentAckTypes`, a
deny-list of request types whose ACK must not surface as an *"<TYPE> accepted"* order-feedback
toast. It already contains `GET_AVAILABLE_SYMBOLS`, `GET_REGIME_SNAPSHOT`,
`GET_STRUCTURE_SNAPSHOT`.

**`GET_NEWS` must be added, or every refresh pops a toast.** The bridge has the mirror rule —
reply *instead of* an ACK, never both (`wsServer.ts:1076-1080`: *"a background analysis request
popping that toast on screen open would be noise. The reply itself is the acknowledgement."*)

### When to fetch — and the PageView trap

`main_screen.dart:262-269` renders the five tabs in a **`PageView`**, not an `IndexedStack` and
not lazily. All five are built and kept alive for the app's lifetime. **Anything expensive added
to Analytics runs while the trader is sitting on Dashboard.**

So: fetch **on demand** — on first build, on tab focus (`selectedTabProvider` already reports
this), and on the refresh button. **Never** on a widget-owned `Timer`. Periodic refresh is the
bridge's job, not the app's; the app asks and gets whatever the shared cache holds.

### Feature flag

`showNews`, defaulting **on**, following `showAlerts`/`showStructureMap` through all four sites:
`feature_flags.dart` (field + constructor default + `copyWith`),
`feature_flags_repository.dart` (a `feature_show_news` prefs key, read with `?? defaults.showNews`,
plus the write), `feature_flag_catalog.dart` (a `_readNews` accessor and a catalog entry under
`SettingsSection.activity`), and the caller gate in `activity_tab.dart`.

---

## Bridge design

### Provider abstraction, mirroring the assistant

`src/assistant/llmProvider.ts:1-20` states why the narrow interface *is* the enforcement point —
*"a capability that was never added here cannot later be wired to an action by accident."* That
reasoning applies with more force to news, because the entire feature's safety claim is "it only
displays."

Mirror the shape in `src/news/`:

- `newsProvider.ts` — a narrow interface (fetch calendar, fetch headlines; **no** trade-adjacent
  capability of any kind) plus `NewsProviderError`, modelled on `llmProvider.ts:28-36`.
- `<vendor>Provider.ts` — one concrete adapter.
- `providerFactory.ts` — `createNewsProvider(): NewsProvider | null`, returning `null` when
  unconfigured, exactly as `assistant/providerFactory.ts:13-23`.

### HTTP: `fetch` and nothing else

`package.json` has no HTTP library and must not gain one — `engines.node: ">=20"` exists to
justify global `fetch`. Copy the four-arm error handling verbatim from
`src/assistant/anthropicProvider.ts:18-57`:

1. `fetch` inside `try`, with `signal: AbortSignal.timeout(this.requestTimeoutMs)` → wrap as
   `NewsProviderError("Could not reach …")`.
2. `!response.ok` → status code plus best-effort body (`.text().catch(() => "")`).
3. `.json()` inside `try` → non-JSON body.
4. A separate narrowing step returning `null` → "response did not contain …".

No retries and no backoff — the assistant has neither, and a failed refresh simply leaves the
previous cache in place, flagged stale.

### Config, and degrading when unconfigured

Add a `news` group to the frozen `config` object in `src/config.ts` (it would be the 12th,
alongside `assistant` and `tradeText`), with `??` defaults at the read site and `SCREAMING_SNAKE`,
feature-prefixed env vars (`NEWS_PROVIDER`, `NEWS_API_KEY`, `NEWS_REFRESH_INTERVAL_MS`,
`NEWS_STALE_AFTER_MS`, `NEWS_MAX_REQUESTS_PER_MINUTE`). Time values take the `_MS` suffix and are
written as arithmetic (`15 * 60 * 1000`) per the house style.

**The bridge must start fine with none of them set.** `config.ts:28-40` sets the three-tier rule
explicitly: load-bearing security (`HMAC_SECRET`, `JWT_SECRET`) throws in prod; an optional
feature never throws and simply reports unavailable; a misconfigured-but-attempted setup gets a
`console.warn` naming *the exact symptom the operator will see*. News is tier two, with a tier-three
warning when a key is present but the provider name is unrecognised.

Runtime half: `GET_NEWS` with no provider replies `NEWS_UNAVAILABLE`, mirroring
`wsServer.ts:1557-1560`. Add the matching `.env.example` block with the house multi-line comments.

### Rate limiting

Copy `checkAssistantRateLimit` (`wsServer.ts:1596-1614`) with its own Map and config key. The
codebase's stated preference is a **separate counter per feature** so one feature's burst cannot
starve another's budget — `checkTradeTextRateLimit` (`:1693-1707`) is a verbatim duplicate for
exactly this reason. Delete the per-client entry on disconnect alongside the other two
(`wsServer.ts:948-952`).

### The first non-account-keyed cache

Every cache in the bridge today is `Map<accountId, T>` on `WsRelayServer`, replayed to new
clients through the account-gated loop at `wsServer.ts:909-937`. Even the one cache that lives
outside `wsServer` — `symbolCatalog` (`utils/symbolMapper.ts:316`) — is account-keyed internally.

News has no account. Put it in a module-level singleton mirroring `symbolCatalog`'s shape
(`src/news/newsCache.ts`) holding one global feed.

**Staleness is a flag, not an eviction.** Copy the stance `config.ts:160-166` takes for
`regimeStaleAfterMs`: a cached reading older than the window is *still returned*, flagged `stale`,
so the app can say "from 12 minutes ago" instead of presenting it as live. A failed refresh must
degrade to stale-but-present, never to empty.

**Narrow the response before caching it.** `wsServer.ts:1709-1719` (`narrowMtfStructure`) exists
so a malformed EA payload "degrades to 'no reading' rather than poisoning the cache and, through
the replay loop, every future client connection." A third-party API deserves that treatment more
than the EA does: validate and drop unusable entries at the boundary, and never let unvalidated
third-party strings reach the wire.

### The first scheduled data-refresh job

The bridge has exactly four timers — the WSS heartbeat (`wsServer.ts:1840`), the TCP heartbeat
(`tcpBridge.ts:171`), the listener-restart backoff (`:194`) and the INIT handshake watchdog
(`:223`). None fetches anything. The nonce cache deliberately avoids a timer altogether, pruning
lazily on access (`security/nonceCache.ts:12-40`).

A news poller is therefore the bridge's first true background job, and must behave like the
existing ones:

- store the interval on a field and clear it in `stop()` (the pattern at `wsServer.ts:1840`
  cleared at `:491`), hooked into the shutdown path at `index.ts:33-40`;
- never start at all when `createNewsProvider()` returned `null`;
- catch its own errors — an unhandled rejection in a `setInterval` callback takes the process
  down, and this process is holding a trader's live connection to their account.

Separate cadences for the two sources (a calendar changes hourly at most; headlines faster), or
one interval at the faster rate — state which, and why, when implementing.

### Delivery: request/reply, not broadcast

There is **no** "send to every connected client regardless of account" path in the bridge, and
`broadcast()` takes `accountId` as a required parameter. The account scoping is deliberate —
`wsServer.ts:686-696` records that without it *"every paired device received every account's
balance."* Adding an unscoped fan-out just for news would be a new hole in that boundary.

So: point-to-point `GET_NEWS` → `NEWS_FEED`, served from the global cache, following
`sendAvailableSymbols` (`wsServer.ts:1800-1804`) — including the mandatory
`if (socket.readyState === WebSocket.OPEN)` guard. The precedent for an account-independent reply
payload already exists: `AvailableSymbolsPayload.accountId: string | null`
(`types.ts:1559-1561`).

Push-on-refresh is deliberately **not** in this version. It would require a new
`sendToAllClients` sibling of `sendToEntitledClients` and its own argument about whether an
`accounts`-scoped device should receive it. The app polls on focus; that is enough.

### The EA never sees this

`relay.ts:24-38` is an **allow-list** (`forwardedToEa`), so a new type is excluded by default —
there is nothing to do. In practice `handleMessage`'s early `return` means `onMessage` is never
even invoked. Pin the intent with the house test anyway
(`test/qAssistantSchema.test.ts:20-42`):

```ts
expect(forwardedToEa).not.toContain("GET_NEWS");
```

And add `GET_NEWS` to the comment at `relay.ts:21-29` that names the bridge-answered types, which
currently lists four.

---

## Wire protocol

Five files, in this order. `getRegimeSnapshot`/`getAvailableSymbols` are the templates.

| # | File | Change |
|---|---|---|
| 1 | `src/schemas/getNews.schema.ts` | **new.** `$id: "GET_NEWS"` — must equal the wire string. `additionalProperties: false` at every level. Doc comment stating direction, who answers it, and that it never reaches the EA |
| 2 | `src/schemas/types.ts` | `"GET_NEWS"` in the `MessageType` union; `GetNewsPayload`; `NewsFeedPayload`. The **reply** type is not added to `MessageType` — `types.ts:602-604` states the rule |
| 3 | `src/schemas/envelope.schema.ts` | `"GET_NEWS"` in the `type.enum` array. Omit this and the message is rejected `INVALID_ENVELOPE` before the payload validator runs |
| 4 | `src/schemas/validator.ts` | Import + `GET_NEWS: ajv.compile(getNewsSchema)`. **The one step `tsc` enforces** — `Record<MessageType, ValidateFunction>` fails to compile if forgotten |
| 5 | `src/ws/wsServer.ts` | Early-dispatch branch (`wsServer.ts:1042-1045` shape) + private `sendNewsFeed` |

Then the app side: a `newsFeed('NEWS_FEED')` entry in `lib/core/models/message_type.dart` — whose
header states values must match `types.ts` **exactly** — a model with `fromJson`, `sendGetNews`
in `websocket_service.dart` (via `_sendSigned`), a `requestNews()` notifier method, and the
`_silentAckTypes` entry.

Per CLAUDE.md's ordering: schema → validator → Dart model → EA. There is no EA step here.

### Payload sketch

Not normative — the schema is the source of truth once written — but the shape the app needs:

```
NewsFeedPayload {
  fetchedAt: number          // epoch ms; the app renders "N minutes ago" from this
  stale: boolean             // true when older than NEWS_STALE_AFTER_MS
  available: boolean         // false when the provider is unconfigured or the last fetch failed
  events:    CalendarEvent[] // { at, currency, title, impact, actual?, forecast?, previous? }
  headlines: Headline[]      // { at, source, title, url }
}
```

`impact` should be a closed enum (`high` | `medium` | `low`), normalised on the bridge, so the app
never has to interpret a vendor's rating scheme.

---

## Two open problems

**Both resolved during implementation — see the status header at the top of this doc for the
full picture.** #1 shipped as `android_app/lib/core/utils/symbol_currency.dart`'s
`currenciesForSymbol`: it reads the leading run of A-Z letters (capped at 6) off the front of a
symbol, splits into two 3-letter legs against a fixed fiat-currency set, drops a non-fiat leading
leg (metals/crypto) in favour of the quote currency, and falls back to `{USD}` — never an empty
set — for anything that doesn't decompose (indices included), exactly the fallback this section
specifies. #2: device-local time, labelled explicitly in the panel's info sheet
("times are shown in your device's local time zone") rather than silently assumed.

### 1. Currency extraction for the filter

Filtering "to what the trader is exposed to" needs `EURUSD → {EUR, USD}`. That decomposition
fails on exactly the instruments this trader uses most:

| Symbol | Problem |
|---|---|
| `XAUUSD` | Is the currency `XAU` or `USD`? Gold reacts to USD data, and no calendar publishes `XAU` events |
| `GER40`, `US30`, `JP225` | Indices have a country, not a currency pair |
| `BTCUSD`, `ETHUSD` | Crypto has no macro calendar; only the USD leg matters |

`utils/symbolMapper.ts` canonicalises broker suffixes (`XAUUSD.m` → `XAUUSD`) but does **not**
decompose. Propose a category-aware mapping — the EA already categorises symbols for its
per-category grid presets, which is the right prior art to check first — and **state the
fallback: a symbol that does not decompose is treated as USD-exposed rather than dropped.**
Silently dropping it would hide FOMC from a gold trader, which is the exact failure this feature
exists to prevent.

### 2. Timezone

A calendar is meaningless without one. Decide and state: render in device-local time (most
useful, but disagrees with every broker chart, which run on server time) or in the MT5 server's
time (matches the chart, confuses everyone else). Whichever is chosen, **the panel must label
it** — an unlabelled time on an event countdown is a trap.

---

## Data source — deliberately unresolved

**Half-resolved during implementation.** Headlines: GDELT's DOC 2.0 API — keyless, free, no
signup, satisfying the first bullet below about as well as a vendor can. Calendar: still
unresolved — see the status header. This doc originally named no vendor at all; the reasoning
below is preserved because it's still the right constraint list for whoever picks the calendar
vendor next.

This doc does **not** name a vendor. CLAUDE.md's first directive forbids inventing APIs, and any
specific service's terms, rate limits and field names must be checked at implementation time
rather than recalled.

The constraints a candidate must satisfy:

- **Keyless and free is strongly preferred.** The bridge must run fully unconfigured, and a
  feature that demands a paid signup before it renders anything will not be turned on.
- **Two sources are likely**, one for the calendar and one for headlines. The `NewsProvider`
  interface should assume that from the start rather than being retrofitted.
- **Terms must permit relaying to an end-user app.** Some feeds forbid redistribution.
- **Headlines link out; they are not reproduced in full.**
- **A vendor outage degrades to stale-but-present**, never to a crash and never to an empty list
  presented as "no news".

Write the interface first and the adapter second — the interface is the part this doc is
committing to.

---

## Verification (for the implementation, not for this doc)

| Component | Available here |
|---|---|
| `vps_bridge/` | **Full.** `npm ci && npm run lint && npm run build && npm test` — baseline **564 tests / 39 files, all passing**. Add: schema accept/reject, `forwardedToEa` exclusion, cache staleness flag, provider-unconfigured → `NEWS_UNAVAILABLE`, malformed-response narrowing |
| `android_app/` | **No local Flutter SDK** (`flutter` is not on PATH in this container). CI (`flutter-ci.yml`, `android-apk.yml`) runs `flutter analyze` + `flutter test`. Add: filter logic incl. the non-decomposing-symbol fallback, stale rendering, empty state, `showNews` gating |
| `mt5_ea/` | **Not touched.** No EA change in this feature, by design |

End-to-end check before believing it works: run the bridge with a provider configured, connect
the app, confirm the panel populates on tab focus; kill outbound network, hit refresh, and
confirm the panel shows the previous list **flagged stale** rather than emptying or erroring;
unset the provider entirely, restart the bridge, and confirm it starts cleanly and the panel
reports unavailable.

**Versioning** (CLAUDE.md): `vps_bridge/package.json` + `src/config.ts`'s `BRIDGE_VERSION` in
sync, and `android_app/pubspec.yaml` including the build number. **Minor** on both — a new
feature and new schema fields, no breaking wire change. No `mt5_ea` bump; the EA is untouched.

## Open risks

- **The bridge gains an outbound dependency on a third party.** Today its only external calls are
  the optional LLM ones. A hung news endpoint must not affect the trading path —
  `AbortSignal.timeout` and a caught-error poller are what keep that true, and both are easy to
  omit.
- **Third-party text reaches the app's UI.** Headlines are attacker-influenceable in principle.
  Narrow and length-bound them at the bridge boundary; render as text, never as markup.
- **The first background job in the bridge** is a new class of failure (leaked interval on
  shutdown, unhandled rejection killing the process). Both existing `setInterval`s are cleared in
  `stop()`; match that or the test suite will hang.
- **Scope creep toward the pre-trade warning is likely and should be resisted here.** The moment
  news gates or warns on an order, it stops being display-only and inherits the whole risk-guard
  review burden. That is a separate doc.
