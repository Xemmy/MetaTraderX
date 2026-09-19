<#
.SYNOPSIS
  Full redeploy in one command: copies the freshly compiled BridgeEA.ex5
  into every MT5 terminal, and updates + restarts vps_bridge. Never stops
  or touches any running MT5 terminal.

.DESCRIPTION
  Double-click Deploy-All.bat in this same folder to run this with no
  arguments -- it uses every default below and just works.

  Chains vps_bridge/scripts/restart-bridge.ps1 -Rebuild (git pull + npm
  install + npm run build + restart) and mt5_ea/scripts/deploy-ea.ps1
  (copies BridgeEA.ex5 + sources into every detected terminal's
  MQL5\Experts -- terminals are left running exactly as they were), in
  that order, so the bridge ends up on the latest committed code and the
  EA build goes out everywhere, in one command.

.PARAMETER Ex5Path
  Passed through to deploy-ea.ps1 -- path to the compiled BridgeEA.ex5.
  Auto-detected if omitted (see deploy-ea.ps1 -?).

.PARAMETER SkipBridgeRebuild
  Only restart vps_bridge with whatever's already built there instead of
  updating it first (skips deploy-ea.ps1... no -- skips restart-bridge.ps1's
  git pull/npm install/npm run build). Use this if you only want the new EA
  build to go out and the bridge left exactly as it's currently running.

.EXAMPLE
  .\deploy-all.ps1

.EXAMPLE
  .\deploy-all.ps1 -SkipBridgeRebuild
#>
[CmdletBinding()]
param(
    [string]$Ex5Path,
    [switch]$SkipBridgeRebuild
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

Write-Step "Step 1 of 2: Update and restart vps_bridge"
$bridgeArgs = @{ Rebuild = (-not $SkipBridgeRebuild) }
& $restartBridgeScript @bridgeArgs

Write-Step "Step 2 of 2: Deploy BridgeEA.ex5 to every terminal (MT5 is left running)"
$deployArgs = @{}
if ($Ex5Path) { $deployArgs["Ex5Path"] = $Ex5Path }
& $deployEaScript @deployArgs

Write-Step "Done"
Write-Host "Every detected MT5 terminal now has the new BridgeEA build (still running, untouched), and vps_bridge is up to date and restarted."
