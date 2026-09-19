<#
.SYNOPSIS
  Restarts vps_bridge, whether it's running as the Scheduled Task
  setup-windows.ps1 -RegisterStartupTask registers, or as a plain
  `npm start`/`npm run supervise` process.

.DESCRIPTION
  Double-click Restart-Bridge.bat in this same folder to run this with
  -Rebuild baked in -- no arguments to type, and it always pulls +
  rebuilds + restarts.

  - If the "MetaTraderX-vps_bridge" Scheduled Task exists, stops and starts
    it (Stop-ScheduledTask / Start-ScheduledTask) -- the same commands
    vps_bridge/README.md's Updating section documents by hand.
  - Otherwise, finds the running `node .../dist/index.js` (or
    `dist/supervisor.js`, if started via `npm run supervise`) process by its
    command line, stops it, and starts a fresh one in a new window with
    `npm start` (or `npm run supervise` if that's what was running, or if
    -UseSupervisor is passed).
  - Pass -Rebuild to actually UPDATE the bridge instead of just restarting
    whatever's already built: `git pull`, then `npm install`, then
    `npm run build`, then restart -- the exact three steps
    vps_bridge/README.md's Updating section says a pull needs, all in one
    command. Without -Rebuild this script only restarts the currently
    compiled `dist/`, which is a no-op if nothing new has been pulled yet.

  Restarting the bridge disconnects every MT5 terminal currently routed
  through it until each one's own reconnect loop finds it again (a few
  seconds) -- same caveat mt5_ea's on-chart Control Panel already confirms
  before sending either command.

.PARAMETER Rebuild
  Update before restarting: `git pull` (skipped with -SkipPull), then
  `npm install`, then `npm run build`. This is what makes the script an
  actual update, not just a restart -- use it any time you want the bridge
  running the latest committed code, not only after editing locally.

.PARAMETER Branch
  Branch to pull with -Rebuild, passed as `git pull origin <Branch>`. If
  omitted, runs a bare `git pull` against whatever upstream the checked-out
  branch already tracks -- the right default for a VPS that's simply
  sitting on one deploy branch.

.PARAMETER SkipPull
  With -Rebuild, run `npm install`/`npm run build` only -- skip `git pull`.
  Use this if the VPS checkout has local-only changes you don't want
  overwritten, or you're offline.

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
  .\restart-bridge.ps1 -Rebuild -Branch main

.EXAMPLE
  .\restart-bridge.ps1 -Rebuild -SkipPull

.EXAMPLE
  .\restart-bridge.ps1 -UseSupervisor
#>
[CmdletBinding()]
param(
    [switch]$Rebuild,
    [string]$Branch,
    [switch]$SkipPull,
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
    if ($SkipPull) {
        Write-Warn "Skipping git pull (-SkipPull) -- rebuilding whatever is already checked out."
    } else {
        Write-Step "Pulling latest changes"
        git rev-parse --is-inside-work-tree *> $null
        if ($LASTEXITCODE -ne 0) {
            Write-Warn "$bridgeRoot is not inside a git repository -- skipping git pull."
        } else {
            $status = git status --porcelain
            if ($status) {
                Write-Warn "Uncommitted local changes detected in the repo -- git pull may fail or conflict:"
                Write-Host $status
            }
            if ($Branch) {
                git pull origin $Branch
            } else {
                git pull
            }
            if ($LASTEXITCODE -ne 0) { throw "git pull failed (exit code $LASTEXITCODE) -- resolve it manually (check for local changes or a merge conflict), then re-run." }
        }
    }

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
