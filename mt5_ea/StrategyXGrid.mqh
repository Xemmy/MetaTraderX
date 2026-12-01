//+------------------------------------------------------------------+
//|                                                StrategyXGrid.mqh |
//|                                          Trade Manager Ecosystem |
//+------------------------------------------------------------------+
//
// DEPLOY_STRATEGY_X handling for BridgeEA.mq5. Splits [rangeStart, rangeEnd]
// into `gridLevels` evenly spaced legs, all on the side given by `direction`
// (every leg BUY, or every leg SELL -- never mixed), sizes each leg from an
// even split of `totalRiskPercent` (risk, not lots, is split evenly -- each
// level's SL distance to `outerSL` differs, so an even lot split would give
// each level a different actual risk), and submits each leg via
// OrderSendAsync: a market order for whichever level sits within one spread
// of the current price, pending BUY_LIMIT/SELL_LIMIT orders for the rest.
// Every leg carries `outerSL` as its stop loss (CLAUDE.md: "the EA must
// reject any order sent without a Stop Loss").
//
// `direction` is not optional and is never inferred from the range: a BUY
// leg's stop must sit below its entry price and a SELL leg's must sit above
// it, so a single shared `outerSL` can only ever be valid for one side.
// (An earlier version of this file inferred BUY/SELL per level from which
// half of the range it fell in -- that mixed BUY and SELL legs under one
// shared outerSL, which is invalid for whichever side outerSL wasn't set up
// for and would have had those legs rejected by the trade server, or worse,
// accepted with a stop that can never trigger. Fixed by requiring an
// explicit, uniform direction instead.) HandleDeployStrategyX rejects any
// deploy whose outerSL isn't strictly beyond the *whole* range on the
// correct side for `direction`.
//
// Wire format (matches vps_bridge/src/schemas/deployStrategyX.schema.ts):
//   {"type":"DEPLOY_STRATEGY_X","payload":{"deployId":"...","symbol":"...",
//    "direction":"BUY"|"SELL","rangeStart":N,"rangeEnd":N,"gridLevels":N,
//    "outerSL":N,"totalRiskPercent":N,"tp1":N,"tp2":N,"tp3":N,
//    "is_dormant":true|false,"gridTpPercent":N,"gridTrailArmPercent":N,
//    "gridTrailGiveBackPercent":N,"gridCycles":N,"autoRecenter":true|false,
//    "lotPerLevel":N,"tpParts":3|4,"riskTier":"HALF"|"FULL"}}
// (gridTpPercent..autoRecenter are the Scalp Grid profit cycle -- see its own
// section below; the last three are the fixed-lot grid, see
// PlaceGridLevelsFixedLot and GridFullTierKillSwitchPaused)
//
// Distance-Aware Grid Deployment Guard (is_dormant): bridge-injected only,
// never sent by the app directly -- vps_bridge/src/ws/wsServer.ts sets it
// when gridRiskGuard.ts's checkMarketRegimeForGrid lets a TRENDING-regime
// deploy through as "Dormant / Pending" because the requested range is
// still clear of the current price. When true, HandleDeployStrategyX below
// registers the grid (so status/TP1/Runner-Isolation bookkeeping all still
// work) but does NOT submit any market/pending orders yet -- see
// ArmDormantGrid. DormantGridUpdate, called from BridgeEA.mq5's OnTick,
// watches every dormant grid's symbol and waits for price to actually touch
// [lower_limit, upper_limit] (the same isOutside test the bridge guard
// used, inverted), then re-evaluates ADX on the spot via the shared
// g_regimeAnalyzer: below InpRegimeAdxTrendThreshold activates the grid
// exactly as a live deploy would (ActivateDormantGrid, reusing
// PlaceGridLevels); still at/above threshold leaves it dormant and fires a
// one-shot GRID_WARNING back to the app ("Grid trigger reached but trend
// still active"), re-armed the next time price returns and re-touches the
// range.
//
// TP1/TP2/TP3 (all optional, independent of each other) replace the old
// "no fixed exit, just outerSL + GlobalBreakevenManager's basket sweep"
// design with a three-level exit ladder: levels are bucketed into thirds by
// index (level 0..gridLevels/3 -> TP1, next third -> TP2, final third ->
// TP3 -- same "even split" idea as the Tranche A/B/C lot split, see
// GridBucketForLevel), and every leg in a bucket gets that bucket's TP
// price attached directly as its own `req.tp` -- no extra runtime tracking
// needed for the TP itself, the broker enforces it like any other order.
// A bucket with no TP price (omitted) keeps running with no fixed
// take-profit, exactly like the old behaviour -- e.g. leaving tp3 unset
// makes the highest-priced third of a BUY grid (or lowest third of a SELL)
// into runners, mirroring Tranche C.
//
// Since every leg in a bucket shares one TP, that price must be valid for
// *every* leg in the bucket, same reasoning as outerSL needing to clear the
// whole range: for a BUY grid tpK must be above the bucket's highest entry
// price, for a SELL grid it must be below the bucket's lowest entry price
// (see GridBucketPriceRange + the validation loop in HandleDeployStrategyX).
//
// TP1 is additionally a trigger, not just a price: the first time one of a
// grid's TP1-bucket legs closes via an actual broker-side take-profit fill
// (DEAL_REASON_TP -- a stop-out or manual close on a TP1 leg does NOT
// count, see HandleGridDealTransaction), HandleGridTp1Hit fires once for
// that grid (GridDeployInfo.tp1Triggered latches it) and:
//   1. every remaining CURRENTLY WINNING leg of that grid (not the whole
//      account) gets its SL moved to its own fee-inclusive breakeven, via
//      the same ComputeFeeInclusiveBreakeven/ModifyStopLossAsync path FIBL
//      uses -- underwater legs are left alone, same "only touch winners"
//      rule GlobalBreakevenManager already follows.
//   2. the worst InpGridTP1ClosePct% of that grid's remaining legs, ranked
//      by floating P&L per lot (ascending -- worst first), get fully
//      closed. Scoped to this grid's own legs only, never the whole
//      account (CLAUDE.md-adjacent product decision: granular controls
//      stay per-ticket/per-grid/per-account, never a blanket sweep).
//
// SET_RUNNER_ISOLATION -- a per-grid STANDING rule (evaluated every OnTimer
// sweep alongside the BasketManager rules, until disarmed):
//   {"type":"SET_RUNNER_ISOLATION","payload":{"enabled":true,"orderId":"<deployId>"}}
// While armed for a grid, every sweep ranks that grid's open legs by
// floating P&L per lot (ascending -- the exact same ranking HandleGridTp1Hit
// uses, via the shared CollectGridLegsRanked), protects the best
// InpRunnerProtectPct% of them as runners (never touched by this rule; at
// least one leg is always protected while any are open), and closes any of
// the remaining WORST legs whose closable price has recovered past its own
// fee-inclusive breakeven (ComputeFeeInclusiveBreakeven -- entry + spread +
// commission + swap + FIBL buffer) by a further InpRunnerBufferPips: "take
// small profits on the worst entries as price recovers, let the best
// entries run". Every harvest is therefore net-positive after costs by
// construction. Scoped strictly to the named grid's own legs -- never
// another grid, never the whole account. orderId (the grid's deployId) is
// required for disarm too, since the rule is per grid. The rule auto-disarms
// itself once the grid has no open legs left; a failed/slow close is simply
// re-attempted on the next sweep (same repeat pattern TimeExitManager uses).
//
// Max Re-Arm Limit Counter & Zone Exhaustion Guard (prevents the "Last
// Trade Trap"): every grid level tracks its own re-arm state in
// g_gridLevels (GridLevel struct). The FIRST fill+TP at a level is win #1;
// as long as rearm_count stays below InpMaxZoneRearms, HandleZoneRearm
// (called from HandleGridDealTransaction on any genuine TP close --
// DEAL_REASON_TP, any bucket, not just TP1) immediately resubmits a fresh
// pending order at that exact level price/lots/TP via RearmGridLevel, so
// the slot keeps refilling as price oscillates through it. The moment
// rearm_count reaches InpMaxZoneRearms (e.g. 3 total wins), the level is
// marked is_exhausted and no further order is placed there -- without this
// cap, a level sitting at a natural pivot could refill and TP indefinitely,
// each cycle carrying full risk while contributing shrinking edge (the
// "Last Trade Trap"). A stop-out (DEAL_REASON_SL) or manual close never
// counts as a win and never re-arms -- only a genuine broker TP fill does.
//
// State is scoped per DEPLOY, not globally by price: g_gridLevels entries
// are keyed by (gridId, level), and every DEPLOY_STRATEGY_X gets a brand
// new gridId (++g_gridSeq), so a fresh deploy always starts every level at
// rearm_count=0/is_exhausted=false with no explicit reset step needed --
// this is the chosen reset condition (vs. e.g. a time-based cooldown or
// resetting by absolute price across deploys).
//
// RESET_ZONE (manual override, independent of a new deploy) --
//   {"type":"RESET_ZONE","payload":{"orderId":"<deployId>","level":N?}}
// orderId (the grid's deployId) is required; level is optional -- given,
// it resets just that one level, omitted it resets every exhausted level
// in the grid. Clears is_exhausted/rearm_count AND immediately resubmits a
// fresh pending order at each reset level (otherwise "reset" would just be
// a silent flag flip with no order ever actually returning to the slot).
// Scoped strictly to the named grid, same no-broadcast/no-account-wide
// stance as SET_RUNNER_ISOLATION/MODIFY_SL_TP.
//
// Staggered / TWAP Execution Engine (replaces an immediate-market grid leg's
// single OrderSendAsync -- SubmitGridLevel's atMarket branch): instead of
// dumping a level's whole computed lot size into one market order,
// QueueStaggeredEntry slices min(level lots, InpTotalVolume) into
// InpSliceCount pieces, fires Slice #1 immediately, and registers the
// remainder as a StaggeredQueue entry for StaggeredQueueUpdate (called every
// OnTick from BridgeEA.mq5, gated behind g_AutoStrategyActive same as every
// other autonomous entry-triggering call) to drip out one slice every
// InpStaggerIntervalSeconds. Pending BUY_LIMIT/SELL_LIMIT legs are untouched
// by this -- they're already non-instant. Before firing slice #2+, two
// safety guards re-verify the entry is still sound: (1) the market regime
// reading is still fresh (g_regimeAnalyzer.Evaluate warmed up -- mirrors
// DormantGridUpdate's "not ready yet, try again next tick" stance), and (2)
// price hasn't slipped more than InpStaggerMaxSlippagePips from Slice #1's
// price, else the remaining queue is cancelled outright (a one-shot
// GRID_WARNING is sent so the app knows why the fill count came up short).
// Emergency Cancel: toggling Auto-Strategy off (DISABLE_AUTO_STRATEGY) calls
// ClearStaggeredQueues, which instantly deactivates every in-flight queue --
// slices that already filled stay filled, only the remainder is stopped.
//
// Grid legs are assigned magic numbers under the same InpMagicBase scheme as
// tranche groups (InpMagicBase + InpGridMagicOffset + gridId*1000 + level),
// so IsOurMagic() already recognizes them -- GlobalBreakevenManager's
// basket-wide profit sweep (BridgeEA.mq5) picks up open grid legs
// automatically, with no separate profit tracker needed. This is a
// best-effort collision scheme, not a formally collision-proof one: it
// assumes fewer than InpGridMagicOffset/10 tranche groups (g_groupSeq) are
// ever open across the EA's lifetime, which holds comfortably in practice.
//
// SCALP GRID PROFIT CYCLE (gridTpPercent / gridTrailArmPercent +
// gridTrailGiveBackPercent / gridCycles / autoRecenter -- all optional, all
// off when absent, so a deploy that omits them behaves exactly as it did
// before this existed). Everything above exits per leg: a bucket TP price the
// broker enforces, the shared outerSL, Runner Isolation harvesting the worst
// entries. This exits on what the grid is worth AS A WHOLE, which is the one
// thing none of them can express -- a cycle can bank a net win while several
// legs are still underwater.
//
//   Target      -- close every leg of THIS grid once ComputeGridFloatingProfit
//                  (the per-grid twin of BasketManager's
//                  ComputeBasketFloatingProfit: P&L + swap + commission)
//                  reaches gridTpPercent of balance. Scoped to one gridId,
//                  unlike SET_BASKET_TARGET, which measures every position the
//                  EA owns and flattens all of them via NukeAll.
//   Give-back   -- arm once peak profit clears gridTrailArmPercent of balance,
//                  then close when the grid hands back gridTrailGiveBackPercent
//                  of that peak. Same high-water shape as
//                  BasketEquityTrailManager, but per grid and as a percent of
//                  peak rather than a fixed money give-back, so the allowance
//                  scales with how good the cycle got.
//
// The give-back exit is FLOORED at cycleArmMoney: the lock exists to stop a
// good cycle evaporating, not to bank crumbs, and without a floor a lock that
// took cycleArmMoney to arm can close for a fraction of it (the give-back is
// measured against the peak, and nothing measures the result). While profit
// sits under the floor the lock holds -- logged once per cycle -- and the
// cycle runs on to its target or the outer SL, which is the deliberate cost.
//
// Both percents are resolved to money against AccountInfoDouble(ACCOUNT_BALANCE)
// at the START OF EVERY CYCLE (ResolveGridCycleTargets), not once at deploy:
// the balance moves as cycles bank, and a target expressed as a percent has to
// move with it.
//
// Evaluated by GridCycleExitCheck, driven from two places: GridProfitUpdate on
// OnTimer's InpChandelierCheckSec cadence (which also owns the close/recycle
// state machine), and GridProfitFastUpdate on every OnTick for grids on the
// EA's own chart symbol -- both exits are threshold crossings, and a 5s sample
// on a fast symbol lets the grid run well past the level the trader asked for.
//
// SET_GRID_RUN_MODE -- the "Let it run" control, per grid:
//   {"type":"SET_GRID_RUN_MODE","payload":{"orderId":"<deployId>",
//    "giveBackEnabled":false,"trailingStop":true}}
// giveBackEnabled=false suspends that grid's give-back exit entirely (the
// cycle runs to its target or the outer SL); trailingStop arms (true) or
// disarms (false) the Chandelier ATR trail for the deployId -- armed, whatever
// legs are open get a stop that only tightens; disarmed, they keep the stop
// they already have and stop being tightened. Held as giveBackSuspended rather than by rewriting
// trailGiveBackPct, so re-enabling restores the trader's original percent, and
// the setting survives a recycle -- like runnerIsolation it belongs to the
// deploy, not to the cycle. Scoped strictly to the one named grid.
//
// The cycle close is a three-phase state machine, because closes are async
// (ClosePositionAsync/OrderSendAsync return long before the server acts) and
// re-arming a grid whose magics are still in use would mix two cycles'
// bookkeeping together:
//   1. BeginGridCycleClose latches closingCycle + the reason, cancels this
//      grid's pendings, deactivates its staggered queues, and orders its legs
//      closed.
//   2. Every later sweep retries the stragglers (same retry-next-sweep pattern
//      Runner Isolation and SET_TIME_EXIT_RULE use) until GridIsEmpty reports
//      zero positions AND zero pendings under this grid's magics. A close that
//      is still stuck after InpGridCycleCloseTimeoutSec gives up and disarms
//      recycling rather than looping forever against a rejecting broker.
//   3. The cycle is counted, GRID_CYCLE is broadcast, and -- if cycles remain,
//      the kill-switch hasn't latched, and InpMaxGridCycles allows it -- the
//      grid is re-armed via RecycleGrid.
//
// closingCycle is set ONLY by BeginGridCycleClose, and that is the entire
// mechanism separating a banked cycle from every other way a grid can empty.
// Legs stopping out at outerSL, a manual CLOSE_ALL/NUKE_ALL, and the equity
// kill-switch all leave the flag false, so none of them produces a GRID_CYCLE
// or triggers a redeploy. The EA cannot reliably reconstruct "why did this
// grid go flat" after the fact, so it never tries -- it only ever recognises
// the closes it ordered itself.
//
// RecycleGrid re-arms through ArmDormantGrid rather than calling
// PlaceGridLevels directly, which is the point: DormantGridUpdate (OnTick,
// already gated behind g_AutoStrategyActive) sees price touching the freshly
// anchored range on the next tick, re-checks ADX against
// InpRegimeAdxTrendThreshold, and activates through the same
// ActivateDormantGrid -> PlaceGridLevels path a first deploy uses. So every
// recycle inherits the auto-strategy gate, the trend re-check, and the "trend
// still active" GRID_WARNING for free, with no second entry path to keep in
// sync.
//
// autoRecenter slides the ladder onto the live tick -- at deploy (the
// re-anchor block in HandleDeployStrategyX) and again at each recycle
// (DeriveAnchoredRange) -- while preserving the range width and outer-SL
// offset exactly as sent. Position is re-derived; shape never is. Two reasons:
// per-level lot size is driven by |levelPrice - outerSL|, so a rigid
// translation keeps the margin estimate the bridge already approved honest;
// and re-deriving the width from live volatility would silently discard
// whatever the trader hand-tuned in the app. The accepted cost is that across
// a long recycle chain the original width can drift out of step with current
// volatility -- predictable risk per cycle is worth more, and a trader who
// wants a new width redeploys.
//
// NOTE the bridge's guards (checkGridRisk, checkGridMarginRequirement,
// checkMarketRegimeForGrid, checkDailyLossLimit) run ONCE, when the deploy
// payload arrives. They do not see recycles. What bounds a recycling grid is
// local: InpMaxGridCycles, the per-activation ADX re-check above,
// g_AutoStrategyActive, and CheckEquityKillSwitch's peak-equity floor.
//
// Wire format (EA -> bridge -> app only, broadcast-only like MARKET_REGIME --
// see vps_bridge/src/schemas/types.ts's GridCyclePayload):
//   {"type":"GRID_CYCLE","payload":{"deployId":"...","gridId":N,"cycle":N,
//    "cyclesTotal":N,"reason":"TARGET"|"TRAIL","realizedProfit":N,
//    "peakProfit":N,"cyclesRemaining":N,"timestamp":N}}
//
// Relies on helpers already defined in BridgeEA.mq5: JsonExtract* (including
// JsonExtractObjectArray, for MODIFY_GRID's legVolumes),
// SendTradeUpdate, NormalizePrice, NormalizeVolume, CalculateLotSize,
// GetFillingMode, IsOurMagic, GetPositionCommission, ClosePositionAsync,
// ComputeFeeInclusiveBreakeven and ModifyStopLossAsync (the Grid Breakeven
// Lock's own write path), IsRescueAdoptedTicket (RescueHedge.mqh -- so a
// sweep here never fights a live rescue for a stop),
// ArmTrailingForDeploy / DisarmTrailingForDeploy (Chandelier trail opt-in),
// ModifySlTpAsync (TRADE_ACTION_SLTP, open positions) and
// ModifyPendingOrderStops (TRADE_ACTION_MODIFY, resting orders) -- the two
// halves MODIFY_GRID applies a new shared stop through,
// SendLine, BuildEnvelope, JsonEscape, EpochMillis, g_emergencyHalt,
// PipsToPoints, PipSize, RecordPendingEntrySubmit,
// TakePendingEntryLatency, TakePendingCloseLatency, the Logging.mqh
// helpers (LogError/LogWarn/LogInfo/LogDebug), and g_AutoStrategyActive (Dashboard
// Auto-Strategy toggle -- gates DormantGridUpdate; StaggeredQueueUpdate runs
// ungated, see BridgeEA.mq5's OnTick). MQL5 resolves calls
// across the whole compiled module, so declaration order between this file
// and BridgeEA.mq5 does not matter.
//
#ifndef STRATEGY_X_GRID_MQH
#define STRATEGY_X_GRID_MQH

input group "=== Strategy X Grid ==="
input int    InpGridMagicOffset     = 500000;      // offset added to InpMagicBase so grid magics never collide with tranche groups
input double InpGridSlippagePips    = 2.0;          // OrderSendAsync deviation tolerance for grid legs, broker-normalized (see PipsToPoints)
input int    InpMaxGridLevels       = 500;          // hard local ceiling on gridLevels per deploy (CLAUDE.md-style position-size cap). MagicForGridLevel encodes level base-1000, so this must never exceed 999 without widening that encoding too.
input double InpLotMultiplier       = 1.0;          // scales each level's risk-computed lot size by this factor raised to how many levels it sits from the level nearest current market price (0 there, increasing toward the far end of the range) -- 1.0 keeps the original equal-risk-per-level split; >1.0 grows deeper levels' size as the grid expands further against the initial entry, still bounded by InpMaxLotCap
input double InpGridTP1ClosePct     = 50.0;         // % of this grid's remaining legs (worst floating P&L/lot first) closed when a TP1 leg fills
input double InpRunnerProtectPct    = 33.0;         // Runner Isolation: % of a grid's best legs (highest floating P&L/lot) never harvested
input double InpRunnerBufferPips    = 1.0;          // Runner Isolation: pips past fee-inclusive breakeven a worst leg must recover before it's harvested
input int    InpMaxZoneRearms       = 3;            // Zone Exhaustion Guard: total TP wins allowed at one grid level before it stops re-arming ("Last Trade Trap" cap)
input int    InpMaxGridCycles       = 10;           // Scalp Grid: hard local ceiling on total cycles per deploy, independent of the payload's gridCycles (CLAUDE.md-style cap, mirrors InpMaxGridLevels)
input double InpMaxGridTpPercent    = 5.0;          // Scalp Grid: hard local ceiling on gridTpPercent/gridTrailArmPercent, independent of the payload
input int    InpGridCycleCloseTimeoutSec = 60;      // Scalp Grid: stop retrying a cycle close after this long and disarm recycling for that grid (never loop forever against a rejecting broker)

input group "=== Grid Breakeven Lock ==="
// Moves a GRID leg's own stop to its OWN fee-inclusive breakeven once that leg
// is far enough into profit. Deliberately separate from GlobalBreakevenManager
// (BridgeEA.mq5), which arms off ACCOUNT-WIDE floating profit and sweeps every
// magic band at once: a trader who wants breakeven protection on their grid
// should not have to arm it for their tranche groups too, and should be able
// to say how far into profit "far enough" is. All three are runtime-settable
// via SET_EA_CONFIG's `gridBreakeven` group -- read the g_ globals below,
// never these inputs.
input bool   InpGridBEEnabled       = false;        // Grid Breakeven Lock master switch; off means grid legs keep whatever stop the grid/trail gave them
input double InpGridBETriggerPoints = 0;            // move a grid leg to breakeven once it is this many POINTS in profit; 0 = this trigger off
input double InpGridBETriggerMoney  = 0;            // move a grid leg to breakeven once it is this much account currency in profit (P&L + swap + commission); 0 = this trigger off

input group "=== Staggered / TWAP Execution Engine ==="
input double InpTotalVolume            = 0.50;  // hard cap (lots) on any single staggered market entry's total volume (CLAUDE.md-style position-size cap, mirrors InpMaxLotCap) -- e.g. 0.50 lots sliced into InpSliceCount=5 clips of 0.10 each
input int    InpSliceCount             = 5;      // number of slices a staggered market entry is split into (Slice #1 fires immediately, the rest drip out below)
input int    InpStaggerIntervalSeconds = 30;     // wall-clock delay between each slice after Slice #1
input double InpStaggerMaxSlippagePips = 3.0;    // max acceptable price drift from Slice #1's price before the remaining queue is cancelled, broker-normalized (see PipSize)

//--- grid deploy bookkeeping (mirrors GroupInfo for tranche groups) ---------
struct GridDeployInfo
{
   int    gridId;
   string deployId;
   string symbol;
   int    gridLevels;    // needed to recompute a leg's TP bucket from its magic-encoded level later
   double tp1;             // 0 = that bucket has no fixed take-profit (runs like the old behaviour)
   double tp2;
   double tp3;
   bool   tp1Triggered;  // one-shot latch: HandleGridTp1Hit only ever fires once per grid
   bool   runnerIsolation; // standing rule armed via SET_RUNNER_ISOLATION; auto-disarms when the grid empties

   // Retained generally (not just for the dormant-activation path below) so
   // HandleZoneRearm/RearmGridLevel can resubmit an identical order at any
   // point in the grid's life -- SubmitGridLevel needs both to rebuild a
   // level's req.type/req.sl from scratch.
   bool   directionBuy;
   double outerSL;

   // Dormant / Pending state (Distance-Aware Grid Deployment Guard, see the
   // header comment's is_dormant section). Only meaningful while isDormant
   // is true -- holds everything PlaceGridLevels needs to activate the grid
   // later, since HandleDeployStrategyX never got to build/submit the legs
   // itself for a dormant deploy. directionBuy/outerSL above (set for every
   // deploy, not just dormant ones) cover what used to be separate
   // dormantDirectionBuy/dormantOuterSL fields here -- no need to duplicate
   // them now that Zone Exhaustion Guard needs those two generally anyway.
   bool   isDormant;
   double dormantLower;
   double dormantUpper;
   double dormantTotalRiskPercent;
   bool   dormantTriggerWarned; // latches so the "still active" warning fires once per touch, not every tick it stays touched

   // --- Scalp Grid profit cycle (see this file's header comment) ----------
   // Config as sent, already clamped to the InpMaxGrid* ceilings at deploy.
   // 0 means "that exit is disabled", the same absent-==-0 convention tp1/2/3
   // use, so a deploy carrying none of these behaves exactly as it did before
   // this feature existed.
   double tpPercent;          // close the grid when its own floating P&L reaches this % of balance
   double trailArmPercent;    // peak P&L (% of balance) at which the give-back lock arms
   double trailGiveBackPct;   // % of that peak given back that closes the grid

   // Money equivalents of the two percents above, re-resolved from
   // AccountInfoDouble(ACCOUNT_BALANCE) at the start of every cycle so a
   // target means the same thing on cycle 5 as it did on cycle 1.
   double cycleTargetMoney;
   double cycleArmMoney;

   double peakProfit;         // high-water floating P&L for this cycle -- what trailGiveBackPct trails
   bool   trailArmed;         // peakProfit has cleared cycleArmMoney at least once this cycle
   bool   giveBackSuspended;  // "Let it run" override (SET_GRID_RUN_MODE): skip the give-back exit for THIS grid and let the cycle run to its target or the outer SL. A flag rather than a zeroed trailGiveBackPct so switching it back off restores the trader's original percent.
   bool   giveBackFloorLogged;// one-shot guard so the "give-back suppressed by the arm-level floor" log fires once per cycle instead of on every tick the floor holds

   int    cyclesRemaining;    // recycles still allowed after the current cycle; 0 = this is the last one
   int    cyclesDone;         // cycles completed so far, for the GRID_CYCLE broadcast and the InpMaxGridCycles ceiling
   int    cyclesTotal;        // what the deploy was armed for, held separately rather than derived from the two counters above (they move at different moments, and a guard can zero cyclesRemaining early)
   bool   autoRecenter;       // slide the ladder onto the live tick at deploy and at each recycle

   // Ladder geometry captured at deploy, replayed on every recycle. Width and
   // SL offset are preserved rather than recomputed: they're what drive
   // per-level lot size (slDistance = |levelPrice - outerSL|), so translating
   // the ladder keeps risk and margin per cycle predictable -- and keeps
   // whatever the trader hand-tuned in the app intact.
   double cycleWidth;         // |hi - lo| of the ladder
   double cycleSlOffset;      // |outerSL - far edge|, i.e. how far past the ladder the shared stop sits
   double cycleRiskPercent;   // totalRiskPercent, replayed into PlaceGridLevels each cycle

   // Lot split across the ladder (DEPLOY_STRATEGY_X.lotWeights), stored as
   // the comma-joined weights exactly as sent -- nearest-market level first
   // -- and re-read by PlaceGridLevels on every placement (immediate deploy,
   // dormant activation, each recycle), so a 33/33/33 grid stays 33/33/33
   // for its whole life. A string rather than a double[] member so the
   // struct stays trivially copyable and persists as one JSON field. ""
   // means the historical equal-risk split.
   string lotWeightsCsv;

   // Fixed-lot grid (DEPLOY_STRATEGY_X.lotPerLevel / tpParts / riskTier).
   // lotPerLevel > 0: every leg carries exactly this lot and the grid is
   // placed whole or refused (PlaceGridLevelsFixedLot), with
   // cycleRiskPercent as the ceiling on the loss at outerSL. tpParts is how
   // many TP buckets the ladder is split into (3, or 4 = last quarter is a
   // runner with no TP); every bucket lookup reads it through GridTpParts.
   // riskTier is 0, 50 (HALF) or 100 (FULL); a FULL grid with any leg live
   // pauses the equity kill-switch (GridFullTierKillSwitchPaused).
   double lotPerLevel;
   int    tpParts;
   int    riskTier;

   // Cycle-close state machine. closingCycle is set ONLY by
   // BeginGridCycleClose, which is the entire mechanism keeping a stop-out
   // sweep, a manual CLOSE_ALL/NUKE_ALL, or the equity kill-switch from ever
   // being mistaken for a banked cycle and triggering a redeploy.
   bool     closingCycle;
   int      closeReason;      // GRID_CLOSE_REASON_* -- meaningful only while closingCycle is true
   double   closeProfit;      // the grid's P&L on the sweep that ordered the close, reported as the cycle's result
   double   closePeak;        // peakProfit at that same moment (peakProfit itself is reset for the next cycle)
   datetime closeStartedAt;   // for the InpGridCycleCloseTimeoutSec giveup
};

//--- Why a cycle ended, as reported on GRID_CYCLE. Only these two ever
// produce a broadcast or allow a recycle; every other way a grid can empty
// leaves closingCycle false and simply ends the deploy. ------------------
#define GRID_CLOSE_REASON_NONE   0
#define GRID_CLOSE_REASON_TARGET 1
#define GRID_CLOSE_REASON_TRAIL  2

GridDeployInfo g_gridDeploys[];
int            g_gridSeq = 0;

//--- per-level Zone Exhaustion Guard state (see this file's header comment
// for the Max Re-Arm Limit Counter design) -------------------------------
// A flat array keyed by (gridId, level) rather than an array nested inside
// GridDeployInfo -- avoids MQL5's nested-dynamic-array quirks and mirrors
// how g_gridDeploys itself is looked up (linear scan, small N).
struct GridLevel
{
   int    gridId;        // owning deploy -- state is scoped per-deployment (chosen reset condition), so this is what keys "belongs to this grid"
   int    level_id;      // 0-based index within the grid, same as SubmitGridLevel's `level` param
   double price_level;   // this level's entry price -- constant across every re-arm
   double lots;           // lot size to resubmit with on re-arm, captured once at initial placement
   double legTp;           // this level's TP-bucket price (0 = none), resubmitted identically
   int    rearm_count;   // total TP wins at this level so far, including the very first fill
   int    max_rearms;    // from InpMaxZoneRearms at registration time
   bool   is_exhausted;  // true once rearm_count reached max_rearms -- no further order is placed here

   // Retirement flag rather than array removal. A Scalp Grid recycle re-runs
   // PlaceGridLevels for the same gridId, and RegisterGridLevel appends
   // unconditionally -- without this, the previous cycle's entry would still
   // be the first (hi) match for FindGridLevel and would shadow the new one
   // with its stale rearm_count/is_exhausted. Flagged rather than compacted
   // to match how StaggeredQueue retires its entries, and to avoid the
   // index-invalidation hazards of shrinking a dynamic array mid-sweep.
   // Growth is bounded by InpMaxGridLevels * InpMaxGridCycles per deploy.
   bool   active;
};

GridLevel g_gridLevels[];

//--- MODIFY_GRID leg-resize queue ----------------------------------------
// MT5 cannot change a pending order's volume: TRADE_ACTION_MODIFY covers
// price/sl/tp/expiration only. A resize is therefore a cancel followed by a
// re-place at the same price -- and since both go out via OrderSendAsync,
// which returns before the server has acted, the two halves cannot simply be
// issued back to back. This queue holds the second half until the first is
// confirmed (the old ticket is no longer selectable), which is the only
// point at which re-placing cannot collide with the order it replaces.
//
// Same flag-based retirement and (gridId, level) keying g_gridLevels and
// g_staggerQueues use. Drained by GridResizeQueueUpdate from OnTick.
struct GridResize
{
   bool     active;
   int      gridId;
   int      level;
   double   newLots;
   ulong    oldTicket;   // what must disappear before the replacement is submitted
   datetime queuedAt;    // for the InpGridCycleCloseTimeoutSec giveup
};

GridResize g_gridResizes[];

//--- Staggered / TWAP Execution Engine state (see this file's header
// comment). Replaces an immediate-market grid leg's single OrderSendAsync
// with Slice #1 fired immediately plus the remainder drip-fed out over
// InpStaggerIntervalSeconds by StaggeredQueueUpdate (called from
// BridgeEA.mq5's OnTick, gated behind g_AutoStrategyActive). Keyed by
// (gridId, level) the same way g_gridLevels is -- a re-arm/rebuild at that
// level simply queues a fresh entry, the old one having already run itself
// down to inactive. ------------------------------------------------------
struct StaggeredQueue
{
   bool            active;
   int             gridId;           // owning grid deploy -- SubmitStaggerSlice rebuilds the magic from this + level
   int             level;
   string          symbolName;
   ENUM_ORDER_TYPE orderType;        // ORDER_TYPE_BUY or ORDER_TYPE_SELL
   double          totalLots;
   double          sliceLotSize;
   int             slicesRemaining;  // NOT counting Slice #1, which already fired when this entry was queued
   int             intervalSeconds;
   datetime        lastSliceTime;
   double          firstSlicePrice;  // Slice #1's submit price -- Safety Guard 2's slippage reference
   double          sl;
   double          tp;
   string          deployId;
};

StaggeredQueue g_staggerQueues[];

//+------------------------------------------------------------------+
//| DEPLOY_STRATEGY_X entry point                                     |
//+------------------------------------------------------------------+
void HandleDeployStrategyX(const string &payloadJson)
{
   string deployId, symbolName, direction;
   double rangeStart, rangeEnd, gridLevelsField, outerSL, totalRiskPercent;
   double tp1 = 0, tp2 = 0, tp3 = 0;

   bool hasDeployId = JsonExtractString(payloadJson, "deployId", deployId);
   bool hasSymbol   = JsonExtractString(payloadJson, "symbol", symbolName);
   bool hasDir      = JsonExtractString(payloadJson, "direction", direction);
   bool hasStart    = JsonExtractNumber(payloadJson, "rangeStart", rangeStart);
   bool hasEnd      = JsonExtractNumber(payloadJson, "rangeEnd", rangeEnd);
   bool hasLevels   = JsonExtractNumber(payloadJson, "gridLevels", gridLevelsField);
   bool hasOuterSL  = JsonExtractNumber(payloadJson, "outerSL", outerSL);
   bool hasRisk     = JsonExtractNumber(payloadJson, "totalRiskPercent", totalRiskPercent);
   // TP1/TP2/TP3 are all optional -- an omitted bucket runs with no fixed
   // take-profit, same as the old (pre-ladder) behaviour. See the header
   // comment for the bucketing/trigger rules.
   bool hasTp1 = JsonExtractNumber(payloadJson, "tp1", tp1);
   bool hasTp2 = JsonExtractNumber(payloadJson, "tp2", tp2);
   bool hasTp3 = JsonExtractNumber(payloadJson, "tp3", tp3);
   // Distance-Aware Grid Deployment Guard: bridge-injected only, absent ==
   // false (a normal, immediately-active deploy). See the header comment.
   bool isDormant = false;
   JsonExtractBool(payloadJson, "is_dormant", isDormant);

   // Scalp Grid profit cycle -- all optional, absent == 0/false == disabled.
   // Note there is no JsonExtractInt: gridCycles comes through
   // JsonExtractNumber and is rounded, same as gridLevels above.
   double gridTpPercent = 0, gridTrailArmPercent = 0, gridTrailGiveBackPercent = 0, gridCyclesField = 0;
   JsonExtractNumber(payloadJson, "gridTpPercent", gridTpPercent);
   JsonExtractNumber(payloadJson, "gridTrailArmPercent", gridTrailArmPercent);
   JsonExtractNumber(payloadJson, "gridTrailGiveBackPercent", gridTrailGiveBackPercent);
   bool hasCycles = JsonExtractNumber(payloadJson, "gridCycles", gridCyclesField);
   int  gridCycles = hasCycles ? (int)MathRound(gridCyclesField) : 1;
   bool autoRecenter = false;
   JsonExtractBool(payloadJson, "autoRecenter", autoRecenter);

   if(!hasDeployId)
   {
      LogError("BridgeEA: DEPLOY_STRATEGY_X missing deployId, cannot report status, discarding: " + payloadJson);
      return;
   }
   // Account Capital Protection (Phase RISK): see the matching check in
   // BridgeEA.mq5's HandleExecuteOrder -- once the equity kill-switch has
   // latched, no new position-opening command is accepted until restart.
   if(g_emergencyHalt)
   {
      LogError("BridgeEA: rejecting grid deploy " + deployId + " - EMERGENCY_HALT active (equity kill-switch tripped)");
      SendRejectedUpdate(deployId, "Equity kill-switch (EMERGENCY_HALT) is active");
      return;
   }
   if(!hasSymbol || !hasDir || !hasStart || !hasEnd || !hasLevels || !hasOuterSL || !hasRisk)
   {
      LogError("BridgeEA: rejecting grid deploy " + deployId + " - missing required field(s)");
      SendRejectedUpdate(deployId, "Missing required field(s)");
      return;
   }
   if(direction != "BUY" && direction != "SELL")
   {
      LogError("BridgeEA: rejecting grid deploy " + deployId + " - invalid direction '" + (string)direction + "'");
      SendRejectedUpdate(deployId, "Invalid direction");
      return;
   }

   int gridLevels = (int)MathRound(gridLevelsField);
   if(gridLevels < 2 || gridLevels > InpMaxGridLevels)
   {
      LogError("BridgeEA: rejecting grid deploy " + deployId + " - gridLevels must be between 2 and " + (string)InpMaxGridLevels);
      SendRejectedUpdate(deployId, "gridLevels must be between 2 and " + (string)InpMaxGridLevels);
      return;
   }
   // Optional lot split: one positive weight per level, nearest-market
   // first. Validated here, before anything is registered, so a malformed
   // split can never silently fall back to a DIFFERENT split than the one
   // the trader confirmed -- it is refused instead.
   string lotWeightsCsv = "";
   if(StringFind(payloadJson, "\"lotWeights\"") >= 0)
   {
      double lotWeights[];
      if(!JsonExtractNumberArray(payloadJson, "lotWeights", lotWeights) || ArraySize(lotWeights) != gridLevels)
      {
         LogError(StringFormat("BridgeEA: rejecting grid deploy %s - lotWeights must hold exactly one number per level (%d)",
                               deployId, gridLevels));
         SendRejectedUpdate(deployId, "lotWeights must hold one number per level");
         return;
      }
      for(int w = 0; w < gridLevels; w++)
      {
         if(lotWeights[w] <= 0)
         {
            LogError(StringFormat("BridgeEA: rejecting grid deploy %s - lotWeights[%d] must be positive", deployId, w));
            SendRejectedUpdate(deployId, "lotWeights must all be positive");
            return;
         }
         if(w > 0)
            lotWeightsCsv += ",";
         lotWeightsCsv += DoubleToString(lotWeights[w], 6);
      }
   }

   // Fixed-lot grid (DEPLOY_STRATEGY_X.lotPerLevel / tpParts / riskTier).
   // Every pairing the bridge enforces (risk/gridRiskGuard.ts's
   // checkGridRiskTier) is repeated here, so an outdated or bypassed bridge
   // still can't place an unpaired grid. Absent fields keep the historical
   // behaviour: risk-sized legs, TP thirds, no tier.
   double lotPerLevel = 0;
   bool hasLotPerLevel = JsonExtractNumber(payloadJson, "lotPerLevel", lotPerLevel);
   if(hasLotPerLevel && (lotPerLevel <= 0 || lotPerLevel > 1.0))
   {
      LogError(StringFormat("BridgeEA: rejecting grid deploy %s - lotPerLevel %.4f must be above 0 and at most 1", deployId, lotPerLevel));
      SendRejectedUpdate(deployId, "Lot per order must be above 0 and at most 1");
      return;
   }
   if(lotPerLevel > 0 && StringLen(lotWeightsCsv) > 0)
   {
      LogError("BridgeEA: rejecting grid deploy " + deployId + " - lotPerLevel and lotWeights both decide the lots");
      SendRejectedUpdate(deployId, "A grid can use a fixed lot per order or a lot split, not both");
      return;
   }
   double tpPartsField = 3;
   JsonExtractNumber(payloadJson, "tpParts", tpPartsField);
   int tpParts = (int)MathRound(tpPartsField);
   if(tpParts != 3 && tpParts != 4)
   {
      LogError(StringFormat("BridgeEA: rejecting grid deploy %s - tpParts must be 3 or 4, got %d", deployId, tpParts));
      SendRejectedUpdate(deployId, "TP parts must be 3 or 4");
      return;
   }
   string riskTierField = "";
   JsonExtractString(payloadJson, "riskTier", riskTierField);
   int riskTier = 0;
   if(riskTierField == "HALF")
      riskTier = 50;
   else if(riskTierField == "FULL")
      riskTier = 100;
   else if(StringLen(riskTierField) > 0)
   {
      LogError("BridgeEA: rejecting grid deploy " + deployId + " - unknown riskTier '" + riskTierField + "'");
      SendRejectedUpdate(deployId, "Unknown risk tier");
      return;
   }
   if(riskTier > 0)
   {
      if(lotPerLevel <= 0)
      {
         LogError("BridgeEA: rejecting grid deploy " + deployId + " - a " + riskTierField + " grid needs lotPerLevel");
         SendRejectedUpdate(deployId, "A Half or Full grid needs a fixed lot per order");
         return;
      }
      if(MathAbs(totalRiskPercent - riskTier) > 1e-9)
      {
         LogError(StringFormat("BridgeEA: rejecting grid deploy %s - a %s grid must risk exactly %d%%, not %.4f%%",
                               deployId, riskTierField, riskTier, totalRiskPercent));
         SendRejectedUpdate(deployId, StringFormat("A %s grid must risk exactly %d%% of balance", riskTierField, riskTier));
         return;
      }
      if(gridCycles > 1)
      {
         LogError("BridgeEA: rejecting grid deploy " + deployId + " - a " + riskTierField + " grid can't recycle");
         SendRejectedUpdate(deployId, "A Half or Full grid can't recycle (set cycles to 1)");
         return;
      }
   }

   if(rangeEnd == rangeStart)
   {
      LogError("BridgeEA: rejecting grid deploy " + deployId + " - rangeStart/rangeEnd identical");
      SendRejectedUpdate(deployId, "Range start and end are identical");
      return;
   }
   // Hard safety rule (CLAUDE.md): no grid deploy without a Stop Loss.
   if(outerSL <= 0)
   {
      LogError("BridgeEA: rejecting grid deploy " + deployId + " - missing/invalid Outer SL");
      SendRejectedUpdate(deployId, "Missing or invalid outer SL");
      return;
   }
   // 20 for an ordinary grid; a tier (validated above) is exactly 50 or 100.
   if(totalRiskPercent <= 0 || (riskTier == 0 && totalRiskPercent > 20))
   {
      LogError("BridgeEA: rejecting grid deploy " + deployId + " - invalid totalRiskPercent");
      SendRejectedUpdate(deployId, "Invalid totalRiskPercent");
      return;
   }

   // A give-back percent outside (0, 100) can never describe "gave back this
   // much of the peak" -- 0 would fire the instant the lock armed, 100+ can
   // never be reached while the grid is still worth anything. Rejected rather
   // than clamped: unlike the percent-of-balance ceilings, there is no
   // safe-by-construction value to silently substitute here.
   if(gridTrailGiveBackPercent != 0 && (gridTrailGiveBackPercent <= 0 || gridTrailGiveBackPercent >= 100))
   {
      LogError("BridgeEA: rejecting grid deploy " + deployId + " - gridTrailGiveBackPercent must be between 0 and 100 exclusive");
      SendRejectedUpdate(deployId, "gridTrailGiveBackPercent must be between 0 and 100");
      return;
   }

   double lo = MathMin(rangeStart, rangeEnd);
   double hi = MathMax(rangeStart, rangeEnd);
   bool isBuySide = (direction == "BUY");

   // Every leg shares one SL, so it can only ever be valid for one side: a
   // BUY's stop must sit below its entry, a SELL's must sit above it. This
   // requires outerSL to clear the *entire* range, not just the nearest
   // level -- otherwise some legs would get a stop on the wrong side of
   // their own entry price (invalid at the broker, or worse, a stop that
   // can never trigger).
   if(isBuySide && outerSL >= lo)
   {
      LogError("BridgeEA: rejecting grid deploy " + deployId + " - outerSL must be below the entire range for a BUY grid");
      SendRejectedUpdate(deployId, "Outer SL must be below the entire range for a BUY grid");
      return;
   }
   if(!isBuySide && outerSL <= hi)
   {
      LogError("BridgeEA: rejecting grid deploy " + deployId + " - outerSL must be above the entire range for a SELL grid");
      SendRejectedUpdate(deployId, "Outer SL must be above the entire range for a SELL grid");
      return;
   }

   // Each provided TP is shared by every leg in its bucket, so (same
   // reasoning as outerSL above) it must be valid for *every* leg in that
   // bucket, not just the nearest one.
   {
      double preStep = (hi - lo) / (gridLevels - 1);
      double tpForBucket[3] = {tp1, tp2, tp3};
      bool hasTpForBucket[3] = {hasTp1, hasTp2, hasTp3};
      // With 4 parts the 4th bucket has no TP to check; buckets 0-2 cover
      // quarters instead of thirds, so their price spans change.
      for(int b = 0; b < 3; b++)
      {
         if(!hasTpForBucket[b])
            continue;
         if(tpForBucket[b] <= 0)
         {
            LogError(StringFormat("BridgeEA: rejecting grid deploy %s - tp%d must be a positive price", deployId, b + 1));
            SendRejectedUpdate(deployId, "A TP must be a positive price");
            return;
         }
         double bucketMin, bucketMax;
         GridBucketPriceRange(b, gridLevels, lo, preStep, bucketMin, bucketMax, tpParts);
         if(isBuySide && tpForBucket[b] <= bucketMax)
         {
            LogError(StringFormat("BridgeEA: rejecting grid deploy %s - tp%d must be above every entry in its bucket for a BUY grid", deployId, b + 1));
            SendRejectedUpdate(deployId, "A TP must be above every entry in its bucket (BUY)");
            return;
         }
         if(!isBuySide && tpForBucket[b] >= bucketMin)
         {
            LogError(StringFormat("BridgeEA: rejecting grid deploy %s - tp%d must be below every entry in its bucket for a SELL grid", deployId, b + 1));
            SendRejectedUpdate(deployId, "A TP must be below every entry in its bucket (SELL)");
            return;
         }
      }
   }
   if(!MQLInfoInteger(MQL_TRADE_ALLOWED))
   {
      LogError("BridgeEA: rejecting grid deploy " + deployId + " - AutoTrading disabled");
      SendRejectedUpdate(deployId, "AutoTrading is disabled in the terminal");
      return;
   }
   if(!SymbolSelect(symbolName, true))
   {
      LogError("BridgeEA: rejecting grid deploy " + deployId + " - unknown symbol " + symbolName);
      SendRejectedUpdate(deployId, "Unknown symbol " + symbolName + " on this broker");
      return;
   }

   MqlTick tick;
   if(!SymbolInfoTick(symbolName, tick))
   {
      LogError("BridgeEA: rejecting grid deploy " + deployId + " - no tick data for " + symbolName);
      SendRejectedUpdate(deployId, "No tick data for " + symbolName);
      return;
   }

   // Scalp Grid ladder re-anchoring: slide the WHOLE geometry -- both range
   // edges, the shared outerSL, and every TP bucket price -- onto the live
   // tick, so the near edge sits at the current price however long the
   // payload spent in flight.
   //
   // A rigid translation on purpose. Every check above compares two of these
   // quantities to each other (outerSL against lo/hi, each TP against its
   // bucket's price span), and adding one delta to all of them preserves each
   // of those inequalities exactly -- so nothing validated above can be
   // invalidated here, and none of it needs re-checking. It also leaves the
   // range width and SL distance untouched, which is what keeps per-level lot
   // sizing (slDistance = |levelPrice - outerSL|) and therefore the bridge's
   // already-approved margin estimate honest.
   //
   // The near edge is the one at market: hi for a BUY ladder hanging below
   // the ask, lo for a SELL ladder standing above the bid.
   if(autoRecenter)
   {
      double anchorNow = isBuySide ? tick.ask : tick.bid;
      double delta     = anchorNow - (isBuySide ? hi : lo);
      // outerSL is the only quantity a translation could push non-positive
      // (an instrument trading near zero); everything else stays valid by
      // construction. Bail rather than submit a stop of 0, which would be a
      // "no SL" order (CLAUDE.md).
      if(outerSL + delta <= 0)
      {
         LogError("BridgeEA: rejecting grid deploy " + deployId + " - autoRecenter would move outerSL to/below zero");
         SendRejectedUpdate(deployId, "autoRecenter would move the outer SL to or below zero");
         return;
      }
      lo      += delta;
      hi      += delta;
      outerSL += delta;
      if(hasTp1) tp1 += delta;
      if(hasTp2) tp2 += delta;
      if(hasTp3) tp3 += delta;
      LogInfo(StringFormat("BridgeEA: grid deploy %s re-anchored by %s onto the live %s (width and SL offset unchanged)",
                  deployId, DoubleToString(delta, (int)SymbolInfoInteger(symbolName, SYMBOL_DIGITS)),
                  isBuySide ? "ask" : "bid"));
   }

   // Wrong-side range: legs are BUY_LIMIT / SELL_LIMIT only (no stop orders).
   // A BUY range above the ask, or a SELL range below the bid, cannot rest
   // as limits; the broker would reject the legs or fill them at once near
   // the current price instead of at the typed levels. Refuse, never guess.
   {
      double tol = (tick.ask - tick.bid) + SymbolInfoDouble(symbolName, SYMBOL_POINT);
      bool wrongSide = isBuySide ? (hi > tick.ask + tol) : (lo < tick.bid - tol);
      if(wrongSide)
      {
         LogError("BridgeEA: rejecting grid deploy " + deployId + " - range is on the wrong side of the live price for limit orders ("
                  + (isBuySide ? "BUY range must be at or below the ask" : "SELL range must be at or above the bid")
                  + "); enable re-anchor or move the range");
         SendRejectedUpdate(deployId, "Range is on the wrong side of the live price for limit orders (enable re-anchor or move the range)");
         return;
      }
   }

   int gridId = ++g_gridSeq;
   // Trailing SL opt-in: armed for the whole deploy, so whichever legs fill
   // -- one, two, or the full ladder -- get trailed as soon as they exist,
   // with no wait for the rest of the grid (see UpdateChandelierTrail).
   bool trailingStop = false;
   JsonExtractBool(payloadJson, "trailingStop", trailingStop);
   if(trailingStop)
      ArmTrailingForDeploy(deployId);

   RegisterGridDeploy(gridId, deployId, symbolName, gridLevels, hasTp1 ? tp1 : 0, hasTp2 ? tp2 : 0, hasTp3 ? tp3 : 0,
                       isBuySide, outerSL);
   g_gridDeploys[FindGridDeploy(gridId)].lotWeightsCsv = lotWeightsCsv;
   g_gridDeploys[FindGridDeploy(gridId)].lotPerLevel   = lotPerLevel;
   g_gridDeploys[FindGridDeploy(gridId)].tpParts       = tpParts;
   g_gridDeploys[FindGridDeploy(gridId)].riskTier      = riskTier;
   if(riskTier == 100)
      LogWarn(StringFormat("BridgeEA: grid %s is a FULL (100%%) grid - the equity kill-switch is paused while any of its legs is live", deployId));
   ArmGridProfitCycle(FindGridDeploy(gridId), gridTpPercent, gridTrailArmPercent, gridTrailGiveBackPercent,
                       gridCycles, autoRecenter, lo, hi, outerSL, isBuySide, totalRiskPercent);

   if(isDormant)
   {
      int gi = FindGridDeploy(gridId);
      ArmDormantGrid(gi, lo, hi, totalRiskPercent);
      LogInfo(StringFormat("BridgeEA: grid deploy %s registered as DORMANT/PENDING - range [%s, %s] is clear of price, waiting for it to be reached",
                  deployId, DoubleToString(lo, (int)SymbolInfoInteger(symbolName, SYMBOL_DIGITS)),
                  DoubleToString(hi, (int)SymbolInfoInteger(symbolName, SYMBOL_DIGITS))));
      SendTradeUpdate(deployId, 0, "DORMANT", 0, 0);
      return;
   }

   PlaceGridLevels(gridId, deployId, symbolName, isBuySide, lo, hi, gridLevels, outerSL, totalRiskPercent,
                    tp1, tp2, tp3, hasTp1, hasTp2, hasTp3, tick);
}

// Parses a GridDeployInfo.lotWeightsCsv (nearest-market level first) into
// one weight per ASCENDING level index, the order PlaceGridLevels walks the
// ladder in. A BUY grid's nearest level is the top of its range (level
// gridLevels-1), a SELL grid's is the bottom (level 0) -- the same mapping
// InpLotMultiplier's levelsFromMarket uses. False on any count mismatch or
// non-positive weight.
bool GridLotWeightsByLevel(const string csv, int gridLevels, bool isBuySide, double &out[])
{
   string parts[];
   if(StringSplit(csv, ',', parts) != gridLevels)
      return false;
   ArrayResize(out, gridLevels);
   for(int i = 0; i < gridLevels; i++)
   {
      double w = StringToDouble(parts[i]);
      if(w <= 0)
         return false;
      int level = isBuySide ? (gridLevels - 1 - i) : i;
      out[level] = w;
   }
   return true;
}

//+------------------------------------------------------------------+
//| Builds and submits every level of a grid -- shared by an          |
//| immediately-active deploy (called straight from                  |
//| HandleDeployStrategyX) and a Dormant/Pending grid's later         |
//| activation (ActivateDormantGrid). `tick` must be a fresh quote    |
//| for `symbolName` (used by SubmitGridLevel's atMarket decision).   |
//+------------------------------------------------------------------+
void PlaceGridLevels(int gridId, string deployId, string symbolName, bool isBuySide,
                      double lo, double hi, int gridLevels, double outerSL, double totalRiskPercent,
                      double tp1, double tp2, double tp3, bool hasTp1, bool hasTp2, bool hasTp3,
                      const MqlTick &tick)
{
   double step = (hi - lo) / (gridLevels - 1);

   // A fixed lot per order is placed whole or refused, never trimmed by the
   // per-level risk cutoff below -- see PlaceGridLevelsFixedLot.
   int fixedGi = FindGridDeploy(gridId);
   if(fixedGi >= 0 && g_gridDeploys[fixedGi].lotPerLevel > 0)
   {
      PlaceGridLevelsFixedLot(fixedGi, deployId, symbolName, isBuySide, lo, hi, gridLevels, outerSL, totalRiskPercent,
                              tp1, tp2, tp3, hasTp1, hasTp2, hasTp3, tick);
      return;
   }

   // Even split of the requested total account risk across every level --
   // the default, used unless this grid carries a lot split (below).
   double riskPerLevel = totalRiskPercent / gridLevels;

   double minVol = SymbolInfoDouble(symbolName, SYMBOL_VOLUME_MIN);
   double tpForLevel[3] = {tp1, tp2, tp3};
   bool hasTpForLevel[3] = {hasTp1, hasTp2, hasTp3};
   int placed = 0;

   // Hard risk-budget cutoff: InpLotMultiplier can inflate a level's lots
   // above what CalculateLotSize sized it to for its equal riskPerLevel
   // share, with no re-normalization elsewhere -- enforce totalRiskPercent
   // locally against the ACTUAL lots about to be submitted.
   double tickValue = SymbolInfoDouble(symbolName, SYMBOL_TRADE_TICK_VALUE);
   double tickSize   = SymbolInfoDouble(symbolName, SYMBOL_TRADE_TICK_SIZE);
   double riskBudgetMoney = AccountInfoDouble(ACCOUNT_BALANCE) * (totalRiskPercent / 100.0);
   double committedRiskMoney = 0;
   int riskCutoffSkips = 0;

   // Lot split (DEPLOY_STRATEGY_X.lotWeights): lots_i = K * w_i, with K
   // chosen so the whole ladder stopping out at outerSL loses exactly
   // riskBudgetMoney -- the SAME budget the equal-risk split spends, just
   // re-shaped by lot share. The risk-budget cutoff below still applies to
   // the rounded lots, so a split can never over-risk the account.
   // InpLotMultiplier is ignored when a split is present: the trader's
   // explicit shape wins over the EA-wide geometric scale.
   int gi = FindGridDeploy(gridId);
   double weightByLevel[];
   bool useLotWeights = gi >= 0 && StringLen(g_gridDeploys[gi].lotWeightsCsv) > 0
                        && GridLotWeightsByLevel(g_gridDeploys[gi].lotWeightsCsv, gridLevels, isBuySide, weightByLevel);
   if(gi >= 0 && StringLen(g_gridDeploys[gi].lotWeightsCsv) > 0 && !useLotWeights)
      LogError(StringFormat("BridgeEA: grid deploy %s - stored lot split '%s' does not fit %d level(s); using the equal-risk split instead (same total risk)",
                            deployId, g_gridDeploys[gi].lotWeightsCsv, gridLevels));
   double lotWeightScale = 0;
   if(useLotWeights)
   {
      double weightedMoney = 0;
      if(tickValue > 0 && tickSize > 0)
         for(int wl = 0; wl < gridLevels; wl++)
         {
            double wlDistance = MathAbs(NormalizePrice(symbolName, lo + step * wl) - outerSL);
            if(wlDistance > 0)
               weightedMoney += weightByLevel[wl] * MoneyPerLotAtDistance(wlDistance, tickValue, tickSize);
         }
      if(weightedMoney > 0)
         lotWeightScale = riskBudgetMoney / weightedMoney;
      else
      {
         useLotWeights = false; // no tick value to size against -- CalculateLotSize's own fallback path applies
         LogError(StringFormat("BridgeEA: grid deploy %s - cannot size the lot split (no tick value for %s); using the equal-risk split",
                               deployId, symbolName));
      }
   }

   for(int level = 0; level < gridLevels; level++)
   {
      double levelPrice = NormalizePrice(symbolName, lo + step * level);

      double slDistance = MathAbs(levelPrice - outerSL);
      if(slDistance <= 0)
         continue; // outerSL coincides with this level -- can't size risk, skip it

      double rawLots = useLotWeights ? lotWeightScale * weightByLevel[level]
                                     : CalculateLotSize(symbolName, riskPerLevel, slDistance);
      if(!useLotWeights && InpLotMultiplier != 1.0)
      {
         // Exponent must count away from the level nearest market, not away
         // from lo. lo is the near-market edge for a SELL grid (level 0 sits
         // there) but the FAR edge for a BUY grid, where hi is near market
         // (see the anchorNow/hi comparison in the auto-recenter delta) and
         // level (gridLevels-1) sits there instead. Using the raw `level`
         // unconditionally made a BUY grid's near-market leg -- the one that
         // fills and re-arms most often -- carry the LARGEST multiplier
         // instead of the smallest.
         int levelsFromMarket = isBuySide ? (gridLevels - 1 - level) : level;
         rawLots *= MathPow(InpLotMultiplier, levelsFromMarket); // grid expansion sizing: deeper levels scale up (or down) from the nearest one
      }
      rawLots = ApplyLotCap(rawLots); // hard position-size cap (CLAUDE.md), same as EXECUTE_ORDER; 0 = unlimited
      double lots = NormalizeVolume(symbolName, rawLots);
      if(lots < minVol)
         continue; // risk split too thin for this level at the broker's min lot -- skip, don't round up and over-risk

      // Uses the FINAL lots (post InpMaxLotCap clamp, post NormalizeVolume
      // lot-step rounding -- which only ever rounds down) -- the actual
      // size about to be submitted, so this can only be conservative, never
      // under-count risk. No epsilon: money comparisons in this codebase
      // (CheckEquityKillSwitch) compare directly; the 1e-8 epsilon pattern
      // elsewhere is reserved for lot-step division, not money sums.
      double levelRiskMoney = (tickValue > 0 && tickSize > 0)
                               ? lots * MoneyPerLotAtDistance(slDistance, tickValue, tickSize)
                               : 0;
      if(committedRiskMoney + levelRiskMoney > riskBudgetMoney)
      {
         riskCutoffSkips++;
         continue; // would breach totalRiskPercent's budget -- skip, keep scanning (per-level risk is not monotonic in loop order once InpLotMultiplier/InpMaxLotCap interact, so a later level can still fit)
      }
      committedRiskMoney += levelRiskMoney;

      int bucket = GridBucketForLevel(level, gridLevels, GridTpParts(gi));
      double legTp = (bucket < 3 && hasTpForLevel[bucket]) ? NormalizePrice(symbolName, tpForLevel[bucket]) : 0;

      if(SubmitGridLevel(gridId, level, symbolName, tick, levelPrice, isBuySide, lots, outerSL, legTp, deployId))
      {
         placed++;
         // Zone Exhaustion Guard bookkeeping: only for levels that actually
         // got an order placed -- a level skipped above (SL-distance or
         // sub-minimum lot) never produces a deal/magic to re-arm off of.
         RegisterGridLevel(gridId, level, levelPrice, lots, legTp);
      }
   }

   if(riskCutoffSkips > 0 && placed > 0)
      LogWarn(StringFormat("BridgeEA: grid deploy %s risk-budget cutoff - placed %d of %d level(s), skipped %d that would have exceeded totalRiskPercent=%.2f%% (%.2f of account balance)",
                  deployId, placed, gridLevels, riskCutoffSkips, totalRiskPercent, riskBudgetMoney));

   if(placed == 0)
   {
      if(riskCutoffSkips > 0)
         LogError("BridgeEA: grid deploy " + deployId + " placed zero levels (risk budget exhausted before any level fit)");
      else
         LogError("BridgeEA: grid deploy " + deployId + " placed zero levels (all below broker minimum lot)");
      SendRejectedUpdate(deployId, (riskCutoffSkips > 0) ? "Risk budget exhausted before any level fit" : "Every level is below the broker minimum lot");
   }
}

//+------------------------------------------------------------------+
//| Fixed-lot grid placement (DEPLOY_STRATEGY_X.lotPerLevel). The app  |
//| chose gridLevels as the most legs of this lot that fit the risk   |
//| ceiling at outerSL and keep the account above stop-out there      |
//| (fixed_lot_grid_calculator.dart); this re-checks that against the |
//| EA's own live data and places EVERY leg or NONE -- unlike the     |
//| risk-sized path above, which skips the legs that don't fit.       |
//| Skipping here would place a smaller grid than the trader saw.     |
//| Refuses when:                                                      |
//|   - the lot is not a valid broker volume (off-step, under the     |
//|     minimum, over the maximum) or the EA's lot cap would shrink it;|
//|   - a leg sits inside the broker's stop distance of outerSL;       |
//|   - every leg stopping out would lose more than totalRiskPercent  |
//|     of balance (0.5% tolerance for tick-value rounding);           |
//|   - every leg filled would need more margin than is free;          |
//|   - the broker's open-positions + pending-orders cap would bind.   |
//+------------------------------------------------------------------+
#define GRID_FIXED_LOT_RISK_TOLERANCE 1.005

void PlaceGridLevelsFixedLot(int gi, string deployId, string symbolName, bool isBuySide,
                             double lo, double hi, int gridLevels, double outerSL, double totalRiskPercent,
                             double tp1, double tp2, double tp3, bool hasTp1, bool hasTp2, bool hasTp3,
                             const MqlTick &tick)
{
   int    gridId   = g_gridDeploys[gi].gridId;
   double wanted   = g_gridDeploys[gi].lotPerLevel;
   int    parts    = GridTpParts(gi);
   int    digits   = (int)SymbolInfoInteger(symbolName, SYMBOL_DIGITS);

   double volStep = SymbolInfoDouble(symbolName, SYMBOL_VOLUME_STEP);
   if(volStep <= 0)
      volStep = 0.01;
   double lot = NormalizeVolume(symbolName, wanted);
   if(lot <= 0 || MathAbs(lot - wanted) > volStep * 0.5)
   {
      string why = StringFormat("lot %.4f is not a valid size for %s (step %s, min %s, max %s)", wanted, symbolName,
                                DoubleToString(volStep, 4), DoubleToString(SymbolInfoDouble(symbolName, SYMBOL_VOLUME_MIN), 4),
                                DoubleToString(SymbolInfoDouble(symbolName, SYMBOL_VOLUME_MAX), 4));
      LogError("BridgeEA: rejecting fixed-lot grid " + deployId + " - " + why);
      SendRejectedUpdate(deployId, why);
      return;
   }
   if(ApplyLotCap(lot) < lot)
   {
      string why = StringFormat("lot %.2f is above the EA lot cap (%.2f)", lot, InpMaxLotCap);
      LogError("BridgeEA: rejecting fixed-lot grid " + deployId + " - " + why);
      SendRejectedUpdate(deployId, why);
      return;
   }
   double moneyPerPrice = MoneyPerPriceUnitLoss(symbolName);
   if(moneyPerPrice <= 0)
   {
      LogError("BridgeEA: rejecting fixed-lot grid " + deployId + " - no tick value for " + symbolName);
      SendRejectedUpdate(deployId, "Symbol tick value unavailable");
      return;
   }

   double step      = (hi - lo) / (gridLevels - 1);
   double point     = SymbolInfoDouble(symbolName, SYMBOL_POINT);
   double spread    = tick.ask - tick.bid;
   double stopsDist = (double)SymbolInfoInteger(symbolName, SYMBOL_TRADE_STOPS_LEVEL) * point;
   double tpForBucket[3]  = {tp1, tp2, tp3};
   bool   hasTpForBucket[3] = {hasTp1, hasTp2, hasTp3};

   double prices[];
   double tps[];
   ArrayResize(prices, gridLevels);
   ArrayResize(tps, gridLevels);
   double loss = 0, margin = 0;
   for(int level = 0; level < gridLevels; level++)
   {
      double levelPrice = NormalizePrice(symbolName, lo + step * level);
      // Same at-market rule SubmitGridLevel applies: that leg enters at the
      // live quote, so its distance to the stop is measured from there.
      bool atMarket = isBuySide ? MathAbs(levelPrice - tick.ask) <= spread + point
                                : MathAbs(levelPrice - tick.bid) <= spread + point;
      double entry = atMarket ? (isBuySide ? tick.ask : tick.bid) : levelPrice;
      double dist  = isBuySide ? entry - outerSL : outerSL - entry;
      // A BUY's stop triggers on the bid and a SELL's on the ask, so the
      // broker measures the stop distance from the far side of the spread.
      if(dist <= 0 || dist - spread < stopsDist)
      {
         string why = StringFormat("level %d (%s) is inside the broker stop distance of the outer SL", level, DoubleToString(levelPrice, digits));
         LogError("BridgeEA: rejecting fixed-lot grid " + deployId + " - " + why);
         SendRejectedUpdate(deployId, why);
         return;
      }
      if(atMarket && lot > InpTotalVolume)
      {
         // QueueStaggeredEntry would cap this leg at InpTotalVolume -- a
         // smaller grid than the one previewed.
         string why = StringFormat("lot %.2f is above the staggered-entry cap (%.2f) for the leg at market", lot, InpTotalVolume);
         LogError("BridgeEA: rejecting fixed-lot grid " + deployId + " - " + why);
         SendRejectedUpdate(deployId, why);
         return;
      }
      loss += lot * dist * moneyPerPrice;
      double m = 0;
      if(!OrderCalcMargin(isBuySide ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, symbolName, lot, entry, m))
      {
         string why = StringFormat("margin calculation failed, err=%d", GetLastError());
         LogError("BridgeEA: rejecting fixed-lot grid " + deployId + " - " + why);
         SendRejectedUpdate(deployId, why);
         return;
      }
      margin += m;
      prices[level] = levelPrice;
      int bucket = GridBucketForLevel(level, gridLevels, parts);
      tps[level] = (bucket < 3 && hasTpForBucket[bucket]) ? NormalizePrice(symbolName, tpForBucket[bucket]) : 0;
   }

   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double budget  = balance * totalRiskPercent / 100.0;
   if(budget <= 0 || loss > budget * GRID_FIXED_LOT_RISK_TOLERANCE)
   {
      string why = StringFormat("%d x %.2f lots would lose %.2f at the outer SL, more than %.2f%% of balance (%.2f)",
                                gridLevels, lot, loss, totalRiskPercent, budget);
      LogError("BridgeEA: rejecting fixed-lot grid " + deployId + " - " + why);
      SendRejectedUpdate(deployId, why);
      return;
   }
   double freeMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
   if(margin > freeMargin)
   {
      string why = StringFormat("needs %.2f margin with every leg filled, only %.2f free", margin, freeMargin);
      LogError("BridgeEA: rejecting fixed-lot grid " + deployId + " - " + why);
      SendRejectedUpdate(deployId, why);
      return;
   }
   int limitOrders = (int)AccountInfoInteger(ACCOUNT_LIMIT_ORDERS);
   int liveNow = PositionsTotal() + OrdersTotal();
   if(limitOrders > 0 && liveNow + gridLevels > limitOrders)
   {
      string why = StringFormat("%d legs would exceed the broker cap of %d open positions + pending orders (%d live)",
                                gridLevels, limitOrders, liveNow);
      LogError("BridgeEA: rejecting fixed-lot grid " + deployId + " - " + why);
      SendRejectedUpdate(deployId, why);
      return;
   }

   int placed = 0;
   for(int level = 0; level < gridLevels; level++)
   {
      if(SubmitGridLevel(gridId, level, symbolName, tick, prices[level], isBuySide, lot, outerSL, tps[level], deployId))
      {
         placed++;
         RegisterGridLevel(gridId, level, prices[level], lot, tps[level]);
      }
   }
   LogInfo(StringFormat("BridgeEA: fixed-lot grid %s - submitted %d of %d leg(s) x %.2f lots, %.2f at risk at the outer SL (%.2f%% of balance)%s",
                        deployId, placed, gridLevels, lot, loss, balance > 0 ? loss / balance * 100.0 : 0,
                        g_gridDeploys[gi].riskTier == 100 ? ", FULL: kill-switch paused while live" : ""));
   if(placed == 0)
      SendRejectedUpdate(deployId, "No leg could be submitted");
}

//+------------------------------------------------------------------+
//| True while a FULL (riskTier 100) grid has any leg live: an open    |
//| position, a resting order, or a staggered slice still queued. The |
//| trader chose to risk the whole balance on it, which is exactly    |
//| what the equity kill-switch exists to stop, so CheckEquityKillSwitch|
//| skips its trip meanwhile -- the same exemption a FULL Max Lot      |
//| ladder gets (MaxLotKillSwitchPaused). Reads live legs, not the    |
//| deploy record, so a FULL grid whose legs are all gone re-arms the |
//| switch even if its record lingers. The tier is persisted with the |
//| grid, so an EA restart mid-grid keeps the pause.                  |
//+------------------------------------------------------------------+
bool GridFullTierKillSwitchPaused()
{
   for(int gi = 0; gi < ArraySize(g_gridDeploys); gi++)
   {
      if(g_gridDeploys[gi].riskTier != 100)
         continue;
      int gridId = g_gridDeploys[gi].gridId;
      for(int qi = 0; qi < ArraySize(g_staggerQueues); qi++)
         if(g_staggerQueues[qi].active && g_staggerQueues[qi].gridId == gridId)
            return true;
      for(int p = PositionsTotal() - 1; p >= 0; p--)
      {
         if(PositionGetTicket(p) == 0)
            continue;
         long magic = PositionGetInteger(POSITION_MAGIC);
         if(!IsGridMagic(magic))
            continue;
         int legGridId, legLevel;
         ParseGridMagic(magic, legGridId, legLevel);
         if(legGridId == gridId)
            return true;
      }
      for(int o = OrdersTotal() - 1; o >= 0; o--)
      {
         if(OrderGetTicket(o) == 0)
            continue;
         long magic = OrderGetInteger(ORDER_MAGIC);
         if(!IsGridMagic(magic))
            continue;
         int legGridId, legLevel;
         ParseGridMagic(magic, legGridId, legLevel);
         if(legGridId == gridId)
            return true;
      }
   }
   return false;
}

//+------------------------------------------------------------------+
//| Submits one grid leg: a Staggered/TWAP market entry if within one  |
//| spread of the current price, otherwise a pending BUY_LIMIT/       |
//| SELL_LIMIT (pending orders are inherently non-instant already, so  |
//| staggering only applies to the market-order path -- see this      |
//| file's header comment).                                           |
//+------------------------------------------------------------------+
bool SubmitGridLevel(int gridId, int level, string symbolName, const MqlTick &tick, double levelPrice,
                      bool isBuySide, double lots, double outerSL, double legTp, string deployId)
{
   double point = SymbolInfoDouble(symbolName, SYMBOL_POINT);
   double spread = tick.ask - tick.bid;
   bool atMarket = isBuySide
                      ? MathAbs(levelPrice - tick.ask) <= spread + point
                      : MathAbs(levelPrice - tick.bid) <= spread + point;

   if(atMarket)
      return QueueStaggeredEntry(gridId, level, symbolName, isBuySide, lots, outerSL, legTp, deployId, tick);

   MqlTradeRequest req;
   MqlTradeResult  res;
   ZeroMemory(req);
   ZeroMemory(res);

   req.symbol       = symbolName;
   req.volume       = lots;
   req.sl           = NormalizePrice(symbolName, outerSL);
   req.tp           = legTp; // 0 = no fixed take-profit for this leg's bucket
   req.deviation    = PipsToPoints(symbolName, InpGridSlippagePips);
   req.magic        = (ulong)MagicForGridLevel(gridId, level);
   string tag       = StringFormat("GridX-%d", level);
   req.comment      = TruncateComment(tag);
   req.type_filling = GetFillingMode(symbolName);
   req.type_time    = ORDER_TIME_GTC;

   req.action = TRADE_ACTION_PENDING;
   req.type   = isBuySide ? ORDER_TYPE_BUY_LIMIT : ORDER_TYPE_SELL_LIMIT;
   req.price  = levelPrice;

   RecordPendingEntrySubmit((long)req.magic, GetTickCount());

   if(!OrderSendAsync(req, res))
   {
      LogError(StringFormat("BridgeEA: grid level %d submit failed for %s, err=%d", level, deployId, GetLastError()));
      return false;
   }
   return true;
}

//+------------------------------------------------------------------+
//| Staggered / TWAP Execution Engine (see this file's header comment |
//| and the StaggeredQueue struct above). Called by SubmitGridLevel   |
//| in place of an immediate single market order: slices `totalLots`  |
//| (capped at InpTotalVolume, CLAUDE.md-style) into InpSliceCount     |
//| pieces, fires Slice #1 immediately via SubmitStaggerSlice, and      |
//| queues the remainder for StaggeredQueueUpdate to drip out every    |
//| InpStaggerIntervalSeconds. Returns whether Slice #1 itself          |
//| submitted successfully (mirrors SubmitGridLevel's old return value, |
//| used by PlaceGridLevels to count placed legs).                      |
//+------------------------------------------------------------------+
bool QueueStaggeredEntry(int gridId, int level, string symbolName, bool isBuySide, double totalLots,
                          double sl, double tp, string deployId, const MqlTick &tick)
{
   double cappedTotal = MathMin(totalLots, InpTotalVolume); // hard cap, CLAUDE.md-style (mirrors InpMaxLotCap)
   int    sliceCount  = MathMax(1, InpSliceCount);
   double minVol      = SymbolInfoDouble(symbolName, SYMBOL_VOLUME_MIN);

   double sliceLots = NormalizeVolume(symbolName, cappedTotal / sliceCount);
   if(sliceLots < minVol)
   {
      // Slicing too thin for the broker's minimum -- fall back to firing
      // the whole capped size as a single slice rather than silently
      // under-risking or rejecting outright.
      sliceLots  = NormalizeVolume(symbolName, cappedTotal);
      sliceCount = 1;
   }
   if(sliceLots < minVol)
      return false; // even the un-sliced total is below broker minimum -- nothing to submit

   int qi = ArraySize(g_staggerQueues);
   ArrayResize(g_staggerQueues, qi + 1);
   g_staggerQueues[qi].active          = true;
   g_staggerQueues[qi].gridId          = gridId;
   g_staggerQueues[qi].level           = level;
   g_staggerQueues[qi].symbolName      = symbolName;
   g_staggerQueues[qi].orderType       = isBuySide ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   g_staggerQueues[qi].totalLots       = cappedTotal;
   g_staggerQueues[qi].sliceLotSize    = sliceLots;
   g_staggerQueues[qi].slicesRemaining = sliceCount - 1; // Slice #1 fires immediately, below
   g_staggerQueues[qi].intervalSeconds = MathMax(1, InpStaggerIntervalSeconds);
   g_staggerQueues[qi].lastSliceTime   = TimeCurrent();
   g_staggerQueues[qi].firstSlicePrice = isBuySide ? tick.ask : tick.bid;
   g_staggerQueues[qi].sl              = sl;
   g_staggerQueues[qi].tp              = tp;
   g_staggerQueues[qi].deployId        = deployId;

   bool firstOk = SubmitStaggerSlice(qi);

   if(g_staggerQueues[qi].slicesRemaining <= 0)
      g_staggerQueues[qi].active = false;
   else
      LogDebug(StringFormat("BridgeEA: grid %d level %d staggered entry queued - %d more slice(s) of %s lots every %ds",
                          gridId, level, g_staggerQueues[qi].slicesRemaining, DoubleToString(sliceLots, 2),
                          g_staggerQueues[qi].intervalSeconds));

   return firstOk;
}

//+------------------------------------------------------------------+
//| Submits one slice of a queued staggered entry at the current      |
//| market price. Shared by QueueStaggeredEntry (Slice #1) and         |
//| StaggeredQueueUpdate (every slice after).                          |
//+------------------------------------------------------------------+
bool SubmitStaggerSlice(int qi)
{
   string symbolName = g_staggerQueues[qi].symbolName;
   bool   isBuySide  = (g_staggerQueues[qi].orderType == ORDER_TYPE_BUY);

   MqlTick tick;
   if(!SymbolInfoTick(symbolName, tick))
      return false;

   MqlTradeRequest req;
   MqlTradeResult  res;
   ZeroMemory(req);
   ZeroMemory(res);

   req.action       = TRADE_ACTION_DEAL;
   req.symbol       = symbolName;
   req.volume       = g_staggerQueues[qi].sliceLotSize;
   req.type         = g_staggerQueues[qi].orderType;
   req.price        = isBuySide ? tick.ask : tick.bid;
   req.sl           = NormalizePrice(symbolName, g_staggerQueues[qi].sl);
   req.tp           = g_staggerQueues[qi].tp; // 0 = no fixed take-profit for this leg's bucket
   req.deviation    = PipsToPoints(symbolName, InpGridSlippagePips);
   req.magic        = (ulong)MagicForGridLevel(g_staggerQueues[qi].gridId, g_staggerQueues[qi].level);
   string tag       = StringFormat("GridX-%d-Stg", g_staggerQueues[qi].level);
   req.comment      = TruncateComment(tag);
   req.type_filling = GetFillingMode(symbolName);
   req.type_time    = ORDER_TIME_GTC;

   RecordPendingEntrySubmit((long)req.magic, GetTickCount());

   if(!OrderSendAsync(req, res))
   {
      LogError(StringFormat("BridgeEA: staggered slice submit failed for grid %d level %d (%s), err=%d",
                          g_staggerQueues[qi].gridId, g_staggerQueues[qi].level, g_staggerQueues[qi].deployId, GetLastError()));
      return false;
   }
   return true;
}

//+------------------------------------------------------------------+
//| Staggered queue sweep, called every OnTick (NOT gated by           |
//| g_AutoStrategyActive -- see BridgeEA.mq5's OnTick). Fires the next due slice of  |
//| every active queue after re-verifying Safety Guard 1 (market regime |
//| still valid) and Safety Guard 2 (price hasn't slipped past          |
//| InpStaggerMaxSlippagePips from Slice #1's price) -- see this file's |
//| header comment.                                                     |
//+------------------------------------------------------------------+
void StaggeredQueueUpdate()
{
   for(int i = 0; i < ArraySize(g_staggerQueues); i++)
   {
      if(!g_staggerQueues[i].active || g_staggerQueues[i].slicesRemaining <= 0)
         continue;
      if(TimeCurrent() - g_staggerQueues[i].lastSliceTime < g_staggerQueues[i].intervalSeconds)
         continue;

      string symbolName = g_staggerQueues[i].symbolName;
      MqlTick tick;
      if(!SymbolInfoTick(symbolName, tick))
         continue; // no quote yet -- try again next tick

      // Safety Guard 1: market regime still valid. Mirrors DormantGridUpdate's
      // "not warmed up yet -- hold, try again next tick" stance rather than
      // cancelling outright on a transient indicator gap.
      ENUM_MARKET_REGIME regime;
      double adx, atr, smaSlopePips;
      ENUM_REGIME_DIRECTION direction;
      if(!g_regimeAnalyzer.Evaluate(regime, adx, atr, smaSlopePips, direction))
         continue;

      // Safety Guard 2: price hasn't slipped past the acceptable threshold
      // from Slice #1's price.
      bool   isBuySide     = (g_staggerQueues[i].orderType == ORDER_TYPE_BUY);
      double currentPrice  = isBuySide ? tick.ask : tick.bid;
      // Zero point (spec not synced) would be a critical zero divide that
      // unloads the EA; hold this slice and re-check on the next pass.
      double pipSize       = PipSize(symbolName);
      if(pipSize <= 0)
         continue;
      double driftPips     = MathAbs(currentPrice - g_staggerQueues[i].firstSlicePrice) / pipSize;
      if(driftPips > InpStaggerMaxSlippagePips)
      {
         LogWarn(StringFormat("BridgeEA: staggered execution for grid %d level %d (%s) cancelled - price drifted %.1f pips past Slice #1",
                     g_staggerQueues[i].gridId, g_staggerQueues[i].level, g_staggerQueues[i].deployId, driftPips));
         SendGridWarning(g_staggerQueues[i].deployId, "Staggered execution cancelled: slippage exceeded threshold", adx);
         g_staggerQueues[i].active          = false;
         g_staggerQueues[i].slicesRemaining = 0;
         continue;
      }

      if(SubmitStaggerSlice(i))
         g_staggerQueues[i].slicesRemaining--;
      g_staggerQueues[i].lastSliceTime = TimeCurrent();

      if(g_staggerQueues[i].slicesRemaining <= 0)
         g_staggerQueues[i].active = false;
   }
}

//+------------------------------------------------------------------+
//| Emergency Cancel: instantly stops every active staggered queue     |
//| from firing further slices. Called by BridgeEA.mq5's                |
//| HandleSetAutoStrategy the moment Auto-Strategy is switched off --   |
//| does not (and cannot) unwind slices that already filled.            |
//+------------------------------------------------------------------+
void ClearStaggeredQueues()
{
   int cleared = 0;
   for(int i = 0; i < ArraySize(g_staggerQueues); i++)
   {
      if(!g_staggerQueues[i].active)
         continue;
      g_staggerQueues[i].active          = false;
      g_staggerQueues[i].slicesRemaining = 0;
      cleared++;
   }
   if(cleared > 0)
      LogInfo(StringFormat("BridgeEA: Auto-Strategy disabled - cleared %d in-flight staggered execution queue(s)", cleared));
}

//+------------------------------------------------------------------+
//| Grid magic numbering / bookkeeping                                 |
//|                                                                    |
//| Base-1000 fixed-width encoding: gridId*1000 + level. `level` MUST  |
//| stay in [0, 999] -- InpMaxGridLevels enforces that at deploy, and  |
//| MODIFY_GRID's legVolumes[].level schema bound mirrors it. A level  |
//| of 1000+ would overflow into the next gridId's digit position and |
//| ParseGridMagic would decode it back as a DIFFERENT grid's leg --   |
//| wrong TP1 harvest, wrong cancel, wrong close. This was previously  |
//| base-100 (level capped at 99 by InpMaxGridLevels=10); widening to  |
//| base-1000 trades away gridId headroom for level headroom -- the    |
//| [InpGridMagicOffset, MTX_RETIRED_MARTINGALE_MAGIC_OFFSET) band is  |
//| 100000 wide (narrowed from 400000 when the since-retired ladder    |
//| bands were inserted directly above Grid -- see MagicBands.mqh),    |
//| so base-1000 supports ~100 fresh grid deploys (++g_gridSeq) before |
//| gridId itself would overflow into the reserved band, down from ~400 at |
//| the previous 400000-wide band and ~4000 at base-100. RecycleGrid   |
//| reuses its gridId across cycles rather than incrementing, so this  |
//| is deploy count, not cycle count. g_gridSeq is restored (not       |
//| reset) across an EA restart by RestoreGridState, so this ceiling   |
//| is now cumulative across the EA's whole persisted lifetime rather  |
//| than per-session -- still not a realistic ceiling for normal use.  |
//+------------------------------------------------------------------+
long MagicForGridLevel(int gridId, int level)
{
   return InpMagicBase + InpGridMagicOffset + (long)gridId * 1000 + level;
}

// Bounded above by MTX_RETIRED_MARTINGALE_MAGIC_OFFSET so the grid band can
// never misclassify a neighbouring band's magic in shared sweeps
// (RunnerIsolationUpdate, OnTradeTransaction dispatch, ResolveOrderIdForMagic)
// -- see MagicBands.mqh for the full band table.
bool IsGridMagic(long magic)
{
   long rel = magic - InpMagicBase;
   return IsOurMagic(magic) && rel >= InpGridMagicOffset && rel < MTX_RETIRED_MARTINGALE_MAGIC_OFFSET;
}

void ParseGridMagic(long magic, int &gridId, int &level)
{
   long rel = magic - InpMagicBase - InpGridMagicOffset;
   gridId = (int)(rel / 1000);
   level  = (int)(rel % 1000);
}

// True when `magic` is a leg (position or pending) of grid `gridId`.
bool MagicInGrid(long magic, int gridId)
{
   if(!IsGridMagic(magic))
      return false;
   int legGridId, legLevel;
   ParseGridMagic(magic, legGridId, legLevel);
   return legGridId == gridId;
}

//+------------------------------------------------------------------+
//| Grid Breakeven Lock                                                |
//|                                                                    |
//| Moves a grid leg's stop to ITS OWN fee-inclusive breakeven once    |
//| THAT leg is far enough into profit -- measured per leg, in points  |
//| or in account currency, whichever threshold is met first.          |
//|                                                                    |
//| Scoped to IsGridMagic legs only, on purpose. The pre-existing      |
//| GlobalBreakevenManager (BridgeEA.mq5) arms off account-wide        |
//| floating profit and then sweeps EVERY magic band with no           |
//| grid/tranche branch at all, which is why a grid leg could already  |
//| be moved to breakeven by profit earned somewhere else entirely.    |
//| While this feature is enabled, LockAllWinningLegsToBreakeven skips |
//| grid legs so exactly one writer owns them.                         |
//|                                                                    |
//| Runtime-settable through SET_EA_CONFIG's `gridBreakeven` group,    |
//| following the same override pattern documented in RescueHedge.mqh: |
//| the inputs seed these globals in OnInit and every read site uses   |
//| the global. Both numerics only ever decide whether a FUTURE sweep  |
//| fires -- neither opens nor closes anything -- so both apply live.  |
//+------------------------------------------------------------------+

// Hard bounds. NOT inputs: a bound that the wire could widen is not a bound.
const double kGridBEMinTrigger        = 0.0;
const double kGridBEMaxTriggerPoints  = 1000000000000.0;
const double kGridBEMaxTriggerMoney   = 1000000000000.0;

// The values actually read. Seeded from the inputs by GridBreakevenInitConfig.
bool   g_gridBEEnabled       = false;
double g_gridBETriggerPoints = 0.0;
double g_gridBETriggerMoney  = 0.0;

// The OnInit-clamped input values, kept so EA_CONFIG can report `seed`
// alongside `effective` -- which is how the app knows a field is overridden.
bool   g_gridBESeedEnabled       = false;
double g_gridBESeedTriggerPoints = 0.0;
double g_gridBESeedTriggerMoney  = 0.0;

void GridBreakevenInitConfig()
{
   g_gridBEEnabled       = InpGridBEEnabled;
   g_gridBETriggerPoints = ClampD(InpGridBETriggerPoints, kGridBEMinTrigger, kGridBEMaxTriggerPoints);
   g_gridBETriggerMoney  = ClampD(InpGridBETriggerMoney, kGridBEMinTrigger, kGridBEMaxTriggerMoney);

   // Loudly, for the same reason every other clamp here is loud: silently
   // enforcing a different number than the Inputs dialog shows is exactly the
   // kind of mismatch that costs money.
   if(g_gridBETriggerPoints != InpGridBETriggerPoints)
      LogWarn(StringFormat("BridgeEA: InpGridBETriggerPoints %.2f is outside [%.2f, %.2f]; enforcing %.2f.",
                  InpGridBETriggerPoints, kGridBEMinTrigger, kGridBEMaxTriggerPoints, g_gridBETriggerPoints));
   if(g_gridBETriggerMoney != InpGridBETriggerMoney)
      LogWarn(StringFormat("BridgeEA: InpGridBETriggerMoney %.2f is outside [%.2f, %.2f]; enforcing %.2f.",
                  InpGridBETriggerMoney, kGridBEMinTrigger, kGridBEMaxTriggerMoney, g_gridBETriggerMoney));

   // Enabled with nothing to trigger on protects nothing. Say so rather than
   // letting the trader believe a switch they turned on is doing something.
   if(g_gridBEEnabled && g_gridBETriggerPoints <= 0 && g_gridBETriggerMoney <= 0)
      LogWarn("BridgeEA: WARNING - Grid Breakeven Lock is enabled but both triggers are 0, so no leg will ever be moved. Set a points or money trigger.");

   g_gridBESeedEnabled       = g_gridBEEnabled;
   g_gridBESeedTriggerPoints = g_gridBETriggerPoints;
   g_gridBESeedTriggerMoney  = g_gridBETriggerMoney;
}

string BuildGridBreakevenConfigJson(bool useSeed)
{
   bool   enabled       = useSeed ? g_gridBESeedEnabled       : g_gridBEEnabled;
   double triggerPoints = useSeed ? g_gridBESeedTriggerPoints : g_gridBETriggerPoints;
   double triggerMoney  = useSeed ? g_gridBESeedTriggerMoney  : g_gridBETriggerMoney;

   return StringFormat("{\"enabled\":%s,\"triggerPoints\":%s,\"triggerMoney\":%s}",
                       enabled ? "true" : "false",
                       DoubleToString(triggerPoints, 2),
                       DoubleToString(triggerMoney, 2));
}

//+------------------------------------------------------------------+
//| Called from the shared OnTimer cadence block (BridgeEA.mq5).      |
//+------------------------------------------------------------------+
void GridBreakevenUpdate()
{
   if(!g_gridBEEnabled)
      return;
   if(g_gridBETriggerPoints <= 0 && g_gridBETriggerMoney <= 0)
      return; // nothing armed -- warned about once at init, not every 5 seconds

   int totalPositions = PositionsTotal();
   for(int i = 0; i < totalPositions; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(!IsGridMagic((long)PositionGetInteger(POSITION_MAGIC)))
         continue;
      if(IsRescueAdoptedTicket(ticket))
         // A live rescue owns this ticket's stop -- same exclusion every other
         // sweep in this EA applies. Don't fight it.
         continue;

      string symbol    = PositionGetString(POSITION_SYMBOL);
      long   type      = PositionGetInteger(POSITION_TYPE);
      double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
      double curSL     = PositionGetDouble(POSITION_SL);
      double point     = SymbolInfoDouble(symbol, SYMBOL_POINT);
      if(point <= 0 || openPrice <= 0)
         continue;

      MqlTick tick;
      if(!SymbolInfoTick(symbol, tick))
         continue;

      // Profit measured two ways, per leg. The money figure uses exactly the
      // formula ComputeGridFloatingProfit and ComputeBasketFloatingProfit use,
      // so "profit" means the same thing everywhere in this EA.
      double profitPoints = (type == POSITION_TYPE_BUY) ? (tick.bid - openPrice) / point
                                                        : (openPrice - tick.ask) / point;
      double profitMoney  = PositionFloatingProfitContribution(ticket);

      bool fire = (g_gridBETriggerPoints > 0 && profitPoints >= g_gridBETriggerPoints)
                  || (g_gridBETriggerMoney > 0 && profitMoney >= g_gridBETriggerMoney);
      if(!fire)
         continue;

      double be = ComputeFeeInclusiveBreakeven(ticket);
      if(be <= 0)
         continue; // couldn't compute (missing tick value etc.) -- skip, don't guess

      // Never hand the broker a stop on the wrong side of market: it would be
      // rejected outright rather than "closing at a small loss". Same test
      // LockAllWinningLegsToBreakeven applies.
      bool reachedBreakeven = (type == POSITION_TYPE_BUY) ? (tick.bid > be) : (tick.ask < be);
      if(!reachedBreakeven)
         continue;

      // RATCHET. A grid leg can already be carrying a TIGHTER stop than its own
      // breakeven -- the Chandelier trail ratchets one toward price every few
      // seconds on any deploy it is armed for. Writing breakeven unconditionally
      // there would WIDEN a stop that is already protecting more money, which no
      // feature called "breakeven lock" should ever do.
      bool improves = (curSL == 0) || ((type == POSITION_TYPE_BUY) ? (be > curSL) : (be < curSL));
      if(!improves)
         continue;

      ModifyStopLossAsync(ticket, be);
      LogInfo(StringFormat("BridgeEA: Grid Breakeven Lock moved leg %I64u to its breakeven %s (%.1f points / %.2f in profit)",
                  ticket, DoubleToString(be, (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS)),
                  profitPoints, profitMoney));
   }
}

int FindGridDeploy(int gridId)
{
   for(int i = 0; i < ArraySize(g_gridDeploys); i++)
      if(g_gridDeploys[i].gridId == gridId)
         return i;
   return -1;
}

void RegisterGridDeploy(int gridId, string deployId, string symbolName, int gridLevels, double tp1, double tp2, double tp3,
                         bool isBuySide, double outerSL)
{
   int n = ArraySize(g_gridDeploys);
   ArrayResize(g_gridDeploys, n + 1);
   g_gridDeploys[n].gridId        = gridId;
   g_gridDeploys[n].deployId      = deployId;
   g_gridDeploys[n].symbol        = symbolName;
   g_gridDeploys[n].gridLevels    = gridLevels;
   g_gridDeploys[n].tp1           = tp1;
   g_gridDeploys[n].tp2           = tp2;
   g_gridDeploys[n].tp3           = tp3;
   g_gridDeploys[n].tp1Triggered = false;
   g_gridDeploys[n].runnerIsolation = false;
   g_gridDeploys[n].directionBuy = isBuySide;
   g_gridDeploys[n].outerSL       = outerSL;
   g_gridDeploys[n].isDormant = false;
   g_gridDeploys[n].dormantTriggerWarned = false;
   g_gridDeploys[n].lotWeightsCsv = ""; // equal-risk split unless HandleDeployStrategyX / restore sets one
   g_gridDeploys[n].lotPerLevel   = 0;  // risk-sized legs unless HandleDeployStrategyX / restore sets a fixed lot
   g_gridDeploys[n].tpParts       = 3;
   g_gridDeploys[n].riskTier      = 0;

   // Scalp Grid profit cycle: every field explicitly off, so a deploy that
   // carries none of the new payload fields is byte-for-byte the old
   // behaviour. HandleDeployStrategyX overwrites these via
   // ArmGridProfitCycle only when the payload actually asked for them.
   g_gridDeploys[n].tpPercent        = 0;
   g_gridDeploys[n].trailArmPercent  = 0;
   g_gridDeploys[n].trailGiveBackPct = 0;
   g_gridDeploys[n].cycleTargetMoney = 0;
   g_gridDeploys[n].cycleArmMoney    = 0;
   g_gridDeploys[n].peakProfit       = 0;
   g_gridDeploys[n].trailArmed       = false;
   g_gridDeploys[n].giveBackSuspended   = false;
   g_gridDeploys[n].giveBackFloorLogged = false;
   g_gridDeploys[n].cyclesRemaining  = 0;
   g_gridDeploys[n].cyclesDone       = 0;
   g_gridDeploys[n].cyclesTotal      = 1;
   g_gridDeploys[n].autoRecenter     = false;
   g_gridDeploys[n].cycleWidth       = 0;
   g_gridDeploys[n].cycleSlOffset    = 0;
   g_gridDeploys[n].cycleRiskPercent = 0;
   g_gridDeploys[n].closingCycle     = false;
   g_gridDeploys[n].closeReason      = GRID_CLOSE_REASON_NONE;
   g_gridDeploys[n].closeProfit      = 0;
   g_gridDeploys[n].closePeak        = 0;
   g_gridDeploys[n].closeStartedAt   = 0;
}

//+------------------------------------------------------------------+
//| Latches a deploy's Scalp Grid config onto its GridDeployInfo and   |
//| resolves the first cycle's money targets. Percents are clamped to  |
//| the EA's own InpMaxGridTpPercent/InpMaxGridCycles here rather than |
//| rejected: the bridge schema already bounded them, and these local  |
//| ceilings exist to be the stricter backstop when the bridge is out  |
//| of date or bypassed -- silently trading a smaller target is safe,  |
//| refusing the whole deploy over it is not.                          |
//+------------------------------------------------------------------+
void ArmGridProfitCycle(int gi, double tpPercent, double trailArmPercent, double trailGiveBackPct,
                         int cycles, bool autoRecenter, double lo, double hi, double outerSL,
                         bool isBuySide, double totalRiskPercent)
{
   double maxPct = MathMax(0.0, InpMaxGridTpPercent);
   g_gridDeploys[gi].tpPercent        = MathMax(0.0, MathMin(tpPercent, maxPct));
   g_gridDeploys[gi].trailArmPercent  = MathMax(0.0, MathMin(trailArmPercent, maxPct));
   g_gridDeploys[gi].trailGiveBackPct = MathMax(0.0, MathMin(trailGiveBackPct, 100.0));
   g_gridDeploys[gi].autoRecenter     = autoRecenter;

   // cyclesRemaining counts the recycles AFTER the current one, so a
   // one-shot deploy (cycles == 1) leaves it at 0. Both the payload's own
   // count and InpMaxGridCycles bound it.
   int cappedCycles = (int)MathMax(1, MathMin(cycles, InpMaxGridCycles));
   g_gridDeploys[gi].cyclesRemaining  = cappedCycles - 1;
   g_gridDeploys[gi].cyclesDone       = 0;
   g_gridDeploys[gi].cyclesTotal      = cappedCycles;

   // Ladder geometry, replayed verbatim on every recycle. The far edge is
   // the one outerSL sits beyond -- lo for a BUY, hi for a SELL.
   g_gridDeploys[gi].cycleWidth       = MathAbs(hi - lo);
   g_gridDeploys[gi].cycleSlOffset    = isBuySide ? MathAbs(lo - outerSL) : MathAbs(outerSL - hi);
   g_gridDeploys[gi].cycleRiskPercent = totalRiskPercent;

   ResolveGridCycleTargets(gi);
}

//+------------------------------------------------------------------+
//| Converts this grid's percent-of-balance targets into money for the |
//| cycle that is about to start, and clears the previous cycle's      |
//| high-water state. Re-run at the start of EVERY cycle, deliberately: |
//| the balance moves as cycles bank, and a target expressed as a       |
//| percent has to move with it. Uses AccountInfoDouble(ACCOUNT_BALANCE)|
//| -- the same source CalculateLotSize sizes legs from, so targets and |
//| sizing never disagree about what the account is worth.              |
//+------------------------------------------------------------------+
void ResolveGridCycleTargets(int gi)
{
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   if(balance <= 0)
      balance = 0; // no balance reading -> both targets resolve to 0, i.e. disabled, rather than to a garbage figure

   g_gridDeploys[gi].cycleTargetMoney = balance * (g_gridDeploys[gi].tpPercent / 100.0);
   g_gridDeploys[gi].cycleArmMoney    = balance * (g_gridDeploys[gi].trailArmPercent / 100.0);
   g_gridDeploys[gi].peakProfit       = 0;
   g_gridDeploys[gi].trailArmed       = false;
   // Per-cycle log guard only. giveBackSuspended is deliberately NOT reset
   // here: like runnerIsolation it is a property of the deploy the trader
   // set, not of the cycle, so "Let it run" survives a recycle -- silently
   // re-arming the give-back lock on cycle 2 after they turned it off on
   // cycle 1 would be exactly the quiet substitution RecycleGrid refuses to
   // make with the ladder geometry.
   g_gridDeploys[gi].giveBackFloorLogged = false;
}

//+------------------------------------------------------------------+
//| Grid state persistence -- survives EA restart/recompile/terminal   |
//| restart. The broker's own positions/pending orders already survive |
//| a restart; without this, g_gridDeploys[]/g_gridLevels[] do not,    |
//| and every live grid becomes unaddressable (MODIFY_GRID, TP1        |
//| harvesting, breakeven, recycling -- see this file's magic-         |
//| numbering header comment). Snapshotted periodically and on         |
//| OnDeinit (see BridgeEA.mq5's OnTimer/OnDeinit), restored and        |
//| reconciled against live broker state in OnInit (RestoreGridState). |
//| EA_CONFIG runtime tuning overrides are deliberately NOT part of     |
//| this -- see RescueHedge.mqh's header for why those stay reverting  |
//| to compiled Inputs on every restart; only grid ladder/cycle state   |
//| is persisted here.                                                  |
//+------------------------------------------------------------------+

// One file per (account, magic base) -- the same ownership boundary
// IsOurMagic/IsGridMagic already use to tell one EA instance's orders from
// another's, so multiple terminals/EAs on one machine can never clobber
// each other's snapshot.
string GridStateFilename()
{
   return StringFormat("MTX_GridState_%s_%d.json",
                        IntegerToString((long)AccountInfoInteger(ACCOUNT_LOGIN)),
                        InpMagicBase);
}


string BuildGridLevelJson(int idx)
{
   return StringFormat(
      "{\"level_id\":%d,\"price_level\":%s,\"lots\":%s,\"legTp\":%s,\"rearm_count\":%d,\"max_rearms\":%d,\"is_exhausted\":%s}",
      g_gridLevels[idx].level_id,
      DoubleToString(g_gridLevels[idx].price_level, 8),
      DoubleToString(g_gridLevels[idx].lots, 8),
      DoubleToString(g_gridLevels[idx].legTp, 8),
      g_gridLevels[idx].rearm_count,
      g_gridLevels[idx].max_rearms,
      g_gridLevels[idx].is_exhausted ? "true" : "false");
}

// Fields not written here (cycleTargetMoney/cycleArmMoney, giveBackFloorLogged,
// closingCycle/closeReason/closeProfit/closePeak/closeStartedAt) are the ones
// RestoreGridDeployFromJson safely re-derives/re-defaults on restore rather
// than round-tripping -- see that function.
string BuildGridDeployJson(int gi)
{
   string levelsJson = "";
   for(int i = 0; i < ArraySize(g_gridLevels); i++)
   {
      if(!g_gridLevels[i].active || g_gridLevels[i].gridId != g_gridDeploys[gi].gridId)
         continue;
      if(StringLen(levelsJson) > 0)
         levelsJson += ",";
      levelsJson += BuildGridLevelJson(i);
   }

   return StringFormat(
      "{\"gridId\":%d,\"deployId\":\"%s\",\"symbol\":\"%s\",\"gridLevels\":%d,"
      "\"tp1\":%s,\"tp2\":%s,\"tp3\":%s,\"tp1Triggered\":%s,\"runnerIsolation\":%s,"
      "\"directionBuy\":%s,\"outerSL\":%s,"
      "\"isDormant\":%s,\"dormantLower\":%s,\"dormantUpper\":%s,\"dormantTotalRiskPercent\":%s,\"dormantTriggerWarned\":%s,"
      "\"tpPercent\":%s,\"trailArmPercent\":%s,\"trailGiveBackPct\":%s,"
      "\"peakProfit\":%s,\"trailArmed\":%s,\"giveBackSuspended\":%s,"
      "\"cyclesRemaining\":%d,\"cyclesDone\":%d,\"cyclesTotal\":%d,\"autoRecenter\":%s,"
      "\"cycleWidth\":%s,\"cycleSlOffset\":%s,\"cycleRiskPercent\":%s,\"lotWeights\":\"%s\","
      "\"lotPerLevel\":%s,\"tpParts\":%d,\"riskTier\":%d,"
      "\"levels\":[%s]}",
      g_gridDeploys[gi].gridId,
      JsonEscape(g_gridDeploys[gi].deployId),
      JsonEscape(g_gridDeploys[gi].symbol),
      g_gridDeploys[gi].gridLevels,
      DoubleToString(g_gridDeploys[gi].tp1, 8),
      DoubleToString(g_gridDeploys[gi].tp2, 8),
      DoubleToString(g_gridDeploys[gi].tp3, 8),
      g_gridDeploys[gi].tp1Triggered ? "true" : "false",
      g_gridDeploys[gi].runnerIsolation ? "true" : "false",
      g_gridDeploys[gi].directionBuy ? "true" : "false",
      DoubleToString(g_gridDeploys[gi].outerSL, 8),
      g_gridDeploys[gi].isDormant ? "true" : "false",
      DoubleToString(g_gridDeploys[gi].dormantLower, 8),
      DoubleToString(g_gridDeploys[gi].dormantUpper, 8),
      DoubleToString(g_gridDeploys[gi].dormantTotalRiskPercent, 8),
      g_gridDeploys[gi].dormantTriggerWarned ? "true" : "false",
      DoubleToString(g_gridDeploys[gi].tpPercent, 8),
      DoubleToString(g_gridDeploys[gi].trailArmPercent, 8),
      DoubleToString(g_gridDeploys[gi].trailGiveBackPct, 8),
      DoubleToString(g_gridDeploys[gi].peakProfit, 8),
      g_gridDeploys[gi].trailArmed ? "true" : "false",
      g_gridDeploys[gi].giveBackSuspended ? "true" : "false",
      g_gridDeploys[gi].cyclesRemaining,
      g_gridDeploys[gi].cyclesDone,
      g_gridDeploys[gi].cyclesTotal,
      g_gridDeploys[gi].autoRecenter ? "true" : "false",
      DoubleToString(g_gridDeploys[gi].cycleWidth, 8),
      DoubleToString(g_gridDeploys[gi].cycleSlOffset, 8),
      DoubleToString(g_gridDeploys[gi].cycleRiskPercent, 8),
      JsonEscape(g_gridDeploys[gi].lotWeightsCsv),
      DoubleToString(g_gridDeploys[gi].lotPerLevel, 8),
      g_gridDeploys[gi].tpParts,
      g_gridDeploys[gi].riskTier,
      levelsJson);
}

string BuildGridStateJson()
{
   string deploysJson = "";
   for(int gi = 0; gi < ArraySize(g_gridDeploys); gi++)
   {
      if(StringLen(deploysJson) > 0)
         deploysJson += ",";
      deploysJson += BuildGridDeployJson(gi);
   }
   return StringFormat("{\"schemaVersion\":1,\"gridSeq\":%d,\"deploys\":[%s]}", g_gridSeq, deploysJson);
}

// Called every InpChandelierCheckSec from OnTimer (only while at least one
// grid is deployed) and once, unconditionally, from OnDeinit -- see
// BridgeEA.mq5. The OnDeinit call is what actually matters for a clean
// restart (recompile/remove/terminal close all fire it): it captures the
// exact latest state with zero staleness. The timer call is purely a safety
// net for an unclean crash, with an explicit, bounded (~InpChandelierCheckSec)
// worst-case staleness window.
void PersistGridState()
{
   WriteStateFile(GridStateFilename(), BuildGridStateJson(), "grid state");
}

bool ArrayContainsInt(const int &arr[], int v)
{
   for(int i = 0; i < ArraySize(arr); i++)
      if(arr[i] == v)
         return true;
   return false;
}

void AppendUniqueGridId(int &arr[], int gridId)
{
   if(ArrayContainsInt(arr, gridId))
      return;
   int n = ArraySize(arr);
   ArrayResize(arr, n + 1);
   arr[n] = gridId;
}

// Every live grid-magic position/order's gridId, deduplicated. Used by
// RestoreGridState to tell a still-live persisted deploy from a stale one.
// Same position/order walk pattern CancelGridPendings uses, just collecting
// gridIds instead of acting on them.
void CollectLiveGridIds(int &out[])
{
   ArrayResize(out, 0);
   int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      long magic = (long)PositionGetInteger(POSITION_MAGIC);
      if(!IsGridMagic(magic))
         continue;
      int gridId, level;
      ParseGridMagic(magic, gridId, level);
      AppendUniqueGridId(out, gridId);
   }

   total = OrdersTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0)
         continue;
      long magic = (long)OrderGetInteger(ORDER_MAGIC);
      if(!IsGridMagic(magic))
         continue;
      int gridId, level;
      ParseGridMagic(magic, gridId, level);
      AppendUniqueGridId(out, gridId);
   }
}

void RestoreGridLevelFromJson(int gridId, const string &obj)
{
   double levelIdField = 0, priceField = 0, lotsField = 0, legTpField = 0, rearmField = 0, maxRearmField = 0;
   bool exhaustedField = false;
   JsonExtractNumber(obj, "level_id", levelIdField);
   JsonExtractNumber(obj, "price_level", priceField);
   JsonExtractNumber(obj, "lots", lotsField);
   JsonExtractNumber(obj, "legTp", legTpField);
   JsonExtractNumber(obj, "rearm_count", rearmField);
   JsonExtractNumber(obj, "max_rearms", maxRearmField);
   JsonExtractBool(obj, "is_exhausted", exhaustedField);

   int n = ArraySize(g_gridLevels);
   ArrayResize(g_gridLevels, n + 1);
   g_gridLevels[n].gridId       = gridId;
   g_gridLevels[n].level_id     = (int)levelIdField;
   g_gridLevels[n].price_level  = priceField;
   g_gridLevels[n].lots         = lotsField;
   g_gridLevels[n].legTp        = legTpField;
   g_gridLevels[n].rearm_count  = (int)rearmField;
   g_gridLevels[n].max_rearms   = (int)maxRearmField;
   g_gridLevels[n].is_exhausted = exhaustedField;
   g_gridLevels[n].active       = true;
}

// Appends one persisted deploy back into g_gridDeploys[]/g_gridLevels[].
// Caller (RestoreGridState) has already decided this entry should be kept.
void RestoreGridDeployFromJson(const string &obj)
{
   double gridIdField = 0;
   if(!JsonExtractNumber(obj, "gridId", gridIdField))
      return;
   int gridId = (int)gridIdField;

   string deployId = "", symbolName = "";
   JsonExtractString(obj, "deployId", deployId);
   JsonExtractString(obj, "symbol", symbolName);

   double gridLevelsField = 0, tp1 = 0, tp2 = 0, tp3 = 0, outerSL = 0;
   bool directionBuy = true;
   JsonExtractNumber(obj, "gridLevels", gridLevelsField);
   JsonExtractNumber(obj, "tp1", tp1);
   JsonExtractNumber(obj, "tp2", tp2);
   JsonExtractNumber(obj, "tp3", tp3);
   JsonExtractNumber(obj, "outerSL", outerSL);
   JsonExtractBool(obj, "directionBuy", directionBuy);

   // RegisterGridDeploy always appends at ArraySize(g_gridDeploys) before the
   // call, same as every other caller of it.
   int gi = ArraySize(g_gridDeploys);
   RegisterGridDeploy(gridId, deployId, symbolName, (int)gridLevelsField, tp1, tp2, tp3, directionBuy, outerSL);

   bool tp1Triggered = false, runnerIsolation = false, isDormantField = false, dormantTriggerWarned = false;
   double dormantLower = 0, dormantUpper = 0, dormantTotalRiskPercent = 0;
   JsonExtractBool(obj, "tp1Triggered", tp1Triggered);
   JsonExtractBool(obj, "runnerIsolation", runnerIsolation);
   JsonExtractBool(obj, "isDormant", isDormantField);
   JsonExtractNumber(obj, "dormantLower", dormantLower);
   JsonExtractNumber(obj, "dormantUpper", dormantUpper);
   JsonExtractNumber(obj, "dormantTotalRiskPercent", dormantTotalRiskPercent);
   JsonExtractBool(obj, "dormantTriggerWarned", dormantTriggerWarned);
   g_gridDeploys[gi].tp1Triggered            = tp1Triggered;
   g_gridDeploys[gi].runnerIsolation         = runnerIsolation;
   g_gridDeploys[gi].isDormant               = isDormantField;
   g_gridDeploys[gi].dormantLower            = dormantLower;
   g_gridDeploys[gi].dormantUpper            = dormantUpper;
   g_gridDeploys[gi].dormantTotalRiskPercent = dormantTotalRiskPercent;
   g_gridDeploys[gi].dormantTriggerWarned    = dormantTriggerWarned;

   double tpPercent = 0, trailArmPercent = 0, trailGiveBackPct = 0, peakProfit = 0;
   bool   trailArmed = false, giveBackSuspended = false, autoRecenter = false;
   double cyclesRemainingField = 0, cyclesDoneField = 0, cyclesTotalField = 1;
   double cycleWidth = 0, cycleSlOffset = 0, cycleRiskPercent = 0;
   JsonExtractNumber(obj, "tpPercent", tpPercent);
   JsonExtractNumber(obj, "trailArmPercent", trailArmPercent);
   JsonExtractNumber(obj, "trailGiveBackPct", trailGiveBackPct);
   JsonExtractNumber(obj, "peakProfit", peakProfit);
   JsonExtractBool(obj, "trailArmed", trailArmed);
   JsonExtractBool(obj, "giveBackSuspended", giveBackSuspended);
   JsonExtractNumber(obj, "cyclesRemaining", cyclesRemainingField);
   JsonExtractNumber(obj, "cyclesDone", cyclesDoneField);
   JsonExtractNumber(obj, "cyclesTotal", cyclesTotalField);
   JsonExtractBool(obj, "autoRecenter", autoRecenter);
   JsonExtractNumber(obj, "cycleWidth", cycleWidth);
   JsonExtractNumber(obj, "cycleSlOffset", cycleSlOffset);
   JsonExtractNumber(obj, "cycleRiskPercent", cycleRiskPercent);

   g_gridDeploys[gi].tpPercent         = tpPercent;
   g_gridDeploys[gi].trailArmPercent   = trailArmPercent;
   g_gridDeploys[gi].trailGiveBackPct  = trailGiveBackPct;
   g_gridDeploys[gi].giveBackSuspended = giveBackSuspended;
   g_gridDeploys[gi].cyclesRemaining   = (int)cyclesRemainingField;
   g_gridDeploys[gi].cyclesDone        = (int)cyclesDoneField;
   g_gridDeploys[gi].cyclesTotal       = (int)cyclesTotalField;
   g_gridDeploys[gi].autoRecenter      = autoRecenter;
   g_gridDeploys[gi].cycleWidth        = cycleWidth;
   g_gridDeploys[gi].cycleSlOffset     = cycleSlOffset;
   g_gridDeploys[gi].cycleRiskPercent  = cycleRiskPercent;

   // Absent in a snapshot written before the lot split existed -- "" keeps
   // that grid on the equal-risk split it was deployed with.
   string lotWeightsCsv = "";
   JsonExtractString(obj, "lotWeights", lotWeightsCsv);
   g_gridDeploys[gi].lotWeightsCsv = lotWeightsCsv;

   // Absent in a snapshot written before fixed-lot grids (EA 4.49): 0 keeps
   // risk-sized legs, 3 keeps TP thirds, 0 means no tier.
   double lotPerLevel = 0, tpPartsField = 3, riskTierField = 0;
   JsonExtractNumber(obj, "lotPerLevel", lotPerLevel);
   JsonExtractNumber(obj, "tpParts", tpPartsField);
   JsonExtractNumber(obj, "riskTier", riskTierField);
   g_gridDeploys[gi].lotPerLevel = MathMax(0.0, lotPerLevel);
   g_gridDeploys[gi].tpParts     = ((int)MathRound(tpPartsField) == 4) ? 4 : 3;
   int restoredTier = (int)MathRound(riskTierField);
   g_gridDeploys[gi].riskTier    = (restoredTier == 50 || restoredTier == 100) ? restoredTier : 0;

   // Recomputes cycleTargetMoney/cycleArmMoney against the CURRENT balance
   // and resets peakProfit/trailArmed/giveBackFloorLogged -- then peakProfit/
   // trailArmed are immediately overwritten below from the snapshot, since
   // those two (unlike the money targets) are meant to survive a restart:
   // re-zeroing them would silently let a grid give back more profit than
   // the trader configured. closingCycle/closeReason/closeProfit/closePeak/
   // closeStartedAt are left at RegisterGridDeploy's defaults (not mid-close)
   // -- resuming that state machine across a restart, when its OrderSendAsync
   // calls may or may not have landed, is not attempted; see this section's
   // header comment.
   ResolveGridCycleTargets(gi);
   g_gridDeploys[gi].peakProfit = peakProfit;
   g_gridDeploys[gi].trailArmed = trailArmed;

   string levelObjs[];
   if(JsonExtractObjectArray(obj, "levels", levelObjs))
      for(int i = 0; i < ArraySize(levelObjs); i++)
         RestoreGridLevelFromJson(gridId, levelObjs[i]);
}

// Restores g_gridDeploys[]/g_gridLevels[]/g_gridSeq from the last snapshot,
// reconciled against whatever grid-magic positions/orders actually exist
// live on the broker right now. Called once from OnInit, before the bridge
// handshake -- see BridgeEA.mq5.
void RestoreGridState()
{
   string filename = GridStateFilename();
   if(!FileIsExist(filename))
   {
      LogInfo("BridgeEA: no grid-state snapshot found - starting with an empty grid registry");
      return;
   }

   string json = ReadWholeFile(filename);
   if(StringLen(json) == 0)
   {
      LogWarn(StringFormat("BridgeEA: WARNING - grid-state snapshot %s is empty or unreadable; starting with an empty grid registry", filename));
      return;
   }

   string deployObjs[];
   if(!JsonExtractObjectArray(json, "deploys", deployObjs))
   {
      LogWarn(StringFormat("BridgeEA: WARNING - grid-state snapshot %s has no readable 'deploys' array; starting with an empty grid registry", filename));
      return;
   }

   double gridSeqField = 0;
   JsonExtractNumber(json, "gridSeq", gridSeqField);

   int liveGridIds[];
   CollectLiveGridIds(liveGridIds);

   int restoredCount = 0, droppedCount = 0, maxGridId = -1;

   for(int i = 0; i < ArraySize(deployObjs); i++)
   {
      double gridIdField;
      if(!JsonExtractNumber(deployObjs[i], "gridId", gridIdField))
         continue;
      int gridId = (int)gridIdField;

      bool isDormantField = false;
      JsonExtractBool(deployObjs[i], "isDormant", isDormantField);

      // A dormant grid legitimately has ZERO live legs by design (its
      // levels are never placed until DormantGridUpdate activates it) --
      // only drop when there are no live legs AND it isn't dormant.
      // Getting this wrong would silently discard every still-waiting
      // Distance-Aware Deployment Guard grid on every restart.
      bool hasLiveLeg = ArrayContainsInt(liveGridIds, gridId);
      if(!hasLiveLeg && !isDormantField)
      {
         droppedCount++;
         continue; // stale/already-closed grid -- do not resurrect a corpse
      }

      RestoreGridDeployFromJson(deployObjs[i]);
      maxGridId = (int)MathMax(maxGridId, gridId);
      restoredCount++;
   }

   for(int i = 0; i < ArraySize(liveGridIds); i++)
   {
      if(FindGridDeploy(liveGridIds[i]) < 0)
         LogError(StringFormat("BridgeEA: WARNING - live grid-magic position/order found for gridId %d with no matching persisted deploy (snapshot missing/deleted, or first run after upgrading). Its config (TPs, cycle target, breakeven/re-arm state) could not be recovered -- it keeps trading on its existing broker-side SL/TP but is no longer addressable via MODIFY_GRID and Zone Exhaustion re-arm will not work for it.",
                     liveGridIds[i]));
   }

   g_gridSeq = (int)MathMax(gridSeqField, maxGridId + 1);
   LogInfo(StringFormat("BridgeEA: grid-state restored - %d deploy(s) recovered, %d stale entr%s dropped, gridSeq resumed at %d",
               restoredCount, droppedCount, droppedCount == 1 ? "y" : "ies", g_gridSeq));
}

//+------------------------------------------------------------------+
//| Arms a grid as Dormant/Pending (see this file's header comment)   |
//| -- stashes everything PlaceGridLevels will need once              |
//| DormantGridUpdate activates it. No orders are submitted here.     |
//| directionBuy/outerSL are already set by RegisterGridDeploy.       |
//+------------------------------------------------------------------+
void ArmDormantGrid(int gi, double lo, double hi, double totalRiskPercent)
{
   g_gridDeploys[gi].isDormant               = true;
   g_gridDeploys[gi].dormantLower            = lo;
   g_gridDeploys[gi].dormantUpper            = hi;
   g_gridDeploys[gi].dormantTotalRiskPercent = totalRiskPercent;
   g_gridDeploys[gi].dormantTriggerWarned    = false;
}

//+------------------------------------------------------------------+
//| Activates a Dormant/Pending grid -- called by DormantGridUpdate   |
//| once price has touched its range and ADX has dropped back below   |
//| the trend threshold. Builds/submits every level exactly like an   |
//| immediately-active deploy would have (PlaceGridLevels), using the |
//| tp1/tp2/tp3 already latched on this GridDeployInfo by             |
//| RegisterGridDeploy (0 = that bucket has no fixed take-profit,     |
//| same "absent == 0" convention used everywhere else in this file). |
//+------------------------------------------------------------------+
void ActivateDormantGrid(int gi, const MqlTick &tick)
{
   g_gridDeploys[gi].isDormant = false;
   LogInfo(StringFormat("BridgeEA: grid %d (%s) activated - price reached the dormant range and ADX dropped below %.1f",
               g_gridDeploys[gi].gridId, g_gridDeploys[gi].deployId, InpRegimeAdxTrendThreshold));
   // Retire any level state left over from a previous Scalp Grid cycle
   // before PlaceGridLevels appends this cycle's. A no-op on a first
   // activation, which has nothing to retire.
   PurgeGridLevels(g_gridDeploys[gi].gridId);
   PlaceGridLevels(g_gridDeploys[gi].gridId, g_gridDeploys[gi].deployId, g_gridDeploys[gi].symbol,
                    g_gridDeploys[gi].directionBuy, g_gridDeploys[gi].dormantLower, g_gridDeploys[gi].dormantUpper,
                    g_gridDeploys[gi].gridLevels, g_gridDeploys[gi].outerSL, g_gridDeploys[gi].dormantTotalRiskPercent,
                    g_gridDeploys[gi].tp1, g_gridDeploys[gi].tp2, g_gridDeploys[gi].tp3,
                    g_gridDeploys[gi].tp1 > 0, g_gridDeploys[gi].tp2 > 0, g_gridDeploys[gi].tp3 > 0,
                    tick);
}

//+------------------------------------------------------------------+
//| Dormant/Pending grid sweep -- called every OnTick from            |
//| BridgeEA.mq5. Mirrors the bridge's own isOutside test (inverted): |
//| a grid is "touched" the instant it's no longer strictly clear of  |
//| price, i.e. bid <= upperLimit && ask >= lowerLimit. Cheap when no |
//| grid is dormant (single bool check per deploy).                   |
//+------------------------------------------------------------------+
void DormantGridUpdate()
{
   for(int gi = 0; gi < ArraySize(g_gridDeploys); gi++)
   {
      if(!g_gridDeploys[gi].isDormant)
         continue;

      string symbolName = g_gridDeploys[gi].symbol;
      MqlTick tick;
      if(!SymbolInfoTick(symbolName, tick))
         continue;

      double lower = g_gridDeploys[gi].dormantLower;
      double upper = g_gridDeploys[gi].dormantUpper;
      bool touched = (tick.bid <= upper) && (tick.ask >= lower);

      if(!touched)
      {
         // Re-arm: if price pulls back outside the range and later returns,
         // that's a fresh touch and deserves its own warning (if trend is
         // still active then too), not silence from an earlier one.
         g_gridDeploys[gi].dormantTriggerWarned = false;
         continue;
      }

      ENUM_MARKET_REGIME regime;
      double adx, atr, smaSlopePips;
      ENUM_REGIME_DIRECTION direction;
      if(!g_regimeAnalyzer.Evaluate(regime, adx, atr, smaSlopePips, direction))
         continue; // indicator not warmed up yet -- stay dormant, try again next tick

      if(adx < InpRegimeAdxTrendThreshold)
      {
         ActivateDormantGrid(gi, tick);
      }
      else if(!g_gridDeploys[gi].dormantTriggerWarned)
      {
         g_gridDeploys[gi].dormantTriggerWarned = true;
         SendGridWarning(g_gridDeploys[gi].deployId, "Grid trigger reached but trend still active", adx);
      }
   }
}

//+------------------------------------------------------------------+
//| Dormant grid trigger warning -- fired once per touch (see the     |
//| dormantTriggerWarned latch above) when price reaches a dormant    |
//| grid's range but ADX re-evaluates still trending. Best-effort,    |
//| same as every other outbound message here (SendLine no-ops        |
//| safely if the bridge link happens to be down).                    |
//+------------------------------------------------------------------+
void SendGridWarning(string deployId, string reason, double adx)
{
   string payload = StringFormat(
      "{\"deployId\":\"%s\",\"reason\":\"%s\",\"adx\":%s,\"timestamp\":%I64d}",
      JsonEscape(deployId), JsonEscape(reason), DoubleToString(adx, 2), EpochMillis());
   SendLine(BuildEnvelope("GRID_WARNING", payload));
   LogDebug(StringFormat("BridgeEA: grid %s trigger reached but trend still active (ADX %.2f)", deployId, adx));
}

//+------------------------------------------------------------------+
//| Zone Exhaustion Guard bookkeeping (see this file's header comment)|
//+------------------------------------------------------------------+
int FindGridLevel(int gridId, int level)
{
   for(int i = 0; i < ArraySize(g_gridLevels); i++)
      if(g_gridLevels[i].active && g_gridLevels[i].gridId == gridId && g_gridLevels[i].level_id == level)
         return i;
   return -1;
}

void RegisterGridLevel(int gridId, int level, double priceLevel, double lots, double legTp)
{
   int n = ArraySize(g_gridLevels);
   ArrayResize(g_gridLevels, n + 1);
   g_gridLevels[n].gridId       = gridId;
   g_gridLevels[n].level_id     = level;
   g_gridLevels[n].price_level  = priceLevel;
   g_gridLevels[n].lots          = lots;
   g_gridLevels[n].legTp          = legTp;
   g_gridLevels[n].rearm_count  = 0;
   g_gridLevels[n].max_rearms   = InpMaxZoneRearms;
   g_gridLevels[n].is_exhausted = false;
   g_gridLevels[n].active       = true;
}

//+------------------------------------------------------------------+
//| Retires every tracked level of one grid (see GridLevel.active).   |
//| Called before any re-placement of a grid's levels -- a Scalp Grid |
//| recycle, and (harmlessly, since a first activation has nothing to |
//| retire) a Dormant/Pending activation. Zone Exhaustion state is    |
//| deliberately NOT carried across: a fresh cycle is a fresh deploy  |
//| as far as the "Last Trade Trap" counter is concerned, the same    |
//| reset condition a brand-new DEPLOY_STRATEGY_X gets.               |
//+------------------------------------------------------------------+
void PurgeGridLevels(int gridId)
{
   for(int i = 0; i < ArraySize(g_gridLevels); i++)
      if(g_gridLevels[i].gridId == gridId)
         g_gridLevels[i].active = false;
}

//+------------------------------------------------------------------+
//| Resubmits one grid level's order at its original price/lots/TP -- |
//| shared by HandleZoneRearm (automatic, after a TP win) and         |
//| HandleResetZone (manual, after a trader clears is_exhausted).     |
//+------------------------------------------------------------------+
void RearmGridLevel(int gi, int li)
{
   MqlTick tick;
   if(!SymbolInfoTick(g_gridDeploys[gi].symbol, tick))
   {
      LogWarn(StringFormat("BridgeEA: grid %d level %d re-arm skipped - no tick data for %s",
                  g_gridDeploys[gi].gridId, g_gridLevels[li].level_id, g_gridDeploys[gi].symbol));
      return;
   }
   SubmitGridLevel(g_gridDeploys[gi].gridId, g_gridLevels[li].level_id, g_gridDeploys[gi].symbol, tick,
                    g_gridLevels[li].price_level, g_gridDeploys[gi].directionBuy, g_gridLevels[li].lots,
                    g_gridDeploys[gi].outerSL, g_gridLevels[li].legTp, g_gridDeploys[gi].deployId);
}

//+------------------------------------------------------------------+
//| Max Re-Arm Limit Counter & Zone Exhaustion Guard: called from      |
//| HandleGridDealTransaction on every genuine TP close (any bucket). |
//| See this file's header comment for the win-counting semantics.   |
//+------------------------------------------------------------------+
void HandleZoneRearm(int gridId, int level)
{
   int li = FindGridLevel(gridId, level);
   if(li < 0)
      return; // no tracked state for this level (e.g. it was skipped at deploy time) -- nothing to re-arm
   if(g_gridLevels[li].is_exhausted)
      return; // shouldn't happen (an exhausted level has no live order to fill) -- guard anyway

   g_gridLevels[li].rearm_count++;

   if(g_gridLevels[li].rearm_count >= g_gridLevels[li].max_rearms)
   {
      g_gridLevels[li].is_exhausted = true;
      LogInfo(StringFormat("BridgeEA: grid %d level %d ZONE EXHAUSTED after %d win(s) - no further pending orders here until a new deploy or RESET_ZONE",
                  gridId, level, g_gridLevels[li].rearm_count));
      return;
   }

   int gi = FindGridDeploy(gridId);
   if(gi < 0)
      return;
   RearmGridLevel(gi, li);
   LogInfo(StringFormat("BridgeEA: grid %d level %d re-armed (win %d/%d) after a TP fill",
               gridId, level, g_gridLevels[li].rearm_count, g_gridLevels[li].max_rearms));
}

//+------------------------------------------------------------------+
//| ACTIVATE_DORMANT_GRID handler -- the "Trade Anyway" override for  |
//| a grid the Distance-Aware Deployment Guard parked.                 |
//|                                                                    |
//| DormantGridUpdate normally waits for two things at once: price    |
//| reaching the range, AND the ADX re-check dropping back below      |
//| InpRegimeAdxTrendThreshold. This skips both, on the trader's       |
//| explicit instruction, and places every leg immediately.            |
//|                                                                    |
//| Placing legs while price is still outside the range is well-      |
//| defined: SubmitGridLevel decides market-vs-pending per level off   |
//| the live tick, so a range below price simply becomes a set of      |
//| resting limit orders -- exactly what a deploy in a Ranging market  |
//| would have produced.                                               |
//+------------------------------------------------------------------+
void HandleActivateDormantGrid(const string &payloadJson)
{
   string orderId = "";
   if(!JsonExtractString(payloadJson, "orderId", orderId) || StringLen(orderId) == 0)
   {
      LogError("BridgeEA: ACTIVATE_DORMANT_GRID missing orderId (the grid's deployId): " + payloadJson);
      return;
   }
   int gi = FindGridDeployByOrderId(orderId);
   if(gi < 0)
   {
      LogError("BridgeEA: ACTIVATE_DORMANT_GRID rejected - no grid deploy known for orderId " + orderId);
      return;
   }
   if(!g_gridDeploys[gi].isDormant)
   {
      // Already live -- activating again would place a second full set of
      // legs on top of the existing ones. Never silently double up.
      LogWarn("BridgeEA: ACTIVATE_DORMANT_GRID ignored - grid " + orderId + " is not dormant (already active)");
      return;
   }

   MqlTick tick;
   if(!SymbolInfoTick(g_gridDeploys[gi].symbol, tick))
   {
      LogError("BridgeEA: ACTIVATE_DORMANT_GRID rejected - no tick data for " + (string)g_gridDeploys[gi].symbol);
      return;
   }

   LogInfo(StringFormat("BridgeEA: ACTIVATE_DORMANT_GRID - trader override, activating dormant grid %s early (range [%s, %s], trend re-check skipped)",
               orderId,
               DoubleToString(g_gridDeploys[gi].dormantLower, (int)SymbolInfoInteger(g_gridDeploys[gi].symbol, SYMBOL_DIGITS)),
               DoubleToString(g_gridDeploys[gi].dormantUpper, (int)SymbolInfoInteger(g_gridDeploys[gi].symbol, SYMBOL_DIGITS))));
   ActivateDormantGrid(gi, tick);
}

//+------------------------------------------------------------------+
//| RESET_ZONE handler -- manually clears is_exhausted/rearm_count    |
//| for one level (payload.level given) or every exhausted level in   |
//| the named grid (payload.level omitted), and immediately resubmits |
//| a fresh order at each level actually reset -- otherwise "reset"   |
//| would just flip a flag with no order ever returning to the slot.  |
//+------------------------------------------------------------------+
void HandleResetZone(const string &payloadJson)
{
   string orderId = "";
   if(!JsonExtractString(payloadJson, "orderId", orderId) || StringLen(orderId) == 0)
   {
      LogError("BridgeEA: RESET_ZONE missing orderId (the grid's deployId): " + payloadJson);
      return;
   }
   int gi = FindGridDeployByOrderId(orderId);
   if(gi < 0)
   {
      LogError("BridgeEA: RESET_ZONE rejected - no grid deploy known for orderId " + orderId);
      return;
   }
   int gridId = g_gridDeploys[gi].gridId;

   double levelField = 0;
   bool hasLevel = JsonExtractNumber(payloadJson, "level", levelField);
   int targetLevel = hasLevel ? (int)MathRound(levelField) : -1;

   int resetCount = 0;
   for(int i = 0; i < ArraySize(g_gridLevels); i++)
   {
      // Retired entries belong to an earlier Scalp Grid cycle -- their
      // levels have no live order to return to, so re-arming one would
      // resurrect a price the current cycle isn't trading (see
      // GridLevel.active / PurgeGridLevels).
      if(!g_gridLevels[i].active)
         continue;
      if(g_gridLevels[i].gridId != gridId)
         continue;
      if(hasLevel && g_gridLevels[i].level_id != targetLevel)
         continue;
      if(!g_gridLevels[i].is_exhausted)
         continue;

      g_gridLevels[i].is_exhausted = false;
      g_gridLevels[i].rearm_count  = 0;
      RearmGridLevel(gi, i);
      resetCount++;
   }

   if(hasLevel && resetCount == 0)
      LogWarn(StringFormat("BridgeEA: RESET_ZONE - grid %d (%s) level %d was not exhausted, nothing to reset", gridId, orderId, targetLevel));
   else
      LogInfo(StringFormat("BridgeEA: RESET_ZONE - reset and re-armed %d exhausted level(s) for grid %d (%s)%s",
                  resetCount, gridId, orderId, hasLevel ? StringFormat(" [level %d only]", targetLevel) : " [all levels]"));

   // The generic ACK the app shows on send ("Zone guard reset") only means
   // the command reached this terminal -- it fires whether or not anything
   // was actually exhausted. This is the real outcome, so the app stops
   // showing the same cheerful toast for a no-op reset.
   string resultPayload = StringFormat(
      "{\"deployId\":\"%s\",\"gridId\":%d,\"level\":%d,\"resetCount\":%d,\"timestamp\":%I64d}",
      JsonEscape(orderId), gridId, targetLevel, resetCount, EpochMillis());
   SendLine(BuildEnvelope("RESET_ZONE_RESULT", resultPayload));
}

int FindGridDeployByOrderId(const string &deployId)
{
   for(int i = 0; i < ArraySize(g_gridDeploys); i++)
      if(g_gridDeploys[i].deployId == deployId)
         return i;
   return -1;
}

//+------------------------------------------------------------------+
//| TP1/TP2/TP3 bucketing -- splits [0, gridLevels) into thirds by    |
//| index, last bucket absorbing any remainder. Level price is        |
//| monotonic increasing with index (lo -> hi), independent of        |
//| direction, so a bucket's max price is always at its highest index |
//| and its min price at its lowest index.                            |
//+------------------------------------------------------------------+
// `parts` is 3 (TP1/TP2/TP3 thirds) or 4 (quarters, the last one a runner
// with no TP -- DEPLOY_STRATEGY_X.tpParts). The last bucket absorbs the
// remainder either way, so 9 levels in 4 parts split 2/2/2/3.
int GridBucketForLevel(int level, int gridLevels, int parts = 3)
{
   if(parts != 4)
      parts = 3;
   int bucketSize = MathMax(1, gridLevels / parts);
   return (int)MathMin(level / bucketSize, parts - 1);
}

void GridBucketPriceRange(int bucket, int gridLevels, double lo, double step, double &minPrice, double &maxPrice, int parts = 3)
{
   if(parts != 4)
      parts = 3;
   int bucketSize = MathMax(1, gridLevels / parts);
   int startIdx = MathMin(bucket * bucketSize, gridLevels - 1);
   int endIdx   = (bucket == parts - 1) ? (gridLevels - 1) : MathMin(bucketSize * (bucket + 1) - 1, gridLevels - 1);
   minPrice = lo + step * startIdx;
   maxPrice = lo + step * endIdx;
}

// The deploy's TP bucket count; 3 for anything unexpected (a snapshot from
// before tpParts existed restores as 0 -> 3).
int GridTpParts(int gi)
{
   if(gi < 0 || gi >= ArraySize(g_gridDeploys))
      return 3;
   return g_gridDeploys[gi].tpParts == 4 ? 4 : 3;
}

//+------------------------------------------------------------------+
//| Deal-level TRADE_UPDATE reporting for grid legs, called from      |
//| BridgeEA.mq5's OnTradeTransaction once it detects a grid magic.   |
//| No FIBL here -- Strategy X Grid has no scalp/structure/runner     |
//| split; GlobalBreakevenManager's basket-wide sweep is the only     |
//| profit-lock mechanism that applies to grid legs, and it already   |
//| covers them via IsOurMagic().                                     |
//+------------------------------------------------------------------+
void HandleGridDealTransaction(long magic, ulong dealTicket)
{
   int gridId, level;
   ParseGridMagic(magic, gridId, level);
   int gi = FindGridDeploy(gridId);
   string deployId = (gi >= 0) ? g_gridDeploys[gi].deployId : "";

   ulong  positionId     = (ulong)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);
   long   entry          = HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
   double price          = HistoryDealGetDouble(dealTicket, DEAL_PRICE);
   double volume         = HistoryDealGetDouble(dealTicket, DEAL_VOLUME);
   double dealProfit     = HistoryDealGetDouble(dealTicket, DEAL_PROFIT);
   double dealCommission = HistoryDealGetDouble(dealTicket, DEAL_COMMISSION);
   double dealSwap       = HistoryDealGetDouble(dealTicket, DEAL_SWAP);
   string label          = StringFormat("GridX-%d", level);

   if(entry == DEAL_ENTRY_IN)
   {
      long latency = TakePendingEntryLatency(magic, GetTickCount());
      SendTradeUpdate(deployId, (long)positionId, "FILLED", price, volume, label, dealProfit, dealCommission, dealSwap, latency);
   }
   else if(entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY)
   {
      bool stillOpen = PositionSelectByTicket(positionId);
      long latency = TakePendingCloseLatency((long)positionId, GetTickCount());
      SendTradeUpdate(deployId, (long)positionId, stillOpen ? "PARTIAL" : "CLOSED", price, volume, label, dealProfit, dealCommission, dealSwap, latency);

      // A genuine broker-side take-profit fill -- a stop-out (DEAL_REASON_SL)
      // or manual close (DEAL_REASON_CLIENT) never counts as a win for
      // either mechanic below.
      bool isGenuineTp = !stillOpen && HistoryDealGetInteger(dealTicket, DEAL_REASON) == DEAL_REASON_TP;

      // A Scalp Grid cycle that is already closing must not grow legs back.
      // A leg can genuinely hit its own TP in the same moment the cycle-close
      // sweep is flattening the grid; re-arming that level would put a fresh
      // pending order into a grid the EA is trying to empty, which stalls
      // GridIsEmpty until the close times out. The TP1 cascade is suppressed
      // for the same window -- moving stops and part-closing the worst legs
      // is meaningless when every leg is on its way out anyway.
      bool cycleClosing = (gi >= 0 && g_gridDeploys[gi].closingCycle);

      // Max Re-Arm Limit Counter & Zone Exhaustion Guard: ANY bucket's
      // genuine TP win counts toward this level's own re-arm cap (unlike
      // the TP1-only trigger below, this isn't gated to bucket 0).
      if(gi >= 0 && isGenuineTp && !cycleClosing)
         HandleZoneRearm(gridId, level);

      // TP1 trigger: only an actual broker-side take-profit fill on a
      // TP1-bucket leg counts -- see isGenuineTp above for why stop-outs/
      // manual closes are excluded (moving the rest of the grid to
      // breakeven and partial-closing its worst legs off the back of a
      // loss, not a win, would be wrong).
      if(gi >= 0 && isGenuineTp && !cycleClosing && GridBucketForLevel(level, g_gridDeploys[gi].gridLevels, GridTpParts(gi)) == 0)
      {
         HandleGridTp1Hit(gridId);
      }
   }
}

//+------------------------------------------------------------------+
//| Fires once per grid, the first time a TP1-bucket leg closes via a |
//| genuine broker-side take-profit fill (see the call site above).   |
//| Scoped entirely to this grid's OWN remaining legs -- never the    |
//| whole account (see the header comment for why).                  |
//+------------------------------------------------------------------+
void HandleGridTp1Hit(int gridId)
{
   int gi = FindGridDeploy(gridId);
   if(gi < 0 || g_gridDeploys[gi].tp1Triggered)
      return;
   g_gridDeploys[gi].tp1Triggered = true;

   ulong  tickets[];
   double pnlPerLot[];
   int count = CollectGridLegsRanked(gridId, tickets, pnlPerLot);
   if(count == 0)
   {
      LogInfo(StringFormat("BridgeEA: grid %d TP1 hit - no remaining legs to breakeven/partial-close", gridId));
      return;
   }

   // Breakeven sweep: only currently-winning legs, same "leave losers
   // alone" rule GlobalBreakevenManager already follows.
   for(int i = 0; i < count; i++)
   {
      if(!PositionSelectByTicket(tickets[i]))
         continue;
      if(PositionGetDouble(POSITION_PROFIT) <= 0)
         continue;
      double be = ComputeFeeInclusiveBreakeven(tickets[i]);
      if(be <= 0)
         continue;
      // Same two tests LockAllWinningLegsToBreakeven and GridBreakevenUpdate
      // apply: never hand the broker a stop on the wrong side of market, and
      // never LOOSEN a stop the Chandelier trail (or the trader) has already
      // pulled tighter than breakeven.
      string symbol = PositionGetString(POSITION_SYMBOL);
      long   type   = PositionGetInteger(POSITION_TYPE);
      double curSL  = PositionGetDouble(POSITION_SL);
      MqlTick tick;
      if(!SymbolInfoTick(symbol, tick))
         continue;
      bool reachedBreakeven = (type == POSITION_TYPE_BUY) ? (tick.bid > be) : (tick.ask < be);
      bool improves = (curSL == 0) || ((type == POSITION_TYPE_BUY) ? (be > curSL) : (be < curSL));
      if(!reachedBreakeven || !improves)
         continue;
      ModifyStopLossAsync(tickets[i], be);
   }

   // Worst-ranked partial close: CollectGridLegsRanked already sorted
   // ascending by floating P&L per lot, so the worst legs sit first.
   double pct = MathMax(0.0, MathMin(100.0, InpGridTP1ClosePct));
   int numToClose = (int)MathCeil(count * pct / 100.0);
   numToClose = MathMin(numToClose, count);

   int closed = 0;
   for(int i = 0; i < numToClose; i++)
   {
      if(ClosePositionAsync(tickets[i]))
         closed++;
   }
   LogInfo(StringFormat("BridgeEA: grid %d TP1 hit - breakeven applied to winning legs, closing %d of %d remaining leg(s) (worst P&L/lot first, %.1f%%)",
               gridId, closed, count, pct));
}

//+------------------------------------------------------------------+
//| Collects a grid's remaining open legs and ranks them ascending by |
//| floating P&L per lot (worst first; simple insertion sort, grid    |
//| sizes are capped by InpMaxGridLevels). Shared by HandleGridTp1Hit |
//| and RunnerIsolationUpdate so both always agree on what "worst"    |
//| means. Returns the leg count.                                     |
//+------------------------------------------------------------------+
int CollectGridLegsRanked(int gridId, ulong &tickets[], double &pnlPerLot[])
{
   ArrayResize(tickets, 0);
   ArrayResize(pnlPerLot, 0);
   int count = 0;
   int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      long magic = (long)PositionGetInteger(POSITION_MAGIC);
      if(!MagicInGrid(magic, gridId))
         continue;

      double volume = PositionGetDouble(POSITION_VOLUME);
      if(volume <= 0)
         continue;

      ArrayResize(tickets, count + 1);
      ArrayResize(pnlPerLot, count + 1);
      tickets[count]    = ticket;
      pnlPerLot[count] = PositionGetDouble(POSITION_PROFIT) / volume;
      count++;
   }

   for(int i = 1; i < count; i++)
   {
      ulong  ticketKey = tickets[i];
      double pnlKey     = pnlPerLot[i];
      int j = i - 1;
      while(j >= 0 && pnlPerLot[j] > pnlKey)
      {
         tickets[j + 1]    = tickets[j];
         pnlPerLot[j + 1] = pnlPerLot[j];
         j--;
      }
      tickets[j + 1]    = ticketKey;
      pnlPerLot[j + 1] = pnlKey;
   }
   return count;
}

//+------------------------------------------------------------------+
//| SET_RUNNER_ISOLATION handler -- arms/disarms the per-grid standing |
//| rule (see the wire-format comment at the top of this file).       |
//+------------------------------------------------------------------+
void HandleSetRunnerIsolation(const string &payloadJson)
{
   bool enabled;
   if(!JsonExtractBool(payloadJson, "enabled", enabled))
   {
      LogError("BridgeEA: SET_RUNNER_ISOLATION missing enabled flag: " + payloadJson);
      return;
   }
   string orderId = "";
   if(!JsonExtractString(payloadJson, "orderId", orderId) || StringLen(orderId) == 0)
   {
      LogError("BridgeEA: SET_RUNNER_ISOLATION missing orderId (the grid's deployId): " + payloadJson);
      return;
   }
   int gi = FindGridDeployByOrderId(orderId);
   if(gi < 0)
   {
      LogError("BridgeEA: SET_RUNNER_ISOLATION rejected - no grid deploy known for orderId " + orderId);
      return;
   }
   g_gridDeploys[gi].runnerIsolation = enabled;
   LogInfo(StringFormat("BridgeEA: Runner Isolation %s for grid %d (%s)",
               enabled ? "ENABLED" : "disabled", g_gridDeploys[gi].gridId, orderId));
}

//+------------------------------------------------------------------+
//| SET_GRID_RUN_MODE handler -- the "Let it run" control. Changes how |
//| ONE live grid's cycle is allowed to end (see the wire-format       |
//| comment at the top of this file):                                  |
//|                                                                    |
//|   giveBackEnabled=false -- suspend this grid's give-back lock, so  |
//|     the cycle runs on to cycleTargetMoney or the outer SL instead  |
//|     of banking a percentage off the peak. Held as a flag rather    |
//|     than by zeroing trailGiveBackPct, so re-enabling restores the  |
//|     trader's original percent rather than a guess at it.           |
//|                                                                    |
//|   trailingStop -- arm or disarm the Chandelier ATR trail for this  |
//|     deployId. Armed, whatever legs are open get a stop that only   |
//|     ever tightens; disarmed, they keep the stop they already have  |
//|     and simply stop being tightened further.                       |
//|                                                                    |
//|     The disarm was previously refused, on the reasoning that it    |
//|     would mean "silently WIDENING a stop that is already           |
//|     protecting live money" -- but ceasing to tighten is not        |
//|     widening (see DisarmTrailingForDeploy in BridgeEA.mq5). With   |
//|     no disarm at all, a trail armed once kept re-pricing a grid's  |
//|     stops for the rest of that grid's life with no way to stop it. |
//+------------------------------------------------------------------+
void HandleSetGridRunMode(const string &payloadJson)
{
   string orderId = "";
   if(!JsonExtractString(payloadJson, "orderId", orderId) || StringLen(orderId) == 0)
   {
      LogError("BridgeEA: SET_GRID_RUN_MODE missing orderId (the grid's deployId): " + payloadJson);
      return;
   }
   bool giveBackEnabled;
   if(!JsonExtractBool(payloadJson, "giveBackEnabled", giveBackEnabled))
   {
      LogError("BridgeEA: SET_GRID_RUN_MODE missing giveBackEnabled flag: " + payloadJson);
      return;
   }
   bool trailingStop;
   if(!JsonExtractBool(payloadJson, "trailingStop", trailingStop))
   {
      LogError("BridgeEA: SET_GRID_RUN_MODE missing trailingStop flag: " + payloadJson);
      return;
   }
   int gi = FindGridDeployByOrderId(orderId);
   if(gi < 0)
   {
      LogError("BridgeEA: SET_GRID_RUN_MODE rejected - no grid deploy known for orderId " + orderId);
      return;
   }

   g_gridDeploys[gi].giveBackSuspended = !giveBackEnabled;
   // Clear the floor's one-shot log guard too: re-enabling the lock starts a
   // fresh question of whether the floor holds it back, and the trader should
   // see that answered rather than silenced by a guard set before they
   // touched anything.
   if(giveBackEnabled)
      g_gridDeploys[gi].giveBackFloorLogged = false;

   if(trailingStop)
      ArmTrailingForDeploy(orderId);
   else
      DisarmTrailingForDeploy(orderId);

   LogInfo(StringFormat("BridgeEA: grid %d (%s) run mode set - give-back lock %s, Chandelier trail %s",
               g_gridDeploys[gi].gridId, orderId,
               giveBackEnabled ? "ACTIVE" : "SUSPENDED (running to target or the outer SL)",
               trailingStop ? "armed" : "off"));
}

//+------------------------------------------------------------------+
//| MODIFY_GRID handler -- edits a live grid in place: the shared      |
//| outer stop, the TP1/TP2/TP3 bucket prices, and the size of        |
//| individual resting legs.                                           |
//|                                                                    |
//| ORDER OF OPERATIONS IS LOad-BEARING. This EA's own records are     |
//| written BEFORE any broker request, because four separate paths     |
//| replay them and would otherwise resurrect the old geometry:        |
//|   - RearmGridLevel (after a TP win, and via RESET_ZONE) resubmits  |
//|     from g_gridDeploys[].outerSL and g_gridLevels[].legTp;         |
//|   - ActivateDormantGrid places a dormant ladder from .outerSL and  |
//|     .tp1/.tp2/.tp3;                                                |
//|   - RecycleGrid's non-recenter branch reconstructs lo/hi FROM      |
//|     outerSL + cycleSlOffset, so a stale offset would translate the |
//|     whole ladder by the SL delta -- the grid would silently move;  |
//|   - queued Staggered/TWAP slices carry their own sl/tp snapshot.   |
//|                                                                    |
//| A modify racing a fill is handled by construction: the pending     |
//| sweep misses a leg that just filled, and the position sweep        |
//| catches it, so the leg is covered whichever side of the race it    |
//| lands on.                                                          |
//+------------------------------------------------------------------+
void HandleModifyGrid(const string &payloadJson)
{
   string orderId = "";
   if(!JsonExtractString(payloadJson, "orderId", orderId) || StringLen(orderId) == 0)
   {
      LogError("BridgeEA: MODIFY_GRID missing orderId (the grid's deployId): " + payloadJson);
      return;
   }

   int gi = FindGridDeployByOrderId(orderId);
   if(gi < 0)
   {
      // Also the case where no grid-state snapshot existed to restore this
      // deploy from on the last OnInit (first run after upgrading, snapshot
      // deleted, or a crash before the first periodic save) -- see
      // RestoreGridState. Refuse rather than half-apply.
      LogError("BridgeEA: MODIFY_GRID rejected - no grid deploy known for orderId " + orderId);
      return;
   }

   if(g_emergencyHalt)
   {
      LogError("BridgeEA: MODIFY_GRID rejected - equity kill-switch is latched");
      return;
   }

   // A cycle mid-close has already ordered every leg down (BeginGridCycleClose),
   // all via OrderSendAsync and all still in flight. Anything written here
   // would be overwritten by RecycleGrid moments later, and the pending
   // sweep would race those cancellations.
   // No GRID_WARNING here: the app only attaches warnings to deploys sitting
   // in its pending list, and a grid closing a cycle is live rather than
   // parked, so the broadcast would be dropped on arrival. The log is the
   // record. A narrow race in practice -- a cycle closes within seconds --
   // and the trader's next BASKET_STATUS shows the grid unchanged.
   if(g_gridDeploys[gi].closingCycle)
   {
      LogError("BridgeEA: MODIFY_GRID rejected - grid " + orderId + " is closing its cycle");
      return;
   }

   string symbolName = g_gridDeploys[gi].symbol;
   bool   isBuySide  = g_gridDeploys[gi].directionBuy;

   double newSL;
   bool   hasNewSL = JsonExtractNumber(payloadJson, "outerSL", newSL);
   if(hasNewSL)
   {
      if(newSL <= 0)
      {
         // Same stance MODIFY_SL_TP takes: a stop can be moved, never
         // cleared (CLAUDE.md -- no order without a Stop Loss).
         LogError("BridgeEA: MODIFY_GRID rejected - outerSL must be positive (a grid's stop cannot be cleared)");
         return;
      }

      double lo, hi;
      // Bounds of the ladder as it will be AFTER any legPrices moves in this
      // same command -- otherwise tightening the spacing and raising the stop
      // together would be refused against legs that are about to move.
      if(GridLadderBoundsAfterMoves(gi, payloadJson, lo, hi))
      {
         // One stop shared by the whole ladder can only ever be valid on one
         // side of it, so it must clear EVERY leg, not just the nearest --
         // the same invariant HandleDeployStrategyX enforces at deploy time.
         if(isBuySide && newSL >= lo)
         {
            LogError(StringFormat("BridgeEA: MODIFY_GRID rejected - outerSL %s must be below the entire BUY ladder (lowest leg %s)",
                        DoubleToString(newSL, _Digits), DoubleToString(lo, _Digits)));
            return;
         }
         if(!isBuySide && newSL <= hi)
         {
            LogError(StringFormat("BridgeEA: MODIFY_GRID rejected - outerSL %s must be above the entire SELL ladder (highest leg %s)",
                        DoubleToString(newSL, _Digits), DoubleToString(hi, _Digits)));
            return;
         }
      }
   }

   double newTp[3];
   bool   hasNewTp[3];
   hasNewTp[0] = JsonExtractNumber(payloadJson, "tp1", newTp[0]);
   hasNewTp[1] = JsonExtractNumber(payloadJson, "tp2", newTp[1]);
   hasNewTp[2] = JsonExtractNumber(payloadJson, "tp3", newTp[2]);
   for(int b = 0; b < 3; b++)
   {
      if(!hasNewTp[b])
         continue;
      if(newTp[b] < 0)
      {
         LogError("BridgeEA: MODIFY_GRID rejected - take profit prices must be zero (clear) or a positive price");
         return;
      }
      // 0 clears the bucket, so only a real price has a side to check.
      if(newTp[b] > 0)
         newTp[b] = NormalizePrice(symbolName, newTp[b]);
   }

   //--- Records first (see this function's header comment) ---------------
   if(hasNewSL)
   {
      double lo, hi;
      bool   haveBounds = GridLadderBounds(gi, lo, hi);
      g_gridDeploys[gi].outerSL = NormalizePrice(symbolName, newSL);
      if(haveBounds)
      {
         // cycleSlOffset is |outerSL - far edge| (see ArmGridProfitCycle).
         // Recomputed against the SAME far edge the deploy used, so a
         // recycle reproduces this stop rather than the original one.
         // cycleWidth is untouched: only the stop moved, not the ladder.
         g_gridDeploys[gi].cycleSlOffset = isBuySide ? MathAbs(lo - g_gridDeploys[gi].outerSL)
                                                      : MathAbs(g_gridDeploys[gi].outerSL - hi);
      }
   }
   for(int b = 0; b < 3; b++)
   {
      if(!hasNewTp[b])
         continue;
      if(b == 0)      g_gridDeploys[gi].tp1 = newTp[0];
      else if(b == 1) g_gridDeploys[gi].tp2 = newTp[1];
      else            g_gridDeploys[gi].tp3 = newTp[2];
   }

   int gridId     = g_gridDeploys[gi].gridId;
   int gridLevels = g_gridDeploys[gi].gridLevels;

   // Re-bucket every tracked level's TP, including exhausted ones: they have
   // no live order, but a later RESET_ZONE re-arms them from this record and
   // must use the new prices. Deliberately does NOT clear is_exhausted --
   // that is RESET_ZONE's job, and re-opening zones the guard closed would
   // be a silent substitution nobody asked for.
   if(hasNewTp[0] || hasNewTp[1] || hasNewTp[2])
   {
      for(int li = 0; li < ArraySize(g_gridLevels); li++)
      {
         if(!g_gridLevels[li].active || g_gridLevels[li].gridId != gridId)
            continue;
         g_gridLevels[li].legTp = GridTpForLevel(gi, g_gridLevels[li].level_id, gridLevels);
      }
   }

   // Un-submitted Staggered/TWAP slices carry their own sl/tp snapshot taken
   // when they were queued -- without this the next drip would enter at the
   // stop this command just replaced.
   if(hasNewSL || hasNewTp[0] || hasNewTp[1] || hasNewTp[2])
   {
      for(int qi = 0; qi < ArraySize(g_staggerQueues); qi++)
      {
         if(!g_staggerQueues[qi].active || g_staggerQueues[qi].gridId != gridId)
            continue;
         if(hasNewSL)
            g_staggerQueues[qi].sl = g_gridDeploys[gi].outerSL;
         g_staggerQueues[qi].tp = GridTpForLevel(gi, g_staggerQueues[qi].level, gridLevels);
      }
   }

   //--- Leg resizes (cancel + confirmed re-place) -------------------------
   int queuedResizes = QueueGridLegResizes(gi, payloadJson);

   //--- Leg re-pricing (spacing) -- after resizes, so a level being both ---
   //--- resized and moved only updates the record the re-place reads ----
   int repriced = RepriceGridLegs(gi, payloadJson);

   //--- Dormant grids stop here: nothing is on the book to modify ---------
   if(g_gridDeploys[gi].isDormant)
   {
      LogInfo(StringFormat("BridgeEA: MODIFY_GRID applied to DORMANT grid %d (%s) - stored ladder updated, takes effect on activation",
                  gridId, orderId));
      return;
   }

   //--- Broker-side: resting legs, then filled ones -----------------------
   int pendingsModified = 0;
   int legsModified     = 0;

   if(hasNewSL || hasNewTp[0] || hasNewTp[1] || hasNewTp[2])
   {
      int totalOrders = OrdersTotal();
      for(int i = 0; i < totalOrders; i++)
      {
         ulong ticket = OrderGetTicket(i);
         if(ticket == 0)
            continue;
         long magic = (long)OrderGetInteger(ORDER_MAGIC);
         if(!IsGridMagic(magic))
            continue;
         int orderGridId, orderLevel;
         ParseGridMagic(magic, orderGridId, orderLevel);
         if(orderGridId != gridId)
            continue;

         double legTp = GridTpForLevel(gi, orderLevel, gridLevels);
         if(ModifyPendingOrderStops(ticket, g_gridDeploys[gi].outerSL, hasNewSL, legTp, true))
            pendingsModified++;
      }

      int totalPositions = PositionsTotal();
      for(int i = 0; i < totalPositions; i++)
      {
         ulong ticket = PositionGetTicket(i);
         if(ticket == 0)
            continue;
         long magic = (long)PositionGetInteger(POSITION_MAGIC);
         if(!IsGridMagic(magic))
            continue;
         int legGridId, legLevel;
         ParseGridMagic(magic, legGridId, legLevel);
         if(legGridId != gridId)
            continue;

         // The filled half of the shared stop. This is what makes widening
         // it cost more than it looks: these legs are already exposed.
         double legTp = GridTpForLevel(gi, legLevel, gridLevels);
         ModifySlTpAsync(ticket, g_gridDeploys[gi].outerSL, hasNewSL, legTp, true);
         legsModified++;
      }
   }

   LogInfo(StringFormat("BridgeEA: MODIFY_GRID applied to grid %d (%s) - %d pending, %d open leg(s), %d resize(s) queued, %d leg(s) re-priced",
               gridId, orderId, pendingsModified, legsModified, queuedResizes, repriced));
}

//+------------------------------------------------------------------+
//| MODIFY_GRID leg re-pricing -- widens/narrows an existing grid's    |
//| spacing by moving individual RESTING legs to new entry prices.    |
//|                                                                    |
//| Unlike a resize this needs no cancel/re-place: TRADE_ACTION_MODIFY |
//| changes a pending order's price in place and keeps its ticket.    |
//| Filled legs are skipped (an entry that already happened cannot be |
//| moved). Every level is validated independently and a bad one is   |
//| skipped with a log line rather than failing the whole command:    |
//|   - it must stay on the entry side of the shared outer stop;      |
//|   - legs are always LIMIT orders (SubmitGridLevel), so a BUY leg   |
//|     must stay below the ask and a SELL leg above the bid -- a     |
//|     price across the market would be an instant fill, not a       |
//|     spacing change;                                                |
//|   - the stop must stay outside the broker's stops level of it.    |
//|                                                                    |
//| g_gridLevels[].price_level is written first, for the same reason  |
//| HandleModifyGrid writes records first: re-arms, zone resets and   |
//| queued resizes all re-place from it. cycleWidth/cycleSlOffset are |
//| then recomputed so a Scalp Grid recycle rebuilds at the new width. |
//| (A recycle re-spaces evenly across that width -- custom uneven    |
//| spacing lasts for the current cycle only.)                        |
//| Returns how many legs were re-priced (record and/or broker).      |
//+------------------------------------------------------------------+
int RepriceGridLegs(int gi, const string &payloadJson)
{
   string entries[];
   if(!JsonExtractObjectArray(payloadJson, "legPrices", entries))
      return 0;

   int    gridId     = g_gridDeploys[gi].gridId;
   int    gridLevels = g_gridDeploys[gi].gridLevels;
   string symbolName = g_gridDeploys[gi].symbol;
   bool   isBuySide  = g_gridDeploys[gi].directionBuy;
   double outerSL    = g_gridDeploys[gi].outerSL;

   if(g_gridDeploys[gi].isDormant)
   {
      // A parked grid has no per-level records yet -- its ladder is only a
      // range until activation lays it out evenly. Nothing to move.
      LogWarn(StringFormat("BridgeEA: MODIFY_GRID legPrices skipped - grid %d is DORMANT (no legs placed yet)", gridId));
      return 0;
   }

   MqlTick tick;
   if(!SymbolInfoTick(symbolName, tick))
   {
      LogWarn(StringFormat("BridgeEA: MODIFY_GRID legPrices skipped - no tick data for %s", symbolName));
      return 0;
   }
   double point      = SymbolInfoDouble(symbolName, SYMBOL_POINT);
   long   stopsLevel = SymbolInfoInteger(symbolName, SYMBOL_TRADE_STOPS_LEVEL);
   double minDist    = (stopsLevel > 0 && point > 0) ? stopsLevel * point : 0;
   int    digits     = (int)SymbolInfoInteger(symbolName, SYMBOL_DIGITS);

   int done = 0;
   for(int e = 0; e < ArraySize(entries); e++)
   {
      double levelValue, priceValue;
      if(!JsonExtractNumber(entries[e], "level", levelValue) ||
         !JsonExtractNumber(entries[e], "price", priceValue))
      {
         LogError("BridgeEA: MODIFY_GRID legPrices entry missing level/price: " + (string)entries[e]);
         continue;
      }
      int level = (int)levelValue;
      if(level < 0 || level >= gridLevels)
      {
         LogWarn(StringFormat("BridgeEA: MODIFY_GRID re-price skipped - level %d is outside grid %d's %d level(s)",
                     level, gridId, gridLevels));
         continue;
      }
      double price = NormalizePrice(symbolName, priceValue);
      if(price <= 0)
      {
         LogWarn(StringFormat("BridgeEA: MODIFY_GRID re-price skipped - level %d price must be positive", level));
         continue;
      }

      if(isBuySide ? (price <= outerSL + minDist) : (price >= outerSL - minDist))
      {
         LogWarn(StringFormat("BridgeEA: MODIFY_GRID re-price skipped - level %d price %s is not on the entry side of the outer stop %s",
                     level, DoubleToString(price, digits), DoubleToString(outerSL, digits)));
         continue;
      }
      if(isBuySide ? (price >= tick.ask - minDist) : (price <= tick.bid + minDist))
      {
         LogWarn(StringFormat("BridgeEA: MODIFY_GRID re-price skipped - level %d price %s is across the market (a %s LIMIT must rest %s price)",
                     level, DoubleToString(price, digits), isBuySide ? "BUY" : "SELL", isBuySide ? "below" : "above"));
         continue;
      }

      int li = FindGridLevel(gridId, level);
      if(li < 0)
      {
         LogWarn(StringFormat("BridgeEA: MODIFY_GRID re-price skipped - grid %d level %d is not tracked", gridId, level));
         continue;
      }

      ulong ticket = FindGridPendingTicket(gridId, level);
      bool resizing = false;
      for(int r = 0; r < ArraySize(g_gridResizes); r++)
      {
         if(g_gridResizes[r].active && g_gridResizes[r].gridId == gridId && g_gridResizes[r].level == level)
         {
            resizing = true;
            break;
         }
      }

      if(ticket == 0 && !resizing)
      {
         // Filled (or exhausted): the entry already happened. Still update
         // the record so a later re-arm at this level uses the new price --
         // but only if the level is exhausted/idle, never under a live fill,
         // where it would silently re-arm somewhere the trader didn't see.
         if(!g_gridLevels[li].is_exhausted)
         {
            LogWarn(StringFormat("BridgeEA: MODIFY_GRID re-price skipped - grid %d level %d has already filled", gridId, level));
            continue;
         }
      }

      // Record first (see header).
      g_gridLevels[li].price_level = price;

      if(ticket != 0 && !resizing)
      {
         if(!OrderSelect(ticket))
         {
            LogDebug(StringFormat("BridgeEA: MODIFY_GRID re-price - order #%I64u not selectable, err=%d", ticket, GetLastError()));
            continue;
         }
         MqlTradeRequest req;
         MqlTradeResult  res;
         ZeroMemory(req);
         ZeroMemory(res);
         req.action     = TRADE_ACTION_MODIFY;
         req.order      = ticket;
         req.symbol     = symbolName;
         req.price      = price;
         req.sl         = OrderGetDouble(ORDER_SL);
         req.tp         = OrderGetDouble(ORDER_TP);
         req.type_time  = (ENUM_ORDER_TYPE_TIME)OrderGetInteger(ORDER_TYPE_TIME);
         req.expiration = (datetime)OrderGetInteger(ORDER_TIME_EXPIRATION);
         if(!OrderSendAsync(req, res))
         {
            LogError(StringFormat("BridgeEA: MODIFY_GRID re-price submit failed for #%I64u, err=%d retcode=%d",
                                ticket, GetLastError(), res.retcode));
            continue;
         }
      }
      done++;
   }

   if(done > 0)
   {
      double lo, hi;
      if(GridLadderBounds(gi, lo, hi))
      {
         g_gridDeploys[gi].cycleWidth    = MathAbs(hi - lo);
         g_gridDeploys[gi].cycleSlOffset = isBuySide ? MathAbs(lo - outerSL) : MathAbs(outerSL - hi);
      }
   }
   return done;
}

//+------------------------------------------------------------------+
//| MODIFY_GRID leg resizing (see the GridResize struct's comment).    |
//| Parses `legVolumes`, cancels each named leg, and queues a          |
//| re-place that fires only once the cancel is CONFIRMED.             |
//| Returns how many resizes were queued.                              |
//+------------------------------------------------------------------+
int QueueGridLegResizes(int gi, const string &payloadJson)
{
   string entries[];
   if(!JsonExtractObjectArray(payloadJson, "legVolumes", entries))
      return 0;

   int gridId     = g_gridDeploys[gi].gridId;
   int gridLevels = g_gridDeploys[gi].gridLevels;
   string symbolName = g_gridDeploys[gi].symbol;
   int queued = 0;

   for(int e = 0; e < ArraySize(entries); e++)
   {
      double levelValue, volumeValue;
      if(!JsonExtractNumber(entries[e], "level", levelValue) ||
         !JsonExtractNumber(entries[e], "volume", volumeValue))
      {
         LogError("BridgeEA: MODIFY_GRID legVolumes entry missing level/volume: " + (string)entries[e]);
         continue;
      }

      int level = (int)levelValue;
      // Validated against this grid's OWN level count, not the schema's
      // ceiling -- InpMaxGridLevels is stricter, and a level beyond the
      // ladder names no leg at all.
      if(level < 0 || level >= gridLevels)
      {
         LogWarn(StringFormat("BridgeEA: MODIFY_GRID resize skipped - level %d is outside grid %d's %d level(s)",
                     level, gridId, gridLevels));
         continue;
      }

      // Same normalization and hard cap PlaceGridLevels applies, so a resize
      // can never put a leg somewhere a fresh deploy could not.
      double lots = NormalizeVolume(symbolName, ApplyLotCap(volumeValue));
      if(lots <= 0)
      {
         LogWarn(StringFormat("BridgeEA: MODIFY_GRID resize skipped - level %d volume %s is below the broker minimum",
                     level, DoubleToString(volumeValue, 2)));
         continue;
      }

      // Find the resting order for this level. A level that has already
      // filled has no order to resize -- MT5 cannot change a live position's
      // volume, and pretending otherwise by closing part of it would be a
      // different operation than the one requested (that is SCALE_OUT).
      ulong ticket = FindGridPendingTicket(gridId, level);
      if(ticket == 0)
      {
         LogWarn(StringFormat("BridgeEA: MODIFY_GRID resize skipped - grid %d level %d has no resting order (filled or exhausted)",
                     gridId, level));
         continue;
      }

      MqlTradeRequest req;
      MqlTradeResult  res;
      ZeroMemory(req);
      ZeroMemory(res);
      req.action = TRADE_ACTION_REMOVE;
      req.order  = ticket;
      if(!OrderSendAsync(req, res))
      {
         LogError(StringFormat("BridgeEA: MODIFY_GRID resize cancel failed for #%I64u, err=%d retcode=%d",
                             ticket, GetLastError(), res.retcode));
         continue;
      }

      int n = ArraySize(g_gridResizes);
      ArrayResize(g_gridResizes, n + 1);
      g_gridResizes[n].active    = true;
      g_gridResizes[n].gridId    = gridId;
      g_gridResizes[n].level     = level;
      g_gridResizes[n].newLots   = lots;
      g_gridResizes[n].oldTicket = ticket;
      g_gridResizes[n].queuedAt  = TimeCurrent();
      queued++;
   }

   return queued;
}

//+------------------------------------------------------------------+
//| The resting order ticket for one grid level, or 0 if that level   |
//| has nothing on the book right now.                                 |
//+------------------------------------------------------------------+
ulong FindGridPendingTicket(int gridId, int level)
{
   int total = OrdersTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0)
         continue;
      long magic = (long)OrderGetInteger(ORDER_MAGIC);
      if(!IsGridMagic(magic))
         continue;
      int orderGridId, orderLevel;
      ParseGridMagic(magic, orderGridId, orderLevel);
      if(orderGridId == gridId && orderLevel == level)
         return ticket;
   }
   return 0;
}

//+------------------------------------------------------------------+
//| Drains the resize queue, called from OnTick alongside              |
//| StaggeredQueueUpdate.                                              |
//|                                                                    |
//| The whole reason this is a queue rather than two back-to-back      |
//| calls: TRADE_ACTION_REMOVE goes out via OrderSendAsync, which      |
//| returns long before the server has acted. Submitting the           |
//| replacement immediately would risk two live orders on one magic    |
//| (or a rejected replace against a level that still has one). So the |
//| re-place waits until the old ticket is verifiably gone.            |
//|                                                                    |
//| g_gridLevels[].lots is written only once the replacement is        |
//| actually submitted -- if the broker refuses it, the record keeps   |
//| the old size so a later zone re-arm restores the intended leg      |
//| rather than perpetuating a size that never existed.                |
//+------------------------------------------------------------------+
void GridResizeQueueUpdate()
{
   for(int i = 0; i < ArraySize(g_gridResizes); i++)
   {
      if(!g_gridResizes[i].active)
         continue;

      // Cancel not confirmed yet -- wait, unless it has taken so long that
      // something is clearly wrong. Same never-loop-forever stance
      // InpGridCycleCloseTimeoutSec takes on the cycle-close retry.
      if(OrderSelect(g_gridResizes[i].oldTicket))
      {
         if(TimeCurrent() - g_gridResizes[i].queuedAt > InpGridCycleCloseTimeoutSec)
         {
            g_gridResizes[i].active = false;
            LogWarn(StringFormat("BridgeEA: MODIFY_GRID resize for grid %d level %d GIVEN UP - order #%I64u still live after %ds, leg keeps its original size",
                        g_gridResizes[i].gridId, g_gridResizes[i].level, g_gridResizes[i].oldTicket,
                        InpGridCycleCloseTimeoutSec));
         }
         continue;
      }

      g_gridResizes[i].active = false;

      int gi = FindGridDeploy(g_gridResizes[i].gridId);
      if(gi < 0)
         continue; // deploy vanished between queueing and now -- nothing to re-place into

      // A cycle that started closing while this was queued is tearing every
      // leg down; adding one back would fight it.
      if(g_gridDeploys[gi].closingCycle)
      {
         LogInfo(StringFormat("BridgeEA: MODIFY_GRID resize for grid %d level %d dropped - the cycle began closing",
                     g_gridResizes[i].gridId, g_gridResizes[i].level));
         continue;
      }

      int li = FindGridLevel(g_gridResizes[i].gridId, g_gridResizes[i].level);
      if(li < 0)
      {
         LogInfo(StringFormat("BridgeEA: MODIFY_GRID resize for grid %d level %d dropped - no tracked level state",
                     g_gridResizes[i].gridId, g_gridResizes[i].level));
         continue;
      }

      MqlTick tick;
      if(!SymbolInfoTick(g_gridDeploys[gi].symbol, tick))
      {
         LogError(StringFormat("BridgeEA: MODIFY_GRID resize for grid %d level %d dropped - no tick data for %s; the leg is now MISSING from the ladder",
                     g_gridResizes[i].gridId, g_gridResizes[i].level, g_gridDeploys[gi].symbol));
         continue;
      }

      double legTp = GridTpForLevel(gi, g_gridResizes[i].level, g_gridDeploys[gi].gridLevels);
      if(SubmitGridLevel(g_gridResizes[i].gridId, g_gridResizes[i].level, g_gridDeploys[gi].symbol, tick,
                          g_gridLevels[li].price_level, g_gridDeploys[gi].directionBuy, g_gridResizes[i].newLots,
                          g_gridDeploys[gi].outerSL, legTp, g_gridDeploys[gi].deployId))
      {
         g_gridLevels[li].lots = g_gridResizes[i].newLots;
         g_gridLevels[li].legTp = legTp;
         LogInfo(StringFormat("BridgeEA: MODIFY_GRID resized grid %d level %d to %s lots",
                     g_gridResizes[i].gridId, g_gridResizes[i].level, DoubleToString(g_gridResizes[i].newLots, 2)));
      }
      else
      {
         // Loudly: the ladder is one leg short until a re-arm or redeploy.
         LogError(StringFormat("BridgeEA: MODIFY_GRID resize FAILED to re-place grid %d level %d - the leg is now MISSING from the ladder (original size %s kept in state)",
                     g_gridResizes[i].gridId, g_gridResizes[i].level, DoubleToString(g_gridLevels[li].lots, 2)));
      }
   }
}

//+------------------------------------------------------------------+
//| The price span a grid's legs actually occupy, which is what a      |
//| shared stop has to clear. Uses the tracked level prices (they      |
//| survive fills, unlike the orders themselves) and falls back to the |
//| dormant range for a grid that has never placed anything.           |
//| Returns false when neither is known.                               |
//+------------------------------------------------------------------+
bool GridLadderBounds(int gi, double &lo, double &hi)
{
   bool found = false;
   int gridId = g_gridDeploys[gi].gridId;
   for(int i = 0; i < ArraySize(g_gridLevels); i++)
   {
      if(!g_gridLevels[i].active || g_gridLevels[i].gridId != gridId)
         continue;
      double price = g_gridLevels[i].price_level;
      if(!found)
      {
         lo = price;
         hi = price;
         found = true;
         continue;
      }
      if(price < lo) lo = price;
      if(price > hi) hi = price;
   }
   if(found)
      return true;

   if(g_gridDeploys[gi].isDormant && g_gridDeploys[gi].dormantUpper > 0)
   {
      lo = g_gridDeploys[gi].dormantLower;
      hi = g_gridDeploys[gi].dormantUpper;
      return true;
   }
   return false;
}

//+------------------------------------------------------------------+
//| GridLadderBounds, but with any MODIFY_GRID `legPrices` entries     |
//| substituted for the levels they name. Only resting levels can     |
//| actually move (RepriceGridLegs skips filled ones), but using the   |
//| requested price here is safe: a filled level's move is skipped, and |
//| RepriceGridLegs re-checks every moved leg against the final stop. |
//+------------------------------------------------------------------+
bool GridLadderBoundsAfterMoves(int gi, const string &payloadJson, double &lo, double &hi)
{
   string entries[];
   if(!JsonExtractObjectArray(payloadJson, "legPrices", entries) || ArraySize(entries) == 0)
      return GridLadderBounds(gi, lo, hi);

   int    gridId = g_gridDeploys[gi].gridId;
   bool   found  = false;
   for(int i = 0; i < ArraySize(g_gridLevels); i++)
   {
      if(!g_gridLevels[i].active || g_gridLevels[i].gridId != gridId)
         continue;
      double price = g_gridLevels[i].price_level;
      bool   filled = (FindGridPendingTicket(gridId, g_gridLevels[i].level_id) == 0 && !g_gridLevels[i].is_exhausted);
      if(!filled)
      {
         for(int e = 0; e < ArraySize(entries); e++)
         {
            double levelValue, priceValue;
            if(JsonExtractNumber(entries[e], "level", levelValue) &&
               JsonExtractNumber(entries[e], "price", priceValue) &&
               (int)levelValue == g_gridLevels[i].level_id && priceValue > 0)
            {
               price = priceValue;
               break;
            }
         }
      }
      if(!found)
      {
         lo = price;
         hi = price;
         found = true;
         continue;
      }
      if(price < lo) lo = price;
      if(price > hi) hi = price;
   }
   if(found)
      return true;
   return GridLadderBounds(gi, lo, hi);
}

//+------------------------------------------------------------------+
//| This grid's current TP price for one level's bucket (0 = none),   |
//| read from the deploy record so it always reflects the latest      |
//| MODIFY_GRID rather than whatever the deploy shipped with.         |
//+------------------------------------------------------------------+
double GridTpForLevel(int gi, int level, int gridLevels)
{
   int bucket = GridBucketForLevel(level, gridLevels, GridTpParts(gi));
   if(bucket == 0) return g_gridDeploys[gi].tp1;
   if(bucket == 1) return g_gridDeploys[gi].tp2;
   if(bucket == 2) return g_gridDeploys[gi].tp3;
   return 0; // the 4th part of a tpParts=4 grid: a runner, never a fixed TP
}

//+------------------------------------------------------------------+
//| Runner Isolation standing-rule sweep, called from OnTimer's       |
//| periodic block in BridgeEA.mq5 alongside the BasketManager rules. |
//+------------------------------------------------------------------+
void RunnerIsolationUpdate()
{
   for(int gi = 0; gi < ArraySize(g_gridDeploys); gi++)
   {
      if(!g_gridDeploys[gi].runnerIsolation)
         continue;
      // A Scalp Grid cycle that is closing has already ordered every one of
      // these legs down (BeginGridCycleClose). Harvesting them again here
      // would put a second close request on positions whose first one is
      // still in flight.
      if(g_gridDeploys[gi].closingCycle)
         continue;
      // A dormant/pending grid (RecycleGrid's re-arm, or a fresh
      // Distance-Aware Grid Deployment Guard park) legitimately has zero
      // legs by design -- ActivateDormantGrid hasn't placed any yet. That is
      // not "finished", so the flag must survive the wait; the count==0
      // branch below is only for a grid that is done for good.
      if(g_gridDeploys[gi].isDormant)
         continue;

      ulong  tickets[];
      double pnlPerLot[];
      int count = CollectGridLegsRanked(g_gridDeploys[gi].gridId, tickets, pnlPerLot);
      if(count == 0)
      {
         // Grid is finished -- nothing left to isolate runners from.
         g_gridDeploys[gi].runnerIsolation = false;
         LogInfo(StringFormat("BridgeEA: Runner Isolation auto-disarmed for grid %d (%s) - no open legs left",
                     g_gridDeploys[gi].gridId, g_gridDeploys[gi].deployId));
         continue;
      }

      MqlTick tick;
      if(!SymbolInfoTick(g_gridDeploys[gi].symbol, tick))
         continue;
      double buffer = InpRunnerBufferPips * PipSize(g_gridDeploys[gi].symbol);

      // The best InpRunnerProtectPct% (highest floating P&L/lot -- the end
      // of the ascending ranking) are the protected runners. protectCount
      // is clamped to >= 1 so at least one leg always stays protected
      // while any are open -- harvesting the very last leg would defeat
      // the point of the mode.
      double pct = MathMax(0.0, MathMin(100.0, InpRunnerProtectPct));
      int protectCount = (int)MathCeil(count * pct / 100.0);
      protectCount = MathMax(1, MathMin(protectCount, count));

      for(int i = 0; i < count - protectCount; i++)
      {
         if(!PositionSelectByTicket(tickets[i]))
            continue;
         long type = PositionGetInteger(POSITION_TYPE);
         double be = ComputeFeeInclusiveBreakeven(tickets[i]);
         if(be <= 0)
            continue;
         // Harvest only once the leg's own closable price has recovered
         // past its fee-inclusive breakeven by the configured buffer -- a
         // BUY closes at bid, a SELL closes at ask -- so every harvest is
         // net-positive after spread/commission/swap by construction.
         bool harvest = (type == POSITION_TYPE_BUY)
                           ? (tick.bid >= be + buffer)
                           : (tick.ask <= be - buffer);
         if(!harvest)
            continue;
         if(ClosePositionAsync(tickets[i]))
            LogInfo(StringFormat("BridgeEA: Runner Isolation harvested leg %I64u of grid %d (floating P&L/lot %.2f, best %d leg(s) protected)",
                        tickets[i], g_gridDeploys[gi].gridId, pnlPerLot[i], protectCount));
      }
   }
}

//+------------------------------------------------------------------+
//| Scalp Grid profit cycle (see this file's header comment)          |
//+------------------------------------------------------------------+

//+------------------------------------------------------------------+
//| One grid's own combined floating profit. Mirrors BasketManager's  |
//| ComputeBasketFloatingProfit formula for formula (P&L + swap +     |
//| commission) so "profit" means exactly the same thing whether it's |
//| measured per grid here or basket-wide there -- the two are        |
//| reported side by side in the app and must never disagree about    |
//| what they're counting. The only difference is the filter: this    |
//| one narrows IsOurMagic down to IsGridMagic plus a matching gridId.|
//|                                                                   |
//| `openLegs` comes back from the same pass because the caller needs |
//| both, and a profit of 0 is ambiguous on its own -- it means "flat"|
//| for a grid with legs open and "there is nothing here" for a grid  |
//| that has none. GridProfitUpdate must never confuse the two: a     |
//| give-back lock measuring an empty grid would read the full drop   |
//| from peak to zero as a give-back and "bank" a cycle that was       |
//| actually wiped out by stop-outs.                                  |
//+------------------------------------------------------------------+
double ComputeGridFloatingProfit(int gridId, int &openLegs)
{
   double total = 0.0;
   openLegs = 0;
   int totalPositions = PositionsTotal();
   for(int i = 0; i < totalPositions; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      long magic = (long)PositionGetInteger(POSITION_MAGIC);
      if(!MagicInGrid(magic, gridId))
         continue;

      openLegs++;
      total += PositionGetDouble(POSITION_PROFIT);
      total += PositionGetDouble(POSITION_SWAP);
      total += GetPositionCommission(ticket);
   }
   return total;
}

//+------------------------------------------------------------------+
//| Cancels every pending order belonging to ONE grid. Same request   |
//| shape as BasketManager's CancelAllPendingOrders, narrowed from    |
//| IsOurMagic to this grid's own magics -- a Scalp Grid cycle must    |
//| never cancel another grid's resting levels, let alone a tranche    |
//| group's.                                                           |
//+------------------------------------------------------------------+
int CancelGridPendings(int gridId)
{
   int cancelled = 0;
   int total = OrdersTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0)
         continue;
      long magic = (long)OrderGetInteger(ORDER_MAGIC);
      if(!MagicInGrid(magic, gridId))
         continue;

      MqlTradeRequest req;
      MqlTradeResult  res;
      ZeroMemory(req);
      ZeroMemory(res);
      req.action = TRADE_ACTION_REMOVE;
      req.order  = ticket;

      if(OrderSendAsync(req, res))
         cancelled++;
      else
         LogError(StringFormat("BridgeEA: grid %d cancel-pending submit failed for #%I64u, err=%d", gridId, ticket, GetLastError()));
   }
   return cancelled;
}

//+------------------------------------------------------------------+
//| Closes every open leg of ONE grid, reusing CollectGridLegsRanked  |
//| as the per-grid position iterator (its ordering is irrelevant     |
//| here -- everything goes -- but sharing the collector keeps        |
//| "belongs to this grid" defined in exactly one place).             |
//+------------------------------------------------------------------+
int CloseGridPositions(int gridId)
{
   ulong  tickets[];
   double pnlPerLot[];
   int count = CollectGridLegsRanked(gridId, tickets, pnlPerLot);
   int closed = 0;
   for(int i = 0; i < count; i++)
      if(ClosePositionAsync(tickets[i]))
         closed++;
   return closed;
}

//+------------------------------------------------------------------+
//| Deactivates any in-flight staggered/TWAP entry belonging to ONE   |
//| grid, so no queued slice fires into a cycle that is closing.      |
//| Same flag-based retirement StaggeredQueueUpdate already uses when |
//| a queue runs out.                                                  |
//+------------------------------------------------------------------+
void ClearGridStaggerQueues(int gridId)
{
   for(int i = 0; i < ArraySize(g_staggerQueues); i++)
   {
      if(!g_staggerQueues[i].active || g_staggerQueues[i].gridId != gridId)
         continue;
      g_staggerQueues[i].active          = false;
      g_staggerQueues[i].slicesRemaining = 0;
   }
}

//+------------------------------------------------------------------+
//| True when a grid has no open positions AND no pending orders left |
//| under its magics.                                                  |
//|                                                                    |
//| Both halves matter. Closes and cancellations are submitted with    |
//| OrderSendAsync/ClosePositionAsync, which return long before the    |
//| server has acted, so "we sent the close" is not "the grid is       |
//| flat" -- and re-arming a grid whose magics are still in use would  |
//| mix the old cycle's legs into the new one's bookkeeping.           |
//+------------------------------------------------------------------+
bool GridIsEmpty(int gridId)
{
   int totalPositions = PositionsTotal();
   for(int i = 0; i < totalPositions; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      long magic = (long)PositionGetInteger(POSITION_MAGIC);
      if(MagicInGrid(magic, gridId))
         return false;
   }

   int totalOrders = OrdersTotal();
   for(int i = 0; i < totalOrders; i++)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0)
         continue;
      long magic = (long)OrderGetInteger(ORDER_MAGIC);
      if(MagicInGrid(magic, gridId))
         return false;
   }

   return true;
}

//+------------------------------------------------------------------+
//| Rebuilds a grid's ladder around the live tick, preserving the      |
//| width and outer-SL offset captured at deploy. Shared by the        |
//| recycle path; the deploy-time equivalent is the autoRecenter block |
//| in HandleDeployStrategyX.                                          |
//|                                                                    |
//| Deliberately takes no ATR reading. Only the ladder's position is   |
//| ever re-derived, never its shape -- re-sizing from live volatility |
//| would discard whatever the trader tuned in the app and would       |
//| invalidate the margin estimate the bridge approved at deploy. If a |
//| future change does need volatility here, it must use               |
//| g_regimeAnalyzer.Evaluate's ATR (InpRegimeAtrPeriod), the only ATR |
//| the app ever sees, and NOT GetOrCreateATRHandle's, which runs on a |
//| different period/timeframe and would silently disagree.            |
//|                                                                    |
//| Returns false if the geometry can't be rebuilt (no width captured, |
//| or a translated stop that isn't a positive price).                 |
//+------------------------------------------------------------------+
bool DeriveAnchoredRange(int gi, const MqlTick &tick, double &lo, double &hi, double &sl)
{
   double width    = g_gridDeploys[gi].cycleWidth;
   double slOffset = g_gridDeploys[gi].cycleSlOffset;
   if(width <= 0 || slOffset <= 0)
      return false;

   // The near edge is the one at market -- hi for a BUY ladder hanging below
   // the ask, lo for a SELL ladder standing above the bid -- and the shared
   // stop always sits beyond the far edge.
   if(g_gridDeploys[gi].directionBuy)
   {
      hi = tick.ask;
      lo = hi - width;
      sl = lo - slOffset;
   }
   else
   {
      lo = tick.bid;
      hi = lo + width;
      sl = hi + slOffset;
   }
   return (sl > 0);
}

//+------------------------------------------------------------------+
//| GRID_CYCLE broadcast -- one completed Scalp Grid cycle. Mirrors    |
//| SendGridWarning's best-effort shape (SendLine no-ops safely if the |
//| bridge link is down). Fired once the grid is verifiably flat, not  |
//| when the close was ordered, so the figures describe legs that      |
//| actually closed.                                                   |
//+------------------------------------------------------------------+
void SendGridCycle(int gi)
{
   int    cyclesTotal = g_gridDeploys[gi].cyclesTotal;
   string reason      = (g_gridDeploys[gi].closeReason == GRID_CLOSE_REASON_TRAIL) ? "TRAIL" : "TARGET";
   string payload = StringFormat(
      "{\"deployId\":\"%s\",\"gridId\":%d,\"cycle\":%d,\"cyclesTotal\":%d,\"reason\":\"%s\","
      "\"realizedProfit\":%s,\"peakProfit\":%s,\"cyclesRemaining\":%d,\"timestamp\":%I64d}",
      JsonEscape(g_gridDeploys[gi].deployId), g_gridDeploys[gi].gridId,
      g_gridDeploys[gi].cyclesDone, cyclesTotal, reason,
      DoubleToString(g_gridDeploys[gi].closeProfit, 2), DoubleToString(g_gridDeploys[gi].closePeak, 2),
      g_gridDeploys[gi].cyclesRemaining, EpochMillis());
   SendLine(BuildEnvelope("GRID_CYCLE", payload));
   LogInfo(StringFormat("BridgeEA: grid %d (%s) cycle %d/%d closed on %s - profit %.2f (peak %.2f), %d cycle(s) remaining",
               g_gridDeploys[gi].gridId, g_gridDeploys[gi].deployId, g_gridDeploys[gi].cyclesDone, cyclesTotal,
               reason, g_gridDeploys[gi].closeProfit, g_gridDeploys[gi].closePeak, g_gridDeploys[gi].cyclesRemaining));
}

//+------------------------------------------------------------------+
//| GRID_ZONE_STATUS broadcast -- the Zone Exhaustion Guard's per-level |
//| rearm_count/max_rearms/is_exhausted, wire-cased. BuildGridLevelJson |
//| (above) computes the same fields for the disk snapshot only; this  |
//| walks the same g_gridLevels[] but never reaches the phone otherwise |
//| -- "Reset Zone" was a blind button before this existed. Same        |
//| best-effort cadence as SendRescueStatus/SendProfitCycleStatus.      |
//+------------------------------------------------------------------+
string BuildGridLevelStatusJson(int idx)
{
   return StringFormat(
      "{\"levelId\":%d,\"rearmCount\":%d,\"maxRearms\":%d,\"isExhausted\":%s}",
      g_gridLevels[idx].level_id,
      g_gridLevels[idx].rearm_count,
      g_gridLevels[idx].max_rearms,
      g_gridLevels[idx].is_exhausted ? "true" : "false");
}

string BuildGridZoneDeployJson(int gi)
{
   int gridId = g_gridDeploys[gi].gridId;
   string levelsJson = "";
   for(int i = 0; i < ArraySize(g_gridLevels); i++)
   {
      if(!g_gridLevels[i].active || g_gridLevels[i].gridId != gridId)
         continue;
      if(StringLen(levelsJson) > 0)
         levelsJson += ",";
      levelsJson += BuildGridLevelStatusJson(i);
   }
   return StringFormat("{\"deployId\":\"%s\",\"gridId\":%d,\"levels\":[%s]}",
      JsonEscape(g_gridDeploys[gi].deployId), gridId, levelsJson);
}

void SendGridZoneStatus()
{
   string deploysJson = "";
   for(int gi = 0; gi < ArraySize(g_gridDeploys); gi++)
   {
      if(StringLen(deploysJson) > 0)
         deploysJson += ",";
      deploysJson += BuildGridZoneDeployJson(gi);
   }
   string payload = StringFormat("{\"deploys\":[%s],\"timestamp\":%I64d}", deploysJson, EpochMillis());
   SendLine(BuildEnvelope("GRID_ZONE_STATUS", payload));
}

//+------------------------------------------------------------------+
//| Phase 1 of the cycle close: order everything down and latch the    |
//| reason. Setting closingCycle here is the ONLY thing that marks a   |
//| grid as having banked a cycle -- which is precisely what keeps a   |
//| stop-out sweep, a manual CLOSE_ALL/NUKE_ALL, or the equity         |
//| kill-switch from ever being mistaken for one and triggering a      |
//| redeploy. The EA cannot reliably tell those apart after the fact,  |
//| so it never tries: it only recognises the closes it ordered itself.|
//+------------------------------------------------------------------+
void BeginGridCycleClose(int gi, int reason, double profit)
{
   g_gridDeploys[gi].closingCycle   = true;
   g_gridDeploys[gi].closeReason    = reason;
   g_gridDeploys[gi].closeProfit    = profit;
   g_gridDeploys[gi].closePeak      = g_gridDeploys[gi].peakProfit;
   g_gridDeploys[gi].closeStartedAt = TimeCurrent();

   ClearGridStaggerQueues(g_gridDeploys[gi].gridId);
   int cancelled = CancelGridPendings(g_gridDeploys[gi].gridId);
   int closed    = CloseGridPositions(g_gridDeploys[gi].gridId);

   LogInfo(StringFormat("BridgeEA: grid %d (%s) closing cycle on %s - profit %.2f (peak %.2f), %d leg(s) and %d pending(s) ordered down",
               g_gridDeploys[gi].gridId, g_gridDeploys[gi].deployId,
               reason == GRID_CLOSE_REASON_TRAIL ? "give-back lock" : "profit target",
               profit, g_gridDeploys[gi].peakProfit, closed, cancelled));
}

//+------------------------------------------------------------------+
//| Phase 3: the grid is flat and the cycle it just banked was one we  |
//| ordered. Re-arm it around the live price for the next cycle.       |
//|                                                                    |
//| Re-arms as Dormant/Pending rather than placing legs directly, and  |
//| that is the whole point: DormantGridUpdate (OnTick, already gated  |
//| behind g_AutoStrategyActive) will see price touching the freshly   |
//| anchored range on the next tick, re-check ADX against              |
//| InpRegimeAdxTrendThreshold, and activate through the exact same    |
//| ActivateDormantGrid -> PlaceGridLevels path a first deploy uses.   |
//| So a recycle inherits the auto-strategy gate, the trend re-check,  |
//| and the "trend still active" GRID_WARNING for free, with no second |
//| entry path to keep in sync.                                        |
//+------------------------------------------------------------------+
void RecycleGrid(int gi)
{
   double lo, hi, sl;
   if(g_gridDeploys[gi].autoRecenter)
   {
      // Only the re-anchoring path needs a quote. A tick we can't read, or
      // geometry we can't rebuild, ends the deploy rather than silently
      // re-arming a ladder somewhere other than where it was asked for --
      // "not re-anchored after all" is exactly the kind of quiet substitution
      // that makes an autonomous strategy untrustworthy.
      MqlTick tick;
      if(!SymbolInfoTick(g_gridDeploys[gi].symbol, tick) || !DeriveAnchoredRange(gi, tick, lo, hi, sl))
      {
         g_gridDeploys[gi].cyclesRemaining = 0;
         SendGridWarning(g_gridDeploys[gi].deployId,
                         "Scalp Grid recycle abandoned: could not re-anchor the ladder on a live price", 0);
         return;
      }
      g_gridDeploys[gi].outerSL = NormalizePrice(g_gridDeploys[gi].symbol, sl);
   }
   else
   {
      // Not re-anchoring: replay the previous cycle's ladder exactly where it
      // was, reconstructed from the stored width and the stop that is still
      // on the deploy record.
      double slOffset = g_gridDeploys[gi].cycleSlOffset;
      if(g_gridDeploys[gi].directionBuy)
      {
         lo = g_gridDeploys[gi].outerSL + slOffset;
         hi = lo + g_gridDeploys[gi].cycleWidth;
      }
      else
      {
         hi = g_gridDeploys[gi].outerSL - slOffset;
         lo = hi - g_gridDeploys[gi].cycleWidth;
      }
   }

   // Retire the finished cycle's level records before the re-armed grid
   // appends its own -- RegisterGridLevel appends unconditionally, and a
   // stale entry would still be the first match for FindGridLevel and would
   // shadow the new one with its old rearm_count/is_exhausted.
   PurgeGridLevels(g_gridDeploys[gi].gridId);
   g_gridDeploys[gi].tp1Triggered = false;
   // closingCycle/closeReason are already cleared by the caller once the
   // cycle was counted and broadcast (see GridProfitUpdate).
   ResolveGridCycleTargets(gi); // re-read the balance: it moved when the last cycle banked
   ArmDormantGrid(gi, MathMin(lo, hi), MathMax(lo, hi), g_gridDeploys[gi].cycleRiskPercent);

   LogInfo(StringFormat("BridgeEA: grid %d (%s) re-armed for cycle %d - range [%s, %s], SL %s, target %.2f",
               g_gridDeploys[gi].gridId, g_gridDeploys[gi].deployId, g_gridDeploys[gi].cyclesDone + 1,
               DoubleToString(MathMin(lo, hi), (int)SymbolInfoInteger(g_gridDeploys[gi].symbol, SYMBOL_DIGITS)),
               DoubleToString(MathMax(lo, hi), (int)SymbolInfoInteger(g_gridDeploys[gi].symbol, SYMBOL_DIGITS)),
               DoubleToString(g_gridDeploys[gi].outerSL, (int)SymbolInfoInteger(g_gridDeploys[gi].symbol, SYMBOL_DIGITS)),
               g_gridDeploys[gi].cycleTargetMoney));

   // Tell the app the deploy is parked again, exactly as the first deploy
   // does when it registers dormant (see HandleDeployStrategyX). Without
   // this the re-armed cycle has no positions, no pendings and no broadcast
   // of its own, so from the phone the grid simply disappears when a cycle
   // banks -- which is precisely how a normal recycle got reported as the
   // EA having deleted the grid. The app keys pendingDeploys by deployId, so
   // re-sending DORMANT for a deployId it already parked is idempotent.
   SendTradeUpdate(g_gridDeploys[gi].deployId, 0, "DORMANT", 0, 0);
}

//+------------------------------------------------------------------+
//| Scalp Grid standing-rule sweep, called from OnTimer's periodic     |
//| block in BridgeEA.mq5 alongside RunnerIsolationUpdate and the      |
//| BasketManager rules. Cheap when nothing is armed (two double       |
//| comparisons per deploy).                                            |
//|                                                                    |
//| Two exits, checked in that order because the target is the outcome |
//| the trader actually asked for and the give-back lock is the        |
//| consolation prize:                                                  |
//|   TARGET -- the grid's own floating P&L reached cycleTargetMoney.   |
//|   TRAIL  -- peak P&L cleared cycleArmMoney at some point, and the   |
//|             grid has since handed back trailGiveBackPct% of that    |
//|             peak.                                                   |
//| Both act on the grid as a whole, so a cycle can bank a net win      |
//| while individual legs are still underwater -- which is the entire   |
//| difference between this and the per-leg TP1/TP2/TP3 ladder.         |
//|                                                                    |
//| This function owns the closing-phase state machine and the recycle; |
//| the measuring half lives in GridCycleExitCheck below, which OnTick  |
//| also drives via GridProfitFastUpdate so a threshold crossing isn't  |
//| detected up to InpChandelierCheckSec late.                          |
//+------------------------------------------------------------------+
void GridProfitUpdate()
{
   for(int gi = 0; gi < ArraySize(g_gridDeploys); gi++)
   {
      int gridId = g_gridDeploys[gi].gridId;

      // --- Already closing: wait for flat, then settle and maybe re-arm ---
      if(g_gridDeploys[gi].closingCycle)
      {
         if(!GridIsEmpty(gridId))
         {
            // Straggler retry, same pattern Runner Isolation and
            // SET_TIME_EXIT_RULE use for a close the server didn't take.
            if(InpGridCycleCloseTimeoutSec > 0 &&
               TimeCurrent() - g_gridDeploys[gi].closeStartedAt > InpGridCycleCloseTimeoutSec)
            {
               // Something is refusing to close. Stop retrying and stop
               // recycling -- looping forever against a rejecting broker
               // would be worse than leaving the remaining legs to the
               // trader and the outer SL.
               g_gridDeploys[gi].closingCycle    = false;
               g_gridDeploys[gi].closeReason     = GRID_CLOSE_REASON_NONE;
               g_gridDeploys[gi].cyclesRemaining = 0;
               SendGridWarning(g_gridDeploys[gi].deployId,
                               "Scalp Grid cycle close timed out with legs still open - recycling disarmed", 0);
               continue;
            }
            ClearGridStaggerQueues(gridId);
            CancelGridPendings(gridId);
            CloseGridPositions(gridId);
            continue;
         }

         // Flat, and this close was one we ordered: the cycle counts.
         g_gridDeploys[gi].cyclesDone++;

         // Decide (and record) whether another cycle follows BEFORE
         // broadcasting, so cyclesRemaining on the wire is what will actually
         // happen rather than what was planned -- a kill-switch latch or the
         // InpMaxGridCycles ceiling can end a deploy early, and the app
         // shouldn't be left waiting for a re-arm that isn't coming.
         bool mayRecycle = !g_emergencyHalt
                           && g_gridDeploys[gi].cyclesRemaining > 0
                           && g_gridDeploys[gi].cyclesDone < InpMaxGridCycles;
         if(mayRecycle)
            g_gridDeploys[gi].cyclesRemaining--;
         else
            g_gridDeploys[gi].cyclesRemaining = 0;

         SendGridCycle(gi);

         // The cycle is settled the moment it has been counted and reported,
         // so drop out of the closing phase HERE rather than inside
         // RecycleGrid. If clearing it were left to the re-arm, any early
         // return in there would leave the grid still flagged as closing and
         // still flat -- and the next sweep would count and broadcast the
         // very same cycle a second time.
         g_gridDeploys[gi].closingCycle = false;
         g_gridDeploys[gi].closeReason  = GRID_CLOSE_REASON_NONE;

         if(mayRecycle)
            RecycleGrid(gi);
         continue;
      }

      GridCycleExitCheck(gi);
   }
}

//+------------------------------------------------------------------+
//| Fast half of the sweep above, called from OnTick in BridgeEA.mq5. |
//|                                                                    |
//| The give-back lock is a threshold crossing, and OnTimer only looks |
//| every InpChandelierCheckSec (5s by default) -- long enough on a    |
//| fast symbol for the grid to run well past the level the trader     |
//| actually asked to exit at, and bank meaningfully less than the     |
//| give-back percent described. Detection is what has to be quick, so |
//| only detection moves here.                                          |
//|                                                                    |
//| The closing-phase state machine deliberately stays on the timer:   |
//| it re-issues CancelGridPendings/CloseGridPositions on every pass as |
//| the straggler retry, which at tick rate would be a close-request    |
//| storm against the broker. Settlement is correctly paced at 5s.     |
//|                                                                    |
//| Symbol-scoped: OnTick only fires for the EA's own attached chart   |
//| symbol, so a tick says nothing about a grid on any other symbol.   |
//| Those keep the OnTimer cadence, which is the honest behaviour --   |
//| measuring them here would just be the 5s sweep wearing a costume.  |
//+------------------------------------------------------------------+
void GridProfitFastUpdate()
{
   for(int gi = 0; gi < ArraySize(g_gridDeploys); gi++)
   {
      // Already ordered down: GridProfitUpdate owns it from here.
      if(g_gridDeploys[gi].closingCycle)
         continue;
      if(g_gridDeploys[gi].symbol != _Symbol)
         continue;
      GridCycleExitCheck(gi);
   }
}

//+------------------------------------------------------------------+
//| Measures ONE grid's cycle and initiates a close if either exit     |
//| condition is met. Pure detection: its only side effect on a live   |
//| grid is BeginGridCycleClose, which is what makes it safe to call   |
//| from both OnTimer and OnTick.                                       |
//+------------------------------------------------------------------+
void GridCycleExitCheck(int gi)
{
   int gridId = g_gridDeploys[gi].gridId;

   // --- Not armed for either exit: nothing to measure ---------------
   if(g_gridDeploys[gi].cycleTargetMoney <= 0 && g_gridDeploys[gi].cycleArmMoney <= 0)
      return;
   // A dormant grid has no legs yet; its peak belongs to the cycle that
   // hasn't started, so leave the high-water alone until it activates.
   if(g_gridDeploys[gi].isDormant)
      return;

   int    openLegs = 0;
   double profit   = ComputeGridFloatingProfit(gridId, openLegs);

   if(openLegs == 0)
   {
      // No legs to measure. Two very different situations, and only one of
      // them is the end of the deploy:
      //
      //   Pendings still resting -- the ladder was just placed (or
      //   re-armed) and nothing has filled yet. Wait; a peak of 0 against
      //   a profit of 0 triggers nothing either way.
      //
      //   Nothing left at all -- every leg was stopped out at outerSL, or
      //   a manual CLOSE_ALL/NUKE_ALL took them, or the kill-switch did.
      //   This grid is over. Disarm it rather than keep measuring: with a
      //   stale peakProfit still on the record, the give-back test would
      //   read the drop from that peak to zero as a give-back and close
      //   "successfully" -- counting a wipe-out as a banked cycle and
      //   re-arming the grid straight back into whatever destroyed it.
      if(GridIsEmpty(gridId))
      {
         g_gridDeploys[gi].cycleTargetMoney = 0;
         g_gridDeploys[gi].cycleArmMoney    = 0;
         g_gridDeploys[gi].cyclesRemaining  = 0;
         g_gridDeploys[gi].peakProfit       = 0;
         g_gridDeploys[gi].trailArmed       = false;
         LogDebug(StringFormat("BridgeEA: grid %d (%s) emptied without a cycle close - profit cycle disarmed, no recycle",
                     gridId, g_gridDeploys[gi].deployId));
      }
      return;
   }

   if(profit > g_gridDeploys[gi].peakProfit)
      g_gridDeploys[gi].peakProfit = profit;
   if(g_gridDeploys[gi].cycleArmMoney > 0 && g_gridDeploys[gi].peakProfit >= g_gridDeploys[gi].cycleArmMoney)
      g_gridDeploys[gi].trailArmed = true;

   if(g_gridDeploys[gi].cycleTargetMoney > 0 && profit >= g_gridDeploys[gi].cycleTargetMoney)
   {
      BeginGridCycleClose(gi, GRID_CLOSE_REASON_TARGET, profit);
      return;
   }

   if(g_gridDeploys[gi].trailArmed && g_gridDeploys[gi].trailGiveBackPct > 0 && !g_gridDeploys[gi].giveBackSuspended)
   {
      double giveBack = g_gridDeploys[gi].peakProfit * (g_gridDeploys[gi].trailGiveBackPct / 100.0);
      if(g_gridDeploys[gi].peakProfit - profit >= giveBack)
      {
         // Arm-level floor. The lock exists to stop a good cycle evaporating,
         // not to bank crumbs: without this test a lock that took
         // cycleArmMoney to arm can close for a fraction of it, because the
         // give-back is measured against the peak and nothing measures the
         // result. cycleArmMoney is always > 0 whenever trailArmed is true
         // (see the test above), so no extra config is needed to express it.
         //
         // The cost, deliberately accepted: a cycle that slides from peak
         // straight through the floor into the red never trips the lock at
         // all, and the outer SL becomes the backstop -- which is what it is
         // for. The one-shot log makes each suppression visible rather than
         // leaving the trader wondering why the lock didn't fire.
         if(profit >= g_gridDeploys[gi].cycleArmMoney)
            BeginGridCycleClose(gi, GRID_CLOSE_REASON_TRAIL, profit);
         else if(!g_gridDeploys[gi].giveBackFloorLogged)
         {
            g_gridDeploys[gi].giveBackFloorLogged = true;
            LogDebug(StringFormat("BridgeEA: grid %d (%s) give-back lock held back by the arm-level floor - profit %.2f is under the %.2f it took to arm (peak %.2f); running on to target %.2f or the outer SL",
                        gridId, g_gridDeploys[gi].deployId, profit,
                        g_gridDeploys[gi].cycleArmMoney, g_gridDeploys[gi].peakProfit,
                        g_gridDeploys[gi].cycleTargetMoney));
         }
      }
   }
}

#endif // STRATEGY_X_GRID_MQH
