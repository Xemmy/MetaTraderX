//+------------------------------------------------------------------+
//|                                        MtfStructureAnalyzer.mqh   |
//|                                          Trade Manager Ecosystem  |
//+------------------------------------------------------------------+
//
// Multi-Timeframe Structure & POI Engine: builds a structural map of a
// symbol across three timeframes -- a macro corridor, a swing range, and an
// intraday session window -- and locates the Points of Interest between
// them (session sweep extremes, the mid-range equilibrium, and the
// higher-timeframe support/resistance boundaries).
//
// The periodic broadcast (Update(), every InpMtfBroadcastSeconds or new
// entry-TF bar) always reports on the EA's own attached chart symbol -- that
// is what the bridge caches per account and replays to newly connecting
// clients. On-demand runs (RunOnDemand(), driven by the app's
// REQUEST_STRUCTURE_ANALYSIS) can target any symbol the broker carries: the
// trader picks a pair in the Structure Map screen the same way
// SymbolSelectorWidget picks one for an order, and the EA SymbolSelect's it
// into Market Watch before reading its history, exactly like
// HandleSubscribeSymbols already does for tick data. Those on-demand
// readings are relayed live and never cached (see wsServer.ts's
// lastMtfStructureByAccount).
//
// READ-ONLY. This file places no trades and holds no ticket state. It
// contains no OrderSend/OrderSendAsync/PositionClose call and no
// MqlTradeRequest, and nothing it broadcasts is consulted by a risk guard on
// either side of the bridge. That last point is worth stating explicitly,
// because the neighbouring MarketRegimeAnalyzer.mqh *is* consulted -- its
// verdict gates DEPLOY_STRATEGY_X through vps_bridge's
// risk/gridRiskGuard.ts's checkMarketRegimeForGrid -- and a reader working
// by analogy would reasonably assume the same here. It is not so, and
// turning a structural level into a trade gate would change this from an
// advisory read into execution logic.
//
// Consumers:
//   - vps_bridge/src/ws/wsServer.ts's lastMtfStructureByAccount (cache +
//     replay to newly connecting clients)
//   - vps_bridge/src/analysis/structureSnapshot.ts (answers the app's
//     GET_STRUCTURE_SNAPSHOT out of that cache)
//   - the Flutter Structure Map screen
//     (android_app/lib/features/activity/screens/structure_map_screen.dart)
//
// Wire format (EA -> bridge -> app only, never app-originated -- same
// broadcast-only status as TICK/MARKET_REGIME, see
// vps_bridge/src/schemas/types.ts's MtfStructurePayload):
//
//   {"type":"MTF_STRUCTURE","payload":{
//     "symbol":"XAUUSD","preset":"SWING",
//     "macroTf":"D1","swingTf":"H4","entryTf":"M15",
//     "requestId":"","onDemand":false,
//     "macroBias":"RANGE_COMPRESSION","swingBias":"CONSOLIDATION",
//     "entryBias":"SWEEP_REVERT",
//     "macroHigh":N,"macroLow":N,"macroRangePips":N,"macroAtr":N,
//     "swingHigh":N,"swingLow":N,"swingRangePips":N,"swingAtr":N,
//     "asianValid":true,"asianComplete":true,
//     "asianHigh":N,"asianLow":N,"asianRangePips":N,"asianBars":N,
//     "asianStartHourGmt":N,"asianEndHourGmt":N,"serverGmtOffsetMinutes":N,
//     "midPrice":N,"poiCount":N,
//     "pois":[{"kind":"...","timeframe":"M15","price":N,"side":"ABOVE",
//              "distancePips":N,"near":true}],
//     "timestamp":N}}
//
// TIMEFRAME PRESETS. Rather than three free-form timeframe fields, the
// engine offers a closed set of three vetted triplets, so the app can never
// drive the terminal into copying an arbitrary amount of history:
//
//   SWING    -> D1  / H4  / M15   (the default periodic broadcast)
//   INTRADAY -> H4  / M15 / M5
//   SCALP    -> M15 / M5  / M1    ("show me the same read, but on 1m")
//
// MtfResolvePreset below is the single place that mapping lives; the EA, the
// wire and the docs all read it from there so they cannot drift apart.
//
// The compression/consolidation thresholds are preset-invariant on purpose:
// each is a *ratio* of a timeframe's range to that same timeframe's ATR, so
// one multiplier pair serves all three presets without retuning. They ARE
// sensitive to the bar counts, though -- widening InpMtfMacroBars without
// raising InpMtfMacroCompressionAtrMult silently flips every symbol to
// EXPANSION, because a longer window spans more ATRs by construction.
//
// SESSION TIMEZONE -- the highest-risk part of this file. MT5 bar
// timestamps (MqlRates.time, iTime, iBarShift) are in BROKER SERVER time,
// while "the Asian session" is a GMT concept. Broker offsets span GMT+0 to
// GMT+3 and most shift with DST, so no constant can be hardcoded. The
// resolution:
//   1. the offset is recomputed on EVERY evaluation from
//      TimeCurrent() - TimeGMT(), snapped to a quarter hour -- recomputing
//      rather than caching at Init is what lets it survive a DST rollover
//      without an EA restart;
//   2. InpMtfAutoDetectServerOffset=false falls back to the manual
//      InpMtfServerGmtOffsetMinutes;
//   3. the session bounds roll back a day when today's window has not opened
//      yet, without which the London-open read -- the entire point of the
//      sweep POI -- would see a zero-width session every morning;
//   4. the resolved offset is echoed on the wire as serverGmtOffsetMinutes
//      and shown in the app, so a misdetection is visible rather than
//      silently anchoring every session level to the wrong eight hours.
// Under the Strategy Tester TimeGMT() is derived from the simulated server
// clock, so auto-detection degenerates toward 0; set the manual offset there.
//
// CADENCE. Update() is called every OnTick but is cheap on all but a handful
// of them, following MarketRegimeAnalyzer::Update's gate exactly: a
// TimeCurrent() comparison first, an iTime() call only when that hasn't
// elapsed, and real history reads only when a trigger actually fired. The
// anchor is a new entry-timeframe bar or InpMtfBroadcastSeconds, whichever
// comes first. The interval defaults to 300s rather than the regime
// analyzer's 60s because D1/H4 structure does not move minute to minute and
// the CopyRates cost is real.
//
// Relies on helpers already defined in BridgeEA.mq5: SendLine,
// BuildEnvelope, JsonEscape, EpochMillis, EALog, PipSize. MQL5 resolves
// calls across the whole compiled module, so declaration order between this
// file and BridgeEA.mq5 does not matter.
//
#ifndef MTF_STRUCTURE_ANALYZER_MQH
#define MTF_STRUCTURE_ANALYZER_MQH

// Bounds the POI array. Five is exactly what BuildPois emits today; the
// fixed cap exists so the payload can never grow unbounded, mirroring
// BridgeEA.mq5's MARKET_WATCH_SYMBOL_LIMIT.
#define MTF_POI_MAX 5

enum ENUM_MTF_PRESET
{
   MTF_PRESET_SWING,      // Swing: D1 / H4 / M15
   MTF_PRESET_INTRADAY,   // Intraday: H4 / M15 / M5
   MTF_PRESET_SCALP       // Scalp: M15 / M5 / M1
};

input group "=== Multi-Timeframe Structure & POI Engine ==="
input bool   InpMtfEnabled                   = true;              // master switch for the structural map
input ENUM_MTF_PRESET InpMtfDefaultPreset    = MTF_PRESET_SWING;  // preset the periodic broadcast uses
input int    InpMtfMacroBars                 = 20;                // closed macro-TF bars forming the corridor
input int    InpMtfSwingBars                 = 30;                // closed swing-TF bars forming the range
input int    InpMtfAtrPeriod                 = 14;                // ATR period, applied on the macro and swing TFs
input double InpMtfMacroCompressionAtrMult   = 4.0;               // macro range <= this x macro ATR is RANGE_COMPRESSION
input double InpMtfSwingConsolidationAtrMult = 5.0;               // swing range <= this x swing ATR is CONSOLIDATION
input bool   InpMtfAutoDetectServerOffset    = true;              // derive the broker GMT offset from TimeCurrent()-TimeGMT()
input int    InpMtfServerGmtOffsetMinutes    = 120;               // signed manual offset, used when auto-detect is off
input int    InpMtfAsianStartHourGmt         = 0;                 // Asian session open, GMT hour
input int    InpMtfAsianEndHourGmt           = 7;                 // Asian session close, GMT hour (exclusive)
input double InpMtfSweepBufferPips           = 3.0;               // how far beyond the Asian extreme the sweep POI sits
input int    InpMtfSweepLookbackBars         = 8;                 // closed entry-TF bars scanned for a sweep-and-revert
input double InpMtfProximityPips             = 25.0;              // POI within this distance of mid price is flagged "near"
input int    InpMtfBroadcastSeconds          = 300;               // max seconds between periodic MTF_STRUCTURE broadcasts
input int    InpMtfMinManualIntervalSeconds  = 5;                 // minimum gap between on-demand re-runs (tick-budget guard)
input int    InpMtfMaxSessionBars            = 600;               // cap on entry-TF bars read for the session window

enum ENUM_MTF_MACRO_BIAS { MTF_MACRO_UNKNOWN, MTF_MACRO_RANGE_COMPRESSION, MTF_MACRO_EXPANSION };
enum ENUM_MTF_SWING_BIAS { MTF_SWING_UNKNOWN, MTF_SWING_CONSOLIDATION, MTF_SWING_NEUTRAL };
enum ENUM_MTF_ENTRY_BIAS { MTF_ENTRY_UNKNOWN, MTF_ENTRY_NEUTRAL, MTF_ENTRY_SWEEP_REVERT };

enum ENUM_MTF_POI_KIND
{
   MTF_POI_SESSION_SWEEP_HIGH,
   MTF_POI_SESSION_SWEEP_LOW,
   MTF_POI_MID_RANGE_EQUILIBRIUM,
   MTF_POI_HTF_SUPPORT_DEMAND,
   MTF_POI_HTF_RESISTANCE_SUPPLY
};

// Geometric, relative to mid price -- deliberately NOT BUY/SELL. Every other
// payload in this protocol carrying "BUY"/"SELL" is an execution payload
// (EXECUTE_ORDER, DEPLOY_STRATEGY_X), and reusing that vocabulary for an
// advisory level is the easiest way for it to be mistaken for a signal.
enum ENUM_MTF_POI_SIDE { MTF_SIDE_ABOVE, MTF_SIDE_BELOW, MTF_SIDE_AT };

// POD (no string members): MQL5 makes a struct with string fields non-POD,
// which costs ArrayCopy/FileWriteStruct for no benefit here. The wire
// strings come from the MtfXxxToString free functions at broadcast time.
struct MtfPoi
{
   ENUM_MTF_POI_KIND kind;
   ENUM_MTF_POI_SIDE side;
   ENUM_TIMEFRAMES   timeframe;
   double            price;
   double            distancePips;
   // Named isNear rather than `near`, which some C-family compilers treat as
   // a reserved word. The wire field stays "near" -- see BroadcastStructure.
   bool              isNear;
};

struct MtfStructure
{
   ENUM_MTF_PRESET      preset;
   ENUM_TIMEFRAMES      macroTf;
   ENUM_TIMEFRAMES      swingTf;
   ENUM_TIMEFRAMES      entryTf;

   ENUM_MTF_MACRO_BIAS  macroBias;
   ENUM_MTF_SWING_BIAS  swingBias;
   ENUM_MTF_ENTRY_BIAS  entryBias;

   double               macroHigh;
   double               macroLow;
   double               macroRangePips;
   double               macroAtr;

   double               swingHigh;
   double               swingLow;
   double               swingRangePips;
   double               swingAtr;

   bool                 asianValid;
   bool                 asianComplete;
   double               asianHigh;
   double               asianLow;
   double               asianRangePips;
   int                  asianBars;
   int                  serverGmtOffsetMinutes;

   double               midPrice;
   int                  poiCount;
   MtfPoi               pois[MTF_POI_MAX];
};

//+------------------------------------------------------------------+
//| Preset -> timeframe triplet. The single source of this mapping.   |
//+------------------------------------------------------------------+
void MtfResolvePreset(ENUM_MTF_PRESET preset,
                      ENUM_TIMEFRAMES &macroTf,
                      ENUM_TIMEFRAMES &swingTf,
                      ENUM_TIMEFRAMES &entryTf)
{
   if(preset == MTF_PRESET_SCALP)
   {
      macroTf = PERIOD_M15; swingTf = PERIOD_M5;  entryTf = PERIOD_M1;
   }
   else if(preset == MTF_PRESET_INTRADAY)
   {
      macroTf = PERIOD_H4;  swingTf = PERIOD_M15; entryTf = PERIOD_M5;
   }
   else
   {
      macroTf = PERIOD_D1;  swingTf = PERIOD_H4;  entryTf = PERIOD_M15;
   }
}

// Strict allow-list: an unrecognized preset string is rejected rather than
// defaulted, so a malformed request produces a logged no-op instead of
// silently answering about a timeframe nobody asked for.
bool MtfPresetFromString(const string s, ENUM_MTF_PRESET &out)
{
   if(s == "SWING")    { out = MTF_PRESET_SWING;    return true; }
   if(s == "INTRADAY") { out = MTF_PRESET_INTRADAY; return true; }
   if(s == "SCALP")    { out = MTF_PRESET_SCALP;    return true; }
   return false;
}

string MtfPresetToString(ENUM_MTF_PRESET p)
{
   if(p == MTF_PRESET_SCALP)    return "SCALP";
   if(p == MTF_PRESET_INTRADAY) return "INTRADAY";
   return "SWING";
}

// Only the five periods the presets can produce need a name here; anything
// else would mean MtfResolvePreset gained a case without this being updated,
// so "" is the honest answer rather than a guess.
string MtfTimeframeToString(ENUM_TIMEFRAMES tf)
{
   if(tf == PERIOD_D1)  return "D1";
   if(tf == PERIOD_H4)  return "H4";
   if(tf == PERIOD_M15) return "M15";
   if(tf == PERIOD_M5)  return "M5";
   if(tf == PERIOD_M1)  return "M1";
   return "";
}

string MtfMacroBiasToString(ENUM_MTF_MACRO_BIAS b)
{
   if(b == MTF_MACRO_RANGE_COMPRESSION) return "RANGE_COMPRESSION";
   if(b == MTF_MACRO_EXPANSION)         return "EXPANSION";
   return "UNKNOWN";
}

string MtfSwingBiasToString(ENUM_MTF_SWING_BIAS b)
{
   if(b == MTF_SWING_CONSOLIDATION) return "CONSOLIDATION";
   if(b == MTF_SWING_NEUTRAL)       return "NEUTRAL";
   return "UNKNOWN";
}

string MtfEntryBiasToString(ENUM_MTF_ENTRY_BIAS b)
{
   if(b == MTF_ENTRY_SWEEP_REVERT) return "SWEEP_REVERT";
   if(b == MTF_ENTRY_NEUTRAL)      return "NEUTRAL";
   return "UNKNOWN";
}

string MtfPoiKindToString(ENUM_MTF_POI_KIND k)
{
   if(k == MTF_POI_SESSION_SWEEP_HIGH)    return "SESSION_SWEEP_HIGH";
   if(k == MTF_POI_SESSION_SWEEP_LOW)     return "SESSION_SWEEP_LOW";
   if(k == MTF_POI_MID_RANGE_EQUILIBRIUM) return "MID_RANGE_EQUILIBRIUM";
   if(k == MTF_POI_HTF_SUPPORT_DEMAND)    return "HTF_SUPPORT_DEMAND";
   return "HTF_RESISTANCE_SUPPLY";
}

string MtfPoiSideToString(ENUM_MTF_POI_SIDE s)
{
   if(s == MTF_SIDE_ABOVE) return "ABOVE";
   if(s == MTF_SIDE_BELOW) return "BELOW";
   return "AT";
}

//+------------------------------------------------------------------+
//| MtfStructureAnalyzer                                              |
//+------------------------------------------------------------------+
class MtfStructureAnalyzer
{
private:
   string   m_symbol;
   datetime m_lastBarTime;          // entry-TF anchor for the periodic broadcast
   datetime m_lastBroadcastTime;
   datetime m_lastManualRunTime;
   bool     m_ready;
   bool     m_historyWarned;        // one-shot "series still downloading" log

   // Lazily created ATR handles, keyed by (symbol, timeframe). On-demand
   // re-runs can target a symbol other than the chart's own (see
   // RunOnDemand), so the timeframe alone is no longer a unique key -- two
   // symbols sharing a timeframe must not share a handle, or one's ATR
   // would silently answer for the other. At most a handful of distinct
   // pairs accumulate across a session, so this stays tiny and bounded the
   // same way the single-symbol cache did.
   string          m_atrSymbols[];
   ENUM_TIMEFRAMES m_atrTimeframes[];
   int             m_atrHandles[];

public:
   MtfStructureAnalyzer()
   {
      m_symbol            = "";
      m_lastBarTime       = 0;
      m_lastBroadcastTime = 0;
      m_lastManualRunTime = 0;
      m_ready             = false;
      m_historyWarned     = false;
   }

   void Init(string symbol)
   {
      m_symbol = symbol;
      ArrayResize(m_atrSymbols, 0);
      ArrayResize(m_atrTimeframes, 0);
      ArrayResize(m_atrHandles, 0);
      m_lastBarTime   = 0;
      m_historyWarned = false;
      // Left at 0 so the very first tick after attach/reconnect broadcasts
      // immediately -- the app must not have to wait out a whole bar for
      // its first map.
      m_lastBroadcastTime = 0;
      m_lastManualRunTime = 0;
      m_ready             = (symbol != "");

      // Deliberately no CopyRates here. A series the terminal hasn't
      // downloaded yet returns <= 0 and kicks off an async fetch; doing that
      // on OnInit would just log a spurious failure before the first tick
      // has had a chance to succeed.
      if(m_ready && InpMtfEnabled)
         EALog(StringFormat("BridgeEA: MTF Structure engine armed for %s (default preset %s, server/GMT offset %+d min)",
                            symbol, MtfPresetToString(InpMtfDefaultPreset), ResolveServerGmtOffsetMinutes()));
   }

   void Deinit()
   {
      for(int i = 0; i < ArraySize(m_atrHandles); i++)
         if(m_atrHandles[i] != INVALID_HANDLE)
            IndicatorRelease(m_atrHandles[i]);
      ArrayResize(m_atrSymbols, 0);
      ArrayResize(m_atrTimeframes, 0);
      ArrayResize(m_atrHandles, 0);
      m_ready = false;
   }

   // Called every OnTick -- cheap (one TimeCurrent() comparison, then at
   // most one iTime() call) except on the tick a fresh entry-TF candle
   // actually closes or the interval elapses. Same gate as
   // MarketRegimeAnalyzer::Update, only the anchor timeframe and interval
   // input differ. Returns true the tick a broadcast was actually sent.
   bool Update()
   {
      if(!InpMtfEnabled || !m_ready)
         return false;

      ENUM_TIMEFRAMES macroTf, swingTf, entryTf;
      MtfResolvePreset(InpMtfDefaultPreset, macroTf, swingTf, entryTf);

      datetime now = TimeCurrent();
      int intervalSeconds = (InpMtfBroadcastSeconds > 0) ? InpMtfBroadcastSeconds : 300;
      bool intervalElapsed = (m_lastBroadcastTime == 0 || (now - m_lastBroadcastTime) >= intervalSeconds);

      // The interval check is the cheap one, so it gates the iTime() call
      // rather than the other way round: on the overwhelming majority of
      // ticks it's false and there is nothing left to do.
      bool     newBar = false;
      datetime barTime = 0;
      if(!intervalElapsed)
      {
         barTime = iTime(m_symbol, entryTf, 0);
         newBar  = (barTime != 0 && barTime != m_lastBarTime);
      }

      if(!intervalElapsed && !newBar)
         return false;

      MtfStructure s;
      if(!Evaluate(s, m_symbol, InpMtfDefaultPreset))
         return false;

      // Stamped only once a reading was actually produced -- a history
      // series still downloading right after attach leaves both armed so
      // the very next tick retries, instead of consuming this bar/interval
      // and going quiet until the next one.
      m_lastBroadcastTime = now;
      m_lastBarTime       = newBar ? barTime : iTime(m_symbol, entryTf, 0);

      BroadcastStructure(s, m_symbol, "", false);
      return true;
   }

   // On-demand re-run, driven by the app's REQUEST_STRUCTURE_ANALYSIS (see
   // BridgeEA.mq5's dispatch). Read-only like everything else here: it
   // answers with one MTF_STRUCTURE broadcast and nothing more.
   //
   // [symbol] lets the trader inspect any instrument the broker carries, not
   // only the chart this EA is attached to -- the app's picker sends the
   // broker's own spelling verbatim (see SymbolSelectorWidget), same
   // contract EXECUTE_ORDER and SUBSCRIBE_SYMBOLS already rely on. Empty
   // means "the chart's own symbol", matching every caller before this
   // parameter existed. A symbol the terminal doesn't know is rejected via
   // SymbolSelect rather than evaluated against whatever stale/absent data
   // happens to be cached for it -- same stance HandleSubscribeSymbols
   // takes.
   //
   // Deliberately does NOT touch m_lastBroadcastTime/m_lastBarTime. The
   // periodic default-preset broadcast is what the bridge caches and replays
   // to newly connecting clients, and one trader inspecting SCALP -- or a
   // different symbol entirely -- for a moment must not delay or displace
   // that.
   void RunOnDemand(string symbol, ENUM_MTF_PRESET preset, string requestId)
   {
      if(!InpMtfEnabled || !m_ready)
      {
         EALog("BridgeEA: MTF Structure re-run ignored -- engine disabled or not initialized");
         return;
      }

      string target = (StringLen(symbol) == 0) ? m_symbol : symbol;
      if(target != m_symbol && !SymbolSelect(target, true))
      {
         PrintFormat("BridgeEA: MTF Structure re-run rejected -- unknown symbol %s", target);
         return;
      }

      // Rate-limit before touching any history. This request arrives on the
      // socket-poll path, so without the gate a client holding the button
      // down could drive repeated D1 CopyRates calls straight through the
      // EA's tick budget. Shared across every symbol on purpose -- it is a
      // tick-budget guard on the on-demand channel itself, not a per-symbol
      // allowance.
      datetime now = TimeCurrent();
      int minGap = (InpMtfMinManualIntervalSeconds > 0) ? InpMtfMinManualIntervalSeconds : 0;
      if(m_lastManualRunTime != 0 && (now - m_lastManualRunTime) < minGap)
      {
         EALog(StringFormat("BridgeEA: MTF Structure re-run throttled (%d s since last, minimum %d s)",
                            (int)(now - m_lastManualRunTime), minGap));
         return;
      }

      MtfStructure s;
      if(!Evaluate(s, target, preset))
      {
         EALog(StringFormat("BridgeEA: MTF Structure re-run for %s preset %s produced no reading (history may still be downloading)",
                            target, MtfPresetToString(preset)));
         return;
      }

      m_lastManualRunTime = now;
      BroadcastStructure(s, target, requestId, true);
   }

   // Exposed independently of the new-bar gate so a caller (or a future
   // unit-style harness) can pull a reading on demand for any preset.
   // [symbol] must already be known to the terminal (RunOnDemand's
   // SymbolSelect, or m_symbol which Init already verified).
   bool Evaluate(MtfStructure &out, string symbol, ENUM_MTF_PRESET preset)
   {
      if(!m_ready)
         return false;

      out.preset = preset;
      MtfResolvePreset(preset, out.macroTf, out.swingTf, out.entryTf);

      double macroLastClose, swingLastClose;
      if(!CopyCorridor(symbol, out.macroTf, InpMtfMacroBars, out.macroHigh, out.macroLow, macroLastClose))
         return false;
      if(!CopyCorridor(symbol, out.swingTf, InpMtfSwingBars, out.swingHigh, out.swingLow, swingLastClose))
         return false;

      if(!ReadAtr(symbol, out.macroTf, out.macroAtr))
         return false;
      if(!ReadAtr(symbol, out.swingTf, out.swingAtr))
         return false;

      double pip = PipSize(symbol);
      if(pip <= 0)
         return false;

      out.macroRangePips = (out.macroHigh - out.macroLow) / pip;
      out.swingRangePips = (out.swingHigh - out.swingLow) / pip;

      // Ratio tests, hence preset-invariant -- see this file's header.
      out.macroBias = (out.macroAtr > 0)
                      ? (((out.macroHigh - out.macroLow) <= InpMtfMacroCompressionAtrMult * out.macroAtr)
                         ? MTF_MACRO_RANGE_COMPRESSION : MTF_MACRO_EXPANSION)
                      : MTF_MACRO_UNKNOWN;
      out.swingBias = (out.swingAtr > 0)
                      ? (((out.swingHigh - out.swingLow) <= InpMtfSwingConsolidationAtrMult * out.swingAtr)
                         ? MTF_SWING_CONSOLIDATION : MTF_SWING_NEUTRAL)
                      : MTF_SWING_UNKNOWN;

      datetime sessionStart, sessionEnd;
      out.serverGmtOffsetMinutes = ResolveServerGmtOffsetMinutes();
      ResolveAsianSession(out.serverGmtOffsetMinutes, sessionStart, sessionEnd);
      out.asianComplete = (TimeCurrent() >= sessionEnd);

      out.asianValid = ScanSessionExtremes(symbol, out.entryTf, sessionStart, sessionEnd,
                                           out.asianHigh, out.asianLow, out.asianBars);
      out.asianRangePips = out.asianValid ? (out.asianHigh - out.asianLow) / pip : 0.0;

      // No trustworthy session window means no session verdict and no sweep
      // levels -- the app renders the absence rather than a price of 0.
      double sweepBuffer = InpMtfSweepBufferPips * pip;
      out.entryBias = out.asianValid
                      ? (DetectSweepRevert(symbol, out.entryTf, out.asianHigh, out.asianLow, sweepBuffer)
                         ? MTF_ENTRY_SWEEP_REVERT : MTF_ENTRY_NEUTRAL)
                      : MTF_ENTRY_UNKNOWN;

      double bid = SymbolInfoDouble(symbol, SYMBOL_BID);
      double ask = SymbolInfoDouble(symbol, SYMBOL_ASK);
      if(bid <= 0 || ask <= 0)
         return false;
      out.midPrice = (bid + ask) / 2.0;

      BuildPois(out, pip, sweepBuffer);
      return true;
   }

private:
   //--- history -------------------------------------------------------------

   // One CopyRates and a single pass beats four iHighest/iLowest/iHigh/iLow
   // calls when three quantities come out of the same window. start=1 skips
   // the still-forming bar: a partial candle would make the corridor jitter
   // on every tick.
   bool CopyCorridor(string symbol, ENUM_TIMEFRAMES tf, int bars, double &highOut, double &lowOut, double &lastCloseOut)
   {
      if(bars < 2)
         bars = 2;

      MqlRates rates[];
      ArraySetAsSeries(rates, true);
      int copied = CopyRates(symbol, tf, 1, bars, rates);
      if(copied < bars)
      {
         WarnHistoryOnce(symbol, tf, copied);
         return false;
      }

      // Re-arm the one-shot warning: the series is healthy again, so a
      // later stall (symbol removed from Market Watch, history purged)
      // should be reported rather than swallowed by a latch set hours ago.
      // Scoped to the chart's own symbol -- an on-demand run against a
      // different symbol has no business touching this latch.
      if(symbol == m_symbol)
         m_historyWarned = false;

      highOut = rates[0].high;
      lowOut  = rates[0].low;
      for(int i = 1; i < copied; i++)
      {
         if(rates[i].high > highOut) highOut = rates[i].high;
         if(rates[i].low  < lowOut)  lowOut  = rates[i].low;
      }
      lastCloseOut = rates[0].close;
      return (highOut > lowOut);
   }

   bool ReadAtr(string symbol, ENUM_TIMEFRAMES tf, double &atrOut)
   {
      int handle = GetOrCreateAtrHandle(symbol, tf);
      if(handle == INVALID_HANDLE)
         return false;

      double buf[];
      ArraySetAsSeries(buf, true);
      if(CopyBuffer(handle, 0, 0, 1, buf) <= 0)
         return false;

      atrOut = buf[0];
      return true;
   }

   int GetOrCreateAtrHandle(string symbol, ENUM_TIMEFRAMES tf)
   {
      for(int i = 0; i < ArraySize(m_atrTimeframes); i++)
         if(m_atrTimeframes[i] == tf && m_atrSymbols[i] == symbol)
            return m_atrHandles[i];

      int handle = iATR(symbol, tf, InpMtfAtrPeriod);
      if(handle == INVALID_HANDLE)
      {
         PrintFormat("MtfStructureAnalyzer: iATR handle creation failed for %s %s, err=%d",
                     symbol, MtfTimeframeToString(tf), GetLastError());
         return INVALID_HANDLE;
      }

      int n = ArraySize(m_atrTimeframes);
      ArrayResize(m_atrSymbols, n + 1);
      ArrayResize(m_atrTimeframes, n + 1);
      ArrayResize(m_atrHandles, n + 1);
      m_atrSymbols[n]    = symbol;
      m_atrTimeframes[n] = tf;
      m_atrHandles[n]    = handle;
      return handle;
   }

   // Logged once per attach for the chart's own symbol, same as before --
   // rather than per tick, a symbol whose D1 series hasn't been downloaded
   // yet would otherwise fill the Experts tab while the terminal fetches it
   // in the background. An on-demand run against a DIFFERENT symbol logs
   // every time instead: it is already rate-limited to at most one attempt
   // per InpMtfMinManualIntervalSeconds, and a trader who just picked that
   // symbol is actively waiting on the answer, not watching a background
   // stream.
   void WarnHistoryOnce(string symbol, ENUM_TIMEFRAMES tf, int copied)
   {
      bool chartSymbol = (symbol == m_symbol);
      if(chartSymbol)
      {
         if(m_historyWarned)
            return;
         m_historyWarned = true;
      }
      EALog(StringFormat("BridgeEA: MTF Structure waiting on %s %s history (copied %d, err=%d) -- will retry",
                         symbol, MtfTimeframeToString(tf), copied, GetLastError()));
   }

   //--- session -------------------------------------------------------------

   // See the header's SESSION TIMEZONE block. Recomputed per evaluation, not
   // cached, so a DST rollover is picked up without an EA restart.
   int ResolveServerGmtOffsetMinutes()
   {
      if(!InpMtfAutoDetectServerOffset)
         return InpMtfServerGmtOffsetMinutes;

      datetime server = TimeCurrent();
      datetime gmt    = TimeGMT();
      if(server <= 0 || gmt <= 0)
         return InpMtfServerGmtOffsetMinutes;

      // Snapped to a quarter hour: TimeCurrent() is the last tick's stamp,
      // so the raw difference carries a few seconds of jitter that would
      // otherwise show up as a churning offset on the wire.
      double minutes = (double)(server - gmt) / 60.0;
      return (int)(MathRound(minutes / 15.0) * 15);
   }

   void ResolveAsianSession(int offsetMinutes, datetime &startOut, datetime &endOut)
   {
      MqlDateTime dt;
      TimeToStruct(TimeCurrent(), dt);
      dt.hour = 0;
      dt.min  = 0;
      dt.sec  = 0;
      datetime serverMidnight = StructToTime(dt);

      // Arithmetic done in `long`, not by casting the shift to datetime: a
      // west-of-GMT broker makes the shift negative, and casting a negative
      // value straight to datetime would wrap it into the far future.
      long shiftStart = (long)InpMtfAsianStartHourGmt * 3600 + (long)offsetMinutes * 60;
      long shiftEnd   = (long)InpMtfAsianEndHourGmt   * 3600 + (long)offsetMinutes * 60;
      startOut = (datetime)((long)serverMidnight + shiftStart);
      endOut   = (datetime)((long)serverMidnight + shiftEnd);

      // Without this the London-open read -- the entire point of the sweep
      // POI -- would see a zero-width session every morning.
      if(TimeCurrent() < startOut)
      {
         startOut -= 86400;
         endOut   -= 86400;
      }
   }

   // Returns false when the window produced too few bars to trust: a symbol
   // that doesn't trade during Asia, a holiday, or a thin Sunday open. The
   // minimum scales with the timeframe rather than being a flat bar count,
   // or an M1 session with a few gaps would sail past a threshold calibrated
   // for M15.
   bool ScanSessionExtremes(string symbol, ENUM_TIMEFRAMES tf, datetime start, datetime end,
                            double &highOut, double &lowOut, int &barsOut)
   {
      highOut = 0.0;
      lowOut  = 0.0;
      barsOut = 0;

      if(end <= start)
         return false;

      int startShift = iBarShift(symbol, tf, start, false);
      int endShift   = iBarShift(symbol, tf, end,   false);
      if(startShift < 0 || endShift < 0 || startShift < endShift)
         return false;

      int count = startShift - endShift + 1;
      if(count <= 0)
         return false;
      if(count > InpMtfMaxSessionBars)
         count = InpMtfMaxSessionBars;

      MqlRates rates[];
      ArraySetAsSeries(rates, true);
      int copied = CopyRates(symbol, tf, endShift, count, rates);
      if(copied <= 0)
         return false;

      highOut = rates[0].high;
      lowOut  = rates[0].low;
      for(int i = 1; i < copied; i++)
      {
         if(rates[i].high > highOut) highOut = rates[i].high;
         if(rates[i].low  < lowOut)  lowOut  = rates[i].low;
      }
      barsOut = copied;

      int expected = ExpectedSessionBars(tf);
      int minimum  = (int)MathMax(4, MathRound(expected * 0.5));
      return (copied >= minimum && highOut > lowOut);
   }

   int ExpectedSessionBars(ENUM_TIMEFRAMES tf)
   {
      int windowMinutes = (InpMtfAsianEndHourGmt - InpMtfAsianStartHourGmt) * 60;
      if(windowMinutes <= 0)
         windowMinutes += 24 * 60;

      int tfMinutes = PeriodSeconds(tf) / 60;
      if(tfMinutes <= 0)
         return 4;
      return windowMinutes / tfMinutes;
   }

   // A sweep is only a sweep once price has come back: some bar in the
   // lookback pierced the buffered extreme, and a LATER bar closed back
   // inside the session range. Requiring the revert to follow the pierce is
   // what separates an exhaustion tell from an ordinary breakout.
   bool DetectSweepRevert(string symbol, ENUM_TIMEFRAMES tf, double asianHigh, double asianLow, double buffer)
   {
      int bars = (InpMtfSweepLookbackBars > 1) ? InpMtfSweepLookbackBars : 2;

      MqlRates rates[];
      ArraySetAsSeries(rates, true);
      int copied = CopyRates(symbol, tf, 1, bars, rates);
      if(copied <= 1)
         return false;

      // rates[] is series-ordered (index 0 newest), so walking from the
      // oldest bar forward means "later" is a decreasing index.
      for(int i = copied - 1; i >= 1; i--)
      {
         bool pierced = (rates[i].high > asianHigh + buffer) || (rates[i].low < asianLow - buffer);
         if(!pierced)
            continue;

         for(int j = i - 1; j >= 0; j--)
            if(rates[j].close <= asianHigh && rates[j].close >= asianLow)
               return true;
      }
      return false;
   }

   //--- points of interest --------------------------------------------------

   void BuildPois(MtfStructure &s, double pip, double sweepBuffer)
   {
      s.poiCount = 0;

      // Both sweep levels are suppressed outright when the session window
      // couldn't be trusted, rather than emitted against a zero extreme.
      if(s.asianValid)
      {
         AddPoi(s, MTF_POI_SESSION_SWEEP_HIGH, s.entryTf, s.asianHigh + sweepBuffer, pip);
         AddPoi(s, MTF_POI_SESSION_SWEEP_LOW,  s.entryTf, s.asianLow  - sweepBuffer, pip);
      }

      // The equilibrium is measured across the UNION of the macro and swing
      // corridors, not the macro one alone: the swing range can poke outside
      // its parent when a fresh leg is forming, and a midpoint that ignored
      // that would sit off-centre from the structure actually in play.
      double unionHigh = MathMax(s.macroHigh, s.swingHigh);
      double unionLow  = MathMin(s.macroLow,  s.swingLow);
      AddPoi(s, MTF_POI_MID_RANGE_EQUILIBRIUM, s.swingTf, (unionHigh + unionLow) / 2.0, pip);
      AddPoi(s, MTF_POI_HTF_SUPPORT_DEMAND,    s.macroTf, unionLow,  pip);
      AddPoi(s, MTF_POI_HTF_RESISTANCE_SUPPLY, s.macroTf, unionHigh, pip);
   }

   void AddPoi(MtfStructure &s, ENUM_MTF_POI_KIND kind, ENUM_TIMEFRAMES tf, double price, double pip)
   {
      if(s.poiCount >= MTF_POI_MAX || price <= 0)
         return;

      int i = s.poiCount;
      s.pois[i].kind         = kind;
      s.pois[i].timeframe    = tf;
      s.pois[i].price        = price;
      s.pois[i].distancePips = MathAbs(price - s.midPrice) / pip;
      s.pois[i].isNear       = (s.pois[i].distancePips <= InpMtfProximityPips);

      if(price > s.midPrice)      s.pois[i].side = MTF_SIDE_ABOVE;
      else if(price < s.midPrice) s.pois[i].side = MTF_SIDE_BELOW;
      else                        s.pois[i].side = MTF_SIDE_AT;

      s.poiCount = i + 1;
   }

   //--- wire ----------------------------------------------------------------

   void BroadcastStructure(const MtfStructure &s, string symbol, string requestId, bool onDemand)
   {
      int digits = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);

      string pois = "[";
      for(int i = 0; i < s.poiCount; i++)
      {
         if(i > 0)
            pois += ",";
         pois += StringFormat("{\"kind\":\"%s\",\"timeframe\":\"%s\",\"price\":%s,\"side\":\"%s\",\"distancePips\":%s,\"near\":%s}",
                              MtfPoiKindToString(s.pois[i].kind),
                              MtfTimeframeToString(s.pois[i].timeframe),
                              DoubleToString(s.pois[i].price, digits),
                              MtfPoiSideToString(s.pois[i].side),
                              DoubleToString(s.pois[i].distancePips, 1),
                              s.pois[i].isNear ? "true" : "false");
      }
      pois += "]";

      string payload = StringFormat(
         "{\"symbol\":\"%s\",\"preset\":\"%s\",\"macroTf\":\"%s\",\"swingTf\":\"%s\",\"entryTf\":\"%s\","
         "\"requestId\":\"%s\",\"onDemand\":%s,"
         "\"macroBias\":\"%s\",\"swingBias\":\"%s\",\"entryBias\":\"%s\","
         "\"macroHigh\":%s,\"macroLow\":%s,\"macroRangePips\":%s,\"macroAtr\":%s,"
         "\"swingHigh\":%s,\"swingLow\":%s,\"swingRangePips\":%s,\"swingAtr\":%s,"
         "\"asianValid\":%s,\"asianComplete\":%s,"
         "\"asianHigh\":%s,\"asianLow\":%s,\"asianRangePips\":%s,\"asianBars\":%d,"
         "\"asianStartHourGmt\":%d,\"asianEndHourGmt\":%d,\"serverGmtOffsetMinutes\":%d,"
         "\"midPrice\":%s,\"poiCount\":%d,\"pois\":%s,\"timestamp\":%d}",
         JsonEscape(symbol), MtfPresetToString(s.preset),
         MtfTimeframeToString(s.macroTf), MtfTimeframeToString(s.swingTf), MtfTimeframeToString(s.entryTf),
         JsonEscape(requestId), onDemand ? "true" : "false",
         MtfMacroBiasToString(s.macroBias), MtfSwingBiasToString(s.swingBias), MtfEntryBiasToString(s.entryBias),
         DoubleToString(s.macroHigh, digits), DoubleToString(s.macroLow, digits),
         DoubleToString(s.macroRangePips, 1), DoubleToString(s.macroAtr, digits),
         DoubleToString(s.swingHigh, digits), DoubleToString(s.swingLow, digits),
         DoubleToString(s.swingRangePips, 1), DoubleToString(s.swingAtr, digits),
         s.asianValid ? "true" : "false", s.asianComplete ? "true" : "false",
         DoubleToString(s.asianHigh, digits), DoubleToString(s.asianLow, digits),
         DoubleToString(s.asianRangePips, 1), s.asianBars,
         InpMtfAsianStartHourGmt, InpMtfAsianEndHourGmt, s.serverGmtOffsetMinutes,
         DoubleToString(s.midPrice, digits), s.poiCount, pois, EpochMillis());

      SendLine(BuildEnvelope("MTF_STRUCTURE", payload));
      EALog(StringFormat("BridgeEA: MTF Structure %s [%s %s/%s/%s] -> %s / %s / %s, %d POI(s), Asian %s (%d bars), offset %+d min%s",
                         symbol, MtfPresetToString(s.preset),
                         MtfTimeframeToString(s.macroTf), MtfTimeframeToString(s.swingTf), MtfTimeframeToString(s.entryTf),
                         MtfMacroBiasToString(s.macroBias), MtfSwingBiasToString(s.swingBias), MtfEntryBiasToString(s.entryBias),
                         s.poiCount, s.asianValid ? "valid" : "unavailable", s.asianBars,
                         s.serverGmtOffsetMinutes, onDemand ? " (on demand)" : ""));
   }
};

#endif // MTF_STRUCTURE_ANALYZER_MQH
