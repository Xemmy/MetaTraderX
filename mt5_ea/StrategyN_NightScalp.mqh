//+------------------------------------------------------------------+
//|                                          StrategyN_NightScalp.mqh |
//|                                          Trade Manager Ecosystem |
//+------------------------------------------------------------------+
//
// DEPLOY_STRATEGY_N_NIGHT_SCALP handling for BridgeEA.mq5: a mean-reversion
// scalp that only trades the quiet late-US / Asian session, when ranges are
// tight and price tends to snap back from short-lived extremes. Like Strategy
// Z VWAP, deploying it arms a standing per-symbol watcher rather than a fixed
// set of legs -- but unlike Z the deploy is persisted (StrategyS_Swing.mqh's
// PersistStandingStrategyState) and survives restarts, so it only ends on an
// explicit STOP_STRATEGY_DEPLOY.
//
// Wire format (matches vps_bridge/src/schemas/deployStrategyNNightScalp.schema.ts):
//   {"type":"DEPLOY_STRATEGY_N_NIGHT_SCALP","payload":{"deployId":"...",
//    "symbol":"...","totalRiskPercent":N,"timeframe":"M5",
//    "sessionStartHourGmt":21,"sessionEndHourGmt":2,"maxSpreadPips":N,
//    "takeProfitPips":N,"stopLossAtrMult":N,"maxTradesPerSession":N,
//    "adxMax":N,"trailingStop":false}}
// Every field but deployId/symbol/totalRiskPercent is optional and falls
// back to the matching InpNs* default below.
//
// Entry (checked once per closed bar on the deploy's timeframe). ALL must hold:
//   - GMT hour inside [sessionStartHourGmt, sessionEndHourGmt) -- the window
//     may wrap past midnight (21 -> 2);
//   - outside the broker-rollover blackout (InpNsRolloverBlackoutMin either
//     side of server midnight -- spreads balloon there) and not past the
//     Friday cutoff (InpNsFridayCutoffHourServer, server time);
//   - live spread <= maxSpreadPips. FAILS CLOSED: an unreadable spread or
//     pip size blocks the entry;
//   - ADX(InpNsAdxPeriod) < adxMax on the closed bar -- the market is ranging;
//   - fewer than maxTradesPerSession entries already this session, and no
//     position (or unconfirmed submit) open for this deploy.
// Signal: the closed bar's close below the lower Bollinger band with RSI below
// InpNsRsiOversold -> BUY; close above the upper band with RSI above
// InpNsRsiOverbought -> SELL.
//
// Exits: a hard broker-side SL of MAX(ATR x stopLossAtrMult, InpNsMinSlPips)
// (CLAUDE.md: no order without a Stop Loss), and a broker-side TP at the
// nearer of takeProfitPips and the Bollinger middle line. Any position still
// open once the session window closes is force-closed at market, checked
// once per closed bar -- a night scalp must not drift into the London open.
//
// Magic numbers: InpMagicBase + MTX_NIGHT_SCALP_MAGIC_OFFSET + deployIdx (one
// position per deploy, so no per-level suffix). The band is
// [MTX_NIGHT_SCALP_MAGIC_OFFSET, MTX_SWING_MAGIC_OFFSET) -- see MagicBands.mqh.
//
// Relies on helpers already defined in BridgeEA.mq5 (JsonExtract*,
// SendTradeUpdate, CalculateLotSize, ApplyLotCap, NormalizeVolume,
// NormalizePrice, PipSize, PipsToPoints, GetFillingMode, IsOurMagic,
// RecordPendingEntrySubmit, TakePendingEntryLatency, TakePendingCloseLatency,
// ClosePositionAsync, ArmTrailingForDeploy, IsTesterMode, g_emergencyHalt) and
// in StrategyS_Swing.mqh (PersistStandingStrategyState,
// SendStrategyDeploysStatus, FindStandingDeployById). MQL5 resolves calls
// across the whole compiled module.
//
#ifndef STRATEGY_N_NIGHT_SCALP_MQH
#define STRATEGY_N_NIGHT_SCALP_MQH

input group "=== Strategy N Night Scalp ==="
input string InpNsDefaultTimeframe          = "M5";  // signal timeframe when a deploy omits it: M1, M5 or M15
input int    InpNsDefaultSessionStartGmt    = 21;    // session window start, GMT hour (inclusive)
input int    InpNsDefaultSessionEndGmt      = 2;     // session window end, GMT hour (exclusive); may be < start (wraps past midnight)
input double InpNsDefaultMaxSpreadPips      = 2.0;   // no new entry above this spread
input double InpNsDefaultTakeProfitPips     = 8.0;   // TP ceiling; the Bollinger middle line is used when nearer
input double InpNsDefaultStopLossAtrMult    = 2.0;   // hard SL = ATR x this (floored at InpNsMinSlPips)
input int    InpNsDefaultMaxTradesPerSession = 4;    // entry cap per night
input double InpNsDefaultAdxMax             = 25.0;  // entries only while ADX is below this (ranging market)
input int    InpNsBandsPeriod               = 20;    // Bollinger period
input double InpNsBandsDeviation            = 2.0;   // Bollinger deviation
input int    InpNsRsiPeriod                 = 14;    // RSI period
input double InpNsRsiOversold               = 30.0;  // BUY needs RSI below this
input double InpNsRsiOverbought             = 70.0;  // SELL needs RSI above this
input int    InpNsAdxPeriod                 = 14;    // ADX period for the ranging filter
input int    InpNsAtrPeriod                 = 14;    // ATR period for the SL
input double InpNsMinSlPips                 = 5.0;   // SL floor, so a dead-quiet ATR can't put the stop inside the spread
input int    InpNsRolloverBlackoutMin       = 20;    // no entries this many minutes either side of SERVER midnight (rollover spreads)
input int    InpNsFridayCutoffHourServer    = 20;    // no new entries on Friday from this SERVER hour on (weekend gap)
input int    InpNsTesterGmtOffsetHours      = 2;     // server-minus-GMT offset used in the Strategy Tester, where TimeGMT() is not the broker's
input double InpNsSlippagePips              = 1.0;   // OrderSendAsync deviation tolerance
input bool   InpNsTesterDeploy              = false; // Strategy Tester only: auto-deploy Strategy N on the chart symbol at start (no bridge in a backtest)
input double InpNsTesterRiskPercent         = 0.5;   // risk % for that tester deploy

struct NsDeployInfo
{
   int      deployIdx;
   string   deployId;
   string   symbol;
   string   timeframeName;     // "M1"/"M5"/"M15", kept for persistence
   ENUM_TIMEFRAMES timeframe;
   double   riskPercent;
   int      sessionStartGmt;
   int      sessionEndGmt;
   double   maxSpreadPips;
   double   takeProfitPips;
   double   stopLossAtrMult;
   int      maxTradesPerSession;
   double   adxMax;
   bool     trailingStop;
   int      bandsHandle;
   int      rsiHandle;
   int      adxHandle;
   int      atrHandle;
   datetime lastBarTime;       // last bar this deploy evaluated -- gates checks to once per closed bar
   bool     positionActive;    // true from a successful entry submit until the position is confirmed closed (or self-cleared)
   ulong    openTicket;        // 0 until OnTradeTransaction confirms the entry fill
   datetime entryBarTime;      // the bar the entry was submitted on -- base for the never-filled self-clear
   datetime sessionKey;        // GMT date the current/last session STARTED on -- tradesThisSession resets when it changes
   int      tradesThisSession;
   bool     stopping;          // STOP_STRATEGY_DEPLOY with closePositions: removed once flat
   string   state;             // IDLE / IN_POSITION / OUT_OF_SESSION / BLOCKED (STRATEGY_DEPLOYS_STATUS)
   string   lastReason;        // why the latest entry was skipped/blocked, "" while nothing blocked
};

NsDeployInfo g_nsDeploys[];
int          g_nsSeq = 0;

//+------------------------------------------------------------------+
//| Helpers                                                           |
//+------------------------------------------------------------------+
bool NsTimeframeFromName(const string name, ENUM_TIMEFRAMES &tf)
{
   if(name == "M1")  { tf = PERIOD_M1;  return true; }
   if(name == "M5")  { tf = PERIOD_M5;  return true; }
   if(name == "M15") { tf = PERIOD_M15; return true; }
   return false;
}

// Server-minus-GMT offset in seconds. Live it is measured, rounded to the
// nearest 30 minutes (some brokers run :30 offsets); in the Strategy Tester
// TimeGMT() reflects the tester machine rather than the broker, so the
// InpNsTesterGmtOffsetHours input is used instead.
long NsServerGmtOffsetSec()
{
   if(IsTesterMode())
      return (long)InpNsTesterGmtOffsetHours * 3600;
   long raw = (long)(TimeTradeServer() - TimeGMT());
   return (long)MathRound((double)raw / 1800.0) * 1800;
}

bool NsHourInWindow(int hour, int startHour, int endHour)
{
   if(startHour < endHour)
      return hour >= startHour && hour < endHour;
   return hour >= startHour || hour < endHour; // wraps past midnight
}

// GMT date (00:00) the session containing `gmt` started on. For a wrapping
// window, the early-morning half belongs to the previous day's session.
datetime NsSessionKey(datetime gmt, int startHour, int endHour)
{
   MqlDateTime dt;
   TimeToStruct(gmt, dt);
   int hour = dt.hour;
   dt.hour = 0;
   dt.min  = 0;
   dt.sec  = 0;
   datetime day = StructToTime(dt);
   if(startHour > endHour && hour < endHour)
      day -= 86400;
   return day;
}

bool NsEnsureHandles(int i)
{
   string sym = g_nsDeploys[i].symbol;
   ENUM_TIMEFRAMES tf = g_nsDeploys[i].timeframe;
   if(g_nsDeploys[i].bandsHandle == INVALID_HANDLE)
      g_nsDeploys[i].bandsHandle = iBands(sym, tf, InpNsBandsPeriod, 0, InpNsBandsDeviation, PRICE_CLOSE);
   if(g_nsDeploys[i].rsiHandle == INVALID_HANDLE)
      g_nsDeploys[i].rsiHandle = iRSI(sym, tf, InpNsRsiPeriod, PRICE_CLOSE);
   if(g_nsDeploys[i].adxHandle == INVALID_HANDLE)
      g_nsDeploys[i].adxHandle = iADX(sym, tf, InpNsAdxPeriod);
   if(g_nsDeploys[i].atrHandle == INVALID_HANDLE)
      g_nsDeploys[i].atrHandle = iATR(sym, tf, InpNsAtrPeriod);
   return g_nsDeploys[i].bandsHandle != INVALID_HANDLE && g_nsDeploys[i].rsiHandle != INVALID_HANDLE
       && g_nsDeploys[i].adxHandle != INVALID_HANDLE && g_nsDeploys[i].atrHandle != INVALID_HANDLE;
}

void NsReleaseHandles(int i)
{
   if(g_nsDeploys[i].bandsHandle != INVALID_HANDLE) IndicatorRelease(g_nsDeploys[i].bandsHandle);
   if(g_nsDeploys[i].rsiHandle != INVALID_HANDLE)   IndicatorRelease(g_nsDeploys[i].rsiHandle);
   if(g_nsDeploys[i].adxHandle != INVALID_HANDLE)   IndicatorRelease(g_nsDeploys[i].adxHandle);
   if(g_nsDeploys[i].atrHandle != INVALID_HANDLE)   IndicatorRelease(g_nsDeploys[i].atrHandle);
   g_nsDeploys[i].bandsHandle = INVALID_HANDLE;
   g_nsDeploys[i].rsiHandle   = INVALID_HANDLE;
   g_nsDeploys[i].adxHandle   = INVALID_HANDLE;
   g_nsDeploys[i].atrHandle   = INVALID_HANDLE;
}

void NsReleaseAllHandles()
{
   for(int i = 0; i < ArraySize(g_nsDeploys); i++)
      NsReleaseHandles(i);
}

void NsRemoveDeploy(int i)
{
   NsReleaseHandles(i);
   int n = ArraySize(g_nsDeploys);
   for(int j = i; j < n - 1; j++)
      g_nsDeploys[j] = g_nsDeploys[j + 1];
   ArrayResize(g_nsDeploys, n - 1);
}

void NsReject(const string deployId, const string reason, const string payloadJson)
{
   LogError("BridgeEA: DEPLOY_STRATEGY_N_NIGHT_SCALP rejected - " + reason + ": " + payloadJson);
   SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
}

//+------------------------------------------------------------------+
//| DEPLOY_STRATEGY_N_NIGHT_SCALP entry point                         |
//+------------------------------------------------------------------+
void HandleDeployStrategyNNightScalp(const string &payloadJson)
{
   string deployId, symbolName;
   double totalRiskPercent = 0;
   string tfName          = InpNsDefaultTimeframe;
   double startField      = InpNsDefaultSessionStartGmt;
   double endField        = InpNsDefaultSessionEndGmt;
   double maxSpreadPips   = InpNsDefaultMaxSpreadPips;
   double takeProfitPips  = InpNsDefaultTakeProfitPips;
   double stopLossAtrMult = InpNsDefaultStopLossAtrMult;
   double maxTradesField  = InpNsDefaultMaxTradesPerSession;
   double adxMax          = InpNsDefaultAdxMax;
   bool   trailingStop    = false;

   if(!JsonExtractString(payloadJson, "deployId", deployId) || StringLen(deployId) == 0)
   {
      LogError("BridgeEA: DEPLOY_STRATEGY_N_NIGHT_SCALP missing deployId, cannot report status, discarding: " + payloadJson);
      return;
   }
   bool hasSymbol = JsonExtractString(payloadJson, "symbol", symbolName);
   bool hasRisk   = JsonExtractNumber(payloadJson, "totalRiskPercent", totalRiskPercent);
   JsonExtractString(payloadJson, "timeframe", tfName);
   JsonExtractNumber(payloadJson, "sessionStartHourGmt", startField);
   JsonExtractNumber(payloadJson, "sessionEndHourGmt", endField);
   JsonExtractNumber(payloadJson, "maxSpreadPips", maxSpreadPips);
   JsonExtractNumber(payloadJson, "takeProfitPips", takeProfitPips);
   JsonExtractNumber(payloadJson, "stopLossAtrMult", stopLossAtrMult);
   JsonExtractNumber(payloadJson, "maxTradesPerSession", maxTradesField);
   JsonExtractNumber(payloadJson, "adxMax", adxMax);
   JsonExtractBool(payloadJson, "trailingStop", trailingStop);

   // Re-validated here even though the bridge schema bounds every field:
   // the EA also serves reconnects and must not trust that every frame
   // passed a current bridge.
   if(g_emergencyHalt)
      { NsReject(deployId, "EMERGENCY_HALT active (equity kill-switch tripped)", payloadJson); return; }
   if(!hasSymbol || !hasRisk)
      { NsReject(deployId, "missing symbol/totalRiskPercent", payloadJson); return; }
   if(totalRiskPercent <= 0 || totalRiskPercent > 5)
      { NsReject(deployId, "totalRiskPercent outside (0, 5]", payloadJson); return; }
   ENUM_TIMEFRAMES tf;
   if(!NsTimeframeFromName(tfName, tf))
      { NsReject(deployId, "timeframe must be M1, M5 or M15", payloadJson); return; }
   int startHour = (int)MathRound(startField);
   int endHour   = (int)MathRound(endField);
   if(startHour < 0 || startHour > 23 || endHour < 0 || endHour > 23 || startHour == endHour)
      { NsReject(deployId, "session hours must be 0-23 and differ", payloadJson); return; }
   int maxTrades = (int)MathRound(maxTradesField);
   if(maxSpreadPips <= 0 || takeProfitPips <= 0 || stopLossAtrMult <= 0 || adxMax <= 0 || maxTrades < 1)
      { NsReject(deployId, "non-positive spread/TP/SL/ADX/trade-count setting", payloadJson); return; }
   if(FindStandingDeployById(deployId))
      { NsReject(deployId, "deployId already deployed", payloadJson); return; }
   if(g_nsSeq >= MTX_SWING_MAGIC_OFFSET - MTX_NIGHT_SCALP_MAGIC_OFFSET - 1)
      { NsReject(deployId, "magic band exhausted", payloadJson); return; }
   if(!MQLInfoInteger(MQL_TRADE_ALLOWED))
      { NsReject(deployId, "AutoTrading disabled", payloadJson); return; }
   if(!SymbolSelect(symbolName, true))
      { NsReject(deployId, "unknown symbol " + symbolName, payloadJson); return; }

   int idx = ArraySize(g_nsDeploys);
   ArrayResize(g_nsDeploys, idx + 1);
   g_nsDeploys[idx].deployIdx           = ++g_nsSeq;
   g_nsDeploys[idx].deployId            = deployId;
   g_nsDeploys[idx].symbol              = symbolName;
   g_nsDeploys[idx].timeframeName       = tfName;
   g_nsDeploys[idx].timeframe           = tf;
   g_nsDeploys[idx].riskPercent         = totalRiskPercent;
   g_nsDeploys[idx].sessionStartGmt     = startHour;
   g_nsDeploys[idx].sessionEndGmt       = endHour;
   g_nsDeploys[idx].maxSpreadPips       = maxSpreadPips;
   g_nsDeploys[idx].takeProfitPips      = takeProfitPips;
   g_nsDeploys[idx].stopLossAtrMult     = stopLossAtrMult;
   g_nsDeploys[idx].maxTradesPerSession = maxTrades;
   g_nsDeploys[idx].adxMax              = adxMax;
   g_nsDeploys[idx].trailingStop        = trailingStop;
   g_nsDeploys[idx].bandsHandle         = INVALID_HANDLE;
   g_nsDeploys[idx].rsiHandle           = INVALID_HANDLE;
   g_nsDeploys[idx].adxHandle           = INVALID_HANDLE;
   g_nsDeploys[idx].atrHandle           = INVALID_HANDLE;
   g_nsDeploys[idx].lastBarTime         = 0;
   g_nsDeploys[idx].positionActive      = false;
   g_nsDeploys[idx].openTicket          = 0;
   g_nsDeploys[idx].entryBarTime        = 0;
   g_nsDeploys[idx].sessionKey          = 0;
   g_nsDeploys[idx].tradesThisSession   = 0;
   g_nsDeploys[idx].stopping            = false;
   g_nsDeploys[idx].state               = "IDLE";
   g_nsDeploys[idx].lastReason          = "";

   if(!NsEnsureHandles(idx))
   {
      NsRemoveDeploy(idx);
      g_nsSeq--;
      NsReject(deployId, StringFormat("indicator handle creation failed for %s (err=%d)", symbolName, GetLastError()), payloadJson);
      return;
   }

   if(trailingStop)
      ArmTrailingForDeploy(deployId);

   LogInfo(StringFormat("BridgeEA: Strategy N Night Scalp armed for %s %s (deploy %s) - session %02d-%02d GMT, max spread %.1f pips, TP %.1f pips, SL ATR x%.2f, ADX < %.1f, %d trade(s)/session, risk %.2f%%",
               symbolName, tfName, deployId, startHour, endHour, maxSpreadPips, takeProfitPips, stopLossAtrMult, adxMax, maxTrades, totalRiskPercent));
   PersistStandingStrategyState();
   SendStrategyDeploysStatus();
}

//+------------------------------------------------------------------+
//| Per-deploy closed-bar sweep -- called every OnTick (inside the    |
//| g_AutoStrategyActive gate). Cheap when no bar has just closed.    |
//+------------------------------------------------------------------+
void StrategyNNightScalpUpdate()
{
   for(int i = ArraySize(g_nsDeploys) - 1; i >= 0; i--)
   {
      if(g_nsDeploys[i].stopping)
         continue; // handled by StandingStrategyHousekeeping

      string sym = g_nsDeploys[i].symbol;
      datetime barTime = iTime(sym, g_nsDeploys[i].timeframe, 0);
      if(barTime == 0 || barTime == g_nsDeploys[i].lastBarTime)
         continue;
      g_nsDeploys[i].lastBarTime = barTime;

      // Unconfirmed submit (rejected server-side with no deal): one extra
      // bar of grace, then allow fresh signals again -- same as Strategy Z.
      if(g_nsDeploys[i].positionActive && g_nsDeploys[i].openTicket == 0)
      {
         long staleShift = iBarShift(sym, g_nsDeploys[i].timeframe, g_nsDeploys[i].entryBarTime, false);
         if(staleShift > 1)
            g_nsDeploys[i].positionActive = false;
      }

      datetime gmt = (datetime)((long)TimeTradeServer() - NsServerGmtOffsetSec());
      MqlDateTime gdt;
      TimeToStruct(gmt, gdt);
      bool inSession = NsHourInWindow(gdt.hour, g_nsDeploys[i].sessionStartGmt, g_nsDeploys[i].sessionEndGmt);

      if(g_nsDeploys[i].positionActive)
      {
         g_nsDeploys[i].state = "IN_POSITION";
         // Session over: a night scalp must not drift into the next session's volatility.
         if(!inSession && g_nsDeploys[i].openTicket != 0 && PositionSelectByTicket(g_nsDeploys[i].openTicket))
         {
            if(ClosePositionAsync(g_nsDeploys[i].openTicket))
               LogInfo(StringFormat("BridgeEA: Strategy N session-end exit on %s (deploy %s)", sym, g_nsDeploys[i].deployId));
            else
               LogError(StringFormat("BridgeEA: Strategy N session-end close failed on %s (deploy %s), err=%d", sym, g_nsDeploys[i].deployId, GetLastError()));
         }
         continue;
      }

      if(!inSession)
      {
         g_nsDeploys[i].state      = "OUT_OF_SESSION";
         g_nsDeploys[i].lastReason = "";
         continue;
      }

      datetime key = NsSessionKey(gmt, g_nsDeploys[i].sessionStartGmt, g_nsDeploys[i].sessionEndGmt);
      if(key != g_nsDeploys[i].sessionKey)
      {
         g_nsDeploys[i].sessionKey        = key;
         g_nsDeploys[i].tradesThisSession = 0;
      }

      string reason = NsEntryBlockReason(i);
      if(StringLen(reason) > 0)
      {
         g_nsDeploys[i].state      = "BLOCKED";
         g_nsDeploys[i].lastReason = reason;
         continue;
      }
      g_nsDeploys[i].state      = "IDLE";
      g_nsDeploys[i].lastReason = "";

      EvaluateNsEntry(i);
   }
}

// "" when nothing structural blocks an entry; otherwise a short reason for
// STRATEGY_DEPLOYS_STATUS. Signal-level filters (ADX, bands) live in
// EvaluateNsEntry -- they are the strategy saying "no", not a block.
string NsEntryBlockReason(int i)
{
   string sym = g_nsDeploys[i].symbol;
   if(g_emergencyHalt)
      return "emergency halt";
   if(!MQLInfoInteger(MQL_TRADE_ALLOWED))
      return "AutoTrading disabled";
   if(g_nsDeploys[i].tradesThisSession >= g_nsDeploys[i].maxTradesPerSession)
      return "session trade cap reached";

   MqlDateTime sdt;
   TimeToStruct(TimeTradeServer(), sdt);
   int minuteOfDay = sdt.hour * 60 + sdt.min;
   if(minuteOfDay < InpNsRolloverBlackoutMin || minuteOfDay >= 1440 - InpNsRolloverBlackoutMin)
      return "rollover blackout";
   if(sdt.day_of_week == 5 && sdt.hour >= InpNsFridayCutoffHourServer)
      return "Friday cutoff";
   if(sdt.day_of_week == 6 || sdt.day_of_week == 0)
      return "weekend";

   // Fails closed: an unreadable spread or pip size blocks the entry.
   double pip = PipSize(sym);
   MqlTick tick;
   if(pip <= 0 || !SymbolInfoTick(sym, tick) || tick.ask <= 0 || tick.bid <= 0)
      return "spread unreadable";
   double spreadPips = (tick.ask - tick.bid) / pip;
   if(spreadPips > g_nsDeploys[i].maxSpreadPips)
      return StringFormat("spread %.1f > %.1f pips", spreadPips, g_nsDeploys[i].maxSpreadPips);
   return "";
}

//+------------------------------------------------------------------+
//| Entry signal off the just-closed bar (bar 1).                     |
//+------------------------------------------------------------------+
void EvaluateNsEntry(int i)
{
   if(!NsEnsureHandles(i))
   {
      LogWarn(StringFormat("BridgeEA: Strategy N deploy %s - indicator handles unavailable (err=%d), skipping bar", g_nsDeploys[i].deployId, GetLastError()));
      return;
   }
   string sym = g_nsDeploys[i].symbol;

   double upper[], middle[], lower[], rsi[], adx[], atr[];
   MqlRates rates[];
   if(CopyBuffer(g_nsDeploys[i].bandsHandle, 0, 1, 1, middle) <= 0) return;
   if(CopyBuffer(g_nsDeploys[i].bandsHandle, 1, 1, 1, upper) <= 0)  return;
   if(CopyBuffer(g_nsDeploys[i].bandsHandle, 2, 1, 1, lower) <= 0)  return;
   if(CopyBuffer(g_nsDeploys[i].rsiHandle, 0, 1, 1, rsi) <= 0)      return;
   if(CopyBuffer(g_nsDeploys[i].adxHandle, 0, 1, 1, adx) <= 0)      return;
   if(CopyBuffer(g_nsDeploys[i].atrHandle, 0, 1, 1, atr) <= 0)      return;
   if(CopyRates(sym, g_nsDeploys[i].timeframe, 1, 1, rates) <= 0)   return;
   if(atr[0] <= 0 || middle[0] <= 0)
      return;

   if(adx[0] >= g_nsDeploys[i].adxMax)
      return; // trending -- mean reversion is the wrong tool

   double close = rates[0].close;
   if(close < lower[0] && rsi[0] < InpNsRsiOversold)
      OpenNsPosition(i, ORDER_TYPE_BUY, middle[0], atr[0]);
   else if(close > upper[0] && rsi[0] > InpNsRsiOverbought)
      OpenNsPosition(i, ORDER_TYPE_SELL, middle[0], atr[0]);
}

void OpenNsPosition(int i, ENUM_ORDER_TYPE orderType, double middleBand, double atr)
{
   string sym      = g_nsDeploys[i].symbol;
   string deployId = g_nsDeploys[i].deployId;

   if(g_emergencyHalt)
      return; // kill-switch tripped since the block check -- stay flat

   MqlTick tick;
   if(!SymbolInfoTick(sym, tick))
      return;
   double pip = PipSize(sym);
   if(pip <= 0)
      return;

   bool isBuy = (orderType == ORDER_TYPE_BUY);
   double entryPrice = isBuy ? tick.ask : tick.bid;
   double spread     = tick.ask - tick.bid;

   double slDistance = MathMax(atr * g_nsDeploys[i].stopLossAtrMult, InpNsMinSlPips * pip);
   double tpDistance = g_nsDeploys[i].takeProfitPips * pip;
   double middleDistance = isBuy ? middleBand - entryPrice : entryPrice - middleBand;
   if(middleDistance > 0)
      tpDistance = MathMin(tpDistance, middleDistance);

   // A target inside twice the spread is not worth paying the spread for.
   if(tpDistance <= 2.0 * spread)
   {
      g_nsDeploys[i].lastReason = "target too close to spread";
      return;
   }

   double sl = isBuy ? entryPrice - slDistance : entryPrice + slDistance;
   double tp = isBuy ? entryPrice + tpDistance : entryPrice - tpDistance;

   double lots = CalculateLotSize(sym, g_nsDeploys[i].riskPercent, slDistance);
   lots = ApplyLotCap(lots);
   lots = NormalizeVolume(sym, lots);
   if(lots < SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN))
   {
      LogWarn(StringFormat("BridgeEA: Strategy N signal on %s (deploy %s) skipped - computed lot size below broker minimum", sym, deployId));
      g_nsDeploys[i].lastReason = "lot size below broker minimum";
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
   req.deviation    = PipsToPoints(sym, InpNsSlippagePips);
   req.magic        = (ulong)MagicForNsDeploy(g_nsDeploys[i].deployIdx);
   req.comment      = "NSCALP";
   req.type_filling = GetFillingMode(sym);
   req.type_time    = ORDER_TIME_GTC;

   RecordPendingEntrySubmit((long)req.magic, GetTickCount());

   if(!OrderSendAsync(req, res))
   {
      LogError(StringFormat("BridgeEA: Strategy N entry submit failed for %s (deploy %s), err=%d retcode=%d", sym, deployId, GetLastError(), res.retcode));
      return;
   }

   // Counted at submit, not at fill, so a burst of server-side rejections
   // can't exceed the session cap -- fails closed.
   g_nsDeploys[i].tradesThisSession++;
   g_nsDeploys[i].positionActive = true;
   g_nsDeploys[i].entryBarTime   = g_nsDeploys[i].lastBarTime;
   g_nsDeploys[i].state          = "IN_POSITION";
   LogInfo(StringFormat("BridgeEA: Strategy N %s on %s (deploy %s) - entry %.5f, SL %.5f, TP %.5f, %.2f lot(s), trade %d/%d this session",
               isBuy ? "BUY" : "SELL", sym, deployId, entryPrice, sl, tp, lots,
               g_nsDeploys[i].tradesThisSession, g_nsDeploys[i].maxTradesPerSession));
   PersistStandingStrategyState();
}

//+------------------------------------------------------------------+
//| Magic numbering / bookkeeping                                     |
//+------------------------------------------------------------------+
long MagicForNsDeploy(int deployIdx)
{
   return InpMagicBase + MTX_NIGHT_SCALP_MAGIC_OFFSET + deployIdx;
}

bool IsNsMagic(long magic)
{
   long rel = magic - InpMagicBase;
   return IsOurMagic(magic) && rel >= MTX_NIGHT_SCALP_MAGIC_OFFSET && rel < MTX_SWING_MAGIC_OFFSET;
}

int FindNsDeployByMagic(long magic)
{
   int deployIdx = (int)(magic - InpMagicBase - MTX_NIGHT_SCALP_MAGIC_OFFSET);
   for(int i = 0; i < ArraySize(g_nsDeploys); i++)
      if(g_nsDeploys[i].deployIdx == deployIdx)
         return i;
   return -1;
}

int FindNsDeployById(const string deployId)
{
   for(int i = 0; i < ArraySize(g_nsDeploys); i++)
      if(g_nsDeploys[i].deployId == deployId)
         return i;
   return -1;
}

//+------------------------------------------------------------------+
//| Deal-level TRADE_UPDATE reporting, called from BridgeEA.mq5's     |
//| OnTradeTransaction once it detects a Strategy N magic.            |
//+------------------------------------------------------------------+
void HandleNsDealTransaction(long magic, ulong dealTicket)
{
   int i = FindNsDeployByMagic(magic);
   string deployId = (i >= 0) ? g_nsDeploys[i].deployId : "";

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
         g_nsDeploys[i].openTicket     = positionId;
         g_nsDeploys[i].positionActive = true;
         g_nsDeploys[i].state          = "IN_POSITION";
      }
      long latency = TakePendingEntryLatency(magic, GetTickCount());
      SendTradeUpdate(deployId, (long)positionId, "FILLED", price, volume, "NSCALP", dealProfit, dealCommission, dealSwap, latency);
   }
   else if(entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY)
   {
      bool stillOpen = PositionSelectByTicket(positionId);
      long latency = TakePendingCloseLatency((long)positionId, GetTickCount());
      SendTradeUpdate(deployId, (long)positionId, stillOpen ? "PARTIAL" : "CLOSED", price, volume, "NSCALP", dealProfit, dealCommission, dealSwap, latency);
      if(!stillOpen && i >= 0)
      {
         g_nsDeploys[i].openTicket     = 0;
         g_nsDeploys[i].positionActive = false;
         g_nsDeploys[i].state          = "IDLE";
      }
   }
   PersistStandingStrategyState();
}

#endif // STRATEGY_N_NIGHT_SCALP_MQH
