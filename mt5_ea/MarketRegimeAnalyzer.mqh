//+------------------------------------------------------------------+
//|                                         MarketRegimeAnalyzer.mqh |
//|                                          Trade Manager Ecosystem |
//+------------------------------------------------------------------+
//
// Phase 13 Smart Market Regime Detection: classifies the EA's attached
// chart symbol/timeframe as Ranging ("Grid Safe") or Trending ("Grid
// Danger"), and broadcasts that classification plus its raw ADX/ATR/SMA
// slope readings to the VPS bridge. Consumed by
// vps_bridge/src/risk/gridRiskGuard.ts's checkMarketRegimeForGrid to pause
// automated Strategy X Grid expansions while a strong trend is underway,
// by vps_bridge/src/analysis/strategyRecommender.ts to answer the app's
// pre-trade GET_REGIME_SNAPSHOT ("deploy Grid or Pullback?"), and by the
// Flutter Smart Analysis Panel
// (android_app/lib/features/activity/widgets/smart_analysis_panel.dart)
// for the Market Regime Badge and the Auto-Grid Suggestion (Grid Step =
// ATR * 1.5, computed app-side from the atr this file reports).
//
// Broadcast cadence: on every new M1 candle close, and in any case no less
// often than InpRegimeBroadcastSeconds (default 60s) apart -- NOT once per
// attached-chart candle. The bridge only caches the newest reading and the
// app reads that cache the instant the trader opens the deployment screen,
// so pacing the broadcast off the chart timeframe would leave an H4 chart
// serving up-to-four-hour-old ADX to a pre-trade recommendation. The
// classification itself still measures PERIOD_CURRENT (see Evaluate) --
// only how often it is re-measured and sent changed.
//
// Wire format (EA -> bridge -> app only, never app-originated -- same
// broadcast-only status as TICK/BASKET_STATUS, see
// vps_bridge/src/schemas/types.ts's MarketRegimePayload):
//   {"type":"MARKET_REGIME","payload":{"symbol":"...",
//    "regime":"RANGING"|"TRENDING","adx":N,"atr":N,"smaSlopePips":N,
//    "direction":"UP"|"DOWN"|"FLAT","timestamp":N}}
//
// `direction` (Phase 4 Price & Trend Alerts): the signed SMA slope's sign,
// separate from `smaSlopePips` which stays the unsigned magnitude that the
// trend/range classification at Evaluate() has always used -- changing that
// field would flip TRENDING/RANGING verdicts for every existing consumer
// (gridRiskGuard.ts, strategyRecommender.ts, the Smart Analysis Panel). UP
// or DOWN requires the same steepness the classifier itself requires
// (InpRegimeSmaSlopeMinPips, halved -- the same tolerance the HTF
// confirmation arm already uses below); anything shallower than that is
// FLAT even while RANGING vs TRENDING is decided purely by ADX+slope
// magnitude. Feeds the app's trendFlip alert (alert_evaluator.dart).
//
// Per-symbol coverage (Phase 4a): beyond the single chart-bound instance
// (g_regimeAnalyzer in BridgeEA.mq5), the EA also keeps one
// MarketRegimeAnalyzer per SUBSCRIBE_SYMBOLS watchlist entry
// (g_watchedRegimeAnalyzers), so trend alerts work on any symbol the app is
// watching, not only the attached chart. Mirrors ProfitCycle.mqh's
// per-symbol M5 ADX/ATR handle cache and its release-on-last-use discipline
// (see HandleSubscribeSymbols/UpdateWatchedSymbolRegimes there).
//
// Trend classification: ADX(InpRegimeAdxPeriod) >=
// InpRegimeAdxTrendThreshold (default 25, per CLAUDE.md Phase 13) AND the
// SMA(InpRegimeSmaPeriod)'s slope over InpRegimeSmaSlopeBars bars, measured
// in pips, is at least InpRegimeSmaSlopeMinPips -- ADX alone can sit near
// the threshold in a choppy market, so "steep slope" is required too for a
// TRENDING verdict; a low ADX always means RANGING regardless of slope.
// The higher-timeframe SMA (InpRegimeHTFTimeframe) is an additional
// confirmation only -- if its own slope is nowhere near steep, a
// current-timeframe TRENDING reading is NOT downgraded (the current
// timeframe stays authoritative for what "the chart right now" means), it
// simply can't turn a RANGING verdict into TRENDING on its own. ATR
// (InpRegimeAtrPeriod) is reported purely as a volatility gauge -- it plays
// no role in the regime classification itself.
//
// Relies on helpers already defined in BridgeEA.mq5: SendLine,
// BuildEnvelope, JsonEscape, EpochMillis, LogDebug/LogInfo/LogWarn/LogError, PipSize. MQL5 resolves
// calls across the whole compiled module, so declaration order between
// this file and BridgeEA.mq5 does not matter.
//
#ifndef MARKET_REGIME_ANALYZER_MQH
#define MARKET_REGIME_ANALYZER_MQH

input group "=== Smart Market Regime Detection ==="
input int    InpRegimeAdxPeriod         = 14;   // ADX period (trend strength)
input int    InpRegimeSmaPeriod         = 50;   // SMA period (slope source)
input int    InpRegimeAtrPeriod         = 14;   // ATR period (volatility gauge, feeds Auto-Grid Suggestion)
input double InpRegimeAdxTrendThreshold = 25.0; // ADX >= this is trend-strength-eligible (CLAUDE.md Phase 13)
input int    InpRegimeSmaSlopeBars      = 10;   // bars back the SMA slope is measured over
input double InpRegimeSmaSlopeMinPips   = 5.0;  // SMA move over InpRegimeSmaSlopeBars bars, in pips, to call the slope "steep"
input ENUM_TIMEFRAMES InpRegimeHTFTimeframe = PERIOD_H4; // higher-timeframe confirmation context
input int    InpRegimeBroadcastSeconds  = 60;   // max seconds between MARKET_REGIME broadcasts (keeps the VPS cache fresh for the app's pre-trade recommendation)

enum ENUM_MARKET_REGIME
{
   REGIME_RANGING,
   REGIME_TRENDING
};

enum ENUM_REGIME_DIRECTION
{
   REGIME_DIR_UP,
   REGIME_DIR_DOWN,
   REGIME_DIR_FLAT
};

class MarketRegimeAnalyzer
{
private:
   int      m_adxHandle;
   int      m_smaHandle;
   int      m_atrHandle;
   int      m_htfSmaHandle;
   string   m_symbol;
   datetime m_lastBarTime;
   datetime m_lastBroadcastTime;
   bool     m_ready;

public:
   MarketRegimeAnalyzer()
   {
      m_adxHandle         = INVALID_HANDLE;
      m_smaHandle         = INVALID_HANDLE;
      m_atrHandle         = INVALID_HANDLE;
      m_htfSmaHandle      = INVALID_HANDLE;
      m_symbol            = "";
      m_lastBarTime       = 0;
      m_lastBroadcastTime = 0;
      m_ready             = false;
   }

   void Init(string symbol)
   {
      m_symbol       = symbol;
      m_adxHandle    = iADX(symbol, PERIOD_CURRENT, InpRegimeAdxPeriod);
      m_smaHandle    = iMA(symbol, PERIOD_CURRENT, InpRegimeSmaPeriod, 0, MODE_SMA, PRICE_CLOSE);
      m_atrHandle    = iATR(symbol, PERIOD_CURRENT, InpRegimeAtrPeriod);
      // Confirmation-only; a failed handle here just disables the HTF
      // confirmation arm (Evaluate() treats it as "no HTF opinion"), it
      // does not block current-timeframe regime detection.
      m_htfSmaHandle = iMA(symbol, InpRegimeHTFTimeframe, InpRegimeSmaPeriod, 0, MODE_SMA, PRICE_CLOSE);
      m_lastBarTime       = 0;
      // Left at 0 so the very first tick after attach/reconnect broadcasts
      // immediately -- the app must not have to wait out a whole M1 candle
      // for its first reading.
      m_lastBroadcastTime = 0;

      m_ready = (m_adxHandle != INVALID_HANDLE && m_smaHandle != INVALID_HANDLE && m_atrHandle != INVALID_HANDLE);
      if(!m_ready)
         LogError(StringFormat("MarketRegimeAnalyzer: indicator handle creation failed for %s, err=%d", symbol, GetLastError()));
   }

   void Deinit()
   {
      if(m_adxHandle != INVALID_HANDLE)    IndicatorRelease(m_adxHandle);
      if(m_smaHandle != INVALID_HANDLE)    IndicatorRelease(m_smaHandle);
      if(m_atrHandle != INVALID_HANDLE)    IndicatorRelease(m_atrHandle);
      if(m_htfSmaHandle != INVALID_HANDLE) IndicatorRelease(m_htfSmaHandle);
      m_adxHandle = m_smaHandle = m_atrHandle = m_htfSmaHandle = INVALID_HANDLE;
   }

   // Called every OnTick -- cheap (one TimeCurrent() comparison, then at
   // most one iTime() call) except on the one tick a fresh M1 candle
   // actually closes or the interval elapses, matching the Chandelier
   // trail's own "only do the real work once per closed bar" pattern.
   // Returns true the tick a broadcast was actually sent.
   //
   // Two independent triggers, whichever comes first:
   //   1. a new M1 candle -- keeps readings aligned to candle closes, the
   //      point at which the indicator buffers have actually moved;
   //   2. InpRegimeBroadcastSeconds elapsed -- a floor under the cadence
   //      for the case the M1 series stalls (thin session, weekend gap,
   //      symbol not streaming), so the bridge cache never silently ages
   //      past what the app's staleness check tolerates.
   bool Update()
   {
      if(!m_ready)
         return false;

      datetime now = TimeCurrent();
      int intervalSeconds = (InpRegimeBroadcastSeconds > 0) ? InpRegimeBroadcastSeconds : 60;
      bool intervalElapsed = (m_lastBroadcastTime == 0 || (now - m_lastBroadcastTime) >= intervalSeconds);

      // The interval check above is the cheap one, so it gates the iTime()
      // call rather than the other way round: on the overwhelming majority
      // of ticks it's false and there is nothing left to do.
      bool     newM1Bar = false;
      datetime m1BarTime = 0;
      if(!intervalElapsed)
      {
         m1BarTime = iTime(m_symbol, PERIOD_M1, 0);
         newM1Bar  = (m1BarTime != 0 && m1BarTime != m_lastBarTime);
      }

      if(!intervalElapsed && !newM1Bar)
         return false;

      ENUM_MARKET_REGIME regime;
      ENUM_REGIME_DIRECTION direction;
      double adx, atr, smaSlopePips;
      if(!Evaluate(regime, adx, atr, smaSlopePips, direction))
         return false;

      // Both triggers are stamped only once a reading was actually produced
      // -- a failed CopyBuffer (indicator still warming up right after
      // attach) leaves them armed so the very next tick retries, instead of
      // consuming this bar/interval and going quiet until the next one.
      m_lastBroadcastTime = now;
      m_lastBarTime       = newM1Bar ? m1BarTime : iTime(m_symbol, PERIOD_M1, 0);

      BroadcastRegime(regime, adx, atr, smaSlopePips, direction);
      return true;
   }

   // Exposed independently of the new-candle gate so a caller (or a future
   // unit-style harness) can pull the current reading on demand without
   // waiting for a bar close.
   bool Evaluate(ENUM_MARKET_REGIME &regimeOut, double &adxOut, double &atrOut, double &smaSlopePipsOut,
                 ENUM_REGIME_DIRECTION &directionOut)
   {
      if(!m_ready)
         return false;

      double adxBuf[];
      ArraySetAsSeries(adxBuf, true);
      if(CopyBuffer(m_adxHandle, 0, 0, 1, adxBuf) <= 0)
         return false;
      double adx = adxBuf[0];

      double atrBuf[];
      ArraySetAsSeries(atrBuf, true);
      if(CopyBuffer(m_atrHandle, 0, 0, 1, atrBuf) <= 0)
         return false;
      double atr = atrBuf[0];

      // A symbol just added to Market Watch (SUBSCRIBE_SYMBOLS) can report a
      // 0 point until the terminal syncs its spec. Dividing by it is MQL5's
      // critical "zero divide" error, which unloads the whole EA and drops
      // the bridge connection -- so no reading this pass, retry next one.
      double pip = PipSize(m_symbol);
      if(pip <= 0)
         return false;

      int smaBarsNeeded = InpRegimeSmaSlopeBars + 1;
      double smaBuf[];
      ArraySetAsSeries(smaBuf, true);
      if(CopyBuffer(m_smaHandle, 0, 0, smaBarsNeeded, smaBuf) < smaBarsNeeded)
         return false;
      double signedSlopePips = (smaBuf[0] - smaBuf[smaBarsNeeded - 1]) / pip;
      double smaSlopePips = MathAbs(signedSlopePips);

      // HTF confirmation: only ever narrows a TRENDING verdict back toward
      // RANGING when it CAN'T confirm -- see this file's header comment for
      // why the current timeframe stays authoritative.
      bool htfConfirms = true;
      if(m_htfSmaHandle != INVALID_HANDLE)
      {
         double htfBuf[];
         ArraySetAsSeries(htfBuf, true);
         if(CopyBuffer(m_htfSmaHandle, 0, 0, smaBarsNeeded, htfBuf) >= smaBarsNeeded)
         {
            double htfSlopePips = MathAbs(htfBuf[0] - htfBuf[smaBarsNeeded - 1]) / pip;
            htfConfirms = (htfSlopePips >= InpRegimeSmaSlopeMinPips * 0.5);
         }
      }

      bool trending = (adx >= InpRegimeAdxTrendThreshold) && (smaSlopePips >= InpRegimeSmaSlopeMinPips) && htfConfirms;

      // Direction is independent of the TRENDING/RANGING verdict above --
      // see this file's header comment. Same steepness tolerance the HTF
      // confirmation arm uses (half InpRegimeSmaSlopeMinPips), so a
      // shallow chop reports FLAT rather than flickering UP/DOWN on noise.
      ENUM_REGIME_DIRECTION direction;
      if(smaSlopePips < InpRegimeSmaSlopeMinPips * 0.5)
         direction = REGIME_DIR_FLAT;
      else
         direction = (signedSlopePips > 0) ? REGIME_DIR_UP : REGIME_DIR_DOWN;

      regimeOut       = trending ? REGIME_TRENDING : REGIME_RANGING;
      adxOut          = adx;
      atrOut          = atr;
      smaSlopePipsOut = smaSlopePips;
      directionOut    = direction;
      return true;
   }

private:
   void BroadcastRegime(ENUM_MARKET_REGIME regime, double adx, double atr, double smaSlopePips,
                         ENUM_REGIME_DIRECTION direction)
   {
      string regimeStr = (regime == REGIME_TRENDING) ? "TRENDING" : "RANGING";
      string directionStr = (direction == REGIME_DIR_UP) ? "UP" : (direction == REGIME_DIR_DOWN) ? "DOWN" : "FLAT";
      string payload = StringFormat(
         "{\"symbol\":\"%s\",\"regime\":\"%s\",\"adx\":%s,\"atr\":%s,\"smaSlopePips\":%s,\"direction\":\"%s\",\"timestamp\":%I64d}",
         JsonEscape(m_symbol), regimeStr, DoubleToString(adx, 2), DoubleToString(atr, 8),
         DoubleToString(smaSlopePips, 1), directionStr, EpochMillis());
      SendLine(BuildEnvelope("MARKET_REGIME", payload));
      LogDebug(StringFormat("BridgeEA: Market Regime -> %s %s (ADX %.2f, ATR %.5f, SMA slope %.1f pips)",
                          regimeStr, directionStr, adx, atr, smaSlopePips));
   }
};

#endif // MARKET_REGIME_ANALYZER_MQH
