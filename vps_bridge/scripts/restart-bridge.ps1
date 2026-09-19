<#
.SYNOPSIS
  Restarts vps_bridge, whether it's running as the Scheduled Task
  setup-windows.ps1 -RegisterStartupTask registers, or as a plain
  `npm start`/`npm run supervise` process.

.DESCRIPTION
  - If the "MetaTraderX-vps_bridge" Scheduled Task exists, stops and starts
    it (Stop-ScheduledTask / Start-ScheduledTask) -- the same commands
    vps_bridge/README.md's Updating section documents by hand.
  - Otherwise, finds the running `node .../dist/index.js` (or
    `dist/supervisor.js`, if started via `npm run supervise`) process by its
    command line, stops it, and starts a fresh one in a new window with
    `npm start` (or `npm run supervise` if that's what was running, or if
    -UseSupervisor is passed).
  - Pass -Rebuild to `npm install && npm run build` first, e.g. after
    `git pull` -- see vps_bridge/README.md's Updating section for why a
    restart alone does not pick up new src/ changes without this.

  Restarting the bridge disconnects every MT5 terminal currently routed
  through it until each one's own reconnect loop finds it again (a few
  seconds) -- same caveat mt5_ea's on-chart Control Panel already confirms
  before sending either command.

.PARAMETER Rebuild
  Run `npm install` and `npm run build` before restarting.

.PARAMETER UseSupervisor
  When starting manually (no Scheduled Task, or the task itself needs its
  action's argument known), start with `npm run supervise` instead of
  `npm start`. If no running process is found to inspect, defaults to
  whatever the Scheduled Task's own action already specifies.

.PARAMETER WaitSeconds
  Seconds to wait between stopping and starting. Default: 3.

.EXAMPLE
  .\restart-bridge.ps1

.EXAMPLE
  .\restart-bridge.ps1 -Rebuild

.EXAMPLE
  .\restart-bridge.ps1 -UseSupervisor
#>
[CmdletBinding()]
param(
    [switch]$Rebuild,
    [switch]$UseSupervisor,
    [int]$WaitSeconds = 3
)

$ErrorActionPreference = 'Stop'
$TaskName = "MetaTraderX-vps_bridge"

function Write-Step {
    param([string]$Message)
    Write-Host ""
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Write-Warn {
    param([string]$Message)
    Write-Host "!! $Message" -ForegroundColor Yellow
}

# vps_bridge/ -- this script lives in vps_bridge/scripts/
$bridgeRoot = Split-Path -Parent $PSScriptRoot
Set-Location $bridgeRoot

if ($Rebuild) {
    Write-Step "Rebuilding (npm install && npm run build)"
    npm install
    if ($LASTEXITCODE -ne 0) { throw "npm install failed (exit code $LASTEXITCODE)" }
    npm run build
    if ($LASTEXITCODE -ne 0) { throw "npm run build failed (exit code $LASTEXITCODE)" }
}

$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue

if ($task) {
    Write-Step "Restarting via Scheduled Task '$TaskName'"
    Stop-ScheduledTask -TaskName $TaskName
    Write-Host "Stopped. Waiting ${WaitSeconds}s..."
    Start-Sleep -Seconds $WaitSeconds
    Start-ScheduledTask -TaskName $TaskName
    Start-Sleep -Seconds 1
    $info = Get-ScheduledTaskInfo -TaskName $TaskName
    Write-Host "Started. Last run result: $($info.LastTaskResult) (0 = still starting/OK)."
    exit 0
}

Write-Step "No '$TaskName' Scheduled Task found -- looking for a running bridge process"
$candidates = Get-CimInstance Win32_Process -Filter "Name = 'node.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -and ($_.CommandLine -like "*dist\index.js*" -or $_.CommandLine -like "*dist\supervisor.js*" -or $_.CommandLine -like "*dist/index.js*" -or $_.CommandLine -like "*dist/supervisor.js*") }

$wasSupervised = $false
if ($candidates) {
    foreach ($proc in $candidates) {
        if ($proc.CommandLine -match "supervisor\.js") { $wasSupervised = $true }
    }
    Write-Host "Found $($candidates.Count) running bridge process(es). Stopping..."
    foreach ($proc in $candidates) {
        Stop-Process -Id $proc.ProcessId -Force -ErrorAction SilentlyContinue
    }
    Write-Host "Stopped. Waiting ${WaitSeconds}s..."
    Start-Sleep -Seconds $WaitSeconds
} else {
    Write-Warn "No running bridge process found (dist\index.js or dist\supervisor.js) -- starting fresh."
}

$npmCmd = Get-Command npm -ErrorAction Stop
$useSupervise = $UseSupervisor -or $wasSupervised
$startupArg = if ($useSupervise) { "run supervise" } else { "start" }

Write-Step "Starting bridge (npm $startupArg) in a new window"
Start-Process -FilePath $npmCmd.Source -ArgumentList $startupArg -WorkingDirectory $bridgeRoot
Write-Host "Launched. Check the new window (or its logs) for 'TCP bridge listening' / 'WSS server listening'."
