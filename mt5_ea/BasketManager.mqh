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
//   {"type":"SET_BASKET_TARGET","payload":{"enabled":true,"targetMoney":100}}
//   {"type":"SET_BASKET_EQUITY_TRAIL","payload":{"enabled":true,"trailMoney":30}}
//   {"type":"SCALE_OUT","payload":{"percent":50}}
//   {"type":"SET_TIME_EXIT_RULE","payload":{"enabled":true,"maxMinutesOpen":240}}
//   {"type":"MODIFY_SL_TP","payload":{"ticket":123456,"sl":1.2345,"tp":1.2400}}
//   {"type":"MODIFY_SL_TP","payload":{"orderId":"abc-123","sl":1.2345}}
//   {"type":"MODIFY_SL_TP","payload":{"slPips":20,"tpPips":40}}
//
// MODIFY_SL_TP has three mutually exclusive scopes, picked by which fields
// are present (never more than one of ticket/orderId, and the pips fields
// only apply when neither is given):
//   - ticket:  one position, absolute sl/tp price.
//   - orderId: every leg of one grid deploy or tranche group, absolute
//              sl/tp price (all legs of a group share one symbol, so one
//              absolute price is meaningful for all of them).
//   - neither: every position this EA owns, slPips/tpPips distance from
//              each position's OWN entry price (direction-aware) -- an
//              absolute price can't generalize across positions on
//              different symbols/directions, so this scope is relative
//              instead, same idiom as FIBL/Chandelier already use.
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
// A level whose scaled-out volume would round below the broker minimum is
// skipped (logged, not guessed); a level whose scaled-out volume rounds up
// to (or past) the full position size is closed in full instead.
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

      string symbol     = PositionGetString(POSITION_SYMBOL);
      long   type         = PositionGetInteger(POSITION_TYPE);
      double fullVolume  = PositionGetDouble(POSITION_VOLUME);
      double closeVolume = NormalizeVolume(symbol, fullVolume * percent / 100.0);
      if(closeVolume <= 0)
      {
         EALog(StringFormat("BridgeEA: SCALE_OUT skipping #%d - %.1f%% of %.2f lots rounds below broker minimum", ticket, percent, fullVolume));
         continue;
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
         scaledOut++;
      else
         EALog(StringFormat("BridgeEA: scale-out submit failed for #%d, err=%d", ticket, GetLastError()));
   }
   return scaledOut;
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

// Granular TP/SL modification -- see the wire-format comment at the top of
// this file for the three mutually exclusive scopes (ticket / orderId /
// account-wide-by-pips). Every branch stays within IsOurMagic(), same as
// every other command here.
void HandleModifySlTp(const string &payloadJson)
{
   double ticketField = 0, sl = 0, tp = 0, slPips = 0, tpPips = 0;
   string orderId = "";

   bool hasTicket  = JsonExtractNumber(payloadJson, "ticket", ticketField);
   bool hasOrderId = JsonExtractString(payloadJson, "orderId", orderId) && StringLen(orderId) > 0;
   bool hasSL      = JsonExtractNumber(payloadJson, "sl", sl);
   bool hasTP      = JsonExtractNumber(payloadJson, "tp", tp);
   bool hasSlPips  = JsonExtractNumber(payloadJson, "slPips", slPips);
   bool hasTpPips  = JsonExtractNumber(payloadJson, "tpPips", tpPips);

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

   if(hasTicket)
   {
      if(!hasSL && !hasTP)
      {
         Print("BridgeEA: MODIFY_SL_TP rejected - ticket scope requires sl and/or tp: ", payloadJson);
         return;
      }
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
      ModifySlTpAsync(ticket, sl, hasSL, tp, hasTP);
      EALog(StringFormat("BridgeEA: MODIFY_SL_TP #%d submitted", ticket));
      return;
   }

   if(hasOrderId)
   {
      if(!hasSL && !hasTP)
      {
         Print("BridgeEA: MODIFY_SL_TP rejected - orderId scope requires sl and/or tp: ", payloadJson);
         return;
      }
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
         ModifySlTpAsync(ticket, sl, hasSL, tp, hasTP);
         matched++;
      }
      EALog(StringFormat("BridgeEA: MODIFY_SL_TP orderId=%s - submitted for %d leg(s)", orderId, matched));
      return;
   }

   // Neither ticket nor orderId: every position this EA owns, offset from
   // each position's own entry price -- an absolute price can't generalize
   // across positions on different symbols/directions.
   if(!hasSlPips && !hasTpPips)
   {
      Print("BridgeEA: MODIFY_SL_TP rejected - account-wide scope requires slPips and/or tpPips: ", payloadJson);
      return;
   }
   int modified = 0;
   int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(!IsOurMagic((long)PositionGetInteger(POSITION_MAGIC)))
         continue;

      string symbol   = PositionGetString(POSITION_SYMBOL);
      bool   isBuy      = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY;
      double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
      double pip          = PipSize(symbol);

      double newSL = 0, newTP = 0;
      if(hasSlPips)
         newSL = NormalizePrice(symbol, isBuy ? openPrice - slPips * pip : openPrice + slPips * pip);
      if(hasTpPips)
         newTP = NormalizePrice(symbol, isBuy ? openPrice + tpPips * pip : openPrice - tpPips * pip);

      ModifySlTpAsync(ticket, newSL, hasSlPips, newTP, hasTpPips);
      modified++;
   }
   EALog(StringFormat("BridgeEA: MODIFY_SL_TP account-wide - submitted for %d position(s)", modified));
}

#endif // BASKET_MANAGER_MQH
