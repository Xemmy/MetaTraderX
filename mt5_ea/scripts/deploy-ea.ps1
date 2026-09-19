<#
.SYNOPSIS
  Stops every running MetaTrader 5 terminal, then copies the already-
  compiled BridgeEA.ex5 (and its .mq5/.mqh sources) into every detected
  terminal's MQL5\Experts folder.

.DESCRIPTION
  A running terminal locks its own MQL5\Experts\*.ex5 files (and Windows
  will happily let you overwrite the .mq5/.mqh sources underneath a locked
  .ex5, silently leaving every terminal running the OLD compiled build
  until its next manual restart) -- so a same-machine multi-terminal setup
  needs the terminals stopped before the new build goes out, not just
  copied over. This script does both steps in the right order:

    1. Finds every MT5 terminal data folder under
       %APPDATA%\MetaQuotes\Terminal\*\MQL5\Experts (same auto-detection
       install-ea.ps1 uses, but for ALL of them, not just one).
    2. Stops every running terminal64.exe/terminal.exe process, remembering
       each one's own .exe path so -RestartAfter can bring back exactly
       the terminals that were running, nothing more.
    3. Copies BridgeEA.ex5 -- and, since a terminal recompiling it later
       needs them present, BridgeEA.mq5 plus every .mqh it #includes -- into
       each terminal's MQL5\Experts.
    4. With -RestartAfter, relaunches each terminal that was running before
       step 2, using the .exe path captured there.

  This copies the COMPILED .ex5 as-is; it does not compile for you. Build it
  first (MetaEditor F7 on BridgeEA.mq5, or install-ea.ps1 -MetaEditorPath
  against any one terminal) so mt5_ea\BridgeEA.ex5 exists before running
  this script.

.PARAMETER Ex5Path
  Path to the compiled BridgeEA.ex5. Defaults to mt5_ea\BridgeEA.ex5 next to
  this script's parent folder -- copy your freshly compiled .ex5 there
  first (MetaEditor compiles next to the .mq5 it built, i.e. into whichever
  terminal's Experts folder you compiled from; copy it back into the repo,
  or just pass -Ex5Path pointing straight at that terminal's copy).

.PARAMETER TerminalDataPaths
  Explicit list of terminal data folders to target. If omitted, auto-
  detects every terminal under %APPDATA%\MetaQuotes\Terminal.

.PARAMETER SkipStop
  Don't stop running terminals first -- only safe if you already know none
  of them are running (or none have this file open), since copying over a
  locked .ex5 silently no-ops on a running terminal.

.PARAMETER RestartAfter
  Relaunch every terminal that was running before this script stopped it,
  using the same .exe path each was running from. Terminals resume their
  last session (open charts, attached experts) the same way MT5 always does
  on a normal restart -- this does not use run-headless.ps1's /config:
  preloading, since a plain relaunch already has everything the terminal
  needs remembered from before.

.PARAMETER WaitSeconds
  Seconds to wait after asking terminals to close before copying files.
  Default: 5.

.EXAMPLE
  .\deploy-ea.ps1

.EXAMPLE
  .\deploy-ea.ps1 -Ex5Path "C:\path\to\freshly-compiled\BridgeEA.ex5" -RestartAfter
#>
[CmdletBinding()]
param(
    [string]$Ex5Path,
    [string[]]$TerminalDataPaths,
    [switch]$SkipStop,
    [switch]$RestartAfter,
    [int]$WaitSeconds = 5
)

$ErrorActionPreference = 'Stop'

function Write-Step {
    param([string]$Message)
    Write-Host ""
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Write-Warn {
    param([string]$Message)
    Write-Host "!! $Message" -ForegroundColor Yellow
}

# mt5_ea/ -- this script lives in mt5_ea/scripts/
$eaRoot = Split-Path -Parent $PSScriptRoot
if (-not $Ex5Path) { $Ex5Path = Join-Path $eaRoot "BridgeEA.ex5" }
if (-not (Test-Path $Ex5Path)) {
    throw "Could not find a compiled BridgeEA.ex5 at $Ex5Path. Compile it first (MetaEditor F7 on BridgeEA.mq5, or install-ea.ps1 -MetaEditorPath), or pass -Ex5Path explicitly."
}

$sourceFile = Join-Path $eaRoot "BridgeEA.mq5"
# Keep in sync with install-ea.ps1's own list -- both exist to satisfy the
# same "every #include must sit next to BridgeEA.mq5 in Experts\" constraint.
$includeFiles = @(
    (Join-Path $eaRoot "StrategyXGrid.mqh"),
    (Join-Path $eaRoot "StrategyZ_VWAP.mqh"),
    (Join-Path $eaRoot "StrategyEnvelopes.mqh"),
    (Join-Path $eaRoot "StrategyTrend.mqh"),
    (Join-Path $eaRoot "BasketManager.mqh"),
    (Join-Path $eaRoot "RescueHedge.mqh"),
    (Join-Path $eaRoot "ProfitCycle.mqh"),
    (Join-Path $eaRoot "MarketRegimeAnalyzer.mqh"),
    (Join-Path $eaRoot "MtfStructureAnalyzer.mqh"),
    (Join-Path $eaRoot "ControlPanel.mqh")
)
foreach ($f in @($sourceFile) + $includeFiles) {
    if (-not (Test-Path $f)) { throw "Could not find $(Split-Path -Leaf $f) next to this script (expected at $f)." }
}

Write-Step "Locating MetaTrader 5 terminal data folder(s)"
if ($TerminalDataPaths) {
    $dataFolders = $TerminalDataPaths
} else {
    $root = Join-Path $env:APPDATA "MetaQuotes\Terminal"
    if (-not (Test-Path $root)) {
        throw "No MetaTrader 5 data folder found under $root. Install and run MT5 at least once, or pass -TerminalDataPaths explicitly."
    }
    $dataFolders = Get-ChildItem -Path $root -Directory -ErrorAction SilentlyContinue |
        Where-Object { Test-Path (Join-Path $_.FullName "MQL5\Experts") } |
        ForEach-Object { $_.FullName }
    if (-not $dataFolders -or $dataFolders.Count -eq 0) {
        throw "Found $root but no terminal folder in it has an MQL5\Experts subfolder. Pass -TerminalDataPaths explicitly."
    }
}
Write-Host "Found $($dataFolders.Count) terminal(s):"
$dataFolders | ForEach-Object { Write-Host "  - $_" }

$stoppedExePaths = @()
if (-not $SkipStop) {
    Write-Step "Stopping running MetaTrader 5 terminals"
    $procs = Get-Process -Name "terminal64", "terminal" -ErrorAction SilentlyContinue
    if ($procs) {
        foreach ($p in $procs) {
            try { $stoppedExePaths += $p.Path } catch { }
        }
        $procs | Stop-Process -Force
        Write-Host "Stopped $($procs.Count) terminal process(es). Waiting ${WaitSeconds}s for file handles to release..."
        Start-Sleep -Seconds $WaitSeconds
    } else {
        Write-Host "No running terminal64.exe/terminal.exe processes found."
    }
} else {
    Write-Warn "Skipping the stop step (-SkipStop) -- copying will silently no-op against any terminal that's still running."
}

Write-Step "Copying BridgeEA.ex5 and sources to every terminal"
$copiedTo = 0
foreach ($dataFolder in $dataFolders) {
    $expertsDir = Join-Path $dataFolder "MQL5\Experts"
    if (-not (Test-Path $expertsDir)) {
        Write-Warn "$expertsDir does not exist -- skipping $dataFolder."
        continue
    }
    try {
        Copy-Item -Path $Ex5Path -Destination $expertsDir -Force
        Copy-Item -Path $sourceFile -Destination $expertsDir -Force
        foreach ($includeFile in $includeFiles) {
            Copy-Item -Path $includeFile -Destination $expertsDir -Force
        }
        Write-Host "Copied to $expertsDir"
        $copiedTo++
    } catch {
        Write-Warn "Failed to copy into $expertsDir : $($_.Exception.Message)"
    }
}
Write-Host "Deployed to $copiedTo of $($dataFolders.Count) terminal(s)."

if ($RestartAfter) {
    Write-Step "Relaunching terminals that were running before"
    $uniqueExePaths = $stoppedExePaths | Where-Object { $_ } | Select-Object -Unique
    if ($uniqueExePaths.Count -eq 0) {
        Write-Warn "No terminals were running before this script started (or -SkipStop was used) -- nothing to relaunch."
    } else {
        foreach ($exePath in $uniqueExePaths) {
            if (Test-Path $exePath) {
                Start-Process -FilePath $exePath
                Write-Host "Relaunched $exePath"
            } else {
                Write-Warn "$exePath no longer exists -- skipping."
            }
        }
    }
} else {
    Write-Warn "Terminals were stopped and are NOT restarted (pass -RestartAfter to relaunch them, or start them yourself / use run-headless.ps1)."
}
