<#
.SYNOPSIS
  Copies the already-compiled BridgeEA.ex5 (and its .mq5/.mqh sources) into
  every detected MetaTrader 5 terminal's MQL5\Experts folder. Never stops
  or touches any running terminal.

.DESCRIPTION
  Double-click Deploy-EA.bat in this same folder to run this with no
  arguments -- it uses every default below and just works.

  Finds every MT5 terminal data folder under
  %APPDATA%\MetaQuotes\Terminal\*\MQL5\Experts (same auto-detection
  install-ea.ps1 uses, but for ALL of them, not just one) and copies
  BridgeEA.ex5 -- plus BridgeEA.mq5 and every .mqh it #includes, since a
  terminal recompiling it later needs them present -- into each one.

  This deliberately does NOT stop, close, or restart MetaTrader 5. If a
  terminal has the EA attached to a live chart, Windows may refuse to
  overwrite its .ex5 there while it's running (a sharing-violation error);
  that terminal is skipped with a clear warning instead of being killed to
  force it through. To pick up the new build on that terminal, either
  remove and re-attach BridgeEA on its chart, or close and reopen MT5
  yourself, in your own time.

  This copies the COMPILED .ex5 as-is; it does not compile for you. Build
  it first (MetaEditor F7 on BridgeEA.mq5, or install-ea.ps1
  -MetaEditorPath against any one terminal).

.PARAMETER Ex5Path
  Path to the compiled BridgeEA.ex5. Defaults to mt5_ea\BridgeEA.ex5 next to
  this script's parent folder -- copy your freshly compiled .ex5 there
  first (MetaEditor compiles next to the .mq5 it built, i.e. into whichever
  terminal's Experts folder you compiled from; copy it back into the repo,
  or just pass -Ex5Path pointing straight at that terminal's copy). If
  that default doesn't exist, falls back to the newest BridgeEA.ex5 found
  in any detected terminal's MQL5\Experts folder, so a double-click still
  works right after compiling from inside MetaEditor.

.PARAMETER TerminalDataPaths
  Explicit list of terminal data folders to target. If omitted, auto-
  detects every terminal under %APPDATA%\MetaQuotes\Terminal.

.EXAMPLE
  .\deploy-ea.ps1

.EXAMPLE
  .\deploy-ea.ps1 -Ex5Path "C:\path\to\freshly-compiled\BridgeEA.ex5"
#>
[CmdletBinding()]
param(
    [string]$Ex5Path,
    [string[]]$TerminalDataPaths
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
$sourceFile = Join-Path $eaRoot "BridgeEA.mq5"
# Every .mqh in mt5_ea/ -- same "every #include must sit next to
# BridgeEA.mq5 in Experts\" constraint as install-ea.ps1. Globbed rather than
# listed: a hand-kept list silently drifted from BridgeEA.mq5's #include
# block before (it once omitted a header the EA included), and a missing
# header fails the whole compile.
$includeFiles = @(Get-ChildItem -Path $eaRoot -Filter "*.mqh" -File | ForEach-Object { $_.FullName })
if ($includeFiles.Count -eq 0) { throw "No .mqh headers found next to BridgeEA.mq5 in $eaRoot." }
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

if (-not $Ex5Path) {
    $defaultPath = Join-Path $eaRoot "BridgeEA.ex5"
    if (Test-Path $defaultPath) {
        $Ex5Path = $defaultPath
    } else {
        Write-Warn "No BridgeEA.ex5 at $defaultPath -- looking for the newest compiled copy in a terminal's Experts folder instead."
        $newest = $dataFolders |
            ForEach-Object { Join-Path $_ "MQL5\Experts\BridgeEA.ex5" } |
            Where-Object { Test-Path $_ } |
            Get-Item |
            Sort-Object LastWriteTime -Descending |
            Select-Object -First 1
        if ($newest) {
            $Ex5Path = $newest.FullName
            Write-Host "Using $Ex5Path (newest compiled BridgeEA.ex5 found, last built $($newest.LastWriteTime))."
        }
    }
}
if (-not $Ex5Path -or -not (Test-Path $Ex5Path)) {
    throw "Could not find a compiled BridgeEA.ex5 anywhere. Compile it first (compile-ea.ps1, MetaEditor F7 on BridgeEA.mq5, or install-ea.ps1 -MetaEditorPath), or pass -Ex5Path explicitly."
}
$ex5Time = (Get-Item $Ex5Path).LastWriteTime
$newestSource = @(Get-Item $sourceFile) + @($includeFiles | Get-Item) | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($newestSource.LastWriteTime -gt $ex5Time) {
    Write-Warn "$Ex5Path (built $ex5Time) is OLDER than $($newestSource.Name) (changed $($newestSource.LastWriteTime)) -- you may be deploying a stale build. Run compile-ea.ps1 (or Deploy-All.bat, which compiles for you) first."
}

Write-Step "Copying BridgeEA.ex5 and sources to every terminal"
Write-Host "Source: $Ex5Path"
$copiedTo = 0
$skipped = 0
foreach ($dataFolder in $dataFolders) {
    $expertsDir = Join-Path $dataFolder "MQL5\Experts"
    if (-not (Test-Path $expertsDir)) {
        Write-Warn "$expertsDir does not exist -- skipping $dataFolder."
        $skipped++
        continue
    }
    if ((Resolve-Path $Ex5Path).Path -eq (Join-Path $expertsDir "BridgeEA.ex5")) {
        Write-Host "Skipping $expertsDir (that's where -Ex5Path already is)."
        $copiedTo++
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
        Write-Warn "Could not copy into $expertsDir -- likely still open in a running terminal with BridgeEA attached: $($_.Exception.Message)"
        Write-Warn "This script never closes MT5 for you. To pick up the new build there, remove and re-attach BridgeEA on its chart, or close and reopen that terminal yourself."
        $skipped++
    }
}
Write-Host ""
Write-Host "Deployed to $copiedTo of $($dataFolders.Count) terminal(s)$(if ($skipped -gt 0) { " ($skipped skipped -- see warnings above)" })."
