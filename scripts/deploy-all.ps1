<#
.SYNOPSIS
  Full redeploy in one command: pulls the latest repo, compiles BridgeEA.ex5,
  rebuilds + restarts vps_bridge, and copies the fresh .ex5 into every MT5
  terminal. Never stops or touches any running MT5 terminal.

.DESCRIPTION
  Double-click Deploy-All.bat in this same folder to run this with no
  arguments -- it uses every default below and just works.

  Steps, in this order:
    1. git pull --ff-only on the whole repo (skipped with -SkipPull). If the
       pull changed this script itself, the new version is re-run instead.
    2. Compile mt5_ea\BridgeEA.mq5 -> mt5_ea\BridgeEA.ex5 with MetaEditor
       (mt5_ea/scripts/compile-ea.ps1). A compile error stops here, before
       anything running is touched.
    3. vps_bridge: npm install + npm run build, then restart
       (vps_bridge/scripts/restart-bridge.ps1 -Rebuild -SkipPull). A build
       error stops here, before the bridge is restarted.
    4. Copy the freshly compiled BridgeEA.ex5 + sources into every detected
       terminal's MQL5\Experts (mt5_ea/scripts/deploy-ea.ps1) -- terminals
       are left running exactly as they were.

.PARAMETER Ex5Path
  Deploy this already-compiled BridgeEA.ex5 instead of compiling one
  (skips step 2).

.PARAMETER MetaEditorPath
  Passed through to compile-ea.ps1 -- path to metaeditor64.exe.
  Auto-detected if omitted.

.PARAMETER SkipPull
  Skip step 1 and build whatever is already checked out.

.PARAMETER SkipBridgeRebuild
  Only restart vps_bridge with whatever's already built there (skips
  npm install / npm run build).

.EXAMPLE
  .\deploy-all.ps1

.EXAMPLE
  .\deploy-all.ps1 -SkipPull

.EXAMPLE
  .\deploy-all.ps1 -MetaEditorPath "C:\Program Files\Exness MetaTrader 5\metaeditor64.exe"
#>
[CmdletBinding()]
param(
    [string]$Ex5Path,
    [string]$MetaEditorPath,
    [switch]$SkipPull,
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

function Write-Warn {
    param([string]$Message)
    Write-Host "!! $Message" -ForegroundColor Yellow
}

# repo root -- this script lives in scripts/
$repoRoot = Split-Path -Parent $PSScriptRoot
$compileEaScript = Join-Path $repoRoot "mt5_ea\scripts\compile-ea.ps1"
$deployEaScript = Join-Path $repoRoot "mt5_ea\scripts\deploy-ea.ps1"
$restartBridgeScript = Join-Path $repoRoot "vps_bridge\scripts\restart-bridge.ps1"

Write-Step "Step 1 of 4: Pull the latest repo"
if ($SkipPull) {
    Write-Warn "Skipping git pull (-SkipPull) -- building whatever is already checked out."
} else {
    $selfHashBefore = (Get-FileHash -Path $PSCommandPath).Hash
    Push-Location $repoRoot
    try {
        $status = git status --porcelain --untracked-files=no
        if ($LASTEXITCODE -ne 0) { throw "$repoRoot is not a git checkout (git status failed) -- re-run with -SkipPull." }
        if ($status) {
            Write-Warn "Uncommitted local changes in the repo -- git pull may refuse to overwrite them:"
            Write-Host ($status -join "`n")
        }
        git pull --ff-only
        if ($LASTEXITCODE -ne 0) { throw "git pull failed (exit code $LASTEXITCODE) -- nothing was built or deployed. Resolve it (local changes, or the branch diverged from origin), then re-run." }
        Write-Host "Now at: $(git log -1 --format='%h %s')"
    } finally {
        Pop-Location
    }

    if ((Get-FileHash -Path $PSCommandPath).Hash -ne $selfHashBefore) {
        Write-Warn "deploy-all.ps1 itself changed in this pull -- re-running the new version."
        $forward = @{} + $PSBoundParameters
        $forward["SkipPull"] = $true
        & $PSCommandPath @forward
        return
    }
}

foreach ($f in @($compileEaScript, $deployEaScript, $restartBridgeScript)) {
    if (-not (Test-Path $f)) { throw "Could not find $f -- is this script still inside the repo's scripts/ folder?" }
}

Write-Step "Step 2 of 4: Compile BridgeEA.ex5"
if ($Ex5Path) {
    Write-Warn "Using -Ex5Path $Ex5Path as-is -- not compiling."
} else {
    $compileArgs = @{}
    if ($MetaEditorPath) { $compileArgs["MetaEditorPath"] = $MetaEditorPath }
    $Ex5Path = & $compileEaScript @compileArgs | Select-Object -Last 1
}

Write-Step "Step 3 of 4: Rebuild and restart vps_bridge"
$bridgeArgs = @{ Rebuild = (-not $SkipBridgeRebuild); SkipPull = $true }
& $restartBridgeScript @bridgeArgs

Write-Step "Step 4 of 4: Deploy BridgeEA.ex5 to every terminal (MT5 is left running)"
& $deployEaScript -Ex5Path $Ex5Path

Write-Step "Done"
Write-Host "Repo is up to date, BridgeEA.ex5 was freshly compiled and copied to every detected MT5 terminal (still running, untouched), and vps_bridge is rebuilt and restarted."
