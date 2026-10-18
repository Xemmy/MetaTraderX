//+------------------------------------------------------------------+
//| ReversalGuard.mqh                                                 |
//|                                                                    |
//| Close on Reversal: once a symbol + side group is in profit, close |
//| the whole group while it is STILL in profit if price starts to    |
//| turn, instead of riding it back to breakeven or the stop.         |
//|                                                                    |
//| Group = every open position on one symbol + side that passes      |
//| IsCommandableMagic (so hand-opened / other-EA trades are included |
//| exactly when the Basket Command Scope says so), minus legs a live |
//| Rescue Hedge has adopted, rescue hedge legs and kill-switch hedge |
//| legs -- closing one of those would un-hedge the account.          |
//|                                                                    |
//|   net   = sum(POSITION_PROFIT + POSITION_SWAP) - est. commission   |
//|           (entry commission counted twice: the exit usually costs |
//|           the same again), so "in profit" means net of fees       |
//|   ARM   once net >= armMoney; from then on track peak = max(net)  |
//|                                                                    |
//| An armed group closes in full when EITHER fires:                  |
//|   GIVEBACK  net <= max(peak * (1 - givebackPercent/100), lockMoney)|
//|             -- checked on every tick of the chart symbol and every|
//|             OnTimer pass (100 ms) for all other symbols           |
//|   CANDLE    a NEW closed bar on the signal timeframe (M1 default) |
//|             breaks against the group: a BUY group's bar closes   |
//|             below the previous bar's low (SELL: above its high), |
//|             with a body of at least minBodyPoints                 |
//|             -- and only while net >= lockMoney                    |
//|                                                                    |
//| FLOOR. Nothing is ever closed at net <= 0. If price gaps straight |
//| through lockMoney into a loss, the guard stands aside and leaves  |
//| the trade to its own stop loss -- this module only ever takes     |
//| profit, it never realises a loss.                                 |
//|                                                                    |
//| It only ever CLOSES positions. It never opens, never modifies an  |
//| SL/TP, never touches a pending order. Disabled by default.        |
//|                                                                    |
//| Peaks are kept in terminal GlobalVariables per group, so an EA    |
//| restart mid-trade does not forget how far the group had run.      |
//+------------------------------------------------------------------+
#ifndef REVERSAL_GUARD_MQH
#define REVERSAL_GUARD_MQH

#include "Logging.mqh"

enum ENUM_REVERSAL_TF
{
   REVERSAL_TF_M1  = 0,   // M1
   REVERSAL_TF_M5  = 1,   // M5
   REVERSAL_TF_M15 = 2    // M15
};

// Hard bounds, applied to the inputs in OnInit, to every SET_EA_CONFIG write
// and to a restored snapshot.
const double kReversalMinArmMoney      = 0.01;
const double kReversalMaxArmMoney      = 1000000.0;
const double kReversalMinGivebackPct   = 5.0;
const double kReversalMaxGivebackPct   = 95.0;
const double kReversalMinLockMoney     = 0.0;
const double kReversalMaxMinBodyPoints = 100000.0;

// A close already submitted is not re-sent for this long, so a slow fill
// isn't hit with a second close every 100 ms.
const uint kReversalCloseRetryMs = 3000;
// Commission is read from deal history, which is not free; refreshed per
// ticket at most this often (it only changes on a partial close).
const uint kReversalCommissionRefreshMs = 10000;

// Runtime state, seeded from the inputs in OnInit and settable via
// SET_EA_CONFIG's `reversalGuard` group. Read these, never the inputs.
bool             g_reversalEnabled         = false;
bool             g_reversalEnabledSeed     = false;
double           g_reversalArmMoney        = 20.0;
double           g_reversalArmMoneySeed    = 20.0;
double           g_reversalGivebackPct     = 40.0;
double           g_reversalGivebackPctSeed = 40.0;
double           g_reversalLockMoney       = 5.0;
double           g_reversalLockMoneySeed   = 5.0;
bool             g_reversalCandle          = true;
bool             g_reversalCandleSeed      = true;
ENUM_REVERSAL_TF g_reversalTf              = REVERSAL_TF_M1;
ENUM_REVERSAL_TF g_reversalTfSeed          = REVERSAL_TF_M1;
double           g_reversalMinBodyPoints   = 0.0;
double           g_reversalMinBodyPointsSeed = 0.0;

// One symbol + side group, as of the last evaluation -- what BASKET_STATUS's
// `reversalGroups` reports.
struct ReversalGroup
{
   string   symbol;
   bool     isBuy;
   int      count;
   double   volume;
   double   netMoney;
   double   peakMoney;     // 0 while not armed
   bool     armed;
   double   closeAtMoney;  // the giveback level, once armed
   datetime lastBarTime;   // last closed signal bar already evaluated
   uint     closeSentTick; // 0 = no close in flight
   string   state;         // WATCHING | ARMED | CLOSING | BELOW_FLOOR
};
ReversalGroup g_reversalGroups[];

struct ReversalCommission
{
   ulong  ticket;
   double commission;
   uint   readTick;
};
ReversalCommission g_reversalCommissions[];

//+------------------------------------------------------------------+
double ReversalClampArm(double v)
{
   if(v < kReversalMinArmMoney) return kReversalMinArmMoney;
   if(v > kReversalMaxArmMoney) return kReversalMaxArmMoney;
   return v;
}

double ReversalClampGiveback(double v)
{
   if(v < kReversalMinGivebackPct) return kReversalMinGivebackPct;
   if(v > kReversalMaxGivebackPct) return kReversalMaxGivebackPct;
   return v;
}

// The floor has to sit below the arming level, or a group could arm already
// "below its floor" and the giveback rule would close it the instant it armed.
double ReversalClampLock(double v, double armMoney)
{
   if(v < kReversalMinLockMoney) v = kReversalMinLockMoney;
   if(v >= armMoney) v = armMoney * 0.5;
   return v;
}

double ReversalClampMinBody(double v)
{
   if(v < 0) return 0;
   if(v > kReversalMaxMinBodyPoints) return kReversalMaxMinBodyPoints;
   return v;
}

string ReversalTfName(ENUM_REVERSAL_TF tf)
{
   switch(tf)
   {
      case REVERSAL_TF_M5:  return "M5";
      case REVERSAL_TF_M15: return "M15";
   }
   return "M1";
}

bool ReversalTfFromName(const string name, ENUM_REVERSAL_TF &tf)
{
   if(name == "M1")  { tf = REVERSAL_TF_M1;  return true; }
   if(name == "M5")  { tf = REVERSAL_TF_M5;  return true; }
   if(name == "M15") { tf = REVERSAL_TF_M15; return true; }
   return false;
}

ENUM_TIMEFRAMES ReversalTfPeriod(ENUM_REVERSAL_TF tf)
{
   switch(tf)
   {
      case REVERSAL_TF_M5:  return PERIOD_M5;
      case REVERSAL_TF_M15: return PERIOD_M15;
   }
   return PERIOD_M1;
}

// Positions this guard must never close, whatever the scope says: a rescue's
// adopted leg and its hedges are managed by RescueHedge.mqh, and a
// kill-switch hedge is what is holding the account flat.
bool ReversalExcluded(ulong ticket, long magic)
{
   if(IsRescueAdoptedTicket(ticket))
      return true;
   if(IsRescueMagic(magic) || IsKillSwitchHedgeMagic(magic))
      return true;
   return false;
}

string ReversalPeakVarName(const string symbol, bool isBuy)
{
   return StringFormat("MTX_RVG_%I64d_%s_%s", (long)AccountInfoInteger(ACCOUNT_LOGIN), symbol, isBuy ? "B" : "S");
}

int ReversalFindGroup(const string symbol, bool isBuy)
{
   for(int i = 0; i < ArraySize(g_reversalGroups); i++)
      if(g_reversalGroups[i].symbol == symbol && g_reversalGroups[i].isBuy == isBuy)
         return i;
   return -1;
}

// Entry commission for a ticket, cached (see kReversalCommissionRefreshMs).
// GetPositionCommission (BridgeEA.mq5) returns it signed, normally negative.
double ReversalCommission(ulong ticket, uint now)
{
   int n = ArraySize(g_reversalCommissions);
   for(int i = 0; i < n; i++)
   {
      if(g_reversalCommissions[i].ticket != ticket)
         continue;
      if(now - g_reversalCommissions[i].readTick >= kReversalCommissionRefreshMs)
      {
         g_reversalCommissions[i].commission = GetPositionCommission(ticket);
         g_reversalCommissions[i].readTick   = now;
      }
      return g_reversalCommissions[i].commission;
   }
   ArrayResize(g_reversalCommissions, n + 1);
   g_reversalCommissions[n].ticket     = ticket;
   g_reversalCommissions[n].commission = GetPositionCommission(ticket);
   g_reversalCommissions[n].readTick   = now;
   return g_reversalCommissions[n].commission;
}

//+------------------------------------------------------------------+
//| Entry points                                                      |
//+------------------------------------------------------------------+
// Called from OnTick (chart symbol at quote rate) and OnTimer (every symbol).
void ReversalGuardOnTick()
{
   if(!g_reversalEnabled)
      return;
   ReversalGuardEvaluate();
}

// SET_EA_CONFIG / restore entry point.
void ReversalGuardApply(bool enabled, double armMoney, double givebackPct, double lockMoney,
                        bool candle, ENUM_REVERSAL_TF tf, double minBodyPoints)
{
   bool wasEnabled = g_reversalEnabled;
   g_reversalEnabled       = enabled;
   g_reversalArmMoney      = ReversalClampArm(armMoney);
   g_reversalGivebackPct   = ReversalClampGiveback(givebackPct);
   g_reversalLockMoney     = ReversalClampLock(lockMoney, g_reversalArmMoney);
   g_reversalCandle        = candle;
   g_reversalTf            = tf;
   g_reversalMinBodyPoints = ReversalClampMinBody(minBodyPoints);
   if(!g_reversalEnabled)
   {
      // Peaks are dropped with the switch: re-enabling later starts every
      // group from scratch rather than closing on a peak from hours ago.
      for(int i = 0; i < ArraySize(g_reversalGroups); i++)
         GlobalVariableDel(ReversalPeakVarName(g_reversalGroups[i].symbol, g_reversalGroups[i].isBuy));
      ArrayResize(g_reversalGroups, 0);
      return;
   }
   if(!wasEnabled)
      LogInfo(StringFormat("BridgeEA: Close on Reversal enabled - arm at %.2f, give back %.1f%%, floor %.2f, candle %s %s",
                           g_reversalArmMoney, g_reversalGivebackPct, g_reversalLockMoney,
                           g_reversalCandle ? "on" : "off", ReversalTfName(g_reversalTf)));
}

//+------------------------------------------------------------------+
//| The evaluation: group, update peaks, decide, close.               |
//+------------------------------------------------------------------+
void ReversalGuardEvaluate()
{
   uint now = GetTickCount();

   // ---- 1. rebuild this pass's sums, keeping each group's memory -------
   for(int g = 0; g < ArraySize(g_reversalGroups); g++)
   {
      g_reversalGroups[g].count    = 0;
      g_reversalGroups[g].volume   = 0;
      g_reversalGroups[g].netMoney = 0;
   }

   int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      long magic = (long)PositionGetInteger(POSITION_MAGIC);
      if(!IsCommandableMagic(magic) || ReversalExcluded(ticket, magic))
         continue;

      string symbol = PositionGetString(POSITION_SYMBOL);
      bool   isBuy  = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY;
      double gross  = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      double vol    = PositionGetDouble(POSITION_VOLUME);

      int g = ReversalFindGroup(symbol, isBuy);
      if(g < 0)
      {
         g = ArraySize(g_reversalGroups);
         ArrayResize(g_reversalGroups, g + 1);
         g_reversalGroups[g].symbol        = symbol;
         g_reversalGroups[g].isBuy         = isBuy;
         g_reversalGroups[g].count         = 0;
         g_reversalGroups[g].volume        = 0;
         g_reversalGroups[g].netMoney      = 0;
         g_reversalGroups[g].peakMoney     = 0;
         g_reversalGroups[g].armed         = false;
         g_reversalGroups[g].closeAtMoney  = 0;
         g_reversalGroups[g].lastBarTime   = 0;
         g_reversalGroups[g].closeSentTick = 0;
         g_reversalGroups[g].state         = "WATCHING";
         // A peak remembered across a restart re-arms the group straight away.
         string var = ReversalPeakVarName(symbol, isBuy);
         if(GlobalVariableCheck(var))
         {
            double peak = GlobalVariableGet(var);
            if(peak >= g_reversalArmMoney)
            {
               g_reversalGroups[g].peakMoney = peak;
               g_reversalGroups[g].armed     = true;
            }
         }
      }
      // PositionGetTicket above selected the position; GetPositionCommission
      // runs a history query and does not disturb that selection, but every
      // field needed is already read.
      double commission = ReversalCommission(ticket, now);
      g_reversalGroups[g].count++;
      g_reversalGroups[g].volume   += vol;
      g_reversalGroups[g].netMoney += gross + 2.0 * commission;
   }

   // ---- 2. per group: forget flat groups, then arm / track / decide ----
   for(int g = ArraySize(g_reversalGroups) - 1; g >= 0; g--)
   {
      string symbol = g_reversalGroups[g].symbol;
      bool   isBuy  = g_reversalGroups[g].isBuy;

      if(g_reversalGroups[g].count == 0)
      {
         if(g_reversalGroups[g].closeSentTick != 0)
            LogInfo(StringFormat("BridgeEA: Close on Reversal - %s %s group is flat", symbol, isBuy ? "BUY" : "SELL"));
         GlobalVariableDel(ReversalPeakVarName(symbol, isBuy));
         int last = ArraySize(g_reversalGroups) - 1;
         if(g != last)
            g_reversalGroups[g] = g_reversalGroups[last];
         ArrayResize(g_reversalGroups, last);
         continue;
      }

      double net = g_reversalGroups[g].netMoney;

      if(!g_reversalGroups[g].armed)
      {
         if(net < g_reversalArmMoney)
         {
            g_reversalGroups[g].state = "WATCHING";
            continue;
         }
         g_reversalGroups[g].armed     = true;
         g_reversalGroups[g].peakMoney = net;
         GlobalVariableSet(ReversalPeakVarName(symbol, isBuy), net);
         LogInfo(StringFormat("BridgeEA: Close on Reversal ARMED - %s %s net %.2f", symbol, isBuy ? "BUY" : "SELL", net));
      }

      if(net > g_reversalGroups[g].peakMoney)
      {
         g_reversalGroups[g].peakMoney = net;
         GlobalVariableSet(ReversalPeakVarName(symbol, isBuy), net);
      }

      double peak    = g_reversalGroups[g].peakMoney;
      double closeAt = MathMax(peak * (1.0 - g_reversalGivebackPct / 100.0), g_reversalLockMoney);
      g_reversalGroups[g].closeAtMoney = closeAt;

      // A close is in flight: wait for it to land (the group goes flat and is
      // dropped above), re-sending only after the retry window.
      if(g_reversalGroups[g].closeSentTick != 0 && now - g_reversalGroups[g].closeSentTick < kReversalCloseRetryMs)
      {
         g_reversalGroups[g].state = "CLOSING";
         continue;
      }

      // FLOOR: never realise a loss. Below zero the guard stands aside.
      if(net <= 0 || net < g_reversalLockMoney)
      {
         g_reversalGroups[g].state = "BELOW_FLOOR";
         continue;
      }
      g_reversalGroups[g].state = "ARMED";

      string reason = "";
      if(net <= closeAt)
         reason = StringFormat("gave back to %.2f from a peak of %.2f (close level %.2f)", net, peak, closeAt);
      else if(g_reversalCandle && ReversalCandleAgainst(g, isBuy))
         reason = StringFormat("%s candle closed against the group at net %.2f (peak %.2f)", ReversalTfName(g_reversalTf), net, peak);

      if(StringLen(reason) > 0)
         ReversalCloseGroup(g, reason, now);
   }
}

//+------------------------------------------------------------------+
//| CANDLE: true once, on the first evaluation after a new signal bar |
//| closes, when that bar broke against the group.                    |
//+------------------------------------------------------------------+
bool ReversalCandleAgainst(int g, bool isBuy)
{
   string symbol = g_reversalGroups[g].symbol;
   MqlRates rates[];
   ArraySetAsSeries(rates, false);
   // Shifts 2 and 1 (the two most recently CLOSED bars), oldest first.
   int copied = CopyRates(symbol, ReversalTfPeriod(g_reversalTf), 1, 2, rates);
   if(copied != 2)
   {
      // Not an error worth logging every 100 ms -- history may still be
      // loading for a symbol that isn't on a chart. The giveback rule still runs.
      if(copied < 0)
         LogDebug(StringFormat("BridgeEA: Close on Reversal - CopyRates %s failed, err=%d", symbol, GetLastError()));
      return false;
   }
   datetime closedBar = rates[1].time;
   if(closedBar == g_reversalGroups[g].lastBarTime)
      return false;   // already judged this bar
   bool firstLook = g_reversalGroups[g].lastBarTime == 0;
   g_reversalGroups[g].lastBarTime = closedBar;
   // The bar that was already closed when the group armed (or the EA
   // started) is history, not a reversal happening now.
   if(firstLook)
      return false;

   double point = SymbolInfoDouble(symbol, SYMBOL_POINT);
   double body  = MathAbs(rates[1].close - rates[1].open);
   if(g_reversalMinBodyPoints > 0 && point > 0 && body < g_reversalMinBodyPoints * point)
      return false;

   if(isBuy)
      return rates[1].close < rates[0].low && rates[1].close < rates[1].open;
   return rates[1].close > rates[0].high && rates[1].close > rates[1].open;
}

void ReversalCloseGroup(int g, const string reason, uint now)
{
   string symbol = g_reversalGroups[g].symbol;
   bool   isBuy  = g_reversalGroups[g].isBuy;
   int    sent   = 0;
   int    total  = PositionsTotal();
   // Tickets first, then close: closing while iterating shifts the indexes.
   ulong tickets[];
   int n = 0;
   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      long magic = (long)PositionGetInteger(POSITION_MAGIC);
      if(!IsCommandableMagic(magic) || ReversalExcluded(ticket, magic))
         continue;
      if(PositionGetString(POSITION_SYMBOL) != symbol)
         continue;
      if((PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) != isBuy)
         continue;
      ArrayResize(tickets, n + 1);
      tickets[n++] = ticket;
   }
   for(int k = 0; k < n; k++)
      if(ClosePositionAsync(tickets[k]))
         sent++;

   g_reversalGroups[g].closeSentTick = now;
   g_reversalGroups[g].state = "CLOSING";
   LogInfo(StringFormat("BridgeEA: Close on Reversal - closing %s %s group (%d of %d position(s) submitted): %s",
                        symbol, isBuy ? "BUY" : "SELL", sent, n, reason));
   if(sent < n)
      LogError(StringFormat("BridgeEA: Close on Reversal - %d close(s) for %s %s failed to submit, retrying in %d ms",
                            n - sent, symbol, isBuy ? "BUY" : "SELL", (int)kReversalCloseRetryMs));
}

// BASKET_STATUS's `reversalGroups`.
string BuildReversalGroupsJson()
{
   string json = "";
   for(int g = 0; g < ArraySize(g_reversalGroups); g++)
   {
      if(g_reversalGroups[g].count == 0)
         continue;
      if(StringLen(json) > 0)
         json += ",";
      json += StringFormat(
         "{\"symbol\":\"%s\",\"side\":\"%s\",\"count\":%d,\"volume\":%s,\"netMoney\":%s,\"armed\":%s,\"peakMoney\":%s,\"closeAtMoney\":%s,\"state\":\"%s\"}",
         JsonEscape(g_reversalGroups[g].symbol),
         g_reversalGroups[g].isBuy ? "BUY" : "SELL",
         g_reversalGroups[g].count,
         DoubleToString(g_reversalGroups[g].volume, 2),
         DoubleToString(g_reversalGroups[g].netMoney, 2),
         g_reversalGroups[g].armed ? "true" : "false",
         DoubleToString(g_reversalGroups[g].peakMoney, 2),
         DoubleToString(g_reversalGroups[g].closeAtMoney, 2),
         g_reversalGroups[g].state);
   }
   return json;
}

// EA_CONFIG's `reversalGuard` group: effective/seed/settable/bounds, same
// shape as every other group there.
string BuildReversalGuardConfigJson()
{
   string bounds = StringFormat(
      "{\"armMoney\":{\"min\":%s,\"max\":%s},\"givebackPercent\":{\"min\":%s,\"max\":%s},"
      "\"lockMoney\":{\"min\":%s,\"max\":%s},\"minBodyPoints\":{\"min\":0,\"max\":%s}}",
      DoubleToString(kReversalMinArmMoney, 2), DoubleToString(kReversalMaxArmMoney, 2),
      DoubleToString(kReversalMinGivebackPct, 2), DoubleToString(kReversalMaxGivebackPct, 2),
      DoubleToString(kReversalMinLockMoney, 2), DoubleToString(kReversalMaxArmMoney, 2),
      DoubleToString(kReversalMaxMinBodyPoints, 0));
   string settable = "[\"enabled\",\"armMoney\",\"givebackPercent\",\"lockMoney\",\"candleSignal\",\"timeframe\",\"minBodyPoints\"]";
   string fmt = "{\"enabled\":%s,\"armMoney\":%s,\"givebackPercent\":%s,\"lockMoney\":%s,\"candleSignal\":%s,\"timeframe\":\"%s\",\"minBodyPoints\":%s}";
   string effective = StringFormat(fmt,
      g_reversalEnabled ? "true" : "false", DoubleToString(g_reversalArmMoney, 2),
      DoubleToString(g_reversalGivebackPct, 2), DoubleToString(g_reversalLockMoney, 2),
      g_reversalCandle ? "true" : "false", ReversalTfName(g_reversalTf),
      DoubleToString(g_reversalMinBodyPoints, 0));
   string seed = StringFormat(fmt,
      g_reversalEnabledSeed ? "true" : "false", DoubleToString(g_reversalArmMoneySeed, 2),
      DoubleToString(g_reversalGivebackPctSeed, 2), DoubleToString(g_reversalLockMoneySeed, 2),
      g_reversalCandleSeed ? "true" : "false", ReversalTfName(g_reversalTfSeed),
      DoubleToString(g_reversalMinBodyPointsSeed, 0));
   return "{\"effective\":" + effective + ",\"seed\":" + seed + ",\"settable\":" + settable + ",\"bounds\":" + bounds + "}";
}

// The persisted snapshot's `reversalGuard` group (full precision).
string BuildReversalGuardStateJson()
{
   return StringFormat(
      "{\"enabled\":%s,\"armMoney\":%s,\"givebackPercent\":%s,\"lockMoney\":%s,\"candleSignal\":%s,\"timeframe\":\"%s\",\"minBodyPoints\":%s}",
      g_reversalEnabled ? "true" : "false", DoubleToString(g_reversalArmMoney, 8),
      DoubleToString(g_reversalGivebackPct, 8), DoubleToString(g_reversalLockMoney, 8),
      g_reversalCandle ? "true" : "false", ReversalTfName(g_reversalTf),
      DoubleToString(g_reversalMinBodyPoints, 8));
}

// Shared by SET_EA_CONFIG (notes != NULL path) and snapshot restore: reads
// whichever fields the group carries, keeps the rest, re-clamps everything.
// Restore passes apply=false so OnInit's order of operations is unchanged.
void ReversalGuardReadGroup(const string &groupJson, string &notes, bool apply)
{
   bool             enabled = g_reversalEnabled;
   double           arm     = g_reversalArmMoney;
   double           give    = g_reversalGivebackPct;
   double           lock    = g_reversalLockMoney;
   bool             candle  = g_reversalCandle;
   ENUM_REVERSAL_TF tf      = g_reversalTf;
   double           body    = g_reversalMinBodyPoints;
   bool   b = false;
   double v = 0;
   string s = "";
   if(JsonExtractBool(groupJson, "enabled", b))
      enabled = b;
   if(JsonExtractNumber(groupJson, "armMoney", v))
   {
      arm = ReversalClampArm(v);
      if(arm != v)
         notes += StringFormat("reversalGuard.armMoney %.2f clamped to %.2f; ", v, arm);
   }
   if(JsonExtractNumber(groupJson, "givebackPercent", v))
   {
      give = ReversalClampGiveback(v);
      if(give != v)
         notes += StringFormat("reversalGuard.givebackPercent %.2f clamped to %.2f; ", v, give);
   }
   if(JsonExtractNumber(groupJson, "lockMoney", v))
      lock = v;
   double clampedLock = ReversalClampLock(lock, arm);
   if(clampedLock != lock)
      notes += StringFormat("reversalGuard.lockMoney %.2f must be below armMoney %.2f - set to %.2f; ", lock, arm, clampedLock);
   lock = clampedLock;
   if(JsonExtractBool(groupJson, "candleSignal", b))
      candle = b;
   if(JsonExtractString(groupJson, "timeframe", s))
   {
      ENUM_REVERSAL_TF parsed = REVERSAL_TF_M1;
      if(ReversalTfFromName(s, parsed))
         tf = parsed;
      else
         notes += StringFormat("reversalGuard.timeframe '%s' unknown - kept %s; ", s, ReversalTfName(tf));
   }
   if(JsonExtractNumber(groupJson, "minBodyPoints", v))
      body = ReversalClampMinBody(v);

   if(apply)
   {
      ReversalGuardApply(enabled, arm, give, lock, candle, tf, body);
      return;
   }
   g_reversalEnabled       = enabled;
   g_reversalArmMoney      = arm;
   g_reversalGivebackPct   = give;
   g_reversalLockMoney     = lock;
   g_reversalCandle        = candle;
   g_reversalTf            = tf;
   g_reversalMinBodyPoints = body;
}

#endif // REVERSAL_GUARD_MQH
