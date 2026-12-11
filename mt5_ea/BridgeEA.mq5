//+------------------------------------------------------------------+
//|                                                     BridgeEA.mq5 |
//|                                          Trade Manager Ecosystem |
//+------------------------------------------------------------------+
//
// Connects to the vps_bridge TCP relay (default 127.0.0.1:5555) and executes
// EXECUTE_ORDER instructions as multi-tranche positions.
//
// Wire protocol (must stay in sync with vps_bridge/src/tcp/tcpBridge.ts,
// vps_bridge/src/relay.ts and vps_bridge/src/schemas/*.ts):
//   - Newline-delimited JSON objects, shape {"type": "...", "payload": {...}}.
//   - This hop is loopback-only and is NOT HMAC-signed or TLS-wrapped; the
//     bridge signs/verifies HMAC only on the WSS hop to the Android client.
//   - On every fresh connect (initial or reconnect), the EA first sends a
//     flat (non-enveloped) INIT handshake --
//     {"action":"INIT","account_id":"<ACCOUNT_LOGIN>[:<InpAccountInstanceLabel>]","broker":<TERMINAL_COMPANY>} --
//     so the bridge's active_terminals registry can key this socket by
//     account_id for multi-account routing and Trade Copier broadcast mode
//     (see vps_bridge/src/tcp/tcpBridge.ts). ACCOUNT_INFO follows immediately after.
//     account_id is the live ACCOUNT_LOGIN, optionally suffixed with
//     InpAccountInstanceLabel to distinguish EA instances sharing one login
//     (see EaAccountId()). PollSocket() forces a reconnect whenever
//     ACCOUNT_LOGIN changes under an already-connected socket (the trader
//     switched accounts without an EA restart), so this identity never goes
//     stale for the socket's lifetime.
//   - Outbound  : INIT (on connect, see above), ACCOUNT_INFO (on connect), TICK (per changed quote),
//                 TRADE_UPDATE (fill/partial/close/reject/modify, with
//                 tranche/profit/commission/swap/latencyMs, and -- on a
//                 traceable EXECUTE_ORDER entry fill only -- the Phase 7
//                 end-to-end execution trace tMobileSentMs/tVpsReceivedMs/
//                 tEaReceivedMs/tBrokerFilledMs/executionLatencyMs), BASKET_STATUS
//                 (periodic floating P&L snapshot while positions are open),
//                 PONG (reply to the bridge's heartbeat PING, see below),
//                 EMERGENCY_HALT (Phase RISK/13: fired once, the instant the
//                 local hard equity kill-switch trips (configurable ceiling,
//                 InpMaxAccountDrawdownPercent, 0 = disabled) -- see
//                 CheckEquityKillSwitch), MARKET_REGIME (Phase 13: Ranging/
//                 Trending classification + ADX/ATR/SMA-slope, broadcast on
//                 each new M1 candle and at least once every
//                 InpRegimeBroadcastSeconds -- see MarketRegimeAnalyzer.mqh),
//                 GRID_WARNING (Distance-Aware Grid Deployment Guard: a
//                 Dormant/Pending grid's range was touched by price but ADX
//                 re-evaluated still trending, so it stays dormant -- see
//                 StrategyXGrid.mqh's DormantGridUpdate/SendGridWarning),
//                 AUTO_STRATEGY_STATUS (Dashboard Auto-Strategy toggle:
//                 confirms g_AutoStrategyActive's current state back to
//                 Android after every ENABLE_AUTO_STRATEGY/
//                 DISABLE_AUTO_STRATEGY this EA processes -- see
//                 HandleSetAutoStrategy/SendAutoStrategyStatus),
//                 MARKET_WATCH_SYMBOLS (Dynamic Symbol Synchronization: the
//                 names of every symbol this broker offers, sent on each
//                 fresh connect and on demand -- see SendMarketWatchSymbols),
//                 SYMBOL_INFO (Multi-Symbol Price
//                 Streaming: point/digits/tickValue/tickSize/volumeMin/
//                 volumeMax/volumeStep/spreadPoints/contractSize for one
//                 symbol -- sent immediately for each symbol a SUBSCRIBE_
//                 SYMBOLS names, same shape as ACCOUNT_INFO's own `symbol`
//                 block -- see BuildSymbolInfoJson/HandleSubscribeSymbols).
//   - Inbound   : EXECUTE_ORDER (envelope carries the app's `timestamp` as
//                 t_mobile_sent and the bridge's own `tVpsReceivedMs`, both
//                 optional/backward-compatible), CLOSE_POSITION (manual
//                 force-close by ticket), SET_GLOBAL_BREAKEVEN (toggle),
//                 SET_GLOBAL_BREAKEVEN_TRAIL (arms the fee-inclusive
//                 trailing stop layered on top of the lock above),
//                 DEPLOY_STRATEGY_X (price-range grid, see StrategyXGrid.mqh),
//                 DEPLOY_STRATEGY_Z_VWAP (standing XAUUSD VWAP-fade scalp, see
//                 StrategyZ_VWAP.mqh),
//                 ENABLE_AUTO_STRATEGY / DISABLE_AUTO_STRATEGY
//                 (Dashboard Auto-Strategy toggle: arms/disarms every
//                 autonomous entry-triggering call in OnTick, including the
//                 Staggered/TWAP Execution Engine's slice queue -- disabling
//                 instantly clears any in-flight queue, see
//                 StrategyXGrid.mqh's ClearStaggeredQueues), and the Basket &
//                 Execution Control Tools (see BasketManager.mqh):
//                 CANCEL_PENDINGS, CLOSE_ALL, NUKE_ALL, SET_BASKET_TARGET,
//                 SET_BASKET_EQUITY_TRAIL, SCALE_OUT, SET_TIME_EXIT_RULE --
//                 REVERSE_ALL (closes every owned position and reopens the
//                 same volume on the opposite side, mirroring each one's SL
//                 distance), PANIC_BREAKEVEN (force-locks every currently-
//                 winning position to its own fee-inclusive breakeven right
//                 now, bypassing GlobalBreakevenManager's threshold arming) --
//                 all forwarded here from Android by the bridge.
//                 GET_MARKET_WATCH_SYMBOLS is bridge-originated (not from the
//                 app): a no-payload request for a fresh symbol catalogue
//                 export, answered with MARKET_WATCH_SYMBOLS. SUBSCRIBE_SYMBOLS
//                 (Multi-Symbol Price Streaming: {"symbols":[...]}, broker-
//                 native spellings) replaces this EA's extra watch-list
//                 wholesale -- each named symbol is SymbolSelect'ed into
//                 Market Watch, answered immediately with one SYMBOL_INFO
//                 and (if a tick is already available) one TICK, and then
//                 polled every OnTimer alongside the chart's own OnTick
//                 stream so TICK keeps arriving on any actual price change.
//                 This is what lets the app show live pips-mode pricing for
//                 a symbol other than the one this EA's chart happens to be
//                 attached to (e.g. BTCUSD while attached to an XAUUSD
//                 chart) from this single EA instance -- deliberately not
//                 solved by running a second EA instance on the same
//                 account, since active_terminals (vps_bridge/src/tcp/
//                 tcpBridge.ts) is keyed one-socket-per-account_id and
//                 magic-number/basket bookkeeping here is account-wide, not
//                 per-chart; a second instance would fight the first for the
//                 bridge connection and double-manage its positions. PING is a
//                 lightweight heartbeat the bridge sends every
//                 config.heartbeat.intervalMs (vps_bridge/src/tcp/tcpBridge.ts,
//                 default 3s) to every connected terminal; this EA answers
//                 with PONG and, independent of that, treats ANY inbound
//                 message (including PING) as proof the bridge link is
//                 alive. If nothing at all arrives for InpWatchdogDisconnectSec
//                 (default 15s -- CLAUDE.md Phase 6 disconnect watchdog),
//                 CheckBridgeWatchdog optionally cancels this EA's own
//                 pending orders (e.g. unfilled Strategy X Grid legs) so a
//                 silently dead link -- socket still reports "connected" but
//                 the bridge process is gone/unreachable -- can't leave a
//                 grid deploying blind. This is independent of, and in
//                 addition to, ConnectBridge/TryReconnect's own socket-level
//                 reconnect loop, which only fires once the OS actually
//                 reports the socket as closed/erroring.
//
// EXECUTE_ORDER.volume is ALWAYS a literal lot size, unconditionally --
// there is no risk-percent interpretation on this wire message, and no
// input to opt into one (see "=== Risk & Position Sizing ===" above). Every
// order-sizing path in the app -- both the Place Order screen's "Risk %"
// mode and its "Lots" mode, plus Scale In -- already resolves to a literal
// lot number client-side before it ever builds an EXECUTE_ORDER payload
// (android_app's RiskCalculator.calculateLotSize, called before the wire
// send, never after). This file used to have a risk-percent-by-default
// input (InpVolumeIsRiskPercent) that disagreed with that, so a trader's
// "1 lot" was silently read as "1% of account balance," multi-tranche-split
// into three grossly oversized positions. Strategy deploys that genuinely
// want risk-percent sizing (DEPLOY_STRATEGY_X/ENVELOPES/TREND/Grid) use
// their own explicit, unambiguous `riskPercent`/`totalRiskPercent` wire
// field instead -- this file's CalculateLotSize is still the shared
// risk%-to-lots converter for all of those, untouched by this change.
//
// Each order is split into up to three simultaneous tranches (Lot Splitting
// per CLAUDE.md): A-Scalp (TP1), B-Structure (TP2), C-Runner (Chandelier
// trail, no fixed TP). When tranche A closes on its take-profit, the
// Fee-Inclusive Breakeven Lock (FIBL) module moves the SL of the surviving
// tranches to Entry + Spread + Commission + Swap + buffer.
//
// Two independent ways a Runner (tranche C) position can be closed:
//   (A) Autonomous -- the existing Chandelier ATR trailing stop tightens its
//       SL every InpChandelierCheckSec until the market stops it out.
//   (B) Manual -- a CLOSE_POSITION command from Android force-closes it (or
//       any position this EA owns) immediately via OrderSendAsync.
//
// GlobalBreakevenManager tracks total floating profit across *all* of this
// EA's open positions (every group/tranche, i.e. every magic number >=
// InpMagicBase) and, once armed and that total crosses
// InpGlobalBEThresholdMoney, moves every winning leg's SL to its own
// fee-inclusive breakeven -- the same FIBL formula, applied basket-wide
// instead of per-group. See the class below for the precise (best-effort,
// documented) semantics.
//
// Requirements to run:
//   - Tools > Options > Expert Advisors > "Allow Algo Trading".
//   - Tools > Options > Expert Advisors > "Allow WebRequest for listed URL"
//     must include 127.0.0.1 (native Socket* calls are gated by this list).
//   - A hedging-mode account is required to hold independent same-symbol
//     tranches; on a netting account the broker merges them into one net
//     position and per-tranche SL/TP tracking will not behave as designed.
//
// Strategy Tester (forward/backtesting without a live vps_bridge):
//   MQLInfoInteger(MQL_TESTER) is true for every Strategy Tester run
//   (backtest, optimization pass, or visual mode) and false on a live/demo
//   chart. IsTesterMode() gates ConnectBridge/TryReconnect/PollSocket so a
//   backtest never wastes time on a socket it has nothing to reach, and
//   SendTickUpdate is skipped for the same reason (SendLine already no-ops
//   safely on a closed socket, but building the JSON for a destination that
//   will never read it is wasted tick-loop work per CLAUDE.md's <10ms
//   budget). With InpTesterAutoTrade enabled, TesterDriverOnTick()
//   synthesizes EXECUTE_ORDER commands straight off the tester's simulated
//   ticks every InpTesterOrderEveryNBars closed bars, feeding them through
//   the exact same HandleExecuteOrder -> OpenTrancheGroup path a real
//   bridge command would -- so multi-tranche splitting, FIBL, and the
//   Chandelier trail can all be exercised in a backtest with zero network
//   dependency. Strategy X Grid (DEPLOY_STRATEGY_X) isn't synthesized by
//   this harness -- only single EXECUTE_ORDER commands are -- since it has
//   no equivalent bridge-side trigger to fire on a bar cadence; test it in
//   Strategy Tester's Visual Mode with manual chart clicks instead if
//   needed.
//
#property copyright "Trade Manager Ecosystem"
#property version   "4.50"
#property description "Bridges MT5 to the vps_bridge TCP relay: account snapshot, live quotes, multi-tranche async execution, FIBL, Chandelier trailing runner, Strategy X Grid."

#include "Logging.mqh"
#include "MagicBands.mqh"
#include "Common.mqh"
#include "VirtualSlTp.mqh"
#include "StrategyXGrid.mqh"
#include "StrategyZ_VWAP.mqh"
#include "StrategyN_NightScalp.mqh"
#include "StrategyS_Swing.mqh"
#include "BasketManager.mqh"
#include "RescueHedge.mqh"
#include "MaxLotLadder.mqh"
#include "ManualRiskGuard.mqh"
#include "ManualTpGuard.mqh"
#include "ReversalGuard.mqh"
#include "ProfitCycle.mqh"
#include "TradeZones.mqh"
#include "MarketRegimeAnalyzer.mqh"
#include "MtfStructureAnalyzer.mqh"
#include "ControlPanel.mqh"

//--- inputs -----------------------------------------------------------------
input group "=== Bridge Connection ==="
input string InpBridgeHost          = "127.0.0.1"; // vps_bridge TCP host
input int    InpBridgePort          = 5555;         // vps_bridge TCP port
input int    InpSocketPollMs        = 100;          // OnTimer poll interval (ms)
input int    InpSocketTimeoutMs     = 1000;         // SocketConnect/SocketRead timeout (ms)
input int    InpReconnectBaseMs     = 1000;         // reconnect backoff start (ms)
input int    InpReconnectMaxMs      = 15000;        // reconnect backoff cap (ms)
input string InpAccountInstanceLabel = "";          // optional suffix distinguishing this chart's EA instance when several are attached to the same logged-in account (e.g. "XGrid", "Rescue") -- each label shows up as its own account card in the app; leave blank for the default single-instance-per-login behavior

input group "=== Auto-Strategy ==="
input bool   InpAutoStrategyActiveDefault = false; // initial state; toggled at runtime via ENABLE_AUTO_STRATEGY / DISABLE_AUTO_STRATEGY from the Dashboard

input group "=== Disconnect Watchdog ==="
input bool   InpWatchdogEnabled            = true;  // watch for a silent (non-erroring) bridge link
input int    InpWatchdogDisconnectSec      = 15;    // seconds of total silence tolerated while the socket reports CONNECTED (the silently-hung-bridge case) -- see InpWatchdogReconnectGraceSec for the separate, longer allowance while the socket is disconnected and TryReconnect() is retrying
input int    InpWatchdogReconnectGraceSec  = 120;   // seconds of total silence tolerated while the socket is disconnected and actively reconnecting -- covers a routine bridge restart/redeploy (git pull/npm run build/Scheduled Task bounce) without cancelling pending grid orders
input bool   InpWatchdogAutoCancelPending  = false; // defaulted OFF 2026-11-03: the trader wants pending orders to ONLY ever be cancelled manually or by hitting TP, never by an automated watchdog trip. Leaving this true repeatedly cancelled healthy grid legs whenever HEARTBEAT_INTERVAL_MS on the bridge drifted above InpWatchdogDisconnectSec (observed: 20000ms heartbeat vs 15s fuse = cancels on a perfectly healthy link). The watchdog still LOGS every trip either way -- only the auto-cancel action is disabled. Flip back to true only if you explicitly want the EA to self-protect pendings on a dead link again.

input group "=== Risk & Position Sizing ==="
// EXECUTE_ORDER.volume is ALWAYS a literal lot size -- there is no
// risk-percent interpretation, and no input to switch one on. That knob
// used to exist (InpVolumeIsRiskPercent) and defaulted to risk-percent,
// but every real caller (the app) already resolves risk% to lots itself
// before it ever reaches the wire, so the input's "true" default silently
// reinterpreted a literal lot number as a risk percentage -- see this
// file's header comment for the incident this caused. Removed rather than
// defaulted to false, because a per-terminal input whose saved value can
// silently drift from what the wire protocol actually means is exactly
// the hazard that produced the bug; there is no longer anything to drift.
// Hard position-size cap enforced locally (CLAUDE.md). Raised from 5.0 to
// 30.0 and given a 0 = unlimited escape hatch at the account owner's
// explicit direction (docs/DRAWDOWN_AND_LOTCAP_PLAN.md), same "0 = ignore"
// convention InpMaxAccountDrawdownPercent now uses. With this at 0 and the
// drawdown ceiling also disabled, OpenTrancheGroup's own split logic
// (SplitVolumeForBroker) is the only remaining backstop against a single
// broker order exceeding SYMBOL_VOLUME_MAX -- it no longer silently
// truncates the excess away, it submits it as further orders instead.
input double InpMaxLotCap           = 30.0;          // hard position-size cap enforced locally, 0 = unlimited
input double InpSlippagePips        = 2.0;           // OrderSendAsync deviation tolerance, broker-normalized (see PipsToPoints)

// Phase 13 Hard Risk Guard -- the equity kill-switch ceiling, enforced every
// OnTick by CheckEquityKillSwitch.
//
// This was a hardcoded 10.0 const on the reasoning that a kill-switch is a
// non-negotiable safety ceiling rather than a tuning knob. It is now an
// input at the trader's explicit request, but the safety intent is kept by
// a *hard compile-time bound*: whatever is typed here is clamped into
// [kMinDrawdownPercent, kMaxDrawdownPercentCeiling] at OnInit, so a
// mistyped 500 becomes 99, not an account with no kill-switch at all. The
// bound itself is deliberately still not an input -- that is the part that
// must stay non-negotiable.
//
// Widened from [1, 25] to [1, 99] at the account owner's explicit direction
// (docs/DRAWDOWN_AND_LOTCAP_PLAN.md), with 0 carved out as a distinct
// DISABLED state rather than folded into the continuous range: 0 passes
// through OnInit's clamp untouched (see below) instead of being raised to
// kMinDrawdownPercent like every other sub-minimum value, and
// CheckEquityKillSwitch early-returns before doing any peak/floor math
// while disabled. At 99 the kill-switch only fires after equity reaches 1%
// of peak; at 0 there is no autonomous drawdown protection at all. Both are
// reachable from the app (SET_EA_CONFIG), by design.
//
// Read g_maxDrawdownPercent, never InpMaxAccountDrawdownPercent, everywhere
// below: the input is raw trader entry, the global is the clamped value
// actually enforced.
const double kMinDrawdownPercent       = 1.0;
const double kMaxDrawdownPercentCeiling = 99.0;
input double InpMaxAccountDrawdownPercent = 80.0;   // equity kill-switch ceiling %, 0 = off, else 1-99
// What InpMaxAccountDrawdownPercent is measured FROM.
//   KS_BASE_PEAK      -- the session's best CLOSED balance (EA 4.48+). Seeded
//                        at min(balance, equity) on start / reset, then raised
//                        only by realized profit. Open profit never moves it,
//                        so giving back a floating gain can never trip the
//                        switch; an open LOSS still counts, because equity is
//                        what is compared against the line. Before 4.48 this
//                        was the equity high-water mark, which ratcheted up
//                        with every unrealized gain and tripped on a profitable
//                        day once enough open profit was given back. Resets on
//                        EA restart / RESET_SAFETY_LOCKOUT.
//   KS_BASE_DAY_START -- max(balance, equity) captured at each server-day
//                        rollover, then raised to the latest BALANCE whenever
//                        realized profit lifts it (closed losses never lower
//                        it; floating profit never moves it). Resets daily and
//                        is stored in terminal global variables, so an EA
//                        restart the same server day restores it.
// Either way the value is carried in g_peakEquity, so every consumer of the
// "peakEquity" wire field keeps working unchanged.
enum ENUM_KILLSWITCH_BASE
{
   KS_BASE_PEAK      = 0,
   KS_BASE_DAY_START = 1
};
input ENUM_KILLSWITCH_BASE InpKillSwitchBaseline = KS_BASE_PEAK; // kill-switch drawdown base: session equity peak, or the day's starting max(balance, equity)
// When the kill-switch trips, freeze exposure with an opposite-side hedge on
// each owned position instead of closing it outright -- closing crystallizes
// the loss at the worst possible instant (the moment the account is already
// falling), while a hedge only freezes the combined P&L roughly where it
// already was (see RescueHedge.mqh's header for the real economics of that:
// it is not a "reduce the loss" button). Settable at runtime via
// SET_EA_CONFIG (killSwitch.preferHedgeOnTrip) -- see g_killSwitchPreferHedge
// below and HandleSetEaConfig in RescueHedge.mqh. Only ever changes what a
// FUTURE trip does; it never itself opens or closes anything.
input bool   InpKillSwitchPreferHedge     = true;
// Magic offset for the emergency freeze hedges CheckEquityKillSwitch opens.
// Deliberately its own band, above every strategy's and Rescue's own offset
// -- Rescue's IsRescueMagic is now upper-bounded at this value instead of
// being open-ended, making this the new top band. See BasketManager.mqh's
// magic-band table in mt5_ea/README.md for the full list: a new band always
// goes between two existing ones (or, like this one, becomes the new top),
// never silently inside an existing open-ended range.
input int    InpKillSwitchHedgeMagicOffset = 1900000;
// Widens the equity kill-switch from "everything this EA owns" to "everything
// on the account", positions and resting orders alike -- including trades the
// trader opened by hand and any other EA's.
//
// OFF (default) is the historical behaviour and changes nothing: the trip
// sweeps IsOurMagic positions, and pending orders keep following the Basket
// Command Scope exactly as they always have (CancelAllPendingOrders in
// BasketManager.mqh). The kill-switch deliberately does NOT inherit that scope
// for positions -- see HedgeOrCloseAllOwnedPositions -- because a drawdown trip
// flattening hand-placed trades is a decision that has to be made on its own
// terms. This input IS that decision, kept separate exactly as that comment
// asked for.
//
// ON means an equity trip flattens (or freezes, per InpKillSwitchPreferHedge)
// EVERY position and cancels EVERY resting order on the account, with no magic
// filter at all. Live Rescue tickets stay excluded either way -- opening a
// second, uncoordinated hedge against a host Rescue is already covering would
// breach Rescue's own G1 anti-reversal ceiling, and that is not a scope
// question.
input bool   InpKillSwitchIncludesManual  = false;

input group "=== Multi-Tranche Split ==="
input double InpTrancheA_Pct        = 40.0;          // Scalp / TP1
input double InpTrancheB_Pct        = 30.0;          // Structure / TP2
input double InpTrancheC_Pct        = 30.0;          // Runner / Chandelier trail
input double InpTrancheB_RMultiple  = 2.0;           // TP2 = entry +/- slDistance * this
input int    InpMagicBase           = 900000;        // magic = base + groupId*10 + trancheIdx

input group "=== Unmanaged (hand-opened) position reporting ==="
// REPORTING. Turning this on lets the app SEE positions this EA does not own,
// so a Rescue Hedge can be offered on one. It grants no control by itself:
// whether a basket command may TOUCH such a position is decided separately by
// the Basket Command Scope switches below, and every mutation path filters on
// IsCommandableMagic rather than on this flag. See the comment in
// SendBasketStatus for how the two halves stay separate.
input bool   InpReportUnmanagedPositions = true;     // report hand-opened / foreign-EA positions in BASKET_STATUS
input int    InpMaxUnmanagedReported     = 1000;     // cap on unmanaged positions per frame, so a busy account can't bloat the wire

input group "=== Basket Command Scope ==="
// Which positions a BASKET COMMAND may write to. Both OFF -- the default --
// makes IsCommandableMagic identical to IsOurMagic, i.e. exactly the behaviour
// that shipped before these switches existed: only this EA's own positions are
// ever closed, scaled, reversed or re-stopped.
//
// InpManageManualPositions widens that to positions opened BY HAND in the
// terminal (magic 0). This is what makes Global Basket Breakeven, PANIC_BREAKEVEN
// and MODIFY_SL_TP's "every position" scope include the trades you placed
// yourself, and it also folds their floating P&L into the basket total that arms
// Global Basket Breakeven / Basket Target / Basket Equity Trail.
//
// InpManageForeignPositions additionally widens it to ANOTHER EA's positions.
// That is a genuinely different hazard, not a bigger version of the same one:
// the other EA keeps managing those tickets, so both systems write stops to one
// position and the last writer wins. It is a separate switch, defaults off, and
// the app puts a typed confirmation in front of it (see setEaConfig.schema.ts's
// note on adoptForeignMagic, which is the same hazard).
//
// Both are settable at runtime via SET_EA_CONFIG's `basketScope` group; the
// inputs only seed the globals in OnInit.
input bool   InpManageManualPositions  = false;      // let basket commands act on hand-opened positions (magic 0)
input bool   InpManageForeignPositions = false;      // DANGER: also let them act on ANOTHER EA's positions

input group "=== Fee-Inclusive Breakeven Lock ==="
input double InpFIBL_BufferPips     = 1.0;           // buffer added on top of spread+commission+swap

input group "=== Chandelier Trail (Runner tranche) ==="
input ENUM_TIMEFRAMES InpChandelierTimeframe = PERIOD_H1;
input int    InpChandelierATRPeriod = 22;
input double InpChandelierATRMult   = 3.0;
input int    InpChandelierLookback  = 22;
input int    InpChandelierCheckSec  = 5;             // wall-clock cadence for trail recompute

// Which locked legs Trail Past Breakeven moves. ALL = every leg the lock
// has reached (the original behaviour). HALF = only the OLDEST ceil(n/2)
// locked legs of each symbol+direction group; the newer ones stay parked at
// their fee-inclusive breakeven with room to run. Oldest-first rather than
// most-profitable-first so the trailed set is stable across sweeps instead of
// legs flipping in and out as prices move. Wire names "ALL"/"HALF" -- see
// BETrailCoverageName/HandleSetGlobalBreakevenTrail.
enum ENUM_BE_TRAIL_COVERAGE
{
   BE_TRAIL_ALL,   // trail every locked leg
   BE_TRAIL_HALF   // trail the oldest half of each symbol+direction's locked legs
};

input group "=== Global Basket Breakeven ==="
input bool   InpGlobalBEEnabledDefault  = false;      // initial state; toggle at runtime via SET_GLOBAL_BREAKEVEN
input double InpGlobalBEThresholdMoney  = 50.0;        // total basket floating profit (account currency) that arms the lock
// Trail Past Breakeven. All four are SEEDS only: the app changes them at
// runtime -- Settings -> EA Tuning (SET_EA_CONFIG's `globalBreakevenTrail`
// group) or the Dashboard's quick toggle (SET_GLOBAL_BREAKEVEN_TRAIL) -- and
// the EA persists the change like every other EA_CONFIG override, so after a
// restart these only apply until RestoreEaConfigState finds a saved value.
input bool   InpGlobalBETrailEnabledDefault = false;  // trail on/off -- extends the lock above into a fee-inclusive trailing stop once a leg reaches its own breakeven; has no effect while the lock itself is off/unarmed
input double InpGlobalBETrailStepPips       = 5.0;    // minimum SL improvement (pips) required before a trail update is actually sent -- the throttle that keeps this from looking hyperactive to the LP (clamped to 0.1-1000)
input double InpGlobalBETrailDistancePips   = 0.0;    // extra room (pips) between price and the trailed stop, on top of the fee offset; 0 = hug price, the original behaviour (clamped to 0-10000)
input ENUM_BE_TRAIL_COVERAGE InpGlobalBETrailCoverage = BE_TRAIL_ALL; // which locked legs trail: all, or the oldest half of each symbol+direction

input group "=== Manual Risk Guard ==="
// Automatic SL on positions opened BY HAND (magic 0): every hand-opened
// position on one symbol + side shares one stop, placed so the group risks
// this percent of balance (ManualRiskGuard.mqh). All three are only seeds --
// the app's Settings -> EA Tuning changes them at runtime (SET_EA_CONFIG's
// `manualRiskGuard` group) and the change is persisted like every other
// EA_CONFIG override.
input bool   InpManualRiskGuardEnabled = false;        // set the SL of hand-opened positions automatically
input double InpManualRiskGuardPercent = 1.0;          // risk per symbol + side, percent of balance (clamped to 0.01-100)
input bool   InpManualRiskGuardVirtual = false;        // hold the guard's SL in the EA (virtual), not at the broker -- even with Virtual SL/TP off

input group "=== Manual TP Guard ==="
// Automatic TP on positions opened BY HAND (magic 0): every hand-opened
// position on one symbol + side without a TP of the trader's own shares one
// take profit, X pips from the average entry or where the group makes $X
// (ManualTpGuard.mqh). Seeds only -- the app's Settings -> EA Tuning changes
// them at runtime (SET_EA_CONFIG's `manualTpGuard` group), persisted like
// every other EA_CONFIG override.
input bool                InpManualTpGuardEnabled = false;          // set the TP of hand-opened positions automatically
input ENUM_MANUAL_TP_MODE InpManualTpGuardMode    = MANUAL_TP_PIPS; // TP as pips from the average entry, or as group profit
input double              InpManualTpGuardPips    = 20.0;           // pips from the average entry (clamped to 0.1-10000)
input double              InpManualTpGuardMoney   = 10.0;           // group profit, account currency (clamped to 0.01-1000000)
input bool                InpManualTpGuardVirtual = false;          // hold the guard's TP in the EA (virtual), not at the broker -- even with Virtual SL/TP off

input group "=== Close on Reversal ==="
// Close a whole symbol + side group while it is still in profit once price
// starts to turn (ReversalGuard.mqh): arms at a net profit, then closes on a
// giveback from the peak (checked every tick) or on a small-timeframe candle
// breaking against the group -- never at a loss. Follows the Basket Command
// Scope. Seeds only -- the app's Settings changes them at runtime
// (SET_EA_CONFIG's `reversalGuard` group), persisted like every other override.
input bool             InpReversalGuardEnabled       = false;           // close in-profit groups on a reversal
input double           InpReversalGuardArmMoney      = 20.0;            // group net profit (account currency) that arms the guard (clamped to 0.01-1000000)
input double           InpReversalGuardGivebackPct   = 40.0;            // close once this % of the peak profit is given back (clamped to 5-95)
input double           InpReversalGuardLockMoney     = 5.0;             // minimum net profit kept; must be below the arming level
input bool             InpReversalGuardCandleSignal  = true;            // also close when a closed candle breaks against the group
input ENUM_REVERSAL_TF InpReversalGuardTimeframe     = REVERSAL_TF_M1;  // candle timeframe for that signal
input double           InpReversalGuardMinBodyPoints = 0.0;             // ignore reversal candles with a smaller body (points); 0 = any

input group "=== Virtual SL/TP ==="
// Keep the SL/TP of hand-opened positions and of app-placed (EXECUTE_ORDER)
// legs INSIDE the EA instead of on the broker's server (VirtualSlTp.mqh): no
// line on the MT5 chart, and trail / breakeven / guard moves stop being
// trade-server modify requests -- the EA closes the position itself when
// price reaches a level. Grid / Z-VWAP / Profit Cycle / Rescue / kill-switch
// legs keep their broker-side stops. Seed only -- the app's Settings -> EA
// Tuning changes it at runtime (SET_EA_CONFIG's `virtualSlTp` group),
// persisted like every other EA_CONFIG override. Levels already held stay
// enforced if this is later switched off. NOTE: with no broker-side stop a
// position is unprotected while this terminal / the VPS is down.
input bool   InpVirtualSlTpEnabled = false;            // hold SL/TP in the EA, not at the broker

input group "=== Basket Status Broadcast ==="
input int    InpBasketStatusIntervalSec = 1;          // wall-clock cadence for BASKET_STATUS (only sent while positions are open) -- feeds the app's Cumulative Risk Engine, so this stays at CLAUDE.md's "every second" cadence

input group "=== Account Info Broadcast ==="
input int    InpAccountInfoIntervalSec = 1;           // wall-clock cadence for a fresh ACCOUNT_INFO resend -- unlike BASKET_STATUS this fires even with zero open positions, so Balance/Equity/Margin/Spread in the app keep streaming instead of freezing at whatever they were on connect

input group "=== Chart Object Housekeeping ==="
// MT5's own trade-history visualization (not this EA's doing -- see
// ControlPanel.mqh, which only ever draws its own few buttons/labels and
// cleans them up on deinit) auto-draws an arrow + dotted line for every
// position/order/deal a chart has ever shown. On a high-frequency grid
// account that accumulates without bound -- one live account was observed
// at ~224,000 objects, which alone made "loading of N objects" take over a
// second on every terminal start/reconnect and was implicated in repeated
// EA unload/reload cycles and eventual MT5 process exits (2026-11-02
// incident: account 255125494's XAUUSDm chart). ObjectsTotal(0,-1,-1) counts
// every chart object (ControlPanel's own few included, but those are
// negligible); clearing OBJ_ARROW/OBJ_TREND (trade history's actual types)
// above the threshold is a terminal housekeeping action, not a trading one.
input bool   InpChartObjectCleanupEnabled    = true;   // periodically clear MT5's own trade-history chart objects once they pile up
input int    InpChartObjectCleanupThreshold  = 5000;   // ObjectsTotal(0,-1,-1) above this triggers a sweep
input int    InpChartObjectCleanupIntervalSec = 300;    // how often to check the count (cheap: one ObjectsTotal call)

enum ENUM_TESTER_SIDE
{
   TESTER_SIDE_ALTERNATE,  // alternate BUY/SELL on each synthesized order
   TESTER_SIDE_BUY,
   TESTER_SIDE_SELL
};

input group "=== Strategy Tester Harness ==="
input bool   InpTesterAutoTrade       = false;              // auto-generate EXECUTE_ORDER commands while running in Strategy Tester (no live bridge required)
input int    InpTesterOrderEveryNBars = 20;                 // synthesize one order every N closed bars of the chart's own period
input ENUM_TESTER_SIDE InpTesterSide  = TESTER_SIDE_ALTERNATE; // side for synthesized tester orders
input double InpTesterRiskPercent     = 1.0;                // risk % for synthesized tester orders, resolved to a literal lot size at synthesis time (see TesterDriverOnTick) before being sent as EXECUTE_ORDER.volume
input double InpTesterSLPips          = 20.0;               // stop-loss distance (pips) for synthesized tester orders
input double InpTesterTPPips          = 40.0;               // take-profit distance (pips) for synthesized tester orders

//--- wire-protocol / tranche bookkeeping -------------------------------------
struct GroupInfo
{
   int    groupId;
   string orderId;
};

struct TrancheInfo
{
   int    groupId;
   int    trancheIdx;   // 0=A-Scalp, 1=B-Structure, 2=C-Runner
   ulong  ticket;        // position ticket
   bool   fiblApplied;
};

GroupInfo   g_groups[];
TrancheInfo g_tranches[];
int         g_groupSeq = 0;
bool        g_groupStateDirty = false; // set by every mutation of the three above; cleared by PersistGroupState

//--- Multi-Symbol Price Streaming (SUBSCRIBE_SYMBOLS) ------------------------
// Extra symbols the app wants live TICK/SYMBOL_INFO for, beyond this EA's own
// attached chart symbol (which OnTick already streams unconditionally). A
// full snapshot each time -- SUBSCRIBE_SYMBOLS replaces the whole list, same
// "each export is a full snapshot" contract SendMarketWatchSymbols' consumer
// (vps_bridge's symbolCatalog) already uses -- so switching symbols in the
// app doesn't leak stale watches. Bounded well under what a single OnTimer
// pass (every InpSocketPollMs) can afford per CLAUDE.md's tick-performance
// budget: each entry costs one cheap cached-quote read (SymbolInfoTick does
// no network I/O), so even the full cap is negligible.
//
// Raised 20 -> 32 so the app can stream every open position's symbol, not
// just the one symbol its Execution tab has picked (a position on a pair the
// trader isn't currently looking at had no live price at all before).
//
// MUST stay in lockstep with vps_bridge/src/schemas/subscribeSymbols.schema.ts's
// maxItems and DashboardNotifier.maxWatchedSymbols. Deliberately a #define
// rather than an input: the bridge's maxItems is a static JSON-schema literal
// that cannot read an EA input, so any input value above it would be
// unreachable (the envelope is rejected wholesale before reaching the EA) and
// any value below it would turn a loud bridge-level rejection into a silent
// EA-side drop. One constant mirrored in three files beats a tunable that can
// disagree with its own wire contract.
#define SYMBOL_WATCHLIST_MAX 32

// The quote read above is cheap; a MarketRegimeAnalyzer is not. Each one
// allocates FOUR indicator handles (iADX/iMA/iATR/iMA-on-HTF, see
// MarketRegimeAnalyzer.mqh's Init), so allocating one per watched symbol is
// what actually bounds this feature -- not the streaming. Held at the
// pre-existing 20 while the quote watch list grew to 32: symbols past this
// point still stream prices (which is what the app asked for), they just get
// no TRENDING/RANGING reading, which only the trendFlip alert consumes.
#define REGIME_WATCHLIST_MAX 20
struct WatchedSymbol
{
   string symbol;
   double lastBid;
   double lastAsk;
};
WatchedSymbol g_watchedSymbols[];

// Phase 4a: one MarketRegimeAnalyzer per watched symbol, index-aligned with
// g_watchedSymbols (rebuilt together in HandleSubscribeSymbols) -- but only
// for the first REGIME_WATCHLIST_MAX entries, so this array is a PREFIX of
// g_watchedSymbols rather than the same length. A symbol past that point
// streams quotes with no regime reading. Nothing cross-indexes the two
// arrays (UpdateWatchedSymbolTicks and UpdateWatchedSymbolRegimes each loop
// their own ArraySize), which is what makes the shorter array safe. Gives
// the symbols the app is watching -- not just the attached chart -- a
// TRENDING/RANGING + direction reading for the trendFlip alert
// (android_app/lib/core/utils/alert_evaluator.dart). See
// MarketRegimeAnalyzer.mqh's header comment for why g_regimeAnalyzer alone
// cannot serve this: it is bound to _Symbol on PERIOD_CURRENT.
MarketRegimeAnalyzer g_watchedRegimeAnalyzers[];

double g_pctA = 40.0, g_pctB = 30.0, g_pctC = 30.0;

//--- execution-latency bookkeeping (for TRADE_UPDATE.latencyMs) --------------
// Correlates an EA-initiated OrderSendAsync submit with the deal it produces:
// entries are keyed by magic (unique per tranche within a group, known at
// submit time, ticket isn't); manual closes are keyed by ticket (known
// synchronously, unlike entries). Broker/server-triggered events (TP/SL
// hits, Chandelier trail modifications) have no corresponding submit here,
// so latency is naturally absent for those.
struct PendingSubmit
{
   long  key;
   uint  submitMs;
};
PendingSubmit g_pendingEntrySubmits[];
PendingSubmit g_pendingCloseSubmits[];
#define PENDING_SUBMIT_STALE_MS 30000

//--- Phase 7 end-to-end execution trace (Touch Event -> VPS -> EA -> Broker
// Fill) ------------------------------------------------------------------
// Keyed by magic, same lifetime/staleness rules as g_pendingEntrySubmits
// above (a separate array rather than extra PendingSubmit fields, since
// only EXECUTE_ORDER-originated entries carry a trace -- grid legs and
// manual closes never populate this one).
struct ExecutionTrace
{
   long key;
   long tMobileSentMs;
   long tVpsReceivedMs;
   long tEaReceivedMs;
   uint recordedTick;
};
ExecutionTrace g_pendingExecutionTraces[];

//--- socket state -------------------------------------------------------------
int    g_socket = INVALID_HANDLE;
string g_rxBuffer = "";
int    g_reconnectDelayMs = 1000;
uint   g_lastConnectAttemptTick = 0;
uint   g_lastChandelierCheckTick = 0;
uint   g_lastBasketStatusTick = 0;
uint   g_lastAccountInfoTick = 0;
uint   g_lastChartObjectCleanupTick = 0; // GetTickCount() of the last chart-object-count check (see ChartObjectCleanupUpdate)
bool   g_basketWasEmpty = false; // latched so SendBasketStatus sends exactly one empty frame per empty-to-empty run, not zero (see its own comment)
// ACCOUNT_LOGIN this EA's current socket registered under at the bridge (see
// SendInit). Terminal Options lets a trader leave EAs running across a
// manual account switch ("Disable algorithmic trading when the account has
// been changed" unchecked) -- when that happens OnInit/OnDeinit never fire,
// so nothing else notices the login underneath this socket changed. Checked
// every PollSocket() against the live AccountInfoInteger(ACCOUNT_LOGIN) so a
// switch forces a clean reconnect instead of silently relaying the new
// account's balance under the old account_id.
long   g_connectedAccountLogin = 0;

//--- disconnect watchdog state (see CheckBridgeWatchdog) --------------------
uint   g_lastBridgeRxTick = 0;     // GetTickCount() of the last inbound bridge message of ANY kind (incl. PING)
bool   g_watchdogTripped  = false; // latched per outage so a sustained silence doesn't re-cancel every OnTimer tick
uint   g_lastWatchdogCheckTick = 0; // GetTickCount() of the previous CheckBridgeWatchdog call -- a long gap means the EA itself was blocked, not the bridge
bool   g_socketConnected       = false; // mirrors SocketIsConnected(g_socket); set once per OnTimer inside PollSocket so CheckBridgeWatchdog never needs a second socket syscall
uint   g_disconnectedSinceTick = 0;     // GetTickCount() when the socket was first observed disconnected this outage; 0 while connected

//--- Account Capital Protection hard equity kill-switch (see CheckEquityKillSwitch) ------
double g_peakEquity     = 0.0;   // the kill-switch's drawdown base: the session's best closed balance (KS_BASE_PEAK, see KillSwitchSeedPeakBase), or (KS_BASE_DAY_START) the day's starting max(balance, equity). Name kept for the "peakEquity" wire field.
// KS_BASE_PEAK's base is g_ksSeedBase + max(0, g_ksMaxBalance - g_ksSeedBalance):
// the seed plus realized profit made since. An offset, not max(base, balance),
// so a reset taken with a hedged loss open does not jump straight back to the
// balance and re-trip, and recovering a closed loss does not inflate the line.
double g_ksSeedBase     = 0.0;
double g_ksSeedBalance  = 0.0;
double g_ksMaxBalance   = 0.0;
int    g_baselineDay    = -1;    // server-day number g_peakEquity was last seeded for (DAY_START mode only)
bool   g_emergencyHalt  = false; // latched true once tripped; cleared only by an EA restart (OnInit) or RESET_SAFETY_LOCKOUT
// Throttle for SweepResidualHaltExposure's retry pass. The halt is checked on
// every tick and every timer, but re-issuing cancels/closes at that rate would
// spam the trade server with duplicates for orders already in flight; one pass
// every few seconds is enough to converge while a broker refuses.
uint   g_lastHaltSweepTick = 0;
const int kHaltSweepIntervalMs = 5000;
// The enforced kill-switch ceiling: InpMaxAccountDrawdownPercent clamped into
// 0 (disabled) or [kMinDrawdownPercent, kMaxDrawdownPercentCeiling] by
// OnInit. Always read this, never the raw input.
double g_maxDrawdownPercent = 80.0;
// Seed values (the OnInit-clamped inputs), kept so EA_CONFIG can report
// `seed` alongside `effective` the same way the Rescue tuning does -- this is
// what tells the app a field is overridden and what "revert" restores.
double g_maxDrawdownPercentSeed = 80.0;
bool   g_killSwitchPreferHedge     = true;
bool   g_killSwitchPreferHedgeSeed = true;

// Basket Command Scope. Seeded from InpManageManualPositions /
// InpManageForeignPositions in OnInit and overridable at runtime via
// SET_EA_CONFIG's `basketScope` group, because MQL5 `input` variables are
// read-only once the EA is running. Read these, never the raw inputs --
// IsCommandableMagic is the only thing that should be consulting them at all.
bool   g_manageManualPositions      = false;
bool   g_manageManualPositionsSeed  = false;
bool   g_manageForeignPositions     = false;
bool   g_manageForeignPositionsSeed = false;

// The enforced Global Basket Breakeven arming threshold: seeded from
// InpGlobalBEThresholdMoney, clamped into [kGlobalBEMinThreshold,
// kGlobalBEMaxThreshold], and settable at runtime via SET_EA_CONFIG's
// `globalBreakeven` group. Before it was settable, the only way to find out
// what the feature was waiting for was to open the Inputs dialog.
double g_globalBEThresholdMoney     = 50.0;
double g_globalBEThresholdMoneySeed = 50.0;

// Usability bounds, not safety ones: this threshold only ever decides WHEN a
// protective stop is tightened, so a badly chosen value delays protection
// rather than risking capital. A floor above zero is still needed -- a
// threshold of 0 would arm the sweep permanently, including on a basket
// sitting at a loss, which is not what "once profit crosses X" means.
const double kGlobalBEMinThreshold = 0.0001;
const double kGlobalBEMaxThreshold = 1000000000000.0;

// Trail Past Breakeven's settings (the Global Basket Breakeven Trail). Seeded
// from the InpGlobalBETrail* inputs in OnInit (clamped), possibly overwritten
// by RestoreEaConfigState with a persisted override, then handed to
// g_globalBE.Init. After that, every change goes through GlobalBETrailApply,
// which keeps these and g_globalBE in step -- whether it came from
// SET_EA_CONFIG's `globalBreakevenTrail` group or SET_GLOBAL_BREAKEVEN_TRAIL.
// Readers that report the LIVE value (BASKET_STATUS, EA_CONFIG, the snapshot)
// ask g_globalBE, the thing the sweep actually uses. The *Seed copies are the
// Inputs-clamped values EA_CONFIG reports as `seed` and RestoreEaConfigState
// diffs against.
bool   g_globalBETrailEnabled          = false;
bool   g_globalBETrailEnabledSeed      = false;
double g_globalBETrailStepPips         = 5.0;
double g_globalBETrailStepPipsSeed     = 5.0;
double g_globalBETrailDistancePips     = 0.0;
double g_globalBETrailDistancePipsSeed = 0.0;
ENUM_BE_TRAIL_COVERAGE g_globalBETrailCoverage     = BE_TRAIL_ALL;
ENUM_BE_TRAIL_COVERAGE g_globalBETrailCoverageSeed = BE_TRAIL_ALL;

// Same "usability bound, not safety bound" reasoning as kGlobalBEMin/MaxThreshold:
// this only ever decides how CHUNKY a trailing SL update is, never whether one
// happens at all safely. A floor above zero avoids a step of 0 collapsing the
// gate to "every sweep, any improvement", which is the exact hyperactive
// behavior this feature exists to avoid.
const double kGlobalBETrailMinStepPips = 0.0001;
const double kGlobalBETrailMaxStepPips = 1000000000000.0;

// The trail's distance behind price. 0 is a real setting -- the original
// hug-the-price trail -- so the floor is 0, not a positive epsilon. The
// ceiling is a usability bound, not a safety one: a larger distance only waits
// for price to run further before the next tightening, and can never loosen a
// stop, because TrailBreakevenLockedLegsToCurrentPrice's step gate only ever
// moves a stop forward. Pip sizes differ enormously across symbols, hence the
// wide range -- the same ceiling as the Manual TP Guard's pip distance.
const double kGlobalBETrailMinDistancePips = 0.0;
const double kGlobalBETrailMaxDistancePips = 1000000000000.0;

double GlobalBETrailClampStep(double stepPips)
{
   return ClampD(stepPips, kGlobalBETrailMinStepPips, kGlobalBETrailMaxStepPips);
}

double GlobalBETrailClampDistance(double distancePips)
{
   return ClampD(distancePips, kGlobalBETrailMinDistancePips, kGlobalBETrailMaxDistancePips);
}

// Host tickets the kill-switch has frozen with an opposite-side hedge rather
// than closed. SweepResidualHaltExposure must never try to flatten these --
// that would defeat the entire point of hedging instead of closing -- so
// every retry pass below consults IsKillSwitchFrozenHost first. Cleared
// lazily: PruneKillSwitchFrozenHosts drops an entry once its ticket is no
// longer an open position (closed by hand, by NUKE_ALL, or by hitting its
// own stop), so this cannot grow without bound across a long session that
// trips the kill switch more than once.
ulong g_killSwitchFrozenHosts[];

bool IsKillSwitchFrozenHost(ulong ticket)
{
   for(int i = 0; i < ArraySize(g_killSwitchFrozenHosts); i++)
      if(g_killSwitchFrozenHosts[i] == ticket)
         return true;
   return false;
}

void MarkKillSwitchFrozen(ulong ticket)
{
   if(IsKillSwitchFrozenHost(ticket))
      return;
   int n = ArraySize(g_killSwitchFrozenHosts);
   ArrayResize(g_killSwitchFrozenHosts, n + 1);
   g_killSwitchFrozenHosts[n] = ticket;
}

void PruneKillSwitchFrozenHosts()
{
   for(int i = ArraySize(g_killSwitchFrozenHosts) - 1; i >= 0; i--)
   {
      if(PositionSelectByTicket(g_killSwitchFrozenHosts[i]))
         continue;
      int last = ArraySize(g_killSwitchFrozenHosts) - 1;
      g_killSwitchFrozenHosts[i] = g_killSwitchFrozenHosts[last];
      ArrayResize(g_killSwitchFrozenHosts, last);
   }
}

// The emergency freeze hedges live in their own magic band -- never a Rescue
// slot -- so they are recognisable without touching g_rescues at all, and so
// CheckEquityKillSwitch's own sweep can tell "a hedge I just opened" apart
// from "a host I have not decided about yet".
long MagicForKillSwitchHedge()
{
   return InpMagicBase + InpKillSwitchHedgeMagicOffset;
}

bool IsKillSwitchHedgeMagic(long magic)
{
   return magic == MagicForKillSwitchHedge();
}

//--- Chandelier trail opt-in (grid legs + strategy positions) ----------------
// deployIds whose positions should be ATR-trailed, armed by `trailingStop` on
// DEPLOY_STRATEGY_X / _Z_VWAP / _ENVELOPES. Keyed by deployId rather than by
// ticket because a grid's legs fill over time -- arming the deploy covers
// whichever legs exist now and whichever fill later, with no bookkeeping per
// leg. The C-Runner tranche is trailed unconditionally and is not listed here.
string g_trailingDeployIds[];

bool IsTrailingArmed(const string &deployId)
{
   for(int i = 0; i < ArraySize(g_trailingDeployIds); i++)
      if(g_trailingDeployIds[i] == deployId)
         return true;
   return false;
}

void ArmTrailingForDeploy(const string &deployId)
{
   if(StringLen(deployId) == 0 || IsTrailingArmed(deployId))
      return;
   int n = ArraySize(g_trailingDeployIds);
   ArrayResize(g_trailingDeployIds, n + 1);
   g_trailingDeployIds[n] = deployId;
   LogInfo(StringFormat("BridgeEA: Chandelier trail armed for deploy %s (ATR(%d) x %.2f on %s)",
               deployId, InpChandelierATRPeriod, InpChandelierATRMult, EnumToString(InpChandelierTimeframe)));
}

//+------------------------------------------------------------------+
//| Stops trailing a deploy. Deliberately does NOT touch any stop     |
//| the trail has already set: every leg keeps exactly the SL it is   |
//| carrying, it simply stops being tightened further.                |
//|                                                                    |
//| This used to be refused outright, on the reasoning that a disarm  |
//| would mean "silently WIDENING a stop that is already protecting   |
//| live money". That conflates two different things. Ceasing to      |
//| tighten is not widening -- and with no disarm at all, a trail      |
//| armed once (including as a side effect of "Let it run") kept       |
//| moving a grid's stops for the rest of that grid's life with no    |
//| way for the trader to stop it. Widening a stop remains something  |
//| only an explicit MODIFY_GRID / MODIFY_SL_TP can do.               |
//+------------------------------------------------------------------+
void DisarmTrailingForDeploy(const string &deployId)
{
   if(StringLen(deployId) == 0)
      return;
   int n = ArraySize(g_trailingDeployIds);
   for(int i = 0; i < n; i++)
   {
      if(g_trailingDeployIds[i] != deployId)
         continue;
      for(int j = i; j < n - 1; j++)
         g_trailingDeployIds[j] = g_trailingDeployIds[j + 1];
      ArrayResize(g_trailingDeployIds, n - 1);
      LogInfo(StringFormat("BridgeEA: Chandelier trail DISARMED for deploy %s - open legs keep the stop they already have",
                  deployId));
      return;
   }
}

//--- Dashboard Auto-Strategy toggle -------------------------------------------
// Gates every autonomous entry-triggering call in OnTick (Distance-Aware Grid
// Deployment Guard activation, Strategy Z VWAP signal evaluation, and the
// Strategy Tester harness's synthesized orders) -- see OnTick below.
// Switching it off also cancels any in-flight Staggered/TWAP slice queue
// (StrategyXGrid.mqh's ClearStaggeredQueues), though the queue itself runs
// ungated. Does NOT gate manually-triggered
// commands (EXECUTE_ORDER, DEPLOY_STRATEGY_X, DEPLOY_STRATEGY_Z_VWAP arriving
// from the bridge) -- those are explicit trader actions, not autonomous entry
// logic.
bool g_AutoStrategyActive = false;

double g_lastBid = 0.0, g_lastAsk = 0.0;

//--- Strategy Tester harness state (see this file's header comment) ---------
datetime g_testerLastBarTime = 0;
int      g_testerBarCount = 0;
int      g_testerOrderSeq = 0;

//+------------------------------------------------------------------+
//| GlobalBreakevenManager                                            |
//|                                                                    |
//| Tracks total floating profit across every position the Basket      |
//| Command Scope covers -- by default every position this EA owns     |
//| (any magic inside this EA's own bands -- IsOurMagic: every tranche |
//| group AND every Strategy X grid leg combined, since both schemes   |
//| live under the same magic base; see IsGridMagic/IsOurMagic), and   |
//| optionally hand-opened and foreign-EA positions too. It measures   |
//| the same set it acts on, which is what makes the feature usable on |
//| an account traded by hand: before the scope existed this sum       |
//| excluded every manual trade, sat at 0.00 forever, and the lock     |
//| could therefore never arm at all.                                  |
//|                                                                    |
//| Once armed and that total crosses a money threshold, it locks      |
//| each currently-winning leg's SL to its own fee-inclusive breakeven |
//| (spread + commission + swap + buffer -- the same FIBL formula,     |
//| applied basket-wide).                                              |
//|                                                                    |
//| This is a best-effort, documented approximation of "net zero plus  |
//| commission/swap", not an exact guarantee: it locks every leg that  |
//| CAN reach its own breakeven without an immediate stop-out, and     |
//| leaves legs that are currently underwater alone (they're the ones  |
//| the basket's aggregate profit is currently carrying). An exact     |
//| "the whole basket always nets to >= 0 no matter which stops fire   |
//| first" guarantee would require continuously re-solving a           |
//| proportional SL redistribution across every open leg, which is a   |
//| much larger and more fragile computation for comparatively little  |
//| practical benefit over locking winners at their own breakeven.     |
//+------------------------------------------------------------------+
class GlobalBreakevenManager
{
private:
   bool   m_enabled;
   double m_thresholdMoney;
   bool   m_locked;   // true once winners have been locked for the current arming cycle
   bool   m_trailEnabled;
   double m_trailStepPips;
   double m_trailDistancePips;
   ENUM_BE_TRAIL_COVERAGE m_trailCoverage;

public:
   void Init(bool enabledDefault, double thresholdMoney, bool trailEnabledDefault, double trailStepPips,
             double trailDistancePips, ENUM_BE_TRAIL_COVERAGE trailCoverage)
   {
      m_enabled = enabledDefault;
      m_thresholdMoney = thresholdMoney;
      m_locked = false;
      m_trailEnabled = trailEnabledDefault;
      m_trailStepPips = trailStepPips;
      m_trailDistancePips = trailDistancePips;
      m_trailCoverage = trailCoverage;
   }

   void SetEnabled(bool enabled)
   {
      m_enabled = enabled;
      if(!m_enabled)
         m_locked = false; // re-arm for next time it's turned back on
   }

   bool IsEnabled() const { return m_enabled; }
   bool IsLocked() const  { return m_locked; }

   // Runtime threshold change (SET_EA_CONFIG's `globalBreakeven` group). The
   // caller clamps; this only stores. Re-arms, because the sweep's whole
   // decision was made against the OLD number: lowering the threshold should
   // let an already-profitable basket lock now rather than waiting for a round
   // trip below half the new value and back up again.
   void SetThreshold(double thresholdMoney)
   {
      m_thresholdMoney = thresholdMoney;
      m_locked = false;
   }

   double Threshold() const { return m_thresholdMoney; }

   // Independent of m_enabled -- see class header. No re-arm needed: unlike
   // SetEnabled/SetThreshold, turning the trail on/off or resizing its step
   // never invalidates a lock that already happened, it only changes what
   // happens on the NEXT sweep.
   void SetTrailEnabled(bool enabled) { m_trailEnabled = enabled; }
   void SetTrailStepPips(double stepPips) { m_trailStepPips = stepPips; }
   bool IsTrailEnabled() const { return m_trailEnabled; }
   double TrailStepPips() const { return m_trailStepPips; }
   // Same no-re-arm reasoning: narrowing to HALF just stops trailing the newer
   // legs from the next sweep on -- a stop already tightened stays where it
   // is (nothing here ever loosens an SL).
   void SetTrailCoverage(ENUM_BE_TRAIL_COVERAGE coverage) { m_trailCoverage = coverage; }
   ENUM_BE_TRAIL_COVERAGE TrailCoverage() const { return m_trailCoverage; }
   // Same again: a wider distance only changes where the NEXT move lands, and
   // the step gate still has to be beaten first, so a stop that already moved
   // closer is never pulled back.
   void SetTrailDistancePips(double distancePips) { m_trailDistancePips = distancePips; }
   double TrailDistancePips() const { return m_trailDistancePips; }

   // Lets a ticket freed from rescue adoption (RescueFinish) get an
   // immediate re-check instead of waiting for a fresh threshold crossing --
   // Update() only re-sweeps when NOT already locked, and the basket could
   // already be latched locked while this one ticket sat excluded.
   void ForceRearm() { m_locked = false; }

   // Sums POSITION_PROFIT + POSITION_SWAP + accrued commission across every
   // position carrying one of our magic numbers, regardless of group. See
   // ComputeBasketFloatingProfit (BasketManager.mqh), shared with
   // BasketTargetManager/BasketEquityTrailManager so every "basket profit"
   // feature agrees on exactly the same number.
   double ComputeTotalBasketProfit()
   {
      return ComputeBasketFloatingProfit();
   }

   // Called from OnTimer. Re-evaluates the threshold and, once crossed,
   // locks every winning leg exactly once per arming cycle (cheap to call
   // repeatedly afterward: ModifyStopLossAsync no-ops on an unchanged SL).
   void Update()
   {
      if(!m_enabled)
         return;

      double totalProfit = ComputeTotalBasketProfit();
      if(totalProfit >= m_thresholdMoney)
      {
         LockWinningLegsToBreakeven();
         m_locked = true;
      }
      else if(m_locked && totalProfit < m_thresholdMoney * 0.5)
      {
         // Profit gave back more than half the threshold -- allow the lock
         // to re-arm so a later crossing re-evaluates from scratch.
         m_locked = false;
      }

      // Trail extends the lock, never substitutes for it -- only runs once
      // this cycle has actually locked something. With m_trailEnabled ==
      // false (the default), this branch never executes and Update() is
      // behaviorally identical to before the trail existed.
      if(m_locked && m_trailEnabled)
         TrailLockedLegsToBreakeven();
   }

private:
   // Delegates to the free function below so the PANIC_BREAKEVEN one-shot
   // command (BasketManager.mqh) can force the identical sweep on demand,
   // outside of this class's own threshold arming.
   void LockWinningLegsToBreakeven()
   {
      int outOfScope = 0;   // the armed sweep has nobody to report this to; PANIC_BREAKEVEN logs it
      LockAllWinningLegsToBreakeven(outOfScope);
   }

   // Separate from LockWinningLegsToBreakeven/LockAllWinningLegsToBreakeven
   // ON PURPOSE -- see TrailBreakevenLockedLegsToCurrentPrice's header. Keeps
   // PANIC_BREAKEVEN a pure one-shot no matter what this toggle is set to.
   void TrailLockedLegsToBreakeven()
   {
      int outOfScope = 0;
      TrailBreakevenLockedLegsToCurrentPrice(m_trailStepPips, m_trailDistancePips, m_trailCoverage, outOfScope);
   }
};

GlobalBreakevenManager g_globalBE;

// The ONE writer of Trail Past Breakeven's settings after OnInit, shared by
// SET_EA_CONFIG's `globalBreakevenTrail` group (GlobalBETrailApplyConfigGroup)
// and SET_GLOBAL_BREAKEVEN_TRAIL, so the g_globalBETrail* globals and
// g_globalBE can never disagree. Never call g_globalBE.SetTrail* directly:
// EA_CONFIG, the persisted snapshot and BASKET_STATUS all report g_globalBE,
// and only this keeps the globals RestoreEaConfigState diffs in step with it.
// The caller clamps (GlobalBETrailClampStep/Distance) and persists; this only
// stores. No re-arm -- see GlobalBreakevenManager's SetTrail* comments.
void GlobalBETrailApply(bool enabled, double stepPips, double distancePips, ENUM_BE_TRAIL_COVERAGE coverage)
{
   g_globalBETrailEnabled      = enabled;
   g_globalBETrailStepPips     = stepPips;
   g_globalBETrailDistancePips = distancePips;
   g_globalBETrailCoverage     = coverage;
   g_globalBE.SetTrailEnabled(enabled);
   g_globalBE.SetTrailStepPips(stepPips);
   g_globalBE.SetTrailDistancePips(distancePips);
   g_globalBE.SetTrailCoverage(coverage);
}

// Phase 13 Smart Market Regime Detection (see MarketRegimeAnalyzer.mqh).
MarketRegimeAnalyzer g_regimeAnalyzer;

// Multi-Timeframe Structure & POI Engine (see MtfStructureAnalyzer.mqh).
// Read-only: it broadcasts a structural map and never trades, and unlike
// g_regimeAnalyzer above nothing consults it to allow or block an order.
MtfStructureAnalyzer g_mtfStructure;

//--- ATR handle cache (per symbol, for the Chandelier trail) -----------------
string g_atrSymbols[];
int    g_atrHandles[];

//+------------------------------------------------------------------+
//| Event handlers                                                    |
//+------------------------------------------------------------------+
//+------------------------------------------------------------------+
//| Broker chart-symbol guard                                         |
//+------------------------------------------------------------------+
// A bridge-launched terminal attaches this EA to a chart named in its startup
// ini, and that name is whatever the trader typed or the bridge's default
// (EURUSD) -- MT5 will happily load an EA on a symbol the broker does not
// have (Exness spells it EURUSDm, ICMarkets EURUSD.a, ...), and the EA then
// runs on a dead chart. Once the account is logged in and the broker's
// catalogue is readable, this moves the chart onto the broker's own spelling.
//
// Touches nothing but this chart's symbol: no order, risk or position code.
// ChartSetSymbolPeriod re-initialises the EA on the new symbol, so a switch
// runs OnDeinit/OnInit again -- which is why it is requested only once.
#define CHART_SYMBOL_CHECK_MS   5000
#define CHART_SYMBOL_CHECK_MAX  60   // ~5 minutes of waiting for the login to finish

bool   g_chartSymbolSettled   = false;
uint   g_lastChartSymbolCheck = 0;
int    g_chartSymbolChecks    = 0;

// The broker symbol that is `wanted`, else the shortest one that starts with
// it ("EURUSD" -> "EURUSDm", "EURUSD.a"), compared ignoring case. "" if none.
string FindBrokerSymbol(const string wanted)
{
   string wantLower = wanted;
   StringToLower(wantLower);
   if(StringLen(wantLower) == 0)
      return "";

   string best = "";
   int total = SymbolsTotal(false); // the broker's full catalogue, not just Market Watch
   for(int i = 0; i < total; i++)
   {
      string name = SymbolName(i, false);
      string low  = name;
      StringToLower(low);
      if(low == wantLower)
         return name;
      if(StringFind(low, wantLower) == 0 && (best == "" || StringLen(name) < StringLen(best)))
         best = name;
   }
   return best;
}

void EnsureBrokerChartSymbol()
{
   if(g_chartSymbolSettled || IsTesterMode())
      return;
   // Empty until the terminal has logged in and loaded the broker's symbols.
   if(SymbolsTotal(false) <= 0)
      return;

   bool isCustom = false;
   if(SymbolExist(_Symbol, isCustom))
   {
      g_chartSymbolSettled = true;
      return;
   }

   g_chartSymbolSettled = true; // decided either way; do not retry into a loop
   string match = FindBrokerSymbol(_Symbol);
   if(match == "")
   {
      string sample = "";
      for(int i = 0; i < 5 && i < SymbolsTotal(false); i++)
         sample += (i > 0 ? ", " : "") + SymbolName(i, false);
      LogError(StringFormat("BridgeEA: chart symbol %s does not exist on this broker and has no close match (broker symbols start: %s) - re-add the account with the broker's own symbol name.",
                  _Symbol, sample));
      return;
   }

   LogAlways(StringFormat("BridgeEA: chart symbol %s is not on this broker's list - moving the chart to %s", _Symbol, match));
   if(!ChartSetSymbolPeriod(ChartID(), match, _Period))
      LogError(StringFormat("BridgeEA: could not move the chart to %s, err=%d", match, GetLastError()));
}

// OnTimer entry: the broker's symbols are not there until the login finishes,
// so keep asking (cheaply) for a while instead of deciding at OnInit.
void CheckBrokerChartSymbolDeferred()
{
   if(g_chartSymbolSettled || IsTesterMode())
      return;
   uint now = GetTickCount();
   if(now - g_lastChartSymbolCheck < CHART_SYMBOL_CHECK_MS)
      return;
   g_lastChartSymbolCheck = now;
   if(++g_chartSymbolChecks > CHART_SYMBOL_CHECK_MAX)
   {
      g_chartSymbolSettled = true;
      LogWarn(StringFormat("BridgeEA: gave up checking whether %s is on this broker's list (no symbols loaded - is the account logged in?)", _Symbol));
      return;
   }
   EnsureBrokerChartSymbol();
}

int OnInit()
{
   NormalizeTranchePercents();

   if(!MQLInfoInteger(MQL_TRADE_ALLOWED) || !TerminalInfoInteger(TERMINAL_TRADE_ALLOWED))
      LogError("BridgeEA: WARNING - Algo trading is disabled. Enable AutoTrading before EXECUTE_ORDER can be processed.");

   // Anything that needs two positions to coexist on one symbol -- per-tranche
   // SL/TP, and the Rescue Hedge -- needs a hedging account. Warn on every
   // mode that isn't hedging, not just netting: EXCHANGE merges same-symbol
   // positions too, and the old netting-only check left it silent.
   if(!IsHedgingAccount())
      LogError(StringFormat("BridgeEA: WARNING - account margin mode is %s, not HEDGING; independent per-tranche SL/TP requires a hedging account (same-symbol tranches will be merged by the broker), and the Rescue Hedge is unavailable.",
                  AccountMarginModeName()));

   g_socket = INVALID_HANDLE;
   g_reconnectDelayMs = InpReconnectBaseMs;
   g_lastConnectAttemptTick = 0;
   g_lastChandelierCheckTick = GetTickCount();
   g_lastBasketStatusTick = GetTickCount();
   g_lastAccountInfoTick = GetTickCount();
   g_basketWasEmpty = false; // force one fresh BASKET_STATUS frame (even if empty) so the app resyncs on connect
   g_lastBid = 0.0;
   g_lastAsk = 0.0;
   g_lastBridgeRxTick = 0;
   g_watchdogTripped = false;
   g_socketConnected       = false;
   g_disconnectedSinceTick = 0;

   // Account Capital Protection: peak equity restarts from whatever this
   // session's starting equity is -- a restarted EA is a deliberate reset
   // of the kill-switch, same as g_emergencyHalt below.
   g_peakEquity = AccountInfoDouble(ACCOUNT_EQUITY);
   KillSwitchSeedPeakBase(); // KS_BASE_PEAK; DAY_START overrides it just below
   g_baselineDay = KillSwitchServerDay();
   if(InpKillSwitchBaseline == KS_BASE_DAY_START)
   {
      // A restart/recompile/timeframe change mid-day must not move the floor:
      // restore today's stored base if there is one, else seed and store it.
      if(KillSwitchRestoreBaseline())
         LogInfo(StringFormat("BridgeEA: kill-switch daily baseline restored to %.2f.", g_peakEquity));
      else
      {
         g_peakEquity = MathMax(g_peakEquity, AccountInfoDouble(ACCOUNT_BALANCE));
         KillSwitchPersistBaseline();
      }
   }
   g_emergencyHalt = false;

   // Clamp the trader-supplied ceiling into its hard bounds. Loudly, because
   // silently enforcing a different number than the one in the Inputs dialog
   // is exactly the kind of mismatch that costs money.
   //
   // 0 is a special-cased DISABLED state, not the bottom of the [1, 99]
   // range: it passes through untouched instead of being raised to
   // kMinDrawdownPercent like every other sub-minimum value (0.5, -10, ...
   // those are typos and still clamp up to 1, same as before).
   g_maxDrawdownPercent = InpMaxAccountDrawdownPercent;
   if(g_maxDrawdownPercent != 0.0)
   {
      if(g_maxDrawdownPercent < kMinDrawdownPercent)
         g_maxDrawdownPercent = kMinDrawdownPercent;
      if(g_maxDrawdownPercent > kMaxDrawdownPercentCeiling)
         g_maxDrawdownPercent = kMaxDrawdownPercentCeiling;
   }
   if(g_maxDrawdownPercent != InpMaxAccountDrawdownPercent)
      LogWarn(StringFormat("BridgeEA: WARNING - drawdown ceiling %.2f%% is outside the allowed 0-or-%.0f-%.0f%% range; enforcing %.2f%% instead.",
                  InpMaxAccountDrawdownPercent, kMinDrawdownPercent, kMaxDrawdownPercentCeiling, g_maxDrawdownPercent));
   else if(g_maxDrawdownPercent == 0.0)
      LogWarn("BridgeEA: equity kill-switch DISABLED (ceiling set to 0) -- no autonomous drawdown protection is active.");
   else
      LogInfo(StringFormat("BridgeEA: equity kill-switch ceiling set to %.2f%% of peak equity.", g_maxDrawdownPercent));
   g_maxDrawdownPercentSeed = g_maxDrawdownPercent;

   g_killSwitchPreferHedge     = InpKillSwitchPreferHedge;
   g_killSwitchPreferHedgeSeed = InpKillSwitchPreferHedge;
   ArrayResize(g_killSwitchFrozenHosts, 0);

   // Basket Command Scope. Foreign-EA control is meaningless without the
   // hand-opened switch also being on -- "every position on the account except
   // the ones I placed myself" is not a coherent basket -- so the narrower
   // switch gates the wider one here, exactly as the app's settings UI does.
   g_manageManualPositions  = InpManageManualPositions;
   g_manageForeignPositions = InpManageForeignPositions && g_manageManualPositions;
   if(InpManageForeignPositions && !g_manageManualPositions)
      LogWarn("BridgeEA: InpManageForeignPositions ignored - it requires InpManageManualPositions to be on as well");
   g_manageManualPositionsSeed  = g_manageManualPositions;
   g_manageForeignPositionsSeed = g_manageForeignPositions;
   if(g_manageManualPositions)
      LogInfo(StringFormat("BridgeEA: Basket Command Scope = %s - basket commands will act on positions this EA did not open",
                  BasketScopeName()));

   g_globalBEThresholdMoney = InpGlobalBEThresholdMoney;
   if(g_globalBEThresholdMoney < kGlobalBEMinThreshold)
      g_globalBEThresholdMoney = kGlobalBEMinThreshold;
   if(g_globalBEThresholdMoney > kGlobalBEMaxThreshold)
      g_globalBEThresholdMoney = kGlobalBEMaxThreshold;
   if(g_globalBEThresholdMoney != InpGlobalBEThresholdMoney)
      LogWarn(StringFormat("BridgeEA: InpGlobalBEThresholdMoney %.2f clamped to %.2f",
                  InpGlobalBEThresholdMoney, g_globalBEThresholdMoney));
   g_globalBEThresholdMoneySeed = g_globalBEThresholdMoney;

   // Manual Risk Guard (ManualRiskGuard.mqh): seeded here, before
   // RestoreEaConfigState below can overwrite it with a persisted override.
   // No sweep yet -- g_manualRiskDirty starts true, so the first OnTimer pass
   // does it once everything else is initialised.
   g_manualRiskEnabled = InpManualRiskGuardEnabled;
   g_manualRiskPercent = ManualRiskClampPercent(InpManualRiskGuardPercent);
   if(g_manualRiskPercent != InpManualRiskGuardPercent)
      LogWarn(StringFormat("BridgeEA: InpManualRiskGuardPercent %.2f clamped to %.2f",
                  InpManualRiskGuardPercent, g_manualRiskPercent));
   g_manualRiskVirtual     = InpManualRiskGuardVirtual;
   g_manualRiskEnabledSeed = g_manualRiskEnabled;
   g_manualRiskPercentSeed = g_manualRiskPercent;
   g_manualRiskVirtualSeed = g_manualRiskVirtual;

   // Manual TP Guard (ManualTpGuard.mqh): same seeding as the risk guard
   // above -- RestoreEaConfigState may override, the first OnTimer sweeps.
   g_manualTpEnabled = InpManualTpGuardEnabled;
   g_manualTpMode    = InpManualTpGuardMode;
   g_manualTpPips    = ManualTpClampPips(InpManualTpGuardPips);
   g_manualTpMoney   = ManualTpClampMoney(InpManualTpGuardMoney);
   if(g_manualTpPips != InpManualTpGuardPips)
      LogWarn(StringFormat("BridgeEA: InpManualTpGuardPips %.2f clamped to %.2f",
                  InpManualTpGuardPips, g_manualTpPips));
   if(g_manualTpMoney != InpManualTpGuardMoney)
      LogWarn(StringFormat("BridgeEA: InpManualTpGuardMoney %.2f clamped to %.2f",
                  InpManualTpGuardMoney, g_manualTpMoney));
   g_manualTpEnabledSeed = g_manualTpEnabled;
   g_manualTpModeSeed    = g_manualTpMode;
   g_manualTpPipsSeed    = g_manualTpPips;
   g_manualTpMoneySeed   = g_manualTpMoney;
   g_manualTpVirtual     = InpManualTpGuardVirtual;
   g_manualTpVirtualSeed = g_manualTpVirtual;

   // Close on Reversal (ReversalGuard.mqh): same seeding again --
   // RestoreEaConfigState may override, the first tick/timer pass evaluates.
   g_reversalEnabled       = InpReversalGuardEnabled;
   g_reversalArmMoney      = ReversalClampArm(InpReversalGuardArmMoney);
   g_reversalGivebackPct   = ReversalClampGiveback(InpReversalGuardGivebackPct);
   g_reversalLockMoney     = ReversalClampLock(InpReversalGuardLockMoney, g_reversalArmMoney);
   g_reversalCandle        = InpReversalGuardCandleSignal;
   g_reversalTf            = InpReversalGuardTimeframe;
   g_reversalMinBodyPoints = ReversalClampMinBody(InpReversalGuardMinBodyPoints);
   if(g_reversalLockMoney != InpReversalGuardLockMoney)
      LogWarn(StringFormat("BridgeEA: InpReversalGuardLockMoney %.2f must be below the arming level %.2f - using %.2f",
                  InpReversalGuardLockMoney, g_reversalArmMoney, g_reversalLockMoney));
   g_reversalEnabledSeed       = g_reversalEnabled;
   g_reversalArmMoneySeed      = g_reversalArmMoney;
   g_reversalGivebackPctSeed   = g_reversalGivebackPct;
   g_reversalLockMoneySeed     = g_reversalLockMoney;
   g_reversalCandleSeed        = g_reversalCandle;
   g_reversalTfSeed            = g_reversalTf;
   g_reversalMinBodyPointsSeed = g_reversalMinBodyPoints;

   // Virtual SL/TP (VirtualSlTp.mqh): seeded like the guards above;
   // RestoreEaConfigState may override the switch. The levels themselves are
   // restored from terminal GlobalVariables further down, once the open
   // positions are known to be readable.
   g_virtualSlTpEnabled     = InpVirtualSlTpEnabled;
   g_virtualSlTpEnabledSeed = g_virtualSlTpEnabled;

   // Trail Past Breakeven: same seeding again -- RestoreEaConfigState below
   // may override any of the four, and g_globalBE.Init reads the result.
   g_globalBETrailEnabled = InpGlobalBETrailEnabledDefault;
   g_globalBETrailStepPips = GlobalBETrailClampStep(InpGlobalBETrailStepPips);
   if(g_globalBETrailStepPips != InpGlobalBETrailStepPips)
      LogWarn(StringFormat("BridgeEA: InpGlobalBETrailStepPips %.2f clamped to %.2f",
                  InpGlobalBETrailStepPips, g_globalBETrailStepPips));
   g_globalBETrailDistancePips = GlobalBETrailClampDistance(InpGlobalBETrailDistancePips);
   if(g_globalBETrailDistancePips != InpGlobalBETrailDistancePips)
      LogWarn(StringFormat("BridgeEA: InpGlobalBETrailDistancePips %.2f clamped to %.2f",
                  InpGlobalBETrailDistancePips, g_globalBETrailDistancePips));
   g_globalBETrailCoverage = InpGlobalBETrailCoverage;
   g_globalBETrailEnabledSeed      = g_globalBETrailEnabled;
   g_globalBETrailStepPipsSeed     = g_globalBETrailStepPips;
   g_globalBETrailDistancePipsSeed = g_globalBETrailDistancePips;
   g_globalBETrailCoverageSeed     = g_globalBETrailCoverage;

   // Same arrangement for the Rescue Hedge tuning: inputs seed mutable
   // globals that SET_EA_CONFIG can override at runtime, clamped into const
   // bounds that are deliberately not inputs. See RescueHedge.mqh's header.
   RescueInitConfig();

   // Same again for the Profit Cycle's own bounds (ProfitCycle.mqh).
   ProfitCycleInitConfig();

   // And for the Grid Breakeven Lock (StrategyXGrid.mqh).
   GridBreakevenInitConfig();

   // Restore any SET_EA_CONFIG overrides persisted before this restart
   // (RescueHedge.mqh), overwriting the Inputs-seeded globals just set above.
   // Deliberately before g_globalBE.Init() below, so a restored
   // globalBreakeven.thresholdMoney -- and the restored Trail Past Breakeven
   // settings -- take effect immediately rather than waiting for the next
   // SET_EA_CONFIG.
   if(!IsTesterMode())
      RestoreEaConfigState();

   // Re-arm every virtual stop / take profit that was held before this
   // restart. Regardless of the switch's current value: a level that exists
   // is enforced (VirtualSlTp.mqh header).
   VirtualSlTpRestore();

   // Restore any grid ladder/cycle state persisted before this restart
   // (StrategyXGrid.mqh), reconciled against whatever grid-magic
   // positions/orders actually exist live on the broker right now. Placed
   // here -- before the bridge handshake below -- so g_gridDeploys[] is
   // already populated the instant SendInit()/SendEaConfig() run.
   if(!IsTesterMode())
      RestoreGridState();

   // EXECUTE_ORDER groups/tranches (see "EXECUTE_ORDER group / tranche
   // persistence"): without this an open tranche from before the restart has
   // no group, so its deals are dropped and group 1 is issued again.
   if(!IsTesterMode())
      RestoreGroupState();

   // Max Lot ladders live before this restart: rebuilt from their magics so
   // the remaining limits are still cancelled when a ladder position closes,
   // and a FULL ladder keeps the kill-switch paused (MaxLotLadder.mqh).
   if(!IsTesterMode())
      MaxLotLadderRestore();

   // Zones (TradeZones.mqh): rebuilt from the saved file and reconciled against
   // the live limits and positions. Nothing is re-placed on a restart.
   TradeZonesInit();
   if(!IsTesterMode())
      RestoreTradeZones();

   // Standing Strategy N/S deploys survive restarts (StrategyS_Swing.mqh),
   // restored before the handshake for the same reason as the grid state.
   if(!IsTesterMode())
      RestoreStandingStrategyState();

   // Dashboard Auto-Strategy toggle: defaults to InpAutoStrategyActiveDefault,
   // but the Strategy Tester harness (InpTesterAutoTrade) is self-contained --
   // there is no live bridge/Dashboard in a backtest to send
   // ENABLE_AUTO_STRATEGY, so force it active whenever that harness is armed.
   g_AutoStrategyActive = InpAutoStrategyActiveDefault || (IsTesterMode() && (InpTesterAutoTrade || InpNsTesterDeploy || InpSwTesterDeploy));
   // Backtest harness for the standing strategies (no bridge to deploy them).
   StandingStrategyTesterDeploy();

   g_regimeAnalyzer.Init(_Symbol);
   g_mtfStructure.Init(_Symbol);
   // Clamped globals, not the raw inputs -- SET_EA_CONFIG can move the threshold
   // and the trail settings after this, a restored snapshot may already have,
   // and the manager must read the same numbers EA_CONFIG reports. The base
   // lock's on/off is still the input: SET_GLOBAL_BREAKEVEN is session-only.
   g_globalBE.Init(InpGlobalBEEnabledDefault, g_globalBEThresholdMoney, g_globalBETrailEnabled, g_globalBETrailStepPips,
                   g_globalBETrailDistancePips, g_globalBETrailCoverage);
   g_basketTarget.Init(InpBasketTargetEnabledDefault, InpBasketTargetMoneyDefault);
   g_basketEquityTrail.Init(InpBasketEquityTrailEnabledDefault, InpBasketEquityTrailMoneyDefault);
   g_timeExit.Init(InpTimeExitEnabledDefault, InpTimeExitMaxMinutesDefault);

   if(IsTesterMode())
   {
      LogInfo(StringFormat("BridgeEA: Strategy Tester detected - live bridge connection skipped. InpTesterAutoTrade=%s",
                  InpTesterAutoTrade ? "true (synthesizing orders every " + IntegerToString(InpTesterOrderEveryNBars) + " bars)" : "false (no synthesized trades)"));

   }
   else if(ConnectBridge())
   {
      SendInit();
      SendAccountInfo();
      // Dynamic Symbol Synchronization: hand the bridge this terminal's
      // Market Watch up front so the app's symbol picker is populated the
      // moment it connects, without having to ask for it first.
      SendMarketWatchSymbols();
      // The app must never guess what tuning the EA is running, and this is
      // not on a timer -- it is sent here and after each accepted write.
      SendEaConfig("", "");
      SendStrategyDeploysStatus(); // restored Strategy N/S deploys, so the app's Stop controls are right at once
      SendTradeZonesStatus(); // on EVERY connect, even with no zones: the bridge reads its arrival as "this EA supports Zones"
   }

   EventSetMillisecondTimer(MathMax(InpSocketPollMs, 10));

   // EA Control Panel (ControlPanel.mqh): on-chart buttons for a manual
   // safety-lockout reset and bridge stop/restart. Skipped in Strategy
   // Tester -- a MessageBox would block a backtest on a modal no one is
   // present to click, and there is no live bridge process to control.
   if(!IsTesterMode())
      InitControlPanel();

   // Last, with everything initialised: a switch re-runs OnDeinit/OnInit.
   EnsureBrokerChartSymbol();

   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason)
{
   if(!IsTesterMode())
      DeinitControlPanel();

   // Captures the exact latest grid ladder/cycle state before this restart --
   // a clean shutdown (recompile/remove/terminal close) always fires this, so
   // this is the save that actually matters; the periodic OnTimer save below
   // is only a safety net for an unclean crash. See StrategyXGrid.mqh's grid
   // state persistence header comment.
   if(!IsTesterMode())
      PersistGridState();
   if(!IsTesterMode() && g_groupStateDirty)
      PersistGroupState();
   PersistStandingStrategyState(); // no-op in the Strategy Tester
   PersistTradeZones();            // no-op in the Strategy Tester
   ReleaseStandingStrategyHandles();

   EventKillTimer();
   g_regimeAnalyzer.Deinit();
   for(int i = 0; i < ArraySize(g_watchedRegimeAnalyzers); i++)
      g_watchedRegimeAnalyzers[i].Deinit();
   g_mtfStructure.Deinit();
   if(g_socket != INVALID_HANDLE)
   {
      SocketClose(g_socket);
      g_socket = INVALID_HANDLE;
   }
   for(int i = 0; i < ArraySize(g_atrHandles); i++)
      IndicatorRelease(g_atrHandles[i]);
   ArrayFree(g_atrHandles);
   ArrayFree(g_atrSymbols);
}

// Kept lean per CLAUDE.md's <10ms tick-loop budget: only pushes a quote when
// price actually changed, and does no trading/indicator work here (beyond
// the O(1) equity kill-switch check, which is just two AccountInfoDouble
// reads and a comparison -- see CheckEquityKillSwitch).
void OnTick()
{
   CheckEquityKillSwitch();

   // Virtual SL/TP at quote rate for the chart symbol (OnTimer covers every
   // symbol at 100 ms). Before the unchanged-quote early return below: a level
   // is a price test, and re-testing a price that did not move is harmless.
   VirtualSlTpCheck();

   // Close on Reversal at quote rate, same reasoning: the giveback test is a
   // price test, and the faster it runs the closer to the peak it closes.
   ReversalGuardOnTick();

   // Phase 13: cheap on every tick (one TimeCurrent() comparison) except
   // the tick a fresh M1 candle closes or InpRegimeBroadcastSeconds
   // elapses, matching the Chandelier trail's own "only do the real work
   // once per bar" pattern -- see MarketRegimeAnalyzer.mqh's Update. The
   // per-minute floor exists so the bridge's cached reading is fresh when
   // the app asks for a pre-trade strategy recommendation, regardless of
   // which timeframe this EA happens to be attached to.
   g_regimeAnalyzer.Update();

   // Multi-Timeframe Structure & POI Engine. Same "only do the real work
   // once per bar" gate, anchored on the entry timeframe with a 5-minute
   // floor (InpMtfBroadcastSeconds) -- D1/H4 structure does not move minute
   // to minute, and its CopyRates cost is real.
   //
   // Deliberately OUTSIDE the g_AutoStrategyActive block below: that gate
   // exists to stop autonomous *entries*, and this triggers none. It reads
   // history and broadcasts a map; it places nothing.
   g_mtfStructure.Update();

   // Dashboard Auto-Strategy toggle: every autonomous entry-triggering call
   // below is gated behind it -- while off, dormant grids stay dormant,
   // Strategy Z VWAP stops evaluating new entries, and the tester harness
   // stops synthesizing orders. Manually-triggered commands (EXECUTE_ORDER, DEPLOY_STRATEGY_X,
   // DEPLOY_STRATEGY_Z_VWAP) are unaffected -- they're handled from
   // HandleIncomingMessage, not from here.
   if(g_AutoStrategyActive)
   {
      // Distance-Aware Grid Deployment Guard: watches every Dormant/Pending
      // grid's symbol for price touching its range, re-evaluating ADX on the
      // spot to decide whether to activate it or keep it dormant with a
      // warning (see StrategyXGrid.mqh). Cheap when nothing is dormant.
      DormantGridUpdate();

      // Strategy Z VWAP: evaluates the fade-VWAP entry/time-exit signals once
      // per closed candle for every armed deploy (see StrategyZ_VWAP.mqh).
      // Cheap when nothing is deployed.
      StrategyZVwapUpdate();

      // Strategy N Night Scalp / Strategy S Swing: standing, persisted
      // deploys evaluated once per closed bar (StrategyN_NightScalp.mqh,
      // StrategyS_Swing.mqh). Cheap when nothing is deployed.
      StrategyNNightScalpUpdate();
      StrategySSwingUpdate();

      if(IsTesterMode() && InpTesterAutoTrade)
         TesterDriverOnTick();
   }

   // Staggered / TWAP Execution Engine: drips out any queued market slices
   // due this tick (see StrategyXGrid.mqh's StaggeredQueueUpdate). Cheap when
   // no queue is active.
   //
   // Deliberately OUTSIDE the g_AutoStrategyActive block above. A queue only
   // exists because the trader deployed a grid by hand, so its slices are
   // the rest of an explicit order, not an autonomous entry -- gating them
   // left an at-market grid leg filled at 1 of InpSliceCount slices whenever
   // Auto-Strategy was off (its default). Switching Auto-Strategy off still
   // cancels every in-flight queue (HandleSetAutoStrategy ->
   // ClearStaggeredQueues), so the emergency-stop behaviour is unchanged.
   StaggeredQueueUpdate();

   // MODIFY_GRID leg resizes: re-places any leg whose cancellation the
   // server has now confirmed (see StrategyXGrid.mqh's GridResizeQueueUpdate).
   // Deliberately outside the g_AutoStrategyActive block above -- a resize is
   // something the trader explicitly asked for, and leaving a cancelled leg
   // un-replaced because autonomous entry happens to be off would be a hole
   // in the ladder nobody asked for. Also ahead of the unchanged-tick return
   // below, so a confirmation isn't left waiting on the next price move.
   // Cheap when no resize is queued.
   GridResizeQueueUpdate();

   MqlTick tick;
   if(!SymbolInfoTick(_Symbol, tick))
      return;
   if(tick.bid == g_lastBid && tick.ask == g_lastAsk)
      return;
   g_lastBid = tick.bid;
   g_lastAsk = tick.ask;

   // Scalp Grid cycle exits for grids on THIS chart's symbol, checked on the
   // quote that moves them rather than up to InpChandelierCheckSec later (see
   // StrategyXGrid.mqh's GridProfitFastUpdate). Deliberately outside the
   // g_AutoStrategyActive block above and ahead of the tester return: a
   // manually deployed grid needs its exits just as much as an autonomous
   // one, and the tester should exercise the same path live trading does.
   // OnTimer still owns the closing-phase retry and the recycle.
   GridProfitFastUpdate();
   // Rescue Hedge detection at tick rate, same split and same reasoning as
   // GridProfitFastUpdate above: the net-target and abort thresholds must
   // not be noticed a timer tick late. Settlement stays in OnTimer.
   RescueHedgeFastUpdate();
   // Profit Cycle entries and its scalp-loss budget, same tick-rate
   // reasoning: a loss limit noticed a timer tick late is a loss limit
   // that let one more scalp through.
   ProfitCycleFastUpdate();

   if(IsTesterMode())
      return; // no live bridge to push a quote to -- see this file's header comment

   double point = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   int spreadPoints = (point > 0) ? (int)MathRound((tick.ask - tick.bid) / point) : 0;
   SendTickUpdate(_Symbol, tick.bid, tick.ask, spreadPoints);
}

void OnTimer()
{
   CheckBrokerChartSymbolDeferred();

   // Account Capital Protection, evaluated here as well as in OnTick.
   //
   // OnTick only fires when the ATTACHED CHART SYMBOL quotes. Positions are
   // account-wide (basket bookkeeping, Multi-Symbol Price Streaming, a
   // rescue adopting a hand-opened position on another instrument), so a
   // chart symbol whose session has closed -- or an illiquid one, or a feed
   // stall -- would otherwise silence the 10% peak-equity floor precisely
   // while other instruments keep moving against the account. Every other
   // periodic risk task already runs on this timer; this is O(1) (two
   // AccountInfoDouble reads and a comparison), and the function latches on
   // g_emergencyHalt so running it from both places cannot double-fire.
   CheckEquityKillSwitch();

   // Virtual SL/TP: every held level against the live quote, on EVERY symbol
   // (OnTick only fires for the chart's own). Right after the kill-switch and
   // before the guards, so a level that was just reached is acted on before
   // anything below can re-write it. A no-op with nothing held.
   VirtualSlTpBindPending();

   // Max Lot ladders: fill counts, closing a ladder whose position closed,
   // and ending the kill-switch pause once a FULL ladder is gone. A no-op
   // with no ladder live.
   MaxLotLadderUpdate();
   // Zones: fill counts, reentries after a take profit, expiry, the pause
   // sweep and the status frame. Throttled; a no-op with no zones (TradeZones.mqh).
   TradeZonesUpdate();
   VirtualSlTpCheck();

   // Manual Risk Guard: stops on hand-opened positions. Self-throttled (once
   // a second while something changed, every 5 s otherwise) and a no-op
   // while disabled -- see ManualRiskGuardOnTimer.
   ManualRiskGuardOnTimer();
   // Manual TP Guard: take profits on the same positions, same cadence.
   // After the risk guard on purpose -- an SL it just sent is in its pending
   // table, which a TP write carries along (see ManualTpGuard.mqh's header).
   ManualTpGuardOnTimer();

   // Close on Reversal for every symbol (OnTick covers only the chart's own,
   // at quote rate). A no-op while disabled.
   ReversalGuardOnTick();

   if(!IsTesterMode())
   {
      PollSocket();
      CheckBridgeWatchdog();
      UpdateWatchedSymbolTicks();
      UpdateWatchedSymbolRegimes();
   }

   uint now = GetTickCount();
   if(now - g_lastChandelierCheckTick >= (uint)(InpChandelierCheckSec * 1000))
   {
      g_lastChandelierCheckTick = now;
      VirtualSlTpPruneVars();       // drops virtual-level GlobalVariables whose position is gone (VirtualSlTp.mqh)
      UpdateChandelierTrail();      // (A) autonomous runner closure via ATR trail
      g_globalBE.Update();
      g_basketTarget.Update();
      g_basketEquityTrail.Update();
      g_timeExit.Update();
      g_symBEClose.Update();
      g_symBELock.Update();
      g_tpLadder.Update();
      RunnerIsolationUpdate();      // per-grid Runner Isolation standing rule (StrategyXGrid.mqh)
      GridBreakevenUpdate();        // per-leg Grid Breakeven Lock, after the trail above so its ratchet sees the trail's stop (StrategyXGrid.mqh)
      GridProfitUpdate();           // per-grid Scalp Grid profit cycle: target, give-back lock, recycle (StrategyXGrid.mqh)
      RescueHedgeUpdate();          // Rescue Hedge settlement: fill timeouts, flatten retries, terminal resync (RescueHedge.mqh)
      ProfitCycleUpdate();          // Profit Cycle: notices a target that vanished on a symbol OnTick never fires for (ProfitCycle.mqh)

      // Periodic grid-state snapshot (StrategyXGrid.mqh) -- safety net for an
      // unclean crash between now and the next OnDeinit save; skipped
      // entirely once no grids are deployed.
      if(!IsTesterMode() && ArraySize(g_gridDeploys) > 0)
         PersistGridState();

      // EXECUTE_ORDER group registry: only when something changed, since
      // most passes change nothing.
      if(g_groupStateDirty)
         PersistGroupState();

      // Standing Strategy N/S deploys: drop "stopping" ones once flat, then
      // the same crash safety-net snapshot as the grid's.
      StandingStrategyHousekeeping();
      if(ArraySize(g_nsDeploys) > 0 || ArraySize(g_swDeploys) > 0)
         PersistStandingStrategyState();

      // EA Control Panel (ControlPanel.mqh): refresh the on-chart bridge
      // status readout from the supervisor's status file. A display poll,
      // not a trading input -- this cadence is plenty.
      if(!IsTesterMode())
         UpdateControlPanelStatus();
   }

   if(now - g_lastBasketStatusTick >= (uint)(InpBasketStatusIntervalSec * 1000))
   {
      g_lastBasketStatusTick = now;
      SendBasketStatus();
      SendRescueStatus();
      SendProfitCycleStatus();
      SendGridZoneStatus();
      if(ArraySize(g_nsDeploys) > 0 || ArraySize(g_swDeploys) > 0)
         SendStrategyDeploysStatus();
   }

   // Real-time telemetry fix: ACCOUNT_INFO used to go out only once on
   // connect (see OnInit/TryReconnect), so Balance/Equity/Margin/Spread in
   // the app froze at their connect-time values the instant the market went
   // quiet. Resend on this independent cadence -- unlike BASKET_STATUS above,
   // this fires even with zero open positions.
   if(!IsTesterMode() && now - g_lastAccountInfoTick >= (uint)(InpAccountInfoIntervalSec * 1000))
   {
      g_lastAccountInfoTick = now;
      SendAccountInfo();
   }

   // Chart Object Housekeeping -- self-throttled to InpChartObjectCleanupIntervalSec
   // inside the function itself, so this call is cheap even at the fast
   // OnTimer cadence (see the "=== Chart Object Housekeeping ===" input group).
   ChartObjectCleanupUpdate();
}

//+------------------------------------------------------------------+
//| EA Control Panel button clicks (ControlPanel.mqh). Not reached in |
//| Strategy Tester -- the panel is never created there.               |
//+------------------------------------------------------------------+
void OnChartEvent(const int id, const long &lparam, const double &dparam, const string &sparam)
{
   if(id == CHARTEVENT_OBJECT_CLICK)
      HandleControlPanelClick(sparam);
}

//+------------------------------------------------------------------+
//| Account Capital Protection: hard local equity kill-switch         |
//| (Phase RISK). Called every OnTick -- cheap (two AccountInfoDouble  |
//| reads + a comparison), independent of the bridge connection, and   |
//| independent of (in addition to) the VPS bridge's own floating-     |
//| drawdown/daily-loss guards (vps_bridge/src/risk/drawdownGuard.ts,  |
//| gridRiskGuard.ts): this one fires locally even if the bridge link  |
//| is down or the bridge process itself is unreachable.               |
//|                                                                    |
//| Tracks this session's peak ACCOUNT_EQUITY as a high-water mark; the |
//| instant equity falls below                                         |
//|   peakEquity * (1 - g_maxDrawdownPercent / 100)                     |
//| every pending order is cancelled, every position is force-closed,  |
//| EMERGENCY_HALT latches on, and an EMERGENCY_HALT message is sent to |
//| the bridge (best-effort -- SendLine no-ops safely if disconnected)  |
//| so the Android app's Safety Lockout banner can react. Once tripped, |
//| g_emergencyHalt stays latched -- and HandleExecuteOrder/            |
//| HandleDeployStrategyX keep rejecting every new order -- until it is  |
//| cleared deliberately, either by restarting the EA (see OnInit) or   |
//| by an explicit RESET_SAFETY_LOCKOUT from the app (see              |
//| HandleResetSafetyLockout, which runs those same two lines). Both    |
//| are manual acts, matching a hard-stop kill-switch's intent: this is  |
//| not a rule that quietly re-arms itself on a timer or on recovery.   |
//+------------------------------------------------------------------+

//+------------------------------------------------------------------+
//| Opens the emergency freeze hedge for one owned position: opposite  |
//| side, matching volume, with a protective stop -- the same shape as |
//| RescueSubmitHedge (RescueHedge.mqh), duplicated rather than shared |
//| because that function operates on a RESCUE SLOT and this ticket is |
//| never adopted into one (see HedgeOrCloseAllOwnedPositions's        |
//| comment on why Rescue-owned tickets are skipped entirely).         |
//|                                                                    |
//| Returns false -- meaning "close it instead" -- for every reason a  |
//| hedge could leave the account worse off than a close would: no     |
//| tick, a stop the broker will reject, insufficient free margin, or  |
//| the submit itself failing. Fail CLOSED, not open: an emergency     |
//| halt that ends with a naked unprotected position because a hedge   |
//| attempt silently did nothing would be worse than the old           |
//| close-everything behaviour it replaces.                            |
//+------------------------------------------------------------------+
bool SubmitKillSwitchHedge(ulong hostTicket)
{
   if(!PositionSelectByTicket(hostTicket))
      return false;

   string symbol      = PositionGetString(POSITION_SYMBOL);
   long   hostType    = PositionGetInteger(POSITION_TYPE);
   double hostVolume  = PositionGetDouble(POSITION_VOLUME);
   bool   hedgeIsBuy  = (hostType != POSITION_TYPE_BUY); // opposite of the host, never the same side

   MqlTick tick;
   if(!SymbolInfoTick(symbol, tick))
   {
      LogError(StringFormat("BridgeEA: kill-switch hedge not opened for #%I64u: no tick data for %s", hostTicket, symbol));
      return false;
   }

   double wanted = NormalizeVolume(symbol, hostVolume);
   double minVol = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);
   if(wanted <= 0 || wanted < minVol)
   {
      LogError(StringFormat("BridgeEA: kill-switch hedge not opened for #%I64u: %.2f lots is below the broker minimum %.2f for %s",
                          hostTicket, wanted, minVol, symbol));
      return false;
   }

   double entry      = hedgeIsBuy ? tick.ask : tick.bid;
   double slDistance = RescueDefaultHedgeSlDistance(symbol); // same ATR-first/fallback chain Rescue Hedge uses
   double sl         = NormalizePrice(symbol, hedgeIsBuy ? entry - slDistance : entry + slDistance);

   if(sl <= 0 || (hedgeIsBuy && sl >= entry) || (!hedgeIsBuy && sl <= entry))
   {
      LogError(StringFormat("BridgeEA: kill-switch hedge not opened for #%I64u: computed stop %s is not valid against entry %s",
                          hostTicket, DoubleToString(sl, 5), DoubleToString(entry, 5)));
      return false;
   }
   long   stopsLevel = SymbolInfoInteger(symbol, SYMBOL_TRADE_STOPS_LEVEL);
   double point       = SymbolInfoDouble(symbol, SYMBOL_POINT);
   if(stopsLevel > 0 && point > 0 && MathAbs(entry - sl) < stopsLevel * point)
   {
      LogError(StringFormat("BridgeEA: kill-switch hedge not opened for #%I64u: stop is inside the broker's minimum stop distance (%d points)",
                          hostTicket, (int)stopsLevel));
      return false;
   }

   double margin = 0;
   ENUM_ORDER_TYPE orderType = hedgeIsBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   if(OrderCalcMargin(orderType, symbol, wanted, entry, margin) && margin > AccountInfoDouble(ACCOUNT_MARGIN_FREE))
   {
      LogError(StringFormat("BridgeEA: kill-switch hedge not opened for #%I64u: needs %.2f margin against %.2f free",
                          hostTicket, margin, AccountInfoDouble(ACCOUNT_MARGIN_FREE)));
      return false;
   }

   MqlTradeRequest req;
   MqlTradeResult  res;
   ZeroMemory(req);
   ZeroMemory(res);
   req.action       = TRADE_ACTION_DEAL;
   req.symbol       = symbol;
   req.volume       = wanted;
   req.type         = orderType;
   req.price        = entry;
   req.sl           = sl;
   req.deviation    = PipsToPoints(symbol, InpSlippagePips);
   req.magic        = (ulong)MagicForKillSwitchHedge();
   req.type_filling = GetFillingMode(symbol);
   req.comment      = "KillSwitchHedge";

   RecordPendingEntrySubmit((long)req.magic, GetTickCount());

   if(!OrderSendAsync(req, res))
   {
      LogError(StringFormat("BridgeEA: kill-switch hedge submit FAILED for #%I64u, err=%d retcode=%d",
                          hostTicket, GetLastError(), res.retcode));
      return false;
   }

   LogError(StringFormat("BridgeEA: kill-switch FROZE #%I64u with a %.2f %s %s hedge, stop %s",
               hostTicket, wanted, hedgeIsBuy ? "BUY" : "SELL", symbol,
               DoubleToString(sl, (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS))));
   return true;
}

//+------------------------------------------------------------------+
//| Replaces the old unconditional CloseAllPositions() at trip time.   |
//| For every owned position: hedge it (freeze the P&L roughly where   |
//| it already was) when the trader has opted into that and the       |
//| account can actually hold an opposite position; otherwise close it |
//| exactly as before. Pending orders are never hedged -- there is no  |
//| exposure yet to freeze -- so CancelAllPendingOrders is untouched   |
//| and still called unconditionally by the caller.                   |
//|                                                                    |
//| Rescue-owned tickets (a live rescue's host or its hedge leg) are   |
//| skipped entirely: RescueCheckAbort already reacts to               |
//| g_emergencyHalt on its own terms (RESCUE_END_KILL_SWITCH), and      |
//| opening a SECOND, uncoordinated hedge against a host Rescue is      |
//| already hedging would breach Rescue's own G1 anti-reversal ceiling  |
//| the moment the two disagree about how much of the host is already  |
//| covered.                                                            |
//+------------------------------------------------------------------+
void HedgeOrCloseAllOwnedPositions(int &positionsHedged, int &positionsClosed)
{
   positionsHedged = 0;
   positionsClosed = 0;
   bool attemptHedge = g_killSwitchPreferHedge && IsHedgingAccount();

   // Snapshot tickets before acting: opening or closing positions mutates
   // the live list mid-loop, and PositionGetTicket(i) is only meaningful
   // against a list that index doesn't shift out from under.
   ulong tickets[];
   ArrayResize(tickets, 0);
   int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      long magic = (long)PositionGetInteger(POSITION_MAGIC);
      // IsOurMagic, NOT IsCommandableMagic -- the equity kill-switch does not
      // follow the Basket Command Scope, deliberately. It is an autonomous
      // guard that fires without anyone asking, and having a drawdown trip
      // flatten trades the trader placed by hand is a decision that needs to be
      // made on its own terms, not inherited from a setting whose stated
      // purpose is which positions a COMMAND may touch.
      //
      // InpKillSwitchIncludesManual is that own-terms switch: ON sweeps every
      // position on the account regardless of magic, OFF (default) keeps the
      // historical EA-owned-only behaviour.
      if(!InpKillSwitchIncludesManual && !IsOurMagic(magic))
         continue;
      // Unconditional, and NOT governed by the switch above: this is not a
      // scope question. A second hedge against a host Rescue is already
      // covering would breach Rescue's own G1 anti-reversal ceiling the moment
      // the two disagree about how much of the host is covered, and
      // RescueCheckAbort already reacts to g_emergencyHalt on its own terms.
      if(IsRescueMagic(magic) || IsRescueAdoptedTicket(ticket))
         continue;
      // Also unconditional: SweepResidualHaltExposure re-enters here every
      // kHaltSweepIntervalMs while anything is left. Without this a host that
      // is already frozen (hedged) would get a second opposite hedge, flipping
      // its net, and a kill-switch hedge would itself be hedged.
      if(IsKillSwitchHedgeMagic(magic) || IsKillSwitchFrozenHost(ticket))
         continue;
      int n = ArraySize(tickets);
      ArrayResize(tickets, n + 1);
      tickets[n] = ticket;
   }

   for(int i = 0; i < ArraySize(tickets); i++)
   {
      ulong ticket = tickets[i];
      if(attemptHedge && SubmitKillSwitchHedge(ticket))
      {
         MarkKillSwitchFrozen(ticket);
         positionsHedged++;
         continue;
      }
      if(ClosePositionAsync(ticket))
         positionsClosed++;
   }
}

//+------------------------------------------------------------------+
//| Re-flattens anything of ours still live while the halt is latched. |
//|                                                                    |
//| The trip itself fires exactly one round of CancelAllPendingOrders/ |
//| HedgeOrCloseAllOwnedPositions, and both are best-effort: they      |
//| submit via OrderSendAsync and count submissions, not confirmations.|
//| A broker refusal -- requote, off-quotes, a symbol whose session    |
//| closed between the trip and the send -- therefore leaves real      |
//| exposure open behind a latched halt, with the app's Safety Lockout |
//| banner implying the account is flat. This converges on actually    |
//| flat -- or actually frozen, for anything the trip successfully     |
//| hedged instead of closing.                                         |
//|                                                                    |
//| A frozen host and its kill-switch hedge are deliberately excluded  |
//| from both counts and from the retry itself: they are not residual  |
//| exposure, they are the intended outcome of the trip, and sweeping  |
//| them here would fight the very hedge the trip just opened.         |
//|                                                                    |
//| Throttled to kHaltSweepIntervalMs so orders already in flight      |
//| aren't re-sent before the server has answered.                     |
//+------------------------------------------------------------------+
void SweepResidualHaltExposure()
{
   uint now = GetTickCount();
   if(now - g_lastHaltSweepTick < (uint)kHaltSweepIntervalMs)
      return;
   g_lastHaltSweepTick = now;

   PruneKillSwitchFrozenHosts();

   // Both detectors below use the SAME scope the trip itself swept with
   // (InpKillSwitchIncludesManual), or they would never converge: counting
   // only EA-owned leftovers while the trip flattened the whole account would
   // report "nothing residual" and silently stop retrying the very tickets a
   // broker refusal had left open.
   int residualPendings = 0;
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0)
         continue;
      if(InpKillSwitchIncludesManual || IsOurMagic((long)OrderGetInteger(ORDER_MAGIC)))
         residualPendings++;
   }

   int residualPositions = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      long magic = (long)PositionGetInteger(POSITION_MAGIC);
      if(!InpKillSwitchIncludesManual && !IsOurMagic(magic))
         continue;
      if(IsKillSwitchHedgeMagic(magic) || IsKillSwitchFrozenHost(ticket))
         continue;
      residualPositions++;
   }

   if(residualPendings == 0 && residualPositions == 0)
      return;

   LogError(StringFormat("BridgeEA: EMERGENCY HALT still exposed - retrying flatten of %d pending order(s) and %d position(s)",
               residualPendings, residualPositions));
   if(residualPendings > 0)
      CancelAllPendingOrders(InpKillSwitchIncludesManual);
   if(residualPositions > 0)
   {
      int hedged = 0, closed = 0;
      HedgeOrCloseAllOwnedPositions(hedged, closed);
   }
}

// Server-day number used to detect the daily rollover in DAY_START mode.
int KillSwitchServerDay()
{
   return (int)(TimeTradeServer() / 86400);
}

// Terminal global variables holding the DAY_START base, keyed by account so a
// different login never reads another account's base.
string KillSwitchBaseVar() { return StringFormat("MTX_KS_BASE_%I64d", (long)AccountInfoInteger(ACCOUNT_LOGIN)); }
string KillSwitchDayVar()  { return StringFormat("MTX_KS_DAY_%I64d",  (long)AccountInfoInteger(ACCOUNT_LOGIN)); }

void KillSwitchPersistBaseline()
{
   if(InpKillSwitchBaseline != KS_BASE_DAY_START)
      return;
   GlobalVariableSet(KillSwitchBaseVar(), g_peakEquity);
   GlobalVariableSet(KillSwitchDayVar(), (double)g_baselineDay);
}

// True (and g_peakEquity/g_baselineDay set) when a base stored earlier the
// SAME server day exists; false means the caller must seed a fresh one.
bool KillSwitchRestoreBaseline()
{
   if(InpKillSwitchBaseline != KS_BASE_DAY_START)
      return false;
   string baseVar = KillSwitchBaseVar();
   string dayVar  = KillSwitchDayVar();
   if(!GlobalVariableCheck(baseVar) || !GlobalVariableCheck(dayVar))
      return false;
   double base = GlobalVariableGet(baseVar);
   int    day  = (int)GlobalVariableGet(dayVar);
   if(base <= 0.0 || day != KillSwitchServerDay())
      return false;
   g_peakEquity  = base;
   g_baselineDay = day;
   return true;
}

// KS_BASE_PEAK seed: the lower of balance and equity, so open profit is never
// in the base, and a start / reset taken during an open loss does not trip at
// once (the loss already on the books is the starting point, as before 4.48).
// From here only realized profit raises it (CheckEquityKillSwitch). A no-op on
// g_peakEquity in KS_BASE_DAY_START, which keeps its own daily seed.
void KillSwitchSeedPeakBase()
{
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double equity  = AccountInfoDouble(ACCOUNT_EQUITY);
   g_ksSeedBase    = MathMin(balance, equity);
   g_ksSeedBalance = balance;
   g_ksMaxBalance  = balance;
   if(InpKillSwitchBaseline != KS_BASE_DAY_START)
      g_peakEquity = g_ksSeedBase;
}

void CheckEquityKillSwitch()
{
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   if(InpKillSwitchBaseline == KS_BASE_DAY_START)
   {
      // Daily base: re-seeded at server-day rollover, then raised to the
      // latest balance (realized profit only -- floating profit never moves
      // it, closed losses never lower it). Skipped while halted: a latched
      // halt must keep reporting the floor it tripped on until reset.
      if(!g_emergencyHalt)
      {
         double balance = AccountInfoDouble(ACCOUNT_BALANCE);
         int today = KillSwitchServerDay();
         if(today != g_baselineDay)
         {
            g_baselineDay = today;
            g_peakEquity = MathMax(equity, balance);
            KillSwitchPersistBaseline();
            LogInfo(StringFormat("BridgeEA: kill-switch daily baseline re-seeded to %.2f (max of balance/equity at server-day rollover).", g_peakEquity));
         }
         else if(balance > g_peakEquity)
         {
            g_peakEquity = balance;
            KillSwitchPersistBaseline();
         }
      }
   }
   else
   {
      // Realized profit only: open profit never raises the line.
      double balance = AccountInfoDouble(ACCOUNT_BALANCE);
      if(balance > g_ksMaxBalance)
         g_ksMaxBalance = balance;
      g_peakEquity = g_ksSeedBase + MathMax(0.0, g_ksMaxBalance - g_ksSeedBalance);
   }

   if(g_emergencyHalt)
   {
      // Already halted, but the flatten is not proven to have finished. The
      // trip below latches the halt and fires one round of cancels/closes;
      // if any of those were refused -- requote, market closed, a symbol
      // whose session had already ended -- the account is still exposed
      // while the app shows a Safety Lockout banner implying it is flat.
      // Retry until nothing of ours is left, rather than assuming a single
      // best-effort pass succeeded.
      SweepResidualHaltExposure();
      return;
   }

   // A FULL Max Lot ladder or a FULL fixed-lot grid is live: the trader
   // chose to risk the whole balance on it, so the trip below is paused
   // until it closes (MaxLotLadder.mqh, StrategyXGrid.mqh's
   // GridFullTierKillSwitchPaused). g_peakEquity above keeps updating
   // meanwhile.
   if(MaxLotKillSwitchPaused() || GridFullTierKillSwitchPaused())
   {
      g_maxLotKillSwitchWasPaused = true;
      return;
   }
   if(g_maxLotKillSwitchWasPaused)
   {
      g_maxLotKillSwitchWasPaused = false;
      MaxLotRearmKillSwitch();
   }

   // Disabled (ceiling == 0): no autonomous drawdown protection while set
   // this way. g_peakEquity above still ratchets regardless, so re-enabling
   // mid-session has a meaningful baseline rather than restarting from
   // whatever equity happens to be current at that moment.
   if(g_maxDrawdownPercent <= 0.0)
      return;

   if(g_peakEquity <= 0)
      return;

   double equityFloor = g_peakEquity * (1.0 - g_maxDrawdownPercent / 100.0);
   if(equity >= equityFloor)
      return;

   g_emergencyHalt = true;
   double drawdownPercent = (1.0 - equity / g_peakEquity) * 100.0;
   int pendingsCancelled = CancelAllPendingOrders(InpKillSwitchIncludesManual);
   int positionsHedged = 0;
   int positionsClosed  = 0;
   HedgeOrCloseAllOwnedPositions(positionsHedged, positionsClosed);
   LogError(StringFormat("BridgeEA: EMERGENCY HALT - equity %.2f fell below the %.1f%% floor %.2f (base %.2f, %s). Cancelled %d pending order(s), hedged %d position(s), closed %d position(s).",
               equity, g_maxDrawdownPercent, equityFloor, g_peakEquity,
               (InpKillSwitchBaseline == KS_BASE_DAY_START) ? "day-start baseline" : "best closed balance",
               pendingsCancelled, positionsHedged, positionsClosed));
   SendEmergencyHalt("MAX_DRAWDOWN", equity, g_peakEquity, drawdownPercent, positionsHedged, positionsClosed);
   // HedgeOrCloseAllOwnedPositions above already flattened or frozen the
   // scalp legs (they carry our magics); this retires the cycle bookkeeping
   // so the app stops reporting cycles that have nothing left to run,
   // rather than leaving them looking active against a halted EA.
   ProfitCycleOnKillSwitch();
   // Zones: the limits are already cancelled; this stops any reentry and
   // pauses or ends each zone so nothing is ever re-placed on its own.
   TradeZonesOnKillSwitch();
}

//+------------------------------------------------------------------+
//| Reports a broker-side refusal of one of our submitted requests.    |
//|                                                                    |
//| Called only from the TRADE_TRANSACTION_REQUEST arm of              |
//| OnTradeTransaction. Scoped to IsOurMagic so another EA's or a      |
//| hand-placed order's refusal is never attributed to this one, and   |
//| silent for the success retcodes (DONE/PLACED/DONE_PARTIAL), whose  |
//| real outcome is reported off the resulting deal instead.           |
//|                                                                    |
//| PARTIAL is deliberately not treated as a rejection: it fills, and  |
//| the DEAL_ADD path reports the filled volume as it normally would.  |
//+------------------------------------------------------------------+
void ReportRejectedRequest(const MqlTradeRequest &request, const MqlTradeResult &result)
{
   if(result.retcode == TRADE_RETCODE_DONE ||
      result.retcode == TRADE_RETCODE_PLACED ||
      result.retcode == TRADE_RETCODE_DONE_PARTIAL)
      return;

   // A refused CLOSE (ClosePositionAsync/CLOSE_ALL/NUKE_ALL) carries no magic,
   // so the IsOurMagic filter below used to drop it without a trace: a
   // broker-rejected "Close everything" left nothing at all in the log.
   if(request.action == TRADE_ACTION_DEAL && request.position != 0)
   {
      LogError(StringFormat("BridgeEA: broker rejected CLOSE of #%I64u (%s) - retcode=%d comment=%s",
                          request.position, request.symbol, result.retcode, result.comment));
      // Falls through on purpose: paths that did set a magic keep their existing
      // REJECTED TRADE_UPDATE below; this only adds the missing log line.
   }

   long magic = (long)request.magic;
   if(!IsOurMagic(magic))
      return;
   if(IsMaxLotLadderMagic(magic))
      MaxLotLadderNoteRejected(magic);
   if(IsTradeZoneMagic(magic))
      TradeZoneNoteRejected(magic, result.comment);

   string label = "";
   string orderId = ResolveOrderIdForMagic(magic, label);
   if(StringLen(orderId) == 0)
   {
      // The deploy/group this magic belongs to is already gone (retired, or
      // the refusal outlived it). Still worth the operator log; there is no
      // orderId for the app to correlate against, so nothing is sent.
      LogError(StringFormat("BridgeEA: broker rejected an unresolvable request, magic=%I64d retcode=%d comment=%s",
                          magic, result.retcode, result.comment));
      return;
   }

   LogError(StringFormat("BridgeEA: broker rejected %s (%s) - retcode=%d comment=%s",
                       orderId, label, result.retcode, result.comment));

   // Clear the submit-latency/trace bookkeeping this request reserved, so a
   // rejected send doesn't leave an entry to be mis-attributed to a later
   // fill that reuses the same magic (a grid level re-arming, say).
   TakePendingEntryLatency(magic, GetTickCount());
   long tMobileSentMs = -1, tVpsReceivedMs = -1, tEaReceivedMs = -1;
   TakeExecutionTrace(magic, tMobileSentMs, tVpsReceivedMs, tEaReceivedMs);

   string rejectReason = (StringLen(result.comment) > 0)
                         ? StringFormat("Broker refused: %s (retcode %d)", result.comment, (int)result.retcode)
                         : StringFormat("Broker refused the order (retcode %d)", (int)result.retcode);
   SendRejectedUpdate(orderId, rejectReason, (int)result.retcode, request.price, request.volume, label);
}

void OnTradeTransaction(const MqlTradeTransaction &trans, const MqlTradeRequest &request, const MqlTradeResult &result)
{
   // Manual Risk Guard: any deal (a hand trade opened, added to or closed)
   // or position change (the trader dragging a stop) may move a group's
   // shared SL. Only a flag -- the sweep runs from OnTimer, and it is set
   // before every early return below because those all filter to THIS EA's
   // magics, while the guard cares about magic 0.
   if(trans.type == TRADE_TRANSACTION_DEAL_ADD || trans.type == TRADE_TRANSACTION_POSITION)
   {
      ManualRiskGuardMarkDirty();
      ManualTpGuardMarkDirty();
   }

   // A broker REFUSAL never produces a deal, so it would never reach the
   // DEAL_ADD path below and the app would hear nothing at all: the bridge
   // has already ACKed the command, and the trader is left unable to tell a
   // rejected order from one that simply hasn't filled yet.
   //
   // OrderSendAsync returning true only means the request left the terminal.
   // The server's verdict arrives here, as TRADE_TRANSACTION_REQUEST with the
   // real retcode -- this is the only place INVALID_STOPS, NO_MONEY,
   // MARKET_CLOSED or an off-quotes refusal is observable.
   if(trans.type == TRADE_TRANSACTION_REQUEST)
   {
      ReportRejectedRequest(request, result);
      return;
   }

   if(trans.type != TRADE_TRANSACTION_DEAL_ADD)
      return;
   if(!HistoryDealSelect(trans.deal))
      return;

   long magic = (long)HistoryDealGetInteger(trans.deal, DEAL_MAGIC);

   // BEFORE the IsOurMagic early-out, deliberately. A deal on a rescue's
   // adopted host carries the host's own magic -- 0 for a hand-opened
   // position -- so it would be discarded below. That deal is precisely how
   // we learn the trader closed their position in the terminal while a
   // rescue was running, and until we know, the hedge is running naked.
   if(RescueNoticeHostDeal(trans.deal, magic))
      return;

   if(!IsOurMagic(magic))
      return;

   // BEFORE IsRescueMagic: the Profit Cycle band is the narrower one and
   // sits below rescue's open-ended band, so it has to be tested first or
   // every scalp deal would classify as a rescue leg.
   if(IsProfitCycleMagic(magic))
   {
      HandleProfitCycleDealTransaction(magic, trans.deal);
      return;
   }

   // The Zones band sits between Profit Cycle's and Rescue's, carved off
   // Profit Cycle's top, so it too has to be tested before IsRescueMagic.
   if(IsTradeZoneMagic(magic))
   {
      HandleTradeZoneDeal(magic, trans.deal);
      return;
   }

   // BEFORE IsRescueMagic, same reason as Profit Cycle above: the ladder
   // band sits directly above Rescue's.
   if(IsMaxLotLadderMagic(magic))
   {
      HandleMaxLotLadderDeal(magic, trans.deal);
      return;
   }

   if(IsRescueMagic(magic))
   {
      HandleRescueDealTransaction(magic, trans.deal);
      return;
   }

   // A leg a retired strategy (Martingale/DCA ladder, Envelopes, Trend) left
   // open: nothing manages it any more, and letting it fall through to the
   // tranche decode below would misread it as a tranche group.
   if(IsRetiredStrategyMagic(magic))
      return;

   if(IsZVwapMagic(magic))
   {
      HandleZVwapDealTransaction(magic, trans.deal);
      return;
   }

   if(IsNsMagic(magic))
   {
      HandleNsDealTransaction(magic, trans.deal);
      return;
   }

   if(IsSwMagic(magic))
   {
      HandleSwDealTransaction(magic, trans.deal);
      return;
   }

   if(IsGridMagic(magic))
   {
      HandleGridDealTransaction(magic, trans.deal);
      return;
   }

   int groupId, trancheIdx;
   ParseMagic(magic, groupId, trancheIdx);
   int gi = FindGroup(groupId);
   if(gi < 0)
      return;

   string orderId   = g_groups[gi].orderId;
   ulong  positionId = (ulong)HistoryDealGetInteger(trans.deal, DEAL_POSITION_ID);
   long   entry      = HistoryDealGetInteger(trans.deal, DEAL_ENTRY);
   double price       = HistoryDealGetDouble(trans.deal, DEAL_PRICE);
   double volume       = HistoryDealGetDouble(trans.deal, DEAL_VOLUME);
   long   reason      = HistoryDealGetInteger(trans.deal, DEAL_REASON);
   double dealProfit     = HistoryDealGetDouble(trans.deal, DEAL_PROFIT);
   double dealCommission = HistoryDealGetDouble(trans.deal, DEAL_COMMISSION);
   double dealSwap        = HistoryDealGetDouble(trans.deal, DEAL_SWAP);
   string tranche          = TrancheLabel(trancheIdx);

   if(entry == DEAL_ENTRY_IN)
   {
      // Virtual SL/TP: give the new position the levels its order registered.
      // Before anything else in this branch, so the level is held from the
      // first moment the position exists.
      VirtualSlTpBindFill(positionId, magic);
      AddTranche(groupId, trancheIdx, positionId);
      long latency = TakePendingEntryLatency(magic, GetTickCount());

      // Phase 7: t_broker_filled is stamped right here, the earliest point
      // this deal is known about; combined with whatever trace was recorded
      // at submit time (SendTrancheAsync), this closes the loop on the
      // Touch Event -> VPS -> EA -> Broker Fill pipeline.
      long tMobileSentMs = -1, tVpsReceivedMs = -1, tEaReceivedMs = -1, tBrokerFilledMs = -1;
      if(TakeExecutionTrace(magic, tMobileSentMs, tVpsReceivedMs, tEaReceivedMs))
         tBrokerFilledMs = EpochMillis();

      SendTradeUpdate(orderId, (long)positionId, "FILLED", price, volume, tranche, dealProfit, dealCommission, dealSwap, latency,
                       tMobileSentMs, tVpsReceivedMs, tEaReceivedMs, tBrokerFilledMs);
   }
   else if(entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY)
   {
      bool stillOpen = PositionSelectByTicket(positionId);
      long latency = TakePendingCloseLatency((long)positionId, GetTickCount());
      SendTradeUpdate(orderId, (long)positionId, stillOpen ? "PARTIAL" : "CLOSED", price, volume, tranche, dealProfit, dealCommission, dealSwap, latency);

      // Additive, not a substitute for RescueNoticeHostDeal above: this
      // branch only ever runs for an EA-owned (IsOurMagic) deal, so
      // RescueNoticeHostDeal's own IsOurMagic early-out already skipped it.
      // A tranche leg under an active InpRescueAdoptOwnTranche rescue is
      // exactly that case -- book it here so a tranche-hosted rescue gets
      // the same immediate host-vanished/host-trimmed detection a
      // hand-opened host already gets from RescueNoticeHostDeal, instead of
      // waiting on RescueEvaluate's slower per-tick/per-timer G7 polling.
      if(IsRescueAdoptedTicket(positionId))
      {
         int ri = FindRescueByHostTicket(positionId);
         if(ri >= 0)
            RescueBookHostDeal(ri, trans.deal, positionId);
      }

      // FIBL trigger: tranche A (Scalp/TP1) hit its take-profit.
      // A virtual take profit is a market close sent by this EA, so it carries
      // DEAL_REASON_EXPERT, not DEAL_REASON_TP -- VirtualClosedByTp is how
      // tranche A's TP still arms FIBL when its level is held in the EA.
      if(trancheIdx == 0 && (reason == DEAL_REASON_TP || VirtualClosedByTp(positionId)))
         ArmFIBL(groupId);

      if(!stillOpen)
      {
         int ti = FindTrancheByTicket(positionId);
         if(ti >= 0)
            RemoveTrancheAt(ti);
      }
   }
}

string TrancheLabel(int trancheIdx)
{
   switch(trancheIdx)
   {
      case 0: return "A-Scalp";
      case 1: return "B-Structure";
      case 2: return "C-Runner";
      default: return "";
   }
}

//+------------------------------------------------------------------+
//| Strategy Tester harness (see this file's header comment)          |
//+------------------------------------------------------------------+
// True for every Strategy Tester run (backtest, optimization pass, or
// visual mode); false on a live/demo chart, where the real bridge
// connection is used as normal.
bool IsTesterMode()
{
   return (bool)MQLInfoInteger(MQL_TESTER);
}

// Fires once per newly closed bar on the chart's own period, synthesizing an
// EXECUTE_ORDER every InpTesterOrderEveryNBars bars and feeding it straight
// into HandleExecuteOrder -- the exact same parse/validate/execute path a
// real bridge-forwarded command takes -- so a backtest exercises multi-
// tranche splitting, FIBL, and the Chandelier trail against real historical
// price action with no live vps_bridge process involved. Only ever called
// when IsTesterMode() && InpTesterAutoTrade (see OnTick).
void TesterDriverOnTick()
{
   datetime barTime = iTime(_Symbol, PERIOD_CURRENT, 0);
   if(barTime == g_testerLastBarTime)
      return;
   g_testerLastBarTime = barTime;
   g_testerBarCount++;

   if(InpTesterOrderEveryNBars <= 0 || g_testerBarCount % InpTesterOrderEveryNBars != 0)
      return;

   MqlTick tick;
   if(!SymbolInfoTick(_Symbol, tick))
      return;

   string side;
   if(InpTesterSide == TESTER_SIDE_BUY)
      side = "BUY";
   else if(InpTesterSide == TESTER_SIDE_SELL)
      side = "SELL";
   else
      side = ((g_testerBarCount / InpTesterOrderEveryNBars) % 2 == 0) ? "BUY" : "SELL";

   double pip    = PipSize(_Symbol);
   double entry  = (side == "BUY") ? tick.ask : tick.bid;
   double sl     = (side == "BUY") ? entry - InpTesterSLPips * pip : entry + InpTesterSLPips * pip;
   double tp     = (side == "BUY") ? entry + InpTesterTPPips * pip : entry - InpTesterTPPips * pip;
   int    digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);

   // HandleExecuteOrder's `volume` is always a literal lot size (see its own
   // comment) -- InpTesterRiskPercent is resolved to lots HERE, at the point
   // of synthesis, exactly the same way the app resolves its own "Risk %"
   // mode to lots before ever building an EXECUTE_ORDER payload. This keeps
   // the tester harness's existing risk-based calibration while never asking
   // HandleExecuteOrder to guess which meaning a bare number carries.
   double lots = CalculateLotSize(_Symbol, InpTesterRiskPercent, MathAbs(entry - sl));

   string orderId = StringFormat("TESTER-%d", ++g_testerOrderSeq);
   string payload = StringFormat(
      "{\"orderId\":\"%s\",\"symbol\":\"%s\",\"side\":\"%s\",\"volume\":%s,\"stopLoss\":%s,\"takeProfit\":%s,\"comment\":\"tester\"}",
      orderId, JsonEscape(_Symbol), side,
      DoubleToString(lots, 2),
      DoubleToString(NormalizePrice(_Symbol, sl), digits),
      DoubleToString(NormalizePrice(_Symbol, tp), digits));

   LogDebug(StringFormat("BridgeEA[Tester]: synthesizing EXECUTE_ORDER %s %s at bar #%d (%s)", side, orderId, g_testerBarCount, TimeToString(barTime)));
   HandleExecuteOrder(payload);
}

//+------------------------------------------------------------------+
//| Bridge socket transport                                          |
//+------------------------------------------------------------------+
bool ConnectBridge()
{
   if(g_socket != INVALID_HANDLE)
   {
      SocketClose(g_socket);
      g_socket = INVALID_HANDLE;
   }
   g_rxBuffer = "";

   g_socket = SocketCreate();
   if(g_socket == INVALID_HANDLE)
   {
      LogError(StringFormat("BridgeEA: SocketCreate failed, err=%d", GetLastError()));
      return false;
   }
   if(!SocketConnect(g_socket, InpBridgeHost, (uint)InpBridgePort, InpSocketTimeoutMs))
   {
      LogError(StringFormat("BridgeEA: SocketConnect to %s:%d failed, err=%d (check vps_bridge is running and 127.0.0.1 is in Allow WebRequest for listed URL)",
                  InpBridgeHost, InpBridgePort, GetLastError()));
      SocketClose(g_socket);
      g_socket = INVALID_HANDLE;
      return false;
   }

   // Printed at every log level, like SendInit's line: these two are what
   // tells "never reached the bridge" from "reached it but never registered"
   // when a bridge-launched terminal fails to show up in the app.
   LogAlways(StringFormat("BridgeEA: connected to vps_bridge at %s:%d", InpBridgeHost, InpBridgePort));
   return true;
}

void TryReconnect()
{
   uint now = GetTickCount();
   if(now - g_lastConnectAttemptTick < (uint)g_reconnectDelayMs)
      return;
   g_lastConnectAttemptTick = now;

   if(ConnectBridge())
   {
      g_reconnectDelayMs = InpReconnectBaseMs;
      g_basketWasEmpty = false; // same reason as OnInit: force a fresh BASKET_STATUS frame post-reconnect
      SendInit();
      SendAccountInfo();
      SendMarketWatchSymbols(); // same fresh-connect handshake as OnInit
      SendEaConfig("", "");
      SendStrategyDeploysStatus(); // restored Strategy N/S deploys, so the app's Stop controls are right at once
      SendTradeZonesStatus(); // on EVERY connect, even with no zones: the bridge reads its arrival as "this EA supports Zones"
      g_mtfStructure.ForceBroadcastNext(); // bridge cleared its structure cache on our disconnect
   }
   else
   {
      g_reconnectDelayMs = (int)MathMin(g_reconnectDelayMs * 2, InpReconnectMaxMs);
   }
}

void PollSocket()
{
   // The trader can switch which account this terminal is logged into
   // without restarting the EA (Options > Experts > "Disable algorithmic
   // trading when the account has been changed" unchecked skips the usual
   // OnDeinit/OnInit reload). Left alone, this socket would keep relaying
   // the new account's real balance/equity under the OLD account_id it
   // registered with at connect time -- force a clean disconnect so the
   // reconnect below re-registers under the account that's actually live.
   if(g_socket != INVALID_HANDLE && SocketIsConnected(g_socket) &&
      (long)AccountInfoInteger(ACCOUNT_LOGIN) != g_connectedAccountLogin)
   {
      LogInfo(StringFormat("BridgeEA: terminal login changed (%d -> %d) - reconnecting to re-register with the bridge",
                  g_connectedAccountLogin, (long)AccountInfoInteger(ACCOUNT_LOGIN)));
      SocketClose(g_socket);
      g_socket = INVALID_HANDLE;
   }

   if(g_socket == INVALID_HANDLE || !SocketIsConnected(g_socket))
   {
      if(g_disconnectedSinceTick == 0)
         g_disconnectedSinceTick = GetTickCount(); // first tick this outage was noticed
      TryReconnect();
      g_socketConnected = (g_socket != INVALID_HANDLE && SocketIsConnected(g_socket));
      if(g_socketConnected)
         g_disconnectedSinceTick = 0; // TryReconnect succeeded within this same tick
      return;
   }
   g_socketConnected       = true;
   g_disconnectedSinceTick = 0;

   uint avail = SocketIsReadable(g_socket);
   if(avail == 0)
      return;

   uchar buf[];
   int got = SocketRead(g_socket, buf, avail, InpSocketTimeoutMs);
   if(got <= 0)
      return;

   g_rxBuffer += CharArrayToString(buf, 0, got, CP_UTF8);

   int nl;
   while((nl = StringFind(g_rxBuffer, "\n")) >= 0)
   {
      string line = StringSubstr(g_rxBuffer, 0, nl);
      g_rxBuffer = StringSubstr(g_rxBuffer, nl + 1);
      StringTrimLeft(line);
      StringTrimRight(line);
      if(StringLen(line) > 0)
         HandleIncomingMessage(line);
   }
}

// Fires when nothing at all has arrived from the bridge -- not even a
// heartbeat PING -- for a threshold that depends on the socket's own state.
// Two tiers, both measured from the same g_lastBridgeRxTick:
//   - socket CONNECTED but silent: InpWatchdogDisconnectSec (short fuse --
//     a silently dead/unreachable bridge process the socket itself hasn't
//     noticed yet, not a socket-level close TryReconnect would already
//     catch).
//   - socket DISCONNECTED and TryReconnect is actively retrying:
//     InpWatchdogReconnectGraceSec (long fuse -- covers a routine bridge
//     restart/redeploy, which TryReconnect's own backoff is already
//     handling correctly on its own; auto-cancelling pending orders during
//     an ordinary restart is the bug this tier exists to avoid).
// Latched via g_watchdogTripped so a sustained outage only cancels pendings
// once; HandleIncomingMessage clears the latch the moment the link recovers,
// re-arming it for the next outage.
void CheckBridgeWatchdog()
{
   if(!InpWatchdogEnabled || g_lastBridgeRxTick == 0 || g_watchdogTripped)
      return;

   uint now      = GetTickCount();

   // Self-stall guard. This runs once per OnTimer pass (every InpSocketPollMs),
   // and g_lastBridgeRxTick is stamped at the START of each inbound message.
   // If the EA itself was blocked for a long time (a heavy command handler, a
   // grid deploy, state persistence, an analyzer), the bridge's PINGs were
   // queued unread and the stamp is stale through no fault of the link --
   // which used to trip this watchdog and cancel a healthy grid ("no bridge
   // heartbeat ... while the socket reports connected" right after a deploy).
   // A gap this large between two checks means WE stalled: rebase the clock
   // and give the link a fresh InpWatchdogDisconnectSec to prove it is dead.
   // A genuinely dead bridge is still caught, one fuse later.
   uint sinceLastCheck = (g_lastWatchdogCheckTick == 0) ? 0 : now - g_lastWatchdogCheckTick;
   g_lastWatchdogCheckTick = now;
   if(sinceLastCheck > 3000)
   {
      g_lastBridgeRxTick = now;
      LogError(StringFormat("BridgeEA: Watchdog - EA was blocked for %u ms; bridge silence clock restarted (no orders cancelled)", sinceLastCheck));
      return;
   }

   uint silentMs = now - g_lastBridgeRxTick;

   bool reconnecting = (!g_socketConnected && g_disconnectedSinceTick != 0);
   uint thresholdMs   = reconnecting ? (uint)InpWatchdogReconnectGraceSec * 1000
                                      : (uint)InpWatchdogDisconnectSec * 1000;
   if(silentMs < thresholdMs)
      return;

   g_watchdogTripped = true;
   string tierMsg = reconnecting
      ? StringFormat("no bridge heartbeat for over %d sec while disconnected and reconnecting", InpWatchdogReconnectGraceSec)
      : StringFormat("no bridge heartbeat for over %d sec while the socket reports connected", InpWatchdogDisconnectSec);

   if(InpWatchdogAutoCancelPending)
   {
      int n = CancelAllPendingOrders();
      // LogError, not LogWarn: this deletes live orders, and at the errors-only
      // default a warning would leave the trader no trace of why they vanished.
      LogError(StringFormat("BridgeEA: Watchdog - %s, cancelling %d pending order(s)", tierMsg, n));
   }
   else
   {
      LogError(StringFormat("BridgeEA: Watchdog - %s (auto-cancel disabled)", tierMsg));
   }
}

// True while the socket to vps_bridge is open. Lets analyzers skip expensive
// work for a frame SendLine could not deliver anyway.
bool BridgeLinkUp()
{
   return (g_socket != INVALID_HANDLE && SocketIsConnected(g_socket));
}

//+------------------------------------------------------------------+
//| Chart Object Housekeeping -- see "=== Chart Object Housekeeping  |
//| ===" input group doc comment for why this exists (the 2026-11-02 |
//| 255125494/XAUUSDm incident: MT5's own trade-history arrows/lines |
//| piled up past 224,000 objects with nothing ever clearing them,   |
//| slowing terminal start/reconnect enough to trip heartbeat misses |
//| and eventually crash the whole terminal process).                |
//|                                                                    |
//| Disables CHART_SHOW_TRADE_HISTORY so MT5 stops drawing any MORE   |
//| of these, then sweeps away whatever already piled up. The real   |
//| object types are OBJ_ARROW_BUY and OBJ_ARROW_SELL for the         |
//| entry/exit markers and OBJ_TREND for the dotted open-to-close     |
//| line -- NOT plain OBJ_ARROW, a different (manually-drawn) type.   |
//| ControlPanel.mqh only ever draws OBJ_BUTTON/OBJ_LABEL and is      |
//| untouched either way.                                             |
//|                                                                    |
//| CRITICAL: walks EVERY open chart window via ChartFirst/ChartNext, |
//| not just chart 0 (this EA's own attached chart). The 2026-11-02   |
//| incident's actual 224k objects turned out to be split across      |
//| THREE OTHER open chart windows (93MB+ .chr profile files each) --|
//| chart 0 alone was clean, so a chart-0-only sweep silently did     |
//| nothing while "loading of 224581 objects" kept appearing in the   |
//| terminal log on every restart. Terminal-wide object bloat needs a |
//| terminal-wide sweep.                                              |
//+------------------------------------------------------------------+
void ChartObjectCleanupUpdate()
{
   if(!InpChartObjectCleanupEnabled || IsTesterMode())
      return;

   uint now = GetTickCount();
   if(now - g_lastChartObjectCleanupTick < (uint)InpChartObjectCleanupIntervalSec * 1000)
      return;
   g_lastChartObjectCleanupTick = now;

   int totalRemoved = 0;
   int chartsSwept = 0;
   long chartId = ChartFirst();
   while(chartId >= 0)
   {
      // One-time-per-chart, cheap: stop MT5 from drawing any more of these.
      // Idempotent (ChartSetInteger on an already-false property is a
      // no-op), so no per-chart flag needed to only-do-it-once.
      ChartSetInteger(chartId, CHART_SHOW_TRADE_HISTORY, false);

      int total = ObjectsTotal(chartId, -1, -1);
      if(total >= InpChartObjectCleanupThreshold)
      {
         int removed = 0;
         // Walk backwards: ObjectDelete shifts every later index down, which
         // would skip an object if walking forward across a delete.
         for(int i = ObjectsTotal(chartId, -1, -1) - 1; i >= 0; i--)
         {
            string name = ObjectName(chartId, i, -1, -1);
            if(name == "")
               continue;
            long type = ObjectGetInteger(chartId, name, OBJPROP_TYPE);
            if(type == OBJ_ARROW_BUY || type == OBJ_ARROW_SELL || type == OBJ_TREND)
            {
               if(ObjectDelete(chartId, name))
                  removed++;
            }
         }
         if(removed > 0)
         {
            ChartRedraw(chartId);
            LogAlways(StringFormat("BridgeEA: Chart Object Housekeeping - chart %I64d: cleared %d trade-history object(s), %d -> %d (threshold %d)",
                        chartId, removed, total, ObjectsTotal(chartId, -1, -1), InpChartObjectCleanupThreshold));
         }
         totalRemoved += removed;
      }
      chartsSwept++;
      chartId = ChartNext(chartId);
   }
   // Visible even on a no-op pass -- confirms the sweep itself is running
   // (distinct from "ran but found nothing to clear").
   if(totalRemoved == 0)
      LogAlways(StringFormat("BridgeEA: Chart Object Housekeeping - swept %d chart(s), nothing over threshold %d",
                  chartsSwept, InpChartObjectCleanupThreshold));
}

bool SendLine(const string json)
{
   if(g_socket == INVALID_HANDLE || !SocketIsConnected(g_socket))
      return false;

   string line = json + "\n";
   uchar buf[];
   int n = StringToCharArray(line, buf, 0, WHOLE_ARRAY, CP_UTF8);
   if(n <= 0)
      return false;
   if(buf[n - 1] == 0)
      n--; // drop the implicit null terminator StringToCharArray appends

   int sent = SocketSend(g_socket, buf, n);
   return sent == n;
}

//+------------------------------------------------------------------+
//| Inbound message dispatch                                         |
//+------------------------------------------------------------------+
void HandleIncomingMessage(const string &line)
{
   // Any successfully parsed inbound message -- including the bridge's own
   // heartbeat PING -- proves the bridge link is alive. See
   // CheckBridgeWatchdog for what happens when this goes stale.
   g_lastBridgeRxTick = GetTickCount();
   g_watchdogTripped = false;

   string type;
   if(!JsonExtractString(line, "type", type))
   {
      LogInfo("BridgeEA: discarding message with no type: " + line);
      return;
   }

   if(type == "PING")
   {
      SendPong();
   }
   else if(type == "EXECUTE_ORDER")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: EXECUTE_ORDER missing payload object: " + line);
         return;
      }
      // Phase 7 end-to-end execution trace (Touch Event -> VPS -> EA -> Broker
      // Fill): t_mobile_sent is the app's own signed-envelope timestamp
      // (HMAC-verified by the bridge, so it's already trustworthy by the
      // time it reaches here); t_vps_received is stamped by the bridge right
      // after that verification (relay.ts); t_ea_received is stamped here,
      // the moment this line was handed off by PollSocket. All three are
      // epoch-ms wall clock (see EpochMillis) -- absent (-1) only if the
      // bridge is old enough not to send them yet.
      double tMobileSentD = -1, tVpsReceivedD = -1;
      JsonExtractNumber(line, "timestamp", tMobileSentD);
      JsonExtractNumber(line, "tVpsReceivedMs", tVpsReceivedD);
      long tEaReceivedMs = EpochMillis();
      HandleExecuteOrder(payload, (long)tMobileSentD, (long)tVpsReceivedD, tEaReceivedMs);
   }
   else if(type == "CLOSE_POSITION")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: CLOSE_POSITION missing payload object: " + line);
         return;
      }
      HandleClosePosition(payload);
   }
   else if(type == "SET_GLOBAL_BREAKEVEN")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: SET_GLOBAL_BREAKEVEN missing payload object: " + line);
         return;
      }
      HandleSetGlobalBreakeven(payload);
   }
   else if(type == "SET_GLOBAL_BREAKEVEN_TRAIL")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: SET_GLOBAL_BREAKEVEN_TRAIL missing payload object: " + line);
         return;
      }
      HandleSetGlobalBreakevenTrail(payload);
   }
   else if(type == "DEPLOY_STRATEGY_X")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: DEPLOY_STRATEGY_X missing payload object: " + line);
         return;
      }
      HandleDeployStrategyX(payload);
   }
   else if(type == "DEPLOY_MAX_LOT_LADDER")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: DEPLOY_MAX_LOT_LADDER missing payload object: " + line);
         return;
      }
      HandleDeployMaxLotLadder(payload);
   }
   else if(type == "DEPLOY_STRATEGY_Z_VWAP")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: DEPLOY_STRATEGY_Z_VWAP missing payload object: " + line);
         return;
      }
      HandleDeployStrategyZVwap(payload);
   }
   else if(type == "DEPLOY_STRATEGY_N_NIGHT_SCALP")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: DEPLOY_STRATEGY_N_NIGHT_SCALP missing payload object: " + line);
         return;
      }
      HandleDeployStrategyNNightScalp(payload);
   }
   else if(type == "DEPLOY_STRATEGY_S_SWING")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: DEPLOY_STRATEGY_S_SWING missing payload object: " + line);
         return;
      }
      HandleDeployStrategySSwing(payload);
   }
   else if(type == "DEPLOY_TRADE_ZONE")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: DEPLOY_TRADE_ZONE missing payload object: " + line);
         return;
      }
      HandleDeployTradeZone(payload);
   }
   else if(type == "PAUSE_TRADE_ZONE")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: PAUSE_TRADE_ZONE missing payload object: " + line);
         return;
      }
      HandlePauseTradeZone(payload);
   }
   else if(type == "RESUME_TRADE_ZONE")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: RESUME_TRADE_ZONE missing payload object: " + line);
         return;
      }
      HandleResumeTradeZone(payload);
   }
   else if(type == "REMOVE_TRADE_ZONE")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: REMOVE_TRADE_ZONE missing payload object: " + line);
         return;
      }
      HandleRemoveTradeZone(payload);
   }
   else if(type == "STOP_STRATEGY_DEPLOY")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: STOP_STRATEGY_DEPLOY missing payload object: " + line);
         return;
      }
      HandleStopStrategyDeploy(payload);
   }
   else if(type == "CANCEL_PENDINGS")
   {
      HandleCancelPendings("{}");
   }
   else if(type == "CANCEL_PENDING_ORDER" || type == "MODIFY_PENDING_ORDER")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: " + type + " missing payload object: " + line);
         return;
      }
      if(type == "CANCEL_PENDING_ORDER")
         HandleCancelPendingOrder(payload);
      else
         HandleModifyPendingOrder(payload);
   }
   else if(type == "CLOSE_ALL")
   {
      HandleCloseAll("{}");
   }
   else if(type == "NUKE_ALL")
   {
      HandleNukeAll("{}");
   }
   else if(type == "REVERSE_ALL")
   {
      HandleReverseAll("{}");
   }
   else if(type == "PANIC_BREAKEVEN")
   {
      HandlePanicBreakeven("{}");
   }
   else if(type == "SET_BASKET_TARGET")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: SET_BASKET_TARGET missing payload object: " + line);
         return;
      }
      HandleSetBasketTarget(payload);
   }
   else if(type == "SET_BASKET_EQUITY_TRAIL")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: SET_BASKET_EQUITY_TRAIL missing payload object: " + line);
         return;
      }
      HandleSetBasketEquityTrail(payload);
   }
   else if(type == "SET_SYMBOL_BREAKEVEN_CLOSE")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: SET_SYMBOL_BREAKEVEN_CLOSE missing payload object: " + line);
         return;
      }
      HandleSetSymbolBreakevenClose(payload);
   }
   else if(type == "SET_SYMBOL_BREAKEVEN_LOCK")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: SET_SYMBOL_BREAKEVEN_LOCK missing payload object: " + line);
         return;
      }
      HandleSetSymbolBreakevenLock(payload);
   }
   else if(type == "SCALE_OUT")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: SCALE_OUT missing payload object: " + line);
         return;
      }
      HandleScaleOut(payload);
   }
   else if(type == "REDUCE_POSITION")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: REDUCE_POSITION missing payload object: " + line);
         return;
      }
      HandleReducePosition(payload);
   }
   else if(type == "CLOSE_POSITIONS")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: CLOSE_POSITIONS missing payload object: " + line);
         return;
      }
      HandleClosePositions(payload);
   }
   else if(type == "RESCUE_HEDGE")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: RESCUE_HEDGE missing payload object: " + line);
         return;
      }
      HandleRescueHedge(payload);
   }
   else if(type == "START_PROFIT_CYCLE" || type == "STOP_PROFIT_CYCLE")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: " + type + " missing payload object: " + line);
         return;
      }
      HandleProfitCycleMessage(type, payload);
   }
   else if(type == "SET_EA_CONFIG")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: SET_EA_CONFIG missing payload object: " + line);
         return;
      }
      HandleSetEaConfig(payload);
   }
   else if(type == "SET_TIME_EXIT_RULE")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: SET_TIME_EXIT_RULE missing payload object: " + line);
         return;
      }
      HandleSetTimeExitRule(payload);
   }
   else if(type == "MODIFY_SL_TP")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: MODIFY_SL_TP missing payload object: " + line);
         return;
      }
      HandleModifySlTp(payload);
   }
   else if(type == "SET_TP_LADDER")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: SET_TP_LADDER missing payload object: " + line);
         return;
      }
      HandleSetTpLadder(payload);
   }
   else if(type == "SET_RUNNER_ISOLATION")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: SET_RUNNER_ISOLATION missing payload object: " + line);
         return;
      }
      HandleSetRunnerIsolation(payload);
   }
   else if(type == "SET_GRID_RUN_MODE")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: SET_GRID_RUN_MODE missing payload object: " + line);
         return;
      }
      HandleSetGridRunMode(payload);
   }
   else if(type == "MODIFY_GRID")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: MODIFY_GRID missing payload object: " + line);
         return;
      }
      HandleModifyGrid(payload);
   }
   else if(type == "RESET_ZONE")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: RESET_ZONE missing payload object: " + line);
         return;
      }
      HandleResetZone(payload);
   }
   else if(type == "ACTIVATE_DORMANT_GRID")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: ACTIVATE_DORMANT_GRID missing payload object: " + line);
         return;
      }
      HandleActivateDormantGrid(payload);
   }
   else if(type == "RESET_SAFETY_LOCKOUT")
   {
      HandleResetSafetyLockout();
   }
   else if(type == "ENABLE_AUTO_STRATEGY")
   {
      HandleSetAutoStrategy(true);
   }
   else if(type == "DISABLE_AUTO_STRATEGY")
   {
      HandleSetAutoStrategy(false);
   }
   else if(type == "GET_MARKET_WATCH_SYMBOLS")
   {
      // Dynamic Symbol Synchronization: the bridge asks for a fresh export
      // whenever it registers this terminal (relay.ts's onTerminalConnected)
      // or its cache is empty when the app asks for the picker list. No
      // payload -- the type alone is the request, same as CANCEL_PENDINGS.
      SendMarketWatchSymbols();
   }
   else if(type == "SUBSCRIBE_SYMBOLS")
   {
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: SUBSCRIBE_SYMBOLS missing payload object: " + line);
         return;
      }
      HandleSubscribeSymbols(payload);
   }
   else if(type == "REQUEST_STRUCTURE_ANALYSIS")
   {
      // Multi-Timeframe Structure & POI Engine, on-demand half: the app asks
      // for the same structural read on a different timeframe preset ("show
      // me this as if it were 1m"). The bridge cannot answer it from cache --
      // those bars were never fetched -- which is why this is the one
      // analysis type relay.ts forwards here.
      //
      // Read-only: it answers with a single MTF_STRUCTURE broadcast and
      // nothing else. No order is placed, sized, or modified, which is why
      // this sits with the read handlers rather than the order commands.
      string payload;
      if(!JsonExtractObject(line, "payload", payload))
      {
         LogError("BridgeEA: REQUEST_STRUCTURE_ANALYSIS missing payload object: " + line);
         return;
      }
      HandleRequestStructureAnalysis(payload);
   }
   else
   {
      // The bridge forwards only the types the EA consumes, so a type that
      // reaches here and matches no branch is wiring drift (a bridge newer
      // than this EA, or a branch that was never added). Say so in the log
      // instead of dropping it silently.
      LogWarn("BridgeEA: ignoring unrecognised message type '" + type + "'");
   }
}

//+------------------------------------------------------------------+
//| Manual force-close (dual runner closure, path B)                  |
//+------------------------------------------------------------------+
void HandleClosePosition(const string &payloadJson)
{
   double ticketField;
   if(!JsonExtractNumber(payloadJson, "ticket", ticketField) || ticketField <= 0)
   {
      LogError("BridgeEA: CLOSE_POSITION missing/invalid ticket: " + payloadJson);
      return;
   }
   ulong ticket = (ulong)ticketField;

   if(!PositionSelectByTicket(ticket))
   {
      LogWarn(StringFormat("BridgeEA: CLOSE_POSITION #%d - position not found (already closed?)", ticket));
      return;
   }
   long magic = (long)PositionGetInteger(POSITION_MAGIC);
   if(!IsCommandableMagic(magic))
   {
      LogError(StringFormat("BridgeEA: CLOSE_POSITION #%d refused - outside the %s basket command scope (magic %d)",
                  ticket, BasketScopeName(), magic));
      return;
   }

   ClosePositionAsync(ticket);
}

bool ClosePositionAsync(ulong ticket)
{
   if(!PositionSelectByTicket(ticket))
      return false;

   string symbol = PositionGetString(POSITION_SYMBOL);
   long   type    = PositionGetInteger(POSITION_TYPE);
   double volume  = PositionGetDouble(POSITION_VOLUME);

   MqlTradeRequest req;
   MqlTradeResult  res;
   ZeroMemory(req);
   ZeroMemory(res);

   req.action       = TRADE_ACTION_DEAL;
   req.position     = ticket;
   req.symbol       = symbol;
   req.volume       = volume;
   req.type         = (type == POSITION_TYPE_BUY) ? ORDER_TYPE_SELL : ORDER_TYPE_BUY;
   req.price        = (type == POSITION_TYPE_BUY) ? SymbolInfoDouble(symbol, SYMBOL_BID) : SymbolInfoDouble(symbol, SYMBOL_ASK);
   req.deviation    = PipsToPoints(symbol, InpSlippagePips);
   req.type_filling = GetFillingMode(symbol);

   RecordPendingCloseSubmit(ticket, GetTickCount());

   if(!OrderSendAsync(req, res))
   {
      LogError(StringFormat("BridgeEA: manual close submit failed for #%d, err=%d", ticket, GetLastError()));
      return false;
   }
   return true;
}

//+------------------------------------------------------------------+
//| Global Basket Breakeven toggle                                    |
//+------------------------------------------------------------------+
void HandleSetGlobalBreakeven(const string &payloadJson)
{
   bool enabled;
   if(!JsonExtractBool(payloadJson, "enabled", enabled))
   {
      LogError("BridgeEA: SET_GLOBAL_BREAKEVEN missing enabled flag: " + payloadJson);
      return;
   }

   g_globalBE.SetEnabled(enabled);
   LogInfo(StringFormat("BridgeEA: Global Basket Breakeven %s", enabled ? "ENABLED" : "disabled"));
}

// Arms/disarms the fee-inclusive trailing stop layered on top of Global
// Basket Breakeven -- see GlobalBreakevenManager's header and
// TrailBreakevenLockedLegsToCurrentPrice. `enabled` here is a SEPARATE switch
// from SET_GLOBAL_BREAKEVEN's own `enabled`; `stepPips` and `coverage` are
// optional and, when omitted, leave the EA's current value unchanged. The
// distance is not on this command at all (only SET_EA_CONFIG's
// `globalBreakevenTrail` group sets it), so it is always kept.
//
// This is the Dashboard's quick toggle, and it writes the same state that
// group does -- so it persists and answers with an EA_CONFIG exactly like the
// group. Without that, the snapshot on disk would still hold whatever Settings
// last saved and a restart would quietly undo this toggle: re-arming a trail
// the trader had just switched off.
void HandleSetGlobalBreakevenTrail(const string &payloadJson)
{
   bool enabled;
   if(!JsonExtractBool(payloadJson, "enabled", enabled))
   {
      LogError("BridgeEA: SET_GLOBAL_BREAKEVEN_TRAIL missing enabled flag: " + payloadJson);
      return;
   }

   string notes = "";
   double stepPips = g_globalBE.TrailStepPips();
   double v = 0;
   if(JsonExtractNumber(payloadJson, "stepPips", v))
   {
      stepPips = GlobalBETrailClampStep(v);
      if(stepPips != v)
         notes += StringFormat("globalBreakevenTrail.stepPips %.2f clamped to %.2f; ", v, stepPips);
   }

   // Optional, same "omitted = unchanged" rule as stepPips. An unrecognised
   // value is logged and ignored rather than guessed at -- the rest of the
   // command (enabled/stepPips) still applies.
   ENUM_BE_TRAIL_COVERAGE coverage = g_globalBE.TrailCoverage();
   string coverageName = "";
   if(JsonExtractString(payloadJson, "coverage", coverageName) && !BETrailCoverageFromName(coverageName, coverage))
   {
      LogError("BridgeEA: SET_GLOBAL_BREAKEVEN_TRAIL unknown coverage ignored: " + payloadJson);
      notes += StringFormat("globalBreakevenTrail.coverage '%s' unknown - kept %s; ", coverageName, BETrailCoverageName(coverage));
   }

   GlobalBETrailApply(enabled, stepPips, g_globalBE.TrailDistancePips(), coverage);

   LogInfo(StringFormat("BridgeEA: Global Basket Breakeven Trail %s (stepPips %.2f, distancePips %.2f, coverage %s)",
               enabled ? "ENABLED" : "disabled", g_globalBE.TrailStepPips(), g_globalBE.TrailDistancePips(),
               BETrailCoverageName(g_globalBE.TrailCoverage())));

   if(!IsTesterMode())
      PersistEaConfigState();
   SendEaConfig("", notes);
}

// Wire name for ENUM_BE_TRAIL_COVERAGE -- the exact strings the `coverage`
// enums of SET_GLOBAL_BREAKEVEN_TRAIL and SET_EA_CONFIG's
// `globalBreakevenTrail` group, EA_CONFIG, the persisted snapshot and
// BASKET_STATUS's `breakevenTrailCoverage` all use.
string BETrailCoverageName(ENUM_BE_TRAIL_COVERAGE coverage)
{
   return (coverage == BE_TRAIL_HALF) ? "HALF" : "ALL";
}

// The inverse, for the same two strings. Returns false -- leaving `out`
// untouched -- for anything else, so the caller keeps its current coverage
// rather than guessing: an unknown value is a newer app or a hand-edited
// snapshot, never something to round to the nearest rule.
bool BETrailCoverageFromName(const string name, ENUM_BE_TRAIL_COVERAGE &out)
{
   if(name == "ALL")
   {
      out = BE_TRAIL_ALL;
      return true;
   }
   if(name == "HALF")
   {
      out = BE_TRAIL_HALF;
      return true;
   }
   return false;
}

// SET_EA_CONFIG's `globalBreakevenTrail` group, called from HandleSetEaConfig
// (RescueHedge.mqh) -- which persists and answers with EA_CONFIG afterwards,
// like every group. Kept here rather than inline there so every
// ENUM_BE_TRAIL_COVERAGE local stays in the file that declares the type.
//
// Starts from the live values, so an omitted field stays exactly as it was.
// Numbers are clamped with a note naming anything not honoured verbatim; an
// unknown coverage is refused with a note and the rest of the group still
// applies (the schema already rejects it -- this is the EA's own check).
void GlobalBETrailApplyConfigGroup(const string &groupJson, string &notes)
{
   bool                   enabled  = g_globalBE.IsTrailEnabled();
   double                 step     = g_globalBE.TrailStepPips();
   double                 distance = g_globalBE.TrailDistancePips();
   ENUM_BE_TRAIL_COVERAGE coverage = g_globalBE.TrailCoverage();
   bool   b = false;
   double v = 0;
   string c = "";
   if(JsonExtractBool(groupJson, "enabled", b))
      enabled = b;
   if(JsonExtractNumber(groupJson, "stepPips", v))
   {
      step = GlobalBETrailClampStep(v);
      if(step != v)
         notes += StringFormat("globalBreakevenTrail.stepPips %.2f clamped to %.2f; ", v, step);
   }
   if(JsonExtractNumber(groupJson, "distancePips", v))
   {
      distance = GlobalBETrailClampDistance(v);
      if(distance != v)
         notes += StringFormat("globalBreakevenTrail.distancePips %.2f clamped to %.2f; ", v, distance);
   }
   if(JsonExtractString(groupJson, "coverage", c) && !BETrailCoverageFromName(c, coverage))
      notes += StringFormat("globalBreakevenTrail.coverage '%s' unknown - kept %s; ", c, BETrailCoverageName(coverage));

   GlobalBETrailApply(enabled, step, distance, coverage);
   LogInfo(StringFormat("BridgeEA: SET_EA_CONFIG applied - globalBreakevenTrail enabled %s, stepPips %.2f, distancePips %.2f, coverage %s (Global Basket Breakeven %s)",
               g_globalBE.IsTrailEnabled() ? "true" : "false", g_globalBE.TrailStepPips(), g_globalBE.TrailDistancePips(),
               BETrailCoverageName(g_globalBE.TrailCoverage()), g_globalBE.IsEnabled() ? "on" : "off"));
}

// RestoreEaConfigState's half (RescueHedge.mqh): a saved `globalBreakevenTrail`
// group into the g_globalBETrail* globals, BEFORE g_globalBE.Init reads them,
// so a restored trail is live from the first sweep. Same clamps as a live
// write -- a file on disk is exactly as untrusted as a frame off the wire. An
// unknown coverage (a hand-edited file) keeps the Inputs value rather than
// guessing.
void GlobalBETrailRestoreGroup(const string &groupJson)
{
   bool b = false;
   if(JsonExtractBool(groupJson, "enabled", b))
      g_globalBETrailEnabled = b;
   double v = 0;
   if(JsonExtractNumber(groupJson, "stepPips", v))
      g_globalBETrailStepPips = GlobalBETrailClampStep(v);
   if(JsonExtractNumber(groupJson, "distancePips", v))
      g_globalBETrailDistancePips = GlobalBETrailClampDistance(v);
   string c = "";
   ENUM_BE_TRAIL_COVERAGE parsed = g_globalBETrailCoverage;
   if(JsonExtractString(groupJson, "coverage", c) && BETrailCoverageFromName(c, parsed))
      g_globalBETrailCoverage = parsed;
}

//+------------------------------------------------------------------+
//| Multi-Timeframe Structure & POI Engine: on-demand re-run           |
//+------------------------------------------------------------------+
// Read-only handler. Parses the requested symbol, preset and correlation
// id, then asks the analyzer for one extra reading. Nothing here trades.
//
// The preset is matched against a strict allow-list and an unrecognized
// value is REJECTED rather than defaulted to SWING: silently answering about
// a timeframe the trader did not ask for would be worse than not answering,
// because the reply looks identical either way. requestStructureAnalysis.schema.ts
// requires "symbol" the same way -- a missing one is rejected here too,
// rather than silently falling back to the chart's own symbol, so a
// malformed client finds out from an Experts-tab log instead of a reading
// for the wrong pair.
void HandleRequestStructureAnalysis(const string &payloadJson)
{
   string symbol;
   if(!JsonExtractString(payloadJson, "symbol", symbol) || StringLen(symbol) == 0)
   {
      LogError("BridgeEA: REQUEST_STRUCTURE_ANALYSIS missing symbol: " + payloadJson);
      return;
   }

   string presetStr;
   if(!JsonExtractString(payloadJson, "preset", presetStr))
   {
      LogError("BridgeEA: REQUEST_STRUCTURE_ANALYSIS missing preset: " + payloadJson);
      return;
   }

   ENUM_MTF_PRESET preset;
   if(!MtfPresetFromString(presetStr, preset))
   {
      LogError(StringFormat("BridgeEA: REQUEST_STRUCTURE_ANALYSIS rejected unknown preset '%s'", presetStr));
      return;
   }

   // Optional: the app uses it to tell its own re-run's answer apart from
   // the EA's periodic broadcast. Absent is fine -- it just means nobody is
   // waiting on a specific reply.
   string requestId = "";
   JsonExtractString(payloadJson, "requestId", requestId);

   g_mtfStructure.RunOnDemand(symbol, preset, requestId);
}

//+------------------------------------------------------------------+
//| Dashboard Auto-Strategy toggle                                    |
//+------------------------------------------------------------------+
void HandleSetAutoStrategy(bool enabled)
{
   g_AutoStrategyActive = enabled;
   if(!enabled)
   {
      // Emergency Cancel: instantly clear any in-flight Staggered/TWAP
      // execution queue so no further slices fire once Auto-Strategy is
      // switched off, rather than waiting for it to drain on its own.
      ClearStaggeredQueues();
   }
   LogInfo(StringFormat("BridgeEA: Auto-Strategy %s", enabled ? "ENABLED" : "DISABLED"));
   SendAutoStrategyStatus();
}

// Telemetry confirmation back to the Dashboard -- see the file header's
// wire-protocol comment. Best-effort, same as every other outbound message
// here (SendLine no-ops safely if the bridge link happens to be down).
void SendAutoStrategyStatus()
{
   string payload = StringFormat("{\"active\":%s,\"timestamp\":%I64d}", g_AutoStrategyActive ? "true" : "false", EpochMillis());
   SendLine(BuildEnvelope("AUTO_STRATEGY_STATUS", payload));
}

void HandleExecuteOrder(const string &payloadJson, long tMobileSentMs = -1, long tVpsReceivedMs = -1, long tEaReceivedMs = -1)
{
   string orderId, symbolName, side, comment;
   double volumeField, stopLoss, takeProfit;

   bool hasOrderId = JsonExtractString(payloadJson, "orderId", orderId);
   bool hasSymbol  = JsonExtractString(payloadJson, "symbol", symbolName);
   bool hasSide    = JsonExtractString(payloadJson, "side", side);
   bool hasVolume  = JsonExtractNumber(payloadJson, "volume", volumeField);
   bool hasSL      = JsonExtractNumber(payloadJson, "stopLoss", stopLoss);
   bool hasTP      = JsonExtractNumber(payloadJson, "takeProfit", takeProfit);
   if(!JsonExtractString(payloadJson, "comment", comment))
      comment = "";

   if(!hasOrderId)
   {
      LogError("BridgeEA: EXECUTE_ORDER missing orderId, cannot report status, discarding: " + payloadJson);
      return;
   }
   // Account Capital Protection (Phase RISK): the equity kill-switch has
   // latched -- every position/pending order is already flat, and stays
   // that way until the latch is deliberately cleared (an EA restart, or a
   // RESET_SAFETY_LOCKOUT from the app). Reject any new entry outright,
   // same rejection path every other validation failure here uses.
   if(g_emergencyHalt)
   {
      LogError("BridgeEA: rejecting " + orderId + " - EMERGENCY_HALT active (equity kill-switch tripped)");
      SendTradeUpdate(orderId, 0, "REJECTED", 0, 0);
      return;
   }
   if(!hasSymbol || !hasSide || !hasVolume)
   {
      LogError("BridgeEA: rejecting " + orderId + " - missing required field(s)");
      SendTradeUpdate(orderId, 0, "REJECTED", 0, 0);
      return;
   }
   if(side != "BUY" && side != "SELL")
   {
      LogError("BridgeEA: rejecting " + orderId + " - invalid side '" + side + "'");
      SendTradeUpdate(orderId, 0, "REJECTED", 0, 0);
      return;
   }
   // Hard safety rule (CLAUDE.md): the EA must reject any order without a Stop Loss,
   // independent of the bridge already enforcing this at the schema level.
   if(!hasSL || stopLoss <= 0.0)
   {
      LogError("BridgeEA: rejecting " + orderId + " - missing/invalid Stop Loss");
      SendTradeUpdate(orderId, 0, "REJECTED", 0, 0);
      return;
   }

   // Copy trade across brokers (EA 3.30+): the app priced stopLoss/takeProfit
   // off the SOURCE account's feed, sent that feed's price as `price`, and
   // set reanchorStops because this terminal is on a different broker whose
   // quote for the same instrument can sit a few points -- or, for index
   // cash vs futures and some GOLD feeds, a lot -- away. Shifting both stops
   // by (our entry - their reference) keeps the trader's stop DISTANCE, and
   // therefore the risk the lot size was computed for, instead of keeping an
   // absolute price that could land inside the stops level or on the wrong
   // side of entry here. Fails closed: no reference or no local quote means
   // the order is refused, never sent with an un-shifted stop.
   bool reanchorStops = false;
   JsonExtractBool(payloadJson, "reanchorStops", reanchorStops);
   if(reanchorStops)
   {
      double refPrice = 0;
      MqlTick localTick;
      if(!JsonExtractNumber(payloadJson, "price", refPrice) || refPrice <= 0)
      {
         LogError("BridgeEA: rejecting " + orderId + " - reanchorStops needs the source price");
         SendTradeUpdate(orderId, 0, "REJECTED", 0, 0);
         return;
      }
      if(!SymbolSelect(symbolName, true) || !SymbolInfoTick(symbolName, localTick))
      {
         LogError("BridgeEA: rejecting " + orderId + " - reanchorStops has no local quote for " + symbolName);
         SendTradeUpdate(orderId, 0, "REJECTED", 0, 0);
         return;
      }
      double localEntry = (side == "BUY") ? localTick.ask : localTick.bid;
      double shift = localEntry - refPrice;
      stopLoss = NormalizePrice(symbolName, stopLoss + shift);
      if(hasTP)
         takeProfit = NormalizePrice(symbolName, takeProfit + shift);
      bool slOnRightSide = (side == "BUY") ? (stopLoss > 0 && stopLoss < localEntry) : (stopLoss > localEntry);
      if(!slOnRightSide)
      {
         LogError(StringFormat("BridgeEA: rejecting %s - re-anchored stop %s is not on the %s side of entry %s",
                               orderId, DoubleToString(stopLoss, (int)SymbolInfoInteger(symbolName, SYMBOL_DIGITS)),
                               side == "BUY" ? "lower" : "upper",
                               DoubleToString(localEntry, (int)SymbolInfoInteger(symbolName, SYMBOL_DIGITS))));
         SendTradeUpdate(orderId, 0, "REJECTED", 0, 0);
         return;
      }
      LogInfo(StringFormat("BridgeEA: %s stops re-anchored by %s to this broker's quote (source %s, here %s)",
                           orderId, DoubleToString(shift, (int)SymbolInfoInteger(symbolName, SYMBOL_DIGITS)),
                           DoubleToString(refPrice, (int)SymbolInfoInteger(symbolName, SYMBOL_DIGITS)),
                           DoubleToString(localEntry, (int)SymbolInfoInteger(symbolName, SYMBOL_DIGITS))));
   }

   OpenTrancheGroup(orderId, symbolName, side, volumeField, stopLoss, hasTP, takeProfit, comment,
                     tMobileSentMs, tVpsReceivedMs, tEaReceivedMs);
}

//+------------------------------------------------------------------+
//| Multi-tranche async execution                                    |
//+------------------------------------------------------------------+
void OpenTrancheGroup(string orderId, string symbolName, string side, double riskInput, double stopLoss,
                       bool hasTP, double takeProfit, string comment,
                       long tMobileSentMs = -1, long tVpsReceivedMs = -1, long tEaReceivedMs = -1)
{
   if(!MQLInfoInteger(MQL_TRADE_ALLOWED))
   {
      LogError("BridgeEA: rejecting " + orderId + " - AutoTrading disabled");
      SendTradeUpdate(orderId, 0, "REJECTED", 0, 0);
      return;
   }
   if(!SymbolSelect(symbolName, true))
   {
      LogError("BridgeEA: rejecting " + orderId + " - unknown symbol " + symbolName);
      SendTradeUpdate(orderId, 0, "REJECTED", 0, 0);
      return;
   }

   ENUM_ORDER_TYPE orderType = (side == "BUY") ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;

   MqlTick tick;
   if(!SymbolInfoTick(symbolName, tick))
   {
      LogError("BridgeEA: rejecting " + orderId + " - no tick data for " + symbolName);
      SendTradeUpdate(orderId, 0, "REJECTED", 0, 0);
      return;
   }
   double entryPrice = (orderType == ORDER_TYPE_BUY) ? tick.ask : tick.bid;
   double slDistance = MathAbs(entryPrice - stopLoss);
   if(slDistance <= 0)
   {
      LogError("BridgeEA: rejecting " + orderId + " - stopLoss does not make sense vs current price");
      SendTradeUpdate(orderId, 0, "REJECTED", 0, 0);
      return;
   }

   // volume is ALWAYS a literal lot size -- see this file's header comment.
   // No risk-percent interpretation exists here any more: every real caller
   // (the app) already resolves risk% to lots itself before this ever
   // reaches the wire, and the one caller that legitimately wants
   // risk-percent sizing (the tester synthesizer, TesterDriverOnTick) now
   // does that same resolution at its own point of origin instead of asking
   // this function to guess which meaning "volume" carries.
   // 0 = unlimited (docs/DRAWDOWN_AND_LOTCAP_PLAN.md), same convention
   // InpMaxAccountDrawdownPercent now uses -- skip the cap entirely rather
   // than MathMin-ing against a literal 0, which would floor every order.
   double totalLots = ApplyLotCap(riskInput);

   // Each tranche's share may still exceed the broker's own per-order
   // maximum -- SplitVolumeForBroker fans it into further same-magic orders
   // instead of NormalizeVolume's silent truncation (which used to drop the
   // excess on the floor with no report). See that function's header for
   // why this is a dedicated helper rather than a change to NormalizeVolume
   // itself, which ~15 other call sites across every strategy module share.
   double volA[], volB[], volC[];
   int nA = SplitVolumeForBroker(symbolName, totalLots * g_pctA / 100.0, volA);
   int nB = SplitVolumeForBroker(symbolName, totalLots * g_pctB / 100.0, volB);
   int nC = SplitVolumeForBroker(symbolName, totalLots * g_pctC / 100.0, volC);

   if(nA == 0 && nB == 0 && nC == 0)
   {
      LogError("BridgeEA: rejecting " + orderId + " - computed lot size below broker minimum for " + symbolName);
      SendTradeUpdate(orderId, 0, "REJECTED", 0, 0);
      return;
   }

   int groupId = ++g_groupSeq;
   RegisterGroup(groupId, orderId);

   double tp1 = hasTP ? takeProfit : (orderType == ORDER_TYPE_BUY ? entryPrice + slDistance : entryPrice - slDistance);
   double tp2 = (orderType == ORDER_TYPE_BUY)
                   ? entryPrice + slDistance * InpTrancheB_RMultiple
                   : entryPrice - slDistance * InpTrancheB_RMultiple;

   // Fired back-to-back via OrderSendAsync (non-blocking) so all tranches (and
   // every same-magic split piece within one tranche) reach the trade server
   // as close to simultaneously as the API allows. Multiple tickets sharing
   // one magic is already how OnTradeTransaction's dispatch, ArmFIBL and the
   // pending-submit/execution-trace tracking work -- all key off the ticket
   // (position id), not a one-ticket-per-magic assumption -- so a split
   // tranche needs no further bookkeeping here.
   for(int i = 0; i < nA; i++)
      SendTrancheAsync(groupId, 0, symbolName, orderType, volA[i], stopLoss, tp1, "A-Scalp", comment, orderId,
                        tMobileSentMs, tVpsReceivedMs, tEaReceivedMs);
   for(int i = 0; i < nB; i++)
      SendTrancheAsync(groupId, 1, symbolName, orderType, volB[i], stopLoss, tp2, "B-Structure", comment, orderId,
                        tMobileSentMs, tVpsReceivedMs, tEaReceivedMs);
   for(int i = 0; i < nC; i++)
      SendTrancheAsync(groupId, 2, symbolName, orderType, volC[i], stopLoss, 0.0, "C-Runner", comment, orderId,
                        tMobileSentMs, tVpsReceivedMs, tEaReceivedMs);
}

bool SendTrancheAsync(int groupId, int trancheIdx, string symbolName, ENUM_ORDER_TYPE type, double lots,
                       double sl, double tp, string label, string userComment, string orderId,
                       long tMobileSentMs = -1, long tVpsReceivedMs = -1, long tEaReceivedMs = -1)
{
   MqlTradeRequest req;
   MqlTradeResult  res;
   ZeroMemory(req);
   ZeroMemory(res);

   req.action       = TRADE_ACTION_DEAL;
   req.symbol       = symbolName;
   req.volume       = lots;
   req.type         = type;
   req.price        = (type == ORDER_TYPE_BUY) ? SymbolInfoDouble(symbolName, SYMBOL_ASK) : SymbolInfoDouble(symbolName, SYMBOL_BID);
   req.magic        = (ulong)MagicForTranche(groupId, trancheIdx);
   // Virtual SL/TP (VirtualSlTp.mqh): the order goes out with no stop and no
   // take profit, and the levels are held here until the entry deal binds
   // them to the new position. A missing stop (sl <= 0) is never made
   // virtual -- that would be a position nothing watches.
   if(g_virtualSlTpEnabled && sl > 0)
   {
      VirtualSlTpRegisterEntry((long)req.magic, NormalizePrice(symbolName, sl),
                               tp > 0 ? NormalizePrice(symbolName, tp) : 0.0);
   }
   else
   {
      req.sl           = NormalizePrice(symbolName, sl);
      if(tp > 0)
         req.tp = NormalizePrice(symbolName, tp);
   }
   req.deviation    = PipsToPoints(symbolName, InpSlippagePips);
   string tag       = label + (StringLen(userComment) > 0 ? (":" + userComment) : "");
   req.comment      = TruncateComment(tag);
   req.type_filling = GetFillingMode(symbolName);
   req.type_time    = ORDER_TIME_GTC;

   RecordPendingEntrySubmit((long)req.magic, GetTickCount());
   if(tMobileSentMs >= 0)
      RecordExecutionTrace((long)req.magic, tMobileSentMs, tVpsReceivedMs, tEaReceivedMs, GetTickCount());

   if(!OrderSendAsync(req, res))
   {
      LogError(StringFormat("BridgeEA: tranche %s submit failed for %s, err=%d", label, orderId, GetLastError()));
      SendTradeUpdate(orderId, 0, "REJECTED", 0, lots);
      return false;
   }
   return true;
}

//+------------------------------------------------------------------+
//| Fee-Inclusive Breakeven Lock (FIBL)                               |
//+------------------------------------------------------------------+
void ArmFIBL(int groupId)
{
   for(int i = 0; i < ArraySize(g_tranches); i++)
   {
      if(g_tranches[i].groupId != groupId)
         continue;
      if(g_tranches[i].trancheIdx == 0 || g_tranches[i].fiblApplied)
         continue;
      if(IsRescueAdoptedTicket(g_tranches[i].ticket))
         // A live rescue is managing this leg's stop loss (InpRescueAdoptOwnTranche).
         // Deliberately does NOT set fiblApplied -- ArmFIBL only ever fires once per
         // group (on tranche A's TP1), so leaving this leg un-armed lets
         // RescueFinish's retry call catch it once the rescue ends, instead of
         // permanently stranding it without FIBL protection.
         continue;

      double be = ComputeFeeInclusiveBreakeven(g_tranches[i].ticket);
      if(be <= 0)
         continue;

      ModifyStopLossAsync(g_tranches[i].ticket, be);
      g_tranches[i].fiblApplied = true;
      g_groupStateDirty = true;
   }
}

// Spread + Commission + Swap + buffer only -- the shared core of the FIBL
// formula, used by both ComputeFeeInclusiveBreakeven (anchored to entry
// price) and ComputeFeeInclusiveTrailStop (anchored to current price) so
// neither can quietly drift from the other's idea of "fee-inclusive".
// Selects `ticket` as a side effect -- callers read POSITION_* fields
// straight after calling this rather than re-selecting. Returns -1 (never a
// legitimate offset) on any failure to compute.
double ComputeFeeInclusiveOffset(ulong ticket, string &symbolOut, long &typeOut)
{
   if(!PositionSelectByTicket(ticket))
      return -1;

   symbolOut = PositionGetString(POSITION_SYMBOL);
   typeOut    = PositionGetInteger(POSITION_TYPE);
   double volume     = PositionGetDouble(POSITION_VOLUME);
   double swapMoney       = MathAbs(PositionGetDouble(POSITION_SWAP));
   double commissionMoney = MathAbs(GetPositionCommission(ticket));

   double tickValue = SymbolInfoDouble(symbolOut, SYMBOL_TRADE_TICK_VALUE);
   double tickSize   = SymbolInfoDouble(symbolOut, SYMBOL_TRADE_TICK_SIZE);
   double point       = SymbolInfoDouble(symbolOut, SYMBOL_POINT);
   if(tickValue <= 0 || tickSize <= 0 || volume <= 0)
      return -1;

   double moneyToPrice   = tickSize / (tickValue * volume); // price units per account-currency unit, for this position size
   double spreadPrice     = SymbolInfoInteger(symbolOut, SYMBOL_SPREAD) * point;
   double commissionPrice = commissionMoney * moneyToPrice;
   double swapPrice        = swapMoney * moneyToPrice;
   double buffer            = InpFIBL_BufferPips * PipSize(symbolOut);

   return spreadPrice + commissionPrice + swapPrice + buffer;
}

// Entry + Spread + Commission + Swap + buffer (CLAUDE.md FIBL formula).
double ComputeFeeInclusiveBreakeven(ulong ticket)
{
   string symbol; long type;
   double totalOffset = ComputeFeeInclusiveOffset(ticket, symbol, type);
   if(totalOffset < 0)
      return 0;

   double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
   double be = (type == POSITION_TYPE_BUY) ? openPrice + totalOffset : openPrice - totalOffset;
   return NormalizePrice(symbol, be);
}

// Fee-Inclusive TRAILING stop -- the SAME offset components as
// ComputeFeeInclusiveBreakeven (spread + commission + swap + FIBL buffer),
// anchored to the CURRENT bid/ask instead of the fixed entry price. Only
// ever called (by TrailBreakevenLockedLegsToCurrentPrice) on a leg that has
// ALREADY reached its own entry-anchored breakeven -- this is what keeps
// tightening the stop as price runs further, instead of the lock's "compute
// once, get ~the same number forever" behavior.
//
// `distancePips` (Trail Past Breakeven's distance) is extra room on top of
// that offset, so the stop sits further behind price. Added HERE rather than
// inside ComputeFeeInclusiveOffset, which ComputeFeeInclusiveBreakeven shares:
// the breakeven lock itself must stay exactly fee-inclusive. 0 is the
// original stop, hugging price.
//
// Recomputed live every sweep, same as the lock -- no cached/frozen offset
// and no new per-ticket state; the step gate the caller applies already
// absorbs any noise from a drifting spread/swap/commission reading.
double ComputeFeeInclusiveTrailStop(ulong ticket, double distancePips)
{
   string symbol; long type;
   double totalOffset = ComputeFeeInclusiveOffset(ticket, symbol, type);
   if(totalOffset < 0)
      return 0;

   MqlTick tick;
   if(!SymbolInfoTick(symbol, tick))
      return 0;

   // Fail closed: a distance that cannot be converted to price is skipped
   // (0 = "no candidate", the caller's existing skip), never silently read as
   // 0 -- that would trail TIGHTER than the trader asked for.
   double pip = PipSize(symbol);
   if(distancePips > 0 && pip <= 0)
      return 0;
   double room = totalOffset + MathMax(distancePips, 0.0) * pip;
   double stop = (type == POSITION_TYPE_BUY) ? (tick.bid - room) : (tick.ask + room);
   return NormalizePrice(symbol, stop);
}

// Shared by GlobalBreakevenManager's threshold-armed sweep and the
// PANIC_BREAKEVEN one-shot command (BasketManager.mqh): locks every position
// within the Basket Command Scope that has ALREADY reached its own
// fee-inclusive breakeven (spread + commission + swap + FIBL buffer) to that
// breakeven price. A position still underwater relative to its own fees is left
// alone -- moving its SL there would sit on the wrong side of the current
// price and be rejected by the broker outright, not "close it at a small
// loss". Returns how many positions were locked, and reports through
// `outOfScope` how many were skipped purely for being outside the scope, so
// the caller can tell "nothing qualified" apart from "nothing was eligible".
//
// A hand-opened position brought into scope frequently has NO stop loss at
// all, and this is the first one it ever gets. That is the intended effect,
// and it is safe in the same way it is for an EA-owned leg: the price test
// below runs first, so a stop is only ever written where it would not fire
// immediately.
//
// `symbolFilter`, when non-empty, restricts the sweep to that ONE symbol --
// used by SymbolBreakevenLockManager (BasketManager.mqh) to lock just one
// pair's legs instead of the whole basket. GlobalBreakevenManager and
// PANIC_BREAKEVEN keep calling with the default "" (every symbol), unchanged.
int LockAllWinningLegsToBreakeven(int &outOfScope, string symbolFilter = "")
{
   int locked = 0;
   outOfScope = 0;
   int totalPositions = PositionsTotal();
   for(int i = 0; i < totalPositions; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(!IsCommandableMagic((long)PositionGetInteger(POSITION_MAGIC)))
      {
         outOfScope++;
         continue;
      }
      if(symbolFilter != "" && PositionGetString(POSITION_SYMBOL) != symbolFilter)
         continue;
      if(IsRescueAdoptedTicket(ticket))
         // A live rescue is managing this ticket's stop loss
         // (InpRescueAdoptOwnTranche) -- don't fight it, whether this sweep
         // was triggered by the threshold arm or by PANIC_BREAKEVEN.
         continue;
      if(g_gridBEEnabled && IsGridMagic((long)PositionGetInteger(POSITION_MAGIC)))
         // Grid Breakeven Lock owns grid legs while it is enabled
         // (StrategyXGrid.mqh's GridBreakevenUpdate), so exactly one automatic
         // breakeven writer touches them. Without this carve-out a grid leg
         // could be moved to breakeven by profit earned anywhere else on the
         // account, which is the whole behaviour that feature exists to make
         // explicit. Disabled -- the default -- this sweep is unchanged.
         continue;

      double be = ComputeFeeInclusiveBreakeven(ticket);
      if(be <= 0)
         continue; // couldn't compute (missing tick value etc.) -- skip, don't guess

      string symbol = PositionGetString(POSITION_SYMBOL);
      long   type    = PositionGetInteger(POSITION_TYPE);
      MqlTick tick;
      if(!SymbolInfoTick(symbol, tick))
         continue;

      // Only move a leg to its own breakeven if doing so wouldn't
      // immediately stop it out -- i.e. it's actually in profit past
      // that level right now. Legs still underwater are left alone.
      bool reachedBreakeven = (type == POSITION_TYPE_BUY) ? (tick.bid > be) : (tick.ask < be);
      if(!reachedBreakeven)
         continue;

      // RATCHET -- never loosen. A leg can already be carrying a TIGHTER
      // stop than its own breakeven: the Chandelier trail moves the C-Runner
      // (and any deploy armed with trailingStop) toward price every
      // InpChandelierCheckSec, and a trader may have dragged a stop by hand. Writing breakeven
      // unconditionally here WIDENED such a stop back out to breakeven --
      // and because GlobalBreakevenManager::Update re-runs this sweep on
      // every timer pass while the basket is above its threshold, it did so
      // every 5 seconds, undoing the trail each time it tightened. Same
      // test GridBreakevenUpdate (StrategyXGrid.mqh) already applies.
      double curSL = PositionEffectiveSL(ticket);
      bool improves = (curSL == 0) || ((type == POSITION_TYPE_BUY) ? (be > curSL) : (be < curSL));
      if(!improves)
         continue;

      ModifyStopLossAsync(ticket, be);
      locked++;
   }
   return locked;
}

// Extends LockAllWinningLegsToBreakeven's lock into a fee-inclusive TRAILING
// stop, throttled by a pip-based step gate so it doesn't look hyperactive to
// a broker/LP -- fewer, chunkier modifications instead of continuous
// micro-adjustments.
//
// Deliberately a SEPARATE loop from LockAllWinningLegsToBreakeven, not a mode
// flag threaded through it: PANIC_BREAKEVEN calls that function directly and
// must stay a pure one-shot lock no matter what the trail toggle is set to,
// and keeping the two functions apart makes that structurally true rather
// than something a future edit could accidentally break by threading a trail
// flag through the shared one. It also makes "GlobalBreakevenManager behaves
// exactly as before when the trail toggle is off" provable by diff alone --
// this function is only ever called from
// GlobalBreakevenManager::TrailLockedLegsToBreakeven.
//
// Only ever acts on a leg whose current SL has ALREADY reached that leg's own
// entry-anchored fee-inclusive breakeven (ComputeFeeInclusiveBreakeven) -- it
// extends the lock, it never races ahead of it or substitutes for it.
//
// `coverage` (Trail Past Breakeven's All/Half option): BE_TRAIL_ALL trails
// every such leg, exactly as before the option existed. BE_TRAIL_HALF first
// collects the locked legs, then trails only the oldest ceil(n/2) of each
// symbol+direction group (see IsInTrailedHalf); the rest keep their breakeven
// stop untouched. A single locked leg in a group is still trailed.
//
// `distancePips` (Trail Past Breakeven's distance) only moves WHERE the
// candidate stop lands (ComputeFeeInclusiveTrailStop); the step gate below is
// unchanged, so a larger distance can only delay the next move -- it can never
// pull back a stop that already moved closer.
int TrailBreakevenLockedLegsToCurrentPrice(double stepPips, double distancePips, ENUM_BE_TRAIL_COVERAGE coverage, int &outOfScope)
{
   int trailed = 0;
   outOfScope = 0;

   // Pass 1: every leg that is in scope and already locked at (or past) its
   // own breakeven. Recorded with its group key and open time so HALF can
   // rank it; ALL uses the same list and simply trails all of it.
   ulong    lockedTickets[];
   string   lockedSymbols[];
   long     lockedTypes[];
   long     lockedTimes[];
   int      lockedCount = 0;

   int totalPositions = PositionsTotal();
   for(int i = 0; i < totalPositions; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(!IsCommandableMagic((long)PositionGetInteger(POSITION_MAGIC)))
      {
         outOfScope++;
         continue;
      }
      if(IsRescueAdoptedTicket(ticket))
         // Same carve-out as LockAllWinningLegsToBreakeven -- don't fight a
         // live rescue's own stop management.
         continue;
      if(g_gridBEEnabled && IsGridMagic((long)PositionGetInteger(POSITION_MAGIC)))
         // Grid Breakeven Lock owns grid legs while it is enabled -- same
         // carve-out as LockAllWinningLegsToBreakeven.
         continue;

      double curSL = PositionEffectiveSL(ticket);
      if(curSL == 0)
         continue; // not locked yet -- LockAllWinningLegsToBreakeven owns getting it there first

      double entryBE = ComputeFeeInclusiveBreakeven(ticket);
      if(entryBE <= 0)
         continue;

      // ComputeFeeInclusiveBreakeven reselects via the ticket, so the
      // position properties below still belong to this leg.
      long type = PositionGetInteger(POSITION_TYPE);
      bool reachedOwnBreakeven = (type == POSITION_TYPE_BUY) ? (curSL >= entryBE) : (curSL <= entryBE);
      if(!reachedOwnBreakeven)
         continue;

      ArrayResize(lockedTickets, lockedCount + 1);
      ArrayResize(lockedSymbols, lockedCount + 1);
      ArrayResize(lockedTypes,   lockedCount + 1);
      ArrayResize(lockedTimes,   lockedCount + 1);
      lockedTickets[lockedCount] = ticket;
      lockedSymbols[lockedCount] = PositionGetString(POSITION_SYMBOL);
      lockedTypes[lockedCount]   = type;
      lockedTimes[lockedCount]   = PositionGetInteger(POSITION_TIME_MSC);
      lockedCount++;
   }

   // Pass 2: trail the selected legs.
   for(int k = 0; k < lockedCount; k++)
   {
      if(coverage == BE_TRAIL_HALF
         && !IsInTrailedHalf(k, lockedTickets, lockedSymbols, lockedTypes, lockedTimes, lockedCount))
         continue; // newer half -- stays parked at its breakeven lock

      ulong ticket = lockedTickets[k];
      // Pass 1 ran before any modify this sweep, but reselect anyway: the
      // position may have closed in between, and the live SL is what the
      // step gate must compare against.
      if(!PositionSelectByTicket(ticket))
         continue;

      string symbol = lockedSymbols[k];
      long   type   = lockedTypes[k];
      double curSL  = PositionEffectiveSL(ticket);
      if(curSL == 0)
         continue;

      double candidate = ComputeFeeInclusiveTrailStop(ticket, distancePips);
      if(candidate <= 0)
         continue;

      // STEP GATE -- the whole point. Only send a modify once the candidate
      // beats the current SL by a full step, so this produces occasional
      // chunky moves instead of continuous micro-adjustments. Strictly a
      // larger gate than ModifySlTpAsync's own 1-point epsilon dedupe, so
      // that dedupe stays a pure safety net here. A BUY's SL only ever moves
      // up and a SELL's only ever down -- the step condition itself
      // guarantees that, so no separate ratchet check is needed.
      double stepPrice = stepPips * PipSize(symbol);
      bool improvesByStep = (type == POSITION_TYPE_BUY)
         ? (candidate - curSL >= stepPrice)
         : (curSL - candidate >= stepPrice);
      if(!improvesByStep)
         continue;

      ModifyStopLossAsync(ticket, candidate);
      trailed++;
   }
   return trailed;
}

// BE_TRAIL_HALF's selection rule for entry `idx` of the locked-leg arrays
// built by TrailBreakevenLockedLegsToCurrentPrice: true when it is among the
// oldest ceil(n/2) legs sharing its symbol AND direction. Ordered by open
// time (ms), ticket as the tiebreak so two fills in the same millisecond still
// rank deterministically. O(n^2) over locked legs only, which is a handful in
// practice and runs on the timer, not per tick.
bool IsInTrailedHalf(int idx, const ulong &tickets[], const string &symbols[],
                     const long &types[], const long &times[], int count)
{
   int groupSize = 0;
   int olderCount = 0;
   for(int j = 0; j < count; j++)
   {
      if(symbols[j] != symbols[idx] || types[j] != types[idx])
         continue;
      groupSize++;
      if(times[j] < times[idx] || (times[j] == times[idx] && tickets[j] < tickets[idx]))
         olderCount++;
   }
   return olderCount < (groupSize + 1) / 2;
}

double GetPositionCommission(ulong positionId)
{
   double total = 0;
   if(HistorySelectByPosition(positionId))
   {
      int totalDeals = HistoryDealsTotal();
      for(int i = 0; i < totalDeals; i++)
      {
         ulong dealTicket = HistoryDealGetTicket(i);
         total += HistoryDealGetDouble(dealTicket, DEAL_COMMISSION);
      }
   }
   return total;
}

// General SL/TP modify -- `setSL`/`setTP` pick which field(s) this call
// actually overwrites; the other keeps its current value. Used directly by
// MODIFY_SL_TP (BasketManager.mqh) and via the [ModifyStopLossAsync]
// SL-only wrapper below by FIBL/Chandelier/GlobalBreakevenManager.
void ModifySlTpAsync(ulong ticket, double newSL, bool setSL, double newTP, bool setTP)
{
   ModifySlTpAsyncVirtual(ticket, newSL, setSL, newTP, setTP, false, false);
}

// ModifySlTpAsync with a per-field force: `virtualSL` / `virtualTP` hold that
// field in the EA (VirtualSlTp.mqh) even while the master Virtual SL/TP switch
// is off. The Manual Risk / TP Guards pass their own per-guard `virtual`
// switch here; every other caller goes through ModifySlTpAsync above and
// follows the master switch alone.
void ModifySlTpAsyncVirtual(ulong ticket, double newSL, bool setSL, double newTP, bool setTP,
                            bool virtualSL, bool virtualTP)
{
   if(!PositionSelectByTicket(ticket) || (!setSL && !setTP))
      return;

   // Virtual SL/TP (VirtualSlTp.mqh): an in-scope position's levels are held
   // in the EA and never reach the broker. True means fully handled here
   // (including any field of a mixed request that still goes to the broker).
   if(VirtualSlTpRoute(ticket, newSL, setSL, newTP, setTP, virtualSL, virtualTP))
      return;

   BrokerModifySlTpAsync(ticket, newSL, setSL, newTP, setTP);
}

// The broker write itself (TRADE_ACTION_SLTP). Everything that wants a level
// on a position goes through ModifySlTpAsync above; this is also what the
// virtual-level router calls to clear a broker value that has just become
// virtual.
void BrokerModifySlTpAsync(ulong ticket, double newSL, bool setSL, double newTP, bool setTP)
{
   if(!PositionSelectByTicket(ticket) || (!setSL && !setTP))
      return;

   string symbol = PositionGetString(POSITION_SYMBOL);
   double curSL    = PositionGetDouble(POSITION_SL);
   double curTP    = PositionGetDouble(POSITION_TP);
   double point     = SymbolInfoDouble(symbol, SYMBOL_POINT);

   double sl = setSL ? newSL : curSL;
   double tp = setTP ? newTP : curTP;
   if(MathAbs(sl - curSL) < point && MathAbs(tp - curTP) < point)
      return; // no meaningful change, avoid spamming the trade server

   MqlTradeRequest req;
   MqlTradeResult  res;
   ZeroMemory(req);
   ZeroMemory(res);
   req.action   = TRADE_ACTION_SLTP;
   req.position = ticket;
   req.symbol   = symbol;
   req.sl       = sl;
   req.tp       = tp;

   if(!OrderSendAsync(req, res))
      LogError(StringFormat("BridgeEA: SL/TP modify submit failed for #%d, err=%d", ticket, GetLastError()));
}

void ModifyStopLossAsync(ulong ticket, double newSL)
{
   ModifySlTpAsync(ticket, newSL, true, 0, false);
}

//+------------------------------------------------------------------+
//| Re-stops one PENDING order (TRADE_ACTION_MODIFY), the resting-leg  |
//| counterpart to ModifySlTpAsync's TRADE_ACTION_SLTP on positions.   |
//|                                                                    |
//| CRITICAL: TRADE_ACTION_MODIFY is NOT a partial update. MT5 applies |
//| the whole request, so every one of price/sl/tp/type_time/          |
//| expiration must be present -- any field left at its ZeroMemory 0   |
//| is written as 0, which for `sl` means silently REMOVING the stop   |
//| from a resting order. That is why this reads all five current      |
//| values first and re-sends the ones it isn't changing.              |
//|                                                                    |
//| Volume is deliberately absent: MT5 cannot resize a pending order   |
//| in place at all, which is why a resize is a cancel + re-place      |
//| (see StrategyXGrid.mqh's grid replace queue) rather than a flag    |
//| here.                                                              |
//+------------------------------------------------------------------+
bool ModifyPendingOrderStops(ulong ticket, double newSL, bool setSL, double newTP, bool setTP)
{
   if(!setSL && !setTP)
      return true;
   if(!OrderSelect(ticket))
   {
      LogDebug(StringFormat("BridgeEA: pending modify - order #%I64u not selectable, err=%d", ticket, GetLastError()));
      return false;
   }
   if(!IsOurMagic((long)OrderGetInteger(ORDER_MAGIC)))
   {
      LogWarn(StringFormat("BridgeEA: pending modify refused for #%I64u - not an EA-owned order", ticket));
      return false;
   }

   string symbol = OrderGetString(ORDER_SYMBOL);
   double curPrice = OrderGetDouble(ORDER_PRICE_OPEN);
   double curSL     = OrderGetDouble(ORDER_SL);
   double curTP     = OrderGetDouble(ORDER_TP);
   double point     = SymbolInfoDouble(symbol, SYMBOL_POINT);

   double sl = setSL ? NormalizePrice(symbol, newSL) : curSL;
   double tp = setTP ? NormalizePrice(symbol, newTP) : curTP;

   // Same anti-spam guard ModifySlTpAsync applies -- don't hand the trade
   // server a request that changes nothing.
   if(MathAbs(sl - curSL) < point && MathAbs(tp - curTP) < point)
      return true;

   // Broker minimum stop distance, measured from the order's own resting
   // price (that is where it will fill, so that is what the broker checks
   // the stop against). Skipped rather than submitted -- a rejected request
   // costs a round trip and tells the trader nothing.
   long stopsLevel = SymbolInfoInteger(symbol, SYMBOL_TRADE_STOPS_LEVEL);
   if(stopsLevel > 0 && point > 0)
   {
      double minDistance = stopsLevel * point;
      if(sl > 0 && MathAbs(curPrice - sl) < minDistance)
      {
         LogWarn(StringFormat("BridgeEA: pending modify skipped for #%I64u - SL %s is inside the broker's %d-point stops level of entry %s",
                             ticket, DoubleToString(sl, (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS)), (int)stopsLevel,
                             DoubleToString(curPrice, (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS))));
         return false;
      }
      if(tp > 0 && MathAbs(tp - curPrice) < minDistance)
      {
         LogWarn(StringFormat("BridgeEA: pending modify skipped for #%I64u - TP is inside the broker's %d-point stops level",
                             ticket, (int)stopsLevel));
         return false;
      }
   }

   MqlTradeRequest req;
   MqlTradeResult  res;
   ZeroMemory(req);
   ZeroMemory(res);
   req.action     = TRADE_ACTION_MODIFY;
   req.order      = ticket;   // an ORDER, not req.position
   req.symbol     = symbol;
   req.price      = curPrice; // unchanged, but must be re-sent
   req.sl         = sl;
   req.tp         = tp;
   req.type_time  = (ENUM_ORDER_TYPE_TIME)OrderGetInteger(ORDER_TYPE_TIME);
   req.expiration = (datetime)OrderGetInteger(ORDER_TIME_EXPIRATION);

   if(!OrderSendAsync(req, res))
   {
      // retcode as well as GetLastError: it is what distinguishes an invalid
      // stop from a freeze-level rejection (inside SYMBOL_TRADE_FREEZE_LEVEL
      // an order cannot be modified at all), which look identical otherwise.
      LogError(StringFormat("BridgeEA: pending modify submit failed for #%I64u, err=%d retcode=%d",
                          ticket, GetLastError(), res.retcode));
      return false;
   }
   return true;
}

//+------------------------------------------------------------------+
//| Chandelier ATR trail for one open position.                       |
//|                                                                    |
//| Extracted from UpdateChandelierTrail so the identical maths backs  |
//| both the C-Runner tranche (always trailed) and any grid leg or     |
//| strategy position the trader armed via `trailingStop` -- one       |
//| implementation, so the two can never drift apart.                  |
//|                                                                    |
//| Ratchets one way only: a BUY's stop never moves down, a SELL's     |
//| never moves up. That is what makes it safe to call repeatedly on   |
//| the same ticket from more than one sweep -- the second call is a   |
//| no-op, and ModifySlTpAsync additionally drops sub-point changes so |
//| the trade server isn't spammed.                                    |
//+------------------------------------------------------------------+
void ApplyChandelierTrailToTicket(ulong ticket)
{
   if(!PositionSelectByTicket(ticket))
      return;

   string symbol = PositionGetString(POSITION_SYMBOL);
   long   type    = PositionGetInteger(POSITION_TYPE);
   double curSL   = PositionEffectiveSL(ticket);

   int atrHandle = GetOrCreateATRHandle(symbol);
   if(atrHandle == INVALID_HANDLE)
      return;

   double atrBuf[];
   ArraySetAsSeries(atrBuf, true);
   if(CopyBuffer(atrHandle, 0, 0, 1, atrBuf) <= 0)
      return;
   double atr = atrBuf[0];

   if(type == POSITION_TYPE_BUY)
   {
      double hh[];
      ArraySetAsSeries(hh, true);
      if(CopyHigh(symbol, InpChandelierTimeframe, 0, InpChandelierLookback, hh) <= 0)
         return;
      double highest = hh[ArrayMaximum(hh)];
      double newSL = highest - atr * InpChandelierATRMult;
      if(curSL == 0 || newSL > curSL) // trail upward only, never loosen
         ModifyStopLossAsync(ticket, NormalizePrice(symbol, newSL));
   }
   else
   {
      double ll[];
      ArraySetAsSeries(ll, true);
      if(CopyLow(symbol, InpChandelierTimeframe, 0, InpChandelierLookback, ll) <= 0)
         return;
      double lowest = ll[ArrayMinimum(ll)];
      double newSL = lowest + atr * InpChandelierATRMult;
      if(curSL == 0 || newSL < curSL) // trail downward only, never loosen
         ModifyStopLossAsync(ticket, NormalizePrice(symbol, newSL));
   }
}

//+------------------------------------------------------------------+
//| Chandelier trail sweep: the Runner tranche (C), plus every grid    |
//| leg / strategy position belonging to a deploy that armed           |
//| `trailingStop`.                                                    |
//|                                                                    |
//| The second sweep walks live positions rather than any deploy's leg |
//| list on purpose: a grid arms the trail for the whole deploy, but   |
//| only the legs that have actually FILLED exist as positions. So a   |
//| grid with one or two legs filled trails exactly those, immediately,|
//| without waiting for the rest of the ladder to trigger.             |
//+------------------------------------------------------------------+
void UpdateChandelierTrail()
{
   for(int i = ArraySize(g_tranches) - 1; i >= 0; i--)
   {
      if(g_tranches[i].trancheIdx != 2)
         continue;
      ulong ticket = g_tranches[i].ticket;
      if(!PositionSelectByTicket(ticket))
      {
         RemoveTrancheAt(i);
         continue;
      }
      ApplyChandelierTrailToTicket(ticket);
   }

   if(ArraySize(g_trailingDeployIds) == 0)
      return; // nothing armed -- skip the position walk entirely

   for(int p = PositionsTotal() - 1; p >= 0; p--)
   {
      ulong ticket = PositionGetTicket(p);
      if(ticket == 0 || !PositionSelectByTicket(ticket))
         continue;
      long magic = (long)PositionGetInteger(POSITION_MAGIC);
      // IsOurMagic, NOT IsCommandableMagic -- the Chandelier trail is a
      // CONTINUOUS autonomous writer, not a command, and it is keyed by a
      // deployId only our own magic bands carry. Widening it would have the EA
      // silently re-stop a hand-placed trade every InpChandelierCheckSec, which
      // is not what widening basket CONTROL asked for. Same reasoning keeps
      // StrategyXGrid.mqh's GridBreakevenUpdate on IsGridMagic.
      if(!IsOurMagic(magic))
         continue;

      string label = "";
      string deployId = ResolveOrderIdForMagic(magic, label);
      if(StringLen(deployId) == 0 || !IsTrailingArmed(deployId))
         continue;

      ApplyChandelierTrailToTicket(ticket);
   }
}

int GetOrCreateATRHandle(string symbol)
{
   for(int i = 0; i < ArraySize(g_atrSymbols); i++)
      if(g_atrSymbols[i] == symbol)
         return g_atrHandles[i];

   int h = iATR(symbol, InpChandelierTimeframe, InpChandelierATRPeriod);
   if(h == INVALID_HANDLE)
      return INVALID_HANDLE;

   int n = ArraySize(g_atrSymbols);
   ArrayResize(g_atrSymbols, n + 1);
   ArrayResize(g_atrHandles, n + 1);
   g_atrSymbols[n] = symbol;
   g_atrHandles[n] = h;
   return h;
}

//+------------------------------------------------------------------+
//| Dynamic lot sizing (risk % + tick value)                          |
//+------------------------------------------------------------------+
// Always reads THIS terminal's own local balance -- never a value passed in
// from the bridge -- so a Trade Copier broadcast (CLAUDE.md "ensure the EA
// handles localized risk calculation based on each account's specific
// balance") lands each account at the correct lot size for its own equity,
// even though every terminal received the identical risk_percent payload.
//+------------------------------------------------------------------+
//| Money lost (account currency) if 1.0 lot is stopped out at        |
//| slDistancePrice, given the symbol's tick value/size. Shared by    |
//| CalculateLotSize (divides risk money by this to size one order)   |
//| and PlaceGridLevels' running risk-budget cutoff (multiplies the   |
//| lots actually placed by this to know a level's committed risk).   |
//+------------------------------------------------------------------+
double MoneyPerLotAtDistance(double slDistancePrice, double tickValue, double tickSize)
{
   if(tickValue <= 0 || tickSize <= 0)
      return 0;
   return (slDistancePrice / tickSize) * tickValue; // loss in account currency for 1.0 lot if SL is hit
}

double CalculateLotSize(string symbol, double riskPercent, double slDistancePrice)
{
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double riskMoney = balance * (riskPercent / 100.0);

   double tickValue = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE);
   double tickSize   = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tickValue <= 0 || tickSize <= 0)
      return 0;

   double moneyPerLot = MoneyPerLotAtDistance(slDistancePrice, tickValue, tickSize);
   if(moneyPerLot <= 0)
      return 0;

   return riskMoney / moneyPerLot;
}

//+------------------------------------------------------------------+
//| The ONE place InpMaxLotCap is applied. 0 means unlimited (see the  |
//| input's own comment and docs/DRAWDOWN_AND_LOTCAP_PLAN.md).         |
//|                                                                    |
//| OpenTrancheGroup already special-cased 0, but every strategy module |
//| (Strategy X Grid, Z VWAP, MODIFY_GRID's leg resize, and the since- |
//| retired strategies) did a bare MathMin(lots,                        |
//| InpMaxLotCap) -- so setting the cap to its documented "unlimited"  |
//| value silently zeroed every one of their lot sizes, and each        |
//| strategy then logged "below broker minimum" and never traded again. |
//| Route every cap through here so the input means the same thing on   |
//| every path.                                                          |
//+------------------------------------------------------------------+
double ApplyLotCap(double lots)
{
   if(InpMaxLotCap <= 0.0)
      return lots;
   return MathMin(lots, InpMaxLotCap);
}

double NormalizeVolume(string symbol, double vol)
{
   double step = SymbolInfoDouble(symbol, SYMBOL_VOLUME_STEP);
   double minV  = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);
   double maxV  = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MAX);
   if(step <= 0)
      step = 0.01;

   double steps = MathFloor(vol / step + 1e-8);
   double normalized = NormalizeDouble(steps * step, CountDecimals(step));
   if(normalized < minV)
      return 0; // caller treats this as "tranche skipped"
   if(normalized > maxV)
      normalized = maxV;
   return normalized;
}

//+------------------------------------------------------------------+
//| Splits a volume that may exceed the broker's own SYMBOL_VOLUME_MAX |
//| into however many step/min/max-normalized pieces it takes to      |
//| submit the full amount, instead of NormalizeVolume's silent       |
//| truncation to one order at the broker max (a 200-lot request on a  |
//| 100-max broker used to become 100, with the other 100 vanishing    |
//| and no report). ceil(vol / maxV) pieces, each <= maxV, remainder   |
//| last -- e.g. 250 lots at a 100 max becomes [100, 100, 50].         |
//|                                                                    |
//| A remainder below SYMBOL_VOLUME_MIN is dropped as unfillable dust  |
//| rather than folded into the previous piece, which would push that  |
//| piece back over maxV and defeat the point. Same "can't be filled,  |
//| skip it" stance NormalizeVolume itself takes on an under-minimum   |
//| request.                                                           |
//|                                                                    |
//| Deliberately its own function rather than a change to              |
//| NormalizeVolume: that one is shared by ~15 call sites across every  |
//| strategy module (position closes, Rescue Hedge, Strategy X Grid,   |
//| Z-VWAP, Profit Cycle) that this plan does not                      |
//| touch and whose single-order truncation behaviour is unchanged.    |
//| This is scoped to OpenTrancheGroup's EXECUTE_ORDER tranche legs     |
//| only -- the one path InpMaxLotCap's 5.0 -> 30.0/unlimited change    |
//| puts at real risk of a single tranche exceeding a broker's max.     |
//|                                                                    |
//| Multiple resulting tickets sharing one magic (MagicForTranche) is  |
//| already tolerated: g_tranches[]/g_pendingEntrySubmits[]/            |
//| g_pendingExecutionTraces[] are all arrays keyed by linear scan, not |
//| single-slot maps, and OnTradeTransaction/ArmFIBL dispatch off the   |
//| ticket (position id) rather than assuming one ticket per magic.     |
//|                                                                    |
//| Returns the number of pieces written into outVolumes (0 if the     |
//| whole request was below the broker minimum).                       |
//+------------------------------------------------------------------+
// Sane ceiling on how many orders one tranche leg may fan out into. Without
// it, InpMaxLotCap=0 (unlimited) against a symbol with a very small
// SYMBOL_VOLUME_MAX could otherwise queue hundreds of orders from a single
// EXECUTE_ORDER -- a broker/margin/position-count problem in its own right,
// independent of anything this function's arithmetic gets right. Loosely in
// line with this file's other hard position-count ceilings (e.g.
// InpRescueMaxHedgesCeiling's default 12, capped at 50).
const int kMaxSplitPieces = 20;

int SplitVolumeForBroker(string symbol, double vol, double &outVolumes[])
{
   ArrayResize(outVolumes, 0);
   double step = SymbolInfoDouble(symbol, SYMBOL_VOLUME_STEP);
   double minV  = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);
   double maxV  = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MAX);
   if(step <= 0)
      step = 0.01;
   if(maxV <= 0)
      maxV = vol; // broker reports no maximum -- nothing to split against

   double remaining = NormalizeDouble(MathFloor(vol / step + 1e-8) * step, CountDecimals(step));
   if(remaining < minV)
      return 0;

   // `remaining > 1e-8`, not just `>= minV`, guards termination on a symbol
   // that reports SYMBOL_VOLUME_MIN <= 0 -- without it, a zero-lot leftover
   // would keep satisfying `>= minV` and loop forever.
   while(remaining > 1e-8 && remaining >= minV)
   {
      double piece = MathMin(remaining, maxV);
      // Re-floor to the step in case maxV itself isn't a clean multiple of it.
      piece = NormalizeDouble(MathFloor(piece / step + 1e-8) * step, CountDecimals(step));
      if(piece < minV || piece <= 0)
         break; // what's left is dust below the broker minimum -- dropped, not sent

      int n = ArraySize(outVolumes);
      if(n >= kMaxSplitPieces)
      {
         LogError(StringFormat("BridgeEA: WARNING - %s split into %d broker order(s) already, %.2f lots remaining dropped (kMaxSplitPieces reached).",
                     symbol, n, remaining));
         break;
      }
      ArrayResize(outVolumes, n + 1);
      outVolumes[n] = piece;
      remaining = NormalizeDouble(remaining - piece, CountDecimals(step));
   }
   return ArraySize(outVolumes);
}

double NormalizePrice(string symbol, double price)
{
   int digits = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
   return NormalizeDouble(price, digits);
}

double PipSize(string symbol)
{
   int digits = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
   double point = SymbolInfoDouble(symbol, SYMBOL_POINT);
   return (digits == 3 || digits == 5) ? point * 10 : point;
}

// Broker digit normalizer: converts a pip distance (the trader-standard
// unit -- 1 pip is always the same real price move regardless of whether
// the broker quotes 2/4 or 3/5 decimal digits, per PipSize's own 3/5-digit
// vs 2/4-digit split) into the raw point count MqlTradeRequest.deviation
// expects, since that field is always in the platform's own point units,
// never pips. Used anywhere an input is pip-denominated but has to reach
// a raw-points MT5 API field.
int PipsToPoints(string symbol, double pips)
{
   double point = SymbolInfoDouble(symbol, SYMBOL_POINT);
   if(point <= 0)
      return 0;
   return (int)MathRound(pips * PipSize(symbol) / point);
}

ENUM_ORDER_TYPE_FILLING GetFillingMode(string symbol)
{
   int filling = (int)SymbolInfoInteger(symbol, SYMBOL_FILLING_MODE);
   if((filling & SYMBOL_FILLING_FOK) != 0)
      return ORDER_FILLING_FOK;
   if((filling & SYMBOL_FILLING_IOC) != 0)
      return ORDER_FILLING_IOC;
   return ORDER_FILLING_RETURN;
}

int CountDecimals(double step)
{
   if(step <= 0)
      return 2;
   string s = DoubleToString(step, 8);
   int dot = StringFind(s, ".");
   if(dot < 0)
      return 0;
   int last = StringLen(s) - 1;
   while(last > dot && StringGetCharacter(s, last) == '0')
      last--;
   return (last == dot) ? 0 : (last - dot);
}

void NormalizeTranchePercents()
{
   double sum = InpTrancheA_Pct + InpTrancheB_Pct + InpTrancheC_Pct;
   if(sum <= 0)
   {
      g_pctA = 33.34;
      g_pctB = 33.33;
      g_pctC = 33.33;
      return;
   }
   g_pctA = InpTrancheA_Pct / sum * 100.0;
   g_pctB = InpTrancheB_Pct / sum * 100.0;
   g_pctC = InpTrancheC_Pct / sum * 100.0;
}

//+------------------------------------------------------------------+
//| Group / tranche bookkeeping                                       |
//+------------------------------------------------------------------+
int FindGroup(int groupId)
{
   for(int i = 0; i < ArraySize(g_groups); i++)
      if(g_groups[i].groupId == groupId)
         return i;
   return -1;
}

void RegisterGroup(int groupId, string orderId)
{
   int n = ArraySize(g_groups);
   ArrayResize(g_groups, n + 1);
   g_groups[n].groupId = groupId;
   g_groups[n].orderId = orderId;
   g_groupStateDirty = true;
   // Written now rather than waiting for the timer: g_groupSeq was just
   // advanced, and a crash inside the timer interval would let the next run
   // issue the same group id (hence the same magic) again.
   PersistGroupState();
}

int FindTrancheByTicket(ulong ticket)
{
   for(int i = 0; i < ArraySize(g_tranches); i++)
      if(g_tranches[i].ticket == ticket)
         return i;
   return -1;
}

void AddTranche(int groupId, int trancheIdx, ulong ticket)
{
   int n = ArraySize(g_tranches);
   ArrayResize(g_tranches, n + 1);
   g_tranches[n].groupId     = groupId;
   g_tranches[n].trancheIdx  = trancheIdx;
   g_tranches[n].ticket       = ticket;
   g_tranches[n].fiblApplied = false;
   g_groupStateDirty = true;
}

void RemoveTrancheAt(int idx)
{
   int groupId = g_tranches[idx].groupId;
   int last = ArraySize(g_tranches) - 1;
   for(int i = idx; i < last; i++)
      g_tranches[i] = g_tranches[i + 1];
   ArrayResize(g_tranches, last);
   g_groupStateDirty = true;

   bool any = false;
   for(int i = 0; i < ArraySize(g_tranches); i++)
      if(g_tranches[i].groupId == groupId)
      {
         any = true;
         break;
      }
   if(!any)
   {
      int gi = FindGroup(groupId);
      if(gi >= 0)
      {
         int glast = ArraySize(g_groups) - 1;
         for(int i = gi; i < glast; i++)
            g_groups[i] = g_groups[i + 1];
         ArrayResize(g_groups, glast);
      }
   }
}

//+------------------------------------------------------------------+
//| EXECUTE_ORDER group / tranche persistence                          |
//|                                                                    |
//| g_groups / g_tranches / g_groupSeq map each live tranche position  |
//| back to its orderId and drive CLOSED updates, FIBL and the C-Runner|
//| Chandelier trail. They are in-memory, so without a snapshot a      |
//| restart orphans every open tranche and group 1 is handed out again |
//| (reusing magic base+10..12, which a surviving position may still   |
//| carry). One file per (account, magic base), same boundary as the   |
//| grid state. Written from OnTimer when dirty and on OnDeinit.       |
//+------------------------------------------------------------------+
string GroupStateFilename()
{
   return StringFormat("MTX_GroupState_%s_%d.json",
                        IntegerToString((long)AccountInfoInteger(ACCOUNT_LOGIN)),
                        InpMagicBase);
}

string BuildGroupStateJson()
{
   string groups = "";
   for(int i = 0; i < ArraySize(g_groups); i++)
   {
      if(i > 0)
         groups += ",";
      groups += StringFormat("{\"groupId\":%d,\"orderId\":\"%s\"}", g_groups[i].groupId, JsonEscape(g_groups[i].orderId));
   }
   string tranches = "";
   for(int i = 0; i < ArraySize(g_tranches); i++)
   {
      if(i > 0)
         tranches += ",";
      tranches += StringFormat("{\"groupId\":%d,\"trancheIdx\":%d,\"ticket\":%I64u,\"fiblApplied\":%s}",
                               g_tranches[i].groupId, g_tranches[i].trancheIdx, g_tranches[i].ticket,
                               g_tranches[i].fiblApplied ? "true" : "false");
   }
   return StringFormat("{\"groupSeq\":%d,\"groups\":[%s],\"tranches\":[%s]}", g_groupSeq, groups, tranches);
}

void PersistGroupState()
{
   if(IsTesterMode())
      return;
   WriteStateFile(GroupStateFilename(), BuildGroupStateJson(), "order-group state");
   g_groupStateDirty = false;
}

// Rebuilds the registries from the snapshot. A tranche survives only if its
// position is still open AND still carries the magic of the group/tranche the
// file says it belongs to; everything else is stale and dropped. g_groupSeq is
// restored from the file even when nothing survives, so a new group never
// reuses a magic that an old group already handed out.
void RestoreGroupState()
{
   string filename = GroupStateFilename();
   if(!FileIsExist(filename))
      return;
   string json = ReadWholeFile(filename);
   if(StringLen(json) == 0)
   {
      LogWarn(StringFormat("BridgeEA: WARNING - order-group snapshot %s is empty or unreadable; starting with no tracked tranches", filename));
      return;
   }

   double seq = 0;
   if(JsonExtractNumber(json, "groupSeq", seq) && seq > g_groupSeq)
      g_groupSeq = (int)seq;

   string groupObjs[], trancheObjs[];
   JsonExtractObjectArray(json, "groups", groupObjs);
   JsonExtractObjectArray(json, "tranches", trancheObjs);

   int restored = 0, dropped = 0;
   for(int i = 0; i < ArraySize(trancheObjs); i++)
   {
      double gId = 0, tIdx = 0, tkt = 0;
      bool fibl = false;
      if(!JsonExtractNumber(trancheObjs[i], "groupId", gId) ||
         !JsonExtractNumber(trancheObjs[i], "trancheIdx", tIdx) ||
         !JsonExtractNumber(trancheObjs[i], "ticket", tkt))
      {
         dropped++;
         continue;
      }
      JsonExtractBool(trancheObjs[i], "fiblApplied", fibl);
      ulong ticket = (ulong)tkt;
      if(ticket == 0 || !PositionSelectByTicket(ticket))
      {
         dropped++;
         continue;
      }
      int liveGroup, liveTranche;
      ParseMagic((long)PositionGetInteger(POSITION_MAGIC), liveGroup, liveTranche);
      if(liveGroup != (int)gId || liveTranche != (int)tIdx || FindTrancheByTicket(ticket) >= 0)
      {
         dropped++;
         continue;
      }
      // Group first: RegisterGroup only for a group that has a live tranche.
      if(FindGroup((int)gId) < 0)
      {
         string orderId = "";
         bool found = false;
         for(int g = 0; g < ArraySize(groupObjs) && !found; g++)
         {
            double gid2 = 0;
            if(JsonExtractNumber(groupObjs[g], "groupId", gid2) && (int)gid2 == (int)gId)
               found = JsonExtractString(groupObjs[g], "orderId", orderId);
         }
         if(!found)
         {
            dropped++;
            continue;
         }
         RegisterGroup((int)gId, orderId);
      }
      AddTranche((int)gId, (int)tIdx, ticket);
      g_tranches[ArraySize(g_tranches) - 1].fiblApplied = fibl;
      if((int)gId > g_groupSeq)
         g_groupSeq = (int)gId;
      restored++;
   }
   g_groupStateDirty = false;
   LogInfo(StringFormat("BridgeEA: restored %d order tranche(s) across %d group(s) from %s (%d stale dropped)",
                        restored, ArraySize(g_groups), filename, dropped));
}

long MagicForTranche(int groupId, int trancheIdx)
{
   return InpMagicBase + (long)groupId * 10 + trancheIdx;
}

void ParseMagic(long magic, int &groupId, int &trancheIdx)
{
   long rel = magic - InpMagicBase;
   groupId    = (int)(rel / 10);
   trancheIdx = (int)(rel % 10);
}

// Bounded on BOTH sides. The band table (see MagicBands.mqh)
// ends at the kill-switch hedge magic, InpMagicBase +
// InpKillSwitchHedgeMagicOffset, and nothing this EA opens ever carries a
// magic above it. This test used to be open-ended (`magic >= InpMagicBase`),
// which made ANY other EA on the same account whose magic happened to be
// numerically larger -- 12345678, 20240101, a second BridgeEA instance
// running on a higher InpMagicBase -- read as "ours": CLOSE_ALL/NUKE_ALL
// would close its positions, the equity kill-switch would flatten or hedge
// them, and ResolveOrderIdForMagic would decode them as a tranche group with
// a nonsense groupId. An upper bound is strictly narrower, so nothing this
// EA actually placed changes classification.
bool IsOurMagic(long magic)
{
   return magic >= InpMagicBase && magic <= MagicForKillSwitchHedge();
}

//+------------------------------------------------------------------+
//| Ownership for COMMANDS, as opposed to IsOurMagic's identity test. |
//|                                                                    |
//| IsOurMagic answers "did this EA open the position", and that is    |
//| the only question that may ever be asked when DECODING a magic:    |
//| ResolveOrderIdForMagic, ParseMagic/ParseGridMagic, IsGridMagic /   |
//| IsTrancheMagic, the OnTradeTransaction banking paths and Rescue    |
//| adoption all stay on it, because a magic outside our bands carries |
//| no groupId, no tranche index and no orderId to recover.            |
//|                                                                    |
//| This answers the different question "may a basket command WRITE to |
//| this position", which the trader configures. With both switches    |
//| off -- the shipped default -- the two are identical, so an         |
//| untouched install behaves exactly as it did before the Basket      |
//| Command Scope existed. That equivalence is the safety property     |
//| this whole feature rests on; keep it true.                          |
//|                                                                    |
//| Foreign-EA control is deliberately gated behind hand-opened        |
//| control (OnInit and HandleSetEaConfig both enforce it), so the     |
//| widest scope can never be reached by flipping one switch.           |
//+------------------------------------------------------------------+
bool IsCommandableMagic(long magic)
{
   if(IsOurMagic(magic))
      return true;
   if(magic == 0)
      return g_manageManualPositions;   // hand-opened in the terminal
   return g_manageForeignPositions;     // another EA's position
}

// The active scope, for logs and for BASKET_STATUS's `basketScope` field, so
// the app can say which trades a command is about to touch instead of
// promising "every position" and meaning something narrower.
string BasketScopeName()
{
   if(g_manageForeignPositions)
      return "ALL";
   if(g_manageManualPositions)
      return "EA_MANUAL";
   return "EA";
}

// True only for a tranche-group magic (EXECUTE_ORDER's A/B/C legs), never
// for grid/Z-VWAP/retired/Profit-Cycle/Rescue/kill-switch bands --
// mirrors IsGridMagic's own rel-offset pattern (StrategyXGrid.mqh). Used by
// RescueHedge.mqh's InpRescueAdoptOwnTranche carve-out to allow adopting an
// app-opened tranche leg without loosening IsOurMagic's blanket refusal for
// every other EA-owned band.
bool IsTrancheMagic(long magic)
{
   long rel = magic - InpMagicBase;
   return IsOurMagic(magic) && rel < InpGridMagicOffset;
}

//+------------------------------------------------------------------+
//| Account margin mode.                                              |
//|                                                                    |
//| Tested as `== RETAIL_HEDGING` rather than `!= RETAIL_NETTING`      |
//| because THREE modes exist, not two: ACCOUNT_MARGIN_MODE_EXCHANGE   |
//| also cannot hold independent opposite positions on one symbol, so  |
//| a `!= NETTING` test would wrongly report an exchange account as    |
//| hedge-capable. Anything that opens a position against another      |
//| position (Rescue Hedge) must gate on this: on a non-hedging        |
//| account an opposite-side order REDUCES the existing position       |
//| instead of opening a second one, which is a completely different   |
//| operation from the one the trader asked for.                       |
//+------------------------------------------------------------------+
bool IsHedgingAccount()
{
   return (ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE)
          == ACCOUNT_MARGIN_MODE_RETAIL_HEDGING;
}

string AccountMarginModeName()
{
   switch((ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE))
   {
      case ACCOUNT_MARGIN_MODE_RETAIL_HEDGING: return "HEDGING";
      case ACCOUNT_MARGIN_MODE_RETAIL_NETTING: return "NETTING";
      case ACCOUNT_MARGIN_MODE_EXCHANGE:        return "EXCHANGE";
   }
   return "UNKNOWN";
}

// ACCOUNT_TRADE_MODE as the wire's tradeMode enum (ACCOUNT_INFO). Anything
// unrecognised reports REAL: the badge must never call a real-money account
// a demo one, so the unknown case fails toward the more careful label.
string AccountTradeModeName()
{
   switch((ENUM_ACCOUNT_TRADE_MODE)AccountInfoInteger(ACCOUNT_TRADE_MODE))
   {
      case ACCOUNT_TRADE_MODE_DEMO:    return "DEMO";
      case ACCOUNT_TRADE_MODE_CONTEST: return "CONTEST";
   }
   return "REAL";
}

// Resolves the orderId/deployId string and a human display label for any
// EA-owned magic number, whether it's a tranche-group leg or a Strategy X
// Grid leg -- shared by SendBasketStatus and MODIFY_SL_TP's orderId scope
// (BasketManager.mqh) so both agree on exactly what "orderId" means for a
// grid leg (previously SendBasketStatus always ran the tranche-only
// ParseMagic/FindGroup path, so grid legs reported an empty orderId).
string ResolveOrderIdForMagic(long magic, string &label)
{
   // Checked first: it is now the top band (see IsRescueMagic's own upper
   // bound at InpKillSwitchHedgeMagicOffset), and unlike every other magic
   // here it belongs to no registry at all -- there is no g_rescues-style
   // slot to look up, just the ticket itself, so it has nothing further to
   // resolve.
   if(IsKillSwitchHedgeMagic(magic))
   {
      label = "KillSwitchHedge";
      return "";
   }
   // Checked next because the rescue band sits above every other remaining
   // one -- and because the Chandelier trail resolves its arming key through
   // here, so a rescue hedge that failed to resolve would never be trailed,
   // which is the mechanism the whole harvest depends on.
   // Zones: orderId is the zoneId, so BASKET_STATUS groups every leg of a
   // zone under one card and TRADE_UPDATEs correlate to it.
   if(IsTradeZoneMagic(magic))
   {
      int tzi = FindTradeZoneBySlot(ParseTradeZoneSlot(magic));
      label = StringFormat("Zone-T%d", ParseTradeZoneLeg(magic) + 1);
      return (tzi >= 0) ? g_tradeZones[tzi].zoneId : "";
   }
   // Profit Cycle scalps used to fall through to the tranche decode below and
   // read as "A-Scalp"/"B-Structure" legs with no orderId (the app then counted
   // them as tranches A/B/C). Resolve them to their cycle instead.
   if(IsProfitCycleMagic(magic))
   {
      int pci = FindProfitCycleBySlotIdx(ParseProfitCycleSlotIdx(magic));
      label = "ProfitCycle";
      return (pci >= 0) ? g_profitCycles[pci].cycleId : "";
   }
   if(IsMaxLotLadderMagic(magic))
   {
      int li = FindLadderBySlot(ParseLadderSlot(magic));
      label = StringFormat("MaxLot-L%d", ParseLadderLevel(magic));
      return (li >= 0) ? g_maxLotLadders[li].ladderId : "";
   }
   if(IsRescueMagic(magic))
   {
      int ri = FindRescueBySlotIdx(ParseRescueSlotIdx(magic));
      label = "Rescue";
      return (ri >= 0) ? g_rescues[ri].rescueId : "";
   }
   if(IsRetiredStrategyMagic(magic))
   {
      label = "Retired";
      return "";
   }
   if(IsZVwapMagic(magic))
   {
      int deployIdx = ParseZVwapDeployIdx(magic);
      int zi = FindZVwapDeployByIdx(deployIdx);
      label = "ZVWAP";
      return (zi >= 0) ? g_zVwapDeploys[zi].deployId : "";
   }
   if(IsNsMagic(magic))
   {
      int ni = FindNsDeployByMagic(magic);
      label = "NSCALP";
      return (ni >= 0) ? g_nsDeploys[ni].deployId : "";
   }
   if(IsSwMagic(magic))
   {
      int si = FindSwDeployByMagic(magic);
      label = "SWING";
      return (si >= 0) ? g_swDeploys[si].deployId : "";
   }
   if(IsGridMagic(magic))
   {
      int gridId, level;
      ParseGridMagic(magic, gridId, level);
      int gi = FindGridDeploy(gridId);
      label = StringFormat("Grid-L%d", level);
      return (gi >= 0) ? g_gridDeploys[gi].deployId : "";
   }
   int groupId, trancheIdx;
   ParseMagic(magic, groupId, trancheIdx);
   int gi = FindGroup(groupId);
   label = TrancheLabel(trancheIdx);
   return (gi >= 0) ? g_groups[gi].orderId : "";
}

//+------------------------------------------------------------------+
//| Pending-submit latency tracking (see PendingSubmit struct above)  |
//+------------------------------------------------------------------+
void RecordPendingEntrySubmit(long magic, uint nowMs)
{
   PruneStalePending(g_pendingEntrySubmits, nowMs);
   int n = ArraySize(g_pendingEntrySubmits);
   ArrayResize(g_pendingEntrySubmits, n + 1);
   g_pendingEntrySubmits[n].key = magic;
   g_pendingEntrySubmits[n].submitMs = nowMs;
}

void RecordPendingCloseSubmit(ulong ticket, uint nowMs)
{
   PruneStalePending(g_pendingCloseSubmits, nowMs);
   int n = ArraySize(g_pendingCloseSubmits);
   ArrayResize(g_pendingCloseSubmits, n + 1);
   g_pendingCloseSubmits[n].key = (long)ticket;
   g_pendingCloseSubmits[n].submitMs = nowMs;
}

// Returns -1 if no matching pending submit is found (e.g. a broker/server-
// triggered event with no EA-initiated submit behind it).
long TakePendingEntryLatency(long magic, uint nowMs)
{
   return TakePending(g_pendingEntrySubmits, magic, nowMs);
}

long TakePendingCloseLatency(long ticket, uint nowMs)
{
   return TakePending(g_pendingCloseSubmits, ticket, nowMs);
}

long TakePending(PendingSubmit &arr[], long key, uint nowMs)
{
   for(int i = 0; i < ArraySize(arr); i++)
   {
      if(arr[i].key == key)
      {
         long latency = (long)(nowMs - arr[i].submitMs);
         int last = ArraySize(arr) - 1;
         arr[i] = arr[last];
         ArrayResize(arr, last);
         return latency;
      }
   }
   return -1;
}

void PruneStalePending(PendingSubmit &arr[], uint nowMs)
{
   for(int i = ArraySize(arr) - 1; i >= 0; i--)
   {
      if(nowMs - arr[i].submitMs > PENDING_SUBMIT_STALE_MS)
      {
         int last = ArraySize(arr) - 1;
         arr[i] = arr[last];
         ArrayResize(arr, last);
      }
   }
}

//+------------------------------------------------------------------+
//| Phase 7 execution-trace bookkeeping (see ExecutionTrace above)    |
//+------------------------------------------------------------------+
void RecordExecutionTrace(long magic, long tMobileSentMs, long tVpsReceivedMs, long tEaReceivedMs, uint nowMs)
{
   PruneStaleExecutionTraces(nowMs);
   int n = ArraySize(g_pendingExecutionTraces);
   ArrayResize(g_pendingExecutionTraces, n + 1);
   g_pendingExecutionTraces[n].key = magic;
   g_pendingExecutionTraces[n].tMobileSentMs = tMobileSentMs;
   g_pendingExecutionTraces[n].tVpsReceivedMs = tVpsReceivedMs;
   g_pendingExecutionTraces[n].tEaReceivedMs = tEaReceivedMs;
   g_pendingExecutionTraces[n].recordedTick = nowMs;
}

// Returns false (leaving the out-params untouched) if no trace was recorded
// for this magic, e.g. a grid leg or an order placed before the bridge sent
// trace timestamps.
bool TakeExecutionTrace(long magic, long &outTMobileSentMs, long &outTVpsReceivedMs, long &outTEaReceivedMs)
{
   for(int i = 0; i < ArraySize(g_pendingExecutionTraces); i++)
   {
      if(g_pendingExecutionTraces[i].key == magic)
      {
         outTMobileSentMs = g_pendingExecutionTraces[i].tMobileSentMs;
         outTVpsReceivedMs = g_pendingExecutionTraces[i].tVpsReceivedMs;
         outTEaReceivedMs = g_pendingExecutionTraces[i].tEaReceivedMs;
         int last = ArraySize(g_pendingExecutionTraces) - 1;
         g_pendingExecutionTraces[i] = g_pendingExecutionTraces[last];
         ArrayResize(g_pendingExecutionTraces, last);
         return true;
      }
   }
   return false;
}

void PruneStaleExecutionTraces(uint nowMs)
{
   for(int i = ArraySize(g_pendingExecutionTraces) - 1; i >= 0; i--)
   {
      if(nowMs - g_pendingExecutionTraces[i].recordedTick > PENDING_SUBMIT_STALE_MS)
      {
         int last = ArraySize(g_pendingExecutionTraces) - 1;
         g_pendingExecutionTraces[i] = g_pendingExecutionTraces[last];
         ArrayResize(g_pendingExecutionTraces, last);
      }
   }
}

//+------------------------------------------------------------------+
//| Outbound message builders                                         |
//+------------------------------------------------------------------+
string BuildEnvelope(string type, string payloadJson)
{
   return "{\"type\":\"" + type + "\",\"payload\":" + payloadJson + "}";
}

void SendAccountInfo()
{
   SendLine(BuildEnvelope("ACCOUNT_INFO", BuildAccountInfoJson()));
}

// Hard cap on how many symbols one MARKET_WATCH_SYMBOLS message carries. A
// broker's full instrument catalogue can run to a couple thousand entries --
// building that into a single JSON line would be a sizeable string
// concatenation on the timer thread. Truncating is the safe failure mode: the
// app's symbol picker shows the first N and flags the list as truncated
// rather than the EA stalling.
#define MARKET_WATCH_SYMBOL_LIMIT 2000

// Dynamic Symbol Synchronization: exports every symbol this broker offers so
// the Android app's symbol picker can offer the broker's *actual* instrument
// names (Exness "XAUUSDm", ICMarkets "XAUUSD.a", "GOLD", ...) instead of
// making the trader type one and hope SymbolSelect resolves it. Deliberately
// the full catalogue, not just what's currently sitting in this terminal's
// Market Watch window: a symbol the trader never manually added to Market
// Watch or opened a chart for (e.g. BTCUSD.m on an account whose Market Watch
// only shows majors) must still be discoverable in the picker, not require
// that manual step first. Sent on every fresh connect (OnInit/TryReconnect,
// right after ACCOUNT_INFO) and on demand whenever the bridge asks with
// GET_MARKET_WATCH_SYMBOLS -- see vps_bridge/src/utils/symbolMapper.ts for the
// normalization this list feeds.
//
// Read-only: SymbolsTotal/SymbolName only enumerate, nothing here selects,
// modifies or trades a symbol. Never called from OnTick (CLAUDE.md's <10ms
// tick budget) -- only from the connect path and the bridge's explicit request.
void SendMarketWatchSymbols()
{
   int  total     = SymbolsTotal(false); // false = the broker's full catalogue, not just Market Watch
   int  sent      = 0;
   bool truncated = false;
   string symbolList = "";

   for(int i = 0; i < total; i++)
   {
      if(sent >= MARKET_WATCH_SYMBOL_LIMIT)
      {
         // Flagged off the cap specifically, not off `total != sent`: a
         // blank name skipped below is a gap, not a truncation.
         truncated = true;
         break;
      }
      string sym = SymbolName(i, false);
      if(StringLen(sym) == 0)
         continue;
      if(sent > 0)
         symbolList += ",";
      symbolList += "\"" + JsonEscape(sym) + "\"";
      sent++;
   }

   // The symbol array is concatenated rather than passed through
   // StringFormat: it can run to several kilobytes on a large Market Watch,
   // and there is no reason to push that through a format-string buffer.
   string payload = "{\"symbols\":[" + symbolList + "]"
                     + StringFormat(",\"count\":%d,\"total\":%d,\"truncated\":%s,\"timestamp\":%I64d}",
                                    sent, total, truncated ? "true" : "false", EpochMillis());

   if(!SendLine(BuildEnvelope("MARKET_WATCH_SYMBOLS", payload)))
      return;

   if(truncated)
      LogWarn(StringFormat("BridgeEA: MARKET_WATCH_SYMBOLS sent %d of %d symbol(s) - broker catalogue exceeds the %d cap",
                  sent, total, MARKET_WATCH_SYMBOL_LIMIT));
   else
      LogInfo(StringFormat("BridgeEA: MARKET_WATCH_SYMBOLS sent %d symbol(s)", sent));
}

//+------------------------------------------------------------------+
//| Multi-Symbol Price Streaming (SUBSCRIBE_SYMBOLS)                  |
//+------------------------------------------------------------------+
// Replaces g_watchedSymbols wholesale with the app's requested list (broker-
// native spellings -- the app's symbol picker never sends canonical ids, see
// android_app/lib/widgets/symbol_selector_widget.dart's doc comment), then
// answers immediately with one SYMBOL_INFO and (best-effort) one TICK per
// symbol so the app doesn't have to wait for the next OnTimer pass to show
// something. This EA's own attached chart symbol is skipped -- OnTick
// already streams it unconditionally, and double-tracking it here would
// just mean two code paths racing to report the same quote.
void HandleSubscribeSymbols(const string &payloadJson)
{
   string requested[];
   if(!JsonExtractStringArray(payloadJson, "symbols", requested))
   {
      LogError("BridgeEA: SUBSCRIBE_SYMBOLS missing/invalid symbols array: " + payloadJson);
      return;
   }

   // Release the outgoing watchlist's regime indicator handles before the
   // wholesale replace below drops them -- same "release on the way out"
   // discipline ProfitCycle.mqh's PcReleaseIndicatorHandles uses, just
   // unconditional here since the whole array turns over every call.
   for(int i = 0; i < ArraySize(g_watchedRegimeAnalyzers); i++)
      g_watchedRegimeAnalyzers[i].Deinit();
   ArrayResize(g_watchedRegimeAnalyzers, 0);
   ArrayResize(g_watchedSymbols, 0);

   int accepted = 0;
   for(int i = 0; i < ArraySize(requested) && accepted < SYMBOL_WATCHLIST_MAX; i++)
   {
      string symbol = requested[i];
      if(StringLen(symbol) == 0 || symbol == _Symbol)
         continue;
      if(!SymbolSelect(symbol, true))
      {
         LogWarn(StringFormat("BridgeEA: SUBSCRIBE_SYMBOLS - unknown symbol %s, skipped", symbol));
         continue;
      }

      int n = ArraySize(g_watchedSymbols);
      ArrayResize(g_watchedSymbols, n + 1);
      g_watchedSymbols[n].symbol  = symbol;
      g_watchedSymbols[n].lastBid = 0.0;
      g_watchedSymbols[n].lastAsk = 0.0;

      // Its own index, NOT n: past REGIME_WATCHLIST_MAX this array stops
      // growing while g_watchedSymbols keeps going, so the two lengths
      // diverge. They stay a valid prefix relationship because analyzers are
      // allocated in the same order and only ever stop early.
      int r = ArraySize(g_watchedRegimeAnalyzers);
      if(r < REGIME_WATCHLIST_MAX)
      {
         ArrayResize(g_watchedRegimeAnalyzers, r + 1);
         g_watchedRegimeAnalyzers[r].Init(symbol);
      }
      accepted++;

      SendSymbolInfo(symbol);

      MqlTick tick;
      double bid, ask;
      bool haveQuote = SymbolInfoTick(symbol, tick);
      if(haveQuote)
      {
         bid = tick.bid;
         ask = tick.ask;
      }
      else
      {
         // SymbolInfoTick can fail right after SymbolSelect(true) -- the
         // terminal hasn't pulled a fresh tick for a symbol it just added to
         // Market Watch yet. Fall back to the last cached quote
         // (SYMBOL_BID/SYMBOL_ASK) rather than sending nothing: the app's
         // "at least the current price" contract for a freshly picked symbol
         // depends on getting *something* back from this call, not waiting
         // for the next OnTimer poll (see SendWatchedSymbolUpdates below).
         bid = SymbolInfoDouble(symbol, SYMBOL_BID);
         ask = SymbolInfoDouble(symbol, SYMBOL_ASK);
         haveQuote = bid > 0 && ask > 0;
      }

      if(haveQuote)
      {
         g_watchedSymbols[n].lastBid = bid;
         g_watchedSymbols[n].lastAsk = ask;
         double point = SymbolInfoDouble(symbol, SYMBOL_POINT);
         int spreadPoints = (point > 0) ? (int)MathRound((ask - bid) / point) : 0;
         SendTickUpdate(symbol, bid, ask, spreadPoints);
      }
   }

   LogInfo(StringFormat("BridgeEA: SUBSCRIBE_SYMBOLS watching %d symbol(s)", accepted));
}

// Generalizes OnTick's own "push a quote only when it actually changed"
// logic (CLAUDE.md <10ms tick budget) across every SUBSCRIBE_SYMBOLS entry.
// Called from OnTimer, not OnTick: these symbols aren't the chart's own, so
// there is no OnTick to hook for them -- polling the already-cached quote
// (SymbolInfoTick does no network I/O) at the same InpSocketPollMs cadence
// PollSocket already runs at is the cheapest way to notice a change.
void UpdateWatchedSymbolTicks()
{
   int total = ArraySize(g_watchedSymbols);
   for(int i = 0; i < total; i++)
   {
      string symbol = g_watchedSymbols[i].symbol;
      MqlTick tick;
      if(!SymbolInfoTick(symbol, tick))
         continue;
      if(tick.bid == g_watchedSymbols[i].lastBid && tick.ask == g_watchedSymbols[i].lastAsk)
         continue;
      g_watchedSymbols[i].lastBid = tick.bid;
      g_watchedSymbols[i].lastAsk = tick.ask;

      double point = SymbolInfoDouble(symbol, SYMBOL_POINT);
      int spreadPoints = (point > 0) ? (int)MathRound((tick.ask - tick.bid) / point) : 0;
      SendTickUpdate(symbol, tick.bid, tick.ask, spreadPoints);
   }
}

// Phase 4a: same OnTimer cadence as UpdateWatchedSymbolTicks -- each
// analyzer's own Update() is the cheap no-op-most-ticks gate (new M1 bar or
// InpRegimeBroadcastSeconds elapsed), so polling all of them here at
// InpSocketPollMs costs nothing extra on the ticks that don't broadcast.
void UpdateWatchedSymbolRegimes()
{
   for(int i = 0; i < ArraySize(g_watchedRegimeAnalyzers); i++)
      g_watchedRegimeAnalyzers[i].Update();
}

// Phase RISK: fired once by CheckEquityKillSwitch the instant the hard
// equity kill-switch trips. Best-effort -- SendLine no-ops safely if the
// bridge link happens to be down at that exact moment, same as every other
// outbound message here; the EA-side halt (CancelAllPendingOrders/
// CloseAllPositions already having run, and every future EXECUTE_ORDER/
// DEPLOY_STRATEGY_X being rejected) does not depend on this message
// actually being delivered.
void SendEmergencyHalt(string reason, double equity, double peakEquity, double drawdownPercent,
                        int positionsHedged, int positionsClosed)
{
   string payload = StringFormat(
      "{\"reason\":\"%s\",\"equity\":%s,\"peakEquity\":%s,\"drawdownPercent\":%s,\"maxDrawdownPercent\":%s,"
      "\"positionsHedged\":%d,\"positionsClosed\":%d,\"timestamp\":%I64d}",
      JsonEscape(reason), DoubleToString(equity, 2), DoubleToString(peakEquity, 2),
      DoubleToString(drawdownPercent, 2), DoubleToString(g_maxDrawdownPercent, 2),
      positionsHedged, positionsClosed, EpochMillis());
   SendLine(BuildEnvelope("EMERGENCY_HALT", payload));
}

// Confirms the equity kill-switch has been unlatched, in response to a
// RESET_SAFETY_LOCKOUT (see HandleResetSafetyLockout). The app clears its
// Safety Lockout banner only on this message -- never optimistically on
// send -- so a reset that never reached a disconnected EA correctly leaves
// the banner up. The bridge also drops its cached EMERGENCY_HALT for this
// account when it sees this, so the halt stops being replayed to every
// newly connecting client (vps_bridge/src/ws/wsServer.ts).
//
// `peakEquity` here is the freshly re-seeded high-water mark, i.e. current
// equity -- not the pre-halt peak, which is deliberately discarded.
//
// `previousPeakEquity` carries that discarded peak anyway, purely for
// display: the app shows it so a reset after a manual hedge close reads as
// "peak reset from $X to $Y", not just a bare new number with no sense of
// how far the baseline just moved.
void SendSafetyLockoutCleared(double equity, double peakEquity, double previousPeakEquity)
{
   string payload = StringFormat(
      "{\"equity\":%s,\"peakEquity\":%s,\"previousPeakEquity\":%s,\"maxDrawdownPercent\":%s,\"timestamp\":%I64d}",
      DoubleToString(equity, 2), DoubleToString(peakEquity, 2), DoubleToString(previousPeakEquity, 2),
      DoubleToString(g_maxDrawdownPercent, 2), EpochMillis());
   SendLine(BuildEnvelope("SAFETY_LOCKOUT_CLEARED", payload));
}

//+------------------------------------------------------------------+
//| RESET_SAFETY_LOCKOUT handler -- the in-app equivalent of          |
//| restarting the EA, for the equity kill-switch specifically.       |
//|                                                                    |
//| Runs exactly the two lines OnInit does (clear the latch, re-seed   |
//| the high-water mark from *current* equity), so a reset from the    |
//| app and an EA restart leave identical state. The old peak is       |
//| deliberately discarded: keeping it would put equity back below the  |
//| floor immediately and re-trip the guard on the next tick. The      |
//| trade-off is that the next g_maxDrawdownPercent is measured        |
//| from the drawn-down balance -- the app's confirmation dialog spells |
//| this out before sending.                                           |
//|                                                                    |
//| Deliberately idempotent: the confirmation goes out even when the   |
//| latch was already clear, so pressing Reset also clears a *stale*   |
//| cached halt in the bridge/app left behind by an EA that was        |
//| restarted by hand.                                                 |
//+------------------------------------------------------------------+
void HandleResetSafetyLockout()
{
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   bool wasHalted = g_emergencyHalt;
   double previousPeak = g_peakEquity;

   g_emergencyHalt = false;
   g_peakEquity = equity;
   KillSwitchSeedPeakBase(); // KS_BASE_PEAK: min(balance, equity), then closed profit only
   g_baselineDay = KillSwitchServerDay(); // DAY_START: today's base is now the post-reset equity, not re-seeded again until tomorrow
   KillSwitchPersistBaseline();

   double newFloor = g_peakEquity * (1.0 - g_maxDrawdownPercent / 100.0);
   if(wasHalted)
      LogWarn(StringFormat("BridgeEA: SAFETY LOCKOUT RESET - kill-switch unlatched, trading re-enabled. Peak equity re-seeded %.2f -> %.2f; new %.1f%% floor is %.2f.",
                  previousPeak, g_peakEquity, g_maxDrawdownPercent, newFloor));
   else
      LogInfo(StringFormat("BridgeEA: RESET_SAFETY_LOCKOUT - kill-switch was not latched; peak equity re-seeded %.2f -> %.2f (new %.1f%% floor %.2f) and confirmation re-sent to clear any stale banner.",
                  previousPeak, g_peakEquity, g_maxDrawdownPercent, newFloor));

   SendSafetyLockoutCleared(equity, g_peakEquity, previousPeak);
}

// Re-arms the kill-switch after the last FULL Max Lot ladder ends, from the
// equity at this moment -- the same re-seed RESET_SAFETY_LOCKOUT performs.
// Measuring the next floor from the pre-ladder peak would trip at once on the
// loss the trader deliberately took.
void MaxLotRearmKillSwitch()
{
   double previousPeak = g_peakEquity;
   g_peakEquity = AccountInfoDouble(ACCOUNT_EQUITY);
   KillSwitchSeedPeakBase(); // KS_BASE_PEAK: min(balance, equity), then closed profit only
   g_baselineDay = KillSwitchServerDay();
   KillSwitchPersistBaseline();
   LogWarn(StringFormat("BridgeEA: kill-switch re-armed after MaxLot ladder: peak %.2f -> %.2f, %.1f%% floor now %.2f",
               previousPeak, g_peakEquity, g_maxDrawdownPercent, g_peakEquity * (1.0 - g_maxDrawdownPercent / 100.0)));
}

// Heartbeat reply to the bridge's PING (see HandleIncomingMessage and the
// wire-protocol comment at the top of this file).
void SendPong()
{
   SendLine(BuildEnvelope("PONG", "{}"));
}

// The account_id this EA identifies itself with to the bridge: the live
// ACCOUNT_LOGIN, plus InpAccountInstanceLabel when set so multiple EA
// instances attached to different charts on the SAME logged-in account (one
// terminal can only ever be logged into one account) register as distinct
// entries instead of colliding in vps_bridge's active_terminals registry.
// Blank label (the default) reproduces the old unlabeled behavior exactly.
string EaAccountId()
{
   string login = IntegerToString((long)AccountInfoInteger(ACCOUNT_LOGIN));
   return StringLen(InpAccountInstanceLabel) == 0 ? login : login + ":" + InpAccountInstanceLabel;
}

// Initialization handshake (CLAUDE.md "multi-account routing"): the very
// first line sent on a fresh TCP connection, authenticating this EA's
// identity so vps_bridge's active_terminals registry can key routed
// commands/broadcasts by account_id. Deliberately a flat {"action":...}
// object -- not a {"type":...,"payload":...} envelope like every other
// outbound message here -- since it's the pre-registration handshake the
// bridge reads before it knows which terminal this socket belongs to.
void SendInit()
{
   g_connectedAccountLogin = (long)AccountInfoInteger(ACCOUNT_LOGIN);
   string json = StringFormat(
      "{\"action\":\"INIT\",\"account_id\":\"%s\",\"broker\":\"%s\"}",
      JsonEscape(EaAccountId()),
      JsonEscape(TerminalInfoString(TERMINAL_COMPANY)));
   if(SendLine(json))
      LogAlways(StringFormat("BridgeEA: INIT sent to vps_bridge as account_id %s", EaAccountId()));
   else
      LogError(StringFormat("BridgeEA: INIT to vps_bridge failed (account_id %s), err=%d - will retry on reconnect",
                  EaAccountId(), GetLastError()));
}

void SendTickUpdate(string symbol, double bid, double ask, int spreadPoints)
{
   string payload = StringFormat(
      "{\"symbol\":\"%s\",\"bid\":%s,\"ask\":%s,\"spreadPoints\":%d,\"timestamp\":%I64d}",
      JsonEscape(symbol), DoubleToString(bid, 8), DoubleToString(ask, 8), spreadPoints, EpochMillis());
   SendLine(BuildEnvelope("TICK", payload));
}

void SendTradeUpdate(string orderId, long ticket, string status, double price, double volume,
                      string tranche = "", double profit = 0.0, double commission = 0.0, double swap = 0.0, long latencyMs = -1,
                      long tMobileSentMs = -1, long tVpsReceivedMs = -1, long tEaReceivedMs = -1, long tBrokerFilledMs = -1,
                      string reason = "", int retcode = 0)
{
   SendLine(BuildEnvelope("TRADE_UPDATE", BuildTradeUpdateJson(orderId, ticket, status, price, volume, tranche, profit, commission, swap, latencyMs,
                                                                tMobileSentMs, tVpsReceivedMs, tEaReceivedMs, tBrokerFilledMs, reason, retcode)));
}

// A REJECTED TRADE_UPDATE that says why, so the app can show the reason
// instead of a bare "Rejected". `reason` is the operator-facing text (the
// same wording the matching LogError uses), `retcode` the broker's
// TRADE_RETCODE_* when one exists (0 = none, omitted from the wire).
void SendRejectedUpdate(string orderId, string reason, int retcode = 0, double price = 0.0, double volume = 0.0, string tranche = "")
{
   SendTradeUpdate(orderId, 0, "REJECTED", price, volume, tranche, 0.0, 0.0, 0.0, -1, -1, -1, -1, -1, reason, retcode);
}

string BuildTradeUpdateJson(string orderId, long ticket, string status, double price, double volume,
                             string tranche, double profit, double commission, double swap, long latencyMs,
                             long tMobileSentMs = -1, long tVpsReceivedMs = -1, long tEaReceivedMs = -1, long tBrokerFilledMs = -1,
                             string reason = "", int retcode = 0)
{
   string json = StringFormat(
      "{\"orderId\":\"%s\",\"ticket\":%I64d,\"status\":\"%s\",\"price\":%s,\"volume\":%s,\"timestamp\":%I64d",
      JsonEscape(orderId), ticket, status, DoubleToString(price, 8), DoubleToString(volume, 8), EpochMillis());

   if(StringLen(tranche) > 0)
      json += StringFormat(",\"tranche\":\"%s\"", JsonEscape(tranche));
   json += StringFormat(",\"profit\":%s,\"commission\":%s,\"swap\":%s",
                         DoubleToString(profit, 2), DoubleToString(commission, 2), DoubleToString(swap, 2));
   if(latencyMs >= 0)
      json += StringFormat(",\"latencyMs\":%I64d", latencyMs);

   // Phase 7 end-to-end execution trace -- present only on a traceable
   // entry fill (see OnTradeTransaction/SendTrancheAsync). The raw stamps
   // are included whenever known, but executionLatencyMs is deliberately
   // NOT tBrokerFilledMs - tMobileSentMs: tEaReceivedMs/tBrokerFilledMs come
   // from EpochMillis(), which is only second-resolution (MQL5 has no
   // reliable sub-second wall clock), so differencing them against the
   // app's/bridge's millisecond-accurate Date.now() timestamps can be off
   // by up to a second, occasionally even negative. Instead: the
   // millisecond-accurate mobile->bridge hop (both real OS wall clocks)
   // plus this EA's own already-millisecond-accurate submit->fill
   // measurement (latencyMs, GetTickCount-based -- see
   // TakePendingEntryLatency) together cover the same touch-to-fill span
   // without ever differencing against this EA's coarse wall clock.
   if(tMobileSentMs >= 0)
   {
      json += StringFormat(",\"tMobileSentMs\":%I64d", tMobileSentMs);
      if(tVpsReceivedMs >= 0)
         json += StringFormat(",\"tVpsReceivedMs\":%I64d", tVpsReceivedMs);
      if(tEaReceivedMs >= 0)
         json += StringFormat(",\"tEaReceivedMs\":%I64d", tEaReceivedMs);
      if(tBrokerFilledMs >= 0)
         json += StringFormat(",\"tBrokerFilledMs\":%I64d", tBrokerFilledMs);
      if(tVpsReceivedMs >= 0 && latencyMs >= 0)
         json += StringFormat(",\"executionLatencyMs\":%d", (int)((tVpsReceivedMs - tMobileSentMs) + latencyMs));
   }
   // Rejection detail (schema: TRADE_UPDATE.reason maxLength 200, .retcode).
   // Only ever set on REJECTED; omitted when empty/zero so every other
   // status serialises exactly as before.
   if(StringLen(reason) > 0)
      json += StringFormat(",\"reason\":\"%s\"", JsonEscape(StringSubstr(reason, 0, 160)));
   if(retcode != 0)
      json += StringFormat(",\"retcode\":%d", retcode);
   json += "}";
   return json;
}

//+------------------------------------------------------------------+
//| Basket status (floating P&L, costs, breakeven state)              |
//+------------------------------------------------------------------+
void SendBasketStatus()
{
   int totalPositions = PositionsTotal();
   string positionsJson = "";
   int ourCount = 0;
   int    unmanagedCount     = 0;
   bool   unmanagedTruncated = false;
   double unmanagedPnl       = 0;
   // Fed by AccumulateSymbolExposure below, once per position this loop
   // already visits -- see BuildSymbolNetExposureJson (BasketManager.mqh)
   // for what it becomes on the wire.
   SymbolNetExposureAgg exposureAgg[];

   for(int i = 0; i < totalPositions; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      long magic = (long)PositionGetInteger(POSITION_MAGIC);

      // REPORTING and CONTROL are still two separate decisions, and this loop
      // makes only the first one.
      //
      // `isManaged` below answers "did this EA open it" (IsOurMagic) and
      // nothing else -- it is provenance, which never changes. Whether a
      // command may WRITE to the position is the Basket Command Scope's
      // answer, reported once per frame as `basketScope`, and every mutation
      // path -- CloseAllPositions, ScaleOutAll, NukeAll, HandleReverseAll,
      // TimeExitManager, LockAllWinningLegsToBreakeven, HandleClosePosition,
      // HandleModifySlTp, CancelAllPendingOrders -- walks PositionsTotal()
      // itself and applies IsCommandableMagic there. None of them reads this
      // broadcast, so widening what is REPORTED here still cannot widen what
      // any of them TOUCHES. Keep it that way.
      //
      // (UpdateChandelierTrail and GridBreakevenUpdate stay narrower still --
      // they are continuous autonomous writers keyed by our own magic bands,
      // not commands. The equity kill-switch likewise. See their comments.)
      //
      // The ONE documented exception to scope-driven control is RescueCloseHost,
      // which closes a single explicitly-adopted host ticket during
      // RESCUE_CLOSING only, regardless of scope.
      bool managed = IsOurMagic(magic);
      if(!managed)
      {
         if(!InpReportUnmanagedPositions)
            continue;
         if(unmanagedCount >= InpMaxUnmanagedReported)
         {
            // Bounded the same way the pendings loop below bounds itself --
            // an account with hundreds of hand-opened positions must not
            // produce a frame the bridge or app chokes on.
            unmanagedTruncated = true;
            continue;
         }
      }

      string label;
      string orderId = managed ? ResolveOrderIdForMagic(magic, label) : "";
      if(!managed)
         label = "Manual";
      string symbol    = PositionGetString(POSITION_SYMBOL);
      int    digits     = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);

      bool   isBuy        = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
      double volume        = PositionGetDouble(POSITION_VOLUME);
      double floatingPnl = PositionGetDouble(POSITION_PROFIT);
      double swap          = PositionGetDouble(POSITION_SWAP);
      double commission    = GetPositionCommission(ticket);
      // The EFFECTIVE stop / take profit: the EA's virtual level when one is
      // held (VirtualSlTp.mqh), else the broker's, so the bridge's and the
      // app's risk math keeps working on a position the broker holds no
      // stop for. `slVirtual` / `tpVirtual` (appended via rescueSlField) say
      // which field that is.
      double sl              = PositionEffectiveSL(ticket);
      double tp              = PositionEffectiveTP(ticket);
      double openPrice      = PositionGetDouble(POSITION_PRICE_OPEN);
      double currentPrice  = PositionGetDouble(POSITION_PRICE_CURRENT);

      // Folds this leg into its symbol's buy/sell exposure totals --
      // managed and unmanaged alike, since a manually-opened hedge has to
      // count toward "what price makes this symbol flat" the same as one
      // the EA opened. See BuildSymbolNetExposureJson below.
      AccumulateSymbolExposure(exposureAgg, symbol, isBuy, volume, openPrice, swap, commission);

      // The stop distance a Rescue Hedge on THIS position would actually
      // use, so the arm dialog can show it instead of the app guessing.
      //
      // For unmanaged positions always, and for a managed one only when
      // it's an app-opened tranche leg AND InpRescueAdoptOwnTranche is on
      // (RescueCheckAdoptable's own eligibility test, mirrored here rather
      // than re-derived differently) -- those are the only positions the
      // Rescue button is offered on, and there is no reason to spend the
      // ATR read on ones that can never be adopted (grid/Z-VWAP/retired-band/
      // Profit-Cycle legs stay excluded regardless of the flag).
      // Omitted (not zeroed) when ineligible so the app can tell "not
      // applicable" from a real number -- the same reason `sl` is a real
      // value rather than a flag.
      //
      // Computed by the EA rather than mirrored app-side deliberately: this
      // is symbol ATR the app cannot see, and a mirrored copy would drift
      // from what the hedge is really submitted with.
      string rescueSlField = "";
      if(!managed || (IsTrancheMagic(magic) && InpRescueAdoptOwnTranche))
         rescueSlField = StringFormat(",\"rescueSlDistance\":%s",
                                      DoubleToString(RescueDefaultHedgeSlDistance(symbol), digits));
      // Optional trailing fields share this slot: absent = broker-side.
      rescueSlField += VirtualFlagsJson(ticket);

      if(ourCount > 0)
         positionsJson += ",";
      positionsJson += StringFormat(
         "{\"ticket\":%d,\"orderId\":\"%s\",\"tranche\":\"%s\",\"symbol\":\"%s\",\"direction\":\"%s\",\"volume\":%s,\"floatingPnl\":%s,\"swap\":%s,\"commission\":%s,\"sl\":%s,\"tp\":%s,\"openPrice\":%s,\"currentPrice\":%s,\"isManaged\":%s,\"magic\":%d%s}",
         ticket, JsonEscape(orderId), JsonEscape(label), JsonEscape(symbol),
         isBuy ? "BUY" : "SELL", DoubleToString(volume, 2),
         DoubleToString(floatingPnl, 2), DoubleToString(swap, 2), DoubleToString(commission, 2),
         DoubleToString(sl, digits), DoubleToString(tp, digits),
         DoubleToString(openPrice, digits), DoubleToString(currentPrice, digits),
         // `magic` rides along so the app can tell a hand-opened position
         // (magic 0) from one owned by a DIFFERENT EA on the same terminal --
         // both are unmanaged to us, but only the first is safe to adopt.
         managed ? "true" : "false", magic, rescueSlField);
      ourCount++;
      if(!managed)
      {
         unmanagedCount++;
         unmanagedPnl += floatingPnl + swap + commission;
      }
   }

   // Working (pending) orders -- a grid's legs that haven't filled yet.
   // Reported alongside positions rather than on their own broadcast so the
   // app and the bridge's risk engine always see both halves of a grid from
   // the SAME instant: a shared outer stop is priced against open and
   // resting legs together, and two frames on separate cadences could not
   // guarantee they agree.
   bool   pendingTruncated = false;
   string pendingJson      = "";
   int    pendingCount     = 0;
   int    maxPending       = InpMaxGridLevels * 4; // bound the frame, same stance SendMarketWatchSymbols takes
   int    totalOrders      = OrdersTotal();

   for(int i = 0; i < totalOrders; i++)
   {
      ulong ticket = OrderGetTicket(i); // also selects the order for the getters below
      if(ticket == 0)
         continue;
      long magic = (long)OrderGetInteger(ORDER_MAGIC);
      // IsCommandableMagic, not IsOurMagic (4.23): the list is what the app
      // offers per-order cancel/edit on (CANCEL_PENDING_ORDER /
      // MODIFY_PENDING_ORDER), and CANCEL_PENDINGS already sweeps exactly
      // this scope -- so a hand-placed order the trader has put in scope is
      // both listed and editable, and one out of scope is neither.
      if(!IsCommandableMagic(magic))
         continue;

      if(pendingCount >= maxPending)
      {
         pendingTruncated = true;
         break;
      }

      // Only our own magics decode to a deploy/tranche (see IsCommandableMagic's
      // header); anything else is labelled by where it came from, with no orderId.
      string label   = (magic == 0) ? "Manual" : "Foreign";
      string orderId = IsOurMagic(magic) ? ResolveOrderIdForMagic(magic, label) : "";
      string symbol  = OrderGetString(ORDER_SYMBOL);
      int    digits  = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);

      ENUM_ORDER_TYPE orderType = (ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE);
      string typeName = PendingOrderTypeName(orderType);
      if(StringLen(typeName) == 0)
         continue; // a market order caught mid-flight, not something resting -- skip rather than mislabel

      double volume = OrderGetDouble(ORDER_VOLUME_CURRENT);
      double price  = OrderGetDouble(ORDER_PRICE_OPEN);
      double sl     = OrderGetDouble(ORDER_SL);
      double tp     = OrderGetDouble(ORDER_TP);

      if(pendingCount > 0)
         pendingJson += ",";
      pendingJson += StringFormat(
         "{\"ticket\":%d,\"orderId\":\"%s\",\"tranche\":\"%s\",\"symbol\":\"%s\",\"type\":\"%s\",\"direction\":\"%s\",\"volume\":%s,\"price\":%s,\"sl\":%s,\"tp\":%s",
         ticket, JsonEscape(orderId), JsonEscape(label), JsonEscape(symbol),
         typeName, IsBuyOrderType(orderType) ? "BUY" : "SELL",
         DoubleToString(volume, 2), DoubleToString(price, digits),
         DoubleToString(sl, digits), DoubleToString(tp, digits));

      // gridId/level only exist for Strategy X legs -- they're what
      // MODIFY_GRID's legVolumes addresses a leg by, so anything outside
      // that magic band simply omits them.
      if(IsGridMagic(magic))
      {
         int orderGridId, orderLevel;
         ParseGridMagic(magic, orderGridId, orderLevel);
         pendingJson += StringFormat(",\"gridId\":%d,\"level\":%d", orderGridId, orderLevel);
      }

      // Carried for round-trip fidelity, not display: TRADE_ACTION_MODIFY is
      // not a partial update, so anything re-issuing this order has to know
      // them (see ModifyPendingOrderStops).
      pendingJson += StringFormat(",\"typeTime\":\"%s\",\"expiry\":%d",
                                   OrderTimeTypeName((ENUM_ORDER_TYPE_TIME)OrderGetInteger(ORDER_TYPE_TIME)),
                                   (long)OrderGetInteger(ORDER_TIME_EXPIRATION));
      pendingJson += "}";
      pendingCount++;
   }

   // Nothing open AND nothing resting -- no need to spam the wire every
   // frame. The pending half of this test is what makes a fully-unfilled
   // grid visible: before working orders were reported, such a grid had no
   // positions, so this returned early and the app saw nothing at all.
   //
   // But the FIRST time this happens after having something open/pending
   // still needs exactly one frame out: this is the app's only source for
   // its positions list (see android_app's positions_tab.dart, which renders
   // basketStatus.positions directly), and TRADE_UPDATE -- which DOES fire
   // immediately on every close, including a Breakeven Lock SL fill or a
   // manual close in the terminal, via OnTradeTransaction -- is never wired
   // to prune that list app-side. Without one empty frame here, closing the
   // last open position leaves a stale entry on the app indefinitely: not
   // just until the next tick, but until a new position/pending order
   // reopens ourCount>0, because neither a client reconnect nor the bridge's
   // own cache re-syncs positions on its own (BASKET_STATUS isn't replayed
   // on connect). g_basketWasEmpty latches so only the transition sends,
   // not every already-empty frame after it.
   if(ourCount == 0 && pendingCount == 0)
   {
      if(g_basketWasEmpty)
         return;
      g_basketWasEmpty = true;
   }
   else
   {
      g_basketWasEmpty = false;
   }

   // totalFloatingPnl DELIBERATELY stays IsOurMagic-narrow, which is why this
   // reads ComputeOwnedFloatingProfit and NOT the scope-aware
   // ComputeBasketFloatingProfit that the basket features themselves arm on.
   //
   // vps_bridge/src/risk/drawdownGuard.ts blocks every new EXECUTE_ORDER and
   // DEPLOY_STRATEGY_X off this number, and analysis/strategyRecommender.ts
   // reads it too. Folding a hand-opened position's floating loss into it
   // would start refusing the trader's own orders, citing a drawdown that
   // widening basket CONTROL never asked the guard to police. Widening what
   // that guard measures is a risk-policy decision in its own right -- so the
   // widened views go in their own fields (basketScopeFloatingPnl below,
   // unmanagedFloatingPnl/accountFloatingPnl further down) and nothing
   // existing changes meaning.
   double ourFloating = ComputeOwnedFloatingProfit();

   // What the basket features actually arm on right now: Global Basket
   // Breakeven's money threshold, Basket Target and Basket Equity Trail all
   // compare against THIS number, not totalFloatingPnl. At the default scope
   // the two are identical; once the scope widens they diverge, and the app
   // needs to show the one the feature is really using or the trader is left
   // watching a figure that never crosses the threshold they set.
   double basketScopeFloating = ComputeBasketFloatingProfit();

   // Detailed drawdown: per-symbol buy/sell lot split, net-zero breakeven
   // price and the live pre-trip kill-switch cushion. See
   // BuildSymbolNetExposureJson/BuildKillSwitchStatusJson (BasketManager.mqh)
   // for the math -- before this, peak/floor/drawdown% only ever went out
   // AFTER a trip, inside EMERGENCY_HALT.
   double currentEquity = AccountInfoDouble(ACCOUNT_EQUITY);
   string netExposureJson = BuildSymbolNetExposureJson(exposureAgg, g_peakEquity, g_maxDrawdownPercent, currentEquity);
   string killSwitchJson  = BuildKillSwitchStatusJson(g_peakEquity, g_maxDrawdownPercent, currentEquity);

   // Manual Risk Guard's per-group view (ManualRiskGuard.mqh), only while it
   // is enabled -- absent, not empty, when off, so the app can tell "off"
   // apart from "on with nothing hand-opened".
   string manualRiskJson = g_manualRiskEnabled ? ",\"manualRiskGroups\":[" + BuildManualRiskGroupsJson() + "]" : "";
   // Manual TP Guard's per-group view (ManualTpGuard.mqh), same absent-when-
   // off rule. Rides in the same format slot as manualRiskGroups.
   if(g_manualTpEnabled)
      manualRiskJson += ",\"manualTpGroups\":[" + BuildManualTpGroupsJson() + "]";
   // Close on Reversal's per-group view (ReversalGuard.mqh), same rule again.
   if(g_reversalEnabled)
      manualRiskJson += ",\"reversalGroups\":[" + BuildReversalGroupsJson() + "]";

   // Symbol Breakeven Auto-Close: only the CURRENTLY ARMED symbols, same
   // "only what's live now" convention as positions/pendingOrders above --
   // once a symbol fires (one-shot) or is disarmed it drops out of the very
   // next frame rather than lingering as a stale flag. net/buffer are the
   // EA's own LIVE numbers, computed fresh for this broadcast: the app is
   // not guaranteed to have spread/tickValue/tickSize cached for a symbol it
   // isn't actively watching, so mirroring this arithmetic app-side would
   // risk silently wrong or missing distance-to-trigger display for exactly
   // the symbol that matters -- same reasoning as rescueSlDistance's own
   // doc comment (BasketPosition, android_app).
   string symBECloseJson = "";
   int symBECount = g_symBEClose.Count();
   for(int sbi = 0; sbi < symBECount; sbi++)
   {
      if(!g_symBEClose.IsActiveAt(sbi))
         continue;
      string sbSymbol = g_symBEClose.SymbolAt(sbi);
      double sbFlatFloor  = g_symBEClose.FlatFloorAt(sbi);
      double sbSpreadMult = g_symBEClose.SpreadMultAt(sbi);
      double sbPctOfPrice = g_symBEClose.PctOfPriceAt(sbi);
      double sbTarget = g_symBEClose.TargetProfitMoneyAt(sbi);
      double sbNet    = ComputeSymbolFloatingProfit(sbSymbol);
      double sbBuffer = ComputeSymbolCloseBuffer(sbSymbol, sbFlatFloor, sbSpreadMult, sbPctOfPrice);
      double sbEffective = MathMax(sbTarget, sbBuffer);
      if(StringLen(symBECloseJson) > 0)
         symBECloseJson += ",";
      symBECloseJson += StringFormat(
         "{\"symbol\":\"%s\",\"flatFloor\":%s,\"spreadMult\":%s,\"pctOfPrice\":%s,\"targetProfitMoney\":%s,\"net\":%s,\"buffer\":%s,\"effectiveThreshold\":%s}",
         JsonEscape(sbSymbol), DoubleToString(sbFlatFloor, 2), DoubleToString(sbSpreadMult, 2),
         DoubleToString(sbPctOfPrice, 4), DoubleToString(sbTarget, 2), DoubleToString(sbNet, 2),
         DoubleToString(sbBuffer, 2), DoubleToString(sbEffective, 2));
   }

   // Symbol Breakeven SL-Lock: only the CURRENTLY ARMED symbols, same
   // "only what's live now" convention symbolBreakevenClose above follows --
   // but unlike Auto-Close, a symbol whose lock already FIRED stays in this
   // list (locked:true) rather than dropping out, since the position is
   // still open and the lock state is worth showing.
   string symBELockJson = "";
   int symBELockCount = g_symBELock.Count();
   for(int lki = 0; lki < symBELockCount; lki++)
   {
      if(!g_symBELock.IsActiveAt(lki))
         continue;
      string lkSymbol = g_symBELock.SymbolAt(lki);
      double lkThreshold = g_symBELock.ThresholdMoneyAt(lki);
      double lkNet = ComputeSymbolFloatingProfit(lkSymbol);
      if(StringLen(symBELockJson) > 0)
         symBELockJson += ",";
      symBELockJson += StringFormat(
         "{\"symbol\":\"%s\",\"thresholdMoney\":%s,\"net\":%s,\"locked\":%s}",
         JsonEscape(lkSymbol), DoubleToString(lkThreshold, 2), DoubleToString(lkNet, 2),
         g_symBELock.IsLockedAt(lki) ? "true" : "false");
   }

   // Take-Profit Ladder: only the CURRENTLY ARMED (symbol, direction) sides,
   // same "only what's live now" convention symbolBreakevenClose above
   // follows -- a cleared or fully-fired-through ladder simply drops out of
   // the next frame rather than lingering. This is what the app binds its
   // ladder display to instead of local optimistic state (same reasoning as
   // symbolBreakevenClose: an EA restart forgets every standing rule armed
   // before it, and the app needs to be able to tell "still armed" from
   // "the arm was lost").
   string tpLaddersJson = "";
   int tpLadderCount = g_tpLadder.Count();
   for(int tli = 0; tli < tpLadderCount; tli++)
   {
      if(!g_tpLadder.IsActiveAt(tli))
         continue;
      string tlSymbol = g_tpLadder.SymbolAt(tli);
      bool   tlIsBuy  = g_tpLadder.IsBuyAt(tli);
      int    levelCount = g_tpLadder.LevelCountAt(tli);
      string levelsJson = "";
      for(int lj = 0; lj < levelCount; lj++)
      {
         if(StringLen(levelsJson) > 0)
            levelsJson += ",";
         levelsJson += StringFormat(
            "{\"price\":%s,\"percent\":%s,\"fired\":%s}",
            DoubleToString(g_tpLadder.LevelPriceAt(tli, lj), (int)SymbolInfoInteger(tlSymbol, SYMBOL_DIGITS)),
            DoubleToString(g_tpLadder.LevelPercentAt(tli, lj), 1),
            g_tpLadder.LevelFiredAt(tli, lj) ? "true" : "false");
      }
      if(StringLen(tpLaddersJson) > 0)
         tpLaddersJson += ",";
      tpLaddersJson += StringFormat(
         "{\"symbol\":\"%s\",\"direction\":\"%s\",\"levels\":[%s]}",
         JsonEscape(tlSymbol), tlIsBuy ? "BUY" : "SELL", levelsJson);
   }

   string payload = StringFormat(
      "{\"totalFloatingPnl\":%s,\"unmanagedFloatingPnl\":%s,\"accountFloatingPnl\":%s,\"basketScope\":\"%s\",\"basketScopeFloatingPnl\":%s,\"breakevenThresholdMoney\":%s,\"unmanagedCount\":%d,\"unmanagedTruncated\":%s,\"breakevenEnabled\":%s,\"breakevenLocked\":%s,\"breakevenTrailEnabled\":%s,\"breakevenTrailStepPips\":%s,\"breakevenTrailCoverage\":\"%s\",\"positions\":[%s],\"pendingOrders\":[%s],\"pendingTruncated\":%s,\"symbolBreakevenClose\":[%s],\"symbolBreakevenLock\":[%s],\"tpLadders\":[%s],\"netExposure\":[%s],\"killSwitch\":%s%s,\"timestamp\":%I64d}",
      DoubleToString(ourFloating, 2),
      DoubleToString(unmanagedPnl, 2),
      DoubleToString(ourFloating + unmanagedPnl, 2),
      BasketScopeName(),
      DoubleToString(basketScopeFloating, 2),
      DoubleToString(g_globalBEThresholdMoney, 2),
      unmanagedCount,
      unmanagedTruncated ? "true" : "false",
      g_globalBE.IsEnabled() ? "true" : "false",
      g_globalBE.IsLocked() ? "true" : "false",
      g_globalBE.IsTrailEnabled() ? "true" : "false",
      DoubleToString(g_globalBE.TrailStepPips(), 2),
      BETrailCoverageName(g_globalBE.TrailCoverage()),
      positionsJson,
      pendingJson,
      pendingTruncated ? "true" : "false",
      symBECloseJson,
      symBELockJson,
      tpLaddersJson,
      netExposureJson,
      killSwitchJson,
      manualRiskJson,
      EpochMillis());

   SendLine(BuildEnvelope("BASKET_STATUS", payload));
}

//+------------------------------------------------------------------+
//| Wire name for a pending order type, or "" for anything that is    |
//| not a resting order (a market BUY/SELL caught mid-transaction).   |
//+------------------------------------------------------------------+
string PendingOrderTypeName(ENUM_ORDER_TYPE type)
{
   switch(type)
   {
      case ORDER_TYPE_BUY_LIMIT:       return "BUY_LIMIT";
      case ORDER_TYPE_SELL_LIMIT:      return "SELL_LIMIT";
      case ORDER_TYPE_BUY_STOP:        return "BUY_STOP";
      case ORDER_TYPE_SELL_STOP:       return "SELL_STOP";
      case ORDER_TYPE_BUY_STOP_LIMIT:  return "BUY_STOP_LIMIT";
      case ORDER_TYPE_SELL_STOP_LIMIT: return "SELL_STOP_LIMIT";
   }
   return "";
}

//+------------------------------------------------------------------+
//| Whether a pending order type is on the BUY side.                   |
//+------------------------------------------------------------------+
bool IsBuyOrderType(ENUM_ORDER_TYPE type)
{
   return type == ORDER_TYPE_BUY || type == ORDER_TYPE_BUY_LIMIT ||
          type == ORDER_TYPE_BUY_STOP || type == ORDER_TYPE_BUY_STOP_LIMIT;
}

//+------------------------------------------------------------------+
//| Wire name for an order's expiration mode. Reported so a modify     |
//| can re-send it verbatim -- TRADE_ACTION_MODIFY wipes any field it  |
//| isn't given.                                                       |
//+------------------------------------------------------------------+
string OrderTimeTypeName(ENUM_ORDER_TYPE_TIME typeTime)
{
   switch(typeTime)
   {
      case ORDER_TIME_DAY:           return "DAY";
      case ORDER_TIME_SPECIFIED:     return "SPECIFIED";
      case ORDER_TIME_SPECIFIED_DAY: return "SPECIFIED_DAY";
   }
   return "GTC";
}

// Shared by ACCOUNT_INFO's embedded `symbol` block (this EA's own attached
// chart symbol) and SYMBOL_INFO (any symbol a SUBSCRIBE_SYMBOLS named) --
// one place for the field list both the app's SymbolInfo.fromJson and the
// bridge's max-slippage guard (point/digits) key off of.
string BuildSymbolInfoJson(string symbol)
{
   return StringFormat(
      "{\"name\":\"%s\",\"digits\":%d,\"point\":%s,\"tickValue\":%s,\"tickSize\":%s,\"volumeMin\":%s,\"volumeMax\":%s,\"volumeStep\":%s,\"spreadPoints\":%d,\"contractSize\":%s,\"stopsLevelPoints\":%d}",
      JsonEscape(symbol),
      (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS),
      DoubleToString(SymbolInfoDouble(symbol, SYMBOL_POINT), 8),
      DoubleToString(SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE), 8),
      DoubleToString(SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE), 8),
      DoubleToString(SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN), 8),
      DoubleToString(SymbolInfoDouble(symbol, SYMBOL_VOLUME_MAX), 8),
      DoubleToString(SymbolInfoDouble(symbol, SYMBOL_VOLUME_STEP), 8),
      (int)SymbolInfoInteger(symbol, SYMBOL_SPREAD),
      DoubleToString(SymbolInfoDouble(symbol, SYMBOL_TRADE_CONTRACT_SIZE), 8),
      // 4.20: the broker's minimum order-to-stop distance, so the Max Lot
      // ladder keeps its last limit order far enough from the shared stop.
      (int)SymbolInfoInteger(symbol, SYMBOL_TRADE_STOPS_LEVEL));
}

// Multi-Symbol Price Streaming: answers a SUBSCRIBE_SYMBOLS entry with this
// symbol's specs, same shape as ACCOUNT_INFO's `symbol` block. Best-effort,
// same as every other outbound message here.
void SendSymbolInfo(string symbol)
{
   SendLine(BuildEnvelope("SYMBOL_INFO", BuildSymbolInfoJson(symbol)));
}

string BuildAccountInfoJson()
{
   string symbolBlock = BuildSymbolInfoJson(_Symbol);

   return StringFormat(
      "{\"broker\":\"%s\",\"accountId\":\"%s\",\"balance\":%s,\"equity\":%s,\"currency\":\"%s\",\"leverage\":%d,\"server\":\"%s\",\"symbol\":%s,\"marginFree\":%s,\"marginMode\":\"%s\",\"hedgingSupported\":%s,\"marginSoCall\":%s,\"marginSoStopOut\":%s,\"marginSoMode\":\"%s\",\"limitOrders\":%d,\"tradeMode\":\"%s\"}",
      JsonEscape(AccountInfoString(ACCOUNT_COMPANY)),
      JsonEscape(EaAccountId()),
      DoubleToString(AccountInfoDouble(ACCOUNT_BALANCE), 2),
      DoubleToString(AccountInfoDouble(ACCOUNT_EQUITY), 2),
      JsonEscape(AccountInfoString(ACCOUNT_CURRENCY)),
      (int)AccountInfoInteger(ACCOUNT_LEVERAGE),
      JsonEscape(AccountInfoString(ACCOUNT_SERVER)),
      symbolBlock,
      // Phase RISK: ACCOUNT_MARGIN_FREE, consumed by the bridge's Free
      // Margin Ratio guard (vps_bridge/src/risk/gridRiskGuard.ts's
      // checkGridMarginRequirement).
      DoubleToString(AccountInfoDouble(ACCOUNT_MARGIN_FREE), 2),
      // Rescue Hedge gate: the app must know whether this account can hold
      // opposite positions at all before it offers a hedge control, since on
      // a netting/exchange account the same order would close the position
      // rather than hedge it. Both fields, not just the boolean, so the app
      // can explain WHICH mode blocked it.
      AccountMarginModeName(),
      IsHedgingAccount() ? "true" : "false",
      // 4.20: the broker's margin-call / stop-out levels and pending-order
      // cap. The app's Max Lot ladder sizer stops adding orders before the
      // stop-out could close the ladder ahead of its own stop, and never
      // builds more orders than the broker would accept.
      DoubleToString(AccountInfoDouble(ACCOUNT_MARGIN_SO_CALL), 2),
      DoubleToString(AccountInfoDouble(ACCOUNT_MARGIN_SO_SO), 2),
      ((ENUM_ACCOUNT_STOPOUT_MODE)AccountInfoInteger(ACCOUNT_MARGIN_SO_MODE) == ACCOUNT_STOPOUT_MODE_MONEY) ? "MONEY" : "PERCENT",
      (int)AccountInfoInteger(ACCOUNT_LIMIT_ORDERS),
      // 4.23: demo/contest/real, for the app's DEMO/LIVE badge.
      AccountTradeModeName());
}

long EpochMillis()
{
   return (long)TimeGMT() * 1000;
}

//+------------------------------------------------------------------+
//| Minimal JSON helpers (flat objects only - sufficient for our      |
//| own well-known payload shapes; not a general-purpose parser)      |
//+------------------------------------------------------------------+
string JsonEscape(string s)
{
   string r = s;
   StringReplace(r, "\\", "\\\\");
   StringReplace(r, "\"", "\\\"");
   StringReplace(r, "\n", "\\n");
   StringReplace(r, "\r", "\\r");
   StringReplace(r, "\t", "\\t");
   return r;
}

bool JsonExtractString(const string json, const string key, string &out)
{
   string pattern = "\"" + key + "\"";
   int pos = StringFind(json, pattern);
   if(pos < 0)
      return false;
   int colon = StringFind(json, ":", pos + StringLen(pattern));
   if(colon < 0)
      return false;

   int i = colon + 1;
   int len = StringLen(json);
   while(i < len && (StringGetCharacter(json, i) == ' ' || StringGetCharacter(json, i) == '\t'))
      i++;
   if(i >= len || StringGetCharacter(json, i) != '"')
      return false;
   i++; // skip opening quote

   string result = "";
   while(i < len)
   {
      ushort c = StringGetCharacter(json, i);
      if(c == '\\' && i + 1 < len)
      {
         ushort n = StringGetCharacter(json, i + 1);
         switch(n)
         {
            case 'n':  result += "\n"; break;
            case 't':  result += "\t"; break;
            case 'r':  result += "\r"; break;
            case '"':  result += "\""; break;
            case '\\': result += "\\"; break;
            default:   result += ShortToString(n); break;
         }
         i += 2;
         continue;
      }
      if(c == '"')
      {
         out = result;
         return true;
      }
      result += ShortToString(c);
      i++;
   }
   return false;
}

// Flat array of strings only (["A","B"]) -- sufficient for SUBSCRIBE_
// SYMBOLS.symbols, matching this file's "flat shapes only" JSON helper
// scope. Returns true (with out left empty) for a present-but-empty array,
// same "found the field" contract as the scalar Json* helpers below; false
// only when the key or its opening bracket is missing entirely.
bool JsonExtractStringArray(const string json, const string key, string &out[])
{
   ArrayResize(out, 0);

   string pattern = "\"" + key + "\"";
   int pos = StringFind(json, pattern);
   if(pos < 0)
      return false;
   int colon = StringFind(json, ":", pos + StringLen(pattern));
   if(colon < 0)
      return false;

   int i = colon + 1;
   int len = StringLen(json);
   while(i < len && StringGetCharacter(json, i) != '[')
      i++;
   if(i >= len)
      return false;
   i++; // skip '['

   while(i < len)
   {
      ushort c = StringGetCharacter(json, i);
      if(c == ']')
         return true;
      if(c != '"')
      {
         i++;
         continue;
      }
      i++; // skip opening quote
      string value = "";
      while(i < len)
      {
         ushort ch = StringGetCharacter(json, i);
         if(ch == '\\' && i + 1 < len)
         {
            ushort n = StringGetCharacter(json, i + 1);
            switch(n)
            {
               case 'n':  value += "\n"; break;
               case 't':  value += "\t"; break;
               case 'r':  value += "\r"; break;
               case '"':  value += "\""; break;
               case '\\': value += "\\"; break;
               default:   value += ShortToString(n); break;
            }
            i += 2;
            continue;
         }
         if(ch == '"')
         {
            i++;
            break;
         }
         value += ShortToString(ch);
         i++;
      }
      int n = ArraySize(out);
      ArrayResize(out, n + 1);
      out[n] = value;
   }
   return true;
}

// Array of flat objects ([{"level":0,"volume":0.05}, ...]) -- returns each
// element's raw JSON text, so callers re-use the scalar Json* helpers on
// them rather than this needing to know any particular shape. Used for
// MODIFY_GRID.legVolumes.
//
// Stays within this file's "flat shapes only" scope in the sense that
// matters: it tracks brace depth to find element boundaries, but assumes no
// element contains a nested object or a brace inside a string -- neither
// occurs in this protocol, and inventing a general JSON parser here would
// be far more code than every payload combined.
//
// Returns true (with out left empty) for a present-but-empty array, same
// "found the field" contract as JsonExtractStringArray; false only when the
// key or its opening bracket is missing entirely.
bool JsonExtractObjectArray(const string json, const string key, string &out[])
{
   ArrayResize(out, 0);

   string pattern = "\"" + key + "\"";
   int pos = StringFind(json, pattern);
   if(pos < 0)
      return false;
   int colon = StringFind(json, ":", pos + StringLen(pattern));
   if(colon < 0)
      return false;

   int i = colon + 1;
   int len = StringLen(json);
   while(i < len && StringGetCharacter(json, i) != '[')
      i++;
   if(i >= len)
      return false;
   i++; // skip '['

   while(i < len)
   {
      ushort c = StringGetCharacter(json, i);
      if(c == ']')
         return true;
      if(c != '{')
      {
         i++;
         continue;
      }

      int start = i;
      int depth = 0;
      while(i < len)
      {
         ushort ch = StringGetCharacter(json, i);
         if(ch == '{')
            depth++;
         else if(ch == '}')
         {
            depth--;
            if(depth == 0)
            {
               i++;
               break;
            }
         }
         i++;
      }
      if(depth != 0)
         return true; // unterminated element -- keep whatever parsed cleanly

      int n = ArraySize(out);
      ArrayResize(out, n + 1);
      out[n] = StringSubstr(json, start, i - start);
   }
   return true;
}

// Top-level array of plain numbers, e.g. DEPLOY_STRATEGY_X's "lotWeights":
// [50,30,20]. JsonExtractStringArray only collects quoted values, so it
// cannot read one. Returns false when the key is absent, the value is not an
// array, or any element fails to parse as a number -- callers treat a
// partially-read array as no array at all rather than guess at the rest.
bool JsonExtractNumberArray(const string json, const string key, double &out[])
{
   ArrayResize(out, 0);

   string pattern = "\"" + key + "\"";
   int pos = StringFind(json, pattern);
   if(pos < 0)
      return false;
   int colon = StringFind(json, ":", pos + StringLen(pattern));
   if(colon < 0)
      return false;

   int len = StringLen(json);
   int i = colon + 1;
   while(i < len && (StringGetCharacter(json, i) == ' ' || StringGetCharacter(json, i) == '\t'
                     || StringGetCharacter(json, i) == '\n' || StringGetCharacter(json, i) == '\r'))
      i++;
   if(i >= len || StringGetCharacter(json, i) != '[')
      return false;
   int close = StringFind(json, "]", i);
   if(close < 0)
      return false;

   string body = StringSubstr(json, i + 1, close - i - 1);
   StringTrimLeft(body);
   StringTrimRight(body);
   if(StringLen(body) == 0)
      return true; // an empty array is a valid, empty result

   string parts[];
   int count = StringSplit(body, ',', parts);
   if(count <= 0)
      return false;
   ArrayResize(out, count);
   for(int k = 0; k < count; k++)
   {
      string token = parts[k];
      StringTrimLeft(token);
      StringTrimRight(token);
      if(StringLen(token) == 0)
      {
         ArrayResize(out, 0);
         return false;
      }
      // StringToDouble returns 0 for garbage, so check the characters first.
      for(int c = 0; c < StringLen(token); c++)
      {
         ushort ch = StringGetCharacter(token, c);
         bool numeric = (ch >= '0' && ch <= '9') || ch == '.' || ch == '-' || ch == '+' || ch == 'e' || ch == 'E';
         if(!numeric)
         {
            ArrayResize(out, 0);
            return false;
         }
      }
      out[k] = StringToDouble(token);
   }
   return true;
}

bool JsonExtractNumber(const string json, const string key, double &out)
{
   string pattern = "\"" + key + "\"";
   int pos = StringFind(json, pattern);
   if(pos < 0)
      return false;
   int colon = StringFind(json, ":", pos + StringLen(pattern));
   if(colon < 0)
      return false;

   int i = colon + 1;
   int len = StringLen(json);
   while(i < len && (StringGetCharacter(json, i) == ' ' || StringGetCharacter(json, i) == '\t'))
      i++;
   int start = i;
   while(i < len)
   {
      ushort c = StringGetCharacter(json, i);
      if(c == ',' || c == '}' || c == ' ' || c == '\n' || c == '\r' || c == '\t')
         break;
      i++;
   }
   string numStr = StringSubstr(json, start, i - start);
   if(StringLen(numStr) == 0)
      return false;
   out = StringToDouble(numStr);
   return true;
}

bool JsonExtractBool(const string json, const string key, bool &out)
{
   string pattern = "\"" + key + "\"";
   int pos = StringFind(json, pattern);
   if(pos < 0)
      return false;
   int colon = StringFind(json, ":", pos + StringLen(pattern));
   if(colon < 0)
      return false;

   int i = colon + 1;
   int len = StringLen(json);
   while(i < len && (StringGetCharacter(json, i) == ' ' || StringGetCharacter(json, i) == '\t'))
      i++;

   if(i + 4 <= len && StringSubstr(json, i, 4) == "true")
   {
      out = true;
      return true;
   }
   if(i + 5 <= len && StringSubstr(json, i, 5) == "false")
   {
      out = false;
      return true;
   }
   return false;
}

// Extracts the raw substring of a nested {..} object value for `key`,
// respecting brace/string nesting so a payload with its own nested objects
// (none of ours currently have any) would still be sliced correctly.
bool JsonExtractObject(const string json, const string key, string &out)
{
   string pattern = "\"" + key + "\"";
   int pos = StringFind(json, pattern);
   if(pos < 0)
      return false;
   int colon = StringFind(json, ":", pos + StringLen(pattern));
   if(colon < 0)
      return false;

   int i = colon + 1;
   int len = StringLen(json);
   while(i < len && StringGetCharacter(json, i) != '{')
      i++;
   if(i >= len)
      return false;

   int start = i;
   int depth = 0;
   bool inStr = false;
   for(; i < len; i++)
   {
      ushort c = StringGetCharacter(json, i);
      if(inStr)
      {
         if(c == '\\')
         {
            i++;
            continue;
         }
         if(c == '"')
            inStr = false;
         continue;
      }
      if(c == '"')
      {
         inStr = true;
         continue;
      }
      if(c == '{')
         depth++;
      else if(c == '}')
      {
         depth--;
         if(depth == 0)
         {
            out = StringSubstr(json, start, i - start + 1);
            return true;
         }
      }
   }
   return false;
}
//+------------------------------------------------------------------+
