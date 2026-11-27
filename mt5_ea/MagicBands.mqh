//+------------------------------------------------------------------+
//| MagicBands.mqh                                                    |
//| The magic-number band table, and the bands of retired strategies |
//+------------------------------------------------------------------+
//
// Every position this EA opens carries InpMagicBase + <band offset> + a
// per-module suffix. The bands are contiguous and each module's Is*Magic
// test is bounded above by the NEXT band's offset, so two sub-schemes can
// never misclassify each other's magics in shared sweeps
// (RunnerIsolationUpdate, OnTradeTransaction dispatch,
// ResolveOrderIdForMagic). The full ordering, all relative to InpMagicBase:
//
//   [0, InpGridMagicOffset)                          tranche groups (EXECUTE_ORDER)
//   [InpGridMagicOffset, MTX_RETIRED_MARTINGALE_...)  Grid legs (StrategyXGrid.mqh)
//   [MTX_RETIRED_MARTINGALE_..., InpZVwapMagicOffset) retired: Martingale/DCA ladders
//   [InpZVwapMagicOffset, MTX_NIGHT_SCALP_...)        VWAP Fade (StrategyZ_VWAP.mqh)
//   [MTX_NIGHT_SCALP_..., MTX_SWING_...)              Night Scalp (StrategyN_NightScalp.mqh)
//   [MTX_SWING_..., MTX_RETIRED_ENVELOPES_...)        Swing (StrategyS_Swing.mqh)
//   [MTX_RETIRED_ENVELOPES_..., InpProfitCycle...)    retired: Envelopes and Trend
//   [InpProfitCycleMagicOffset, MTX_TRADE_ZONE_...)   Profit Cycle scalp legs
//   [MTX_TRADE_ZONE_..., InpRescueMagicOffset)        Zones (TradeZones.mqh)
//   [InpRescueMagicOffset, MTX_MAX_LOT_LADDER_...)    Rescue Hedge legs
//   [MTX_MAX_LOT_LADDER_..., InpKillSwitchHedge...)   Max Lot ladders (MaxLotLadder.mqh)
//   InpKillSwitchHedgeMagicOffset exactly             Kill-Switch Hedge (one magic)
//
// The Martingale/DCA ladder, Envelopes and Trend strategies were removed
// (the app never had a way to deploy them). Their bands are deliberately
// KEPT as reserved gaps rather than reclaimed:
//   - IsGridMagic and IsZVwapMagic are bounded above by these offsets, and
//     moving the bounds would change how an existing live leg classifies;
//   - IsOurMagic is a plain [InpMagicBase, kill-switch magic] range, so any
//     leg a retired strategy left open still reads as EA-owned -- it keeps
//     its broker-side SL/TP, is covered by CLOSE_ALL/NUKE_ALL and the equity
//     kill-switch, and simply has no strategy managing it any more.
// A new band goes into one of these gaps or BETWEEN two existing bands,
// never on top: the kill-switch hedge magic is IsOurMagic's upper bound
// (BridgeEA.mq5), so anything numerically above it is another EA's.
//
// Max Lot ladders were carved out of the top of the Rescue band the same way
// ([1700000, 1900000) -> Rescue keeps [1700000, 1800000)): Rescue magics are
// InpRescueMagicOffset + a small slot index, so nothing live sits up there.
//
// Night Scalp and Swing were carved out of the TOP of the old VWAP band
// ([900000, 1300000) -> VWAP keeps [900000, 1100000)) rather than reusing a
// retired gap, which may still hold a live leftover leg. VWAP magics are
// InpZVwapMagicOffset + a per-restart deploy counter, so a live VWAP leg
// numbered 200000+ deploys in -- the only one this re-bound reclassifies --
// is not a practical possibility.
//
// These were `input`s while their strategies existed; they are constants
// now because nothing may move them without moving the bounds above too.
//
#ifndef MAGIC_BANDS_MQH
#define MAGIC_BANDS_MQH

#define MTX_RETIRED_MARTINGALE_MAGIC_OFFSET 600000  // was InpMartingaleMagicOffset: lower edge of the retired ladder band, upper bound of IsGridMagic
#define MTX_RETIRED_ENVELOPES_MAGIC_OFFSET  1300000 // was InpEnvelopesMagicOffset: lower edge of the retired Envelopes/Trend band, upper bound of IsSwMagic
#define MTX_NIGHT_SCALP_MAGIC_OFFSET        1100000 // Strategy N Night Scalp band start; upper bound of IsZVwapMagic
#define MTX_SWING_MAGIC_OFFSET              1200000 // Strategy S Swing band start; upper bound of IsNsMagic
#define MTX_MAX_LOT_LADDER_MAGIC_OFFSET     1800000 // Max Lot ladder band start; upper bound of IsRescueMagic
#define MTX_TRADE_ZONE_MAGIC_OFFSET         1600000 // Zones band start ([1600000, InpRescueMagicOffset)); upper bound of IsProfitCycleMagic. Carved off the top of Profit Cycle, whose magics are InpProfitCycleMagicOffset + a slot below kPcMaxCycles (50), so nothing live sits up here. TradeZoneBandsValid (TradeZones.mqh) checks the inputs still leave room.

// True for a magic inside one of the retired strategies' reserved bands.
// Decoders (ResolveOrderIdForMagic, OnTradeTransaction) test this before
// falling through to the tranche-group decode, which would otherwise read a
// leftover ladder/Envelopes/Trend leg as a tranche group with a nonsense
// groupId. InpZVwapMagicOffset and InpProfitCycleMagicOffset are the next
// live bands' lower edges (StrategyZ_VWAP.mqh / ProfitCycle.mqh); MQL5
// resolves them across the whole compiled module.
bool IsRetiredStrategyMagic(long magic)
{
   if(!IsOurMagic(magic))
      return false;
   long rel = magic - InpMagicBase;
   if(rel >= MTX_RETIRED_MARTINGALE_MAGIC_OFFSET && rel < InpZVwapMagicOffset)
      return true;
   return rel >= MTX_RETIRED_ENVELOPES_MAGIC_OFFSET && rel < InpProfitCycleMagicOffset;
}

#endif // MAGIC_BANDS_MQH
