# Telegram Signal Copier: keyword parser, demo first

> **Status: step 1 of 8 done: the word list and the keyword parser.**
> `vps_bridge/src/signals/signalKeywords.ts` (the words) and
> `vps_bridge/src/signals/signalTextParser.ts` (the parser), with
> `vps_bridge/test/signalTextParser.test.ts` covering every word.
> Nothing reads Telegram or places trades yet; steps 2-8 below do that.
> **Next input needed:** 5-10 real messages from the channels you'll
> follow, to check the list against and keep as test cases.

## Context

MetaTraderX reads trade signals from Telegram groups you follow and places them on a **demo** MT5 account. Channels post in **Arabic or English** and often spread one signal over several messages: "SELL" → "gold" (or no symbol) → "SL 2365" → "TP 2340/2330". When no SL arrives, the trade uses a fallback **price distance** you set (e.g. 20.00 on gold). Lot size comes from a sizing rule you pick per channel. The app lists channels by name, sets each to Off / Watch / Auto, and shows a live feed.

Decisions:
- **Keyword parsing, no AI** at this stage. The `SignalParser` interface leaves room for an AI parser later.
- **Pictures are ignored.** A picture's caption is parsed as normal text.
- **Fallback SL = price distance.**
- **Telegram is read through your own account** (GramJS, read-only).
- **Per channel: Off / Watch / Auto**, with Auto on DEMO accounts only.
- **Follow-ups are acted on**, for that channel's own trade only.

## 1. The word list

**Source of truth:** `vps_bridge/src/signals/signalKeywords.ts`. It is plain data, so adding a word is a one-line change. You'll also be able to add your own words per category from the app (step 6); they are layered on top and can never move a built-in word to another category.

**Before matching**, text is normalised:
- lowercase
- Arabic harakat/tatweel removed; أ/إ/آ → ا, ة → ه, ى → ي
- Arabic-Indic and Persian digits → 0-9; `٫` → `.`
- "2,350" → 2350 (a comma between numbers otherwise separates targets)
- emoji removed

**Matching:**
- Words match whole, never inside a longer word ("gold" ≠ "golden").
- Arabic words may carry و/ف/ب/ك/ل and the article ("والذهب", "بالذهب", "للذهب"). Two-letter words ("ين", "بع") take no prefix, so "بين" (between) is never the yen.
- **The longest phrase wins**, so "buy limit" is PENDING (not BUY), "move sl to entry" is one action (not SL + entry), and "tp1 hit" is INFO (not a target).

| Category | English | Arabic |
|---|---|---|
| **BUY** | buy, buy now, long\*, go long | شراء، شراء الآن، اشتري، اشتر، شري، باي\*، لونج\* |
| **SELL** | sell, sell now, short\*, go short | بيع، بيع الآن، بع، بيعي، سيل\*، شورت\* |
| **PENDING** (skipped for now) | buy/sell limit, buy/sell stop, buylimit…, limit order | شراء معلق، بيع معلق، ليمت |
| **SL** | sl, s/l, s.l, stop, stop loss, stoploss, stop-loss | ستوب، الستوب، ستوب لوز، وقف، الوقف، وقف الخسارة، وقف خسارة، إيقاف الخسارة، س ل |
| **TP** (≤3 kept) | tp, tp1-3, tp 1-3, t/p, take profit, target, target 1-3, targets | هدف، الهدف، الهدف الأول/الثاني/الثالث، هدف أول/ثاني/ثالث، أهداف، الأهداف، تي بي، تيك بروفت، جني الأرباح |
| **ENTRY** | entry, enter, entry price, @, at, price, zone | دخول، الدخول، سعر، السعر، سعر الدخول، منطقة، منطقة دخول، نقطة الدخول |
| **CLOSE** | close\*\*, close now/all/it/trade/position(s)/everything, exit\*\*, exit now/trade, get out | إغلاق\*\*، اغلق\*\*، اقفل\*\*، إقفال، سكر\*\*، اخرج\*\*، خروج\*\*، إغلاق الصفقة، إغلاق الآن، إغلاق الكل، إغلاق جميع الصفقات، اخرج الآن، سكر الصفقة |
| **CLOSE HALF** (50% or the % written) | close half, close partial, partial close, partial\*\*, secure half, take half, close 30% | إغلاق نصف، إغلاق النصف، اغلاق جزئي، جزئي\*\*، نص العقد، نص الصفقة، اغلق النص، اغلق نص |
| **SL TO ENTRY** | move sl to entry, sl to entry, sl to be, sl be, sl entry, move (sl) to be, (move) stop to entry, breakeven, break even, set be, risk free | الستوب على الدخول، ستوب على الدخول، الستوب دخول، نقل الستوب للدخول/إلى الدخول، وقف على الدخول، تأمين\*\*، تأمين الصفقة، أمن الصفقة، أمنوا الصفقة، بدون مخاطرة، ريسك فري |
| **CANCEL** | cancel(led), signal cancelled, don't/dont/do not enter, ignore\*\* | إلغاء، ألغي، ملغي، ملغية، لا تدخل، لا تدخلوا، تجاهل\*\* |
| **INFO** (no action) | tp1/tp2/tp3/tp/sl/target hit, target reached, hit tp/sl, pips, running, in profit | تم ضرب الهدف، ضرب الهدف، تحقق الهدف، تم تحقيق الهدف، ضرب الستوب، ضرب وقف الخسارة، نقطة، نقاط، بيبس، بيب |

| Symbol | English | Arabic |
|---|---|---|
| XAUUSD | gold, xau, xauusd, xau/usd, xau usd, goldspot | ذهب، الذهب، دهب، جولد، غولد، قولد |
| XAGUSD | silver, xag, xagusd, xag/usd | فضة، الفضة |
| EURUSD | eurusd, eur/usd, euro, fiber | يورو، اليورو، يورو دولار |
| GBPUSD | gbpusd, gbp/usd, cable, pound | باوند، الباوند، جنيه، الجنيه، كيبل |
| USDJPY | usdjpy, usd/jpy, yen | ين، الين، دولار ين |
| BTCUSD | btc, btcusd, bitcoin | بيتكوين، البيتكوين، بتكوين |
| US30 | us30, dow, dow jones | داو، داو جونز |
| NAS100 | nas100, nasdaq, us100 | ناسداك |
| any other | written by name: EURJPY, eur/jpy, XAUUSD.m… | — |

**Safety rules** (each one is covered by a test):
- \* **Needs context:** the word counts only if the message also has a symbol or a price. "باي باي" (bye bye) and "long day" never open a BUY.
- \*\* **Short messages only:** the word counts only when the message is ≤6 words, or (for close words) when a % follows. "the price is close to our target" does nothing.
- **Negation:** don't / do not / not / no / never / avoid / لا / ما / مش / بلاش / ممنوع within the two words before BUY/SELL cancels it ("don't buy gold yet").
- **Ambiguity:** both BUY and SELL in one message, or two symbols in one new signal → no action, logged as ambiguous.
- **Numbers belong to the word right before them on the same line** ("SL 2365", "TP 2340/2330", "close 30%"). A bare price on the BUY/SELL/symbol line is the entry; "2350-2355" means 2352.5. Ratios and times ("1:2", "10:30"), timeframes ("m5") and numbers on other lines are never taken as prices.
- **Pips:** "SL 30 pips" / "ستوب 30 نقطة" is kept as a 30-pip distance, not a price.
- **Wrong side:** with an entry known, an SL or TP on the wrong side of it is dropped and noted. A dropped SL means the channel's fallback distance is used.
- **Priority in one message:** cancel > close / close half / SL to entry > pending > new signal > SL/TP update > info. A full close cancels any other action in the same message.

**Left out of the first draft on purpose:**
- "من" (from): far too common; "أكثر من 50 نقطة" would read as entry 50.
- bare "نص": "نص ساعة" = half an hour.
- bare "be": "will be".
- "bull"/"bear": "bear in mind".
- "✅": appears on every kind of message.

## 2. How a signal is assembled (no AI)

Per channel, a **draft** collects pieces across messages for up to 10 minutes:
- A direction word opens a draft. A symbol, SL, TPs and entry fill in from the same message or later ones. A later message **replying** to the draft's message always belongs to it.
- **Draft complete** (side + symbol from word or default): if the SL is present, execute now. Otherwise wait `waitForSlSeconds` (default 30), then execute with the fallback SL (entry ∓ 20.00).
- **Checks on the numbers:**
  - BUY needs SL < price < TPs; SELL is the reverse.
  - The SL must be within the channel's `maxSlDistance`.
  - Any number that fails is dropped and logged. A failed SL means the fallback is used.
- **After entry:**
  - A later SL is adopted. If it is wider, the position is trimmed so the money at risk stays the same.
  - Later TPs map to the three tranches (TP1/TP2/TP3).
  - Follow-up actions go to the trade that was replied to. Without a reply, they go to the channel's only open trade; if there is more than one, nothing is done and it's logged.
- **Always:**
  - An edit to a message is an update, never a second order.
  - A message older than 120 s is logged, not traded.
  - A message is never traded twice (the ledger survives restarts).

## 3. Components

**Bridge `vps_bridge/src/signals/`** (opt-in via `SIGNALS_ENABLED`):

| File | Role |
|---|---|
| `signalKeywords.ts` | The default word list from section 1, plus the Arabic normaliser. |
| `signalTextParser.ts` | Pure function: text → `{kind, side?, symbolText?, sl?, tps[], entry?, action?, percent?}`. Built behind a `SignalParser` interface so AI can be added later. |
| `telegramSource.ts` | GramJS client: list chats, receive new and edited messages (captions included; images ignored), admins-only filter for groups. |
| `scripts/telegram-login.ts` | One-time login that prints the session string for `.env`. |
| `signalEngine.ts` | Drafts, waits, follow-ups, trade/ticket tracking. |
| `signalStore.ts` | `channels.json`, `keywords.json`, `ledger.json`, `events.jsonl`. |
| `signalService.ts` | Wires source → parser → engine; answers the app's requests; receives EA frames. |

- **`wsServer.ts`:** move the drawdown and daily-loss guards into a shared function, and add `submitInternalCommand`, so bridge-made orders pass exactly the same guards as app orders.
- **Auto gates:**
  - master switch on and channel mode AUTO
  - the account reports **DEMO**
  - open-trade, daily-trade and max-risk caps
  - existing drawdown and daily-loss limits

**Wire (schemas first):**
- `EXECUTE_SIGNAL`, bridge → EA:
  - symbol, side, sizing mode + value
  - `stopLoss` or `slDistance`
  - tp1–tp3, entryRef, maxEntryDeviation, maxLots
- Requests:
  - `GET_SIGNAL_STATE`
  - `SET_SIGNAL_SETTINGS`
  - `SET_SIGNAL_CHANNEL`
  - `REMOVE_SIGNAL_CHANNEL`
  - `SET_SIGNAL_KEYWORDS` (your extra words)
  - `TEST_SIGNAL_PARSE` (dry run)
- Replies and broadcasts: `SIGNAL_STATE`, `SIGNAL_EVENT`, `SIGNAL_TEST_RESULT`.
- New optional fields on existing messages: `ACCOUNT_INFO.tradeMode`, `TRADE_UPDATE.reason`.

**EA:** `HandleExecuteSignal`:
- Uses the live price to compute the SL from `slDistance`.
- Lots via the existing `CalculateLotSize` / `MoneyPerLotAtDistance`, rounded down.
- Too small to split into three → one position at TP1.
- Otherwise the existing `OpenTrancheGroup`, extended with optional TP2/TP3.
- Reports `tradeMode` from `ACCOUNT_TRADE_MODE`.

**App — Signals screen** (from the Market tab):
- Status card with DEMO/REAL badge.
- Channels by name with Off/Watch/Auto and their settings: sizing, fallback SL, wait seconds, caps, default symbol.
- Live feed.
- "Test a message" box.
- **Word list** page: the defaults, read-only, grouped by category, plus your own added words per category.

## 4. Sizing example (gold, 1 lot = $100 per $1)
"بيع ذهب", no SL; the channel uses risk $50 and fallback 20.00.
The EA sees 2350.00, so the SL is 2370.00. Lots = 50 / (20 × 100) = 0.025, rounded down to **0.02** (actual risk $40). That is a single position.
A later "SL 2380" is adopted and the position is trimmed 33%, keeping $40 at risk.

## 5. Build order (step 1 done)
1. **Word list + `signalTextParser` + tests from your real messages.** Delivered first for you to review.
2. Schemas/validator/types, the wiring audit, `signalEngine` + `signalStore` with tests.
3. `wsServer` guard refactor, requests, `relay`/`index` wiring.
4. `telegramSource` + login script.
5. EA handler + fields.
6. App models, provider, Signals screen, word-list page, tests.
7. Versions:
   - bridge 1.4.0 → 1.5.0 (+ `BRIDGE_VERSION`)
   - EA 3.51 → 3.60
   - app 2.8.0+51 → 2.9.0+52
8. Docs: `docs/TELEGRAM_SIGNALS_PLAN.md` including the word list.

## 6. Verification
- **Parser tests, one per word and category:**
  - Arabic with and without "ال"
  - Arabic digits
  - SL/TP in the same message and in a later one
  - buy+sell in one message → ambiguous
  - pending words → skipped
  - "TP1 hit" → info only
  - "TP1 hit, move SL to entry" → SL to entry
  - your real channel messages as fixtures
- **Engine:** wait → fallback; late wider SL → adopt + trim; replied CLOSE; ambiguous follow-up does nothing; an edit is not a new order; stale messages skipped; a restart doesn't re-trade.
- **Commands:**
  - `cd vps_bridge && npm run lint && npm run typecheck && npm test`
  - `check_wiring.py --all`
  - `python3 mt5_ea/scripts/deskcheck.py`
  - `flutter analyze && flutter test`
- **Live on the VPS:**
  1. Log in and see your channels listed by name.
  2. Run one channel on **Watch** for a day and compare the feed with the real posts.
  3. Switch it to **Auto** on the demo account.
  4. Confirm Auto is refused on a real account.

## Out of scope now
- Pictures and AI parsing (later, behind the `SignalParser` interface).
- Pending limit/stop entries.
- Notifications while the app is closed.
