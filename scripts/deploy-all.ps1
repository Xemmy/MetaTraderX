<#
.SYNOPSIS
  Full redeploy in one command: stops every MT5 terminal, copies the freshly
  compiled BridgeEA.ex5 into all of them, and restarts vps_bridge.

.DESCRIPTION
  Chains mt5_ea/scripts/deploy-ea.ps1 and vps_bridge/scripts/restart-bridge.ps1
  in the order that avoids the two failure modes each exists to prevent on
  its own:
    1. deploy-ea.ps1 -- stop every MT5 terminal (so the new .ex5 isn't
       copied over a locked file), copy BridgeEA.ex5 + sources into every
       terminal's MQL5\Experts, then relaunch each terminal that was
       running (-RestartAfter).
    2. restart-bridge.ps1 -- restart vps_bridge (optionally rebuilding
       first from src/), so the EA's next reconnect lands on both a fresh
       EA build and a fresh bridge build at once instead of one stale half.

  Run this after `git pull` + compiling BridgeEA.ex5 in MetaEditor, to get
  every terminal and the bridge onto the same new build with one command
  instead of doing each step by hand on the VPS.

.PARAMETER Ex5Path
  Passed through to deploy-ea.ps1 -- path to the compiled BridgeEA.ex5.
  Defaults to mt5_ea\BridgeEA.ex5.

.PARAMETER RebuildBridge
  Passed through to restart-bridge.ps1 as -Rebuild (npm install && npm run
  build before restarting) -- use this after pulling vps_bridge/src changes.

.PARAMETER SkipEaRestart
  Don't relaunch MT5 terminals after copying the new .ex5 -- leaves them
  stopped. Useful if you'd rather bring them back up yourself with
  run-headless.ps1 (e.g. to also reload a different config preset) instead
  of a plain relaunch of whatever was running before.

.EXAMPLE
  .\deploy-all.ps1

.EXAMPLE
  .\deploy-all.ps1 -RebuildBridge

.EXAMPLE
  .\deploy-all.ps1 -SkipEaRestart
  .\..\mt5_ea\scripts\run-headless.ps1 -All -Preset FTMO_Challenge
#>
[CmdletBinding()]
param(
    [string]$Ex5Path,
    [switch]$RebuildBridge,
    [switch]$SkipEaRestart
)

$ErrorActionPreference = 'Stop'

function Write-Step {
    param([string]$Message)
    Write-Host ""
    Write-Host "########################################" -ForegroundColor Magenta
    Write-Host "## $Message" -ForegroundColor Magenta
    Write-Host "########################################" -ForegroundColor Magenta
}

# repo root -- this script lives in scripts/
$repoRoot = Split-Path -Parent $PSScriptRoot
$deployEaScript = Join-Path $repoRoot "mt5_ea\scripts\deploy-ea.ps1"
$restartBridgeScript = Join-Path $repoRoot "vps_bridge\scripts\restart-bridge.ps1"

foreach ($f in @($deployEaScript, $restartBridgeScript)) {
    if (-not (Test-Path $f)) { throw "Could not find $f -- is this script still inside the repo's scripts/ folder?" }
}

Write-Step "Step 1 of 2: Stop MT5 terminals and deploy BridgeEA.ex5"
$deployArgs = @{ RestartAfter = (-not $SkipEaRestart) }
if ($Ex5Path) { $deployArgs["Ex5Path"] = $Ex5Path }
& $deployEaScript @deployArgs

Write-Step "Step 2 of 2: Restart vps_bridge"
$bridgeArgs = @{}
if ($RebuildBridge) { $bridgeArgs["Rebuild"] = $true }
& $restartBridgeScript @bridgeArgs

Write-Step "Done"
Write-Host "Every detected MT5 terminal now has the new BridgeEA build, and vps_bridge has been restarted."
if ($SkipEaRestart) {
    Write-Host "MT5 terminals were left stopped (-SkipEaRestart) -- start them with mt5_ea\scripts\run-headless.ps1 or by hand."
}
