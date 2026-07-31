//+------------------------------------------------------------------+
//|                                         MarketRegimeAnalyzer.mqh |
//|                                          Trade Manager Ecosystem |
//+------------------------------------------------------------------+
//
// Phase 13 Smart Market Regime Detection: classifies the EA's attached
// chart symbol/timeframe as Ranging ("Grid Safe") or Trending ("Grid
// Danger"), and broadcasts that classification plus its raw ADX/ATR/SMA
// slope readings to the VPS bridge on every new candle close. Consumed by
// vps_bridge/src/risk/gridRiskGuard.ts's checkMarketRegimeForGrid to pause
// automated Strategy X Grid expansions while a strong trend is underway,
// and by the Flutter Smart Analysis Panel
// (android_app/lib/features/activity/widgets/smart_analysis_panel.dart)
// for the Market Regime Badge and the Auto-Grid Suggestion (Grid Step =
// ATR * 1.5, computed app-side from the atr this file reports).
//
// Wire format (EA -> bridge -> app only, never app-originated -- same
// broadcast-only status as TICK/BASKET_STATUS, see
// vps_bridge/src/schemas/types.ts's MarketRegimePayload):
//   {"type":"MARKET_REGIME","payload":{"symbol":"...",
//    "regime":"RANGING"|"TRENDING","adx":N,"atr":N,"smaSlopePips":N,
//    "timestamp":N}}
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
// BuildEnvelope, JsonEscape, EpochMillis, EALog, PipSize. MQL5 resolves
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

enum ENUM_MARKET_REGIME
{
   REGIME_RANGING,
   REGIME_TRENDING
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
   bool     m_ready;

public:
   MarketRegimeAnalyzer()
   {
      m_adxHandle    = INVALID_HANDLE;
      m_smaHandle    = INVALID_HANDLE;
      m_atrHandle    = INVALID_HANDLE;
      m_htfSmaHandle = INVALID_HANDLE;
      m_symbol       = "";
      m_lastBarTime  = 0;
      m_ready        = false;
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
      m_lastBarTime  = 0;

      m_ready = (m_adxHandle != INVALID_HANDLE && m_smaHandle != INVALID_HANDLE && m_atrHandle != INVALID_HANDLE);
      if(!m_ready)
         PrintFormat("MarketRegimeAnalyzer: indicator handle creation failed for %s, err=%d", symbol, GetLastError());
   }

   void Deinit()
   {
      if(m_adxHandle != INVALID_HANDLE)    IndicatorRelease(m_adxHandle);
      if(m_smaHandle != INVALID_HANDLE)    IndicatorRelease(m_smaHandle);
      if(m_atrHandle != INVALID_HANDLE)    IndicatorRelease(m_atrHandle);
      if(m_htfSmaHandle != INVALID_HANDLE) IndicatorRelease(m_htfSmaHandle);
      m_adxHandle = m_smaHandle = m_atrHandle = m_htfSmaHandle = INVALID_HANDLE;
   }

   // Called every OnTick -- cheap (a single iTime() call) except on the one
   // tick a fresh candle actually closes, matching the Chandelier trail's
   // own "only do the real work once per closed bar" pattern. Returns true
   // the tick a broadcast was actually sent.
   bool UpdateOnNewCandle()
   {
      if(!m_ready)
         return false;

      datetime barTime = iTime(m_symbol, PERIOD_CURRENT, 0);
      if(barTime == 0 || barTime == m_lastBarTime)
         return false;
      m_lastBarTime = barTime;

      ENUM_MARKET_REGIME regime;
      double adx, atr, smaSlopePips;
      if(!Evaluate(regime, adx, atr, smaSlopePips))
         return false;

      BroadcastRegime(regime, adx, atr, smaSlopePips);
      return true;
   }

   // Exposed independently of the new-candle gate so a caller (or a future
   // unit-style harness) can pull the current reading on demand without
   // waiting for a bar close.
   bool Evaluate(ENUM_MARKET_REGIME &regimeOut, double &adxOut, double &atrOut, double &smaSlopePipsOut)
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

      int smaBarsNeeded = InpRegimeSmaSlopeBars + 1;
      double smaBuf[];
      ArraySetAsSeries(smaBuf, true);
      if(CopyBuffer(m_smaHandle, 0, 0, smaBarsNeeded, smaBuf) < smaBarsNeeded)
         return false;
      double smaSlopePips = MathAbs(smaBuf[0] - smaBuf[smaBarsNeeded - 1]) / PipSize(m_symbol);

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
            double htfSlopePips = MathAbs(htfBuf[0] - htfBuf[smaBarsNeeded - 1]) / PipSize(m_symbol);
            htfConfirms = (htfSlopePips >= InpRegimeSmaSlopeMinPips * 0.5);
         }
      }

      bool trending = (adx >= InpRegimeAdxTrendThreshold) && (smaSlopePips >= InpRegimeSmaSlopeMinPips) && htfConfirms;

      regimeOut       = trending ? REGIME_TRENDING : REGIME_RANGING;
      adxOut          = adx;
      atrOut          = atr;
      smaSlopePipsOut = smaSlopePips;
      return true;
   }

private:
   void BroadcastRegime(ENUM_MARKET_REGIME regime, double adx, double atr, double smaSlopePips)
   {
      string regimeStr = (regime == REGIME_TRENDING) ? "TRENDING" : "RANGING";
      string payload = StringFormat(
         "{\"symbol\":\"%s\",\"regime\":\"%s\",\"adx\":%s,\"atr\":%s,\"smaSlopePips\":%s,\"timestamp\":%d}",
         JsonEscape(m_symbol), regimeStr, DoubleToString(adx, 2), DoubleToString(atr, 8),
         DoubleToString(smaSlopePips, 1), EpochMillis());
      SendLine(BuildEnvelope("MARKET_REGIME", payload));
      EALog(StringFormat("BridgeEA: Market Regime -> %s (ADX %.2f, ATR %.5f, SMA slope %.1f pips)",
                          regimeStr, adx, atr, smaSlopePips));
   }
};

#endif // MARKET_REGIME_ANALYZER_MQH
