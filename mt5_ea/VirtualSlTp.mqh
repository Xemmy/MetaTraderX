//+------------------------------------------------------------------+
//| VirtualSlTp.mqh                                                   |
//|                                                                    |
//| Virtual stop loss / take profit: the levels live INSIDE the EA and |
//| are never sent to the broker.                                      |
//|                                                                    |
//| Why: a broker-side SL/TP is drawn on the MT5 chart, and every move |
//| of it (Manual Risk/TP Guard, FIBL, breakeven, trail, Chandelier,   |
//| a MODIFY_SL_TP from the app) is a modify request on the trade      |
//| server. A prop-firm account does not want that footprint. While    |
//| enabled, those writes land in this module's table instead, and the |
//| EA closes the position itself when price reaches a level.          |
//|                                                                    |
//| SCOPE. Positions opened by hand (magic 0) and the A/B/C legs of an |
//| app EXECUTE_ORDER (IsTrancheMagic). Grid, Z-VWAP, Profit Cycle,    |
//| Rescue and kill-switch legs are NOT in scope and keep their        |
//| broker-side stops: the rescue/kill-switch hedges in particular     |
//| exist to be a stop that survives the EA.                           |
//|                                                                    |
//| HOW IT FITS IN                                                     |
//|   - ModifySlTpAsync (BridgeEA.mq5) is the one place a position's   |
//|     SL/TP reaches the broker. It asks VirtualSlTpRoute first; an   |
//|     in-scope ticket is written to the table and the call ends      |
//|     there. Every caller (guards, trail, breakeven, FIBL, the app)  |
//|     becomes virtual without being touched.                         |
//|   - Everything that READS a position's stop to decide something    |
//|     uses PositionEffectiveSL/TP, which prefers the virtual level.  |
//|   - SendTrancheAsync sends the entry with no SL/TP and registers   |
//|     them as a pending entry keyed by the leg's magic; the entry    |
//|     deal binds them to the new position (VirtualSlTpBindFill).     |
//|   - VirtualSlTpCheck runs from OnTimer and OnTick, compares each   |
//|     level with the live quote and closes via ClosePositionAsync.   |
//|                                                                    |
//| PER-GUARD SWITCHES. Besides the master switch, the Manual Risk     |
//| Guard and the Manual TP Guard each carry their own `virtual`       |
//| switch, passed to ModifySlTpAsyncVirtual as a per-field force.     |
//| With the master off, only that guard's field goes virtual -- e.g.  |
//| the TP guard's take profit is held here while the stop stays       |
//| broker-side.                                                       |
//| The master on makes every in-scope write virtual regardless.       |
//|                                                                    |
//| THE SWITCHES ONLY GATE CREATING LEVELS. A level already held keeps |
//| being enforced after its switch goes off, and a FIELD that holds   |
//| one keeps routing here, so switching off can never strip the       |
//| protection from a trade that is open. Routing is per field: a      |
//| virtual TP does not pull a later broker SL write into the table.   |
//|                                                                    |
//| COSTS (the app says these when enabling):                          |
//|   - With no broker-side stop a position has NO stop while the MT5  |
//|     terminal or the VPS is down.                                   |
//|   - A virtual stop closes at market, so a gap can fill worse than  |
//|     a resting broker stop would have.                              |
//|   - A position that already carries a broker SL/TP keeps it until  |
//|     a level on it is edited; that edit moves the field here and    |
//|     clears the broker's copy (otherwise two stops would coexist).  |
//|                                                                    |
//| Levels survive an EA restart in terminal GlobalVariables, one per  |
//| ticket and field (the same mechanism ManualTpGuard.mqh uses).      |
//+------------------------------------------------------------------+
#ifndef VIRTUAL_SL_TP_MQH
#define VIRTUAL_SL_TP_MQH

#include "Logging.mqh"

// A close request still unfilled this long after it was sent is sent again
// (requote, market closed, a lost async request). Only while the level is
// still touched.
const uint kVirtualCloseRetryMs = 2000;
// How long a registered entry level waits for its fill deal before it is
// dropped (a refused order never fills), and how long a "closed by a virtual
// level" note is kept for OnTradeTransaction to read.
const uint kVirtualPendingEntryTtlMs = 60000;
const uint kVirtualCloseNoteTtlMs    = 60000;

// Runtime state, seeded from the input in OnInit and settable via
// SET_EA_CONFIG's `virtualSlTp` group. Read these, never the input.
bool g_virtualSlTpEnabled     = false;
bool g_virtualSlTpEnabledSeed = false;

// One position's virtual levels. sl / tp of 0 mean "none held here" -- the
// broker's own value (if any) applies to that field.
struct VirtualLevel
{
   ulong  ticket;
   double sl;
   double tp;
   uint   closeSentTick;   // 0 until a close has been sent
};
VirtualLevel g_virtualLevels[];

// Levels registered at order submit, waiting for the entry deal. Keyed by the
// leg's magic (unique per tranche group + tranche); a tranche split into
// several same-magic orders binds every piece, so an entry is not consumed by
// its first fill -- it expires instead.
struct VirtualPendingEntry
{
   long   magic;
   double sl;
   double tp;
   uint   addedTick;
};
VirtualPendingEntry g_virtualPendingEntries[];

// "Closed by a virtual level" notes, so OnTradeTransaction can tell a virtual
// TP from a manual close (FIBL arms on tranche A's take profit).
struct VirtualCloseNote
{
   ulong  ticket;
   bool   isTp;
   uint   sentTick;
};
VirtualCloseNote g_virtualCloseNotes[];

//+------------------------------------------------------------------+
// GlobalVariable names. The login is part of the name so two accounts on one
// terminal never read each other's levels.
string VirtualSlVarPrefix()
{
   return StringFormat("MTX_VSL_%I64d_", (long)AccountInfoInteger(ACCOUNT_LOGIN));
}

string VirtualTpVarPrefix()
{
   return StringFormat("MTX_VTP_%I64d_", (long)AccountInfoInteger(ACCOUNT_LOGIN));
}

string VirtualSlVarName(ulong ticket)
{
   return VirtualSlVarPrefix() + StringFormat("%I64u", ticket);
}

string VirtualTpVarName(ulong ticket)
{
   return VirtualTpVarPrefix() + StringFormat("%I64u", ticket);
}

int VirtualFind(ulong ticket)
{
   for(int i = 0; i < ArraySize(g_virtualLevels); i++)
      if(g_virtualLevels[i].ticket == ticket)
         return i;
   return -1;
}

// Writes (or deletes, for 0) one ticket's two GlobalVariables.
void VirtualPersist(ulong ticket, double sl, double tp)
{
   string slVar = VirtualSlVarName(ticket);
   string tpVar = VirtualTpVarName(ticket);
   if(sl > 0)
      GlobalVariableSet(slVar, sl);
   else if(GlobalVariableCheck(slVar))
      GlobalVariableDel(slVar);
   if(tp > 0)
      GlobalVariableSet(tpVar, tp);
   else if(GlobalVariableCheck(tpVar))
      GlobalVariableDel(tpVar);
}

void VirtualRemoveAt(int idx)
{
   int n = ArraySize(g_virtualLevels);
   if(idx < 0 || idx >= n)
      return;
   VirtualPersist(g_virtualLevels[idx].ticket, 0, 0);
   for(int i = idx; i < n - 1; i++)
      g_virtualLevels[i] = g_virtualLevels[i + 1];
   ArrayResize(g_virtualLevels, n - 1);
}

//+------------------------------------------------------------------+
// True when `ticket` is a position this module may hold levels for. The
// position must be selectable.
bool VirtualSlTpInScope(ulong ticket)
{
   if(!PositionSelectByTicket(ticket))
      return false;
   long magic = (long)PositionGetInteger(POSITION_MAGIC);
   if(magic == 0)
      return true;
   return IsTrancheMagic(magic);
}

// The stop / take profit currently in force for `ticket`: the virtual level
// when this module holds one, else the broker's. The position must already be
// selected (every caller has just read other POSITION_* fields).
double PositionEffectiveSL(ulong ticket)
{
   int i = VirtualFind(ticket);
   if(i >= 0 && g_virtualLevels[i].sl > 0)
      return g_virtualLevels[i].sl;
   return PositionGetDouble(POSITION_SL);
}

double PositionEffectiveTP(ulong ticket)
{
   int i = VirtualFind(ticket);
   if(i >= 0 && g_virtualLevels[i].tp > 0)
      return g_virtualLevels[i].tp;
   return PositionGetDouble(POSITION_TP);
}

bool PositionSlIsVirtual(ulong ticket)
{
   int i = VirtualFind(ticket);
   return i >= 0 && g_virtualLevels[i].sl > 0;
}

bool PositionTpIsVirtual(ulong ticket)
{
   int i = VirtualFind(ticket);
   return i >= 0 && g_virtualLevels[i].tp > 0;
}

// BASKET_STATUS position fields: present only when true, so an absent key
// reads as "broker-side" on the app and on an older EA build alike.
string VirtualFlagsJson(ulong ticket)
{
   string out = "";
   if(PositionSlIsVirtual(ticket))
      out += ",\"slVirtual\":true";
   if(PositionTpIsVirtual(ticket))
      out += ",\"tpVirtual\":true";
   return out;
}

//+------------------------------------------------------------------+
// ModifySlTpAsync's first stop. Returns true when the request was handled
// here (the caller must NOT send it to the broker), false to let the broker
// path run unchanged.
//
// Routing is decided PER FIELD. A field that is being set lands in the table
// when the ticket is in scope AND one of:
//   - the master switch is on (g_virtualSlTpEnabled),
//   - the caller forces it (`virtualSL` / `virtualTP` -- the Manual Risk / TP
//     Guards pass their own per-guard switch here),
//   - that field already holds a virtual level (a field that went virtual
//     stays virtual even after every switch goes off, so a later edit never
//     splits its stop between two places).
// Every other field goes to the broker. So a guard can keep its TP virtual
// while the other guard's SL stays broker-side on the same position.
//
// A value of 0 (or less) clears that field's virtual level. A 0 on a field
// that holds no virtual level is a request to clear the BROKER's level -- it
// is never made virtual, so it goes to the broker like any other broker field.
bool VirtualSlTpRoute(ulong ticket, double newSL, bool setSL, double newTP, bool setTP,
                      bool virtualSL, bool virtualTP)
{
   int  idx    = VirtualFind(ticket);
   bool slHeld = idx >= 0 && g_virtualLevels[idx].sl > 0;
   bool tpHeld = idx >= 0 && g_virtualLevels[idx].tp > 0;
   bool slRoutes = setSL && (slHeld || ((g_virtualSlTpEnabled || virtualSL) && newSL > 0));
   bool tpRoutes = setTP && (tpHeld || ((g_virtualSlTpEnabled || virtualTP) && newTP > 0));
   if(!slRoutes && !tpRoutes)
      return false;
   if(!VirtualSlTpInScope(ticket))
      return false;

   string symbol = PositionGetString(POSITION_SYMBOL);
   double point  = SymbolInfoDouble(symbol, SYMBOL_POINT);
   double brokerSL = PositionGetDouble(POSITION_SL);
   double brokerTP = PositionGetDouble(POSITION_TP);

   double sl = (idx >= 0) ? g_virtualLevels[idx].sl : 0;
   double tp = (idx >= 0) ? g_virtualLevels[idx].tp : 0;
   double oldSl = sl;
   double oldTp = tp;
   if(slRoutes)
      sl = (newSL > 0) ? NormalizePrice(symbol, newSL) : 0;
   if(tpRoutes)
      tp = (newTP > 0) ? NormalizePrice(symbol, newTP) : 0;

   bool changed = (MathAbs(sl - oldSl) >= point) || (MathAbs(tp - oldTp) >= point);

   if(idx < 0)
   {
      idx = ArraySize(g_virtualLevels);
      ArrayResize(g_virtualLevels, idx + 1);
      g_virtualLevels[idx].ticket        = ticket;
      g_virtualLevels[idx].closeSentTick = 0;
   }
   g_virtualLevels[idx].sl = sl;
   g_virtualLevels[idx].tp = tp;

   if(changed)
      VirtualPersist(ticket, sl, tp);

   // Table first, broker second: if the trade server is slow, the position is
   // at worst briefly doubly protected, never bare. One broker request carries
   // both halves: a field routed here (to a level, or to 0 = "no stop") must
   // vanish from the broker, or the old broker value would live on beside it;
   // a field NOT routed here is the caller's broker write, sent as asked.
   bool   brokerSetSl = slRoutes ? brokerSL != 0 : setSL;
   bool   brokerSetTp = tpRoutes ? brokerTP != 0 : setTP;
   double brokerSlVal = slRoutes ? 0 : newSL;
   double brokerTpVal = tpRoutes ? 0 : newTP;
   if(brokerSetSl || brokerSetTp)
      BrokerModifySlTpAsync(ticket, brokerSlVal, brokerSetSl, brokerTpVal, brokerSetTp);

   // A table row holding nothing is dead weight.
   if(sl <= 0 && tp <= 0)
      VirtualRemoveAt(idx);
   return true;
}

//+------------------------------------------------------------------+
// Registers the levels a tranche order will carry, at submit time.
void VirtualSlTpRegisterEntry(long magic, double sl, double tp)
{
   int n = ArraySize(g_virtualPendingEntries);
   for(int i = 0; i < n; i++)
   {
      if(g_virtualPendingEntries[i].magic == magic)
      {
         g_virtualPendingEntries[i].sl        = sl;
         g_virtualPendingEntries[i].tp        = tp;
         g_virtualPendingEntries[i].addedTick = GetTickCount();
         return;
      }
   }
   ArrayResize(g_virtualPendingEntries, n + 1);
   g_virtualPendingEntries[n].magic     = magic;
   g_virtualPendingEntries[n].sl        = sl;
   g_virtualPendingEntries[n].tp        = tp;
   g_virtualPendingEntries[n].addedTick = GetTickCount();
}

// Entry deal: gives the new position the levels registered for its magic.
// A position that already holds a level is left alone.
void VirtualSlTpBindFill(ulong positionId, long magic)
{
   if(VirtualFind(positionId) >= 0)
      return;
   for(int i = 0; i < ArraySize(g_virtualPendingEntries); i++)
   {
      if(g_virtualPendingEntries[i].magic != magic)
         continue;
      double sl = g_virtualPendingEntries[i].sl;
      double tp = g_virtualPendingEntries[i].tp;
      if(sl <= 0 && tp <= 0)
         return;
      int idx = ArraySize(g_virtualLevels);
      ArrayResize(g_virtualLevels, idx + 1);
      g_virtualLevels[idx].ticket        = positionId;
      g_virtualLevels[idx].sl            = sl;
      g_virtualLevels[idx].tp            = tp;
      g_virtualLevels[idx].closeSentTick = 0;
      VirtualPersist(positionId, sl, tp);
      return;
   }
}

// Timer-side fallback for the same bind: a fill whose deal event was missed
// (or handled before the entry was registered) still picks its levels up.
// Cheap -- loops the pending entries, and only walks positions while one is
// registered.
void VirtualSlTpBindPending()
{
   if(ArraySize(g_virtualPendingEntries) == 0)
      return;
   uint now = GetTickCount();
   for(int p = PositionsTotal() - 1; p >= 0; p--)
   {
      ulong ticket = PositionGetTicket(p);
      if(ticket == 0 || VirtualFind(ticket) >= 0)
         continue;
      VirtualSlTpBindFill(ticket, (long)PositionGetInteger(POSITION_MAGIC));
   }
   for(int i = ArraySize(g_virtualPendingEntries) - 1; i >= 0; i--)
   {
      if(now - g_virtualPendingEntries[i].addedTick < kVirtualPendingEntryTtlMs)
         continue;
      int n = ArraySize(g_virtualPendingEntries);
      for(int j = i; j < n - 1; j++)
         g_virtualPendingEntries[j] = g_virtualPendingEntries[j + 1];
      ArrayResize(g_virtualPendingEntries, n - 1);
   }
}

//+------------------------------------------------------------------+
void VirtualNoteClose(ulong ticket, bool isTp)
{
   int n = ArraySize(g_virtualCloseNotes);
   uint now = GetTickCount();
   for(int i = 0; i < n; i++)
   {
      if(g_virtualCloseNotes[i].ticket == ticket)
      {
         g_virtualCloseNotes[i].isTp     = isTp;
         g_virtualCloseNotes[i].sentTick = now;
         return;
      }
   }
   ArrayResize(g_virtualCloseNotes, n + 1);
   g_virtualCloseNotes[n].ticket   = ticket;
   g_virtualCloseNotes[n].isTp     = isTp;
   g_virtualCloseNotes[n].sentTick = now;
}

// True when the position's close was sent by a virtual TAKE PROFIT. Read by
// OnTradeTransaction: a virtual TP carries no DEAL_REASON_TP, and tranche A's
// take profit is what arms FIBL.
bool VirtualClosedByTp(ulong ticket)
{
   for(int i = 0; i < ArraySize(g_virtualCloseNotes); i++)
      if(g_virtualCloseNotes[i].ticket == ticket)
         return g_virtualCloseNotes[i].isTp;
   return false;
}

void VirtualPruneCloseNotes()
{
   uint now = GetTickCount();
   for(int i = ArraySize(g_virtualCloseNotes) - 1; i >= 0; i--)
   {
      if(now - g_virtualCloseNotes[i].sentTick < kVirtualCloseNoteTtlMs)
         continue;
      int n = ArraySize(g_virtualCloseNotes);
      for(int j = i; j < n - 1; j++)
         g_virtualCloseNotes[j] = g_virtualCloseNotes[j + 1];
      ArrayResize(g_virtualCloseNotes, n - 1);
   }
}

//+------------------------------------------------------------------+
// The enforcement pass: compares every held level with the live quote and
// closes a position whose level has been reached. Called from OnTimer (100 ms,
// every symbol) and from OnTick.
//
// A BUY closes on the bid and a SELL on the ask -- the side the close actually
// fills on -- so a level is never "reached" on a price the position could not
// exit at. SL wins if both are somehow touched.
void VirtualSlTpCheck()
{
   int n = ArraySize(g_virtualLevels);
   if(n == 0)
      return;
   uint now = GetTickCount();

   for(int i = n - 1; i >= 0; i--)
   {
      ulong ticket = g_virtualLevels[i].ticket;
      if(!PositionSelectByTicket(ticket))
      {
         // Closed -- by us, by hand, or by the broker. Nothing left to guard.
         VirtualRemoveAt(i);
         continue;
      }

      string symbol = PositionGetString(POSITION_SYMBOL);
      bool   isBuy  = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
      double bid    = SymbolInfoDouble(symbol, SYMBOL_BID);
      double ask    = SymbolInfoDouble(symbol, SYMBOL_ASK);
      if(bid <= 0 || ask <= 0)
         continue;   // no usable quote -- never act on a missing price

      double px = isBuy ? bid : ask;
      double sl = g_virtualLevels[i].sl;
      double tp = g_virtualLevels[i].tp;
      bool slHit = sl > 0 && (isBuy ? px <= sl : px >= sl);
      bool tpHit = !slHit && tp > 0 && (isBuy ? px >= tp : px <= tp);
      if(!slHit && !tpHit)
         continue;

      if(g_virtualLevels[i].closeSentTick != 0 && now - g_virtualLevels[i].closeSentTick < kVirtualCloseRetryMs)
         continue;   // a close is already on its way

      bool firstSend = (g_virtualLevels[i].closeSentTick == 0);
      g_virtualLevels[i].closeSentTick = now;
      VirtualNoteClose(ticket, tpHit);
      if(firstSend)
         LogInfo(StringFormat("BridgeEA: virtual %s hit on #%I64u %s %s - level %s, price %s - closing",
                     slHit ? "SL" : "TP", ticket, isBuy ? "BUY" : "SELL", symbol,
                     DoubleToString(slHit ? sl : tp, (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS)),
                     DoubleToString(px, (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS))));
      if(!ClosePositionAsync(ticket))
         LogWarn(StringFormat("BridgeEA: virtual %s close for #%I64u was not submitted - retrying in %d ms",
                     slHit ? "SL" : "TP", ticket, (int)kVirtualCloseRetryMs));
   }
}

//+------------------------------------------------------------------+
// Drops GlobalVariables whose position is gone (a close while the EA was not
// running, an account change). Backstop only -- the check loop removes a
// level the moment its position disappears.
void VirtualSlTpPruneVars()
{
   VirtualPruneCloseNotes();
   for(int pass = 0; pass < 2; pass++)
   {
      string prefix = (pass == 0) ? VirtualSlVarPrefix() : VirtualTpVarPrefix();
      int plen = StringLen(prefix);
      for(int i = GlobalVariablesTotal() - 1; i >= 0; i--)
      {
         string name = GlobalVariableName(i);
         if(StringFind(name, prefix) != 0)
            continue;
         ulong ticket = (ulong)StringToInteger(StringSubstr(name, plen));
         if(VirtualFind(ticket) >= 0)
            continue;
         if(!PositionSelectByTicket(ticket))
            GlobalVariableDel(name);
      }
   }
}

// OnInit: rebuilds the table from the GlobalVariables of positions that are
// still open, so a restart or recompile never leaves a virtual-stop position
// unguarded.
void VirtualSlTpRestore()
{
   ArrayResize(g_virtualLevels, 0);
   int restored = 0;
   for(int pass = 0; pass < 2; pass++)
   {
      string prefix = (pass == 0) ? VirtualSlVarPrefix() : VirtualTpVarPrefix();
      int plen = StringLen(prefix);
      for(int i = GlobalVariablesTotal() - 1; i >= 0; i--)
      {
         string name = GlobalVariableName(i);
         if(StringFind(name, prefix) != 0)
            continue;
         ulong ticket = (ulong)StringToInteger(StringSubstr(name, plen));
         if(ticket == 0)
            continue;
         if(!PositionSelectByTicket(ticket))
         {
            GlobalVariableDel(name);
            continue;
         }
         double value = GlobalVariableGet(name);
         if(value <= 0)
            continue;
         int idx = VirtualFind(ticket);
         if(idx < 0)
         {
            idx = ArraySize(g_virtualLevels);
            ArrayResize(g_virtualLevels, idx + 1);
            g_virtualLevels[idx].ticket        = ticket;
            g_virtualLevels[idx].sl            = 0;
            g_virtualLevels[idx].tp            = 0;
            g_virtualLevels[idx].closeSentTick = 0;
            restored++;
         }
         if(pass == 0)
            g_virtualLevels[idx].sl = value;
         else
            g_virtualLevels[idx].tp = value;
      }
   }
   if(restored > 0)
      LogInfo(StringFormat("BridgeEA: restored virtual SL/TP for %d open position(s)", restored));
}

// SET_EA_CONFIG / restore entry point. Never touches levels already held --
// see the header: the switch only gates new ones.
void VirtualSlTpApply(bool enabled)
{
   g_virtualSlTpEnabled = enabled;
}

#endif
