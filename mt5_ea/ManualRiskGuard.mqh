//+------------------------------------------------------------------+
//| ManualRiskGuard.mqh                                               |
//|                                                                    |
//| Automatic stop loss on positions the trader opened BY HAND (magic  |
//| 0 -- MT5 desktop or phone, not this EA, not another EA).           |
//|                                                                    |
//| Hand-opened positions are grouped by symbol + side. Every position |
//| in a group gets ONE shared stop S, placed so the group's total     |
//| loss if S is hit equals g_manualRiskPercent of balance:            |
//|                                                                    |
//|   V   = total lots,  avg = volume-weighted open price              |
//|   R   = ACCOUNT_BALANCE * pct / 100                                |
//|   k   = money per 1.0 price move per lot (tick value / tick size)  |
//|   BUY  S = avg - R / (k * V)      SELL  S = avg + R / (k * V)      |
//|                                                                    |
//| Sum over positions of vol_i * |open_i - S| * k is exactly          |
//| k * V * |avg - S| = R, because avg is volume-weighted. So adding   |
//| 0.50 to a 0.01 tightens the shared stop on both, and closing the   |
//| 0.50 widens it back. Commission and swap are NOT included.         |
//|                                                                    |
//| Rules per position (docs: mt5_ea/README.md, Manual Risk Guard):    |
//|   - no SL, or an SL looser than S        -> set S                  |
//|   - SL tighter than S that THIS module   -> move to S (that is how  |
//|     wrote (tracked in a terminal            the stop widens again   |
//|     GlobalVariable per ticket)              after a partial close)  |
//|   - SL tighter than S the trader set     -> kept                    |
//|   - S beyond what the broker allows      -> SL at the closest       |
//|     (already losing more than the budget)   allowed level, group    |
//|                                             marked OVER_BUDGET, and |
//|                                             from then on only ever  |
//|                                             tightened -- it must    |
//|                                             never chase a falling   |
//|                                             price down              |
//|                                                                    |
//| It only ever writes stop losses. It never opens or closes a        |
//| position and never touches a take profit. Positions adopted by a   |
//| live Rescue Hedge are skipped: the rescue owns their stop.         |
//|                                                                    |
//| VIRTUAL. g_manualRiskVirtual (SET_EA_CONFIG `manualRiskGuard.      |
//| virtual`) holds every stop this guard writes inside the EA         |
//| (VirtualSlTp.mqh) -- nothing on the broker or the MT5 chart/app --  |
//| even with the master Virtual SL/TP switch off. Switching it on also |
//| moves the guard's existing broker stops into the EA at the same    |
//| level on the next sweep.                                           |
//+------------------------------------------------------------------+
#ifndef MANUAL_RISK_GUARD_MQH
#define MANUAL_RISK_GUARD_MQH

#include "Logging.mqh"

// Hard bounds for the risk budget, applied to the input in OnInit, to every
// SET_EA_CONFIG write and to a restored snapshot. Deliberately wide: the
// trader picks the budget. A tiny one lands inside the spread and is handled
// as OVER_BUDGET (stop at the closest allowed level); a BUY budget larger
// than the group can lose even at a zero price is reported as ERROR with no
// stop written. 100% is the ceiling -- one pair losing the whole balance.
// The app puts an extra confirmation in front of anything above 25%.
const double kManualRiskMinPercent = 0.01;
const double kManualRiskMaxPercent = 100.0;

// Sweep cadence: at most once a second while something changed (a deal, a
// position SL edit), and a full backstop sweep every 5 s regardless.
const uint kManualRiskDirtyIntervalMs    = 1000;
const uint kManualRiskBackstopIntervalMs = 5000;
// A stop modify that has not shown up on the position after this long is
// re-sent (the async request was refused or lost).
const uint kManualRiskRetryMs = 5000;

// Runtime state, seeded from the inputs in OnInit and settable via
// SET_EA_CONFIG's `manualRiskGuard` group. Read these, never the inputs.
bool   g_manualRiskEnabled         = false;
bool   g_manualRiskEnabledSeed     = false;
double g_manualRiskPercent         = 1.0;
double g_manualRiskPercentSeed     = 1.0;
// Per-guard virtual switch: the stops this guard writes are held in the EA
// (VirtualSlTp.mqh) instead of at the broker, even while the master Virtual
// SL/TP switch is off. Like the master, it only gates new writes -- a stop
// already held virtually stays virtual when it is switched off.
bool   g_manualRiskVirtual         = false;
bool   g_manualRiskVirtualSeed     = false;

bool   g_manualRiskDirty           = true;
uint   g_manualRiskLastSweepTick   = 0;

// One symbol + side group, as of the last sweep -- what BASKET_STATUS's
// `manualRiskGroups` reports.
struct ManualRiskGroup
{
   string symbol;
   bool   isBuy;
   double volume;
   double weightedOpen;   // sum of vol_i * open_i
   double sl;             // the shared stop S (0 when none could be computed)
   double riskMoney;      // loss if every position stops at the SL actually in force
   double budgetMoney;
   string state;          // OK | OVER_BUDGET | PENDING | ERROR
   string note;
};
ManualRiskGroup g_manualRiskGroups[];

// A stop modify sent and not yet seen on the position.
struct ManualRiskPendingModify
{
   ulong  ticket;
   double sl;
   uint   sentTick;
};
ManualRiskPendingModify g_manualRiskPending[];

//+------------------------------------------------------------------+
double ManualRiskClampPercent(double pct)
{
   if(pct < kManualRiskMinPercent) return kManualRiskMinPercent;
   if(pct > kManualRiskMaxPercent) return kManualRiskMaxPercent;
   return pct;
}

// The one place this guard writes a stop. Carries the Manual TP Guard's
// in-flight TP, if any, so this request does not put the position's stale TP
// back (ManualTpGuard.mqh). With g_manualRiskVirtual on, the stop is forced
// virtual (VirtualSlTp.mqh, via ModifySlTpAsyncVirtual) while the carried TP still goes wherever its own
// field lives -- the router splits the request per field.
void ManualRiskWrite(ulong ticket, double sl)
{
   double pendingTp = 0;
   if(ManualTpPendingTp(ticket, pendingTp))
      ModifySlTpAsyncVirtual(ticket, sl, true, pendingTp, true, g_manualRiskVirtual, false);
   else
      ModifySlTpAsyncVirtual(ticket, sl, true, 0, false, g_manualRiskVirtual, false);
}

// Called from OnTradeTransaction on every deal and position change: cheap,
// just a flag. The sweep itself runs from OnTimer.
void ManualRiskGuardMarkDirty()
{
   g_manualRiskDirty = true;
}

// Terminal GlobalVariable remembering the stop this module last wrote to a
// ticket. Terminal globals survive an EA restart, which is what lets a
// restarted EA still tell its own stop apart from one the trader tightened.
string ManualRiskTicketVarName(ulong ticket)
{
   return StringFormat("MTX_MRG_%I64d_%I64u", (long)AccountInfoInteger(ACCOUNT_LOGIN), ticket);
}

string ManualRiskTicketVarPrefix()
{
   return StringFormat("MTX_MRG_%I64d_", (long)AccountInfoInteger(ACCOUNT_LOGIN));
}

int ManualRiskFindPending(ulong ticket)
{
   for(int i = 0; i < ArraySize(g_manualRiskPending); i++)
      if(g_manualRiskPending[i].ticket == ticket)
         return i;
   return -1;
}

// The stop this module has in flight on a ticket, if any. ManualTpGuard.mqh
// reads it so its TP modify does not revert an SL that has not landed yet.
bool ManualRiskPendingSl(ulong ticket, double &sl)
{
   int i = ManualRiskFindPending(ticket);
   if(i < 0)
      return false;
   sl = g_manualRiskPending[i].sl;
   return true;
}

void ManualRiskRemovePendingAt(int idx)
{
   int last = ArraySize(g_manualRiskPending) - 1;
   if(idx < 0 || idx > last)
      return;
   if(idx != last)
      g_manualRiskPending[idx] = g_manualRiskPending[last];
   ArrayResize(g_manualRiskPending, last);
}

int ManualRiskFindGroup(const string symbol, bool isBuy)
{
   for(int i = 0; i < ArraySize(g_manualRiskGroups); i++)
      if(g_manualRiskGroups[i].symbol == symbol && g_manualRiskGroups[i].isBuy == isBuy)
         return i;
   return -1;
}

// Money per 1.0 price move per 1.0 lot. Prefers the loss-side tick value,
// which is the one that applies when a stop is hit (it differs from the
// plain tick value on cross pairs).
double ManualRiskMoneyPerPriceUnit(const string symbol)
{
   double tickSize  = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
   double tickValue = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE_LOSS);
   if(tickValue <= 0)
      tickValue = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE);
   if(tickSize <= 0 || tickValue <= 0)
      return 0;
   return tickValue / tickSize;
}

//+------------------------------------------------------------------+
//| OnTimer entry point.                                              |
//+------------------------------------------------------------------+
void ManualRiskGuardOnTimer()
{
   if(!g_manualRiskEnabled)
      return;
   uint now = GetTickCount();
   uint since = now - g_manualRiskLastSweepTick;
   bool due = (g_manualRiskDirty && since >= kManualRiskDirtyIntervalMs) || since >= kManualRiskBackstopIntervalMs;
   if(!due)
      return;
   bool backstop = since >= kManualRiskBackstopIntervalMs;
   g_manualRiskDirty = false;
   g_manualRiskLastSweepTick = now;
   ManualRiskGuardSweep();
   if(backstop)
      ManualRiskPruneTicketVars();
}

// SET_EA_CONFIG / restore entry point. Turning the guard on sweeps at once,
// so the app's confirmation ("this sets stops on your hand-opened trades
// now") is what actually happens.
void ManualRiskGuardApply(bool enabled, double pct)
{
   bool wasEnabled = g_manualRiskEnabled;
   g_manualRiskEnabled = enabled;
   g_manualRiskPercent = ManualRiskClampPercent(pct);
   if(!g_manualRiskEnabled)
   {
      // Stops already written stay where they are, under the trader's own
      // management again -- exactly as if they had placed them.
      ArrayResize(g_manualRiskGroups, 0);
      ArrayResize(g_manualRiskPending, 0);
      return;
   }
   if(!wasEnabled)
      LogInfo(StringFormat("BridgeEA: Manual Risk Guard enabled - %.2f%% of balance per symbol + side", g_manualRiskPercent));
   // Sweep now rather than on the next timer tick: an enable, or a new
   // percent, is reflected on the positions as soon as it is confirmed.
   g_manualRiskLastSweepTick = GetTickCount();
   g_manualRiskDirty = false;
   ManualRiskGuardSweep();
}

//+------------------------------------------------------------------+
//| The sweep: group, compute S, write stops.                         |
//+------------------------------------------------------------------+
void ManualRiskGuardSweep()
{
   ArrayResize(g_manualRiskGroups, 0);
   if(!g_manualRiskEnabled)
      return;

   // ---- 1. collect hand-opened positions --------------------------------
   ulong  tickets[];
   int    groupOf[];
   double openOf[];
   double slOf[];
   double volOf[];
   int n = 0;

   int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(PositionGetInteger(POSITION_MAGIC) != 0)
         continue;   // this EA's own trades, or another EA's -- never ours to stop
      if(IsRescueAdoptedTicket(ticket))
         continue;   // a live rescue manages this leg's stop

      string symbol = PositionGetString(POSITION_SYMBOL);
      bool   isBuy  = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY;
      double vol    = PositionGetDouble(POSITION_VOLUME);
      double open   = PositionGetDouble(POSITION_PRICE_OPEN);

      int g = ManualRiskFindGroup(symbol, isBuy);
      if(g < 0)
      {
         g = ArraySize(g_manualRiskGroups);
         ArrayResize(g_manualRiskGroups, g + 1);
         g_manualRiskGroups[g].symbol       = symbol;
         g_manualRiskGroups[g].isBuy        = isBuy;
         g_manualRiskGroups[g].volume       = 0;
         g_manualRiskGroups[g].weightedOpen = 0;
         g_manualRiskGroups[g].sl           = 0;
         g_manualRiskGroups[g].riskMoney    = 0;
         g_manualRiskGroups[g].budgetMoney  = 0;
         g_manualRiskGroups[g].state        = "OK";
         g_manualRiskGroups[g].note         = "";
      }
      g_manualRiskGroups[g].volume       += vol;
      g_manualRiskGroups[g].weightedOpen += vol * open;

      ArrayResize(tickets, n + 1);
      ArrayResize(groupOf, n + 1);
      ArrayResize(openOf, n + 1);
      ArrayResize(slOf, n + 1);
      ArrayResize(volOf, n + 1);
      tickets[n] = ticket;
      groupOf[n] = g;
      openOf[n]  = open;
      slOf[n]    = PositionEffectiveSL(ticket);   // the virtual stop when VirtualSlTp.mqh holds one
      volOf[n]   = vol;
      n++;
   }

   // Forget in-flight modifies for positions that are gone.
   for(int p = ArraySize(g_manualRiskPending) - 1; p >= 0; p--)
   {
      bool stillOpen = false;
      for(int j = 0; j < n; j++)
         if(tickets[j] == g_manualRiskPending[p].ticket) { stillOpen = true; break; }
      if(!stillOpen)
         ManualRiskRemovePendingAt(p);
   }

   if(n == 0)
      return;

   double budget = AccountInfoDouble(ACCOUNT_BALANCE) * g_manualRiskPercent / 100.0;
   uint   now    = GetTickCount();

   // ---- 2. per group: the shared stop S ---------------------------------
   for(int g = 0; g < ArraySize(g_manualRiskGroups); g++)
   {
      string symbol = g_manualRiskGroups[g].symbol;
      bool   isBuy  = g_manualRiskGroups[g].isBuy;
      double V      = g_manualRiskGroups[g].volume;
      g_manualRiskGroups[g].budgetMoney = budget;

      double k        = ManualRiskMoneyPerPriceUnit(symbol);
      double tickSize = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
      double point    = SymbolInfoDouble(symbol, SYMBOL_POINT);
      int    digits   = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
      MqlTick tick;
      if(k <= 0 || tickSize <= 0 || point <= 0 || V <= 0 || budget <= 0)
      {
         g_manualRiskGroups[g].state = "ERROR";
         g_manualRiskGroups[g].note  = "no tick value/size for this symbol";
         continue;
      }
      if(!SymbolInfoTick(symbol, tick) || tick.bid <= 0 || tick.ask <= 0)
      {
         g_manualRiskGroups[g].state = "ERROR";
         g_manualRiskGroups[g].note  = "no live quote for this symbol";
         continue;
      }

      double avg      = g_manualRiskGroups[g].weightedOpen / V;
      double distance = budget / (k * V);
      double S        = isBuy ? avg - distance : avg + distance;
      // Round to the tick on the TIGHTER side, so the risk is <= the budget.
      S = isBuy ? MathCeil(S / tickSize - 1e-9) * tickSize : MathFloor(S / tickSize + 1e-9) * tickSize;
      S = NormalizeDouble(S, digits);

      if(isBuy && S <= 0)
      {
         // The whole position cannot lose the budget even at a zero price.
         g_manualRiskGroups[g].state = "ERROR";
         g_manualRiskGroups[g].note  = "budget is larger than this position can lose - no SL computed";
         continue;
      }

      // The broker's closest allowed stop (stops level / freeze level, plus
      // one point so the stop is strictly outside it).
      long   stopsLevel  = SymbolInfoInteger(symbol, SYMBOL_TRADE_STOPS_LEVEL);
      long   freezeLevel = SymbolInfoInteger(symbol, SYMBOL_TRADE_FREEZE_LEVEL);
      long   levelPoints = stopsLevel > freezeLevel ? stopsLevel : freezeLevel;
      double gap   = (double)(levelPoints + 1) * point;
      bool   over  = false;
      if(isBuy)
      {
         double limit = tick.bid - gap;
         if(S > limit)
         {
            S = NormalizeDouble(MathFloor(limit / tickSize + 1e-9) * tickSize, digits);
            over = true;
         }
      }
      else
      {
         double limit = tick.ask + gap;
         if(S < limit)
         {
            S = NormalizeDouble(MathCeil(limit / tickSize - 1e-9) * tickSize, digits);
            over = true;
         }
      }
      g_manualRiskGroups[g].sl    = S;
      g_manualRiskGroups[g].state = over ? "OVER_BUDGET" : "OK";
      if(over)
         g_manualRiskGroups[g].note = "already losing more than the budget - SL at the closest level the broker allows";

      // ---- 3. per position in the group ----------------------------------
      double half = tickSize * 0.5;
      double risk = 0;
      bool   anyPending = false;
      for(int j = 0; j < n; j++)
      {
         if(groupOf[j] != g)
            continue;
         ulong  ticket = tickets[j];
         double cur    = slOf[j];
         string var    = ManualRiskTicketVarName(ticket);
         bool   ours   = cur > 0 && GlobalVariableCheck(var) && MathAbs(GlobalVariableGet(var) - cur) < half;

         bool looser  = cur <= 0 || (isBuy ? cur < S - half : cur > S + half);
         bool tighter = cur > 0 && (isBuy ? cur > S + half : cur < S - half);

         bool write = looser;
         // Our own tighter stop follows S both ways -- except while over
         // budget, where S tracks the live price and following it would
         // walk the stop down after a falling market. There, only tighten.
         if(tighter && ours && !over)
            write = true;

         double inForce = write ? S : cur;
         if(inForce > 0)
            risk += volOf[j] * (isBuy ? openOf[j] - inForce : inForce - openOf[j]) * k;

         // An earlier modify that has now landed.
         int pi = ManualRiskFindPending(ticket);
         if(pi >= 0 && MathAbs(cur - g_manualRiskPending[pi].sl) < half)
         {
            ManualRiskRemovePendingAt(pi);
            pi = -1;
         }

         if(!write)
         {
            // Nothing to move. With the virtual switch on, a stop of ours
            // still sitting at the broker (written before the switch went on)
            // is moved into the EA at the same level -- the stop in force
            // does not change, only where it lives.
            if(ours && g_manualRiskVirtual && !PositionSlIsVirtual(ticket) && pi < 0)
               ManualRiskWrite(ticket, cur);
            continue;
         }
         if(pi >= 0 && MathAbs(g_manualRiskPending[pi].sl - S) < half && now - g_manualRiskPending[pi].sentTick < kManualRiskRetryMs)
         {
            anyPending = true;   // same stop already on its way
            continue;
         }

         ManualRiskWrite(ticket, S);
         GlobalVariableSet(var, S);
         if(pi < 0)
         {
            pi = ArraySize(g_manualRiskPending);
            ArrayResize(g_manualRiskPending, pi + 1);
         }
         g_manualRiskPending[pi].ticket   = ticket;
         g_manualRiskPending[pi].sl       = S;
         g_manualRiskPending[pi].sentTick = now;
         anyPending = true;

         string msg = StringFormat("BridgeEA: Manual Risk Guard - %s %s #%I64u SL %s -> %s (group %.2f lots, avg %s, budget %.2f)",
                                   symbol, isBuy ? "BUY" : "SELL", ticket,
                                   DoubleToString(cur, digits), DoubleToString(S, digits),
                                   V, DoubleToString(avg, digits), budget);
         if(over)
            LogWarn(msg + " - OVER BUDGET, SL at the closest allowed level");
         else
            LogInfo(msg);
      }
      g_manualRiskGroups[g].riskMoney = risk;
      if(anyPending && !over)
         g_manualRiskGroups[g].state = "PENDING";
   }
}

// Drops the per-ticket "this module wrote it" markers for positions that no
// longer exist, so terminal globals don't accumulate across sessions.
void ManualRiskPruneTicketVars()
{
   string prefix = ManualRiskTicketVarPrefix();
   int prefixLen = StringLen(prefix);
   for(int i = GlobalVariablesTotal() - 1; i >= 0; i--)
   {
      string name = GlobalVariableName(i);
      if(StringSubstr(name, 0, prefixLen) != prefix)
         continue;
      ulong ticket = (ulong)StringToInteger(StringSubstr(name, prefixLen));
      if(ticket == 0 || !PositionSelectByTicket(ticket))
         GlobalVariableDel(name);
   }
}

// BASKET_STATUS's `manualRiskGroups` array body (without brackets), as of
// the last sweep. Empty when the guard is off or nothing is hand-opened.
string BuildManualRiskGroupsJson()
{
   string json = "";
   for(int g = 0; g < ArraySize(g_manualRiskGroups); g++)
   {
      string symbol = g_manualRiskGroups[g].symbol;
      int    digits = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
      double V      = g_manualRiskGroups[g].volume;
      double avg    = V > 0 ? g_manualRiskGroups[g].weightedOpen / V : 0;
      string note   = g_manualRiskGroups[g].note;
      if(StringLen(json) > 0)
         json += ",";
      json += StringFormat(
         "{\"symbol\":\"%s\",\"side\":\"%s\",\"volume\":%s,\"avgEntry\":%s,\"sl\":%s,\"riskMoney\":%s,\"budgetMoney\":%s,\"state\":\"%s\"%s}",
         JsonEscape(symbol),
         g_manualRiskGroups[g].isBuy ? "BUY" : "SELL",
         DoubleToString(V, 2),
         DoubleToString(avg, digits),
         DoubleToString(g_manualRiskGroups[g].sl, digits),
         DoubleToString(g_manualRiskGroups[g].riskMoney, 2),
         DoubleToString(g_manualRiskGroups[g].budgetMoney, 2),
         g_manualRiskGroups[g].state,
         StringLen(note) > 0 ? ",\"note\":\"" + JsonEscape(note) + "\"" : "");
   }
   return json;
}

#endif // MANUAL_RISK_GUARD_MQH
