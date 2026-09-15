//+------------------------------------------------------------------+
//|                                             StrategyEnvelopes.mqh |
//|                                          Trade Manager Ecosystem |
//+------------------------------------------------------------------+
//
// DEPLOY_STRATEGY_ENVELOPES handling for BridgeEA.mq5: a Moving Average
// Envelopes mean-reversion scalp. Like StrategyZ_VWAP.mqh (and unlike
// StrategyXGrid.mqh's fixed set of legs), deploying this arms a standing
// per-symbol watcher that keeps evaluating the entry condition on every
// closed InpEnvelopesTimeframe candle until the EA is restarted.
//
// Wire format (matches vps_bridge/src/schemas/deployStrategyEnvelopes.schema.ts):
//   {"type":"DEPLOY_STRATEGY_ENVELOPES","payload":{"deployId":"...",
//    "symbol":"...","totalRiskPercent":N,"maPeriod":N,
//    "deviationPercent":N,"timeExitCandles":N}}
// maPeriod/deviationPercent/timeExitCandles are all optional, defaulting to
// InpEnvelopesDefaultMaPeriod/InpEnvelopesDefaultDeviationPercent/
// InpEnvelopesDefaultTimeExitCandles.
//
// Bands: upper = MA * (1 + deviationPercent/100), lower = MA * (1 -
// deviationPercent/100), where MA is a InpEnvelopesMaMethod moving average
// of InpEnvelopesAppliedPrice over maPeriod bars on InpEnvelopesTimeframe.
// Entry (checked once per closed candle, "touches or crosses" per spec):
//   - closedBar.high >= upper -> SELL (fade back toward the MA).
//   - closedBar.low  <= lower -> BUY (fade back toward the MA).
// Both are checked off the same closed candle; the (rare) case where a
// single wide-range candle touches both bands is skipped as ambiguous
// rather than guessing a side. Target (TP) is the MA value AT SIGNAL TIME,
// fixed as a real broker TP order, not re-evaluated as the MA continues to
// move afterward -- same convention StrategyZ_VWAP.mqh uses for its VWAP
// target.
//
// Risk: a hard SL InpEnvelopesHardSLPips beyond entry (CLAUDE.md: no order
// without a Stop Loss), sized via the same risk-% -> lot-size path
// (CalculateLotSize), NormalizeVolume broker-step rounding, and hard lot
// cap (InpMaxLotCap) every other order type here uses. Time-based exit: if
// the position is still open after timeExitCandles closed candles with no
// TP fill, it is force-closed at market (ClosePositionAsync) -- checked
// once per closed candle, same cadence as the entry signal itself.
//
// Only one position open (or pending-fill) at a time per deploy -- a fresh
// signal is ignored while the previous one is still live. A submit that
// never produces a confirmed fill self-clears after one extra candle, same
// as StrategyZ_VWAP.mqh's own stale-submit handling.
//
// Magic numbers: InpMagicBase + InpEnvelopesMagicOffset + deployIdx (one
// magic per deploy, no per-level suffix needed since only one position is
// ever open per deploy). InpEnvelopesMagicOffset must stay numerically
// above InpZVwapMagicOffset -- IsZVwapMagic (StrategyZ_VWAP.mqh) is bounded
// above by it, mirroring how IsGridMagic is bounded above by
// InpMartingaleMagicOffset, so all sub-schemes can never misclassify each
// other's magics in shared sweeps (RunnerIsolationUpdate, OnTradeTransaction
// dispatch, ResolveOrderIdForMagic). IsEnvelopesMagic is in turn bounded
// above by InpProfitCycleMagicOffset (ProfitCycle.mqh), which is itself
// bounded above by InpRescueMagicOffset (RescueHedge.mqh), which is bounded
// above by InpKillSwitchHedgeMagicOffset (BridgeEA.mq5) -- the kill-switch
// hedge owns the top band and is the only open-ended one.
// The full ordering, all relative to InpMagicBase:
//   [0, InpGridMagicOffset)                tranche groups
//   [InpGridMagicOffset, InpMartingale..)  Strategy X Grid legs
//   [InpMartingaleMagicOffset, InpDca..)   Martingale ladder legs (StrategyAveragingLadder.mqh)
//   [InpDcaMagicOffset, InpZVwapMagicOff.) DCA ladder legs (StrategyAveragingLadder.mqh)
//   [InpZVwapMagicOffset, InpEnv...)       Strategy Z VWAP
//   [InpEnvelopesMagicOffset, InpTre.)     Strategy Envelopes
//   [InpTrendMagicOffset, InpProfit..)     Strategy Trend (StrategyTrend.mqh)
//   [InpProfitCycleMagicOffset, InpR.)     Profit Cycle scalp legs
//   [InpRescueMagicOffset, InpKillSwi..)   Rescue Hedge legs
//   InpKillSwitchHedgeMagicOffset exactly  Kill-Switch Hedge legs (one magic)
//
// A new band goes BETWEEN two existing ones, never on top: the kill-switch
// hedge magic is IsOurMagic's upper bound (BridgeEA.mq5), so anything
// numerically above it is another EA's and is never touched.
//
// Relies on helpers already defined in BridgeEA.mq5: JsonExtract*,
// SendTradeUpdate, CalculateLotSize, NormalizeVolume, NormalizePrice,
// PipSize, PipsToPoints, GetFillingMode, IsOurMagic, EALog,
// RecordPendingEntrySubmit, TakePendingEntryLatency, TakePendingCloseLatency,
// ClosePositionAsync, InpMagicBase, InpMaxLotCap, g_emergencyHalt. MQL5
// resolves calls across the whole compiled module, so declaration order
// between this file and BridgeEA.mq5/StrategyZ_VWAP.mqh does not matter.
//
#ifndef STRATEGY_ENVELOPES_MQH
#define STRATEGY_ENVELOPES_MQH

input group "=== Strategy Envelopes (MA Bands) ==="
input ENUM_TIMEFRAMES   InpEnvelopesTimeframe          = PERIOD_M15; // candle timeframe the entry/exit signals evaluate on
input ENUM_MA_METHOD    InpEnvelopesMaMethod           = MODE_SMA;   // moving-average method backing the envelope
input ENUM_APPLIED_PRICE InpEnvelopesAppliedPrice      = PRICE_CLOSE;// price series the moving average is computed from
input int                InpEnvelopesDefaultMaPeriod    = 20;         // default MA period when a deploy omits maPeriod
input double              InpEnvelopesDefaultDeviationPercent = 0.15; // default band width (MA +/- this % of MA) when a deploy omits deviationPercent
input double              InpEnvelopesHardSLPips         = 15.0;       // hard Stop Loss distance from entry (CLAUDE.md: no order without an SL) -- a FLOOR, see InpEnvelopesSlAtrMult
input int                 InpEnvelopesAtrPeriod          = 14;         // ATR period (on InpEnvelopesTimeframe) backing the ATR term of the stop below
input double              InpEnvelopesSlAtrMult          = 1.0;        // the stop is MAX(InpEnvelopesHardSLPips, ATR x this). Same reasoning as StrategyZ_VWAP.mqh's InpZVwapSlAtrMult: a pip count alone reads as $0.15 on a 2/3-digit gold quote and sits inside the spread. 0 disables the ATR term
input int                 InpEnvelopesDefaultTimeExitCandles = 10;     // default candles-open ceiling when a deploy omits timeExitCandles
input double              InpEnvelopesSlippagePips       = 2.0;        // OrderSendAsync deviation tolerance, broker-normalized (see PipsToPoints)
input int                 InpEnvelopesMagicOffset        = 1300000;    // offset added to InpMagicBase; must stay above InpZVwapMagicOffset (see header comment)

struct EnvelopesDeployInfo
{
   int      deployIdx;
   string   deployId;
   string   symbol;
   int      maPeriod;
   double   deviationPercent;
   int      timeExitCandles;
   double   riskPercent;
   int      maHandle;
   int      atrHandle;       // INVALID_HANDLE when ATR could not be created -- the stop then falls back to the bare pip floor
   datetime lastBarTime;     // last InpEnvelopesTimeframe bar this deploy evaluated -- gates entry/exit checks to once per closed candle
   bool     positionActive;  // true from a successful entry submit until the position is confirmed closed (or self-cleared, see StrategyEnvelopesUpdate)
   ulong    openTicket;      // 0 until OnTradeTransaction confirms the entry fill
   datetime entryBarTime;    // the candle time the entry was submitted on -- base for both the time-exit count and the never-filled self-clear
};

EnvelopesDeployInfo g_envelopesDeploys[];
int                 g_envelopesSeq = 0;

//+------------------------------------------------------------------+
//| DEPLOY_STRATEGY_ENVELOPES entry point                             |
//+------------------------------------------------------------------+
void HandleDeployStrategyEnvelopes(const string &payloadJson)
{
   string deployId, symbolName;
   double totalRiskPercent;
   double maPeriodField      = InpEnvelopesDefaultMaPeriod;
   double deviationPercent   = InpEnvelopesDefaultDeviationPercent;
   double timeExitField      = InpEnvelopesDefaultTimeExitCandles;

   bool hasDeployId = JsonExtractString(payloadJson, "deployId", deployId);
   // Trailing SL opt-in -- same deployId-keyed registry the grid uses, so
   // every strategy's positions trail through one implementation.
   bool trailingStop = false;
   JsonExtractBool(payloadJson, "trailingStop", trailingStop);
   if(trailingStop && hasDeployId)
      ArmTrailingForDeploy(deployId);
   bool hasSymbol   = JsonExtractString(payloadJson, "symbol", symbolName);
   bool hasRisk     = JsonExtractNumber(payloadJson, "totalRiskPercent", totalRiskPercent);
   JsonExtractNumber(payloadJson, "maPeriod", maPeriodField);
   JsonExtractNumber(payloadJson, "deviationPercent", deviationPercent);
   JsonExtractNumber(payloadJson, "timeExitCandles", timeExitField);

   if(!hasDeployId)
   {
      Print("BridgeEA: DEPLOY_STRATEGY_ENVELOPES missing deployId, cannot report status, discarding: ", payloadJson);
      return;
   }
   // Account Capital Protection (Phase RISK): same rejection the other
   // position-opening entry points (HandleExecuteOrder/HandleDeployStrategyX/
   // HandleDeployStrategyZVwap) apply.
   if(g_emergencyHalt)
   {
      Print("BridgeEA: rejecting Envelopes deploy ", deployId, " - EMERGENCY_HALT active (equity kill-switch tripped)");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   if(!hasSymbol || !hasRisk)
   {
      Print("BridgeEA: rejecting Envelopes deploy ", deployId, " - missing required field(s)");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   if(totalRiskPercent <= 0 || totalRiskPercent > 100)
   {
      Print("BridgeEA: rejecting Envelopes deploy ", deployId, " - invalid totalRiskPercent");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   int maPeriod = (int)MathRound(maPeriodField);
   if(maPeriod <= 1)
      maPeriod = InpEnvelopesDefaultMaPeriod;
   if(deviationPercent <= 0)
      deviationPercent = InpEnvelopesDefaultDeviationPercent;
   int timeExitCandles = (int)MathRound(timeExitField);
   if(timeExitCandles <= 0)
      timeExitCandles = InpEnvelopesDefaultTimeExitCandles;

   if(!MQLInfoInteger(MQL_TRADE_ALLOWED))
   {
      Print("BridgeEA: rejecting Envelopes deploy ", deployId, " - AutoTrading disabled");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   if(!SymbolSelect(symbolName, true))
   {
      Print("BridgeEA: rejecting Envelopes deploy ", deployId, " - unknown symbol ", symbolName);
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }

   int maHandle = iMA(symbolName, InpEnvelopesTimeframe, maPeriod, 0, InpEnvelopesMaMethod, InpEnvelopesAppliedPrice);
   if(maHandle == INVALID_HANDLE)
   {
      Print("BridgeEA: rejecting Envelopes deploy ", deployId, " - MA handle creation failed for ", symbolName);
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }

   // Backs the ATR term of the stop (InpEnvelopesSlAtrMult). Unlike the MA
   // handle above, a failure here does NOT reject the deploy: the pip floor
   // still yields a valid stop, so the deploy runs on that alone and says so.
   int atrHandle = iATR(symbolName, InpEnvelopesTimeframe, InpEnvelopesAtrPeriod);
   if(atrHandle == INVALID_HANDLE)
      PrintFormat("BridgeEA: Envelopes deploy %s - ATR handle creation failed for %s (err=%d); the stop will use the bare %.1f pip floor",
                  deployId, symbolName, GetLastError(), InpEnvelopesHardSLPips);

   int idx = ArraySize(g_envelopesDeploys);
   ArrayResize(g_envelopesDeploys, idx + 1);
   g_envelopesDeploys[idx].deployIdx        = ++g_envelopesSeq;
   g_envelopesDeploys[idx].deployId         = deployId;
   g_envelopesDeploys[idx].symbol           = symbolName;
   g_envelopesDeploys[idx].maPeriod         = maPeriod;
   g_envelopesDeploys[idx].deviationPercent = deviationPercent;
   g_envelopesDeploys[idx].timeExitCandles  = timeExitCandles;
   g_envelopesDeploys[idx].riskPercent      = totalRiskPercent;
   g_envelopesDeploys[idx].maHandle         = maHandle;
   g_envelopesDeploys[idx].atrHandle        = atrHandle;
   g_envelopesDeploys[idx].lastBarTime      = 0;
   g_envelopesDeploys[idx].positionActive   = false;
   g_envelopesDeploys[idx].openTicket       = 0;
   g_envelopesDeploys[idx].entryBarTime     = 0;

   PrintFormat("BridgeEA: Strategy Envelopes armed for %s (deploy %s) - MA(%d) +/- %.2f%%, time-exit %d candle(s), risk %.2f%%",
               symbolName, deployId, maPeriod, deviationPercent, timeExitCandles, totalRiskPercent);
   SendTradeUpdate(deployId, 0, "ARMED", 0, 0);
}

//+------------------------------------------------------------------+
//| Per-deploy candle-close sweep -- called every OnTick from          |
//| BridgeEA.mq5, cheap when no candle has just closed (one iTime()   |
//| call per deploy).                                                  |
//+------------------------------------------------------------------+
void StrategyEnvelopesUpdate()
{
   for(int i = 0; i < ArraySize(g_envelopesDeploys); i++)
   {
      string symbolName = g_envelopesDeploys[i].symbol;
      datetime barTime = iTime(symbolName, InpEnvelopesTimeframe, 0);
      if(barTime == 0 || barTime == g_envelopesDeploys[i].lastBarTime)
         continue;
      g_envelopesDeploys[i].lastBarTime = barTime;

      // A submit that never produced a confirmed fill (no OnTradeTransaction
      // deal ever arrived, e.g. rejected server-side) would otherwise block
      // this deploy forever -- one extra candle of grace, then assume it
      // never filled and allow fresh signals again.
      if(g_envelopesDeploys[i].positionActive && g_envelopesDeploys[i].openTicket == 0)
      {
         long staleShift = iBarShift(symbolName, InpEnvelopesTimeframe, g_envelopesDeploys[i].entryBarTime, false);
         if(staleShift > 1)
            g_envelopesDeploys[i].positionActive = false;
      }

      if(g_envelopesDeploys[i].positionActive)
      {
         if(g_envelopesDeploys[i].openTicket != 0)
            CheckEnvelopesTimeExit(i);
         continue;
      }

      // Bar 1 is the candle that just closed (bar 0 is the still-forming
      // current one) -- both the MA read and the entry signal use that
      // just-closed candle, never the forming one.
      MqlRates rates[];
      if(CopyRates(symbolName, InpEnvelopesTimeframe, 1, 1, rates) <= 0)
         continue;

      EvaluateEnvelopesEntry(i, rates[0]);
   }
}

//+------------------------------------------------------------------+
//| Entry signal off one just-closed candle (see header comment for   |
//| the touch-or-cross-either-band rule).                              |
//+------------------------------------------------------------------+
void EvaluateEnvelopesEntry(int i, const MqlRates &closedBar)
{
   double maBuf[];
   ArraySetAsSeries(maBuf, true);
   if(CopyBuffer(g_envelopesDeploys[i].maHandle, 0, 1, 1, maBuf) <= 0)
      return;
   double ma = maBuf[0];
   if(ma <= 0)
      return;

   double deviation = g_envelopesDeploys[i].deviationPercent / 100.0;
   double upper = ma * (1.0 + deviation);
   double lower = ma * (1.0 - deviation);

   bool touchedUpper = closedBar.high >= upper;
   bool touchedLower = closedBar.low <= lower;
   if(touchedUpper == touchedLower)
      return; // neither touched, or both touched (ambiguous single-candle spike) -- skip either way

   if(touchedUpper)
      OpenEnvelopesPosition(i, ORDER_TYPE_SELL, ma);
   else
      OpenEnvelopesPosition(i, ORDER_TYPE_BUY, ma);
}

//+------------------------------------------------------------------+
//| Submits the fade entry: hard SL InpEnvelopesHardSLPips beyond      |
//| entry, TP fixed at the MA value observed at signal time.           |
//+------------------------------------------------------------------+
void OpenEnvelopesPosition(int i, ENUM_ORDER_TYPE orderType, double maTarget)
{
   string symbolName = g_envelopesDeploys[i].symbol;
   string deployId    = g_envelopesDeploys[i].deployId;

   if(g_emergencyHalt)
      return; // kill-switch tripped since this deploy was armed -- stay flat

   MqlTick tick;
   if(!SymbolInfoTick(symbolName, tick))
      return;

   double entryPrice = (orderType == ORDER_TYPE_BUY) ? tick.ask : tick.bid;
   // Pip floor OR an ATR multiple, whichever is wider -- see
   // InpEnvelopesSlAtrMult's comment. Read off the just-closed bar (shift 1),
   // the same bar the MA signal came from. A missing ATR reading leaves the
   // pip floor in place rather than blocking the entry. The lot size is
   // derived from this distance, so a wider stop means a smaller position at
   // the same risk percent, never more money at risk.
   double slDistance = InpEnvelopesHardSLPips * PipSize(symbolName);
   if(InpEnvelopesSlAtrMult > 0 && g_envelopesDeploys[i].atrHandle != INVALID_HANDLE)
   {
      double atrBuf[];
      ArraySetAsSeries(atrBuf, true);
      if(CopyBuffer(g_envelopesDeploys[i].atrHandle, 0, 1, 1, atrBuf) > 0 && atrBuf[0] > 0)
         slDistance = MathMax(slDistance, atrBuf[0] * InpEnvelopesSlAtrMult);
   }
   double sl = (orderType == ORDER_TYPE_BUY) ? entryPrice - slDistance : entryPrice + slDistance;
   double tp = maTarget;

   // The MA can occasionally sit on the wrong side of entry right after a
   // sharp move (the band itself moved with it) -- skip rather than submit
   // a take-profit that would be backwards/invalid.
   bool tpValid = (orderType == ORDER_TYPE_BUY) ? (tp > entryPrice) : (tp < entryPrice);
   if(!tpValid)
      return;

   double lots = CalculateLotSize(symbolName, g_envelopesDeploys[i].riskPercent, slDistance);
   lots = ApplyLotCap(lots); // hard position-size cap (CLAUDE.md); 0 = unlimited
   lots = NormalizeVolume(symbolName, lots);
   double minVol = SymbolInfoDouble(symbolName, SYMBOL_VOLUME_MIN);
   if(lots < minVol)
   {
      EALog(StringFormat("BridgeEA: Envelopes signal on %s (deploy %s) skipped - computed lot size below broker minimum", symbolName, deployId));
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
   req.deviation    = PipsToPoints(symbolName, InpEnvelopesSlippagePips);
   req.magic        = (ulong)MagicForEnvelopesDeploy(g_envelopesDeploys[i].deployIdx);
   req.comment      = "ENVELOPES";
   req.type_filling = GetFillingMode(symbolName);
   req.type_time    = ORDER_TIME_GTC;

   RecordPendingEntrySubmit((long)req.magic, GetTickCount());

   if(!OrderSendAsync(req, res))
   {
      EALog(StringFormat("BridgeEA: Envelopes entry submit failed for %s (deploy %s), err=%d", symbolName, deployId, GetLastError()));
      return;
   }

   g_envelopesDeploys[i].positionActive = true;
   g_envelopesDeploys[i].entryBarTime   = g_envelopesDeploys[i].lastBarTime;
   EALog(StringFormat("BridgeEA: Envelopes %s signal on %s (deploy %s) - entry %.5f, SL %.5f, TP(MA) %.5f",
                       orderType == ORDER_TYPE_BUY ? "BUY" : "SELL", symbolName, deployId, entryPrice, sl, tp));
}

//+------------------------------------------------------------------+
//| Time-based exit: force-closes at market once the position has     |
//| been open for more than timeExitCandles closed candles without    |
//| hitting its take-profit.                                          |
//+------------------------------------------------------------------+
void CheckEnvelopesTimeExit(int i)
{
   ulong ticket = g_envelopesDeploys[i].openTicket;
   if(ticket == 0 || !PositionSelectByTicket(ticket))
      return;

   long shift = iBarShift(g_envelopesDeploys[i].symbol, InpEnvelopesTimeframe, g_envelopesDeploys[i].entryBarTime, false);
   if(shift < 0 || shift <= g_envelopesDeploys[i].timeExitCandles)
      return;

   if(ClosePositionAsync(ticket))
      EALog(StringFormat("BridgeEA: Envelopes time-based exit on %s (deploy %s) - %d candle(s) open without hitting TP",
                          g_envelopesDeploys[i].symbol, g_envelopesDeploys[i].deployId, g_envelopesDeploys[i].timeExitCandles));
}

//+------------------------------------------------------------------+
//| Magic numbering / bookkeeping                                     |
//+------------------------------------------------------------------+
long MagicForEnvelopesDeploy(int deployIdx)
{
   return InpMagicBase + InpEnvelopesMagicOffset + deployIdx;
}

// Bounded ABOVE by InpTrendMagicOffset, exactly as IsZVwapMagic is bounded
// by InpEnvelopesMagicOffset and IsGridMagic by InpZVwapMagicOffset. This
// test used to be open-ended, which was correct only while Envelopes owned
// the top band: once the Rescue Hedge band was added above it, every rescue
// magic would have classified as an Envelopes position and been misrouted by
// OnTradeTransaction's dispatch and ResolveOrderIdForMagic.
//
// The bound was InpProfitCycleMagicOffset until the Strategy Trend band
// (StrategyTrend.mqh) was inserted directly above this one; leaving it there
// would have made every Trend position classify as an Envelopes position and
// be misrouted the same way. A band inserted between two existing ones must
// always tighten the bound of the band below it.
bool IsEnvelopesMagic(long magic)
{
   long rel = magic - InpMagicBase;
   return IsOurMagic(magic) && rel >= InpEnvelopesMagicOffset && rel < InpTrendMagicOffset;
}

int ParseEnvelopesDeployIdx(long magic)
{
   return (int)(magic - InpMagicBase - InpEnvelopesMagicOffset);
}

int FindEnvelopesDeployByIdx(int deployIdx)
{
   for(int i = 0; i < ArraySize(g_envelopesDeploys); i++)
      if(g_envelopesDeploys[i].deployIdx == deployIdx)
         return i;
   return -1;
}

//+------------------------------------------------------------------+
//| Deal-level TRADE_UPDATE reporting, called from BridgeEA.mq5's     |
//| OnTradeTransaction once it detects an Envelopes magic.             |
//+------------------------------------------------------------------+
void HandleEnvelopesDealTransaction(long magic, ulong dealTicket)
{
   int deployIdx = ParseEnvelopesDeployIdx(magic);
   int i = FindEnvelopesDeployByIdx(deployIdx);
   string deployId = (i >= 0) ? g_envelopesDeploys[i].deployId : "";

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
         g_envelopesDeploys[i].openTicket = positionId;
      long latency = TakePendingEntryLatency(magic, GetTickCount());
      SendTradeUpdate(deployId, (long)positionId, "FILLED", price, volume, "ENVELOPES", dealProfit, dealCommission, dealSwap, latency);
   }
   else if(entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY)
   {
      bool stillOpen = PositionSelectByTicket(positionId);
      long latency = TakePendingCloseLatency((long)positionId, GetTickCount());
      SendTradeUpdate(deployId, (long)positionId, stillOpen ? "PARTIAL" : "CLOSED", price, volume, "ENVELOPES", dealProfit, dealCommission, dealSwap, latency);
      if(!stillOpen && i >= 0)
      {
         g_envelopesDeploys[i].openTicket     = 0;
         g_envelopesDeploys[i].positionActive = false;
      }
   }
}

#endif // STRATEGY_ENVELOPES_MQH
