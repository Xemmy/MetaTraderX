<#
.SYNOPSIS
  Launches a MetaTrader 5 terminal headless (minimized, no manual chart/EA
  attach) with BridgeEA and one of mt5_ea/configs/*.set preloaded.

.DESCRIPTION
  Double-click Run-Headless.bat in this same folder to run this with no
  arguments -- it uses every default below (Standard_Account preset,
  EURUSD, M15, whichever account is already saved in the terminal).

  MT5 has no documented "true background" mode -- it always creates a window
  -- but /config: startup lets it open already logged in, with an Expert
  Advisor already attached to a chart and its inputs already loaded from a
  .set preset, so nothing needs clicking once it appears. Combined with
  /portable and a minimized launch this is as close to headless as the
  terminal supports, and is the standard way to run it unattended on a VPS.

  What this script does:
    1. Copies the chosen preset (FTMO_Challenge.set / Standard_Account.set)
       into the target terminal's MQL5\Presets\ folder, since /config:'s
       ExpertParameters key is resolved from there, not from this repo.
    2. Writes a temporary .ini file with a [StartUp] section pointing at
       BridgeEA, that preset, and the symbol/period to open -- plus a
       [Common] section with login/server if you passed credentials.
    3. Launches terminal64.exe /config:<ini> (minimized), then deletes the
       ini (which may briefly have held a plaintext password) once the
       terminal has had time to read it.

  BridgeEA.ex5 must already be compiled and sitting in the terminal's
  MQL5\Experts\ folder before this will do anything useful -- see
  deploy-ea.ps1 (or install-ea.ps1) first.

  Algo Trading and the 127.0.0.1 WebRequest allow-list are still one-time
  GUI-only settings (Tools > Options > Expert Advisors) that /config: cannot
  set -- do those once by hand before relying on this script for unattended
  restarts.

.PARAMETER TerminalDataPath
  Path to the terminal's data folder (the one containing MQL5\Experts). If
  omitted, auto-detects the same way install-ea.ps1 does and asks you to
  pick one if more than one terminal is installed.

.PARAMETER TerminalExePath
  Full path to terminal64.exe. If omitted, the script tries to find it by
  reading origin.txt inside the data folder (MT5 writes the install path
  there), falling back to a search of common Program Files locations.

.PARAMETER Preset
  Which mt5_ea/configs/*.set file to preload as BridgeEA's inputs:
  "FTMO_Challenge" or "Standard_Account". Default: "Standard_Account".

.PARAMETER Symbol
  Chart symbol to open BridgeEA on. Default: "EURUSD".

.PARAMETER Period
  Chart timeframe (M1, M5, M15, M30, H1, H4, D1, ...). Default: "M15".

.PARAMETER Login
  Optional MT5 account login. Only needed if the terminal isn't already
  logged in and set to remember the session -- omit it to just resume
  whatever account was last open, which is the common case on a VPS that's
  been logged in once already.

.PARAMETER Password
  Optional MT5 account password (SecureString prompt), used only together
  with -Login. Never written anywhere persistent -- held only in the
  short-lived temp .ini this script deletes right after launch.

.PARAMETER Server
  Optional broker server name, used only together with -Login.

.PARAMETER Portable
  Also pass /portable to the terminal (data folder next to the .exe instead
  of %APPDATA%). Only pass this if you actually installed MT5 in portable
  mode -- it changes which data folder the terminal reads from entirely.

.PARAMETER All
  Launch every auto-detected terminal with the same preset/symbol/period
  instead of asking which one. Credentials (if given) are shared across all
  of them, so only use -All with -Login when every terminal logs into the
  same account, or omit -Login entirely and let each resume its own saved
  session.

.EXAMPLE
  .\run-headless.ps1 -Preset FTMO_Challenge -Symbol XAUUSD -Period M15

.EXAMPLE
  .\run-headless.ps1 -Preset Standard_Account -Login 25049779 -Server "Exness-Real" -Symbol EURUSD

.EXAMPLE
  .\run-headless.ps1 -All -Preset Standard_Account
#>
[CmdletBinding()]
param(
    [string]$TerminalDataPath,
    [string]$TerminalExePath,
    [ValidateSet("FTMO_Challenge", "Standard_Account")]
    [string]$Preset = "Standard_Account",
    [string]$Symbol = "EURUSD",
    [string]$Period = "M15",
    [string]$Login,
    [SecureString]$Password,
    [string]$Server,
    [switch]$Portable,
    [switch]$All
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
$presetFile = Join-Path $eaRoot "configs\$Preset.set"
if (-not (Test-Path $presetFile)) {
    throw "Could not find preset '$Preset' at $presetFile."
}

function Find-TerminalExe {
    param([string]$DataPath)

    # MT5 writes the install directory into origin.txt inside the data
    # folder -- the reliable way to map a data folder back to its .exe
    # without guessing at Program Files layouts.
    $originFile = Join-Path $DataPath "origin.txt"
    if (Test-Path $originFile) {
        $originDir = (Get-Content -Path $originFile -Raw -Encoding Unicode).Trim()
        $candidate = Join-Path $originDir "terminal64.exe"
        if (Test-Path $candidate) { return $candidate }
    }

    # Fall back to a search of common install roots.
    $roots = @(
        (Join-Path ${env:ProgramFiles} ""),
        (Join-Path ${env:ProgramFiles(x86)} "")
    ) | Where-Object { $_ -and (Test-Path $_) }

    foreach ($root in $roots) {
        $found = Get-ChildItem -Path $root -Filter "terminal64.exe" -Recurse -Depth 2 -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($found) { return $found.FullName }
    }

    return $null
}

Write-Step "Locating MetaTrader 5 terminal data folder(s)"
$root = Join-Path $env:APPDATA "MetaQuotes\Terminal"
if (-not (Test-Path $root)) {
    throw "No MetaTrader 5 data folder found under $root. Install and run MT5 at least once, or pass -TerminalDataPath explicitly."
}

if ($TerminalDataPath) {
    $candidates = @([PSCustomObject]@{ FullName = $TerminalDataPath })
} else {
    $candidates = Get-ChildItem -Path $root -Directory -ErrorAction SilentlyContinue |
        Where-Object { Test-Path (Join-Path $_.FullName "MQL5\Experts") }
    if (-not $candidates -or $candidates.Count -eq 0) {
        throw "Found $root but no terminal folder in it has an MQL5\Experts subfolder. Pass -TerminalDataPath explicitly."
    }
}

if (-not $All -and $candidates.Count -gt 1 -and -not $TerminalDataPath) {
    Write-Host "Multiple MetaTrader 5 terminals found:"
    for ($i = 0; $i -lt $candidates.Count; $i++) {
        Write-Host "  [$i] $($candidates[$i].FullName)"
    }
    $choice = Read-Host "Which one should run headless? Enter a number (or 'a' for all)"
    if ($choice -eq 'a') {
        $All = $true
    } else {
        $index = 0
        if (-not [int]::TryParse($choice, [ref]$index) -or $index -lt 0 -or $index -ge $candidates.Count) {
            throw "'$choice' is not a valid choice."
        }
        $candidates = @($candidates[$index])
    }
}

$plainPassword = $null
if ($Password) {
    $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($Password)
    try { $plainPassword = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
    finally { [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
}

$tempFiles = @()

foreach ($candidate in $candidates) {
    $dataPath = $candidate.FullName
    Write-Step "Preparing $dataPath"

    $exePath = if ($TerminalExePath) { $TerminalExePath } else { Find-TerminalExe -DataPath $dataPath }
    if (-not $exePath -or -not (Test-Path $exePath)) {
        Write-Warn "Could not find terminal64.exe for $dataPath -- pass -TerminalExePath explicitly. Skipping."
        continue
    }

    $expertsDir = Join-Path $dataPath "MQL5\Experts"
    if (-not (Test-Path (Join-Path $expertsDir "BridgeEA.ex5"))) {
        Write-Warn "BridgeEA.ex5 is not compiled into $expertsDir yet -- run deploy-ea.ps1 first. Skipping."
        continue
    }

    $presetsDir = Join-Path $dataPath "MQL5\Presets"
    New-Item -ItemType Directory -Force -Path $presetsDir | Out-Null
    Copy-Item -Path $presetFile -Destination $presetsDir -Force
    Write-Host "Preloaded preset: $(Join-Path $presetsDir "$Preset.set")"

    $startupLines = @(
        "[StartUp]",
        "Expert=BridgeEA",
        "ExpertParameters=$Preset.set",
        "Symbol=$Symbol",
        "Period=$Period",
        "ShutdownTerminal=0"
    )

    $commonLines = @()
    if ($Login) {
        $commonLines += "[Common]"
        $commonLines += "Login=$Login"
        if ($plainPassword) { $commonLines += "Password=$plainPassword" }
        if ($Server) { $commonLines += "Server=$Server" }
    }

    $iniLines = $commonLines + $startupLines

    $iniPath = Join-Path $env:TEMP "mtx-headless-$([guid]::NewGuid().ToString('N')).ini"
    Set-Content -Path $iniPath -Value $iniLines -Encoding Unicode
    $tempFiles += $iniPath

    Write-Step "Launching $exePath (minimized, /config:$([System.IO.Path]::GetFileName($iniPath)))"
    $argList = @("/config:`"$iniPath`"")
    if ($Portable) { $argList += "/portable" }
    Start-Process -FilePath $exePath -ArgumentList $argList -WindowStyle Minimized
    Write-Host "Started. BridgeEA should attach to $Symbol/$Period with the $Preset preset within a few seconds."
}

if ($tempFiles.Count -gt 0) {
    Write-Step "Scheduling cleanup of the temporary config file(s)"
    Start-Job -ScriptBlock {
        param($files)
        Start-Sleep -Seconds 20
        foreach ($f in $files) { Remove-Item -Path $f -Force -ErrorAction SilentlyContinue }
    } -ArgumentList (,$tempFiles) | Out-Null
    Write-Host "Temp config (may have held a plaintext password) will be deleted in ~20s."
}

Write-Step "Remaining one-time GUI setup (only needed once per terminal, /config: cannot set these)"
Write-Host @"
  1. Tools > Options > Expert Advisors: "Allow Algo Trading" checked, and
     127.0.0.1 in the WebRequest allow-list.
  2. Hedging-mode account (BridgeEA warns on OnInit if it isn't).
  3. vps_bridge running and reachable -- see restart-bridge.ps1.
"@
