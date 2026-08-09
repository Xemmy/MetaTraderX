//+------------------------------------------------------------------+
//|                                                 BasketManager.mqh |
//|                                          Trade Manager Ecosystem |
//+------------------------------------------------------------------+
//
// Basket & Execution Control Tools for BridgeEA.mq5: one-shot commands
// (CANCEL_PENDINGS, CLOSE_ALL, NUKE_ALL, SCALE_OUT) plus standing rules
// evaluated every OnTimer tick (SET_BASKET_TARGET, SET_BASKET_EQUITY_TRAIL,
// SET_TIME_EXIT_RULE). Every action here is scoped to IsOurMagic() -- this
// EA only ever touches positions/orders carrying one of its own magic
// numbers, never the whole account, matching the scoping rule the rest of
// BridgeEA.mq5 already follows (CLOSE_POSITION, GlobalBreakevenManager,
// BASKET_STATUS).
//
// FLIP_BASKET from the original design doc is intentionally NOT implemented
// here -- reversing a basket means opening new positions on the other side,
// which needs its own SL/sizing rule that hasn't been specified yet. Deferred
// until that's nailed down.
//
// Wire format (matches vps_bridge/src/schemas/basketControl.schema.ts):
//   {"type":"CANCEL_PENDINGS","payload":{}}
//   {"type":"CLOSE_ALL","payload":{}}
//   {"type":"NUKE_ALL","payload":{}}
//   {"type":"REVERSE_ALL","payload":{}}
//   {"type":"PANIC_BREAKEVEN","payload":{}}
//   {"type":"SET_BASKET_TARGET","payload":{"enabled":true,"targetMoney":100}}
//   {"type":"SET_BASKET_EQUITY_TRAIL","payload":{"enabled":true,"trailMoney":30}}
//   {"type":"SCALE_OUT","payload":{"percent":50}}
//   {"type":"SET_TIME_EXIT_RULE","payload":{"enabled":true,"maxMinutesOpen":240}}
//   {"type":"MODIFY_SL_TP","payload":{"ticket":123456,"sl":1.2345,"tp":1.2400}}
//   {"type":"MODIFY_SL_TP","payload":{"orderId":"abc-123","sl":1.2345}}
//   {"type":"MODIFY_SL_TP","payload":{"slPips":20,"tpPips":40}}
//   {"type":"MODIFY_SL_TP","payload":{"ticket":123456,"mode":"pips","sl":20,"tp":40}}
//   {"type":"MODIFY_SL_TP","payload":{"ticket":123456,"mode":"price","sl":1.2345,"applyToAll":true}}
//
// MODIFY_SL_TP has three mutually exclusive scopes, picked by which fields
// are present (never more than one of ticket/orderId):
//   - ticket:  one position (or, with applyToAll:true, every position this
//              EA owns on that ticket's OWN symbol -- "the active
//              magic-number/symbol group" instead of a single ticket).
//   - orderId: every leg of one grid deploy or tranche group.
//   - neither: every position this EA owns, any symbol (applyToAll is
//              implicit/redundant here, since this scope is already "all").
//
// Independently of scope, `mode` picks how sl/tp are interpreted:
//   - "price" (default when sl/tp are given without slPips/tpPips): sl/tp
//     are absolute prices, rounded via NormalizeDouble(price, _Digits).
//     Meaningful for a single ticket or one orderId group (shared symbol);
//     for applyToAll/the account-wide scope it's applied identically raw
//     to every matched position, so only sensible when they share a symbol.
//   - "pips" (default when slPips/tpPips are given): sl/tp (or the legacy
//     slPips/tpPips names, which take priority when present) are a pips
//     distance from EACH targeted position's OWN entry price, applied on
//     the correct side for that position's direction -- an absolute price
//     can't generalize across positions on different symbols/directions,
//     so this is the only mode multi-symbol account-wide edits should use.
// Never touches positions on other MT5 terminals/accounts -- there is no
// broadcast scope for this command (see vps_bridge/src/relay.ts).
//
// Relies on helpers already defined in BridgeEA.mq5: JsonExtract*, IsOurMagic,
// ClosePositionAsync, ModifySlTpAsync, ResolveOrderIdForMagic, PipSize,
// NormalizePrice, NormalizeVolume, GetFillingMode, GetPositionCommission,
// RecordPendingCloseSubmit, InpSlippagePips, PipsToPoints, EALog
// (InpProductionMode-gated diagnostic logging -- MODIFY_SL_TP's confirmation
// logs go through it since a mobile chart SL/TP drag can fire this command
// rapidly and repeatedly while the user is actively dragging). MQL5 resolves
// calls across the whole compiled module, so declaration order between this
// file and BridgeEA.mq5 does not matter.
//
#ifndef BASKET_MANAGER_MQH
#define BASKET_MANAGER_MQH

input group "=== Basket & Execution Control ==="
input bool   InpBasketTargetEnabledDefault      = false; // arm SET_BASKET_TARGET at startup
input double InpBasketTargetMoneyDefault        = 100.0; // default target (account currency), overridden by SET_BASKET_TARGET
input bool   InpBasketEquityTrailEnabledDefault = false; // arm SET_BASKET_EQUITY_TRAIL at startup
input double InpBasketEquityTrailMoneyDefault   = 30.0;  // default trail distance (account currency)
input bool   InpTimeExitEnabledDefault          = false; // arm SET_TIME_EXIT_RULE at startup
input int    InpTimeExitMaxMinutesDefault       = 240;   // default max age before force-close

//+------------------------------------------------------------------+
//| Shared basket-wide floating profit sum (P&L + swap + commission, |
//| every position carrying one of our magic numbers) -- used here   |
//| and by GlobalBreakevenManager (BridgeEA.mq5) so every "basket    |
//| profit" feature agrees on exactly the same number.               |
//+------------------------------------------------------------------+
double ComputeBasketFloatingProfit()
{
   double total = 0.0;
   int totalPositions = PositionsTotal();
   for(int i = 0; i < totalPositions; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(!IsOurMagic((long)PositionGetInteger(POSITION_MAGIC)))
         continue;
      total += PositionGetDouble(POSITION_PROFIT);
      total += PositionGetDouble(POSITION_SWAP);
      total += GetPositionCommission(ticket);
   }
   return total;
}

//+------------------------------------------------------------------+
//| One-shot actions                                                  |
//+------------------------------------------------------------------+
int CancelAllPendingOrders()
{
   int cancelled = 0;
   int total = OrdersTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0)
         continue;
      if(!IsOurMagic((long)OrderGetInteger(ORDER_MAGIC)))
         continue;

      MqlTradeRequest req;
      MqlTradeResult  res;
      ZeroMemory(req);
      ZeroMemory(res);
      req.action = TRADE_ACTION_REMOVE;
      req.order  = ticket;

      if(OrderSendAsync(req, res))
         cancelled++;
      else
         EALog(StringFormat("BridgeEA: cancel-pending submit failed for #%d, err=%d", ticket, GetLastError()));
   }
   return cancelled;
}

int CloseAllPositions()
{
   int closed = 0;
   int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(!IsOurMagic((long)PositionGetInteger(POSITION_MAGIC)))
         continue;
      if(ClosePositionAsync(ticket))
         closed++;
   }
   return closed;
}

void NukeAll()
{
   int pendingsCancelled = CancelAllPendingOrders();
   int positionsClosed   = CloseAllPositions();
   PrintFormat("BridgeEA: NUKE_ALL - cancelling %d pending order(s), closing %d position(s)", pendingsCancelled, positionsClosed);
}

// Partially closes `percent` of every one of our open positions' volume.
// A level whose scaled-out volume would round below the broker minimum
// falls back to closing SYMBOL_VOLUME_MIN instead of being silently
// skipped (Error 4756 fix: e.g. 10% of 0.30 lots = 0.015, which rounds to
// 0 under most brokers' 0.01 step -- closing nothing left the trader
// stuck with an "un-scalable" position instead of at least trimming the
// broker's minimum). If even the minimum lot is >= the full position size,
// there's nothing to partially close -- the position is closed in full
// instead of left as a no-op.
int ScaleOutAll(double percent)
{
   int scaledOut = 0;
   int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(!IsOurMagic((long)PositionGetInteger(POSITION_MAGIC)))
         continue;

      if(ReducePositionByTicket(ticket, percent, "SCALE_OUT"))
         scaledOut++;
   }
   return scaledOut;
}

//+------------------------------------------------------------------+
//| Partially closes `percent` of ONE position's volume.               |
//|                                                                    |
//| The shared body of ScaleOutAll (basket-wide) and HandleReducePosition|
//| (one ticket), so the broker-minimum fallback and its Error 4756     |
//| handling exist in exactly one place -- two copies of this would     |
//| drift, and the one that drifted would be the one that under-closes. |
//|                                                                    |
//| Ownership is the CALLER's job: ScaleOutAll filters on IsOurMagic,   |
//| HandleReducePosition checks ownership-or-adoption. This function    |
//| deliberately does not re-check, because the rescue path needs it to |
//| work on an adopted host that IsOurMagic would reject.               |
//|                                                                    |
//| `label` only names the command in the logs.                        |
//+------------------------------------------------------------------+
bool ReducePositionByTicket(ulong ticket, double percent, string label)
{
   if(!PositionSelectByTicket(ticket))
   {
      EALog(StringFormat("BridgeEA: %s #%d - position not found (already closed?)", label, ticket));
      return false;
   }

   string symbol     = PositionGetString(POSITION_SYMBOL);
   double fullVolume  = PositionGetDouble(POSITION_VOLUME);
   double minVol      = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);
   double closeVolume = NormalizeVolume(symbol, fullVolume * percent / 100.0);
   if(closeVolume <= 0)
   {
      if(minVol <= 0 || minVol >= fullVolume)
      {
         EALog(StringFormat("BridgeEA: %s #%d - %.1f%% of %.2f lots is un-scalable (below broker minimum for %s), skipping",
                             label, ticket, percent, fullVolume, symbol));
         return false;
      }
      EALog(StringFormat("BridgeEA: %s #%d - %.1f%% of %.2f lots rounds below broker minimum, falling back to closing the %.2f lot minimum",
                          label, ticket, percent, fullVolume, minVol));
      closeVolume = minVol;
   }

   return ReducePositionByVolume(ticket, closeVolume, label);
}

//+------------------------------------------------------------------+
//| Partially closes an explicit LOT AMOUNT of one position.           |
//|                                                                    |
//| Split out of ReducePositionByTicket so the Profit Cycle can reach  |
//| the same submit path. Its shave size is computed from cash (a      |
//| scalp's realized profit against the target's floating loss), not   |
//| from a percentage, and re-deriving a percentage just to have this  |
//| function divide it back out would round twice for no reason.       |
//|                                                                    |
//| `lots` is expected to be broker-normalized ALREADY -- callers use  |
//| NormalizeVolume, whose MathFloor-to-step is what keeps a partial   |
//| close from being rejected. This deliberately does NOT round up to  |
//| SYMBOL_VOLUME_MIN: that fallback belongs to the percentage caller  |
//| above, where "10% of this rounds to nothing" still means the       |
//| trader asked to close something. A cash-derived shave that rounds  |
//| to nothing means the cash genuinely does not buy a lot step yet,   |
//| and closing the minimum anyway would realize more loss than the    |
//| scalp funded.                                                      |
//|                                                                    |
//| Ownership is the CALLER's job, same as above -- the rescue and     |
//| Profit Cycle paths both act on adopted positions IsOurMagic would  |
//| reject.                                                            |
//+------------------------------------------------------------------+
bool ReducePositionByVolume(ulong ticket, double lots, string label)
{
   if(!PositionSelectByTicket(ticket))
   {
      EALog(StringFormat("BridgeEA: %s #%d - position not found (already closed?)", label, ticket));
      return false;
   }

   string symbol     = PositionGetString(POSITION_SYMBOL);
   long   type        = PositionGetInteger(POSITION_TYPE);
   double fullVolume  = PositionGetDouble(POSITION_VOLUME);
   double closeVolume = lots;

   if(closeVolume <= 0)
   {
      EALog(StringFormat("BridgeEA: %s #%d - refusing a %.2f lot close", label, ticket, lots));
      return false;
   }
   if(closeVolume >= fullVolume)
      closeVolume = fullVolume;

   MqlTradeRequest req;
   MqlTradeResult  res;
   ZeroMemory(req);
   ZeroMemory(res);
   req.action       = TRADE_ACTION_DEAL;
   req.position     = ticket;
   req.symbol       = symbol;
   req.volume       = closeVolume;
   req.type         = (type == POSITION_TYPE_BUY) ? ORDER_TYPE_SELL : ORDER_TYPE_BUY;
   req.price        = (type == POSITION_TYPE_BUY) ? SymbolInfoDouble(symbol, SYMBOL_BID) : SymbolInfoDouble(symbol, SYMBOL_ASK);
   req.deviation    = PipsToPoints(symbol, InpSlippagePips);
   req.type_filling = GetFillingMode(symbol);

   RecordPendingCloseSubmit(ticket, GetTickCount());

   if(OrderSendAsync(req, res))
      return true;

   EALog(StringFormat("BridgeEA: %s submit failed for #%d, err=%d", label, ticket, GetLastError()));
   return false;
}

//+------------------------------------------------------------------+
//| Standing rules, evaluated every OnTimer tick                      |
//+------------------------------------------------------------------+

// Flattens the whole basket the moment its total floating profit reaches a
// target. Fires at most once per arming -- hitting the target empties the
// basket, so there's nothing left to re-check until SET_BASKET_TARGET arms
// it again for the next one.
class BasketTargetManager
{
private:
   bool   m_enabled;
   double m_targetMoney;

public:
   void Init(bool enabledDefault, double targetDefault)
   {
      m_enabled     = enabledDefault;
      m_targetMoney = targetDefault;
   }

   void SetTarget(bool enabled, double targetMoney)
   {
      m_enabled = enabled;
      if(enabled)
         m_targetMoney = targetMoney;
   }

   bool IsEnabled() const { return m_enabled; }

   void Update()
   {
      if(!m_enabled)
         return;
      double profit = ComputeBasketFloatingProfit();
      if(profit >= m_targetMoney)
      {
         PrintFormat("BridgeEA: Basket Target hit (%.2f >= %.2f) - flattening basket", profit, m_targetMoney);
         NukeAll();
         m_enabled = false; // one-shot; re-armed via SET_BASKET_TARGET for the next basket
      }
   }
};

// Trails the basket's floating-profit high-water mark and flattens
// everything once profit gives back more than the trail distance from that
// peak -- the Chandelier trail's "only ever tighten" logic, applied to
// basket money instead of a single position's price. One-shot per arming,
// same reasoning as BasketTargetManager.
class BasketEquityTrailManager
{
private:
   bool   m_enabled;
   double m_trailMoney;
   double m_peak;

public:
   void Init(bool enabledDefault, double trailDefault)
   {
      m_enabled    = enabledDefault;
      m_trailMoney = trailDefault;
      m_peak       = 0.0;
   }

   void SetTrail(bool enabled, double trailMoney)
   {
      m_enabled = enabled;
      if(enabled)
      {
         m_trailMoney = trailMoney;
         m_peak = 0.0; // restart tracking from a fresh arm
      }
   }

   bool IsEnabled() const { return m_enabled; }

   void Update()
   {
      if(!m_enabled)
         return;
      double profit = ComputeBasketFloatingProfit();
      if(profit > m_peak)
         m_peak = profit;
      if(m_peak > 0 && (m_peak - profit) >= m_trailMoney)
      {
         PrintFormat("BridgeEA: Basket Equity Trail hit (peak %.2f, now %.2f, trail %.2f) - flattening basket", m_peak, profit, m_trailMoney);
         NukeAll();
         m_enabled = false; // one-shot; re-armed via SET_BASKET_EQUITY_TRAIL for the next basket
      }
   }
};

// Standing rule (not one-shot, unlike the two managers above): every
// position of ours older than the configured age gets force-closed on its
// own, independently of every other position's age or the basket's total
// profit.
class TimeExitManager
{
private:
   bool m_enabled;
   int  m_maxMinutesOpen;

public:
   void Init(bool enabledDefault, int maxMinutesDefault)
   {
      m_enabled        = enabledDefault;
      m_maxMinutesOpen = maxMinutesDefault;
   }

   void SetRule(bool enabled, int maxMinutesOpen)
   {
      m_enabled = enabled;
      if(enabled)
         m_maxMinutesOpen = maxMinutesOpen;
   }

   bool IsEnabled() const { return m_enabled; }

   void Update()
   {
      if(!m_enabled)
         return;
      datetime cutoff = TimeCurrent() - m_maxMinutesOpen * 60;
      int totalPositions = PositionsTotal();
      for(int i = 0; i < totalPositions; i++)
      {
         ulong ticket = PositionGetTicket(i);
         if(ticket == 0)
            continue;
         if(!IsOurMagic((long)PositionGetInteger(POSITION_MAGIC)))
            continue;
         datetime openTime = (datetime)PositionGetInteger(POSITION_TIME);
         if(openTime <= cutoff)
            ClosePositionAsync(ticket);
      }
   }
};

BasketTargetManager      g_basketTarget;
BasketEquityTrailManager g_basketEquityTrail;
TimeExitManager          g_timeExit;

//+------------------------------------------------------------------+
//| Inbound message handlers (dispatched from HandleIncomingMessage)  |
//+------------------------------------------------------------------+
void HandleCancelPendings(const string &payloadJson)
{
   int n = CancelAllPendingOrders();
   PrintFormat("BridgeEA: CANCEL_PENDINGS - cancelling %d pending order(s)", n);
}

void HandleCloseAll(const string &payloadJson)
{
   int n = CloseAllPositions();
   PrintFormat("BridgeEA: CLOSE_ALL - closing %d position(s)", n);
}

void HandleNukeAll(const string &payloadJson)
{
   NukeAll();
}

// PANIC_BREAKEVEN: force-runs the same "lock every currently-winning leg to
// its own fee-inclusive breakeven" sweep GlobalBreakevenManager uses, right
// now, regardless of whether its money threshold has been armed/crossed.
// See LockAllWinningLegsToBreakeven (BridgeEA.mq5) for the precise
// semantics -- a position still underwater relative to its own fees is left
// alone, since a breakeven SL on the wrong side of the current price would
// just be rejected by the broker.
void HandlePanicBreakeven(const string &payloadJson)
{
   int n = LockAllWinningLegsToBreakeven();
   PrintFormat("BridgeEA: PANIC_BREAKEVEN - locked %d position(s) already past their own fee-inclusive breakeven", n);
}

// REVERSE_ALL: closes every open position this EA owns and immediately
// opens a fresh position of the SAME volume on the OPPOSITE side, mirroring
// the closed position's SL distance from its own entry (direction-flipped)
// onto the new entry -- CLAUDE.md requires every order carry a Stop Loss,
// so a reversed position skips re-entry if the original had none to mirror.
// Submitted as a single plain market leg (not run through the multi-tranche
// risk-percent path -- OpenTrancheGroup's `volume` means Risk % when
// InpVolumeIsRiskPercent is true, which would silently reinterpret the
// mirrored lot size), tagged with its own orderId so it shows up as its own
// group in TRADE_UPDATE/BASKET_STATUS. Best-effort per position: a failed
// close or re-entry for one ticket doesn't block the rest. Skipped entirely
// while the equity kill-switch has latched, same as any other
// position-opening command.
void HandleReverseAll(const string &payloadJson)
{
   if(g_emergencyHalt)
   {
      Print("BridgeEA: REVERSE_ALL rejected - EMERGENCY_HALT active (equity kill-switch tripped)");
      return;
   }
   if(!MQLInfoInteger(MQL_TRADE_ALLOWED))
   {
      Print("BridgeEA: REVERSE_ALL rejected - AutoTrading disabled");
      return;
   }

   int reversed = 0;
   int total = PositionsTotal();
   for(int i = total - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(!IsOurMagic((long)PositionGetInteger(POSITION_MAGIC)))
         continue;

      string symbol    = PositionGetString(POSITION_SYMBOL);
      long   type        = PositionGetInteger(POSITION_TYPE);
      double volume      = PositionGetDouble(POSITION_VOLUME);
      double openPrice  = PositionGetDouble(POSITION_PRICE_OPEN);
      double curSL       = PositionGetDouble(POSITION_SL);

      if(curSL <= 0)
      {
         PrintFormat("BridgeEA: REVERSE_ALL skipping #%d - no Stop Loss to mirror onto the reversed entry", ticket);
         continue;
      }
      double slDistance = MathAbs(openPrice - curSL);

      if(!ClosePositionAsync(ticket))
      {
         EALog(StringFormat("BridgeEA: REVERSE_ALL close submit failed for #%d, err=%d", ticket, GetLastError()));
         continue;
      }

      MqlTick tick;
      if(!SymbolInfoTick(symbol, tick))
      {
         EALog(StringFormat("BridgeEA: REVERSE_ALL - no tick data for %s, skipping re-entry after closing #%d", symbol, ticket));
         continue;
      }

      double lots = NormalizeVolume(symbol, volume);
      if(lots <= 0)
      {
         EALog(StringFormat("BridgeEA: REVERSE_ALL - #%d volume %.2f below broker minimum for %s, no re-entry", ticket, volume, symbol));
         continue;
      }

      // Flip side: a closed BUY reopens as a SELL and vice versa.
      bool   newIsBuy = (type != POSITION_TYPE_BUY);
      double newEntry  = newIsBuy ? tick.ask : tick.bid;
      double newSL     = NormalizePrice(symbol, newIsBuy ? newEntry - slDistance : newEntry + slDistance);
      string orderId   = StringFormat("REVERSE-%d", ticket);

      int groupId = ++g_groupSeq;
      RegisterGroup(groupId, orderId);
      if(SendTrancheAsync(groupId, 0, symbol, newIsBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, lots, newSL, 0.0,
                           "Reversed", "reverse-all", orderId))
         reversed++;
   }
   PrintFormat("BridgeEA: REVERSE_ALL - reversed %d position(s)", reversed);
}

void HandleSetBasketTarget(const string &payloadJson)
{
   bool enabled;
   if(!JsonExtractBool(payloadJson, "enabled", enabled))
   {
      Print("BridgeEA: SET_BASKET_TARGET missing enabled flag: ", payloadJson);
      return;
   }
   double targetMoney = 0;
   bool hasTarget = JsonExtractNumber(payloadJson, "targetMoney", targetMoney);
   if(enabled && (!hasTarget || targetMoney <= 0))
   {
      Print("BridgeEA: SET_BASKET_TARGET rejected - enabling requires a positive targetMoney: ", payloadJson);
      return;
   }

   g_basketTarget.SetTarget(enabled, targetMoney);
   PrintFormat("BridgeEA: Basket Target %s", enabled ? StringFormat("ENABLED at %.2f", targetMoney) : "disabled");
}

void HandleSetBasketEquityTrail(const string &payloadJson)
{
   bool enabled;
   if(!JsonExtractBool(payloadJson, "enabled", enabled))
   {
      Print("BridgeEA: SET_BASKET_EQUITY_TRAIL missing enabled flag: ", payloadJson);
      return;
   }
   double trailMoney = 0;
   bool hasTrail = JsonExtractNumber(payloadJson, "trailMoney", trailMoney);
   if(enabled && (!hasTrail || trailMoney <= 0))
   {
      Print("BridgeEA: SET_BASKET_EQUITY_TRAIL rejected - enabling requires a positive trailMoney: ", payloadJson);
      return;
   }

   g_basketEquityTrail.SetTrail(enabled, trailMoney);
   PrintFormat("BridgeEA: Basket Equity Trail %s", enabled ? StringFormat("ENABLED at %.2f", trailMoney) : "disabled");
}

void HandleScaleOut(const string &payloadJson)
{
   double percent;
   if(!JsonExtractNumber(payloadJson, "percent", percent) || percent <= 0 || percent > 100)
   {
      Print("BridgeEA: SCALE_OUT rejected - percent must be in (0, 100]: ", payloadJson);
      return;
   }
   int n = ScaleOutAll(percent);
   PrintFormat("BridgeEA: SCALE_OUT %.1f%% - submitted for %d position(s)", percent, n);
}

//+------------------------------------------------------------------+
//| REDUCE_POSITION: partially close ONE named ticket.                 |
//|                                                                    |
//| The per-ticket counterpart to SCALE_OUT, which applies one percent |
//| to every position the EA owns and so cannot trim a single trade.   |
//| Also the honest netting-account answer to "reduce this position":  |
//| on a netting account an opposite-side order IS a partial close, so |
//| this does what a hedge would appear to do there, but labelled      |
//| truthfully.                                                        |
//|                                                                    |
//| Accepts an EA-owned ticket, or an unmanaged one the trader has     |
//| explicitly adopted via a rescue -- adoption is what converts "the  |
//| EA must never touch this" into "the trader asked for this, on      |
//| this ticket". Anything else is refused with a log, matching        |
//| HandleClosePosition's shape.                                       |
//+------------------------------------------------------------------+
void HandleReducePosition(const string &payloadJson)
{
   double ticketField, percent;
   if(!JsonExtractNumber(payloadJson, "ticket", ticketField) || ticketField <= 0)
   {
      Print("BridgeEA: REDUCE_POSITION rejected - missing/invalid ticket: ", payloadJson);
      return;
   }
   if(!JsonExtractNumber(payloadJson, "percent", percent) || percent <= 0 || percent > 100)
   {
      Print("BridgeEA: REDUCE_POSITION rejected - percent must be in (0, 100]: ", payloadJson);
      return;
   }

   ulong ticket = (ulong)ticketField;
   if(!PositionSelectByTicket(ticket))
   {
      PrintFormat("BridgeEA: REDUCE_POSITION #%I64u refused - no such open position", ticket);
      return;
   }

   long magic = (long)PositionGetInteger(POSITION_MAGIC);
   if(!IsOurMagic(magic) && !IsRescueAdoptedTicket(ticket))
   {
      PrintFormat("BridgeEA: REDUCE_POSITION #%I64u refused - not managed by this EA (magic %d) and not adopted by a rescue",
                  ticket, magic);
      return;
   }

   if(ReducePositionByTicket(ticket, percent, "REDUCE_POSITION"))
      PrintFormat("BridgeEA: REDUCE_POSITION #%I64u - %.1f%% submitted", ticket, percent);
}

void HandleSetTimeExitRule(const string &payloadJson)
{
   bool enabled;
   if(!JsonExtractBool(payloadJson, "enabled", enabled))
   {
      Print("BridgeEA: SET_TIME_EXIT_RULE missing enabled flag: ", payloadJson);
      return;
   }
   double maxMinutesField = 0;
   bool hasMax = JsonExtractNumber(payloadJson, "maxMinutesOpen", maxMinutesField);
   if(enabled && (!hasMax || maxMinutesField <= 0))
   {
      Print("BridgeEA: SET_TIME_EXIT_RULE rejected - enabling requires a positive maxMinutesOpen: ", payloadJson);
      return;
   }

   g_timeExit.SetRule(enabled, (int)MathRound(maxMinutesField));
   PrintFormat("BridgeEA: Time Exit Rule %s", enabled ? StringFormat("ENABLED at %d min", (int)MathRound(maxMinutesField)) : "disabled");
}

// Resolves the sl/tp to submit for the CURRENTLY SELECTED position (caller
// must have already done PositionSelectByTicket/PositionGetTicket), given
// the shared pips-vs-price interpretation (see this file's header comment).
// pipsMode=false: slValue/tpValue are absolute prices, used as-is (rounded).
// pipsMode=true: slValue/tpValue are a pips distance from THIS position's
// own entry price, applied on the correct side for its direction -- same
// formula the legacy account-wide scope always used.
void ResolveModifyStopsForSelectedPosition(bool pipsMode, double slValue, bool hasSlValue, double tpValue, bool hasTpValue,
                                            double &outSL, double &outTP)
{
   string symbol = PositionGetString(POSITION_SYMBOL);
   outSL = 0;
   outTP = 0;
   if(!pipsMode)
   {
      if(hasSlValue)
         outSL = NormalizePrice(symbol, slValue);
      if(hasTpValue)
         outTP = NormalizePrice(symbol, tpValue);
      return;
   }
   bool   isBuy      = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY;
   double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
   double pip          = PipSize(symbol);
   if(hasSlValue)
      outSL = NormalizePrice(symbol, isBuy ? openPrice - slValue * pip : openPrice + slValue * pip);
   if(hasTpValue)
      outTP = NormalizePrice(symbol, isBuy ? openPrice + tpValue * pip : openPrice - tpValue * pip);
}

// Granular TP/SL modification -- see the wire-format comment at the top of
// this file for the three mutually exclusive scopes (ticket / orderId /
// account-wide) and how `mode`/`applyToAll` layer on top. Every branch
// stays within IsOurMagic(), same as every other command here.
void HandleModifySlTp(const string &payloadJson)
{
   double ticketField = 0, sl = 0, tp = 0, slPips = 0, tpPips = 0;
   string orderId = "", modeStr = "", directionStr = "";
   bool   applyToAll = false;

   bool hasTicket    = JsonExtractNumber(payloadJson, "ticket", ticketField);
   bool hasOrderId   = JsonExtractString(payloadJson, "orderId", orderId) && StringLen(orderId) > 0;
   bool hasMode      = JsonExtractString(payloadJson, "mode", modeStr);
   bool hasSL        = JsonExtractNumber(payloadJson, "sl", sl);
   bool hasTP        = JsonExtractNumber(payloadJson, "tp", tp);
   bool hasSlPips    = JsonExtractNumber(payloadJson, "slPips", slPips);
   bool hasTpPips    = JsonExtractNumber(payloadJson, "tpPips", tpPips);
   JsonExtractBool(payloadJson, "applyToAll", applyToAll);

   // Optional side filter for the applyToAll sweeps below. On a hedging
   // account a symbol can hold buys and sells at once, and they need opposite
   // stops -- one absolute price cannot be valid for both, since a level that
   // protects a long is already breached for a short. Omitted means both
   // sides, which is exactly what this command did before the field existed.
   bool wantBuy = false;
   bool hasDirection = JsonExtractString(payloadJson, "direction", directionStr) &&
                       (directionStr == "BUY" || directionStr == "SELL");
   if(hasDirection)
      wantBuy = (directionStr == "BUY");

   if(hasTicket && ticketField <= 0)
   {
      Print("BridgeEA: MODIFY_SL_TP rejected - invalid ticket: ", payloadJson);
      return;
   }
   if(hasSL && sl <= 0)
   {
      Print("BridgeEA: MODIFY_SL_TP rejected - sl must be positive (this command cannot clear a position's Stop Loss): ", payloadJson);
      return;
   }
   if(hasTP && tp < 0)
   {
      Print("BridgeEA: MODIFY_SL_TP rejected - tp must not be negative: ", payloadJson);
      return;
   }
   if((hasSlPips && slPips <= 0) || (hasTpPips && tpPips <= 0))
   {
      Print("BridgeEA: MODIFY_SL_TP rejected - slPips/tpPips must be positive: ", payloadJson);
      return;
   }
   if(hasTicket && hasOrderId)
   {
      Print("BridgeEA: MODIFY_SL_TP rejected - ticket and orderId are mutually exclusive: ", payloadJson);
      return;
   }
   if(hasOrderId && applyToAll)
   {
      Print("BridgeEA: MODIFY_SL_TP rejected - applyToAll is not supported with orderId scope: ", payloadJson);
      return;
   }
   if(hasDirection && !applyToAll)
   {
      // A single ticket and a grid deploy each already have their sides
      // fixed; narrowing by side there would silently do nothing on a
      // mismatch rather than what was asked. Refuse loudly instead.
      Print("BridgeEA: MODIFY_SL_TP rejected - direction narrows an applyToAll batch and means nothing without it: ", payloadJson);
      return;
   }

   // pipsMode: explicit `mode` wins; otherwise infer from which fields were
   // actually sent, same inference the legacy slPips/tpPips-only callers
   // already relied on (no behavior change for them).
   bool pipsMode = hasMode ? (modeStr == "pips") : (hasSlPips || hasTpPips);

   // The legacy slPips/tpPips field names take priority over sl/tp when
   // both are present under pips mode -- sl/tp is the newer, mode-driven
   // way to pass the same pips distance.
   double slValue = 0, tpValue = 0;
   bool   hasSlValue = false, hasTpValue = false;
   if(pipsMode)
   {
      if(hasSlPips) { slValue = slPips; hasSlValue = true; }
      else if(hasSL) { slValue = sl; hasSlValue = true; }
      if(hasTpPips) { tpValue = tpPips; hasTpValue = true; }
      else if(hasTP) { tpValue = tp; hasTpValue = true; }
   }
   else
   {
      if(hasSL) { slValue = sl; hasSlValue = true; }
      if(hasTP) { tpValue = tp; hasTpValue = true; }
   }

   if(!hasSlValue && !hasTpValue)
   {
      Print("BridgeEA: MODIFY_SL_TP rejected - requires sl/tp or slPips/tpPips: ", payloadJson);
      return;
   }

   if(hasTicket)
   {
      ulong ticket = (ulong)ticketField;
      if(!PositionSelectByTicket(ticket))
      {
         PrintFormat("BridgeEA: MODIFY_SL_TP #%d - position not found (already closed?)", ticket);
         return;
      }
      long magic = (long)PositionGetInteger(POSITION_MAGIC);
      if(!IsOurMagic(magic))
      {
         PrintFormat("BridgeEA: MODIFY_SL_TP #%d refused - not managed by this EA (magic %d)", ticket, magic);
         return;
      }

      if(!applyToAll)
      {
         double outSL, outTP;
         ResolveModifyStopsForSelectedPosition(pipsMode, slValue, hasSlValue, tpValue, hasTpValue, outSL, outTP);
         ModifySlTpAsync(ticket, outSL, hasSlValue, outTP, hasTpValue);
         EALog(StringFormat("BridgeEA: MODIFY_SL_TP #%d submitted (%s)", ticket, pipsMode ? "pips" : "price"));
         return;
      }

      // applyToAll + ticket: batch across every one of our positions on
      // THIS ticket's own symbol -- "the active magic-number/symbol group"
      // instead of just the one ticket.
      string refSymbol = PositionGetString(POSITION_SYMBOL);
      int matched = 0;
      int total = PositionsTotal();
      for(int i = 0; i < total; i++)
      {
         ulong t = PositionGetTicket(i);
         if(t == 0)
            continue;
         if(!IsOurMagic((long)PositionGetInteger(POSITION_MAGIC)))
            continue;
         if(PositionGetString(POSITION_SYMBOL) != refSymbol)
            continue;
         if(hasDirection && ((PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) != wantBuy))
            continue;
         double outSL, outTP;
         ResolveModifyStopsForSelectedPosition(pipsMode, slValue, hasSlValue, tpValue, hasTpValue, outSL, outTP);
         ModifySlTpAsync(t, outSL, hasSlValue, outTP, hasTpValue);
         matched++;
      }
      EALog(StringFormat("BridgeEA: MODIFY_SL_TP applyToAll (symbol=%s, side=%s, %s) - submitted for %d position(s)",
                          refSymbol, hasDirection ? directionStr : "BOTH", pipsMode ? "pips" : "price", matched));
      return;
   }

   if(hasOrderId)
   {
      int matched = 0;
      int total = PositionsTotal();
      for(int i = 0; i < total; i++)
      {
         ulong ticket = PositionGetTicket(i);
         if(ticket == 0)
            continue;
         long magic = (long)PositionGetInteger(POSITION_MAGIC);
         if(!IsOurMagic(magic))
            continue;
         string label;
         if(ResolveOrderIdForMagic(magic, label) != orderId)
            continue;
         double outSL, outTP;
         ResolveModifyStopsForSelectedPosition(pipsMode, slValue, hasSlValue, tpValue, hasTpValue, outSL, outTP);
         ModifySlTpAsync(ticket, outSL, hasSlValue, outTP, hasTpValue);
         matched++;
      }
      EALog(StringFormat("BridgeEA: MODIFY_SL_TP orderId=%s (%s) - submitted for %d leg(s)", orderId, pipsMode ? "pips" : "price", matched));
      return;
   }

   // Neither ticket nor orderId: every position this EA owns, any symbol.
   // Price mode applies the same raw price to every matched position (only
   // sensible when they share a symbol); pips mode is the multi-symbol-safe
   // default, offset from each position's OWN entry price.
   int modified = 0;
   int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(!IsOurMagic((long)PositionGetInteger(POSITION_MAGIC)))
         continue;
      if(hasDirection && ((PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) != wantBuy))
         continue;

      double outSL, outTP;
      ResolveModifyStopsForSelectedPosition(pipsMode, slValue, hasSlValue, tpValue, hasTpValue, outSL, outTP);
      ModifySlTpAsync(ticket, outSL, hasSlValue, outTP, hasTpValue);
      modified++;
   }
   EALog(StringFormat("BridgeEA: MODIFY_SL_TP account-wide (side=%s, %s) - submitted for %d position(s)",
                      hasDirection ? directionStr : "BOTH", pipsMode ? "pips" : "price", modified));
}

#endif // BASKET_MANAGER_MQH
