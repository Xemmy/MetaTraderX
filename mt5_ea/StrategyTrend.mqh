//+------------------------------------------------------------------+
//|                                                  StrategyTrend.mqh |
//|                                          Trade Manager Ecosystem |
//+------------------------------------------------------------------+
//
// DEPLOY_STRATEGY_TREND handling for BridgeEA.mq5: a Donchian-channel
// breakout runner with ATR-derived stops, volatility-targeted sizing, and
// no take-profit. Like StrategyZ_VWAP.mqh/StrategyEnvelopes.mqh (and unlike
// StrategyXGrid.mqh's fixed set of legs) deploying this arms a standing
// per-symbol watcher that keeps evaluating the entry condition on every
// closed InpTrendTimeframe candle until the EA is restarted.
//
// ======================== WHY THIS EXISTS ============================
//
// Every other strategy in this EA is short-volatility and negatively
// skewed: Strategy X Grid, Strategy Z VWAP, Strategy Envelopes and
// ProfitCycle's scalp ladder all bet on price coming BACK. They win often
// and small, and lose rarely and large. That family shares one failure
// mode -- a sustained directional move -- which is why
// MarketRegimeAnalyzer.mqh exists at all and why
// gridRiskGuard.ts's checkMarketRegimeForGrid pauses grid expansion once
// ADX crosses InpRegimeAdxTrendThreshold.
//
// Before this file, a TRENDING verdict was purely a brake: the grid stood
// down and nothing took its place. This strategy is the other side of that
// signal. It is positively skewed -- it loses often and small (breakouts
// fail constantly) and wins rarely and large -- so its return stream is
// roughly uncorrelated with, and in trend episodes anticorrelated with,
// everything else here. That is the entire point: it is not "a better
// strategy", it is the one whose worst case is the others' worst case
// inverted.
//
// ==================== NO TAKE-PROFIT, DELIBERATELY ===================
//
// There is no TP field anywhere in this file and no schema field to set
// one. This is the single most important design decision in the module and
// a later reader WILL be tempted to "fix" it.
//
// A trend follower's entire expectancy lives in the right tail. The
// per-trade hit rate is typically well under 50%; profitability comes from
// a small number of trades that run for many multiples of their initial
// risk. Capping the winner at a fixed TP truncates exactly that tail while
// leaving the full left tail intact -- it converts a positive-skew system
// into a negative-skew one with a worse edge than the mean-reversion
// strategies it was added to complement. Adding a TP here does not make
// this safer; it removes the reason to run it.
//
// Exits are therefore both trailing and signal-based, never target-based:
//   1. Opposite Donchian(exitPeriod) break -- the classic channel exit.
//      Closes every unit at market.
//   2. The Chandelier ATR trail (BridgeEA.mq5's UpdateChandelierTrail),
//      armed per-deploy through the same deployId-keyed registry the grid
//      and the other strategies use, when `trailingStop` is set.
//   3. The initial hard SL at atrStopMultiple * ATR, which every unit
//      always carries (CLAUDE.md: the EA must reject any order sent
//      without a Stop Loss).
// (1) and (3) are unconditional. (2) is opt-in and is what actually lets a
// winner run past the point where the channel exit would have given a large
// open profit back.
//
// Wire format (matches vps_bridge/src/schemas/deployStrategyTrend.schema.ts):
//   {"type":"DEPLOY_STRATEGY_TREND","payload":{"deployId":"...",
//    "symbol":"...","totalRiskPercent":N,"entryPeriod":N,"exitPeriod":N,
//    "atrStopMultiple":N,"breakoutBufferAtr":N,"maxUnits":N,
//    "minAdx":N,"trailingStop":true|false}}
// Everything after totalRiskPercent is optional and falls back to the
// corresponding InpTrend* input.
//
// ========================= ENTRY RULE ================================
//
// Evaluated once per closed InpTrendTimeframe candle, on the bar that just
// closed (shift 1), never on the forming bar 0.
//
//   channelHigh = highest HIGH over the `entryPeriod` bars ENDING JUST
//                 BEFORE the signal bar -- shifts 2 .. entryPeriod+1.
//   channelLow  = lowest LOW over the same window.
//
// The exclusion of the signal bar itself is not cosmetic. If the window
// started at shift 1 it would include the signal bar's own high, making
// "signal bar broke the channel high" true on essentially every bar that
// prints a new local high, which is a different (and far worse) strategy
// than the one described here. This is the standard off-by-one in Donchian
// implementations; the window start is 2 for exactly this reason.
//
//   BUY  when close(1) > channelHigh + breakoutBufferAtr * ATR
//   SELL when close(1) < channelLow  - breakoutBufferAtr * ATR
//
// Two deliberate departures from the textbook 1980s rule, both because the
// textbook rule's edge has visibly decayed as more participants fade it:
//
//   * CLOSE-based, not intrabar-high-based. An intrabar touch of an
//     obvious N-bar extreme is the most heavily stop-hunted price in the
//     market; requiring the candle to CLOSE beyond it filters the sweep-
//     and-revert case that fills a naive breakout at the worst price on
//     the bar.
//   * A breakoutBufferAtr * ATR buffer beyond the channel edge, so the
//     trigger price is not the round, universally-watched channel level
//     itself.
//
// Both make the strategy later and slightly worse in a clean trend, and
// materially better in the chop that produces most of its losing trades.
//
// ==================== REGIME GATE (per-deploy ADX) ===================
//
// A breakout is only taken when ADX(InpTrendAdxPeriod) on the DEPLOY'S OWN
// symbol and timeframe is >= minAdx. This is the exact inverse of the gate
// StrategyXGrid.mqh's dormant-activation check applies (it activates the
// grid only when `adx < InpRegimeAdxTrendThreshold`), so the grid and this
// strategy are structurally prevented from both being live on the same
// instrument in the same regime.
//
// NOTE, because it is a real trap: this file does NOT read
// g_regimeAnalyzer. That analyzer is bound to the EA's ATTACHED CHART
// symbol at PERIOD_CURRENT (see MarketRegimeAnalyzer.mqh's Init, called
// with _Symbol) and is the right source for the broadcast the app renders.
// A trend deploy can target any symbol on any timeframe, so reading the
// chart-bound analyzer would gate a GBPUSD H1 breakout on, say, XAUUSD M15's
// ADX. This module therefore owns a per-deploy iADX handle on the deploy's
// own symbol/timeframe and reads that.
//
// ===================== SIZING = VOLATILITY TARGETING =================
//
// Per unit: risk = totalRiskPercent / maxUnits, converted to lots by
// CalculateLotSize against the ATR-derived stop DISTANCE. Because the stop
// distance is itself a multiple of ATR, the resulting lot size is inversely
// proportional to the instrument's current volatility -- a volatile symbol
// gets fewer lots, a quiet one more, and the money at risk per unit is the
// same fraction of the account either way. That is simultaneously the
// Turtle "N unit" and the standard volatility-targeting construction; no
// separate scaling step is needed or wanted.
//
// ========================== PYRAMIDING ===============================
//
// Optional (maxUnits > 1, default 1 = off). Each additional unit is added
// once price has moved a further InpTrendPyramidSpacingAtr * ATR_at_entry
// in the trade's favour from the LAST unit's entry, up to maxUnits.
//
// On every add, ALL open units' stops are moved to atrStopMultiple *
// ATR_at_entry behind the NEWEST entry. Without that step four units at two
// ATR each would carry roughly eight ATR of aggregate risk; with it,
// aggregate risk stays near the single-unit figure and the earlier units
// are already at or past breakeven by the time the last one is added. The
// stop is only ever moved in the favourable direction -- MoveTrendStopsTo
// refuses to loosen an existing stop, so a re-add after a partial close can
// never widen risk.
//
// ATR_at_entry is captured once, at the FIRST unit's entry, and reused for
// every add and every stop recomputation in that position's life. Using a
// live ATR instead would let a volatility spike mid-trend retroactively
// widen the stop of an already-open unit.
//
// =========================== COOLDOWN ================================
//
// After a deploy goes flat, InpTrendCooldownCandles closed candles must
// pass before a new signal is accepted. Failed breakouts cluster: the bar
// that stops out a long is very often followed within a bar or two by
// another close back above the same channel high. Without a cooldown the
// strategy re-enters the identical failing trade repeatedly in a chop
// episode, which is where its losing streaks come from.
//
// Magic numbers: InpMagicBase + InpTrendMagicOffset + deployIdx (one magic
// per deploy -- every unit of a pyramid shares it, exactly as every
// Envelopes position shares one). The band sits BETWEEN Envelopes and
// ProfitCycle, per StrategyEnvelopes.mqh's rule that a new band goes
// between two existing ones and only the highest (kill-switch hedge) may
// be open-ended. IsEnvelopesMagic's upper bound moved from
// InpProfitCycleMagicOffset to InpTrendMagicOffset when this band was
// inserted. The full ordering, all relative to InpMagicBase:
//   [0, InpGridMagicOffset)                tranche groups
//   [InpGridMagicOffset, InpMartingale..)  Strategy X Grid legs
//   [InpMartingaleMagicOffset, InpDca..)   Martingale ladder legs (StrategyAveragingLadder.mqh)
//   [InpDcaMagicOffset, InpZVwapMagicOff.) DCA ladder legs (StrategyAveragingLadder.mqh)
//   [InpZVwapMagicOffset, InpEnv...)       Strategy Z VWAP
//   [InpEnvelopesMagicOffset, InpTre.)     Strategy Envelopes
//   [InpTrendMagicOffset, InpProfit..)     Strategy Trend            <-- this
//   [InpProfitCycleMagicOffset, InpR.)     Profit Cycle scalp legs
//   [InpRescueMagicOffset, InpKillSwi..)   Rescue Hedge legs
//   InpKillSwitchHedgeMagicOffset exactly  Kill-Switch Hedge legs (one magic; IsOurMagic's upper bound)
//
// Relies on helpers already defined in BridgeEA.mq5: JsonExtract*,
// SendTradeUpdate, CalculateLotSize, NormalizeVolume, NormalizePrice,
// PipsToPoints, GetFillingMode, IsOurMagic, EALog, ArmTrailingForDeploy,
// ModifyStopLossAsync, RecordPendingEntrySubmit, TakePendingEntryLatency,
// TakePendingCloseLatency, ClosePositionAsync, InpMagicBase, InpMaxLotCap,
// g_emergencyHalt. MQL5 resolves calls across the whole compiled module, so
// declaration order between this file and BridgeEA.mq5 does not matter.
//
#ifndef STRATEGY_TREND_MQH
#define STRATEGY_TREND_MQH

input group "=== Strategy Trend (Donchian Breakout Runner) ==="
input ENUM_TIMEFRAMES InpTrendTimeframe            = PERIOD_H1; // candle timeframe the entry/exit signals evaluate on
input int    InpTrendDefaultEntryPeriod            = 20;        // default Donchian lookback for the ENTRY channel when a deploy omits entryPeriod
input int    InpTrendDefaultExitPeriod             = 10;        // default Donchian lookback for the opposite-side EXIT channel when a deploy omits exitPeriod
input int    InpTrendAtrPeriod                     = 14;        // ATR period backing both the stop distance and the breakout buffer
input double InpTrendDefaultAtrStopMultiple        = 2.0;       // default hard SL distance in ATRs when a deploy omits atrStopMultiple
input double InpTrendDefaultBreakoutBufferAtr      = 0.10;      // default extra distance beyond the channel edge, in ATRs, a close must clear
input int    InpTrendAdxPeriod                     = 14;        // ADX period for the per-deploy regime gate
input double InpTrendDefaultMinAdx                 = 20.0;      // default ADX floor a breakout must clear when a deploy omits minAdx
input int    InpTrendDefaultMaxUnits               = 1;         // default pyramid unit cap when a deploy omits maxUnits (1 = pyramiding off)
input double InpTrendPyramidSpacingAtr             = 0.5;       // favourable move, in ATRs at entry, between pyramid adds
input int    InpTrendCooldownCandles               = 3;         // closed candles that must pass after going flat before a new signal is taken
input double InpTrendSlippagePips                  = 3.0;       // OrderSendAsync deviation tolerance, broker-normalized (see PipsToPoints)
input int    InpTrendMagicOffset                   = 1400000;   // offset added to InpMagicBase; must stay above InpEnvelopesMagicOffset and below InpProfitCycleMagicOffset (see header band table)

// Hard ceiling on pyramid units per deploy. Bounds the static ticket array
// below; the schema's own `maxUnits` maximum matches it, and
// HandleDeployStrategyTrend clamps regardless so a hand-rolled payload that
// bypassed the bridge still cannot overrun the array.
#define TREND_MAX_UNITS 8

struct TrendDeployInfo
{
   int      deployIdx;
   string   deployId;
   string   symbol;
   int      entryPeriod;
   int      exitPeriod;
   double   atrStopMultiple;
   double   breakoutBufferAtr;
   double   minAdx;
   int      maxUnits;
   double   riskPercent;        // TOTAL across all units; each unit gets riskPercent / maxUnits
   int      atrHandle;
   int      adxHandle;
   datetime lastBarTime;        // last InpTrendTimeframe bar this deploy evaluated -- gates all checks to once per closed candle
   int      direction;          // +1 long, -1 short, 0 flat
   double   entryAtr;           // ATR captured at the FIRST unit's entry; frozen for this position's whole life
   double   lastUnitEntryPrice; // entry price of the most recent filled unit -- base for the next pyramid add
   int      unitsFilled;        // confirmed-open units
   ulong    tickets[TREND_MAX_UNITS];
   bool     submitPending;      // true from an entry submit until its fill is confirmed (or it self-clears)
   datetime submitBarTime;      // bar the pending submit went out on -- base for the never-filled self-clear
   int      cooldownLeft;       // closed candles still to wait after going flat
};

TrendDeployInfo g_trendDeploys[];
int             g_trendSeq = 0;

//+------------------------------------------------------------------+
//| DEPLOY_STRATEGY_TREND entry point                                 |
//+------------------------------------------------------------------+
void HandleDeployStrategyTrend(const string &payloadJson)
{
   string deployId, symbolName;
   double totalRiskPercent;
   double entryPeriodField   = InpTrendDefaultEntryPeriod;
   double exitPeriodField    = InpTrendDefaultExitPeriod;
   double atrStopMultiple    = InpTrendDefaultAtrStopMultiple;
   double breakoutBufferAtr  = InpTrendDefaultBreakoutBufferAtr;
   double minAdx             = InpTrendDefaultMinAdx;
   double maxUnitsField      = InpTrendDefaultMaxUnits;

   bool hasDeployId = JsonExtractString(payloadJson, "deployId", deployId);
   // Trailing SL opt-in -- same deployId-keyed registry every other strategy
   // uses, so all positions trail through one implementation. Armed before
   // any early return that still reports status, exactly as
   // HandleDeployStrategyEnvelopes does.
   bool trailingStop = false;
   JsonExtractBool(payloadJson, "trailingStop", trailingStop);
   if(trailingStop && hasDeployId)
      ArmTrailingForDeploy(deployId);

   bool hasSymbol = JsonExtractString(payloadJson, "symbol", symbolName);
   bool hasRisk   = JsonExtractNumber(payloadJson, "totalRiskPercent", totalRiskPercent);
   JsonExtractNumber(payloadJson, "entryPeriod", entryPeriodField);
   JsonExtractNumber(payloadJson, "exitPeriod", exitPeriodField);
   JsonExtractNumber(payloadJson, "atrStopMultiple", atrStopMultiple);
   JsonExtractNumber(payloadJson, "breakoutBufferAtr", breakoutBufferAtr);
   JsonExtractNumber(payloadJson, "minAdx", minAdx);
   JsonExtractNumber(payloadJson, "maxUnits", maxUnitsField);

   if(!hasDeployId)
   {
      Print("BridgeEA: DEPLOY_STRATEGY_TREND missing deployId, cannot report status, discarding: ", payloadJson);
      return;
   }
   // Account Capital Protection (Phase RISK): same rejection every other
   // position-opening entry point applies.
   if(g_emergencyHalt)
   {
      Print("BridgeEA: rejecting Trend deploy ", deployId, " - EMERGENCY_HALT active (equity kill-switch tripped)");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   if(!hasSymbol || !hasRisk)
   {
      Print("BridgeEA: rejecting Trend deploy ", deployId, " - missing required field(s)");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   if(totalRiskPercent <= 0 || totalRiskPercent > 100)
   {
      Print("BridgeEA: rejecting Trend deploy ", deployId, " - invalid totalRiskPercent");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }

   int entryPeriod = (int)MathRound(entryPeriodField);
   if(entryPeriod <= 1)
      entryPeriod = InpTrendDefaultEntryPeriod;
   int exitPeriod = (int)MathRound(exitPeriodField);
   if(exitPeriod <= 1)
      exitPeriod = InpTrendDefaultExitPeriod;
   if(atrStopMultiple <= 0)
      atrStopMultiple = InpTrendDefaultAtrStopMultiple;
   if(breakoutBufferAtr < 0)
      breakoutBufferAtr = InpTrendDefaultBreakoutBufferAtr;
   if(minAdx < 0)
      minAdx = InpTrendDefaultMinAdx;

   int maxUnits = (int)MathRound(maxUnitsField);
   if(maxUnits <= 0)
      maxUnits = InpTrendDefaultMaxUnits;
   if(maxUnits > TREND_MAX_UNITS)
      maxUnits = TREND_MAX_UNITS;

   // An exit channel at least as long as the entry channel can't fire until
   // price has retraced past the breakout that opened the trade, which makes
   // the channel exit dead weight behind the hard SL. Clamp rather than
   // reject -- the deploy is still perfectly runnable.
   if(exitPeriod >= entryPeriod)
   {
      int clamped = MathMax(2, entryPeriod / 2);
      PrintFormat("BridgeEA: Trend deploy %s - exitPeriod %d >= entryPeriod %d, clamping exitPeriod to %d",
                  deployId, exitPeriod, entryPeriod, clamped);
      exitPeriod = clamped;
   }

   if(!MQLInfoInteger(MQL_TRADE_ALLOWED))
   {
      Print("BridgeEA: rejecting Trend deploy ", deployId, " - AutoTrading disabled");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   if(!SymbolSelect(symbolName, true))
   {
      Print("BridgeEA: rejecting Trend deploy ", deployId, " - unknown symbol ", symbolName);
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }

   int atrHandle = iATR(symbolName, InpTrendTimeframe, InpTrendAtrPeriod);
   if(atrHandle == INVALID_HANDLE)
   {
      Print("BridgeEA: rejecting Trend deploy ", deployId, " - ATR handle creation failed for ", symbolName);
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   // Per-deploy, on the deploy's own symbol/timeframe -- see the header's
   // note on why g_regimeAnalyzer is deliberately not used here.
   int adxHandle = iADX(symbolName, InpTrendTimeframe, InpTrendAdxPeriod);
   if(adxHandle == INVALID_HANDLE)
   {
      IndicatorRelease(atrHandle);
      Print("BridgeEA: rejecting Trend deploy ", deployId, " - ADX handle creation failed for ", symbolName);
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }

   int idx = ArraySize(g_trendDeploys);
   ArrayResize(g_trendDeploys, idx + 1);
   g_trendDeploys[idx].deployIdx          = ++g_trendSeq;
   g_trendDeploys[idx].deployId           = deployId;
   g_trendDeploys[idx].symbol             = symbolName;
   g_trendDeploys[idx].entryPeriod        = entryPeriod;
   g_trendDeploys[idx].exitPeriod         = exitPeriod;
   g_trendDeploys[idx].atrStopMultiple    = atrStopMultiple;
   g_trendDeploys[idx].breakoutBufferAtr  = breakoutBufferAtr;
   g_trendDeploys[idx].minAdx             = minAdx;
   g_trendDeploys[idx].maxUnits           = maxUnits;
   g_trendDeploys[idx].riskPercent        = totalRiskPercent;
   g_trendDeploys[idx].atrHandle          = atrHandle;
   g_trendDeploys[idx].adxHandle          = adxHandle;
   g_trendDeploys[idx].lastBarTime        = 0;
   g_trendDeploys[idx].direction          = 0;
   g_trendDeploys[idx].entryAtr           = 0;
   g_trendDeploys[idx].lastUnitEntryPrice = 0;
   g_trendDeploys[idx].unitsFilled        = 0;
   g_trendDeploys[idx].submitPending      = false;
   g_trendDeploys[idx].submitBarTime      = 0;
   g_trendDeploys[idx].cooldownLeft       = 0;
   ArrayInitialize(g_trendDeploys[idx].tickets, 0);

   PrintFormat("BridgeEA: Strategy Trend armed for %s (deploy %s) - Donchian %d/%d on %s, SL %.2f ATR, buffer %.2f ATR, ADX floor %.1f, up to %d unit(s), risk %.2f%%",
               symbolName, deployId, entryPeriod, exitPeriod, EnumToString(InpTrendTimeframe),
               atrStopMultiple, breakoutBufferAtr, minAdx, maxUnits, totalRiskPercent);
   SendTradeUpdate(deployId, 0, "ARMED", 0, 0);
}

//+------------------------------------------------------------------+
//| Per-deploy candle-close sweep -- called every OnTick from          |
//| BridgeEA.mq5, cheap when no candle has just closed (one iTime()   |
//| call per deploy).                                                  |
//+------------------------------------------------------------------+
void StrategyTrendUpdate()
{
   for(int i = 0; i < ArraySize(g_trendDeploys); i++)
   {
      string symbolName = g_trendDeploys[i].symbol;
      datetime barTime = iTime(symbolName, InpTrendTimeframe, 0);
      if(barTime == 0 || barTime == g_trendDeploys[i].lastBarTime)
         continue;
      g_trendDeploys[i].lastBarTime = barTime;

      // A submit that never produced a confirmed fill (rejected server-side,
      // say) would otherwise block this deploy forever -- one extra candle of
      // grace, then assume it never filled. Same self-clear the other
      // standing-watcher strategies use.
      if(g_trendDeploys[i].submitPending)
      {
         long staleShift = iBarShift(symbolName, InpTrendTimeframe, g_trendDeploys[i].submitBarTime, false);
         if(staleShift > 1)
            g_trendDeploys[i].submitPending = false;
      }

      // Drop tickets the broker has closed without us seeing the deal (the
      // OnTradeTransaction path is authoritative and normally gets there
      // first; this is the backstop that keeps unitsFilled honest after a
      // missed transaction, e.g. one that landed while the terminal was
      // restarting).
      SyncTrendUnits(i);

      if(g_trendDeploys[i].direction != 0 && g_trendDeploys[i].unitsFilled > 0)
      {
         // In a position: the channel exit outranks a pyramid add, so a bar
         // that both closes beyond the exit channel and clears the next add
         // threshold flattens rather than adding to a trade that is turning.
         if(CheckTrendChannelExit(i))
            continue;
         CheckTrendPyramidAdd(i);
         continue;
      }

      if(g_trendDeploys[i].cooldownLeft > 0)
      {
         g_trendDeploys[i].cooldownLeft--;
         continue;
      }

      if(g_trendDeploys[i].submitPending)
         continue; // entry already in flight

      EvaluateTrendEntry(i);
   }
}

//+------------------------------------------------------------------+
//| Donchian channel over the `period` bars ENDING JUST BEFORE the     |
//| signal bar -- shifts 2 .. period+1, deliberately excluding the     |
//| signal bar itself (see the header's off-by-one note).              |
//| Returns false when the history isn't deep enough yet.              |
//+------------------------------------------------------------------+
bool TrendDonchianChannel(const string symbolName, int period, double &highOut, double &lowOut)
{
   int hiShift = iHighest(symbolName, InpTrendTimeframe, MODE_HIGH, period, 2);
   int loShift = iLowest(symbolName, InpTrendTimeframe, MODE_LOW, period, 2);
   if(hiShift < 0 || loShift < 0)
      return false;

   highOut = iHigh(symbolName, InpTrendTimeframe, hiShift);
   lowOut  = iLow(symbolName, InpTrendTimeframe, loShift);
   return (highOut > 0 && lowOut > 0);
}

//+------------------------------------------------------------------+
//| Reads ATR/ADX as of the just-closed bar (shift 1). Both come from  |
//| the deploy's own handles on its own symbol/timeframe.              |
//+------------------------------------------------------------------+
bool TrendReadIndicators(int i, double &atrOut, double &adxOut)
{
   double atrBuf[], adxBuf[];
   ArraySetAsSeries(atrBuf, true);
   ArraySetAsSeries(adxBuf, true);
   if(CopyBuffer(g_trendDeploys[i].atrHandle, 0, 1, 1, atrBuf) <= 0)
      return false;
   // Buffer 0 of iADX is the main ADX line (+DI/-DI are buffers 1 and 2);
   // only the trend-STRENGTH reading is wanted here -- direction comes from
   // which side of the channel the close broke, not from the DI cross.
   if(CopyBuffer(g_trendDeploys[i].adxHandle, 0, 1, 1, adxBuf) <= 0)
      return false;

   atrOut = atrBuf[0];
   adxOut = adxBuf[0];
   return (atrOut > 0);
}

//+------------------------------------------------------------------+
//| Entry signal off the just-closed candle (see the header's ENTRY    |
//| RULE section).                                                     |
//+------------------------------------------------------------------+
void EvaluateTrendEntry(int i)
{
   string symbolName = g_trendDeploys[i].symbol;

   double atr, adx;
   if(!TrendReadIndicators(i, atr, adx))
      return; // indicators not warmed up yet

   // Regime gate -- the inverse of the grid's dormant-activation check.
   if(adx < g_trendDeploys[i].minAdx)
      return;

   double channelHigh, channelLow;
   if(!TrendDonchianChannel(symbolName, g_trendDeploys[i].entryPeriod, channelHigh, channelLow))
      return;

   double closePrice = iClose(symbolName, InpTrendTimeframe, 1);
   if(closePrice <= 0)
      return;

   double buffer = g_trendDeploys[i].breakoutBufferAtr * atr;
   bool breakUp   = closePrice > (channelHigh + buffer);
   bool breakDown = closePrice < (channelLow - buffer);

   // A single closed bar cannot legitimately clear both edges (channelLow <=
   // channelHigh always), so this is a guard against a corrupt history read
   // rather than a real market case -- skip rather than guess a side.
   if(breakUp == breakDown)
      return;

   OpenTrendUnit(i, breakUp ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, atr, true);
}

//+------------------------------------------------------------------+
//| Submits one unit. `isFirstUnit` distinguishes the breakout entry   |
//| (which captures entryAtr and sets direction) from a pyramid add.   |
//+------------------------------------------------------------------+
void OpenTrendUnit(int i, ENUM_ORDER_TYPE orderType, double atr, bool isFirstUnit)
{
   string symbolName = g_trendDeploys[i].symbol;
   string deployId   = g_trendDeploys[i].deployId;

   if(g_emergencyHalt)
      return; // kill-switch tripped since this deploy was armed -- stay flat

   if(g_trendDeploys[i].unitsFilled >= g_trendDeploys[i].maxUnits)
      return;

   MqlTick tick;
   if(!SymbolInfoTick(symbolName, tick))
      return;

   double entryPrice = (orderType == ORDER_TYPE_BUY) ? tick.ask : tick.bid;
   double slDistance = g_trendDeploys[i].atrStopMultiple * atr;
   if(slDistance <= 0)
      return;
   double sl = (orderType == ORDER_TYPE_BUY) ? entryPrice - slDistance : entryPrice + slDistance;

   // Risk is split evenly across the unit budget, so a pyramid that never
   // gets past its first unit risks only its share -- the alternative
   // (full risk on unit one, more on every add) would make maxUnits a
   // multiplier on total exposure rather than a cap.
   double perUnitRisk = g_trendDeploys[i].riskPercent / (double)g_trendDeploys[i].maxUnits;

   double lots = CalculateLotSize(symbolName, perUnitRisk, slDistance);
   lots = ApplyLotCap(lots); // hard position-size cap (CLAUDE.md); 0 = unlimited
   lots = NormalizeVolume(symbolName, lots);
   double minVol = SymbolInfoDouble(symbolName, SYMBOL_VOLUME_MIN);
   if(lots < minVol)
   {
      EALog(StringFormat("BridgeEA: Trend %s signal on %s (deploy %s) skipped - computed lot size below broker minimum",
                          isFirstUnit ? "entry" : "add", symbolName, deployId));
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
   // No TP, by design -- see the header. req.tp stays 0 from ZeroMemory,
   // which MT5 reads as "no take-profit".
   req.deviation    = PipsToPoints(symbolName, InpTrendSlippagePips);
   req.magic        = (ulong)MagicForTrendDeploy(g_trendDeploys[i].deployIdx);
   req.comment      = "TREND";
   req.type_filling = GetFillingMode(symbolName);
   req.type_time    = ORDER_TIME_GTC;

   // Latency telemetry is keyed by magic and every unit of a deploy shares
   // one, so back-to-back adds could in principle attribute a reading to the
   // wrong unit. Adds are at least one closed candle apart, and this feeds
   // reporting only -- never a trading decision -- so it is left keyed as
   // the other strategies key it rather than given a parallel scheme.
   RecordPendingEntrySubmit((long)req.magic, GetTickCount());

   if(!OrderSendAsync(req, res))
   {
      EALog(StringFormat("BridgeEA: Trend %s submit failed for %s (deploy %s), err=%d",
                          isFirstUnit ? "entry" : "add", symbolName, deployId, GetLastError()));
      return;
   }

   g_trendDeploys[i].submitPending = true;
   g_trendDeploys[i].submitBarTime = g_trendDeploys[i].lastBarTime;
   if(isFirstUnit)
   {
      // Frozen here and reused for every add and stop recomputation in this
      // position's life -- see the header's PYRAMIDING section.
      g_trendDeploys[i].entryAtr  = atr;
      g_trendDeploys[i].direction = (orderType == ORDER_TYPE_BUY) ? 1 : -1;
   }

   EALog(StringFormat("BridgeEA: Trend %s %s on %s (deploy %s) - entry %.5f, SL %.5f (%.2f ATR = %.5f), %.2f lots, unit %d/%d",
                       orderType == ORDER_TYPE_BUY ? "BUY" : "SELL",
                       isFirstUnit ? "breakout" : "pyramid add",
                       symbolName, deployId, entryPrice, sl,
                       g_trendDeploys[i].atrStopMultiple, slDistance, lots,
                       g_trendDeploys[i].unitsFilled + 1, g_trendDeploys[i].maxUnits));
}

//+------------------------------------------------------------------+
//| Pyramid add: one more unit once price has run a further            |
//| InpTrendPyramidSpacingAtr * entryAtr in our favour from the last   |
//| unit's entry.                                                      |
//|                                                                    |
//| Checked once per closed candle off the live tick, not intrabar as  |
//| the original Turtle rule did. One candle of delay on an add is     |
//| cheap (the add is the least valuable unit in the ladder), and it   |
//| keeps every decision in this file on the single closed-candle      |
//| cadence the rest of the module -- and the other standing-watcher   |
//| strategies -- already use.                                         |
//+------------------------------------------------------------------+
void CheckTrendPyramidAdd(int i)
{
   if(g_trendDeploys[i].maxUnits <= 1)
      return;
   if(g_trendDeploys[i].unitsFilled >= g_trendDeploys[i].maxUnits)
      return;
   if(g_trendDeploys[i].submitPending)
      return;
   if(g_trendDeploys[i].entryAtr <= 0 || g_trendDeploys[i].lastUnitEntryPrice <= 0)
      return;

   MqlTick tick;
   if(!SymbolInfoTick(g_trendDeploys[i].symbol, tick))
      return;

   double spacing = InpTrendPyramidSpacingAtr * g_trendDeploys[i].entryAtr;
   if(spacing <= 0)
      return;

   bool isLong = (g_trendDeploys[i].direction > 0);
   double current = isLong ? tick.ask : tick.bid;
   double advanced = isLong ? (current - g_trendDeploys[i].lastUnitEntryPrice)
                            : (g_trendDeploys[i].lastUnitEntryPrice - current);
   if(advanced < spacing)
      return;

   OpenTrendUnit(i, isLong ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, g_trendDeploys[i].entryAtr, false);
}

//+------------------------------------------------------------------+
//| Moves every open unit's stop to atrStopMultiple * entryAtr behind  |
//| `anchorPrice` (the newest entry). Only ever tightens -- an already |
//| tighter stop is left alone, so this can never widen risk.          |
//+------------------------------------------------------------------+
void MoveTrendStopsTo(int i, double anchorPrice)
{
   if(g_trendDeploys[i].entryAtr <= 0)
      return;

   bool isLong = (g_trendDeploys[i].direction > 0);
   double slDistance = g_trendDeploys[i].atrStopMultiple * g_trendDeploys[i].entryAtr;
   double target = isLong ? (anchorPrice - slDistance) : (anchorPrice + slDistance);
   target = NormalizePrice(g_trendDeploys[i].symbol, target);

   for(int u = 0; u < TREND_MAX_UNITS; u++)
   {
      ulong ticket = g_trendDeploys[i].tickets[u];
      if(ticket == 0 || !PositionSelectByTicket(ticket))
         continue;

      double curSL = PositionGetDouble(POSITION_SL);
      // A zero SL should be impossible (every unit is submitted with one),
      // but treat it as "infinitely loose" rather than skipping, so a unit
      // that somehow lost its stop gets one here.
      bool tighter = (curSL == 0) || (isLong ? (target > curSL) : (target < curSL));
      if(!tighter)
         continue;

      ModifyStopLossAsync(ticket, target);
   }

   EALog(StringFormat("BridgeEA: Trend pyramid on %s (deploy %s) - all %d unit stop(s) moved to %.5f (%.2f ATR behind %.5f)",
                       g_trendDeploys[i].symbol, g_trendDeploys[i].deployId,
                       g_trendDeploys[i].unitsFilled, target,
                       g_trendDeploys[i].atrStopMultiple, anchorPrice));
}

//+------------------------------------------------------------------+
//| Opposite-channel exit: closes every unit at market once the        |
//| just-closed bar closes beyond the exitPeriod Donchian edge on the  |
//| side opposite the trade.                                           |
//|                                                                    |
//| Returns whether the EXIT SIGNAL fired, not whether the closes      |
//| succeeded. The caller uses the return to skip the pyramid add for  |
//| this candle, and a signal that fired but whose closes were all     |
//| rejected is precisely the case where adding another unit -- more   |
//| risk on a position the strategy has already decided to leave -- is |
//| the worst available outcome. The next candle retries the close.    |
//+------------------------------------------------------------------+
bool CheckTrendChannelExit(int i)
{
   double channelHigh, channelLow;
   if(!TrendDonchianChannel(g_trendDeploys[i].symbol, g_trendDeploys[i].exitPeriod, channelHigh, channelLow))
      return false;

   double closePrice = iClose(g_trendDeploys[i].symbol, InpTrendTimeframe, 1);
   if(closePrice <= 0)
      return false;

   bool isLong = (g_trendDeploys[i].direction > 0);
   // No ATR buffer on the exit side, deliberately: the buffer exists to
   // avoid paying for false ENTRIES, whereas a late exit is paid for out of
   // open profit. Getting out fractionally early is the cheaper error.
   bool exitNow = isLong ? (closePrice < channelLow) : (closePrice > channelHigh);
   if(!exitNow)
      return false;

   int closed = 0;
   for(int u = 0; u < TREND_MAX_UNITS; u++)
   {
      ulong ticket = g_trendDeploys[i].tickets[u];
      if(ticket == 0 || !PositionSelectByTicket(ticket))
         continue;
      if(ClosePositionAsync(ticket))
         closed++;
   }

   EALog(StringFormat("BridgeEA: Trend channel exit on %s (deploy %s) - close %.5f broke the %d-bar %s at %.5f, closing %d unit(s)",
                       g_trendDeploys[i].symbol, g_trendDeploys[i].deployId, closePrice,
                       g_trendDeploys[i].exitPeriod, isLong ? "low" : "high",
                       isLong ? channelLow : channelHigh, closed));
   return true;
}

//+------------------------------------------------------------------+
//| Backstop reconciliation: forgets tickets that are no longer open.  |
//| OnTradeTransaction is the authoritative path and normally clears   |
//| them first; this keeps unitsFilled honest if a deal was missed.    |
//+------------------------------------------------------------------+
void SyncTrendUnits(int i)
{
   int alive = 0;
   for(int u = 0; u < TREND_MAX_UNITS; u++)
   {
      ulong ticket = g_trendDeploys[i].tickets[u];
      if(ticket == 0)
         continue;
      if(PositionSelectByTicket(ticket))
         alive++;
      else
         g_trendDeploys[i].tickets[u] = 0;
   }

   g_trendDeploys[i].unitsFilled = alive;
   if(alive == 0 && g_trendDeploys[i].direction != 0 && !g_trendDeploys[i].submitPending)
      TrendGoFlat(i);
}

//+------------------------------------------------------------------+
//| Resets position state and starts the post-trade cooldown.          |
//+------------------------------------------------------------------+
void TrendGoFlat(int i)
{
   g_trendDeploys[i].direction          = 0;
   g_trendDeploys[i].entryAtr           = 0;
   g_trendDeploys[i].lastUnitEntryPrice = 0;
   g_trendDeploys[i].unitsFilled        = 0;
   g_trendDeploys[i].cooldownLeft       = InpTrendCooldownCandles;
   ArrayInitialize(g_trendDeploys[i].tickets, 0);

   EALog(StringFormat("BridgeEA: Trend deploy %s flat on %s - %d candle cooldown before the next signal",
                       g_trendDeploys[i].deployId, g_trendDeploys[i].symbol, InpTrendCooldownCandles));
}

//+------------------------------------------------------------------+
//| Magic numbering / bookkeeping                                     |
//+------------------------------------------------------------------+
long MagicForTrendDeploy(int deployIdx)
{
   return InpMagicBase + InpTrendMagicOffset + deployIdx;
}

// Bounded above by InpProfitCycleMagicOffset -- this band sits between
// Envelopes and Profit Cycle, and only the rescue band (the highest) is
// open-ended. See the header's band table.
bool IsTrendMagic(long magic)
{
   long rel = magic - InpMagicBase;
   return IsOurMagic(magic) && rel >= InpTrendMagicOffset && rel < InpProfitCycleMagicOffset;
}

int ParseTrendDeployIdx(long magic)
{
   return (int)(magic - InpMagicBase - InpTrendMagicOffset);
}

int FindTrendDeployByIdx(int deployIdx)
{
   for(int i = 0; i < ArraySize(g_trendDeploys); i++)
      if(g_trendDeploys[i].deployIdx == deployIdx)
         return i;
   return -1;
}

//+------------------------------------------------------------------+
//| Deal-level TRADE_UPDATE reporting, called from BridgeEA.mq5's     |
//| OnTradeTransaction once it detects a Trend magic.                  |
//+------------------------------------------------------------------+
void HandleTrendDealTransaction(long magic, ulong dealTicket)
{
   int deployIdx = ParseTrendDeployIdx(magic);
   int i = FindTrendDeployByIdx(deployIdx);
   string deployId = (i >= 0) ? g_trendDeploys[i].deployId : "";

   ulong  positionId    = (ulong)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);
   long   entry         = HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
   double price         = HistoryDealGetDouble(dealTicket, DEAL_PRICE);
   double volume        = HistoryDealGetDouble(dealTicket, DEAL_VOLUME);
   double dealProfit    = HistoryDealGetDouble(dealTicket, DEAL_PROFIT);
   double dealCommission = HistoryDealGetDouble(dealTicket, DEAL_COMMISSION);
   double dealSwap      = HistoryDealGetDouble(dealTicket, DEAL_SWAP);

   if(entry == DEAL_ENTRY_IN)
   {
      if(i >= 0)
      {
         g_trendDeploys[i].submitPending = false;

         int slot = -1;
         for(int u = 0; u < TREND_MAX_UNITS; u++)
            if(g_trendDeploys[i].tickets[u] == 0)
            {
               slot = u;
               break;
            }
         if(slot >= 0)
         {
            g_trendDeploys[i].tickets[slot]      = positionId;
            g_trendDeploys[i].unitsFilled++;
            g_trendDeploys[i].lastUnitEntryPrice = price;

            // Every add re-anchors the whole ladder's stops to the newest
            // entry, which is what keeps aggregate risk near one unit's
            // worth rather than maxUnits' worth (see the header).
            if(g_trendDeploys[i].unitsFilled > 1)
               MoveTrendStopsTo(i, price);
         }
         else
         {
            // Array full: the unit is open but untracked, so it would never
            // be re-stopped or channel-exited. Close it rather than leave an
            // orphan running with no exit logic behind it.
            EALog(StringFormat("BridgeEA: Trend deploy %s - unit slots full, closing untracked fill #%d",
                                deployId, positionId));
            ClosePositionAsync(positionId);
         }
      }
      long latency = TakePendingEntryLatency(magic, GetTickCount());
      SendTradeUpdate(deployId, (long)positionId, "FILLED", price, volume, "TREND", dealProfit, dealCommission, dealSwap, latency);
   }
   else if(entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY)
   {
      bool stillOpen = PositionSelectByTicket(positionId);
      long latency = TakePendingCloseLatency((long)positionId, GetTickCount());
      SendTradeUpdate(deployId, (long)positionId, stillOpen ? "PARTIAL" : "CLOSED", price, volume, "TREND", dealProfit, dealCommission, dealSwap, latency);

      if(!stillOpen && i >= 0)
      {
         for(int u = 0; u < TREND_MAX_UNITS; u++)
            if(g_trendDeploys[i].tickets[u] == positionId)
            {
               g_trendDeploys[i].tickets[u] = 0;
               if(g_trendDeploys[i].unitsFilled > 0)
                  g_trendDeploys[i].unitsFilled--;
               break;
            }

         if(g_trendDeploys[i].unitsFilled == 0 && !g_trendDeploys[i].submitPending)
            TrendGoFlat(i);
      }
   }
}

#endif // STRATEGY_TREND_MQH
