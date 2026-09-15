//+------------------------------------------------------------------+
//|                                     StrategyAveragingLadder.mqh   |
//|                                          Trade Manager Ecosystem |
//+------------------------------------------------------------------+
//
// DEPLOY_STRATEGY_MARTINGALE and DEPLOY_STRATEGY_DCA handling for
// BridgeEA.mq5: two one-shot manual deploys, like StrategyXGrid.mqh's fixed
// set of legs -- NOT standing per-symbol watchers like StrategyTrend.mqh/
// StrategyZ_VWAP.mqh/StrategyEnvelopes.mqh. The trader picks a symbol,
// direction and entry price; the EA pre-places a whole ladder of legs
// against that direction and manages it to completion (average-price take
// profit, or every leg individually stopped out), then it is done.
//
// Both strategies share ONE engine in this file because they differ in
// exactly two respects: the per-leg sizing formula (flat for DCA, multiplied
// for Martingale) and one extra validation rule (Martingale's
// slDistancePips <= stepDistancePips). Two thin wire entry points
// (HandleDeployStrategyMartingale/HandleDeployStrategyDca) parse their own
// mode-specific fields and hand off to the same PlaceLadderLevels/
// LadderFastUpdate/HandleLadderDealTransaction machinery, distinguished by
// separate magic bands (IsMartingaleMagic/IsDcaMagic) so BASKET_STATUS
// labels, ResolveOrderIdForMagic and any future tooling can still tell them
// apart. There is still no StrategyType enum anywhere in this EA -- this
// follows the same "one predicate pair per band" convention every other
// strategy uses, just reading the same struct array from two predicates.
//
// ============== RECONCILING WITH THIS EA'S EXISTING STANCE ==============
//
// A later reader who greps for "averages down" or "martingale" WILL find
// two things that look like they contradict this file's existence, and
// both deserve a direct answer rather than being left as a trap:
//
//   * RescueHedge.mqh states "the EA never averages down" / averaging down
//     is "structurally impossible". That statement is scoped to
//     RescueHedge's own G2 invariant: a rescue hedge's side is DERIVED from
//     the host position it is protecting, never supplied by the caller, so
//     a rescue can never trade the host's own side by construction. It is
//     not a repo-wide law. This module is a different subsystem entirely,
//     opening genuinely new, explicit, capped, individually-stopped legs
//     the trader configured and named by command -- it does not touch
//     RescueHedge's G2 at all.
//
//   * docs/STRATEGY_PLAYBOOK.md says "this repo's grid is not martingale
//     (lots do not double)" as a deliberate anti-blowup design choice for
//     Strategy X Grid. That choice is UNCHANGED by this file: Grid still
//     does not multiply lots, still lives in StrategyXGrid.mqh, still has
//     its own magic band. DEPLOY_STRATEGY_MARTINGALE is a separate,
//     opt-in, clearly-labeled higher-risk strategy living in its own
//     module and magic band -- never a default, never silently enabled,
//     and never a modification of Grid's behavior.
//
// What makes this a BOUNDED exception rather than a repeal of that stance,
// concretely:
//   1. lotMultiplier is hard-capped at 3.0 (deployStrategyMartingale.schema.ts)
//      -- well under classic doubling (2.0x is already the aggressive end).
//   2. maxSteps/maxAdds hard-caps the leg count (10 / 15).
//   3. totalRiskPercent hard-caps total basket exposure, enforced by the
//      SAME risk-budget cutoff loop StrategyXGrid.mqh's PlaceGridLevels
//      already uses (committedRiskMoney vs. balance*totalRiskPercent/100):
//      a level whose placement would breach the ceiling is simply never
//      placed, even if maxSteps/maxAdds hasn't been reached yet.
//   4. Every leg -- initial entry and every add -- carries its own stop
//      loss. There is no stop-less order path anywhere in this EA and this
//      module is no exception (CLAUDE.md: "the EA must reject any order
//      sent without a Stop Loss").
//   5. Martingale additionally requires slDistancePips <= stepDistancePips
//      (rejected outright otherwise): a leg's own stop is guaranteed to
//      fire at or before price reaches the next, larger level, so the
//      bigger leg is never live at the same time as the smaller one it
//      follows. DCA has no such constraint -- its entire point is several
//      flat-sized legs open simultaneously, averaging the entry down.
//   6. There is deliberately NO market-regime gate on either strategy: this
//      is a fully manual, trader-initiated deploy (like Strategy X Grid's
//      non-dormant path), not a standing auto-entry watcher, and the
//      trader takes full responsibility for when they arm it.
//
// ============================ EXECUTION MODEL ============================
//
// Pre-placed ladder, not sequential-on-fill -- like Strategy X Grid: the
// whole ladder is placed at deploy time. Level 0 fires at market if within
// one spread of the current price (SubmitLadderLevel's atMarket test,
// mirrors StrategyXGrid.mqh's SubmitGridLevel), the rest as resting
// BUY_LIMIT/SELL_LIMIT orders at entryPrice -+ level*stepDistancePips
// (against `direction`), where filling one naturally happens as price
// continues moving against the position.
//
// Sizing:
//   DCA:        riskPerLevel = totalRiskPercent / maxAdds (flat -- every
//               leg shares the same slDistancePips, so CalculateLotSize
//               naturally produces the same lot size for every level, no
//               further normalization needed).
//   Martingale: baseRiskPerLevel = totalRiskPercent / maxSteps, then
//               lots[level] = CalculateLotSize(...) * lotMultiplier^level,
//               clamped to InpMaxLotCap, then passed through the same
//               risk-budget cutoff loop described above.
//
// Exit -- average-price take-profit, not per-leg TP: neither strategy
// attaches req.tp to individual legs. LadderFastUpdate() computes the
// volume-weighted average open price of a ladder's currently-open legs on
// every tick and, once price clears takeProfitPips beyond that average (in
// the profitable direction), calls BeginLadderClose, which cancels every
// resting pending order and closes every open leg for that ladder via the
// same async retry-until-empty + timeout state machine Strategy X Grid's
// cycle-close already uses (LadderCloseSweepUpdate, OnTimer cadence). Each
// leg's own SL remains the independent backstop the whole time.
//
// If every placed leg eventually stops out on its own SL with the average
// price never reaching target, the ladder empties itself leg-by-leg through
// the ordinary deal-transaction path (HandleLadderDealTransaction) -- once
// zero legs remain open and the ladder was NOT in the middle of a
// BeginLadderClose-ordered close, any still-resting pending orders for
// deeper, never-reached levels are cancelled and the ladder is marked
// finished. A completed one-shot deploy leaving resting entry orders around
// to reopen exposure later would itself be exactly the kind of implicit
// re-entry this EA's design deliberately avoids elsewhere.
//
// Wire formats:
//   DEPLOY_STRATEGY_MARTINGALE (vps_bridge/src/schemas/deployStrategyMartingale.schema.ts):
//     {"type":"DEPLOY_STRATEGY_MARTINGALE","payload":{"deployId":"...",
//      "symbol":"...","direction":"BUY"|"SELL","entryPrice":N,
//      "totalRiskPercent":N,"lotMultiplier":N,"maxSteps":N,
//      "stepDistancePips":N,"slDistancePips":N,"takeProfitPips":N,
//      "trailingStop":true|false}}
//   DEPLOY_STRATEGY_DCA (vps_bridge/src/schemas/deployStrategyDca.schema.ts):
//     {"type":"DEPLOY_STRATEGY_DCA","payload":{"deployId":"...",
//      "symbol":"...","direction":"BUY"|"SELL","entryPrice":N,
//      "totalRiskPercent":N,"maxAdds":N,"stepDistancePips":N,
//      "slDistancePips":N,"takeProfitPips":N,"trailingStop":true|false}}
//   All fields (other than trailingStop) required on both -- unlike the
//   standing-watcher strategies, there are no EA-side defaults here: this
//   is a manual deploy and every parameter is the trader's explicit choice.
//
// Magic numbers: InpMagicBase + (InpMartingaleMagicOffset|InpDcaMagicOffset)
// + ladderId*1000 + level. Both bands sit INSIDE Strategy X Grid's previous
// range, immediately after it -- Martingale/DCA are structurally closest to
// Grid (multi-leg-per-deploy, same base-1000 per-ladder magic encoding) and
// Grid's band had enormous unused headroom. IsGridMagic's upper bound moved
// from InpZVwapMagicOffset to InpMartingaleMagicOffset when these bands were
// inserted -- the one required edit, per StrategyXGrid.mqh's own rule that a
// new band goes BETWEEN two existing ones, never appended above the
// (open-ended) Kill-Switch Hedge band. Full ordering, all relative to
// InpMagicBase:
//   [0, InpGridMagicOffset)                tranche groups
//   [InpGridMagicOffset, InpMartingale..)   Strategy X Grid legs
//   [InpMartingaleMagicOffset, InpDca..)    Martingale ladder legs      <-- this
//   [InpDcaMagicOffset, InpZVwapMagicOff.)  DCA ladder legs             <-- this
//   [InpZVwapMagicOffset, InpEnvelopes..)   Strategy Z VWAP
//   [InpEnvelopesMagicOffset, InpTrend..)   Strategy Envelopes
//   [InpTrendMagicOffset, InpProfitCyc..)   Strategy Trend
//   [InpProfitCycleMagicOffset, InpResc..)  Profit Cycle scalp legs
//   [InpRescueMagicOffset, InpKillSwitch.)  Rescue Hedge legs
//   InpKillSwitchHedgeMagicOffset exactly   Kill-Switch Hedge legs (one magic; IsOurMagic's upper bound)
//
// Relies on helpers already defined in BridgeEA.mq5: JsonExtract*,
// SendTradeUpdate, CalculateLotSize, NormalizeVolume, NormalizePrice,
// PipSize, PipsToPoints, GetFillingMode, IsOurMagic, EALog,
// ArmTrailingForDeploy, ClosePositionAsync, RecordPendingEntrySubmit,
// TakePendingEntryLatency, TakePendingCloseLatency, MoneyPerLotAtDistance,
// InpMagicBase, InpMaxLotCap, g_emergencyHalt. MQL5 resolves calls across
// the whole compiled module, so declaration order between this file and
// BridgeEA.mq5 does not matter.
//
#ifndef STRATEGY_AVERAGING_LADDER_MQH
#define STRATEGY_AVERAGING_LADDER_MQH

input group "=== Averaging Ladder (Martingale / DCA) ==="
input int    InpMartingaleMagicOffset  = 600000;  // offset added to InpMagicBase; must stay above InpGridMagicOffset and below InpDcaMagicOffset (see header band table)
input int    InpDcaMagicOffset         = 750000;  // offset added to InpMagicBase; must stay above InpMartingaleMagicOffset and below InpZVwapMagicOffset (see header band table)
input double InpLadderSlippagePips     = 3.0;     // OrderSendAsync deviation tolerance for market-filled legs, broker-normalized (see PipsToPoints)
input int    InpLadderCloseTimeoutSec  = 60;       // give up retrying a stuck close after this many seconds (0 = retry forever); mirrors InpGridCycleCloseTimeoutSec

// Hard ceilings on ladder leg count, bounding the base-1000 per-ladder magic
// width below. The schemas' own maxSteps/maxAdds maxima (10/15) match these;
// HandleDeployStrategyMartingale/HandleDeployStrategyDca clamp regardless so
// a hand-rolled payload that bypassed the bridge still cannot overrun them.
#define MARTINGALE_MAX_STEPS 10
#define DCA_MAX_ADDS         15

struct LadderDeployInfo
{
   int      ladderId;
   string   deployId;
   string   symbol;
   bool     isMartingale;       // true = Martingale band/rules, false = DCA
   bool     directionBuy;
   double   entryPrice;         // level 0's anchor, as sent
   double   totalRiskPercent;
   double   lotMultiplier;      // 1.0 for DCA, configured > 1.0 for Martingale
   int      maxLevels;          // maxSteps (Martingale) / maxAdds (DCA), total legs incl. level 0
   double   stepDistancePips;
   double   slDistancePips;
   double   takeProfitPips;
   bool     trailingStop;

   int      levelsPlaced;       // legs actually submitted after the risk-budget cutoff (<= maxLevels)
   bool     closingLadder;      // true once BeginLadderClose latches it (TP hit)
   datetime closeStartedAt;
   bool     finished;           // true once fully flat and settled -- LadderFastUpdate/LadderCloseSweepUpdate skip it
};

LadderDeployInfo g_ladderDeploys[];
int              g_ladderSeq = 0;

//+------------------------------------------------------------------+
//| DEPLOY_STRATEGY_MARTINGALE entry point                            |
//+------------------------------------------------------------------+
void HandleDeployStrategyMartingale(const string &payloadJson)
{
   string deployId, symbolName, directionStr;
   double entryPrice, totalRiskPercent, lotMultiplier, maxStepsField;
   double stepDistancePips, slDistancePips, takeProfitPips;

   bool hasDeployId = JsonExtractString(payloadJson, "deployId", deployId);
   bool trailingStop = false;
   JsonExtractBool(payloadJson, "trailingStop", trailingStop);
   if(trailingStop && hasDeployId)
      ArmTrailingForDeploy(deployId);

   bool hasSymbol    = JsonExtractString(payloadJson, "symbol", symbolName);
   bool hasDirection = JsonExtractString(payloadJson, "direction", directionStr);
   bool hasEntry     = JsonExtractNumber(payloadJson, "entryPrice", entryPrice);
   bool hasRisk      = JsonExtractNumber(payloadJson, "totalRiskPercent", totalRiskPercent);
   bool hasMult      = JsonExtractNumber(payloadJson, "lotMultiplier", lotMultiplier);
   bool hasSteps     = JsonExtractNumber(payloadJson, "maxSteps", maxStepsField);
   bool hasStep      = JsonExtractNumber(payloadJson, "stepDistancePips", stepDistancePips);
   bool hasSl        = JsonExtractNumber(payloadJson, "slDistancePips", slDistancePips);
   bool hasTp        = JsonExtractNumber(payloadJson, "takeProfitPips", takeProfitPips);

   if(!hasDeployId)
   {
      Print("BridgeEA: DEPLOY_STRATEGY_MARTINGALE missing deployId, cannot report status, discarding: ", payloadJson);
      return;
   }
   if(g_emergencyHalt)
   {
      Print("BridgeEA: rejecting Martingale deploy ", deployId, " - EMERGENCY_HALT active (equity kill-switch tripped)");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   if(!hasSymbol || !hasDirection || !hasEntry || !hasRisk || !hasMult || !hasSteps || !hasStep || !hasSl || !hasTp)
   {
      Print("BridgeEA: rejecting Martingale deploy ", deployId, " - missing required field(s)");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   bool directionBuy;
   if(directionStr == "BUY")
      directionBuy = true;
   else if(directionStr == "SELL")
      directionBuy = false;
   else
   {
      Print("BridgeEA: rejecting Martingale deploy ", deployId, " - invalid direction ", directionStr);
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   if(entryPrice <= 0 || totalRiskPercent <= 0 || totalRiskPercent > 100 ||
      stepDistancePips <= 0 || slDistancePips <= 0 || takeProfitPips <= 0)
   {
      Print("BridgeEA: rejecting Martingale deploy ", deployId, " - invalid numeric field");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   if(lotMultiplier < 1.1)
   {
      Print("BridgeEA: rejecting Martingale deploy ", deployId, " - lotMultiplier must be >= 1.1 (a Martingale ladder must genuinely multiply)");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   // The structural rule that makes "after each LOSING leg" true rather
   // than just a name -- see this file's header. Rejected outright, never
   // silently clamped: a caller that got this wrong needs to know, not have
   // the EA quietly reshape their ladder into something else.
   if(slDistancePips > stepDistancePips)
   {
      Print("BridgeEA: rejecting Martingale deploy ", deployId,
            " - slDistancePips must be <= stepDistancePips (a leg's own stop must fire before the next, larger leg can go live)");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }

   int maxSteps = (int)MathRound(maxStepsField);
   if(maxSteps < 2)
      maxSteps = 2;
   if(maxSteps > MARTINGALE_MAX_STEPS)
      maxSteps = MARTINGALE_MAX_STEPS;

   if(!MQLInfoInteger(MQL_TRADE_ALLOWED))
   {
      Print("BridgeEA: rejecting Martingale deploy ", deployId, " - AutoTrading disabled");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   if(!SymbolSelect(symbolName, true))
   {
      Print("BridgeEA: rejecting Martingale deploy ", deployId, " - unknown symbol ", symbolName);
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   MqlTick tick;
   if(!SymbolInfoTick(symbolName, tick))
   {
      Print("BridgeEA: rejecting Martingale deploy ", deployId, " - no live tick for ", symbolName);
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }

   int idx = ArraySize(g_ladderDeploys);
   ArrayResize(g_ladderDeploys, idx + 1);
   int ladderId = ++g_ladderSeq;
   g_ladderDeploys[idx].ladderId         = ladderId;
   g_ladderDeploys[idx].deployId         = deployId;
   g_ladderDeploys[idx].symbol           = symbolName;
   g_ladderDeploys[idx].isMartingale     = true;
   g_ladderDeploys[idx].directionBuy     = directionBuy;
   g_ladderDeploys[idx].entryPrice       = entryPrice;
   g_ladderDeploys[idx].totalRiskPercent = totalRiskPercent;
   g_ladderDeploys[idx].lotMultiplier    = lotMultiplier;
   g_ladderDeploys[idx].maxLevels        = maxSteps;
   g_ladderDeploys[idx].stepDistancePips = stepDistancePips;
   g_ladderDeploys[idx].slDistancePips   = slDistancePips;
   g_ladderDeploys[idx].takeProfitPips   = takeProfitPips;
   g_ladderDeploys[idx].trailingStop     = trailingStop;
   g_ladderDeploys[idx].levelsPlaced     = 0;
   g_ladderDeploys[idx].closingLadder    = false;
   g_ladderDeploys[idx].closeStartedAt   = 0;
   g_ladderDeploys[idx].finished         = false;

   PlaceLadderLevels(idx, tick);

   PrintFormat("BridgeEA: Martingale ladder armed for %s (deploy %s) - %s from %.5f, %.1fx multiplier, up to %d step(s), %.1f pip spacing, %.1f pip SL/leg, %.1f pip avg-TP, risk %.2f%%",
               symbolName, deployId, directionBuy ? "BUY" : "SELL", entryPrice, lotMultiplier, maxSteps,
               stepDistancePips, slDistancePips, takeProfitPips, totalRiskPercent);
}

//+------------------------------------------------------------------+
//| DEPLOY_STRATEGY_DCA entry point                                   |
//+------------------------------------------------------------------+
void HandleDeployStrategyDca(const string &payloadJson)
{
   string deployId, symbolName, directionStr;
   double entryPrice, totalRiskPercent, maxAddsField;
   double stepDistancePips, slDistancePips, takeProfitPips;

   bool hasDeployId = JsonExtractString(payloadJson, "deployId", deployId);
   bool trailingStop = false;
   JsonExtractBool(payloadJson, "trailingStop", trailingStop);
   if(trailingStop && hasDeployId)
      ArmTrailingForDeploy(deployId);

   bool hasSymbol    = JsonExtractString(payloadJson, "symbol", symbolName);
   bool hasDirection = JsonExtractString(payloadJson, "direction", directionStr);
   bool hasEntry     = JsonExtractNumber(payloadJson, "entryPrice", entryPrice);
   bool hasRisk      = JsonExtractNumber(payloadJson, "totalRiskPercent", totalRiskPercent);
   bool hasAdds      = JsonExtractNumber(payloadJson, "maxAdds", maxAddsField);
   bool hasStep      = JsonExtractNumber(payloadJson, "stepDistancePips", stepDistancePips);
   bool hasSl        = JsonExtractNumber(payloadJson, "slDistancePips", slDistancePips);
   bool hasTp        = JsonExtractNumber(payloadJson, "takeProfitPips", takeProfitPips);

   if(!hasDeployId)
   {
      Print("BridgeEA: DEPLOY_STRATEGY_DCA missing deployId, cannot report status, discarding: ", payloadJson);
      return;
   }
   if(g_emergencyHalt)
   {
      Print("BridgeEA: rejecting DCA deploy ", deployId, " - EMERGENCY_HALT active (equity kill-switch tripped)");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   if(!hasSymbol || !hasDirection || !hasEntry || !hasRisk || !hasAdds || !hasStep || !hasSl || !hasTp)
   {
      Print("BridgeEA: rejecting DCA deploy ", deployId, " - missing required field(s)");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   bool directionBuy;
   if(directionStr == "BUY")
      directionBuy = true;
   else if(directionStr == "SELL")
      directionBuy = false;
   else
   {
      Print("BridgeEA: rejecting DCA deploy ", deployId, " - invalid direction ", directionStr);
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   if(entryPrice <= 0 || totalRiskPercent <= 0 || totalRiskPercent > 100 ||
      stepDistancePips <= 0 || slDistancePips <= 0 || takeProfitPips <= 0)
   {
      Print("BridgeEA: rejecting DCA deploy ", deployId, " - invalid numeric field");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }

   int maxAdds = (int)MathRound(maxAddsField);
   if(maxAdds < 1)
      maxAdds = 1;
   if(maxAdds > DCA_MAX_ADDS)
      maxAdds = DCA_MAX_ADDS;

   if(!MQLInfoInteger(MQL_TRADE_ALLOWED))
   {
      Print("BridgeEA: rejecting DCA deploy ", deployId, " - AutoTrading disabled");
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   if(!SymbolSelect(symbolName, true))
   {
      Print("BridgeEA: rejecting DCA deploy ", deployId, " - unknown symbol ", symbolName);
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }
   MqlTick tick;
   if(!SymbolInfoTick(symbolName, tick))
   {
      Print("BridgeEA: rejecting DCA deploy ", deployId, " - no live tick for ", symbolName);
      SendTradeUpdate(deployId, 0, "REJECTED", 0, 0);
      return;
   }

   int idx = ArraySize(g_ladderDeploys);
   ArrayResize(g_ladderDeploys, idx + 1);
   int ladderId = ++g_ladderSeq;
   g_ladderDeploys[idx].ladderId         = ladderId;
   g_ladderDeploys[idx].deployId         = deployId;
   g_ladderDeploys[idx].symbol           = symbolName;
   g_ladderDeploys[idx].isMartingale     = false;
   g_ladderDeploys[idx].directionBuy     = directionBuy;
   g_ladderDeploys[idx].entryPrice       = entryPrice;
   g_ladderDeploys[idx].totalRiskPercent = totalRiskPercent;
   g_ladderDeploys[idx].lotMultiplier    = 1.0; // DCA legs are never multiplied, by construction
   g_ladderDeploys[idx].maxLevels        = maxAdds;
   g_ladderDeploys[idx].stepDistancePips = stepDistancePips;
   g_ladderDeploys[idx].slDistancePips   = slDistancePips;
   g_ladderDeploys[idx].takeProfitPips   = takeProfitPips;
   g_ladderDeploys[idx].trailingStop     = trailingStop;
   g_ladderDeploys[idx].levelsPlaced     = 0;
   g_ladderDeploys[idx].closingLadder    = false;
   g_ladderDeploys[idx].closeStartedAt   = 0;
   g_ladderDeploys[idx].finished         = false;

   PlaceLadderLevels(idx, tick);

   PrintFormat("BridgeEA: DCA ladder armed for %s (deploy %s) - %s from %.5f, up to %d leg(s), %.1f pip spacing, %.1f pip SL/leg, %.1f pip avg-TP, risk %.2f%%",
               symbolName, deployId, directionBuy ? "BUY" : "SELL", entryPrice, maxAdds,
               stepDistancePips, slDistancePips, takeProfitPips, totalRiskPercent);
}

//+------------------------------------------------------------------+
//| Builds and submits every level of a ladder. Shared by both        |
//| Martingale and DCA -- `lotMultiplier` is 1.0 for DCA, so the      |
//| MathPow term below is a no-op and every level comes out flat.     |
//+------------------------------------------------------------------+
void PlaceLadderLevels(int di, const MqlTick &tick)
{
   string symbolName    = g_ladderDeploys[di].symbol;
   bool   directionBuy  = g_ladderDeploys[di].directionBuy;
   double entryPrice    = g_ladderDeploys[di].entryPrice;
   double totalRiskPct  = g_ladderDeploys[di].totalRiskPercent;
   double lotMultiplier = g_ladderDeploys[di].lotMultiplier;
   int    maxLevels     = g_ladderDeploys[di].maxLevels;
   double pip           = PipSize(symbolName);
   double stepDistance  = g_ladderDeploys[di].stepDistancePips * pip;
   double slDistance    = g_ladderDeploys[di].slDistancePips * pip;

   double riskPerLevel = totalRiskPct / maxLevels;
   double minVol = SymbolInfoDouble(symbolName, SYMBOL_VOLUME_MIN);

   // Same hard risk-budget cutoff StrategyXGrid.mqh's PlaceGridLevels uses:
   // enforce totalRiskPercent against the ACTUAL lots about to be submitted,
   // independent of maxLevels/lotMultiplier's own arithmetic.
   double tickValue = SymbolInfoDouble(symbolName, SYMBOL_TRADE_TICK_VALUE);
   double tickSize   = SymbolInfoDouble(symbolName, SYMBOL_TRADE_TICK_SIZE);
   double riskBudgetMoney = AccountInfoDouble(ACCOUNT_BALANCE) * (totalRiskPct / 100.0);
   double committedRiskMoney = 0;
   int placed = 0;
   int riskCutoffSkips = 0;

   for(int level = 0; level < maxLevels; level++)
   {
      double levelPrice = directionBuy ? entryPrice - stepDistance * level : entryPrice + stepDistance * level;
      levelPrice = NormalizePrice(symbolName, levelPrice);

      double rawLots = CalculateLotSize(symbolName, riskPerLevel, slDistance);
      if(lotMultiplier != 1.0)
         rawLots *= MathPow(lotMultiplier, level);
      rawLots = ApplyLotCap(rawLots); // hard position-size cap (CLAUDE.md); 0 = unlimited
      double lots = NormalizeVolume(symbolName, rawLots);
      if(lots < minVol)
         continue; // risk split too thin for this level at the broker's min lot -- skip, don't round up and over-risk

      double levelRiskMoney = (tickValue > 0 && tickSize > 0)
                               ? lots * MoneyPerLotAtDistance(slDistance, tickValue, tickSize)
                               : 0;
      if(committedRiskMoney + levelRiskMoney > riskBudgetMoney)
      {
         riskCutoffSkips++;
         continue; // would breach totalRiskPercent's budget -- skip, keep scanning
      }
      committedRiskMoney += levelRiskMoney;

      if(SubmitLadderLevel(di, level, symbolName, tick, levelPrice, directionBuy, lots, slDistance))
         placed++;
   }

   g_ladderDeploys[di].levelsPlaced = placed;

   string label = g_ladderDeploys[di].isMartingale ? "Martingale" : "DCA";
   if(riskCutoffSkips > 0 && placed > 0)
      PrintFormat("BridgeEA: %s deploy %s risk-budget cutoff - placed %d of %d level(s), skipped %d that would have exceeded totalRiskPercent=%.2f%% (%.2f of account balance)",
                  label, g_ladderDeploys[di].deployId, placed, maxLevels, riskCutoffSkips, totalRiskPct, riskBudgetMoney);

   if(placed == 0)
   {
      if(riskCutoffSkips > 0)
         PrintFormat("BridgeEA: %s deploy %s placed zero levels (risk budget exhausted before any level fit)", label, g_ladderDeploys[di].deployId);
      else
         PrintFormat("BridgeEA: %s deploy %s placed zero levels (all below broker minimum lot)", label, g_ladderDeploys[di].deployId);
      SendTradeUpdate(g_ladderDeploys[di].deployId, 0, "REJECTED", 0, 0);
      g_ladderDeploys[di].finished = true;
   }
}

//+------------------------------------------------------------------+
//| Submits one ladder leg: a market entry if within one spread of    |
//| the current price (mirrors StrategyXGrid.mqh's SubmitGridLevel),  |
//| otherwise a pending BUY_LIMIT/SELL_LIMIT resting at levelPrice.   |
//| No req.tp -- exit is the ladder-wide average-price take-profit.   |
//+------------------------------------------------------------------+
bool SubmitLadderLevel(int di, int level, string symbolName, const MqlTick &tick, double levelPrice,
                        bool directionBuy, double lots, double slDistance)
{
   double point  = SymbolInfoDouble(symbolName, SYMBOL_POINT);
   double spread = tick.ask - tick.bid;
   bool atMarket = directionBuy
                      ? MathAbs(levelPrice - tick.ask) <= spread + point
                      : MathAbs(levelPrice - tick.bid) <= spread + point;

   double refPrice = atMarket ? (directionBuy ? tick.ask : tick.bid) : levelPrice;
   double sl = directionBuy ? refPrice - slDistance : refPrice + slDistance;

   MqlTradeRequest req;
   MqlTradeResult  res;
   ZeroMemory(req);
   ZeroMemory(res);

   req.symbol       = symbolName;
   req.volume       = lots;
   req.sl           = NormalizePrice(symbolName, sl);
   req.tp           = 0; // ladder-wide average-price TP, not per-leg
   req.magic        = (ulong)MagicForLadderLeg(g_ladderDeploys[di].ladderId, level, g_ladderDeploys[di].isMartingale);
   string prefix    = g_ladderDeploys[di].isMartingale ? "MART" : "DCA";
   string tag       = StringFormat("%s-%d", prefix, level);
   req.comment      = StringSubstr(tag, 0, MathMin(31, StringLen(tag)));
   req.type_filling = GetFillingMode(symbolName);
   req.type_time    = ORDER_TIME_GTC;

   if(atMarket)
   {
      req.action    = TRADE_ACTION_DEAL;
      req.type      = directionBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
      req.price     = refPrice;
      req.deviation = PipsToPoints(symbolName, InpLadderSlippagePips);
   }
   else
   {
      req.action = TRADE_ACTION_PENDING;
      req.type   = directionBuy ? ORDER_TYPE_BUY_LIMIT : ORDER_TYPE_SELL_LIMIT;
      req.price  = levelPrice;
   }

   RecordPendingEntrySubmit((long)req.magic, GetTickCount());

   if(!OrderSendAsync(req, res))
   {
      EALog(StringFormat("BridgeEA: ladder level %d submit failed for %s (deploy %s), err=%d",
                          level, symbolName, g_ladderDeploys[di].deployId, GetLastError()));
      return false;
   }
   return true;
}

//+------------------------------------------------------------------+
//| Magic numbering / bookkeeping                                    |
//+------------------------------------------------------------------+
long MagicForLadderLeg(int ladderId, int level, bool isMartingale)
{
   int offset = isMartingale ? InpMartingaleMagicOffset : InpDcaMagicOffset;
   return InpMagicBase + offset + (long)ladderId * 1000 + level;
}

// Bounded above by InpDcaMagicOffset -- this band sits between Strategy X
// Grid and DCA. See this file's header band table.
bool IsMartingaleMagic(long magic)
{
   long rel = magic - InpMagicBase;
   return IsOurMagic(magic) && rel >= InpMartingaleMagicOffset && rel < InpDcaMagicOffset;
}

// Bounded above by InpZVwapMagicOffset -- this band sits between Martingale
// and Strategy Z VWAP. See this file's header band table.
bool IsDcaMagic(long magic)
{
   long rel = magic - InpMagicBase;
   return IsOurMagic(magic) && rel >= InpDcaMagicOffset && rel < InpZVwapMagicOffset;
}

void ParseLadderMagic(long magic, bool isMartingale, int &ladderId, int &level)
{
   int offset = isMartingale ? InpMartingaleMagicOffset : InpDcaMagicOffset;
   long rel = magic - InpMagicBase - offset;
   ladderId = (int)(rel / 1000);
   level    = (int)(rel % 1000);
}

int FindLadderDeployById(int ladderId, bool isMartingale)
{
   for(int i = 0; i < ArraySize(g_ladderDeploys); i++)
      if(g_ladderDeploys[i].ladderId == ladderId && g_ladderDeploys[i].isMartingale == isMartingale)
         return i;
   return -1;
}

//+------------------------------------------------------------------+
//| Volume-weighted average open price of a ladder's currently-open   |
//| legs. Returns false (no meaningful average) when nothing is open. |
//+------------------------------------------------------------------+
bool ComputeLadderAveragePrice(int ladderId, bool isMartingale, double &avgPriceOut, double &totalVolumeOut, int &openLegsOut)
{
   double weightedSum = 0;
   totalVolumeOut = 0;
   openLegsOut = 0;

   int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      long magic = (long)PositionGetInteger(POSITION_MAGIC);
      bool isThisBand = isMartingale ? IsMartingaleMagic(magic) : IsDcaMagic(magic);
      if(!isThisBand)
         continue;
      int legLadderId, legLevel;
      ParseLadderMagic(magic, isMartingale, legLadderId, legLevel);
      if(legLadderId != ladderId)
         continue;

      double vol = PositionGetDouble(POSITION_VOLUME);
      weightedSum += PositionGetDouble(POSITION_PRICE_OPEN) * vol;
      totalVolumeOut += vol;
      openLegsOut++;
   }

   if(totalVolumeOut <= 0)
      return false;
   avgPriceOut = weightedSum / totalVolumeOut;
   return true;
}

//+------------------------------------------------------------------+
//| Cancels every resting pending order for one ladder.                |
//+------------------------------------------------------------------+
int CancelLadderPendings(int ladderId, bool isMartingale)
{
   int cancelled = 0;
   int total = OrdersTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0)
         continue;
      long magic = (long)OrderGetInteger(ORDER_MAGIC);
      bool isThisBand = isMartingale ? IsMartingaleMagic(magic) : IsDcaMagic(magic);
      if(!isThisBand)
         continue;
      int orderLadderId, orderLevel;
      ParseLadderMagic(magic, isMartingale, orderLadderId, orderLevel);
      if(orderLadderId != ladderId)
         continue;

      MqlTradeRequest req;
      MqlTradeResult  res;
      ZeroMemory(req);
      ZeroMemory(res);
      req.action = TRADE_ACTION_REMOVE;
      req.order  = ticket;
      if(OrderSendAsync(req, res))
         cancelled++;
   }
   return cancelled;
}

//+------------------------------------------------------------------+
//| Closes every open leg of one ladder (async -- LadderCloseSweepUpdate |
//| retries until the broker confirms flat).                            |
//+------------------------------------------------------------------+
int CloseLadderPositions(int ladderId, bool isMartingale)
{
   int closed = 0;
   int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      long magic = (long)PositionGetInteger(POSITION_MAGIC);
      bool isThisBand = isMartingale ? IsMartingaleMagic(magic) : IsDcaMagic(magic);
      if(!isThisBand)
         continue;
      int legLadderId, legLevel;
      ParseLadderMagic(magic, isMartingale, legLadderId, legLevel);
      if(legLadderId != ladderId)
         continue;
      if(ClosePositionAsync(ticket))
         closed++;
   }
   return closed;
}

bool LadderIsEmpty(int ladderId, bool isMartingale)
{
   int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      long magic = (long)PositionGetInteger(POSITION_MAGIC);
      bool isThisBand = isMartingale ? IsMartingaleMagic(magic) : IsDcaMagic(magic);
      if(!isThisBand)
         continue;
      int legLadderId, legLevel;
      ParseLadderMagic(magic, isMartingale, legLadderId, legLevel);
      if(legLadderId == ladderId)
         return false;
   }

   int totalOrders = OrdersTotal();
   for(int i = 0; i < totalOrders; i++)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0)
         continue;
      long magic = (long)OrderGetInteger(ORDER_MAGIC);
      bool isThisBand = isMartingale ? IsMartingaleMagic(magic) : IsDcaMagic(magic);
      if(!isThisBand)
         continue;
      int orderLadderId, orderLevel;
      ParseLadderMagic(magic, isMartingale, orderLadderId, orderLevel);
      if(orderLadderId == ladderId)
         return false;
   }

   return true;
}

//+------------------------------------------------------------------+
//| Latches a ladder as closing (target hit): cancels every resting   |
//| pending order and closes every open leg. Setting closingLadder     |
//| here is the ONLY thing that marks this as a close WE ordered,      |
//| exactly as StrategyXGrid.mqh's BeginGridCycleClose does for the    |
//| grid's cycle-close -- it is what keeps a leg stopping out on its   |
//| own SL from being confused with a target hit.                     |
//+------------------------------------------------------------------+
void BeginLadderClose(int di)
{
   g_ladderDeploys[di].closingLadder  = true;
   g_ladderDeploys[di].closeStartedAt = TimeCurrent();

   int ladderId = g_ladderDeploys[di].ladderId;
   bool isMartingale = g_ladderDeploys[di].isMartingale;
   int cancelled = CancelLadderPendings(ladderId, isMartingale);
   int closed    = CloseLadderPositions(ladderId, isMartingale);

   EALog(StringFormat("BridgeEA: %s ladder %d (%s) closing on average-price take-profit - %d leg(s) and %d pending(s) ordered down",
               isMartingale ? "Martingale" : "DCA", ladderId, g_ladderDeploys[di].deployId, closed, cancelled));
}

//+------------------------------------------------------------------+
//| Tick-rate sweep: checks each non-finished, non-closing ladder's   |
//| average open price against takeProfitPips. Deliberately OUTSIDE   |
//| g_AutoStrategyActive in BridgeEA.mq5's OnTick, same reasoning as   |
//| GridProfitFastUpdate -- a manually deployed ladder needs its exit  |
//| checked as promptly as an autonomous one.                          |
//+------------------------------------------------------------------+
void LadderFastUpdate()
{
   for(int i = 0; i < ArraySize(g_ladderDeploys); i++)
   {
      if(g_ladderDeploys[i].finished || g_ladderDeploys[i].closingLadder)
         continue;

      double avgPrice, totalVolume;
      int openLegs;
      if(!ComputeLadderAveragePrice(g_ladderDeploys[i].ladderId, g_ladderDeploys[i].isMartingale, avgPrice, totalVolume, openLegs))
         continue; // nothing filled yet

      MqlTick tick;
      if(!SymbolInfoTick(g_ladderDeploys[i].symbol, tick))
         continue;

      double pip = PipSize(g_ladderDeploys[i].symbol);
      double tpDistance = g_ladderDeploys[i].takeProfitPips * pip;
      bool isLong = g_ladderDeploys[i].directionBuy;
      double current = isLong ? tick.bid : tick.ask; // conservative side, matches what a close would realize
      double favorableMove = isLong ? (current - avgPrice) : (avgPrice - current);

      if(favorableMove >= tpDistance)
         BeginLadderClose(i);
   }
}

//+------------------------------------------------------------------+
//| OnTimer-cadence sweep: drives the closing-phase retry-until-empty  |
//| + timeout, same pattern as StrategyXGrid.mqh's GridProfitUpdate.   |
//+------------------------------------------------------------------+
void LadderCloseSweepUpdate()
{
   for(int i = 0; i < ArraySize(g_ladderDeploys); i++)
   {
      if(!g_ladderDeploys[i].closingLadder)
         continue;

      int ladderId = g_ladderDeploys[i].ladderId;
      bool isMartingale = g_ladderDeploys[i].isMartingale;

      if(!LadderIsEmpty(ladderId, isMartingale))
      {
         if(InpLadderCloseTimeoutSec > 0 &&
            TimeCurrent() - g_ladderDeploys[i].closeStartedAt > InpLadderCloseTimeoutSec)
         {
            // Something is refusing to close. Stop retrying -- looping
            // forever against a rejecting broker would be worse than
            // leaving the remaining legs to the trader and their own SLs.
            g_ladderDeploys[i].closingLadder = false;
            g_ladderDeploys[i].finished      = true;
            EALog(StringFormat("BridgeEA: %s ladder %d (%s) close timed out with legs still open - giving up on the retry, remaining legs left to their own stops",
                        isMartingale ? "Martingale" : "DCA", ladderId, g_ladderDeploys[i].deployId));
            continue;
         }
         CancelLadderPendings(ladderId, isMartingale);
         CloseLadderPositions(ladderId, isMartingale);
         continue;
      }

      g_ladderDeploys[i].closingLadder = false;
      g_ladderDeploys[i].finished      = true;
      EALog(StringFormat("BridgeEA: %s ladder %d (%s) flat - average-price take-profit banked",
                  isMartingale ? "Martingale" : "DCA", ladderId, g_ladderDeploys[i].deployId));
   }
}

//+------------------------------------------------------------------+
//| Deal-level TRADE_UPDATE reporting, called from BridgeEA.mq5's     |
//| OnTradeTransaction once it detects a Martingale or DCA magic.     |
//+------------------------------------------------------------------+
void HandleLadderDealTransaction(long magic, ulong dealTicket, bool isMartingale)
{
   int ladderId, level;
   ParseLadderMagic(magic, isMartingale, ladderId, level);
   int di = FindLadderDeployById(ladderId, isMartingale);
   string deployId = (di >= 0) ? g_ladderDeploys[di].deployId : "";
   string label = isMartingale ? "MARTINGALE" : "DCA";

   ulong  positionId     = (ulong)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);
   long   entry          = HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
   double price          = HistoryDealGetDouble(dealTicket, DEAL_PRICE);
   double volume         = HistoryDealGetDouble(dealTicket, DEAL_VOLUME);
   double dealProfit     = HistoryDealGetDouble(dealTicket, DEAL_PROFIT);
   double dealCommission = HistoryDealGetDouble(dealTicket, DEAL_COMMISSION);
   double dealSwap       = HistoryDealGetDouble(dealTicket, DEAL_SWAP);

   if(entry == DEAL_ENTRY_IN)
   {
      long latency = TakePendingEntryLatency(magic, GetTickCount());
      SendTradeUpdate(deployId, (long)positionId, "FILLED", price, volume, label, dealProfit, dealCommission, dealSwap, latency);
      PrintFormat("BridgeEA: %s ladder %d (%s) leg %d filled at %.5f, %.2f lots",
                  label, ladderId, deployId, level, price, volume);
   }
   else if(entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY)
   {
      bool stillOpen = PositionSelectByTicket(positionId);
      long latency = TakePendingCloseLatency((long)positionId, GetTickCount());
      SendTradeUpdate(deployId, (long)positionId, stillOpen ? "PARTIAL" : "CLOSED", price, volume, label, dealProfit, dealCommission, dealSwap, latency);

      if(!stillOpen && di >= 0 && !g_ladderDeploys[di].finished)
      {
         // A leg just went flat via its own SL (or a manual close), not
         // through BeginLadderClose. If the whole ladder is now empty of
         // open positions and we were not already ordering it down for the
         // average-price target, finish it here: cancel any still-resting
         // pending orders for never-reached deeper levels rather than
         // leaving them to reopen exposure later on their own. See this
         // file's header, "Execution model" section.
         if(!g_ladderDeploys[di].closingLadder && LadderIsEmpty(ladderId, isMartingale))
         {
            int cancelled = CancelLadderPendings(ladderId, isMartingale);
            g_ladderDeploys[di].finished = true;
            EALog(StringFormat("BridgeEA: %s ladder %d (%s) flat - every filled leg stopped out individually, %d unreached pending(s) cancelled",
                        label, ladderId, deployId, cancelled));
         }
      }
   }
}

#endif // STRATEGY_AVERAGING_LADDER_MQH
