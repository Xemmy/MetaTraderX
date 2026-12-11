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
// INDICATOR CONFLUENCE LAYER (entry timeframe only). Alongside the
// structural map, the engine also computes a session VWAP with standard
// deviation bands, 9/21 EMA trend status, and Stochastic RSI(14,3,3) --
// entirely on entryTf -- and combines the three into a directional read
// (BULLISH/BEARISH/NEUTRAL + confidence) with ATR-multiple entry
// zone/stop-loss/take-profit levels. This genuinely IS a suggested trade
// idea, unlike the geometric POIs above -- say so plainly rather than
// hiding it behind "advisory". What does NOT change: this is still a
// number for the trader's own judgment, not an order. No OrderSend call
// exists in this file, nothing here is consulted by a risk guard, and
// SL/TP are broadcast VALUES, never a working order's price -- the trader
// places any resulting trade by hand, the same as with every POI above.
//
// No true CVD/order-flow reading is included: MT5 exposes tick-volume
// (trade count) and close direction only, never real bid/ask aggressor
// volume, and an estimate dressed up as real order flow would be worse
// than omitting it.
//
// FAIR VALUE GAPS (since 4.50). Independently of the preset triplet, the
// engine scans a fixed ladder of timeframes (InpMtfFvgTimeframes, default
// M5/M15/H1/H4/D1) for three-candle fair value gaps and reports, per
// timeframe, the nearest UNFILLED gap above price, the nearest below, and
// the one price is sitting inside (if any). A bullish gap is a third
// candle whose low is above the first candle's high; a bearish gap is a
// third candle whose high is below the first candle's low. Gaps are only
// ever formed by closed candles, but fills are tracked through the forming
// bar: every later wick into a gap shrinks the reported remainder
// (top/bottom are what is still unfilled, filledPercent how much of the
// original height has been traded into), and a wick through its far edge
// removes it. Gaps smaller than InpMtfFvgMinSizeAtrMult x that timeframe's
// ATR are ignored as noise. Same advisory stance as the POIs: geometric
// ABOVE/BELOW/AT, never BUY/SELL, and nothing here is a trade gate. A
// timeframe whose history or ATR is not readable yet is left out of
// fvgTimeframes rather than reported as "no gaps", so the app can tell
// "scanned, nothing open" from "not scanned".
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
//     "vwap":N,"vwapUpperBand1":N,"vwapLowerBand1":N,
//     "vwapUpperBand2":N,"vwapLowerBand2":N,
//     "ema9":N,"ema21":N,"trendStatus":"BULLISH_CROSSOVER",
//     "entryAtr":N,"stochK":N,"stochD":N,"stochZone":"NEUTRAL",
//     "directionalBias":"BULLISH","confidence":"MEDIUM",
//     "entryZoneLow":N,"entryZoneHigh":N,
//     "stopLoss":N,"takeProfit1":N,"takeProfit2":N,
//     "invalidationNote":"...",
//     "fvgLookbackBars":N,"fvgTimeframes":["M5","M15","H1","H4","D1"],
//     "fvgs":[{"timeframe":"H1","direction":"BULLISH","top":N,"bottom":N,
//              "side":"BELOW","distancePips":N,"sizePips":N,
//              "filledPercent":N,"ageBars":N,"near":false}],
//     "timestamp":N}}
//
//   The three fvg* fields are omitted entirely when InpMtfFvgEnabled is off.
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
// Relies on helpers already defined in BridgeEA.mq5: SendLine, BridgeLinkUp,
// BuildEnvelope, JsonEscape, EpochMillis, LogDebug/LogInfo/LogWarn/LogError, PipSize. MQL5 resolves
// calls across the whole compiled module, so declaration order between this
// file and BridgeEA.mq5 does not matter.
//
#ifndef MTF_STRUCTURE_ANALYZER_MQH
#define MTF_STRUCTURE_ANALYZER_MQH

// Bounds the POI array. Five is exactly what BuildPois emits today; the
// fixed cap exists so the payload can never grow unbounded, mirroring
// BridgeEA.mq5's MARKET_WATCH_SYMBOL_LIMIT.
#define MTF_POI_MAX 5

// Fair value gaps: at most MTF_FVG_TF_MAX timeframes are scanned, and each
// reports at most three gaps (nearest above, nearest below, the one price
// is inside), so the list can never exceed MTF_FVG_MAX entries.
#define MTF_FVG_TF_MAX 6
#define MTF_FVG_MAX    18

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
input int    InpMtfMaxSessionBars            = 600;               // cap on entry-TF bars read for the session window, also the VWAP day-session cap

input group "=== Structure Map: Indicator Confluence (entry TF) ==="
input int    InpMtfEmaFastPeriod             = 9;                 // fast EMA period
input int    InpMtfEmaSlowPeriod             = 21;                // slow EMA period
input double InpMtfEmaCompressionAtrMult     = 0.15;               // |EMA9-EMA21| <= this x entry ATR reads as COMPRESSION
input double InpMtfVwapBandMult1             = 1.0;                // inner VWAP band, in session stdev
input double InpMtfVwapBandMult2             = 2.0;                // outer VWAP band, in session stdev
input int    InpMtfStochRsiPeriod            = 14;                // RSI period feeding the stochastic normalization
input int    InpMtfStochKSmooth              = 3;                 // %K smoothing (SMA periods)
input int    InpMtfStochDSmooth              = 3;                 // %D smoothing (SMA of %K, periods)
input double InpMtfStochOverbought           = 80.0;               // %K/%D at or above this reads OVERBOUGHT
input double InpMtfStochOversold             = 20.0;               // %K/%D at or below this reads OVERSOLD
input double InpMtfSlAtrMult                 = 1.5;                // stop-loss distance, entry-TF ATR multiples
input double InpMtfTpAtrMult                 = 3.0;                // first take-profit distance, entry-TF ATR multiples (second target is 2x this)
input double InpMtfEntryZoneAtrMult          = 0.25;               // entry zone half-width, entry-TF ATR multiples

input group "=== Structure Map: Fair Value Gaps ==="
input bool   InpMtfFvgEnabled                = true;               // report the nearest unfilled fair value gaps per timeframe
input string InpMtfFvgTimeframes             = "M5,M15,H1,H4,D1";  // comma-separated: M1,M5,M15,M30,H1,H4,D1,W1 (at most 6)
input int    InpMtfFvgLookbackBars           = 200;                // closed bars scanned per timeframe (clamped 10-1000)
input double InpMtfFvgMinSizeAtrMult         = 0.10;               // ignore gaps shorter than this x that timeframe's ATR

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

// Whether EMA9/EMA21 just crossed, or are pinched together (COMPRESSION,
// ratio-tested against entry ATR the same way macro/swing bias are), or
// neither (NEUTRAL -- separated, no fresh cross this bar).
enum ENUM_MTF_TREND_STATUS
{
   MTF_TREND_UNKNOWN,
   MTF_TREND_BULLISH_CROSSOVER,
   MTF_TREND_BEARISH_CROSSOVER,
   MTF_TREND_COMPRESSION,
   MTF_TREND_NEUTRAL
};

enum ENUM_MTF_STOCH_ZONE { MTF_STOCH_UNKNOWN, MTF_STOCH_OVERBOUGHT, MTF_STOCH_OVERSOLD, MTF_STOCH_NEUTRAL };

// This IS a suggested trade direction, unlike every other bias in this file
// -- see the header's "INDICATOR CONFLUENCE LAYER" note on why that is fine
// to broadcast (advisory, never executed) but not fine to hide behind
// vaguer wording.
enum ENUM_MTF_DIRECTIONAL_BIAS { MTF_DIRECTION_UNKNOWN, MTF_DIRECTION_BULLISH, MTF_DIRECTION_BEARISH, MTF_DIRECTION_NEUTRAL };

// HIGH: VWAP position, EMA trend and StochRSI all agree. MEDIUM: two of
// three. LOW: the NEUTRAL case -- no working majority, or the layers
// actively disagree.
enum ENUM_MTF_CONFIDENCE { MTF_CONFIDENCE_LOW, MTF_CONFIDENCE_MEDIUM, MTF_CONFIDENCE_HIGH };

// Which way the displacement candle moved when the gap formed. Standard
// fair-value-gap vocabulary; it describes the past candle, not a trade --
// the gap's position relative to price is carried separately, as the same
// geometric ABOVE/BELOW/AT side the POIs use.
enum ENUM_MTF_FVG_DIRECTION { MTF_FVG_BULLISH, MTF_FVG_BEARISH };

// POD like MtfPoi. top/bottom are the still-unfilled remainder, not the
// original gap: see the header's FAIR VALUE GAPS note.
struct MtfFvg
{
   ENUM_TIMEFRAMES        timeframe;
   ENUM_MTF_FVG_DIRECTION direction;
   ENUM_MTF_POI_SIDE      side;
   double                 top;
   double                 bottom;
   double                 distancePips;   // mid price to the nearest edge; 0 when price is inside
   double                 sizePips;       // height of the unfilled remainder
   double                 filledPercent;  // share of the original height already traded into
   int                    ageBars;        // bars back to the gap's displacement (middle) candle; 0 is the forming bar
   bool                   isNear;         // within InpMtfProximityPips, like a POI
};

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

   // --- Indicator Confluence Layer (entry TF) -- see header note ---------
   double               vwap;
   double               vwapUpperBand1;
   double               vwapLowerBand1;
   double               vwapUpperBand2;
   double               vwapLowerBand2;

   double               ema9;
   double               ema21;
   ENUM_MTF_TREND_STATUS trendStatus;

   double               entryAtr;

   double               stochK;
   double               stochD;
   ENUM_MTF_STOCH_ZONE  stochZone;

   ENUM_MTF_DIRECTIONAL_BIAS directionalBias;
   ENUM_MTF_CONFIDENCE       confidence;

   // 0 on every field below means "no setup" (directionalBias is NEUTRAL) --
   // same "0 means unset" convention pending orders' sl/tp already use, not
   // a real price at zero.
   double               entryZoneLow;
   double               entryZoneHigh;
   double               stopLoss;
   double               takeProfit1;
   double               takeProfit2;
   string               invalidationNote;

   // --- Fair value gaps -- see header note ---------------------------------
   // fvgTfs lists the timeframes actually scanned for this reading. A
   // configured timeframe missing from it had too little history to scan,
   // which is not the same as "scanned, nothing open" -- the app shows the
   // two differently.
   int                  fvgTfCount;
   ENUM_TIMEFRAMES      fvgTfs[MTF_FVG_TF_MAX];
   int                  fvgCount;
   MtfFvg               fvgs[MTF_FVG_MAX];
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

// Only the periods the presets and the fair value gap ladder can produce
// need a name here (MtfTimeframeFromString below is the FVG allow-list);
// anything else would mean one of them gained a case without this being
// updated, so "" is the honest answer rather than a guess.
string MtfTimeframeToString(ENUM_TIMEFRAMES tf)
{
   if(tf == PERIOD_W1)  return "W1";
   if(tf == PERIOD_D1)  return "D1";
   if(tf == PERIOD_H4)  return "H4";
   if(tf == PERIOD_H1)  return "H1";
   if(tf == PERIOD_M30) return "M30";
   if(tf == PERIOD_M15) return "M15";
   if(tf == PERIOD_M5)  return "M5";
   if(tf == PERIOD_M1)  return "M1";
   return "";
}

// Strict allow-list for InpMtfFvgTimeframes, same stance as
// MtfPresetFromString: an unknown name is skipped (and logged once at Init)
// rather than guessed at. MN1 is deliberately absent -- a monthly candle
// spans weeks of trading, and the trader-typed input must not be able to
// drive the terminal into copying years of history.
bool MtfTimeframeFromString(const string s, ENUM_TIMEFRAMES &out)
{
   if(s == "M1")  { out = PERIOD_M1;  return true; }
   if(s == "M5")  { out = PERIOD_M5;  return true; }
   if(s == "M15") { out = PERIOD_M15; return true; }
   if(s == "M30") { out = PERIOD_M30; return true; }
   if(s == "H1")  { out = PERIOD_H1;  return true; }
   if(s == "H4")  { out = PERIOD_H4;  return true; }
   if(s == "D1")  { out = PERIOD_D1;  return true; }
   if(s == "W1")  { out = PERIOD_W1;  return true; }
   return false;
}

string MtfFvgDirectionToString(ENUM_MTF_FVG_DIRECTION d)
{
   if(d == MTF_FVG_BEARISH) return "BEARISH";
   return "BULLISH";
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

string MtfTrendStatusToString(ENUM_MTF_TREND_STATUS t)
{
   if(t == MTF_TREND_BULLISH_CROSSOVER) return "BULLISH_CROSSOVER";
   if(t == MTF_TREND_BEARISH_CROSSOVER) return "BEARISH_CROSSOVER";
   if(t == MTF_TREND_COMPRESSION)       return "COMPRESSION";
   if(t == MTF_TREND_NEUTRAL)           return "NEUTRAL";
   return "UNKNOWN";
}

string MtfStochZoneToString(ENUM_MTF_STOCH_ZONE z)
{
   if(z == MTF_STOCH_OVERBOUGHT) return "OVERBOUGHT";
   if(z == MTF_STOCH_OVERSOLD)   return "OVERSOLD";
   if(z == MTF_STOCH_NEUTRAL)    return "NEUTRAL";
   return "UNKNOWN";
}

string MtfDirectionalBiasToString(ENUM_MTF_DIRECTIONAL_BIAS b)
{
   if(b == MTF_DIRECTION_BULLISH) return "BULLISH";
   if(b == MTF_DIRECTION_BEARISH) return "BEARISH";
   if(b == MTF_DIRECTION_NEUTRAL) return "NEUTRAL";
   return "UNKNOWN";
}

string MtfConfidenceToString(ENUM_MTF_CONFIDENCE c)
{
   if(c == MTF_CONFIDENCE_HIGH)   return "HIGH";
   if(c == MTF_CONFIDENCE_MEDIUM) return "MEDIUM";
   return "LOW";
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

   // Same lazy (symbol, timeframe, period) cache, one for iMA (shared by
   // EMA9/EMA21 -- period is part of the key) and one for iRSI.
   string          m_maSymbols[];
   ENUM_TIMEFRAMES m_maTimeframes[];
   int             m_maPeriods[];
   int             m_maHandles[];

   string          m_rsiSymbols[];
   ENUM_TIMEFRAMES m_rsiTimeframes[];
   int             m_rsiPeriods[];
   int             m_rsiHandles[];

   // Parsed once from InpMtfFvgTimeframes at Init (an input cannot change
   // without a re-init), deduplicated and sorted shortest period first.
   ENUM_TIMEFRAMES m_fvgTfs[MTF_FVG_TF_MAX];
   int             m_fvgTfCount;

public:
   MtfStructureAnalyzer()
   {
      m_symbol            = "";
      m_lastBarTime       = 0;
      m_lastBroadcastTime = 0;
      m_lastManualRunTime = 0;
      m_ready             = false;
      m_historyWarned     = false;
      m_fvgTfCount        = 0;
   }

   void Init(string symbol)
   {
      m_symbol = symbol;
      ArrayResize(m_atrSymbols, 0);
      ArrayResize(m_atrTimeframes, 0);
      ArrayResize(m_atrHandles, 0);
      ArrayResize(m_maSymbols, 0);
      ArrayResize(m_maTimeframes, 0);
      ArrayResize(m_maPeriods, 0);
      ArrayResize(m_maHandles, 0);
      ArrayResize(m_rsiSymbols, 0);
      ArrayResize(m_rsiTimeframes, 0);
      ArrayResize(m_rsiPeriods, 0);
      ArrayResize(m_rsiHandles, 0);
      m_lastBarTime   = 0;
      m_historyWarned = false;
      // Left at 0 so the very first tick after attach/reconnect broadcasts
      // immediately -- the app must not have to wait out a whole bar for
      // its first map.
      m_lastBroadcastTime = 0;
      m_lastManualRunTime = 0;
      m_ready             = (symbol != "");

      m_fvgTfCount = 0;
      if(InpMtfEnabled && InpMtfFvgEnabled)
         ParseFvgTimeframes();

      // Deliberately no CopyRates here. A series the terminal hasn't
      // downloaded yet returns <= 0 and kicks off an async fetch; doing that
      // on OnInit would just log a spurious failure before the first tick
      // has had a chance to succeed.
      if(m_ready && InpMtfEnabled)
         LogDebug(StringFormat("BridgeEA: MTF Structure engine armed for %s (default preset %s, server/GMT offset %+d min)",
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

      for(int i = 0; i < ArraySize(m_maHandles); i++)
         if(m_maHandles[i] != INVALID_HANDLE)
            IndicatorRelease(m_maHandles[i]);
      ArrayResize(m_maSymbols, 0);
      ArrayResize(m_maTimeframes, 0);
      ArrayResize(m_maPeriods, 0);
      ArrayResize(m_maHandles, 0);

      for(int i = 0; i < ArraySize(m_rsiHandles); i++)
         if(m_rsiHandles[i] != INVALID_HANDLE)
            IndicatorRelease(m_rsiHandles[i]);
      ArrayResize(m_rsiSymbols, 0);
      ArrayResize(m_rsiTimeframes, 0);
      ArrayResize(m_rsiPeriods, 0);
      ArrayResize(m_rsiHandles, 0);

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

      // No link to the bridge: stay armed instead of evaluating (D1 CopyRates
      // on every tick) and consuming this bar/interval on a frame that
      // cannot be delivered. The reconnect path re-arms via ForceBroadcastNext.
      if(!BridgeLinkUp())
         return false;

      MtfStructure s;
      if(!Evaluate(s, m_symbol, InpMtfDefaultPreset))
         return false;

      // Stamped only once the reading was actually produced AND sent -- a
      // history series still downloading right after attach, or a socket
      // write that failed, leaves both armed so the very next tick retries,
      // instead of consuming this bar/interval and going quiet until the
      // next one.
      if(!BroadcastStructure(s, m_symbol, "", false))
         return false;

      m_lastBroadcastTime = now;
      m_lastBarTime       = newBar ? barTime : iTime(m_symbol, entryTf, 0);
      return true;
   }

   // The bridge drops its cached MTF_STRUCTURE the moment the EA's socket
   // closes, so after a reconnect the app would otherwise see an empty map
   // until the next interval/new bar. Re-arms the periodic gate so the very
   // next Update() broadcasts.
   void ForceBroadcastNext()
   {
      m_lastBroadcastTime = 0;
      m_lastBarTime       = 0;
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
      string target = (StringLen(symbol) == 0) ? m_symbol : symbol;

      if(!InpMtfEnabled || !m_ready)
      {
         LogDebug("BridgeEA: MTF Structure re-run ignored -- engine disabled or not initialized");
         SendStructureError(requestId, target, preset, "DISABLED",
                            "Structure engine is disabled or not initialized", 0);
         return;
      }

      if(target != m_symbol && !SymbolSelect(target, true))
      {
         LogError(StringFormat("BridgeEA: MTF Structure re-run rejected -- unknown symbol %s", target));
         SendStructureError(requestId, target, preset, "UNKNOWN_SYMBOL",
                            StringFormat("Symbol %s is not available in the terminal", target), 0);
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
         int retryAfter = minGap - (int)(now - m_lastManualRunTime);
         LogDebug(StringFormat("BridgeEA: MTF Structure re-run throttled (%d s since last, minimum %d s)",
                            (int)(now - m_lastManualRunTime), minGap));
         SendStructureError(requestId, target, preset, "THROTTLED",
                            "Re-run requested too soon", retryAfter);
         return;
      }

      // Stamped before Evaluate, not after: a run that finds no history
      // still spent the CopyRates calls, and stamping only on success left
      // repeated failures completely unthrottled.
      m_lastManualRunTime = now;

      MtfStructure s;
      if(!Evaluate(s, target, preset))
      {
         LogDebug(StringFormat("BridgeEA: MTF Structure re-run for %s preset %s produced no reading (history may still be downloading)",
                            target, MtfPresetToString(preset)));
         SendStructureError(requestId, target, preset, "NO_HISTORY",
                            StringFormat("No price history available yet for %s", target), 0);
         return;
      }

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
      // Local MtfStructure values are not zero-initialized, and BuildFvgs
      // only runs once every check below has passed.
      out.fvgTfCount = 0;
      out.fvgCount   = 0;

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

      // Indicator Confluence Layer -- entry TF only, see header note. Fails
      // the whole reading closed on any missing input, the same stance
      // every check above this line already takes: a partial/zero
      // confluence read is worse than none.
      if(!ReadAtr(symbol, out.entryTf, out.entryAtr) || out.entryAtr <= 0)
         return false;
      if(!ComputeVwap(symbol, out.entryTf, out))
         return false;
      if(!ComputeEma(symbol, out.entryTf, out))
         return false;
      if(!ComputeStochRsi(symbol, out.entryTf, out))
         return false;
      ComputeDirectionalBias(out, symbol);

      // Last, and unlike everything above it never fails the reading: the
      // gaps are an extra layer on a map that already stands on its own.
      // Running it only after the confluence layer succeeded also means no
      // history is copied for a reading that would not be sent anyway.
      BuildFvgs(out, symbol, pip);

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
         LogError(StringFormat("MtfStructureAnalyzer: iATR handle creation failed for %s %s, err=%d",
                     symbol, MtfTimeframeToString(tf), GetLastError()));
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
      LogDebug(StringFormat("BridgeEA: MTF Structure waiting on %s %s history (copied %d, err=%d) -- will retry",
                         symbol, MtfTimeframeToString(tf), copied, GetLastError()));
   }

   //--- indicator confluence (entry TF) --------------------------------------

   datetime ResolveSessionDayStart()
   {
      return DayStart(TimeCurrent());
   }

   // Session VWAP: volume-weighted from the current server day's open
   // through the still-forming bar (index 0) -- unlike the closed-bar
   // corridor/EMA/RSI reads above, a live VWAP is defined as cumulative to
   // NOW, so the forming bar's partial volume belongs in the sum.
   // `tick_volume` (trade count), not `real_volume` -- most FX/CFD symbols
   // report zero real volume, and tick count is the standard proxy every
   // retail platform's VWAP already uses.
   bool ComputeVwap(string symbol, ENUM_TIMEFRAMES tf, MtfStructure &out)
   {
      datetime dayStart = ResolveSessionDayStart();
      int shift = iBarShift(symbol, tf, dayStart, false);
      if(shift < 0)
         return false;

      int count = shift + 1;
      if(count < 2)
         return false;
      if(count > InpMtfMaxSessionBars)
         count = InpMtfMaxSessionBars;

      MqlRates rates[];
      ArraySetAsSeries(rates, true);
      int copied = CopyRates(symbol, tf, 0, count, rates);
      if(copied < 2)
         return false;

      double sumPV = 0.0;
      double sumV  = 0.0;
      for(int i = 0; i < copied; i++)
      {
         double typical = (rates[i].high + rates[i].low + rates[i].close) / 3.0;
         double volume  = (double)rates[i].tick_volume;
         sumPV += typical * volume;
         sumV  += volume;
      }
      if(sumV <= 0)
         return false;

      double vwap = sumPV / sumV;

      double sumVarPV = 0.0;
      for(int i = 0; i < copied; i++)
      {
         double typical = (rates[i].high + rates[i].low + rates[i].close) / 3.0;
         double volume  = (double)rates[i].tick_volume;
         double diff    = typical - vwap;
         sumVarPV += volume * diff * diff;
      }
      double stdev = MathSqrt(sumVarPV / sumV);

      out.vwap           = vwap;
      out.vwapUpperBand1 = vwap + InpMtfVwapBandMult1 * stdev;
      out.vwapLowerBand1 = vwap - InpMtfVwapBandMult1 * stdev;
      out.vwapUpperBand2 = vwap + InpMtfVwapBandMult2 * stdev;
      out.vwapLowerBand2 = vwap - InpMtfVwapBandMult2 * stdev;
      return true;
   }

   int GetOrCreateMaHandle(string symbol, ENUM_TIMEFRAMES tf, int period)
   {
      for(int i = 0; i < ArraySize(m_maTimeframes); i++)
         if(m_maTimeframes[i] == tf && m_maPeriods[i] == period && m_maSymbols[i] == symbol)
            return m_maHandles[i];

      int handle = iMA(symbol, tf, period, 0, MODE_EMA, PRICE_CLOSE);
      if(handle == INVALID_HANDLE)
      {
         LogError(StringFormat("MtfStructureAnalyzer: iMA handle creation failed for %s %s period %d, err=%d",
                     symbol, MtfTimeframeToString(tf), period, GetLastError()));
         return INVALID_HANDLE;
      }

      int n = ArraySize(m_maTimeframes);
      ArrayResize(m_maSymbols, n + 1);
      ArrayResize(m_maTimeframes, n + 1);
      ArrayResize(m_maPeriods, n + 1);
      ArrayResize(m_maHandles, n + 1);
      m_maSymbols[n]    = symbol;
      m_maTimeframes[n] = tf;
      m_maPeriods[n]    = period;
      m_maHandles[n]    = handle;
      return handle;
   }

   // Closed-bar EMA9/EMA21 (shift 1, like CopyCorridor) -- a stable read for
   // bias, not one that jitters on every tick of the forming bar. Reads the
   // PREVIOUS closed bar's pair too, to detect a genuine crossover (the
   // relationship flipped this bar) rather than just "9 is above 21".
   bool ComputeEma(string symbol, ENUM_TIMEFRAMES tf, MtfStructure &out)
   {
      int fastHandle = GetOrCreateMaHandle(symbol, tf, InpMtfEmaFastPeriod);
      int slowHandle = GetOrCreateMaHandle(symbol, tf, InpMtfEmaSlowPeriod);
      if(fastHandle == INVALID_HANDLE || slowHandle == INVALID_HANDLE)
         return false;

      double fastBuf[], slowBuf[];
      ArraySetAsSeries(fastBuf, true);
      ArraySetAsSeries(slowBuf, true);
      if(CopyBuffer(fastHandle, 0, 1, 2, fastBuf) < 2)
         return false;
      if(CopyBuffer(slowHandle, 0, 1, 2, slowBuf) < 2)
         return false;

      out.ema9  = fastBuf[0];
      out.ema21 = slowBuf[0];

      bool nowAbove = fastBuf[0] > slowBuf[0];
      bool wasAbove = fastBuf[1] > slowBuf[1];
      bool nowBelow = fastBuf[0] < slowBuf[0];
      bool wasBelow = fastBuf[1] < slowBuf[1];

      if(nowAbove && !wasAbove)
         out.trendStatus = MTF_TREND_BULLISH_CROSSOVER;
      else if(nowBelow && !wasBelow)
         out.trendStatus = MTF_TREND_BEARISH_CROSSOVER;
      else if(out.entryAtr > 0 && MathAbs(out.ema9 - out.ema21) <= InpMtfEmaCompressionAtrMult * out.entryAtr)
         out.trendStatus = MTF_TREND_COMPRESSION;
      else
         out.trendStatus = MTF_TREND_NEUTRAL;

      return true;
   }

   int GetOrCreateRsiHandle(string symbol, ENUM_TIMEFRAMES tf, int period)
   {
      for(int i = 0; i < ArraySize(m_rsiTimeframes); i++)
         if(m_rsiTimeframes[i] == tf && m_rsiPeriods[i] == period && m_rsiSymbols[i] == symbol)
            return m_rsiHandles[i];

      int handle = iRSI(symbol, tf, period, PRICE_CLOSE);
      if(handle == INVALID_HANDLE)
      {
         LogError(StringFormat("MtfStructureAnalyzer: iRSI handle creation failed for %s %s period %d, err=%d",
                     symbol, MtfTimeframeToString(tf), period, GetLastError()));
         return INVALID_HANDLE;
      }

      int n = ArraySize(m_rsiTimeframes);
      ArrayResize(m_rsiSymbols, n + 1);
      ArrayResize(m_rsiTimeframes, n + 1);
      ArrayResize(m_rsiPeriods, n + 1);
      ArrayResize(m_rsiHandles, n + 1);
      m_rsiSymbols[n]    = symbol;
      m_rsiTimeframes[n] = tf;
      m_rsiPeriods[n]    = period;
      m_rsiHandles[n]    = handle;
      return handle;
   }

   // Stochastic RSI(period, kSmooth, dSmooth). MQL5 has no built-in StochRSI
   // -- this runs RSI (iRSI) back through the same min/max normalization a
   // price stochastic uses, then SMA-smooths twice (%K, then %D off %K), all
   // on closed bars (shift 1), same reasoning as ComputeEma.
   //
   // Needs kSmooth+dSmooth-1 raw-stochastic values to produce today's %D,
   // and each raw value needs `period` RSI values behind it -- so this reads
   // period+kSmooth+dSmooth-1 closed RSI values in one CopyBuffer call.
   bool ComputeStochRsi(string symbol, ENUM_TIMEFRAMES tf, MtfStructure &out)
   {
      int period  = (InpMtfStochRsiPeriod > 1) ? InpMtfStochRsiPeriod : 14;
      int kSmooth = (InpMtfStochKSmooth   > 0) ? InpMtfStochKSmooth   : 3;
      int dSmooth = (InpMtfStochDSmooth   > 0) ? InpMtfStochDSmooth   : 3;

      int handle = GetOrCreateRsiHandle(symbol, tf, period);
      if(handle == INVALID_HANDLE)
         return false;

      int rawCount = kSmooth + dSmooth - 1;
      int rsiCount = period + rawCount - 1;

      double rsiBuf[];
      ArraySetAsSeries(rsiBuf, true);
      if(CopyBuffer(handle, 0, 1, rsiCount, rsiBuf) < rsiCount)
         return false;

      double raw[];
      ArrayResize(raw, rawCount);
      for(int i = 0; i < rawCount; i++)
      {
         double hi = rsiBuf[i];
         double lo = rsiBuf[i];
         for(int j = i; j < i + period; j++)
         {
            if(rsiBuf[j] > hi) hi = rsiBuf[j];
            if(rsiBuf[j] < lo) lo = rsiBuf[j];
         }
         raw[i] = (hi > lo) ? (rsiBuf[i] - lo) / (hi - lo) * 100.0 : 50.0;
      }

      double kVals[];
      ArrayResize(kVals, dSmooth);
      for(int i = 0; i < dSmooth; i++)
      {
         double sum = 0.0;
         for(int j = i; j < i + kSmooth; j++)
            sum += raw[j];
         kVals[i] = sum / kSmooth;
      }

      double dSum = 0.0;
      for(int i = 0; i < dSmooth; i++)
         dSum += kVals[i];

      out.stochK = kVals[0];
      out.stochD = dSum / dSmooth;

      if(out.stochK >= InpMtfStochOverbought || out.stochD >= InpMtfStochOverbought)
         out.stochZone = MTF_STOCH_OVERBOUGHT;
      else if(out.stochK <= InpMtfStochOversold || out.stochD <= InpMtfStochOversold)
         out.stochZone = MTF_STOCH_OVERSOLD;
      else
         out.stochZone = MTF_STOCH_NEUTRAL;

      return true;
   }

   // Combines VWAP position, EMA trend and StochRSI zone+momentum into a
   // suggested direction, confidence, and ATR-sized levels -- display data
   // only, see the header's "INDICATOR CONFLUENCE LAYER" note. Runs only
   // after every input above already succeeded, so there is no UNKNOWN
   // branch to reach here: each vote is a real reading, never absent.
   void ComputeDirectionalBias(MtfStructure &out, string symbol)
   {
      int vwapVote = 0;
      if(out.midPrice > out.vwap)      vwapVote = 1;
      else if(out.midPrice < out.vwap) vwapVote = -1;

      int emaVote = 0;
      if(out.trendStatus == MTF_TREND_BULLISH_CROSSOVER) emaVote = 1;
      else if(out.trendStatus == MTF_TREND_BEARISH_CROSSOVER) emaVote = -1;
      else if(out.trendStatus == MTF_TREND_NEUTRAL)
         emaVote = (out.ema9 > out.ema21) ? 1 : (out.ema9 < out.ema21 ? -1 : 0);
      // COMPRESSION casts no vote -- the EMAs are pinched together, not
      // pointing anywhere.

      int stochVote = 0;
      if(out.stochZone == MTF_STOCH_OVERSOLD && out.stochK > out.stochD)        stochVote = 1;
      else if(out.stochZone == MTF_STOCH_OVERBOUGHT && out.stochK < out.stochD) stochVote = -1;

      int bullish = (vwapVote > 0 ? 1 : 0) + (emaVote > 0 ? 1 : 0) + (stochVote > 0 ? 1 : 0);
      int bearish = (vwapVote < 0 ? 1 : 0) + (emaVote < 0 ? 1 : 0) + (stochVote < 0 ? 1 : 0);

      if(bullish >= 2 && bearish == 0)
      {
         out.directionalBias = MTF_DIRECTION_BULLISH;
         out.confidence = (bullish == 3) ? MTF_CONFIDENCE_HIGH : MTF_CONFIDENCE_MEDIUM;
      }
      else if(bearish >= 2 && bullish == 0)
      {
         out.directionalBias = MTF_DIRECTION_BEARISH;
         out.confidence = (bearish == 3) ? MTF_CONFIDENCE_HIGH : MTF_CONFIDENCE_MEDIUM;
      }
      else
      {
         out.directionalBias = MTF_DIRECTION_NEUTRAL;
         out.confidence = MTF_CONFIDENCE_LOW;
      }

      int digits = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);

      if(out.directionalBias == MTF_DIRECTION_BULLISH)
      {
         out.entryZoneLow    = out.midPrice - InpMtfEntryZoneAtrMult * out.entryAtr;
         out.entryZoneHigh   = out.midPrice;
         out.stopLoss         = out.midPrice - InpMtfSlAtrMult * out.entryAtr;
         out.takeProfit1      = out.midPrice + InpMtfTpAtrMult * out.entryAtr;
         out.takeProfit2      = out.midPrice + InpMtfTpAtrMult * 2.0 * out.entryAtr;
         out.invalidationNote = StringFormat(
            "Invalidated on a close back below VWAP (%s) or the %d EMA crossing back below the %d EMA.",
            DoubleToString(out.vwap, digits), InpMtfEmaFastPeriod, InpMtfEmaSlowPeriod);
      }
      else if(out.directionalBias == MTF_DIRECTION_BEARISH)
      {
         out.entryZoneLow    = out.midPrice;
         out.entryZoneHigh   = out.midPrice + InpMtfEntryZoneAtrMult * out.entryAtr;
         out.stopLoss         = out.midPrice + InpMtfSlAtrMult * out.entryAtr;
         out.takeProfit1      = out.midPrice - InpMtfTpAtrMult * out.entryAtr;
         out.takeProfit2      = out.midPrice - InpMtfTpAtrMult * 2.0 * out.entryAtr;
         out.invalidationNote = StringFormat(
            "Invalidated on a close back above VWAP (%s) or the %d EMA crossing back above the %d EMA.",
            DoubleToString(out.vwap, digits), InpMtfEmaFastPeriod, InpMtfEmaSlowPeriod);
      }
      else
      {
         out.entryZoneLow    = 0.0;
         out.entryZoneHigh   = 0.0;
         out.stopLoss         = 0.0;
         out.takeProfit1      = 0.0;
         out.takeProfit2      = 0.0;
         out.invalidationNote = "";
      }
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
      datetime serverMidnight = ResolveSessionDayStart();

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

   //--- fair value gaps -----------------------------------------------------

   void ParseFvgTimeframes()
   {
      m_fvgTfCount = 0;

      string parts[];
      int n = StringSplit(InpMtfFvgTimeframes, ',', parts);
      for(int i = 0; i < n; i++)
      {
         string name = parts[i];
         StringTrimLeft(name);
         StringTrimRight(name);
         StringToUpper(name);
         if(StringLen(name) == 0)
            continue;

         ENUM_TIMEFRAMES tf = PERIOD_CURRENT;
         if(!MtfTimeframeFromString(name, tf))
         {
            LogWarn(StringFormat("BridgeEA: InpMtfFvgTimeframes -- ignoring unknown timeframe \"%s\" (allowed: M1, M5, M15, M30, H1, H4, D1, W1)",
                                 name));
            continue;
         }

         bool duplicate = false;
         for(int j = 0; j < m_fvgTfCount; j++)
            if(m_fvgTfs[j] == tf)
               duplicate = true;
         if(duplicate)
            continue;

         if(m_fvgTfCount >= MTF_FVG_TF_MAX)
         {
            LogWarn(StringFormat("BridgeEA: InpMtfFvgTimeframes -- at most %d timeframes, ignoring \"%s\" and any after it",
                                 MTF_FVG_TF_MAX, name));
            break;
         }
         m_fvgTfs[m_fvgTfCount] = tf;
         m_fvgTfCount++;
      }

      // Shortest period first, so the wire and the app read as a ladder
      // whatever order the input was typed in. Insertion sort over at most
      // MTF_FVG_TF_MAX entries; the bounds test is its own statement so no
      // index below zero is ever read.
      for(int i = 1; i < m_fvgTfCount; i++)
      {
         ENUM_TIMEFRAMES key = m_fvgTfs[i];
         int j = i - 1;
         while(j >= 0)
         {
            if(PeriodSeconds(m_fvgTfs[j]) <= PeriodSeconds(key))
               break;
            m_fvgTfs[j + 1] = m_fvgTfs[j];
            j--;
         }
         m_fvgTfs[j + 1] = key;
      }

      if(m_fvgTfCount == 0)
         LogWarn("BridgeEA: InpMtfFvgTimeframes names no usable timeframe -- fair value gaps will not be reported");

      if(InpMtfFvgLookbackBars != FvgLookbackBars())
         LogWarn(StringFormat("BridgeEA: InpMtfFvgLookbackBars %d is outside 10-1000 -- using %d",
                              InpMtfFvgLookbackBars, FvgLookbackBars()));
   }

   // Bounded on both sides: too few bars finds nothing useful, and the input
   // must not be able to drive a CopyRates of arbitrary size per timeframe on
   // every broadcast.
   int FvgLookbackBars()
   {
      int bars = InpMtfFvgLookbackBars;
      if(bars < 10)
         bars = 10;
      if(bars > 1000)
         bars = 1000;
      return bars;
   }

   // See the header's FAIR VALUE GAPS note. Never fails the reading: a
   // timeframe whose history can't be read yet is left out of fvgTfs and
   // the others still ship.
   void BuildFvgs(MtfStructure &s, string symbol, double pip)
   {
      s.fvgTfCount = 0;
      s.fvgCount   = 0;
      if(!InpMtfFvgEnabled || pip <= 0 || s.midPrice <= 0)
         return;

      int lookback = FvgLookbackBars();
      for(int t = 0; t < m_fvgTfCount; t++)
      {
         if(!ScanFvgTimeframe(s, symbol, m_fvgTfs[t], lookback, pip))
            continue;
         s.fvgTfs[s.fvgTfCount] = m_fvgTfs[t];
         s.fvgTfCount++;
      }
   }

   // One timeframe: the nearest unfilled gap above mid price, the nearest
   // below it, and the newest one mid price is inside -- at most one of each.
   //
   // rates[] is series-ordered with the still-forming bar at index 0, so the
   // gap at k is the candle triplet k+2 (first), k+1 (displacement), k
   // (third). k starts at 1: a gap only exists once its third candle has
   // closed, because the forming bar can still trade back across the first
   // candle's wick before it prints. Indexes k-1 down to 0 traded after the
   // gap formed, and the forming bar counts -- a wick into a gap fills it
   // whether or not that bar has closed yet. Walking k upward (newest gap
   // first) while folding each third candle into the running high/low of
   // the bars after it keeps every gap's fill check O(1).
   bool ScanFvgTimeframe(MtfStructure &s, string symbol, ENUM_TIMEFRAMES tf, int lookback, double pip)
   {
      MqlRates rates[];
      ArraySetAsSeries(rates, true);
      int copied = CopyRates(symbol, tf, 0, lookback + 1, rates);
      // A short copy is scanned as-is: a young symbol simply has little
      // history, and a series still downloading right after attach is read
      // again on the next broadcast. Below one closed triplet plus the
      // forming bar there is nothing to scan.
      if(copied < 4)
      {
         if(LogDebugOn())
            LogDebug(StringFormat("BridgeEA: MTF Structure FVG scan skipped %s %s -- %d bar(s) of history (err=%d)",
                                  symbol, MtfTimeframeToString(tf), copied, GetLastError()));
         return false;
      }

      double minSize = 0.0;
      if(InpMtfFvgMinSizeAtrMult > 0)
      {
         double atr = AverageTrueRange(rates, copied);
         if(atr <= 0)
            return false;
         minSize = InpMtfFvgMinSizeAtrMult * atr;
      }

      MtfFvg bestAbove, bestBelow, bestAt;
      ZeroMemory(bestAbove);
      ZeroMemory(bestBelow);
      ZeroMemory(bestAt);
      bool haveAbove = false, haveBelow = false, haveAt = false;

      // High/low of everything that traded after the gap at k (indexes
      // k-1 .. 0), seeded with the forming bar for k = 1.
      double afterHigh = rates[0].high;
      double afterLow  = rates[0].low;

      for(int k = 1; k + 2 < copied; k++)
      {
         bool bullish = (rates[k].low  > rates[k + 2].high);
         bool bearish = (rates[k].high < rates[k + 2].low);

         if(bullish || bearish)
         {
            double gapTop    = bullish ? rates[k].low      : rates[k + 2].low;
            double gapBottom = bullish ? rates[k + 2].high : rates[k].high;
            double height    = gapTop - gapBottom;

            if(height > 0 && height >= minSize)
            {
               // A bullish gap sits below the move that made it and is
               // filled from above as price trades back down into it; a
               // bearish one is filled from below. Trading through the far
               // edge closes the gap outright.
               double top    = gapTop;
               double bottom = gapBottom;
               bool   open   = true;
               if(bullish)
               {
                  if(afterLow <= gapBottom)
                     open = false;
                  else if(afterLow < gapTop)
                     top = afterLow;
               }
               else
               {
                  if(afterHigh >= gapTop)
                     open = false;
                  else if(afterHigh > gapBottom)
                     bottom = afterHigh;
               }

               if(open)
               {
                  MtfFvg g;
                  g.timeframe     = tf;
                  g.direction     = bullish ? MTF_FVG_BULLISH : MTF_FVG_BEARISH;
                  g.top           = top;
                  g.bottom        = bottom;
                  g.sizePips      = (top - bottom) / pip;
                  g.filledPercent = (1.0 - (top - bottom) / height) * 100.0;
                  g.ageBars       = k + 1;

                  if(bottom > s.midPrice)
                  {
                     g.side         = MTF_SIDE_ABOVE;
                     g.distancePips = (bottom - s.midPrice) / pip;
                  }
                  else if(top < s.midPrice)
                  {
                     g.side         = MTF_SIDE_BELOW;
                     g.distancePips = (s.midPrice - top) / pip;
                  }
                  else
                  {
                     g.side         = MTF_SIDE_AT;
                     g.distancePips = 0.0;
                  }
                  g.isNear = (g.distancePips <= InpMtfProximityPips);

                  // Strictly closer wins, so on a tie the newer gap -- found
                  // first -- is the one kept.
                  if(g.side == MTF_SIDE_ABOVE)
                  {
                     if(!haveAbove || g.distancePips < bestAbove.distancePips)
                     {
                        bestAbove = g;
                        haveAbove = true;
                     }
                  }
                  else if(g.side == MTF_SIDE_BELOW)
                  {
                     if(!haveBelow || g.distancePips < bestBelow.distancePips)
                     {
                        bestBelow = g;
                        haveBelow = true;
                     }
                  }
                  else if(!haveAt)
                  {
                     bestAt = g;
                     haveAt = true;
                  }
               }
            }
         }

         // The third candle at k traded after the gap at k+1.
         if(rates[k].high > afterHigh)
            afterHigh = rates[k].high;
         if(rates[k].low < afterLow)
            afterLow = rates[k].low;
      }

      // Highest price first, matching how the app stacks the levels.
      if(haveAbove)
         AddFvg(s, bestAbove);
      if(haveAt)
         AddFvg(s, bestAt);
      if(haveBelow)
         AddFvg(s, bestBelow);
      return true;
   }

   // Simple average of the true range of the newest InpMtfAtrPeriod CLOSED
   // bars, worked out from the bars the scan already copied instead of
   // through an iATR handle: the FVG ladder usually includes timeframes the
   // presets never read (M5, H1), and a freshly created indicator handle
   // has nothing to return on its first call, which would hide that
   // timeframe's gaps until the following broadcast.
   double AverageTrueRange(const MqlRates &rates[], int copied)
   {
      int period = (InpMtfAtrPeriod > 0) ? InpMtfAtrPeriod : 14;
      // Bar i needs bar i+1's close, and index 0 is still forming, so the
      // usable range is 1 .. copied-2.
      int count = period;
      if(copied - 2 < count)
         count = copied - 2;
      if(count < 1)
         return 0.0;

      double sum = 0.0;
      for(int i = 1; i <= count; i++)
      {
         double prevClose = rates[i + 1].close;
         double hi = (rates[i].high > prevClose) ? rates[i].high : prevClose;
         double lo = (rates[i].low  < prevClose) ? rates[i].low  : prevClose;
         sum += hi - lo;
      }
      return sum / count;
   }

   void AddFvg(MtfStructure &s, const MtfFvg &g)
   {
      if(s.fvgCount >= MTF_FVG_MAX)
         return;
      s.fvgs[s.fvgCount] = g;
      s.fvgCount++;
   }

   //--- wire ----------------------------------------------------------------

   // Explicit failure answer to a REQUEST_STRUCTURE_ANALYSIS (see
   // StructureAnalysisErrorPayload in vps_bridge/src/schemas/types.ts). Keys
   // must match that interface and structure_analysis_error.dart exactly.
   // requestId/retryAfterSeconds are omitted when empty/zero, the same
   // optional-field stance the app parser takes. Reports only; never trades.
   bool SendStructureError(string requestId, string symbol, ENUM_MTF_PRESET preset,
                           string reason, string message, int retryAfterSeconds)
   {
      string payload = "{";
      if(StringLen(requestId) > 0)
         payload += StringFormat("\"requestId\":\"%s\",", JsonEscape(requestId));
      payload += StringFormat("\"symbol\":\"%s\",\"preset\":\"%s\",\"reason\":\"%s\",\"message\":\"%s\"",
                              JsonEscape(symbol), MtfPresetToString(preset), reason, JsonEscape(message));
      if(retryAfterSeconds > 0)
         payload += StringFormat(",\"retryAfterSeconds\":%d", retryAfterSeconds);
      payload += StringFormat(",\"timestamp\":%I64d}", EpochMillis());

      bool sent = SendLine(BuildEnvelope("STRUCTURE_ANALYSIS_ERROR", payload));
      if(!sent)
         LogError(StringFormat("BridgeEA: STRUCTURE_ANALYSIS_ERROR (%s) for %s not delivered -- socket write failed (err %d)",
                               reason, symbol, GetLastError()));
      return sent;
   }

   bool BroadcastStructure(const MtfStructure &s, string symbol, string requestId, bool onDemand)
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

      string core = StringFormat(
         "{\"symbol\":\"%s\",\"preset\":\"%s\",\"macroTf\":\"%s\",\"swingTf\":\"%s\",\"entryTf\":\"%s\","
         "\"requestId\":\"%s\",\"onDemand\":%s,"
         "\"macroBias\":\"%s\",\"swingBias\":\"%s\",\"entryBias\":\"%s\","
         "\"macroHigh\":%s,\"macroLow\":%s,\"macroRangePips\":%s,\"macroAtr\":%s,"
         "\"swingHigh\":%s,\"swingLow\":%s,\"swingRangePips\":%s,\"swingAtr\":%s,"
         "\"asianValid\":%s,\"asianComplete\":%s,"
         "\"asianHigh\":%s,\"asianLow\":%s,\"asianRangePips\":%s,\"asianBars\":%d,"
         "\"asianStartHourGmt\":%d,\"asianEndHourGmt\":%d,\"serverGmtOffsetMinutes\":%d,"
         "\"midPrice\":%s,\"poiCount\":%d,\"pois\":%s,",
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
         DoubleToString(s.midPrice, digits), s.poiCount, pois);

      // Split from `core` to stay well clear of any practical StringFormat
      // argument-count ceiling -- this alone is 19 fields.
      string confluence = StringFormat(
         "\"vwap\":%s,\"vwapUpperBand1\":%s,\"vwapLowerBand1\":%s,"
         "\"vwapUpperBand2\":%s,\"vwapLowerBand2\":%s,"
         "\"ema9\":%s,\"ema21\":%s,\"trendStatus\":\"%s\","
         "\"entryAtr\":%s,\"stochK\":%s,\"stochD\":%s,\"stochZone\":\"%s\","
         "\"directionalBias\":\"%s\",\"confidence\":\"%s\","
         "\"entryZoneLow\":%s,\"entryZoneHigh\":%s,"
         "\"stopLoss\":%s,\"takeProfit1\":%s,\"takeProfit2\":%s,"
         "\"invalidationNote\":\"%s\"",
         DoubleToString(s.vwap, digits), DoubleToString(s.vwapUpperBand1, digits), DoubleToString(s.vwapLowerBand1, digits),
         DoubleToString(s.vwapUpperBand2, digits), DoubleToString(s.vwapLowerBand2, digits),
         DoubleToString(s.ema9, digits), DoubleToString(s.ema21, digits), MtfTrendStatusToString(s.trendStatus),
         DoubleToString(s.entryAtr, digits), DoubleToString(s.stochK, 1), DoubleToString(s.stochD, 1), MtfStochZoneToString(s.stochZone),
         MtfDirectionalBiasToString(s.directionalBias), MtfConfidenceToString(s.confidence),
         DoubleToString(s.entryZoneLow, digits), DoubleToString(s.entryZoneHigh, digits),
         DoubleToString(s.stopLoss, digits), DoubleToString(s.takeProfit1, digits), DoubleToString(s.takeProfit2, digits),
         JsonEscape(s.invalidationNote));

      string payload = core + confluence + BuildFvgJson(s, digits) + StringFormat(",\"timestamp\":%I64d}", EpochMillis());

      bool sent = SendLine(BuildEnvelope("MTF_STRUCTURE", payload));
      if(!sent)
         LogError(StringFormat("BridgeEA: MTF Structure %s not delivered -- socket write failed (err %d)", symbol, GetLastError()));
      LogDebug(StringFormat("BridgeEA: MTF Structure %s [%s %s/%s/%s] -> %s / %s / %s, %d POI(s), %d FVG(s) on %d TF(s), Asian %s (%d bars), offset %+d min%s | %s conf %s, SL %s TP %s/%s",
                         symbol, MtfPresetToString(s.preset),
                         MtfTimeframeToString(s.macroTf), MtfTimeframeToString(s.swingTf), MtfTimeframeToString(s.entryTf),
                         MtfMacroBiasToString(s.macroBias), MtfSwingBiasToString(s.swingBias), MtfEntryBiasToString(s.entryBias),
                         s.poiCount, s.fvgCount, s.fvgTfCount, s.asianValid ? "valid" : "unavailable", s.asianBars,
                         s.serverGmtOffsetMinutes, onDemand ? " (on demand)" : "",
                         MtfDirectionalBiasToString(s.directionalBias), MtfConfidenceToString(s.confidence),
                         DoubleToString(s.stopLoss, digits), DoubleToString(s.takeProfit1, digits), DoubleToString(s.takeProfit2, digits)));
      return sent;
   }

   // The three fvg* fields, each with its leading comma, or "" while
   // InpMtfFvgEnabled is off: absent is how an older build looks too, and
   // the app already reads that as "this EA does not report gaps". Keys must
   // match MtfFvg in vps_bridge/src/schemas/types.ts and FairValueGap in
   // android_app/lib/core/models/mtf_structure.dart exactly.
   string BuildFvgJson(const MtfStructure &s, int digits)
   {
      if(!InpMtfFvgEnabled)
         return "";

      string tfs = "[";
      for(int i = 0; i < s.fvgTfCount; i++)
      {
         if(i > 0)
            tfs += ",";
         tfs += "\"" + MtfTimeframeToString(s.fvgTfs[i]) + "\"";
      }
      tfs += "]";

      string fvgs = "[";
      for(int i = 0; i < s.fvgCount; i++)
      {
         if(i > 0)
            fvgs += ",";
         fvgs += StringFormat("{\"timeframe\":\"%s\",\"direction\":\"%s\",\"top\":%s,\"bottom\":%s,\"side\":\"%s\","
                              "\"distancePips\":%s,\"sizePips\":%s,\"filledPercent\":%s,\"ageBars\":%d,\"near\":%s}",
                              MtfTimeframeToString(s.fvgs[i].timeframe),
                              MtfFvgDirectionToString(s.fvgs[i].direction),
                              DoubleToString(s.fvgs[i].top, digits),
                              DoubleToString(s.fvgs[i].bottom, digits),
                              MtfPoiSideToString(s.fvgs[i].side),
                              DoubleToString(s.fvgs[i].distancePips, 1),
                              DoubleToString(s.fvgs[i].sizePips, 1),
                              DoubleToString(s.fvgs[i].filledPercent, 1),
                              s.fvgs[i].ageBars,
                              s.fvgs[i].isNear ? "true" : "false");
      }
      fvgs += "]";

      return StringFormat(",\"fvgLookbackBars\":%d,\"fvgTimeframes\":%s,\"fvgs\":%s",
                          FvgLookbackBars(), tfs, fvgs);
   }
};

#endif // MTF_STRUCTURE_ANALYZER_MQH
