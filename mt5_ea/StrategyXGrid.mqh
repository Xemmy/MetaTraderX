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
//    "is_dormant":true|false}}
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
// tranche groups (InpMagicBase + InpGridMagicOffset + gridId*100 + level),
// so IsOurMagic() already recognizes them -- GlobalBreakevenManager's
// basket-wide profit sweep (BridgeEA.mq5) picks up open grid legs
// automatically, with no separate profit tracker needed. This is a
// best-effort collision scheme, not a formally collision-proof one: it
// assumes fewer than InpGridMagicOffset/10 tranche groups (g_groupSeq) are
// ever open across the EA's lifetime, which holds comfortably in practice.
//
// Relies on helpers already defined in BridgeEA.mq5: JsonExtract*,
// SendTradeUpdate, NormalizePrice, NormalizeVolume, CalculateLotSize,
// GetFillingMode, IsOurMagic, PipsToPoints, PipSize, RecordPendingEntrySubmit,
// TakePendingEntryLatency, TakePendingCloseLatency, EALog (InpProductionMode-
// gated diagnostic logging), and g_AutoStrategyActive (Dashboard
// Auto-Strategy toggle -- StaggeredQueueUpdate is only called while it's
// true, see BridgeEA.mq5's OnTick). MQL5 resolves calls
// across the whole compiled module, so declaration order between this file
// and BridgeEA.mq5 does not matter.
//
#ifndef STRATEGY_X_GRID_MQH
#define STRATEGY_X_GRID_MQH

input group "=== Strategy X Grid ==="
input int    InpGridMagicOffset     = 500000;      // offset added to InpMagicBase so grid magics never collide with tranche groups
input double InpGridSlippagePips    = 2.0;          // OrderSendAsync deviation tolerance for grid legs, broker-normalized (see PipsToPoints)
input int    InpMaxGridLevels       = 10;           // hard local ceiling on gridLevels per deploy (CLAUDE.md-style position-size cap)
input double InpLotMultiplier       = 1.0;          // scales each level's risk-computed lot size by this factor raised to the level's index (0 = nearest lo, increasing toward hi) -- 1.0 keeps the original equal-risk-per-level split; >1.0 grows deeper levels' size as the grid expands further against the initial entry, still bounded by InpMaxLotCap
input double InpGridTP1ClosePct     = 50.0;         // % of this grid's remaining legs (worst floating P&L/lot first) closed when a TP1 leg fills
input double InpRunnerProtectPct    = 33.0;         // Runner Isolation: % of a grid's best legs (highest floating P&L/lot) never harvested
input double InpRunnerBufferPips    = 1.0;          // Runner Isolation: pips past fee-inclusive breakeven a worst leg must recover before it's harvested
input int    InpMaxZoneRearms       = 3;            // Zone Exhaustion Guard: total TP wins allowed at one grid level before it stops re-arming ("Last Trade Trap" cap)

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
};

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
};

GridLevel g_gridLevels[];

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

   if(!hasDeployId)
   {
      Print("BridgeEA: DEPLOY_STRATEGY_X missing deployId, cannot report status, discarding: ", payloadJson);
      return;
   }
   // Account Capital Protection (Phase RISK): see the matching check in
   // BridgeEA.mq5's HandleExecuteOrder -- once the equity kill-switch has
   // latched, no new position-opening command is accepted until restart.
   if(g_emergencyHalt)
   {
      Print("BridgeEA: rejecting grid deploy ", deployId, " - EMERGENCY_HALT active (equity kill-switch tripped)");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   if(!hasSymbol || !hasDir || !hasStart || !hasEnd || !hasLevels || !hasOuterSL || !hasRisk)
   {
      Print("BridgeEA: rejecting grid deploy ", deployId, " - missing required field(s)");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   if(direction != "BUY" && direction != "SELL")
   {
      Print("BridgeEA: rejecting grid deploy ", deployId, " - invalid direction '", direction, "'");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }

   int gridLevels = (int)MathRound(gridLevelsField);
   if(gridLevels < 2 || gridLevels > InpMaxGridLevels)
   {
      Print("BridgeEA: rejecting grid deploy ", deployId, " - gridLevels must be between 2 and ", InpMaxGridLevels);
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   if(rangeEnd == rangeStart)
   {
      Print("BridgeEA: rejecting grid deploy ", deployId, " - rangeStart/rangeEnd identical");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   // Hard safety rule (CLAUDE.md): no grid deploy without a Stop Loss.
   if(outerSL <= 0)
   {
      Print("BridgeEA: rejecting grid deploy ", deployId, " - missing/invalid Outer SL");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   if(totalRiskPercent <= 0 || totalRiskPercent > 100)
   {
      Print("BridgeEA: rejecting grid deploy ", deployId, " - invalid totalRiskPercent");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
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
      Print("BridgeEA: rejecting grid deploy ", deployId, " - outerSL must be below the entire range for a BUY grid");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   if(!isBuySide && outerSL <= hi)
   {
      Print("BridgeEA: rejecting grid deploy ", deployId, " - outerSL must be above the entire range for a SELL grid");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }

   // Each provided TP is shared by every leg in its bucket, so (same
   // reasoning as outerSL above) it must be valid for *every* leg in that
   // bucket, not just the nearest one.
   {
      double preStep = (hi - lo) / (gridLevels - 1);
      double tpForBucket[3] = {tp1, tp2, tp3};
      bool hasTpForBucket[3] = {hasTp1, hasTp2, hasTp3};
      for(int b = 0; b < 3; b++)
      {
         if(!hasTpForBucket[b])
            continue;
         if(tpForBucket[b] <= 0)
         {
            PrintFormat("BridgeEA: rejecting grid deploy %s - tp%d must be a positive price", deployId, b + 1);
            SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
            return;
         }
         double bucketMin, bucketMax;
         GridBucketPriceRange(b, gridLevels, lo, preStep, bucketMin, bucketMax);
         if(isBuySide && tpForBucket[b] <= bucketMax)
         {
            PrintFormat("BridgeEA: rejecting grid deploy %s - tp%d must be above every entry in its bucket for a BUY grid", deployId, b + 1);
            SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
            return;
         }
         if(!isBuySide && tpForBucket[b] >= bucketMin)
         {
            PrintFormat("BridgeEA: rejecting grid deploy %s - tp%d must be below every entry in its bucket for a SELL grid", deployId, b + 1);
            SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
            return;
         }
      }
   }
   if(!MQLInfoInteger(MQL_TRADE_ALLOWED))
   {
      Print("BridgeEA: rejecting grid deploy ", deployId, " - AutoTrading disabled");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   if(!SymbolSelect(symbolName, true))
   {
      Print("BridgeEA: rejecting grid deploy ", deployId, " - unknown symbol ", symbolName);
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }

   MqlTick tick;
   if(!SymbolInfoTick(symbolName, tick))
   {
      Print("BridgeEA: rejecting grid deploy ", deployId, " - no tick data for ", symbolName);
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }

   int gridId = ++g_gridSeq;
   RegisterGridDeploy(gridId, deployId, symbolName, gridLevels, hasTp1 ? tp1 : 0, hasTp2 ? tp2 : 0, hasTp3 ? tp3 : 0,
                       isBuySide, outerSL);

   if(isDormant)
   {
      int gi = FindGridDeploy(gridId);
      ArmDormantGrid(gi, lo, hi, totalRiskPercent);
      PrintFormat("BridgeEA: grid deploy %s registered as DORMANT/PENDING - range [%s, %s] is clear of price, waiting for it to be reached",
                  deployId, DoubleToString(lo, (int)SymbolInfoInteger(symbolName, SYMBOL_DIGITS)),
                  DoubleToString(hi, (int)SymbolInfoInteger(symbolName, SYMBOL_DIGITS)));
      SendTradeUpdate(deployId, 0, "DORMANT", 0, 0);
      return;
   }

   PlaceGridLevels(gridId, deployId, symbolName, isBuySide, lo, hi, gridLevels, outerSL, totalRiskPercent,
                    tp1, tp2, tp3, hasTp1, hasTp2, hasTp3, tick);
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

   // Even split of the requested total account risk across every level.
   double riskPerLevel = totalRiskPercent / gridLevels;

   double minVol = SymbolInfoDouble(symbolName, SYMBOL_VOLUME_MIN);
   double tpForLevel[3] = {tp1, tp2, tp3};
   bool hasTpForLevel[3] = {hasTp1, hasTp2, hasTp3};
   int placed = 0;

   for(int level = 0; level < gridLevels; level++)
   {
      double levelPrice = NormalizePrice(symbolName, lo + step * level);

      double slDistance = MathAbs(levelPrice - outerSL);
      if(slDistance <= 0)
         continue; // outerSL coincides with this level -- can't size risk, skip it

      double rawLots = CalculateLotSize(symbolName, riskPerLevel, slDistance);
      if(InpLotMultiplier != 1.0)
         rawLots *= MathPow(InpLotMultiplier, level); // grid expansion sizing: deeper levels scale up (or down) from the nearest one
      rawLots = MathMin(rawLots, InpMaxLotCap); // hard position-size cap (CLAUDE.md), same as EXECUTE_ORDER
      double lots = NormalizeVolume(symbolName, rawLots);
      if(lots < minVol)
         continue; // risk split too thin for this level at the broker's min lot -- skip, don't round up and over-risk

      int bucket = GridBucketForLevel(level, gridLevels);
      double legTp = hasTpForLevel[bucket] ? NormalizePrice(symbolName, tpForLevel[bucket]) : 0;

      if(SubmitGridLevel(gridId, level, symbolName, tick, levelPrice, isBuySide, lots, outerSL, legTp, deployId))
      {
         placed++;
         // Zone Exhaustion Guard bookkeeping: only for levels that actually
         // got an order placed -- a level skipped above (SL-distance or
         // sub-minimum lot) never produces a deal/magic to re-arm off of.
         RegisterGridLevel(gridId, level, levelPrice, lots, legTp);
      }
   }

   if(placed == 0)
   {
      Print("BridgeEA: grid deploy ", deployId, " placed zero levels (all below broker minimum lot)");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
   }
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
   req.comment      = StringSubstr(tag, 0, MathMin(31, StringLen(tag)));
   req.type_filling = GetFillingMode(symbolName);
   req.type_time    = ORDER_TIME_GTC;

   req.action = TRADE_ACTION_PENDING;
   req.type   = isBuySide ? ORDER_TYPE_BUY_LIMIT : ORDER_TYPE_SELL_LIMIT;
   req.price  = levelPrice;

   RecordPendingEntrySubmit((long)req.magic, GetTickCount());

   if(!OrderSendAsync(req, res))
   {
      EALog(StringFormat("BridgeEA: grid level %d submit failed for %s, err=%d", level, deployId, GetLastError()));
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
      EALog(StringFormat("BridgeEA: grid %d level %d staggered entry queued - %d more slice(s) of %s lots every %ds",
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
   req.comment      = StringSubstr(tag, 0, MathMin(31, StringLen(tag)));
   req.type_filling = GetFillingMode(symbolName);
   req.type_time    = ORDER_TIME_GTC;

   RecordPendingEntrySubmit((long)req.magic, GetTickCount());

   if(!OrderSendAsync(req, res))
   {
      EALog(StringFormat("BridgeEA: staggered slice submit failed for grid %d level %d (%s), err=%d",
                          g_staggerQueues[qi].gridId, g_staggerQueues[qi].level, g_staggerQueues[qi].deployId, GetLastError()));
      return false;
   }
   return true;
}

//+------------------------------------------------------------------+
//| Staggered queue sweep, called every OnTick (gated behind           |
//| g_AutoStrategyActive by BridgeEA.mq5). Fires the next due slice of  |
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
      if(!g_regimeAnalyzer.Evaluate(regime, adx, atr, smaSlopePips))
         continue;

      // Safety Guard 2: price hasn't slipped past the acceptable threshold
      // from Slice #1's price.
      bool   isBuySide     = (g_staggerQueues[i].orderType == ORDER_TYPE_BUY);
      double currentPrice  = isBuySide ? tick.ask : tick.bid;
      double driftPips     = MathAbs(currentPrice - g_staggerQueues[i].firstSlicePrice) / PipSize(symbolName);
      if(driftPips > InpStaggerMaxSlippagePips)
      {
         PrintFormat("BridgeEA: staggered execution for grid %d level %d (%s) cancelled - price drifted %.1f pips past Slice #1",
                     g_staggerQueues[i].gridId, g_staggerQueues[i].level, g_staggerQueues[i].deployId, driftPips);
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
      PrintFormat("BridgeEA: Auto-Strategy disabled - cleared %d in-flight staggered execution queue(s)", cleared);
}

//+------------------------------------------------------------------+
//| Grid magic numbering / bookkeeping                                 |
//+------------------------------------------------------------------+
long MagicForGridLevel(int gridId, int level)
{
   return InpMagicBase + InpGridMagicOffset + (long)gridId * 100 + level;
}

// Bounded above by InpZVwapMagicOffset (StrategyZ_VWAP.mqh) so the two
// sub-schemes can never misclassify each other's magics in shared sweeps
// (RunnerIsolationUpdate, OnTradeTransaction dispatch, ResolveOrderIdForMagic)
// -- see that file's header comment for why InpZVwapMagicOffset must stay
// numerically above InpGridMagicOffset.
bool IsGridMagic(long magic)
{
   long rel = magic - InpMagicBase;
   return IsOurMagic(magic) && rel >= InpGridMagicOffset && rel < InpZVwapMagicOffset;
}

void ParseGridMagic(long magic, int &gridId, int &level)
{
   long rel = magic - InpMagicBase - InpGridMagicOffset;
   gridId = (int)(rel / 100);
   level  = (int)(rel % 100);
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
   PrintFormat("BridgeEA: grid %d (%s) activated - price reached the dormant range and ADX dropped below %.1f",
               g_gridDeploys[gi].gridId, g_gridDeploys[gi].deployId, InpRegimeAdxTrendThreshold);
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
      if(!g_regimeAnalyzer.Evaluate(regime, adx, atr, smaSlopePips))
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
      "{\"deployId\":\"%s\",\"reason\":\"%s\",\"adx\":%s,\"timestamp\":%d}",
      JsonEscape(deployId), JsonEscape(reason), DoubleToString(adx, 2), EpochMillis());
   SendLine(BuildEnvelope("GRID_WARNING", payload));
   EALog(StringFormat("BridgeEA: grid %s trigger reached but trend still active (ADX %.2f)", deployId, adx));
}

//+------------------------------------------------------------------+
//| Zone Exhaustion Guard bookkeeping (see this file's header comment)|
//+------------------------------------------------------------------+
int FindGridLevel(int gridId, int level)
{
   for(int i = 0; i < ArraySize(g_gridLevels); i++)
      if(g_gridLevels[i].gridId == gridId && g_gridLevels[i].level_id == level)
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
      PrintFormat("BridgeEA: grid %d level %d re-arm skipped - no tick data for %s",
                  g_gridDeploys[gi].gridId, g_gridLevels[li].level_id, g_gridDeploys[gi].symbol);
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
      PrintFormat("BridgeEA: grid %d level %d ZONE EXHAUSTED after %d win(s) - no further pending orders here until a new deploy or RESET_ZONE",
                  gridId, level, g_gridLevels[li].rearm_count);
      return;
   }

   int gi = FindGridDeploy(gridId);
   if(gi < 0)
      return;
   RearmGridLevel(gi, li);
   PrintFormat("BridgeEA: grid %d level %d re-armed (win %d/%d) after a TP fill",
               gridId, level, g_gridLevels[li].rearm_count, g_gridLevels[li].max_rearms);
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
      Print("BridgeEA: ACTIVATE_DORMANT_GRID missing orderId (the grid's deployId): ", payloadJson);
      return;
   }
   int gi = FindGridDeployByOrderId(orderId);
   if(gi < 0)
   {
      Print("BridgeEA: ACTIVATE_DORMANT_GRID rejected - no grid deploy known for orderId ", orderId);
      return;
   }
   if(!g_gridDeploys[gi].isDormant)
   {
      // Already live -- activating again would place a second full set of
      // legs on top of the existing ones. Never silently double up.
      Print("BridgeEA: ACTIVATE_DORMANT_GRID ignored - grid ", orderId, " is not dormant (already active)");
      return;
   }

   MqlTick tick;
   if(!SymbolInfoTick(g_gridDeploys[gi].symbol, tick))
   {
      Print("BridgeEA: ACTIVATE_DORMANT_GRID rejected - no tick data for ", g_gridDeploys[gi].symbol);
      return;
   }

   PrintFormat("BridgeEA: ACTIVATE_DORMANT_GRID - trader override, activating dormant grid %s early (range [%s, %s], trend re-check skipped)",
               orderId,
               DoubleToString(g_gridDeploys[gi].dormantLower, (int)SymbolInfoInteger(g_gridDeploys[gi].symbol, SYMBOL_DIGITS)),
               DoubleToString(g_gridDeploys[gi].dormantUpper, (int)SymbolInfoInteger(g_gridDeploys[gi].symbol, SYMBOL_DIGITS)));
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
      Print("BridgeEA: RESET_ZONE missing orderId (the grid's deployId): ", payloadJson);
      return;
   }
   int gi = FindGridDeployByOrderId(orderId);
   if(gi < 0)
   {
      Print("BridgeEA: RESET_ZONE rejected - no grid deploy known for orderId ", orderId);
      return;
   }
   int gridId = g_gridDeploys[gi].gridId;

   double levelField = 0;
   bool hasLevel = JsonExtractNumber(payloadJson, "level", levelField);
   int targetLevel = hasLevel ? (int)MathRound(levelField) : -1;

   int resetCount = 0;
   for(int i = 0; i < ArraySize(g_gridLevels); i++)
   {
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
      PrintFormat("BridgeEA: RESET_ZONE - grid %d (%s) level %d was not exhausted, nothing to reset", gridId, orderId, targetLevel);
   else
      PrintFormat("BridgeEA: RESET_ZONE - reset and re-armed %d exhausted level(s) for grid %d (%s)%s",
                  resetCount, gridId, orderId, hasLevel ? StringFormat(" [level %d only]", targetLevel) : " [all levels]");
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
int GridBucketForLevel(int level, int gridLevels)
{
   int bucketSize = MathMax(1, gridLevels / 3);
   return (int)MathMin(level / bucketSize, 2);
}

void GridBucketPriceRange(int bucket, int gridLevels, double lo, double step, double &minPrice, double &maxPrice)
{
   int bucketSize = MathMax(1, gridLevels / 3);
   int startIdx = bucket * bucketSize;
   int endIdx   = (bucket == 2) ? (gridLevels - 1) : MathMin(bucketSize * (bucket + 1) - 1, gridLevels - 1);
   minPrice = lo + step * startIdx;
   maxPrice = lo + step * endIdx;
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

      // Max Re-Arm Limit Counter & Zone Exhaustion Guard: ANY bucket's
      // genuine TP win counts toward this level's own re-arm cap (unlike
      // the TP1-only trigger below, this isn't gated to bucket 0).
      if(gi >= 0 && isGenuineTp)
         HandleZoneRearm(gridId, level);

      // TP1 trigger: only an actual broker-side take-profit fill on a
      // TP1-bucket leg counts -- see isGenuineTp above for why stop-outs/
      // manual closes are excluded (moving the rest of the grid to
      // breakeven and partial-closing its worst legs off the back of a
      // loss, not a win, would be wrong).
      if(gi >= 0 && isGenuineTp && GridBucketForLevel(level, g_gridDeploys[gi].gridLevels) == 0)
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
      PrintFormat("BridgeEA: grid %d TP1 hit - no remaining legs to breakeven/partial-close", gridId);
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
      if(be > 0)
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
   PrintFormat("BridgeEA: grid %d TP1 hit - breakeven applied to winning legs, closing %d of %d remaining leg(s) (worst P&L/lot first, %.1f%%)",
               gridId, closed, count, pct);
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
      if(!IsGridMagic(magic))
         continue;
      int legGridId, legLevel;
      ParseGridMagic(magic, legGridId, legLevel);
      if(legGridId != gridId)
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
      Print("BridgeEA: SET_RUNNER_ISOLATION missing enabled flag: ", payloadJson);
      return;
   }
   string orderId = "";
   if(!JsonExtractString(payloadJson, "orderId", orderId) || StringLen(orderId) == 0)
   {
      Print("BridgeEA: SET_RUNNER_ISOLATION missing orderId (the grid's deployId): ", payloadJson);
      return;
   }
   int gi = FindGridDeployByOrderId(orderId);
   if(gi < 0)
   {
      Print("BridgeEA: SET_RUNNER_ISOLATION rejected - no grid deploy known for orderId ", orderId);
      return;
   }
   g_gridDeploys[gi].runnerIsolation = enabled;
   PrintFormat("BridgeEA: Runner Isolation %s for grid %d (%s)",
               enabled ? "ENABLED" : "disabled", g_gridDeploys[gi].gridId, orderId);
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

      ulong  tickets[];
      double pnlPerLot[];
      int count = CollectGridLegsRanked(g_gridDeploys[gi].gridId, tickets, pnlPerLot);
      if(count == 0)
      {
         // Grid is finished -- nothing left to isolate runners from.
         g_gridDeploys[gi].runnerIsolation = false;
         PrintFormat("BridgeEA: Runner Isolation auto-disarmed for grid %d (%s) - no open legs left",
                     g_gridDeploys[gi].gridId, g_gridDeploys[gi].deployId);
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
            EALog(StringFormat("BridgeEA: Runner Isolation harvested leg %I64u of grid %d (floating P&L/lot %.2f, best %d leg(s) protected)",
                        tickets[i], g_gridDeploys[gi].gridId, pnlPerLot[i], protectCount));
      }
   }
}

#endif // STRATEGY_X_GRID_MQH
