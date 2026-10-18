<#
.SYNOPSIS
  Compiles mt5_ea\BridgeEA.mq5 into mt5_ea\BridgeEA.ex5 via MetaEditor's
  command line, and fails loudly if the compile has any errors.

.DESCRIPTION
  Compiles the repo's own copy of BridgeEA.mq5 in place (every .mqh it
  #includes already sits next to it in mt5_ea/), so the .ex5 always matches
  the checked-out sources -- never a stale build left in some terminal's
  Experts folder.

  MetaEditor is auto-detected: each terminal data folder under
  %APPDATA%\MetaQuotes\Terminal has an origin.txt naming the install folder
  it belongs to, and metaeditor64.exe lives in that install folder. If that
  finds nothing, Program Files\*\metaeditor64.exe is searched instead. Pass
  -MetaEditorPath to skip detection.

  Any previous mt5_ea\BridgeEA.ex5 is deleted before compiling, so a
  BridgeEA.ex5 existing afterwards always means THIS compile produced it.
  The compile log (mt5_ea\BridgeEA.compile.log) is parsed for its
  "N errors, M warnings" result line; any error aborts with the error lines
  printed.

  On success, writes the compiled .ex5's full path to the pipeline, so
  callers can capture it: $ex5 = & .\compile-ea.ps1

.PARAMETER MetaEditorPath
  Full path to metaeditor64.exe. Auto-detected if omitted.

.PARAMETER TerminalDataPath
  Terminal data folder whose MQL5 folder is passed to MetaEditor as /inc:
  (where #include <...> standard-library headers resolve from). Defaults to
  the data folder MetaEditor was detected from.

.EXAMPLE
  .\compile-ea.ps1

.EXAMPLE
  .\compile-ea.ps1 -MetaEditorPath "C:\Program Files\Exness MetaTrader 5\metaeditor64.exe"
#>
[CmdletBinding()]
param(
    [string]$MetaEditorPath,
    [string]$TerminalDataPath,
    [int]$TimeoutSeconds = 180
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

# MetaEditor writes its log as UTF-16 LE; read it by sniffing the bytes rather
# than trusting a BOM to be present.
function Read-CompileLog {
    param([string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -ge 2 -and (($bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) -or $bytes[1] -eq 0)) {
        $text = [System.Text.Encoding]::Unicode.GetString($bytes)
    } else {
        $text = [System.Text.Encoding]::UTF8.GetString($bytes)
    }
    return $text.TrimStart([char]0xFEFF)
}

# mt5_ea/ -- this script lives in mt5_ea/scripts/
$eaRoot = Split-Path -Parent $PSScriptRoot
$sourceFile = Join-Path $eaRoot "BridgeEA.mq5"
$ex5File = Join-Path $eaRoot "BridgeEA.ex5"
$logFile = Join-Path $eaRoot "BridgeEA.compile.log"

if (-not (Test-Path $sourceFile)) { throw "Could not find BridgeEA.mq5 (expected at $sourceFile)." }

Write-Step "Locating MetaEditor"
if (-not $MetaEditorPath) {
    $terminalRoot = Join-Path $env:APPDATA "MetaQuotes\Terminal"
    if (Test-Path $terminalRoot) {
        foreach ($dir in (Get-ChildItem -Path $terminalRoot -Directory -ErrorAction SilentlyContinue | Sort-Object Name)) {
            $origin = Join-Path $dir.FullName "origin.txt"
            if (-not (Test-Path $origin) -or -not (Test-Path (Join-Path $dir.FullName "MQL5"))) { continue }
            $installDir = (Get-Content -Path $origin -Raw -ErrorAction SilentlyContinue)
            if (-not $installDir) { continue }
            $candidate = Join-Path $installDir.Trim() "metaeditor64.exe"
            if (Test-Path $candidate) {
                $MetaEditorPath = $candidate
                if (-not $TerminalDataPath) { $TerminalDataPath = $dir.FullName }
                break
            }
        }
    }
}
if (-not $MetaEditorPath) {
    foreach ($programFiles in @($env:ProgramFiles, ${env:ProgramFiles(x86)}) | Where-Object { $_ }) {
        $found = Get-ChildItem -Path $programFiles -Directory -ErrorAction SilentlyContinue |
            ForEach-Object { Join-Path $_.FullName "metaeditor64.exe" } |
            Where-Object { Test-Path $_ } |
            Select-Object -First 1
        if ($found) { $MetaEditorPath = $found; break }
    }
}
if (-not $MetaEditorPath -or -not (Test-Path $MetaEditorPath)) {
    throw "Could not find metaeditor64.exe. Pass -MetaEditorPath explicitly (it sits next to terminal64.exe in your MT5 install folder)."
}
Write-Host "MetaEditor: $MetaEditorPath"

# /inc: is where #include <...> resolves -- the terminal's MQL5 folder. A
# portable install keeps MQL5 next to metaeditor64.exe instead.
$incDir = $null
if ($TerminalDataPath) {
    $incDir = Join-Path $TerminalDataPath "MQL5"
} else {
    $portableMql5 = Join-Path (Split-Path -Parent $MetaEditorPath) "MQL5"
    if (Test-Path $portableMql5) { $incDir = $portableMql5 }
}
if ($incDir) { Write-Host "Include folder: $incDir" }

Write-Step "Compiling $sourceFile"
foreach ($stale in @($ex5File, $logFile)) {
    if (Test-Path $stale) { Remove-Item -Path $stale -Force }
}

$meArgs = @("/compile:`"$sourceFile`"", "/log:`"$logFile`"")
if ($incDir) { $meArgs += "/inc:`"$incDir`"" }
$proc = Start-Process -FilePath $MetaEditorPath -ArgumentList $meArgs -PassThru -WindowStyle Hidden
if (-not $proc.WaitForExit($TimeoutSeconds * 1000)) {
    Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
    throw "MetaEditor did not finish compiling within ${TimeoutSeconds}s -- aborted."
}

# The log is flushed as MetaEditor exits; give it a moment to land on disk.
for ($i = 0; $i -lt 10 -and -not (Test-Path $logFile); $i++) { Start-Sleep -Milliseconds 500 }

$errors = $null
if (Test-Path $logFile) {
    $log = Read-CompileLog -Path $logFile
    # The overall result is the last "N errors, M warnings" line in the log.
    $resultMatch = [regex]::Matches($log, '(?im)(\d+)\s+errors?,\s*(\d+)\s+warnings?') | Select-Object -Last 1
    if ($resultMatch) {
        $errors = [int]$resultMatch.Groups[1].Value
        Write-Host "Result: $errors error(s), $($resultMatch.Groups[2].Value) warning(s)."
    } else {
        Write-Warn "Could not find a result line in $logFile -- judging success by whether BridgeEA.ex5 appeared."
    }
    if ($errors -gt 0 -or -not (Test-Path $ex5File)) {
        Write-Host "--- MetaEditor log (errors) ---"
        $log -split "`r?`n" | Where-Object { $_ -match '(?i)\berror\b' } | ForEach-Object { Write-Host $_ -ForegroundColor Red }
        Write-Host "--- full log: $logFile ---"
    }
} else {
    Write-Warn "MetaEditor wrote no log at $logFile."
}

if ($errors -gt 0) { throw "BridgeEA.mq5 failed to compile ($errors error(s)) -- nothing was deployed. See the errors above." }
if (-not (Test-Path $ex5File)) { throw "MetaEditor finished but no BridgeEA.ex5 appeared at $ex5File -- nothing was deployed. Check $logFile." }

Write-Host "Compiled: $ex5File"
Write-Output $ex5File
