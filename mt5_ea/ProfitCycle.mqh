//+------------------------------------------------------------------+
//|                                                  ProfitCycle.mqh  |
//|  Profit Cycling / Loss Amortization ("Scalp & Shave")             |
//+------------------------------------------------------------------+
//
// WHAT THIS IS FOR
//
// A trader holding a loser has had exactly two EA-assisted options, and
// both have the same shape: freeze the loss, or take it. RescueHedge.mqh
// opens an opposite leg and stops the bleeding -- its own arm dialog says
// the quiet part out loud, "a hedge does not reduce a loss, it FREEZES
// it". REDUCE_POSITION closes part of the loser, realizing that slice out
// of the trader's own equity. Neither makes the loss SMALLER.
//
// This is the third option. Run a mean-reversion scalp ladder alongside
// the loser, and every time a scalp banks cash, spend most of it buying
// back a slice of the losing position.
//
// THE ARITHMETIC, STATED ONCE
//
//   V_shave = V_losing * (cashForShave / floatingLossCash)
//
// Closing V_shave REALIZES that fraction of the floating loss. Worked
// example, because this is non-obvious and a later reader will otherwise
// "fix" it in the wrong direction:
//
//   1.00 lot floating -$100. A scalp banks +$10, of which 80% ($8) is
//   available. V_shave = 1.00 * 8/100 = 0.08 lots. Closing it realizes
//   -$8, leaving 0.92 lots floating -$92.
//
//   Account: +$10 scalp - $8 realized = +$2. Loser: 8% smaller.
//
// That is the whole engine. The slice of loss is paid for by the scalp
// rather than by the account, and the withheld 20% accumulates as a real
// equity gain.
//
// Two rules follow, and both are load-bearing:
//   - floatingLossCash MUST include swap and commission, or every shave
//     under-closes. It is re-read live per shave, never cached.
//   - floatingLossCash > 0 is checked before dividing. A position that
//     has swung into profit is not shaveable; the cash waits in the
//     buffer.
//
// THE GOVERNING INVARIANT, inherited verbatim from RescueHedge.mqh:
//
//    A live tuning change may only ever REFUSE a future action.
//    It may never CLOSE or OPEN a position.
//
// Every economic parameter is snapshotted into the slot at START. Only
// ceilings that can solely refuse (maxConcurrentScalps, adxMax) are read
// live, and refusing is all they can do.
//
// WHAT THIS IS NOT
//
// It is not free money and the UI must never imply otherwise. Shaving is
// a TRANSFER from floating loss to realized loss, funded by scalps. If
// the scalps do not earn, the trader has paid spread to convert paper
// loss into booked loss. That is why scalpPnlCumulative counts LOSING
// scalps too, why the telemetry leads with net cash effect rather than
// shaved volume, and why maxScalpLossMoney exists at all.
//
// Magic band: InpMagicBase + InpProfitCycleMagicOffset + slotIdx, one
// magic per CYCLE SLOT (a slot's scalps are told apart by ticket). The
// band sits between the retired Envelopes/Trend band and Rescue -- see
// MagicBands.mqh's band table, which is the canonical listing.
//
// Relies on helpers defined in BridgeEA.mq5 / BasketManager.mqh:
// IsOurMagic, IsHedgingAccount, AccountMarginModeName, NormalizeVolume,
// NormalizePrice, PipsToPoints, GetFillingMode, LogDebug/LogInfo/LogWarn/LogError, JsonEscape,
// JsonExtract*, EpochMillis, SendLine, BuildEnvelope, GetPositionCommission,
// ReducePositionByVolume, RecordPendingEntrySubmit, InpMagicBase,
// InpSlippagePips, g_emergencyHalt. MQL5 resolves these across the single
// compilation unit regardless of include order.
//
#ifndef PROFIT_CYCLE_MQH
#define PROFIT_CYCLE_MQH

input group "=== Profit Cycle (Scalp & Shave) ==="
input int    InpProfitCycleMagicOffset    = 1500000; // offset added to InpMagicBase; must stay above MTX_RETIRED_ENVELOPES_MAGIC_OFFSET + 100000 and below InpRescueMagicOffset (see MagicBands.mqh's band table)
input double InpProfitCycleReinvestRatio  = 0.80;    // fraction of each scalp's realized profit spent shaving the loser; the rest is kept as equity buffer
input double InpProfitCycleAdxMax         = 25.0;    // block NEW scalp entries when ADX(M5,14) is above this -- range-scalping cannot work in a trend
input double InpProfitCycleAtrGridMult    = 1.5;     // scalp ladder spacing as a multiple of ATR(M5,14)
input double InpProfitCycleScalpVolume    = 0.01;    // lots per scalp leg; deliberately small, this runs unattended
input double InpProfitCycleMaxScalpLoss   = 50.0;    // stop the cycle once cumulative scalp P&L falls below -this (0 = DISABLED, and then you are the only stop)
input int    InpProfitCycleMaxConcurrent  = 2;       // scalp legs open at once per cycle
input int    InpProfitCycleMaxCycles      = 20;      // how many cycles may run at once
input int    InpProfitCycleTpAtrMult      = 1;       // scalp take-profit as a multiple of the grid step (which is itself ATR * InpProfitCycleAtrGridMult)

//+------------------------------------------------------------------+
//| Runtime bounds. Every one a `const`, deliberately NOT an input --  |
//| identical reasoning to RescueHedge.mqh's own bounds block: a limit |
//| the wire can widen is not a limit. START clamps against these      |
//| regardless of what the schema allowed, because a schema is advice  |
//| to a well-behaved client, not a safety boundary.                   |
//+------------------------------------------------------------------+
const double kPcMinReinvestRatio   = 0.10;
const double kPcMaxReinvestRatio   = 0.95;   // never 1.0: some buffer must survive, or a losing streak has nothing behind it
const double kPcMinAdxMax          = 10.0;
const double kPcMaxAdxMax          = 40.0;   // above 40 the "only trade ranges" filter stops filtering anything
const double kPcMinAtrGridMult     = 0.5;
const double kPcMaxAtrGridMult     = 10.0;
const double kPcMinScalpVolume     = 0.01;
const double kPcMaxScalpVolume     = 5.0;
const double kPcMinScalpLossMoney  = 0.0;    // 0 = abort disabled
const double kPcMaxScalpLossMoney  = 1000000.0;
const int    kPcMinConcurrentScalps = 1;
const int    kPcMaxConcurrentScalps = 10;
const int    kPcMinCycles          = 1;
const int    kPcMaxCycles          = 50;
const int    kPcMinTpAtrMult       = 1;
const int    kPcMaxTpAtrMult       = 10;

// The values actually read. Seeded from the inputs by ProfitCycleInitConfig.
double g_pcReinvestRatio    = 0.80;
double g_pcAdxMax           = 25.0;
double g_pcAtrGridMult      = 1.5;
double g_pcScalpVolume      = 0.01;
double g_pcMaxScalpLoss     = 50.0;
int    g_pcMaxConcurrent    = 2;
int    g_pcMaxCycles        = 20;
int    g_pcTpAtrMult        = 1;

double PcClampD(double value, double lo, double hi)
{
   if(value < lo) return lo;
   if(value > hi) return hi;
   return value;
}

int PcClampI(int value, int lo, int hi)
{
   if(value < lo) return lo;
   if(value > hi) return hi;
   return value;
}

//+------------------------------------------------------------------+
//| Seeds every runtime global from its input, clamping into the hard  |
//| bounds and saying so loudly when the clamp bites. Same shape and   |
//| same reasoning as RescueInitConfig: silently enforcing a different |
//| number than the one in the Inputs dialog is exactly the kind of    |
//| mismatch that costs money.                                         |
//+------------------------------------------------------------------+
void ProfitCycleInitConfig()
{
   g_pcReinvestRatio = PcClampD(InpProfitCycleReinvestRatio, kPcMinReinvestRatio, kPcMaxReinvestRatio);
   g_pcAdxMax        = PcClampD(InpProfitCycleAdxMax, kPcMinAdxMax, kPcMaxAdxMax);
   g_pcAtrGridMult   = PcClampD(InpProfitCycleAtrGridMult, kPcMinAtrGridMult, kPcMaxAtrGridMult);
   g_pcScalpVolume   = PcClampD(InpProfitCycleScalpVolume, kPcMinScalpVolume, kPcMaxScalpVolume);
   g_pcMaxScalpLoss  = PcClampD(InpProfitCycleMaxScalpLoss, kPcMinScalpLossMoney, kPcMaxScalpLossMoney);
   g_pcMaxConcurrent = PcClampI(InpProfitCycleMaxConcurrent, kPcMinConcurrentScalps, kPcMaxConcurrentScalps);
   g_pcMaxCycles     = PcClampI(InpProfitCycleMaxCycles, kPcMinCycles, kPcMaxCycles);
   g_pcTpAtrMult     = PcClampI(InpProfitCycleTpAtrMult, kPcMinTpAtrMult, kPcMaxTpAtrMult);

   if(g_pcReinvestRatio != InpProfitCycleReinvestRatio)
      LogWarn(StringFormat("BridgeEA: InpProfitCycleReinvestRatio %.4f is outside [%.2f, %.2f]; enforcing %.4f.",
                  InpProfitCycleReinvestRatio, kPcMinReinvestRatio, kPcMaxReinvestRatio, g_pcReinvestRatio));
   if(g_pcAdxMax != InpProfitCycleAdxMax)
      LogWarn(StringFormat("BridgeEA: InpProfitCycleAdxMax %.2f is outside [%.2f, %.2f]; enforcing %.2f.",
                  InpProfitCycleAdxMax, kPcMinAdxMax, kPcMaxAdxMax, g_pcAdxMax));
   if(g_pcAtrGridMult != InpProfitCycleAtrGridMult)
      LogWarn(StringFormat("BridgeEA: InpProfitCycleAtrGridMult %.2f is outside [%.2f, %.2f]; enforcing %.2f.",
                  InpProfitCycleAtrGridMult, kPcMinAtrGridMult, kPcMaxAtrGridMult, g_pcAtrGridMult));
   if(g_pcScalpVolume != InpProfitCycleScalpVolume)
      LogWarn(StringFormat("BridgeEA: InpProfitCycleScalpVolume %.2f is outside [%.2f, %.2f]; enforcing %.2f.",
                  InpProfitCycleScalpVolume, kPcMinScalpVolume, kPcMaxScalpVolume, g_pcScalpVolume));
   if(g_pcMaxScalpLoss != InpProfitCycleMaxScalpLoss)
      LogWarn(StringFormat("BridgeEA: InpProfitCycleMaxScalpLoss %.2f is outside [%.2f, %.2f]; enforcing %.2f.",
                  InpProfitCycleMaxScalpLoss, kPcMinScalpLossMoney, kPcMaxScalpLossMoney, g_pcMaxScalpLoss));
   if(g_pcMaxConcurrent != InpProfitCycleMaxConcurrent)
      LogWarn(StringFormat("BridgeEA: InpProfitCycleMaxConcurrent %d is outside [%d, %d]; enforcing %d.",
                  InpProfitCycleMaxConcurrent, kPcMinConcurrentScalps, kPcMaxConcurrentScalps, g_pcMaxConcurrent));
   if(g_pcMaxCycles != InpProfitCycleMaxCycles)
      LogWarn(StringFormat("BridgeEA: InpProfitCycleMaxCycles %d is outside [%d, %d]; enforcing %d.",
                  InpProfitCycleMaxCycles, kPcMinCycles, kPcMaxCycles, g_pcMaxCycles));
   if(g_pcTpAtrMult != InpProfitCycleTpAtrMult)
      LogWarn(StringFormat("BridgeEA: InpProfitCycleTpAtrMult %d is outside [%d, %d]; enforcing %d.",
                  InpProfitCycleTpAtrMult, kPcMinTpAtrMult, kPcMaxTpAtrMult, g_pcTpAtrMult));
}

//+------------------------------------------------------------------+
//| State                                                             |
//+------------------------------------------------------------------+
enum ENUM_PROFIT_CYCLE_STATE
{
   PC_IDLE      = 0, // slot free
   PC_RUNNING   = 1, // scalping and shaving
   PC_STOPPING  = 2, // winding down; open scalps being closed
   PC_DONE      = 3, // terminal: the target position is fully gone
   PC_ABORTED   = 4  // terminal: gave up
};

#define PC_END_NONE            0
#define PC_END_TARGET_CLEARED  1
#define PC_END_TARGET_VANISHED 2
#define PC_END_SCALP_LOSS      3
#define PC_END_USER            4
#define PC_END_KILL_SWITCH     5

struct ProfitCycleSlot
{
   bool     active;
   int      slotIdx;              // encodes the magic
   string   cycleId;              // wire id
   ulong    targetTicket;         // the losing position being shaved
   string   symbol;
   bool     targetIsBuy;
   double   targetVolumeAtStart;  // denominator for "shaved X of Y"

   // POST-ratio cash awaiting a shave big enough to clear the lot step.
   //
   // Holding it post-ratio is what stops the 20% reserve being taken
   // twice off the same money: buffering pre-ratio cash and multiplying
   // again next round decays it ($8 buffered + a $10 scalp gives
   // (10+8)*0.8 = 14.40, where the honest figure is 8 + 10*0.8 = 16.00).
   double   creditBufferCash;

   double   totalShavedVolume;
   double   totalLossRealized;    // cash actually converted into closed loss
   double   scalpPnlCumulative;   // wins AND losses, commission and swap included
   double   equityBufferBanked;   // the withheld remainder, cumulative

   int      scalpsOpened;
   int      scalpsWon;
   int      scalpsLost;

   // Snapshotted at START -- see the governing invariant in the header.
   double   reinvestmentRatio;
   double   atrGridMult;
   double   maxScalpLossMoney;
   double   scalpVolume;
   int      tpAtrMult;

   ENUM_PROFIT_CYCLE_STATE state;
   datetime startedAt;
   int      endReason;

   // Why ProfitCycleEvaluate silently skipped opening a scalp this tick --
   // ADX blocking, the kill-switch, M5 history/ATR not loaded yet, or the
   // broker minimum. Recomputed (cleared, then possibly re-set) every
   // evaluation, so it always reflects THIS tick rather than a stale one.
   // "" means nothing is blocking entry.
   string   stallReason;
};
ProfitCycleSlot g_profitCycles[];

//+------------------------------------------------------------------+
//| Magic band                                                        |
//+------------------------------------------------------------------+
long MagicForProfitCycle(int slotIdx)
{
   return InpMagicBase + InpProfitCycleMagicOffset + slotIdx;
}

bool IsProfitCycleMagic(long magic)
{
   long rel = magic - InpMagicBase;
   return IsOurMagic(magic) && rel >= InpProfitCycleMagicOffset && rel < InpRescueMagicOffset;
}

int ParseProfitCycleSlotIdx(long magic)
{
   return (int)(magic - InpMagicBase - InpProfitCycleMagicOffset);
}

//+------------------------------------------------------------------+
//| Registry lookups                                                  |
//+------------------------------------------------------------------+
int FindProfitCycleByTargetTicket(ulong ticket)
{
   for(int i = 0; i < ArraySize(g_profitCycles); i++)
      if(g_profitCycles[i].active && g_profitCycles[i].targetTicket == ticket)
         return i;
   return -1;
}

int FindProfitCycleBySlotIdx(int slotIdx)
{
   for(int i = 0; i < ArraySize(g_profitCycles); i++)
      if(g_profitCycles[i].active && g_profitCycles[i].slotIdx == slotIdx)
         return i;
   return -1;
}

int CountActiveProfitCycles()
{
   int n = 0;
   for(int i = 0; i < ArraySize(g_profitCycles); i++)
      if(g_profitCycles[i].active)
         n++;
   return n;
}

// Whether this ticket is a Profit Cycle target. RESCUE_HEDGE consults this
// so the two features can never both drive one position.
bool IsProfitCycleTargetTicket(ulong ticket)
{
   return FindProfitCycleByTargetTicket(ticket) >= 0;
}

int AllocateProfitCycleSlot()
{
   if(CountActiveProfitCycles() >= g_pcMaxCycles)
      return -1;
   for(int idx = 0; idx < g_pcMaxCycles; idx++)
      if(FindProfitCycleBySlotIdx(idx) < 0)
         return idx;
   return -1;
}

int AppendProfitCycleSlot()
{
   for(int i = 0; i < ArraySize(g_profitCycles); i++)
      if(!g_profitCycles[i].active)
         return i;
   int n = ArraySize(g_profitCycles);
   ArrayResize(g_profitCycles, n + 1);
   return n;
}

//+------------------------------------------------------------------+
//| Per-symbol M5 indicator handles.                                   |
//|                                                                    |
//| MarketRegimeAnalyzer cannot be reused for this: it is a single      |
//| instance bound to the EA's ATTACHED CHART symbol on PERIOD_CURRENT, |
//| while a cycle targets whatever symbol the loser happens to be on.   |
//| Handles are cached per symbol and released when the last cycle on   |
//| that symbol ends, or a long session of start/stop leaks them.       |
//+------------------------------------------------------------------+
string g_pcIndicatorSymbols[];
int    g_pcAdxHandles[];
int    g_pcAtrHandles[];

int FindPcIndicatorSlot(string symbol)
{
   for(int i = 0; i < ArraySize(g_pcIndicatorSymbols); i++)
      if(g_pcIndicatorSymbols[i] == symbol)
         return i;
   return -1;
}

// Returns false when either handle could not be created -- the caller
// treats that as "no reading", which refuses new entries rather than
// guessing at the regime.
bool PcGetIndicatorHandles(string symbol, int &adxHandle, int &atrHandle)
{
   int i = FindPcIndicatorSlot(symbol);
   if(i < 0)
   {
      i = ArraySize(g_pcIndicatorSymbols);
      ArrayResize(g_pcIndicatorSymbols, i + 1);
      ArrayResize(g_pcAdxHandles, i + 1);
      ArrayResize(g_pcAtrHandles, i + 1);
      g_pcIndicatorSymbols[i] = symbol;
      g_pcAdxHandles[i] = iADX(symbol, PERIOD_M5, 14);
      g_pcAtrHandles[i] = iATR(symbol, PERIOD_M5, 14);
      if(g_pcAdxHandles[i] == INVALID_HANDLE || g_pcAtrHandles[i] == INVALID_HANDLE)
         LogError(StringFormat("BridgeEA: Profit Cycle - indicator handle creation failed for %s, err=%d",
                     symbol, GetLastError()));
   }
   adxHandle = g_pcAdxHandles[i];
   atrHandle = g_pcAtrHandles[i];
   return (adxHandle != INVALID_HANDLE && atrHandle != INVALID_HANDLE);
}

// Releases the handles for `symbol` unless another active cycle still
// needs them.
void PcReleaseIndicatorHandles(string symbol)
{
   for(int c = 0; c < ArraySize(g_profitCycles); c++)
      if(g_profitCycles[c].active && g_profitCycles[c].symbol == symbol)
         return;

   int i = FindPcIndicatorSlot(symbol);
   if(i < 0)
      return;
   if(g_pcAdxHandles[i] != INVALID_HANDLE) IndicatorRelease(g_pcAdxHandles[i]);
   if(g_pcAtrHandles[i] != INVALID_HANDLE) IndicatorRelease(g_pcAtrHandles[i]);

   int last = ArraySize(g_pcIndicatorSymbols) - 1;
   g_pcIndicatorSymbols[i] = g_pcIndicatorSymbols[last];
   g_pcAdxHandles[i]       = g_pcAdxHandles[last];
   g_pcAtrHandles[i]       = g_pcAtrHandles[last];
   ArrayResize(g_pcIndicatorSymbols, last);
   ArrayResize(g_pcAdxHandles, last);
   ArrayResize(g_pcAtrHandles, last);
}

// Current ADX(M5,14). Returns false when no reading is available, which
// callers treat as "do not enter" rather than "enter anyway".
bool PcReadAdx(string symbol, double &adx)
{
   int adxHandle, atrHandle;
   if(!PcGetIndicatorHandles(symbol, adxHandle, atrHandle))
      return false;
   double buf[];
   ArraySetAsSeries(buf, true);
   if(CopyBuffer(adxHandle, 0, 0, 1, buf) <= 0)
      return false;
   adx = buf[0];
   return true;
}

bool PcReadAtr(string symbol, double &atr)
{
   int adxHandle, atrHandle;
   if(!PcGetIndicatorHandles(symbol, adxHandle, atrHandle))
      return false;
   double buf[];
   ArraySetAsSeries(buf, true);
   if(CopyBuffer(atrHandle, 0, 0, 1, buf) <= 0 || buf[0] <= 0)
      return false;
   atr = buf[0];
   return true;
}

//+------------------------------------------------------------------+
//| Live measurement. Reads the TERMINAL, never a cached struct field: |
//| the guardrails are only as trustworthy as the numbers they compare,|
//| and OnTradeTransaction can be dropped under load.                  |
//+------------------------------------------------------------------+

// The target's floating loss as a POSITIVE cash figure, costs included.
// Returns 0 when the position is gone or is not actually losing -- both
// of which mean "nothing to shave right now", handled by the caller.
double PcTargetFloatingLoss(ulong ticket)
{
   if(!PositionSelectByTicket(ticket))
      return 0;
   double net = PositionGetDouble(POSITION_PROFIT)
              + PositionGetDouble(POSITION_SWAP)
              + GetPositionCommission(ticket);
   return (net < 0) ? -net : 0;
}

double PcTargetVolume(ulong ticket)
{
   if(!PositionSelectByTicket(ticket))
      return 0;
   return PositionGetDouble(POSITION_VOLUME);
}

// How many scalp legs this cycle currently has open.
int PcCountOpenScalps(int ci)
{
   long magic = MagicForProfitCycle(g_profitCycles[ci].slotIdx);
   int n = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket))
         continue;
      if((long)PositionGetInteger(POSITION_MAGIC) == magic)
         n++;
   }
   return n;
}

//+------------------------------------------------------------------+
//| Guards. Each returns false with a reason, mirroring the shape      |
//| RescueHedge.mqh's guardrails already use.                          |
//+------------------------------------------------------------------+

bool PcCheckTradingAllowed(string &reason)
{
   if(g_emergencyHalt)
   {
      reason = "the equity kill-switch has halted trading";
      return false;
   }
   // Both halves, matching RescueCheckTradingAllowed and OnInit: the EA's
   // own AutoTrading permission and the terminal's are separate switches
   // and either one being off means no order can leave.
   if(!MQLInfoInteger(MQL_TRADE_ALLOWED) || !TerminalInfoInteger(TERMINAL_TRADE_ALLOWED))
   {
      reason = "algo trading is disabled in the terminal";
      return false;
   }
   return true;
}

// Same gate the rescue uses, for the same reason: on a netting account an
// opposite-side scalp CLOSES part of the loser instead of opening a
// separate position, so the whole mechanism silently becomes something
// else.
bool PcCheckAccountMode(string &reason)
{
   if(IsHedgingAccount())
      return true;
   reason = StringFormat("account margin mode is %s, not HEDGING - scalp legs would net against the position being shaved rather than trading separately",
                         AccountMarginModeName());
   return false;
}

// Range-scalping in a trend loses on every leg. ADX is the entire defence,
// which is why its ceiling is a const rather than an input.
//
// This only ever REFUSES A NEW ENTRY. An already-open scalp keeps its stop
// and runs to completion: closing it on a regime flip would be the engine
// closing a position because a reading moved, which the governing
// invariant forbids.
bool PcCheckRegime(int ci, string &reason)
{
   double adx;
   if(!PcReadAdx(g_profitCycles[ci].symbol, adx))
   {
      reason = "no ADX reading yet for " + g_profitCycles[ci].symbol;
      return false;
   }
   if(adx > g_pcAdxMax)
   {
      reason = StringFormat("ADX(M5,14) is %.1f, above the %.1f ceiling - this is a trend, not a range", adx, g_pcAdxMax);
      return false;
   }
   return true;
}

// The backstop that keeps this from looking free. Cumulative scalp P&L
// counts losing scalps, so a cycle that is bleeding stops rather than
// continuing to report shaved volume it did not really earn.
bool PcCheckScalpLossBudget(int ci, string &reason)
{
   double limit = g_profitCycles[ci].maxScalpLossMoney;
   if(limit <= 0)
      return true; // explicitly disabled: the trader is the only stop
   if(g_profitCycles[ci].scalpPnlCumulative <= -limit)
   {
      reason = StringFormat("cumulative scalp P&L %.2f has reached the %.2f loss limit",
                            g_profitCycles[ci].scalpPnlCumulative, limit);
      return false;
   }
   return true;
}

//+------------------------------------------------------------------+
//| THE SHAVE                                                          |
//|                                                                    |
//| Converts a scalp's realized profit into a partial close of the      |
//| target. See this file's header for the arithmetic and its worked    |
//| example; what follows is that, plus the two rounding rules the      |
//| broker imposes.                                                     |
//+------------------------------------------------------------------+
void ProfitCycleShave(int ci, double realizedScalpProfit)
{
   string symbol = g_profitCycles[ci].symbol;
   ulong  ticket = g_profitCycles[ci].targetTicket;

   // Withhold the reserve ONCE, here, as the cash arrives. The buffer
   // below is post-ratio from this point on.
   double reserved = realizedScalpProfit * (1.0 - g_profitCycles[ci].reinvestmentRatio);
   g_profitCycles[ci].equityBufferBanked += reserved;

   double cashForShave = g_profitCycles[ci].creditBufferCash
                       + realizedScalpProfit * g_profitCycles[ci].reinvestmentRatio;

   if(!PositionSelectByTicket(ticket))
   {
      // The trader closed it by hand, or a previous shave finished it.
      ProfitCycleFinish(ci, PC_DONE, PC_END_TARGET_VANISHED);
      return;
   }

   double floatingLoss = PcTargetFloatingLoss(ticket);
   if(floatingLoss <= 0)
   {
      // The position has swung into profit. Nothing to amortize; hold the
      // cash rather than closing a winner the trader never asked us to.
      g_profitCycles[ci].creditBufferCash = cashForShave;
      LogDebug(StringFormat("BridgeEA: profit cycle %s - #%I64u is not losing right now; buffering %.2f",
                         g_profitCycles[ci].cycleId, ticket, cashForShave));
      return;
   }

   double targetVolume = PositionGetDouble(POSITION_VOLUME);
   double minVol       = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);

   double rawVolume        = targetVolume * cashForShave / floatingLoss;
   double normalizedVolume = NormalizeVolume(symbol, rawVolume);

   // FINAL-CLOSE RULE. A position never reaches 0.00 lots -- it closes and
   // vanishes. Without this, the last sub-minimum remainder would be
   // unshaveable forever and the cycle would run on a stub it can never
   // clear. Only when the cash actually covers that remainder's share of
   // the loss, so this never realizes more than the scalps funded.
   if(targetVolume <= minVol + 1e-8 && rawVolume >= targetVolume - 1e-8)
   {
      LogDebug(StringFormat("BridgeEA: profit cycle %s - %.2f available covers the last %.2f lots of #%I64u; closing the remainder",
                         g_profitCycles[ci].cycleId, cashForShave, targetVolume, ticket));
      if(ReducePositionByVolume(ticket, targetVolume, "PROFIT_CYCLE final shave"))
      {
         g_profitCycles[ci].totalShavedVolume += targetVolume;
         g_profitCycles[ci].totalLossRealized += floatingLoss;
         g_profitCycles[ci].creditBufferCash   = cashForShave - floatingLoss;
         if(g_profitCycles[ci].creditBufferCash < 0)
            g_profitCycles[ci].creditBufferCash = 0;
      }
      return;
   }

   // BUFFER RULE. NormalizeVolume returns 0 below SYMBOL_VOLUME_MIN, and
   // rounding UP would realize more loss than this scalp paid for. Keep
   // the cash and wait for the next win.
   if(normalizedVolume <= 0)
   {
      g_profitCycles[ci].creditBufferCash = cashForShave;
      LogDebug(StringFormat("BridgeEA: profit cycle %s - %.2f buys %.4f lots of #%I64u, under the %.2f minimum; buffering (buffer now %.2f)",
                         g_profitCycles[ci].cycleId, cashForShave, rawVolume, ticket, minVol, cashForShave));
      return;
   }

   // What this shave really converts. Always <= cashForShave, because
   // NormalizeVolume only ever rounds DOWN -- and the difference is kept
   // rather than discarded, or the rounding remainder would leak away a
   // little on every single shave.
   double lossRealized = floatingLoss * normalizedVolume / targetVolume;

   if(!ReducePositionByVolume(ticket, normalizedVolume, "PROFIT_CYCLE shave"))
   {
      // The submit failed; the cash is still ours to spend next time.
      g_profitCycles[ci].creditBufferCash = cashForShave;
      return;
   }

   g_profitCycles[ci].totalShavedVolume += normalizedVolume;
   g_profitCycles[ci].totalLossRealized += lossRealized;
   g_profitCycles[ci].creditBufferCash   = cashForShave - lossRealized;
   if(g_profitCycles[ci].creditBufferCash < 0)
      g_profitCycles[ci].creditBufferCash = 0;

   LogInfo(StringFormat("BridgeEA: profit cycle %s - scalp banked %.2f, %.0f%% of it (%.2f incl. buffer) shaves %.2f lots off #%I64u (floating loss %.2f on %.2f lots), realizing %.2f; buffer %.2f, banked %.2f",
               g_profitCycles[ci].cycleId, realizedScalpProfit,
               g_profitCycles[ci].reinvestmentRatio * 100.0, cashForShave,
               normalizedVolume, ticket, floatingLoss, targetVolume, lossRealized,
               g_profitCycles[ci].creditBufferCash, g_profitCycles[ci].equityBufferBanked));
}

//+------------------------------------------------------------------+
//| Scalp entry                                                        |
//|                                                                    |
//| A mean-reversion ladder: BUY a grid step below the current price,   |
//| SELL a step above, each with a stop a step beyond and a take-profit |
//| back at the middle. Direction-neutral by construction, which is     |
//| what keeps it from deepening the very position it is paying down.   |
//+------------------------------------------------------------------+
bool PcSubmitScalp(int ci, bool isBuy, double gridStep)
{
   string symbol = g_profitCycles[ci].symbol;
   MqlTick tick;
   if(!SymbolInfoTick(symbol, tick))
      return false;

   double entry = isBuy ? tick.ask : tick.bid;
   double volume = NormalizeVolume(symbol, g_profitCycles[ci].scalpVolume);
   if(volume <= 0)
   {
      g_profitCycles[ci].stallReason = StringFormat("scalp volume %.2f is below the broker minimum for %s",
                                                     g_profitCycles[ci].scalpVolume, symbol);
      LogDebug(StringFormat("BridgeEA: profit cycle %s - %s", g_profitCycles[ci].cycleId, g_profitCycles[ci].stallReason));
      return false;
   }

   // Every order carries a stop, no exception (CLAUDE.md, and the same
   // rule RescueSubmitHedge's G3 enforces).
   double sl = NormalizePrice(symbol, isBuy ? entry - gridStep : entry + gridStep);
   double tp = NormalizePrice(symbol, isBuy ? entry + gridStep * g_profitCycles[ci].tpAtrMult
                                            : entry - gridStep * g_profitCycles[ci].tpAtrMult);
   if(sl <= 0 || (isBuy && sl >= entry) || (!isBuy && sl <= entry))
   {
      LogWarn(StringFormat("BridgeEA: profit cycle %s - refusing a scalp whose stop lands on the wrong side of entry",
                         g_profitCycles[ci].cycleId));
      return false;
   }

   MqlTradeRequest req;
   MqlTradeResult  res;
   ZeroMemory(req);
   ZeroMemory(res);
   req.action       = TRADE_ACTION_DEAL;
   req.symbol       = symbol;
   req.volume       = volume;
   req.type         = isBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   req.price        = entry;
   req.sl           = sl;
   req.tp           = tp;
   req.deviation    = PipsToPoints(symbol, InpSlippagePips);
   req.magic        = (ulong)MagicForProfitCycle(g_profitCycles[ci].slotIdx);
   req.type_filling = GetFillingMode(symbol);
   string tag       = StringFormat("PC-%d", g_profitCycles[ci].slotIdx);
   req.comment      = StringSubstr(tag, 0, MathMin(31, StringLen(tag)));

   RecordPendingEntrySubmit((long)req.magic, GetTickCount());

   if(!OrderSendAsync(req, res))
   {
      LogError(StringFormat("BridgeEA: profit cycle %s - scalp submit FAILED, err=%d retcode=%d",
                         g_profitCycles[ci].cycleId, GetLastError(), res.retcode));
      return false;
   }

   g_profitCycles[ci].scalpsOpened++;
   return true;
}

//+------------------------------------------------------------------+
//| Lifecycle                                                          |
//+------------------------------------------------------------------+
string PcEndReasonName(int reason)
{
   switch(reason)
   {
      case PC_END_TARGET_CLEARED:  return "TARGET_CLEARED";
      case PC_END_TARGET_VANISHED: return "TARGET_VANISHED";
      case PC_END_SCALP_LOSS:      return "SCALP_LOSS_LIMIT";
      case PC_END_USER:            return "USER";
      case PC_END_KILL_SWITCH:     return "KILL_SWITCH";
      default:                     return "NONE";
   }
}

// Closes every open scalp leg this cycle owns. Used by the stop and the
// abort; the target position itself is NEVER closed here -- shaving it is
// the only thing that ever touches it.
int PcCloseAllScalps(int ci)
{
   long magic = MagicForProfitCycle(g_profitCycles[ci].slotIdx);
   int closed = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket))
         continue;
      if((long)PositionGetInteger(POSITION_MAGIC) != magic)
         continue;
      if(ReducePositionByVolume(ticket, PositionGetDouble(POSITION_VOLUME), "PROFIT_CYCLE scalp close"))
         closed++;
   }
   return closed;
}

void ProfitCycleFinish(int ci, ENUM_PROFIT_CYCLE_STATE finalState, int reason)
{
   string symbol = g_profitCycles[ci].symbol;

   int closed = PcCloseAllScalps(ci);

   LogInfo(StringFormat("BridgeEA: profit cycle %s ended (%s) - shaved %.2f of %.2f lots off #%I64u, realizing %.2f; scalps %d (%dW/%dL) netting %.2f; equity buffer %.2f; %d scalp leg(s) closed on exit",
               g_profitCycles[ci].cycleId, PcEndReasonName(reason),
               g_profitCycles[ci].totalShavedVolume, g_profitCycles[ci].targetVolumeAtStart,
               g_profitCycles[ci].targetTicket, g_profitCycles[ci].totalLossRealized,
               g_profitCycles[ci].scalpsOpened, g_profitCycles[ci].scalpsWon, g_profitCycles[ci].scalpsLost,
               g_profitCycles[ci].scalpPnlCumulative, g_profitCycles[ci].equityBufferBanked, closed));

   g_profitCycles[ci].state     = finalState;
   g_profitCycles[ci].endReason = reason;
   g_profitCycles[ci].active    = false;

   PcReleaseIndicatorHandles(symbol);
   SendProfitCycleStatus();
   SendProfitCycleEnded(ci);
}

//+------------------------------------------------------------------+
//| Per-cycle evaluation, called at tick rate                          |
//+------------------------------------------------------------------+
void ProfitCycleEvaluate(int ci)
{
   if(!g_profitCycles[ci].active || g_profitCycles[ci].state != PC_RUNNING)
      return;

   // The target going away is the happy ending, and it is detected by
   // asking the terminal rather than by trusting a deal notification that
   // can be dropped under load.
   if(!PositionSelectByTicket(g_profitCycles[ci].targetTicket))
   {
      ProfitCycleFinish(ci, PC_DONE,
                        g_profitCycles[ci].totalShavedVolume > 0 ? PC_END_TARGET_CLEARED : PC_END_TARGET_VANISHED);
      return;
   }

   string reason = "";

   if(!PcCheckScalpLossBudget(ci, reason))
   {
      LogInfo(StringFormat("BridgeEA: profit cycle %s - stopping: %s", g_profitCycles[ci].cycleId, reason));
      ProfitCycleFinish(ci, PC_ABORTED, PC_END_SCALP_LOSS);
      return;
   }

   // Recomputed fresh every tick: a gate below sets it if it blocks entry,
   // and it stays cleared if none do (including if PcSubmitScalp itself
   // succeeds). Previously these reasons were computed and thrown away --
   // the panel just read RUNNING / 0 scalps open indefinitely with no way
   // to tell "nothing to do right now" from "something is blocking this".
   g_profitCycles[ci].stallReason = "";

   if(!PcCheckTradingAllowed(reason))
   {
      // Stop OPENING, but leave open scalps alone -- they carry stops, and
      // closing them here would be the kill-switch reaching through this
      // engine to flatten positions it does not own.
      g_profitCycles[ci].stallReason = reason;
      return;
   }

   // Ceilings that can only refuse, read live per the invariant.
   if(PcCountOpenScalps(ci) >= g_pcMaxConcurrent)
   {
      g_profitCycles[ci].stallReason = StringFormat("already running the maximum of %d concurrent scalp(s)", g_pcMaxConcurrent);
      return;
   }

   if(!PcCheckRegime(ci, reason))
   {
      g_profitCycles[ci].stallReason = reason;
      return;
   }

   double atr;
   if(!PcReadAtr(g_profitCycles[ci].symbol, atr))
   {
      g_profitCycles[ci].stallReason = "no M5 history loaded yet for " + g_profitCycles[ci].symbol;
      return;
   }

   double gridStep = atr * g_profitCycles[ci].atrGridMult;
   if(gridStep <= 0)
      return;

   // Direction-neutral: whichever side the ladder has room for. Alternating
   // by open count keeps the pair balanced rather than stacking one side,
   // which is what would turn this into a directional bet.
   bool isBuy = (PcCountOpenScalps(ci) % 2) == 0;
   PcSubmitScalp(ci, isBuy, gridStep);
}

// Tick-rate pass. Same split and same reasoning as RescueHedgeFastUpdate:
// entries and the loss budget must not be noticed a timer tick late.
void ProfitCycleFastUpdate()
{
   for(int i = 0; i < ArraySize(g_profitCycles); i++)
      if(g_profitCycles[i].active)
         ProfitCycleEvaluate(i);
}

// Timer-rate pass, for anything that does not need tick resolution.
void ProfitCycleUpdate()
{
   for(int i = 0; i < ArraySize(g_profitCycles); i++)
   {
      if(!g_profitCycles[i].active)
         continue;
      // A target that vanished while no scalp was closing would otherwise
      // only be noticed on the next tick of ITS symbol, which may not be
      // the chart symbol OnTick fires for.
      if(!PositionSelectByTicket(g_profitCycles[i].targetTicket))
         ProfitCycleFinish(i, PC_DONE,
                           g_profitCycles[i].totalShavedVolume > 0 ? PC_END_TARGET_CLEARED : PC_END_TARGET_VANISHED);
   }
}

//+------------------------------------------------------------------+
//| Deal interception                                                  |
//|                                                                    |
//| Called from OnTradeTransaction for any deal carrying one of this    |
//| engine's magics. A scalp's CLOSING deal is what funds a shave.      |
//+------------------------------------------------------------------+
void HandleProfitCycleDealTransaction(long magic, ulong dealTicket)
{
   int slotIdx = ParseProfitCycleSlotIdx(magic);
   int ci = FindProfitCycleBySlotIdx(slotIdx);
   if(ci < 0)
      return;

   // Re-selected defensively, exactly as HandleRescueDealTransaction does:
   // OnTradeTransaction selected it, but any intervening call could have
   // moved the history cursor, and reading a different deal's profit would
   // fund a shave with money that was never earned.
   if(!HistoryDealSelect(dealTicket))
      return;

   long entry = HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
   if(entry != DEAL_ENTRY_OUT && entry != DEAL_ENTRY_OUT_BY)
      return; // an opening fill funds nothing

   double net = HistoryDealGetDouble(dealTicket, DEAL_PROFIT)
              + HistoryDealGetDouble(dealTicket, DEAL_COMMISSION)
              + HistoryDealGetDouble(dealTicket, DEAL_SWAP);

   // ALWAYS accumulated, win or lose. Counting only the wins is what would
   // make this engine look free while the account bled.
   g_profitCycles[ci].scalpPnlCumulative += net;

   if(net > 0)
   {
      g_profitCycles[ci].scalpsWon++;
      ProfitCycleShave(ci, net);
   }
   else
   {
      g_profitCycles[ci].scalpsLost++;
      string reason = "";
      if(!PcCheckScalpLossBudget(ci, reason))
      {
         LogInfo(StringFormat("BridgeEA: profit cycle %s - stopping: %s", g_profitCycles[ci].cycleId, reason));
         ProfitCycleFinish(ci, PC_ABORTED, PC_END_SCALP_LOSS);
         return;
      }
   }

   SendProfitCycleStatus();
}

// Called when the equity kill-switch fires, so cycles stop opening and
// report it rather than silently going quiet.
void ProfitCycleOnKillSwitch()
{
   for(int i = ArraySize(g_profitCycles) - 1; i >= 0; i--)
      if(g_profitCycles[i].active)
         ProfitCycleFinish(i, PC_ABORTED, PC_END_KILL_SWITCH);
}

//+------------------------------------------------------------------+
//| Telemetry                                                          |
//+------------------------------------------------------------------+
string PcStateName(ENUM_PROFIT_CYCLE_STATE state)
{
   switch(state)
   {
      case PC_RUNNING:  return "RUNNING";
      case PC_STOPPING: return "STOPPING";
      case PC_DONE:     return "DONE";
      case PC_ABORTED:  return "ABORTED";
      default:          return "IDLE";
   }
}

void SendProfitCycleRejected(const string cycleId, ulong ticket, const string reason)
{
   string payload = StringFormat("{\"cycleId\":\"%s\",\"ticket\":%I64u,\"reason\":\"%s\",\"timestamp\":%d}",
                                 JsonEscape(cycleId), ticket, JsonEscape(reason), EpochMillis());
   SendLine(BuildEnvelope("PROFIT_CYCLE_REJECTED", payload));
}

void SendProfitCycleStatus()
{
   string entries = "";
   int written = 0;
   for(int i = 0; i < ArraySize(g_profitCycles); i++)
   {
      if(!g_profitCycles[i].active)
         continue;
      if(written > 0)
         entries += ",";

      double remainingVolume = PcTargetVolume(g_profitCycles[i].targetTicket);

      // netCashEffect is what the trader must judge this by, and it is
      // reported rather than left for the app to derive: scalps banked
      // (wins AND losses, costs in) minus the loss those scalps converted.
      // Shaved volume alone would read as progress even while the account
      // was going backwards.
      double netCashEffect = g_profitCycles[i].scalpPnlCumulative - g_profitCycles[i].totalLossRealized;

      entries += StringFormat(
         "{\"cycleId\":\"%s\",\"targetTicket\":%I64u,\"symbol\":\"%s\",\"state\":\"%s\","
         "\"targetIsBuy\":%s,\"targetVolumeAtStart\":%s,\"targetVolumeNow\":%s,"
         "\"shavedVolume\":%s,\"lossRealized\":%s,\"scalpPnl\":%s,\"netCashEffect\":%s,"
         "\"creditBuffer\":%s,\"equityBuffer\":%s,"
         "\"scalpsOpened\":%d,\"scalpsWon\":%d,\"scalpsLost\":%d,\"openScalps\":%d,"
         "\"reinvestmentRatio\":%s,\"maxScalpLossMoney\":%s,\"stallReason\":\"%s\"}",
         JsonEscape(g_profitCycles[i].cycleId), g_profitCycles[i].targetTicket,
         JsonEscape(g_profitCycles[i].symbol), PcStateName(g_profitCycles[i].state),
         g_profitCycles[i].targetIsBuy ? "true" : "false",
         DoubleToString(g_profitCycles[i].targetVolumeAtStart, 2),
         DoubleToString(remainingVolume, 2),
         DoubleToString(g_profitCycles[i].totalShavedVolume, 2),
         DoubleToString(g_profitCycles[i].totalLossRealized, 2),
         DoubleToString(g_profitCycles[i].scalpPnlCumulative, 2),
         DoubleToString(netCashEffect, 2),
         DoubleToString(g_profitCycles[i].creditBufferCash, 2),
         DoubleToString(g_profitCycles[i].equityBufferBanked, 2),
         g_profitCycles[i].scalpsOpened, g_profitCycles[i].scalpsWon, g_profitCycles[i].scalpsLost,
         PcCountOpenScalps(i),
         DoubleToString(g_profitCycles[i].reinvestmentRatio, 2),
         DoubleToString(g_profitCycles[i].maxScalpLossMoney, 2),
         JsonEscape(g_profitCycles[i].stallReason));
      written++;
   }

   string payload = StringFormat("{\"cycles\":[%s],\"hedgingSupported\":%s,\"timestamp\":%d}",
                                 entries, IsHedgingAccount() ? "true" : "false", EpochMillis());
   SendLine(BuildEnvelope("PROFIT_CYCLE_STATUS", payload));
}

//+------------------------------------------------------------------+
//| PROFIT_CYCLE_ENDED -- a one-shot terminal frame, mirroring         |
//| RESCUE_ENDED/GRID_CYCLE. ProfitCycleFinish sets active=false before|
//| calling SendProfitCycleStatus() above, and that builder's          |
//| `if(!active) continue` skips the very slot that just ended -- so   |
//| DONE/ABORTED are otherwise unreachable states on the wire, and a   |
//| finished cycle just vanishes from `cycles`.                        |
//+------------------------------------------------------------------+
void SendProfitCycleEnded(int ci)
{
   double netCashEffect = g_profitCycles[ci].scalpPnlCumulative - g_profitCycles[ci].totalLossRealized;
   string payload = StringFormat(
      "{\"cycleId\":\"%s\",\"targetTicket\":%I64u,\"state\":\"%s\",\"endReason\":\"%s\","
      "\"shavedVolume\":%s,\"netCashEffect\":%s,\"scalpsOpened\":%d,\"scalpsWon\":%d,\"scalpsLost\":%d,\"timestamp\":%d}",
      JsonEscape(g_profitCycles[ci].cycleId), g_profitCycles[ci].targetTicket,
      PcStateName(g_profitCycles[ci].state), PcEndReasonName(g_profitCycles[ci].endReason),
      DoubleToString(g_profitCycles[ci].totalShavedVolume, 2), DoubleToString(netCashEffect, 2),
      g_profitCycles[ci].scalpsOpened, g_profitCycles[ci].scalpsWon, g_profitCycles[ci].scalpsLost,
      EpochMillis());
   SendLine(BuildEnvelope("PROFIT_CYCLE_ENDED", payload));
}

//+------------------------------------------------------------------+
//| START_PROFIT_CYCLE / STOP_PROFIT_CYCLE                             |
//+------------------------------------------------------------------+
void HandleStartProfitCycle(const string &payloadJson)
{
   string cycleId = "";
   JsonExtractString(payloadJson, "cycleId", cycleId);

   string ticketStr = "";
   ulong ticket = 0;
   if(JsonExtractString(payloadJson, "targetTicket", ticketStr))
      ticket = (ulong)StringToInteger(ticketStr);
   if(ticket == 0)
   {
      double t = 0;
      if(JsonExtractNumber(payloadJson, "targetTicket", t))
         ticket = (ulong)t;
   }

   if(ticket == 0)
   {
      SendProfitCycleRejected(cycleId, 0, "no position was named to shave down");
      return;
   }

   string reason = "";

   if(!PcCheckTradingAllowed(reason) || !PcCheckAccountMode(reason))
   {
      LogWarn(StringFormat("BridgeEA: START_PROFIT_CYCLE #%I64u refused: %s", ticket, reason));
      SendProfitCycleRejected(cycleId, ticket, reason);
      return;
   }

   if(!PositionSelectByTicket(ticket))
   {
      SendProfitCycleRejected(cycleId, ticket, "that position is not open");
      return;
   }

   if(FindProfitCycleByTargetTicket(ticket) >= 0)
   {
      SendProfitCycleRejected(cycleId, ticket, "a profit cycle is already running on that position");
      return;
   }

   // Both features shave or hedge ONE losing ticket, and they would fight:
   // a shave shrinks the host under RescueTrimHedgeToCeiling's G1/G7
   // ceiling checks, which would then trim the hedge in response to
   // something the trader never did.
   if(IsRescueAdoptedTicket(ticket))
   {
      SendProfitCycleRejected(cycleId, ticket, "a rescue hedge is already running on that position - stop it first");
      return;
   }

   if(PcTargetFloatingLoss(ticket) <= 0)
   {
      SendProfitCycleRejected(cycleId, ticket, "that position is not losing, so there is nothing to amortize");
      return;
   }

   int slotIdx = AllocateProfitCycleSlot();
   if(slotIdx < 0)
   {
      SendProfitCycleRejected(cycleId, ticket,
                              StringFormat("all %d profit cycle slots are in use", g_pcMaxCycles));
      return;
   }

   int ci = AppendProfitCycleSlot();
   string symbol = PositionGetString(POSITION_SYMBOL);

   g_profitCycles[ci].active              = true;
   g_profitCycles[ci].slotIdx             = slotIdx;
   g_profitCycles[ci].cycleId             = StringLen(cycleId) > 0 ? cycleId : StringFormat("pc-%d-%I64d", slotIdx, EpochMillis());
   g_profitCycles[ci].targetTicket        = ticket;
   g_profitCycles[ci].symbol              = symbol;
   g_profitCycles[ci].targetIsBuy         = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
   g_profitCycles[ci].targetVolumeAtStart = PositionGetDouble(POSITION_VOLUME);

   g_profitCycles[ci].creditBufferCash    = 0;
   g_profitCycles[ci].totalShavedVolume   = 0;
   g_profitCycles[ci].totalLossRealized   = 0;
   g_profitCycles[ci].scalpPnlCumulative  = 0;
   g_profitCycles[ci].equityBufferBanked  = 0;
   g_profitCycles[ci].scalpsOpened        = 0;
   g_profitCycles[ci].scalpsWon           = 0;
   g_profitCycles[ci].scalpsLost          = 0;
   // AppendProfitCycleSlot reuses a retired slot rather than always growing
   // the array, so a stale reason from whatever cycle ran here last must be
   // cleared explicitly -- otherwise it could briefly outlive the cycle it
   // described, showing up in a status frame sent before this one first
   // reaches ProfitCycleEvaluate.
   g_profitCycles[ci].stallReason         = "";

   // Every economic parameter is SNAPSHOTTED here, per the governing
   // invariant: a later settings edit must never change what a running
   // cycle does with money.
   double ratio = g_pcReinvestRatio;
   JsonExtractNumber(payloadJson, "reinvestmentRatio", ratio);
   g_profitCycles[ci].reinvestmentRatio = PcClampD(ratio, kPcMinReinvestRatio, kPcMaxReinvestRatio);

   double gridMult = g_pcAtrGridMult;
   JsonExtractNumber(payloadJson, "atrGridMult", gridMult);
   g_profitCycles[ci].atrGridMult = PcClampD(gridMult, kPcMinAtrGridMult, kPcMaxAtrGridMult);

   double scalpVol = g_pcScalpVolume;
   JsonExtractNumber(payloadJson, "scalpVolume", scalpVol);
   g_profitCycles[ci].scalpVolume = PcClampD(scalpVol, kPcMinScalpVolume, kPcMaxScalpVolume);

   double lossLimit = g_pcMaxScalpLoss;
   JsonExtractNumber(payloadJson, "maxScalpLossMoney", lossLimit);
   g_profitCycles[ci].maxScalpLossMoney = PcClampD(lossLimit, kPcMinScalpLossMoney, kPcMaxScalpLossMoney);

   double tpMult = (double)g_pcTpAtrMult;
   JsonExtractNumber(payloadJson, "tpAtrMult", tpMult);
   g_profitCycles[ci].tpAtrMult = PcClampI((int)tpMult, kPcMinTpAtrMult, kPcMaxTpAtrMult);

   g_profitCycles[ci].state     = PC_RUNNING;
   g_profitCycles[ci].startedAt = TimeCurrent();
   g_profitCycles[ci].endReason = PC_END_NONE;

   // Warm the handles now so the first evaluation is not spent creating
   // them, and so a symbol with no history says so at START rather than
   // looking like a cycle that simply never trades.
   int adxHandle, atrHandle;
   if(!PcGetIndicatorHandles(symbol, adxHandle, atrHandle))
      LogDebug(StringFormat("BridgeEA: profit cycle %s - no M5 ADX/ATR for %s yet; it will not open scalps until there is",
                         g_profitCycles[ci].cycleId, symbol));

   LogInfo(StringFormat("BridgeEA: profit cycle %s STARTED on #%I64u (%s %s %.2f lots, floating loss %.2f) - reinvesting %.0f%%, grid ATR*%.2f, scalps %.2f lots, loss limit %.2f",
               g_profitCycles[ci].cycleId, ticket, symbol,
               g_profitCycles[ci].targetIsBuy ? "BUY" : "SELL",
               g_profitCycles[ci].targetVolumeAtStart, PcTargetFloatingLoss(ticket),
               g_profitCycles[ci].reinvestmentRatio * 100.0, g_profitCycles[ci].atrGridMult,
               g_profitCycles[ci].scalpVolume, g_profitCycles[ci].maxScalpLossMoney));

   SendProfitCycleStatus();
}

void HandleStopProfitCycle(const string &payloadJson)
{
   string ticketStr = "";
   ulong ticket = 0;
   if(JsonExtractString(payloadJson, "targetTicket", ticketStr))
      ticket = (ulong)StringToInteger(ticketStr);
   if(ticket == 0)
   {
      double t = 0;
      if(JsonExtractNumber(payloadJson, "targetTicket", t))
         ticket = (ulong)t;
   }

   int ci = FindProfitCycleByTargetTicket(ticket);
   if(ci < 0)
   {
      LogDebug(StringFormat("BridgeEA: STOP_PROFIT_CYCLE #%I64u - no cycle is running on that position", ticket));
      return;
   }

   // Stopping closes the SCALPS and nothing else. The target position is
   // left exactly as it is, at whatever size the shaves have brought it
   // down to -- stopping an amortization is not a request to realize what
   // is left of the loss.
   ProfitCycleFinish(ci, PC_ABORTED, PC_END_USER);
}

void HandleProfitCycleMessage(const string &type, const string &payloadJson)
{
   if(type == "START_PROFIT_CYCLE")
      HandleStartProfitCycle(payloadJson);
   else if(type == "STOP_PROFIT_CYCLE")
      HandleStopProfitCycle(payloadJson);
}

#endif // PROFIT_CYCLE_MQH
