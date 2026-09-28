//+------------------------------------------------------------------+
//|                                                ControlPanel.mqh |
//|                                          Trade Manager Ecosystem |
//+------------------------------------------------------------------+
//
// EA Control Panel: on-chart buttons for the operator to reset the safety
// lockout and to stop/restart the vps_bridge process itself, without
// needing the Android app or a remote-desktop session onto the VPS.
//
// mt5_ea and vps_bridge are two separate OS processes on the same machine
// (the EA talks to the bridge over 127.0.0.1:5555). MQL5 has no supported
// way to control another process directly -- that would require DLL
// imports, which this codebase deliberately has none of. Instead this panel
// writes a small command file to the terminal's shared Common\Files folder
// (FILE_COMMON), which vps_bridge/src/supervisor.ts -- a thin process
// manager that wraps the actual bridge and must be the one running as the
// Scheduled Task/service (see vps_bridge/README.md's Bridge Control Panel
// section) -- polls and acts on.
//
// Every button here is destructive/high-blast-radius: a lockout reset lets
// trading resume after a kill-switch trip, and stopping the bridge
// disconnects EVERY account currently routed through it, not just this
// terminal's. Each one confirms via a native MessageBox before doing
// anything -- the same "no destructive assumptions" stance CLAUDE.md states
// for risk guards, applied here to remote process control instead.
//
// Skipped entirely in Strategy Tester (IsTesterMode()): a MessageBox in a
// backtest would block on a modal no one is present to click, and there is
// no live bridge process to control during a backtest anyway.
//+------------------------------------------------------------------+

#define CP_PREFIX             "MTX_CP_"
#define CP_CONTROL_FILE       "MTX_BridgeControl.json"
#define CP_STATUS_FILE        "MTX_BridgeStatus.json"
#define CP_SUPERVISOR_GRACE_MS 15000 // how long to keep showing "unknown" before assuming the supervisor isn't running

string g_cpLastStatusLabel = "";
ulong  g_cpInitTick = 0;

//--- one on-chart button --------------------------------------------
void CpCreateButton(string name, int x, int y, int w, int h, string text, color bg)
{
   string obj = CP_PREFIX + name;
   if(ObjectFind(0, obj) < 0)
      ObjectCreate(0, obj, OBJ_BUTTON, 0, 0, 0);
   ObjectSetInteger(0, obj, OBJPROP_CORNER, CORNER_LEFT_UPPER);
   ObjectSetInteger(0, obj, OBJPROP_XDISTANCE, x);
   ObjectSetInteger(0, obj, OBJPROP_YDISTANCE, y);
   ObjectSetInteger(0, obj, OBJPROP_XSIZE, w);
   ObjectSetInteger(0, obj, OBJPROP_YSIZE, h);
   ObjectSetString(0, obj, OBJPROP_TEXT, text);
   ObjectSetInteger(0, obj, OBJPROP_BGCOLOR, bg);
   ObjectSetInteger(0, obj, OBJPROP_COLOR, clrWhite);
   ObjectSetInteger(0, obj, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, obj, OBJPROP_HIDDEN, true);
   ObjectSetInteger(0, obj, OBJPROP_BACK, false);
   ObjectSetInteger(0, obj, OBJPROP_STATE, false); // released, not stuck "pressed" after a click
}

//--- the status readout, a label (not a button -- it must not be clickable) --
void CpCreateStatusLabel(int x, int y, int w, int h)
{
   string obj = CP_PREFIX + "Status";
   if(ObjectFind(0, obj) < 0)
      ObjectCreate(0, obj, OBJ_LABEL, 0, 0, 0);
   ObjectSetInteger(0, obj, OBJPROP_CORNER, CORNER_LEFT_UPPER);
   ObjectSetInteger(0, obj, OBJPROP_XDISTANCE, x);
   ObjectSetInteger(0, obj, OBJPROP_YDISTANCE, y);
   ObjectSetInteger(0, obj, OBJPROP_FONTSIZE, 9);
   ObjectSetInteger(0, obj, OBJPROP_COLOR, clrSilver);
   ObjectSetString(0, obj, OBJPROP_TEXT, "Bridge: unknown");
   ObjectSetInteger(0, obj, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, obj, OBJPROP_HIDDEN, true);
}

void InitControlPanel()
{
   int x = 10, y = 20, w = 170, h = 26, gap = 6;
   CpCreateButton("ResetLockout", x, y, w, h, "Reset Safety Lockout", clrDarkOrange);
   y += h + gap;
   CpCreateButton("RestartBridge", x, y, w, h, "Restart Bridge", clrSteelBlue);
   y += h + gap;
   CpCreateButton("StopBridge", x, y, w, h, "Stop Bridge", clrFireBrick);
   y += h + gap;
   CpCreateStatusLabel(x + 2, y + 4, w, 18);
   g_cpLastStatusLabel = "";
   g_cpInitTick = GetTickCount64();
   ChartRedraw(0);
}

void DeinitControlPanel()
{
   ObjectsDeleteAll(0, CP_PREFIX);
   ChartRedraw(0);
}

//--- writes one command to the shared control file -------------------
void CpWriteBridgeControlCommand(string command)
{
   string requestId = StringFormat("%d-%d", (int)AccountInfoInteger(ACCOUNT_LOGIN), (int)GetTickCount());
   string json = StringFormat("{\"command\":\"%s\",\"requestId\":\"%s\",\"requestedAt\":%I64d}",
                               command, requestId, EpochMillis());
   int handle = FileOpen(CP_CONTROL_FILE, FILE_WRITE | FILE_COMMON | FILE_TXT | FILE_ANSI, 0, CP_UTF8);
   if(handle == INVALID_HANDLE)
   {
      LogError(StringFormat("BridgeEA: WARNING - Control Panel could not open %s for writing (error %d)", CP_CONTROL_FILE, GetLastError()));
      return;
   }
   FileWriteString(handle, json);
   FileClose(handle);
   LogInfo(StringFormat("BridgeEA: Control Panel - wrote bridge control command '%s' (requestId=%s)", command, requestId));
}

//--- CHARTEVENT_OBJECT_CLICK dispatch, called from BridgeEA.mq5's OnChartEvent --
void HandleControlPanelClick(const string sparam)
{
   if(sparam == CP_PREFIX + "ResetLockout")
   {
      ObjectSetInteger(0, sparam, OBJPROP_STATE, false);
      if(MessageBox("Reset the safety lockout and re-seed the drawdown peak from current equity?\n\nThis re-enables trading if the kill-switch has tripped.",
                     "Confirm Reset Safety Lockout", MB_YESNO | MB_ICONWARNING) == IDYES)
         HandleResetSafetyLockout();
   }
   else if(sparam == CP_PREFIX + "RestartBridge")
   {
      ObjectSetInteger(0, sparam, OBJPROP_STATE, false);
      if(MessageBox("Restart vps_bridge?\n\nThis disconnects every account currently routed through this bridge (not just this terminal) until it reconnects.",
                     "Confirm Restart Bridge", MB_YESNO | MB_ICONWARNING) == IDYES)
         CpWriteBridgeControlCommand("RESTART");
   }
   else if(sparam == CP_PREFIX + "StopBridge")
   {
      ObjectSetInteger(0, sparam, OBJPROP_STATE, false);
      if(MessageBox("Stop vps_bridge?\n\nEvery account routed through this bridge loses its app connection until it is started again -- from this same panel, or manually on the VPS.",
                     "Confirm Stop Bridge", MB_YESNO | MB_ICONWARNING) == IDYES)
         CpWriteBridgeControlCommand("STOP");
   }
}

//--- polls the supervisor's status file, called periodically from OnTimer --
// A display refresh, not a trading input -- polled on the same
// InpChandelierCheckSec cadence as other light OnTimer housekeeping, not on
// every tick.
void UpdateControlPanelStatus()
{
   if(!FileIsExist(CP_STATUS_FILE, FILE_COMMON))
   {
      // No status file yet -- either the supervisor hasn't written one on this
      // poll cycle yet (normal for the first few seconds after InitControlPanel),
      // or the bridge is running via plain `npm start` instead of
      // `npm run supervise`/-EnableBridgeControlPanel, which never writes this
      // file at all (see vps_bridge/README.md's Bridge Control Panel section).
      // Without this, the label sits on its "unknown" default forever with no
      // indication that Restart/Stop clicks are being written to a file no one
      // is reading -- say so explicitly once the grace period passes.
      if(GetTickCount64() - g_cpInitTick < CP_SUPERVISOR_GRACE_MS)
         return;

      string label = "Bridge: supervisor not running";
      if(label == g_cpLastStatusLabel)
         return;
      g_cpLastStatusLabel = label;
      string obj = CP_PREFIX + "Status";
      if(ObjectFind(0, obj) < 0)
         return; // panel not initialized (tester mode, or before InitControlPanel ran)
      ObjectSetString(0, obj, OBJPROP_TEXT, label);
      ObjectSetInteger(0, obj, OBJPROP_COLOR, clrFireBrick);
      ChartRedraw(0);
      return;
   }
   int handle = FileOpen(CP_STATUS_FILE, FILE_READ | FILE_COMMON | FILE_TXT | FILE_ANSI, 0, CP_UTF8);
   if(handle == INVALID_HANDLE)
      return;
   string content = "";
   while(!FileIsEnding(handle))
      content += FileReadString(handle);
   FileClose(handle);

   int keyPos = StringFind(content, "\"state\":\"");
   if(keyPos < 0)
      return;
   int valueStart = keyPos + StringLen("\"state\":\"");
   int valueEnd = StringFind(content, "\"", valueStart);
   if(valueEnd < 0)
      return;
   string state = StringSubstr(content, valueStart, valueEnd - valueStart);
   string label = "Bridge: " + state;
   if(label == g_cpLastStatusLabel)
      return;
   g_cpLastStatusLabel = label;

   string obj = CP_PREFIX + "Status";
   if(ObjectFind(0, obj) < 0)
      return; // panel not initialized (tester mode, or before InitControlPanel ran)
   ObjectSetString(0, obj, OBJPROP_TEXT, label);
   color c = clrGoldenrod;
   if(state == "RUNNING")
      c = clrSeaGreen;
   else if(state == "STOPPED")
      c = clrFireBrick;
   ObjectSetInteger(0, obj, OBJPROP_COLOR, c);
   ChartRedraw(0);
}
