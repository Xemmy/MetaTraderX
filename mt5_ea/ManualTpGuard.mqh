//+------------------------------------------------------------------+
//| ManualTpGuard.mqh                                                 |
//|                                                                    |
//| Automatic take profit on positions the trader opened BY HAND      |
//| (magic 0 -- MT5 desktop or phone, not this EA, not another EA).    |
//| The TP counterpart of ManualRiskGuard.mqh, built the same way.     |
//|                                                                    |
//| Hand-opened positions are grouped by symbol + side. Every position |
//| in a group gets ONE shared take profit T, measured from the        |
//| group's volume-weighted average entry:                             |
//|                                                                    |
//|   V   = total lots,  avg = volume-weighted open price              |
//|   PIPS   BUY T = avg + X * pip      SELL T = avg - X * pip         |
//|   MONEY  BUY T = avg + M / (k * V)  SELL T = avg - M / (k * V)     |
//|   k   = money per 1.0 price move per lot (profit-side tick value)  |
//|                                                                    |
//| In MONEY mode the whole group makes exactly M at T (the same       |
//| volume-weighted identity ManualRiskGuard.mqh relies on), so adding |
//| lots pulls T closer and closing lots pushes it back out.           |
//| Commission and swap are NOT included. T is rounded to the tick on  |
//| the far side, so the profit is never below the target.             |
//|                                                                    |
//| Rules per position (docs: mt5_ea/README.md, Manual TP Guard):      |
//|   - no TP                              -> set T                    |
//|   - a TP THIS module wrote (tracked in -> moved to T when T moves  |
//|     a terminal GlobalVariable/ticket)                               |
//|   - a TP the trader set by hand        -> kept, always             |
//|   - T already passed, or inside the    -> nothing written; group   |
//|     broker's stops/freeze level           BEYOND_PRICE, retried    |
//|                                           every sweep. A TP next   |
//|                                           to the price would just  |
//|                                           close the trade.         |
//|                                                                    |
//| It only ever writes take profits. It never opens or closes a       |
//| position and never changes a stop loss. Positions adopted by a     |
//| live Rescue Hedge are skipped.                                     |
//|                                                                    |
//| A TRADE_ACTION_SLTP request always carries BOTH sl and tp, and     |
//| ModifySlTpAsync fills the untouched one from the position's        |
//| CURRENT value. When the Manual Risk Guard has an SL modify still   |
//| in flight on the same ticket, the current SL is stale -- sending   |
//| it would revert the guard's new stop. So a TP write re-sends that  |
//| pending SL, and ManualRiskGuard.mqh does the mirror image with a   |
//| pending TP (ManualTpPendingTp).                                    |
//|                                                                    |
//| VIRTUAL. g_manualTpVirtual (SET_EA_CONFIG `manualTpGuard.virtual`) |
//| holds every TP this guard writes inside the EA (VirtualSlTp.mqh) -- |
//| nothing on the broker or the MT5 chart/app -- even with the master |
//| Virtual SL/TP switch off. Switching it on also moves the guard's   |
//| existing broker TPs into the EA at the same level on the next      |
//| sweep. The EA then closes the position itself at the TP.           |
//+------------------------------------------------------------------+
#ifndef MANUAL_TP_GUARD_MQH
#define MANUAL_TP_GUARD_MQH

#include "Logging.mqh"

enum ENUM_MANUAL_TP_MODE
{
   MANUAL_TP_PIPS  = 0,   // Pips from the average entry
   MANUAL_TP_MONEY = 1    // Group profit in account currency
};

// Hard bounds, applied to the inputs in OnInit, to every SET_EA_CONFIG write
// and to a restored snapshot. Usability bounds, not safety ones: a take
// profit can only ever close a trade in profit.
const double kManualTpMinPips  = 0.1;
const double kManualTpMaxPips  = 10000.0;
const double kManualTpMinMoney = 0.01;
const double kManualTpMaxMoney = 1000000.0;

// Same cadence as the Manual Risk Guard.
const uint kManualTpDirtyIntervalMs    = 1000;
const uint kManualTpBackstopIntervalMs = 5000;
const uint kManualTpRetryMs            = 5000;

// Runtime state, seeded from the inputs in OnInit and settable via
// SET_EA_CONFIG's `manualTpGuard` group. Read these, never the inputs.
bool                g_manualTpEnabled     = false;
bool                g_manualTpEnabledSeed = false;
ENUM_MANUAL_TP_MODE g_manualTpMode        = MANUAL_TP_PIPS;
ENUM_MANUAL_TP_MODE g_manualTpModeSeed    = MANUAL_TP_PIPS;
double              g_manualTpPips        = 20.0;
double              g_manualTpPipsSeed    = 20.0;
double              g_manualTpMoney       = 10.0;
double              g_manualTpMoneySeed   = 10.0;
// Per-guard virtual switch: the TPs this guard writes are held in the EA
// (VirtualSlTp.mqh) instead of at the broker, even while the master Virtual
// SL/TP switch is off. Like the master, it only gates new writes -- a TP
// already held virtually stays virtual when it is switched off.
bool                g_manualTpVirtual     = false;
bool                g_manualTpVirtualSeed = false;

bool   g_manualTpDirty         = true;
uint   g_manualTpLastSweepTick = 0;

// One symbol + side group, as of the last sweep -- what BASKET_STATUS's
// `manualTpGroups` reports.
struct ManualTpGroup
{
   string symbol;
   bool   isBuy;
   double volume;
   double weightedOpen;   // sum of vol_i * open_i
   double tp;             // the shared take profit T (0 when none could be computed)
   double targetMoney;    // group profit if every position closes at T
   int    traderTpCount;  // positions keeping a TP the trader set
   string state;          // OK | PENDING | BEYOND_PRICE | ERROR
   string note;
};
ManualTpGroup g_manualTpGroups[];

// A TP modify sent and not yet seen on the position.
struct ManualTpPendingModify
{
   ulong  ticket;
   double tp;
   double prevTp;     // the TP the position showed when this was sent
   uint   sentTick;
};
ManualTpPendingModify g_manualTpPending[];

//+------------------------------------------------------------------+
double ManualTpClampPips(double pips)
{
   if(pips < kManualTpMinPips) return kManualTpMinPips;
   if(pips > kManualTpMaxPips) return kManualTpMaxPips;
   return pips;
}

double ManualTpClampMoney(double money)
{
   if(money < kManualTpMinMoney) return kManualTpMinMoney;
   if(money > kManualTpMaxMoney) return kManualTpMaxMoney;
   return money;
}

string ManualTpModeName(ENUM_MANUAL_TP_MODE mode)
{
   return mode == MANUAL_TP_MONEY ? "MONEY" : "PIPS";
}

// Wire name -> mode. False for anything else, so a caller can refuse it.
bool ManualTpModeFromName(const string name, ENUM_MANUAL_TP_MODE &mode)
{
   if(name == "PIPS")  { mode = MANUAL_TP_PIPS;  return true; }
   if(name == "MONEY") { mode = MANUAL_TP_MONEY; return true; }
   return false;
}

// The one place this guard writes a take profit. Carries the Manual Risk
// Guard's in-flight SL, if any, so this request does not put the position's
// stale SL back. With g_manualTpVirtual on, the TP is forced virtual
// (VirtualSlTp.mqh, via ModifySlTpAsyncVirtual) while the carried SL still goes wherever its own field
// lives -- the router splits the request per field.
void ManualTpWrite(ulong ticket, double tp)
{
   double pendingSl = 0;
   if(ManualRiskPendingSl(ticket, pendingSl))
      ModifySlTpAsyncVirtual(ticket, pendingSl, true, tp, true, false, g_manualTpVirtual);
   else
      ModifySlTpAsyncVirtual(ticket, 0, false, tp, true, false, g_manualTpVirtual);
}

// Called from OnTradeTransaction on every deal and position change: cheap,
// just a flag. The sweep itself runs from OnTimer.
void ManualTpGuardMarkDirty()
{
   g_manualTpDirty = true;
}

// Terminal GlobalVariable remembering the TP this module last wrote to a
// ticket, so a restarted EA still tells its own TP apart from the trader's.
string ManualTpTicketVarName(ulong ticket)
{
   return StringFormat("MTX_MTG_%I64d_%I64u", (long)AccountInfoInteger(ACCOUNT_LOGIN), ticket);
}

string ManualTpTicketVarPrefix()
{
   return StringFormat("MTX_MTG_%I64d_", (long)AccountInfoInteger(ACCOUNT_LOGIN));
}

int ManualTpFindPending(ulong ticket)
{
   for(int i = 0; i < ArraySize(g_manualTpPending); i++)
      if(g_manualTpPending[i].ticket == ticket)
         return i;
   return -1;
}

// The TP this module has in flight on a ticket, if any. ManualRiskGuard.mqh
// reads it so its SL modify does not revert a TP that has not landed yet.
bool ManualTpPendingTp(ulong ticket, double &tp)
{
   int i = ManualTpFindPending(ticket);
   if(i < 0)
      return false;
   tp = g_manualTpPending[i].tp;
   return true;
}

void ManualTpRemovePendingAt(int idx)
{
   int last = ArraySize(g_manualTpPending) - 1;
   if(idx < 0 || idx > last)
      return;
   if(idx != last)
      g_manualTpPending[idx] = g_manualTpPending[last];
   ArrayResize(g_manualTpPending, last);
}

int ManualTpFindGroup(const string symbol, bool isBuy)
{
   for(int i = 0; i < ArraySize(g_manualTpGroups); i++)
      if(g_manualTpGroups[i].symbol == symbol && g_manualTpGroups[i].isBuy == isBuy)
         return i;
   return -1;
}

// Money per 1.0 price move per 1.0 lot on the PROFIT side -- the tick value
// that applies when a take profit is hit (differs from the loss side on
// cross pairs).
double ManualTpMoneyPerPriceUnit(const string symbol)
{
   double tickSize  = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
   double tickValue = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE_PROFIT);
   if(tickValue <= 0)
      tickValue = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE);
   if(tickSize <= 0 || tickValue <= 0)
      return 0;
   return tickValue / tickSize;
}

//+------------------------------------------------------------------+
//| OnTimer entry point. Runs right after ManualRiskGuardOnTimer, so  |
//| an SL the risk guard just sent is already in its pending table.   |
//+------------------------------------------------------------------+
void ManualTpGuardOnTimer()
{
   if(!g_manualTpEnabled)
      return;
   uint now = GetTickCount();
   uint since = now - g_manualTpLastSweepTick;
   bool due = (g_manualTpDirty && since >= kManualTpDirtyIntervalMs) || since >= kManualTpBackstopIntervalMs;
   if(!due)
      return;
   bool backstop = since >= kManualTpBackstopIntervalMs;
   g_manualTpDirty = false;
   g_manualTpLastSweepTick = now;
   ManualTpGuardSweep();
   if(backstop)
      ManualTpPruneTicketVars();
}

// SET_EA_CONFIG / restore entry point. Enabling, or a new mode/value,
// sweeps at once so the change shows on the positions as soon as the app
// sees it confirmed.
void ManualTpGuardApply(bool enabled, ENUM_MANUAL_TP_MODE mode, double pips, double money)
{
   bool wasEnabled = g_manualTpEnabled;
   g_manualTpEnabled = enabled;
   g_manualTpMode    = mode;
   g_manualTpPips    = ManualTpClampPips(pips);
   g_manualTpMoney   = ManualTpClampMoney(money);
   if(!g_manualTpEnabled)
   {
      // TPs already written stay where they are, under the trader's own
      // management again -- exactly as if they had placed them.
      ArrayResize(g_manualTpGroups, 0);
      ArrayResize(g_manualTpPending, 0);
      return;
   }
   if(!wasEnabled)
      LogInfo(StringFormat("BridgeEA: Manual TP Guard enabled - %s", ManualTpTargetText()));
   g_manualTpLastSweepTick = GetTickCount();
   g_manualTpDirty = false;
   ManualTpGuardSweep();
}

string ManualTpTargetText()
{
   if(g_manualTpMode == MANUAL_TP_MONEY)
      return StringFormat("%.2f %s profit per symbol + side", g_manualTpMoney, AccountInfoString(ACCOUNT_CURRENCY));
   return StringFormat("%.1f pips from the average entry", g_manualTpPips);
}

//+------------------------------------------------------------------+
//| The sweep: group, compute T, write take profits.                  |
//+------------------------------------------------------------------+
void ManualTpGuardSweep()
{
   ArrayResize(g_manualTpGroups, 0);
   if(!g_manualTpEnabled)
      return;

   // ---- 1. collect hand-opened positions --------------------------------
   ulong  tickets[];
   int    groupOf[];
   double tpOf[];
   int n = 0;

   int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(PositionGetInteger(POSITION_MAGIC) != 0)
         continue;   // this EA's own trades, or another EA's -- never ours
      if(IsRescueAdoptedTicket(ticket))
         continue;   // a live rescue manages this leg

      string symbol = PositionGetString(POSITION_SYMBOL);
      bool   isBuy  = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY;
      double vol    = PositionGetDouble(POSITION_VOLUME);
      double open   = PositionGetDouble(POSITION_PRICE_OPEN);

      int g = ManualTpFindGroup(symbol, isBuy);
      if(g < 0)
      {
         g = ArraySize(g_manualTpGroups);
         ArrayResize(g_manualTpGroups, g + 1);
         g_manualTpGroups[g].symbol        = symbol;
         g_manualTpGroups[g].isBuy         = isBuy;
         g_manualTpGroups[g].volume        = 0;
         g_manualTpGroups[g].weightedOpen  = 0;
         g_manualTpGroups[g].tp            = 0;
         g_manualTpGroups[g].targetMoney   = 0;
         g_manualTpGroups[g].traderTpCount = 0;
         g_manualTpGroups[g].state         = "OK";
         g_manualTpGroups[g].note          = "";
      }
      g_manualTpGroups[g].volume       += vol;
      g_manualTpGroups[g].weightedOpen += vol * open;

      ArrayResize(tickets, n + 1);
      ArrayResize(groupOf, n + 1);
      ArrayResize(tpOf, n + 1);
      tickets[n] = ticket;
      groupOf[n] = g;
      tpOf[n]    = PositionEffectiveTP(ticket);   // the virtual TP when VirtualSlTp.mqh holds one
      n++;
   }

   // Forget in-flight modifies for positions that are gone.
   for(int p = ArraySize(g_manualTpPending) - 1; p >= 0; p--)
   {
      bool stillOpen = false;
      for(int j = 0; j < n; j++)
         if(tickets[j] == g_manualTpPending[p].ticket) { stillOpen = true; break; }
      if(!stillOpen)
         ManualTpRemovePendingAt(p);
   }

   if(n == 0)
      return;

   uint now = GetTickCount();

   // ---- 2. per group: the shared take profit T --------------------------
   for(int g = 0; g < ArraySize(g_manualTpGroups); g++)
   {
      string symbol = g_manualTpGroups[g].symbol;
      bool   isBuy  = g_manualTpGroups[g].isBuy;
      double V      = g_manualTpGroups[g].volume;

      double k        = ManualTpMoneyPerPriceUnit(symbol);
      double tickSize = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
      double point    = SymbolInfoDouble(symbol, SYMBOL_POINT);
      int    digits   = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
      MqlTick tick;
      if(k <= 0 || tickSize <= 0 || point <= 0 || V <= 0)
      {
         g_manualTpGroups[g].state = "ERROR";
         g_manualTpGroups[g].note  = "no tick value/size for this symbol";
         continue;
      }
      if(!SymbolInfoTick(symbol, tick) || tick.bid <= 0 || tick.ask <= 0)
      {
         g_manualTpGroups[g].state = "ERROR";
         g_manualTpGroups[g].note  = "no live quote for this symbol";
         continue;
      }

      double avg      = g_manualTpGroups[g].weightedOpen / V;
      double distance = g_manualTpMode == MANUAL_TP_MONEY ? g_manualTpMoney / (k * V)
                                                          : g_manualTpPips * PipSize(symbol);
      double T        = isBuy ? avg + distance : avg - distance;
      // Round to the tick on the FAR side, so the profit is >= the target.
      T = isBuy ? MathCeil(T / tickSize - 1e-9) * tickSize : MathFloor(T / tickSize + 1e-9) * tickSize;
      T = NormalizeDouble(T, digits);

      if(!isBuy && T <= 0)
      {
         // A SELL cannot fall below zero -- the target is unreachable.
         g_manualTpGroups[g].state = "ERROR";
         g_manualTpGroups[g].note  = "target is more than this position can make - no TP computed";
         continue;
      }

      g_manualTpGroups[g].tp          = T;
      g_manualTpGroups[g].targetMoney = k * V * MathAbs(T - avg);

      // A TP must sit beyond the broker's stops / freeze level from the
      // closing price (bid for a BUY, ask for a SELL), plus one point.
      long   stopsLevel  = SymbolInfoInteger(symbol, SYMBOL_TRADE_STOPS_LEVEL);
      long   freezeLevel = SymbolInfoInteger(symbol, SYMBOL_TRADE_FREEZE_LEVEL);
      long   levelPoints = stopsLevel > freezeLevel ? stopsLevel : freezeLevel;
      double gap         = (double)(levelPoints + 1) * point;
      bool   beyond      = isBuy ? T < tick.bid + gap : T > tick.ask - gap;

      // ---- 3. per position in the group ----------------------------------
      double half = tickSize * 0.5;
      bool   anyPending = false;
      for(int j = 0; j < n; j++)
      {
         if(groupOf[j] != g)
            continue;
         ulong  ticket = tickets[j];
         double cur    = tpOf[j];
         string var    = ManualTpTicketVarName(ticket);
         bool   ours   = cur > 0 && GlobalVariableCheck(var) && MathAbs(GlobalVariableGet(var) - cur) < half;

         // An earlier modify that has now landed.
         int pi = ManualTpFindPending(ticket);
         if(pi >= 0 && MathAbs(cur - g_manualTpPending[pi].tp) < half)
         {
            ManualTpRemovePendingAt(pi);
            pi = -1;
         }
         // Ours while still in flight: the marker already holds the new T,
         // but the position still shows the value it had when the modify
         // went out. Anything else there now is the trader's.
         if(pi >= 0 && MathAbs(cur - g_manualTpPending[pi].prevTp) < half)
            ours = true;

         if(cur > 0 && !ours)
         {
            g_manualTpGroups[g].traderTpCount++;
            continue;   // the trader's own TP -- always kept
         }
         if(cur > 0 && MathAbs(cur - T) < half)
         {
            // Already at T. With the virtual switch on, a TP of ours still
            // sitting at the broker (written before the switch went on) is
            // moved into the EA at the same level -- nothing about the trade
            // changes except where the level lives.
            if(g_manualTpVirtual && !PositionTpIsVirtual(ticket) && pi < 0)
               ManualTpWrite(ticket, cur);
            continue;
         }
         if(beyond)
            continue;   // nothing writable now; reported below, retried next sweep
         if(pi >= 0 && MathAbs(g_manualTpPending[pi].tp - T) < half && now - g_manualTpPending[pi].sentTick < kManualTpRetryMs)
         {
            anyPending = true;   // same TP already on its way
            continue;
         }

         ManualTpWrite(ticket, T);
         GlobalVariableSet(var, T);
         if(pi < 0)
         {
            pi = ArraySize(g_manualTpPending);
            ArrayResize(g_manualTpPending, pi + 1);
            g_manualTpPending[pi].prevTp = cur;
         }
         // A retry or a re-target keeps the original prevTp: the position
         // still shows the value it had before the first send.
         g_manualTpPending[pi].ticket   = ticket;
         g_manualTpPending[pi].tp       = T;
         g_manualTpPending[pi].sentTick = now;
         anyPending = true;

         LogInfo(StringFormat("BridgeEA: Manual TP Guard - %s %s #%I64u TP %s -> %s (group %.2f lots, avg %s, %s)",
                              symbol, isBuy ? "BUY" : "SELL", ticket,
                              DoubleToString(cur, digits), DoubleToString(T, digits),
                              V, DoubleToString(avg, digits), ManualTpTargetText()));
      }

      if(beyond)
      {
         g_manualTpGroups[g].state = "BEYOND_PRICE";
         g_manualTpGroups[g].note  = "price is already past the target - no TP set until it is back inside";
      }
      else if(anyPending)
         g_manualTpGroups[g].state = "PENDING";
   }
}

// Drops the per-ticket "this module wrote it" markers for positions that no
// longer exist, so terminal globals don't accumulate across sessions.
void ManualTpPruneTicketVars()
{
   string prefix = ManualTpTicketVarPrefix();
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

// BASKET_STATUS's `manualTpGroups` array body (without brackets), as of the
// last sweep. Empty when the guard is off or nothing is hand-opened.
string BuildManualTpGroupsJson()
{
   string json = "";
   for(int g = 0; g < ArraySize(g_manualTpGroups); g++)
   {
      string symbol = g_manualTpGroups[g].symbol;
      int    digits = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
      double V      = g_manualTpGroups[g].volume;
      double avg    = V > 0 ? g_manualTpGroups[g].weightedOpen / V : 0;
      string note   = g_manualTpGroups[g].note;
      if(StringLen(json) > 0)
         json += ",";
      json += StringFormat(
         "{\"symbol\":\"%s\",\"side\":\"%s\",\"volume\":%s,\"avgEntry\":%s,\"tp\":%s,\"targetMoney\":%s,\"traderTpCount\":%d,\"state\":\"%s\"%s}",
         JsonEscape(symbol),
         g_manualTpGroups[g].isBuy ? "BUY" : "SELL",
         DoubleToString(V, 2),
         DoubleToString(avg, digits),
         DoubleToString(g_manualTpGroups[g].tp, digits),
         DoubleToString(g_manualTpGroups[g].targetMoney, 2),
         g_manualTpGroups[g].traderTpCount,
         g_manualTpGroups[g].state,
         StringLen(note) > 0 ? ",\"note\":\"" + JsonEscape(note) + "\"" : "");
   }
   return json;
}

#endif // MANUAL_TP_GUARD_MQH
