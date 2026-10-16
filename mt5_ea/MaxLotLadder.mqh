//+------------------------------------------------------------------+
//| MaxLotLadder.mqh                                                  |
//| Execution tab "Max Lot" mode: DEPLOY_MAX_LOT_LADDER               |
//+------------------------------------------------------------------+
//
// One trader action opens the biggest exposure the account can carry to a
// single stop: minimum-size orders from the market to just short of the
// stop, the first at market and the rest as BUY_LIMIT/SELL_LIMIT, all with
// the same stop and no take-profit. The app sizes the ladder
// (android_app's max_lot_ladder_calculator.dart) and sends the exact prices.
// This module does NOT re-size it: it re-checks the money at risk and the
// margin against its own live data and refuses the WHOLE ladder when either
// is over -- trimming would place something the trader never previewed.
//
// Lifecycle (MAX_LOT_LADDER_STATUS reports each step):
//   ACTIVE   - orders submitted; counts update as limits fill
//   CLOSED   - a ladder position closed (stop, a TP the trader added later,
//              a manual close, stop-out), so every remaining limit of the
//              ladder is cancelled. A ladder whose orders are all gone
//              without any position ever closing (CANCEL_PENDINGS, NUKE_ALL)
//              also ends here.
//   REJECTED - refused before anything was placed, with a reason
//
// Kill-switch exemption (FULL ladders, riskPercent 100, only): while a Full
// ladder has any position or limit order live, CheckEquityKillSwitch
// (BridgeEA.mq5) skips its trip -- by definition the trader chose to risk
// the whole balance, which the switch exists to prevent. When the last Full
// ladder ends the switch re-arms from the equity at that moment
// (MaxLotRearmKillSwitch), the same re-seed RESET_SAFETY_LOCKOUT performs.
// Half ladders never pause it. The risk tag is persisted per slot in a
// terminal global variable so an EA restart mid-ladder restores the pause,
// rather than tripping on a drawdown the trader accepted or leaving the
// switch off with nothing to re-arm it.
//
// Magics: InpMagicBase + MTX_MAX_LOT_LADDER_MAGIC_OFFSET + slot*1000 + level
// (MagicBands.mqh). 100 slots of up to 1000 levels; the wire caps a ladder
// at 500 levels.
//
// Relies on helpers defined in BridgeEA.mq5 (MQL5 resolves them across the
// compiled module regardless of include order, as for the other modules):
// IsOurMagic, NormalizeVolume, NormalizePrice, PipsToPoints, GetFillingMode,
// JsonExtract*/JsonEscape, SendLine, BuildEnvelope, g_emergencyHalt,
// InpMagicBase, InpKillSwitchHedgeMagicOffset, and the Logging.mqh helpers.
//
#ifndef MAX_LOT_LADDER_MQH
#define MAX_LOT_LADDER_MQH

input int InpMaxLotSlippagePips = 3; // Max Lot ladder: max slippage, in pips, for its market orders

#define MAX_LOT_LADDER_SLOTS       100
#define MAX_LOT_LADDER_SLOT_WIDTH  1000
#define MAX_LOT_LADDER_MAX_LEVELS  500
#define MAX_LOT_RISK_TOLERANCE     1.005 // 0.5% over riskPercent of balance, for tick-value rounding between app and EA

struct MaxLotLadder
{
   bool     active;
   bool     closing;       // a position closed: limits are being cancelled
   string   ladderId;
   string   symbol;
   int      slot;
   bool     isBuy;
   int      riskPercent;
   double   slPrice;
   double   lot;
   int      submitted;     // orders handed to the terminal
   int      failed;        // submit failures + broker refusals
   int      lastFilled;
   int      lastPending;
   datetime placedAt;
   uint     lastCancelMs;  // GetTickCount() of the last cancel sweep (0 = none)
};

MaxLotLadder g_maxLotLadders[];
bool         g_maxLotKillSwitchWasPaused = false;

long MagicForLadderLevel(int slot, int level)
{
   return InpMagicBase + MTX_MAX_LOT_LADDER_MAGIC_OFFSET + (long)slot * MAX_LOT_LADDER_SLOT_WIDTH + level;
}

// Upper-bounded by the kill-switch hedge magic, the band above this one.
bool IsMaxLotLadderMagic(long magic)
{
   long rel = magic - InpMagicBase;
   return IsOurMagic(magic) && rel >= MTX_MAX_LOT_LADDER_MAGIC_OFFSET && rel < InpKillSwitchHedgeMagicOffset;
}

int ParseLadderSlot(long magic)
{
   return (int)((magic - InpMagicBase - MTX_MAX_LOT_LADDER_MAGIC_OFFSET) / MAX_LOT_LADDER_SLOT_WIDTH);
}

int ParseLadderLevel(long magic)
{
   return (int)((magic - InpMagicBase - MTX_MAX_LOT_LADDER_MAGIC_OFFSET) % MAX_LOT_LADDER_SLOT_WIDTH);
}

int FindLadderBySlot(int slot)
{
   for(int i = 0; i < ArraySize(g_maxLotLadders); i++)
      if(g_maxLotLadders[i].active && g_maxLotLadders[i].slot == slot)
         return i;
   return -1;
}

string LadderRiskVar(int slot)
{
   return StringFormat("MTX_MLL_RISK_%I64d_%d", (long)AccountInfoInteger(ACCOUNT_LOGIN), slot);
}

// Live positions and pending orders carrying this slot's magics.
void CountLadderOrders(int slot, int &filled, int &pending)
{
   filled = 0;
   pending = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetTicket(i) == 0)
         continue;
      long magic = PositionGetInteger(POSITION_MAGIC);
      if(IsMaxLotLadderMagic(magic) && ParseLadderSlot(magic) == slot)
         filled++;
   }
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      if(OrderGetTicket(i) == 0)
         continue;
      long magic = OrderGetInteger(ORDER_MAGIC);
      if(IsMaxLotLadderMagic(magic) && ParseLadderSlot(magic) == slot)
         pending++;
   }
}

// Lowest slot with no live ladder record AND no leftover position/order on
// its magics (a ladder from before a restart that was not restored), so a
// new ladder can never adopt someone else's legs.
int AllocateLadderSlot()
{
   for(int slot = 0; slot < MAX_LOT_LADDER_SLOTS; slot++)
   {
      if(FindLadderBySlot(slot) >= 0)
         continue;
      int filled, pending;
      CountLadderOrders(slot, filled, pending);
      if(filled == 0 && pending == 0)
         return slot;
   }
   return -1;
}

// True while any FULL ladder is live: CheckEquityKillSwitch skips its trip.
bool MaxLotKillSwitchPaused()
{
   for(int i = 0; i < ArraySize(g_maxLotLadders); i++)
      if(g_maxLotLadders[i].active && g_maxLotLadders[i].riskPercent == 100)
         return true;
   return false;
}

void SendLadderStatusFields(string ladderId, string symbol, string state, int placed, int failed,
                            int filled, int pending, int riskPercent, string reason)
{
   string reasonField = StringLen(reason) > 0 ? StringFormat(",\"reason\":\"%s\"", JsonEscape(reason)) : "";
   string payload = StringFormat(
      "{\"ladderId\":\"%s\",\"symbol\":\"%s\",\"state\":\"%s\",\"placed\":%d,\"failed\":%d,"
      "\"filled\":%d,\"pending\":%d,\"riskPercent\":%d,\"killSwitchPaused\":%s%s}",
      JsonEscape(ladderId), JsonEscape(symbol), state, placed, failed, filled, pending, riskPercent,
      (state == "ACTIVE" && riskPercent == 100) ? "true" : "false", reasonField);
   SendLine(BuildEnvelope("MAX_LOT_LADDER_STATUS", payload));
}

void SendLadderStatus(int li, string state)
{
   SendLadderStatusFields(g_maxLotLadders[li].ladderId, g_maxLotLadders[li].symbol, state,
                          MathMax(0, g_maxLotLadders[li].submitted - g_maxLotLadders[li].failed),
                          g_maxLotLadders[li].failed, g_maxLotLadders[li].lastFilled,
                          g_maxLotLadders[li].lastPending, g_maxLotLadders[li].riskPercent, "");
}

void RejectLadder(string ladderId, string symbol, int riskPercent, string reason, const string &payloadJson)
{
   LogError("BridgeEA: DEPLOY_MAX_LOT_LADDER rejected - " + reason + ": " + payloadJson);
   SendLadderStatusFields(ladderId, symbol, "REJECTED", 0, 0, 0, 0, riskPercent, reason);
}

// Money lost per lot for a 1.0 price move against the position. The
// loss-side tick value where the broker reports one (same as
// ManualRiskGuard.mqh), since that is what the stop will actually cost.
double LadderMoneyPerPricePerLot(string symbol)
{
   double tickSize = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
   double tickValue = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE_LOSS);
   if(tickValue <= 0)
      tickValue = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE);
   if(tickSize <= 0 || tickValue <= 0)
      return 0;
   return tickValue / tickSize;
}

void HandleDeployMaxLotLadder(const string &payloadJson)
{
   string ladderId, symbol, direction;
   double slPrice = 0, riskField = 0, lotField = 0, refPrice = 0;
   double levels[];

   if(!JsonExtractString(payloadJson, "ladderId", ladderId))
   {
      LogError("BridgeEA: DEPLOY_MAX_LOT_LADDER missing ladderId, cannot report status, discarding: " + payloadJson);
      return;
   }
   bool hasSymbol = JsonExtractString(payloadJson, "symbol", symbol);
   bool hasDir    = JsonExtractString(payloadJson, "direction", direction);
   bool hasSl     = JsonExtractNumber(payloadJson, "slPrice", slPrice);
   bool hasRisk   = JsonExtractNumber(payloadJson, "riskPercent", riskField);
   bool hasLot    = JsonExtractNumber(payloadJson, "lotPerLevel", lotField);
   bool hasLevels = JsonExtractNumberArray(payloadJson, "levels", levels);
   JsonExtractNumber(payloadJson, "refPrice", refPrice);
   int riskPercent = (int)MathRound(riskField);

   // Account Capital Protection: same refusal as every other
   // position-opening command once the kill-switch has latched.
   if(g_emergencyHalt)
   {
      RejectLadder(ladderId, symbol, riskPercent, "safety lockout is active", payloadJson);
      return;
   }
   if(!hasSymbol || !hasDir || !hasSl || !hasRisk || !hasLot || !hasLevels)
   {
      RejectLadder(ladderId, symbol, riskPercent, "missing field", payloadJson);
      return;
   }
   if(direction != "BUY" && direction != "SELL")
   {
      RejectLadder(ladderId, symbol, riskPercent, "direction must be BUY or SELL", payloadJson);
      return;
   }
   if(riskPercent != 100 && riskPercent != 50)
   {
      RejectLadder(ladderId, symbol, riskPercent, "riskPercent must be 50 or 100", payloadJson);
      return;
   }
   int n = ArraySize(levels);
   if(n < 1 || n > MAX_LOT_LADDER_MAX_LEVELS)
   {
      RejectLadder(ladderId, symbol, riskPercent, StringFormat("%d levels, expected 1..%d", n, MAX_LOT_LADDER_MAX_LEVELS), payloadJson);
      return;
   }
   if(slPrice <= 0)
   {
      RejectLadder(ladderId, symbol, riskPercent, "a stop loss is required", payloadJson);
      return;
   }
   if(!SymbolSelect(symbol, true))
   {
      RejectLadder(ladderId, symbol, riskPercent, "unknown symbol", payloadJson);
      return;
   }
   MqlTick tick;
   if(!SymbolInfoTick(symbol, tick) || tick.bid <= 0 || tick.ask <= 0)
   {
      RejectLadder(ladderId, symbol, riskPercent, "no live quote", payloadJson);
      return;
   }

   bool isBuy = (direction == "BUY");
   double lot = NormalizeVolume(symbol, lotField);
   if(lot <= 0)
   {
      RejectLadder(ladderId, symbol, riskPercent, "lot is below the broker minimum", payloadJson);
      return;
   }
   if(isBuy ? slPrice >= tick.bid : slPrice <= tick.ask)
   {
      RejectLadder(ladderId, symbol, riskPercent, "stop is on the wrong side of the market", payloadJson);
      return;
   }

   double point = SymbolInfoDouble(symbol, SYMBOL_POINT);
   double stopsDist = (double)SymbolInfoInteger(symbol, SYMBOL_TRADE_STOPS_LEVEL) * point;
   // A BUY's stop triggers on the bid and a SELL's on the ask, so the broker
   // measures the stop distance from the far side of the spread, not from the
   // order price. A level within a spread of the stop is refused as "bad
   // stops" even with a zero stops level (Exness XAUUSDm, 10006).
   double spread = tick.ask - tick.bid;
   double moneyPerPrice = LadderMoneyPerPricePerLot(symbol);
   if(moneyPerPrice <= 0)
   {
      RejectLadder(ladderId, symbol, riskPercent, "symbol tick value unavailable", payloadJson);
      return;
   }

   // Re-price each level against the live quote: a level price has already
   // moved through goes at market (at the current quote, which is closer to
   // the stop -- a smaller loss, never a larger one).
   double prices[];
   bool   atMarket[];
   ArrayResize(prices, n);
   ArrayResize(atMarket, n);
   double loss = 0, margin = 0;
   for(int i = 0; i < n; i++)
   {
      double level = NormalizePrice(symbol, levels[i]);
      bool market = (i == 0) || (isBuy ? level >= tick.ask : level <= tick.bid);
      double entry = market ? (isBuy ? tick.ask : tick.bid) : level;
      double dist = isBuy ? entry - slPrice : slPrice - entry;
      double closeSideDist = dist - spread;
      if(closeSideDist <= 0 || closeSideDist < stopsDist)
      {
         RejectLadder(ladderId, symbol, riskPercent,
                      StringFormat("level %d (%s) is inside the broker stop distance", i, DoubleToString(level, (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS))),
                      payloadJson);
         return;
      }
      prices[i] = entry;
      atMarket[i] = market;
      loss += lot * dist * moneyPerPrice;

      double m = 0;
      if(!OrderCalcMargin(isBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, symbol, lot, entry, m))
      {
         RejectLadder(ladderId, symbol, riskPercent, StringFormat("margin calculation failed, err=%d", GetLastError()), payloadJson);
         return;
      }
      margin += m;
   }

   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double budget = balance * riskPercent / 100.0;
   if(loss > budget * MAX_LOT_RISK_TOLERANCE)
   {
      RejectLadder(ladderId, symbol, riskPercent,
                   StringFormat("would lose %.2f at the stop, more than %d%% of balance (%.2f)", loss, riskPercent, budget),
                   payloadJson);
      return;
   }
   double freeMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
   if(margin > freeMargin)
   {
      RejectLadder(ladderId, symbol, riskPercent,
                   StringFormat("needs %.2f margin with every order filled, only %.2f free", margin, freeMargin),
                   payloadJson);
      return;
   }
   // Brokers commonly enforce ACCOUNT_LIMIT_ORDERS over open positions and
   // pending orders together (10040 LIMIT_POSITIONS once it binds), and every
   // level -- market or limit -- ends up as a position, so count them all.
   int limitOrders = (int)AccountInfoInteger(ACCOUNT_LIMIT_ORDERS);
   int liveNow = PositionsTotal() + OrdersTotal();
   if(limitOrders > 0 && liveNow + n > limitOrders)
   {
      RejectLadder(ladderId, symbol, riskPercent,
                   StringFormat("%d orders would exceed the broker cap of %d open positions + pending orders (%d live)", n, limitOrders, liveNow),
                   payloadJson);
      return;
   }

   int slot = AllocateLadderSlot();
   if(slot < 0)
   {
      RejectLadder(ladderId, symbol, riskPercent, "no free ladder slot (100 ladders live)", payloadJson);
      return;
   }

   int li = ArraySize(g_maxLotLadders);
   ArrayResize(g_maxLotLadders, li + 1);
   g_maxLotLadders[li].active      = true;
   g_maxLotLadders[li].closing     = false;
   g_maxLotLadders[li].ladderId    = ladderId;
   g_maxLotLadders[li].symbol      = symbol;
   g_maxLotLadders[li].slot        = slot;
   g_maxLotLadders[li].isBuy       = isBuy;
   g_maxLotLadders[li].riskPercent = riskPercent;
   g_maxLotLadders[li].slPrice     = slPrice;
   g_maxLotLadders[li].lot         = lot;
   g_maxLotLadders[li].submitted   = 0;
   g_maxLotLadders[li].failed      = 0;
   g_maxLotLadders[li].lastFilled  = 0;
   g_maxLotLadders[li].lastPending = 0;
   g_maxLotLadders[li].placedAt    = TimeCurrent();
   g_maxLotLadders[li].lastCancelMs = 0;
   GlobalVariableSet(LadderRiskVar(slot), (double)riskPercent);

   if(riskPercent == 100)
      LogWarn(StringFormat("BridgeEA: kill-switch paused: MaxLot ladder %s (FULL risk) until it closes", ladderId));

   for(int i = 0; i < n; i++)
   {
      MqlTradeRequest req;
      MqlTradeResult  res;
      ZeroMemory(req);
      ZeroMemory(res);
      req.symbol       = symbol;
      req.volume       = lot;
      req.sl           = NormalizePrice(symbol, slPrice);
      req.tp           = 0;
      req.magic        = (ulong)MagicForLadderLevel(slot, i);
      string tag       = StringFormat("MaxLot-%d", i);
      req.comment      = StringSubstr(tag, 0, MathMin(31, StringLen(tag)));
      req.type_filling = GetFillingMode(symbol);
      if(atMarket[i])
      {
         req.action    = TRADE_ACTION_DEAL;
         req.type      = isBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
         req.price     = isBuy ? tick.ask : tick.bid;
         req.deviation = PipsToPoints(symbol, InpMaxLotSlippagePips);
      }
      else
      {
         req.action    = TRADE_ACTION_PENDING;
         req.type      = isBuy ? ORDER_TYPE_BUY_LIMIT : ORDER_TYPE_SELL_LIMIT;
         req.price     = prices[i];
         req.type_time = ORDER_TIME_GTC;
      }
      g_maxLotLadders[li].submitted++;
      if(!OrderSendAsync(req, res))
      {
         g_maxLotLadders[li].failed++;
         LogError(StringFormat("BridgeEA: MaxLot ladder %s level %d submit failed, err=%d", ladderId, i, GetLastError()));
      }
   }

   LogInfo(StringFormat("BridgeEA: MaxLot ladder %s placed: %s %s %d x %s lot from %s, stop %s, %d%% risk (loss at stop %.2f of balance %.2f), slot %d",
               ladderId, direction, symbol, n, DoubleToString(lot, 2),
               DoubleToString(prices[0], (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS)),
               DoubleToString(slPrice, (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS)),
               riskPercent, loss, balance, slot));
   SendLadderStatus(li, "ACTIVE");
}

// Broker refusal of one ladder order (OnTradeTransaction's
// TRADE_TRANSACTION_REQUEST arm, via ReportRejectedRequest's caller).
void MaxLotLadderNoteRejected(long magic)
{
   int li = FindLadderBySlot(ParseLadderSlot(magic));
   if(li >= 0)
      g_maxLotLadders[li].failed++;
}

// A deal on a ladder magic. An exit deal means a ladder position closed --
// at the stop, a take-profit the trader added, by hand, or by stop-out --
// so the rest of the ladder's limits must not keep filling.
void HandleMaxLotLadderDeal(long magic, ulong deal)
{
   int li = FindLadderBySlot(ParseLadderSlot(magic));
   if(li < 0)
      return;
   ENUM_DEAL_ENTRY entry = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(deal, DEAL_ENTRY);
   if(entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY)
      BeginLadderClose(li, "a ladder position closed");
}

void BeginLadderClose(int li, string why)
{
   if(g_maxLotLadders[li].closing)
      return;
   g_maxLotLadders[li].closing = true;
   int cancelled = CancelLadderPendings(g_maxLotLadders[li].slot);
   g_maxLotLadders[li].lastCancelMs = GetTickCount();
   LogInfo(StringFormat("BridgeEA: MaxLot ladder %s closing (%s): cancelling %d remaining limit order(s)",
               g_maxLotLadders[li].ladderId, why, cancelled));
}

int CancelLadderPendings(int slot)
{
   int sent = 0;
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0)
         continue;
      long magic = OrderGetInteger(ORDER_MAGIC);
      if(!IsMaxLotLadderMagic(magic) || ParseLadderSlot(magic) != slot)
         continue;
      // Only a working order can be removed. One that is filling (the price
      // ran through it on the way to the stop), already has a remove in
      // flight, or is not yet accepted is refused locally with 4756; the
      // timer retry catches it if it is still there once it settles.
      ENUM_ORDER_STATE state = (ENUM_ORDER_STATE)OrderGetInteger(ORDER_STATE);
      if(state != ORDER_STATE_PLACED && state != ORDER_STATE_PARTIAL)
         continue;
      MqlTradeRequest req;
      MqlTradeResult  res;
      ZeroMemory(req);
      ZeroMemory(res);
      req.action = TRADE_ACTION_REMOVE;
      req.order  = ticket;
      if(OrderSendAsync(req, res))
         sent++;
      else
         LogError(StringFormat("BridgeEA: MaxLot cancel of order %I64u failed, err=%d retcode=%d comment=%s",
                               ticket, GetLastError(), res.retcode, res.comment));
   }
   return sent;
}

void FinishLadder(int li)
{
   int slot = g_maxLotLadders[li].slot;
   SendLadderStatus(li, "CLOSED");
   LogInfo(StringFormat("BridgeEA: MaxLot ladder %s closed", g_maxLotLadders[li].ladderId));
   g_maxLotLadders[li].active = false;
   GlobalVariableDel(LadderRiskVar(slot));
}

// OnTimer: keep counts current, notice a close OnTradeTransaction missed,
// keep re-cancelling until no limit is left, then end the ladder.
void MaxLotLadderUpdate()
{
   for(int li = 0; li < ArraySize(g_maxLotLadders); li++)
   {
      if(!g_maxLotLadders[li].active)
         continue;
      int filled, pending;
      CountLadderOrders(g_maxLotLadders[li].slot, filled, pending);

      // Fewer positions than last time can only mean one closed.
      if(!g_maxLotLadders[li].closing && filled < g_maxLotLadders[li].lastFilled)
         BeginLadderClose(li, "a ladder position closed");

      bool changed = filled != g_maxLotLadders[li].lastFilled || pending != g_maxLotLadders[li].lastPending;
      g_maxLotLadders[li].lastFilled = filled;
      g_maxLotLadders[li].lastPending = pending;

      if(g_maxLotLadders[li].closing)
      {
         if(pending > 0)
         {
            // A cancel can be refused; retry until none remain, but give the
            // removes already sent a second to land before sending more.
            if(GetTickCount() - g_maxLotLadders[li].lastCancelMs >= 1000)
            {
               CancelLadderPendings(g_maxLotLadders[li].slot);
               g_maxLotLadders[li].lastCancelMs = GetTickCount();
            }
         }
         else
            FinishLadder(li);
         continue;
      }

      // Nothing left at all (cancelled by CANCEL_PENDINGS/NUKE_ALL, or every
      // order refused) -- after a grace period so async submits have landed.
      if(filled == 0 && pending == 0 && TimeCurrent() - g_maxLotLadders[li].placedAt > 10)
      {
         FinishLadder(li);
         continue;
      }

      if(changed)
         SendLadderStatus(li, "ACTIVE");
   }

   // Compact finished entries.
   int keep = 0;
   for(int i = 0; i < ArraySize(g_maxLotLadders); i++)
   {
      if(!g_maxLotLadders[i].active)
         continue;
      if(keep != i)
         g_maxLotLadders[keep] = g_maxLotLadders[i];
      keep++;
   }
   ArrayResize(g_maxLotLadders, keep);
}

// OnInit: rebuild records for ladders that were live before a restart, from
// their magics and the persisted risk tag. The ladderId string is not
// persisted, so a restored ladder reports as "restored-<slot>".
void MaxLotLadderRestore()
{
   for(int slot = 0; slot < MAX_LOT_LADDER_SLOTS; slot++)
   {
      int filled, pending;
      CountLadderOrders(slot, filled, pending);
      if(filled == 0 && pending == 0)
      {
         if(GlobalVariableCheck(LadderRiskVar(slot)))
            GlobalVariableDel(LadderRiskVar(slot));
         continue;
      }
      string symbol = "";
      bool isBuy = true;
      double sl = 0;
      for(int i = PositionsTotal() - 1; i >= 0 && symbol == ""; i--)
      {
         if(PositionGetTicket(i) == 0)
            continue;
         long magic = PositionGetInteger(POSITION_MAGIC);
         if(!IsMaxLotLadderMagic(magic) || ParseLadderSlot(magic) != slot)
            continue;
         symbol = PositionGetString(POSITION_SYMBOL);
         isBuy = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY;
         sl = PositionGetDouble(POSITION_SL);
      }
      for(int i = OrdersTotal() - 1; i >= 0 && symbol == ""; i--)
      {
         if(OrderGetTicket(i) == 0)
            continue;
         long magic = OrderGetInteger(ORDER_MAGIC);
         if(!IsMaxLotLadderMagic(magic) || ParseLadderSlot(magic) != slot)
            continue;
         symbol = OrderGetString(ORDER_SYMBOL);
         isBuy = (ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE) == ORDER_TYPE_BUY_LIMIT;
         sl = OrderGetDouble(ORDER_SL);
      }
      // No persisted tag: assume HALF, which leaves the kill-switch armed --
      // the safe default when we cannot prove the trader chose otherwise.
      int risk = GlobalVariableCheck(LadderRiskVar(slot)) ? (int)GlobalVariableGet(LadderRiskVar(slot)) : 50;

      int li = ArraySize(g_maxLotLadders);
      ArrayResize(g_maxLotLadders, li + 1);
      g_maxLotLadders[li].active      = true;
      g_maxLotLadders[li].closing     = false;
      g_maxLotLadders[li].ladderId    = StringFormat("restored-%d", slot);
      g_maxLotLadders[li].symbol      = symbol;
      g_maxLotLadders[li].slot        = slot;
      g_maxLotLadders[li].isBuy       = isBuy;
      g_maxLotLadders[li].riskPercent = risk;
      g_maxLotLadders[li].slPrice     = sl;
      g_maxLotLadders[li].lot         = 0;
      g_maxLotLadders[li].submitted   = filled + pending;
      g_maxLotLadders[li].failed      = 0;
      g_maxLotLadders[li].lastFilled  = filled;
      g_maxLotLadders[li].lastPending = pending;
      g_maxLotLadders[li].placedAt    = TimeCurrent();
      g_maxLotLadders[li].lastCancelMs = 0;
      LogWarn(StringFormat("BridgeEA: MaxLot ladder restored in slot %d: %s, %d open, %d pending, %d%% risk%s",
                  slot, symbol, filled, pending, risk, risk == 100 ? " (kill-switch paused)" : ""));
   }
}

#endif // MAX_LOT_LADDER_MQH
