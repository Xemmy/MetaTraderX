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
//    "outerSL":N,"totalRiskPercent":N,"tp1":N,"tp2":N,"tp3":N}}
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
// GetFillingMode, IsOurMagic, PipsToPoints, RecordPendingEntrySubmit,
// TakePendingEntryLatency, TakePendingCloseLatency. MQL5 resolves calls
// across the whole compiled module, so declaration order between this file
// and BridgeEA.mq5 does not matter.
//
#ifndef STRATEGY_X_GRID_MQH
#define STRATEGY_X_GRID_MQH

input group "=== Strategy X Grid ==="
input int    InpGridMagicOffset     = 500000;      // offset added to InpMagicBase so grid magics never collide with tranche groups
input double InpGridSlippagePips    = 2.0;          // OrderSendAsync deviation tolerance for grid legs, broker-normalized (see PipsToPoints)
input int    InpMaxGridLevels       = 10;           // hard local ceiling on gridLevels per deploy (CLAUDE.md-style position-size cap)
input double InpGridTP1ClosePct     = 50.0;         // % of this grid's remaining legs (worst floating P&L/lot first) closed when a TP1 leg fills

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
};

GridDeployInfo g_gridDeploys[];
int            g_gridSeq = 0;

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

   if(!hasDeployId)
   {
      Print("BridgeEA: DEPLOY_STRATEGY_X missing deployId, cannot report status, discarding: ", payloadJson);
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

   double step = (hi - lo) / (gridLevels - 1);

   // Even split of the requested total account risk across every level.
   double riskPerLevel = totalRiskPercent / gridLevels;

   int gridId = ++g_gridSeq;
   RegisterGridDeploy(gridId, deployId, symbolName, gridLevels, hasTp1 ? tp1 : 0, hasTp2 ? tp2 : 0, hasTp3 ? tp3 : 0);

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
      rawLots = MathMin(rawLots, InpMaxLotCap); // hard position-size cap (CLAUDE.md), same as EXECUTE_ORDER
      double lots = NormalizeVolume(symbolName, rawLots);
      if(lots < minVol)
         continue; // risk split too thin for this level at the broker's min lot -- skip, don't round up and over-risk

      int bucket = GridBucketForLevel(level, gridLevels);
      double legTp = hasTpForLevel[bucket] ? NormalizePrice(symbolName, tpForLevel[bucket]) : 0;

      if(SubmitGridLevel(gridId, level, symbolName, tick, levelPrice, isBuySide, lots, outerSL, legTp, deployId))
         placed++;
   }

   if(placed == 0)
   {
      Print("BridgeEA: grid deploy ", deployId, " placed zero levels (all below broker minimum lot)");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
   }
}

//+------------------------------------------------------------------+
//| Submits one grid leg: market order if within one spread of the    |
//| current price, otherwise a pending BUY_LIMIT/SELL_LIMIT.          |
//+------------------------------------------------------------------+
bool SubmitGridLevel(int gridId, int level, string symbolName, const MqlTick &tick, double levelPrice,
                      bool isBuySide, double lots, double outerSL, double legTp, string deployId)
{
   double point = SymbolInfoDouble(symbolName, SYMBOL_POINT);
   double spread = tick.ask - tick.bid;
   bool atMarket = isBuySide
                      ? MathAbs(levelPrice - tick.ask) <= spread + point
                      : MathAbs(levelPrice - tick.bid) <= spread + point;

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

   if(atMarket)
   {
      req.action = TRADE_ACTION_DEAL;
      req.type   = isBuySide ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
      req.price  = isBuySide ? tick.ask : tick.bid;
   }
   else
   {
      req.action = TRADE_ACTION_PENDING;
      req.type   = isBuySide ? ORDER_TYPE_BUY_LIMIT : ORDER_TYPE_SELL_LIMIT;
      req.price  = levelPrice;
   }

   RecordPendingEntrySubmit((long)req.magic, GetTickCount());

   if(!OrderSendAsync(req, res))
   {
      PrintFormat("BridgeEA: grid level %d submit failed for %s, err=%d", level, deployId, GetLastError());
      return false;
   }
   return true;
}

//+------------------------------------------------------------------+
//| Grid magic numbering / bookkeeping                                 |
//+------------------------------------------------------------------+
long MagicForGridLevel(int gridId, int level)
{
   return InpMagicBase + InpGridMagicOffset + (long)gridId * 100 + level;
}

bool IsGridMagic(long magic)
{
   return IsOurMagic(magic) && (magic - InpMagicBase) >= InpGridMagicOffset;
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

void RegisterGridDeploy(int gridId, string deployId, string symbolName, int gridLevels, double tp1, double tp2, double tp3)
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

      // TP1 trigger: only an actual broker-side take-profit fill on a
      // TP1-bucket leg counts -- a stop-out (DEAL_REASON_SL) or manual
      // close (DEAL_REASON_CLIENT) on that same leg must NOT be treated as
      // "TP1 hit", since that would move the rest of the grid to breakeven
      // and partial-close its worst legs off the back of a loss, not a win.
      if(gi >= 0 && !stillOpen && HistoryDealGetInteger(dealTicket, DEAL_REASON) == DEAL_REASON_TP
         && GridBucketForLevel(level, g_gridDeploys[gi].gridLevels) == 0)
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

   // Collect this grid's remaining open legs once -- reused for both the
   // breakeven sweep and the worst-ranked partial close below.
   ulong  tickets[];
   double pnlPerLot[];
   int    count = 0;
   int    total = PositionsTotal();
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

      // Breakeven sweep: only currently-winning legs, same "leave losers
      // alone" rule GlobalBreakevenManager already follows.
      if(PositionGetDouble(POSITION_PROFIT) > 0)
      {
         double be = ComputeFeeInclusiveBreakeven(ticket);
         if(be > 0)
            ModifyStopLossAsync(ticket, be);
      }
   }

   if(count == 0)
   {
      PrintFormat("BridgeEA: grid %d TP1 hit - no remaining legs to breakeven/partial-close", gridId);
      return;
   }

   // Worst-ranked partial close: ascending floating P&L per lot, worst
   // first (simple insertion sort -- grid sizes are small, InpMaxGridLevels
   // caps at InpMaxGridLevels legs per grid).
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

#endif // STRATEGY_X_GRID_MQH
