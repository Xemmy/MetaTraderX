//+------------------------------------------------------------------+
//|                                                  RescueHedge.mqh |
//|                                          Trade Manager Ecosystem |
//+------------------------------------------------------------------+
//
// RESCUE_HEDGE handling for BridgeEA.mq5: freezes a losing position by
// opening an opposite-side hedge against it, then works that hedge to bank
// realized profit against the frozen loss until the pair nets back to a
// target.
//
// ============================ READ THIS FIRST =========================
//
// A hedge does NOT reduce a loss. The moment it fills, the combined P&L is
// FROZEN at roughly where it already was, minus the entry spread, minus
// commission on the second leg, and minus both legs' swap for as long as
// they stay open. On XAUUSD both legs typically carry negative swap, so a
// frozen pair bleeds carry every night. The number gets strictly worse at
// the instant of hedging, and only improves if the harvest cycles bank more
// than the costs -- which requires the market to OSCILLATE. In a one-way
// trend this cannot work, and the per-cycle cost is a guaranteed drag.
//
// This file therefore never uses the word "reduce" toward the trader, and
// the app's confirm sheet shows the current loss beside the target so the
// choice is between two numbers rather than a promise.
//
// ======================== THE OWNERSHIP EXCEPTIONS ====================
//
// mt5_ea/README.md and BasketManager.mqh state the rule absolutely: this EA
// never touches a position or pending order it does not own, even under
// NUKE_ALL. There are exactly TWO documented exceptions, both below, both
// beside each other, and both gating themselves rather than trusting a
// caller:
//
//   RescueCloseHost   closes the host in FULL, gated on
//                       1. the ticket is exactly this slot's adopted host,
//                       2. the slot is in RESCUE_CLOSING.
//
//   RescueShaveHost   closes PART of the host, funded by profit the hedge
//                     already banked (see DELEVERAGING below), gated on
//                       1. deleveraging is enabled for this rescue,
//                       2. the ticket is exactly this slot's adopted host,
//                       3. the slot is in RESCUE_ARMED,
//                       4. no hedge is live and none is in flight,
//                       5. the volume is positive and fits inside the host.
//
// Nothing else in this codebase may close a position it does not own. A
// third such path, if one is ever needed, belongs here beside these two,
// with its own gates -- not scattered.
//
// ============================ THE GUARDRAILS ==========================
//
// The trader chose "no automatic abort", so the safety must be structural
// rather than a backstop. Every hedge submit passes these checks first, each
// implemented as a `bool RescueCheck*(..., string &reason)` that returns
// false with a human reason rather than as a comment:
//
//   G1  live hedge volume + in-flight + proposed <= host remaining volume.
//       The pair is at worst FLAT, never net-reversed. Volumes are read LIVE
//       from the terminal every time, never from cached struct fields, so a
//       dropped OnTradeTransaction can corrupt reporting but never the
//       ceiling.
//   G2  the hedge side is DERIVED from the host, never supplied. There is no
//       `side` field in the wire payload and no code path here that submits
//       an order on the host's own side. The EA never averages down.
//   G3  every hedge leg carries a stop loss, from a price DISTANCE in the
//       symbol's own quote currency (which cannot land on the wrong side of
//       entry) and checked against SYMBOL_TRADE_STOPS_LEVEL, plus a spread
//       multiple fallback when the broker reports no stops level at all.
//       req.sl is never 0. There is no widen-the-stop path anywhere in this
//       file.
//       NOTE: this used to be pip-denominated, converted through the FX
//       PipsToPoints/PipSize helper. That helper assumes a forex quote
//       convention (a 3- or 5-digit quote gets a x10 pip multiplier); on a
//       3-digit XAUUSD quote it silently made "150 pips" mean $1.50, which
//       is inside normal gold noise and got rejected by the broker as
//       TRADE_RETCODE_INVALID_STOPS (10016). Fixed by dropping the pip
//       conversion entirely and taking the distance directly in price terms.
//       NOTE 2: the same failure recurred on BTCUSDc, because the flat-USD
//       default that replaced the pip conversion ($15) was itself tuned only
//       for XAUUSD's price scale, and BTCUSDc reports SYMBOL_TRADE_STOPS_LEVEL
//       0 so RescueCheckHedgeSl's static check never caught it either -- the
//       broker rejected all 3 submits as INVALID_STOPS before
//       InpRescueMaxFailedSubmits aborted the rescue. Fixed two ways:
//       RescueDefaultHedgeSlDistance now derives the default from the
//       symbol's own ATR (the same ATR config the post-fill Chandelier trail
//       uses) instead of a flat constant, and RescueCheckHedgeSl now refuses
//       up front -- rather than spending broker round-trips to find out --
//       when stopsLevel is 0 and the distance isn't a comfortable multiple of
//       the live spread (InpRescueMinSlSpreadMult).
//   G4  hard caps on harvest cycles and on total hedges opened, both clamped
//       EA-side against input ceilings regardless of what the payload asked.
//   G5  optional hard abort on combined loss (g_rescueMaxLossMoney, 0 =
//       disabled, which is the shipped default per the trader's choice).
//   G6  at most ONE live hedge position per rescue. That single design
//       choice is what makes G1 trivially enforceable.
//   G7  the host's identity is re-verified every pass. Gone, or mutated
//       (ticket reuse, netting merge, direction flip) -> unwind. Shrunk
//       below the live hedge (trader partial-closed by hand) -> trim the
//       hedge immediately, because the pair is momentarily net-reversed by
//       an act that wasn't ours.
//   G8  g_emergencyHalt and MQL_TRADE_ALLOWED block every submit, matching
//       HandleReverseAll's stance.
//   G9  margin: OrderCalcMargin must fit inside free margin *
//       InpRescueMaxMarginFraction. A hedged pair is NOT margin-free at many
//       brokers, and if free margin runs out mid-rescue the broker stops out
//       the LOSING leg first -- that is the host -- leaving a naked hedge
//       running in the trader's face. Hence a fraction, not all of it.
//   G10 hedging accounts only. On NETTING/EXCHANGE an opposite-side order
//       reduces the position instead of hedging it, so there is no honest
//       automatic behaviour: refuse, and tell the app why.
//   G11 one rescue per host ticket, at most g_rescueMaxConcurrent total.
//   G12 adoption scope: an EA-owned host is refused (two systems on one
//       position is how orders fight), and a foreign EA's position is
//       refused unless InpRescueAdoptForeignMagic is explicitly on. The
//       default accepts only magic == 0, i.e. genuinely hand-opened.
//
// ============================== THE LOOP ==============================
//
// Worked through the case this was built for: a hand-opened BUY 0.5 XAUUSD
// sitting at -$200.
//
//   1. ARM       adopt the host, record baseline. No order yet.
//   2. FREEZE    open SELL 0.5 with a stop, arm the Chandelier trail on it.
//                The pair is flat; further downside costs nothing.
//   3. HARVEST   price keeps falling and the hedge profits. TWO things can
//                bank it, and both are wanted:
//                  - the Chandelier trail (outer): the stop follows price
//                    down, a bounce takes the leg out. Lets a one-way move
//                    run as far as it wants.
//                  - the give-back ratchet (inner): once the leg clears
//                    harvestMoney, giving back harvestGiveBackPct of its own
//                    peak banks it. The trail alone sits a full ATR multiple
//                    away -- $15-25 on gold -- and handing that back on every
//                    cycle is a tax the recovery cannot pay.
//                Either way the close lands in realizedHedgePnl.
//   4. RECOVER   unhedged now, but price is rising, so the BUY recovers on
//                its own. If price instead turns back down past the re-hedge
//                distance, open a fresh hedge and return to step 2.
//   4b. DELEVERAGE (optional, off by default)
//                While unhedged, spend the banked cash retiring part of the
//                host: shave = hostVolume * cash / floatingLoss, the same
//                arithmetic ProfitCycle.mqh uses. This is the ONLY thing
//                here that makes the position smaller instead of merely
//                frozen -- less exposure, less margin, less nightly carry.
//                It also REALIZES that slice of the loss, which is why it is
//                opt-in and why RescueNetPnl books realizedHostPnl: a shave
//                must move the net by roughly zero, never look like profit.
//   5. EXIT      when banked + host floating + hedge floating >= the target
//                (0 = flat), close both sides. The -$200 is worked back to
//                roughly nothing.
//
// Detection runs on OnTick (RescueHedgeFastUpdate) for the attached chart
// symbol; settlement, timeouts and retries run on OnTimer
// (RescueHedgeUpdate). Same split, and the same reasoning, as
// GridProfitFastUpdate / GridProfitUpdate in StrategyXGrid.mqh: a threshold
// crossing on gold must not be noticed up to InpChandelierCheckSec late,
// but re-issuing closes at tick rate would be a close-request storm.
//
// Fills are confirmed POSITIVELY, through OnTradeTransaction. This file
// deliberately does NOT use `!OrderSelect(ticket)` as proof that something
// was cancelled -- an order also leaves the active list when it FILLS, and
// GridResizeQueueUpdate (StrategyXGrid.mqh) has a confirmed bug from exactly
// that conflation. Absence is not confirmation.
//
// Wire format (matches vps_bridge/src/schemas/rescueHedge.schema.ts):
//   {"type":"RESCUE_HEDGE","payload":{"mode":"ARM"|"RELEASE"|"FLATTEN_HEDGE"
//    |"FLATTEN_BOTH","ticket":N,"rescueId":"...","hedgeRatio":N,
//    "hedgeSlDistance":N,"harvestMoney":N,"harvestGiveBackPct":N,
//    "deleverage":true|false,"deleverageReinvestPct":N,"netTargetMoney":N,
//    "maxCycles":N,"abortLossMoney":N}}
// Note what is ABSENT and why: no `side` (derived, G2), no `volume`
// (derived and ceilinged, G1), no absolute SL price (a distance cannot land
// on the wrong side of entry, G3). hedgeSlDistance is a plain price distance
// in the symbol's own quote currency, not a pip count -- see G3's note
// above. It was called hedgeSlUsd, which read like money at risk and is
// not; that spelling is still accepted for one release so a version-skewed
// app cannot silently lose the stop it asked for.
//
// Relies on helpers defined in BridgeEA.mq5: IsOurMagic, IsHedgingAccount,
// NormalizeVolume, NormalizePrice, GetFillingMode, PipsToPoints,
// GetPositionCommission, RecordPendingEntrySubmit, RecordPendingCloseSubmit,
// ArmTrailingForDeploy, GetOrCreateATRHandle, SendLine, BuildEnvelope,
// JsonEscape, JsonExtractObject, JsonExtractBool, LogDebug/LogInfo/LogWarn/LogError, EpochMillis; and
// ReducePositionByTicket / ReducePositionByVolume from BasketManager.mqh.
// MQL5 resolves these across the single compilation unit regardless of
// include order, the same way BasketManager.mqh already calls IsOurMagic.
//+------------------------------------------------------------------+

input group "=== Rescue Hedge ==="
input int    InpRescueMagicOffset       = 1700000; // offset added to InpMagicBase; must stay above InpProfitCycleMagicOffset (see MagicBands.mqh's band table)
input int    InpRescueMaxConcurrent     = 1000;    // how many rescues may run at once -- raised from 2 so hedging every manual position on a busy account (e.g. via "Hedge All") is never refused for hitting this ceiling
input double InpRescueDefaultHedgeRatio = 1.0;     // hedge size as a fraction of the host's volume (1.0 = full freeze); hard-capped at 1.0
input double InpRescueDefaultHedgeSlDistance = 15.0;    // LAST RESORT ONLY, and reached only when price AND spread are both unreadable. The real default is ATR-based (RescueDefaultHedgeSlDistance); when ATR isn't ready the fallback is percent-of-price / spread-multiple (RescueFallbackHedgeSlDistance). This flat figure is kept solely so the chain always ends in a number, because any constant here is tuned for one instrument and wrong everywhere else: $15 is outside XAUUSD's ordinary H1 noise but nothing against a five/six-figure BTC quote, where it landed inside the broker's real (unpublished) minimum stop distance and was rejected as INVALID_STOPS (10016) on every submit
input double InpRescueMinSlSpreadMult   = 5.0;     // RescueCheckHedgeSl fail-fast floor: when the broker reports SYMBOL_TRADE_STOPS_LEVEL 0 (common for crypto/CFD symbols, which enforce a minimum only server-side), refuse a hedge whose stop distance isn't at least this many multiples of the live spread, rather than spending InpRescueMaxFailedSubmits broker round-trips to discover the same INVALID_STOPS rejection
input double InpRescueDefaultHarvest    = 25.0;    // account-currency profit at which a hedge leg is considered worth banking. This is a FLOOR that arms the give-back ratchet below, not a take-profit: reaching it does not close the hedge, it only makes the ratchet eligible to. 0 disables the ratchet entirely and leaves the Chandelier trail as the sole harvest timing, which is what this setting did before it was wired up -- it was parsed, stored and reported for several releases while no decision anywhere read it
input double InpRescueHarvestGiveBackPct = 35.0;   // percent of the hedge leg's PEAK floating profit that, once given back, banks it -- provided the leg is still at or above the harvest floor. Mirrors the grid's give-back exit (InpGridTrailGiveBackPct / GridCycleExitCheck), including its arm-level floor, because the failure mode is identical: without the floor a hedge that peaked at 80 banks at 52 on a 35% give-back even when the trader asked to bank no less than 25. The Chandelier trail stays armed underneath as the outer stop, so a one-way move still runs; this is the inner stop that keeps a good cycle from evaporating. 0 disables the ratchet
input bool   InpRescueDeleverageDefault = false;   // spend banked harvest profit permanently RETIRING part of the host, instead of only accumulating it against a frozen loss. OFF by default and deliberately so: this realizes a proportional slice of the loss, which is the one thing here that makes the position smaller rather than merely frozen, but it is still a close of the trader's own position and must be asked for. Shaving only ever happens while no hedge is live (see RescueShaveHost), so it can never leave the pair net-reversed
input double InpRescueDeleverageReinvestPct = 80.0; // percent of each banked harvest spent on that shave; the remainder is reserved as realized equity. Matches InpProfitCycleReinvestRatio's 0.80 default, and is capped below 100 for the same reason kPcMaxReinvestRatio is: a cycle that spends everything it earns never banks anything
input double InpRescueRehedgeUsd        = 7.5;     // how far price must move back against the host before re-hedging, as a price distance in the symbol's own quote currency -- was pip-denominated (75 pips) until that was found to silently mean $0.75 on a 3-digit gold quote, the same FX pip-size bug as InpRescueDefaultHedgeSlDistance; $7.5 preserves the same ratio to the SL distance
input int    InpRescueMaxCyclesCeiling  = 10;      // hard ceiling on harvest cycles, whatever the payload asks for
input int    InpRescueMaxHedgesCeiling  = 12;      // hard ceiling on hedges opened per rescue (a stopped-out hedge spends one of these but not a cycle)
input double InpRescueMaxLossMoney      = 50.0;    // abort once the pair has deteriorated by this much (account currency) SINCE THE RESCUE WAS ARMED -- i.e. net minus baselineNet, not the absolute net, which already starts at the host's existing loss; 0 = DISABLED. Shipped non-zero (was 0): with no cost-based backstop, a whipsaw market can spend the entire cycle-budget ceiling as realized hedge losses -- observed live at ~14x the original host loss -- before InpRescueMaxCyclesCeiling ever steps in. Set to 0 to go back to "you are the only stop". Settable at runtime via SET_EA_CONFIG, but only for rescues armed AFTER the change -- tightening an abort closes both legs, which must never happen as a side effect of editing a setting
input double InpRescueMaxMarginFraction = 0.5;     // a hedge may use at most this fraction of free margin
input int    InpRescueSubmitTimeoutMs   = 10000;   // give up waiting for a hedge fill confirmation after this long
input int    InpRescueCloseTimeoutSec   = 60;      // stop retrying a rescue's flatten after this long
input int    InpRescueMaxFailedSubmits  = 3;       // abort the rescue after this many failed hedge submits
input bool   InpRescueAdoptForeignMagic = false;   // allow rescuing a position owned by a DIFFERENT EA (default: only hand-opened, magic 0)
input bool   InpRescueAdoptOwnTranche   = false;   // allow rescuing this EA's OWN app-opened tranche positions (EXECUTE_ORDER A/B/C legs, see IsTrancheMagic). Does NOT extend to grid, Z VWAP, Envelopes, Trend or Profit Cycle legs -- those stay refused regardless of this flag, since they already run their own independent protection (TP ladder, trail, give-back) that a second hedge state machine on the same ticket would fight. Default off, same posture as InpRescueAdoptForeignMagic

//+------------------------------------------------------------------+
//| Runtime override layer (SET_EA_CONFIG)                            |
//|                                                                    |
//| MQL5 `input` variables are READ-ONLY at runtime -- assigning to    |
//| one is a compile error -- so the app cannot literally set an       |
//| input. Each tunable input instead SEEDS a mutable global in        |
//| OnInit, and every read site below uses the global.                 |
//|                                                                    |
//| This is the same arrangement g_maxDrawdownPercent already uses for |
//| the equity kill-switch ceiling (BridgeEA.mq5), including its rule: |
//| read the g_ global, never the Inp input, everywhere below. The     |
//| input is raw trader entry; the global is the clamped value that is |
//| actually enforced.                                                 |
//|                                                                    |
//| Every bound is a `const`, deliberately NOT an input -- exactly as  |
//| BridgeEA.mq5 says of kMinDrawdownPercent/kMaxDrawdownPercentCeiling|
//| ("the bound itself is deliberately still not an input -- that is   |
//| the part that must stay non-negotiable"). If a bound were an input |
//| the wire could widen the safety envelope, which defeats the point. |
//|                                                                    |
//| THE GOVERNING INVARIANT:                                           |
//|                                                                    |
//|    A live tuning change may only ever REFUSE a future action.      |
//|    It may never CLOSE or OPEN a position.                          |
//|                                                                    |
//| That is what decides which values reach a RUNNING rescue:          |
//|                                                                    |
//|  - maxConcurrent, maxHedgesCeiling: read live. Both only ever      |
//|    refuse a new arm / a new hedge submit. Verified: every caller   |
//|    of RescueCheckCycleBudget logs and returns; none closes.        |
//|  - maxCyclesCeiling: read live, and running slots are re-clamped   |
//|    DOWNWARD only. Lowering can make cyclesDone >= maxCycles at     |
//|    once, which merely stops re-hedging (RescueEvaluate's ARMED     |
//|    branch returns). Raising never extends a running rescue's       |
//|    budget -- the trader agreed to that budget at arm time.         |
//|  - everything else is snapshotted into the slot at ARM, so it      |
//|    applies only to rescues armed from now on. maxLossMoney most of |
//|    all: tightening an abort CLOSES BOTH LEGS, which must never be  |
//|    a side effect of editing a settings field.                      |
//|                                                                    |
//| Overrides ARE PERSISTED, to a small JSON file per (account, magic  |
//| base) -- EaConfigStateFilename() below, the same one-file-per-EA-  |
//| instance scheme StrategyXGrid.mqh's grid ladder/cycle snapshot     |
//| already uses. PersistEaConfigState() writes it after every         |
//| accepted SET_EA_CONFIG; RestoreEaConfigState() reads it back in    |
//| OnInit, after the Inputs-seeded globals above are set and before   |
//| the connect handshake, so a recompile or a VPS restart comes back  |
//| running what the trader last set rather than silently reverting.  |
//|                                                                    |
//| This DOES mean MT5's Inputs dialog can disagree with what is       |
//| actually running -- reading 15.0 there while 40.0 executes -- the  |
//| exact mismatch persistence was originally withheld to avoid. The   |
//| mitigation is to never let that be silent: RestoreEaConfigState()  |
//| diffs every restored field against the Inputs-clamped seed and,    |
//| whenever any differ, both Prints a WARNING line per field and      |
//| raises a standing Comment() banner on the chart naming the count,  |
//| so a trader looking at either the log or the chart sees it without |
//| having to already suspect it. EA_CONFIG's `effective` vs `seed`     |
//| split already exists for exactly this -- the app's "overridden"    |
//| flag now also means "and it will still be overridden after the EA  |
//| restarts". EA_CONFIG reports persisted:true accordingly.           |
//+------------------------------------------------------------------+

// Hard bounds. NOT inputs -- see above.
const int    kRescueMinConcurrent      = 1;
const int    kRescueMaxConcurrentCap   = 1000;
const double kRescueMinHedgeRatio      = 0.01;
const double kRescueMaxHedgeRatio      = 1.0;    // G1's mirror: never above the host's volume
const double kRescueMinHedgeSlDistance      = 0.01;
const double kRescueMaxHedgeSlDistance      = 10000.0;
const double kRescueMinHarvest         = 0.0;
const double kRescueMaxHarvest         = 1000000.0;
const double kRescueMinGiveBackPct     = 0.0;    // 0 = ratchet disabled
const double kRescueMaxGiveBackPct     = 100.0;
const double kRescueMinReinvestPct     = 0.0;
// 95 mirrors ProfitCycle.mqh's kPcMaxReinvestRatio, which is deliberately
// never 1.0: a recovery that reinvests every cent it earns realizes loss
// forever and banks nothing.
const double kRescueMaxReinvestPct     = 95.0;
const double kRescueMinRehedgeUsd      = 0.01;
const double kRescueMaxRehedgeUsd      = 100000.0;
const int    kRescueMinCyclesCeiling   = 1;
// 20 matches rescueHedge.schema.ts's own maxCycles maximum -- a ceiling
// above what an ARM payload can express would be a knob with no effect.
const int    kRescueMaxCyclesCeilingCap = 20;
const int    kRescueMinHedgesCeiling   = 1;
const int    kRescueMaxHedgesCeilingCap = 50;
const double kRescueMinLossMoney       = 0.0;    // 0 = abort disabled
const double kRescueMaxLossMoney       = 1000000.0;

// The values actually read. Seeded from the inputs by RescueInitConfig.
int    g_rescueMaxConcurrent     = 1000;
double g_rescueDefaultHedgeRatio = 1.0;
double g_rescueDefaultHedgeSlDistance = 15.0;
double g_rescueDefaultHarvest    = 25.0;
double g_rescueHarvestGiveBackPct = 35.0;
bool   g_rescueDeleverageDefault = false;
double g_rescueDeleverageReinvestPct = 80.0;
double g_rescueRehedgeUsd        = 7.5;
int    g_rescueMaxCyclesCeiling  = 10;
int    g_rescueMaxHedgesCeiling  = 12;
double g_rescueMaxLossMoney      = 50.0;

// The OnInit-clamped input values, kept so EA_CONFIG can report `seed`
// alongside `effective` -- which is how the app knows a field is overridden
// and what "revert" would restore.
int    g_rescueSeedMaxConcurrent     = 1000;
double g_rescueSeedDefaultHedgeRatio = 1.0;
double g_rescueSeedDefaultHedgeSlDistance = 15.0;
double g_rescueSeedDefaultHarvest    = 25.0;
double g_rescueSeedHarvestGiveBackPct = 35.0;
bool   g_rescueSeedDeleverageDefault = false;
double g_rescueSeedDeleverageReinvestPct = 80.0;
double g_rescueSeedRehedgeUsd        = 7.5;
int    g_rescueSeedMaxCyclesCeiling  = 10;
int    g_rescueSeedMaxHedgesCeiling  = 12;
double g_rescueSeedMaxLossMoney      = 50.0;

double RescueClampD(double value, double lo, double hi)
{
   if(value < lo) return lo;
   if(value > hi) return hi;
   return value;
}

int RescueClampI(int value, int lo, int hi)
{
   if(value < lo) return lo;
   if(value > hi) return hi;
   return value;
}

//+------------------------------------------------------------------+
//| Seeds every runtime global from its input, clamping into the hard |
//| bounds and saying so loudly when the clamp bites. Mirrors the     |
//| drawdown-ceiling block in BridgeEA.mq5's OnInit, whose comment    |
//| makes the point this shares: silently enforcing a different       |
//| number than the one in the Inputs dialog is exactly the kind of   |
//| mismatch that costs money.                                        |
//+------------------------------------------------------------------+
void RescueInitConfig()
{
   g_rescueMaxConcurrent     = RescueClampI(InpRescueMaxConcurrent, kRescueMinConcurrent, kRescueMaxConcurrentCap);
   g_rescueDefaultHedgeRatio = RescueClampD(InpRescueDefaultHedgeRatio, kRescueMinHedgeRatio, kRescueMaxHedgeRatio);
   g_rescueDefaultHedgeSlDistance = RescueClampD(InpRescueDefaultHedgeSlDistance, kRescueMinHedgeSlDistance, kRescueMaxHedgeSlDistance);
   g_rescueDefaultHarvest    = RescueClampD(InpRescueDefaultHarvest, kRescueMinHarvest, kRescueMaxHarvest);
   g_rescueHarvestGiveBackPct = RescueClampD(InpRescueHarvestGiveBackPct, kRescueMinGiveBackPct, kRescueMaxGiveBackPct);
   g_rescueDeleverageDefault = InpRescueDeleverageDefault; // a bool has no range to clamp
   g_rescueDeleverageReinvestPct = RescueClampD(InpRescueDeleverageReinvestPct, kRescueMinReinvestPct, kRescueMaxReinvestPct);
   g_rescueRehedgeUsd        = RescueClampD(InpRescueRehedgeUsd, kRescueMinRehedgeUsd, kRescueMaxRehedgeUsd);
   g_rescueMaxCyclesCeiling  = RescueClampI(InpRescueMaxCyclesCeiling, kRescueMinCyclesCeiling, kRescueMaxCyclesCeilingCap);
   g_rescueMaxHedgesCeiling  = RescueClampI(InpRescueMaxHedgesCeiling, kRescueMinHedgesCeiling, kRescueMaxHedgesCeilingCap);
   g_rescueMaxLossMoney      = RescueClampD(InpRescueMaxLossMoney, kRescueMinLossMoney, kRescueMaxLossMoney);

   if(g_rescueMaxConcurrent != InpRescueMaxConcurrent)
      LogWarn(StringFormat("BridgeEA: InpRescueMaxConcurrent %d is outside [%d, %d]; enforcing %d.",
                  InpRescueMaxConcurrent, kRescueMinConcurrent, kRescueMaxConcurrentCap, g_rescueMaxConcurrent));
   if(g_rescueDefaultHedgeRatio != InpRescueDefaultHedgeRatio)
      LogWarn(StringFormat("BridgeEA: InpRescueDefaultHedgeRatio %.4f is outside [%.2f, %.2f]; enforcing %.4f.",
                  InpRescueDefaultHedgeRatio, kRescueMinHedgeRatio, kRescueMaxHedgeRatio, g_rescueDefaultHedgeRatio));
   if(g_rescueDefaultHedgeSlDistance != InpRescueDefaultHedgeSlDistance)
      LogWarn(StringFormat("BridgeEA: InpRescueDefaultHedgeSlDistance %.2f is outside [%.2f, %.2f]; enforcing %.2f.",
                  InpRescueDefaultHedgeSlDistance, kRescueMinHedgeSlDistance, kRescueMaxHedgeSlDistance, g_rescueDefaultHedgeSlDistance));
   if(g_rescueDefaultHarvest != InpRescueDefaultHarvest)
      LogWarn(StringFormat("BridgeEA: InpRescueDefaultHarvest %.2f is outside [%.2f, %.2f]; enforcing %.2f.",
                  InpRescueDefaultHarvest, kRescueMinHarvest, kRescueMaxHarvest, g_rescueDefaultHarvest));
   if(g_rescueHarvestGiveBackPct != InpRescueHarvestGiveBackPct)
      LogWarn(StringFormat("BridgeEA: InpRescueHarvestGiveBackPct %.2f is outside [%.2f, %.2f]; enforcing %.2f.",
                  InpRescueHarvestGiveBackPct, kRescueMinGiveBackPct, kRescueMaxGiveBackPct, g_rescueHarvestGiveBackPct));
   if(g_rescueDeleverageReinvestPct != InpRescueDeleverageReinvestPct)
      LogWarn(StringFormat("BridgeEA: InpRescueDeleverageReinvestPct %.2f is outside [%.2f, %.2f]; enforcing %.2f.",
                  InpRescueDeleverageReinvestPct, kRescueMinReinvestPct, kRescueMaxReinvestPct, g_rescueDeleverageReinvestPct));
   if(g_rescueRehedgeUsd != InpRescueRehedgeUsd)
      LogWarn(StringFormat("BridgeEA: InpRescueRehedgeUsd %.2f is outside [%.2f, %.2f]; enforcing %.2f.",
                  InpRescueRehedgeUsd, kRescueMinRehedgeUsd, kRescueMaxRehedgeUsd, g_rescueRehedgeUsd));
   if(g_rescueMaxCyclesCeiling != InpRescueMaxCyclesCeiling)
      LogWarn(StringFormat("BridgeEA: InpRescueMaxCyclesCeiling %d is outside [%d, %d]; enforcing %d.",
                  InpRescueMaxCyclesCeiling, kRescueMinCyclesCeiling, kRescueMaxCyclesCeilingCap, g_rescueMaxCyclesCeiling));
   if(g_rescueMaxHedgesCeiling != InpRescueMaxHedgesCeiling)
      LogWarn(StringFormat("BridgeEA: InpRescueMaxHedgesCeiling %d is outside [%d, %d]; enforcing %d.",
                  InpRescueMaxHedgesCeiling, kRescueMinHedgesCeiling, kRescueMaxHedgesCeilingCap, g_rescueMaxHedgesCeiling));
   if(g_rescueMaxLossMoney != InpRescueMaxLossMoney)
      LogWarn(StringFormat("BridgeEA: InpRescueMaxLossMoney %.2f is outside [%.2f, %.2f]; enforcing %.2f.",
                  InpRescueMaxLossMoney, kRescueMinLossMoney, kRescueMaxLossMoney, g_rescueMaxLossMoney));

   g_rescueSeedMaxConcurrent     = g_rescueMaxConcurrent;
   g_rescueSeedDefaultHedgeRatio = g_rescueDefaultHedgeRatio;
   g_rescueSeedDefaultHedgeSlDistance = g_rescueDefaultHedgeSlDistance;
   g_rescueSeedDefaultHarvest    = g_rescueDefaultHarvest;
   g_rescueSeedHarvestGiveBackPct = g_rescueHarvestGiveBackPct;
   g_rescueSeedDeleverageDefault = g_rescueDeleverageDefault;
   g_rescueSeedDeleverageReinvestPct = g_rescueDeleverageReinvestPct;
   g_rescueSeedRehedgeUsd        = g_rescueRehedgeUsd;
   g_rescueSeedMaxCyclesCeiling  = g_rescueMaxCyclesCeiling;
   g_rescueSeedMaxHedgesCeiling  = g_rescueMaxHedgesCeiling;
   g_rescueSeedMaxLossMoney      = g_rescueMaxLossMoney;
}

//+------------------------------------------------------------------+
//| State                                                             |
//+------------------------------------------------------------------+
enum ENUM_RESCUE_STATE
{
   RESCUE_IDLE          = 0, // slot free
   RESCUE_ARMED         = 1, // host adopted, watching; no hedge live
   RESCUE_HEDGE_PENDING = 2, // hedge submitted async, awaiting confirmation
   RESCUE_HEDGE_OPEN    = 3, // hedge live; watching for harvest / target / abort
   RESCUE_CLOSING       = 4, // flatten ordered; straggler retries happen here
   RESCUE_ABORTED       = 5, // terminal: gave up, hedge flattened
   RESCUE_DONE          = 6  // terminal: net target reached, both sides flat
};

// Why a rescue ended, for the log and the app.
#define RESCUE_END_NONE           0
#define RESCUE_END_TARGET         1
#define RESCUE_END_LOSS_ABORT     2
#define RESCUE_END_HOST_VANISHED  3
#define RESCUE_END_HOST_MUTATED   4
#define RESCUE_END_SUBMIT_FAILED  5
#define RESCUE_END_CLOSE_TIMEOUT  6
#define RESCUE_END_KILL_SWITCH    7
#define RESCUE_END_USER           8
#define RESCUE_END_BUDGET_SPENT   9

struct RescueSlot
{
   bool     active;
   int      slotIdx;             // encodes the magic
   string   rescueId;            // wire id; also the Chandelier trail key
   ulong    hostTicket;
   long     hostMagic;           // at adoption (0 = hand-opened); re-verified each pass
   string   symbol;
   bool     hostIsBuy;
   double   hostVolumeAtArm;
   double   hostOpenPrice;
   double   baselineNet;         // combined P&L at arm time, for reporting

   ENUM_RESCUE_STATE state;
   ulong    hedgeTicket;         // 0 when no hedge is live
   double   hedgeInFlight;       // submitted but unconfirmed; counts against G1
   uint     submitTick;          // GetTickCount() at submit, for the timeout
   double   lastHedgeExitPrice;  // where the last hedge closed, for the re-hedge distance

   double   realizedHedgePnl;    // banked deals: profit + commission + swap
   // The commission and swap portion of realizedHedgePnl, tracked separately
   // so RESCUE_STATUS can report the carry this rescue is paying instead of
   // netting it into one number that only ever looks like progress. The
   // status payload's own comment has promised this field since the feature
   // shipped; it was never actually sent.
   double   realizedHedgeCost;
   // Realized P&L booked on the HOST: deleverage shaves, plus any partial
   // close the trader does by hand. NEGATIVE while shaving.
   //
   // Without this term RescueNetPnl is wrong the instant the host is
   // partially closed: the shave removes floating loss and books nothing in
   // its place, so the net JUMPS UPWARD by the shaved amount and can trip
   // the netTargetMoney exit at a target the rescue never reached (and can
   // equally mask abortLossMoney). See RescueNetPnl.
   double   realizedHostPnl;

   // --- Harvest ratchet (see InpRescueHarvestGiveBackPct) ---
   double   hedgePeakProfit;     // high-water floating P&L of the LIVE hedge leg
   bool     harvestArmed;        // hedgePeakProfit has cleared harvestMoney at least once for THIS hedge
   bool     harvestFloorLogged;  // one-shot guard so "give-back held by the floor" logs once per hedge, not per tick

   // --- Deleveraging (see RescueShaveHost) ---
   double   creditBufferCash;    // banked cash not yet spent, because it doesn't buy a whole lot step yet
   double   totalShavedVolume;   // lots permanently retired off the host
   double   totalLossRealized;   // cash those shaves converted from floating loss into realized loss
   // A shave goes out through OrderSendAsync, so RescueHostVolume still
   // reports the OLD volume until the fill lands -- and RescueEvaluate runs
   // again every tick in between. Reserved exactly the way hedgeInFlight is,
   // and for the same reason: without it the FINAL-CLOSE branch can re-fire
   // against a stale volume and submit the same close twice.
   double   shaveInFlight;
   uint     shaveSubmitTick;

   int      cyclesDone;
   int      hedgesOpened;
   int      failedSubmits;

   // Per-rescue config, all clamped at parse time against the input ceilings.
   double   hedgeRatio;
   double   hedgeSlDistance;   // price distance in the symbol's own quote currency, not pips
   // Snapshotted at ARM like every other economic parameter, NOT read live.
   // It used to be read live from the input on each evaluation, which was
   // harmless while it could only change with a recompile -- but once it is
   // settable over the wire, narrowing it mid-rescue would OPEN a hedge on a
   // running rescue, breaching the "may only refuse, never open" invariant.
   double   rehedgeDistance;
   double   harvestMoney;
   double   harvestGiveBackPct;
   bool     deleverageEnabled;
   double   deleverageReinvestPct;
   double   netTargetMoney;
   double   abortLossMoney;
   int      maxCycles;

   datetime armedAt;
   datetime closeStartedAt;
   int      endReason;
};
RescueSlot g_rescues[];

//+------------------------------------------------------------------+
//| Magic band. One magic per SLOT, not per leg -- only one hedge is  |
//| ever live per rescue (G6), which is what makes the volume ceiling |
//| a single comparison rather than a sweep.                          |
//+------------------------------------------------------------------+
long MagicForRescue(int slotIdx)
{
   return InpMagicBase + InpRescueMagicOffset + slotIdx;
}

bool IsRescueMagic(long magic)
{
   // Upper-bounded by InpKillSwitchHedgeMagicOffset (BridgeEA.mq5) now that a
   // band sits above this one: Rescue used to be the open-ended top band, but
   // the kill-switch's emergency freeze hedges claimed that spot instead (see
   // MagicForKillSwitchHedge). Same maintenance this file's header already
   // describes for every other band insertion -- skip the bound here and a
   // kill-switch hedge's own magic satisfies `>= InpRescueMagicOffset` too,
   // misrouting its fills into Rescue's OnTradeTransaction handling.
   // Now bounded by the Max Lot ladder band (MagicBands.mqh), which was
   // carved out of this band's top.
   return IsOurMagic(magic) && (magic - InpMagicBase) >= InpRescueMagicOffset
          && (magic - InpMagicBase) < MTX_MAX_LOT_LADDER_MAGIC_OFFSET;
}

int ParseRescueSlotIdx(long magic)
{
   return (int)(magic - InpMagicBase - InpRescueMagicOffset);
}

//+------------------------------------------------------------------+
//| Registry lookups                                                  |
//+------------------------------------------------------------------+
int FindRescueByHostTicket(ulong ticket)
{
   for(int i = 0; i < ArraySize(g_rescues); i++)
      if(g_rescues[i].active && g_rescues[i].hostTicket == ticket)
         return i;
   return -1;
}

int FindRescueBySlotIdx(int slotIdx)
{
   for(int i = 0; i < ArraySize(g_rescues); i++)
      if(g_rescues[i].active && g_rescues[i].slotIdx == slotIdx)
         return i;
   return -1;
}

int CountActiveRescues()
{
   int n = 0;
   for(int i = 0; i < ArraySize(g_rescues); i++)
      if(g_rescues[i].active)
         n++;
   return n;
}

// Whether this ticket is an adopted rescue host. REDUCE_POSITION consults
// this to decide whether the trader has authorised the EA to act on a
// position it does not own.
bool IsRescueAdoptedTicket(ulong ticket)
{
   return FindRescueByHostTicket(ticket) >= 0;
}

// The lowest slot index not currently in use, or -1 when full.
int AllocateRescueSlot()
{
   if(CountActiveRescues() >= g_rescueMaxConcurrent)
      return -1;
   for(int idx = 0; idx < g_rescueMaxConcurrent; idx++)
      if(FindRescueBySlotIdx(idx) < 0)
         return idx;
   return -1;
}

int AppendRescueSlot()
{
   // Reuse a retired entry before growing the array, so a long session of
   // arm/finish cycles doesn't leak entries.
   for(int i = 0; i < ArraySize(g_rescues); i++)
      if(!g_rescues[i].active)
         return i;
   int n = ArraySize(g_rescues);
   ArrayResize(g_rescues, n + 1);
   return n;
}

//+------------------------------------------------------------------+
//| Live measurement. Every one of these reads the TERMINAL, never a   |
//| cached struct field -- the guardrails are only as trustworthy as   |
//| the numbers they compare, and OnTradeTransaction can be dropped    |
//| under load.                                                        |
//+------------------------------------------------------------------+
double RescueHostVolume(int ri)
{
   if(!PositionSelectByTicket(g_rescues[ri].hostTicket))
      return 0;
   return PositionGetDouble(POSITION_VOLUME);
}

double RescueHedgeVolume(int ri)
{
   if(g_rescues[ri].hedgeTicket == 0)
      return 0;
   if(!PositionSelectByTicket(g_rescues[ri].hedgeTicket))
      return 0;
   return PositionGetDouble(POSITION_VOLUME);
}

// Profit + swap + commission -- the same accounting ComputeBasketFloatingProfit
// uses, so this number and the app's never disagree.
double RescuePositionNet(ulong ticket)
{
   if(ticket == 0 || !PositionSelectByTicket(ticket))
      return 0;
   return PositionGetDouble(POSITION_PROFIT)
        + PositionGetDouble(POSITION_SWAP)
        + GetPositionCommission(ticket);
}

double RescueHostFloating(int ri)  { return RescuePositionNet(g_rescues[ri].hostTicket);  }
double RescueHedgeFloating(int ri) { return RescuePositionNet(g_rescues[ri].hedgeTicket); }

// The one number the exit and the abort both judge: everything banked so
// far -- on BOTH legs -- plus everything still floating on both legs.
//
// realizedHostPnl is what keeps this honest once the host can be partially
// closed. A shave (or a trader's hand partial-close) removes floating loss
// from RescueHostFloating; if the realized side of that same close were not
// added back, the net would jump upward by exactly the amount shaved and
// this function would report progress that nobody made -- straight into the
// `net >= netTargetMoney` exit at the top of RescueEvaluate.
//
// A shave therefore moves this number by roughly zero (just its costs),
// which is the truth: deleveraging makes the position SMALLER, it does not
// make it more profitable.
double RescueNetPnl(int ri)
{
   return g_rescues[ri].realizedHedgePnl
        + g_rescues[ri].realizedHostPnl
        + RescueHostFloating(ri)
        + RescueHedgeFloating(ri);
}

//+------------------------------------------------------------------+
//| The fallback stop distance, for when ATR cannot be read.           |
//|                                                                    |
//| A FLAT number cannot work here, and the history of this file is    |
//| two rounds of learning that: "150 pips" broke on gold, then $15    |
//| broke on BTCUSDc. Any constant is tuned for exactly one            |
//| instrument's price scale and is wrong everywhere else.             |
//|                                                                    |
//| Worse, a too-small fallback does not merely place a bad stop -- it |
//| places one RescueCheckHedgeSl is about to refuse as under the      |
//| spread multiple, so the rescue silently never arms. Fails safe,    |
//| but fails: the trader asked for a hedge and got nothing.           |
//|                                                                    |
//| So the fallback scales itself off two things that need no price    |
//| history at all, which is precisely the situation it exists for:    |
//|                                                                    |
//|   - a percentage of the live price, which tracks the instrument's  |
//|     own scale (BTC at six figures and EURUSD at 1.08 land in       |
//|     sensible places without either being special-cased);           |
//|   - a multiple of the live spread, which is the same floor         |
//|     RescueCheckHedgeSl will test the result against. Taking the    |
//|     MAX of the two means this function can no longer hand back a   |
//|     stop its own sibling guard rejects.                            |
//|                                                                    |
//| g_rescueDefaultHedgeSlDistance survives as the last resort for the case |
//| where price and spread are BOTH unreadable, so this always returns |
//| something rather than a zero that would trip the "never without a  |
//| stop loss" check downstream.                                       |
//+------------------------------------------------------------------+

// NOT an input, deliberately -- same rule as every other bound in this file:
// a limit the wire can widen is not a limit. 0.3% sits above ordinary
// intraday noise on every asset class the EA trades without being so wide
// that the hedge is pointless.
const double kRescueFallbackSlPercent = 0.003;

double RescueFallbackHedgeSlDistance(string symbol)
{
   double bid    = SymbolInfoDouble(symbol, SYMBOL_BID);
   double ask    = SymbolInfoDouble(symbol, SYMBOL_ASK);
   double spread = (ask > 0 && bid > 0) ? (ask - bid) : 0;
   double price  = (bid > 0) ? bid : ask;

   double byPercent = (price > 0) ? price * kRescueFallbackSlPercent : 0;
   double bySpread  = (spread > 0) ? spread * InpRescueMinSlSpreadMult : 0;
   double distance  = MathMax(byPercent, bySpread);

   if(distance <= 0)
   {
      LogInfo(StringFormat("BridgeEA: rescue SL fallback on %s could read neither price nor spread; using the flat %.2f",
                  symbol, g_rescueDefaultHedgeSlDistance));
      return g_rescueDefaultHedgeSlDistance;
   }

   int digits = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
   LogInfo(StringFormat("BridgeEA: rescue SL fallback on %s -> %s (%.1f%% of price = %s, %.1fx spread = %s; %s won)",
               symbol, DoubleToString(distance, digits),
               kRescueFallbackSlPercent * 100.0, DoubleToString(byPercent, digits),
               InpRescueMinSlSpreadMult, DoubleToString(bySpread, digits),
               (byPercent >= bySpread) ? "percent" : "spread"));
   return distance;
}

// Symbol-aware default hedge SL distance, used only when the ARM payload
// doesn't supply hedgeSlDistance. Reuses the SAME ATR config (InpChandelierTimeframe
// / InpChandelierATRPeriod / InpChandelierATRMult) that ArmTrailingForDeploy
// then trails this very hedge with, via GetOrCreateATRHandle (BridgeEA.mq5),
// so the initial stop and the trail that manages the hedge afterward are
// scaled off the same volatility measurement instead of two unrelated
// numbers. Falls back to RescueFallbackHedgeSlDistance when ATR isn't ready
// (fresh symbol, insufficient history) -- the same fail-open stance
// RescueCheckMargin takes when it can't compute a number.
double RescueDefaultHedgeSlDistance(string symbol)
{
   int atrHandle = GetOrCreateATRHandle(symbol);
   if(atrHandle == INVALID_HANDLE)
      return RescueFallbackHedgeSlDistance(symbol);

   double atrBuf[];
   ArraySetAsSeries(atrBuf, true);
   if(CopyBuffer(atrHandle, 0, 0, 1, atrBuf) <= 0 || atrBuf[0] <= 0)
      return RescueFallbackHedgeSlDistance(symbol);

   return atrBuf[0] * InpChandelierATRMult;
}

//+------------------------------------------------------------------+
//| Guardrails (see this file's header for what each one defends)     |
//+------------------------------------------------------------------+

// G10
bool RescueCheckAccountMode(string &reason)
{
   if(IsHedgingAccount())
      return true;
   reason = StringFormat("account margin mode is %s, not HEDGING - an opposite-side order here would CLOSE the position, not hedge it",
                          AccountMarginModeName());
   return false;
}

// G8
bool RescueCheckTradingAllowed(string &reason)
{
   if(g_emergencyHalt)
   {
      reason = "the equity kill-switch has tripped";
      return false;
   }
   if(!MQLInfoInteger(MQL_TRADE_ALLOWED) || !TerminalInfoInteger(TERMINAL_TRADE_ALLOWED))
   {
      reason = "AutoTrading is disabled";
      return false;
   }
   return true;
}

// G12 + G11
bool RescueCheckAdoptable(ulong ticket, string &reason)
{
   if(!PositionSelectByTicket(ticket))
   {
      reason = "no such open position";
      return false;
   }
   long magic = (long)PositionGetInteger(POSITION_MAGIC);
   if(IsOurMagic(magic))
   {
      // Narrow carve-out: an app-opened tranche leg (EXECUTE_ORDER A/B/C),
      // explicitly opted in. Every other EA-owned band (grid, Z VWAP,
      // Envelopes, Trend, Profit Cycle, Rescue's own hedge legs, the
      // kill-switch band) falls through to the refusal below regardless of
      // this flag -- see IsTrancheMagic and InpRescueAdoptOwnTranche's own
      // doc comment for why those stay off-limits.
      if(IsTrancheMagic(magic) && InpRescueAdoptOwnTranche)
      {
         // falls through to the remaining checks below (already-rescued,
         // profit-cycle conflict, concurrency ceiling)
      }
      else
      {
         reason = StringFormat(
            "position #%I64u is already managed by this EA (magic %d) - rescuing it would put two systems on one position%s",
            ticket, magic,
            IsTrancheMagic(magic)
               ? " unless \"adopt this EA's own tranche positions\" (InpRescueAdoptOwnTranche) is turned on in its inputs"
               : "");
         return false;
      }
   }
   else if(magic != 0 && !InpRescueAdoptForeignMagic)
   {
      reason = StringFormat("position #%I64u belongs to another EA (magic %d); this EA only rescues its own or hand-opened "
                             "positions unless \"adopt positions from other EAs\" (InpRescueAdoptForeignMagic) is turned on in its inputs",
                             ticket, magic);
      return false;
   }
   if(FindRescueByHostTicket(ticket) >= 0)
   {
      reason = StringFormat("position #%I64u already has a rescue running", ticket);
      return false;
   }
   // The mirror of ProfitCycle.mqh's own rescue check. Both features drive
   // ONE losing ticket and would fight over it: a Profit Cycle shave
   // shrinks the host, which G7 (RescueTrimHedgeToCeiling) reads as the
   // trader having partial-closed by hand and answers by trimming the
   // hedge -- a response to something nobody did.
   if(IsProfitCycleTargetTicket(ticket))
   {
      reason = StringFormat("position #%I64u has a profit cycle running - stop it first", ticket);
      return false;
   }
   if(CountActiveRescues() >= g_rescueMaxConcurrent)
   {
      reason = StringFormat("already running %d rescue(s), the configured maximum", g_rescueMaxConcurrent);
      return false;
   }
   return true;
}

// G1 -- the anti-reversal invariant. `proposed` is the volume about to be
// submitted. Everything is read live; the in-flight amount is inside the
// sum so an async double-submit cannot slip past.
bool RescueCheckHedgeVolume(int ri, double proposed, string &reason)
{
   double step       = SymbolInfoDouble(g_rescues[ri].symbol, SYMBOL_VOLUME_STEP);
   double eps        = (step > 0) ? step * 0.5 : 0.0000001;
   double hostRemain = RescueHostVolume(ri);
   double liveHedge  = RescueHedgeVolume(ri);
   double after      = liveHedge + g_rescues[ri].hedgeInFlight + proposed;

   if(hostRemain <= 0)
   {
      reason = "the host position is gone";
      return false;
   }
   if(proposed <= 0)
   {
      reason = "the proposed hedge volume is zero";
      return false;
   }
   if(after > hostRemain + eps)
   {
      reason = StringFormat("hedging %.2f would take the hedge to %.2f against a host of %.2f - that would leave the pair net-reversed",
                             proposed, after, hostRemain);
      return false;
   }
   return true;
}

// G3
bool RescueCheckHedgeSl(int ri, double entry, double sl, bool hedgeIsBuy, string &reason)
{
   if(sl <= 0)
   {
      reason = "a hedge without a stop loss is never submitted";
      return false;
   }
   // A BUY's stop sits below entry, a SELL's above. hedgeSlDistance is a
   // distance, so this can only fail on a nonsense input, but it is the
   // cheapest possible check against the most expensive possible mistake.
   if(hedgeIsBuy && sl >= entry)
   {
      reason = StringFormat("a BUY hedge's stop (%s) must sit below its entry (%s)",
                             DoubleToString(sl, 5), DoubleToString(entry, 5));
      return false;
   }
   if(!hedgeIsBuy && sl <= entry)
   {
      reason = StringFormat("a SELL hedge's stop (%s) must sit above its entry (%s)",
                             DoubleToString(sl, 5), DoubleToString(entry, 5));
      return false;
   }

   long   stopsLevel = SymbolInfoInteger(g_rescues[ri].symbol, SYMBOL_TRADE_STOPS_LEVEL);
   double point      = SymbolInfoDouble(g_rescues[ri].symbol, SYMBOL_POINT);
   if(stopsLevel > 0 && point > 0 && MathAbs(entry - sl) < stopsLevel * point)
   {
      reason = StringFormat("the stop is inside the broker's minimum stop distance (%d points)", (int)stopsLevel);
      return false;
   }

   // Some symbols (BTCUSDc observed live) report SYMBOL_TRADE_STOPS_LEVEL 0
   // and enforce a real minimum only server-side, so the check above never
   // fires -- that is exactly what let a $15 stop through on a BTCUSDc
   // rescue and into 3 broker-rejected TRADE_RETCODE_INVALID_STOPS (10016)
   // submits before InpRescueMaxFailedSubmits gave up. When there is no
   // published stops level, fall back to requiring the distance be a
   // comfortable multiple of the live spread -- cheap, symbol-agnostic, and
   // catches the same mistake without spending the broker round-trip budget.
   if(stopsLevel <= 0)
   {
      double bid    = SymbolInfoDouble(g_rescues[ri].symbol, SYMBOL_BID);
      double ask    = SymbolInfoDouble(g_rescues[ri].symbol, SYMBOL_ASK);
      double spread = ask - bid;
      if(spread > 0 && MathAbs(entry - sl) < spread * InpRescueMinSlSpreadMult)
      {
         int digits = (int)SymbolInfoInteger(g_rescues[ri].symbol, SYMBOL_DIGITS);
         reason = StringFormat("the stop distance (%s) is under %.1fx the live spread (%s) on %s, which reports no minimum stop distance -- the broker almost certainly enforces one server-side anyway and will likely reject this as INVALID_STOPS",
                                DoubleToString(MathAbs(entry - sl), digits), InpRescueMinSlSpreadMult,
                                DoubleToString(spread, digits), g_rescues[ri].symbol);
         return false;
      }
   }
   return true;
}

// G4
bool RescueCheckCycleBudget(int ri, string &reason)
{
   if(g_rescues[ri].cyclesDone >= g_rescues[ri].maxCycles)
   {
      reason = StringFormat("all %d harvest cycle(s) have been spent", g_rescues[ri].maxCycles);
      return false;
   }
   if(g_rescues[ri].hedgesOpened >= g_rescueMaxHedgesCeiling)
   {
      reason = StringFormat("all %d hedge(s) allowed for one rescue have been opened", g_rescueMaxHedgesCeiling);
      return false;
   }
   return true;
}

// G9
bool RescueCheckMargin(int ri, double volume, bool hedgeIsBuy, double price, string &reason)
{
   double margin = 0;
   ENUM_ORDER_TYPE type = hedgeIsBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   if(!OrderCalcMargin(type, g_rescues[ri].symbol, volume, price, margin))
      return true; // can't compute it -- fail open, same stance the bridge's guards take

   double freeMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
   double allowed    = freeMargin * InpRescueMaxMarginFraction;
   if(margin > allowed)
   {
      reason = StringFormat("the hedge needs %.2f margin but only %.2f of the %.2f free is allowed for it - if free margin runs out mid-rescue the broker stops out the LOSING leg first, which is your position, leaving the hedge naked",
                             margin, allowed, freeMargin);
      return false;
   }
   return true;
}

// G5. Returns a RESCUE_END_* reason, or RESCUE_END_NONE to carry on.
//
// Measured as DETERIORATION SINCE ARM, not as the absolute net. The host is
// adopted precisely because it is already losing -- the header's worked
// example is a BUY sitting at -$200 -- so RescueNetPnl starts at
// baselineNet, which is that -200. Comparing the raw net against the
// shipped 50 default meant every rescue armed on a position down more than
// $50 tripped this on its very first evaluation: the hedge was submitted by
// ARM, then closed again by the abort a tick later, paying the spread twice
// and protecting nothing. What the input exists to bound (see
// InpRescueMaxLossMoney) is how much WORSE the pair gets after the rescue
// starts working it -- the whipsaw case that was observed spending ~14x the
// original loss -- and that is baselineNet minus the current net.
int RescueCheckAbort(int ri)
{
   if(g_emergencyHalt)
      return RESCUE_END_KILL_SWITCH;
   if(g_rescues[ri].abortLossMoney > 0 &&
      (RescueNetPnl(ri) - g_rescues[ri].baselineNet) <= -g_rescues[ri].abortLossMoney)
      return RESCUE_END_LOSS_ABORT;
   return RESCUE_END_NONE;
}

//+------------------------------------------------------------------+
//| Actions                                                           |
//+------------------------------------------------------------------+

// Opens the hedge: opposite side, at most the host's remaining volume, with
// a stop. Every guardrail that can refuse a hedge is checked here, in one
// place, before anything reaches the broker.
bool RescueSubmitHedge(int ri)
{
   string reason = "";

   if(!RescueCheckTradingAllowed(reason) ||
      !RescueCheckAccountMode(reason)    ||
      !RescueCheckCycleBudget(ri, reason))
   {
      LogError(StringFormat("BridgeEA: rescue %s - hedge not opened: %s", g_rescues[ri].rescueId, reason));
      return false;
   }

   // G6: one live hedge at a time, in-flight included.
   if(g_rescues[ri].hedgeTicket != 0 || g_rescues[ri].hedgeInFlight > 0)
      return false;

   string symbol = g_rescues[ri].symbol;
   MqlTick tick;
   if(!SymbolInfoTick(symbol, tick))
   {
      LogError(StringFormat("BridgeEA: rescue %s - hedge not opened: no tick data for %s", g_rescues[ri].rescueId, symbol));
      return false;
   }

   // G2: the side is DERIVED. There is no path here that trades the host's
   // own side, which is what makes averaging down structurally impossible.
   bool hedgeIsBuy = !g_rescues[ri].hostIsBuy;

   double hostRemain = RescueHostVolume(ri);
   double wanted     = NormalizeVolume(symbol, hostRemain * g_rescues[ri].hedgeRatio);

   // ScaleOutAll's broker-minimum fallback is deliberately NOT used here.
   // Rounding a sub-minimum hedge UP to SYMBOL_VOLUME_MIN would breach G1
   // whenever the minimum exceeds what remains of the host, flipping the
   // pair net-reversed -- the precise outcome the ceiling exists to prevent.
   // Refusing to hedge is the correct answer to "this position is too small
   // to hedge".
   double minVol = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);
   if(wanted <= 0 || wanted < minVol)
   {
      LogError(StringFormat("BridgeEA: rescue %s - hedge not opened: %.2f lots is below the broker minimum %.2f for %s, and rounding UP would make the hedge bigger than the position it is protecting",
                          g_rescues[ri].rescueId, wanted, minVol, symbol));
      return false;
   }

   if(!RescueCheckHedgeVolume(ri, wanted, reason))
   {
      LogError(StringFormat("BridgeEA: rescue %s - hedge not opened: %s", g_rescues[ri].rescueId, reason));
      return false;
   }

   double entry = hedgeIsBuy ? tick.ask : tick.bid;
   double slDistance = g_rescues[ri].hedgeSlDistance; // price distance, in the symbol's own quote currency -- not pips
   double sl = NormalizePrice(symbol, hedgeIsBuy ? entry - slDistance : entry + slDistance);

   if(!RescueCheckHedgeSl(ri, entry, sl, hedgeIsBuy, reason) ||
      !RescueCheckMargin(ri, wanted, hedgeIsBuy, entry, reason))
   {
      LogError(StringFormat("BridgeEA: rescue %s - hedge not opened: %s", g_rescues[ri].rescueId, reason));
      return false;
   }

   MqlTradeRequest req;
   MqlTradeResult  res;
   ZeroMemory(req);
   ZeroMemory(res);
   req.action       = TRADE_ACTION_DEAL;
   req.symbol       = symbol;
   req.volume       = wanted;
   req.type         = hedgeIsBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   req.price        = entry;
   req.sl           = sl; // G3: never 0
   req.deviation    = PipsToPoints(symbol, InpSlippagePips);
   req.magic        = (ulong)MagicForRescue(g_rescues[ri].slotIdx);
   req.type_filling = GetFillingMode(symbol);
   string tag       = StringFormat("Rescue-%d", g_rescues[ri].slotIdx);
   req.comment      = StringSubstr(tag, 0, MathMin(31, StringLen(tag)));

   // Reserve against the ceiling BEFORE sending: if the fill beats
   // OrderSendAsync's return, G1 is already defending the reserved amount.
   g_rescues[ri].hedgeInFlight = wanted;
   g_rescues[ri].submitTick    = GetTickCount();
   g_rescues[ri].state         = RESCUE_HEDGE_PENDING;

   RecordPendingEntrySubmit((long)req.magic, GetTickCount());

   if(!OrderSendAsync(req, res))
   {
      g_rescues[ri].hedgeInFlight = 0;
      g_rescues[ri].state         = RESCUE_ARMED;
      g_rescues[ri].failedSubmits++;
      LogError(StringFormat("BridgeEA: rescue %s - hedge submit FAILED, err=%d retcode=%d (%d/%d)",
                          g_rescues[ri].rescueId, GetLastError(), res.retcode,
                          g_rescues[ri].failedSubmits, InpRescueMaxFailedSubmits));
      // Mirrors the ceiling check in RescueHedgeUpdate's submit-timeout
      // branch. Without it, a synchronous OrderSendAsync failure (e.g. a
      // broker-rejected stop, retcode 10016) never trips
      // InpRescueMaxFailedSubmits: RescueEvaluate keeps calling back into
      // this function every tick while ARMED with hedgesOpened == 0, so the
      // same rejected request gets resubmitted indefinitely instead of
      // stopping after InpRescueMaxFailedSubmits attempts.
      if(g_rescues[ri].failedSubmits >= InpRescueMaxFailedSubmits)
         RescueBeginClose(ri, RESCUE_END_SUBMIT_FAILED, false);
      return false;
   }

   g_rescues[ri].hedgesOpened++;
   LogInfo(StringFormat("BridgeEA: rescue %s - hedging %.2f %s %s against #%I64u, stop %s (host floating %.2f)",
               g_rescues[ri].rescueId, wanted, hedgeIsBuy ? "BUY" : "SELL", symbol,
               g_rescues[ri].hostTicket,
               DoubleToString(sl, (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS)),
               RescueHostFloating(ri)));
   return true;
}

// Closes the live hedge in full. Used by the exit, the abort and the trim.
bool RescueCloseHedge(int ri)
{
   if(g_rescues[ri].hedgeTicket == 0)
      return false;
   string reason = "";
   return ReducePositionByTicket(g_rescues[ri].hedgeTicket, 100.0, "RESCUE hedge close", reason);
}

// Banks the hedge because the give-back ratchet fired -- a HARVEST, not a
// flatten. Deliberately the same close call as RescueCloseHedge rather than
// a second close path: the slot is RESCUE_HEDGE_OPEN and not RESCUE_CLOSING,
// so HandleRescueDealTransaction's existing `closing` test is false and the
// deal is banked and counted as a cycle by the code that already does that.
// Inventing a parallel banking path here is how the two would drift.
bool RescueHarvestHedge(int ri)
{
   if(g_rescues[ri].hedgeTicket == 0)
      return false;
   LogInfo(StringFormat("BridgeEA: rescue %s - harvesting the hedge: %.2f floating, down from a %.2f peak (give-back %.1f%%, floor %.2f)",
               g_rescues[ri].rescueId, RescueHedgeFloating(ri), g_rescues[ri].hedgePeakProfit,
               g_rescues[ri].harvestGiveBackPct, g_rescues[ri].harvestMoney));
   string reason = "";
   return ReducePositionByTicket(g_rescues[ri].hedgeTicket, 100.0, "RESCUE harvest", reason);
}

// G7's remedy: the trader partial-closed the host by hand and the hedge is
// now bigger than what it protects, i.e. the pair is net-reversed by an act
// that wasn't ours. Trim the hedge back to the host's remaining size.
bool RescueTrimHedgeToCeiling(int ri)
{
   double hostRemain = RescueHostVolume(ri);
   double liveHedge  = RescueHedgeVolume(ri);
   if(liveHedge <= 0)
      return false;

   double step = SymbolInfoDouble(g_rescues[ri].symbol, SYMBOL_VOLUME_STEP);
   double eps  = (step > 0) ? step * 0.5 : 0.0000001;
   if(liveHedge <= hostRemain + eps)
      return false; // within the ceiling, nothing to do

   double excess  = liveHedge - hostRemain;
   double percent = (excess / liveHedge) * 100.0;
   LogInfo(StringFormat("BridgeEA: rescue %s - host shrank to %.2f but the hedge is %.2f; trimming %.1f%% off the hedge so the pair is not left net-reversed",
               g_rescues[ri].rescueId, hostRemain, liveHedge, percent));
   string reason = "";
   return ReducePositionByTicket(g_rescues[ri].hedgeTicket, percent, "RESCUE hedge trim", reason);
}

//+------------------------------------------------------------------+
//| THE OWNERSHIP EXCEPTIONS.                                          |
//|                                                                    |
//| The only two functions in this codebase that close a position the  |
//| EA does not own: RescueCloseHost below, and RescueShaveHost after  |
//| it. Both live here, together, because this file's header says a    |
//| second such path "belongs here, beside this comment, with its own  |
//| gates -- not scattered".                                           |
//|                                                                    |
//| Every gate is asserted INSIDE the function rather than trusted to  |
//| the caller, so neither can be made unsafe by a future call site.   |
//| Adoption is what makes both legitimate -- the trader named this    |
//| ticket and asked for it. See mt5_ea/README.md's ownership          |
//| paragraph.                                                         |
//|                                                                    |
//|   RescueCloseHost   full close, and only while already flattening. |
//|   RescueShaveHost   partial close, and only while NO hedge is live.|
//+------------------------------------------------------------------+
bool RescueCloseHost(int ri, ulong ticket)
{
   if(ticket != g_rescues[ri].hostTicket)
   {
      LogWarn(StringFormat("BridgeEA: rescue %s - REFUSED to close #%I64u: it is not this rescue's adopted host (#%I64u)",
                          g_rescues[ri].rescueId, ticket, g_rescues[ri].hostTicket));
      return false;
   }
   if(g_rescues[ri].state != RESCUE_CLOSING)
   {
      LogWarn(StringFormat("BridgeEA: rescue %s - REFUSED to close host #%I64u: the rescue is not in its closing phase",
                          g_rescues[ri].rescueId, ticket));
      return false;
   }
   string reason = "";
   return ReducePositionByTicket(ticket, 100.0, "RESCUE host close", reason);
}

//+------------------------------------------------------------------+
//| THE SECOND OWNERSHIP EXCEPTION: a PARTIAL close of the adopted     |
//| host, funded by profit the hedge already banked.                   |
//|                                                                    |
//| This is the only thing in the feature that makes the position      |
//| smaller rather than merely frozen. It also REALIZES a proportional |
//| slice of the loss, which is why it is opt-in and why every caller  |
//| is expected to have said so to the trader first.                   |
//|                                                                    |
//| The gates, all asserted here:                                      |
//|                                                                    |
//|   1. deleveraging is enabled for THIS rescue (snapshotted at ARM). |
//|   2. the ticket is exactly this slot's adopted host.               |
//|   3. the slot is RESCUE_ARMED -- not CLOSING, not HEDGE_OPEN.      |
//|   4. no hedge is live and none is in flight.                       |
//|   5. the volume is positive and no larger than the host.           |
//|                                                                    |
//| Gates 3 and 4 are what keep this clear of G1 and G7 entirely.      |
//| Shaving only while unhedged means shrinking the host can never     |
//| leave a hedge larger than what it protects, so the pair cannot be  |
//| net-reversed by this path and RescueTrimHedgeToCeiling has nothing |
//| to react to. Shaving mid-freeze would need the hedge trimmed in    |
//| the same breath, and any gap between the two closes is a window    |
//| where the pair is reversed -- so this simply never opens it.       |
//|                                                                    |
//| ReducePositionByVolume, not ReducePositionByTicket: the explicit-  |
//| lots variant deliberately refuses to round a sub-minimum close UP  |
//| to SYMBOL_VOLUME_MIN, and its own header gives this exact case as  |
//| the reason -- a cash-derived shave that rounds to nothing means    |
//| the cash genuinely does not buy a lot step yet, and closing the    |
//| minimum anyway would realize more loss than the harvest funded.    |
//+------------------------------------------------------------------+
bool RescueShaveHost(int ri, double volume)
{
   if(!g_rescues[ri].deleverageEnabled)
   {
      LogWarn(StringFormat("BridgeEA: rescue %s - REFUSED to shave host #%I64u: deleveraging is not enabled for this rescue",
                          g_rescues[ri].rescueId, g_rescues[ri].hostTicket));
      return false;
   }
   if(g_rescues[ri].state != RESCUE_ARMED)
   {
      LogWarn(StringFormat("BridgeEA: rescue %s - REFUSED to shave host #%I64u: the rescue is %s, and the host is only ever shaved while unhedged",
                          g_rescues[ri].rescueId, g_rescues[ri].hostTicket,
                          RescueStateName(g_rescues[ri].state)));
      return false;
   }
   if(g_rescues[ri].hedgeTicket != 0 || g_rescues[ri].hedgeInFlight > 0)
   {
      LogWarn(StringFormat("BridgeEA: rescue %s - REFUSED to shave host #%I64u: a hedge is live or in flight, and shrinking the host under it would leave the pair net-reversed",
                          g_rescues[ri].rescueId, g_rescues[ri].hostTicket));
      return false;
   }

   double hostRemain = RescueHostVolume(ri);
   if(volume <= 0 || hostRemain <= 0 || volume > hostRemain)
   {
      LogWarn(StringFormat("BridgeEA: rescue %s - REFUSED to shave %.2f lots off host #%I64u, which holds %.2f",
                          g_rescues[ri].rescueId, volume, g_rescues[ri].hostTicket, hostRemain));
      return false;
   }

   return ReducePositionByVolume(g_rescues[ri].hostTicket, volume, "RESCUE shave");
}

//+------------------------------------------------------------------+
//| Spends banked harvest profit retiring host volume.                 |
//|                                                                    |
//| The arithmetic is ProfitCycle.mqh's, deliberately -- that feature  |
//| solves exactly this problem (convert realized cash into a smaller  |
//| loser) and has already found both of the edge rules below the hard |
//| way. Keeping the two in the same shape is what stops them drifting.|
//|                                                                    |
//|   shave = hostVolume * cash / floatingLoss                         |
//|                                                                    |
//| i.e. buy back exactly the fraction of the position the cash can    |
//| pay for at the loss it is currently carrying.                      |
//+------------------------------------------------------------------+
void RescueDeleverageUpdate(int ri)
{
   if(!g_rescues[ri].deleverageEnabled)
      return;
   if(g_rescues[ri].creditBufferCash <= 0)
      return;
   if(g_rescues[ri].state != RESCUE_ARMED)
      return; // gate 3, checked early so the common case costs nothing
   if(g_rescues[ri].hedgeTicket != 0 || g_rescues[ri].hedgeInFlight > 0)
      return;
   if(g_rescues[ri].shaveInFlight > 0)
      return; // a shave is already out; RescueHostVolume is stale until it settles

   string symbol = g_rescues[ri].symbol;
   double cash   = g_rescues[ri].creditBufferCash;

   double hostVolume  = RescueHostVolume(ri);
   if(hostVolume <= 0)
      return; // the host is gone; RescueEvaluate's G7 pass handles that

   // Positive when the host is losing, which is the only time there is
   // anything to amortize.
   double floatingLoss = -RescueHostFloating(ri);
   if(floatingLoss <= 0)
   {
      // The position has swung into profit. Hold the cash rather than
      // closing a winner nobody asked us to close -- same answer
      // ProfitCycle gives to the same situation.
      return;
   }

   double minVol   = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);
   double rawVolume = hostVolume * cash / floatingLoss;
   double shaveVol  = NormalizeVolume(symbol, rawVolume);

   // FINAL-CLOSE RULE. A position never reaches 0.00 lots -- it closes and
   // vanishes. Without this the last sub-minimum remainder is unshaveable
   // forever and the rescue rides a stub it can never clear. Gated on the
   // cash actually covering that remainder's whole share of the loss, so it
   // never realizes more than the harvests funded.
   if(hostVolume <= minVol + 1e-8 && rawVolume >= hostVolume - 1e-8)
   {
      LogInfo(StringFormat("BridgeEA: rescue %s - %.2f banked covers the last %.2f lots of #%I64u; retiring the remainder",
                  g_rescues[ri].rescueId, cash, hostVolume, g_rescues[ri].hostTicket));
      // Reserve before sending, exactly as RescueSubmitHedge reserves
      // hedgeInFlight: if the fill beats the return, the guard above is
      // already defending against a second submit.
      g_rescues[ri].shaveInFlight   = hostVolume;
      g_rescues[ri].shaveSubmitTick = GetTickCount();
      if(RescueShaveHost(ri, hostVolume))
      {
         g_rescues[ri].totalShavedVolume += hostVolume;
         g_rescues[ri].totalLossRealized += floatingLoss;
         g_rescues[ri].creditBufferCash   = MathMax(0.0, cash - floatingLoss);
      }
      else
      {
         g_rescues[ri].shaveInFlight = 0;
      }
      return;
   }

   // BUFFER RULE. NormalizeVolume returns 0 below SYMBOL_VOLUME_MIN, and
   // rounding UP would realize more loss than this harvest paid for. Keep
   // the cash and wait for the next one.
   if(shaveVol <= 0)
   {
      LogInfo(StringFormat("BridgeEA: rescue %s - %.2f banked buys %.4f lots of #%I64u, under the %.2f minimum; holding it (buffer %.2f)",
                  g_rescues[ri].rescueId, cash, rawVolume, g_rescues[ri].hostTicket, minVol, cash));
      return;
   }

   // What this shave really converts. Always <= cash, because NormalizeVolume
   // only ever rounds DOWN -- and the difference stays in the buffer rather
   // than being discarded, or the rounding remainder would leak away a little
   // on every single shave.
   double lossRealized = floatingLoss * shaveVol / hostVolume;

   g_rescues[ri].shaveInFlight   = shaveVol;
   g_rescues[ri].shaveSubmitTick = GetTickCount();
   if(!RescueShaveHost(ri, shaveVol))
   {
      // The submit failed; the cash is still ours to spend next pass.
      g_rescues[ri].shaveInFlight = 0;
      return;
   }

   g_rescues[ri].totalShavedVolume += shaveVol;
   g_rescues[ri].totalLossRealized += lossRealized;
   g_rescues[ri].creditBufferCash   = MathMax(0.0, cash - lossRealized);

   LogInfo(StringFormat("BridgeEA: rescue %s - %.2f banked retires %.2f of #%I64u's %.2f lots (floating loss %.2f), realizing %.2f; buffer now %.2f, %.2f lots retired in total",
               g_rescues[ri].rescueId, cash, shaveVol, g_rescues[ri].hostTicket, hostVolume,
               floatingLoss, lossRealized, g_rescues[ri].creditBufferCash,
               g_rescues[ri].totalShavedVolume));
}

string RescueEndReasonName(int reason)
{
   switch(reason)
   {
      case RESCUE_END_TARGET:        return "TARGET_REACHED";
      case RESCUE_END_LOSS_ABORT:    return "LOSS_LIMIT";
      case RESCUE_END_HOST_VANISHED: return "HOST_CLOSED";
      case RESCUE_END_HOST_MUTATED:  return "HOST_CHANGED";
      case RESCUE_END_SUBMIT_FAILED: return "SUBMIT_FAILED";
      case RESCUE_END_CLOSE_TIMEOUT: return "CLOSE_TIMEOUT";
      case RESCUE_END_KILL_SWITCH:   return "KILL_SWITCH";
      case RESCUE_END_USER:          return "USER";
      case RESCUE_END_BUDGET_SPENT:  return "BUDGET_SPENT";
   }
   return "NONE";
}

// Begins the flatten. `closeHost` distinguishes the two very different
// endings: reaching the target means the trader wanted out of BOTH sides,
// while an abort means the rescue failed -- and force-closing their position
// at the worst possible moment, uninstructed, is a bigger sin than restoring
// the pre-rescue state and handing it back.
void RescueBeginClose(int ri, int reason, bool closeHost)
{
   if(g_rescues[ri].state == RESCUE_CLOSING)
      return;

   g_rescues[ri].state          = RESCUE_CLOSING;
   g_rescues[ri].endReason      = reason;
   g_rescues[ri].closeStartedAt = TimeCurrent();

   LogInfo(StringFormat("BridgeEA: rescue %s - closing on %s: banked %.2f, host floating %.2f, hedge floating %.2f, net %.2f (started at %.2f) after %d cycle(s)",
               g_rescues[ri].rescueId, RescueEndReasonName(reason),
               g_rescues[ri].realizedHedgePnl, RescueHostFloating(ri), RescueHedgeFloating(ri),
               RescueNetPnl(ri), g_rescues[ri].baselineNet, g_rescues[ri].cyclesDone));

   if(g_rescues[ri].hedgeTicket != 0)
      RescueCloseHedge(ri);
   if(closeHost)
      RescueCloseHost(ri, g_rescues[ri].hostTicket);
}

void RescueFinish(int ri, ENUM_RESCUE_STATE finalState)
{
   ulong hostTicket    = g_rescues[ri].hostTicket;
   g_rescues[ri].state  = finalState;
   g_rescues[ri].active = false;
   LogInfo(StringFormat("BridgeEA: rescue %s ENDED (%s) - %s %.2f against a starting %.2f, over %d cycle(s) and %d hedge(s)",
               g_rescues[ri].rescueId,
               finalState == RESCUE_DONE ? "completed" : "aborted",
               RescueEndReasonName(g_rescues[ri].endReason),
               g_rescues[ri].realizedHedgePnl,
               g_rescues[ri].baselineNet,
               g_rescues[ri].cyclesDone,
               g_rescues[ri].hedgesOpened));
   SendRescueStatus();
   SendRescueEnded(ri);

   // The host may have been a tranche leg FIBL and GlobalBreakevenManager
   // skipped while this rescue was active (InpRescueAdoptOwnTranche). Give
   // it an immediate chance to catch up instead of waiting for the next
   // natural TP1/threshold trigger, which may never come again for FIBL
   // (it only ever fires once per group). Both calls are safe no-ops for a
   // hand-opened/foreign host: ArmFIBL only touches this ticket if it's
   // still a tracked tranche leg (FindTrancheByTicket returns -1
   // otherwise), and ForceRearm just clears a latch that Update() re-checks
   // on its own on the next OnTimer pass.
   int ti = FindTrancheByTicket(hostTicket);
   if(ti >= 0)
      ArmFIBL(g_tranches[ti].groupId);
   g_globalBE.ForceRearm();
}

//+------------------------------------------------------------------+
//| Detection, shared by the OnTick and OnTimer callers.               |
//| Pure measurement plus one-shot transitions -- no retries here.     |
//+------------------------------------------------------------------+
void RescueEvaluate(int ri)
{
   if(!g_rescues[ri].active)
      return;
   if(g_rescues[ri].state == RESCUE_CLOSING ||
      g_rescues[ri].state == RESCUE_DONE    ||
      g_rescues[ri].state == RESCUE_ABORTED)
      return;

   // G7: is the host still the position we adopted?
   if(!PositionSelectByTicket(g_rescues[ri].hostTicket))
   {
      // The trader closed it in the terminal, or it stopped out. The hedge
      // is now naked and must not be left running.
      LogWarn(StringFormat("BridgeEA: rescue %s - host #%I64u is gone; flattening the hedge so it is not left running alone",
                  g_rescues[ri].rescueId, g_rescues[ri].hostTicket));
      RescueBeginClose(ri, RESCUE_END_HOST_VANISHED, false);
      return;
   }
   bool nowIsBuy = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
   if(nowIsBuy != g_rescues[ri].hostIsBuy ||
      PositionGetString(POSITION_SYMBOL) != g_rescues[ri].symbol)
   {
      // Ticket reuse, or a netting-mode merge flipped it. Either way this is
      // no longer the position the trader pointed at.
      LogWarn(StringFormat("BridgeEA: rescue %s - host #%I64u is no longer the position that was adopted (side or symbol changed); unwinding",
                  g_rescues[ri].rescueId, g_rescues[ri].hostTicket));
      RescueBeginClose(ri, RESCUE_END_HOST_MUTATED, false);
      return;
   }

   // G5. Reads the slot's abortLossMoney, snapshotted at ARM -- a later
   // SET_EA_CONFIG never tightens an abort onto a running rescue, because
   // that would close both its legs.
   int abortReason = RescueCheckAbort(ri);
   if(abortReason != RESCUE_END_NONE)
   {
      RescueBeginClose(ri, abortReason, false);
      return;
   }

   // G7's remedy: a hand partial-close of the host can leave the hedge over
   // the ceiling. Fix it the moment it is seen, don't merely log it.
   if(g_rescues[ri].hedgeTicket != 0)
      RescueTrimHedgeToCeiling(ri);

   double net = RescueNetPnl(ri);

   // Exit: the whole point. Everything banked plus everything floating has
   // reached the target (0 = flat), so take both sides off.
   if(net >= g_rescues[ri].netTargetMoney)
   {
      RescueBeginClose(ri, RESCUE_END_TARGET, true);
      return;
   }

   if(g_rescues[ri].state == RESCUE_HEDGE_OPEN)
   {
      // TWO harvest timings, outer and inner, deliberately both.
      //
      // The OUTER one is the Chandelier trail armed on this rescue's id: as
      // the hedge profits the stop follows it, and a bounce takes it out.
      // That is what lets a one-way move keep running, and it stays exactly
      // as it was.
      //
      // The INNER one is this ratchet. The trail is H1 ATR(22) x 3.0 below
      // the 22-bar extreme -- on gold that is $15-25 of give-back on every
      // single cycle, which is a tax the recovery cannot afford and the
      // reason harvestMoney existed as a setting for several releases while
      // nothing read it. Once the leg has cleared the trader's harvest
      // floor, a give-back of harvestGiveBackPct off its own peak banks it
      // rather than waiting for a stop that sits a full ATR multiple away.
      //
      // Shape and the reason for each part are the grid's
      // GridCycleExitCheck: peak, percentage, and an arm-level FLOOR.
      double hedgeFloat = RescueHedgeFloating(ri);
      if(hedgeFloat > g_rescues[ri].hedgePeakProfit)
         g_rescues[ri].hedgePeakProfit = hedgeFloat;

      // Both zeroes mean "leave the trail as the only timing", which is the
      // pre-ratchet behaviour, byte for byte.
      if(g_rescues[ri].harvestMoney <= 0 || g_rescues[ri].harvestGiveBackPct <= 0)
         return;

      if(!g_rescues[ri].harvestArmed && g_rescues[ri].hedgePeakProfit >= g_rescues[ri].harvestMoney)
      {
         g_rescues[ri].harvestArmed = true;
         LogInfo(StringFormat("BridgeEA: rescue %s - hedge cleared the %.2f harvest floor (peak %.2f); a %.1f%% give-back now banks it",
                     g_rescues[ri].rescueId, g_rescues[ri].harvestMoney,
                     g_rescues[ri].hedgePeakProfit, g_rescues[ri].harvestGiveBackPct));
      }
      if(!g_rescues[ri].harvestArmed)
         return;

      double giveBack = g_rescues[ri].hedgePeakProfit * (g_rescues[ri].harvestGiveBackPct / 100.0);
      if(g_rescues[ri].hedgePeakProfit - hedgeFloat < giveBack)
         return;

      // THE FLOOR. Without it a hedge that peaked at 80 banks at 52 on a 35%
      // give-back even though the trader asked to bank no less than 25 --
      // the ratchet would hand back more than the number it was armed on.
      // The one-shot log mirrors the grid's giveBackFloorLogged: this
      // condition can hold for thousands of ticks.
      if(hedgeFloat < g_rescues[ri].harvestMoney)
      {
         if(!g_rescues[ri].harvestFloorLogged)
         {
            g_rescues[ri].harvestFloorLogged = true;
            LogInfo(StringFormat("BridgeEA: rescue %s - hedge gave back %.1f%% of its %.2f peak but is at %.2f, under the %.2f floor; holding for the trail rather than banking less than asked",
                        g_rescues[ri].rescueId, g_rescues[ri].harvestGiveBackPct,
                        g_rescues[ri].hedgePeakProfit, hedgeFloat, g_rescues[ri].harvestMoney));
         }
         return;
      }

      RescueHarvestHedge(ri);
      return;
   }

   if(g_rescues[ri].state == RESCUE_ARMED)
   {
      // Unhedged is the only safe moment to spend banked cash retiring host
      // volume -- see RescueShaveHost's gates. Done BEFORE the re-hedge
      // decision below so it is the smaller host that gets re-hedged, which
      // is the whole point: less exposure, less margin, less carry.
      RescueDeleverageUpdate(ri);

      // ...and if a shave IS out, do not re-hedge in the same pass. The
      // shave went out through OrderSendAsync, so RescueHostVolume still
      // reports the pre-shave size: sizing a hedge off it would open a leg
      // larger than the host is about to become, leaving the pair
      // net-reversed the instant the shave lands. G1 cannot catch this on
      // its own, because it reads the same stale volume. Waiting a pass
      // costs nothing -- the re-hedge distance is still there next tick.
      if(g_rescues[ri].shaveInFlight > 0)
         return;

      // Re-hedge: unhedged, and price has moved back against the host far
      // enough to be worth freezing again.
      if(g_rescues[ri].hedgesOpened == 0)
      {
         RescueSubmitHedge(ri);
         return;
      }

      string budgetReason = "";
      if(!RescueCheckCycleBudget(ri, budgetReason))
         return; // budget spent; the rescue simply rides on to the target or the trader's abort

      MqlTick tick;
      if(!SymbolInfoTick(g_rescues[ri].symbol, tick))
         return;
      double price     = g_rescues[ri].hostIsBuy ? tick.bid : tick.ask;
      // The slot's snapshot, not the live global: see RescueSlot.rehedgeDistance.
      double rehedgeAt = g_rescues[ri].rehedgeDistance;
      double moved     = g_rescues[ri].hostIsBuy
                            ? (g_rescues[ri].lastHedgeExitPrice - price)  // host is long: down is against it
                            : (price - g_rescues[ri].lastHedgeExitPrice); // host is short: up is against it
      if(g_rescues[ri].lastHedgeExitPrice > 0 && moved >= rehedgeAt)
         RescueSubmitHedge(ri);
   }
}

//+------------------------------------------------------------------+
//| OnTick: detection only, and only for the attached chart symbol.    |
//| Same split GridProfitFastUpdate uses -- a threshold crossing on    |
//| gold must not be noticed a timer tick late, but the retry loops    |
//| below must never run at tick rate.                                 |
//+------------------------------------------------------------------+
void RescueHedgeFastUpdate()
{
   for(int i = 0; i < ArraySize(g_rescues); i++)
   {
      if(!g_rescues[i].active)
         continue;
      if(g_rescues[i].symbol != _Symbol)
         continue; // other symbols are covered at timer cadence
      RescueEvaluate(i);
   }
}

//+------------------------------------------------------------------+
//| OnTimer: settlement. Submit timeouts, close retries, terminal      |
//| resync, and detection for rescues on other symbols.                |
//+------------------------------------------------------------------+
void RescueHedgeUpdate()
{
   for(int i = 0; i < ArraySize(g_rescues); i++)
   {
      if(!g_rescues[i].active)
         continue;

      // Self-healing: MT5 drops OnTradeTransaction events under load, so
      // reconcile the hedge against what the terminal actually holds before
      // anything is judged. Combined with the live volume reads in G1, a
      // lost event degrades reporting but never the safety ceiling.
      RescueResyncFromTerminal(i);

      // Same self-healing for a shave reservation. RescueNoticeHostDeal
      // clears it on the settling deal; this is the give-up for when that
      // event never arrives, and it only ever re-allows a FUTURE shave --
      // the volume and P&L are read live from the terminal on the next pass
      // regardless, so a stranded reservation costs progress, never safety.
      if(g_rescues[i].shaveInFlight > 0 &&
         GetTickCount() - g_rescues[i].shaveSubmitTick > (uint)InpRescueSubmitTimeoutMs)
      {
         LogWarn(StringFormat("BridgeEA: rescue %s - no settlement for the %.2f lot shave after %dms; releasing the reservation and re-reading the host",
                             g_rescues[i].rescueId, g_rescues[i].shaveInFlight, InpRescueSubmitTimeoutMs));
         g_rescues[i].shaveInFlight = 0;
      }

      if(g_rescues[i].state == RESCUE_CLOSING)
      {
         bool hedgeGone = (g_rescues[i].hedgeTicket == 0) || !PositionSelectByTicket(g_rescues[i].hedgeTicket);
         bool hostGone  = !PositionSelectByTicket(g_rescues[i].hostTicket);
         bool wantHostGone = (g_rescues[i].endReason == RESCUE_END_TARGET);

         if(hedgeGone && (hostGone || !wantHostGone))
         {
            RescueFinish(i, g_rescues[i].endReason == RESCUE_END_TARGET ? RESCUE_DONE : RESCUE_ABORTED);
            continue;
         }

         if(TimeCurrent() - g_rescues[i].closeStartedAt > InpRescueCloseTimeoutSec)
         {
            // Never loop forever against a rejecting broker -- the same
            // stance InpGridCycleCloseTimeoutSec takes on the grid's
            // cycle-close retry. Stop, say so loudly, hand back what's left.
            LogError(StringFormat("BridgeEA: rescue %s - GIVING UP on the flatten after %ds; hedge %s, host %s. Close whatever is left by hand.",
                                g_rescues[i].rescueId, InpRescueCloseTimeoutSec,
                                hedgeGone ? "gone" : "STILL OPEN",
                                hostGone ? "gone" : "still open"));
            g_rescues[i].endReason = RESCUE_END_CLOSE_TIMEOUT;
            RescueFinish(i, RESCUE_ABORTED);
            continue;
         }

         // Retry whatever hasn't settled, at timer cadence.
         if(!hedgeGone)
            RescueCloseHedge(i);
         if(wantHostGone && !hostGone)
            RescueCloseHost(i, g_rescues[i].hostTicket);
         continue;
      }

      if(g_rescues[i].state == RESCUE_HEDGE_PENDING)
      {
         if(GetTickCount() - g_rescues[i].submitTick > (uint)InpRescueSubmitTimeoutMs)
         {
            // The timeout is a GIVE-UP, never a confirmation. RescueResync
            // above already adopted the position if one exists; reaching here
            // means it does not.
            g_rescues[i].hedgeInFlight = 0;
            g_rescues[i].state         = RESCUE_ARMED;
            g_rescues[i].failedSubmits++;
            LogError(StringFormat("BridgeEA: rescue %s - no fill confirmation after %dms (%d/%d failed submits)",
                                g_rescues[i].rescueId, InpRescueSubmitTimeoutMs,
                                g_rescues[i].failedSubmits, InpRescueMaxFailedSubmits));
            if(g_rescues[i].failedSubmits >= InpRescueMaxFailedSubmits)
               RescueBeginClose(i, RESCUE_END_SUBMIT_FAILED, false);
         }
         continue;
      }

      // Rescues on a symbol other than the attached chart's don't get
      // OnTick coverage, so they are evaluated here instead.
      if(g_rescues[i].symbol != _Symbol)
         RescueEvaluate(i);
   }
}

//+------------------------------------------------------------------+
//| Reconciles a slot's hedge against what the terminal actually holds.|
//| Runs every timer pass regardless of state, so a dropped            |
//| OnTradeTransaction cannot strand the machine.                      |
//+------------------------------------------------------------------+
void RescueResyncFromTerminal(int ri)
{
   long   wantMagic  = MagicForRescue(g_rescues[ri].slotIdx);
   ulong  foundTicket = 0;

   for(int p = PositionsTotal() - 1; p >= 0; p--)
   {
      ulong ticket = PositionGetTicket(p);
      if(ticket == 0 || !PositionSelectByTicket(ticket))
         continue;
      if((long)PositionGetInteger(POSITION_MAGIC) != wantMagic)
         continue;
      foundTicket = ticket;
      break;
   }

   if(foundTicket != 0)
   {
      if(g_rescues[ri].hedgeTicket != foundTicket)
      {
         g_rescues[ri].hedgeTicket = foundTicket;
         LogInfo(StringFormat("BridgeEA: rescue %s - adopted hedge #%I64u found on the terminal (fill confirmation was missed)",
                     g_rescues[ri].rescueId, foundTicket));
      }
      g_rescues[ri].hedgeInFlight = 0;
      if(g_rescues[ri].state == RESCUE_HEDGE_PENDING)
      {
         g_rescues[ri].state = RESCUE_HEDGE_OPEN;
         // Same reset as the DEAL_ENTRY_IN path below -- this branch exists
         // precisely because that one's event was dropped, so it has to do
         // everything that one does.
         g_rescues[ri].hedgePeakProfit    = 0;
         g_rescues[ri].harvestArmed       = false;
         g_rescues[ri].harvestFloorLogged = false;
         ArmTrailingForDeploy(g_rescues[ri].rescueId);
      }
   }
   else if(g_rescues[ri].hedgeTicket != 0)
   {
      // The hedge is gone from the terminal but we still hold a ticket for
      // it. The banking happens in OnTradeTransaction (which knows the deal's
      // realized P&L); here we only correct the bookkeeping.
      g_rescues[ri].hedgeTicket = 0;
      if(g_rescues[ri].state == RESCUE_HEDGE_OPEN)
         g_rescues[ri].state = RESCUE_ARMED;
   }
}

//+------------------------------------------------------------------+
//| Fill/close confirmation. THE source of truth for a transition --   |
//| never `!OrderSelect(...)`, which cannot tell a cancel from a fill  |
//| (the bug GridResizeQueueUpdate has).                               |
//+------------------------------------------------------------------+
void HandleRescueDealTransaction(long magic, ulong dealTicket)
{
   int slotIdx = ParseRescueSlotIdx(magic);
   int ri = FindRescueBySlotIdx(slotIdx);
   if(ri < 0)
      return;

   if(!HistoryDealSelect(dealTicket))
      return;

   ENUM_DEAL_ENTRY entry = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
   ulong positionId      = (ulong)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);

   if(entry == DEAL_ENTRY_IN)
   {
      g_rescues[ri].hedgeTicket   = positionId;
      g_rescues[ri].hedgeInFlight = 0;
      g_rescues[ri].failedSubmits = 0;
      // A fill landing AFTER the rescue already began closing (an abort or a
      // FLATTEN_* command raced the async submit) must not bounce the state
      // machine back to HEDGE_OPEN: that overwrote the endReason, dropped the
      // close's place, and left RescueBeginClose's hedge close -- which found
      // hedgeTicket == 0 at the time -- never re-issued. Stay CLOSING and
      // close the leg that just arrived; RescueHedgeUpdate's retry loop
      // finishes the teardown as it would for any other straggler.
      if(g_rescues[ri].state == RESCUE_CLOSING)
      {
         LogInfo(StringFormat("BridgeEA: rescue %s - hedge #%I64u filled after the close began; closing it straight away",
                     g_rescues[ri].rescueId, positionId));
         RescueCloseHedge(ri);
         SendRescueStatus();
         return;
      }
      g_rescues[ri].state         = RESCUE_HEDGE_OPEN;
      // Per-HEDGE, not per-rescue: the ratchet trails this leg's own peak,
      // so carrying the last leg's high-water mark across would arm the new
      // one on profit it never made.
      g_rescues[ri].hedgePeakProfit    = 0;
      g_rescues[ri].harvestArmed       = false;
      g_rescues[ri].harvestFloorLogged = false;
      // The Chandelier trail stays the OUTER harvest timing, as it always
      // was: as the hedge profits its stop follows, and a bounce banks it.
      // Keyed by rescueId, which ResolveOrderIdForMagic returns for this
      // magic band. RescueEvaluate's ratchet is the inner one.
      ArmTrailingForDeploy(g_rescues[ri].rescueId);
      LogInfo(StringFormat("BridgeEA: rescue %s - hedge #%I64u is open; the pair is frozen at %.2f",
                  g_rescues[ri].rescueId, positionId, RescueNetPnl(ri)));
      SendRescueStatus();
      return;
   }

   if(entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY)
   {
      double cost   = HistoryDealGetDouble(dealTicket, DEAL_COMMISSION)
                    + HistoryDealGetDouble(dealTicket, DEAL_SWAP);
      double banked = HistoryDealGetDouble(dealTicket, DEAL_PROFIT) + cost;
      g_rescues[ri].realizedHedgePnl  += banked;
      g_rescues[ri].realizedHedgeCost += cost;
      g_rescues[ri].lastHedgeExitPrice = HistoryDealGetDouble(dealTicket, DEAL_PRICE);

      bool closing = (g_rescues[ri].state == RESCUE_CLOSING);

      bool stillOpen = PositionSelectByTicket(positionId);
      if(!stillOpen)
      {
         g_rescues[ri].hedgeTicket = 0;
         // Only fall back to ARMED if we're not already tearing down --
         // otherwise the closing state machine would lose its place.
         if(g_rescues[ri].state == RESCUE_HEDGE_OPEN)
            g_rescues[ri].state = RESCUE_ARMED;
      }

      // The final flatten is not a harvest. Counting it would spend a cycle
      // the trader never got the benefit of, and would misreport how many
      // times the rescue actually worked the hedge.
      if(!closing)
         g_rescues[ri].cyclesDone++;

      // Fund the deleverage buffer from PROFITABLE harvests only, and only
      // with the reinvested fraction. A losing leg contributes nothing here
      // because its loss is already inside realizedHedgePnl and therefore
      // already inside the net -- taking it off the buffer as well would
      // charge the same money twice. Same stance ProfitCycle takes: only a
      // banked win pays for a shave.
      //
      // The closing leg is excluded too: that cash belongs to a rescue that
      // is ending, and spending it would mean opening a close on a host the
      // teardown may be about to close anyway.
      if(!closing && banked > 0 && g_rescues[ri].deleverageEnabled)
      {
         double reinvested = banked * (g_rescues[ri].deleverageReinvestPct / 100.0);
         g_rescues[ri].creditBufferCash += reinvested;
         LogInfo(StringFormat("BridgeEA: rescue %s - %.0f%% of the %.2f banked (%.2f) goes to retiring host volume; buffer now %.2f",
                     g_rescues[ri].rescueId, g_rescues[ri].deleverageReinvestPct, banked,
                     reinvested, g_rescues[ri].creditBufferCash));
      }

      LogInfo(StringFormat("BridgeEA: rescue %s - banked %.2f from the hedge (total banked %.2f of which %.2f is cost, net now %.2f); %s",
                  g_rescues[ri].rescueId, banked, g_rescues[ri].realizedHedgePnl,
                  g_rescues[ri].realizedHedgeCost, RescueNetPnl(ri),
                  closing
                     ? "this was the closing leg, not a harvest"
                     : StringFormat("cycle %d/%d", g_rescues[ri].cyclesDone, g_rescues[ri].maxCycles)));
      SendRescueStatus();
   }
}

//+------------------------------------------------------------------+
//| A deal on an ADOPTED HOST carries magic 0, so OnTradeTransaction's |
//| IsOurMagic early-out would discard it. That deal is how we learn   |
//| the trader closed their position in the terminal mid-rescue --     |
//| without this hook the discovery waits for the next timer pass and  |
//| the hedge runs naked in the meantime.                              |
//|                                                                    |
//| Returns true when the deal belonged to an adopted host, so the     |
//| caller stops there.                                                |
//+------------------------------------------------------------------+
// BOOK THE HOST'S REALIZED SIDE. Every way the host can shrink arrives here
// -- our own deleverage shave, our own final close, and the trader's hand
// partial-close -- and all three must land in the net, because all three
// move loss out of RescueHostFloating. Skipping it would make the net jump
// upward by exactly the amount closed and report progress nobody made; see
// RescueNetPnl.
//
// This is also the POSITIVE confirmation that clears a shave's in-flight
// reservation. Deliberately not `!PositionSelectByTicket(...)`: absence is
// not confirmation anywhere in this file.
//
// Shared by two callers that each already confirmed dealTicket is a
// DEAL_ENTRY_OUT/OUT_BY on g_rescues[ri].hostTicket before calling this:
// RescueNoticeHostDeal (a hand-opened/foreign host, deal magic 0 or
// foreign) and BridgeEA.mq5's tranche-fill DEAL_ENTRY_OUT/OUT_BY branch (an
// app-opened tranche host under InpRescueAdoptOwnTranche, deal magic
// IsOurMagic).
void RescueBookHostDeal(int ri, ulong dealTicket, ulong positionId)
{
   double hostRealized = HistoryDealGetDouble(dealTicket, DEAL_PROFIT)
                       + HistoryDealGetDouble(dealTicket, DEAL_COMMISSION)
                       + HistoryDealGetDouble(dealTicket, DEAL_SWAP);
   g_rescues[ri].realizedHostPnl += hostRealized;
   g_rescues[ri].shaveInFlight    = 0;

   if(!PositionSelectByTicket(positionId))
   {
      if(g_rescues[ri].state == RESCUE_CLOSING)
      {
         // The EA's OWN RescueCloseHost order settling, not an external
         // close: a closing deal on an adopted host can carry that same
         // ticket's ordinary close magic, which looks identical here to the
         // trader (or the position's own resting TP) closing it. RescueBeginClose
         // is a no-op once already CLOSING, so there is nothing left to do --
         // just don't mislabel this as "outside this EA" when it is this
         // rescue finishing its own exit.
         return;
      }
      LogWarn(StringFormat("BridgeEA: rescue %s - the host #%I64u was closed outside this EA; flattening the hedge immediately",
                  g_rescues[ri].rescueId, positionId));
      RescueBeginClose(ri, RESCUE_END_HOST_VANISHED, false);
   }
   else
   {
      // Partially closed -- by hand, or by our own shave. A hand close may
      // leave the hedge over the ceiling; our own shave never can, because
      // RescueShaveHost only runs while no hedge is live, so this is a
      // cheap no-op in that case rather than a second code path.
      RescueTrimHedgeToCeiling(ri);
   }
}

bool RescueNoticeHostDeal(ulong dealTicket, long magic)
{
   if(IsOurMagic(magic))
      return false; // an EA-owned deal is not a host deal; see the additive
                     // tranche-fill hook in BridgeEA.mq5's OnTradeTransaction
                     // for the InpRescueAdoptOwnTranche case instead
   if(dealTicket == 0 || !HistoryDealSelect(dealTicket))
      return false;

   ulong positionId = (ulong)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);
   int ri = FindRescueByHostTicket(positionId);
   if(ri < 0)
      return false;

   ENUM_DEAL_ENTRY entry = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
   if(entry != DEAL_ENTRY_OUT && entry != DEAL_ENTRY_OUT_BY)
      return true; // a deal on the host we don't need to act on, but still ours to swallow

   RescueBookHostDeal(ri, dealTicket, positionId);
   return true;
}

//+------------------------------------------------------------------+
//| RESCUE_HEDGE command                                              |
//+------------------------------------------------------------------+
void SendRescueRejected(const string &rescueId, ulong ticket, const string &reason)
{
   string payload = StringFormat("{\"rescueId\":\"%s\",\"ticket\":%I64u,\"reason\":\"%s\",\"timestamp\":%d}",
                                  JsonEscape(rescueId), ticket, JsonEscape(reason), EpochMillis());
   SendLine(BuildEnvelope("RESCUE_REJECTED", payload));
   LogError(StringFormat("BridgeEA: RESCUE_HEDGE refused for #%I64u - %s", ticket, reason));
}

string RescueStateName(ENUM_RESCUE_STATE state)
{
   switch(state)
   {
      case RESCUE_ARMED:         return "ARMED";
      case RESCUE_HEDGE_PENDING: return "HEDGING";
      case RESCUE_HEDGE_OPEN:    return "FROZEN";
      case RESCUE_CLOSING:       return "CLOSING";
      case RESCUE_ABORTED:       return "ABORTED";
      case RESCUE_DONE:          return "DONE";
   }
   return "IDLE";
}

void SendRescueStatus()
{
   string entries = "";
   int    count   = 0;
   for(int i = 0; i < ArraySize(g_rescues); i++)
   {
      if(!g_rescues[i].active)
         continue;
      if(count > 0)
         entries += ",";
      // bankedCost is reported separately from bankedProfit so the spread
      // and swap the rescue is paying stays visible rather than being
      // netted into a single number that only ever looks like progress.
      // (It was promised by this comment and genuinely absent from the
      // payload until deleveraging made the carry worth racing.)
      //
      // realizedHostPnl is what stops a deleverage shave LOOKING like
      // progress: it is negative, it is inside `net`, and reporting it makes
      // the trade visible -- the position got smaller, not more profitable.
      entries += StringFormat(
         "{\"rescueId\":\"%s\",\"hostTicket\":%I64u,\"hedgeTicket\":%I64u,\"symbol\":\"%s\",\"state\":\"%s\",\"hostIsBuy\":%s,\"hostVolume\":%s,\"hedgeVolume\":%s,\"bankedProfit\":%s,\"bankedCost\":%s,\"realizedHostPnl\":%s,\"hostFloating\":%s,\"hedgeFloating\":%s,\"net\":%s,\"baselineNet\":%s,\"netTarget\":%s,\"cycles\":%d,\"maxCycles\":%d,\"hedgesOpened\":%d,\"hedgePeak\":%s,\"harvestArmed\":%s,\"creditBuffer\":%s,\"shavedVolume\":%s,\"lossRealized\":%s}",
         JsonEscape(g_rescues[i].rescueId), g_rescues[i].hostTicket, g_rescues[i].hedgeTicket,
         JsonEscape(g_rescues[i].symbol), RescueStateName(g_rescues[i].state),
         g_rescues[i].hostIsBuy ? "true" : "false",
         DoubleToString(RescueHostVolume(i), 2),
         DoubleToString(RescueHedgeVolume(i), 2),
         DoubleToString(g_rescues[i].realizedHedgePnl, 2),
         DoubleToString(g_rescues[i].realizedHedgeCost, 2),
         DoubleToString(g_rescues[i].realizedHostPnl, 2),
         DoubleToString(RescueHostFloating(i), 2),
         DoubleToString(RescueHedgeFloating(i), 2),
         DoubleToString(RescueNetPnl(i), 2),
         DoubleToString(g_rescues[i].baselineNet, 2),
         DoubleToString(g_rescues[i].netTargetMoney, 2),
         g_rescues[i].cyclesDone, g_rescues[i].maxCycles, g_rescues[i].hedgesOpened,
         DoubleToString(g_rescues[i].hedgePeakProfit, 2),
         g_rescues[i].harvestArmed ? "true" : "false",
         DoubleToString(g_rescues[i].creditBufferCash, 2),
         DoubleToString(g_rescues[i].totalShavedVolume, 2),
         DoubleToString(g_rescues[i].totalLossRealized, 2));
      count++;
   }

   string payload = StringFormat("{\"rescues\":[%s],\"hedgingSupported\":%s,\"timestamp\":%d}",
                                  entries, IsHedgingAccount() ? "true" : "false", EpochMillis());
   SendLine(BuildEnvelope("RESCUE_STATUS", payload));
}

//+------------------------------------------------------------------+
//| RESCUE_ENDED -- a one-shot terminal frame, mirroring GRID_CYCLE's  |
//| shape. RESCUE_STATUS alone cannot carry this: by the time RescueFinish|
//| calls it above, `active` is already false, so the builder loop's   |
//| `if(!g_rescues[i].active) continue;` skips the very entry that just|
//| ended -- it just vanishes from the array. TARGET_REACHED and       |
//| LOSS_LIMIT are indistinguishable from the phone without this.      |
//+------------------------------------------------------------------+
void SendRescueEnded(int ri)
{
   string payload = StringFormat(
      "{\"rescueId\":\"%s\",\"hostTicket\":%I64u,\"state\":\"%s\",\"endReason\":\"%s\","
      "\"realizedPnl\":%s,\"cycles\":%d,\"hedgesOpened\":%d,\"timestamp\":%d}",
      JsonEscape(g_rescues[ri].rescueId), g_rescues[ri].hostTicket,
      RescueStateName(g_rescues[ri].state), RescueEndReasonName(g_rescues[ri].endReason),
      DoubleToString(g_rescues[ri].realizedHedgePnl, 2),
      g_rescues[ri].cyclesDone, g_rescues[ri].hedgesOpened, EpochMillis());
   SendLine(BuildEnvelope("RESCUE_ENDED", payload));
}

//+------------------------------------------------------------------+
//| One EA_CONFIG values object. `useSeed` picks the compiled seed    |
//| rather than the live values, so `effective` and `seed` are built  |
//| by the same code and cannot drift apart in shape.                 |
//|                                                                    |
//| The read-only fields are reported too: the app should show the    |
//| COMPLETE effective configuration, not only the parts it happens   |
//| to be allowed to change.                                          |
//+------------------------------------------------------------------+
string BuildEaRescueConfigJson(bool useSeed)
{
   int    maxConcurrent    = useSeed ? g_rescueSeedMaxConcurrent     : g_rescueMaxConcurrent;
   double hedgeRatio       = useSeed ? g_rescueSeedDefaultHedgeRatio : g_rescueDefaultHedgeRatio;
   double hedgeSlDistance  = useSeed ? g_rescueSeedDefaultHedgeSlDistance : g_rescueDefaultHedgeSlDistance;
   double harvest          = useSeed ? g_rescueSeedDefaultHarvest    : g_rescueDefaultHarvest;
   double giveBackPct      = useSeed ? g_rescueSeedHarvestGiveBackPct : g_rescueHarvestGiveBackPct;
   bool   deleverage       = useSeed ? g_rescueSeedDeleverageDefault : g_rescueDeleverageDefault;
   double reinvestPct      = useSeed ? g_rescueSeedDeleverageReinvestPct : g_rescueDeleverageReinvestPct;
   double rehedgeUsd       = useSeed ? g_rescueSeedRehedgeUsd        : g_rescueRehedgeUsd;
   int    maxCyclesCeiling = useSeed ? g_rescueSeedMaxCyclesCeiling  : g_rescueMaxCyclesCeiling;
   int    maxHedgesCeiling = useSeed ? g_rescueSeedMaxHedgesCeiling  : g_rescueMaxHedgesCeiling;
   double maxLossMoney     = useSeed ? g_rescueSeedMaxLossMoney      : g_rescueMaxLossMoney;

   return StringFormat(
      "{\"maxConcurrent\":%d,\"defaultHedgeRatio\":%s,\"defaultHedgeSlDistance\":%s,\"defaultHarvest\":%s,"
      "\"defaultHarvestGiveBackPct\":%s,\"defaultDeleverage\":%s,\"defaultDeleverageReinvestPct\":%s,"
      "\"rehedgeUsd\":%s,\"maxCyclesCeiling\":%d,\"maxHedgesCeiling\":%d,\"maxLossMoney\":%s,"
      "\"maxMarginFraction\":%s,\"minSlSpreadMult\":%s,\"submitTimeoutMs\":%d,\"closeTimeoutSec\":%d,"
      "\"maxFailedSubmits\":%d,\"magicOffset\":%d,\"adoptForeignMagic\":%s,\"adoptOwnTranche\":%s}",
      maxConcurrent,
      DoubleToString(hedgeRatio, 4),
      DoubleToString(hedgeSlDistance, 2),
      DoubleToString(harvest, 2),
      DoubleToString(giveBackPct, 2),
      deleverage ? "true" : "false",
      DoubleToString(reinvestPct, 2),
      DoubleToString(rehedgeUsd, 2),
      maxCyclesCeiling, maxHedgesCeiling,
      DoubleToString(maxLossMoney, 2),
      // Read-only from here down -- compile/restart only, so seed and
      // effective are the same value by construction.
      DoubleToString(InpRescueMaxMarginFraction, 4),
      DoubleToString(InpRescueMinSlSpreadMult, 2),
      InpRescueSubmitTimeoutMs, InpRescueCloseTimeoutSec, InpRescueMaxFailedSubmits,
      InpRescueMagicOffset,
      InpRescueAdoptForeignMagic ? "true" : "false",
      InpRescueAdoptOwnTranche ? "true" : "false");
}

//+------------------------------------------------------------------+
//| Broadcasts the EA's rescue tuning: what is running, what the      |
//| Inputs dialog seeded, which keys are settable, and each one's     |
//| bounds -- so the app validates against the EA's real limits       |
//| rather than a hardcoded copy that can drift out of step.          |
//|                                                                    |
//| Sent on the connect handshake and after every accepted            |
//| SET_EA_CONFIG. `requestId` is echoed only when answering a write, |
//| which is how the app settles that specific write rather than      |
//| assuming its send succeeded.                                      |
//+------------------------------------------------------------------+
void SendEaConfig(const string requestId, const string notes)
{
   string bounds = StringFormat(
      "{\"maxConcurrent\":{\"min\":%d,\"max\":%d},"
      "\"defaultHedgeRatio\":{\"min\":%s,\"max\":%s},"
      "\"defaultHedgeSlDistance\":{\"min\":%s,\"max\":%s},"
      "\"defaultHarvest\":{\"min\":%s,\"max\":%s},"
      "\"defaultHarvestGiveBackPct\":{\"min\":%s,\"max\":%s},"
      "\"defaultDeleverageReinvestPct\":{\"min\":%s,\"max\":%s},"
      "\"rehedgeUsd\":{\"min\":%s,\"max\":%s},"
      "\"maxCyclesCeiling\":{\"min\":%d,\"max\":%d},"
      "\"maxHedgesCeiling\":{\"min\":%d,\"max\":%d},"
      "\"maxLossMoney\":{\"min\":%s,\"max\":%s}}",
      kRescueMinConcurrent, kRescueMaxConcurrentCap,
      DoubleToString(kRescueMinHedgeRatio, 2), DoubleToString(kRescueMaxHedgeRatio, 2),
      DoubleToString(kRescueMinHedgeSlDistance, 2), DoubleToString(kRescueMaxHedgeSlDistance, 2),
      DoubleToString(kRescueMinHarvest, 2), DoubleToString(kRescueMaxHarvest, 2),
      DoubleToString(kRescueMinGiveBackPct, 2), DoubleToString(kRescueMaxGiveBackPct, 2),
      DoubleToString(kRescueMinReinvestPct, 2), DoubleToString(kRescueMaxReinvestPct, 2),
      DoubleToString(kRescueMinRehedgeUsd, 2), DoubleToString(kRescueMaxRehedgeUsd, 2),
      kRescueMinCyclesCeiling, kRescueMaxCyclesCeilingCap,
      kRescueMinHedgesCeiling, kRescueMaxHedgesCeilingCap,
      DoubleToString(kRescueMinLossMoney, 2), DoubleToString(kRescueMaxLossMoney, 2));

   // defaultDeleverage is settable but carries no bounds entry: a bool has
   // no range, and inventing a {min:0,max:1} for it would have the app
   // render a slider for a switch.
   string settable = "[\"maxConcurrent\",\"defaultHedgeRatio\",\"defaultHedgeSlDistance\",\"defaultHarvest\","
                     "\"defaultHarvestGiveBackPct\",\"defaultDeleverage\",\"defaultDeleverageReinvestPct\","
                     "\"rehedgeUsd\",\"maxCyclesCeiling\",\"maxHedgesCeiling\",\"maxLossMoney\"]";

   string requestIdField = "";
   if(StringLen(requestId) > 0)
      requestIdField = StringFormat(",\"requestId\":\"%s\"", JsonEscape(requestId));

   string notesField = "";
   if(StringLen(notes) > 0)
      notesField = StringFormat(",\"notes\":[\"%s\"]", JsonEscape(notes));

   // Deliberately the CONTINUOUS [1, 99] range only -- 0 (disabled) is a
   // separate explicit state, not the bottom of this range, so a naive
   // slider bound to {min,max} never offers 0 by accident. The app surfaces
   // disabling as its own toggle (docs/DRAWDOWN_AND_LOTCAP_PLAN.md).
   string killSwitchBounds = StringFormat(
      "{\"maxDrawdownPercent\":{\"min\":%s,\"max\":%s}}",
      DoubleToString(kMinDrawdownPercent, 2), DoubleToString(kMaxDrawdownPercentCeiling, 2));
   string killSwitchSettable = "[\"maxDrawdownPercent\",\"preferHedgeOnTrip\"]";
   string killSwitchJson = StringFormat(
      "{\"effective\":{\"maxDrawdownPercent\":%s,\"preferHedgeOnTrip\":%s},"
      "\"seed\":{\"maxDrawdownPercent\":%s,\"preferHedgeOnTrip\":%s},"
      "\"settable\":%s,\"bounds\":%s}",
      DoubleToString(g_maxDrawdownPercent, 2), g_killSwitchPreferHedge ? "true" : "false",
      DoubleToString(g_maxDrawdownPercentSeed, 2), g_killSwitchPreferHedgeSeed ? "true" : "false",
      killSwitchSettable, killSwitchBounds);

   // `enabled` is settable but carries no bounds entry, exactly as
   // defaultDeleverage does above: a bool has no range, and inventing a
   // {min:0,max:1} would have the app render a slider for a switch.
   string gridBEBounds = StringFormat(
      "{\"triggerPoints\":{\"min\":%s,\"max\":%s},\"triggerMoney\":{\"min\":%s,\"max\":%s}}",
      DoubleToString(kGridBEMinTrigger, 2), DoubleToString(kGridBEMaxTriggerPoints, 2),
      DoubleToString(kGridBEMinTrigger, 2), DoubleToString(kGridBEMaxTriggerMoney, 2));
   string gridBESettable = "[\"enabled\",\"triggerPoints\",\"triggerMoney\"]";
   string gridBreakevenJson = StringFormat(
      "{\"effective\":%s,\"seed\":%s,\"settable\":%s,\"bounds\":%s}",
      BuildGridBreakevenConfigJson(false), BuildGridBreakevenConfigJson(true),
      gridBESettable, gridBEBounds);

   // Two bools, so `bounds` is empty -- same reason defaultDeleverage and
   // gridBreakeven.enabled carry none: a bool has no range, and a
   // {min:0,max:1} would have the app render a slider for a switch.
   string basketScopeSettable = "[\"includeManual\",\"includeForeign\"]";
   string basketScopeJson = StringFormat(
      "{\"effective\":{\"includeManual\":%s,\"includeForeign\":%s},"
      "\"seed\":{\"includeManual\":%s,\"includeForeign\":%s},"
      "\"settable\":%s,\"bounds\":{}}",
      g_manageManualPositions ? "true" : "false",
      g_manageForeignPositions ? "true" : "false",
      g_manageManualPositionsSeed ? "true" : "false",
      g_manageForeignPositionsSeed ? "true" : "false",
      basketScopeSettable);

   string globalBEBounds = StringFormat(
      "{\"thresholdMoney\":{\"min\":%s,\"max\":%s}}",
      DoubleToString(kGlobalBEMinThreshold, 2), DoubleToString(kGlobalBEMaxThreshold, 2));
   string globalBESettable = "[\"thresholdMoney\"]";
   string globalBreakevenJson = StringFormat(
      "{\"effective\":{\"thresholdMoney\":%s},"
      "\"seed\":{\"thresholdMoney\":%s},"
      "\"settable\":%s,\"bounds\":%s}",
      DoubleToString(g_globalBEThresholdMoney, 2),
      DoubleToString(g_globalBEThresholdMoneySeed, 2),
      globalBESettable, globalBEBounds);

   // Trail Past Breakeven (GlobalBreakevenManager's trail). `effective` reads
   // g_globalBE -- what the sweep actually uses, the same source BASKET_STATUS
   // reports -- and `seed` the Inputs-clamped copies. `enabled` and `coverage`
   // are settable without a bounds entry, like every other non-number here.
   string globalBETrailBounds = StringFormat(
      "{\"stepPips\":{\"min\":%s,\"max\":%s},\"distancePips\":{\"min\":%s,\"max\":%s}}",
      DoubleToString(kGlobalBETrailMinStepPips, 2), DoubleToString(kGlobalBETrailMaxStepPips, 2),
      DoubleToString(kGlobalBETrailMinDistancePips, 2), DoubleToString(kGlobalBETrailMaxDistancePips, 2));
   string globalBETrailSettable = "[\"enabled\",\"stepPips\",\"distancePips\",\"coverage\"]";
   string globalBETrailJson = StringFormat(
      "{\"effective\":{\"enabled\":%s,\"stepPips\":%s,\"distancePips\":%s,\"coverage\":\"%s\"},"
      "\"seed\":{\"enabled\":%s,\"stepPips\":%s,\"distancePips\":%s,\"coverage\":\"%s\"},"
      "\"settable\":%s,\"bounds\":%s}",
      g_globalBE.IsTrailEnabled() ? "true" : "false", DoubleToString(g_globalBE.TrailStepPips(), 2),
      DoubleToString(g_globalBE.TrailDistancePips(), 2), BETrailCoverageName(g_globalBE.TrailCoverage()),
      g_globalBETrailEnabledSeed ? "true" : "false", DoubleToString(g_globalBETrailStepPipsSeed, 2),
      DoubleToString(g_globalBETrailDistancePipsSeed, 2), BETrailCoverageName(g_globalBETrailCoverageSeed),
      globalBETrailSettable, globalBETrailBounds);

   // Manual Risk Guard (ManualRiskGuard.mqh). `enabled` is settable without a
   // bounds entry, same as every other bool here.
   string manualRiskBounds = StringFormat(
      "{\"riskPercent\":{\"min\":%s,\"max\":%s}}",
      DoubleToString(kManualRiskMinPercent, 2), DoubleToString(kManualRiskMaxPercent, 2));
   string manualRiskSettable = "[\"enabled\",\"riskPercent\",\"virtual\"]";
   string manualRiskJson = StringFormat(
      "{\"effective\":{\"enabled\":%s,\"riskPercent\":%s,\"virtual\":%s},"
      "\"seed\":{\"enabled\":%s,\"riskPercent\":%s,\"virtual\":%s},"
      "\"settable\":%s,\"bounds\":%s}",
      g_manualRiskEnabled ? "true" : "false", DoubleToString(g_manualRiskPercent, 2),
      g_manualRiskVirtual ? "true" : "false",
      g_manualRiskEnabledSeed ? "true" : "false", DoubleToString(g_manualRiskPercentSeed, 2),
      g_manualRiskVirtualSeed ? "true" : "false",
      manualRiskSettable, manualRiskBounds);

   // Manual TP Guard (ManualTpGuard.mqh). `enabled` and `mode` are settable
   // without a bounds entry, like every other non-number here.
   string manualTpBounds = StringFormat(
      "{\"pips\":{\"min\":%s,\"max\":%s},\"money\":{\"min\":%s,\"max\":%s}}",
      DoubleToString(kManualTpMinPips, 2), DoubleToString(kManualTpMaxPips, 2),
      DoubleToString(kManualTpMinMoney, 2), DoubleToString(kManualTpMaxMoney, 2));
   string manualTpSettable = "[\"enabled\",\"mode\",\"pips\",\"money\",\"virtual\"]";
   string manualTpJson = StringFormat(
      "{\"effective\":{\"enabled\":%s,\"mode\":\"%s\",\"pips\":%s,\"money\":%s,\"virtual\":%s},"
      "\"seed\":{\"enabled\":%s,\"mode\":\"%s\",\"pips\":%s,\"money\":%s,\"virtual\":%s},"
      "\"settable\":%s,\"bounds\":%s}",
      g_manualTpEnabled ? "true" : "false", ManualTpModeName(g_manualTpMode),
      DoubleToString(g_manualTpPips, 2), DoubleToString(g_manualTpMoney, 2),
      g_manualTpVirtual ? "true" : "false",
      g_manualTpEnabledSeed ? "true" : "false", ManualTpModeName(g_manualTpModeSeed),
      DoubleToString(g_manualTpPipsSeed, 2), DoubleToString(g_manualTpMoneySeed, 2),
      g_manualTpVirtualSeed ? "true" : "false",
      manualTpSettable, manualTpBounds);

   // Virtual SL/TP (VirtualSlTp.mqh). A single switch: settable, no bounds.
   string virtualSlTpJson = StringFormat(
      "{\"effective\":{\"enabled\":%s},\"seed\":{\"enabled\":%s},"
      "\"settable\":[\"enabled\"],\"bounds\":{}}",
      g_virtualSlTpEnabled ? "true" : "false",
      g_virtualSlTpEnabledSeed ? "true" : "false");

   // The three terms of Symbol Breakeven Auto-Close's trigger buffer
   // (ComputeSymbolCloseBuffer in BasketManager.mqh). Reported so the app can
   // show what a symbol would have to clear BEFORE it is armed, rather than
   // only afterwards via BASKET_STATUS's live buffer -- pctOfPrice especially,
   // since at its 0.001 default the buffer is 0.1% of the symbol's notional
   // and dwarfs the flatFloor a trader would otherwise assume applies.
   //
   // Read-only and no `effective`/`seed` split: all three are compile/restart
   // inputs with no SET_EA_CONFIG path, so there is nothing for a seed to
   // differ from. An empty `settable` says exactly that to the app.
   string symbolBEDefaultsJson = StringFormat(
      "{\"values\":{\"flatFloor\":%s,\"spreadMult\":%s,\"pctOfPrice\":%s},"
      "\"settable\":[],\"bounds\":{}}",
      DoubleToString(InpSymbolBreakevenCloseFlatFloor, 2),
      DoubleToString(InpSymbolBreakevenCloseSpreadMult, 2),
      DoubleToString(InpSymbolBreakevenClosePctOfPrice, 6));

   string payload = StringFormat(
      "{\"rescue\":{\"effective\":%s,\"seed\":%s,\"settable\":%s,\"bounds\":%s},"
      "\"killSwitch\":%s,"
      "\"gridBreakeven\":%s,"
      "\"basketScope\":%s,"
      "\"globalBreakeven\":%s,"
      "\"globalBreakevenTrail\":%s,"
      "\"manualRiskGuard\":%s,"
      "\"manualTpGuard\":%s,"
      "\"reversalGuard\":%s,"
      "\"virtualSlTp\":%s,"
      "\"symbolBreakevenDefaults\":%s,"
      "\"activeRescues\":%d,\"persisted\":true%s%s,\"timestamp\":%d}",
      BuildEaRescueConfigJson(false), BuildEaRescueConfigJson(true), settable, bounds,
      killSwitchJson,
      gridBreakevenJson,
      basketScopeJson,
      globalBreakevenJson,
      globalBETrailJson,
      manualRiskJson,
      manualTpJson,
      BuildReversalGuardConfigJson(),
      virtualSlTpJson,
      symbolBEDefaultsJson,
      CountActiveRescues(), requestIdField, notesField, EpochMillis());

   SendLine(BuildEnvelope("EA_CONFIG", payload));
}

//+------------------------------------------------------------------+
//| SET_EA_CONFIG: applies a partial runtime override.                 |
//|                                                                    |
//| Every value is re-clamped against the const bounds regardless of  |
//| what the schema allowed -- a schema is advice to a well-behaved   |
//| client, not a safety boundary. An omitted field is left exactly   |
//| as it was, which falls out for free: JsonExtractNumber returns    |
//| false when the key is absent.                                     |
//+------------------------------------------------------------------+
void HandleSetEaConfig(const string &payloadJson)
{
   string rescueJson = "";
   bool haveRescue = JsonExtractObject(payloadJson, "rescue", rescueJson);
   string killSwitchJson = "";
   bool haveKillSwitch = JsonExtractObject(payloadJson, "killSwitch", killSwitchJson);
   string gridBreakevenJson = "";
   bool haveGridBreakeven = JsonExtractObject(payloadJson, "gridBreakeven", gridBreakevenJson);
   string basketScopeJson = "";
   bool haveBasketScope = JsonExtractObject(payloadJson, "basketScope", basketScopeJson);
   string globalBreakevenJson = "";
   bool haveGlobalBreakeven = JsonExtractObject(payloadJson, "globalBreakeven", globalBreakevenJson);
   string manualRiskJson = "";
   bool haveManualRisk = JsonExtractObject(payloadJson, "manualRiskGuard", manualRiskJson);
   string manualTpJson = "";
   bool haveManualTp = JsonExtractObject(payloadJson, "manualTpGuard", manualTpJson);
   string reversalJson = "";
   bool haveReversal = JsonExtractObject(payloadJson, "reversalGuard", reversalJson);
   string virtualSlTpJson = "";
   bool haveVirtualSlTp = JsonExtractObject(payloadJson, "virtualSlTp", virtualSlTpJson);
   // The key search matches the full quoted name, so "globalBreakeven" above
   // never picks up this group and this never picks up that one.
   string globalBETrailJson = "";
   bool haveGlobalBETrail = JsonExtractObject(payloadJson, "globalBreakevenTrail", globalBETrailJson);
   if(!haveRescue && !haveKillSwitch && !haveGridBreakeven && !haveBasketScope && !haveGlobalBreakeven && !haveManualRisk && !haveManualTp
      && !haveGlobalBETrail && !haveVirtualSlTp && !haveReversal)
   {
      LogError("BridgeEA: SET_EA_CONFIG rejected - no rescue, killSwitch, gridBreakeven, basketScope, globalBreakeven, manualRiskGuard, manualTpGuard, reversalGuard, globalBreakevenTrail or virtualSlTp object: " + payloadJson);
      return;
   }

   string requestId = "";
   JsonExtractString(payloadJson, "requestId", requestId);

   string notes = "";

   // killSwitch.maxDrawdownPercent / preferHedgeOnTrip: both only ever change
   // what a FUTURE equity-kill-switch trip does (the floor it compares
   // against, and whether it hedges or closes) -- never itself an action, so
   // both apply live with no arm-time/next-trip distinction to make.
   if(haveKillSwitch)
   {
      double kv = 0;
      if(JsonExtractNumber(killSwitchJson, "maxDrawdownPercent", kv))
      {
         // Same 0-special-case as OnInit's clamp (BridgeEA.mq5): 0 disables
         // the kill-switch and passes through untouched rather than being
         // raised to kMinDrawdownPercent -- anything else sub-minimum is
         // still a typo, not a disable request, and clamps up to 1 as before.
         double c = kv;
         if(c != 0.0)
         {
            if(c < kMinDrawdownPercent) c = kMinDrawdownPercent;
            if(c > kMaxDrawdownPercentCeiling) c = kMaxDrawdownPercentCeiling;
         }
         if(c != kv)
            notes += StringFormat("killSwitch.maxDrawdownPercent %.2f clamped to %.2f; ", kv, c);
         g_maxDrawdownPercent = c;
      }
      bool kb = false;
      if(JsonExtractBool(killSwitchJson, "preferHedgeOnTrip", kb))
         g_killSwitchPreferHedge = kb;
      LogInfo(StringFormat("BridgeEA: SET_EA_CONFIG applied - killSwitch.maxDrawdownPercent %.2f, preferHedgeOnTrip %s",
                  g_maxDrawdownPercent, g_killSwitchPreferHedge ? "true" : "false"));
   }

   // gridBreakeven: all three only ever decide whether a FUTURE sweep moves a
   // grid leg's stop to its own breakeven (StrategyXGrid.mqh's
   // GridBreakevenUpdate). Nothing here opens or closes anything, and the
   // sweep never loosens an existing tighter stop, so all three apply live.
   if(haveGridBreakeven)
   {
      bool gb = false;
      if(JsonExtractBool(gridBreakevenJson, "enabled", gb))
         g_gridBEEnabled = gb;
      double gv = 0;
      if(JsonExtractNumber(gridBreakevenJson, "triggerPoints", gv))
      {
         double c = GridBEClamp(gv, kGridBEMinTrigger, kGridBEMaxTriggerPoints);
         if(c != gv)
            notes += StringFormat("gridBreakeven.triggerPoints %.2f clamped to %.2f; ", gv, c);
         g_gridBETriggerPoints = c;
      }
      if(JsonExtractNumber(gridBreakevenJson, "triggerMoney", gv))
      {
         double c = GridBEClamp(gv, kGridBEMinTrigger, kGridBEMaxTriggerMoney);
         if(c != gv)
            notes += StringFormat("gridBreakeven.triggerMoney %.2f clamped to %.2f; ", gv, c);
         g_gridBETriggerMoney = c;
      }
      // Enabled with nothing to trigger on protects nothing -- surface it as a
      // note so the app can say so, rather than showing a switch that is on
      // and doing nothing.
      if(g_gridBEEnabled && g_gridBETriggerPoints <= 0 && g_gridBETriggerMoney <= 0)
         notes += "gridBreakeven is enabled but both triggers are 0, so no leg will be moved; ";
      LogInfo(StringFormat("BridgeEA: SET_EA_CONFIG applied - gridBreakeven.enabled %s, triggerPoints %.2f, triggerMoney %.2f",
                  g_gridBEEnabled ? "true" : "false", g_gridBETriggerPoints, g_gridBETriggerMoney));
   }

   // basketScope: widens or narrows which positions a basket COMMAND may write
   // to (BridgeEA.mq5's IsCommandableMagic). It opens and closes nothing by
   // itself, and it cannot retroactively touch anything -- it only decides what
   // the NEXT command is allowed to reach -- so it applies live, like
   // killSwitch and gridBreakeven and unlike the rescue tuning.
   //
   // NARROWING is as safe as widening here, and worth stating because it is not
   // obvious: turning the scope back down cannot orphan anything. A stop this
   // EA already wrote to a hand-opened position simply stays where it is, under
   // the trader's own management again, exactly as if they had placed it.
   if(haveBasketScope)
   {
      bool bs = false;
      if(JsonExtractBool(basketScopeJson, "includeManual", bs))
         g_manageManualPositions = bs;
      if(JsonExtractBool(basketScopeJson, "includeForeign", bs))
         g_manageForeignPositions = bs;

      // Foreign-EA control requires hand-opened control, the same dependency
      // OnInit enforces. "Every position on the account except the ones I
      // placed myself" is not a coherent basket, and letting it be reachable
      // would mean one flipped switch could jump straight to the widest scope.
      if(g_manageForeignPositions && !g_manageManualPositions)
      {
         g_manageForeignPositions = false;
         notes += "basketScope.includeForeign requires includeManual, so it was left off; ";
      }
      LogInfo(StringFormat("BridgeEA: SET_EA_CONFIG applied - basketScope %s (includeManual %s, includeForeign %s)",
                  BasketScopeName(),
                  g_manageManualPositions ? "true" : "false",
                  g_manageForeignPositions ? "true" : "false"));
   }

   // globalBreakeven.thresholdMoney: only ever decides WHEN an already-enabled
   // sweep tightens protective stops, so it can neither open nor close a
   // position and applies live. SetThreshold re-arms deliberately -- see its
   // comment in BridgeEA.mq5.
   if(haveGlobalBreakeven)
   {
      double bev = 0;
      if(JsonExtractNumber(globalBreakevenJson, "thresholdMoney", bev))
      {
         double c = bev;
         if(c < kGlobalBEMinThreshold) c = kGlobalBEMinThreshold;
         if(c > kGlobalBEMaxThreshold) c = kGlobalBEMaxThreshold;
         if(c != bev)
            notes += StringFormat("globalBreakeven.thresholdMoney %.2f clamped to %.2f; ", bev, c);
         g_globalBEThresholdMoney = c;
         g_globalBE.SetThreshold(c);
      }
      LogInfo(StringFormat("BridgeEA: SET_EA_CONFIG applied - globalBreakeven.thresholdMoney %.2f (enabled %s)",
                  g_globalBEThresholdMoney, g_globalBE.IsEnabled() ? "true" : "false"));
   }

   // manualRiskGuard: the one group whose change acts on open positions
   // straight away -- enabling (or a new percent) sweeps at once and writes
   // stop losses to hand-opened positions, including a near-price stop on a
   // group already over budget. Still SL-only: it never opens or closes a
   // position (ManualRiskGuard.mqh). The app confirms this before sending.
   if(haveManualRisk)
   {
      bool   enabled = g_manualRiskEnabled;
      double pct     = g_manualRiskPercent;
      bool   b = false;
      double v = 0;
      if(JsonExtractBool(manualRiskJson, "enabled", b))
         enabled = b;
      if(JsonExtractNumber(manualRiskJson, "riskPercent", v))
      {
         pct = ManualRiskClampPercent(v);
         if(pct != v)
            notes += StringFormat("manualRiskGuard.riskPercent %.2f clamped to %.2f; ", v, pct);
      }
      // `virtual` is set before the Apply below so the sweep it runs already
      // writes (or moves) the guard's stops to the right place.
      if(JsonExtractBool(manualRiskJson, "virtual", b))
         g_manualRiskVirtual = b;
      ManualRiskGuardApply(enabled, pct);
      LogInfo(StringFormat("BridgeEA: SET_EA_CONFIG applied - manualRiskGuard enabled %s, riskPercent %.2f, virtual %s",
                  g_manualRiskEnabled ? "true" : "false", g_manualRiskPercent,
                  g_manualRiskVirtual ? "true" : "false"));
   }

   // manualTpGuard: like manualRiskGuard, acts on open positions at once --
   // enabling (or a new mode/value) sweeps and writes take profits to
   // hand-opened positions that have none (or carry one this guard wrote).
   // TP-only, and a TP the trader set is never touched (ManualTpGuard.mqh).
   // An unknown mode is refused with a note and the rest of the group still
   // applies; the schema already rejects it, this is the EA's own check.
   if(haveManualTp)
   {
      bool                enabled = g_manualTpEnabled;
      ENUM_MANUAL_TP_MODE mode    = g_manualTpMode;
      double              pips    = g_manualTpPips;
      double              money   = g_manualTpMoney;
      bool   b = false;
      double v = 0;
      string m = "";
      if(JsonExtractBool(manualTpJson, "enabled", b))
         enabled = b;
      if(JsonExtractString(manualTpJson, "mode", m))
      {
         ENUM_MANUAL_TP_MODE parsed = MANUAL_TP_PIPS;
         if(ManualTpModeFromName(m, parsed))
            mode = parsed;
         else
            notes += StringFormat("manualTpGuard.mode '%s' unknown - kept %s; ", m, ManualTpModeName(mode));
      }
      if(JsonExtractNumber(manualTpJson, "pips", v))
      {
         pips = ManualTpClampPips(v);
         if(pips != v)
            notes += StringFormat("manualTpGuard.pips %.2f clamped to %.2f; ", v, pips);
      }
      if(JsonExtractNumber(manualTpJson, "money", v))
      {
         money = ManualTpClampMoney(v);
         if(money != v)
            notes += StringFormat("manualTpGuard.money %.2f clamped to %.2f; ", v, money);
      }
      // `virtual` is set before the Apply below so the sweep it runs already
      // writes (or moves) the guard's TPs to the right place.
      if(JsonExtractBool(manualTpJson, "virtual", b))
         g_manualTpVirtual = b;
      ManualTpGuardApply(enabled, mode, pips, money);
      LogInfo(StringFormat("BridgeEA: SET_EA_CONFIG applied - manualTpGuard enabled %s, mode %s, pips %.2f, money %.2f, virtual %s",
                  g_manualTpEnabled ? "true" : "false", ManualTpModeName(g_manualTpMode), g_manualTpPips, g_manualTpMoney,
                  g_manualTpVirtual ? "true" : "false"));
   }

   // reversalGuard (Close on Reversal): applies live. Enabling only starts
   // WATCHING -- nothing closes until a group arms and then reverses -- and
   // disabling drops every remembered peak (ReversalGuard.mqh).
   if(haveReversal)
   {
      ReversalGuardReadGroup(reversalJson, notes, true);
      LogInfo(StringFormat("BridgeEA: SET_EA_CONFIG applied - reversalGuard enabled %s, armMoney %.2f, givebackPercent %.1f, lockMoney %.2f, candle %s %s, minBodyPoints %.0f",
                  g_reversalEnabled ? "true" : "false", g_reversalArmMoney, g_reversalGivebackPct, g_reversalLockMoney,
                  g_reversalCandle ? "on" : "off", ReversalTfName(g_reversalTf), g_reversalMinBodyPoints));
   }

   // virtualSlTp: only gates whether NEW positions get their SL/TP held in the
   // EA instead of at the broker. It never moves, opens or closes anything
   // already open, and a level already held stays enforced either way
   // (VirtualSlTp.mqh), so there is nothing to sweep and nothing to clamp.
   if(haveVirtualSlTp)
   {
      bool b = false;
      if(JsonExtractBool(virtualSlTpJson, "enabled", b))
         VirtualSlTpApply(b);
      LogInfo(StringFormat("BridgeEA: SET_EA_CONFIG applied - virtualSlTp enabled %s",
                  g_virtualSlTpEnabled ? "true" : "false"));
   }

   // globalBreakevenTrail (Trail Past Breakeven): only ever TIGHTENS the stop
   // of a leg the breakeven lock already reached, from the next sweep on --
   // never opens or closes anything, never loosens a stop -- so all four apply
   // live. Parsed by BridgeEA.mq5's GlobalBETrailApplyConfigGroup, beside the
   // trail's other helpers and the enum it parses into.
   if(haveGlobalBETrail)
      GlobalBETrailApplyConfigGroup(globalBETrailJson, notes);

   if(!haveRescue)
   {
      if(!IsTesterMode())
         PersistEaConfigState();
      SendEaConfig(requestId, notes);
      return;
   }

   double v = 0;
   bool   cyclesCeilingLowered = false;

   if(JsonExtractNumber(rescueJson, "maxConcurrent", v))
   {
      int c = RescueClampI((int)MathRound(v), kRescueMinConcurrent, kRescueMaxConcurrentCap);
      if(c != (int)MathRound(v))
         notes += StringFormat("maxConcurrent %d clamped to %d; ", (int)MathRound(v), c);
      g_rescueMaxConcurrent = c;
   }
   if(JsonExtractNumber(rescueJson, "defaultHedgeRatio", v))
   {
      double c = RescueClampD(v, kRescueMinHedgeRatio, kRescueMaxHedgeRatio);
      if(c != v)
         notes += StringFormat("defaultHedgeRatio %.4f clamped to %.4f; ", v, c);
      g_rescueDefaultHedgeRatio = c;
   }
   // "defaultHedgeSlUsd" is the deprecated spelling, accepted so an app
   // older than the rename still lands its write. Preferring the new key
   // means a newer app talking to this EA wins either way.
   if(JsonExtractNumber(rescueJson, "defaultHedgeSlDistance", v) ||
      JsonExtractNumber(rescueJson, "defaultHedgeSlUsd", v))
   {
      double c = RescueClampD(v, kRescueMinHedgeSlDistance, kRescueMaxHedgeSlDistance);
      if(c != v)
         notes += StringFormat("defaultHedgeSlDistance %.2f clamped to %.2f; ", v, c);
      g_rescueDefaultHedgeSlDistance = c;
   }
   if(JsonExtractNumber(rescueJson, "defaultHarvest", v))
   {
      double c = RescueClampD(v, kRescueMinHarvest, kRescueMaxHarvest);
      if(c != v)
         notes += StringFormat("defaultHarvest %.2f clamped to %.2f; ", v, c);
      g_rescueDefaultHarvest = c;
   }
   if(JsonExtractNumber(rescueJson, "defaultHarvestGiveBackPct", v))
   {
      double c = RescueClampD(v, kRescueMinGiveBackPct, kRescueMaxGiveBackPct);
      if(c != v)
         notes += StringFormat("defaultHarvestGiveBackPct %.2f clamped to %.2f; ", v, c);
      g_rescueHarvestGiveBackPct = c;
   }
   // Like every other economic value here this seeds FUTURE arms only. It is
   // the sharpest case of the governing invariant in the file: a running
   // rescue that picked this up would start closing part of the trader's
   // position because a settings toggle moved.
   bool b = false;
   if(JsonExtractBool(rescueJson, "defaultDeleverage", b))
      g_rescueDeleverageDefault = b;
   if(JsonExtractNumber(rescueJson, "defaultDeleverageReinvestPct", v))
   {
      double c = RescueClampD(v, kRescueMinReinvestPct, kRescueMaxReinvestPct);
      if(c != v)
         notes += StringFormat("defaultDeleverageReinvestPct %.2f clamped to %.2f; ", v, c);
      g_rescueDeleverageReinvestPct = c;
   }
   if(JsonExtractNumber(rescueJson, "rehedgeUsd", v))
   {
      double c = RescueClampD(v, kRescueMinRehedgeUsd, kRescueMaxRehedgeUsd);
      if(c != v)
         notes += StringFormat("rehedgeUsd %.2f clamped to %.2f; ", v, c);
      g_rescueRehedgeUsd = c;
   }
   if(JsonExtractNumber(rescueJson, "maxHedgesCeiling", v))
   {
      int c = RescueClampI((int)MathRound(v), kRescueMinHedgesCeiling, kRescueMaxHedgesCeilingCap);
      if(c != (int)MathRound(v))
         notes += StringFormat("maxHedgesCeiling %d clamped to %d; ", (int)MathRound(v), c);
      g_rescueMaxHedgesCeiling = c;
   }
   if(JsonExtractNumber(rescueJson, "maxLossMoney", v))
   {
      double c = RescueClampD(v, kRescueMinLossMoney, kRescueMaxLossMoney);
      if(c != v)
         notes += StringFormat("maxLossMoney %.2f clamped to %.2f; ", v, c);
      g_rescueMaxLossMoney = c;
   }
   if(JsonExtractNumber(rescueJson, "maxCyclesCeiling", v))
   {
      int c = RescueClampI((int)MathRound(v), kRescueMinCyclesCeiling, kRescueMaxCyclesCeilingCap);
      if(c != (int)MathRound(v))
         notes += StringFormat("maxCyclesCeiling %d clamped to %d; ", (int)MathRound(v), c);
      cyclesCeilingLowered = (c < g_rescueMaxCyclesCeiling);
      g_rescueMaxCyclesCeiling = c;
   }

   // Downward-only re-clamp of running rescues. Lowering the ceiling can
   // only ever REFUSE a further hedge (RescueEvaluate's ARMED branch simply
   // returns once the budget is spent, and neither caller of
   // RescueCheckCycleBudget closes anything), so it is safe to apply live.
   // Raising is deliberately NOT propagated: the trader agreed to that
   // budget when they armed the rescue, and silently extending it would let
   // a settings edit spend money they had already capped.
   if(cyclesCeilingLowered)
   {
      int reclamped = 0;
      for(int i = 0; i < ArraySize(g_rescues); i++)
      {
         if(!g_rescues[i].active)
            continue;
         if(g_rescues[i].maxCycles > g_rescueMaxCyclesCeiling)
         {
            g_rescues[i].maxCycles = g_rescueMaxCyclesCeiling;
            reclamped++;
         }
      }
      if(reclamped > 0)
         notes += StringFormat("%d running rescue(s) re-clamped to %d cycle(s); ",
                                reclamped, g_rescueMaxCyclesCeiling);
   }

   LogInfo(StringFormat("BridgeEA: SET_EA_CONFIG applied - concurrent %d, ratio %.2f, slFallback %.2f, harvest %.2f, "
               "rehedge %.2f, cycles %d, hedges %d, abort %.2f (%d rescue(s) running, overrides persisted to disk)%s",
               g_rescueMaxConcurrent, g_rescueDefaultHedgeRatio, g_rescueDefaultHedgeSlDistance,
               g_rescueDefaultHarvest, g_rescueRehedgeUsd, g_rescueMaxCyclesCeiling,
               g_rescueMaxHedgesCeiling, g_rescueMaxLossMoney, CountActiveRescues(),
               StringLen(notes) > 0 ? StringFormat(" [%s]", notes) : ""));

   if(!IsTesterMode())
      PersistEaConfigState();
   SendEaConfig(requestId, notes);
}

//+------------------------------------------------------------------+
//| EA_CONFIG PERSISTENCE                                              |
//|                                                                    |
//| One small JSON file per (account, magic base) -- the same          |
//| ownership boundary StrategyXGrid.mqh's GridStateFilename() uses,   |
//| so multiple terminals/EAs on one machine never clobber each        |
//| other's snapshot. PersistEaConfigState() writes it after every     |
//| accepted SET_EA_CONFIG (both call sites above) and after           |
//| SET_GLOBAL_BREAKEVEN_TRAIL (BridgeEA.mq5), which writes the        |
//| globalBreakevenTrail group's state; RestoreEaConfigState           |
//| reads it back once in OnInit. See this file's header comment for   |
//| the Inputs-dialog-honesty tradeoff this trades into, and how the   |
//| diff-and-warn below answers it.                                    |
//+------------------------------------------------------------------+
const int kEaConfigStateSchemaVersion = 1;

string EaConfigStateFilename()
{
   return StringFormat("MTX_EaConfig_%s_%d.json",
                        IntegerToString((long)AccountInfoInteger(ACCOUNT_LOGIN)),
                        InpMagicBase);
}

string BuildEaConfigStateJson()
{
   string base = StringFormat(
      "{\"schemaVersion\":%d,"
      "\"rescue\":{\"maxConcurrent\":%d,\"defaultHedgeRatio\":%s,\"defaultHedgeSlDistance\":%s,"
      "\"defaultHarvest\":%s,\"defaultHarvestGiveBackPct\":%s,\"defaultDeleverage\":%s,"
      "\"defaultDeleverageReinvestPct\":%s,\"rehedgeUsd\":%s,\"maxCyclesCeiling\":%d,"
      "\"maxHedgesCeiling\":%d,\"maxLossMoney\":%s},"
      "\"killSwitch\":{\"maxDrawdownPercent\":%s,\"preferHedgeOnTrip\":%s},"
      "\"gridBreakeven\":{\"enabled\":%s,\"triggerPoints\":%s,\"triggerMoney\":%s},"
      "\"basketScope\":{\"includeManual\":%s,\"includeForeign\":%s},"
      "\"globalBreakeven\":{\"thresholdMoney\":%s},"
      "\"manualRiskGuard\":{\"enabled\":%s,\"riskPercent\":%s,\"virtual\":%s},"
      "\"manualTpGuard\":{\"enabled\":%s,\"mode\":\"%s\",\"pips\":%s,\"money\":%s,\"virtual\":%s},"
      "\"virtualSlTp\":{\"enabled\":%s},"
      "\"globalBreakevenTrail\":{\"enabled\":%s,\"stepPips\":%s,\"distancePips\":%s,\"coverage\":\"%s\"}}",
      kEaConfigStateSchemaVersion,
      g_rescueMaxConcurrent, DoubleToString(g_rescueDefaultHedgeRatio, 8),
      DoubleToString(g_rescueDefaultHedgeSlDistance, 8),
      DoubleToString(g_rescueDefaultHarvest, 8), DoubleToString(g_rescueHarvestGiveBackPct, 8),
      g_rescueDeleverageDefault ? "true" : "false",
      DoubleToString(g_rescueDeleverageReinvestPct, 8), DoubleToString(g_rescueRehedgeUsd, 8),
      g_rescueMaxCyclesCeiling, g_rescueMaxHedgesCeiling, DoubleToString(g_rescueMaxLossMoney, 8),
      DoubleToString(g_maxDrawdownPercent, 8), g_killSwitchPreferHedge ? "true" : "false",
      g_gridBEEnabled ? "true" : "false", DoubleToString(g_gridBETriggerPoints, 8),
      DoubleToString(g_gridBETriggerMoney, 8),
      g_manageManualPositions ? "true" : "false", g_manageForeignPositions ? "true" : "false",
      DoubleToString(g_globalBEThresholdMoney, 8),
      g_manualRiskEnabled ? "true" : "false", DoubleToString(g_manualRiskPercent, 8),
      g_manualRiskVirtual ? "true" : "false",
      g_manualTpEnabled ? "true" : "false", ManualTpModeName(g_manualTpMode),
      DoubleToString(g_manualTpPips, 8), DoubleToString(g_manualTpMoney, 8),
      g_manualTpVirtual ? "true" : "false",
      g_virtualSlTpEnabled ? "true" : "false",
      g_globalBE.IsTrailEnabled() ? "true" : "false", DoubleToString(g_globalBE.TrailStepPips(), 8),
      DoubleToString(g_globalBE.TrailDistancePips(), 8), BETrailCoverageName(g_globalBE.TrailCoverage()));
   // Close on Reversal appended outside the format above, which is already
   // near StringFormat's argument limit. Same object, one more group.
   return StringSubstr(base, 0, StringLen(base) - 1) + ",\"reversalGuard\":" + BuildReversalGuardStateJson() + "}";
}

// Called after every accepted SET_EA_CONFIG -- and after
// SET_GLOBAL_BREAKEVEN_TRAIL, the Dashboard's write of the
// globalBreakevenTrail group's state -- so the file on disk always matches
// whatever EA_CONFIG last confirmed to the app.
void PersistEaConfigState()
{
   string filename = EaConfigStateFilename();
   int handle = FileOpen(filename, FILE_WRITE | FILE_TXT | FILE_ANSI, 0, CP_UTF8);
   if(handle == INVALID_HANDLE)
   {
      LogError(StringFormat("BridgeEA: WARNING - could not open %s for writing EA_CONFIG state (error %d)", filename, GetLastError()));
      return;
   }
   FileWriteString(handle, BuildEaConfigStateJson());
   FileClose(handle);
}

// Accumulates one "label effective (Inputs seed); " note per field that
// disagrees, and bumps count -- the same shape HandleSetEaConfig's `notes`
// clamp-reporting already uses, reused here for restore-vs-Inputs diffs.
void EaConfigNoteDiffD(string &diffs, int &count, string label, double effective, double seed)
{
   if(effective == seed)
      return;
   diffs += StringFormat("%s %s (Inputs %s); ", label, DoubleToString(effective, 4), DoubleToString(seed, 4));
   count++;
}

void EaConfigNoteDiffI(string &diffs, int &count, string label, int effective, int seed)
{
   if(effective == seed)
      return;
   diffs += StringFormat("%s %d (Inputs %d); ", label, effective, seed);
   count++;
}

void EaConfigNoteDiffB(string &diffs, int &count, string label, bool effective, bool seed)
{
   if(effective == seed)
      return;
   diffs += StringFormat("%s %s (Inputs %s); ", label, effective ? "true" : "false", seed ? "true" : "false");
   count++;
}

//+------------------------------------------------------------------+
//| Called once from OnInit, AFTER RescueInitConfig()/                |
//| GridBreakevenInitConfig() and the killSwitch/basketScope/          |
//| globalBreakeven/trail seeding in BridgeEA.mq5 have all run -- so   |
//| every g_*Seed already holds the Inputs-clamped value this compares |
//| against, and BEFORE g_globalBE.Init() reads g_globalBEThresholdMoney|
//| and the g_globalBETrail* globals, so a restored threshold or trail |
//| setting takes effect immediately rather than on the next write.    |
//|                                                                    |
//| Applies the SAME clamps HandleSetEaConfig uses for every field,    |
//| because a snapshot written by an older, less strict build (or      |
//| hand-edited on disk) is exactly as untrusted as a value arriving   |
//| fresh over the wire.                                               |
//+------------------------------------------------------------------+
void RestoreEaConfigState()
{
   string filename = EaConfigStateFilename();
   if(!FileIsExist(filename))
   {
      LogInfo("BridgeEA: no EA_CONFIG snapshot found - running with Inputs-seeded defaults");
      return;
   }

   string json = ReadWholeFile(filename);
   if(StringLen(json) == 0)
   {
      LogWarn(StringFormat("BridgeEA: WARNING - EA_CONFIG snapshot %s is empty or unreadable; running with Inputs-seeded defaults", filename));
      return;
   }

   string rescueJson = "", killSwitchJson = "", gridBreakevenJson = "", basketScopeJson = "", globalBreakevenJson = "";
   bool haveRescue          = JsonExtractObject(json, "rescue", rescueJson);
   bool haveKillSwitch      = JsonExtractObject(json, "killSwitch", killSwitchJson);
   bool haveGridBreakeven   = JsonExtractObject(json, "gridBreakeven", gridBreakevenJson);
   bool haveBasketScope     = JsonExtractObject(json, "basketScope", basketScopeJson);
   bool haveGlobalBreakeven = JsonExtractObject(json, "globalBreakeven", globalBreakevenJson);
   string manualRiskJson = "";
   bool haveManualRisk = JsonExtractObject(json, "manualRiskGuard", manualRiskJson);
   string manualTpJson = "";
   bool haveManualTp = JsonExtractObject(json, "manualTpGuard", manualTpJson);
   string reversalJson = "";
   bool haveReversal = JsonExtractObject(json, "reversalGuard", reversalJson);
   string virtualSlTpJson = "";
   bool haveVirtualSlTp = JsonExtractObject(json, "virtualSlTp", virtualSlTpJson);
   string globalBETrailJson = "";
   bool haveGlobalBETrail = JsonExtractObject(json, "globalBreakevenTrail", globalBETrailJson);
   if(!haveRescue && !haveKillSwitch && !haveGridBreakeven && !haveBasketScope && !haveGlobalBreakeven && !haveManualRisk && !haveManualTp
      && !haveGlobalBETrail && !haveVirtualSlTp && !haveReversal)
   {
      LogWarn(StringFormat("BridgeEA: WARNING - EA_CONFIG snapshot %s has no readable group; running with Inputs-seeded defaults", filename));
      return;
   }

   if(haveRescue)
   {
      double v = 0;
      if(JsonExtractNumber(rescueJson, "maxConcurrent", v))
         g_rescueMaxConcurrent = RescueClampI((int)MathRound(v), kRescueMinConcurrent, kRescueMaxConcurrentCap);
      if(JsonExtractNumber(rescueJson, "defaultHedgeRatio", v))
         g_rescueDefaultHedgeRatio = RescueClampD(v, kRescueMinHedgeRatio, kRescueMaxHedgeRatio);
      if(JsonExtractNumber(rescueJson, "defaultHedgeSlDistance", v))
         g_rescueDefaultHedgeSlDistance = RescueClampD(v, kRescueMinHedgeSlDistance, kRescueMaxHedgeSlDistance);
      if(JsonExtractNumber(rescueJson, "defaultHarvest", v))
         g_rescueDefaultHarvest = RescueClampD(v, kRescueMinHarvest, kRescueMaxHarvest);
      if(JsonExtractNumber(rescueJson, "defaultHarvestGiveBackPct", v))
         g_rescueHarvestGiveBackPct = RescueClampD(v, kRescueMinGiveBackPct, kRescueMaxGiveBackPct);
      bool b = false;
      if(JsonExtractBool(rescueJson, "defaultDeleverage", b))
         g_rescueDeleverageDefault = b;
      if(JsonExtractNumber(rescueJson, "defaultDeleverageReinvestPct", v))
         g_rescueDeleverageReinvestPct = RescueClampD(v, kRescueMinReinvestPct, kRescueMaxReinvestPct);
      if(JsonExtractNumber(rescueJson, "rehedgeUsd", v))
         g_rescueRehedgeUsd = RescueClampD(v, kRescueMinRehedgeUsd, kRescueMaxRehedgeUsd);
      if(JsonExtractNumber(rescueJson, "maxCyclesCeiling", v))
         g_rescueMaxCyclesCeiling = RescueClampI((int)MathRound(v), kRescueMinCyclesCeiling, kRescueMaxCyclesCeilingCap);
      if(JsonExtractNumber(rescueJson, "maxHedgesCeiling", v))
         g_rescueMaxHedgesCeiling = RescueClampI((int)MathRound(v), kRescueMinHedgesCeiling, kRescueMaxHedgesCeilingCap);
      if(JsonExtractNumber(rescueJson, "maxLossMoney", v))
         g_rescueMaxLossMoney = RescueClampD(v, kRescueMinLossMoney, kRescueMaxLossMoney);
   }

   if(haveKillSwitch)
   {
      double v = 0;
      // Same 0-special-case as OnInit/HandleSetEaConfig: 0 disables the
      // kill-switch and passes through untouched.
      if(JsonExtractNumber(killSwitchJson, "maxDrawdownPercent", v))
      {
         double c = v;
         if(c != 0.0)
         {
            if(c < kMinDrawdownPercent) c = kMinDrawdownPercent;
            if(c > kMaxDrawdownPercentCeiling) c = kMaxDrawdownPercentCeiling;
         }
         g_maxDrawdownPercent = c;
      }
      bool b = false;
      if(JsonExtractBool(killSwitchJson, "preferHedgeOnTrip", b))
         g_killSwitchPreferHedge = b;
   }

   if(haveGridBreakeven)
   {
      bool b = false;
      if(JsonExtractBool(gridBreakevenJson, "enabled", b))
         g_gridBEEnabled = b;
      double v = 0;
      if(JsonExtractNumber(gridBreakevenJson, "triggerPoints", v))
         g_gridBETriggerPoints = GridBEClamp(v, kGridBEMinTrigger, kGridBEMaxTriggerPoints);
      if(JsonExtractNumber(gridBreakevenJson, "triggerMoney", v))
         g_gridBETriggerMoney = GridBEClamp(v, kGridBEMinTrigger, kGridBEMaxTriggerMoney);
   }

   if(haveBasketScope)
   {
      bool b = false;
      if(JsonExtractBool(basketScopeJson, "includeManual", b))
         g_manageManualPositions = b;
      if(JsonExtractBool(basketScopeJson, "includeForeign", b))
         g_manageForeignPositions = b;
      // Same dependency OnInit and HandleSetEaConfig both enforce: the wider
      // scope is never reachable without the narrower one also being on.
      if(g_manageForeignPositions && !g_manageManualPositions)
         g_manageForeignPositions = false;
   }

   if(haveGlobalBreakeven)
   {
      double v = 0;
      if(JsonExtractNumber(globalBreakevenJson, "thresholdMoney", v))
      {
         double c = v;
         if(c < kGlobalBEMinThreshold) c = kGlobalBEMinThreshold;
         if(c > kGlobalBEMaxThreshold) c = kGlobalBEMaxThreshold;
         g_globalBEThresholdMoney = c;
      }
   }

   // Restored without a sweep: OnInit runs this before the bridge handshake,
   // and the first OnTimer pass sweeps (g_manualRiskDirty starts true).
   if(haveManualRisk)
   {
      bool b = false;
      if(JsonExtractBool(manualRiskJson, "enabled", b))
         g_manualRiskEnabled = b;
      double v = 0;
      if(JsonExtractNumber(manualRiskJson, "riskPercent", v))
         g_manualRiskPercent = ManualRiskClampPercent(v);
      // An older snapshot has no `virtual` and keeps the Inputs seed.
      if(JsonExtractBool(manualRiskJson, "virtual", b))
         g_manualRiskVirtual = b;
   }

   // Same: restored without a sweep, g_manualTpDirty starts true.
   if(haveManualTp)
   {
      bool b = false;
      if(JsonExtractBool(manualTpJson, "enabled", b))
         g_manualTpEnabled = b;
      string m = "";
      ENUM_MANUAL_TP_MODE parsed = MANUAL_TP_PIPS;
      if(JsonExtractString(manualTpJson, "mode", m) && ManualTpModeFromName(m, parsed))
         g_manualTpMode = parsed;
      double v = 0;
      if(JsonExtractNumber(manualTpJson, "pips", v))
         g_manualTpPips = ManualTpClampPips(v);
      if(JsonExtractNumber(manualTpJson, "money", v))
         g_manualTpMoney = ManualTpClampMoney(v);
      // An older snapshot has no `virtual` and keeps the Inputs seed.
      if(JsonExtractBool(manualTpJson, "virtual", b))
         g_manualTpVirtual = b;
   }

   // Close on Reversal. An older snapshot has no such group and keeps the
   // Inputs seed; remembered peaks live in their own GlobalVariables.
   if(haveReversal)
   {
      string ignored = "";
      ReversalGuardReadGroup(reversalJson, ignored, false);
   }

   // Virtual SL/TP switch. An older snapshot has no such group and leaves the
   // Inputs-seeded value alone. Levels already held are restored separately
   // (VirtualSlTpRestore) and are not governed by this switch.
   if(haveVirtualSlTp)
   {
      bool b = false;
      if(JsonExtractBool(virtualSlTpJson, "enabled", b))
         g_virtualSlTpEnabled = b;
   }

   // Trail Past Breakeven: into the globals g_globalBE.Init reads straight
   // after this returns, so a restored trail is live from the first sweep
   // (BridgeEA.mq5's GlobalBETrailRestoreGroup, same clamps as a live write).
   if(haveGlobalBETrail)
      GlobalBETrailRestoreGroup(globalBETrailJson);

   // Diff every restored field against the Inputs-clamped seed and say so
   // loudly wherever they disagree -- see this file's header comment.
   string diffs = "";
   int overrideCount = 0;
   EaConfigNoteDiffI(diffs, overrideCount, "rescue.maxConcurrent", g_rescueMaxConcurrent, g_rescueSeedMaxConcurrent);
   EaConfigNoteDiffD(diffs, overrideCount, "rescue.defaultHedgeRatio", g_rescueDefaultHedgeRatio, g_rescueSeedDefaultHedgeRatio);
   EaConfigNoteDiffD(diffs, overrideCount, "rescue.defaultHedgeSlDistance", g_rescueDefaultHedgeSlDistance, g_rescueSeedDefaultHedgeSlDistance);
   EaConfigNoteDiffD(diffs, overrideCount, "rescue.defaultHarvest", g_rescueDefaultHarvest, g_rescueSeedDefaultHarvest);
   EaConfigNoteDiffD(diffs, overrideCount, "rescue.defaultHarvestGiveBackPct", g_rescueHarvestGiveBackPct, g_rescueSeedHarvestGiveBackPct);
   EaConfigNoteDiffB(diffs, overrideCount, "rescue.defaultDeleverage", g_rescueDeleverageDefault, g_rescueSeedDeleverageDefault);
   EaConfigNoteDiffD(diffs, overrideCount, "rescue.defaultDeleverageReinvestPct", g_rescueDeleverageReinvestPct, g_rescueSeedDeleverageReinvestPct);
   EaConfigNoteDiffD(diffs, overrideCount, "rescue.rehedgeUsd", g_rescueRehedgeUsd, g_rescueSeedRehedgeUsd);
   EaConfigNoteDiffI(diffs, overrideCount, "rescue.maxCyclesCeiling", g_rescueMaxCyclesCeiling, g_rescueSeedMaxCyclesCeiling);
   EaConfigNoteDiffI(diffs, overrideCount, "rescue.maxHedgesCeiling", g_rescueMaxHedgesCeiling, g_rescueSeedMaxHedgesCeiling);
   EaConfigNoteDiffD(diffs, overrideCount, "rescue.maxLossMoney", g_rescueMaxLossMoney, g_rescueSeedMaxLossMoney);
   EaConfigNoteDiffD(diffs, overrideCount, "killSwitch.maxDrawdownPercent", g_maxDrawdownPercent, g_maxDrawdownPercentSeed);
   EaConfigNoteDiffB(diffs, overrideCount, "killSwitch.preferHedgeOnTrip", g_killSwitchPreferHedge, g_killSwitchPreferHedgeSeed);
   EaConfigNoteDiffB(diffs, overrideCount, "gridBreakeven.enabled", g_gridBEEnabled, g_gridBESeedEnabled);
   EaConfigNoteDiffD(diffs, overrideCount, "gridBreakeven.triggerPoints", g_gridBETriggerPoints, g_gridBESeedTriggerPoints);
   EaConfigNoteDiffD(diffs, overrideCount, "gridBreakeven.triggerMoney", g_gridBETriggerMoney, g_gridBESeedTriggerMoney);
   EaConfigNoteDiffB(diffs, overrideCount, "basketScope.includeManual", g_manageManualPositions, g_manageManualPositionsSeed);
   EaConfigNoteDiffB(diffs, overrideCount, "basketScope.includeForeign", g_manageForeignPositions, g_manageForeignPositionsSeed);
   EaConfigNoteDiffD(diffs, overrideCount, "globalBreakeven.thresholdMoney", g_globalBEThresholdMoney, g_globalBEThresholdMoneySeed);
   EaConfigNoteDiffB(diffs, overrideCount, "manualRiskGuard.enabled", g_manualRiskEnabled, g_manualRiskEnabledSeed);
   EaConfigNoteDiffD(diffs, overrideCount, "manualRiskGuard.riskPercent", g_manualRiskPercent, g_manualRiskPercentSeed);
   EaConfigNoteDiffB(diffs, overrideCount, "manualRiskGuard.virtual", g_manualRiskVirtual, g_manualRiskVirtualSeed);
   EaConfigNoteDiffB(diffs, overrideCount, "manualTpGuard.enabled", g_manualTpEnabled, g_manualTpEnabledSeed);
   EaConfigNoteDiffI(diffs, overrideCount, "manualTpGuard.mode", (int)g_manualTpMode, (int)g_manualTpModeSeed);
   EaConfigNoteDiffD(diffs, overrideCount, "manualTpGuard.pips", g_manualTpPips, g_manualTpPipsSeed);
   EaConfigNoteDiffD(diffs, overrideCount, "manualTpGuard.money", g_manualTpMoney, g_manualTpMoneySeed);
   EaConfigNoteDiffB(diffs, overrideCount, "manualTpGuard.virtual", g_manualTpVirtual, g_manualTpVirtualSeed);
   EaConfigNoteDiffB(diffs, overrideCount, "reversalGuard.enabled", g_reversalEnabled, g_reversalEnabledSeed);
   EaConfigNoteDiffD(diffs, overrideCount, "reversalGuard.armMoney", g_reversalArmMoney, g_reversalArmMoneySeed);
   EaConfigNoteDiffD(diffs, overrideCount, "reversalGuard.givebackPercent", g_reversalGivebackPct, g_reversalGivebackPctSeed);
   EaConfigNoteDiffD(diffs, overrideCount, "reversalGuard.lockMoney", g_reversalLockMoney, g_reversalLockMoneySeed);
   EaConfigNoteDiffB(diffs, overrideCount, "reversalGuard.candleSignal", g_reversalCandle, g_reversalCandleSeed);
   EaConfigNoteDiffI(diffs, overrideCount, "reversalGuard.timeframe", (int)g_reversalTf, (int)g_reversalTfSeed);
   EaConfigNoteDiffD(diffs, overrideCount, "reversalGuard.minBodyPoints", g_reversalMinBodyPoints, g_reversalMinBodyPointsSeed);
   EaConfigNoteDiffB(diffs, overrideCount, "virtualSlTp.enabled", g_virtualSlTpEnabled, g_virtualSlTpEnabledSeed);
   EaConfigNoteDiffB(diffs, overrideCount, "globalBreakevenTrail.enabled", g_globalBETrailEnabled, g_globalBETrailEnabledSeed);
   EaConfigNoteDiffD(diffs, overrideCount, "globalBreakevenTrail.stepPips", g_globalBETrailStepPips, g_globalBETrailStepPipsSeed);
   EaConfigNoteDiffD(diffs, overrideCount, "globalBreakevenTrail.distancePips", g_globalBETrailDistancePips, g_globalBETrailDistancePipsSeed);
   EaConfigNoteDiffI(diffs, overrideCount, "globalBreakevenTrail.coverage", (int)g_globalBETrailCoverage, (int)g_globalBETrailCoverageSeed);

   if(overrideCount > 0)
   {
      LogWarn(StringFormat("BridgeEA: WARNING - EA_CONFIG snapshot restored %d override(s) that MT5's Inputs dialog does NOT reflect: %s"
                  "Use the app's EA Tuning screen (or delete %s) to change what is actually running.",
                  overrideCount, diffs, filename));
      Comment(StringFormat("EA_CONFIG restored %d override(s) from a previous session -- Inputs dialog does NOT reflect what is running. See Experts log.",
                            overrideCount));
   }
   else
      LogInfo("BridgeEA: EA_CONFIG snapshot restored - matches Inputs-seeded defaults, nothing overridden");
}

void HandleRescueHedge(const string &payloadJson)
{
   string mode = "";
   if(!JsonExtractString(payloadJson, "mode", mode) || StringLen(mode) == 0)
   {
      LogError("BridgeEA: RESCUE_HEDGE rejected - missing mode: " + payloadJson);
      return;
   }

   double ticketField;
   if(!JsonExtractNumber(payloadJson, "ticket", ticketField) || ticketField <= 0)
   {
      LogError("BridgeEA: RESCUE_HEDGE rejected - missing/invalid ticket: " + payloadJson);
      return;
   }
   ulong ticket = (ulong)ticketField;

   string rescueId = "";
   JsonExtractString(payloadJson, "rescueId", rescueId);
   if(StringLen(rescueId) == 0)
      rescueId = StringFormat("rescue-%I64u", ticket);

   if(mode == "ARM")
   {
      string reason = "";

      // G10 first: on a netting account there is no honest automatic
      // behaviour to offer, and the app is told so it can explain rather
      // than leave a button that does something else.
      if(!RescueCheckAccountMode(reason))
      {
         SendRescueRejected(rescueId, ticket, reason);
         return;
      }
      if(!RescueCheckTradingAllowed(reason))
      {
         SendRescueRejected(rescueId, ticket, reason);
         return;
      }
      if(!RescueCheckAdoptable(ticket, reason))
      {
         SendRescueRejected(rescueId, ticket, reason);
         return;
      }

      int slotIdx = AllocateRescueSlot();
      if(slotIdx < 0)
      {
         SendRescueRejected(rescueId, ticket, "no free rescue slot");
         return;
      }

      // PositionSelectByTicket already succeeded inside RescueCheckAdoptable.
      PositionSelectByTicket(ticket);

      int ri = AppendRescueSlot();
      g_rescues[ri].active            = true;
      g_rescues[ri].slotIdx           = slotIdx;
      g_rescues[ri].rescueId          = rescueId;
      g_rescues[ri].hostTicket        = ticket;
      g_rescues[ri].hostMagic         = (long)PositionGetInteger(POSITION_MAGIC);
      g_rescues[ri].symbol            = PositionGetString(POSITION_SYMBOL);
      g_rescues[ri].hostIsBuy         = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
      g_rescues[ri].hostVolumeAtArm   = PositionGetDouble(POSITION_VOLUME);
      g_rescues[ri].hostOpenPrice     = PositionGetDouble(POSITION_PRICE_OPEN);
      g_rescues[ri].state             = RESCUE_ARMED;
      g_rescues[ri].hedgeTicket       = 0;
      g_rescues[ri].hedgeInFlight     = 0;
      g_rescues[ri].realizedHedgePnl  = 0;
      g_rescues[ri].realizedHedgeCost = 0;
      g_rescues[ri].realizedHostPnl   = 0;
      g_rescues[ri].lastHedgeExitPrice= 0;
      g_rescues[ri].hedgePeakProfit   = 0;
      g_rescues[ri].harvestArmed      = false;
      g_rescues[ri].harvestFloorLogged= false;
      g_rescues[ri].creditBufferCash  = 0;
      g_rescues[ri].totalShavedVolume = 0;
      g_rescues[ri].totalLossRealized = 0;
      g_rescues[ri].shaveInFlight     = 0;
      g_rescues[ri].shaveSubmitTick   = 0;
      g_rescues[ri].cyclesDone        = 0;
      g_rescues[ri].hedgesOpened      = 0;
      g_rescues[ri].failedSubmits     = 0;
      g_rescues[ri].armedAt           = TimeCurrent();
      g_rescues[ri].endReason         = RESCUE_END_NONE;

      // Every payload figure is clamped EA-side regardless of what the
      // schema allowed -- a schema is advice to a well-behaved client, not
      // a safety boundary.
      double ratio = g_rescueDefaultHedgeRatio;
      JsonExtractNumber(payloadJson, "hedgeRatio", ratio);
      g_rescues[ri].hedgeRatio = MathMax(0.01, MathMin(1.0, ratio)); // G1's mirror: never above 1.0

      double slDistance = RescueDefaultHedgeSlDistance(g_rescues[ri].symbol);
      // "hedgeSlUsd" is the deprecated spelling. Both are read so a
      // version-skewed app cannot silently lose the stop it asked for and
      // have the rescue arm on one nobody chose.
      if(!JsonExtractNumber(payloadJson, "hedgeSlDistance", slDistance))
         JsonExtractNumber(payloadJson, "hedgeSlUsd", slDistance);
      g_rescues[ri].hedgeSlDistance = MathMax(0.01, slDistance); // G3: never 0
      g_rescues[ri].rehedgeDistance = g_rescueRehedgeUsd;

      double harvest = g_rescueDefaultHarvest;
      JsonExtractNumber(payloadJson, "harvestMoney", harvest);
      g_rescues[ri].harvestMoney = MathMax(0.0, harvest);

      // Snapshotted at ARM like every other economic parameter. Raising the
      // give-back on a running rescue would not merely refuse something --
      // it would CLOSE a hedge that is currently allowed to run, which the
      // governing invariant at the top of this file forbids outright.
      double giveBack = g_rescueHarvestGiveBackPct;
      JsonExtractNumber(payloadJson, "harvestGiveBackPct", giveBack);
      g_rescues[ri].harvestGiveBackPct = RescueClampD(giveBack, kRescueMinGiveBackPct, kRescueMaxGiveBackPct);

      // Same reasoning, and more sharply: switching deleveraging on mid-
      // rescue would make a settings edit start CLOSING part of the
      // trader's position.
      bool deleverage = g_rescueDeleverageDefault;
      JsonExtractBool(payloadJson, "deleverage", deleverage);
      g_rescues[ri].deleverageEnabled = deleverage;

      double reinvest = g_rescueDeleverageReinvestPct;
      JsonExtractNumber(payloadJson, "deleverageReinvestPct", reinvest);
      g_rescues[ri].deleverageReinvestPct = RescueClampD(reinvest, kRescueMinReinvestPct, kRescueMaxReinvestPct);

      double target = 0; // 0 = flat, the shipped default
      JsonExtractNumber(payloadJson, "netTargetMoney", target);
      g_rescues[ri].netTargetMoney = target; // may be negative: "get me out at -50 instead of -200"

      double abortLoss = g_rescueMaxLossMoney;
      JsonExtractNumber(payloadJson, "abortLossMoney", abortLoss);
      g_rescues[ri].abortLossMoney = MathMax(0.0, abortLoss); // 0 = no automatic abort

      double cyclesField = g_rescueMaxCyclesCeiling;
      JsonExtractNumber(payloadJson, "maxCycles", cyclesField);
      g_rescues[ri].maxCycles = (int)MathMax(1, MathMin(g_rescueMaxCyclesCeiling, cyclesField));

      g_rescues[ri].baselineNet = RescueHostFloating(ri);

      LogInfo(StringFormat("BridgeEA: rescue %s ARMED on #%I64u (%s %s %.2f lots, floating %.2f) - hedge %.0f%%, target %.2f, %s",
                  rescueId, ticket, g_rescues[ri].symbol,
                  g_rescues[ri].hostIsBuy ? "BUY" : "SELL",
                  g_rescues[ri].hostVolumeAtArm, g_rescues[ri].baselineNet,
                  g_rescues[ri].hedgeRatio * 100.0, g_rescues[ri].netTargetMoney,
                  g_rescues[ri].abortLossMoney > 0
                     ? StringFormat("abort at -%.2f", g_rescues[ri].abortLossMoney)
                     : "NO automatic abort - you are the stop"));

      RescueSubmitHedge(ri);
      SendRescueStatus();
      return;
   }

   int ri = FindRescueByHostTicket(ticket);
   if(ri < 0)
   {
      SendRescueRejected(rescueId, ticket, StringFormat("no rescue is running on #%I64u", ticket));
      return;
   }

   if(mode == "RELEASE")
   {
      // Stop managing, leave both positions exactly where they are. The
      // trader's call -- but it leaves a hedge that still has a stop and
      // nothing watching it, so say so rather than reporting a clean stop.
      LogWarn(StringFormat("BridgeEA: rescue %s RELEASED on #%I64u - no longer managed. %s",
                  g_rescues[ri].rescueId, ticket,
                  g_rescues[ri].hedgeTicket != 0
                     ? "The hedge is STILL OPEN and no longer being watched."
                     : "No hedge was open."));
      g_rescues[ri].endReason = RESCUE_END_USER;
      RescueFinish(ri, RESCUE_ABORTED);
      return;
   }
   if(mode == "FLATTEN_HEDGE")
   {
      RescueBeginClose(ri, RESCUE_END_USER, false);
      SendRescueStatus();
      return;
   }
   if(mode == "FLATTEN_BOTH")
   {
      RescueBeginClose(ri, RESCUE_END_USER, true);
      SendRescueStatus();
      return;
   }

   SendRescueRejected(rescueId, ticket, StringFormat("unknown mode '%s'", mode));
}
