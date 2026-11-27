//+------------------------------------------------------------------+
//| TradeZones.mqh                                                    |
//| Execution tab "Zones" mode: DEPLOY/PAUSE/RESUME/REMOVE_TRADE_ZONE |
//+------------------------------------------------------------------+
//
// A Zone is a Buy or Sell price band on one symbol. One trader action places
// an equal-risk ladder of broker LIMIT orders inside it (BUY_LIMIT for a Buy
// zone, SELL_LIMIT for a Sell zone), every leg sharing the trader's stop loss
// and take profit. Nothing is sent at market and nothing waits for a trigger:
// the broker holds the orders, so a Zone keeps working while MT5 is closed.
// The app sizes nothing for the wire -- it sends prices and a risk percent,
// and this module sizes each leg from its own limit price and refuses the
// WHOLE ladder rather than trim it (MaxLotLadder.mqh's precedent: trimming
// would place something the trader never previewed).
//
// Geometry (BUY_ZONE; SELL_ZONE mirrors it):
//   near edge = upperPrice, far edge = lowerPrice
//   leg k (k = 0..n-1) rests at upper - k * (upper - lower) / n
//   stopLoss  < lowerPrice (strictly beyond the far edge, so no leg is on it)
//   takeProfit > upperPrice
//   the market must be ABOVE the zone (ask - upper >= the broker stop level)
// Risk: totalRiskPercent of balance is the loss if ONE whole ladder hits the
// stop; each leg takes an equal share, so deeper (cheaper) legs are larger.
//
// Lifecycle (TRADE_ZONES_STATUS reports `state`):
//   PENDING      limits resting
//   APPROACHING  PENDING, and price within approachPips of the near edge
//   ACTIVE       at least one leg is filled
//   PAUSED       limits cancelled by the trader or the kill-switch
//   REMOVING     removed, waiting to go flat so the legs keep their zoneId
//   DONE / EXPIRED / CANCELLED   terminal; listed until removed
//
// Reentries (scalping): when every position of a fill has closed AND every
// close was at the take profit, the same ladder is placed again, up to
// `reentries` times. Any other close -- stop loss, a manual close, REVERSE_ALL,
// the kill-switch -- ends the zone, so a losing zone can never reload. The
// exit kind is read from deal history (DEAL_REASON_TP), not only from the
// deal events, so a stop-out whose event is late is never mistaken for a win.
// Only one ladder is ever live, so exposure never exceeds totalRiskPercent.
//
// Governing invariant (shared with Rescue/Profit Cycle): nothing here may open
// exposure the trader did not ask for. Pause, remove, expiry, the kill-switch
// and a restart only ever CANCEL; nothing is re-placed after a restart.
//
// Magics: InpMagicBase + MTX_TRADE_ZONE_MAGIC_OFFSET + slot*10 + leg
// (MagicBands.mqh). 20 slots, up to 5 legs.
//
// Relies on helpers defined in BridgeEA.mq5 / BasketManager.mqh (MQL5
// resolves them across the compiled module regardless of include order):
// IsOurMagic, IsHedgingAccount, NormalizeVolume, NormalizePrice, ApplyLotCap,
// PipSize, GetFillingMode, ClosePositionAsync, SendLine, BuildEnvelope,
// SendTradeUpdate, SendRejectedUpdate, TakePendingCloseLatency, JsonExtract*,
// JsonEscape, EpochMillis, MoneyPerPriceUnitLoss/TruncateComment/
// WriteStateFile/ReadWholeFile (Common.mqh), g_emergencyHalt, InpMagicBase,
// InpRescueMagicOffset, InpProfitCycleMagicOffset, kPcMaxCycles, IsTesterMode
// and the Logging.mqh helpers.
//
#ifndef TRADE_ZONES_MQH
#define TRADE_ZONES_MQH

#define TZ_MAX_ZONES              20
#define TZ_SLOT_WIDTH             10
#define TZ_MAX_TRANCHES           5
#define TZ_DEFAULT_TRANCHES       3
#define TZ_MAX_REENTRIES          5
#define TZ_DEFAULT_APPROACH_PIPS  20.0
#define TZ_RISK_TOLERANCE         1.005 // 0.5% over budget, for tick-value rounding
#define TZ_MAX_RISK_PERCENT       20.0
#define TZ_EVAL_MS                500
#define TZ_PLACE_GRACE_SEC        10    // async submits need a moment to land
#define TZ_FLAT_SETTLE_SEC        2     // deal history needs a moment after the last position closes
#define TZ_CANCEL_RETRY_MS        1000
#define TZ_STATUS_FAST_MS         2000
#define TZ_STATUS_SLOW_MS         15000

struct TradeZone
{
   string   zoneId;
   string   symbol;
   int      slot;
   bool     isBuy;
   double   lower;
   double   upper;
   double   sl;
   double   tp;
   double   riskPercent;
   int      tranches;
   int      reentries;
   int      reentriesUsed;
   bool     alert;
   double   approachPips;
   long     expiresAtMs;    // UTC epoch ms, 0 = none
   string   state;
   string   lastReason;
   bool     paused;
   bool     removing;
   bool     closeOnRemove;
   bool     terminal;       // DONE / EXPIRED / CANCELLED
   bool     hadFill;        // a leg of the current ladder has filled
   bool     nonTpExit;      // a position of the current ladder closed other than at its take profit
   int      legsFilled;     // fills of the current ladder, for "2 of 3 filled"
   datetime placedAt;       // when the current ladder was submitted
   datetime flatSince;      // first time the ladder was seen flat after a fill (0 = not flat)
   uint     lastCancelMs;   // GetTickCount() of the last cancel / close sweep
   int      lastFilled;     // change detection for the status frame
   int      lastPending;
   string   lastStateSent;
};

struct TradeZoneStats
{
   int    filled;
   int    pending;
   double volume;
   double avgEntry;
   double pnl;
   double liveSl;
};

TradeZone g_tradeZones[];
bool      g_tzEnabled = true;
bool      g_tzDirty = false;
uint      g_tzLastEvalMs = 0;
uint      g_tzLastStatusMs = 0;
bool      g_tzReconciled = true; // false between a restore and its first reconcile (see TradeZonesReconcile)
uint      g_tzLoadedMs = 0;

//+------------------------------------------------------------------+
//| Magic band                                                        |
//+------------------------------------------------------------------+
long MagicForTradeZone(int slot, int leg)
{
   return InpMagicBase + MTX_TRADE_ZONE_MAGIC_OFFSET + (long)slot * TZ_SLOT_WIDTH + leg;
}

// Bounded above by Rescue's band, which starts at InpRescueMagicOffset.
bool IsTradeZoneMagic(long magic)
{
   long rel = magic - InpMagicBase;
   // Only while Zones are enabled: with the offsets overlapping (see
   // TradeZoneBandsValid) the band still belongs to Profit Cycle / Rescue.
   return g_tzEnabled && IsOurMagic(magic) && rel >= MTX_TRADE_ZONE_MAGIC_OFFSET && rel < InpRescueMagicOffset;
}

int ParseTradeZoneSlot(long magic)
{
   return (int)((magic - InpMagicBase - MTX_TRADE_ZONE_MAGIC_OFFSET) / TZ_SLOT_WIDTH);
}

int ParseTradeZoneLeg(long magic)
{
   return (int)((magic - InpMagicBase - MTX_TRADE_ZONE_MAGIC_OFFSET) % TZ_SLOT_WIDTH);
}

// The offsets are inputs, and nothing else checks their order. If the bands
// overlap, a Profit Cycle or Rescue leg could be read as a zone leg (or the
// reverse), so Zones stay off and the EA never advertises them.
bool TradeZoneBandsValid()
{
   if(InpProfitCycleMagicOffset + kPcMaxCycles > MTX_TRADE_ZONE_MAGIC_OFFSET)
      return false;
   if(MTX_TRADE_ZONE_MAGIC_OFFSET + TZ_MAX_ZONES * TZ_SLOT_WIDTH > InpRescueMagicOffset)
      return false;
   return true;
}

void TradeZonesInit()
{
   g_tzEnabled = TradeZoneBandsValid();
   if(!g_tzEnabled)
      LogError("BridgeEA: Trade Zones DISABLED - InpProfitCycleMagicOffset / InpRescueMagicOffset leave no room for the zone band [1600000, 1700000); see MagicBands.mqh");
}

//+------------------------------------------------------------------+
//| Lookup and live counts                                            |
//+------------------------------------------------------------------+
int FindTradeZoneById(string zoneId)
{
   for(int i = 0; i < ArraySize(g_tradeZones); i++)
      if(g_tradeZones[i].zoneId == zoneId)
         return i;
   return -1;
}

int FindTradeZoneBySlot(int slot)
{
   for(int i = 0; i < ArraySize(g_tradeZones); i++)
      if(g_tradeZones[i].slot == slot)
         return i;
   return -1;
}

void TradeZoneStatsFor(int slot, TradeZoneStats &st)
{
   st.filled = 0;
   st.pending = 0;
   st.volume = 0;
   st.avgEntry = 0;
   st.pnl = 0;
   st.liveSl = 0;
   double weighted = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetTicket(i) == 0)
         continue;
      long magic = PositionGetInteger(POSITION_MAGIC);
      if(!IsTradeZoneMagic(magic) || ParseTradeZoneSlot(magic) != slot)
         continue;
      double vol = PositionGetDouble(POSITION_VOLUME);
      st.filled++;
      st.volume += vol;
      weighted += vol * PositionGetDouble(POSITION_PRICE_OPEN);
      st.pnl += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      if(st.liveSl <= 0)
         st.liveSl = PositionGetDouble(POSITION_SL);
   }
   if(st.volume > 0)
      st.avgEntry = weighted / st.volume;
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      if(OrderGetTicket(i) == 0)
         continue;
      long magic = OrderGetInteger(ORDER_MAGIC);
      if(IsTradeZoneMagic(magic) && ParseTradeZoneSlot(magic) == slot)
         st.pending++;
   }
}

// Lowest slot with no zone record AND no leftover position/order on its
// magics (a zone from before a restart that was not restored), so a new zone
// can never adopt someone else's legs.
int AllocateTradeZoneSlot()
{
   for(int slot = 0; slot < TZ_MAX_ZONES; slot++)
   {
      if(FindTradeZoneBySlot(slot) >= 0)
         continue;
      TradeZoneStats st;
      TradeZoneStatsFor(slot, st);
      if(st.filled == 0 && st.pending == 0)
         return slot;
   }
   return -1;
}

// Keeps brace/bracket/quote characters out of a stored reason: the state file
// is read back with the flat-object JSON helpers.
string TradeZoneCleanReason(string text)
{
   StringReplace(text, "{", "(");
   StringReplace(text, "}", ")");
   StringReplace(text, "[", "(");
   StringReplace(text, "]", ")");
   StringReplace(text, "\"", "'");
   return StringSubstr(text, 0, 160);
}

void TradeZoneSetReason(int zi, string text)
{
   g_tradeZones[zi].lastReason = TradeZoneCleanReason(text);
   g_tzDirty = true;
}

//+------------------------------------------------------------------+
//| Cancelling and closing                                            |
//+------------------------------------------------------------------+
// Removes this slot's WORKING limit orders. One that is filling, or already
// has a remove in flight, is refused locally; the timer retries until none
// remain, so a failure here is logged but not fatal.
int CancelTradeZonePendings(int slot)
{
   int sent = 0;
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0)
         continue;
      long magic = OrderGetInteger(ORDER_MAGIC);
      if(!IsTradeZoneMagic(magic) || ParseTradeZoneSlot(magic) != slot)
         continue;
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
         LogError(StringFormat("BridgeEA: Zone cancel of order %I64u failed, err=%d retcode=%d comment=%s",
                               ticket, GetLastError(), res.retcode, res.comment));
   }
   return sent;
}

int CloseTradeZonePositions(int slot)
{
   int ordered = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      long magic = PositionGetInteger(POSITION_MAGIC);
      if(!IsTradeZoneMagic(magic) || ParseTradeZoneSlot(magic) != slot)
         continue;
      if(ClosePositionAsync(ticket))
         ordered++;
      else
         LogError(StringFormat("BridgeEA: Zone close of ticket %I64u failed, err=%d", ticket, GetLastError()));
   }
   return ordered;
}

// Throttled: a cancel that was refused (the order was mid-fill) is retried,
// but removes already sent get a second to land before more go out.
void TradeZoneCancelThrottled(int zi, int pending)
{
   if(pending <= 0)
      return;
   if(g_tradeZones[zi].lastCancelMs != 0 && GetTickCount() - g_tradeZones[zi].lastCancelMs < TZ_CANCEL_RETRY_MS)
      return;
   CancelTradeZonePendings(g_tradeZones[zi].slot);
   g_tradeZones[zi].lastCancelMs = GetTickCount();
}

void TradeZoneFinish(int zi, string state, string reason)
{
   g_tradeZones[zi].state = state;
   g_tradeZones[zi].terminal = true;
   g_tradeZones[zi].flatSince = 0;
   TradeZoneSetReason(zi, reason);
   CancelTradeZonePendings(g_tradeZones[zi].slot);
   g_tradeZones[zi].lastCancelMs = GetTickCount();
   LogInfo(StringFormat("BridgeEA: Zone %s %s (%s)", g_tradeZones[zi].zoneId, state, reason));
   g_tzDirty = true;
}

void TradeZoneDelete(int zi)
{
   int last = ArraySize(g_tradeZones) - 1;
   for(int i = zi; i < last; i++)
      g_tradeZones[i] = g_tradeZones[i + 1];
   ArrayResize(g_tradeZones, last);
   g_tzDirty = true;
}

//+------------------------------------------------------------------+
//| Distance and exit-kind helpers                                    |
//+------------------------------------------------------------------+
// Pips from the market to the near edge; 0 at or inside it, -1 unreadable.
double TradeZoneDistancePips(int zi)
{
   MqlTick tick;
   double pip = PipSize(g_tradeZones[zi].symbol);
   if(pip <= 0 || !SymbolInfoTick(g_tradeZones[zi].symbol, tick) || tick.bid <= 0 || tick.ask <= 0)
      return -1;
   double dist = g_tradeZones[zi].isBuy ? (tick.ask - g_tradeZones[zi].upper) : (g_tradeZones[zi].lower - tick.bid);
   return dist > 0 ? dist / pip : 0;
}

// True only when this slot closed at least one position since `since` AND
// every close was at the take profit. Anything unreadable answers false: the
// safe answer is "do not reenter".
bool TradeZoneClosedOnlyAtTp(int slot, datetime since)
{
   if(!HistorySelect(since - 5, TimeCurrent() + 60))
      return false;
   int closes = 0;
   int total = HistoryDealsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong deal = HistoryDealGetTicket(i);
      if(deal == 0)
         continue;
      long magic = HistoryDealGetInteger(deal, DEAL_MAGIC);
      if(!IsTradeZoneMagic(magic) || ParseTradeZoneSlot(magic) != slot)
         continue;
      long entry = HistoryDealGetInteger(deal, DEAL_ENTRY);
      if(entry != DEAL_ENTRY_OUT && entry != DEAL_ENTRY_OUT_BY)
         continue;
      closes++;
      if(HistoryDealGetInteger(deal, DEAL_REASON) != DEAL_REASON_TP)
         return false;
   }
   return closes > 0;
}

//+------------------------------------------------------------------+
//| Placing the ladder                                                |
//+------------------------------------------------------------------+
// Sizes, pre-checks and submits every leg of zone `zi`. All-or-nothing up to
// the point of submission: any failed check returns false with `why` and sends
// nothing. Used for the first placement, a resume, and every reentry.
bool PlaceTradeZoneLadder(int zi, string &why)
{
   string symbol = g_tradeZones[zi].symbol;
   bool isBuy = g_tradeZones[zi].isBuy;
   int n = g_tradeZones[zi].tranches;
   double sl = NormalizePrice(symbol, g_tradeZones[zi].sl);
   double tp = NormalizePrice(symbol, g_tradeZones[zi].tp);

   if(g_tradeZones[zi].expiresAtMs > 0 && EpochMillis() >= g_tradeZones[zi].expiresAtMs)
   {
      why = "the zone has expired";
      return false;
   }
   if(g_emergencyHalt)
   {
      why = "safety lockout is active";
      return false;
   }
   if(!MQLInfoInteger(MQL_TRADE_ALLOWED))
   {
      why = "AutoTrading is off";
      return false;
   }
   if(!IsHedgingAccount())
   {
      why = "Zones need a hedging account";
      return false;
   }
   if(!SymbolSelect(symbol, true))
   {
      why = "unknown symbol";
      return false;
   }
   MqlTick tick;
   if(!SymbolInfoTick(symbol, tick) || tick.bid <= 0 || tick.ask <= 0)
   {
      why = "no live quote";
      return false;
   }
   double moneyPerPrice = MoneyPerPriceUnitLoss(symbol);
   if(moneyPerPrice <= 0)
   {
      why = "symbol tick value unavailable";
      return false;
   }
   double point = SymbolInfoDouble(symbol, SYMBOL_POINT);
   double stopsDist = (double)SymbolInfoInteger(symbol, SYMBOL_TRADE_STOPS_LEVEL) * point;
   double spread = tick.ask - tick.bid;
   // A limit must rest at least the stop level (and always more than a point)
   // away from the side of the market that fills it.
   double minGap = MathMax(stopsDist, point);

   double width = g_tradeZones[zi].upper - g_tradeZones[zi].lower;
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double budget = balance * g_tradeZones[zi].riskPercent / 100.0;
   if(width <= 0 || budget <= 0 || n < 1 || n > TZ_MAX_TRANCHES)
   {
      why = "invalid zone";
      return false;
   }

   double prices[];
   double lots[];
   ArrayResize(prices, n);
   ArrayResize(lots, n);
   double loss = 0, margin = 0;
   for(int k = 0; k < n; k++)
   {
      double level = NormalizePrice(symbol, isBuy ? g_tradeZones[zi].upper - k * width / n
                                                    : g_tradeZones[zi].lower + k * width / n);
      double gap = isBuy ? tick.ask - level : level - tick.bid;
      if(gap < minGap)
      {
         why = isBuy ? "price is inside or too close to this Buy zone" : "price is inside or too close to this Sell zone";
         return false;
      }
      double dist = isBuy ? level - sl : sl - level;
      // A buy's stop triggers on the bid and a sell's on the ask, so the broker
      // measures the stop from the far side of the spread (MaxLotLadder.mqh).
      if(dist <= 0 || dist - spread < stopsDist)
      {
         why = StringFormat("leg %d is inside the broker stop distance", k + 1);
         return false;
      }
      double reward = isBuy ? tp - level : level - tp;
      if(reward <= 0 || reward - spread < stopsDist)
      {
         why = StringFormat("take profit is too close to leg %d", k + 1);
         return false;
      }
      double lot = NormalizeVolume(symbol, ApplyLotCap((budget / n) / (dist * moneyPerPrice)));
      if(lot <= 0)
      {
         why = StringFormat("leg %d is below the broker minimum lot at this risk", k + 1);
         return false;
      }
      prices[k] = level;
      lots[k] = lot;
      loss += lot * dist * moneyPerPrice;
      double m = 0;
      if(!OrderCalcMargin(isBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, symbol, lot, level, m))
      {
         why = StringFormat("margin calculation failed, err=%d", GetLastError());
         return false;
      }
      margin += m;
   }
   if(loss > budget * TZ_RISK_TOLERANCE)
   {
      why = StringFormat("would lose %.2f at the stop, more than %.2f%% of balance (%.2f)", loss, g_tradeZones[zi].riskPercent, budget);
      return false;
   }
   double freeMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
   if(margin > freeMargin)
   {
      why = StringFormat("needs %.2f margin with every limit filled, only %.2f free", margin, freeMargin);
      return false;
   }
   int limitOrders = (int)AccountInfoInteger(ACCOUNT_LIMIT_ORDERS);
   int liveNow = PositionsTotal() + OrdersTotal();
   if(limitOrders > 0 && liveNow + n > limitOrders)
   {
      why = StringFormat("%d orders would exceed the broker cap of %d open positions + pending orders", n, limitOrders);
      return false;
   }

   // Broker expiry: only when the symbol allows it. Otherwise the timer
   // cancels at expiry anyway (TradeZonesUpdate).
   datetime expiry = 0;
   ENUM_ORDER_TYPE_TIME typeTime = ORDER_TIME_GTC;
   if(g_tradeZones[zi].expiresAtMs > 0)
   {
      long allowed = SymbolInfoInteger(symbol, SYMBOL_EXPIRATION_MODE);
      if((allowed & SYMBOL_EXPIRATION_SPECIFIED) != 0)
      {
         typeTime = ORDER_TIME_SPECIFIED;
         expiry = TimeTradeServer() + (datetime)(g_tradeZones[zi].expiresAtMs / 1000 - (long)TimeGMT());
      }
   }

   // From here the ladder is committed: persist first, so a crash mid-send
   // leaves a record. Restore never re-sends; any order that did reach the
   // broker keeps resting with its stop loss and is reconciled on the next start.
   g_tradeZones[zi].hadFill = false;
   g_tradeZones[zi].nonTpExit = false;
   g_tradeZones[zi].legsFilled = 0;
   g_tradeZones[zi].flatSince = 0;
   g_tradeZones[zi].placedAt = TimeCurrent();
   g_tradeZones[zi].state = "PENDING";
   g_tradeZones[zi].lastReason = "";
   PersistTradeZones();

   int failed = 0;
   for(int k = 0; k < n; k++)
   {
      MqlTradeRequest req;
      MqlTradeResult  res;
      ZeroMemory(req);
      ZeroMemory(res);
      req.action       = TRADE_ACTION_PENDING;
      req.symbol       = symbol;
      req.volume       = lots[k];
      req.type         = isBuy ? ORDER_TYPE_BUY_LIMIT : ORDER_TYPE_SELL_LIMIT;
      req.price        = prices[k];
      req.sl           = sl;
      req.tp           = tp;
      req.magic        = (ulong)MagicForTradeZone(g_tradeZones[zi].slot, k);
      req.comment      = TruncateComment(StringFormat("Zone-T%d", k + 1));
      req.type_filling = GetFillingMode(symbol);
      req.type_time    = typeTime;
      req.expiration   = expiry;
      if(!OrderSendAsync(req, res))
      {
         failed++;
         LogError(StringFormat("BridgeEA: Zone %s leg %d submit failed, err=%d retcode=%d", g_tradeZones[zi].zoneId, k + 1, GetLastError(), res.retcode));
      }
   }
   if(failed == n)
   {
      why = "the terminal refused every order";
      return false;
   }
   if(failed > 0)
      TradeZoneSetReason(zi, StringFormat("%d of %d limit orders could not be sent", failed, n));
   LogInfo(StringFormat("BridgeEA: Zone %s placed: %s %s x%d limits %s - %s, stop %s, take profit %s, risk %.2f%% (%.2f of balance %.2f), slot %d",
                        g_tradeZones[zi].zoneId, isBuy ? "BUY" : "SELL", symbol, n,
                        DoubleToString(prices[0], 8), DoubleToString(prices[n - 1], 8),
                        DoubleToString(sl, 8), DoubleToString(tp, 8),
                        g_tradeZones[zi].riskPercent, loss, balance, g_tradeZones[zi].slot));
   g_tzDirty = true;
   return true;
}

//+------------------------------------------------------------------+
//| Commands                                                          |
//+------------------------------------------------------------------+
void RejectTradeZone(string zoneId, string reason, const string &payloadJson)
{
   LogError("BridgeEA: DEPLOY_TRADE_ZONE rejected - " + reason + ": " + payloadJson);
   SendRejectedUpdate(zoneId, reason);
}

void HandleDeployTradeZone(const string &payloadJson)
{
   string zoneId, symbol, direction;
   if(!JsonExtractString(payloadJson, "zoneId", zoneId))
   {
      LogError("BridgeEA: DEPLOY_TRADE_ZONE missing zoneId, cannot report, discarding: " + payloadJson);
      return;
   }
   double lower = 0, upper = 0, sl = 0, tp = 0, risk = 0;
   bool hasSymbol = JsonExtractString(payloadJson, "symbol", symbol);
   bool hasDir    = JsonExtractString(payloadJson, "direction", direction);
   bool hasLower  = JsonExtractNumber(payloadJson, "lowerPrice", lower);
   bool hasUpper  = JsonExtractNumber(payloadJson, "upperPrice", upper);
   bool hasSl     = JsonExtractNumber(payloadJson, "stopLoss", sl);
   bool hasTp     = JsonExtractNumber(payloadJson, "takeProfit", tp);
   bool hasRisk   = JsonExtractNumber(payloadJson, "totalRiskPercent", risk);

   if(!g_tzEnabled)
   {
      RejectTradeZone(zoneId, "Zones are disabled on this EA (magic offsets overlap)", payloadJson);
      return;
   }
   if(g_emergencyHalt)
   {
      RejectTradeZone(zoneId, "safety lockout is active", payloadJson);
      return;
   }
   if(!hasSymbol || !hasDir || !hasLower || !hasUpper || !hasSl || !hasTp || !hasRisk)
   {
      RejectTradeZone(zoneId, "missing field", payloadJson);
      return;
   }
   if(direction != "BUY_ZONE" && direction != "SELL_ZONE")
   {
      RejectTradeZone(zoneId, "direction must be BUY_ZONE or SELL_ZONE", payloadJson);
      return;
   }
   bool isBuy = (direction == "BUY_ZONE");
   if(lower <= 0 || upper <= lower)
   {
      RejectTradeZone(zoneId, "the zone's top price must be above its bottom price", payloadJson);
      return;
   }
   // No stop loss, no order: required, and strictly beyond the far edge.
   if(sl <= 0 || (isBuy ? sl >= lower : sl <= upper))
   {
      RejectTradeZone(zoneId, isBuy ? "stop loss must be below the zone" : "stop loss must be above the zone", payloadJson);
      return;
   }
   if(tp <= 0 || (isBuy ? tp <= upper : tp >= lower))
   {
      RejectTradeZone(zoneId, isBuy ? "take profit must be above the zone" : "take profit must be below the zone", payloadJson);
      return;
   }
   if(risk <= 0 || risk > TZ_MAX_RISK_PERCENT)
   {
      RejectTradeZone(zoneId, "totalRiskPercent must be above 0 and at most 20", payloadJson);
      return;
   }

   // Optional fields. JsonExtractNumber reads a JSON null as 0, so a value of
   // 0 or less always means "not given" (the app omits nulls regardless).
   int tranches = TZ_DEFAULT_TRANCHES;
   double f = 0;
   if(JsonExtractNumber(payloadJson, "tranches", f) && f > 0)
      tranches = (int)MathRound(f);
   if(tranches < 1 || tranches > TZ_MAX_TRANCHES)
   {
      RejectTradeZone(zoneId, StringFormat("tranches must be 1..%d", TZ_MAX_TRANCHES), payloadJson);
      return;
   }
   int reentries = 0;
   f = 0;
   if(JsonExtractNumber(payloadJson, "reentries", f) && f > 0)
      reentries = (int)MathRound(f);
   if(reentries < 0 || reentries > TZ_MAX_REENTRIES)
   {
      RejectTradeZone(zoneId, StringFormat("reentries must be 0..%d", TZ_MAX_REENTRIES), payloadJson);
      return;
   }
   bool alert = false;
   JsonExtractBool(payloadJson, "alert", alert);
   double approach = TZ_DEFAULT_APPROACH_PIPS;
   f = 0;
   if(JsonExtractNumber(payloadJson, "approachPips", f) && f > 0)
      approach = MathMin(f, 5000.0);
   long expiresAtMs = 0;
   f = 0;
   if(JsonExtractNumber(payloadJson, "expiresAt", f) && f > 0)
      expiresAtMs = (long)f;
   if(expiresAtMs > 0 && expiresAtMs <= EpochMillis())
   {
      RejectTradeZone(zoneId, "the expiry time has already passed", payloadJson);
      return;
   }
   bool startPaused = false;
   JsonExtractBool(payloadJson, "startPaused", startPaused);

   if(!SymbolSelect(symbol, true))
   {
      RejectTradeZone(zoneId, "unknown symbol", payloadJson);
      return;
   }

   // The same zoneId replaces its zone, but only one with nothing live: a
   // replace must never orphan a position or a resting order.
   int existing = FindTradeZoneById(zoneId);
   if(existing >= 0)
   {
      // Only a FINISHED zone may be replaced. Orders sent with OrderSendAsync
      // are not visible in OrdersTotal() until the server acknowledges them,
      // so "nothing live" cannot be trusted for a zone that is still working:
      // a repeated DEPLOY (a retry, a double delivery, a resend after a
      // reconnect) would otherwise reuse the slot and place a second ladder.
      TradeZoneStats st;
      TradeZoneStatsFor(g_tradeZones[existing].slot, st);
      if(!g_tradeZones[existing].terminal || st.filled > 0 || st.pending > 0)
      {
         RejectTradeZone(zoneId, "this zone already exists; remove it first", payloadJson);
         return;
      }
      TradeZoneDelete(existing);
   }
   if(ArraySize(g_tradeZones) >= TZ_MAX_ZONES)
   {
      RejectTradeZone(zoneId, StringFormat("%d zones already exist; remove one first", TZ_MAX_ZONES), payloadJson);
      return;
   }
   int slot = AllocateTradeZoneSlot();
   if(slot < 0)
   {
      RejectTradeZone(zoneId, "no free zone slot", payloadJson);
      return;
   }

   int zi = ArraySize(g_tradeZones);
   ArrayResize(g_tradeZones, zi + 1);
   g_tradeZones[zi].zoneId        = zoneId;
   g_tradeZones[zi].symbol        = symbol;
   g_tradeZones[zi].slot          = slot;
   g_tradeZones[zi].isBuy         = isBuy;
   g_tradeZones[zi].lower         = lower;
   g_tradeZones[zi].upper         = upper;
   g_tradeZones[zi].sl            = sl;
   g_tradeZones[zi].tp            = tp;
   g_tradeZones[zi].riskPercent   = risk;
   g_tradeZones[zi].tranches      = tranches;
   g_tradeZones[zi].reentries     = reentries;
   g_tradeZones[zi].reentriesUsed = 0;
   g_tradeZones[zi].alert         = alert;
   g_tradeZones[zi].approachPips  = approach;
   g_tradeZones[zi].expiresAtMs   = expiresAtMs;
   g_tradeZones[zi].state         = "PENDING";
   g_tradeZones[zi].lastReason    = "";
   g_tradeZones[zi].paused        = false;
   g_tradeZones[zi].removing      = false;
   g_tradeZones[zi].closeOnRemove = false;
   g_tradeZones[zi].terminal      = false;
   g_tradeZones[zi].hadFill       = false;
   g_tradeZones[zi].nonTpExit     = false;
   g_tradeZones[zi].legsFilled    = 0;
   g_tradeZones[zi].placedAt      = TimeCurrent();
   g_tradeZones[zi].flatSince     = 0;
   g_tradeZones[zi].lastCancelMs  = 0;
   g_tradeZones[zi].lastFilled    = 0;
   g_tradeZones[zi].lastPending   = 0;
   g_tradeZones[zi].lastStateSent = "";

   if(startPaused)
   {
      g_tradeZones[zi].paused = true;
      g_tradeZones[zi].state = "PAUSED";
      TradeZoneSetReason(zi, "created paused");
   }
   else
   {
      string why = "";
      if(!PlaceTradeZoneLadder(zi, why))
      {
         TradeZoneDelete(zi);
         PersistTradeZones();
         RejectTradeZone(zoneId, why, payloadJson);
         SendTradeZonesStatus();
         return;
      }
   }
   PersistTradeZones();
   SendTradeZonesStatus();
}

void HandlePauseTradeZone(const string &payloadJson)
{
   string zoneId;
   if(!JsonExtractString(payloadJson, "zoneId", zoneId))
   {
      LogError("BridgeEA: PAUSE_TRADE_ZONE missing zoneId: " + payloadJson);
      return;
   }
   int zi = FindTradeZoneById(zoneId);
   if(zi < 0)
   {
      LogWarn("BridgeEA: PAUSE_TRADE_ZONE unknown zone " + zoneId);
      SendTradeZonesStatus();
      return;
   }
   if(!g_tradeZones[zi].terminal && !g_tradeZones[zi].removing)
   {
      g_tradeZones[zi].paused = true;
      g_tradeZones[zi].state = "PAUSED";
      TradeZoneSetReason(zi, "paused");
      CancelTradeZonePendings(g_tradeZones[zi].slot);
      g_tradeZones[zi].lastCancelMs = GetTickCount();
   }
   PersistTradeZones();
   SendTradeZonesStatus();
}

void HandleResumeTradeZone(const string &payloadJson)
{
   string zoneId;
   if(!JsonExtractString(payloadJson, "zoneId", zoneId))
   {
      LogError("BridgeEA: RESUME_TRADE_ZONE missing zoneId: " + payloadJson);
      return;
   }
   int zi = FindTradeZoneById(zoneId);
   if(zi < 0)
   {
      LogWarn("BridgeEA: RESUME_TRADE_ZONE unknown zone " + zoneId);
      SendTradeZonesStatus();
      return;
   }
   if(g_tradeZones[zi].terminal || g_tradeZones[zi].removing || !g_tradeZones[zi].paused)
   {
      LogWarn("BridgeEA: RESUME_TRADE_ZONE ignored for " + zoneId + " - it is not paused");
      SendTradeZonesStatus();
      return;
   }
   if(g_emergencyHalt)
   {
      SendRejectedUpdate(zoneId, "safety lockout is active");
      return;
   }
   TradeZoneStats st;
   TradeZoneStatsFor(g_tradeZones[zi].slot, st);
   // A zone whose positions closed while it was paused must not reload after a
   // stop-out or a manual close: only a take-profit exit may continue.
   if(g_tradeZones[zi].hadFill && st.filled == 0
      && (g_tradeZones[zi].nonTpExit || !TradeZoneClosedOnlyAtTp(g_tradeZones[zi].slot, g_tradeZones[zi].placedAt)))
   {
      TradeZoneFinish(zi, "DONE", "closed before take profit");
      SendRejectedUpdate(zoneId, "the zone closed before its take profit, so it cannot be resumed");
      PersistTradeZones();
      SendTradeZonesStatus();
      return;
   }
   g_tradeZones[zi].paused = false;
   if(st.filled > 0)
   {
      // Open positions: do not stack a second ladder on them. The zone goes
      // back to watching, and reenters (if it has any left) once they close.
      g_tradeZones[zi].state = "ACTIVE";
      TradeZoneSetReason(zi, "");
   }
   else
   {
      string why = "";
      if(!PlaceTradeZoneLadder(zi, why))
      {
         g_tradeZones[zi].paused = true;
         g_tradeZones[zi].state = "PAUSED";
         TradeZoneSetReason(zi, "could not resume: " + why);
         SendRejectedUpdate(zoneId, why);
      }
   }
   PersistTradeZones();
   SendTradeZonesStatus();
}

void HandleRemoveTradeZone(const string &payloadJson)
{
   string zoneId;
   if(!JsonExtractString(payloadJson, "zoneId", zoneId))
   {
      LogError("BridgeEA: REMOVE_TRADE_ZONE missing zoneId: " + payloadJson);
      return;
   }
   int zi = FindTradeZoneById(zoneId);
   if(zi < 0)
   {
      LogWarn("BridgeEA: REMOVE_TRADE_ZONE unknown zone " + zoneId);
      SendTradeZonesStatus();
      return;
   }
   bool closePositions = false;
   JsonExtractBool(payloadJson, "closePositions", closePositions);
   g_tradeZones[zi].removing = true;
   g_tradeZones[zi].closeOnRemove = closePositions;
   g_tradeZones[zi].state = "REMOVING";
   // Always cancel the limits. Positions are closed only on request; without
   // it the record stays until they are flat so the legs keep their zoneId.
   CancelTradeZonePendings(g_tradeZones[zi].slot);
   g_tradeZones[zi].lastCancelMs = GetTickCount();
   if(closePositions)
      CloseTradeZonePositions(g_tradeZones[zi].slot);
   g_tzDirty = true;
   PersistTradeZones();
   SendTradeZonesStatus();
}

//+------------------------------------------------------------------+
//| Broker refusals, deals and the kill-switch                        |
//+------------------------------------------------------------------+
// A broker refusal of one zone order (OnTradeTransaction's REQUEST arm, via
// ReportRejectedRequest). The caller reports the TRADE_UPDATE; this records
// why on the zone so the card can say it.
void TradeZoneNoteRejected(long magic, string comment)
{
   int zi = FindTradeZoneBySlot(ParseTradeZoneSlot(magic));
   if(zi < 0)
      return;
   TradeZoneSetReason(zi, StringLen(comment) > 0 ? "broker refused a limit order: " + comment : "broker refused a limit order");
}

// A deal on a zone magic. An entry deal is a leg filling; an exit deal is a
// position closing, and a close that was not at the take profit ends the zone's
// reentries (the history check in the update loop is the authoritative one).
void HandleTradeZoneDeal(long magic, ulong dealTicket)
{
   int zi = FindTradeZoneBySlot(ParseTradeZoneSlot(magic));
   string zoneId = (zi >= 0) ? g_tradeZones[zi].zoneId : "";
   string tranche = StringFormat("Zone-T%d", ParseTradeZoneLeg(magic) + 1);

   ulong  positionId     = (ulong)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);
   long   entry          = HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
   double price          = HistoryDealGetDouble(dealTicket, DEAL_PRICE);
   double volume         = HistoryDealGetDouble(dealTicket, DEAL_VOLUME);
   double dealProfit     = HistoryDealGetDouble(dealTicket, DEAL_PROFIT);
   double dealCommission = HistoryDealGetDouble(dealTicket, DEAL_COMMISSION);
   double dealSwap       = HistoryDealGetDouble(dealTicket, DEAL_SWAP);

   if(entry == DEAL_ENTRY_IN)
   {
      if(zi >= 0)
      {
         g_tradeZones[zi].hadFill = true;
         g_tradeZones[zi].legsFilled++;
         g_tradeZones[zi].flatSince = 0;
         if(!g_tradeZones[zi].paused && !g_tradeZones[zi].removing && !g_tradeZones[zi].terminal)
            g_tradeZones[zi].state = "ACTIVE";
         g_tzDirty = true;
      }
      SendTradeUpdate(zoneId, (long)positionId, "FILLED", price, volume, tranche, dealProfit, dealCommission, dealSwap);
   }
   else if(entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY)
   {
      bool stillOpen = PositionSelectByTicket(positionId);
      long latency = TakePendingCloseLatency((long)positionId, GetTickCount());
      SendTradeUpdate(zoneId, (long)positionId, stillOpen ? "PARTIAL" : "CLOSED", price, volume, tranche, dealProfit, dealCommission, dealSwap, latency);
      if(zi >= 0 && HistoryDealGetInteger(dealTicket, DEAL_REASON) != DEAL_REASON_TP)
      {
         g_tradeZones[zi].nonTpExit = true;
         g_tzDirty = true;
      }
   }
   PersistTradeZones();
}

// Called from CheckEquityKillSwitch right after the trip: the pending orders
// are already cancelled and the positions hedged or closed. A zone that never
// filled is only paused (the trader can resume it); one that filled is over.
// Neither can ever place anything again on its own.
void TradeZonesOnKillSwitch()
{
   for(int zi = 0; zi < ArraySize(g_tradeZones); zi++)
   {
      if(g_tradeZones[zi].terminal || g_tradeZones[zi].removing)
         continue;
      if(g_tradeZones[zi].hadFill)
         TradeZoneFinish(zi, "DONE", "kill-switch");
      else
      {
         g_tradeZones[zi].paused = true;
         g_tradeZones[zi].state = "PAUSED";
         TradeZoneSetReason(zi, "kill-switch");
         CancelTradeZonePendings(g_tradeZones[zi].slot);
      }
   }
   PersistTradeZones();
   SendTradeZonesStatus();
}

//+------------------------------------------------------------------+
//| Status frame                                                      |
//+------------------------------------------------------------------+
string TradeZoneBoolJson(bool b)
{
   return b ? "true" : "false";
}

string TradeZoneStatusJson(int zi)
{
   TradeZoneStats st;
   TradeZoneStatsFor(g_tradeZones[zi].slot, st);
   double distance = TradeZoneDistancePips(zi);
   string j = StringFormat("{\"zoneId\":\"%s\",\"symbol\":\"%s\",\"direction\":\"%s\",\"lowerPrice\":%s,\"upperPrice\":%s,\"state\":\"%s\"",
                           JsonEscape(g_tradeZones[zi].zoneId), JsonEscape(g_tradeZones[zi].symbol),
                           g_tradeZones[zi].isBuy ? "BUY_ZONE" : "SELL_ZONE",
                           DoubleToString(g_tradeZones[zi].lower, 8), DoubleToString(g_tradeZones[zi].upper, 8),
                           g_tradeZones[zi].state);
   if(StringLen(g_tradeZones[zi].lastReason) > 0)
      j += StringFormat(",\"lastReason\":\"%s\"", JsonEscape(g_tradeZones[zi].lastReason));
   j += StringFormat(",\"distancePips\":%s,\"tranchesPlanned\":%d,\"tranchesFilled\":%d,\"openVolume\":%s",
                     DoubleToString(distance > 0 ? distance : 0, 1), g_tradeZones[zi].tranches,
                     g_tradeZones[zi].legsFilled, DoubleToString(st.volume, 2));
   // A volume-weighted entry only exists once something is open: never a
   // divide by a zero volume (TradeZoneStatsFor guards it).
   if(st.volume > 0)
      j += StringFormat(",\"avgEntry\":%s", DoubleToString(st.avgEntry, 8));
   double liveSl = (st.liveSl > 0) ? st.liveSl : g_tradeZones[zi].sl;
   j += StringFormat(",\"stopLoss\":%s,\"takeProfit\":%s,\"totalRiskPercent\":%s,\"floatingPnl\":%s,\"alert\":%s,\"reentries\":%d,\"reentriesUsed\":%d}",
                     DoubleToString(liveSl, 8), DoubleToString(g_tradeZones[zi].tp, 8),
                     DoubleToString(g_tradeZones[zi].riskPercent, 2), DoubleToString(st.pnl, 2),
                     TradeZoneBoolJson(g_tradeZones[zi].alert), g_tradeZones[zi].reentries, g_tradeZones[zi].reentriesUsed);
   return j;
}

// Sent on every change, on a fast cadence while a zone is near price or live,
// slowly otherwise, and on EVERY connect even with no zones: the bridge reads
// its arrival as "this EA supports Zones" (a missing one fails closed).
void SendTradeZonesStatus()
{
   if(!g_tzEnabled || IsTesterMode())
      return;
   string zones = "";
   for(int zi = 0; zi < ArraySize(g_tradeZones); zi++)
   {
      if(zi > 0)
         zones += ",";
      zones += TradeZoneStatusJson(zi);
      g_tradeZones[zi].lastStateSent = g_tradeZones[zi].state;
   }
   string payload = StringFormat("{\"zones\":[%s],\"timestamp\":%I64d}", zones, EpochMillis());
   SendLine(BuildEnvelope("TRADE_ZONES_STATUS", payload));
   g_tzLastStatusMs = GetTickCount();
   g_tzDirty = false;
}

//+------------------------------------------------------------------+
//| OnTimer loop                                                      |
//+------------------------------------------------------------------+
void TradeZonesUpdate()
{
   if(!g_tzEnabled || IsTesterMode())
      return;
   uint now = GetTickCount();
   if(now - g_tzLastEvalMs < TZ_EVAL_MS)
      return;
   g_tzLastEvalMs = now;
   // Nothing is evaluated until the loaded zones have been reconciled with a
   // synced terminal (or 60 s have passed, so a zone is never stuck unmanaged).
   if(!g_tzReconciled)
   {
      if((TerminalInfoInteger(TERMINAL_CONNECTED) && now - g_tzLoadedMs >= 3000) || now - g_tzLoadedMs >= 60000)
         TradeZonesReconcile();
      else
         return;
   }
   if(ArraySize(g_tradeZones) == 0)
   {
      if(now - g_tzLastStatusMs >= TZ_STATUS_SLOW_MS)
         SendTradeZonesStatus();
      return;
   }

   long nowMs = EpochMillis();
   bool anyLive = false;
   bool persistNeeded = false;
   for(int zi = ArraySize(g_tradeZones) - 1; zi >= 0; zi--)
   {
      TradeZoneStats st;
      TradeZoneStatsFor(g_tradeZones[zi].slot, st);
      if(st.filled != g_tradeZones[zi].lastFilled || st.pending != g_tradeZones[zi].lastPending)
      {
         g_tradeZones[zi].lastFilled = st.filled;
         g_tradeZones[zi].lastPending = st.pending;
         g_tzDirty = true;
      }

      // 1. Removed: cancel, optionally close, and forget once flat.
      if(g_tradeZones[zi].removing)
      {
         TradeZoneCancelThrottled(zi, st.pending);
         if(g_tradeZones[zi].closeOnRemove && st.filled > 0 && GetTickCount() - g_tradeZones[zi].lastCancelMs >= TZ_CANCEL_RETRY_MS)
         {
            CloseTradeZonePositions(g_tradeZones[zi].slot);
            g_tradeZones[zi].lastCancelMs = GetTickCount();
         }
         if(st.filled == 0 && st.pending == 0)
         {
            LogInfo("BridgeEA: Zone " + g_tradeZones[zi].zoneId + " removed");
            TradeZoneDelete(zi);
            persistNeeded = true;
         }
         continue;
      }

      // 2. Finished: only sweep strays.
      if(g_tradeZones[zi].terminal)
      {
         TradeZoneCancelThrottled(zi, st.pending);
         continue;
      }

      if(st.filled > 0 && !g_tradeZones[zi].hadFill)
      {
         g_tradeZones[zi].hadFill = true;
         g_tzDirty = true;
      }

      // 3. Paused: no limits may rest.
      if(g_tradeZones[zi].paused)
      {
         TradeZoneCancelThrottled(zi, st.pending);
         continue;
      }

      bool expired = g_tradeZones[zi].expiresAtMs > 0 && nowMs >= g_tradeZones[zi].expiresAtMs;
      if(expired)
      {
         TradeZoneCancelThrottled(zi, st.pending);
         if(st.filled == 0 && st.pending == 0)
         {
            TradeZoneFinish(zi, "EXPIRED", "expired");
            persistNeeded = true;
            continue;
         }
      }

      // 4. A fill that has gone flat: settle, then reenter or finish.
      if(g_tradeZones[zi].hadFill && st.filled == 0)
      {
         if(st.pending > 0)
         {
            TradeZoneCancelThrottled(zi, st.pending);
            continue;
         }
         if(g_tradeZones[zi].flatSince == 0)
            g_tradeZones[zi].flatSince = TimeCurrent();
         if(TimeCurrent() - g_tradeZones[zi].flatSince < TZ_FLAT_SETTLE_SEC)
            continue;
         bool tpOnly = !g_tradeZones[zi].nonTpExit && TradeZoneClosedOnlyAtTp(g_tradeZones[zi].slot, g_tradeZones[zi].placedAt);
         if(tpOnly && !expired && !g_emergencyHalt && g_tradeZones[zi].reentriesUsed < g_tradeZones[zi].reentries)
         {
            string why = "";
            if(PlaceTradeZoneLadder(zi, why))
            {
               // Counted only once the ladder is actually out: the bridge adds
               // each increase to the trader's entries-per-day.
               g_tradeZones[zi].reentriesUsed++;
               LogInfo(StringFormat("BridgeEA: Zone %s reentry %d of %d placed", g_tradeZones[zi].zoneId,
                                    g_tradeZones[zi].reentriesUsed, g_tradeZones[zi].reentries));
            }
            else
               TradeZoneFinish(zi, "DONE", "reentry not placed: " + why);
         }
         else if(tpOnly && !expired)
            TradeZoneFinish(zi, "DONE", "take profit reached");
         else
            TradeZoneFinish(zi, "DONE", expired ? "expired" : "closed before take profit");
         persistNeeded = true;
         continue;
      }

      // 5. Never filled and nothing left: cancelled elsewhere or refused.
      if(!g_tradeZones[zi].hadFill && st.filled == 0 && st.pending == 0 && TimeCurrent() - g_tradeZones[zi].placedAt > TZ_PLACE_GRACE_SEC)
      {
         string reason = StringLen(g_tradeZones[zi].lastReason) > 0 ? g_tradeZones[zi].lastReason : "orders cancelled or refused";
         TradeZoneFinish(zi, "CANCELLED", reason);
         persistNeeded = true;
         continue;
      }

      // 6. Display state.
      string state;
      if(st.filled > 0)
         state = "ACTIVE";
      else
      {
         double dist = TradeZoneDistancePips(zi);
         state = (dist >= 0 && dist <= g_tradeZones[zi].approachPips) ? "APPROACHING" : "PENDING";
      }
      if(state != g_tradeZones[zi].state)
      {
         g_tradeZones[zi].state = state;
         g_tzDirty = true;
      }
      if(state == "ACTIVE" || state == "APPROACHING")
         anyLive = true;
   }

   if(persistNeeded)
      PersistTradeZones();
   uint cadence = anyLive ? TZ_STATUS_FAST_MS : TZ_STATUS_SLOW_MS;
   if(g_tzDirty || GetTickCount() - g_tzLastStatusMs >= cadence)
      SendTradeZonesStatus();
}

//+------------------------------------------------------------------+
//| Persistence                                                       |
//+------------------------------------------------------------------+
string TradeZoneStateFilename()
{
   return StringFormat("MTX_TradeZones_%s_%d.json",
                       IntegerToString((long)AccountInfoInteger(ACCOUNT_LOGIN)), InpMagicBase);
}

string TradeZoneStateJson(int zi)
{
   string j = StringFormat("{\"zoneId\":\"%s\",\"symbol\":\"%s\",\"slot\":%d,\"buy\":%s,",
                           JsonEscape(g_tradeZones[zi].zoneId), JsonEscape(g_tradeZones[zi].symbol),
                           g_tradeZones[zi].slot, TradeZoneBoolJson(g_tradeZones[zi].isBuy));
   j += StringFormat("\"lower\":%s,\"upper\":%s,\"sl\":%s,\"tp\":%s,\"risk\":%s,",
                     DoubleToString(g_tradeZones[zi].lower, 8), DoubleToString(g_tradeZones[zi].upper, 8),
                     DoubleToString(g_tradeZones[zi].sl, 8), DoubleToString(g_tradeZones[zi].tp, 8),
                     DoubleToString(g_tradeZones[zi].riskPercent, 4));
   j += StringFormat("\"tranches\":%d,\"reentries\":%d,\"reentriesUsed\":%d,\"alert\":%s,\"approach\":%s,",
                     g_tradeZones[zi].tranches, g_tradeZones[zi].reentries, g_tradeZones[zi].reentriesUsed,
                     TradeZoneBoolJson(g_tradeZones[zi].alert), DoubleToString(g_tradeZones[zi].approachPips, 2));
   j += StringFormat("\"expiresAtMs\":%I64d,\"state\":\"%s\",\"reason\":\"%s\",\"paused\":%s,\"removing\":%s,",
                     g_tradeZones[zi].expiresAtMs, g_tradeZones[zi].state, JsonEscape(g_tradeZones[zi].lastReason),
                     TradeZoneBoolJson(g_tradeZones[zi].paused), TradeZoneBoolJson(g_tradeZones[zi].removing));
   j += StringFormat("\"closeOnRemove\":%s,\"terminal\":%s,\"hadFill\":%s,\"nonTpExit\":%s,\"legsFilled\":%d,\"placedAt\":%I64d}",
                     TradeZoneBoolJson(g_tradeZones[zi].closeOnRemove), TradeZoneBoolJson(g_tradeZones[zi].terminal),
                     TradeZoneBoolJson(g_tradeZones[zi].hadFill), TradeZoneBoolJson(g_tradeZones[zi].nonTpExit),
                     g_tradeZones[zi].legsFilled, (long)g_tradeZones[zi].placedAt);
   return j;
}

void PersistTradeZones()
{
   if(IsTesterMode())
      return;
   string zones = "";
   for(int zi = 0; zi < ArraySize(g_tradeZones); zi++)
   {
      if(zi > 0)
         zones += ",";
      zones += TradeZoneStateJson(zi);
   }
   string json = StringFormat("{\"schemaVersion\":1,\"zones\":[%s]}", zones);
   WriteStateFile(TradeZoneStateFilename(), json, "trade-zone state");
}

// OnInit. Re-validates each saved zone with the live rules and reconciles it
// against the live positions and orders on its magics. NOTHING is ever
// re-placed here: a zone whose orders are gone is cancelled or finished, never
// re-sent, so a restart can only reduce what the trader has working.
void RestoreTradeZones()
{
   ArrayResize(g_tradeZones, 0);
   if(!g_tzEnabled)
      return;
   string filename = TradeZoneStateFilename();
   if(!FileIsExist(filename))
   {
      LogInfo("BridgeEA: no trade-zone snapshot found - starting with no zones");
      return;
   }
   string json = ReadWholeFile(filename);
   if(StringLen(json) == 0)
   {
      LogWarn(StringFormat("BridgeEA: WARNING - trade-zone snapshot %s is empty or unreadable; starting with no zones", filename));
      return;
   }
   string objs[];
   if(!JsonExtractObjectArray(json, "zones", objs))
      return;

   for(int i = 0; i < ArraySize(objs) && ArraySize(g_tradeZones) < TZ_MAX_ZONES; i++)
   {
      string zoneId, symbol, state, reason;
      double slotF = 0, lower = 0, upper = 0, sl = 0, tp = 0, risk = 0, trF = 0, reF = 0, usedF = 0, approach = 0, expF = 0, legsF = 0, placedF = 0;
      bool buy = true, alert = false, paused = false, removing = false, closeOnRemove = false, terminal = false, hadFill = false, nonTpExit = false;
      bool ok = JsonExtractString(objs[i], "zoneId", zoneId) && JsonExtractString(objs[i], "symbol", symbol)
                && JsonExtractNumber(objs[i], "slot", slotF) && JsonExtractNumber(objs[i], "lower", lower)
                && JsonExtractNumber(objs[i], "upper", upper) && JsonExtractNumber(objs[i], "sl", sl)
                && JsonExtractNumber(objs[i], "tp", tp) && JsonExtractNumber(objs[i], "risk", risk)
                && JsonExtractNumber(objs[i], "tranches", trF);
      JsonExtractBool(objs[i], "buy", buy);
      JsonExtractNumber(objs[i], "reentries", reF);
      JsonExtractNumber(objs[i], "reentriesUsed", usedF);
      JsonExtractBool(objs[i], "alert", alert);
      JsonExtractNumber(objs[i], "approach", approach);
      JsonExtractNumber(objs[i], "expiresAtMs", expF);
      JsonExtractString(objs[i], "state", state);
      JsonExtractString(objs[i], "reason", reason);
      JsonExtractBool(objs[i], "paused", paused);
      JsonExtractBool(objs[i], "removing", removing);
      JsonExtractBool(objs[i], "closeOnRemove", closeOnRemove);
      JsonExtractBool(objs[i], "terminal", terminal);
      JsonExtractBool(objs[i], "hadFill", hadFill);
      JsonExtractBool(objs[i], "nonTpExit", nonTpExit);
      JsonExtractNumber(objs[i], "legsFilled", legsF);
      JsonExtractNumber(objs[i], "placedAt", placedF);
      int slot = (int)slotF;
      int tranches = (int)trF;
      bool geometry = ok && lower > 0 && upper > lower && sl > 0 && tp > 0 && risk > 0 && risk <= TZ_MAX_RISK_PERCENT
                      && (buy ? (sl < lower && tp > upper) : (sl > upper && tp < lower));
      if(!geometry || slot < 0 || slot >= TZ_MAX_ZONES || tranches < 1 || tranches > TZ_MAX_TRANCHES
         || FindTradeZoneBySlot(slot) >= 0 || FindTradeZoneById(zoneId) >= 0)
      {
         LogError("BridgeEA: dropping an invalid or duplicate saved zone: " + objs[i]);
         continue;
      }
      SymbolSelect(symbol, true);

      int zi = ArraySize(g_tradeZones);
      ArrayResize(g_tradeZones, zi + 1);
      g_tradeZones[zi].zoneId        = zoneId;
      g_tradeZones[zi].symbol        = symbol;
      g_tradeZones[zi].slot          = slot;
      g_tradeZones[zi].isBuy         = buy;
      g_tradeZones[zi].lower         = lower;
      g_tradeZones[zi].upper         = upper;
      g_tradeZones[zi].sl            = sl;
      g_tradeZones[zi].tp            = tp;
      g_tradeZones[zi].riskPercent   = risk;
      g_tradeZones[zi].tranches      = tranches;
      g_tradeZones[zi].reentries     = (int)ClampD(reF, 0, TZ_MAX_REENTRIES);
      g_tradeZones[zi].reentriesUsed = (int)ClampD(usedF, 0, TZ_MAX_REENTRIES);
      g_tradeZones[zi].alert         = alert;
      g_tradeZones[zi].approachPips  = approach > 0 ? approach : TZ_DEFAULT_APPROACH_PIPS;
      g_tradeZones[zi].expiresAtMs   = (long)expF;
      g_tradeZones[zi].state         = state;
      g_tradeZones[zi].lastReason    = TradeZoneCleanReason(reason);
      g_tradeZones[zi].paused        = paused;
      g_tradeZones[zi].removing      = removing;
      g_tradeZones[zi].closeOnRemove = closeOnRemove;
      g_tradeZones[zi].terminal      = terminal;
      g_tradeZones[zi].hadFill       = hadFill;
      g_tradeZones[zi].nonTpExit     = nonTpExit;
      g_tradeZones[zi].legsFilled    = (int)legsF;
      g_tradeZones[zi].placedAt      = (datetime)(long)placedF;
      g_tradeZones[zi].flatSince     = 0;
      g_tradeZones[zi].lastCancelMs  = 0;
      g_tradeZones[zi].lastFilled    = 0;
      g_tradeZones[zi].lastPending   = 0;
      g_tradeZones[zi].lastStateSent = "";
   }
   LogInfo(StringFormat("BridgeEA: loaded %d trade zone(s); reconciling with the terminal once it has synced", ArraySize(g_tradeZones)));
   // The reconcile below reads live positions and orders. Straight after
   // OnInit the terminal may not have synced them yet, and "nothing live"
   // would then end a working zone (and the paused/terminal sweeps would cancel
   // its limits). TradeZonesUpdate runs it once the terminal is connected.
   g_tzReconciled = false;
   g_tzLoadedMs = GetTickCount();
}

// Reconciles each loaded zone against the live positions and orders on its
// magics. NOTHING is ever re-placed here: a zone whose orders are gone is
// cancelled or finished, never re-sent, so a restart can only reduce what the
// trader has working.
void TradeZonesReconcile()
{
   g_tzReconciled = true;
   for(int zi = 0; zi < ArraySize(g_tradeZones); zi++)
   {
      if(g_tradeZones[zi].terminal || g_tradeZones[zi].removing)
         continue;
      TradeZoneStats st;
      TradeZoneStatsFor(g_tradeZones[zi].slot, st);
      if(st.filled > 0)
      {
         g_tradeZones[zi].hadFill = true;
         g_tradeZones[zi].state = g_tradeZones[zi].paused ? "PAUSED" : "ACTIVE";
      }
      else if(st.pending > 0)
         g_tradeZones[zi].state = g_tradeZones[zi].paused ? "PAUSED" : "PENDING";
      else if(g_tradeZones[zi].paused)
         g_tradeZones[zi].state = "PAUSED";
      else if(g_tradeZones[zi].hadFill)
         TradeZoneFinish(zi, "DONE", "closed while the EA was offline");
      else
         TradeZoneFinish(zi, "CANCELLED", "orders not found after a restart");
   }
   // A live position or order on a zone magic that no saved zone claims is
   // not adopted: it keeps its broker SL/TP and the trader is told.
   for(int slot = 0; slot < TZ_MAX_ZONES; slot++)
   {
      if(FindTradeZoneBySlot(slot) >= 0)
         continue;
      TradeZoneStats st;
      TradeZoneStatsFor(slot, st);
      if(st.filled > 0 || st.pending > 0)
         LogError(StringFormat("BridgeEA: zone slot %d has %d open and %d pending order(s) but no saved zone; leaving them unmanaged", slot, st.filled, st.pending));
   }
   LogInfo(StringFormat("BridgeEA: reconciled %d trade zone(s)", ArraySize(g_tradeZones)));
   PersistTradeZones();
   g_tzDirty = true;
}

#endif // TRADE_ZONES_MQH
