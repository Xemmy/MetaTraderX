//+------------------------------------------------------------------+
//| Logging.mqh                                                       |
//| One log-level switch for every message the EA writes to the      |
//| terminal's Experts tab                                            |
//+------------------------------------------------------------------+
//
// Every module logs through LogError/LogWarn/LogInfo/LogDebug rather than
// calling Print/PrintFormat directly (mt5_ea/scripts/deskcheck.py enforces
// this), so InpLogLevel alone decides what reaches the Experts tab.
//
// The default is MTX_LOG_ERRORS: only things that need the trader's
// attention -- a submit, modify or close that failed; a broker rejection; a
// command refused because its payload was invalid; the equity kill-switch
// firing; the bridge socket failing; a configuration that stops the EA from
// trading (AutoTrading off, a netting account). Everything else is opt-in:
//   MTX_LOG_WARNINGS  + degraded or skipped behaviour (a leg skipped for
//                       missing tick data, a clamped input, a stale snapshot)
//   MTX_LOG_INFO      + lifecycle (connected, deployed, cycle closed, rule
//                       armed or disarmed)
//   MTX_LOG_DEBUG     + per-order housekeeping and analyzer tracing
//
// Replaces the old InpProductionMode switch, which defaulted to logging
// everything and could only silence the routine subset.
//
// Included FIRST by BridgeEA.mq5, so the enum and input exist before any
// other module is compiled.
//
// Cost note: a caller's StringFormat(...) argument is evaluated before the
// level check. Hot paths wrap the whole call in `if(LogDebugOn())` so a
// suppressed debug line costs one comparison, not a formatted string.
//
#ifndef LOGGING_MQH
#define LOGGING_MQH

enum ENUM_MTX_LOG_LEVEL
{
   MTX_LOG_ERRORS   = 0, // Errors only
   MTX_LOG_WARNINGS = 1, // Errors + warnings
   MTX_LOG_INFO     = 2, // Errors + warnings + info
   MTX_LOG_DEBUG    = 3  // Everything (debug)
};

input group "=== Logging ==="
input ENUM_MTX_LOG_LEVEL InpLogLevel = MTX_LOG_ERRORS; // what reaches the Experts tab -- errors only by default; raise it while troubleshooting

bool LogOn(ENUM_MTX_LOG_LEVEL level)
{
   return (int)InpLogLevel >= (int)level;
}

bool LogDebugOn() { return LogOn(MTX_LOG_DEBUG); }
bool LogInfoOn()  { return LogOn(MTX_LOG_INFO); }

// Errors are never suppressed: MTX_LOG_ERRORS is the lowest level there is.
void LogError(string message)
{
   Print(message);
}

// Printed at every level, like LogError, but for lifecycle lines that are
// not errors. Kept to the few that tell "never reached the bridge" from
// "reached it but never registered" in the Experts tab when a
// bridge-launched terminal does not show up in the app (bridge connected,
// INIT sent, chart moved to the broker's symbol) -- at the errors-only
// default those would otherwise never be written.
void LogAlways(string message)
{
   Print(message);
}

void LogWarn(string message)
{
   if(LogOn(MTX_LOG_WARNINGS))
      Print(message);
}

void LogInfo(string message)
{
   if(LogOn(MTX_LOG_INFO))
      Print(message);
}

void LogDebug(string message)
{
   if(LogOn(MTX_LOG_DEBUG))
      Print(message);
}

#endif // LOGGING_MQH
