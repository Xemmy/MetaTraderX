//+------------------------------------------------------------------+
//| Common.mqh                                                        |
//| Small pure helpers shared by several modules                     |
//+------------------------------------------------------------------+
//
// Only helpers that read no Inp* input and no g_* global live here, so this
// header can be included right after Logging.mqh/MagicBands.mqh and before
// every module that uses them. Anything that depends on EA state stays with
// the module (or in BridgeEA.mq5).
#ifndef COMMON_MQH
#define COMMON_MQH

#include "Logging.mqh"

double ClampD(double value, double lo, double hi)
{
   if(value < lo) return lo;
   if(value > hi) return hi;
   return value;
}

int ClampI(int value, int lo, int hi)
{
   if(value < lo) return lo;
   if(value > hi) return hi;
   return value;
}

// Midnight (00:00:00) of the day `t` falls on, in whatever clock `t` is in --
// each caller keeps its own time source (bar time, TimeCurrent, ...).
datetime DayStart(datetime t)
{
   MqlDateTime dt;
   TimeToStruct(t, dt);
   dt.hour = 0;
   dt.min  = 0;
   dt.sec  = 0;
   return StructToTime(dt);
}

// MqlTradeRequest.comment holds at most 31 characters.
string TruncateComment(string tag)
{
   return StringSubstr(tag, 0, MathMin(31, StringLen(tag)));
}

// Money per 1.0 price move per 1.0 lot, on the losing side. Prefers the
// loss-side tick value, which is the one that applies when a stop is hit (it
// differs from the plain tick value on cross pairs). 0 when the broker
// reports no usable tick size/value.
double MoneyPerPriceUnitLoss(string symbol)
{
   double tickSize  = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
   double tickValue = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE_LOSS);
   if(tickValue <= 0)
      tickValue = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE);
   if(tickSize <= 0 || tickValue <= 0)
      return 0;
   return tickValue / tickSize;
}

// Reads an entire (small, single-line) text file into one string; "" when it
// can't be opened. `extraFlags` adds open flags such as FILE_COMMON.
string ReadWholeFile(string filename, int extraFlags = 0)
{
   int handle = FileOpen(filename, FILE_READ | FILE_TXT | FILE_ANSI | extraFlags, 0, CP_UTF8);
   if(handle == INVALID_HANDLE)
      return "";
   string content = "";
   while(!FileIsEnding(handle))
      content += FileReadString(handle);
   FileClose(handle);
   return content;
}

// Overwrites a module's JSON state snapshot. `what` names it in the error
// log ("grid state", "EA_CONFIG state", ...).
//
// Atomic: the snapshot is written to `<filename>.tmp` first and only then
// moved over the real file (FileMove with FILE_REWRITE replaces the target),
// so a crash or terminal kill mid-write leaves the previous complete
// snapshot instead of a truncated one. If the move is refused, the snapshot
// is written in place as before rather than being lost.
void WriteStateFile(string filename, string content, string what)
{
   string tmpName = filename + ".tmp";
   int handle = FileOpen(tmpName, FILE_WRITE | FILE_TXT | FILE_ANSI, 0, CP_UTF8);
   if(handle != INVALID_HANDLE)
   {
      FileWriteString(handle, content);
      FileClose(handle);
      if(FileMove(tmpName, 0, filename, FILE_REWRITE))
         return;
      LogError(StringFormat("BridgeEA: WARNING - could not move %s over %s for %s (error %d); writing in place", tmpName, filename, what, GetLastError()));
      FileDelete(tmpName);
   }

   handle = FileOpen(filename, FILE_WRITE | FILE_TXT | FILE_ANSI, 0, CP_UTF8);
   if(handle == INVALID_HANDLE)
   {
      LogError(StringFormat("BridgeEA: WARNING - could not open %s for writing %s (error %d)", filename, what, GetLastError()));
      return;
   }
   FileWriteString(handle, content);
   FileClose(handle);
}

// Deletes every terminal global variable named `<prefix><ticket>` whose
// ticket is no longer an open position -- the per-ticket "we set this stop"
// markers the Manual Risk/TP guards leave behind.
void PruneClosedTicketVars(string prefix)
{
   int prefixLen = StringLen(prefix);
   for(int i = GlobalVariablesTotal() - 1; i >= 0; i--)
   {
      string name = GlobalVariableName(i);
      if(StringSubstr(name, 0, prefixLen) != prefix)
         continue;
      ulong ticket = (ulong)StringToInteger(StringSubstr(name, prefixLen));
      if(ticket == 0 || !PositionSelectByTicket(ticket))
         GlobalVariableDel(name);
   }
}

#endif // COMMON_MQH
