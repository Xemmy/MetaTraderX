//+------------------------------------------------------------------+
//|                                                StrategyZ_VWAP.mqh |
//|                                          Trade Manager Ecosystem |
//+------------------------------------------------------------------+
//
// DEPLOY_STRATEGY_Z_VWAP handling for BridgeEA.mq5: a XAUUSD-oriented (but
// symbol-agnostic) scalp that fades extreme moves away from the day's VWAP
// back toward it. Unlike Strategy X Grid this isn't a one-shot set of legs
// -- deploying it arms a standing per-symbol watcher that keeps evaluating
// the entry condition on every closed InpZVwapTimeframe candle until the
// EA is restarted.
//
// Wire format (matches vps_bridge/src/schemas/deployStrategyZVwap.schema.ts):
//   {"type":"DEPLOY_STRATEGY_Z_VWAP","payload":{"deployId":"...",
//    "symbol":"...","totalRiskPercent":N,"atrMultiplier":N,
//    "timeExitCandles":N}}
// atrMultiplier/timeExitCandles are optional, defaulting to
// InpZVwapDefaultAtrMultiplier/InpZVwapDefaultTimeExitCandles.
//
// Daily VWAP: recomputed fresh on every closed candle from every bar since
// server-time midnight (typical price * tick volume, summed and divided),
// rather than kept as a running accumulator -- avoids having to special-case
// "deployed partway through the trading day" vs. "day rolled over" as two
// different code paths, at the cost of a CopyRates/sum over at most a few
// hundred bars once per candle close (M1/M5), not per tick.
//
// Entry (checked once per closed InpZVwapTimeframe candle): with
// upper = VWAP + ATR(InpZVwapAtrPeriod) * atrMultiplier and
// lower = VWAP - ATR(...) * atrMultiplier,
//   - close > upper AND that candle closed bearish (close < open) -> SELL.
//   - close < lower AND that candle closed bullish (close > open) -> BUY.
// The spec for this feature describes only the SELL side (fading a spike
// above VWAP); the BUY side mirrors it off the lower band, since "fades
// extreme moves away from VWAP" is inherently two-sided and a SELL-only
// implementation would leave the strategy unable to fade a downside
// spike. Target (TP) is the VWAP price AT ENTRY, fixed as a real broker TP
// order, not re-evaluated as VWAP continues to move afterward.
//
// Risk: a hard SL InpZVwapHardSLPips beyond entry (CLAUDE.md: no order
// without a Stop Loss), sized via the same risk-% -> lot-size path
// (CalculateLotSize) and hard lot cap (InpMaxLotCap) every other order type
// here uses. Time-based exit: if the position is still open after
// timeExitCandles closed candles with no TP fill, it is force-closed at
// market (ClosePositionAsync) -- checked once per closed candle, same
// cadence as the entry signal itself.
//
// Only one position open (or pending-fill) at a time per deploy -- a fresh
// signal is ignored while the previous one is still live. A submit that
// never produces a confirmed fill (e.g. rejected server-side with no
// OnTradeTransaction deal) self-clears after one extra candle so a single
// bad submit can't permanently block the deploy (see StrategyZVwapUpdate).
//
// Magic numbers: InpMagicBase + InpZVwapMagicOffset + deployIdx (one magic
// per deploy, no per-level suffix needed since only one position is ever
// open per deploy). InpZVwapMagicOffset must stay numerically above
// InpDcaMagicOffset -- StrategyAveragingLadder.mqh's IsDcaMagic is bounded to
// [InpDcaMagicOffset, InpZVwapMagicOffset) specifically so the two
// sub-schemes can't misclassify each other's magics in shared sweeps
// (RunnerIsolationUpdate, OnTradeTransaction dispatch, ResolveOrderIdForMagic).
//
// Relies on helpers already defined in BridgeEA.mq5: JsonExtract*,
// SendTradeUpdate, CalculateLotSize, NormalizeVolume, NormalizePrice,
// PipSize, PipsToPoints, GetFillingMode, IsOurMagic, EALog,
// RecordPendingEntrySubmit, TakePendingEntryLatency, TakePendingCloseLatency,
// ClosePositionAsync, InpMagicBase, InpMaxLotCap, g_emergencyHalt. MQL5
// resolves calls across the whole compiled module, so declaration order
// between this file and BridgeEA.mq5/StrategyXGrid.mqh does not matter.
//
#ifndef STRATEGY_Z_VWAP_MQH
#define STRATEGY_Z_VWAP_MQH

input group "=== Strategy Z VWAP (XAUUSD Scalp) ==="
input ENUM_TIMEFRAMES InpZVwapTimeframe            = PERIOD_M5; // candle timeframe the entry/exit signals evaluate on (M1 or M5 per spec)
input int    InpZVwapAtrPeriod                     = 14;    // ATR period feeding the VWAP +/- band
input double InpZVwapDefaultAtrMultiplier           = 2.5;   // default band width (VWAP +/- ATR * this) when a deploy omits atrMultiplier
input double InpZVwapHardSLPips                     = 15.0;  // hard Stop Loss distance from entry (CLAUDE.md: no order without an SL) -- a FLOOR, see InpZVwapSlAtrMult
input double InpZVwapSlAtrMult                      = 1.0;   // the stop is MAX(InpZVwapHardSLPips, ATR(InpZVwapAtrPeriod) x this). A pip count alone cannot size a stop across instruments: PipSize() reads "15 pips" as $0.15 on a 2- or 3-digit XAUUSD quote -- inside the spread, so every scalp on the strategy's own headline instrument was stopped out on entry (the same FX-pip bug RescueHedge.mqh's header records for InpRescueDefaultHedgeSlDistance). The ATR term scales the stop to the instrument; 0 disables it and restores the bare pip floor
input int    InpZVwapDefaultTimeExitCandles         = 5;     // default candles-open ceiling when a deploy omits timeExitCandles
input double InpZVwapSlippagePips                   = 2.0;   // OrderSendAsync deviation tolerance, broker-normalized (see PipsToPoints)
input int    InpZVwapMagicOffset                    = 900000; // offset added to InpMagicBase; must stay above InpGridMagicOffset (see header comment)

struct ZVwapDeployInfo
{
   int      deployIdx;
   string   deployId;
   string   symbol;
   double   atrMultiplier;
   int      timeExitCandles;
   double   riskPercent;
   int      atrHandle;
   datetime lastBarTime;     // last InpZVwapTimeframe bar this deploy evaluated -- gates entry/exit checks to once per closed candle
   bool     positionActive;  // true from a successful entry submit until the position is confirmed closed (or self-cleared, see StrategyZVwapUpdate)
   ulong    openTicket;      // 0 until OnTradeTransaction confirms the entry fill
   datetime entryBarTime;    // the candle time the entry was submitted on -- base for both the time-exit count and the never-filled self-clear
};

ZVwapDeployInfo g_zVwapDeploys[];
int             g_zVwapSeq = 0;

//+------------------------------------------------------------------+
//| DEPLOY_STRATEGY_Z_VWAP entry point                                |
//+------------------------------------------------------------------+
void HandleDeployStrategyZVwap(const string &payloadJson)
{
   string deployId, symbolName;
   double totalRiskPercent;
   double atrMultiplier   = InpZVwapDefaultAtrMultiplier;
   double timeExitField   = InpZVwapDefaultTimeExitCandles;

   bool hasDeployId = JsonExtractString(payloadJson, "deployId", deployId);
   // Trailing SL opt-in -- same deployId-keyed registry the grid uses, so
   // every strategy's positions trail through one implementation.
   bool trailingStop = false;
   JsonExtractBool(payloadJson, "trailingStop", trailingStop);
   if(trailingStop && hasDeployId)
      ArmTrailingForDeploy(deployId);
   bool hasSymbol   = JsonExtractString(payloadJson, "symbol", symbolName);
   bool hasRisk     = JsonExtractNumber(payloadJson, "totalRiskPercent", totalRiskPercent);
   JsonExtractNumber(payloadJson, "atrMultiplier", atrMultiplier);
   JsonExtractNumber(payloadJson, "timeExitCandles", timeExitField);

   if(!hasDeployId)
   {
      Print("BridgeEA: DEPLOY_STRATEGY_Z_VWAP missing deployId, cannot report status, discarding: ", payloadJson);
      return;
   }
   // Account Capital Protection (Phase RISK): same rejection the other
   // position-opening entry points (HandleExecuteOrder/HandleDeployStrategyX) apply.
   if(g_emergencyHalt)
   {
      Print("BridgeEA: rejecting Z-VWAP deploy ", deployId, " - EMERGENCY_HALT active (equity kill-switch tripped)");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   if(!hasSymbol || !hasRisk)
   {
      Print("BridgeEA: rejecting Z-VWAP deploy ", deployId, " - missing required field(s)");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   if(totalRiskPercent <= 0 || totalRiskPercent > 100)
   {
      Print("BridgeEA: rejecting Z-VWAP deploy ", deployId, " - invalid totalRiskPercent");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   if(atrMultiplier <= 0)
      atrMultiplier = InpZVwapDefaultAtrMultiplier;
   int timeExitCandles = (int)MathRound(timeExitField);
   if(timeExitCandles <= 0)
      timeExitCandles = InpZVwapDefaultTimeExitCandles;

   if(!MQLInfoInteger(MQL_TRADE_ALLOWED))
   {
      Print("BridgeEA: rejecting Z-VWAP deploy ", deployId, " - AutoTrading disabled");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   if(!SymbolSelect(symbolName, true))
   {
      Print("BridgeEA: rejecting Z-VWAP deploy ", deployId, " - unknown symbol ", symbolName);
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }

   int atrHandle = iATR(symbolName, InpZVwapTimeframe, InpZVwapAtrPeriod);
   if(atrHandle == INVALID_HANDLE)
   {
      Print("BridgeEA: rejecting Z-VWAP deploy ", deployId, " - ATR handle creation failed for ", symbolName);
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }

   int idx = ArraySize(g_zVwapDeploys);
   ArrayResize(g_zVwapDeploys, idx + 1);
   g_zVwapDeploys[idx].deployIdx      = ++g_zVwapSeq;
   g_zVwapDeploys[idx].deployId       = deployId;
   g_zVwapDeploys[idx].symbol         = symbolName;
   g_zVwapDeploys[idx].atrMultiplier  = atrMultiplier;
   g_zVwapDeploys[idx].timeExitCandles = timeExitCandles;
   g_zVwapDeploys[idx].riskPercent    = totalRiskPercent;
   g_zVwapDeploys[idx].atrHandle      = atrHandle;
   g_zVwapDeploys[idx].lastBarTime    = 0;
   g_zVwapDeploys[idx].positionActive = false;
   g_zVwapDeploys[idx].openTicket     = 0;
   g_zVwapDeploys[idx].entryBarTime   = 0;

   PrintFormat("BridgeEA: Strategy Z VWAP armed for %s (deploy %s) - ATR x%.2f band, time-exit %d candle(s), risk %.2f%%",
               symbolName, deployId, atrMultiplier, timeExitCandles, totalRiskPercent);
   SendTradeUpdate(deployId, 0, "ARMED", 0, 0);
}

//+------------------------------------------------------------------+
//| Per-deploy candle-close sweep -- called every OnTick from          |
//| BridgeEA.mq5, cheap when no candle has just closed (one iTime()   |
//| call per deploy).                                                  |
//+------------------------------------------------------------------+
void StrategyZVwapUpdate()
{
   for(int i = 0; i < ArraySize(g_zVwapDeploys); i++)
   {
      string symbolName = g_zVwapDeploys[i].symbol;
      datetime barTime = iTime(symbolName, InpZVwapTimeframe, 0);
      if(barTime == 0 || barTime == g_zVwapDeploys[i].lastBarTime)
         continue;
      g_zVwapDeploys[i].lastBarTime = barTime;

      // A submit that never produced a confirmed fill (no OnTradeTransaction
      // deal ever arrived, e.g. rejected server-side) would otherwise block
      // this deploy forever -- one extra candle of grace, then assume it
      // never filled and allow fresh signals again.
      if(g_zVwapDeploys[i].positionActive && g_zVwapDeploys[i].openTicket == 0)
      {
         long staleShift = iBarShift(symbolName, InpZVwapTimeframe, g_zVwapDeploys[i].entryBarTime, false);
         if(staleShift > 1)
            g_zVwapDeploys[i].positionActive = false;
      }

      if(g_zVwapDeploys[i].positionActive)
      {
         if(g_zVwapDeploys[i].openTicket != 0)
            CheckZVwapTimeExit(i);
         continue;
      }

      // Bar 1 is the candle that just closed (bar 0 is the still-forming
      // current one) -- both the VWAP sum and the entry signal read off
      // that just-closed candle, never the forming one.
      MqlRates rates[];
      if(CopyRates(symbolName, InpZVwapTimeframe, 1, 1, rates) <= 0)
         continue;

      EvaluateZVwapEntry(i, rates[0]);
   }
}

//+------------------------------------------------------------------+
//| Daily VWAP: sum(typical price * tick volume) / sum(tick volume)   |
//| over every InpZVwapTimeframe candle since server-time midnight,   |
//| through and including [closedBarTime]. Recomputed fresh each call |
//| (see header comment for why) -- returns 0 if not enough of the    |
//| day's data is available yet (e.g. right after a week/session      |
//| open), which callers treat as "not warmed up, skip this signal".  |
//+------------------------------------------------------------------+
double ComputeDailyVwap(string symbolName, datetime closedBarTime)
{
   MqlDateTime dt;
   TimeToStruct(closedBarTime, dt);
   dt.hour = 0;
   dt.min  = 0;
   dt.sec  = 0;
   datetime dayStart = StructToTime(dt);

   long shiftClosed   = iBarShift(symbolName, InpZVwapTimeframe, closedBarTime, false);
   long shiftDayStart = iBarShift(symbolName, InpZVwapTimeframe, dayStart, false);
   if(shiftClosed < 0 || shiftDayStart < 0)
      return 0;

   int count = (int)(shiftDayStart - shiftClosed + 1);
   if(count <= 0)
      count = 1;

   MqlRates rates[];
   if(CopyRates(symbolName, InpZVwapTimeframe, (int)shiftClosed, count, rates) <= 0)
      return 0;

   double sumPriceVolume = 0, sumVolume = 0;
   for(int r = 0; r < ArraySize(rates); r++)
   {
      double typicalPrice = (rates[r].high + rates[r].low + rates[r].close) / 3.0;
      sumPriceVolume += typicalPrice * (double)rates[r].tick_volume;
      sumVolume      += (double)rates[r].tick_volume;
   }
   if(sumVolume <= 0)
      return 0;
   return sumPriceVolume / sumVolume;
}

//+------------------------------------------------------------------+
//| Entry signal off one just-closed candle (see header comment for   |
//| the fade-both-sides rule).                                        |
//+------------------------------------------------------------------+
void EvaluateZVwapEntry(int i, const MqlRates &closedBar)
{
   string symbolName = g_zVwapDeploys[i].symbol;
   double vwap = ComputeDailyVwap(symbolName, closedBar.time);
   if(vwap <= 0)
      return;

   double atrBuf[];
   ArraySetAsSeries(atrBuf, true);
   if(CopyBuffer(g_zVwapDeploys[i].atrHandle, 0, 1, 1, atrBuf) <= 0)
      return;
   double atr = atrBuf[0];
   if(atr <= 0)
      return;

   double upper = vwap + atr * g_zVwapDeploys[i].atrMultiplier;
   double lower = vwap - atr * g_zVwapDeploys[i].atrMultiplier;
   bool bearishClose = closedBar.close < closedBar.open;
   bool bullishClose = closedBar.close > closedBar.open;

   if(closedBar.close > upper && bearishClose)
      OpenZVwapPosition(i, ORDER_TYPE_SELL, vwap, atr);
   else if(closedBar.close < lower && bullishClose)
      OpenZVwapPosition(i, ORDER_TYPE_BUY, vwap, atr);
}

//+------------------------------------------------------------------+
//| Submits the fade entry: hard SL of MAX(InpZVwapHardSLPips,         |
//| ATR x InpZVwapSlAtrMult) beyond entry, TP fixed at the VWAP price  |
//| observed at signal time. `atr` is the same closed-bar ATR the      |
//| band was built from, so the stop and the entry band share one      |
//| volatility reading.                                                |
//+------------------------------------------------------------------+
void OpenZVwapPosition(int i, ENUM_ORDER_TYPE orderType, double vwapTarget, double atr)
{
   string symbolName = g_zVwapDeploys[i].symbol;
   string deployId   = g_zVwapDeploys[i].deployId;

   if(g_emergencyHalt)
      return; // kill-switch tripped since this deploy was armed -- stay flat

   MqlTick tick;
   if(!SymbolInfoTick(symbolName, tick))
      return;

   double entryPrice = (orderType == ORDER_TYPE_BUY) ? tick.ask : tick.bid;
   // Pip floor OR an ATR multiple, whichever is wider -- see
   // InpZVwapSlAtrMult's comment for why the pip figure alone put the stop
   // inside the spread on gold. The lot size is derived from this distance
   // (CalculateLotSize below), so a wider stop means a smaller position at
   // the same risk percent, never more money at risk.
   double slDistance = InpZVwapHardSLPips * PipSize(symbolName);
   if(InpZVwapSlAtrMult > 0 && atr > 0)
      slDistance = MathMax(slDistance, atr * InpZVwapSlAtrMult);
   double sl = (orderType == ORDER_TYPE_BUY) ? entryPrice - slDistance : entryPrice + slDistance;
   double tp = vwapTarget;

   // VWAP can occasionally sit on the wrong side of entry right after a
   // sharp move (the band itself moved with it) -- skip rather than submit
   // a take-profit that would be backwards/invalid.
   bool tpValid = (orderType == ORDER_TYPE_BUY) ? (tp > entryPrice) : (tp < entryPrice);
   if(!tpValid)
      return;

   double lots = CalculateLotSize(symbolName, g_zVwapDeploys[i].riskPercent, slDistance);
   lots = ApplyLotCap(lots); // hard position-size cap (CLAUDE.md); 0 = unlimited
   lots = NormalizeVolume(symbolName, lots);
   double minVol = SymbolInfoDouble(symbolName, SYMBOL_VOLUME_MIN);
   if(lots < minVol)
   {
      EALog(StringFormat("BridgeEA: Z-VWAP signal on %s (deploy %s) skipped - computed lot size below broker minimum", symbolName, deployId));
      return;
   }

   MqlTradeRequest req;
   MqlTradeResult  res;
   ZeroMemory(req);
   ZeroMemory(res);
   req.action       = TRADE_ACTION_DEAL;
   req.symbol       = symbolName;
   req.volume       = lots;
   req.type         = orderType;
   req.price        = entryPrice;
   req.sl           = NormalizePrice(symbolName, sl);
   req.tp           = NormalizePrice(symbolName, tp);
   req.deviation    = PipsToPoints(symbolName, InpZVwapSlippagePips);
   req.magic        = (ulong)MagicForZVwapDeploy(g_zVwapDeploys[i].deployIdx);
   req.comment      = "ZVWAP";
   req.type_filling = GetFillingMode(symbolName);
   req.type_time    = ORDER_TIME_GTC;

   RecordPendingEntrySubmit((long)req.magic, GetTickCount());

   if(!OrderSendAsync(req, res))
   {
      EALog(StringFormat("BridgeEA: Z-VWAP entry submit failed for %s (deploy %s), err=%d", symbolName, deployId, GetLastError()));
      return;
   }

   g_zVwapDeploys[i].positionActive = true;
   g_zVwapDeploys[i].entryBarTime   = g_zVwapDeploys[i].lastBarTime;
   EALog(StringFormat("BridgeEA: Z-VWAP %s signal on %s (deploy %s) - entry %.5f, SL %.5f, TP(VWAP) %.5f",
                       orderType == ORDER_TYPE_BUY ? "BUY" : "SELL", symbolName, deployId, entryPrice, sl, tp));
}

//+------------------------------------------------------------------+
//| Time-based exit: force-closes at market once the position has     |
//| been open for more than timeExitCandles closed candles without    |
//| hitting its take-profit.                                          |
//+------------------------------------------------------------------+
void CheckZVwapTimeExit(int i)
{
   ulong ticket = g_zVwapDeploys[i].openTicket;
   if(ticket == 0 || !PositionSelectByTicket(ticket))
      return;

   long shift = iBarShift(g_zVwapDeploys[i].symbol, InpZVwapTimeframe, g_zVwapDeploys[i].entryBarTime, false);
   if(shift < 0 || shift <= g_zVwapDeploys[i].timeExitCandles)
      return;

   if(ClosePositionAsync(ticket))
      EALog(StringFormat("BridgeEA: Z-VWAP time-based exit on %s (deploy %s) - %d candle(s) open without hitting TP",
                          g_zVwapDeploys[i].symbol, g_zVwapDeploys[i].deployId, g_zVwapDeploys[i].timeExitCandles));
}

//+------------------------------------------------------------------+
//| Magic numbering / bookkeeping                                     |
//+------------------------------------------------------------------+
long MagicForZVwapDeploy(int deployIdx)
{
   return InpMagicBase + InpZVwapMagicOffset + deployIdx;
}

// Bounded above by InpEnvelopesMagicOffset (StrategyEnvelopes.mqh) so the
// two sub-schemes can never misclassify each other's magics in shared
// sweeps (RunnerIsolationUpdate, OnTradeTransaction dispatch,
// ResolveOrderIdForMagic) -- see that file's header comment for why
// InpEnvelopesMagicOffset must stay numerically above InpZVwapMagicOffset.
bool IsZVwapMagic(long magic)
{
   long rel = magic - InpMagicBase;
   return IsOurMagic(magic) && rel >= InpZVwapMagicOffset && rel < InpEnvelopesMagicOffset;
}

int ParseZVwapDeployIdx(long magic)
{
   return (int)(magic - InpMagicBase - InpZVwapMagicOffset);
}

int FindZVwapDeployByIdx(int deployIdx)
{
   for(int i = 0; i < ArraySize(g_zVwapDeploys); i++)
      if(g_zVwapDeploys[i].deployIdx == deployIdx)
         return i;
   return -1;
}

//+------------------------------------------------------------------+
//| Deal-level TRADE_UPDATE reporting, called from BridgeEA.mq5's     |
//| OnTradeTransaction once it detects a Z-VWAP magic.                 |
//+------------------------------------------------------------------+
void HandleZVwapDealTransaction(long magic, ulong dealTicket)
{
   int deployIdx = ParseZVwapDeployIdx(magic);
   int i = FindZVwapDeployByIdx(deployIdx);
   string deployId = (i >= 0) ? g_zVwapDeploys[i].deployId : "";

   ulong  positionId     = (ulong)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);
   long   entry           = HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
   double price            = HistoryDealGetDouble(dealTicket, DEAL_PRICE);
   double volume           = HistoryDealGetDouble(dealTicket, DEAL_VOLUME);
   double dealProfit      = HistoryDealGetDouble(dealTicket, DEAL_PROFIT);
   double dealCommission  = HistoryDealGetDouble(dealTicket, DEAL_COMMISSION);
   double dealSwap         = HistoryDealGetDouble(dealTicket, DEAL_SWAP);

   if(entry == DEAL_ENTRY_IN)
   {
      if(i >= 0)
         g_zVwapDeploys[i].openTicket = positionId;
      long latency = TakePendingEntryLatency(magic, GetTickCount());
      SendTradeUpdate(deployId, (long)positionId, "FILLED", price, volume, "ZVWAP", dealProfit, dealCommission, dealSwap, latency);
   }
   else if(entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY)
   {
      bool stillOpen = PositionSelectByTicket(positionId);
      long latency = TakePendingCloseLatency((long)positionId, GetTickCount());
      SendTradeUpdate(deployId, (long)positionId, stillOpen ? "PARTIAL" : "CLOSED", price, volume, "ZVWAP", dealProfit, dealCommission, dealSwap, latency);
      if(!stillOpen && i >= 0)
      {
         g_zVwapDeploys[i].openTicket     = 0;
         g_zVwapDeploys[i].positionActive = false;
      }
   }
}

#endif // STRATEGY_Z_VWAP_MQH
