<#
.SYNOPSIS
  Sets up vps_bridge on a Windows machine (the same VPS/PC that runs
  MetaTrader 5 -- see mt5_ea/scripts/install-ea.ps1 for the EA side).

.DESCRIPTION
  - Checks for Node.js (offers to install via winget if missing).
  - Runs `npm install`.
  - Creates .env from .env.example if it doesn't exist yet, and fills in a
    freshly generated random HMAC_SECRET (only if the placeholder value is
    still there -- never overwrites a secret you've already customized).
  - Generates a self-signed dev TLS certificate via openssl, if openssl can
    be found (PATH, or Git for Windows' bundled copy) and no certs exist yet.
  - Runs `npm run build`.
  - Optionally registers a Scheduled Task to start the bridge at logon.

  This script is idempotent: re-running it after the first successful run
  just re-installs/rebuilds without touching your .env or certs.

.PARAMETER RegisterStartupTask
  Also registers a Scheduled Task ("MetaTraderX-vps_bridge") that runs
  `npm start` at user logon, so the bridge survives reboots without a
  separate service manager. Off by default.

.PARAMETER EnableBridgeControlPanel
  Only meaningful together with -RegisterStartupTask. Registers `npm run
  supervise` instead of `npm start` -- a thin process supervisor that lets
  mt5_ea's on-chart Control Panel (see mt5_ea/ControlPanel.mqh) stop/restart
  the bridge remotely. Off by default: stopping the bridge disconnects every
  account routed through it, so this is an explicit opt-in, not the default
  startup path.

.EXAMPLE
  .\setup-windows.ps1

.EXAMPLE
  .\setup-windows.ps1 -RegisterStartupTask

.EXAMPLE
  .\setup-windows.ps1 -RegisterStartupTask -EnableBridgeControlPanel
#>
[CmdletBinding()]
param(
    [switch]$RegisterStartupTask,
    [switch]$EnableBridgeControlPanel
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

# vps_bridge/ -- this script lives in vps_bridge/scripts/
$bridgeRoot = Split-Path -Parent $PSScriptRoot

Write-Step "Checking for Node.js"
$node = Get-Command node -ErrorAction SilentlyContinue
if (-not $node) {
    Write-Warn "Node.js was not found on PATH."
    $winget = Get-Command winget -ErrorAction SilentlyContinue
    if ($winget) {
        Write-Host "Attempting to install Node.js LTS via winget..."
        winget install -e --id OpenJS.NodeJS.LTS --accept-source-agreements --accept-package-agreements
        Write-Warn "Node.js was just installed. Close this window and re-run this script from a NEW PowerShell session so PATH picks it up."
        exit 0
    } else {
        throw "Node.js is required. Install the LTS release from https://nodejs.org/ and re-run this script."
    }
} else {
    Write-Host "Found node $(node --version)"
}

Set-Location $bridgeRoot

Write-Step "Installing npm dependencies"
npm install
if ($LASTEXITCODE -ne 0) { throw "npm install failed (exit code $LASTEXITCODE)" }

Write-Step "Preparing .env"
$envPath = Join-Path $bridgeRoot ".env"
$envExamplePath = Join-Path $bridgeRoot ".env.example"

if (-not (Test-Path $envPath)) {
    Copy-Item -Path $envExamplePath -Destination $envPath
    Write-Host "Created .env from .env.example"
} else {
    Write-Host ".env already exists -- leaving it alone"
}

# RandomNumberGenerator.Create() + GetBytes() (rather than the newer static
# ::Fill()) works on both Windows PowerShell 5.1 (.NET Framework) and
# PowerShell 7 (.NET/.NET Core), since many Windows VPS images still default
# to 5.1.
function New-RandomHexSecret {
    $secretBytes = New-Object byte[] 32
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($secretBytes) } finally { $rng.Dispose() }
    return -join ($secretBytes | ForEach-Object { $_.ToString('x2') })
}

$envContent = Get-Content -Path $envPath -Raw

$hmacPlaceholder = "HMAC_SECRET=change-me-to-a-long-random-secret"
if ($envContent.Contains($hmacPlaceholder)) {
    $secret = New-RandomHexSecret
    $envContent = $envContent.Replace($hmacPlaceholder, "HMAC_SECRET=$secret")
    Set-Content -Path $envPath -Value $envContent -NoNewline
    Write-Host "Generated a random HMAC_SECRET into .env"
    Write-Warn "Copy this exact secret into the Android app's setup screen (Settings icon on first run): $secret"
} else {
    Write-Host "HMAC_SECRET in .env is already customized -- leaving it alone"
}

# The JWT secret signs the WSS handshake token. Left at the public
# .env.example placeholder, anyone can mint a valid token, so the JWT layer
# (and its per-device account scoping) would protect nothing.
$jwtPlaceholder = "JWT_SECRET=change-me-to-a-different-long-random-secret"
$envContent = Get-Content -Path $envPath -Raw
if ($envContent.Contains($jwtPlaceholder)) {
    $jwtSecret = New-RandomHexSecret
    $envContent = $envContent.Replace($jwtPlaceholder, "JWT_SECRET=$jwtSecret")
    Set-Content -Path $envPath -Value $envContent -NoNewline
    Write-Host "Generated a random JWT_SECRET into .env"
    Write-Warn "Mint a token for each paired device with: npm run issue-token -- --sub <id>"
} else {
    Write-Host "JWT_SECRET in .env is already customized -- leaving it alone"
}

Write-Step "Checking for a TLS certificate"
$certDir = Join-Path $bridgeRoot "certs"
$certPath = Join-Path $certDir "server.crt"
$keyPath = Join-Path $certDir "server.key"
New-Item -ItemType Directory -Force -Path $certDir | Out-Null

if ((Test-Path $certPath) -and (Test-Path $keyPath)) {
    Write-Host "certs/server.crt and certs/server.key already exist -- leaving them alone"
} else {
    $openssl = Get-Command openssl -ErrorAction SilentlyContinue
    if (-not $openssl) {
        $gitOpenssl = Join-Path $env:ProgramFiles "Git\usr\bin\openssl.exe"
        if (Test-Path $gitOpenssl) {
            $openssl = Get-Item -Path $gitOpenssl
        }
    }

    if ($openssl) {
        $opensslPath = if ($openssl -is [System.Management.Automation.CommandInfo]) { $openssl.Source } else { $openssl.FullName }
        Write-Host "Generating a self-signed dev certificate with $opensslPath"
        & $opensslPath req -x509 -newkey rsa:2048 -nodes -keyout $keyPath -out $certPath -days 365 -subj "/CN=localhost"
        if ($LASTEXITCODE -ne 0) { throw "openssl failed to generate the certificate (exit code $LASTEXITCODE)" }
        Write-Host "Wrote $certPath and $keyPath"
        Write-Warn "This is a self-signed DEV certificate. For production, replace it with a real certificate and set ALLOW_INSECURE_CERTIFICATES=false in the app."
    } else {
        Write-Warn "openssl not found (checked PATH and Git for Windows' bundled copy)."
        Write-Warn "Install Git for Windows (https://git-scm.com/) or OpenSSL for Windows, then re-run this script -- or generate certs/server.crt + certs/server.key yourself (see README.md) before starting the bridge."
    }
}

Write-Step "Building"
npm run build
if ($LASTEXITCODE -ne 0) { throw "npm run build failed (exit code $LASTEXITCODE)" }

if ($RegisterStartupTask) {
    $startupArg = if ($EnableBridgeControlPanel) { "run supervise" } else { "start" }
    Write-Step "Registering a Scheduled Task to start the bridge at logon (npm $startupArg)"
    $npmCmd = Get-Command npm -ErrorAction Stop
    $action = New-ScheduledTaskAction -Execute $npmCmd.Source -Argument $startupArg -WorkingDirectory $bridgeRoot
    $trigger = New-ScheduledTaskTrigger -AtLogOn
    $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive
    Register-ScheduledTask -TaskName "MetaTraderX-vps_bridge" -Action $action -Trigger $trigger -Principal $principal -Force | Out-Null
    Write-Host "Registered scheduled task 'MetaTraderX-vps_bridge' -- it starts at your next login."
    Write-Host "Run it right now instead of waiting: Start-ScheduledTask -TaskName 'MetaTraderX-vps_bridge'"
    if ($EnableBridgeControlPanel) {
        Write-Host "Bridge Control Panel enabled: mt5_ea's on-chart panel can now stop/restart this bridge (see mt5_ea/ControlPanel.mqh and vps_bridge/src/supervisor.ts)."
    }
}

Write-Step "Done"
Write-Host "Next steps:"
Write-Host "  1. Start it:  npm start   (from $bridgeRoot)"
Write-Host "     ...or npm run supervise to also enable mt5_ea's on-chart Bridge Control Panel (stop/restart from the EA)."
if (-not $RegisterStartupTask) {
    Write-Host "     ...or re-run this script with -RegisterStartupTask (add -EnableBridgeControlPanel for the panel) to auto-start it at logon."
}
Write-Host "  2. Set up the EA on this same machine: mt5_ea/scripts/install-ea.ps1"
Write-Host "  3. In the Android app's setup screen, enter this bridge's wss:// URL and the HMAC_SECRET printed above."
