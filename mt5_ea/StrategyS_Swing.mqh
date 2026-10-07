//+------------------------------------------------------------------+
//|                                               StrategyS_Swing.mqh |
//|                                          Trade Manager Ecosystem |
//+------------------------------------------------------------------+
//
// DEPLOY_STRATEGY_S_SWING handling for BridgeEA.mq5: a trend-following swing
// strategy that holds for days. Plus the plumbing shared by the two
// "standing" strategies (Strategy N Night Scalp and this one): the
// STOP_STRATEGY_DEPLOY handler, the STRATEGY_DEPLOYS_STATUS broadcast, and
// persistence across EA restarts. It lives here because this file is
// included after StrategyN_NightScalp.mqh and so sees both registries.
//
// Wire format (matches vps_bridge/src/schemas/deployStrategySSwing.schema.ts):
//   {"type":"DEPLOY_STRATEGY_S_SWING","payload":{"deployId":"...",
//    "symbol":"...","totalRiskPercent":N,"rewardRiskRatio":N,
//    "atrSlMultiplier":N,"adxMin":N,"maxHoldDays":N,"trailingStop":false}}
// Every field but deployId/symbol/totalRiskPercent is optional and falls
// back to the matching InpSw* default below.
//
// Trend (read off the last CLOSED D1 bar): EMA(InpSwFastEma) above
// EMA(InpSwSlowEma) with both rising -> uptrend; below with both falling ->
// downtrend; anything else is no trend. D1 ADX(InpSwAdxPeriod) must also be
// at or above adxMin.
// Entry (checked once per closed H4 bar): in an uptrend the closed H4 bar's
// low touched EMA(InpSwPullbackEma) on H4 and the bar closed back above it,
// bullish -> BUY. Mirror for a downtrend -> SELL. No new entries on Friday
// from InpSwFridayCutoffHourServer (server time) on, so a fresh position
// never opens straight into a weekend gap. One position per deploy.
//
// Exits: broker-side SL at MAX(H4 ATR x atrSlMultiplier, just beyond the
// pullback bar's extreme); broker-side TP at rewardRiskRatio x that SL
// distance. A position open longer than maxHoldDays is force-closed at
// market. `trailingStop` arms the shared Chandelier trail
// (ArmTrailingForDeploy) for the deploy.
//
// Magic numbers: InpMagicBase + MTX_SWING_MAGIC_OFFSET + deployIdx. The
// band is [MTX_SWING_MAGIC_OFFSET, MTX_RETIRED_ENVELOPES_MAGIC_OFFSET) -- see
// MagicBands.mqh.
//
// Persistence: both standing registries are written as one JSON snapshot
// (StandingStrategyStateFilename) on every state change, every
// InpChandelierCheckSec as a crash safety net, and on OnDeinit; restored in
// OnInit and reconciled against the live positions carrying each deploy's
// magic. Unlike the grid snapshot, a deploy with no live position is NOT
// dropped on restore -- a standing strategy is meant to keep watching while
// flat; only STOP_STRATEGY_DEPLOY ends it.
//
#ifndef STRATEGY_S_SWING_MQH
#define STRATEGY_S_SWING_MQH

input group "=== Strategy S Swing ==="
input double InpSwDefaultRewardRisk         = 2.0;   // TP = SL distance x this, when a deploy omits rewardRiskRatio
input double InpSwDefaultAtrSlMultiplier    = 1.5;   // SL floor = H4 ATR x this, when a deploy omits atrSlMultiplier
input double InpSwDefaultAdxMin             = 20.0;  // entries only while D1 ADX >= this, when a deploy omits adxMin
input int    InpSwDefaultMaxHoldDays        = 10;    // time exit, when a deploy omits maxHoldDays
input int    InpSwFastEma                   = 50;    // D1 trend EMA (fast)
input int    InpSwSlowEma                   = 200;   // D1 trend EMA (slow)
input int    InpSwAdxPeriod                 = 14;    // D1 ADX period
input int    InpSwPullbackEma               = 20;    // H4 pullback EMA
input int    InpSwAtrPeriod                 = 14;    // H4 ATR period for the SL
input double InpSwSlBufferAtr               = 0.1;   // extra buffer beyond the pullback bar's extreme, in H4 ATRs
input int    InpSwFridayCutoffHourServer    = 16;    // no new entries on Friday from this SERVER hour on
input double InpSwSlippagePips              = 3.0;   // OrderSendAsync deviation tolerance
input bool   InpSwTesterDeploy              = false; // Strategy Tester only: auto-deploy Strategy S on the chart symbol at start
input double InpSwTesterRiskPercent         = 1.0;   // risk % for that tester deploy

struct SwDeployInfo
{
   int      deployIdx;
   string   deployId;
   string   symbol;
   double   riskPercent;
   double   rewardRiskRatio;
   double   atrSlMultiplier;
   double   adxMin;
   int      maxHoldDays;
   bool     trailingStop;
   int      d1FastHandle;
   int      d1SlowHandle;
   int      d1AdxHandle;
   int      h4EmaHandle;
   int      h4AtrHandle;
   datetime lastBarTime;      // last H4 bar evaluated
   bool     positionActive;
   ulong    openTicket;
   datetime entryBarTime;
   datetime dayKey;           // server date tradesToday counts for
   int      tradesToday;
   bool     stopping;
   string   state;
   string   lastReason;
};

SwDeployInfo g_swDeploys[];
int          g_swSeq = 0;

//+------------------------------------------------------------------+
//| Indicator handles                                                 |
//+------------------------------------------------------------------+
bool SwEnsureHandles(int i)
{
   string sym = g_swDeploys[i].symbol;
   if(g_swDeploys[i].d1FastHandle == INVALID_HANDLE)
      g_swDeploys[i].d1FastHandle = iMA(sym, PERIOD_D1, InpSwFastEma, 0, MODE_EMA, PRICE_CLOSE);
   if(g_swDeploys[i].d1SlowHandle == INVALID_HANDLE)
      g_swDeploys[i].d1SlowHandle = iMA(sym, PERIOD_D1, InpSwSlowEma, 0, MODE_EMA, PRICE_CLOSE);
   if(g_swDeploys[i].d1AdxHandle == INVALID_HANDLE)
      g_swDeploys[i].d1AdxHandle = iADX(sym, PERIOD_D1, InpSwAdxPeriod);
   if(g_swDeploys[i].h4EmaHandle == INVALID_HANDLE)
      g_swDeploys[i].h4EmaHandle = iMA(sym, PERIOD_H4, InpSwPullbackEma, 0, MODE_EMA, PRICE_CLOSE);
   if(g_swDeploys[i].h4AtrHandle == INVALID_HANDLE)
      g_swDeploys[i].h4AtrHandle = iATR(sym, PERIOD_H4, InpSwAtrPeriod);
   return g_swDeploys[i].d1FastHandle != INVALID_HANDLE && g_swDeploys[i].d1SlowHandle != INVALID_HANDLE
       && g_swDeploys[i].d1AdxHandle != INVALID_HANDLE && g_swDeploys[i].h4EmaHandle != INVALID_HANDLE
       && g_swDeploys[i].h4AtrHandle != INVALID_HANDLE;
}

void SwReleaseHandles(int i)
{
   if(g_swDeploys[i].d1FastHandle != INVALID_HANDLE) IndicatorRelease(g_swDeploys[i].d1FastHandle);
   if(g_swDeploys[i].d1SlowHandle != INVALID_HANDLE) IndicatorRelease(g_swDeploys[i].d1SlowHandle);
   if(g_swDeploys[i].d1AdxHandle != INVALID_HANDLE)  IndicatorRelease(g_swDeploys[i].d1AdxHandle);
   if(g_swDeploys[i].h4EmaHandle != INVALID_HANDLE)  IndicatorRelease(g_swDeploys[i].h4EmaHandle);
   if(g_swDeploys[i].h4AtrHandle != INVALID_HANDLE)  IndicatorRelease(g_swDeploys[i].h4AtrHandle);
   g_swDeploys[i].d1FastHandle = INVALID_HANDLE;
   g_swDeploys[i].d1SlowHandle = INVALID_HANDLE;
   g_swDeploys[i].d1AdxHandle  = INVALID_HANDLE;
   g_swDeploys[i].h4EmaHandle  = INVALID_HANDLE;
   g_swDeploys[i].h4AtrHandle  = INVALID_HANDLE;
}

void SwRemoveDeploy(int i)
{
   SwReleaseHandles(i);
   int n = ArraySize(g_swDeploys);
   for(int j = i; j < n - 1; j++)
      g_swDeploys[j] = g_swDeploys[j + 1];
   ArrayResize(g_swDeploys, n - 1);
}

void SwReject(const string deployId, const string reason, const string payloadJson)
{
   LogError("BridgeEA: DEPLOY_STRATEGY_S_SWING rejected - " + reason + ": " + payloadJson);
   SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
}

//+------------------------------------------------------------------+
//| DEPLOY_STRATEGY_S_SWING entry point                               |
//+------------------------------------------------------------------+
void HandleDeployStrategySSwing(const string &payloadJson)
{
   string deployId, symbolName;
   double totalRiskPercent = 0;
   double rewardRisk       = InpSwDefaultRewardRisk;
   double atrSlMult        = InpSwDefaultAtrSlMultiplier;
   double adxMin           = InpSwDefaultAdxMin;
   double maxHoldField     = InpSwDefaultMaxHoldDays;
   bool   trailingStop     = false;

   if(!JsonExtractString(payloadJson, "deployId", deployId) || StringLen(deployId) == 0)
   {
      LogError("BridgeEA: DEPLOY_STRATEGY_S_SWING missing deployId, cannot report status, discarding: " + payloadJson);
      return;
   }
   bool hasSymbol = JsonExtractString(payloadJson, "symbol", symbolName);
   bool hasRisk   = JsonExtractNumber(payloadJson, "totalRiskPercent", totalRiskPercent);
   JsonExtractNumber(payloadJson, "rewardRiskRatio", rewardRisk);
   JsonExtractNumber(payloadJson, "atrSlMultiplier", atrSlMult);
   JsonExtractNumber(payloadJson, "adxMin", adxMin);
   JsonExtractNumber(payloadJson, "maxHoldDays", maxHoldField);
   JsonExtractBool(payloadJson, "trailingStop", trailingStop);

   if(g_emergencyHalt)
      { SwReject(deployId, "EMERGENCY_HALT active (equity kill-switch tripped)", payloadJson); return; }
   if(!hasSymbol || !hasRisk)
      { SwReject(deployId, "missing symbol/totalRiskPercent", payloadJson); return; }
   if(totalRiskPercent <= 0 || totalRiskPercent > 5)
      { SwReject(deployId, "totalRiskPercent outside (0, 5]", payloadJson); return; }
   int maxHoldDays = (int)MathRound(maxHoldField);
   if(rewardRisk <= 0 || atrSlMult <= 0 || adxMin <= 0 || maxHoldDays < 1)
      { SwReject(deployId, "non-positive reward/risk, ATR multiplier, ADX or hold-days setting", payloadJson); return; }
   if(FindStandingDeployById(deployId))
      { SwReject(deployId, "deployId already deployed", payloadJson); return; }
   if(g_swSeq >= MTX_RETIRED_ENVELOPES_MAGIC_OFFSET - MTX_SWING_MAGIC_OFFSET - 1)
      { SwReject(deployId, "magic band exhausted", payloadJson); return; }
   if(!MQLInfoInteger(MQL_TRADE_ALLOWED))
      { SwReject(deployId, "AutoTrading disabled", payloadJson); return; }
   if(!SymbolSelect(symbolName, true))
      { SwReject(deployId, "unknown symbol " + symbolName, payloadJson); return; }

   int idx = ArraySize(g_swDeploys);
   ArrayResize(g_swDeploys, idx + 1);
   g_swDeploys[idx].deployIdx       = ++g_swSeq;
   g_swDeploys[idx].deployId        = deployId;
   g_swDeploys[idx].symbol          = symbolName;
   g_swDeploys[idx].riskPercent     = totalRiskPercent;
   g_swDeploys[idx].rewardRiskRatio = rewardRisk;
   g_swDeploys[idx].atrSlMultiplier = atrSlMult;
   g_swDeploys[idx].adxMin          = adxMin;
   g_swDeploys[idx].maxHoldDays     = maxHoldDays;
   g_swDeploys[idx].trailingStop    = trailingStop;
   g_swDeploys[idx].d1FastHandle    = INVALID_HANDLE;
   g_swDeploys[idx].d1SlowHandle    = INVALID_HANDLE;
   g_swDeploys[idx].d1AdxHandle     = INVALID_HANDLE;
   g_swDeploys[idx].h4EmaHandle     = INVALID_HANDLE;
   g_swDeploys[idx].h4AtrHandle     = INVALID_HANDLE;
   g_swDeploys[idx].lastBarTime     = 0;
   g_swDeploys[idx].positionActive  = false;
   g_swDeploys[idx].openTicket      = 0;
   g_swDeploys[idx].entryBarTime    = 0;
   g_swDeploys[idx].dayKey          = 0;
   g_swDeploys[idx].tradesToday     = 0;
   g_swDeploys[idx].stopping        = false;
   g_swDeploys[idx].state           = "IDLE";
   g_swDeploys[idx].lastReason      = "";

   if(!SwEnsureHandles(idx))
   {
      SwRemoveDeploy(idx);
      g_swSeq--;
      SwReject(deployId, StringFormat("indicator handle creation failed for %s (err=%d)", symbolName, GetLastError()), payloadJson);
      return;
   }

   if(trailingStop)
      ArmTrailingForDeploy(deployId);

   LogInfo(StringFormat("BridgeEA: Strategy S Swing armed for %s (deploy %s) - R:R %.2f, SL ATR x%.2f, D1 ADX >= %.1f, max hold %d day(s), risk %.2f%%",
               symbolName, deployId, rewardRisk, atrSlMult, adxMin, maxHoldDays, totalRiskPercent));
   PersistStandingStrategyState();
   SendStrategyDeploysStatus();
}

//+------------------------------------------------------------------+
//| Per-deploy closed-H4-bar sweep -- called every OnTick (inside the |
//| g_AutoStrategyActive gate).                                       |
//+------------------------------------------------------------------+
void StrategySSwingUpdate()
{
   for(int i = ArraySize(g_swDeploys) - 1; i >= 0; i--)
   {
      if(g_swDeploys[i].stopping)
         continue;

      string sym = g_swDeploys[i].symbol;
      datetime barTime = iTime(sym, PERIOD_H4, 0);
      if(barTime == 0 || barTime == g_swDeploys[i].lastBarTime)
         continue;
      g_swDeploys[i].lastBarTime = barTime;

      if(g_swDeploys[i].positionActive && g_swDeploys[i].openTicket == 0)
      {
         long staleShift = iBarShift(sym, PERIOD_H4, g_swDeploys[i].entryBarTime, false);
         if(staleShift > 1)
            g_swDeploys[i].positionActive = false;
      }

      if(g_swDeploys[i].positionActive)
      {
         g_swDeploys[i].state = "IN_POSITION";
         CheckSwTimeExit(i);
         continue;
      }

      MqlDateTime sdt;
      TimeToStruct(TimeTradeServer(), sdt);
      datetime today = (datetime)((long)TimeTradeServer() - (long)(sdt.hour * 3600 + sdt.min * 60 + sdt.sec));
      if(today != g_swDeploys[i].dayKey)
      {
         g_swDeploys[i].dayKey      = today;
         g_swDeploys[i].tradesToday = 0;
      }

      string reason = "";
      if(g_emergencyHalt)
         reason = "emergency halt";
      else if(!MQLInfoInteger(MQL_TRADE_ALLOWED))
         reason = "AutoTrading disabled";
      else if(sdt.day_of_week == 5 && sdt.hour >= InpSwFridayCutoffHourServer)
         reason = "Friday cutoff";
      else if(sdt.day_of_week == 6 || sdt.day_of_week == 0)
         reason = "weekend";
      if(StringLen(reason) > 0)
      {
         g_swDeploys[i].state      = "BLOCKED";
         g_swDeploys[i].lastReason = reason;
         continue;
      }
      g_swDeploys[i].state      = "IDLE";
      g_swDeploys[i].lastReason = "";

      EvaluateSwEntry(i);
   }
}

void EvaluateSwEntry(int i)
{
   if(!SwEnsureHandles(i))
   {
      LogWarn(StringFormat("BridgeEA: Strategy S deploy %s - indicator handles unavailable (err=%d), skipping bar", g_swDeploys[i].deployId, GetLastError()));
      return;
   }
   string sym = g_swDeploys[i].symbol;

   // D1 values at shift 1 (last closed day) and 2 (the day before), for slope.
   double fast[], slow[], adx[], ema[], atr[];
   ArraySetAsSeries(fast, true);
   ArraySetAsSeries(slow, true);
   if(CopyBuffer(g_swDeploys[i].d1FastHandle, 0, 1, 2, fast) < 2) return;
   if(CopyBuffer(g_swDeploys[i].d1SlowHandle, 0, 1, 2, slow) < 2) return;
   if(CopyBuffer(g_swDeploys[i].d1AdxHandle, 0, 1, 1, adx) <= 0)  return;
   if(CopyBuffer(g_swDeploys[i].h4EmaHandle, 0, 1, 1, ema) <= 0)  return;
   if(CopyBuffer(g_swDeploys[i].h4AtrHandle, 0, 1, 1, atr) <= 0)  return;
   MqlRates bar[];
   if(CopyRates(sym, PERIOD_H4, 1, 1, bar) <= 0)
      return;
   if(atr[0] <= 0 || ema[0] <= 0)
      return;

   if(adx[0] < g_swDeploys[i].adxMin)
      return; // no real trend on D1

   // With ArraySetAsSeries, [0] is shift 1 (latest closed day), [1] is shift 2.
   bool upTrend   = fast[0] > slow[0] && fast[0] > fast[1] && slow[0] > slow[1];
   bool downTrend = fast[0] < slow[0] && fast[0] < fast[1] && slow[0] < slow[1];

   if(upTrend && bar[0].low <= ema[0] && bar[0].close > ema[0] && bar[0].close > bar[0].open)
      OpenSwPosition(i, ORDER_TYPE_BUY, bar[0], atr[0]);
   else if(downTrend && bar[0].high >= ema[0] && bar[0].close < ema[0] && bar[0].close < bar[0].open)
      OpenSwPosition(i, ORDER_TYPE_SELL, bar[0], atr[0]);
}

void OpenSwPosition(int i, ENUM_ORDER_TYPE orderType, const MqlRates &pullbackBar, double atr)
{
   string sym      = g_swDeploys[i].symbol;
   string deployId = g_swDeploys[i].deployId;

   if(g_emergencyHalt)
      return;

   MqlTick tick;
   if(!SymbolInfoTick(sym, tick))
      return;

   bool isBuy = (orderType == ORDER_TYPE_BUY);
   double entryPrice = isBuy ? tick.ask : tick.bid;
   double buffer = atr * InpSwSlBufferAtr;
   double structureDistance = isBuy ? entryPrice - (pullbackBar.low - buffer)
                                    : (pullbackBar.high + buffer) - entryPrice;
   double slDistance = MathMax(atr * g_swDeploys[i].atrSlMultiplier, structureDistance);
   if(slDistance <= 0)
      return;
   double tpDistance = slDistance * g_swDeploys[i].rewardRiskRatio;

   double sl = isBuy ? entryPrice - slDistance : entryPrice + slDistance;
   double tp = isBuy ? entryPrice + tpDistance : entryPrice - tpDistance;

   double lots = CalculateLotSize(sym, g_swDeploys[i].riskPercent, slDistance);
   lots = ApplyLotCap(lots);
   lots = NormalizeVolume(sym, lots);
   if(lots < SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN))
   {
      LogWarn(StringFormat("BridgeEA: Strategy S signal on %s (deploy %s) skipped - computed lot size below broker minimum", sym, deployId));
      g_swDeploys[i].lastReason = "lot size below broker minimum";
      return;
   }

   MqlTradeRequest req;
   MqlTradeResult  res;
   ZeroMemory(req);
   ZeroMemory(res);
   req.action       = TRADE_ACTION_DEAL;
   req.symbol       = sym;
   req.volume       = lots;
   req.type         = orderType;
   req.price        = entryPrice;
   req.sl           = NormalizePrice(sym, sl);
   req.tp           = NormalizePrice(sym, tp);
   req.deviation    = PipsToPoints(sym, InpSwSlippagePips);
   req.magic        = (ulong)MagicForSwDeploy(g_swDeploys[i].deployIdx);
   req.comment      = "SWING";
   req.type_filling = GetFillingMode(sym);
   req.type_time    = ORDER_TIME_GTC;

   RecordPendingEntrySubmit((long)req.magic, GetTickCount());

   if(!OrderSendAsync(req, res))
   {
      LogError(StringFormat("BridgeEA: Strategy S entry submit failed for %s (deploy %s), err=%d retcode=%d", sym, deployId, GetLastError(), res.retcode));
      return;
   }

   g_swDeploys[i].tradesToday++;
   g_swDeploys[i].positionActive = true;
   g_swDeploys[i].entryBarTime   = g_swDeploys[i].lastBarTime;
   g_swDeploys[i].state          = "IN_POSITION";
   LogInfo(StringFormat("BridgeEA: Strategy S %s on %s (deploy %s) - entry %.5f, SL %.5f, TP %.5f, %.2f lot(s)",
               isBuy ? "BUY" : "SELL", sym, deployId, entryPrice, sl, tp, lots));
   PersistStandingStrategyState();
}

void CheckSwTimeExit(int i)
{
   ulong ticket = g_swDeploys[i].openTicket;
   if(ticket == 0 || !PositionSelectByTicket(ticket))
      return;
   datetime opened = (datetime)PositionGetInteger(POSITION_TIME);
   if((long)(TimeCurrent() - opened) < (long)g_swDeploys[i].maxHoldDays * 86400)
      return;
   if(ClosePositionAsync(ticket))
      LogInfo(StringFormat("BridgeEA: Strategy S time exit on %s (deploy %s) - open %d day(s) without hitting TP/SL",
                  g_swDeploys[i].symbol, g_swDeploys[i].deployId, g_swDeploys[i].maxHoldDays));
   else
      LogError(StringFormat("BridgeEA: Strategy S time-exit close failed on %s (deploy %s), err=%d",
                  g_swDeploys[i].symbol, g_swDeploys[i].deployId, GetLastError()));
}

//+------------------------------------------------------------------+
//| Magic numbering / bookkeeping                                     |
//+------------------------------------------------------------------+
long MagicForSwDeploy(int deployIdx)
{
   return InpMagicBase + MTX_SWING_MAGIC_OFFSET + deployIdx;
}

bool IsSwMagic(long magic)
{
   long rel = magic - InpMagicBase;
   return IsOurMagic(magic) && rel >= MTX_SWING_MAGIC_OFFSET && rel < MTX_RETIRED_ENVELOPES_MAGIC_OFFSET;
}

int FindSwDeployByMagic(long magic)
{
   int deployIdx = (int)(magic - InpMagicBase - MTX_SWING_MAGIC_OFFSET);
   for(int i = 0; i < ArraySize(g_swDeploys); i++)
      if(g_swDeploys[i].deployIdx == deployIdx)
         return i;
   return -1;
}

int FindSwDeployById(const string deployId)
{
   for(int i = 0; i < ArraySize(g_swDeploys); i++)
      if(g_swDeploys[i].deployId == deployId)
         return i;
   return -1;
}

void HandleSwDealTransaction(long magic, ulong dealTicket)
{
   int i = FindSwDeployByMagic(magic);
   string deployId = (i >= 0) ? g_swDeploys[i].deployId : "";

   ulong  positionId     = (ulong)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);
   long   entry          = HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
   double price          = HistoryDealGetDouble(dealTicket, DEAL_PRICE);
   double volume         = HistoryDealGetDouble(dealTicket, DEAL_VOLUME);
   double dealProfit     = HistoryDealGetDouble(dealTicket, DEAL_PROFIT);
   double dealCommission = HistoryDealGetDouble(dealTicket, DEAL_COMMISSION);
   double dealSwap       = HistoryDealGetDouble(dealTicket, DEAL_SWAP);

   if(entry == DEAL_ENTRY_IN)
   {
      if(i >= 0)
      {
         g_swDeploys[i].openTicket     = positionId;
         g_swDeploys[i].positionActive = true;
         g_swDeploys[i].state          = "IN_POSITION";
      }
      long latency = TakePendingEntryLatency(magic, GetTickCount());
      SendTradeUpdate(deployId, (long)positionId, "FILLED", price, volume, "SWING", dealProfit, dealCommission, dealSwap, latency);
   }
   else if(entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY)
   {
      bool stillOpen = PositionSelectByTicket(positionId);
      long latency = TakePendingCloseLatency((long)positionId, GetTickCount());
      SendTradeUpdate(deployId, (long)positionId, stillOpen ? "PARTIAL" : "CLOSED", price, volume, "SWING", dealProfit, dealCommission, dealSwap, latency);
      if(!stillOpen && i >= 0)
      {
         g_swDeploys[i].openTicket     = 0;
         g_swDeploys[i].positionActive = false;
         g_swDeploys[i].state          = "IDLE";
      }
   }
   PersistStandingStrategyState();
}

//====================================================================
// Shared standing-strategy plumbing (Strategy N + Strategy S)
//====================================================================

bool FindStandingDeployById(const string deployId)
{
   return FindNsDeployById(deployId) >= 0 || FindSwDeployById(deployId) >= 0;
}

// Live positions carrying `magic`; `firstTicket` gets the first one found.
int CountPositionsWithMagic(long magic, ulong &firstTicket)
{
   firstTicket = 0;
   int count = 0;
   for(int p = PositionsTotal() - 1; p >= 0; p--)
   {
      ulong ticket = PositionGetTicket(p);
      if(ticket == 0)
         continue;
      if(PositionGetInteger(POSITION_MAGIC) != magic)
         continue;
      if(firstTicket == 0)
         firstTicket = ticket;
      count++;
   }
   return count;
}

int ClosePositionsWithMagic(long magic)
{
   int ordered = 0;
   for(int p = PositionsTotal() - 1; p >= 0; p--)
   {
      ulong ticket = PositionGetTicket(p);
      if(ticket == 0 || PositionGetInteger(POSITION_MAGIC) != magic)
         continue;
      if(ClosePositionAsync(ticket))
         ordered++;
      else
         LogError(StringFormat("BridgeEA: STOP_STRATEGY_DEPLOY close of ticket %I64u failed, err=%d", ticket, GetLastError()));
   }
   return ordered;
}

//+------------------------------------------------------------------+
//| STOP_STRATEGY_DEPLOY entry point. Without closePositions the      |
//| deploy is removed immediately and its open position (if any) keeps|
//| its broker-side SL/TP. With closePositions the position is ordered|
//| closed and the deploy lingers as "stopping" until it is flat, so  |
//| the closing deal still reports under its deployId.                |
//+------------------------------------------------------------------+
void HandleStopStrategyDeploy(const string &payloadJson)
{
   string deployId;
   if(!JsonExtractString(payloadJson, "deployId", deployId) || StringLen(deployId) == 0)
   {
      LogError("BridgeEA: STOP_STRATEGY_DEPLOY rejected - missing deployId: " + payloadJson);
      return;
   }
   bool closePositions = false;
   JsonExtractBool(payloadJson, "closePositions", closePositions);

   int ni = FindNsDeployById(deployId);
   int si = FindSwDeployById(deployId);
   if(ni < 0 && si < 0)
   {
      LogWarn("BridgeEA: STOP_STRATEGY_DEPLOY rejected - no standing Strategy N/S deploy with id " + deployId);
      SendStrategyDeploysStatus();
      return;
   }

   DisarmTrailingForDeploy(deployId);
   long magic = (ni >= 0) ? MagicForNsDeploy(g_nsDeploys[ni].deployIdx) : MagicForSwDeploy(g_swDeploys[si].deployIdx);

   if(closePositions)
   {
      int ordered = ClosePositionsWithMagic(magic);
      if(ni >= 0) { g_nsDeploys[ni].stopping = true; g_nsDeploys[ni].state = "BLOCKED"; g_nsDeploys[ni].lastReason = "stopping"; }
      else        { g_swDeploys[si].stopping = true; g_swDeploys[si].state = "BLOCKED"; g_swDeploys[si].lastReason = "stopping"; }
      LogInfo(StringFormat("BridgeEA: standing deploy %s stopping - %d position(s) ordered closed", deployId, ordered));
      StandingStrategyHousekeeping(); // removes it at once if it was already flat
   }
   else
   {
      if(ni >= 0) NsRemoveDeploy(ni);
      else        SwRemoveDeploy(si);
      LogInfo("BridgeEA: standing deploy " + deployId + " stopped - any open position keeps its broker-side SL/TP");
   }

   PersistStandingStrategyState();
   SendStrategyDeploysStatus();
}

// Drops "stopping" deploys once no position carries their magic. Called
// from OnTimer and right after a stop.
void StandingStrategyHousekeeping()
{
   bool changed = false;
   ulong unused = 0;
   for(int i = ArraySize(g_nsDeploys) - 1; i >= 0; i--)
   {
      if(g_nsDeploys[i].stopping && CountPositionsWithMagic(MagicForNsDeploy(g_nsDeploys[i].deployIdx), unused) == 0)
      {
         LogInfo("BridgeEA: standing deploy " + g_nsDeploys[i].deployId + " stopped and flat - removed");
         NsRemoveDeploy(i);
         changed = true;
      }
   }
   for(int i = ArraySize(g_swDeploys) - 1; i >= 0; i--)
   {
      if(g_swDeploys[i].stopping && CountPositionsWithMagic(MagicForSwDeploy(g_swDeploys[i].deployIdx), unused) == 0)
      {
         LogInfo("BridgeEA: standing deploy " + g_swDeploys[i].deployId + " stopped and flat - removed");
         SwRemoveDeploy(i);
         changed = true;
      }
   }
   if(changed)
   {
      PersistStandingStrategyState();
      SendStrategyDeploysStatus();
   }
}

//+------------------------------------------------------------------+
//| STRATEGY_DEPLOYS_STATUS broadcast (current state, cached and      |
//| replayed by the bridge). Never carries a ticket.                  |
//+------------------------------------------------------------------+
string StandingDeployStatusJson(const string deployId, const string strategy, const string symbol,
                                const string state, int tradesToday, const string lastReason)
{
   string json = StringFormat("{\"deployId\":\"%s\",\"strategy\":\"%s\",\"symbol\":\"%s\",\"state\":\"%s\",\"tradesToday\":%d",
                              JsonEscape(deployId), strategy, JsonEscape(symbol), state, tradesToday);
   if(StringLen(lastReason) > 0)
      json += StringFormat(",\"lastReason\":\"%s\"", JsonEscape(lastReason));
   return json + "}";
}

void SendStrategyDeploysStatus()
{
   string deploysJson = "";
   for(int i = 0; i < ArraySize(g_nsDeploys); i++)
   {
      if(StringLen(deploysJson) > 0)
         deploysJson += ",";
      deploysJson += StandingDeployStatusJson(g_nsDeploys[i].deployId, "NIGHT_SCALP", g_nsDeploys[i].symbol,
                                              g_nsDeploys[i].state, g_nsDeploys[i].tradesThisSession, g_nsDeploys[i].lastReason);
   }
   for(int i = 0; i < ArraySize(g_swDeploys); i++)
   {
      if(StringLen(deploysJson) > 0)
         deploysJson += ",";
      deploysJson += StandingDeployStatusJson(g_swDeploys[i].deployId, "SWING", g_swDeploys[i].symbol,
                                              g_swDeploys[i].state, g_swDeploys[i].tradesToday, g_swDeploys[i].lastReason);
   }
   string payload = StringFormat("{\"deploys\":[%s],\"timestamp\":%I64d}", deploysJson, EpochMillis());
   SendLine(BuildEnvelope("STRATEGY_DEPLOYS_STATUS", payload));
}

//+------------------------------------------------------------------+
//| Persistence                                                       |
//+------------------------------------------------------------------+
string StandingStrategyStateFilename()
{
   return StringFormat("MTX_StandingStrategies_%s_%d.json",
                       IntegerToString((long)AccountInfoInteger(ACCOUNT_LOGIN)), InpMagicBase);
}

string NsDeployStateJson(int i)
{
   return StringFormat(
      "{\"deployIdx\":%d,\"deployId\":\"%s\",\"symbol\":\"%s\",\"timeframe\":\"%s\",\"riskPercent\":%s,"
      "\"sessionStartHourGmt\":%d,\"sessionEndHourGmt\":%d,\"maxSpreadPips\":%s,\"takeProfitPips\":%s,"
      "\"stopLossAtrMult\":%s,\"maxTradesPerSession\":%d,\"adxMax\":%s,\"trailingStop\":%s,"
      "\"sessionKey\":%I64d,\"tradesThisSession\":%d,\"stopping\":%s}",
      g_nsDeploys[i].deployIdx, JsonEscape(g_nsDeploys[i].deployId), JsonEscape(g_nsDeploys[i].symbol),
      g_nsDeploys[i].timeframeName, DoubleToString(g_nsDeploys[i].riskPercent, 4),
      g_nsDeploys[i].sessionStartGmt, g_nsDeploys[i].sessionEndGmt,
      DoubleToString(g_nsDeploys[i].maxSpreadPips, 4), DoubleToString(g_nsDeploys[i].takeProfitPips, 4),
      DoubleToString(g_nsDeploys[i].stopLossAtrMult, 4), g_nsDeploys[i].maxTradesPerSession,
      DoubleToString(g_nsDeploys[i].adxMax, 4), g_nsDeploys[i].trailingStop ? "true" : "false",
      (long)g_nsDeploys[i].sessionKey, g_nsDeploys[i].tradesThisSession,
      g_nsDeploys[i].stopping ? "true" : "false");
}

string SwDeployStateJson(int i)
{
   return StringFormat(
      "{\"deployIdx\":%d,\"deployId\":\"%s\",\"symbol\":\"%s\",\"riskPercent\":%s,\"rewardRiskRatio\":%s,"
      "\"atrSlMultiplier\":%s,\"adxMin\":%s,\"maxHoldDays\":%d,\"trailingStop\":%s,"
      "\"dayKey\":%I64d,\"tradesToday\":%d,\"stopping\":%s}",
      g_swDeploys[i].deployIdx, JsonEscape(g_swDeploys[i].deployId), JsonEscape(g_swDeploys[i].symbol),
      DoubleToString(g_swDeploys[i].riskPercent, 4), DoubleToString(g_swDeploys[i].rewardRiskRatio, 4),
      DoubleToString(g_swDeploys[i].atrSlMultiplier, 4), DoubleToString(g_swDeploys[i].adxMin, 4),
      g_swDeploys[i].maxHoldDays, g_swDeploys[i].trailingStop ? "true" : "false",
      (long)g_swDeploys[i].dayKey, g_swDeploys[i].tradesToday,
      g_swDeploys[i].stopping ? "true" : "false");
}

// Written on every state change, on the OnTimer safety-net cadence and on
// OnDeinit. Skipped in the Strategy Tester (a backtest must never leave a
// snapshot a live terminal would later resume).
void PersistStandingStrategyState()
{
   if(IsTesterMode())
      return;
   string ns = "", sw = "";
   for(int i = 0; i < ArraySize(g_nsDeploys); i++)
      ns += (StringLen(ns) > 0 ? "," : "") + NsDeployStateJson(i);
   for(int i = 0; i < ArraySize(g_swDeploys); i++)
      sw += (StringLen(sw) > 0 ? "," : "") + SwDeployStateJson(i);
   string json = StringFormat("{\"schemaVersion\":1,\"nsSeq\":%d,\"swSeq\":%d,\"nightScalp\":[%s],\"swing\":[%s]}",
                              g_nsSeq, g_swSeq, ns, sw);

   string filename = StandingStrategyStateFilename();
   int handle = FileOpen(filename, FILE_WRITE | FILE_TXT | FILE_ANSI, 0, CP_UTF8);
   if(handle == INVALID_HANDLE)
   {
      LogError(StringFormat("BridgeEA: WARNING - could not open %s for writing standing-strategy state (error %d)", filename, GetLastError()));
      return;
   }
   FileWriteString(handle, json);
   FileClose(handle);
}

bool NsRestoreFromJson(const string obj)
{
   string deployId, symbolName, tfName;
   double idxF = 0, risk = 0, startF = 0, endF = 0, spread = 0, tpPips = 0, slMult = 0, maxTradesF = 0, adxMax = 0, keyF = 0, tradesF = 0;
   bool trailing = false, stopping = false;
   if(!JsonExtractNumber(obj, "deployIdx", idxF) || !JsonExtractString(obj, "deployId", deployId)
      || !JsonExtractString(obj, "symbol", symbolName) || !JsonExtractString(obj, "timeframe", tfName)
      || !JsonExtractNumber(obj, "riskPercent", risk))
      return false;
   JsonExtractNumber(obj, "sessionStartHourGmt", startF);
   JsonExtractNumber(obj, "sessionEndHourGmt", endF);
   JsonExtractNumber(obj, "maxSpreadPips", spread);
   JsonExtractNumber(obj, "takeProfitPips", tpPips);
   JsonExtractNumber(obj, "stopLossAtrMult", slMult);
   JsonExtractNumber(obj, "maxTradesPerSession", maxTradesF);
   JsonExtractNumber(obj, "adxMax", adxMax);
   JsonExtractBool(obj, "trailingStop", trailing);
   JsonExtractNumber(obj, "sessionKey", keyF);
   JsonExtractNumber(obj, "tradesThisSession", tradesF);
   JsonExtractBool(obj, "stopping", stopping);

   ENUM_TIMEFRAMES tf;
   // A snapshot that fails the same checks a live deploy must pass is
   // dropped rather than trusted -- it would trade with unvalidated settings.
   if(!NsTimeframeFromName(tfName, tf) || risk <= 0 || risk > 5 || spread <= 0 || tpPips <= 0
      || slMult <= 0 || adxMax <= 0 || (int)maxTradesF < 1 || (int)startF == (int)endF)
      return false;

   int i = ArraySize(g_nsDeploys);
   ArrayResize(g_nsDeploys, i + 1);
   g_nsDeploys[i].deployIdx           = (int)idxF;
   g_nsDeploys[i].deployId            = deployId;
   g_nsDeploys[i].symbol              = symbolName;
   g_nsDeploys[i].timeframeName       = tfName;
   g_nsDeploys[i].timeframe           = tf;
   g_nsDeploys[i].riskPercent         = risk;
   g_nsDeploys[i].sessionStartGmt     = (int)startF;
   g_nsDeploys[i].sessionEndGmt       = (int)endF;
   g_nsDeploys[i].maxSpreadPips       = spread;
   g_nsDeploys[i].takeProfitPips      = tpPips;
   g_nsDeploys[i].stopLossAtrMult     = slMult;
   g_nsDeploys[i].maxTradesPerSession = (int)maxTradesF;
   g_nsDeploys[i].adxMax              = adxMax;
   g_nsDeploys[i].trailingStop        = trailing;
   g_nsDeploys[i].bandsHandle         = INVALID_HANDLE;
   g_nsDeploys[i].rsiHandle           = INVALID_HANDLE;
   g_nsDeploys[i].adxHandle           = INVALID_HANDLE;
   g_nsDeploys[i].atrHandle           = INVALID_HANDLE;
   g_nsDeploys[i].lastBarTime         = 0;
   g_nsDeploys[i].entryBarTime        = 0;
   g_nsDeploys[i].sessionKey          = (datetime)(long)keyF;
   g_nsDeploys[i].tradesThisSession   = (int)tradesF;
   g_nsDeploys[i].stopping            = stopping;
   g_nsDeploys[i].lastReason          = stopping ? "stopping" : "";

   ulong ticket = 0;
   bool live = CountPositionsWithMagic(MagicForNsDeploy((int)idxF), ticket) > 0;
   g_nsDeploys[i].positionActive = live;
   g_nsDeploys[i].openTicket     = live ? ticket : 0;
   g_nsDeploys[i].state          = stopping ? "BLOCKED" : (live ? "IN_POSITION" : "IDLE");

   SymbolSelect(symbolName, true);
   if(!NsEnsureHandles(i))
      LogWarn(StringFormat("BridgeEA: restored Strategy N deploy %s - indicator handles not ready yet (err=%d), will retry on the next bar", deployId, GetLastError()));
   if(trailing)
      ArmTrailingForDeploy(deployId);
   return true;
}

bool SwRestoreFromJson(const string obj)
{
   string deployId, symbolName;
   double idxF = 0, risk = 0, rr = 0, slMult = 0, adxMin = 0, holdF = 0, dayF = 0, tradesF = 0;
   bool trailing = false, stopping = false;
   if(!JsonExtractNumber(obj, "deployIdx", idxF) || !JsonExtractString(obj, "deployId", deployId)
      || !JsonExtractString(obj, "symbol", symbolName) || !JsonExtractNumber(obj, "riskPercent", risk))
      return false;
   JsonExtractNumber(obj, "rewardRiskRatio", rr);
   JsonExtractNumber(obj, "atrSlMultiplier", slMult);
   JsonExtractNumber(obj, "adxMin", adxMin);
   JsonExtractNumber(obj, "maxHoldDays", holdF);
   JsonExtractBool(obj, "trailingStop", trailing);
   JsonExtractNumber(obj, "dayKey", dayF);
   JsonExtractNumber(obj, "tradesToday", tradesF);
   JsonExtractBool(obj, "stopping", stopping);

   if(risk <= 0 || risk > 5 || rr <= 0 || slMult <= 0 || adxMin <= 0 || (int)holdF < 1)
      return false;

   int i = ArraySize(g_swDeploys);
   ArrayResize(g_swDeploys, i + 1);
   g_swDeploys[i].deployIdx       = (int)idxF;
   g_swDeploys[i].deployId        = deployId;
   g_swDeploys[i].symbol          = symbolName;
   g_swDeploys[i].riskPercent     = risk;
   g_swDeploys[i].rewardRiskRatio = rr;
   g_swDeploys[i].atrSlMultiplier = slMult;
   g_swDeploys[i].adxMin          = adxMin;
   g_swDeploys[i].maxHoldDays     = (int)holdF;
   g_swDeploys[i].trailingStop    = trailing;
   g_swDeploys[i].d1FastHandle    = INVALID_HANDLE;
   g_swDeploys[i].d1SlowHandle    = INVALID_HANDLE;
   g_swDeploys[i].d1AdxHandle     = INVALID_HANDLE;
   g_swDeploys[i].h4EmaHandle     = INVALID_HANDLE;
   g_swDeploys[i].h4AtrHandle     = INVALID_HANDLE;
   g_swDeploys[i].lastBarTime     = 0;
   g_swDeploys[i].entryBarTime    = 0;
   g_swDeploys[i].dayKey          = (datetime)(long)dayF;
   g_swDeploys[i].tradesToday     = (int)tradesF;
   g_swDeploys[i].stopping        = stopping;
   g_swDeploys[i].lastReason      = stopping ? "stopping" : "";

   ulong ticket = 0;
   bool live = CountPositionsWithMagic(MagicForSwDeploy((int)idxF), ticket) > 0;
   g_swDeploys[i].positionActive = live;
   g_swDeploys[i].openTicket     = live ? ticket : 0;
   g_swDeploys[i].state          = stopping ? "BLOCKED" : (live ? "IN_POSITION" : "IDLE");

   SymbolSelect(symbolName, true);
   if(!SwEnsureHandles(i))
      LogWarn(StringFormat("BridgeEA: restored Strategy S deploy %s - indicator handles not ready yet (err=%d), will retry on the next bar", deployId, GetLastError()));
   if(trailing)
      ArmTrailingForDeploy(deployId);
   return true;
}

// Called once from OnInit (live only), before the bridge handshake.
void RestoreStandingStrategyState()
{
   string filename = StandingStrategyStateFilename();
   if(!FileIsExist(filename))
   {
      LogInfo("BridgeEA: no standing-strategy snapshot found - starting with no Strategy N/S deploys");
      return;
   }
   string json = ReadWholeFile(filename);
   if(StringLen(json) == 0)
   {
      LogWarn(StringFormat("BridgeEA: WARNING - standing-strategy snapshot %s is empty or unreadable; starting with no Strategy N/S deploys", filename));
      return;
   }

   double nsSeqF = 0, swSeqF = 0;
   JsonExtractNumber(json, "nsSeq", nsSeqF);
   JsonExtractNumber(json, "swSeq", swSeqF);

   int restored = 0, dropped = 0, maxNs = 0, maxSw = 0;
   string objs[];
   if(JsonExtractObjectArray(json, "nightScalp", objs))
   {
      for(int k = 0; k < ArraySize(objs); k++)
      {
         if(NsRestoreFromJson(objs[k]))
         {
            restored++;
            maxNs = (int)MathMax(maxNs, g_nsDeploys[ArraySize(g_nsDeploys) - 1].deployIdx);
         }
         else
            dropped++;
      }
   }
   string swObjs[];
   if(JsonExtractObjectArray(json, "swing", swObjs))
   {
      for(int k = 0; k < ArraySize(swObjs); k++)
      {
         if(SwRestoreFromJson(swObjs[k]))
         {
            restored++;
            maxSw = (int)MathMax(maxSw, g_swDeploys[ArraySize(g_swDeploys) - 1].deployIdx);
         }
         else
            dropped++;
      }
   }
   g_nsSeq = (int)MathMax(nsSeqF, maxNs);
   g_swSeq = (int)MathMax(swSeqF, maxSw);

   // A live position in either band with no deploy (snapshot lost/deleted):
   // it keeps its broker-side SL/TP but nothing manages it any more.
   for(int p = PositionsTotal() - 1; p >= 0; p--)
   {
      ulong ticket = PositionGetTicket(p);
      if(ticket == 0)
         continue;
      long magic = PositionGetInteger(POSITION_MAGIC);
      if((IsNsMagic(magic) && FindNsDeployByMagic(magic) < 0) || (IsSwMagic(magic) && FindSwDeployByMagic(magic) < 0))
         LogError(StringFormat("BridgeEA: WARNING - position %I64u (magic %I64d) belongs to a Strategy N/S deploy that was not restored; it keeps its broker-side SL/TP but is no longer managed",
                     ticket, magic));
   }

   LogInfo(StringFormat("BridgeEA: standing-strategy state restored - %d deploy(s) recovered, %d invalid entr%s dropped",
               restored, dropped, dropped == 1 ? "y" : "ies"));
}

void ReleaseStandingStrategyHandles()
{
   NsReleaseAllHandles();
   for(int i = 0; i < ArraySize(g_swDeploys); i++)
      SwReleaseHandles(i);
}

// Strategy Tester only: there is no bridge in a backtest, so
// InpNsTesterDeploy/InpSwTesterDeploy deploy on the chart symbol at start
// with the InpNs*/InpSw* defaults.
void StandingStrategyTesterDeploy()
{
   if(!IsTesterMode())
      return;
   if(InpNsTesterDeploy)
   {
      string nsPayload = StringFormat("{\"deployId\":\"TESTER-NS\",\"symbol\":\"%s\",\"totalRiskPercent\":%s}",
                                      JsonEscape(_Symbol), DoubleToString(InpNsTesterRiskPercent, 4));
      HandleDeployStrategyNNightScalp(nsPayload);
   }
   if(InpSwTesterDeploy)
   {
      string swPayload = StringFormat("{\"deployId\":\"TESTER-SW\",\"symbol\":\"%s\",\"totalRiskPercent\":%s}",
                                      JsonEscape(_Symbol), DoubleToString(InpSwTesterRiskPercent, 4));
      HandleDeployStrategySSwing(swPayload);
   }
}

#endif // STRATEGY_S_SWING_MQH
