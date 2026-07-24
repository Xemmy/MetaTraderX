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
//    "outerSL":N,"totalRiskPercent":N}}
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

//--- grid deploy bookkeeping (mirrors GroupInfo for tranche groups) ---------
struct GridDeployInfo
{
   int    gridId;
   string deployId;
   string symbol;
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

   bool hasDeployId = JsonExtractString(payloadJson, "deployId", deployId);
   bool hasSymbol   = JsonExtractString(payloadJson, "symbol", symbolName);
   bool hasDir      = JsonExtractString(payloadJson, "direction", direction);
   bool hasStart    = JsonExtractNumber(payloadJson, "rangeStart", rangeStart);
   bool hasEnd      = JsonExtractNumber(payloadJson, "rangeEnd", rangeEnd);
   bool hasLevels   = JsonExtractNumber(payloadJson, "gridLevels", gridLevelsField);
   bool hasOuterSL  = JsonExtractNumber(payloadJson, "outerSL", outerSL);
   bool hasRisk     = JsonExtractNumber(payloadJson, "totalRiskPercent", totalRiskPercent);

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
   RegisterGridDeploy(gridId, deployId, symbolName);

   double minVol = SymbolInfoDouble(symbolName, SYMBOL_VOLUME_MIN);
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

      if(SubmitGridLevel(gridId, level, symbolName, tick, levelPrice, isBuySide, lots, outerSL, deployId))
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
                      bool isBuySide, double lots, double outerSL, string deployId)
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

void RegisterGridDeploy(int gridId, string deployId, string symbolName)
{
   int n = ArraySize(g_gridDeploys);
   ArrayResize(g_gridDeploys, n + 1);
   g_gridDeploys[n].gridId   = gridId;
   g_gridDeploys[n].deployId = deployId;
   g_gridDeploys[n].symbol   = symbolName;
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
   }
}

#endif // STRATEGY_X_GRID_MQH
