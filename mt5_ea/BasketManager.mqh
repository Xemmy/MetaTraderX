//+------------------------------------------------------------------+
//|                                                 BasketManager.mqh |
//|                                          Trade Manager Ecosystem |
//+------------------------------------------------------------------+
//
// Basket & Execution Control Tools for BridgeEA.mq5: one-shot commands
// (CANCEL_PENDINGS, CLOSE_ALL, NUKE_ALL, SCALE_OUT, CLOSE_POSITIONS) plus standing rules
// evaluated every OnTimer tick (SET_BASKET_TARGET, SET_BASKET_EQUITY_TRAIL,
// SET_TIME_EXIT_RULE). Every action here is scoped to IsCommandableMagic()
// (BridgeEA.mq5) -- by default that is exactly IsOurMagic(), i.e. only
// positions/orders carrying one of this EA's own magic numbers, and the
// trader can widen it to hand-opened and/or foreign-EA positions via the
// Basket Command Scope. The same predicate governs CLOSE_POSITION and
// GlobalBreakevenManager, so every command agrees on what "the basket" is.
// BASKET_STATUS reports the active scope so the app can say so out loud.
//
// FLIP_BASKET from the original design doc is intentionally NOT implemented
// here -- reversing a basket means opening new positions on the other side,
// which needs its own SL/sizing rule that hasn't been specified yet. Deferred
// until that's nailed down.
//
// Wire format (matches the per-command schemas in vps_bridge/src/schemas/ --
// setBasketTarget, setBasketEquityTrail, scaleOut, setTimeExitRule,
// panicBreakeven, modifySlTp, and so on; there is no single basketControl
// schema, they were split one file per message type):
//   {"type":"CANCEL_PENDINGS","payload":{}}
//   {"type":"CLOSE_ALL","payload":{}}
//   {"type":"NUKE_ALL","payload":{}}
//   {"type":"REVERSE_ALL","payload":{}}
//   {"type":"PANIC_BREAKEVEN","payload":{}}
//   {"type":"SET_BASKET_TARGET","payload":{"enabled":true,"targetMoney":100}}
//   {"type":"SET_BASKET_EQUITY_TRAIL","payload":{"enabled":true,"trailMoney":30}}
//   {"type":"SCALE_OUT","payload":{"percent":50}}
//   {"type":"CLOSE_POSITIONS","payload":{"tickets":[123456,123457],"reason":"CLOSE_TOP_2"}}
//   {"type":"SET_TIME_EXIT_RULE","payload":{"enabled":true,"maxMinutesOpen":240}}
//   {"type":"SET_SYMBOL_BREAKEVEN_CLOSE","payload":{"symbol":"XAUUSD","enabled":true}}
//   {"type":"SET_SYMBOL_BREAKEVEN_CLOSE","payload":{"symbol":"XAUUSD","enabled":true,"flatFloor":2.0,"spreadMult":3.0,"pctOfPrice":0.001}}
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
// The plain single-ticket form (no applyToAll/orderId) only ever addresses an
// already-open position -- PositionSelectByTicket, not OrderSelect. Every
// batch scope (applyToAll, orderId, and the account-wide "neither" scope)
// additionally sweeps OrdersTotal() and re-stops any matching RESTING order
// via ModifyPendingOrderStops, so a partially-filled grid or a mixed
// filled/pending group gets the new SL/TP on every leg, not just the ones
// already open.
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
//   - "money" (default when slMoney/tpMoney are given): slMoney is the
//     amount (account currency) EACH targeted position loses if its SL is
//     hit, tpMoney the amount it makes at its TP, at that position's OWN
//     lots (distance = money / (lots * tickValue / tickSize), from its entry
//     price). A position whose tick data can't be resolved is skipped, never
//     given a 0 (which would clear its stop).
//     slMoneySide:"profit" (default "loss") turns slMoney into the profit the
//     SL LOCKS IN rather than the loss it caps: same distance, but the stop
//     sits on the profit side of the entry. Only satisfiable once the
//     position/side already shows more than that profit -- the combined path
//     refuses a level already past the market, the per-position path leaves
//     it to the broker's stops check.
//     With moneyBasis:"combined" (only valid with ticket + applyToAll +
//     direction) the amount is instead the batch's TOTAL: ONE shared price,
//     placed from the volume-weighted average entry of the matched
//     positions so they lose / make the amount together (distance = money /
//     (total lots * tickValue / tickSize)), then applied to every matched
//     position and resting order exactly as a price-mode edit would be.
// Never touches positions on other MT5 terminals/accounts -- there is no
// broadcast scope for this command (see vps_bridge/src/relay.ts).
//
// SET_SYMBOL_BREAKEVEN_CLOSE arms/disarms an auto-flatten rule scoped to ONE
// symbol -- contrast SET_BASKET_TARGET, which is the whole basket. Once that
// symbol's own floating profit (this EA's positions on it, price + swap +
// commission -- ComputeSymbolFloatingProfit) clears a slippage-buffered
// threshold (ComputeSymbolCloseBuffer, see its header), every position this
// EA owns on that symbol closes and the rule disarms -- one-shot, same as
// every sibling standing rule here. `flatFloor`/`spreadMult`/`pctOfPrice`
// are optional per-arm overrides of the InpSymbolBreakevenClose* defaults,
// SNAPSHOTTED into the arming the moment it lands (see
// SymbolBreakevenCloseSlot's header) so a later change to those defaults can
// never retroactively move an already-armed symbol's threshold.
//
// THE HONEST LIMIT, stated here because it must never be silently assumed
// away: the buffer makes closing at a loss UNLIKELY AND BOUNDED under normal
// conditions. It cannot GUARANTEE one never happens -- a genuine price gap
// can still slip past it. Triggering at net >= 0 exactly would close
// slightly negative on every single close (OnTimer runs off-tick, fills
// happen after submit through OrderSendAsync, and closing commission is not
// fully accrued in GetPositionCommission until the deal settles), which is
// the actual problem this buffer solves -- not slippage insurance.
//
// Relies on helpers already defined in BridgeEA.mq5: JsonExtract*, JsonEscape,
// IsOurMagic, ClosePositionAsync, ModifySlTpAsync, ModifyPendingOrderStops,
// ResolveOrderIdForMagic, PipSize, NormalizePrice, NormalizeVolume,
// GetFillingMode, GetPositionCommission, RecordPendingCloseSubmit,
// InpSlippagePips, PipsToPoints, and Logging.mqh's LogError/LogWarn/
// LogInfo/LogDebug (MODIFY_SL_TP's confirmation logs are debug-level, since a
// mobile chart SL/TP drag can fire this command rapidly and repeatedly while
// the user is actively dragging). MQL5 resolves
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

input group "=== Symbol Breakeven Auto-Close ==="
// No *EnabledDefault input here, unlike the three siblings above: this rule
// only means something once armed against a specific symbol, and there is
// no symbol to default it onto at startup. It can only ever be armed via
// SET_SYMBOL_BREAKEVEN_CLOSE.
//
// STARTING POINTS, NOT VALIDATED VALUES -- said plainly because this file
// has shipped unvalidated constants twice before and paid for it both times
// (InpRescueDefaultHedgeSlDistance's header tells that story in full). Test
// on a demo account before trusting these on a live one.
input double InpSymbolBreakevenCloseFlatFloor  = 2.00;  // account-currency floor the buffer never falls below -- covers closing commission that has not accrued yet, same reasoning as CLAUDE.md's FIBL buffer
input double InpSymbolBreakevenCloseSpreadMult = 3.0;   // multiplier on the live cost of crossing the spread across every leg on the symbol -- dominates on wide-spread instruments (gold, indices)
input double InpSymbolBreakevenClosePctOfPrice = 0.001; // 0.10%: a scale-free slippage floor, per leg's own entry price, for when the QUOTED spread reads misleadingly tight but real slippage is not (crypto, news)

//+------------------------------------------------------------------+
//| P&L + swap + commission for the CURRENTLY SELECTED position --   |
//| shared by ComputeBasketFloatingProfit and ComputeSymbolFloating  |
//| Profit below so the two can never quietly disagree on what       |
//| "floating profit" means.                                          |
//+------------------------------------------------------------------+
double PositionFloatingProfitContribution(ulong ticket)
{
   return PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP) + GetPositionCommission(ticket);
}

//+------------------------------------------------------------------+
//| Floating profit across only the positions this EA OPENED.         |
//|                                                                    |
//| Deliberately IsOurMagic-narrow no matter what the Basket Command  |
//| Scope is set to, because exactly one consumer needs that meaning: |
//| BASKET_STATUS.totalFloatingPnl, which                              |
//| vps_bridge/src/risk/drawdownGuard.ts gates every new EXECUTE_ORDER |
//| and DEPLOY_STRATEGY_X off. Widening THAT number would start        |
//| refusing the trader's own orders citing a drawdown on trades they  |
//| opened by hand and can close by hand -- a risk-policy decision in  |
//| its own right, not a side effect of widening basket control. See   |
//| the comment above the field in SendBasketStatus.                   |
//+------------------------------------------------------------------+
double ComputeOwnedFloatingProfit()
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
      total += PositionFloatingProfitContribution(ticket);
   }
   return total;
}

// Shared loop behind ComputeBasketFloatingProfit/ComputeSymbolFloatingProfit.
// `bySymbol` is explicit rather than "empty symbol means all", so a symbol
// that resolved to "" can never widen a per-symbol sum to the whole basket.
double ComputeCommandableFloatingProfit(bool bySymbol, string symbol)
{
   double total = 0.0;
   int totalPositions = PositionsTotal();
   for(int i = 0; i < totalPositions; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(!IsCommandableMagic((long)PositionGetInteger(POSITION_MAGIC)))
         continue;
      if(bySymbol && PositionGetString(POSITION_SYMBOL) != symbol)
         continue;
      total += PositionFloatingProfitContribution(ticket);
   }
   return total;
}

//+------------------------------------------------------------------+
//| Shared basket-wide floating profit sum (P&L + swap + commission), |
//| across every position the Basket Command Scope lets a command act |
//| on -- used here and by GlobalBreakevenManager (BridgeEA.mq5) so    |
//| every "basket profit" feature agrees on exactly the same number.   |
//|                                                                    |
//| Scope-aware ON PURPOSE: a feature must arm on the same set of      |
//| trades it will act on. Summing only EA-owned profit and then       |
//| moving a hand-opened position's stop would mean the trader's own   |
//| trades could never arm the very sweep that manages them -- which   |
//| is precisely why Global Basket Breakeven read as "does nothing" on |
//| a hand-traded account: the sum sat at 0.00 forever.                |
//|                                                                    |
//| With the scope at its default this is byte-for-byte                |
//| ComputeOwnedFloatingProfit.                                        |
//+------------------------------------------------------------------+
double ComputeBasketFloatingProfit()
{
   return ComputeCommandableFloatingProfit(false, "");
}

//+------------------------------------------------------------------+
//| Same sum as ComputeBasketFloatingProfit, narrowed to ONE symbol -- |
//| Symbol Breakeven Auto-Close's trigger. See                        |
//| PositionFloatingProfitContribution for why the two can't drift,   |
//| and note it follows the same scope: this rule CLOSES the symbol,  |
//| so what it measures and what it closes must be the same set.      |
//+------------------------------------------------------------------+
double ComputeSymbolFloatingProfit(string symbol)
{
   return ComputeCommandableFloatingProfit(true, symbol);
}

//+------------------------------------------------------------------+
//| Per-symbol buy/sell lot split + net-zero breakeven price, fed by   |
//| SendBasketStatus's own position loop (BridgeEA.mq5) so this never  |
//| runs a second PositionsTotal() scan and always covers exactly what |
//| BASKET_STATUS.positions reports -- managed AND unmanaged alike, on |
//| purpose: a manually-opened hedge has to count toward "what price   |
//| makes this flat" the same as an EA-opened one.                     |
//|                                                                    |
//| Money convention matches PositionFloatingProfitContribution        |
//| (P&L + swap + commission) so this can never quietly disagree with  |
//| the rest of the codebase about what "floating profit" means.       |
//+------------------------------------------------------------------+
struct SymbolNetExposureAgg
{
   string symbol;
   double buyLots;
   double sellLots;
   double sumOpenVolBuy;   // Sigma(openPrice * volume) across buy legs
   double sumOpenVolSell;  // Sigma(openPrice * volume) across sell legs
   double costSum;         // Sigma(swap + commission) across every leg on the symbol
};

// Finds (or appends) this symbol's accumulator slot and folds one position's
// numbers into it. Called once per position already visited by
// SendBasketStatus's loop, right where it has symbol/isBuy/volume/openPrice/
// swap/commission on hand.
void AccumulateSymbolExposure(SymbolNetExposureAgg &agg[], string symbol, bool isBuy,
                               double volume, double openPrice, double swap, double commission)
{
   int n = ArraySize(agg);
   int idx = -1;
   for(int i = 0; i < n; i++)
   {
      if(agg[i].symbol == symbol)
      {
         idx = i;
         break;
      }
   }
   if(idx < 0)
   {
      idx = n;
      ArrayResize(agg, n + 1);
      agg[idx].symbol         = symbol;
      agg[idx].buyLots        = 0.0;
      agg[idx].sellLots       = 0.0;
      agg[idx].sumOpenVolBuy  = 0.0;
      agg[idx].sumOpenVolSell = 0.0;
      agg[idx].costSum        = 0.0;
   }

   if(isBuy)
   {
      agg[idx].buyLots       += volume;
      agg[idx].sumOpenVolBuy += openPrice * volume;
   }
   else
   {
      agg[idx].sellLots       += volume;
      agg[idx].sumOpenVolSell += openPrice * volume;
   }
   agg[idx].costSum += swap + commission;
}

// Renders the accumulated per-symbol exposure into BASKET_STATUS's
// "netExposure" array. See CLAUDE.md's tripartite wire-format rule --
// this shape is mirrored in vps_bridge/src/schemas/types.ts's
// SymbolNetExposure and android_app's basket_status.dart.
//
// Fully-hedged symbols (buyLots == sellLots, so netLots == 0) have no price
// that moves total P&L at all -- the buy/sell legs offset each other one for
// one no matter where price goes, and what's left is a fixed money result
// from the entry-price gap between the two sides plus swap/commission.
// "breakevenPrice" is null there and "lockedPnl" carries that fixed number
// instead of a nonsensical divide-by-zero price.
//
// Otherwise, "breakevenPrice" solves Total(price) = 0 for the combined
// position on the symbol: with CS the contract size,
//   Total(price) = CS*[price*netLots - (sumOpenVolBuy - sumOpenVolSell)] + costSum
// so price = (sumOpenVolBuy - sumOpenVolSell)/netLots - costSum/(CS*netLots).
//
// "killSwitchTriggerPrice" is the approximate price at which THIS symbol
// alone moving would push equity down to the kill-switch floor -- assuming
// every other open symbol and cost stays put, which is exactly the
// simplification the word "approximately" in the UI copy exists to flag.
//
// "accountWipeoutPrice" is the same idea with the floor at zero equity: the
// price at which this symbol alone moving would lose the whole of the current
// equity -- the widest stop the net position could carry before it risks the
// entire account. It uses the loss-side tick value (money per 1.0 price move
// per lot) rather than contract size, so it is right on cross and non-USD
// quoted symbols. Long side moves from the bid, short from the ask, since
// those are the prices that close each side. The broker's stop-out closes
// positions before this price, which the app says alongside it.
string BuildSymbolNetExposureJson(SymbolNetExposureAgg &agg[], double peakEquity,
                                   double maxDrawdownPercent, double currentEquity)
{
   string json = "";
   int n = ArraySize(agg);
   bool killSwitchEnabled = (maxDrawdownPercent > 0.0) && (peakEquity > 0.0);
   double equityFloor = killSwitchEnabled ? peakEquity * (1.0 - maxDrawdownPercent / 100.0) : 0.0;
   double cushion      = killSwitchEnabled ? (currentEquity - equityFloor) : 0.0;

   for(int i = 0; i < n; i++)
   {
      string symbol   = agg[i].symbol;
      int    digits    = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
      double CS         = SymbolInfoDouble(symbol, SYMBOL_TRADE_CONTRACT_SIZE);
      double buyLots   = agg[i].buyLots;
      double sellLots  = agg[i].sellLots;
      double netLots    = buyLots - sellLots;
      double currentPrice = SymbolInfoDouble(symbol, SYMBOL_BID);

      string netSide = "FLAT";
      if(netLots > 1e-6)
         netSide = "BUY";
      else if(netLots < -1e-6)
         netSide = "SELL";

      string breakevenField;
      string lockedPnlField;
      if(MathAbs(netLots) < 1e-6 || CS <= 0.0)
      {
         double lockedPnl = agg[i].costSum - CS * (agg[i].sumOpenVolBuy - agg[i].sumOpenVolSell);
         breakevenField = "\"breakevenPrice\":null";
         lockedPnlField = StringFormat(",\"lockedPnl\":%s", DoubleToString(lockedPnl, 2));
      }
      else
      {
         double breakevenPrice = (agg[i].sumOpenVolBuy - agg[i].sumOpenVolSell) / netLots
                                  - agg[i].costSum / (CS * netLots);
         breakevenField = StringFormat("\"breakevenPrice\":%s", DoubleToString(breakevenPrice, digits));
         lockedPnlField = ",\"lockedPnl\":null";
      }

      string triggerField = ",\"killSwitchTriggerPrice\":null";
      if(killSwitchEnabled && MathAbs(netLots) > 1e-6 && CS > 0.0)
      {
         double move = cushion / (CS * MathAbs(netLots));
         double triggerPrice = (netLots > 0.0) ? (currentPrice - move) : (currentPrice + move);
         triggerField = StringFormat(",\"killSwitchTriggerPrice\":%s", DoubleToString(triggerPrice, digits));
      }

      string wipeoutField = ",\"accountWipeoutPrice\":null";
      if(MathAbs(netLots) > 1e-6 && currentEquity > 0.0)
      {
         double tickSize  = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
         double tickValue = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE_LOSS);
         if(tickValue <= 0.0)
            tickValue = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE);
         double fromPrice = (netLots > 0.0) ? SymbolInfoDouble(symbol, SYMBOL_BID) : SymbolInfoDouble(symbol, SYMBOL_ASK);
         if(tickSize > 0.0 && tickValue > 0.0 && fromPrice > 0.0)
         {
            double k    = tickValue / tickSize;
            double move = currentEquity / (k * MathAbs(netLots));
            double wipeoutPrice = (netLots > 0.0) ? (fromPrice - move) : (fromPrice + move);
            if(wipeoutPrice > 0.0)
               wipeoutField = StringFormat(",\"accountWipeoutPrice\":%s", DoubleToString(wipeoutPrice, digits));
         }
      }

      if(i > 0)
         json += ",";
      json += StringFormat(
         "{\"symbol\":\"%s\",\"buyLots\":%s,\"sellLots\":%s,\"netLots\":%s,\"netSide\":\"%s\",\"currentPrice\":%s,%s%s%s%s}",
         JsonEscape(symbol), DoubleToString(buyLots, 2), DoubleToString(sellLots, 2),
         DoubleToString(netLots, 2), netSide, DoubleToString(currentPrice, digits),
         breakevenField, lockedPnlField, triggerField, wipeoutField);
   }
   return json;
}

// Live pre-trip drawdown snapshot -- BASKET_STATUS's "killSwitch" object.
// Before this, peak/floor/drawdownPercent only ever went out AFTER a trip,
// inside EMERGENCY_HALT; there was no way to see the live cushion beforehand.
string BuildKillSwitchStatusJson(double peakEquity, double maxDrawdownPercent, double currentEquity)
{
   bool enabled = maxDrawdownPercent > 0.0;
   double equityFloor = enabled ? peakEquity * (1.0 - maxDrawdownPercent / 100.0) : 0.0;
   double drawdownPercent = (peakEquity > 0.0) ? MathMax(0.0, (1.0 - currentEquity / peakEquity) * 100.0) : 0.0;
   return StringFormat(
      "{\"enabled\":%s,\"equity\":%s,\"peakEquity\":%s,\"equityFloor\":%s,\"drawdownPercent\":%s,\"maxDrawdownPercent\":%s}",
      enabled ? "true" : "false", DoubleToString(currentEquity, 2), DoubleToString(peakEquity, 2),
      DoubleToString(equityFloor, 2), DoubleToString(drawdownPercent, 2), DoubleToString(maxDrawdownPercent, 2));
}

//+------------------------------------------------------------------+
//| One-shot actions                                                  |
//+------------------------------------------------------------------+
// [sweepAllMagics] is the equity kill-switch's opt-in widening
// (InpKillSwitchIncludesManual -- see BridgeEA.mq5). It defaults to false, so
// every command path -- NUKE_ALL, CANCEL_PENDINGS, the bridge watchdog --
// keeps following the Basket Command Scope exactly as before and is unaffected
// by this parameter existing. Only the kill-switch trip and its residual-halt
// retry ever pass true, and then only when the trader has enabled that input.
int CancelAllPendingOrders(bool sweepAllMagics = false)
{
   int cancelled = 0;
   int total = OrdersTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0)
         continue;
      // Resting orders follow the same scope as positions: a NUKE_ALL that
      // closed a hand-opened position but left its hand-placed pending order
      // resting would re-open the exposure it had just flattened.
      if(!sweepAllMagics && !IsCommandableMagic((long)OrderGetInteger(ORDER_MAGIC)))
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
         LogError(StringFormat("BridgeEA: cancel-pending submit failed for #%d, err=%d", ticket, GetLastError()));
   }
   return cancelled;
}

// Shared sweep behind CloseAllPositions/CloseAllPositionsForSymbol.
// `bySymbol` is explicit for the same reason as
// ComputeCommandableFloatingProfit: an empty symbol must never turn a
// one-symbol close into a basket-wide one.
int CloseCommandablePositions(bool bySymbol, string symbol)
{
   int closed = 0;
   int outOfScope = 0, rescueAdopted = 0, submitFailed = 0;
   int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(!IsCommandableMagic((long)PositionGetInteger(POSITION_MAGIC)))
      {
         outOfScope++;
         continue;
      }
      if(bySymbol && PositionGetString(POSITION_SYMBOL) != symbol)
         continue;
      if(IsRescueAdoptedTicket(ticket))
      {
         // A live rescue is managing this ticket (InpRescueAdoptOwnTranche).
         // Skip it here, matching HedgeOrCloseAllOwnedPositions's (kill-switch)
         // existing stance -- NUKE_ALL closing it out from under an active
         // rescue would leave the hedge leg naked instead of a clean unwind.
         rescueAdopted++;
         continue;
      }
      if(ClosePositionAsync(ticket))
         closed++;
      else
         submitFailed++;
   }
   // Without this line a sweep that closes nothing is indistinguishable, in the
   // Experts log, from one that was never received.
   if(!bySymbol && (outOfScope > 0 || rescueAdopted > 0 || submitFailed > 0))
      LogWarn(StringFormat("BridgeEA: close sweep (scope=%s) - submitted %d, skipped %d out of scope, %d rescue-adopted, %d submit failure(s)",
                  BasketScopeName(), closed, outOfScope, rescueAdopted, submitFailed));
   return closed;
}

int CloseAllPositions()
{
   return CloseCommandablePositions(false, "");
}

// Same sweep as CloseAllPositions, narrowed to ONE symbol -- Symbol
// Breakeven Auto-Close's close path. Never NukeAll(), which is basket-wide:
// this rule's whole point is that one symbol tripping never touches another.
int CloseAllPositionsForSymbol(string symbol)
{
   return CloseCommandablePositions(true, symbol);
}

void NukeAll()
{
   int pendingsCancelled = CancelAllPendingOrders();
   int positionsClosed   = CloseAllPositions();
   LogInfo(StringFormat("BridgeEA: NUKE_ALL - cancelling %d pending order(s), closing %d position(s)", pendingsCancelled, positionsClosed));
}

// Partially closes `percent` of every open position the Basket Command Scope
// covers (this EA's own by default -- see IsCommandableMagic in BridgeEA.mq5).
// A level whose scaled-out volume would round below the broker minimum
// falls back to closing SYMBOL_VOLUME_MIN instead of being silently
// skipped (Error 4756 fix: e.g. 10% of 0.30 lots = 0.015, which rounds to
// 0 under most brokers' 0.01 step -- closing nothing left the trader
// stuck with an "un-scalable" position instead of at least trimming the
// broker's minimum). If even the minimum lot is >= the full position size,
// there's nothing to partially close -- the position is closed in full
// instead of left as a no-op.
//
// matched/belowMinimum/submitFailed are out params so HandleScaleOut can
// report the real per-command outcome (SCALE_OUT_RESULT) instead of relying
// on the app's blanket "delivered" ACK -- see that handler. matched always
// equals the returned submitted count plus these two: the rare race of a
// position closing between this loop's PositionsTotal() enumeration and
// ReducePositionByTicket's own re-select folds into submitFailed, since from
// the trader's perspective both mean "this leg did not get scaled out".
int ScaleOutAll(double percent, int &matched, int &belowMinimum, int &submitFailed)
{
   int submitted = 0;
   matched       = 0;
   belowMinimum  = 0;
   submitFailed  = 0;
   int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(!IsCommandableMagic((long)PositionGetInteger(POSITION_MAGIC)))
         continue;
      if(IsRescueAdoptedTicket(ticket))
         continue; // see CloseAllPositions's comment (BasketManager.mqh)

      matched++;
      string reason = "";
      if(ReducePositionByTicket(ticket, percent, "SCALE_OUT", reason))
         submitted++;
      else if(reason == "BELOW_MINIMUM")
         belowMinimum++;
      else
         submitFailed++; // SUBMIT_FAILED, or the NOT_FOUND race described above
   }
   return submitted;
}

//+------------------------------------------------------------------+
//| Partially closes `percent` of ONE position's volume.               |
//|                                                                    |
//| The shared body of ScaleOutAll (basket-wide) and HandleReducePosition|
//| (one ticket), so the broker-minimum fallback and its Error 4756     |
//| handling exist in exactly one place -- two copies of this would     |
//| drift, and the one that drifted would be the one that under-closes. |
//|                                                                    |
//| Ownership is the CALLER's job: ScaleOutAll filters on               |
//| IsCommandableMagic, HandleReducePosition checks ownership-or-       |
//| adoption. This function deliberately does not re-check, because the |
//| rescue path needs it to work on an adopted host that even a widened |
//| IsCommandableMagic could reject.                                    |
//|                                                                    |
//| `label` only names the command in the logs.                        |
//+------------------------------------------------------------------+
// outReason is one of SUBMITTED/BELOW_MINIMUM/SUBMIT_FAILED/NOT_FOUND, kept
// in lockstep with vps_bridge's ReducePositionResultPayload.status union
// (src/schemas/types.ts) -- ScaleOutAll and HandleReducePosition both read it
// to build their own SCALE_OUT_RESULT/REDUCE_POSITION_RESULT outcome.
bool ReducePositionByTicket(ulong ticket, double percent, string label, string &outReason)
{
   if(!PositionSelectByTicket(ticket))
   {
      LogDebug(StringFormat("BridgeEA: %s #%d - position not found (already closed?)", label, ticket));
      outReason = "NOT_FOUND";
      return false;
   }

   string symbol     = PositionGetString(POSITION_SYMBOL);
   double fullVolume  = PositionGetDouble(POSITION_VOLUME);
   double minVol      = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);
   double closeVolume = NormalizeVolume(symbol, fullVolume * percent / 100.0);
   if(closeVolume <= 0)
   {
      if(minVol <= 0)
      {
         LogWarn(StringFormat("BridgeEA: %s #%d - %.1f%% of %.2f lots is un-scalable (broker reports no usable volume minimum for %s), skipping",
                             label, ticket, percent, fullVolume, symbol));
         outReason = "BELOW_MINIMUM";
         return false;
      }
      if(minVol >= fullVolume)
      {
         // Nothing smaller than the whole position is tradeable on this
         // symbol (e.g. a position already sitting at SYMBOL_VOLUME_MIN) --
         // per this function's header comment, that is closed in full
         // rather than left as a no-op skip.
         LogDebug(StringFormat("BridgeEA: %s #%d - %.1f%% of %.2f lots is at or below the %.2f lot broker minimum for %s, closing in full",
                             label, ticket, percent, fullVolume, minVol, symbol));
         closeVolume = fullVolume;
      }
      else
      {
         LogWarn(StringFormat("BridgeEA: %s #%d - %.1f%% of %.2f lots rounds below broker minimum, falling back to closing the %.2f lot minimum",
                             label, ticket, percent, fullVolume, minVol));
         closeVolume = minVol;
      }
   }

   bool ok = ReducePositionByVolume(ticket, closeVolume, label);
   outReason = ok ? "SUBMITTED" : "SUBMIT_FAILED";
   return ok;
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
      LogDebug(StringFormat("BridgeEA: %s #%d - position not found (already closed?)", label, ticket));
      return false;
   }

   string symbol     = PositionGetString(POSITION_SYMBOL);
   long   type        = PositionGetInteger(POSITION_TYPE);
   double fullVolume  = PositionGetDouble(POSITION_VOLUME);
   double closeVolume = lots;

   if(closeVolume <= 0)
   {
      LogWarn(StringFormat("BridgeEA: %s #%d - refusing a %.2f lot close", label, ticket, lots));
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

   LogError(StringFormat("BridgeEA: %s submit failed for #%d, err=%d", label, ticket, GetLastError()));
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
         LogInfo(StringFormat("BridgeEA: Basket Target hit (%.2f >= %.2f) - flattening basket", profit, m_targetMoney));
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
         LogInfo(StringFormat("BridgeEA: Basket Equity Trail hit (peak %.2f, now %.2f, trail %.2f) - flattening basket", m_peak, profit, m_trailMoney));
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
         if(!IsCommandableMagic((long)PositionGetInteger(POSITION_MAGIC)))
            continue;
         if(IsRescueAdoptedTicket(ticket))
            continue; // don't auto-close a rescue-managed leg out from under it
         datetime openTime = (datetime)PositionGetInteger(POSITION_TIME);
         if(openTime <= cutoff)
            ClosePositionAsync(ticket);
      }
   }
};

// Usability ceilings, not safety ones -- a larger buffer just means the rule
// fires less readily, which is never dangerous. kSymBECloseMaxSlots IS a
// safety-adjacent guard: a const (never an input, same rule
// kRescueMaxConcurrentCap follows) that caps how many distinct symbols can
// be armed at once, so a malformed/looping client cannot grow the slot
// array without bound.
const int    kSymBECloseMaxSlots = 100;
const double kSymBESpreadMultMax = 20.0;
const double kSymBEPctOfPriceMax = 0.05; // 5%

// Same reasoning as kSymBECloseMaxSlots, kept as its own named constant
// (rather than reused) since SymbolBreakevenLockManager's slot array is
// independent and could want a different cap later even though both start
// at 100.
const int kSymBELockMaxSlots = 100;

// Same reasoning as kSymBECloseMaxSlots -- caps distinct (symbol, side)
// ladders rather than the levels within one, which SET_TP_LADDER's own
// schema already caps at 3 (kTpLadderMaxLevels mirrors that here purely for
// a defensive ArrayResize bound, since the schema is the bridge's job to
// enforce and the EA re-validates independently, same split every other
// command in this file follows).
const int kTpLadderMaxSlots  = 100;
const int kTpLadderMaxLevels = 3;

//+------------------------------------------------------------------+
//| Slippage-buffered trigger for Symbol Breakeven Auto-Close.        |
//|                                                                    |
//| A flat number cannot work across crypto/forex/commodities -- this  |
//| file has learned that twice already (see                          |
//| RescueFallbackHedgeSlDistance's header in RescueHedge.mqh): "150   |
//| pips" silently meant $1.50 on gold, then a flat $15 meant nothing  |
//| on BTCUSDc. This mirrors that fix's shape -- MAX of a scaling term |
//| and a spread term -- with a THIRD term, because three different    |
//| things dominate depending on the instrument:                       |
//|                                                                    |
//|   flatFloor   never lets the buffer collapse toward 0. Covers      |
//|               closing commission that has not accrued yet.         |
//|   spreadCost  the real cost of crossing the spread on every leg,   |
//|               scaled by spreadMult. Dominates on wide-spread        |
//|               instruments (gold, indices).                         |
//|   pctCost     a scale-free percent of each leg's OWN entry price,  |
//|               for when the QUOTED spread reads misleadingly tight  |
//|               (crypto, news) but real slippage is not.             |
//|                                                                    |
//| LIVE bid/ask, not SYMBOL_SPREAD -- the same reason                 |
//| RescueFallbackHedgeSlDistance reads live rather than the broker's  |
//| reported integer, which some crypto/CFD symbols leave stuck at 0.  |
//|                                                                    |
//| spreadCost and pctCost are algebraically Σ(spread*volume_i*        |
//| moneyPerPrice)*spreadMult and Σ(openPrice_i*volume_i*pctOfPrice*   |
//| moneyPerPrice) respectively -- spread and moneyPerPrice are the    |
//| SAME for every leg of one symbol at one instant, so they are       |
//| hoisted out of the loop and multiplied once, not recomputed and    |
//| re-summed per leg for no reason.                                    |
//|                                                                    |
//| Returns flatFloor -- never 0 -- when spread/tickValue/tickSize     |
//| can't be read or there is no volume on the symbol yet, so a data   |
//| gap can only ever make the buffer HARDER to clear, never easier.   |
//+------------------------------------------------------------------+
double ComputeSymbolCloseBuffer(string symbol, double flatFloor, double spreadMult, double pctOfPrice)
{
   double bid    = SymbolInfoDouble(symbol, SYMBOL_BID);
   double ask    = SymbolInfoDouble(symbol, SYMBOL_ASK);
   double spread = (ask > 0 && bid > 0) ? (ask - bid) : 0;

   double tickValue    = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE);
   double tickSize      = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
   double moneyPerPrice = (tickValue > 0 && tickSize > 0) ? tickValue / tickSize : 0; // money per 1.0 price unit, per 1.0 lot

   double totalVolume         = 0.0;
   double volumeWeightedPrice = 0.0; // Sigma(openPrice_i * volume_i)
   int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      // Same scope as ComputeSymbolFloatingProfit and CloseAllPositionsForSymbol:
      // this buffer sizes the cost of closing exactly the legs that will be
      // closed, so measuring a different set would under-buffer the close.
      if(!IsCommandableMagic((long)PositionGetInteger(POSITION_MAGIC)))
         continue;
      if(PositionGetString(POSITION_SYMBOL) != symbol)
         continue;

      double volume = PositionGetDouble(POSITION_VOLUME);
      totalVolume         += volume;
      volumeWeightedPrice += PositionGetDouble(POSITION_PRICE_OPEN) * volume;
   }

   if(totalVolume <= 0 || moneyPerPrice <= 0)
      return flatFloor;

   double spreadCost = spread * moneyPerPrice * totalVolume * spreadMult;
   double pctCost     = volumeWeightedPrice * pctOfPrice * moneyPerPrice;

   return MathMax(flatFloor, MathMax(spreadCost, pctCost));
}

//+------------------------------------------------------------------+
//| One armed (or previously armed) symbol.                            |
//|                                                                    |
//| flatFloor/spreadMult/pctOfPrice are SNAPSHOTTED here at arm time,  |
//| the same discipline RescueSlot uses for every economic value it    |
//| carries (RescueHedge.mqh): a later change to the GLOBAL default    |
//| inputs must never retroactively move an already-armed symbol's     |
//| threshold. The MONEY VALUE those three parameters produce, though, |
//| is recomputed LIVE every Update() from current spread/volume/      |
//| openPrice -- freezing that too would defeat the entire point of    |
//| the spread/pct terms, which exist specifically to track live       |
//| slippage risk as it changes.                                        |
//+------------------------------------------------------------------+
struct SymbolBreakevenCloseSlot
{
   string symbol;
   bool   active;
   double flatFloor;
   double spreadMult;
   double pctOfPrice;
   // Trader's own $ profit target for this symbol, snapshotted at arm time
   // like the buffer parameters above. 0 means "none set" -- the effective
   // trigger in Update() is max(targetProfitMoney, buffer), so 0 collapses
   // to buffer-only, identical to this rule's behavior before this field
   // existed.
   double targetProfitMoney;
};

//+------------------------------------------------------------------+
//| Per-symbol standing rule: once a symbol's own floating profit      |
//| (this EA's positions on it only -- ComputeSymbolFloatingProfit)    |
//| clears ComputeSymbolCloseBuffer's threshold, close every position   |
//| this EA owns on THAT symbol -- and only that symbol, never the      |
//| whole basket, which is what sets this apart from                    |
//| BasketTargetManager above.                                          |
//|                                                                    |
//| One-shot per arming, same as every sibling standing rule in this   |
//| file -- re-armed via SET_SYMBOL_BREAKEVEN_CLOSE for the next        |
//| position on that symbol.                                            |
//+------------------------------------------------------------------+
class SymbolBreakevenCloseManager
{
private:
   SymbolBreakevenCloseSlot m_slots[];

   int FindSlot(string symbol) const
   {
      for(int i = 0; i < ArraySize(m_slots); i++)
         if(m_slots[i].symbol == symbol)
            return i;
      return -1;
   }

public:
   // Arms or disarms one symbol. Buffer parameters are the CALLER's job to
   // resolve against EA defaults and validate -- this just stores what it is
   // given. Returns false only when arming a NEW symbol would exceed
   // kSymBECloseMaxSlots.
   bool SetArmed(string symbol, bool enabled, double flatFloor, double spreadMult, double pctOfPrice, double targetProfitMoney = 0)
   {
      int idx = FindSlot(symbol);
      if(!enabled)
      {
         if(idx >= 0)
            m_slots[idx].active = false;
         return true;
      }
      if(idx < 0)
      {
         // Reuse a disarmed/fired slot before growing the array, same as
         // RescueHedge's AppendRescueSlot -- a long session of arm/disarm
         // cycles should not leak entries.
         for(int i = 0; i < ArraySize(m_slots); i++)
         {
            if(!m_slots[i].active)
            {
               idx = i;
               break;
            }
         }
         if(idx < 0)
         {
            if(ArraySize(m_slots) >= kSymBECloseMaxSlots)
               return false;
            idx = ArraySize(m_slots);
            ArrayResize(m_slots, idx + 1);
         }
         m_slots[idx].symbol = symbol;
      }
      m_slots[idx].active            = true;
      m_slots[idx].flatFloor         = flatFloor;
      m_slots[idx].spreadMult        = spreadMult;
      m_slots[idx].pctOfPrice        = pctOfPrice;
      m_slots[idx].targetProfitMoney = targetProfitMoney;
      return true;
   }

   bool IsArmed(string symbol) const
   {
      int idx = FindSlot(symbol);
      return idx >= 0 && m_slots[idx].active;
   }

   // Status-reporting accessors for SendBasketStatus's symbolBreakevenClose
   // array. Deliberately no bounds checking -- callers are expected to loop
   // i in [0, Count()).
   int    Count() const               { return ArraySize(m_slots); }
   bool   IsActiveAt(int i) const     { return m_slots[i].active; }
   string SymbolAt(int i) const       { return m_slots[i].symbol; }
   double FlatFloorAt(int i) const    { return m_slots[i].flatFloor; }
   double SpreadMultAt(int i) const   { return m_slots[i].spreadMult; }
   double PctOfPriceAt(int i) const   { return m_slots[i].pctOfPrice; }
   double TargetProfitMoneyAt(int i) const { return m_slots[i].targetProfitMoney; }

   void Update()
   {
      for(int i = 0; i < ArraySize(m_slots); i++)
      {
         if(!m_slots[i].active)
            continue;
         string symbol = m_slots[i].symbol;
         double buffer = ComputeSymbolCloseBuffer(symbol, m_slots[i].flatFloor, m_slots[i].spreadMult, m_slots[i].pctOfPrice);
         // The trader's own target can only RAISE the trigger above the
         // buffer, never lower it below -- the buffer stays a floor so a
         // target set too low can never cause a below-cost close.
         double effective = MathMax(m_slots[i].targetProfitMoney, buffer);
         double net    = ComputeSymbolFloatingProfit(symbol);
         if(net >= effective)
         {
            int closed = CloseAllPositionsForSymbol(symbol);
            LogInfo(StringFormat("BridgeEA: Symbol Breakeven Close %s hit (%.2f >= %.2f effective threshold, buffer %.2f) - closing %d position(s)",
                        symbol, net, effective, buffer, closed));
            m_slots[i].active = false; // one-shot; re-armed via SET_SYMBOL_BREAKEVEN_CLOSE
         }
      }
   }
};

//+------------------------------------------------------------------+
//| One armed (or previously fired-and-still-armed) symbol for       |
//| Symbol Breakeven SL-Lock. Unlike SymbolBreakevenCloseSlot's       |
//| one-shot-and-disarm lifecycle, `locked` is a LATCH: the slot      |
//| stays active after firing (the position is still open, so it's   |
//| still worth reporting), and only re-arming (SET_SYMBOL_BREAKEVEN_ |
//| LOCK with enabled=true) resets it back to false.                  |
//+------------------------------------------------------------------+
struct SymbolBreakevenLockSlot
{
   string symbol;
   bool   active;
   bool   locked;
   double thresholdMoney;
};

//+------------------------------------------------------------------+
//| Per-symbol standing rule: once a symbol's own floating profit      |
//| (this EA's positions on it only -- ComputeSymbolFloatingProfit)    |
//| clears thresholdMoney, move the stop loss of every winning leg     |
//| this EA owns on THAT symbol to its own fee-inclusive breakeven     |
//| price -- and only that symbol, never the whole basket, which is    |
//| what sets this apart from GlobalBreakevenManager above. Never      |
//| closes a position -- see SymbolBreakevenCloseManager for that.     |
//|                                                                    |
//| Deliberately NOT one-shot-and-vanish like SymbolBreakevenClose     |
//| Manager: the position(s) are still open after the SL moves, so     |
//| the slot stays reported (with `locked` latched true) rather than   |
//| disappearing from BASKET_STATUS.                                    |
//+------------------------------------------------------------------+
class SymbolBreakevenLockManager
{
private:
   SymbolBreakevenLockSlot m_slots[];

   int FindSlot(string symbol) const
   {
      for(int i = 0; i < ArraySize(m_slots); i++)
         if(m_slots[i].symbol == symbol)
            return i;
      return -1;
   }

public:
   // Arms or disarms one symbol. Re-arming (enabled=true) always resets
   // `locked` back to false, same reasoning as GlobalBreakevenManager::
   // SetThreshold re-arming on a threshold change. Returns false only when
   // arming a NEW symbol would exceed kSymBELockMaxSlots.
   bool SetArmed(string symbol, bool enabled, double thresholdMoney)
   {
      int idx = FindSlot(symbol);
      if(!enabled)
      {
         if(idx >= 0)
            m_slots[idx].active = false;
         return true;
      }
      if(idx < 0)
      {
         for(int i = 0; i < ArraySize(m_slots); i++)
         {
            if(!m_slots[i].active)
            {
               idx = i;
               break;
            }
         }
         if(idx < 0)
         {
            if(ArraySize(m_slots) >= kSymBELockMaxSlots)
               return false;
            idx = ArraySize(m_slots);
            ArrayResize(m_slots, idx + 1);
         }
         m_slots[idx].symbol = symbol;
      }
      m_slots[idx].active         = true;
      m_slots[idx].locked         = false;
      m_slots[idx].thresholdMoney = thresholdMoney;
      return true;
   }

   bool IsArmed(string symbol) const
   {
      int idx = FindSlot(symbol);
      return idx >= 0 && m_slots[idx].active;
   }

   // Status-reporting accessors for SendBasketStatus's symbolBreakevenLock
   // array. Deliberately no bounds checking -- callers are expected to loop
   // i in [0, Count()).
   int    Count() const                  { return ArraySize(m_slots); }
   bool   IsActiveAt(int i) const        { return m_slots[i].active; }
   string SymbolAt(int i) const          { return m_slots[i].symbol; }
   double ThresholdMoneyAt(int i) const  { return m_slots[i].thresholdMoney; }
   bool   IsLockedAt(int i) const        { return m_slots[i].locked; }

   void Update()
   {
      for(int i = 0; i < ArraySize(m_slots); i++)
      {
         if(!m_slots[i].active || m_slots[i].locked)
            continue;
         string symbol = m_slots[i].symbol;
         double net = ComputeSymbolFloatingProfit(symbol);
         if(net >= m_slots[i].thresholdMoney)
         {
            int outOfScope = 0;
            int locked = LockAllWinningLegsToBreakeven(outOfScope, symbol);
            LogInfo(StringFormat("BridgeEA: Symbol Breakeven Lock %s hit (%.2f >= %.2f) - locked %d leg(s)",
                        symbol, net, m_slots[i].thresholdMoney, locked));
            m_slots[i].locked = true; // latched, NOT disarmed -- re-arm via SET_SYMBOL_BREAKEVEN_LOCK
         }
      }
   }
};

//+------------------------------------------------------------------+
//| One rung of a Take-Profit Ladder -- see TpLadderManager below.    |
//| `price` is already resolved to an absolute price at arm time      |
//| (HandleSetTpLadder does the pips-mode conversion once, up front,  |
//| off each matched leg's own entry -- the same "snapshot at arm     |
//| time" discipline SymbolBreakevenCloseSlot uses for its buffer     |
//| parameters), so Update() never needs to know which mode armed it. |
//+------------------------------------------------------------------+
struct TpLadderLevel
{
   double price;
   double percent;
   bool   fired;
};

//+------------------------------------------------------------------+
//| One armed side's Take-Profit Ladder -- keyed by (symbol, isBuy)   |
//| rather than by ticket, the same "one ticket names the symbol/side |
//| group" reading MODIFY_SL_TP's applyToAll+direction scope already  |
//| gives that pair: legs come and go (partial closes, new fills) but |
//| the ladder describes the SIDE, not any one ticket.                |
//+------------------------------------------------------------------+
struct TpLadderSlot
{
   string        symbol;
   bool          isBuy;
   bool          active;
   int           levelCount;
   // Fixed at kTpLadderMaxLevels (3) rather than a dynamic array: this
   // codebase has no existing precedent for a dynamic array nested inside
   // a struct that is itself an array element, so this stays the safer,
   // already-proven pattern every other slot struct here uses (fixed
   // scalar/fixed-size fields only). Only indices [0, levelCount) are
   // meaningful.
   TpLadderLevel levels[3];
};

//+------------------------------------------------------------------+
//| Per-side standing rule: a synthetic Take-Profit Ladder for a      |
//| position that already exists, without MT5 ever needing more than  |
//| the one broker-enforced POSITION_TP per ticket (see                |
//| setTpLadder.schema.ts for why that constraint rules out a          |
//| multi-ticket approach here). As live price crosses each armed,     |
//| unfired level, closes `percent` of THAT MOMENT'S remaining volume  |
//| across every commandable leg on the side via ReducePositionByTicket|
//| -- REDUCE_POSITION/SCALE_OUT's own primitive, just delayed and     |
//| price-triggered instead of one-shot. Works on netting accounts     |
//| too, since it never needs a second ticket.                         |
//|                                                                    |
//| One-shot per level, same as every sibling standing rule in this    |
//| file. Purely in-memory, same as SymbolBreakevenCloseManager above  |
//| -- an EA restart forgets every armed ladder, and                   |
//| SendBasketStatus's tpLadders array is how the app notices and      |
//| offers to re-arm (the same "arm lost" reconciliation the app       |
//| already runs for symbolBreakevenClose).                            |
//|                                                                    |
//| THE HONEST LIMIT, same discipline as SymbolBreakevenCloseManager's |
//| own: bounded, not broker-guaranteed. A price gap or fast market    |
//| can jump through a level the way it can jump through any           |
//| EA-managed trigger.                                                 |
//+------------------------------------------------------------------+
class TpLadderManager
{
private:
   TpLadderSlot m_slots[];

   int FindSlot(string symbol, bool isBuy) const
   {
      for(int i = 0; i < ArraySize(m_slots); i++)
         if(m_slots[i].symbol == symbol && m_slots[i].isBuy == isBuy)
            return i;
      return -1;
   }

public:
   // Replaces the WHOLE ladder for (symbol, isBuy) -- never a delta, same
   // "always the full desired state" contract SetTpLadderPayload's own doc
   // comment states. count<=0 clears/disarms the slot outright. Returns
   // false only when arming a genuinely NEW (symbol, side) slot would
   // exceed kTpLadderMaxSlots.
   bool SetLadder(string symbol, bool isBuy, const double &prices[], const double &percents[], int count)
   {
      int idx = FindSlot(symbol, isBuy);
      if(count <= 0)
      {
         if(idx >= 0)
         {
            m_slots[idx].active     = false;
            m_slots[idx].levelCount = 0;
         }
         return true;
      }
      if(idx < 0)
      {
         // Reuse a disarmed slot before growing the array, same discipline
         // SymbolBreakevenCloseManager.SetArmed uses.
         for(int i = 0; i < ArraySize(m_slots); i++)
         {
            if(!m_slots[i].active)
            {
               idx = i;
               break;
            }
         }
         if(idx < 0)
         {
            if(ArraySize(m_slots) >= kTpLadderMaxSlots)
               return false;
            idx = ArraySize(m_slots);
            ArrayResize(m_slots, idx + 1);
         }
         m_slots[idx].symbol = symbol;
         m_slots[idx].isBuy  = isBuy;
      }
      m_slots[idx].active = true;
      int n = MathMin(count, kTpLadderMaxLevels);
      m_slots[idx].levelCount = n;
      for(int i = 0; i < n; i++)
      {
         m_slots[idx].levels[i].price   = prices[i];
         m_slots[idx].levels[i].percent = percents[i];
         m_slots[idx].levels[i].fired   = false;
      }
      return true;
   }

   bool IsArmed(string symbol, bool isBuy) const
   {
      int idx = FindSlot(symbol, isBuy);
      return idx >= 0 && m_slots[idx].active;
   }

   // Status-reporting accessors for SendBasketStatus's tpLadders array.
   // Deliberately no bounds checking -- callers loop i in [0, Count()) and
   // j in [0, LevelCountAt(i)).
   int    Count() const                      { return ArraySize(m_slots); }
   bool   IsActiveAt(int i) const            { return m_slots[i].active; }
   string SymbolAt(int i) const              { return m_slots[i].symbol; }
   bool   IsBuyAt(int i) const               { return m_slots[i].isBuy; }
   int    LevelCountAt(int i) const          { return m_slots[i].levelCount; }
   double LevelPriceAt(int i, int j) const   { return m_slots[i].levels[j].price; }
   double LevelPercentAt(int i, int j) const { return m_slots[i].levels[j].percent; }
   bool   LevelFiredAt(int i, int j) const   { return m_slots[i].levels[j].fired; }

   void Update()
   {
      for(int i = 0; i < ArraySize(m_slots); i++)
      {
         if(!m_slots[i].active)
            continue;
         string symbol = m_slots[i].symbol;
         bool   isBuy  = m_slots[i].isBuy;

         // A closing SELL (what flattens a BUY) fills at the bid; a closing
         // BUY (what flattens a SELL) fills at the ask -- the same side each
         // partial close itself will actually trade on.
         double compare = isBuy ? SymbolInfoDouble(symbol, SYMBOL_BID) : SymbolInfoDouble(symbol, SYMBOL_ASK);
         if(compare <= 0)
            continue; // no quote yet (symbol not selected/streaming) -- try again next tick

         int levelCount = m_slots[i].levelCount;
         for(int j = 0; j < levelCount; j++)
         {
            if(m_slots[i].levels[j].fired)
               continue;
            double level = m_slots[i].levels[j].price;
            bool crossed = isBuy ? (compare >= level) : (compare <= level);
            if(!crossed)
               continue;

            double percent = m_slots[i].levels[j].percent;
            int closed = 0;
            int total = PositionsTotal();
            for(int p = 0; p < total; p++)
            {
               ulong ticket = PositionGetTicket(p);
               if(ticket == 0)
                  continue;
               if(PositionGetString(POSITION_SYMBOL) != symbol)
                  continue;
               if((PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) != isBuy)
                  continue;
               if(!IsCommandableMagic((long)PositionGetInteger(POSITION_MAGIC)))
                  continue;
               string tpLadderReason = "";
               if(ReducePositionByTicket(ticket, percent, "SET_TP_LADDER", tpLadderReason))
                  closed++;
            }
            // One-shot regardless of whether any leg actually closed --
            // matching SymbolBreakevenCloseManager.Update()'s own stance,
            // re-crossing the same level every tick while zero legs remain
            // commandable would just spam the log for nothing.
            m_slots[i].levels[j].fired = true;
            LogInfo(StringFormat("BridgeEA: TP Ladder %s %s level %d hit at %s - closed %s%% across %d leg(s)",
                        symbol, isBuy ? "BUY" : "SELL", j + 1,
                        DoubleToString(level, (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS)),
                        DoubleToString(percent, 1), closed));
         }
      }
   }
};

BasketTargetManager        g_basketTarget;
BasketEquityTrailManager   g_basketEquityTrail;
TimeExitManager            g_timeExit;
SymbolBreakevenCloseManager g_symBEClose;
SymbolBreakevenLockManager  g_symBELock;
TpLadderManager             g_tpLadder;

//+------------------------------------------------------------------+
//| Inbound message handlers (dispatched from HandleIncomingMessage)  |
//+------------------------------------------------------------------+
void HandleCancelPendings(const string &payloadJson)
{
   int n = CancelAllPendingOrders();
   LogInfo(StringFormat("BridgeEA: CANCEL_PENDINGS - cancelling %d pending order(s)", n));
}

//+------------------------------------------------------------------+
//| Single-order pending management (CANCEL_PENDING_ORDER /            |
//| MODIFY_PENDING_ORDER) -- the app's per-row cancel/edit, as opposed |
//| to CANCEL_PENDINGS' all-or-nothing sweep.                          |
//|                                                                    |
//| Ownership is IsCommandableMagic, same as CancelAllPendingOrders:   |
//| an order the app can see in BASKET_STATUS.pendingOrders is exactly |
//| an order these two commands may touch.                             |
//|                                                                    |
//| Strategy X grid legs (IsGridMagic) only accept SL/TP edits. Their  |
//| level, price and existence are owned by the grid's own state       |
//| (g_gridLevels, Zone Exhaustion re-arm, MODIFY_GRID's legPrices/    |
//| legVolumes), so cancelling or moving one leg from outside would    |
//| leave that state describing a ladder that no longer exists -- and |
//| a re-arm would quietly re-place a leg the trader just cancelled.   |
//| Those edits go through MODIFY_GRID / STOP_STRATEGY_DEPLOY instead. |
//+------------------------------------------------------------------+

// Selects [ticket] and checks it is a resting order this EA may command.
// Logs why when it is not.
bool SelectCommandablePendingOrder(ulong ticket, string cmd)
{
   if(ticket == 0)
   {
      LogError("BridgeEA: " + cmd + " missing/invalid ticket");
      return false;
   }
   if(!OrderSelect(ticket))
   {
      LogWarn(StringFormat("BridgeEA: %s - order #%I64u not found (already filled or cancelled?), err=%d",
                           cmd, ticket, GetLastError()));
      return false;
   }
   long magic = (long)OrderGetInteger(ORDER_MAGIC);
   if(!IsCommandableMagic(magic))
   {
      LogWarn(StringFormat("BridgeEA: %s refused for #%I64u - magic %I64d is outside the Basket Command Scope (%s)",
                           cmd, ticket, magic, BasketScopeName()));
      return false;
   }
   if(StringLen(PendingOrderTypeName((ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE))) == 0)
   {
      LogWarn(StringFormat("BridgeEA: %s refused for #%I64u - not a resting pending order", cmd, ticket));
      return false;
   }
   return true;
}

// Inside SYMBOL_TRADE_FREEZE_LEVEL of the market an order can be neither
// modified nor deleted -- say so instead of sending a request the server
// will reject. The order must already be selected.
bool PendingOrderIsFrozen(ulong ticket, string cmd)
{
   string symbol = OrderGetString(ORDER_SYMBOL);
   long   freeze = SymbolInfoInteger(symbol, SYMBOL_TRADE_FREEZE_LEVEL);
   double point  = SymbolInfoDouble(symbol, SYMBOL_POINT);
   if(freeze <= 0 || point <= 0)
      return false;
   ENUM_ORDER_TYPE type = (ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE);
   // A buy-side order fills against the ask, a sell-side one against the bid.
   double market = IsBuyOrderType(type) ? SymbolInfoDouble(symbol, SYMBOL_ASK) : SymbolInfoDouble(symbol, SYMBOL_BID);
   if(market > 0 && MathAbs(market - OrderGetDouble(ORDER_PRICE_OPEN)) < freeze * point)
   {
      LogWarn(StringFormat("BridgeEA: %s refused for #%I64u - entry is inside the broker's %d-point freeze level",
                           cmd, ticket, (int)freeze));
      return true;
   }
   return false;
}

void HandleCancelPendingOrder(const string &payloadJson)
{
   double ticketD = 0;
   JsonExtractNumber(payloadJson, "ticket", ticketD);
   ulong ticket = (ulong)ticketD;
   if(!SelectCommandablePendingOrder(ticket, "CANCEL_PENDING_ORDER"))
      return;
   if(IsGridMagic((long)OrderGetInteger(ORDER_MAGIC)))
   {
      LogWarn(StringFormat("BridgeEA: CANCEL_PENDING_ORDER refused for #%I64u - it is a Strategy X grid leg; use Edit grid or stop the deploy instead",
                           ticket));
      return;
   }
   if(PendingOrderIsFrozen(ticket, "CANCEL_PENDING_ORDER"))
      return;

   MqlTradeRequest req;
   MqlTradeResult  res;
   ZeroMemory(req);
   ZeroMemory(res);
   req.action = TRADE_ACTION_REMOVE;
   req.order  = ticket;
   if(!OrderSendAsync(req, res))
   {
      LogError(StringFormat("BridgeEA: CANCEL_PENDING_ORDER submit failed for #%I64u, err=%d retcode=%d",
                            ticket, GetLastError(), res.retcode));
      return;
   }
   LogInfo(StringFormat("BridgeEA: CANCEL_PENDING_ORDER - cancelling #%I64u", ticket));
}

//+------------------------------------------------------------------+
//| MODIFY_PENDING_ORDER: any of entry price, SL, TP and expiry.       |
//|                                                                    |
//| TRADE_ACTION_MODIFY is not a partial update (see                   |
//| ModifyPendingOrderStops), so every field is read from the live     |
//| order first and only the ones the payload names are replaced.      |
//| sl/tp 0 removes that stop; expiresInMinutes 0 makes it GTC, any   |
//| other value expires it that many minutes after TimeTradeServer(). |
//|                                                                    |
//| Validated here rather than left to the trade server, so a refusal  |
//| names its reason in the log instead of a bare retcode:             |
//|   - entry on the correct side of the market for the order type,    |
//|     and at least SYMBOL_TRADE_STOPS_LEVEL away from it             |
//|   - SL/TP on the correct side of the (new) entry, at least the     |
//|     stops level away                                               |
//|   - the expiry mode (GTC / specified) allowed by the symbol        |
//+------------------------------------------------------------------+
void HandleModifyPendingOrder(const string &payloadJson)
{
   string cmd = "MODIFY_PENDING_ORDER";
   double ticketD = 0;
   JsonExtractNumber(payloadJson, "ticket", ticketD);
   ulong ticket = (ulong)ticketD;
   if(!SelectCommandablePendingOrder(ticket, cmd))
      return;

   double newPrice = 0, newSL = 0, newTP = 0, newExpiryD = 0;
   bool setPrice  = JsonExtractNumber(payloadJson, "price", newPrice);
   bool setSL     = JsonExtractNumber(payloadJson, "sl", newSL);
   bool setTP     = JsonExtractNumber(payloadJson, "tp", newTP);
   bool setExpiry = JsonExtractNumber(payloadJson, "expiresInMinutes", newExpiryD);
   if(!setPrice && !setSL && !setTP && !setExpiry)
   {
      LogError("BridgeEA: " + cmd + " names nothing to change: " + payloadJson);
      return;
   }

   long magic = (long)OrderGetInteger(ORDER_MAGIC);
   if(IsGridMagic(magic) && (setPrice || setExpiry))
   {
      LogWarn(StringFormat("BridgeEA: %s refused for #%I64u - a grid leg's entry and expiry belong to the grid; use Edit grid (SL/TP edits are allowed)",
                           cmd, ticket));
      return;
   }
   // A zone limit's price and expiry define the ladder the trader previewed and
   // sized; moving one changes its risk. SL/TP edits are allowed.
   if(IsTradeZoneMagic(magic) && (setPrice || setExpiry))
   {
      LogWarn(StringFormat("BridgeEA: %s refused for #%I64u - a zone limit's price and expiry belong to its zone; remove and re-place the zone (SL/TP edits are allowed)",
                           cmd, ticket));
      return;
   }
   if(PendingOrderIsFrozen(ticket, cmd))
      return;

   string symbol = OrderGetString(ORDER_SYMBOL);
   int    digits = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
   double point  = SymbolInfoDouble(symbol, SYMBOL_POINT);
   ENUM_ORDER_TYPE type = (ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE);
   bool isBuy = IsBuyOrderType(type);

   double curPrice = OrderGetDouble(ORDER_PRICE_OPEN);
   double price    = setPrice ? NormalizePrice(symbol, newPrice) : curPrice;
   double sl       = setSL ? (newSL > 0 ? NormalizePrice(symbol, newSL) : 0) : OrderGetDouble(ORDER_SL);
   double tp       = setTP ? (newTP > 0 ? NormalizePrice(symbol, newTP) : 0) : OrderGetDouble(ORDER_TP);
   ENUM_ORDER_TYPE_TIME typeTime = (ENUM_ORDER_TYPE_TIME)OrderGetInteger(ORDER_TYPE_TIME);
   datetime expiry = (datetime)OrderGetInteger(ORDER_TIME_EXPIRATION);

   if(setPrice && (type == ORDER_TYPE_BUY_STOP_LIMIT || type == ORDER_TYPE_SELL_STOP_LIMIT))
   {
      // Moving a stop-limit's trigger without its limit price (or vice versa)
      // could invert the pair; the app never offers it, so refuse rather than guess.
      LogWarn(StringFormat("BridgeEA: %s refused for #%I64u - entry changes on stop-limit orders are not supported", cmd, ticket));
      return;
   }
   if(price <= 0)
   {
      LogError(StringFormat("BridgeEA: %s refused for #%I64u - invalid entry price", cmd, ticket));
      return;
   }

   long   stopsLevel = SymbolInfoInteger(symbol, SYMBOL_TRADE_STOPS_LEVEL);
   double minDist    = (stopsLevel > 0 && point > 0) ? stopsLevel * point : 0;

   if(setPrice)
   {
      double ask = SymbolInfoDouble(symbol, SYMBOL_ASK);
      double bid = SymbolInfoDouble(symbol, SYMBOL_BID);
      if(ask <= 0 || bid <= 0)
      {
         LogWarn(StringFormat("BridgeEA: %s refused for #%I64u - no quote for %s", cmd, ticket, symbol));
         return;
      }
      bool sideOk = true;
      double ref  = isBuy ? ask : bid;
      switch(type)
      {
         case ORDER_TYPE_BUY_LIMIT:  sideOk = price < ask; break;
         case ORDER_TYPE_SELL_LIMIT: sideOk = price > bid; break;
         case ORDER_TYPE_BUY_STOP:   sideOk = price > ask; break;
         case ORDER_TYPE_SELL_STOP:  sideOk = price < bid; break;
         default: break;
      }
      if(!sideOk)
      {
         LogWarn(StringFormat("BridgeEA: %s refused for #%I64u - entry %s is on the wrong side of the market (%s) for a %s",
                              cmd, ticket, DoubleToString(price, digits), DoubleToString(ref, digits), PendingOrderTypeName(type)));
         return;
      }
      if(minDist > 0 && MathAbs(price - ref) < minDist)
      {
         LogWarn(StringFormat("BridgeEA: %s refused for #%I64u - entry %s is inside the broker's %d-point stops level of the market",
                              cmd, ticket, DoubleToString(price, digits), (int)stopsLevel));
         return;
      }
   }

   // Stops are checked against the entry the order will have AFTER this
   // modify -- moving the entry can put an unchanged SL on the wrong side.
   if(sl > 0 && ((isBuy && sl >= price) || (!isBuy && sl <= price) || (minDist > 0 && MathAbs(price - sl) < minDist)))
   {
      LogWarn(StringFormat("BridgeEA: %s refused for #%I64u - SL %s is invalid for entry %s (wrong side or inside the %d-point stops level)",
                           cmd, ticket, DoubleToString(sl, digits), DoubleToString(price, digits), (int)stopsLevel));
      return;
   }
   if(tp > 0 && ((isBuy && tp <= price) || (!isBuy && tp >= price) || (minDist > 0 && MathAbs(tp - price) < minDist)))
   {
      LogWarn(StringFormat("BridgeEA: %s refused for #%I64u - TP %s is invalid for entry %s (wrong side or inside the %d-point stops level)",
                           cmd, ticket, DoubleToString(tp, digits), DoubleToString(price, digits), (int)stopsLevel));
      return;
   }

   if(setExpiry)
   {
      long minutes = (long)newExpiryD;
      int  allowed = (int)SymbolInfoInteger(symbol, SYMBOL_EXPIRATION_MODE);
      if(minutes <= 0)
      {
         if((allowed & SYMBOL_EXPIRATION_GTC) == 0)
         {
            LogWarn(StringFormat("BridgeEA: %s refused for #%I64u - %s does not allow good-till-cancelled orders", cmd, ticket, symbol));
            return;
         }
         typeTime = ORDER_TIME_GTC;
         expiry   = 0;
      }
      else
      {
         if((allowed & SYMBOL_EXPIRATION_SPECIFIED) == 0)
         {
            LogWarn(StringFormat("BridgeEA: %s refused for #%I64u - %s does not allow a specified expiry", cmd, ticket, symbol));
            return;
         }
         // Relative to the broker's own clock: the phone doesn't know the
         // server's timezone, which is why the wire carries minutes.
         typeTime = ORDER_TIME_SPECIFIED;
         expiry   = TimeTradeServer() + (datetime)(minutes * 60);
      }
   }

   MqlTradeRequest req;
   MqlTradeResult  res;
   ZeroMemory(req);
   ZeroMemory(res);
   req.action     = TRADE_ACTION_MODIFY;
   req.order      = ticket;
   req.symbol     = symbol;
   req.price      = price;
   req.stoplimit  = OrderGetDouble(ORDER_PRICE_STOPLIMIT); // re-sent: MODIFY wipes what it isn't given
   req.sl         = sl;
   req.tp         = tp;
   req.type_time  = typeTime;
   req.expiration = expiry;

   if(!OrderSendAsync(req, res))
   {
      LogError(StringFormat("BridgeEA: %s submit failed for #%I64u, err=%d retcode=%d",
                            cmd, ticket, GetLastError(), res.retcode));
      return;
   }
   LogInfo(StringFormat("BridgeEA: %s - #%I64u entry %s sl %s tp %s expiry %I64d",
                        cmd, ticket, DoubleToString(price, digits), DoubleToString(sl, digits),
                        DoubleToString(tp, digits), (long)expiry));
}

void HandleCloseAll(const string &payloadJson)
{
   int n = CloseAllPositions();
   LogInfo(StringFormat("BridgeEA: CLOSE_ALL - closing %d position(s)", n));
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
   int outOfScope = 0;
   int n = LockAllWinningLegsToBreakeven(outOfScope);
   // Both counts, always: "locked 0" on its own cannot distinguish "nothing was
   // far enough into profit" from "every open trade was hand-placed and the
   // Basket Command Scope excluded it", and confusing those two is exactly why
   // this command looked broken on a hand-traded account.
   LogInfo(StringFormat("BridgeEA: PANIC_BREAKEVEN (scope=%s) - locked %d position(s) already past their own fee-inclusive breakeven, %d skipped as out of scope",
               BasketScopeName(), n, outOfScope));
}

// REVERSE_ALL: closes every open position this EA owns and immediately
// opens a fresh position of the SAME volume on the OPPOSITE side, mirroring
// the closed position's SL distance from its own entry (direction-flipped)
// onto the new entry -- CLAUDE.md requires every order carry a Stop Loss,
// so a reversed position skips re-entry if the original had none to mirror.
// Submitted as a single plain market leg, not run through the multi-tranche
// EXECUTE_ORDER path -- a mirrored position already has a known, exact lot
// size to preserve, and that path exists to size and split a NEW order from
// scratch, not to re-open one at a volume already decided. (This used to
// also dodge a risk-percent/lots ambiguity in that path -- see
// BridgeEA.mq5's header comment for the incident; that ambiguity is gone
// EA-wide now, but going through a 3-way split for a same-volume mirror
// would still be the wrong tool for the job.) Tagged with its own orderId
// so it shows up as its own group in TRADE_UPDATE/BASKET_STATUS. Best-effort
// per position: a failed
// close or re-entry for one ticket doesn't block the rest. Skipped entirely
// while the equity kill-switch has latched, same as any other
// position-opening command.
void HandleReverseAll(const string &payloadJson)
{
   if(g_emergencyHalt)
   {
      LogError("BridgeEA: REVERSE_ALL rejected - EMERGENCY_HALT active (equity kill-switch tripped)");
      return;
   }
   if(!MQLInfoInteger(MQL_TRADE_ALLOWED))
   {
      LogError("BridgeEA: REVERSE_ALL rejected - AutoTrading disabled");
      return;
   }

   int reversed = 0;
   int total = PositionsTotal();
   for(int i = total - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(!IsCommandableMagic((long)PositionGetInteger(POSITION_MAGIC)))
         continue;
      if(IsRescueAdoptedTicket(ticket))
      {
         LogWarn(StringFormat("BridgeEA: REVERSE_ALL skipping #%d - a rescue is actively managing this position", ticket));
         continue;
      }

      string symbol    = PositionGetString(POSITION_SYMBOL);
      long   type        = PositionGetInteger(POSITION_TYPE);
      double volume      = PositionGetDouble(POSITION_VOLUME);
      double openPrice  = PositionGetDouble(POSITION_PRICE_OPEN);
      double curSL       = PositionEffectiveSL(ticket);   // virtual stop included (VirtualSlTp.mqh)

      if(curSL <= 0)
      {
         LogWarn(StringFormat("BridgeEA: REVERSE_ALL skipping #%d - no Stop Loss to mirror onto the reversed entry", ticket));
         continue;
      }
      double slDistance = MathAbs(openPrice - curSL);

      if(!ClosePositionAsync(ticket))
      {
         LogError(StringFormat("BridgeEA: REVERSE_ALL close submit failed for #%d, err=%d", ticket, GetLastError()));
         continue;
      }

      MqlTick tick;
      if(!SymbolInfoTick(symbol, tick))
      {
         LogWarn(StringFormat("BridgeEA: REVERSE_ALL - no tick data for %s, skipping re-entry after closing #%d", symbol, ticket));
         continue;
      }

      double lots = NormalizeVolume(symbol, volume);
      if(lots <= 0)
      {
         LogWarn(StringFormat("BridgeEA: REVERSE_ALL - #%d volume %.2f below broker minimum for %s, no re-entry", ticket, volume, symbol));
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
   LogInfo(StringFormat("BridgeEA: REVERSE_ALL - reversed %d position(s)", reversed));
}

void HandleSetBasketTarget(const string &payloadJson)
{
   bool enabled;
   if(!JsonExtractBool(payloadJson, "enabled", enabled))
   {
      LogError("BridgeEA: SET_BASKET_TARGET missing enabled flag: " + payloadJson);
      return;
   }
   double targetMoney = 0;
   bool hasTarget = JsonExtractNumber(payloadJson, "targetMoney", targetMoney);
   if(enabled && (!hasTarget || targetMoney <= 0))
   {
      LogError("BridgeEA: SET_BASKET_TARGET rejected - enabling requires a positive targetMoney: " + payloadJson);
      return;
   }

   g_basketTarget.SetTarget(enabled, targetMoney);
   LogInfo(StringFormat("BridgeEA: Basket Target %s", enabled ? StringFormat("ENABLED at %.2f", targetMoney) : "disabled"));
}

void HandleSetBasketEquityTrail(const string &payloadJson)
{
   bool enabled;
   if(!JsonExtractBool(payloadJson, "enabled", enabled))
   {
      LogError("BridgeEA: SET_BASKET_EQUITY_TRAIL missing enabled flag: " + payloadJson);
      return;
   }
   double trailMoney = 0;
   bool hasTrail = JsonExtractNumber(payloadJson, "trailMoney", trailMoney);
   if(enabled && (!hasTrail || trailMoney <= 0))
   {
      LogError("BridgeEA: SET_BASKET_EQUITY_TRAIL rejected - enabling requires a positive trailMoney: " + payloadJson);
      return;
   }

   g_basketEquityTrail.SetTrail(enabled, trailMoney);
   LogInfo(StringFormat("BridgeEA: Basket Equity Trail %s", enabled ? StringFormat("ENABLED at %.2f", trailMoney) : "disabled"));
}

void HandleScaleOut(const string &payloadJson)
{
   double percent;
   if(!JsonExtractNumber(payloadJson, "percent", percent) || percent <= 0 || percent > 100)
   {
      LogError("BridgeEA: SCALE_OUT rejected - percent must be in (0, 100]: " + payloadJson);
      return;
   }
   int matched = 0, belowMinimum = 0, submitFailed = 0;
   int submitted = ScaleOutAll(percent, matched, belowMinimum, submitFailed);
   LogInfo(StringFormat("BridgeEA: SCALE_OUT %.1f%% - submitted for %d position(s)", percent, submitted));

   // The app's generic ACK ("Scaled out") only means this command reached
   // the terminal -- it fires the same way whether every matched position
   // closed or every one was skipped (e.g. already sitting at the broker's
   // volume minimum). This is the real outcome, sent once per SCALE_OUT so
   // the app can stop showing a success toast for a command that changed
   // nothing.
   string resultPayload = StringFormat(
      "{\"percent\":%.2f,\"matched\":%d,\"submitted\":%d,\"belowMinimum\":%d,\"submitFailed\":%d,\"timestamp\":%I64d}",
      percent, matched, submitted, belowMinimum, submitFailed, EpochMillis());
   SendLine(BuildEnvelope("SCALE_OUT_RESULT", resultPayload));
}

//+------------------------------------------------------------------+
//| CLOSE_POSITIONS: fully close an explicit list of tickets.          |
//|                                                                    |
//| Backs the app's per-pair "Close Top / Bottom N" control. The app   |
//| ranks the legs by entry price and shows the trader exactly which   |
//| ones it picked; this handler closes THOSE tickets and nothing else.|
//| It deliberately does not re-rank: a grid leg filling between the   |
//| tap and this frame arriving would shift the ranking and close a    |
//| leg the trader never saw. A ticket that is already gone is counted |
//| as notFound -- never retargeted to a neighbour.                    |
//|                                                                    |
//| Per ticket: HandleClosePosition's scope check (IsCommandableMagic) |
//| plus CloseAllPositions's rescue stance (an adopted leg is skipped, |
//| never pulled out from under a live hedge).                         |
//+------------------------------------------------------------------+
void HandleClosePositions(const string &payloadJson)
{
   double ticketFields[];
   if(!JsonExtractNumberArray(payloadJson, "tickets", ticketFields))
   {
      LogError("BridgeEA: CLOSE_POSITIONS rejected - missing/invalid tickets array: " + payloadJson);
      return;
   }
   int requested = ArraySize(ticketFields);
   if(requested < 1 || requested > 50)
   {
      LogError(StringFormat("BridgeEA: CLOSE_POSITIONS rejected - expected 1..50 tickets, got %d: %s", requested, payloadJson));
      return;
   }
   // Re-validated here rather than trusting the bridge schema: a duplicate
   // would submit two full-volume closes against one ticket, and a fractional
   // or non-positive value is not a ticket at all. Refuse the whole command
   // rather than close a partial, guessed-at subset.
   ulong tickets[];
   ArrayResize(tickets, requested);
   for(int i = 0; i < requested; i++)
   {
      double f = ticketFields[i];
      if(f < 1 || f != MathFloor(f))
      {
         LogError("BridgeEA: CLOSE_POSITIONS rejected - invalid ticket value: " + payloadJson);
         return;
      }
      tickets[i] = (ulong)f;
      for(int j = 0; j < i; j++)
      {
         if(tickets[j] == tickets[i])
         {
            LogError(StringFormat("BridgeEA: CLOSE_POSITIONS rejected - duplicate ticket #%I64u: %s", tickets[i], payloadJson));
            return;
         }
      }
   }

   string reason = "";
   JsonExtractString(payloadJson, "reason", reason); // optional log label

   int submitted = 0, notFound = 0, refusedScope = 0, skippedRescue = 0, submitFailed = 0;
   for(int i = 0; i < requested; i++)
   {
      ulong ticket = tickets[i];
      if(!PositionSelectByTicket(ticket))
      {
         LogWarn(StringFormat("BridgeEA: CLOSE_POSITIONS #%I64u - position not found (already closed?)", ticket));
         notFound++;
         continue;
      }
      long magic = (long)PositionGetInteger(POSITION_MAGIC);
      if(!IsCommandableMagic(magic))
      {
         LogError(StringFormat("BridgeEA: CLOSE_POSITIONS #%I64u refused - outside the %s basket command scope (magic %d)",
                     ticket, BasketScopeName(), magic));
         refusedScope++;
         continue;
      }
      if(IsRescueAdoptedTicket(ticket))
      {
         LogWarn(StringFormat("BridgeEA: CLOSE_POSITIONS #%I64u skipped - adopted by a live rescue", ticket));
         skippedRescue++;
         continue;
      }
      // ClosePositionAsync logs GetLastError() itself on a failed submit.
      if(ClosePositionAsync(ticket))
         submitted++;
      else
         submitFailed++;
   }

   LogInfo(StringFormat("BridgeEA: CLOSE_POSITIONS%s - %d requested, %d submitted, %d not found, %d out of scope, %d rescue-adopted, %d failed",
                        reason == "" ? "" : " (" + reason + ")",
                        requested, submitted, notFound, refusedScope, skippedRescue, submitFailed));

   // The app's generic ACK only means the command reached the terminal; this
   // is the real outcome, sent once per CLOSE_POSITIONS. Field names are kept
   // in lockstep with vps_bridge's ClosePositionsResultPayload (types.ts).
   string resultPayload = StringFormat(
      "{\"requested\":%d,\"submitted\":%d,\"notFound\":%d,\"refusedScope\":%d,\"skippedRescue\":%d,\"submitFailed\":%d,\"timestamp\":%I64d}",
      requested, submitted, notFound, refusedScope, skippedRescue, submitFailed, EpochMillis());
   SendLine(BuildEnvelope("CLOSE_POSITIONS_RESULT", resultPayload));
}

// The app's generic ACK ("Position reduced") only means REDUCE_POSITION
// reached the terminal -- it fires the same way whether the leg actually
// closed or was refused/skipped outright. This is the real outcome, shared
// by every HandleReducePosition exit path so the app never has to guess from
// silence which one happened. status is one of SUBMITTED/BELOW_MINIMUM/
// SUBMIT_FAILED/NOT_FOUND/REFUSED_SCOPE, kept in lockstep with vps_bridge's
// ReducePositionResultPayload.status union (src/schemas/types.ts).
void SendReducePositionResult(ulong ticket, double percent, string status)
{
   string resultPayload = StringFormat(
      "{\"ticket\":%I64u,\"percent\":%.2f,\"status\":\"%s\",\"timestamp\":%I64d}",
      ticket, percent, status, EpochMillis());
   SendLine(BuildEnvelope("REDUCE_POSITION_RESULT", resultPayload));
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
      LogError("BridgeEA: REDUCE_POSITION rejected - missing/invalid ticket: " + payloadJson);
      return;
   }
   if(!JsonExtractNumber(payloadJson, "percent", percent) || percent <= 0 || percent > 100)
   {
      LogError("BridgeEA: REDUCE_POSITION rejected - percent must be in (0, 100]: " + payloadJson);
      return;
   }

   ulong ticket = (ulong)ticketField;
   if(!PositionSelectByTicket(ticket))
   {
      LogError(StringFormat("BridgeEA: REDUCE_POSITION #%I64u refused - no such open position", ticket));
      SendReducePositionResult(ticket, percent, "NOT_FOUND");
      return;
   }

   long magic = (long)PositionGetInteger(POSITION_MAGIC);
   if(!IsCommandableMagic(magic) && !IsRescueAdoptedTicket(ticket))
   {
      LogError(StringFormat("BridgeEA: REDUCE_POSITION #%I64u refused - outside the %s basket command scope (magic %d) and not adopted by a rescue",
                  ticket, BasketScopeName(), magic));
      SendReducePositionResult(ticket, percent, "REFUSED_SCOPE");
      return;
   }

   string reason = "";
   if(ReducePositionByTicket(ticket, percent, "REDUCE_POSITION", reason))
      LogInfo(StringFormat("BridgeEA: REDUCE_POSITION #%I64u - %.1f%% submitted", ticket, percent));
   SendReducePositionResult(ticket, percent, reason);
}

void HandleSetTimeExitRule(const string &payloadJson)
{
   bool enabled;
   if(!JsonExtractBool(payloadJson, "enabled", enabled))
   {
      LogError("BridgeEA: SET_TIME_EXIT_RULE missing enabled flag: " + payloadJson);
      return;
   }
   double maxMinutesField = 0;
   bool hasMax = JsonExtractNumber(payloadJson, "maxMinutesOpen", maxMinutesField);
   if(enabled && (!hasMax || maxMinutesField <= 0))
   {
      LogError("BridgeEA: SET_TIME_EXIT_RULE rejected - enabling requires a positive maxMinutesOpen: " + payloadJson);
      return;
   }

   g_timeExit.SetRule(enabled, (int)MathRound(maxMinutesField));
   LogInfo(StringFormat("BridgeEA: Time Exit Rule %s", enabled ? StringFormat("ENABLED at %d min", (int)MathRound(maxMinutesField)) : "disabled"));
}

// Arms/disarms Symbol Breakeven Auto-Close for ONE symbol. See this file's
// header for the wire format, ComputeSymbolCloseBuffer for the buffer's
// shape, and SymbolBreakevenCloseSlot for what "snapshotted at arm time"
// means here.
//
// flatFloor/spreadMult/pctOfPrice are each optional per-arm overrides of the
// EA's own InpSymbolBreakevenClose* defaults -- omitted means "use the
// default", not "use 0". flatFloor is validated positive the same way every
// sibling rule's arming value is (SET_BASKET_TARGET's targetMoney,
// SET_TIME_EXIT_RULE's maxMinutesOpen): a 0 or negative floor would let the
// buffer collapse toward nothing, defeating the entire reason it exists.
void HandleSetSymbolBreakevenClose(const string &payloadJson)
{
   string symbol;
   if(!JsonExtractString(payloadJson, "symbol", symbol) || StringLen(symbol) == 0)
   {
      LogError("BridgeEA: SET_SYMBOL_BREAKEVEN_CLOSE missing symbol: " + payloadJson);
      return;
   }
   bool enabled;
   if(!JsonExtractBool(payloadJson, "enabled", enabled))
   {
      LogError("BridgeEA: SET_SYMBOL_BREAKEVEN_CLOSE missing enabled flag: " + payloadJson);
      return;
   }

   if(!enabled)
   {
      g_symBEClose.SetArmed(symbol, false, 0, 0, 0);
      LogInfo(StringFormat("BridgeEA: Symbol Breakeven Close %s disabled", symbol));
      return;
   }

   double flatFloor = InpSymbolBreakevenCloseFlatFloor;
   JsonExtractNumber(payloadJson, "flatFloor", flatFloor);
   double spreadMult = InpSymbolBreakevenCloseSpreadMult;
   JsonExtractNumber(payloadJson, "spreadMult", spreadMult);
   double pctOfPrice = InpSymbolBreakevenClosePctOfPrice;
   JsonExtractNumber(payloadJson, "pctOfPrice", pctOfPrice);
   // 0 is the valid "no target, buffer-only" sentinel -- unlike flatFloor,
   // which must be strictly positive, targetProfitMoney has no default to
   // fall back to besides 0.
   double targetProfitMoney = 0;
   JsonExtractNumber(payloadJson, "targetProfitMoney", targetProfitMoney);

   if(flatFloor <= 0)
   {
      LogError(StringFormat("BridgeEA: SET_SYMBOL_BREAKEVEN_CLOSE %s rejected - flatFloor must be positive: %s", symbol, payloadJson));
      return;
   }
   if(spreadMult < 0 || spreadMult > kSymBESpreadMultMax)
   {
      LogError(StringFormat("BridgeEA: SET_SYMBOL_BREAKEVEN_CLOSE %s rejected - spreadMult outside [0, %.1f]: %s", symbol, kSymBESpreadMultMax, payloadJson));
      return;
   }
   if(pctOfPrice < 0 || pctOfPrice > kSymBEPctOfPriceMax)
   {
      LogError(StringFormat("BridgeEA: SET_SYMBOL_BREAKEVEN_CLOSE %s rejected - pctOfPrice outside [0, %.3f]: %s", symbol, kSymBEPctOfPriceMax, payloadJson));
      return;
   }
   if(targetProfitMoney < 0)
   {
      LogError(StringFormat("BridgeEA: SET_SYMBOL_BREAKEVEN_CLOSE %s rejected - targetProfitMoney must not be negative: %s", symbol, payloadJson));
      return;
   }

   if(!g_symBEClose.SetArmed(symbol, true, flatFloor, spreadMult, pctOfPrice, targetProfitMoney))
   {
      LogError(StringFormat("BridgeEA: SET_SYMBOL_BREAKEVEN_CLOSE %s rejected - at the %d-symbol cap", symbol, kSymBECloseMaxSlots));
      return;
   }
   LogInfo(StringFormat("BridgeEA: Symbol Breakeven Close %s ENABLED (floor %.2f, spread x%.1f, %.3f%% of price, target %.2f)",
               symbol, flatFloor, spreadMult, pctOfPrice * 100.0, targetProfitMoney));
}

// Arms/disarms Symbol Breakeven SL-Lock for ONE symbol. See
// SymbolBreakevenLockManager's header for the mechanism, and
// setSymbolBreakevenLock.schema.ts for the wire format.
//
// Unlike SET_SYMBOL_BREAKEVEN_CLOSE, thresholdMoney has no EA-side default
// to fall back on -- there is no slippage buffer for a pure SL move, so
// enabling this rule with no threshold would be a silent no-op with nothing
// to arm. It is therefore required (and validated positive) whenever
// enabled=true.
void HandleSetSymbolBreakevenLock(const string &payloadJson)
{
   string symbol;
   if(!JsonExtractString(payloadJson, "symbol", symbol) || StringLen(symbol) == 0)
   {
      LogError("BridgeEA: SET_SYMBOL_BREAKEVEN_LOCK missing symbol: " + payloadJson);
      return;
   }
   bool enabled;
   if(!JsonExtractBool(payloadJson, "enabled", enabled))
   {
      LogError("BridgeEA: SET_SYMBOL_BREAKEVEN_LOCK missing enabled flag: " + payloadJson);
      return;
   }

   if(!enabled)
   {
      g_symBELock.SetArmed(symbol, false, 0);
      LogInfo(StringFormat("BridgeEA: Symbol Breakeven Lock %s disabled", symbol));
      return;
   }

   double thresholdMoney = 0;
   bool hasThreshold = JsonExtractNumber(payloadJson, "thresholdMoney", thresholdMoney);
   if(!hasThreshold || thresholdMoney <= 0)
   {
      LogError(StringFormat("BridgeEA: SET_SYMBOL_BREAKEVEN_LOCK %s rejected - enabling requires a positive thresholdMoney: %s", symbol, payloadJson));
      return;
   }

   if(!g_symBELock.SetArmed(symbol, true, thresholdMoney))
   {
      LogError(StringFormat("BridgeEA: SET_SYMBOL_BREAKEVEN_LOCK %s rejected - at the %d-symbol cap", symbol, kSymBELockMaxSlots));
      return;
   }
   LogInfo(StringFormat("BridgeEA: Symbol Breakeven Lock %s ENABLED (threshold %.2f)", symbol, thresholdMoney));
}

// Distance units MODIFY_SL_TP can express sl/tp in.
#define MODIFY_UNIT_PRICE 0
#define MODIFY_UNIT_PIPS  1
#define MODIFY_UNIT_MONEY 2

string ModifyUnitName(const int unit)
{
   if(unit == MODIFY_UNIT_PIPS)
      return "pips";
   if(unit == MODIFY_UNIT_MONEY)
      return "money";
   return "price";
}

// Price distance at which ONE position of `volume` lots gains/loses `money`
// (account currency). distance = money / (volume * tickValue / tickSize).
// SL uses the loss-side tick value and TP the profit-side one -- the same
// choice ManualRiskGuard / ManualTpGuard make (they differ on cross pairs).
// Kept local because those headers are included after this one. Returns 0
// when the symbol/volume data is unusable; callers MUST then skip the
// modify, never send a 0 (which would clear the stop).
double ModifyMoneyToPriceDistance(const string symbol, double volume, double money, bool isStop)
{
   double tickSize  = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
   double tickValue = SymbolInfoDouble(symbol, isStop ? SYMBOL_TRADE_TICK_VALUE_LOSS : SYMBOL_TRADE_TICK_VALUE_PROFIT);
   if(tickValue <= 0)
      tickValue = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE);
   if(tickSize <= 0 || tickValue <= 0 || volume <= 0 || money <= 0)
      return 0;
   double dist = money / (volume * (tickValue / tickSize));
   // Never below one tick, so a tiny amount cannot round to the entry price.
   if(dist < tickSize)
      dist = tickSize;
   return MathRound(dist / tickSize) * tickSize;
}

// Shared by the position and pending-order resolvers. Anchor is the entry
// (or resting) price. Returns false -- leaving outputs 0 -- if a requested
// money distance could not be computed.
bool ResolveModifyStopsFromAnchor(const string symbol, bool isBuy, double anchor, double volume,
                                  int unit, double slValue, bool hasSlValue, double tpValue, bool hasTpValue,
                                  double &outSL, double &outTP)
{
   outSL = 0;
   outTP = 0;
   if(unit == MODIFY_UNIT_PRICE)
   {
      if(hasSlValue)
         outSL = NormalizePrice(symbol, slValue);
      if(hasTpValue)
         outTP = NormalizePrice(symbol, tpValue);
      return true;
   }
   double slDist = 0, tpDist = 0;
   if(unit == MODIFY_UNIT_PIPS)
   {
      double pip = PipSize(symbol);
      slDist = slValue * pip;
      tpDist = tpValue * pip;
   }
   else
   {
      if(hasSlValue)
      {
         // slValue < 0 = profit-locking stop: same distance, opposite side.
         slDist = ModifyMoneyToPriceDistance(symbol, volume, MathAbs(slValue), true);
         if(slDist <= 0)
            return false;
         if(slValue < 0)
            slDist = -slDist;
      }
      if(hasTpValue)
      {
         tpDist = ModifyMoneyToPriceDistance(symbol, volume, tpValue, false);
         if(tpDist <= 0)
            return false;
      }
   }
   if(hasSlValue)
      outSL = NormalizePrice(symbol, isBuy ? anchor - slDist : anchor + slDist);
   if(hasTpValue)
      outTP = NormalizePrice(symbol, isBuy ? anchor + tpDist : anchor - tpDist);
   return true;
}

// Resolves the sl/tp to submit for the CURRENTLY SELECTED position (caller
// must have already done PositionSelectByTicket/PositionGetTicket), given
// the shared price/pips/money interpretation (see this file's header comment).
// unit=PRICE: slValue/tpValue are absolute prices, used as-is (rounded).
// unit=PIPS: a pips distance from THIS position's own entry price, on the
// correct side for its direction.
// unit=MONEY: the amount THIS position (at its own lots) loses at the SL /
// gains at the TP, converted to a price distance from its entry.
// Returns false when a money distance cannot be computed -- skip the modify.
bool ResolveModifyStopsForSelectedPosition(int unit, double slValue, bool hasSlValue, double tpValue, bool hasTpValue,
                                            double &outSL, double &outTP)
{
   string symbol = PositionGetString(POSITION_SYMBOL);
   bool   isBuy  = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY;
   return ResolveModifyStopsFromAnchor(symbol, isBuy, PositionGetDouble(POSITION_PRICE_OPEN), PositionGetDouble(POSITION_VOLUME),
                                       unit, slValue, hasSlValue, tpValue, hasTpValue, outSL, outTP);
}

// Same as ResolveModifyStopsForSelectedPosition, but for the CURRENTLY
// SELECTED pending order (caller must have already done OrderGetTicket +
// implicit select). Anchored to the order's own resting price
// (ORDER_PRICE_OPEN) rather than an entry price, since it has no fill yet --
// that resting price is what pips/money mode must offset from, and what the
// broker's stops-level check in ModifyPendingOrderStops measures against.
bool ResolveModifyStopsForSelectedOrder(int unit, double slValue, bool hasSlValue, double tpValue, bool hasTpValue,
                                         double &outSL, double &outTP)
{
   string symbol = OrderGetString(ORDER_SYMBOL);
   ENUM_ORDER_TYPE type = (ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE);
   bool isBuy = (type == ORDER_TYPE_BUY_LIMIT || type == ORDER_TYPE_BUY_STOP || type == ORDER_TYPE_BUY_STOP_LIMIT);
   return ResolveModifyStopsFromAnchor(symbol, isBuy, OrderGetDouble(ORDER_PRICE_OPEN), OrderGetDouble(ORDER_VOLUME_CURRENT),
                                       unit, slValue, hasSlValue, tpValue, hasTpValue, outSL, outTP);
}

// Granular TP/SL modification -- see the wire-format comment at the top of
// this file for the three mutually exclusive scopes (ticket / orderId /
// account-wide) and how `mode`/`applyToAll` layer on top. Every branch
// stays within IsOurMagic(), same as every other command here.
void HandleModifySlTp(const string &payloadJson)
{
   double ticketField = 0, sl = 0, tp = 0, slPips = 0, tpPips = 0, slMoney = 0, tpMoney = 0;
   string orderId = "", modeStr = "", directionStr = "", moneyBasisStr = "", slMoneySideStr = "";
   bool   applyToAll = false;

   bool hasTicket    = JsonExtractNumber(payloadJson, "ticket", ticketField);
   bool hasOrderId   = JsonExtractString(payloadJson, "orderId", orderId) && StringLen(orderId) > 0;
   bool hasMode      = JsonExtractString(payloadJson, "mode", modeStr);
   bool hasSL        = JsonExtractNumber(payloadJson, "sl", sl);
   bool hasTP        = JsonExtractNumber(payloadJson, "tp", tp);
   bool hasSlPips    = JsonExtractNumber(payloadJson, "slPips", slPips);
   bool hasTpPips    = JsonExtractNumber(payloadJson, "tpPips", tpPips);
   bool hasSlMoney   = JsonExtractNumber(payloadJson, "slMoney", slMoney);
   bool hasTpMoney   = JsonExtractNumber(payloadJson, "tpMoney", tpMoney);
   JsonExtractBool(payloadJson, "applyToAll", applyToAll);
   JsonExtractString(payloadJson, "moneyBasis", moneyBasisStr);
   bool combinedMoney = (moneyBasisStr == "combined");
   // slMoneySide: "loss" (default) = slMoney is lost at the SL, "profit" = it is
   // the profit the SL locks in. Internally a money SL is signed: positive =
   // loss, negative = locked profit, so the positive-only slMoney validation
   // above stays as is.
   bool hasSlMoneySide = JsonExtractString(payloadJson, "slMoneySide", slMoneySideStr);
   bool slLocksProfit  = (hasSlMoneySide && slMoneySideStr == "profit");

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
      LogError("BridgeEA: MODIFY_SL_TP rejected - invalid ticket: " + payloadJson);
      return;
   }
   if(hasSL && sl <= 0)
   {
      LogError("BridgeEA: MODIFY_SL_TP rejected - sl must be positive (this command cannot clear a position's Stop Loss): " + payloadJson);
      return;
   }
   if(hasTP && tp < 0)
   {
      LogError("BridgeEA: MODIFY_SL_TP rejected - tp must not be negative: " + payloadJson);
      return;
   }
   if((hasSlPips && slPips <= 0) || (hasTpPips && tpPips <= 0))
   {
      LogError("BridgeEA: MODIFY_SL_TP rejected - slPips/tpPips must be positive: " + payloadJson);
      return;
   }
   if((hasSlMoney && slMoney <= 0) || (hasTpMoney && tpMoney <= 0))
   {
      LogError("BridgeEA: MODIFY_SL_TP rejected - slMoney/tpMoney must be positive: " + payloadJson);
      return;
   }
   if(hasSlMoneySide && slMoneySideStr != "loss" && slMoneySideStr != "profit")
   {
      LogError("BridgeEA: MODIFY_SL_TP rejected - slMoneySide must be \"loss\" or \"profit\": " + payloadJson);
      return;
   }
   if(slLocksProfit && !hasSlMoney)
   {
      // A profit side without a money amount would silently place nothing the
      // trader asked for -- refuse rather than guess.
      LogError("BridgeEA: MODIFY_SL_TP rejected - slMoneySide \"profit\" requires slMoney: " + payloadJson);
      return;
   }
   if(hasTicket && hasOrderId)
   {
      LogError("BridgeEA: MODIFY_SL_TP rejected - ticket and orderId are mutually exclusive: " + payloadJson);
      return;
   }
   if(hasOrderId && applyToAll)
   {
      LogError("BridgeEA: MODIFY_SL_TP rejected - applyToAll is not supported with orderId scope: " + payloadJson);
      return;
   }
   if(hasDirection && !applyToAll)
   {
      // A single ticket and a grid deploy each already have their sides
      // fixed; narrowing by side there would silently do nothing on a
      // mismatch rather than what was asked. Refuse loudly instead.
      LogError("BridgeEA: MODIFY_SL_TP rejected - direction narrows an applyToAll batch and means nothing without it: " + payloadJson);
      return;
   }

   // unit: explicit `mode` wins; otherwise infer from which fields were
   // actually sent, same inference the legacy slPips/tpPips-only callers
   // already relied on (no behavior change for them).
   int unit = MODIFY_UNIT_PRICE;
   if(hasMode)
      unit = (modeStr == "pips") ? MODIFY_UNIT_PIPS : (modeStr == "money" ? MODIFY_UNIT_MONEY : MODIFY_UNIT_PRICE);
   else if(hasSlMoney || hasTpMoney)
      unit = MODIFY_UNIT_MONEY;
   else if(hasSlPips || hasTpPips)
      unit = MODIFY_UNIT_PIPS;

   // The legacy slPips/tpPips field names take priority over sl/tp when
   // both are present under pips mode -- sl/tp is the newer, mode-driven
   // way to pass the same pips distance. Money mode reads slMoney/tpMoney
   // only (sl/tp there would be ambiguous).
   double slValue = 0, tpValue = 0;
   bool   hasSlValue = false, hasTpValue = false;
   if(unit == MODIFY_UNIT_MONEY)
   {
      if(hasSlMoney) { slValue = slLocksProfit ? -slMoney : slMoney; hasSlValue = true; }
      if(hasTpMoney) { tpValue = tpMoney; hasTpValue = true; }
   }
   else if(unit == MODIFY_UNIT_PIPS)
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
      LogError("BridgeEA: MODIFY_SL_TP rejected - requires sl/tp, slPips/tpPips or slMoney/tpMoney: " + payloadJson);
      return;
   }
   if(combinedMoney && !(unit == MODIFY_UNIT_MONEY && hasTicket && applyToAll && hasDirection))
   {
      // One shared level only exists for one side of one symbol in money
      // mode; anything else would either be meaningless or silently fall back
      // to per-position amounts (N x the risk the trader typed). Refuse.
      LogError("BridgeEA: MODIFY_SL_TP rejected - moneyBasis \"combined\" requires money mode + ticket + applyToAll + direction: " + payloadJson);
      return;
   }

   if(hasTicket)
   {
      ulong ticket = (ulong)ticketField;
      if(!PositionSelectByTicket(ticket))
      {
         LogWarn(StringFormat("BridgeEA: MODIFY_SL_TP #%d - position not found (already closed?)", ticket));
         return;
      }
      long magic = (long)PositionGetInteger(POSITION_MAGIC);
      if(!IsCommandableMagic(magic))
      {
         LogError(StringFormat("BridgeEA: MODIFY_SL_TP #%d refused - outside the %s basket command scope (magic %d)",
                     ticket, BasketScopeName(), magic));
         return;
      }

      if(!applyToAll)
      {
         double outSL, outTP;
         if(!ResolveModifyStopsForSelectedPosition(unit, slValue, hasSlValue, tpValue, hasTpValue, outSL, outTP))
         {
            LogError(StringFormat("BridgeEA: MODIFY_SL_TP #%d rejected - cannot convert money to a price distance (symbol tick data / volume unavailable)", ticket));
            return;
         }
         ModifySlTpAsync(ticket, outSL, hasSlValue, outTP, hasTpValue);
         LogDebug(StringFormat("BridgeEA: MODIFY_SL_TP #%d submitted (%s)", ticket, ModifyUnitName(unit)));
         return;
      }

      // applyToAll + ticket: batch across every in-scope position on THIS
      // ticket's own symbol -- "the active magic-number/symbol group" instead
      // of just the one ticket.
      string refSymbol = PositionGetString(POSITION_SYMBOL);
      int total = PositionsTotal();

      if(combinedMoney)
      {
         // First pass, same filters as the sweep below: the combined budget
         // must be measured over exactly the positions that will get the stop.
         double sumVol = 0, sumVolPrice = 0;
         int legs = 0;
         for(int ci = 0; ci < total; ci++)
         {
            ulong ct = PositionGetTicket(ci);
            if(ct == 0)
               continue;
            if(PositionGetString(POSITION_SYMBOL) != refSymbol)
               continue;
            if(!IsCommandableMagic((long)PositionGetInteger(POSITION_MAGIC)))
               continue;
            if((PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) != wantBuy)
               continue;
            if(IsRescueAdoptedTicket(ct))
               continue;
            double vol = PositionGetDouble(POSITION_VOLUME);
            sumVol      += vol;
            sumVolPrice += vol * PositionGetDouble(POSITION_PRICE_OPEN);
            legs++;
         }
         if(sumVol <= 0)
         {
            LogError(StringFormat("BridgeEA: MODIFY_SL_TP combined (%s %s) rejected - no open positions on that side to size the amount against",
                                  refSymbol, directionStr));
            return;
         }
         double avgEntry = sumVolPrice / sumVol;
         double combinedSL = 0, combinedTP = 0;
         if(hasSlValue)
         {
            double slDist = ModifyMoneyToPriceDistance(refSymbol, sumVol, MathAbs(slValue), true);
            if(slDist > 0 && slValue < 0)
               slDist = -slDist;   // locked profit: the stop sits on the target side of the entry
            if(slDist == 0)
            {
               LogError(StringFormat("BridgeEA: MODIFY_SL_TP combined (%s %s) rejected - cannot convert money to a price distance (symbol tick data unavailable)",
                                     refSymbol, directionStr));
               return;
            }
            combinedSL = NormalizePrice(refSymbol, wantBuy ? avgEntry - slDist : avgEntry + slDist);
         }
         if(hasTpValue)
         {
            double tpDist = ModifyMoneyToPriceDistance(refSymbol, sumVol, tpValue, false);
            if(tpDist <= 0)
            {
               LogError(StringFormat("BridgeEA: MODIFY_SL_TP combined (%s %s) rejected - cannot convert money to a price distance (symbol tick data unavailable)",
                                     refSymbol, directionStr));
               return;
            }
            combinedTP = NormalizePrice(refSymbol, wantBuy ? avgEntry + tpDist : avgEntry - tpDist);
         }

         // A long closes at the bid, a short at the ask. If the shared level
         // is already on the wrong side of that quote, the side is already
         // past the budget (SL) or past the target (TP): the broker would
         // refuse the stop anyway, and silently skipping it would leave the
         // trader believing the cap is in place. Refuse the whole edit loudly.
         double closeQuote = SymbolInfoDouble(refSymbol, wantBuy ? SYMBOL_BID : SYMBOL_ASK);
         if(closeQuote > 0)
         {
            bool slBreached = hasSlValue && (wantBuy ? combinedSL >= closeQuote : combinedSL <= closeQuote);
            bool tpReached  = hasTpValue && (wantBuy ? combinedTP <= closeQuote : combinedTP >= closeQuote);
            if(slBreached || tpReached)
            {
               LogError(StringFormat("BridgeEA: MODIFY_SL_TP combined (%s %s, %d legs, %.2f lots, avg %s) rejected - %s %s is already %s the current price %s",
                                     refSymbol, directionStr, legs, sumVol, DoubleToString(avgEntry, (int)SymbolInfoInteger(refSymbol, SYMBOL_DIGITS)),
                                     slBreached ? "SL" : "TP",
                                     DoubleToString(slBreached ? combinedSL : combinedTP, (int)SymbolInfoInteger(refSymbol, SYMBOL_DIGITS)),
                                     slBreached ? "past" : "reached by",
                                     DoubleToString(closeQuote, (int)SymbolInfoInteger(refSymbol, SYMBOL_DIGITS))));
               return;
            }
         }

         LogWarn(StringFormat("BridgeEA: MODIFY_SL_TP combined (%s %s): %d legs, %.2f lots, avg entry %s -> SL %s (%.2f) / TP %s (%.2f)",
                              refSymbol, directionStr, legs, sumVol,
                              DoubleToString(avgEntry, (int)SymbolInfoInteger(refSymbol, SYMBOL_DIGITS)),
                              hasSlValue ? DoubleToString(combinedSL, (int)SymbolInfoInteger(refSymbol, SYMBOL_DIGITS)) : "unchanged", slValue,
                              hasTpValue ? DoubleToString(combinedTP, (int)SymbolInfoInteger(refSymbol, SYMBOL_DIGITS)) : "unchanged", tpValue));

         // From here it is a plain shared-price edit across the side.
         unit    = MODIFY_UNIT_PRICE;
         slValue = combinedSL;
         tpValue = combinedTP;
      }

      int matched = 0;
      int outOfScope = 0;
      for(int i = 0; i < total; i++)
      {
         ulong t = PositionGetTicket(i);
         if(t == 0)
            continue;
         if(PositionGetString(POSITION_SYMBOL) != refSymbol)
            continue;
         if(!IsCommandableMagic((long)PositionGetInteger(POSITION_MAGIC)))
         {
            outOfScope++;
            continue;
         }
         if(hasDirection && ((PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) != wantBuy))
            continue;
         if(IsRescueAdoptedTicket(t))
            continue; // group sweep -- don't silently move a rescue-managed stop
         double outSL, outTP;
         if(!ResolveModifyStopsForSelectedPosition(unit, slValue, hasSlValue, tpValue, hasTpValue, outSL, outTP))
            continue;
         ModifySlTpAsync(t, outSL, hasSlValue, outTP, hasTpValue);
         matched++;
      }

      // Resting legs on the same symbol+side matter here as much as filled
      // ones -- a partially-filled grid (or a mixed filled/resting manual
      // group) otherwise shows the new SL/TP on its open legs while every
      // still-pending one silently keeps the old values.
      int pendingMatched = 0;
      int totalOrders = OrdersTotal();
      for(int oi = 0; oi < totalOrders; oi++)
      {
         ulong ot = OrderGetTicket(oi);
         if(ot == 0)
            continue;
         if(OrderGetString(ORDER_SYMBOL) != refSymbol)
            continue;
         if(!IsCommandableMagic((long)OrderGetInteger(ORDER_MAGIC)))
            continue;
         ENUM_ORDER_TYPE ot_type = (ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE);
         bool orderIsBuy = (ot_type == ORDER_TYPE_BUY_LIMIT || ot_type == ORDER_TYPE_BUY_STOP || ot_type == ORDER_TYPE_BUY_STOP_LIMIT);
         if(hasDirection && orderIsBuy != wantBuy)
            continue;
         double outSL, outTP;
         if(!ResolveModifyStopsForSelectedOrder(unit, slValue, hasSlValue, tpValue, hasTpValue, outSL, outTP))
            continue;
         if(ModifyPendingOrderStops(ot, outSL, hasSlValue, outTP, hasTpValue))
            pendingMatched++;
      }

      LogWarn(StringFormat("BridgeEA: MODIFY_SL_TP applyToAll (symbol=%s, side=%s, %s, scope=%s) - submitted for %d position(s), %d pending order(s), %d skipped as out of scope",
                          refSymbol, hasDirection ? directionStr : "BOTH", ModifyUnitName(unit),
                          BasketScopeName(), matched, pendingMatched, outOfScope));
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
         // IsOurMagic, NOT IsCommandableMagic, and this one does not follow the
         // Basket Command Scope: an orderId addresses one grid deploy or tranche
         // group, and only a magic inside our own bands carries one. A
         // hand-opened position has no orderId to match, so widening here could
         // only ever mean inventing a group membership it does not have.
         if(!IsOurMagic(magic))
            continue;
         string label;
         if(ResolveOrderIdForMagic(magic, label) != orderId)
            continue;
         if(IsRescueAdoptedTicket(ticket))
            continue; // group sweep -- don't silently move a rescue-managed stop
         double outSL, outTP;
         if(!ResolveModifyStopsForSelectedPosition(unit, slValue, hasSlValue, tpValue, hasTpValue, outSL, outTP))
            continue;
         ModifySlTpAsync(ticket, outSL, hasSlValue, outTP, hasTpValue);
         matched++;
      }

      // A group is filled + resting legs together (a grid mid-fill is the
      // common case) -- the resting ones share the same magic/orderId and
      // need the same new stop, or they keep trading on the old one.
      int pendingMatched = 0;
      int totalOrders = OrdersTotal();
      for(int oi = 0; oi < totalOrders; oi++)
      {
         ulong ot = OrderGetTicket(oi);
         if(ot == 0)
            continue;
         long orderMagic = (long)OrderGetInteger(ORDER_MAGIC);
         if(!IsOurMagic(orderMagic))
            continue;
         string orderLabel;
         if(ResolveOrderIdForMagic(orderMagic, orderLabel) != orderId)
            continue;
         double outSL, outTP;
         if(!ResolveModifyStopsForSelectedOrder(unit, slValue, hasSlValue, tpValue, hasTpValue, outSL, outTP))
            continue;
         if(ModifyPendingOrderStops(ot, outSL, hasSlValue, outTP, hasTpValue))
            pendingMatched++;
      }

      LogDebug(StringFormat("BridgeEA: MODIFY_SL_TP orderId=%s (%s) - submitted for %d leg(s), %d pending order(s)",
                          orderId, ModifyUnitName(unit), matched, pendingMatched));
      return;
   }

   // Neither ticket nor orderId: every position within the Basket Command
   // Scope, any symbol -- this EA's own by default, plus hand-opened and/or
   // foreign-EA positions once the trader widens it. Price mode applies the
   // same raw price to every matched position (only sensible when they share a
   // symbol); pips mode is the multi-symbol-safe default, offset from each
   // position's OWN entry price.
   int modified = 0;
   int outOfScope = 0;
   int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(!IsCommandableMagic((long)PositionGetInteger(POSITION_MAGIC)))
      {
         outOfScope++;
         continue;
      }
      if(hasDirection && ((PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) != wantBuy))
         continue;
      if(IsRescueAdoptedTicket(ticket))
         continue; // group sweep -- don't silently move a rescue-managed stop

      double outSL, outTP;
      if(!ResolveModifyStopsForSelectedPosition(unit, slValue, hasSlValue, tpValue, hasTpValue, outSL, outTP))
         continue;
      ModifySlTpAsync(ticket, outSL, hasSlValue, outTP, hasTpValue);
      modified++;
   }

   // Same reasoning as the applyToAll/orderId scopes above: every resting
   // order within scope gets the new stop too, not just already-filled legs.
   int pendingModified = 0;
   int totalOrders = OrdersTotal();
   for(int oi = 0; oi < totalOrders; oi++)
   {
      ulong ot = OrderGetTicket(oi);
      if(ot == 0)
         continue;
      if(!IsCommandableMagic((long)OrderGetInteger(ORDER_MAGIC)))
         continue;
      ENUM_ORDER_TYPE ot_type = (ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE);
      bool orderIsBuy = (ot_type == ORDER_TYPE_BUY_LIMIT || ot_type == ORDER_TYPE_BUY_STOP || ot_type == ORDER_TYPE_BUY_STOP_LIMIT);
      if(hasDirection && orderIsBuy != wantBuy)
         continue;
      double outSL, outTP;
      if(!ResolveModifyStopsForSelectedOrder(unit, slValue, hasSlValue, tpValue, hasTpValue, outSL, outTP))
         continue;
      if(ModifyPendingOrderStops(ot, outSL, hasSlValue, outTP, hasTpValue))
         pendingModified++;
   }

   // The out-of-scope count is what makes "Apply to all positions" honest: a
   // bare "submitted for 0 position(s)" reads identically whether nothing was
   // open or every open trade was hand-placed and therefore skipped.
   LogWarn(StringFormat("BridgeEA: MODIFY_SL_TP account-wide (side=%s, %s, scope=%s) - submitted for %d position(s), %d pending order(s), %d skipped as out of scope",
                      hasDirection ? directionStr : "BOTH", ModifyUnitName(unit),
                      BasketScopeName(), modified, pendingModified, outOfScope));
}

// Arms (or, with an empty levels array, clears) a Take-Profit Ladder for one
// hand-opened side. See setTpLadder.schema.ts and TpLadderManager's own
// header comment for the full design (why this is EA-side price-watching
// rather than a second broker order, and its honest not-broker-guaranteed
// limit).
//
// `ticket` identifies the symbol; every commandable leg on that symbol
// matching `direction` is what the ladder covers -- same "one ticket names
// the symbol/side group" reading MODIFY_SL_TP's applyToAll+direction scope
// already uses. Levels are given as a distance from the group's own
// VOLUME-WEIGHTED AVERAGE ENTRY (in "price" mode, an absolute price; in
// "pips" mode, resolved off that same average) -- the average is what the
// app's Positions tab already shows the trader as "Average entry", so a
// level typed against it means what it looks like it means, and it stays
// meaningful even though the matched legs can each have a different entry.
void HandleSetTpLadder(const string &payloadJson)
{
   double ticketField = 0;
   string directionStr = "", modeStr = "";
   if(!JsonExtractNumber(payloadJson, "ticket", ticketField) || ticketField <= 0)
   {
      LogError("BridgeEA: SET_TP_LADDER rejected - missing/invalid ticket: " + payloadJson);
      return;
   }
   if(!JsonExtractString(payloadJson, "direction", directionStr) ||
      (directionStr != "BUY" && directionStr != "SELL"))
   {
      LogError("BridgeEA: SET_TP_LADDER rejected - direction must be BUY or SELL: " + payloadJson);
      return;
   }
   bool wantBuy = (directionStr == "BUY");
   bool pipsMode = JsonExtractString(payloadJson, "mode", modeStr) && modeStr == "pips";

   ulong ticket = (ulong)ticketField;
   if(!PositionSelectByTicket(ticket))
   {
      LogError("BridgeEA: SET_TP_LADDER rejected - ticket not found (already closed?): " + payloadJson);
      return;
   }
   string symbol = PositionGetString(POSITION_SYMBOL);
   if(!IsCommandableMagic((long)PositionGetInteger(POSITION_MAGIC)))
   {
      LogError(StringFormat("BridgeEA: SET_TP_LADDER #%d refused - outside the %s basket command scope", ticket, BasketScopeName()));
      return;
   }

   string levelObjs[];
   bool hasLevels = JsonExtractObjectArray(payloadJson, "levels", levelObjs);
   int rawCount = hasLevels ? ArraySize(levelObjs) : 0;
   if(!hasLevels)
   {
      LogError("BridgeEA: SET_TP_LADDER rejected - missing levels array: " + payloadJson);
      return;
   }
   if(rawCount > kTpLadderMaxLevels)
   {
      LogError(StringFormat("BridgeEA: SET_TP_LADDER %s %s rejected - %d levels exceeds the %d-level cap",
                  symbol, directionStr, rawCount, kTpLadderMaxLevels));
      return;
   }

   if(rawCount == 0)
   {
      double emptyPrices[];
      double emptyPercents[];
      g_tpLadder.SetLadder(symbol, wantBuy, emptyPrices, emptyPercents, 0);
      LogInfo(StringFormat("BridgeEA: TP Ladder %s %s cleared", symbol, directionStr));
      return;
   }

   // Volume-weighted average entry across every commandable leg on this
   // (symbol, direction) -- the reference point pips-mode levels resolve
   // against, and what "the correct side of entry" is validated against
   // for BOTH modes (an absolute price in "price" mode can still be typed
   // on the wrong side of it by mistake).
   double sumPriceVol = 0, sumVol = 0;
   int total = PositionsTotal();
   for(int p = 0; p < total; p++)
   {
      ulong t = PositionGetTicket(p);
      if(t == 0)
         continue;
      if(PositionGetString(POSITION_SYMBOL) != symbol)
         continue;
      if((PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) != wantBuy)
         continue;
      if(!IsCommandableMagic((long)PositionGetInteger(POSITION_MAGIC)))
         continue;
      double vol = PositionGetDouble(POSITION_VOLUME);
      sumPriceVol += PositionGetDouble(POSITION_PRICE_OPEN) * vol;
      sumVol      += vol;
   }
   if(sumVol <= 0)
   {
      LogError(StringFormat("BridgeEA: SET_TP_LADDER %s %s rejected - no commandable open volume on this side", symbol, directionStr));
      return;
   }
   double avgEntry = sumPriceVol / sumVol;
   double pip = PipSize(symbol);

   double prices[];
   double percents[];
   ArrayResize(prices, rawCount);
   ArrayResize(percents, rawCount);
   double prevLevel = avgEntry;
   for(int i = 0; i < rawCount; i++)
   {
      double priceField = 0, pipsField = 0, percentField = 0;
      bool hasPrice = JsonExtractNumber(levelObjs[i], "price", priceField);
      bool hasPips  = JsonExtractNumber(levelObjs[i], "pips", pipsField);
      bool hasPct   = JsonExtractNumber(levelObjs[i], "percent", percentField);
      if(!hasPct || percentField <= 0 || percentField > 100)
      {
         LogError(StringFormat("BridgeEA: SET_TP_LADDER %s %s rejected - level %d percent out of (0, 100]: %s",
                     symbol, directionStr, i + 1, levelObjs[i]));
         return;
      }
      double resolved;
      if(pipsMode)
      {
         if(!hasPips || pipsField <= 0)
         {
            LogError(StringFormat("BridgeEA: SET_TP_LADDER %s %s rejected - level %d missing a positive pips distance: %s",
                        symbol, directionStr, i + 1, levelObjs[i]));
            return;
         }
         resolved = wantBuy ? avgEntry + pipsField * pip : avgEntry - pipsField * pip;
      }
      else
      {
         if(!hasPrice || priceField <= 0)
         {
            LogError(StringFormat("BridgeEA: SET_TP_LADDER %s %s rejected - level %d missing a positive price: %s",
                        symbol, directionStr, i + 1, levelObjs[i]));
            return;
         }
         resolved = priceField;
      }
      resolved = NormalizePrice(symbol, resolved);

      // Must sit on the favourable side of entry, strictly beyond the
      // previous level -- the same "must clear the whole range, in order"
      // discipline modifyGrid.schema.ts's tp1/tp2/tp3 buckets already
      // require, so TP1 is always the nearest rung and TP3 the furthest.
      bool inOrder = wantBuy ? (resolved > prevLevel) : (resolved < prevLevel);
      if(!inOrder)
      {
         LogError(StringFormat("BridgeEA: SET_TP_LADDER %s %s rejected - level %d (%s) is not strictly beyond the previous level/entry (%s) on the %s side",
                     symbol, directionStr, i + 1, DoubleToString(resolved, (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS)),
                     DoubleToString(prevLevel, (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS)), directionStr));
         return;
      }
      prices[i]   = resolved;
      percents[i] = percentField;
      prevLevel   = resolved;
   }

   if(!g_tpLadder.SetLadder(symbol, wantBuy, prices, percents, rawCount))
   {
      LogError(StringFormat("BridgeEA: SET_TP_LADDER %s %s rejected - at the %d-ladder cap", symbol, directionStr, kTpLadderMaxSlots));
      return;
   }
   LogInfo(StringFormat("BridgeEA: TP Ladder %s %s ARMED with %d level(s), avg entry %s",
               symbol, directionStr, rawCount, DoubleToString(avgEntry, (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS))));
}

#endif // BASKET_MANAGER_MQH
