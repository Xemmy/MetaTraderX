<#
.SYNOPSIS
  Installs BridgeEA.mq5 (and its StrategyXGrid.mqh / StrategyZ_VWAP.mqh /
  StrategyEnvelopes.mqh / StrategyTrend.mqh / BasketManager.mqh /
  RescueHedge.mqh / ProfitCycle.mqh / MarketRegimeAnalyzer.mqh /
  MtfStructureAnalyzer.mqh / ControlPanel.mqh
  includes) into a MetaTrader 5 terminal's Experts folder, and optionally
  compiles it via MetaEditor's command line.

.DESCRIPTION
  Auto-detects installed MetaTrader 5 terminal data folders under
  %APPDATA%\MetaQuotes\Terminal\*\MQL5\Experts and copies BridgeEA.mq5 --
  plus StrategyXGrid.mqh, StrategyZ_VWAP.mqh, StrategyEnvelopes.mqh,
  StrategyTrend.mqh, BasketManager.mqh, RescueHedge.mqh, ProfitCycle.mqh,
  MarketRegimeAnalyzer.mqh, MtfStructureAnalyzer.mqh and ControlPanel.mqh,
  which it #includes and
  will not compile without -- into the one you pick (or the only one found).
  Compilation still requires MetaEditor -- pass -MetaEditorPath to have this
  script invoke it for you, or leave it out and compile manually (open
  MetaEditor, find **BridgeEA.mq5** in the Navigator -- not the .mqh headers,
  which have no standalone program of their own and won't compile on their
  own -- and press F7).

  Enabling Algo Trading, allow-listing 127.0.0.1, attaching the EA to a
  chart, and switching to a hedging-mode account are all MT5 GUI-only
  steps that can't be scripted -- this script prints them at the end as a
  checklist (see mt5_ea/README.md for the full explanation of each).

.PARAMETER TerminalDataPath
  Path to a specific terminal's data folder (the one containing
  MQL5\Experts). If omitted, the script auto-detects candidates and asks
  you to pick one if more than one terminal is installed.

.PARAMETER MetaEditorPath
  Full path to metaeditor64.exe. If given, the script compiles the EA
  after copying it and prints the compile log. If omitted, the EA is
  copied only -- compile it yourself in MetaEditor.

.EXAMPLE
  .\install-ea.ps1

.EXAMPLE
  .\install-ea.ps1 -TerminalDataPath "$env:APPDATA\MetaQuotes\Terminal\D0E8..." -MetaEditorPath "C:\Program Files\Exness MetaTrader 5\metaeditor64.exe"
#>
[CmdletBinding()]
param(
    [string]$TerminalDataPath,
    [string]$MetaEditorPath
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
# Every .mqh BridgeEA.mq5 #includes has to sit next to it in the terminal's
# Experts folder too, or the includes (and therefore the whole compile)
# fail. A missing include here is fatal to the whole compile pass and
# manifests as a wall of unrelated-looking "undeclared identifier" errors in
# whichever header WAS found, not just a "file not found" on the missing one
# -- so keep this list in sync with BridgeEA.mq5's #include block.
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

if (-not (Test-Path $sourceFile)) {
    throw "Could not find BridgeEA.mq5 next to this script (expected at $sourceFile)."
}
foreach ($includeFile in $includeFiles) {
    if (-not (Test-Path $includeFile)) {
        throw "Could not find $(Split-Path -Leaf $includeFile) next to this script (expected at $includeFile)."
    }
}

Write-Step "Locating your MetaTrader 5 terminal data folder"
if (-not $TerminalDataPath) {
    $root = Join-Path $env:APPDATA "MetaQuotes\Terminal"
    if (-not (Test-Path $root)) {
        throw "No MetaTrader 5 data folder found under $root. Install and run MT5 at least once, or pass -TerminalDataPath explicitly."
    }

    $candidates = Get-ChildItem -Path $root -Directory -ErrorAction SilentlyContinue |
        Where-Object { Test-Path (Join-Path $_.FullName "MQL5\Experts") }

    if (-not $candidates -or $candidates.Count -eq 0) {
        throw "Found $root but no terminal folder in it has an MQL5\Experts subfolder. Pass -TerminalDataPath explicitly."
    } elseif ($candidates.Count -eq 1) {
        $TerminalDataPath = $candidates[0].FullName
        Write-Host "Found one terminal: $TerminalDataPath"
    } else {
        Write-Host "Multiple MetaTrader 5 terminals found:"
        for ($i = 0; $i -lt $candidates.Count; $i++) {
            Write-Host "  [$i] $($candidates[$i].FullName)"
        }
        $choice = Read-Host "Which one is this EA for? Enter a number"
        $index = 0
        if (-not [int]::TryParse($choice, [ref]$index) -or $index -lt 0 -or $index -ge $candidates.Count) {
            throw "'$choice' is not a valid choice."
        }
        $TerminalDataPath = $candidates[$index].FullName
    }
}

$expertsDir = Join-Path $TerminalDataPath "MQL5\Experts"
if (-not (Test-Path $expertsDir)) {
    throw "$expertsDir does not exist. Check -TerminalDataPath."
}

Write-Step "Copying BridgeEA.mq5 and its includes"
Copy-Item -Path $sourceFile -Destination $expertsDir -Force
foreach ($includeFile in $includeFiles) {
    Copy-Item -Path $includeFile -Destination $expertsDir -Force
}
$destFile = Join-Path $expertsDir "BridgeEA.mq5"
Write-Host "Copied to $destFile"
foreach ($includeFile in $includeFiles) {
    Write-Host "Copied to $(Join-Path $expertsDir (Split-Path -Leaf $includeFile))"
}

if ($MetaEditorPath) {
    if (-not (Test-Path $MetaEditorPath)) {
        Write-Warn "MetaEditorPath '$MetaEditorPath' does not exist -- skipping compile. Compile manually in MetaEditor (F7)."
    } else {
        Write-Step "Compiling with MetaEditor"
        & $MetaEditorPath /compile:"$destFile" /log
        Start-Sleep -Seconds 2

        $logFile = [System.IO.Path]::ChangeExtension($destFile, "log")
        if (Test-Path $logFile) {
            Write-Host "--- MetaEditor log ---"
            Get-Content -Path $logFile -Encoding Unicode -ErrorAction SilentlyContinue
            Write-Host "----------------------"
        }

        $compiled = [System.IO.Path]::ChangeExtension($destFile, "ex5")
        if (Test-Path $compiled) {
            Write-Host "Compiled successfully: $compiled"
        } else {
            Write-Warn "No compiled .ex5 appeared -- check the log above for errors, or open MetaEditor and press F7 manually."
        }
    }
} else {
    Write-Warn "No -MetaEditorPath given -- open MetaEditor (Tools > MetaQuotes Language Editor, or F4 in MT5), find BridgeEA.mq5 in the Navigator, and press F7 to compile."
}

Write-Step "Remaining manual steps (MT5 GUI only -- can't be scripted)"
Write-Host @"
  1. In MT5: Tools > Options > Expert Advisors
       - Check "Allow Algo Trading"
       - Check "Allow WebRequest for listed URL" and add 127.0.0.1
  2. In the Navigator panel, right-click "Expert Advisors" > Refresh if
     BridgeEA doesn't show up yet.
  3. Drag BridgeEA from the Navigator onto any chart to attach it.
  4. Confirm this account is in HEDGING mode, not netting -- BridgeEA logs
     a warning on OnInit if it isn't (multi-tranche positions require it).
  5. Start vps_bridge first, or just let BridgeEA's own reconnect loop find
     it once vps_bridge is up (see ../vps_bridge/scripts/setup-windows.ps1).
"@
